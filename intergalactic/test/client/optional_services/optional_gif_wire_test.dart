import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/optional_gif_wire.dart';

String wire(
  String body, {
  int status = 200,
  String extra = '',
  bool chunked = false,
}) =>
    'HTTP/1.1 $status OK\r\nContent-Type: application/json\r\n$extra'
    '${chunked ? 'Transfer-Encoding: chunked' : 'Content-Length: ${utf8.encode(body).length}'}\r\n\r\n'
    '${chunked ? '${utf8.encode(body).length.toRadixString(16)}\r\n$body\r\n0\r\n\r\n' : body}';
void main() {
  OptionalGifResponseGuard accept(String text, {int step = 1}) {
    final guard = OptionalGifResponseGuard();
    final bytes = utf8.encode(text);
    for (var i = 0; i < bytes.length; i += step) {
      guard.add(bytes.sublist(i, (i + step).clamp(0, bytes.length)));
    }
    guard.finish();
    return guard;
  }

  test('length and chunked raw guards work across every byte boundary', () {
    expect(accept(wire('{}')).status, 200);
    expect(accept(wire('{}', chunked: true)).bodyBytes, 2);
    expect(
      accept(
        wire('{}', extra: 'Retry-After: Mon, 19 Oct 2026 12:00:00 GMT\r\n'),
      ).headers['retry-after'],
      ['Mon, 19 Oct 2026 12:00:00 GMT'],
    );
  });
  test(
    'reject ambiguity, folding, unsupported coding, truncation and trailers before SDK',
    () {
      for (final text in [
        wire('{}', extra: 'Content-Length: 2\r\n'),
        wire('{}', extra: 'Content-Length: 2, 2\r\n'),
        wire('{}', extra: 'Transfer-Encoding: chunked\r\n'),
        wire('{}', extra: ' Content-Length: 2\r\n'),
        wire('{}', extra: 'Content-Encoding: gzip\r\n'),
        'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{}',
        'HTTP/1.0 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}',
        wire('{}', status: 100),
        wire('{}', status: 101),
        wire('{}').substring(0, wire('{}').length - 1),
        '${wire('{}')}x',
        'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: gzip, chunked\r\n\r\n0\r\n\r\n',
        'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n0\r\nX: y\r\n\r\n',
      ]) {
        expect(
          () => accept(text),
          throwsFormatException,
          reason: text.substring(0, text.length.clamp(0, 90)),
        );
      }
    },
  );
  test(
    'body caps are status-dependent and checked before forwarding chunks',
    () {
      expect(accept(wire('x' * 524288), step: 1024).bodyBytes, 524288);
      expect(
        () => accept(wire('x' * 524289), step: 1024),
        throwsFormatException,
      );
      expect(accept(wire('x' * 8192, status: 429), step: 1024).bodyBytes, 8192);
      expect(
        () => accept(wire('x' * 8193, status: 429), step: 1024),
        throwsFormatException,
      );
    },
  );
  test('raw field count and physical line caps at boundary', () {
    String headers(int count) => wire('{}', extra: 'X: y\r\n' * count);
    expect(accept(headers(62)).status, 200); // 2 framing/type + 62
    expect(() => accept(headers(63)), throwsFormatException);
    expect(accept(wire('{}', extra: 'X:${'a' * 8188}\r\n')).status, 200);
    expect(
      () => accept(wire('{}', extra: 'X:${'a' * 8189}\r\n')),
      throwsFormatException,
    );
  });
  test('header block and chunk-line caps include terminating CRLF', () {
    String headerBlock(int target) {
      var text =
          'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 0\r\n';
      var left = target - text.length - 2;
      while (left > 0) {
        final size = left > 8000 ? 8000 : left;
        text += 'X: ${'a' * (size - 5)}\r\n';
        left -= size;
      }
      return '$text\r\n';
    }

    expect(accept(headerBlock(32768), step: 1024).bodyBytes, 0);
    expect(() => accept(headerBlock(32769), step: 1024), throwsFormatException);
    const head =
        'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n';
    expect(accept('${head}1;${'a' * 1020}\r\nx\r\n0\r\n\r\n').bodyBytes, 1);
    expect(
      () => accept('${head}1;${'a' * 1021}\r\nx\r\n0\r\n\r\n'),
      throwsFormatException,
    );
  });
  test(
    'chunk framing charges wire ceilings independently of body and header caps',
    () {
      String framed(int target, int status) {
        const end = '0\r\n\r\n';
        var text =
            'HTTP/1.1 $status OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n';
        var left = target - text.length - end.length;
        while (left > 0) {
          var size = left > 1027 ? 1027 : left;
          if (left - size > 0 && left - size < 8) size -= 8 - (left - size);
          text += '1;${'a' * (size - 7)}\r\nx\r\n';
          left -= size;
        }
        return '$text$end';
      }

      expect(accept(framed(655360, 200), step: 4096).bodyBytes, lessThan(8192));
      expect(
        () => accept(framed(655361, 200), step: 4096),
        throwsFormatException,
      );
      expect(accept(framed(65536, 429), step: 4096).bodyBytes, lessThan(8192));
      expect(
        () => accept(framed(65537, 429), step: 4096),
        throwsFormatException,
      );
    },
  );
  test('outbound JSON, target and total header caps discriminate', () {
    String request(Uri uri, int bytes, {String accept = ''}) =>
        'POST ${uri.path} HTTP/1.1\r\nHost: ${uri.authority}\r\nContent-Type: application/json\r\nContent-Length: $bytes\r\nAccept-Encoding: identity\r\nConnection: close\r\n${accept.isEmpty ? '' : 'Accept: $accept\r\n'}\r\n${'x' * bytes}';
    void check(Uri uri, int bytes, {String accept = ''}) {
      final guard = OptionalGifRequestGuard(uri, bytes);
      guard.add(utf8.encode(request(uri, bytes, accept: accept)));
      guard.finish();
    }

    final uri = Uri.parse('https://example.test/gif');
    check(uri, 8192);
    expect(() => check(uri, 8193), throwsFormatException);
    check(Uri.parse('https://example.test/${'a' * 8191}'), 0);
    expect(
      () => check(Uri.parse('https://example.test/${'a' * 8192}'), 0),
      throwsFormatException,
    );
    final base = request(uri, 0, accept: 'x').length;
    check(uri, 0, accept: 'a' * (16384 - base + 1));
    expect(
      () => check(uri, 0, accept: 'a' * (16385 - base + 1)),
      throwsFormatException,
    );
  });
  test(
    'outbound guard rejects credentials, extra requests and caps before socket add',
    () {
      final request =
          'POST /gif HTTP/1.1\r\nHost: example.test\r\nContent-Type: application/json\r\nAccept-Encoding: identity\r\nConnection: close\r\nContent-Length: 2\r\n\r\n{}';
      final guard = OptionalGifRequestGuard(
        Uri.parse('https://example.test/gif'),
        2,
      );
      guard.add(utf8.encode(request));
      guard.finish();
      for (final header in [
        'Cookie: x=y',
        'Authorization: Bearer secret',
        'User-Agent: identity',
        'Proxy-Authorization: x',
      ]) {
        expect(
          () => OptionalGifRequestGuard(
            Uri.parse('https://example.test/gif'),
            2,
          ).add(utf8.encode(request.replaceFirst('Host:', '$header\r\nHost:'))),
          throwsFormatException,
        );
      }
      expect(() => guard.add([0]), throwsFormatException);
    },
  );
}
