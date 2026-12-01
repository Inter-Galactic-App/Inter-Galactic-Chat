import 'dart:convert';
export 'optional_service_transport_stub.dart'
    if (dart.library.io) 'optional_service_transport_io.dart';

typedef OptionalServiceDiscoveryMetadata = ({
  Map<String, dynamic> authority,
  Map<String, dynamic> manifest,
});

enum OptionalMetadataStatus { valid, absent, transient, invalid }

/// Only bounded, non-secret cache evidence crosses the transport boundary.
/// Monotonic timestamps are isolate-local and never restored from disk.
class OptionalMetadataResponse {
  OptionalMetadataResponse(
    this.status, {
    Map<String, dynamic>? body,
    this.cacheControl,
    this.age,
    this.retryAfter,
    this.statusCode,
    Duration? receivedAt,
  }) : body = body == null ? null : Map.unmodifiable(body),
       receivedAt = receivedAt ?? optionalServiceElapsed();
  final OptionalMetadataStatus status;
  final Map<String, dynamic>? body;
  final String? cacheControl;
  final String? age;
  final String? retryAfter;
  final int? statusCode;
  final Duration receivedAt;
}

final _optionalServiceClock = Stopwatch()..start();
Duration optionalServiceElapsed() => _optionalServiceClock.elapsed;

typedef OptionalDiscoveryResponse = ({
  OptionalMetadataResponse authority,
  OptionalMetadataResponse? manifest,
});

/// Strict, finite metadata parsing. No synchronous timeout claims are made.
Map<String, dynamic>? parseOptionalServiceMetadata(List<int> bytes) {
  if (bytes.length > 65536) return null;
  try {
    final text = utf8.decode(bytes, allowMalformed: false);
    final scan = _JsonScan(text);
    scan.value(0);
    scan.space();
    if (scan.i != text.length) return null;
    final decoded = jsonDecode(text);
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}

class _JsonScan {
  static final _hexEscape = RegExp(r'^[0-9a-fA-F]{4}$');
  static final _number = RegExp(
    r'-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?',
  );
  _JsonScan(this.text);
  final String text;
  int i = 0;
  Never bad() => throw const FormatException('Invalid metadata');
  void space() {
    while (i < text.length &&
        const [32, 9, 10, 13].contains(text.codeUnitAt(i))) {
      i++;
    }
  }

  bool take(String c) {
    space();
    if (i < text.length && text[i] == c) {
      i++;
      return true;
    }
    return false;
  }

  String string() {
    space();
    final start = i;
    if (i >= text.length || text[i++] != '"') bad();
    while (i < text.length) {
      final c = text.codeUnitAt(i++);
      if (c == 34) return jsonDecode(text.substring(start, i)) as String;
      if (c < 32) bad();
      if (c == 92) {
        if (i >= text.length) bad();
        final escaped = text[i++];
        if (escaped == 'u') {
          if (i + 4 > text.length ||
              !_hexEscape.hasMatch(text.substring(i, i + 4)))
            bad();
          i += 4;
        } else if (!'"\\/bfnrt'.contains(escaped)) {
          bad();
        }
      }
    }
    bad();
  }

  void value(int depth) {
    space();
    if (i >= text.length) bad();
    if (text[i] == '{' || text[i] == '[') {
      if (depth >= 8) bad();
      final object = text[i++] == '{';
      final end = object ? '}' : ']';
      final keys = <String>{};
      if (take(end)) return;
      do {
        if (object) {
          if (!keys.add(string()) || !take(':')) bad();
        }
        value(depth + 1);
        if (take(end)) return;
      } while (take(','));
      bad();
    }
    if (text[i] == '"') {
      string();
      return;
    }
    for (final literal in ['true', 'false', 'null']) {
      if (text.startsWith(literal, i)) {
        i += literal.length;
        return;
      }
    }
    final match = _number.matchAsPrefix(text, i);
    if (match == null) bad();
    i = match.end;
  }
}
