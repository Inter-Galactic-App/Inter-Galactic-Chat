import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/giphy_message.dart';
import 'package:intergalactic/client/components/gif/giphy_v1_client.dart';

const credential = 'synthetic-giphy-key';
const registration = 'AAAAAAAAAAAAAAAAAAAAAA';

Map<String, dynamic> rendition(
  String id,
  String name, {
  String size = '123',
  String width = '200',
}) => {
  'url':
      'https://media1.giphy.com/media/$id/$name.gif?cid=opaque%3Dsource&rid=giphy.gif&ct=g',
  'width': width,
  'height': '100',
  'size': size,
};

Map<String, dynamic> item(String id) => {
  'type': 'gif',
  'id': id,
  'url': 'https://giphy.com/gifs/greeting-$id',
  'title': 'Greeting',
  'alt_text': 'A wave',
  'is_sticker': 0,
  'images': {
    'fixed_width_small': rendition(id, '100'),
    'fixed_width': rendition(id, '200'),
    'downsized': rendition(id, 'downsized'),
    'original': rendition(id, 'giphy'),
  },
  'analytics': {
    for (final action in {
      'onload': 'SEEN',
      'onclick': 'CLICK',
      'onsent': 'SENT',
    }.entries)
      action.key: {
        'url':
            'https://giphy-analytics.giphy.com/v2/pingback_simple?analytics_response_payload=opaque%3Dpayload&action_type=${action.value}',
      },
  },
};

GiphyReply page(
  List<Map<String, dynamic>> items, {
  int offset = 0,
  int? total,
}) => GiphyReply(200, {
  'data': items,
  'pagination': {
    'offset': offset,
    'count': items.length,
    'total_count': total ?? offset + items.length,
  },
  'meta': {'status': 200, 'msg': 'OK'},
});

GiphyV1Client client(GiphyRequest request, {bool Function()? current}) =>
    GiphyV1Client(
      credential: credential,
      registrationId: registration,
      request: request,
      isCurrent: current ?? () => true,
      clock: () =>
          DateTime.fromMillisecondsSinceEpoch(1700000000000, isUtc: true),
    );

