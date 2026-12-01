import 'dart:convert';

Never _bad() => throw const FormatException('Invalid GIF HTTP');
final _token = RegExp(r"^[!#$%&'*+.^_`|~0-9a-zA-Z-]+$");

class _Headers {
  _Headers(this.maximum, this.fields, this.lineMaximum);
  final int maximum, fields, lineMaximum;
  final lines = <String>[];
  final _line = <int>[];
  int bytes = 0;
  bool _cr = false;
  bool add(int byte) {
    if (++bytes > maximum) _bad();
    if (_cr) {
      if (byte != 10) _bad();
      _cr = false;
      if (_line.isEmpty) return true;
      if (lines.length > fields) _bad();
      lines.add(latin1.decode(_line));
      _line.clear();
    } else if (byte == 13) {
      _cr = true;
    } else {
      if (byte == 10 ||
          _line.length >= lineMaximum - 2 ||
          byte < 32 && byte != 9 ||
          byte == 127)
        _bad();
      _line.add(byte);
    }
    return false;
  }

  Map<String, List<String>> values() {
    if (lines.isEmpty || lines.length - 1 > fields) _bad();
    final result = <String, List<String>>{};
    for (final line in lines.skip(1)) {
      final colon = line.indexOf(':');
      if (colon <= 0 || !_token.hasMatch(line.substring(0, colon))) _bad();
      final name = line.substring(0, colon).toLowerCase();
      (result[name] ??= []).add(line.substring(colon + 1).trim());
    }
    return result;
  }
}

enum _Phase {
  headers,
  fixed,
  chunkLine,
  chunkBytes,
  chunkCr,
  chunkLf,
  lastCr,
  lastLf,
  done,
}

/// A policy observer before SDK normalization/dechunking. Original bytes, not a
/// reconstructed response, are forwarded to HttpClient; it remains HTTP owner.
class OptionalGifResponseGuard {
  OptionalGifResponseGuard({
    this.successBodyLimit = 524288,
    this.errorBodyLimit = 8192,
    this.successMime = 'application/json',
  }) {
    if (successBodyLimit < 0 ||
        successBodyLimit > 3000000 ||
        errorBodyLimit < 0 ||
        errorBodyLimit > 8192 ||
        !const {'application/json', 'image/gif', null}.contains(successMime))
      _bad();
  }
  final int successBodyLimit, errorBodyLimit;
  final String? successMime;
  final _head = _Headers(32768, 64, 8192);
  final _chunkLine = <int>[];
  _Phase _phase = _Phase.headers;
  int _wire = 0, _left = 0, _body = 0;
  bool _chunkCr = false;
  int? _status;
  Map<String, List<String>> _headers = {};
  int? get status => _status;
  int get bodyBytes => _body;
  Map<String, List<String>> get headers => Map.unmodifiable(
    _headers.map(
      (key, value) => MapEntry(key, List<String>.unmodifiable(value)),
    ),
  );
  int get _bodyLimit => _status == 200 ? successBodyLimit : errorBodyLimit;
  int get _wireLimit =>
      _status == null || _status == 200 ? successBodyLimit + 131072 : 65536;
  void add(List<int> bytes) {
    if (_wire + bytes.length > _wireLimit) _bad();
    _wire += bytes.length;
    for (final byte in bytes) {
      switch (_phase) {
        case _Phase.headers:
          if (_head.add(byte)) _readHeaders();
        case _Phase.fixed:
          if (++_body > _bodyLimit) _bad();
          if (--_left == 0) _phase = _Phase.done;
        case _Phase.chunkLine:
          if (_chunkCr) {
            if (byte != 10) _bad();
            _chunkCr = false;
            final line = latin1.decode(_chunkLine);
            _chunkLine.clear();
            final extension = line.indexOf(';');
            final size = extension < 0 ? line : line.substring(0, extension);
            if (!RegExp(r'^[0-9a-fA-F]{1,16}$').hasMatch(size)) _bad();
            final parsed = int.tryParse(size, radix: 16);
            if (parsed == null || parsed < 0 || parsed > _bodyLimit - _body)
              _bad();
            _left = parsed;
            _phase = parsed == 0 ? _Phase.lastCr : _Phase.chunkBytes;
          } else if (byte == 13) {
            _chunkCr = true;
          } else {
            if (_chunkLine.length >= 1022 ||
                byte < 32 && byte != 9 ||
                byte == 127)
              _bad();
            _chunkLine.add(byte);
          }
        case _Phase.chunkBytes:
          if (++_body > _bodyLimit) _bad();
          if (--_left == 0) _phase = _Phase.chunkCr;
        case _Phase.chunkCr:
          if (byte != 13) _bad();
          _phase = _Phase.chunkLf;
        case _Phase.chunkLf:
          if (byte != 10) _bad();
          _phase = _Phase.chunkLine;
        case _Phase.lastCr:
          if (byte != 13) _bad();
          _phase = _Phase.lastLf;
        case _Phase.lastLf:
          if (byte != 10) _bad();
          _phase = _Phase.done;
        case _Phase.done:
          _bad();
      }
    }
    if (_wire > _wireLimit) _bad();
  }

