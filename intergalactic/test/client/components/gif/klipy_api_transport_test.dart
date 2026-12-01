import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intergalactic/client/components/gif/klipy_message.dart';
import 'package:intergalactic/client/components/gif/klipy_v2_client.dart';

void main() {
  test(
    'native API adapter disables redirects and closes ephemeral HTTP client',
    () async {
      final client = _Client(
        http.StreamedResponse(Stream.value(utf8.encode('{"results":[]}')), 200),
      );
      final result = await http.runWithClient(
        () => KlipyV2Client(
          credential: 'synthetic-approved-key',
        ).search('original query'),
        () => client,
      );
      expect(result.items, isEmpty);
      expect(client.request!.method, 'GET');
      expect(client.request!.url.host, 'api.klipy.com');
      expect(client.request!.url.path, '/v2/search');
      expect(client.request!.url.queryParameters['q'], 'original query');
      expect(client.request!.followRedirects, isFalse);
      expect(client.closed, isTrue);
    },
  );
  test(
    'native API rejects redirects, overlarge declarations/chunks, malformed JSON and closes client',
    () async {
      for (final response in [
        http.StreamedResponse(const Stream.empty(), 302),
        http.StreamedResponse(const Stream.empty(), 200, contentLength: 524289),
        http.StreamedResponse(Stream.value(List.filled(262145, 0)), 200),
        http.StreamedResponse(
          Stream.fromIterable(List.generate(3, (_) => List.filled(200000, 0))),
          200,
        ),
        http.StreamedResponse(
          Stream.value(utf8.encode('not JSON private-value')),
          200,
        ),
      ]) {
        final client = _Client(response);
        await expectLater(
          http.runWithClient(
            () =>
                KlipyV2Client(credential: 'synthetic-approved-key').featured(),
            () => client,
          ),
          throwsA(
            isA<KlipyRefusal>().having(
              (e) => e.toString(),
              'sanitized',
              isNot(contains('private-value')),
            ),
          ),
        );
        expect(client.closed, isTrue);
      }
    },
  );
}

class _Client extends http.BaseClient {
  final http.StreamedResponse response;
  http.BaseRequest? request;
  bool closed = false;
  _Client(this.response);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    this.request = request;
    return response;
  }

  @override
  void close() {
    closed = true;
  }
}