void main() {
  test(
    'search preserves original query, duplicate order and explicit reports only',
    () async {
      final calls = <Uri>[];
      final provider = client((uri) async {
        calls.add(uri);
        return uri.host == 'api.giphy.com'
            ? page([item('B'), item('A'), item('B')], total: 20)
            : const GiphyReply(200, null);
      });
      expect(calls, isEmpty, reason: 'construction is offline');
      const query = '  Hello, world! @name  ';
      final feed = await provider.search(query);
      expect(feed.items.map((value) => value.message.id), ['B', 'A', 'B']);
      expect(feed.nextOffset, 3);
      expect(calls, hasLength(1));
      expect(calls.single.host, 'api.giphy.com');
      expect(calls.single.path, '/v1/gifs/search');
      expect(calls.single.queryParameters, {
        'api_key': credential,
        'q': query,
        'limit': '24',
        'offset': '0',
      });
      final result = feed.items[1];
      expect(result.preview.name, 'fixed_width_small');
      expect(result.media.name, 'fixed_width');
      expect(result.media.mediaUrl, contains('cid=opaque%3Dsource'));
      await result.actions.seen('stable-visibility');
      await result.actions.seen('stable-visibility');
      await result.actions.clicked('physical-click-1');
      await result.actions.clicked('physical-click-1');
      await result.actions.sent(r'$confirmed-event');
      await result.actions.sent(r'$confirmed-event');
      expect(calls, hasLength(4));
      expect(calls.skip(1).map((uri) => uri.queryParameters['action_type']), [
        'SEEN',
        'CLICK',
        'SENT',
      ]);
      for (final uri in calls.skip(1)) {
        expect(uri.host, 'giphy-analytics.giphy.com');
        expect(uri.path, '/v2/pingback_simple');
        expect(uri.queryParameters['customer_id'], registration);
        expect(uri.queryParameters['ts'], '1700000000000');
        expect(
          uri.queryParameters['analytics_response_payload'],
          'opaque=payload',
        );
        expect(
          uri.toString(),
          contains('analytics_response_payload=opaque%3Dpayload'),
        );
        expect(uri.queryParameters.containsKey('api_key'), isFalse);
        expect(uri.toString(), isNot(contains(credential)));
      }
      for (final forbidden in [
        credential,
        registration,
        'opaque',
        'analytics',
        'media1.giphy.com',
      ]) {
        expect(
          result.message.toContent().toString(),
          isNot(contains(forbidden)),
        );
      }
      expect(provider.toString(), 'GiphyV1Client(redacted)');
    },
  );

  test(
    'trending and repeated query do not reuse a page or invent search context',
    () async {
      final calls = <Uri>[];
      final provider = client((uri) async {
        calls.add(uri);
        return page([item('A')]);
      });
      await provider.trending();
      expect(calls.single.path, '/v1/gifs/trending');
      expect(calls.single.queryParameters.containsKey('q'), isFalse);
      await provider.search('hello');
      await provider.search('hello');
      expect(calls, hasLength(3));
    },
  );

  test(
    'recipient resolves the exact ID with its own configuration and fresh media',
    () async {
      final calls = <Uri>[];
      final provider = client((uri) async {
        calls.add(uri);
        return GiphyReply(200, {'data': item('A')});
      });
      final incoming = GiphyMessage.create(
        id: 'A',
        canonicalLink: 'https://giphy.com/gifs/greeting-A',
      );
      final resolved = await provider.resolve(incoming);
      expect(calls.single.path, '/v1/gifs/A');
      expect(calls.single.queryParameters, {'api_key': credential});
      expect(resolved.message.id, incoming.id);
      expect(resolved.media.mediaUrl, contains('opaque%3Dsource'));
      expect(incoming.toContent().toString(), isNot(contains('opaque')));
    },
  );

  for (final returned in ['B', 'A']) {
    test('recipient rejects changed ID/link $returned', () async {
      final raw = item(returned);
      if (returned == 'A') raw['url'] = 'https://giphy.com/gifs/different-A';
      final provider = client((_) async => GiphyReply(200, {'data': raw}));
      expect(
        () => provider.resolve(
          GiphyMessage.create(
            id: 'A',
            canonicalLink: 'https://giphy.com/gifs/greeting-A',
          ),
        ),
        throwsA(
          isA<GiphyRefusal>().having(
            (e) => e.reason,
            'reason',
            'selection-mismatch',
          ),
        ),
      );
    });
  }

  test(
    'stale operation never publishes or reports after a held request',
    () async {
      var current = true;
      final held = Completer<GiphyReply>();
      final calls = <Uri>[];
      final provider = client((uri) {
        calls.add(uri);
        return held.future;
      }, current: () => current);
      final pending = provider.search('held');
      final rejected = expectLater(
        pending,
        throwsA(isA<GiphyRefusal>().having((e) => e.reason, 'reason', 'stale')),
      );
      current = false;
      held.complete(page([item('A')]));
      await rejected;
      await expectLater(provider.trending(), throwsA(isA<GiphyRefusal>()));
      expect(calls, hasLength(1));
    },
  );

  test(
    'revoked result actions cannot acquire a later sender context',
    () async {
      var current = true;
      final calls = <Uri>[];
      final provider = client((uri) async {
        calls.add(uri);
        return page([item('A')]);
      }, current: () => current);
      final result = (await provider.search('hello')).items.single;
      current = false;
      await expectLater(
        result.actions.seen('visible'),
        throwsA(isA<GiphyRefusal>()),
      );
      await expectLater(
        result.actions.clicked('clicked'),
        throwsA(isA<GiphyRefusal>()),
      );
      await expectLater(
        result.actions.sent(r'$late-event'),
        throwsA(isA<GiphyRefusal>()),
      );
      expect(calls, hasLength(1));
    },
  );

  test(
    'only known oversize rendition falls through without rewriting a URL',
    () async {
      final raw = item('A');
      raw['images']['fixed_width']['size'] = '3000001';
      final result = (await client(
        (_) async => page([raw]),
      ).trending()).items.single;
      expect(result.media.name, 'downsized');
      expect(result.media.mediaUrl, raw['images']['downsized']['url']);
    },
  );

  for (final mutation in <void Function(Map<String, dynamic>)>[
    (v) => v['type'] = 'ad',
    (v) => v['is_sticker'] = 1,
    (v) => v['url'] = 'https://evil.example/gifs/A',
    (v) => v['images']['fixed_width']['url'] =
        'https://media1.giphy.com/media/A/200.gif?key=secret',
    (v) => v['images']['fixed_width']['size'] = 'NaN',
    (v) => v['images']['fixed_width']['height'] = '-1',
    (v) => v['images']['fixed_width']['width'] = '9007199254740992',
    (v) => v['analytics']['onload']['url'] =
        'https://evil.example/v2/pingback_simple?action_type=SEEN&analytics_response_payload=x',
    (v) => v['analytics']['onload']['url'] =
        'https://giphy-analytics.giphy.com/v2/pingback_simple?action_type=CLICK&analytics_response_payload=x',
    (v) => v['analytics']['onload']['url'] =
        'https://giphy-analytics.giphy.com/v2/pingback_simple?action_type=SEEN&action_type=SEEN&analytics_response_payload=x',
    (v) => v['analytics']['onload']['url'] =
        'https://giphy-analytics.giphy.com/v2/pingback_simple?action_type=SEEN&analytics_response_payload=x&customer_id=sender',
    (v) => v['title'] = credential,
  ].indexed) {
    test(
      'one invalid item refuses the complete ordered page ${mutation.$1}',
      () async {
        final raw = item('B');
        mutation.$2(raw);
        final provider = client((_) async => page([item('A'), raw, item('C')]));
        await expectLater(provider.trending(), throwsA(isA<GiphyRefusal>()));
      },
    );
  }

  test('pagination cannot skip or invent positions', () async {
    final reply = page([item('A')]);
    (reply.body as Map)['pagination']['offset'] = 1;
    await expectLater(
      client((_) async => reply).trending(),
      throwsA(isA<GiphyRefusal>()),
    );
    final countReply = page([item('A')]);
    (countReply.body as Map)['pagination']['count'] = 0;
    await expectLater(
      client((_) async => countReply).trending(),
      throwsA(isA<GiphyRefusal>()),
    );
    final end = await client(
      (_) async => page([item('A')], offset: 4999, total: 10000),
    ).trending(offset: 4999);
    expect(end.nextOffset, isNull);
  });

  for (final status in [401, 403, 429, 500]) {
    test('HTTP $status remains truthful and never retries', () async {
      var count = 0;
      final provider = client((_) async {
        count++;
        return GiphyReply(status, {
          'secret': credential,
        }, retryAfter: const Duration(seconds: 30));
      });
      await expectLater(
        provider.trending(),
        throwsA(isA<GiphyRefusal>().having((e) => e.status, 'status', status)),
      );
      expect(count, 1);
    });
  }

  test('rate delay is retained without sleeping or clamping', () async {
    final provider = client(
      (_) async =>
          const GiphyReply(429, null, retryAfter: Duration(seconds: 60)),
    );
    await expectLater(
      provider.trending(),
      throwsA(
        isA<GiphyRefusal>().having(
          (e) => e.retryAfter,
          'retry',
          const Duration(seconds: 60),
        ),
      ),
    );
    await expectLater(
      client(
        (_) async =>
            const GiphyReply(429, null, retryAfter: Duration(seconds: 3601)),
      ).trending(),
      throwsA(
        isA<GiphyRefusal>().having(
          (e) => e.reason,
          'reason',
          'unsupported-delay',
        ),
      ),
    );
  });

  test('failed report is not automatically retried on rebuild', () async {
    var reports = 0;
    final provider = client((uri) async {
      if (uri.host == 'api.giphy.com') return page([item('A')]);
      reports++;
      throw StateError('do not expose $credential');
    });
    final result = (await provider.trending()).items.single;
    await expectLater(
      result.actions.seen('same-visibility'),
      throwsA(isA<GiphyRefusal>()),
    );
    await result.actions.seen('same-visibility');
    expect(reports, 1);
  });

  test(
    'absent or ambiguous Matrix confirmation cannot register a share',
    () async {
      final calls = <Uri>[];
      final provider = client((uri) async {
        calls.add(uri);
        return page([item('A')]);
      });
      final result = (await provider.trending()).items.single;
      expect(() => result.actions.sent(''), throwsA(isA<GiphyRefusal>()));
      expect(
        () => result.actions.sent('ambiguous'),
        throwsA(isA<GiphyRefusal>()),
      );
      expect(calls, hasLength(1));
    },
  );

  test('configuration/query bounds reject before contacting transport', () {
    var calls = 0;
    final provider = client((_) async {
      calls++;
      return page([]);
    });
    expect(() => provider.search('   '), throwsA(isA<GiphyRefusal>()));
    expect(
      () => provider.search(List.filled(257, 'a').join()),
      throwsA(isA<GiphyRefusal>()),
    );
    expect(
      () => GiphyV1Client(
        credential: credential,
        registrationId: '@matrix:user.example',
        request: (_) async => page([]),
        isCurrent: () => true,
      ),
      throwsA(isA<GiphyRefusal>()),
    );
    expect(calls, 0);
  });
}
