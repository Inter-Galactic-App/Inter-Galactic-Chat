import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/klipy_media_loader_io.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';

void main() {
  test(
    'native transport preserves original request, disables redirects and closes its own client',
    () async {
      final client = _Client(
        _Response([
          [1, 2, 3],
        ]),
      );
      final result = await HttpOverrides.runZoned(
        () => fetchKlipyMedia('https://static1.klipy.com/public/a%20b.gif'),
        createHttpClient: (_) => client,
      );
      expect(result, [1, 2, 3]);
      expect(
        client.requested.toString(),
        'https://static1.klipy.com/public/a%20b.gif',
      );
      expect(client.request.followRedirects, isFalse);
      expect(client.autoUncompress, isFalse);
      expect(client.userAgent, isNull);
      expect(
        client.request.headers.value(HttpHeaders.acceptEncodingHeader),
        'identity',
      );
      expect(
        client.request.headers.value(HttpHeaders.cacheControlHeader),
        'no-store',
      );
      expect(client.closed, isTrue);
    },
  );

  test(
    'redirect, wrong type, encoding, oversized declaration and chunks fail closed and close client',
    () async {
      for (final response in [
        _Response([], status: 302),
        _Response([], type: 'text/html'),
        _Response([], encoding: 'gzip'),
        _Response([], length: KlipyMessage.maxMediaBytes + 1),
        _Response([List<int>.filled(262145, 0)]),
        _Response(List.generate(13, (_) => List<int>.filled(250000, 0))),
      ]) {
        final client = _Client(response);
        await expectLater(
          HttpOverrides.runZoned(
            () => fetchKlipyMedia('https://static.klipy.com/public.gif'),
            createHttpClient: (_) => client,
          ),
          throwsA(
            isA<KlipyRefusal>().having(
              (e) => e.toString(),
              'sanitized',
              isNot(contains('https:')),
            ),
          ),
        );
        expect(client.closed, isTrue);
      }
    },
  );
}

class _Client implements HttpClient {
  final _Response response;
  final request = _Request();
  Uri? requested;
  bool closed = false;
  @override
  Duration? connectionTimeout;
  @override
  bool autoUncompress = true;
  @override
  String? userAgent = 'synthetic-default-agent';
  _Client(this.response);
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requested = url;
    request.response = response;
    return request;
  }

  @override
  void close({bool force = false}) {
    closed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Headers implements HttpHeaders {
  final values = <String, String>{};
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name] = '$value';
  }

  @override
  String? value(String name) => values[name];
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request implements HttpClientRequest {
  late _Response response;
  @override
  final headers = _Headers();
  @override
  bool followRedirects = true;
  @override
  Future<HttpClientResponse> close() async => response;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  final List<List<int>> chunks;
  @override
  final int statusCode;
  @override
  final int contentLength;
  @override
  final headers = _Headers();
  _Response(
    this.chunks, {
    int status = 200,
    String type = 'image/gif',
    String? encoding,
    int length = -1,
  }) : statusCode = status,
       contentLength = length {
    headers.set(HttpHeaders.contentTypeHeader, type);
    if (encoding != null)
      headers.set(HttpHeaders.contentEncodingHeader, encoding);
  }
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.fromIterable(chunks).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
