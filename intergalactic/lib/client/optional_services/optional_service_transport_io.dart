import 'dart:async';
import 'dart:io';
import '../components/gif/gif_http_policy.dart';
export '../components/gif/gif_http_policy.dart';
import 'optional_preview_protocol.dart';
import 'optional_service_address_policy.dart';
import 'optional_service_bounded_socket.dart';
import 'optional_service_operation.dart';
import 'optional_service_runtime.dart';
import 'optional_service_transport.dart'
    show
        parseOptionalServiceMetadata,
        OptionalServiceDiscoveryMetadata,
        OptionalMetadataStatus,
        OptionalMetadataResponse,
        OptionalDiscoveryResponse;

typedef OptionalServiceResolver =
    Future<List<InternetAddress>> Function(String host);
typedef OptionalServiceConnector =
    Future<Socket> Function(InternetAddress address, int port);

/// Default construction remains unavailable. Native construction is explicit,
/// session-bound; foreground native sessions select it explicitly.
class OptionalServiceTransport {
  OptionalServiceTransport()
    : _admission = null,
      _session = null,
      _resolver = null,
      _connector = null,
      _context = null;
  OptionalServiceTransport.native({required OptionalServiceSession session})
    : _session = session,
      _admission = null,
      _resolver = InternetAddress.lookup,
      _connector = null,
      _context = null;
  OptionalServiceTransport.forTesting({
    required OptionalServiceAdmission admission,
    required OptionalServiceResolver resolver,
    required OptionalServiceConnector connector,
    SecurityContext? context,
  }) : _admission = admission,
       _session = null,
       _resolver = resolver,
       _connector = connector,
       _context = context;
  final OptionalServiceAdmission? _admission;
  final OptionalServiceSession? _session;
  final OptionalServiceResolver? _resolver;
  final OptionalServiceConnector? _connector;
  final SecurityContext? _context;

  /// Reuses the metadata connector, public-address checks, anonymous bounded
  /// HTTP and shared session admission. The four-second local ceiling is
  /// stricter than v1's ten-second maximum; failure grants no direct fetch.
  Future<Map<String, Object?>?> preview(
    Uri endpoint,
    Uri target, {
    required String account,
    required bool Function() isCurrent,
    void Function(int status)? onStatus,
  }) async {
    final body = encodeOptionalPreviewRequest(target);
    if (!_valid(endpoint) || body == null) return null;
    return _run<Map<String, Object?>>(
      account,
      isCurrent,
      (op) async {
        final response = await _readMetadata(endpoint, op, requestBody: body);
        op.check();
        if (response.statusCode case final status?) onStatus?.call(status);
        return response.status == OptionalMetadataStatus.valid
            ? decodeOptionalPreview(response.body!, endpoint) ?? {}
            : {};
      },
      discovery: false,
    ).then((value) => value == null || value.isEmpty ? null : value);
  }

