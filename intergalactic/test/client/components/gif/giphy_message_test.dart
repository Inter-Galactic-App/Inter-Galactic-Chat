import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/giphy_message.dart';

Map<String, dynamic> message() => {
  'version': 1,
  'provider': 'giphy',
  'gif_id': 'AbC123',
  'canonical_link': 'https://giphy.com/gifs/greeting-AbC123',
  'display': {
    'title': 'Greeting',
    'description': 'A wave',
    'width': 200,
    'height': 100,
  },
};

void main() {
  test('only ID, canonical link and bounded hints enter Matrix', () {
    final selected = GiphyMessage.read(message());
    final content = selected.toContent();
    expect(content['msgtype'], 'm.text');
    expect(
      content['body'],
      'GIF from GIPHY\nhttps://giphy.com/gifs/greeting-AbC123',
    );
    expect(content[GiphyMessage.namespace], message());
    final envelope = GiphyEnvelope.read(Map<String, dynamic>.from(content));
    expect(envelope.present, isTrue);
    expect(envelope.message!.hasSameContentAs(selected), isTrue);
    for (final forbidden in [
      'api_key',
      'customer_id',
      'analytics',
      'media_url',
      '?cid=',
    ]) {
      expect(content.toString(), isNot(contains(forbidden)));
    }
    expect(selected.toString(), 'GiphyMessage(redacted)');
  });

  test('display is optional and dimensions remain hints', () {
    final data = message()..remove('display');
    final selected = GiphyMessage.read(data);
    expect(selected.width, isNull);
    expect(selected.toContent()[GiphyMessage.namespace], data);
    final hinted = message();
    hinted['display'] = {'width': 16384, 'height': 16384};
    expect(GiphyMessage.read(hinted).width, 16384);
  });

  for (final field in [
    'media',
    'media_url',
    'api_key',
    'customer_id',
    'analytics',
    'response',
  ]) {
    test('namespace rejects $field even when empty', () {
      final data = message()..[field] = '';
      expect(() => GiphyMessage.read(data), throwsA(isA<GiphyRefusal>()));
    });
  }

  for (final mutation in <void Function(Map<String, dynamic>)>[
    (v) => v['version'] = true,
    (v) => v['version'] = 1.0,
    (v) => v['provider'] = 'klipy',
    (v) => v['gif_id'] = 'contains-hyphen',
    (v) => v['gif_id'] = '',
    (v) => v['canonical_link'] = 'https://giphy.com/gifs/greeting-AbC123X',
    (v) => v['canonical_link'] =
        'https://giphy.com/gifs/greeting-AbC123?cid=tracking',
    (v) => v['canonical_link'] = 'https://giphy.com/gifs/greeting-AbC123#',
    (v) => v['canonical_link'] = 'https://evil.example/gifs/greeting-AbC123',
    (v) => v['canonical_link'] = 'https://giphy.com@evil.example/gifs/AbC123',
    (v) => v['display'] = {'width': 20},
    (v) => v['display'] = {'width': 20.0, 'height': 10},
    (v) => v['display'] = {'width': 0, 'height': 10},
    (v) => v['display'] = {'width': 16385, 'height': 10},
    (v) => v['display'] = {'title': 'bad\u202etext'},
    (v) => v['display'] = {'title': String.fromCharCode(0xd800)},
    (v) => v['display'] = {'title': List.filled(513, 'a').join()},
    (v) => v['display'] = {'description': List.filled(1025, 'a').join()},
    (v) => v['display'] = {'analytics': {}},
  ].indexed) {
    test('strict envelope mutation ${mutation.$1} refuses', () {
      final data = message();
      mutation.$2(data);
      expect(() => GiphyMessage.read(data), throwsA(isA<GiphyRefusal>()));
    });
  }

  test('canonical link and display cannot leak captured sensitive values', () {
    final data = message();
    expect(
      () => GiphyMessage.read(data, sensitiveValues: ['AbC123']),
      throwsA(isA<GiphyRefusal>()),
    );
    data['display'] = {'title': 'synthetic-private-key'};
    expect(
      () => GiphyMessage.read(data, sensitiveValues: ['synthetic-private-key']),
      throwsA(isA<GiphyRefusal>()),
    );
  });

  test(
    'outer relation data survives but rewritten and mixed messages refuse',
    () {
      final content = Map<String, dynamic>.from(
        GiphyMessage.read(message()).toContent(),
      );
      content['m.relates_to'] = {
        'rel_type': 'm.thread',
        'event_id': r'$thread',
      };
      expect(GiphyEnvelope.read(content).message, isNotNull);
      content['formatted_body'] = '<img src="https://evil.example/">';
      expect(GiphyEnvelope.read(content).message, isNull);
      content.remove('formatted_body');
      content['body'] = 'rewritten';
      expect(GiphyEnvelope.read(content).message, isNull);
      content['body'] =
          'GIF from GIPHY\nhttps://giphy.com/gifs/greeting-AbC123';
      content['space.ourgalaxy.intergalactic.klipy'] = {};
      expect(GiphyEnvelope.read(content).message, isNull);
      expect(GiphyEnvelope.read({}).present, isFalse);
      expect(
        GiphyEnvelope.read({GiphyMessage.namespace: null}).present,
        isTrue,
      );
    },
  );

  test('media URL preserves accepted query bytes exactly', () {
    const url =
        'https://media2.giphy.com/media/AbC123/200.gif?cid=opaque%3Dvalue&rid=giphy.gif&ct=g';
    expect(GiphyPolicy.mediaUrl(url), url);
    expect(
      GiphyPolicy.mediaUrl('https://media.giphy.com/media/AbC123/200.gif'),
      'https://media.giphy.com/media/AbC123/200.gif',
    );
  });

  for (final url in [
    'http://media1.giphy.com/media/id/200.gif',
    'https://media1.giphy.com.evil.example/media/id/200.gif',
    'https://media5.giphy.com/media/id/200.gif',
    'https://media1.giphy.com:8443/media/id/200.gif',
    'https://user@media1.giphy.com/media/id/200.gif',
    'https://media1.giphy.com/avatars/id.gif',
    'https://media1.giphy.com/media/../id.gif',
    'https://media1.giphy.com/media/%2e%2e/id.gif',
    'https://media1.giphy.com/media/id.gif#fragment',
    'https://media1.giphy.com/media/id.gif?api_key=value',
    'https://media1.giphy.com/media/id.gif?cid=a&cid=b',
    'https://media1.giphy.com/media/id.gif?%63id=a',
    'https://media1.giphy.com/media/id.gif?cid=%0a',
    'https://media1.giphy.com/media/id.gif?cid=normalizes%5Fvalue',
    'https://media1.giphy.com/media/id.gif?',
  ]) {
    test('media policy refuses ${url.replaceAll('%', 'pct')}', () {
      expect(() => GiphyPolicy.mediaUrl(url), throwsA(isA<GiphyRefusal>()));
    });
  }

  test('media query bounds and sensitive exclusion inspect decoded values', () {
    final huge = List.filled(1025, 'a').join();
    expect(
      () => GiphyPolicy.mediaUrl(
        'https://media1.giphy.com/media/id.gif?cid=$huge',
      ),
      throwsA(isA<GiphyRefusal>()),
    );
    expect(
      () => GiphyPolicy.mediaUrl(
        'https://media1.giphy.com/media/id.gif?cid=synthetic%3Dprivate',
        sensitiveValues: ['synthetic=private'],
      ),
      throwsA(isA<GiphyRefusal>()),
    );
  });
}