  void _readHeaders() {
    final match = RegExp(
      r'^HTTP/1\.1 ([0-9]{3}) [\x20-\x7e]*$',
    ).firstMatch(_head.lines.first);
    if (match == null) _bad();
    _status = int.parse(match[1]!);
    if (_status! < 200 || _status! > 599) _bad();
    _headers = _head.values();
    if (_headers.containsKey('upgrade') || _headers.containsKey('trailer'))
      _bad();
    final encoding = _headers['content-encoding'];
    if (encoding != null &&
        (encoding.length != 1 || encoding.single.toLowerCase() != 'identity'))
      _bad();
    if (_status == 200 && successMime != null) {
      final type = _headers['content-type'];
      if (type == null ||
          type.length != 1 ||
          !RegExp(
            successMime == 'image/gif'
                ? r'^image/gif$'
                : r'^application/json(?:\s*;\s*charset\s*=\s*(?:utf-8|"utf-8"))?$',
            caseSensitive: false,
          ).hasMatch(type.single))
        _bad();
    }
    final transfer = _headers['transfer-encoding'];
    final length = _headers['content-length'];
    if (transfer != null) {
      if (length != null ||
          transfer.length != 1 ||
          transfer.single.toLowerCase() != 'chunked')
        _bad();
      _phase = _Phase.chunkLine;
    } else {
      if (length == null ||
          length.length != 1 ||
          !RegExp(r'^[0-9]{1,16}$').hasMatch(length.single))
        _bad();
      final parsed = int.tryParse(length.single);
      if (parsed == null || parsed > _bodyLimit) _bad();
      _left = parsed;
      _phase = parsed == 0 ? _Phase.done : _Phase.fixed;
    }
  }

  void finish() {
    if (_phase != _Phase.done) _bad();
  }
}

/// Checks the actual SDK-generated request before forwarding each socket write.
class OptionalGifRequestGuard {
  OptionalGifRequestGuard(this.endpoint, this.bodyLength) : _method = 'POST' {
    if (bodyLength < 0 || bodyLength > 8192) _bad();
  }
  OptionalGifRequestGuard.get(this.endpoint) : bodyLength = 0, _method = 'GET';
  final Uri endpoint;
  final int bodyLength;
  final String _method;
  final _head = _Headers(16384, 32, 16384);
  int _wire = 0, _body = 0;
  bool _headersDone = false;
  bool get isComplete => _headersDone && _body == bodyLength;
  void add(List<int> bytes) {
    if (_wire + bytes.length > 32768) _bad();
    _wire += bytes.length;
    for (final byte in bytes) {
      if (!_headersDone) {
        if (!_head.add(byte)) continue;
        final target =
            '${endpoint.path.isEmpty ? '/' : endpoint.path}${endpoint.hasQuery ? '?${endpoint.query}' : ''}';
        if (utf8.encode(target).length > 8192 ||
            _head.lines.first != '$_method $target HTTP/1.1')
          _bad();
        final headers = _head.values();
        const allowed = {
          'host',
          'content-type',
          'content-length',
          'accept',
          'accept-encoding',
          'connection',
        };
        if (headers.keys.any((key) => !allowed.contains(key)) ||
            headers.values.any((v) => v.length != 1))
          _bad();
        final authority = endpoint.authority;
        final actualAuthority = headers['host']?.single.toLowerCase();
        final authorityMatches =
            actualAuthority == authority.toLowerCase() ||
            (_method == 'GET' &&
                endpoint.port == 443 &&
                actualAuthority == endpoint.host.toLowerCase());
        if (!authorityMatches ||
            (_method == 'POST' &&
                (headers['content-length']?.single != '$bodyLength' ||
                    headers['content-type']?.single.toLowerCase() !=
                        'application/json')) ||
            (_method == 'GET' &&
                (headers.containsKey('content-type') ||
                    headers.containsKey('content-length') &&
                        headers['content-length']?.single != '0')) ||
            headers['accept-encoding']?.single.toLowerCase() != 'identity' ||
            headers['connection']?.single.toLowerCase() != 'close')
          _bad();
        _headersDone = true;
      } else if (++_body > bodyLength) {
        _bad();
      }
    }
  }

  void finish() {
    if (!_headersDone || _body != bodyLength) _bad();
  }
}
