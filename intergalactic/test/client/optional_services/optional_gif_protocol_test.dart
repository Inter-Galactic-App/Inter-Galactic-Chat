import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/optional_gif_protocol.dart';

void main() {
  final fixture =
      jsonDecode(
            File(
              'test/client/optional_services/fixtures/gif_v1.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final endpoint = Uri.parse(fixture['endpoint'] as String);
  Map<String, dynamic> body() =>
      jsonDecode(jsonEncode(fixture['response'])) as Map<String, dynamic>;
  OptionalGifOutcome decode(
    Object? value, {
    int status = 200,
    int limit = 24,
  }) => decodeOptionalGifReply(
    OptionalGifReply(status: status, body: value),
    request: OptionalGifSearchRequest(query: 'orbit', limit: limit),
    endpoint: endpoint,
  );

  test('pinned synthetic request has exactly the v1 fields', () {
    final request = OptionalGifSearchRequest(query: '  orbit  ');
    expect(request.toJson(), fixture['request']);
    expect(
      request.toJson().keys,
      unorderedEquals(['version', 'query', 'limit', 'cursor']),
    );
  });
  test('query and cursor bounds measure UTF8 bytes, not code units', () {
    expect(OptionalGifSearchRequest(query: 'é' * 128).query, 'é' * 128);
    expect(
      () => OptionalGifSearchRequest(query: 'é' * 129),
      throwsFormatException,
    );
    expect(
      OptionalGifSearchRequest(query: 'orbit', cursor: '🙂' * 128).cursor,
      '🙂' * 128,
    );
    expect(
      () => OptionalGifSearchRequest(query: 'orbit', cursor: '🙂' * 129),
      throwsFormatException,
    );
  });
  for (final query in ['', ' \n\t ']) {
    test('reject empty query ${jsonEncode(query)}', () {
      expect(
        () => OptionalGifSearchRequest(query: query),
        throwsFormatException,
      );
    });
  }
  for (final limit in [0, 25]) {
    test('reject out-of-contract request limit $limit', () {
      expect(
        () => OptionalGifSearchRequest(query: 'orbit', limit: limit),
        throwsFormatException,
      );
    });
  }
  test(
    'pinned page yields immutable descriptors, not image widgets or fetches',
    () {
      final raw = body();
      final page = decode(raw) as OptionalGifPage;
      expect(page.items.single.id, 'sample-1');
      expect(page.items.single.title, 'Orbit');
      expect(page.items.single.preview.url.origin, endpoint.origin);
      expect(page.items.single.media.mimeType, 'image/gif');
      expect(page.items.single.media.sizeBytes, 1200000);
      expect(page.nextCursor, isNull);
      expect(() => page.items.clear(), throwsUnsupportedError);
      raw['results'][0]['media']['width'] = 1;
      expect(page.items.single.media.width, 640);
    },
  );
  test('empty results and a bounded opaque next cursor are valid', () {
    final page =
        decode({'version': 1, 'results': [], 'next_cursor': 'next'})
            as OptionalGifPage;
    expect(page.items, isEmpty);
    expect(page.nextCursor, 'next');
  });
  final invalidPages = <String, Object?>{
    'missing object': null,
    'unsupported version': {'version': 2, 'results': [], 'next_cursor': null},
    'fractional version': {'version': 1.0, 'results': [], 'next_cursor': null},
    'wrong results type': {'version': 1, 'results': {}, 'next_cursor': null},
    'wrong cursor type': {'version': 1, 'results': [], 'next_cursor': false},
    'oversized cursor': {'version': 1, 'results': [], 'next_cursor': 'é' * 257},
  };
  for (final entry in invalidPages.entries) {
    test(
      'reject ${entry.key}',
      () => expect(() => decode(entry.value), throwsFormatException),
    );
  }
  test('response cannot exceed requested result count', () {
    final raw = body();
    raw['results'] = [raw['results'][0], raw['results'][0]];
    expect(() => decode(raw, limit: 1), throwsFormatException);
  });
  for (final entry in <String, Object?>{
    'id': false,
    'title': 'é' * 257,
  }.entries) {
    test('reject invalid item ${entry.key}', () {
      final raw = body();
      raw['results'][0][entry.key] = entry.value;
      expect(() => decode(raw), throwsFormatException);
    });
  }
  for (final field in ['preview', 'media']) {
    for (final width in [0, 16385, 1.5]) {
      test('reject $field dimension $width', () {
        final raw = body();
        raw['results'][0][field]['width'] = width;
        expect(() => decode(raw), throwsFormatException);
      });
    }
    for (final url in [
      'http://services.example.test/media',
      'https://other.example.test/media',
      'https://services.example.test:8443/media',
      'https://user:secret@services.example.test/media',
      'https://services.example.test/media?key=secret',
      'https://services.example.test/a/%2e%2e/media',
      'https://127.0.0.1/media',
      '/media',
    ]) {
      test('reject unsafe or other-origin $field URL $url', () {
        final raw = body();
        raw['results'][0][field]['url'] = url;
        expect(() => decode(raw), throwsFormatException);
      });
    }
  }
  test('preview and send MIME allowlists remain distinct', () {
    final raw = body();
    raw['results'][0]['preview']['mime_type'] = 'image/png';
    expect(decode(raw), isA<OptionalGifPage>());
    raw['results'][0]['media']['mime_type'] = 'image/png';
    expect(() => decode(raw), throwsFormatException);
    raw['results'][0]['media']['mime_type'] = 'image/gif';
    raw['results'][0]['preview']['mime_type'] = 'text/html';
    expect(() => decode(raw), throwsFormatException);
  });
  for (final size in [0, -1, 1.5]) {
    test('reject nonpositive/noninteger advertised size $size', () {
      final raw = body();
      raw['results'][0]['media']['size_bytes'] = size;
      expect(() => decode(raw), throwsFormatException);
    });
  }
  final errors = {
    400: ('invalid_request', OptionalGifFailureKind.invalidRequest),
    413: ('request_too_large', OptionalGifFailureKind.requestTooLarge),
    429: ('rate_limited', OptionalGifFailureKind.rateLimited),
    503: ('service_unavailable', OptionalGifFailureKind.serviceUnavailable),
    501: ('unsupported_version', OptionalGifFailureKind.unsupportedVersion),
  };
  for (final entry in errors.entries) {
    test('decode only the approved ${entry.key}/${entry.value.$1} error', () {
      final failure =
          decode({
                'version': 1,
                'error': {'code': entry.value.$1, 'retry_after_ms': 1000},
              }, status: entry.key)
              as OptionalGifFailure;
      expect(failure.kind, entry.value.$2);
      expect(failure.bodyRetryAfter, const Duration(seconds: 1));
    });
  }
  test('wrong error pair, preview-only422 and bad retry hint are rejected', () {
    for (final status in [400, 422]) {
      expect(
        () => decode({
          'version': 1,
          'error': {'code': 'rate_limited'},
        }, status: status),
        throwsFormatException,
      );
    }
    for (final retry in [999, 3600001, 1000.0, '1000']) {
      expect(
        () => decode({
          'version': 1,
          'error': {'code': 'rate_limited', 'retry_after_ms': retry},
        }, status: 429),
        throwsFormatException,
      );
    }
  });
  test(
    'authorization rejection and capability removal are data, never fallback',
    () {
      for (final status in [401, 403]) {
        expect(
          (decode(null, status: status) as OptionalGifFailure).kind,
          OptionalGifFailureKind.authorizationRejected,
        );
      }
      for (final status in [404, 410]) {
        expect(
          (decode(null, status: status) as OptionalGifFailure).kind,
          OptionalGifFailureKind.capabilityGone,
        );
      }
    },
  );
}
