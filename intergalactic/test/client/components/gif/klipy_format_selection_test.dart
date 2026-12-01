import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/klipy_diagnostics.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';
import 'package:intergalactic/client/components/gif/klipy_v2_client.dart';
import 'package:intergalactic/config/klipy_qa_environment.dart';

const key = 'synthetic-format-key-78152';
const limit = KlipyMessage.maxMediaBytes;
Map<String, dynamic> media(String name, [Object? size = limit]) => {
  'url': 'https://static.klipy.com/%70ublic-$name.gif',
  'dims': [40, 30],
  'size': size,
};
Map<String, dynamic> item(
  Map<String, dynamic> formats, {
  String id = 'public',
}) => {
  'id': id,
  'title': 'Greeting',
  'hasaudio': false,
  'flags': '',
  'media_formats': formats,
};
KlipyV2Client api(
  List<Map<String, dynamic>> items, {
  KlipyDiagnosticObserver? observer,
}) => KlipyV2Client(
  credential: key,
  diagnosticObserver: observer,
  request: (_) async => {'results': items},
);
Future<void> refused(Map<String, dynamic> row) async {
  await expectLater(
    api([
      item({'gif': media('before')}),
      row,
      item({'gif': media('after')}),
    ]).featured(),
    throwsA(
      isA<KlipyRefusal>().having((e) => e.reason, 'reason', 'unsupported-feed'),
    ),
  );
}