  Future<Map<String, dynamic>?> metadata(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
  }) async {
    final response = await inspectMetadata(
      uri,
      account: account,
      isCurrent: isCurrent,
    );
    return response?.status == OptionalMetadataStatus.valid
        ? response?.body
        : null;
  }

  Future<OptionalMetadataResponse?> inspectMetadata(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    int bodyLimit = 65536,
    bool requireJsonContentType = false,
  }) async {
    if (!_valid(uri) || bodyLimit < 1 || bodyLimit > 65536) return null;
    return _run<OptionalMetadataResponse>(
      account,
      isCurrent,
      (op) => _inspectMetadata(
        uri,
        op,
        bodyLimit: bodyLimit,
        requireJsonContentType: requireJsonContentType,
      ),
      discovery: false,
    );
  }

  /// Empty-body OpenID POST over the existing pinned, no-redirect transport.
  /// The proof is never written to diagnostics or a durable cache.
  Future<OptionalMetadataResponse?> inspectAuthenticatedGif(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required String openIdToken,
  }) async {
    if (!_valid(uri) ||
        uri.path != '/ig/v1/gif-client/openid' ||
        uri.hasQuery ||
        uri.hasFragment ||
        openIdToken.isEmpty ||
        openIdToken.length > 4089 ||
        openIdToken.codeUnits.any((unit) => unit < 33 || unit > 126))
      return null;
    return _run<OptionalMetadataResponse>(
      account,
      isCurrent,
      (op) => _inspectMetadata(
        uri,
        op,
        bodyLimit: 8192,
        requireJsonContentType: true,
        authorizationToken: openIdToken,
      ),
      discovery: false,
    );
  }

  /// Provider operations use the same isolate/account pool as discovery and
  /// previews. Policy checks run before DNS; raw work retains its slot through
  /// cancelled lookup/connection/read and actual socket cleanup.
  Future<GifHttpReply?> gifGet(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required GifHttpPolicy policy,
  }) async {
    if (!_valid(uri) || policy.isPost || !policy.allows(uri)) return null;
    return _runGif(uri, account: account, isCurrent: isCurrent, policy: policy);
  }

  /// Only the explicit versioned anonymous relay policy can issue this POST.
  Future<GifHttpReply?> gifPost(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required GifHttpPolicy policy,
    required List<int> body,
  }) async {
    if (!_valid(uri) ||
        !policy.isPost ||
        !policy.allows(uri) ||
        !policy.allowsPostBody(body))
      return null;
    final frozenBody = List<int>.unmodifiable(body);
    return _runGif(
      uri,
      account: account,
      isCurrent: isCurrent,
      policy: policy,
      requestBody: frozenBody,
    );
  }

  Future<GifHttpReply?> _runGif(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required GifHttpPolicy policy,
    List<int>? requestBody,
  }) async {
    final session = _session;
    if (session != null) {
      if (session.account != account) return null;
      if (policy.isMedia) {
        return session.runGifMediaDeferred<GifHttpReply>(
          isCurrent: isCurrent,
          work: (op) => _readGif(uri, policy, op, requestBody: requestBody),
        );
      }
      final attempt = session.runGifApi<GifHttpReply>(
        isCurrent: isCurrent,
        work: (op) => _readGif(uri, policy, op, requestBody: requestBody),
      );
      return attempt.result;
    }
    final admission = _admission;
    if (admission == null) return null;
    if (policy.isMedia) {
      return admission.runGifMediaDeferred<GifHttpReply>(
        account,
        isCurrent: isCurrent,
        work: (op) => _readGif(uri, policy, op, requestBody: requestBody),
      );
    }
    final attempt = admission.runGifApi<GifHttpReply>(
      account,
      isCurrent: isCurrent,
      work: (op) => _readGif(uri, policy, op, requestBody: requestBody),
    );
    return attempt.result;
  }

  Future<GifHttpReply> _readGif(
    Uri uri,
    GifHttpPolicy policy,
    OptionalServiceOperation op, {
    List<int>? requestBody,
  }) async {
    SecureSocket? raw;
    OptionalServiceBoundedSocket? socket;
    HttpClient? client;
    void abort() {
      socket?.destroy();
      raw?.destroy();
      client?.close(force: true);
    }

    op.onAbort(abort);
    try {
      op.check();
      if (!policy.allows(uri) ||
          (requestBody == null
              ? policy.isPost
              : !policy.allowsPostBody(requestBody))) {
        throw const OptionalServiceUnavailable();
      }
      raw = await _openSocket(uri, op);
      op.check();
      socket = requestBody != null
          ? OptionalServiceBoundedSocket.gif(
              raw,
              op,
              endpoint: uri,
              bodyLength: requestBody.length,
              successBodyLimit: policy.bodyLimit,
              errorBodyLimit: policy.errorLimit,
              successMime: policy.successMime,
            )
          : OptionalServiceBoundedSocket.gifGet(
              raw,
              op,
              endpoint: uri,
              successBodyLimit: policy.bodyLimit,
              errorBodyLimit: policy.errorLimit,
              successMime: policy.successMime,
            );
      client = HttpClient()
        ..autoUncompress = false
        ..userAgent = null;
      client.findProxy = (_) => 'DIRECT';
      var supplied = false;
      client.connectionFactory = (target, proxyHost, proxyPort) async {
        op.check();
        if (supplied ||
            proxyHost != null ||
            proxyPort != null ||
            target.host != uri.host ||
            target.port != uri.port ||
            target.scheme != 'https')
          throw const OptionalServiceUnavailable();
        supplied = true;
        return ConnectionTask.fromSocket(
          Future<Socket>.value(socket!),
          socket.destroy,
        );
      };
      final request = requestBody == null
          ? await client.getUrl(uri)
          : await client.postUrl(uri);
      op.check();
      request.followRedirects = false;
      request.persistentConnection = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (requestBody != null) {
        request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        request.contentLength = requestBody.length;
        request.add(requestBody);
      }
      final response = await request.close();
      op.check();
      final limit = response.statusCode == 200
          ? policy.bodyLimit
          : policy.errorLimit;
      if (response.contentLength > limit)
        throw const OptionalServiceUnavailable();
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 10))) {
        op.check();
        if (chunk.length > limit - bytes.length)
          throw const OptionalServiceUnavailable();
        bytes.addAll(chunk);
      }
      socket.finishGif();
      op.check();
      return GifHttpReply(
        response.statusCode,
        bytes,
        retryAfter: _gifRetryAfter(
          socket.gifHeaders[HttpHeaders.retryAfterHeader],
        ),
      );
    } finally {
      abort();
      if (socket != null) {
        await socket.gifSettled;
      } else if (raw != null) {
        try {
          await raw.close();
        } catch (_) {}
        try {
          await raw.done;
        } catch (_) {}
      }
      op.removeAbort(abort);
    }
  }

  Duration? _gifRetryAfter(List<String>? values) {
    if (values == null || values.length != 1) return null;
    final text = values.single.trim();
    if (RegExp(r'^[0-9]+$').hasMatch(text)) {
      final digits = text.replaceFirst(RegExp(r'^0+'), '');
      return Duration(
        seconds: digits.isEmpty
            ? 0
            : digits.length > 4
            ? 3601
            : int.parse(digits),
      );
    }
    try {
      final date = HttpDate.parse(text);
      if (HttpDate.format(date) != text) return null;
      final delay = date.difference(DateTime.now().toUtc());
      return delay.isNegative ? Duration.zero : delay;
    } catch (_) {
      return null;
    }
  }

  /// Fetches exactly the authority and its selected manifest under one slot
  /// and one eight-second clock. Schema/origin/lease selection is the caller's
  /// registry contract, not inferred by this anonymous byte transport.
  Future<OptionalServiceDiscoveryMetadata?> discovery(
    Uri authorityUri, {
    required String account,
    required bool Function() isCurrent,
    required Uri? Function(Map<String, dynamic>) manifestUriFor,
  }) async {
    final response = await inspectDiscovery(
      authorityUri,
      account: account,
      isCurrent: isCurrent,
      manifestUriFor: manifestUriFor,
    );
    if (response?.authority.status != OptionalMetadataStatus.valid ||
        response?.manifest?.status != OptionalMetadataStatus.valid)
      return null;
    return (
      authority: response!.authority.body!,
      manifest: response.manifest!.body!,
    );
  }

  /// Unconditional GET avoids inventing a body for unmatched 304 responses.
  Future<OptionalDiscoveryResponse?> inspectDiscovery(
    Uri authorityUri, {
    required String account,
    required bool Function() isCurrent,
    required Uri? Function(Map<String, dynamic>) manifestUriFor,
  }) async {
    if (!_valid(authorityUri)) return null;
    return _run<OptionalDiscoveryResponse>(account, isCurrent, (chain) async {
      final authority = await chain.metadataRequest(
        (op) => _inspectMetadata(authorityUri, op),
      );
      chain.check();
      if (authority.status != OptionalMetadataStatus.valid) {
        return (authority: authority, manifest: null);
      }
      Uri? manifestUri;
      try {
        manifestUri = manifestUriFor(authority.body!);
      } catch (_) {
        return (
          authority: OptionalMetadataResponse(OptionalMetadataStatus.invalid),
          manifest: null,
        );
      }
      chain.check();
      if (manifestUri == null) return (authority: authority, manifest: null);
      if (!_valid(manifestUri))
        return (
          authority: OptionalMetadataResponse(OptionalMetadataStatus.invalid),
          manifest: null,
        );
      final manifest = await chain.metadataRequest(
        (op) => _inspectMetadata(manifestUri!, op),
      );
      chain.check();
      return (authority: authority, manifest: manifest);
    }, discovery: true);
  }

  bool _valid(Uri uri) =>
      (_admission != null || _session != null) &&
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment;

  Future<T?> _run<T>(
    String account,
    bool Function() isCurrent,
    Future<T> Function(OptionalServiceOperation) work, {
    required bool discovery,
  }) {
    final session = _session;
    if (session != null) {
      if (session.account != account) return Future<T?>.value();
      return discovery
          ? session.runDiscovery<T>(isCurrent: isCurrent, work: work)
          : session.runMetadata<T>(isCurrent: isCurrent, work: work);
    }
    if (_admission == null) return Future<T?>.value();
    return discovery
        ? _admission.runDiscovery<T>(account, isCurrent: isCurrent, work: work)
        : _admission.run<T>(
            account,
            budget: const Duration(seconds: 4),
            isCurrent: isCurrent,
            work: work,
          );
  }

  /// Numeric InternetAddress avoids the hostname-connect lookup branch.
  /// The cancellable task is retained, even while startConnect is unresolved.
  Future<Socket> _connectNative(
    InternetAddress address,
    int port,
    OptionalServiceOperation op,
  ) async {
    ConnectionTask<Socket>? task;
    Socket? socket;
    void abort() {
      task?.cancel();
      socket?.destroy();
    }

    op.onAbort(abort);
    try {
      op.check();
      task = await Socket.startConnect(address, port);
      try {
        op.check();
      } catch (_) {
        // startConnect may complete after cancellation. Cancel its task but
        // still observe the actual socket future, including a late success.
        abort();
      }
      socket = await task.socket;
      op.check();
      return socket;
    } catch (_) {
      abort();
      rethrow;
    } finally {
      op.removeAbort(abort);
    }
  }

  Future<OptionalMetadataResponse> _inspectMetadata(
    Uri uri,
    OptionalServiceOperation op, {
    int bodyLimit = 65536,
    bool requireJsonContentType = false,
    String? authorizationToken,
  }) async {
    try {
      return await _readMetadata(
        uri,
        op,
        bodyLimit: bodyLimit,
        requireJsonContentType: requireJsonContentType,
        authorizationToken: authorizationToken,
      );
    } on SocketException {
      op.check();
      return OptionalMetadataResponse(OptionalMetadataStatus.transient);
    } on HttpException {
      op.check();
      return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
    } catch (_) {
      op.check();
      return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
    }
  }

  Future<SecureSocket> _openSocket(Uri uri, OptionalServiceOperation op) async {
    op.check();
    final answers = await _resolver!(uri.host);
    op.check();
    const policy = OptionalServiceAddressPolicy();
    if (answers.isEmpty ||
        answers.length > OptionalServiceAddressPolicy.maxRawAnswers)
      throw const OptionalServiceUnavailable();
    // Validate ORIGINAL raw family and zone before deduplication.
    for (final answer in answers) {
      final family = answer.type == InternetAddressType.IPv4
          ? 4
          : answer.type == InternetAddressType.IPv6
          ? 6
          : 0;
      if (answer.address.contains('%') ||
          !policy.allowsBytes(answer.rawAddress, family: family)) {
        throw const OptionalServiceUnavailable();
      }
    }
    final seen = <String>{};
    final candidates = answers
        .where((a) => seen.add('${a.type}:${a.rawAddress.join(',')}'))
        .take(2);
    SecureSocket? secure;
    for (final address in candidates) {
      op.check();
      Socket? tcp;
      // Timeout fences the ENTIRE operation; unresolved work stays counted.
      final timer = Timer(const Duration(seconds: 2), op.cancel);
      void abort() {
        tcp?.destroy();
        secure?.destroy();
      }

      op.onAbort(abort);
      try {
        tcp = _connector == null
            ? await _connectNative(address, uri.port, op)
            : await _connector(address, uri.port);
        op.check();
        secure = await SecureSocket.secure(
          tcp,
          host: uri.host,
          context: _context,
          supportedProtocols: ['http/1.1'],
        );
        op.check();
        break;
      } on HandshakeException {
        tcp?.destroy();
        secure?.destroy();
        rethrow;
      } catch (_) {
        tcp?.destroy();
        secure?.destroy();
        secure = null;
        op.check(); // Never retry expired/cancelled/unknown settlement.
      } finally {
        timer.cancel();
        op.removeAbort(abort);
      }
    }
    if (secure == null)
      throw const SocketException('Optional connection unavailable');
    return secure;
  }

  Future<OptionalMetadataResponse> _readMetadata(
    Uri uri,
    OptionalServiceOperation op, {
    List<int>? requestBody,
    int bodyLimit = 65536,
    bool requireJsonContentType = false,
    String? authorizationToken,
  }) async {
    final secure = await _openSocket(uri, op);
    final socket = OptionalServiceBoundedSocket(secure, op);
    final client = HttpClient()
      ..autoUncompress = false
      ..userAgent = null;
    var supplied = false;
    void abort() {
      socket.destroy();
      client.close(force: true);
    }

    op.onAbort(abort);
    client.findProxy = (_) => 'DIRECT';
    client.connectionFactory = (target, proxyHost, proxyPort) async {
      op.check();
      if (supplied ||
          proxyHost != null ||
          proxyPort != null ||
          target.host != uri.host ||
          target.port != uri.port ||
          target.scheme != 'https') {
        throw const OptionalServiceUnavailable();
      }
      supplied = true;
      return ConnectionTask.fromSocket(
        Future<Socket>.value(socket),
        socket.destroy,
      );
    };
    try {
      final request = requestBody == null && authorizationToken == null
          ? await client.getUrl(uri)
          : await client.postUrl(uri);
      op.check();
      request.followRedirects = false;
      request.persistentConnection = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (authorizationToken != null) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer $authorizationToken',
        );
        request.contentLength = 0;
      }
      if (requestBody != null) {
        request.headers.contentType = ContentType.json;
        request.contentLength = requestBody.length;
        request.add(requestBody);
      }
      final response = await request.close();
      op.check();
      final encodings = response.headers[HttpHeaders.contentEncodingHeader];
      final cacheControl = response.headers[HttpHeaders.cacheControlHeader]
          ?.join(',');
      final age = response.headers[HttpHeaders.ageHeader]?.join(',');
      final retryAfter = response.headers[HttpHeaders.retryAfterHeader]?.join(
        ',',
      );
      if (response.statusCode != 200) {
        final status = [404, 410].contains(response.statusCode)
            ? OptionalMetadataStatus.absent
            : (response.statusCode == 429 ||
                  response.statusCode >= 500 && response.statusCode <= 599)
            ? OptionalMetadataStatus.transient
            : OptionalMetadataStatus.invalid;
        return OptionalMetadataResponse(
          status,
          retryAfter: retryAfter,
          statusCode: response.statusCode,
        );
      }
      if ((encodings != null &&
          encodings.any((e) => e.trim().toLowerCase() != 'identity'))) {
        throw const OptionalServiceUnavailable();
      }
      if ((requestBody != null || requireJsonContentType) &&
          response.headers.contentType?.mimeType != 'application/json') {
        throw const OptionalServiceUnavailable();
      }
      if (requireJsonContentType) {
        final types = response.headers[HttpHeaders.contentTypeHeader];
        if (types == null ||
            types.length != 1 ||
            !RegExp(
              r'^application/json(?:\s*;\s*charset\s*=\s*(?:utf-8|"utf-8"))?$',
              caseSensitive: false,
            ).hasMatch(types.single)) {
          throw const OptionalServiceUnavailable();
        }
      }
      if (response.contentLength > bodyLimit) {
        throw const OptionalServiceUnavailable();
      }
      final bytes = <int>[];
      await for (final chunk in response) {
        op.check();
        if (bytes.length + chunk.length > bodyLimit)
          throw const OptionalServiceUnavailable();
        bytes.addAll(chunk);
      }
      op.check();
      final metadata = parseOptionalServiceMetadata(bytes);
      op.check();
      if (metadata == null) throw const OptionalServiceUnavailable();
      return OptionalMetadataResponse(
        OptionalMetadataStatus.valid,
        body: metadata,
        cacheControl: cacheControl,
        age: age,
        statusCode: response.statusCode,
      );
    } finally {
      abort();
      await socket.gifSettled;
      op.removeAbort(abort);
    }
  }
}
