import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';

Map<String, dynamic> selected() => {
  'id': 'public-content-42',
  'title': 'A greeting',
  'content_description': '',
  'itemurl': 'https://klipy.com/gifs/greeting',
  'hasaudio': false,
  'flags': <String>[],
  'media_formats': {
    'gif': {
      'url': 'https://static.klipy.com/public/greeting.gif',
      'dims': [240, 120],
      'size': 123,
      'duration': 1.5,
    },
  },
};

void main() {
  for (final duration in <num?>[null, 0, 1.5, 2.0, 120]) {
    test('outgoing envelope omits optional duration $duration', () {
      final result = selected();
      if (duration == null) {
        result['media_formats']['gif'].remove('duration');
      } else {
        result['media_formats']['gif']['duration'] = duration;
      }
      final message = KlipyMessage.fromResult(result, format: 'gif');
      expect(message.duration, duration);
      final content = message.toContent();
      expect(
        content[KlipyMessage.namespace]['media'],
        isNot(contains('duration')),
      );
      void checkNumbers(Object? value) {
        if (value is num) expect(value, isA<int>());
        if (value is Map) value.values.forEach(checkNumbers);
        if (value is List) value.forEach(checkNumbers);
      }

      checkNumbers(content);
      expect(KlipyEnvelope.read(content).message?.toContent(), content);
    });
  }

  test('legacy fractional duration remains readable without re-emission', () {
    final content = KlipyMessage.fromResult(
      selected(),
      format: 'gif',
    ).toContent();
    content[KlipyMessage.namespace]['media']['duration'] = 1.5;
    final message = KlipyEnvelope.read(content).message;
    expect(message, isNotNull);
    expect(message!.duration, 1.5);
    expect(
      message.toContent()[KlipyMessage.namespace]['media'],
      isNot(contains('duration')),
    );
  });

  test(
    'selected link round trips exact finite text envelope without Matrix media fields',
    () {
      final message = KlipyMessage.fromResult(selected(), format: 'gif');
      final content = message.toContent();
      expect(
        content['body'],
        'GIF from KLIPY\nhttps://static.klipy.com/public/greeting.gif',
      );
      expect(content['msgtype'], 'm.text');
      expect(
        content.keys,
        unorderedEquals(['msgtype', 'body', KlipyMessage.namespace]),
      );
      expect(KlipyEnvelope.read(content).message?.toContent(), content);
      expect(content[KlipyMessage.namespace]['content_description'], '');
    },
  );

  test('absence is distinct from every malformed claimed envelope', () {
    expect(
      KlipyEnvelope.read({'body': 'ordinary https://example.org'}).present,
      isFalse,
    );
    for (final invalid in [
      null,
      false,
      1,
      'bad',
      [],
      {},
      {'version': 2},
    ]) {
      final envelope = KlipyEnvelope.read({
        'body': 'https://private.example',
        KlipyMessage.namespace: invalid,
      });
      expect(envelope.present, isTrue);
      expect(envelope.message, isNull);
    }
  });

  test(
    'entire exact body, no quote stripping or HTML alternate, is required',
    () {
      final content = KlipyMessage.fromResult(
        selected(),
        format: 'gif',
      ).toContent();
      for (final body in [
        '${content['body']}\n',
        '> quoted\n\n${content['body']}',
        'prefix ${content['body']}',
        'GIF from KLIPY\nhttps://static1.klipy.com/public/greeting.gif',
      ]) {
        expect(KlipyEnvelope.read({...content, 'body': body}).message, isNull);
      }
      expect(
        KlipyEnvelope.read({
          ...content,
          'formatted_body': '<img src="https://private.example">',
        }).message,
        isNull,
      );
      expect(
        KlipyEnvelope.read({...content, 'url': 'mxc://bad/attachment'}).message,
        isNull,
      );
    },
  );

  test('all three documented media hosts preserve original URL bytes', () {
    for (final host in [
      'static.klipy.com',
      'static1.klipy.com',
      'static2.klipy.com',
    ]) {
      final result = selected();
      final url = 'https://$host/public/AbC%20name.gif';
      result['media_formats']['gif']['url'] = url;
      final message = KlipyMessage.fromResult(result, format: 'gif');
      expect(message.mediaUrl, url);
      expect(KlipyEnvelope.read(message.toContent()).message?.mediaUrl, url);
    }
  });

  test('unsupported URL forms refuse whole selection without rewriting', () {
    for (final url in [
      'http://static.klipy.com/a',
      'https://static.klipy.com/a?tracking=public',
      'https://static.klipy.com/a#part',
      'https://user@static.klipy.com/a',
      'https://static.klipy.com:444/a',
      'https://static.klipy.com.evil.example/a',
      'https://127.0.0.1/a',
      'https://www.klipy.com/a',
      ' https://static.klipy.com/a',
      'https://static.klipy.com/api/key',
      'https://static.klipy.com/a%0ab',
    ]) {
      final result = selected();
      result['media_formats']['gif']['url'] = url;
      expect(
        () => KlipyMessage.fromResult(result, format: 'gif'),
        throwsA(isA<KlipyRefusal>()),
      );
      final content = KlipyMessage.fromResult(
        selected(),
        format: 'gif',
      ).toContent();
      content['body'] = 'GIF from KLIPY\n$url';
      content[KlipyMessage.namespace]['media']['url'] = url;
      expect(KlipyEnvelope.read(content).message, isNull);
    }
  });

  test(
    'strict media bounds never coerce malformed dimensions, size or duration',
    () {
      for (final dims in [
        [0, 2],
        [2, -1],
        [2.0, 3],
        ['2', 3],
        [2, 3, 4],
        [99999, 1],
      ]) {
        final result = selected();
        result['media_formats']['gif']['dims'] = dims;
        expect(
          () => KlipyMessage.fromResult(result, format: 'gif'),
          throwsA(isA<KlipyRefusal>()),
        );
      }
      for (final field in ['size', 'duration']) {
        for (final value in [-1, '2', double.nan, double.infinity]) {
          final result = selected();
          result['media_formats']['gif'][field] = value;
          expect(
            () => KlipyMessage.fromResult(result, format: 'gif'),
            throwsA(isA<KlipyRefusal>()),
          );
        }
      }
    },
  );

  test(
    'nested encoded capabilities and directional or path controls refuse intact',
    () {
      for (final path in [
        '%2574oken/private.gif',
        'public%5cprivate.gif',
        '%2e%2e/private.gif',
        'public%E2%80%A8private.gif',
        'public%0dprivate.gif',
      ]) {
        final result = selected();
        result['media_formats']['gif']['url'] =
            'https://static.klipy.com/$path';
        expect(
          () => KlipyMessage.fromResult(result, format: 'gif'),
          throwsA(isA<KlipyRefusal>()),
        );
      }
    },
  );

  test(
    'audio, unsupported flags and unknown attribution cannot silently disappear',
    () {
      for (final change in [
        {'hasaudio': true},
        {
          'flags': ['sticker'],
        },
        {'flags': 1},
        {'content_description_source': 'required unknown attribution'},
        {'creator': 'someone'},
        {'source': 'https://example.org'},
        {'delivery_token': 'opaque'},
      ]) {
        expect(
          () => KlipyMessage.fromResult({
            ...selected(),
            ...change,
          }, format: 'gif'),
          throwsA(isA<KlipyRefusal>()),
        );
      }
      expect(
        KlipyMessage.fromResult({
          ...selected(),
          'flags': '',
          'content_description_source': '',
        }, format: 'gif').id,
        'public-content-42',
      );
    },
  );

  test(
    'secret canary in any retained text or URL is refused and never printed',
    () {
      const secret = 'synthetic-private-key-19384';
      for (final field in ['id', 'title', 'content_description', 'itemurl']) {
        final result = selected();
        result[field] = field == 'itemurl'
            ? 'https://klipy.com/gifs/$secret'
            : secret;
        try {
          KlipyMessage.fromResult(
            result,
            format: 'gif',
            sensitiveValues: [secret],
          );
          fail('selection containing a secret was accepted');
        } on KlipyRefusal catch (error) {
          expect(error.toString(), isNot(contains(secret)));
        }
      }
    },
  );

  test(
    'unknown version or extension field never downgrades to ordinary text',
    () {
      final content = KlipyMessage.fromResult(
        selected(),
        format: 'gif',
      ).toContent();
      for (final changes in [
        {'version': 2},
        {'secret': 'bad'},
        {
          'media': {
            'url': 'https://static.klipy.com/a',
            'dims': [2, 2],
            'extra': true,
          },
        },
      ]) {
        final envelope = KlipyEnvelope.read({
          ...content,
          KlipyMessage.namespace: {
            ...content[KlipyMessage.namespace],
            ...changes,
          },
        });
        expect(envelope.present, isTrue);
        expect(envelope.message, isNull);
      }
    },
  );
}
