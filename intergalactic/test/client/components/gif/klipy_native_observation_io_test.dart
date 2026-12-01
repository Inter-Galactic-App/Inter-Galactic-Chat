import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/klipy_native_observation.dart';
import 'package:intergalactic/client/components/gif/klipy_media_loader_io.dart';

void main() {
  test('maintenance has no private native QA writer', () {
    expect(currentKlipyNativeObservation, isNull);
  });
  test(
    'real IO loopback controls finalized default and forbidden headers without weakening production destinations',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final received = <bool>[];
      final userAgents = <bool>[];
      final compressionOffers = <bool>[];
      final subscription = server.listen((r) async {
        userAgents.add(r.headers.value(HttpHeaders.userAgentHeader) != null);
        compressionOffers.add(
          r.headers.value(HttpHeaders.acceptEncodingHeader)?.contains('gzip') ??
              false,
        );
        received.add(
          r.headers.value(HttpHeaders.cookieHeader) != null &&
              r.headers.value(HttpHeaders.refererHeader) != null &&
              r.headers.value(HttpHeaders.authorizationHeader) != null,
        );
        r.response.headers.contentType = ContentType('image', 'gif');
        r.response.headers.add(
          HttpHeaders.setCookieHeader,
          'synthetic-cookie=private-canary',
        );
        r.response.add([1, 2, 3]);
        await r.response.close();
      });
      final obs = KlipyNativeObservation();
      final clients = <HttpClient>[];
      try {
        for (final inject in [false, true]) {
          final c = HttpClient();
          clients.add(c);
          await HttpOverrides.runZoned(
            () => fetchKlipyMedia(
              'https://static.klipy.com/public.gif',
              nativeObservation: obs,
            ),
            createHttpClient: (_) => _Loopback(c, server.port, inject),
          );
        }
        final row = (obs.snapshot()['rows'] as List).single as Map;
        expect(
          row['expectedDestination'],
          isFalse,
          reason:
              'actual loopback destination differs from admitted original input',
        );
        expect(received, [false, true]);
        expect(userAgents, [false, true]);
        expect(compressionOffers, [false, false]);
        for (final key in [
          'cookiePresent',
          'refererPresent',
          'authorizationPresent',
          'userAgentPresent',
          'setCookiePresent',
        ]) {
          expect(row[key], isTrue);
        }
        expect(row['closed'], 2);
        expect(
          row['mediaQueryAbsent'],
          isFalse,
          reason: 'one actual rerouted request carries a synthetic query',
        );
        expect(row['bytes'], 6);
        expect(jsonEncode(obs.snapshot()), isNot(contains('private-canary')));
      } finally {
        for (final c in clients) {
          c.close(force: true);
        }
        await subscription.cancel();
        await server.close(force: true);
      }
    },
  );

}

class _Loopback implements HttpClient {
  final HttpClient inner;
  final int port;
  final bool inject;
  _Loopback(this.inner, this.port, this.inject);
  @override
  set connectionTimeout(Duration? value) {
    inner.connectionTimeout = value;
  }

  @override
  set autoUncompress(bool value) {
    inner.autoUncompress = value;
  }

  @override
  set userAgent(String? value) {
    inner.userAgent = value;
  }

  @override
  Future<HttpClientRequest> getUrl(Uri _) async {
    final r = await inner.getUrl(
      Uri.parse(
        'http://127.0.0.1:$port/control${inject ? '?key=private-canary' : ''}',
      ),
    );
    if (inject) {
      r.cookies.add(Cookie('synthetic', 'private-canary'));
      r.headers.set(HttpHeaders.refererHeader, 'synthetic');
      r.headers.set(HttpHeaders.authorizationHeader, 'synthetic');
      r.headers.set(HttpHeaders.userAgentHeader, 'synthetic-test-agent');
    }
    return r;
  }

  @override
  void close({bool force = false}) {
    inner.close(force: force);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}
