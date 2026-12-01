import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/klipy_v2_client.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';

Map<String, dynamic> item(String id) => {
  'id': id,
  'title': 'Greeting',
  'hasaudio': false,
  'flags': '',
  'media_formats': {
    'gif': {
      'url': 'https://static1.klipy.com/content/$id.gif',
      'dims': [40, 30],
    },
  },
};

void main() {
  test(
    'live search preserves query, duplicate sequence and originating share context',
    () async {
      final calls = <Uri>[];
      final client = KlipyV2Client(
        credential: 'synthetic-key-19384',
        request: (uri) async {
          calls.add(uri);
          return uri.path == '/v2/registershare'
              ? {'result': true, 'data': []}
              : {
                  'results': [item('b'), item('a'), item('b')],
                  'next': 'opaque:cursor',
                };
        },
      );
      const query = '  Hello, world!  ';
      final feed = await client.search(query);
      expect(feed.items.map((e) => e.providerMessage!.id), ['b', 'a', 'b']);
      expect(feed.next, 'opaque:cursor');
      expect(calls.single.host, 'api.klipy.com');
      expect(calls.single.path, '/v2/search');
      expect(calls.single.queryParameters['q'], query);
      expect(calls.single.queryParameters.containsKey('random'), isFalse);
      await client.search(query);
      expect(calls.length, 2, reason: 'no result-cache reuse');
      await feed.items[1].reportShare!();
      expect(calls.last.path, '/v2/registershare');
      expect(calls.last.queryParameters['id'], 'a');
      expect(calls.last.queryParameters['q'], query);
      expect(
        feed.items[1].providerMessage!.toContent().toString(),
        isNot(contains('synthetic-key')),
      );
      expect(
        feed.items[1].providerMessage!.toContent().toString(),
        isNot(contains(query)),
      );
    },
  );

  test('featured is fresh and never invents search context', () async {
    final calls = <Uri>[];
    final client = KlipyV2Client(
      credential: 'synthetic-key-19384',
      request: (uri) async {
        calls.add(uri);
        return uri.path == '/v2/registershare'
            ? {'result': true, 'data': []}
            : {
                'results': [item('a')],
              };
      },
    );
    final feed = await client.featured();
    expect(calls.single.path, '/v2/featured');
    expect(calls.single.queryParameters.containsKey('q'), isFalse);
    await feed.items.single.reportShare!();
    expect(calls.last.queryParameters.containsKey('q'), isFalse);
  });

  test(
    'unexpected ad or unparseable entry refuses whole feed without suppression',
    () async {
      for (final bad in [
        null,
        'bad',
        {'type': 'ad', 'content': '<html>private</html>'},
        {'id': 'unknown'},
      ]) {
        final client = KlipyV2Client(
          credential: 'synthetic-key-19384',
          request: (_) async => {
            'results': [item('a'), bad, item('b')],
          },
        );
        await expectLater(client.search('hello'), throwsA(isA<KlipyRefusal>()));
      }
    },
  );

  test(
    'request failure is sanitized with no relay fallback or retry',
    () async {
      var calls = 0;
      final client = KlipyV2Client(
        credential: 'synthetic-key-19384',
        request: (_) async {
          calls++;
          throw Exception('private URL and synthetic-key-19384');
        },
      );
      try {
        await client.search('private query');
        fail('request failure was accepted');
      } on KlipyRefusal catch (e) {
        expect(e.toString(), isNot(contains('synthetic-key')));
        expect(e.toString(), isNot(contains('private query')));
      }
      expect(calls, 1);
    },
  );
}
