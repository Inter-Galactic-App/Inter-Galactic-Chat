import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';
import 'package:intergalactic/client/components/gif/klipy_media_loader.dart';

KlipyMessage picture() => KlipyMessage.fromResult({
  'id': 'public',
  'media_formats': {
    'gif': {
      'url': 'https://static2.klipy.com/public.gif',
      'dims': [1, 1],
    },
  },
}, format: 'gif');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'owned immediate decode uses exact provider URL and no ImageProvider',
    () async {
      String? requested;
      final loader = KlipyMediaLoader(
        fetch: (url) async {
          requested = url;
          return base64Decode(
            'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
          );
        },
      );
      final playback = await loader.load(picture());
      expect(requested, picture().mediaUrl);
      expect(playback.firstFrame.image.width, 1);
      playback.firstFrame.image.dispose();
      playback.codec.dispose();
    },
  );
  test(
    'bad signature and excessive bytes refuse without URL-bearing errors',
    () async {
      for (final bytes in [
        Uint8List(12),
        Uint8List(KlipyMessage.maxMediaBytes + 1),
      ]) {
        final loader = KlipyMediaLoader(fetch: (_) async => bytes);
        await expectLater(
          loader.load(picture()),
          throwsA(
            isA<KlipyRefusal>().having(
              (e) => e.toString(),
              'sanitized',
              isNot(contains('https:')),
            ),
          ),
        );
      }
    },
  );
  test('fetch exceptions are sanitized before reaching UI/framework', () async {
    final loader = KlipyMediaLoader(
      fetch: (_) async =>
          throw Exception('https://private.example/token-canary'),
    );
    await expectLater(
      loader.load(picture()),
      throwsA(
        isA<KlipyRefusal>().having(
          (e) => e.toString(),
          'sanitized',
          isNot(contains('canary')),
        ),
      ),
    );
  });
}
