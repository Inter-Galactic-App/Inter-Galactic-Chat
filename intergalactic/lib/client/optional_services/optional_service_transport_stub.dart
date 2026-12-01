import 'dart:js_interop';
import 'package:web/web.dart' as web;
import 'gif_openid_web_policy.dart';
import 'optional_service_operation.dart';
import 'optional_service_runtime.dart';
import 'optional_web_discovery_policy.dart';
import '../components/gif/gif_http_policy.dart';
export '../components/gif/gif_http_policy.dart';
import 'optional_service_transport.dart'
    show
        OptionalServiceDiscoveryMetadata,
        OptionalMetadataResponse,
        OptionalMetadataStatus,
        parseOptionalServiceMetadata,
        OptionalDiscoveryResponse;

/// Browser OpenID POST and discovery are isolated; provider transports remain unavailable.
class OptionalServiceTransport {
  OptionalServiceTransport() : _session = null;
  OptionalServiceTransport.native({required OptionalServiceSession session})
    : _session = session;
  final OptionalServiceSession? _session;

  /// Browser Fetch is always credentialless, including for same-origin URLs.
  Future<OptionalMetadataResponse?> inspectAuthenticatedGif(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required String openIdToken,
  }) async {
    final session = _session;
    if (session == null ||
        session.account != account ||
        !isCurrent() ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.query.isNotEmpty ||
        uri.fragment.isNotEmpty ||
        uri.path != '/ig/v1/gif-client/openid' ||
        openIdToken.isEmpty ||
        openIdToken.length > 4089 ||
        openIdToken.codeUnits.any((unit) => unit < 33 || unit > 126))
      return null;
    return session.runMetadata<OptionalMetadataResponse>(
      isCurrent: isCurrent,
      work: (op) async {
        final controller = web.AbortController();
        void abort() => controller.abort();
        op.onAbort(abort);
        web.ReadableStreamDefaultReader? reader;
        try {
          final headers = web.Headers();
          for (final entry in GifOpenIdWebPolicy.headers(openIdToken).entries) {
            headers.set(entry.key, entry.value);
          }
          final init = web.RequestInit(
            method: GifOpenIdWebPolicy.method,
            headers: headers,
            credentials: GifOpenIdWebPolicy.credentials,
            redirect: GifOpenIdWebPolicy.redirect,
            cache: GifOpenIdWebPolicy.cache,
            signal: controller.signal,
          );
          final response = await web.window
              .fetch(uri.toString().toJS, init)
              .toDart;
          op.check();
          if (response.redirected)
            return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
          if (response.status != 200)
            return OptionalMetadataResponse(
              response.status == 404 || response.status == 410
                  ? OptionalMetadataStatus.absent
                  : response.status == 429 || response.status >= 500
                  ? OptionalMetadataStatus.transient
                  : OptionalMetadataStatus.invalid,
              statusCode: response.status,
            );
          final contentType = response.headers.get('content-type');
          if (contentType == null ||
              !RegExp(
                r'^application/json(?:\s*;\s*charset\s*=\s*(?:utf-8|"utf-8"))?$',
                caseSensitive: false,
              ).hasMatch(contentType))
            return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
          final declared = int.tryParse(
            response.headers.get('content-length') ?? '',
          );
          if (declared != null && declared > 8192)
            return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
          final stream = response.body;
          if (stream == null)
            return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
          reader = stream.getReader() as web.ReadableStreamDefaultReader;
          final bytes = <int>[];
          while (true) {
            final part = await reader.read().toDart;
            op.check();
            if (part.done) break;
            final chunk = (part.value as JSUint8Array).toDart;
            if (bytes.length + chunk.length > 8192)
              return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
            bytes.addAll(chunk);
          }
          final parsed = parseOptionalServiceMetadata(bytes);
          op.check();
          if (parsed == null)
            return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
          return OptionalMetadataResponse(
            OptionalMetadataStatus.valid,
            body: parsed,
            statusCode: 200,
            cacheControl: response.headers.get('cache-control'),
            age: response.headers.get('age'),
          );
        } catch (_) {
          op.check();
          return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
        } finally {
          abort();
          try {
            final activeReader = reader;
            if (activeReader != null) await activeReader.cancel().toDart;
          } catch (_) {}
          op.removeAbort(abort);
        }
      },
    );
  }

  Future<GifHttpReply?> gifGet(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required GifHttpPolicy policy,
  }) async => null;

  Future<GifHttpReply?> gifPost(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required GifHttpPolicy policy,
    required List<int> body,
  }) async => null;
  Future<Map<String, Object?>?> preview(
    Uri endpoint,
    Uri target, {
    required String account,
    required bool Function() isCurrent,
    void Function(int status)? onStatus,
  }) async => null;
  Future<OptionalMetadataResponse?> inspectMetadata(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    int bodyLimit = 65536,
    bool requireJsonContentType = false,
  }) async => null;

  /// One account-bound eight-second chain, with at most four seconds per Fetch.
  /// Browser Fetch cannot pin DNS; strict HTTPS, CORS and the registry's
  /// canonical authority/delegation checks remain required.
  Future<OptionalDiscoveryResponse?> inspectDiscovery(
    Uri authorityUri, {
    required String account,
    required bool Function() isCurrent,
    required Uri? Function(Map<String, dynamic>) manifestUriFor,
  }) async {
    final session = _session;
    if (session == null ||
        session.account != account ||
        !OptionalWebDiscoveryPolicy.allows(authorityUri) ||
        !isCurrent()) {
      return null;
    }
    return session.runDiscovery<OptionalDiscoveryResponse>(
      isCurrent: isCurrent,
      work: (chain) async {
        final authority = await chain.metadataRequest(
          (op) => _fetchMetadata(authorityUri, op),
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
        if (!OptionalWebDiscoveryPolicy.allows(manifestUri)) {
          return (
            authority: OptionalMetadataResponse(OptionalMetadataStatus.invalid),
            manifest: null,
          );
        }
        final manifest = await chain.metadataRequest(
          (op) => _fetchMetadata(manifestUri!, op),
        );
        chain.check();
        return (authority: authority, manifest: manifest);
      },
    );
  }

  Future<OptionalMetadataResponse> _fetchMetadata(
    Uri uri,
    OptionalServiceOperation op,
  ) async {
    final controller = web.AbortController();
    void abort() => controller.abort();
    op.onAbort(abort);
    web.ReadableStreamDefaultReader? reader;
    try {
      op.check();
      final response = await web.window
          .fetch(
            uri.toString().toJS,
            web.RequestInit(
              method: 'GET',
              credentials: OptionalWebDiscoveryPolicy.credentials,
              redirect: OptionalWebDiscoveryPolicy.redirect,
              cache: OptionalWebDiscoveryPolicy.cache,
              signal: controller.signal,
            ),
          )
          .toDart;
      op.check();
      if (response.redirected) {
        return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
      }
      if (response.status != 200) {
        return OptionalMetadataResponse(
          response.status == 404 || response.status == 410
              ? OptionalMetadataStatus.absent
              : response.status == 429 || response.status >= 500
              ? OptionalMetadataStatus.transient
              : OptionalMetadataStatus.invalid,
          statusCode: response.status,
          retryAfter: response.headers.get('retry-after'),
        );
      }
      final declared = int.tryParse(
        response.headers.get('content-length') ?? '',
      );
      if (declared != null && declared > 65536) {
        return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
      }
      final stream = response.body;
      if (stream == null) {
        return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
      }
      reader = stream.getReader() as web.ReadableStreamDefaultReader;
      final bytes = <int>[];
      while (true) {
        final part = await reader.read().toDart;
        op.check();
        if (part.done) break;
        final chunk = (part.value as JSUint8Array).toDart;
        if (bytes.length + chunk.length > 65536) {
          return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
        }
        bytes.addAll(chunk);
      }
      final parsed = parseOptionalServiceMetadata(bytes);
      op.check();
      if (parsed == null) {
        return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
      }
      return OptionalMetadataResponse(
        OptionalMetadataStatus.valid,
        body: parsed,
        statusCode: 200,
        cacheControl: response.headers.get('cache-control'),
        age: response.headers.get('age'),
      );
    } catch (_) {
      op.check();
      return OptionalMetadataResponse(OptionalMetadataStatus.invalid);
    } finally {
      abort();
      try {
        final activeReader = reader;
        if (activeReader != null) await activeReader.cancel().toDart;
      } catch (_) {}
      op.removeAbort(abort);
    }
  }

  Future<Map<String, dynamic>?> metadata(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
  }) async => null;

  Future<OptionalServiceDiscoveryMetadata?> discovery(
    Uri authorityUri, {
    required String account,
    required bool Function() isCurrent,
    required Uri? Function(Map<String, dynamic>) manifestUriFor,
  }) async => null;
}
