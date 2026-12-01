import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/optional_gif_protocol.dart';
import 'package:intergalactic/client/optional_services/optional_gif_v2.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport.dart';

void main() {
  Map<String, dynamic> attribution() => {
    'provider_id': 'klipy',
    'policy_revision': 'klipy.relay-link.v1',
    'search_label': 'Search KLIPY',
    'provider_label': 'KLIPY',
  };
  Map<String, dynamic> media(String file) => {
    'url': 'https://static.klipy.com/$file.gif',
    'mime_type': 'image/gif',
    'width': 200,
    'height': 100,
    'size_bytes': 128,
  };
  Map<String, dynamic> item(String id) => {
    'id': id,
    'title': 'Synthetic GIF',
    'preview': media('preview-$id'),
    'media': media(id),
    'attribution': {
      'provider_id': 'klipy',
      'source_label': 'KLIPY',
      'creator_label': 'Synthetic creator',
    },
  };
  Map<String, dynamic> page() => {
    'version': 2,
    'attribution': attribution(),
    'results': [item('one'), item('one')],
    'next_cursor': 'opaque-next',
  };
  OptionalGifV2Attribution policy() =>
      OptionalGifV2Attribution.fromManifest(attribution());
  OptionalGifV2Policy relayPolicy(
    Uri endpoint, {
    String delivery = 'direct-provider',
  }) => OptionalGifV2Policy.personal(
    searchEndpoint: endpoint,
    mediaDelivery: delivery,
    reportEndpoint: Uri.parse('https://relay.example/report'),
    permissionConfirmed: true,
  );
  OptionalGifV2Page decode(Map<String, dynamic> body) =>
      decodeOptionalGifV2Page(
        utf8.encode(jsonEncode(body)),
        request: OptionalGifV2SearchRequest(query: 'hello'),
        attribution: policy(),
        mediaDelivery: 'direct-provider',
      );
  Matcher failure(OptionalGifV2FailureKind kind) =>
      isA<OptionalGifV2Failure>().having((value) => value.kind, 'kind', kind);

  test(
    'pre-query attribution is an exact compiled Klipy policy, not hostname inference',
    () {
      expect(policy(), isA<OptionalGifV2Attribution>());
      for (final value in [
        <String, dynamic>{},
        {...attribution(), 'provider_id': 'giphy'},
        {...attribution(), 'policy_revision': 'unknown'},
        {...attribution(), 'search_label': 'Search some relay'},
        {...attribution(), 'provider_label': 'Operator'},
        {...attribution(), 'logo_url': 'https://remote.example/logo'},
      ]) {
        expect(
          () => OptionalGifV2Attribution.fromManifest(value),
          throwsA(failure(OptionalGifV2FailureKind.invalidResponse)),
        );
      }
    },
  );

  test(
    'version2 keeps exact v1 semantic request fields without changing v1',
    () {
      final v2 = OptionalGifV2SearchRequest(
        query: ' hello ',
        limit: 2,
        cursor: 'opaque',
      );
      expect(jsonDecode(utf8.decode(v2.encode())), {
        'version': 2,
        'query': 'hello',
        'limit': 2,
        'cursor': 'opaque',
      });
      expect(OptionalGifSearchRequest(query: 'hello').toJson()['version'], 1);
      for (final query in ['', '   ', List.filled(257, 'q').join()]) {
        expect(
          () => OptionalGifV2SearchRequest(query: query),
          throwsFormatException,
        );
      }
      for (final limit in [0, 25]) {
        expect(
          () => OptionalGifV2SearchRequest(query: 'hello', limit: limit),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'direct provider codec preserves immutable order duplicates and credits',
    () {
      final result = decode(page());
      expect(result.items.map((item) => item.id), ['one', 'one']);
      expect(result.nextCursor, 'opaque-next');
      expect(
        result.items.first.message.mediaUrl,
        'https://static.klipy.com/one.gif',
      );
      expect(
        result.items.first.previewMessage.mediaUrl,
        'https://static.klipy.com/preview-one.gif',
      );
      expect(result.items.first.attribution.sourceLabel, 'KLIPY');
      expect(result.items.first.attribution.creatorLabel, 'Synthetic creator');
      expect(() => result.items.clear(), throwsUnsupportedError);
    },
  );

  test('page tuple and per-result provider mismatch refuses whole page', () {
    for (final change in [
      {'version': 1},
      {'version': 2.0},
      {
        'attribution': {...attribution(), 'provider_label': 'Other'},
      },
      {
        'results': [
          item('one'),
          {
            ...item('two'),
            'attribution': {'provider_id': 'giphy', 'source_label': 'GIPHY'},
          },
        ],
      },
    ]) {
      expect(
        () => decode({...page(), ...change}),
        throwsA(failure(OptionalGifV2FailureKind.invalidResponse)),
      );
    }
  });

  test(
    'unsupported media and source laundering never salvage a smaller page',
    () {
      for (final bad in [
        {...media('two'), 'url': 'https://relay.example/media/two.gif'},
        {
          ...media('two'),
          'url': 'https://static.klipy.com/two.gif?key=NO_REAL_CREDENTIAL',
        },
        {...media('two'), 'url': 'https://static.klipy.com/a/../two.gif'},
        {...media('two'), 'mime_type': 'image/webp'},
        {...media('two'), 'width': 2049},
        {...media('two'), 'width': 2048, 'height': 2048},
        {...media('two'), 'size_bytes': 3000001},
      ]) {
        final body = page()
          ..['results'] = [
            item('one'),
            {...item('two'), 'media': bad},
          ];
        expect(
          () => decode(body),
          throwsA(failure(OptionalGifV2FailureKind.invalidResponse)),
        );
      }
    },
  );

  test(
    'new provenance/report fields and unsupported served-media profile stay unavailable',
    () {
      expect(
        () => decode({
          ...page(),
          'reporting': {'endpoint': 'https://relay.example/share'},
        }),
        throwsA(failure(OptionalGifV2FailureKind.invalidResponse)),
      );
      expect(
        () => decode({
          ...page(),
          'results': [
            {...item('one'), 'source_media': media('one')},
          ],
        }),
        throwsA(failure(OptionalGifV2FailureKind.invalidResponse)),
      );
      expect(
        () => decodeOptionalGifV2Page(
          utf8.encode(jsonEncode(page())),
          request: OptionalGifV2SearchRequest(query: 'hello'),
          attribution: policy(),
          mediaDelivery: 'same-origin-relay',
        ),
        throwsA(failure(OptionalGifV2FailureKind.unavailable)),
      );
    },
  );

  test('attribution is bounded plain text with no remote markup or bidi', () {
    for (final label in [
      '',
      '<b>creator</b>',
      'https://creator.example',
      'name\u202e',
      List.filled(257, 's').join(),
    ]) {
      final value = item('one');
      (value['attribution'] as Map)['source_label'] = label;
      expect(
        () => decode({
          ...page(),
          'results': [value],
        }),
        throwsA(failure(OptionalGifV2FailureKind.invalidResponse)),
      );
    }
  });

  test(
    'strict JSON duplicate aliases and byte ceilings precede map normalization',
    () {
      final text = jsonEncode(page());
      for (final bytes in [
        utf8.encode('{"version":2,${text.substring(1)}'),
        utf8.encode('{"ver\\u0073ion":2,${text.substring(1)}'),
        utf8.encode('\ufeff$text'),
        utf8.encode('${' ' * 524289}$text'),
      ]) {
        expect(
          () => decodeOptionalGifV2Page(
            bytes,
            request: OptionalGifV2SearchRequest(query: 'hello'),
            attribution: policy(),
            mediaDelivery: 'direct-provider',
          ),
          throwsA(failure(OptionalGifV2FailureKind.invalidResponse)),
        );
      }
    },
  );

  test(
    'concrete exchange posts exactly selected endpoint and anonymous version2 body',
    () async {
      final transport = _Transport()
        ..reply = GifHttpReply(200, utf8.encode(jsonEncode(page())));
      final endpoint = Uri.parse('https://relay.example/ig/v2/search');
      final client = OptionalGifV2Client(
        policy: relayPolicy(endpoint),
        account: 'matrix:@a:example.test',
        transport: transport,
        isCurrent: () => true,
      );
      expect(transport.calls, 0);
      final result = await client.search(
        OptionalGifV2SearchRequest(query: 'hello'),
      );
      expect(result!.items.length, 2);
      expect(transport.endpoint, endpoint);
      expect(transport.account, 'matrix:@a:example.test');
      expect(transport.policy!.allows(endpoint), isTrue);
      expect(
        transport.policy!.allows(Uri.parse('https://other.example/search')),
        isFalse,
      );
      expect(jsonDecode(utf8.decode(transport.body!)), {
        'version': 2,
        'query': 'hello',
        'limit': 24,
        'cursor': null,
      });
    },
  );

  test(
    'held exchange cannot publish or report after account/consent clear',
    () async {
      final transport = _Transport()
        ..reply = GifHttpReply(200, utf8.encode(jsonEncode(page())))
        ..held = Completer<void>();
      var current = true;
      final client = OptionalGifV2Client(
        policy: relayPolicy(Uri.parse('https://relay.example/search')),
        account: 'a',
        transport: transport,
        isCurrent: () => current,
      );
      final result = client.search(OptionalGifV2SearchRequest(query: 'hello'));
      current = false;
      transport.held!.complete();
      expect(await result, isNull);
      expect(transport.calls, 1);
      current = true;
      client.dispose();
      expect(
        await client.search(OptionalGifV2SearchRequest(query: 'hello')),
        isNull,
      );
      expect(transport.calls, 1);
    },
  );

  test(
    'capability gone callback runs only after actual transport settlement',
    () async {
      for (final status in [404, 410]) {
        final transport = _Transport()..reply = GifHttpReply(status, []);
        var refresh = 0;
        final client = OptionalGifV2Client(
          policy: relayPolicy(Uri.parse('https://relay.example/search')),
          account: 'a',
          transport: transport,
          isCurrent: () => true,
          onCapabilityGone: () async {
            expect(transport.settled, isTrue);
            refresh++;
          },
        );
        await expectLater(
          client.search(OptionalGifV2SearchRequest(query: 'hello')),
          throwsA(failure(OptionalGifV2FailureKind.capabilityGone)),
        );
        expect(refresh, 1);
        expect(transport.calls, 1);
      }
    },
  );

  test(
    'truthful redacted authorization and rate errors never retry or use another key',
    () async {
      for (final status in [401, 403, 429]) {
        final transport = _Transport()
          ..reply = GifHttpReply(
            status,
            status == 429
                ? utf8.encode(
                    jsonEncode({
                      'version': 2,
                      'error': {'code': 'rate_limited'},
                    }),
                  )
                : [],
            retryAfter: const Duration(seconds: 7),
          );
        final client = OptionalGifV2Client(
          policy: relayPolicy(Uri.parse('https://relay.example/search')),
          account: 'a',
          transport: transport,
          isCurrent: () => true,
        );
        await expectLater(
          client.search(OptionalGifV2SearchRequest(query: 'hello')),
          throwsA(
            failure(
              status == 429
                  ? OptionalGifV2FailureKind.rateLimited
                  : OptionalGifV2FailureKind.authorizationRejected,
            ),
          ),
        );
        expect(transport.calls, 1);
      }
    },
  );

  test('transport exception text is never exposed by the adapter', () async {
    final transport = _Transport()
      ..failure = StateError('SYNTHETIC_SECRET_NOT_A_CREDENTIAL');
    final client = OptionalGifV2Client(
      policy: relayPolicy(Uri.parse('https://relay.example/search')),
      account: 'a',
      transport: transport,
      isCurrent: () => true,
    );
    await expectLater(
      client.search(OptionalGifV2SearchRequest(query: 'hello')),
      throwsA(
        isA<OptionalGifV2Failure>()
            .having(
              (value) => value.kind,
              'kind',
              OptionalGifV2FailureKind.unavailable,
            )
            .having(
              (value) => value.toString(),
              'redacted',
              isNot(contains('SYNTHETIC_SECRET')),
            ),
      ),
    );
    expect(transport.calls, 1);
  });

  test(
    'personal relay policy needs explicit same-origin report URL without discovery',
    () {
      final search = Uri.parse('https://relay.example/custom/search');
      final report = Uri.parse('https://relay.example/custom/confirmed');
      final selected = OptionalGifV2Policy.personal(
        searchEndpoint: search,
        mediaDelivery: 'same-origin-relay',
        reportEndpoint: report,
        permissionConfirmed: true,
      );
      expect(selected.endpoint, search);
      expect(selected.reportEndpoint, report);
      expect(selected.mediaDelivery, 'same-origin-relay');
      expect(selected.attribution.revision, 'klipy.relay-link.v1');
      expect(
        () => OptionalGifV2Policy.personal(
          searchEndpoint: search,
          mediaDelivery: 'direct-provider',
          reportEndpoint: report,
          permissionConfirmed: false,
        ),
        throwsFormatException,
      );
      for (final reporting in [
        null,
        <String, dynamic>{},
        {'protocol': 'other', 'endpoint': report.toString()},
        {
          'protocol': 'ig.gif.share.v1',
          'endpoint': 'https://other.example/report',
        },
        {
          'protocol': 'ig.gif.share.v1',
          'endpoint': 'https://relay.example/report?key=synthetic',
        },
        {
          'protocol': 'ig.gif.share.v1',
          'endpoint': report.toString(),
          'upstream': 'https://api.klipy.com',
        },
      ]) {
        expect(
          () => OptionalGifV2Policy.fromCapability(
            searchEndpoint: search,
            attribution: attribution(),
            mediaDelivery: 'direct-provider',
            reporting: reporting,
          ),
          throwsA(anyOf(isA<FormatException>(), isA<OptionalGifV2Failure>())),
        );
      }
    },
  );

  Map<String, dynamic> relayPage() {
    final original = item('one');
    return {
      ...page(),
      'results': [
        {
          ...original,
          'source_media': media('one'),
          'source_preview': media('preview-one'),
          'media': {
            ...media('one'),
            'url': 'https://relay.example/served/one.gif',
          },
          'preview': {
            ...media('preview-one'),
            'url': 'https://relay.example/served/preview-one.gif',
          },
        },
      ],
    };
  }

  OptionalGifV2Page decodeRelay(Map<String, dynamic> value) =>
      decodeOptionalGifV2Page(
        utf8.encode(jsonEncode(value)),
        request: OptionalGifV2SearchRequest(query: 'hello'),
        attribution: policy(),
        mediaDelivery: 'same-origin-relay',
        relayEndpoint: Uri.parse('https://relay.example/search'),
      );

  test(
    'same-origin served descriptors preserve distinct public Matrix provenance',
    () {
      final selected = decodeRelay(relayPage()).items.single;
      expect(selected.message.mediaUrl, 'https://static.klipy.com/one.gif');
      expect(
        selected.previewMessage.mediaUrl,
        'https://static.klipy.com/preview-one.gif',
      );
      expect(
        selected.mediaUrl.toString(),
        'https://relay.example/served/one.gif',
      );
      expect(
        selected.previewUrl.toString(),
        'https://relay.example/served/preview-one.gif',
      );
      expect(
        selected.message.toContent()['body'],
        'GIF from KLIPY\nhttps://static.klipy.com/one.gif',
      );
      expect(
        jsonEncode(selected.message.toContent()),
        isNot(contains('relay.example')),
      );
    },
  );

  test(
    'missing mismatched or unsafe source-served provenance refuses whole page',
    () {
      for (final change in <Map<String, dynamic>>[
        {'source_media': null},
        {
          'source_media': {
            ...media('one'),
            'url': 'https://relay.example/served/one.gif',
          },
        },
        {
          'source_media': {...media('one'), 'width': 201},
        },
        {
          'source_media': {...media('one'), 'size_bytes': 127},
        },
        {
          'media': {...media('one'), 'url': 'https://other.example/one.gif'},
        },
        {
          'media': {
            ...media('one'),
            'url': 'https://relay.example/one.gif?key=synthetic',
          },
        },
        {
          'media': {
            ...media('one'),
            'url': 'https://relay.example/a/../one.gif',
          },
        },
      ]) {
        final value = relayPage();
        value['results'] = [
          {
            ...((value['results'] as List).single as Map<String, dynamic>),
            ...change,
          },
        ];
        expect(
          () => decodeRelay(value),
          throwsA(failure(OptionalGifV2FailureKind.invalidResponse)),
        );
      }
    },
  );

  String reportId(int value) =>
      base64Url.encode(List.filled(16, value)).replaceAll('=', '');
  test(
    'confirmed-share payload uses captured ID original query nonce, never Matrix IDs',
    () async {
      final transport = _Transport()
        ..reply = GifHttpReply(200, utf8.encode(jsonEncode(page())));
      final client = OptionalGifV2Client(
        policy: relayPolicy(Uri.parse('https://relay.example/search')),
        account: 'matrix:@a:example.test',
        transport: transport,
        isCurrent: () => true,
      );
      await client.search(OptionalGifV2SearchRequest(query: ' hello '));
      transport.reply = GifHttpReply(
        200,
        utf8.encode('{"version":1,"accepted":true}'),
      );
      expect(
        await client.share(
          id: 'one',
          originalQuery: ' hello ',
          reportId: reportId(0),
        ),
        isTrue,
      );
      expect(transport.endpoint.toString(), 'https://relay.example/report');
      expect(jsonDecode(utf8.decode(transport.body!)), {
        'version': 1,
        'report_id': reportId(0),
        'id': 'one',
        'query': ' hello ',
      });
      expect(utf8.decode(transport.body!), isNot(contains('matrix:@a')));
      expect(
        await client.share(
          id: 'one',
          originalQuery: ' hello ',
          reportId: reportId(0),
        ),
        isFalse,
      );
      expect(transport.calls, 2);
      await expectLater(
        client.share(id: 'one', originalQuery: 'hello', reportId: reportId(1)),
        throwsA(failure(OptionalGifV2FailureKind.invalidRequest)),
      );
      await expectLater(
        client.share(
          id: 'not-selected',
          originalQuery: ' hello ',
          reportId: reportId(1),
        ),
        throwsA(failure(OptionalGifV2FailureKind.invalidRequest)),
      );
      await expectLater(
        client.share(
          id: 'one',
          originalQuery: ' hello ',
          reportId: r'$matrix-event',
        ),
        throwsA(failure(OptionalGifV2FailureKind.invalidRequest)),
      );
      expect(transport.calls, 2);
    },
  );

  test('stale ambiguous or malformed share receipt never retries', () async {
    final transport = _Transport()
      ..reply = GifHttpReply(200, utf8.encode(jsonEncode(page())));
    var current = true;
    final client = OptionalGifV2Client(
      policy: relayPolicy(Uri.parse('https://relay.example/search')),
      account: 'a',
      transport: transport,
      isCurrent: () => current,
    );
    await client.search(OptionalGifV2SearchRequest(query: 'hello'));
    for (final bytes in [
      utf8.encode('{"version":1,"accepted":false}'),
      utf8.encode('{"version":1.0,"accepted":true}'),
      utf8.encode('{"version":1,"accepted":true,"matrix_event":"not-allowed"}'),
      List.filled(1025, 32),
    ]) {
      transport.reply = GifHttpReply(200, bytes);
      expect(
        await client.share(
          id: 'one',
          originalQuery: 'hello',
          reportId: reportId(transport.calls),
        ),
        isFalse,
      );
    }
    transport.reply = GifHttpReply(
      200,
      utf8.encode('{"version":1,"accepted":true}'),
    );
    transport.held = Completer<void>();
    final nonce = reportId(42);
    final pending = client.share(
      id: 'one',
      originalQuery: 'hello',
      reportId: nonce,
    );
    current = false;
    transport.held!.complete();
    expect(await pending, isFalse);
    final attempts = transport.calls;
    current = true;
    expect(
      await client.share(id: 'one', originalQuery: 'hello', reportId: nonce),
      isFalse,
    );
    expect(transport.calls, attempts);
    client.clear();
    await expectLater(
      client.share(id: 'one', originalQuery: 'hello', reportId: reportId(43)),
      throwsA(failure(OptionalGifV2FailureKind.invalidRequest)),
    );
  });
}

class _Transport implements OptionalServiceTransport {
  GifHttpReply? reply;
  Object? failure;
  Completer<void>? held;
  int calls = 0;
  bool settled = false;
  Uri? endpoint;
  String? account;
  List<int>? body;
  GifHttpPolicy? policy;
  @override
  Future<GifHttpReply?> gifPost(
    Uri endpoint, {
    required String account,
    required bool Function() isCurrent,
    required GifHttpPolicy policy,
    required List<int> body,
  }) async {
    calls++;
    this.endpoint = endpoint;
    this.account = account;
    this.body = List.of(body);
    this.policy = policy;
    if (failure != null) throw failure!;
    if (held != null) await held!.future;
    settled = true;
    return isCurrent() ? reply : null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