void main() {
  test(
    'oversized preferred selected format uses a bounded original smaller representation',
    () async {
      final large = media('large', limit + 1);
      final smaller = media('medium', 2000000);
      final row = item({
        'gif': large,
        'mediumgif': smaller,
        'tinygif': media('tiny', 50000),
      });
      final result = (await api([row]).featured()).items.single;
      expect(result.providerMessage!.format, 'mediumgif');
      expect(result.providerMessage!.size, 2000000);
      expect(result.providerMessage!.mediaUrl, smaller['url']);
      expect(
        result.providerMessage!.toContent()['body'],
        'GIF from KLIPY\n${smaller['url']}',
      );
      expect(result.previewMessage!.format, 'tinygif');
      expect(
        large['size'],
        limit + 1,
        reason: 'input metadata must not be rewritten',
      );
    },
  );

  test(
    'oversized preferred preview falls through its own finite preference order',
    () async {
      final result = (await api([
        item({
          'gif': media('full', 1000000),
          'tinygif': media('tiny', limit + 1),
          'nanogif': media('nano', 20000),
        }),
      ]).featured()).items.single;
      expect(result.providerMessage!.format, 'gif');
      expect(result.previewMessage!.format, 'nanogif');
      expect(result.previewMessage!.size, 20000);
    },
  );

  test(
    'inclusive size boundary and zero keep the original preferred choices',
    () async {
      for (final size in [0, limit]) {
        final result = (await api([
          item({
            'gif': media('full', size),
            'tinygif': media('tiny', size),
            'nanogif': media('nano', 1),
          }),
        ]).featured()).items.single;
        expect(result.providerMessage!.format, 'gif');
        expect(result.previewMessage!.format, 'tinygif');
        expect(result.providerMessage!.size, size);
        expect(result.previewMessage!.size, size);
      }
    },
  );

  test(
    'no safe selected or preview candidate refuses the entire feed without dropping items',
    () async {
      await refused(
        item({
          for (final name in ['gif', 'mediumgif', 'tinygif', 'nanogif'])
            name: media(name, limit + 1),
        }),
      );
      await refused(
        item({
          'gif': media('full', 1),
          'tinygif': media('tiny', limit + 1),
          'nanogif': media('nano', -1),
        }),
      );
      await refused(item({'unknown': media('unknown', 1)}));
    },
  );

  test(
    'missing size retains original unknown-size behavior but cannot prove a smaller fallback',
    () async {
      final unknown = media('unknown')..remove('size');
      final original = (await api([
        item({'gif': unknown}),
      ]).featured()).items.single;
      expect(original.providerMessage!.size, isNull);
      expect(original.previewMessage!.size, isNull);
      final result = (await api([
        item({
          'gif': media('large', limit + 1),
          'mediumgif': unknown,
          'tinygif': media('tiny', 100),
        }),
      ]).featured()).items.single;
      expect(result.providerMessage!.format, 'tinygif');
      await refused(
        item({'gif': media('large', limit + 1), 'tinygif': unknown}),
      );
      final preview = (await api([
        item({
          'gif': unknown,
          'tinygif': media('large', limit + 1),
          'nanogif': media('nano', 100),
        }),
      ]).featured()).items.single;
      expect(preview.providerMessage!.size, isNull);
      expect(preview.previewMessage!.format, 'nanogif');
      await refused(
        item({'gif': unknown, 'tinygif': media('large', limit + 1)}),
      );
    },
  );

  test(
    'negative malformed and null sizes do not permit fallback even after an oversized format',
    () async {
      for (final bad in <Object?>[-1, null, '3000001', 3000001.0, true]) {
        await refused(
          item({'gif': media('bad', bad), 'tinygif': media('safe', 1)}),
        );
        await refused(
          item({
            'gif': media('large', limit + 1),
            'mediumgif': media('bad', bad),
            'tinygif': media('safe', 1),
          }),
        );
        await refused(
          item({
            'gif': media('safe', 1),
            'tinygif': media('bad', bad),
            'nanogif': media('safe-preview', 1),
          }),
        );
      }
    },
  );

  test(
    'oversize cannot hide unrelated representation errors including those validated after size',
    () async {
      for (final bad in <Map<String, dynamic>>[
        {'url': 'https://example.test/unsafe.gif'},
        {'url': 'https://static.klipy.com/public.gif?token=$key'},
        {
          'dims': [0, 1],
        },
        {'duration': -1},
        {'duration': 121},
        {'duration': 'bad'},
        {'preview': 'unsupported'},
        {'unexpected': key},
      ]) {
        await refused(
          item({
            'gif': {...media('large', limit + 1), ...bad},
            'tinygif': media('safe', 1),
          }),
        );
        await refused(
          item({
            'gif': media('safe', 1),
            'tinygif': {...media('large-preview', limit + 1), ...bad},
            'nanogif': media('safe-preview', 1),
          }),
        );
      }
    },
  );

  test(
    'oversize cannot hide malformed entry-wide text links audio flags or source',
    () async {
      for (final bad in <Map<String, dynamic>>[
        {'id': null},
        {'title': 42},
        {'title': key},
        {'content_description': []},
        {'itemurl': 'https://example.test/item'},
        {'hasaudio': true},
        {
          'flags': ['unknown'],
        },
        {'content_description_source': 'required'},
        {'unexpected': key},
      ]) {
        await refused({
          ...item({
            'gif': media('large', limit + 1),
            'tinygif': media('safe', 1),
          }),
          ...bad,
        });
      }
      await refused(
        item({
          'gif': media('large', limit + 1),
          'mediumgif': 'malformed',
          'tinygif': media('safe', 1),
        }),
      );
      await refused(
        item({
          'gif': media('large', limit + 1),
          'mediumgif': {
            ...media('unsafe', 1),
            'url': 'https://example.test/unsafe.gif',
          },
          'tinygif': media('safe', 1),
        }),
      );
    },
  );

  test(
    'fallback preserves order duplicates cursor original query and originating synthetic share attribution',
    () async {
      final calls = <Uri>[];
      final client = KlipyV2Client(
        credential: key,
        request: (uri) async {
          calls.add(uri);
          return uri.path == '/v2/registershare'
              ? {'result': true, 'data': []}
              : {
                  'results': [
                    for (final id in ['b', 'a', 'b'])
                      item({
                        'gif': media('large', limit + 1),
                        'tinygif': media(id, 1),
                      }, id: id),
                  ],
                  'next': 'original cursor',
                };
        },
      );
      const query = '  original / query+%20  ';
      final feed = await client.search(query, cursor: 'previous cursor');
      expect(feed.items.map((i) => i.providerMessage!.id), ['b', 'a', 'b']);
      expect(feed.next, 'original cursor');
      expect(calls.single.queryParameters['q'], query);
      expect(calls.single.queryParameters['pos'], 'previous cursor');
      // Synthetic injected API sink only; no actual provider or Matrix action.
      await feed.items[1].reportShare!();
      expect(calls.length, 2);
      expect(calls.last.path, '/v2/registershare');
      expect(calls.last.queryParameters['q'], query);
      expect(calls.last.queryParameters['id'], 'a');
      expect(
        jsonEncode(feed.items[1].providerMessage!.toContent()),
        isNot(contains(key)),
      );
      expect(
        jsonEncode(feed.items[1].providerMessage!.toContent()),
        isNot(contains(query)),
      );
    },
  );

  test(
    'fallback diagnostics stay typed bounded sanitized and callback-independent',
    () async {
      KlipyDiagnosticReport? report;
      final rows = [
        item({'gif': media('large', limit + 1), 'tinygif': media('safe', 1)}),
      ];
      final off = await api(rows).featured();
      final on = await api(
        rows,
        observer: (value) {
          report = value;
          throw StateError(key);
        },
      ).featured();
      expect(
        on.items.single.providerMessage!.toContent(),
        off.items.single.providerMessage!.toContent(),
      );
      if (isKlipyQaWindows) {
        expect(report!.parserAccepted, isTrue);
        expect(report!.refusal, KlipyRefusalStage.none);
        final text = jsonEncode(report!.toJson());
        expect(text, isNot(contains(key)));
        expect(text, isNot(contains('https:')));
        expect(utf8.encode(text).length, lessThanOrEqualTo(8192));
      } else {
        expect(report, isNull);
      }
    },
  );
}
