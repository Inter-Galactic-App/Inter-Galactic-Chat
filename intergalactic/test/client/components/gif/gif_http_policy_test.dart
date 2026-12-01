import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/gif_http_policy.dart';

void main() {
  Uri klipy({
    String host = 'api.klipy.com',
    String path = '/v2/search',
    Map<String, String> extra = const {},
  }) => Uri.https(host, path, {
    'key': 'SYNTHETIC_PUBLIC_KEY',
    'q': 'hello?',
    'limit': '24',
    'media_filter': 'gif,mediumgif,tinygif,nanogif',
    ...extra,
  });
  test('compiled API destinations admit only the selected provider path', () {
    expect(GifHttpPolicy.klipyApi.allows(klipy()), isTrue);
    expect(
      GifHttpPolicy.klipyApi.allows(klipy(host: 'attacker.example')),
      isFalse,
    );
    expect(GifHttpPolicy.klipyApi.allows(klipy(path: '/v1/admin')), isFalse);
    expect(GifHttpPolicy.giphyApi.allows(klipy()), isFalse);
    expect(
      GifHttpPolicy.klipyApi.allows(klipy(extra: {'authorization': 'secret'})),
      isFalse,
    );
    expect(
      GifHttpPolicy.klipyApi.allows(klipy(extra: {'limit': '25'})),
      isFalse,
    );
    expect(
      GifHttpPolicy.klipyApi.allows(klipy(extra: {'q': 'x' * 257})),
      isFalse,
    );
  });
  test('API key query locations cannot be copied to media or reporting', () {
    for (final policy in [
      GifHttpPolicy.klipyMedia,
      GifHttpPolicy.giphyMedia,
      GifHttpPolicy.giphyAnalytics,
    ]) {
      expect(policy.allows(klipy()), isFalse);
    }
    expect(
      GifHttpPolicy.giphyMedia.allows(
        Uri.parse(
          'https://media1.giphy.com/media/AbC/giphy.gif?api_key=SYNTHETIC_PUBLIC_KEY',
        ),
      ),
      isFalse,
    );
    expect(
      GifHttpPolicy.klipyMedia.allows(
        Uri.parse(
          'https://static.klipy.com/media.gif?key=SYNTHETIC_PUBLIC_KEY',
        ),
      ),
      isFalse,
    );
  });
  test('GIPHY get-by-ID has no search or provider redirect parameters', () {
    expect(
      GifHttpPolicy.giphyApi.allows(
        Uri.https('api.giphy.com', '/v1/gifs/AbC123', {
          'api_key': 'SYNTHETIC_PUBLIC_KEY',
        }),
      ),
      isTrue,
    );
    expect(
      GifHttpPolicy.giphyApi.allows(
        Uri.https('api.giphy.com', '/v1/gifs/AbC123', {
          'api_key': 'SYNTHETIC_PUBLIC_KEY',
          'q': 'a',
        }),
      ),
      isFalse,
    );
    expect(
      GifHttpPolicy.giphyApi.allows(
        Uri.parse(
          'https://api.giphy.com/v1/gifs/search?api_key=a&api_key=b&q=a&limit=24',
        ),
      ),
      isFalse,
    );
    expect(
      GifHttpPolicy.giphyApi.allows(
        Uri.parse(
          'https://api.giphy.com/v1/gifs/search?api%5fkey=a&api_key=b&q=a&limit=24',
        ),
      ),
      isFalse,
    );
    expect(
      GifHttpPolicy.giphyApi.allows(
        Uri.parse(
          'https://api.giphy.com/v1/gifs/search?api%255fkey=a&q=a&limit=24',
        ),
      ),
      isFalse,
    );
  });
  test('provider media policies stay separate and preserve admitted queries', () {
    const original =
        'https://media1.giphy.com/media/AbC/giphy.gif?cid=opaque&rid=giphy.gif&ct=g';
    final uri = Uri.parse(original);
    expect(GifHttpPolicy.giphyMedia.allows(uri), isTrue);
    expect(uri.toString(), original);
    expect(GifHttpPolicy.klipyMedia.allows(uri), isFalse);
    for (final suffix in [
      '?unknown=x',
      '?cid=a&cid=b',
      '?cid=%0A',
      '?cid=${'a' * 1025}',
    ]) {
      expect(
        GifHttpPolicy.giphyMedia.allows(
          Uri.parse('https://media1.giphy.com/media/AbC/giphy.gif$suffix'),
        ),
        isFalse,
      );
    }
    expect(
      GifHttpPolicy.giphyMedia.allows(
        Uri.parse('https://media1.giphy.com:444/media/AbC/giphy.gif'),
      ),
      isFalse,
    );
    expect(
      GifHttpPolicy.giphyMedia.allows(
        Uri.parse('https://media1.giphy.com.evil.example/media/AbC/giphy.gif'),
      ),
      isFalse,
    );
  });
  test('analytics is a bounded exact account-registration request', () {
    Uri analytics([Map<String, String> extra = const {}]) =>
        Uri.https('giphy-analytics.giphy.com', '/v2/pingback_simple', {
          'analytics_response_payload': 'opaque',
          'action_type': 'SENT',
          'customer_id': 'abcdefghijklmnopqrstuv',
          'ts': '1700000000000',
          ...extra,
        });
    expect(GifHttpPolicy.giphyAnalytics.allows(analytics()), isTrue);
    for (final value in [
      {'customer_id': '@alice:example.org'},
      {'action_type': 'DELETE'},
      {'ts': '-1'},
      {'analytics_response_payload': 'x' * 4097},
      {'api_key': 'synthetic'},
    ]) {
      expect(GifHttpPolicy.giphyAnalytics.allows(analytics(value)), isFalse);
    }
  });
  test(
    'legacy relay policy is pinned to its explicit base and never accepts keys',
    () {
      final endpoint = Uri.parse('https://relay.example/api/gif');
      final policy = GifHttpPolicy.legacyRelay(endpoint);
      Uri search(
        String host,
        String path, [
        Map<String, String> extra = const {},
      ]) => Uri.https(host, path, {
        'q': 'hello',
        'limit': '24',
        'media_filter': 'tinygif,nanogif,mediumgif,gif,webp',
        ...extra,
      });
      expect(policy.allows(search('relay.example', '/api/gif/search')), isTrue);
      expect(
        policy.allows(search('another.example', '/api/gif/search')),
        isFalse,
      );
      expect(policy.allows(search('relay.example', '/search')), isFalse);
      expect(
        policy.allows(
          search('relay.example', '/api/gif/search', {'key': 'synthetic'}),
        ),
        isFalse,
      );
      final media = GifHttpPolicy.legacyRelay(endpoint, media: true);
      expect(
        media.allows(Uri.parse('https://relay.example/api/gif/media/a.gif')),
        isTrue,
      );
      expect(
        media.allows(
          Uri.parse('https://relay.example/api/gif/media/a.gif?key=x'),
        ),
        isFalse,
      );
      expect(
        media.allows(Uri.parse('https://relay.example/other/a.gif')),
        isFalse,
      );
    },
  );
  test(
    'bounds and diagnostics do not include credential or response bytes',
    () {
      expect(GifHttpPolicy.giphyApi.bodyLimit, 524288);
      expect(GifHttpPolicy.giphyMedia.bodyLimit, 3000000);
      expect(GifHttpPolicy.giphyAnalytics.bodyLimit, 1024);
      expect(GifHttpPolicy.giphyMedia.budget, const Duration(seconds: 20));
      expect(
        GifHttpReply(403, [1, 2, 3]).toString(),
        'GifHttpReply(statusCode: 403)',
      );
    },
  );
  test(
    'versioned relay is exact-endpoint POST with a closed anonymous JSON body',
    () {
      final endpoint = Uri.parse('https://relay.example/ig/v2/search');
      final policy = GifHttpPolicy.relayV2(endpoint);
      List<int> body([Map<String, Object?> extra = const {}]) => utf8.encode(
        jsonEncode({
          'version': 2,
          'query': 'hello',
          'limit': 24,
          'cursor': null,
          ...extra,
        }),
      );
      expect(policy.isPost, isTrue);
      expect(policy.allows(endpoint), isTrue);
      expect(policy.allows(Uri.parse('https://relay.example/other')), isFalse);
      expect(
        policy.allows(
          Uri.parse('https://relay.example/ig/v2/search?key=synthetic'),
        ),
        isFalse,
      );
      expect(policy.allowsPostBody(body()), isTrue);
      for (final value in [
        {'version': 1},
        {'key': 'synthetic'},
        {'upstream': 'https://evil.example/'},
        {'query': ' '},
        {'query': ' leading'},
        {'query': 'x' * 257},
        {'limit': 25},
        {'cursor': 'x' * 513},
      ]) {
        expect(policy.allowsPostBody(body(value)), isFalse);
      }
      expect(
        policy.allowsPostBody(utf8.encode('{"version":2,"version":2}')),
        isFalse,
      );
      expect(policy.allowsPostBody(List.filled(8193, 32)), isFalse);
      expect(GifHttpPolicy.giphyApi.allowsPostBody(body()), isFalse);
    },
  );
  test('relay share is a separate exact same-origin bounded report policy', () {
    final search = Uri.parse('https://relay.example/ig/v2/search');
    final reporting = Uri.parse('https://relay.example/explicit/report');
    final policy = GifHttpPolicy.relayShare(
      searchEndpoint: search,
      reportingEndpoint: reporting,
    );
    List<int> body([Map<String, Object?> extra = const {}]) => utf8.encode(
      jsonEncode({
        'version': 1,
        'report_id': 'abcdefghijklmnopqrstuv',
        'id': 'immutable-gif-id',
        'query': '  original? ',
        ...extra,
      }),
    );
    expect(policy.isPost, isTrue);
    expect(policy.allows(reporting), isTrue);
    expect(policy.allows(search), isFalse);
    expect(
      policy.allows(Uri.parse('https://relay.example/guessed/report')),
      isFalse,
    );
    expect(
      () => GifHttpPolicy.relayShare(
        searchEndpoint: search,
        reportingEndpoint: Uri.parse('https://other.example/report'),
      ),
      throwsFormatException,
    );
    expect(
      () => GifHttpPolicy.relayShare(
        searchEndpoint: search,
        reportingEndpoint: Uri.parse(
          'https://relay.example/report?key=synthetic',
        ),
      ),
      throwsFormatException,
    );
    expect(policy.allowsPostBody(body()), isTrue);
    expect(policy.allowsPostBody(body({'query': ''})), isTrue);
    for (final value in [
      {'version': 2},
      {'report_id': 'short'},
      {'report_id': '@alice:example.org'},
      {'id': ''},
      {'id': 'x' * 257},
      {'query': 'x' * 257},
      {'query': '\n'},
      {'api_key': 'synthetic'},
      {'event_id': 'synthetic-event'},
      {'upstream': 'https://elsewhere.example/'},
    ]) {
      expect(policy.allowsPostBody(body(value)), isFalse);
    }
    expect(policy.bodyLimit, 1024);
    expect(policy.errorLimit, 1024);
    expect(policy.budget, const Duration(seconds: 10));
    expect(policy.successMime, 'application/json');
  });
  test(
    'versioned relay media uses returned same-origin path without legacy rewriting',
    () {
      final policy = GifHttpPolicy.relayV2Media(
        Uri.parse('https://relay.example/search'),
      );
      final returned = Uri.parse(
        'https://relay.example/ig/v1/gif-media/opaque-token',
      );
      expect(policy.isPost, isFalse);
      expect(policy.isMedia, isTrue);
      expect(policy.allows(returned), isTrue);
      expect(
        returned.toString(),
        'https://relay.example/ig/v1/gif-media/opaque-token',
      );
      for (final value in [
        'https://elsewhere.example/ig/v1/gif-media/opaque-token',
        'https://relay.example/ig/v1/gif-media/token?key=synthetic',
        'https://relay.example/ig/v1/gif-media/token#fragment',
        'http://relay.example/ig/v1/gif-media/token',
        'https://user@relay.example/ig/v1/gif-media/token',
        'https://relay.example/ig/v1/gif-media/%252e%252e/token',
      ]) {
        expect(policy.allows(Uri.parse(value)), isFalse);
      }
      expect(policy.bodyLimit, 3000000);
      expect(policy.successMime, 'image/gif');
      expect(policy.budget, const Duration(seconds: 20));
    },
  );
}
