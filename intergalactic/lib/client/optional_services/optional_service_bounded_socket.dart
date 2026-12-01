import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'optional_service_operation.dart';
import 'optional_gif_wire.dart';

/// Bounds decrypted wire bytes BEFORE the SDK HTTP parser. Retains TLS identity.
class OptionalServiceBoundedSocket extends Stream<Uint8List>
    implements SecureSocket {
  OptionalServiceBoundedSocket(this._socket, this._operation);
  OptionalServiceBoundedSocket.gif(
    this._socket,
    this._operation, {
    required Uri endpoint,
    required int bodyLength,
    int successBodyLimit = 524288,
    int errorBodyLimit = 8192,
    String? successMime = 'application/json',
  }) {
    _response = OptionalGifResponseGuard(
      successBodyLimit: successBodyLimit,
      errorBodyLimit: errorBodyLimit,
      successMime: successMime,
    );
    _request = OptionalGifRequestGuard(endpoint, bodyLength);
  }
  OptionalServiceBoundedSocket.gifGet(
    this._socket,
    this._operation, {
    required Uri endpoint,
    required int successBodyLimit,
    required int errorBodyLimit,
    required String? successMime,
  }) {
    _response = OptionalGifResponseGuard(
      successBodyLimit: successBodyLimit,
      errorBodyLimit: errorBodyLimit,
      successMime: successMime,
    );
    _request = OptionalGifRequestGuard.get(endpoint);
  }
  final SecureSocket _socket;
  final OptionalServiceOperation _operation;
  int _wire = 0, _header = 0, _ending = 0;
  bool _headerDone = false;
  OptionalGifResponseGuard? _response;
  OptionalGifRequestGuard? _request;
  final _outbound = <int>[];
  StreamSubscription<Uint8List>? _input;
  bool policyRejected = false;
  void finishGif() => _response!.finish();
  Map<String, List<String>> get gifHeaders => _response!.headers;
  Future<void> get gifSettled async {
    try {
      await _input?.cancel();
    } catch (_) {}
    // destroy() stops native reads/writes but does not close an already-flushed
    // IOSink. Its done future can remain pending until close() is requested.
    // Join both real closures; never replace either with a timeout/completer.
    try {
      await _socket.close();
    } catch (_) {}
    try {
      await _socket.done;
    } catch (_) {}
  }

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final bounded = _socket.transform(
      StreamTransformer<Uint8List, Uint8List>.fromHandlers(
        handleData: (bytes, sink) {
          try {
            _operation.check();
            if (_response case final guard?) {
              guard.add(bytes);
              sink.add(bytes);
              return;
            }
            // Do not forward any overflowing chunk, including its valid prefix.
            if (_wire + bytes.length > 131072)
              throw const OptionalServiceUnavailable();
            for (final byte in bytes) {
              if (_headerDone) break;
              _header++;
              if (_header > 32768) throw const OptionalServiceUnavailable();
              const delimiter = [13, 10, 13, 10];
              _ending = byte == delimiter[_ending]
                  ? _ending + 1
                  : (byte == 13 ? 1 : 0);
              if (_ending == 4) _headerDone = true;
            }
            _wire += bytes.length;
            sink.add(bytes);
          } catch (_) {
            policyRejected = true;
            if (_response == null) _operation.cancel();
            destroy();
            // The pinned SDK rethrows arbitrary stream error types. Use its
            // supported socket error boundary, without URL or payload details.
            sink.addError(
              const SocketException('Optional service unavailable'),
            );
          }
        },
      ),
    );
    final subscription = bounded.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
    _input = subscription;
    return subscription;
  }

  @override
  X509Certificate? get peerCertificate => _socket.peerCertificate;
  @override
  String? get selectedProtocol => _socket.selectedProtocol;
  @override
  void renegotiate({
    bool useSessionCache = true,
    bool requestClientCertificate = false,
    bool requireClientCertificate = false,
  }) {} // SDK contract: no-op.
  @override
  InternetAddress get address => _socket.address;
  @override
  InternetAddress get remoteAddress => _socket.remoteAddress;
  @override
  int get port => _socket.port;
  @override
  int get remotePort => _socket.remotePort;
  @override
  Encoding get encoding => _socket.encoding;
  @override
  set encoding(Encoding value) => _socket.encoding = value;
  @override
  void destroy() {
    _socket.destroy();
  }

  @override
  bool setOption(SocketOption option, bool enabled) =>
      _socket.setOption(option, enabled);
  @override
  Uint8List getRawOption(RawSocketOption option) =>
      _socket.getRawOption(option);
  @override
  void setRawOption(RawSocketOption option) => _socket.setRawOption(option);
  @override
  void add(List<int> data) {
    _operation.check();
    final guard = _request;
    if (guard == null) {
      _socket.add(data);
      return;
    }
    try {
      guard.add(data);
      // No SDK-generated header prefix leaves before the complete request
      // passes the credential/framing/byte policy (including its body length).
      _outbound.addAll(data);
      if (guard.isComplete) {
        guard.finish();
        _socket.add(Uint8List.fromList(_outbound));
        _outbound.clear();
      }
    } catch (_) {
      policyRejected = true;
      destroy();
      rethrow;
    }
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _socket.addError(error, stackTrace);
  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    if (_request == null) {
      await _socket.addStream(stream);
      return;
    }
    await for (final bytes in stream) {
      add(bytes);
    }
  }

  @override
  void write(Object? object) {
    if (_request == null) {
      _socket.write(object);
      return;
    }
    add(encoding.encode('$object'));
  }

  @override
  void writeAll(Iterable objects, [String separator = '']) => _request == null
      ? _socket.writeAll(objects, separator)
      : write(objects.join(separator));
  @override
  void writeCharCode(int charCode) => _request == null
      ? _socket.writeCharCode(charCode)
      : write(String.fromCharCode(charCode));
  @override
  void writeln([Object? object = '']) =>
      _request == null ? _socket.writeln(object) : write('$object\n');
  @override
  Future<void> flush() => _socket.flush();
  @override
  Future<dynamic> close() => _socket.close();
  @override
  Future<dynamic> get done => _socket.done;
}
