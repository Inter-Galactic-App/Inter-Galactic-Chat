import 'dart:convert';

Map<String, dynamic> parseOptionalGifJson(List<int> bytes) {
  try {
    if (bytes.length > 524288 ||
        bytes.length >= 3 &&
            bytes[0] == 239 &&
            bytes[1] == 187 &&
            bytes[2] == 191)
      _bad();
    final scan = _GifJson(utf8.decode(bytes, allowMalformed: false));
    final value = scan.value(0);
    scan.space();
    if (scan.i != scan.text.length || value is! Map<String, dynamic>) _bad();
    return value;
  } catch (_) {
    _bad();
  }
}

Never _bad() => throw const FormatException('Invalid GIF JSON');

class _GifJson {
  _GifJson(this.text);
  final String text;
  int i = 0, nodes = 0;
  static final _number = RegExp(
    r'-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?',
  );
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
    if (i >= text.length || text[i++] != '"') _bad();
    final out = StringBuffer();
    var bytes = 0;
    void add(int scalar) {
      if (scalar <= 0x7f) {
        bytes += 1;
      } else if (scalar <= 0x7ff) {
        bytes += 2;
      } else if (scalar <= 0xffff) {
        bytes += 3;
      } else {
        bytes += 4;
      }
      if (bytes > 65536) _bad();
      out.writeCharCode(scalar);
    }

    int hex() {
      if (i + 4 > text.length) _bad();
      final token = text.substring(i, i + 4);
      if (!RegExp(r'^[0-9a-fA-F]{4}$').hasMatch(token)) _bad();
      i += 4;
      return int.parse(token, radix: 16);
    }

    while (i < text.length) {
      var c = text.codeUnitAt(i++);
      if (c == 34) return out.toString();
      if (c < 32) _bad();
      if (c == 92) {
        if (i == text.length) _bad();
        final escaped = text[i++];
        if (escaped == 'u') {
          c = hex();
          if (c >= 0xd800 && c <= 0xdbff) {
            if (!text.startsWith(r'\u', i)) _bad();
            i += 2;
            final low = hex();
            if (low < 0xdc00 || low > 0xdfff) _bad();
            c = 0x10000 + ((c - 0xd800) << 10) + low - 0xdc00;
          } else if (c >= 0xdc00 && c <= 0xdfff) {
            _bad();
          }
        } else {
          c = switch (escaped) {
            '"' => 34,
            r'\' => 92,
            '/' => 47,
            'b' => 8,
            'f' => 12,
            'n' => 10,
            'r' => 13,
            't' => 9,
            _ => _bad(),
          };
        }
      } else if (c >= 0xd800 && c <= 0xdbff) {
        if (i == text.length) _bad();
        final low = text.codeUnitAt(i++);
        if (low < 0xdc00 || low > 0xdfff) _bad();
        c = 0x10000 + ((c - 0xd800) << 10) + low - 0xdc00;
      } else if (c >= 0xdc00 && c <= 0xdfff) {
        _bad();
      }
      add(c);
    }
    _bad();
  }

  Object? value(int depth) {
    if (++nodes > 4096 || depth >= 8) _bad();
    space();
    if (i == text.length) _bad();
    if (text[i] == '{' || text[i] == '[') {
      final object = text[i++] == '{';
      final end = object ? '}' : ']';
      final map = <String, dynamic>{};
      final list = <Object?>[];
      if (take(end)) return object ? map : list;
      do {
        if (object) {
          final key = string();
          if (map.containsKey(key) || !take(':')) _bad();
          map[key] = value(depth + 1);
        } else {
          list.add(value(depth + 1));
        }
        if (take(end)) return object ? map : list;
      } while (take(','));
      _bad();
    }
    if (text[i] == '"') return string();
    for (final entry in const {
      'true': true,
      'false': false,
      'null': null,
    }.entries) {
      if (text.startsWith(entry.key, i)) {
        i += entry.key.length;
        return entry.value;
      }
    }
    final start = i;
    while (i < text.length && '-+0123456789.eE'.contains(text[i])) {
      if (++i - start > 64) _bad();
    }
    final token = text.substring(start, i);
    final match = _number.matchAsPrefix(token);
    if (match == null || match.end != token.length) _bad();
    final number = num.tryParse(token);
    if (number == null || !number.isFinite) _bad();
    return number;
  }
}
