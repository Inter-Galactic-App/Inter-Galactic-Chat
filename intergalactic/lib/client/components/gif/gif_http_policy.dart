import 'dart:convert';
import 'dart:typed_data';

import 'package:intergalactic/config/account_integration_settings.dart';
import '../../optional_services/optional_gif_json.dart';
import 'giphy_message.dart';
import 'klipy_message.dart';

enum GifHttpKind {
  klipyApi,
  giphyApi,
  klipyMedia,
  giphyMedia,
  giphyAnalytics,
  legacyRelayApi,
  legacyRelayMedia,
  relayV2,
  relayShare,
  relayV2Media,
}

/// A compiled destination policy, not permission to activate a provider.
/// The caller separately owns account, credential and consent eligibility.
final class GifHttpPolicy {
  const GifHttpPolicy._(this.kind, [this.relayEndpoint]);
  static const klipyApi = GifHttpPolicy._(GifHttpKind.klipyApi);
  static const giphyApi = GifHttpPolicy._(GifHttpKind.giphyApi);
  static const klipyMedia = GifHttpPolicy._(GifHttpKind.klipyMedia);
  static const giphyMedia = GifHttpPolicy._(GifHttpKind.giphyMedia);
  static const giphyAnalytics = GifHttpPolicy._(GifHttpKind.giphyAnalytics);
  factory GifHttpPolicy.legacyRelay(Uri endpoint, {bool media = false}) =>
      GifHttpPolicy._(
        media ? GifHttpKind.legacyRelayMedia : GifHttpKind.legacyRelayApi,
        validateCustomIntegrationEndpoint(endpoint.toString()),
      );
  factory GifHttpPolicy.relayV2(Uri endpoint) => GifHttpPolicy._(
    GifHttpKind.relayV2,
    validateCustomIntegrationEndpoint(endpoint.toString()),
  );
  factory GifHttpPolicy.relayShare({
    required Uri searchEndpoint,
    required Uri reportingEndpoint,
  }) {
    final search = validateCustomIntegrationEndpoint(searchEndpoint.toString());
    final reporting = validateCustomIntegrationEndpoint(
      reportingEndpoint.toString(),
    );
    if (search.origin != reporting.origin) {
      throw const FormatException('Invalid GIF reporting destination');
    }
    return GifHttpPolicy._(GifHttpKind.relayShare, reporting);
  }
  factory GifHttpPolicy.relayV2Media(Uri selectedSearchEndpoint) =>
      GifHttpPolicy._(
        GifHttpKind.relayV2Media,
        validateCustomIntegrationEndpoint(selectedSearchEndpoint.toString()),
      );
  final GifHttpKind kind;
  final Uri? relayEndpoint;
  bool get isMedia => const {
    GifHttpKind.klipyMedia,
    GifHttpKind.giphyMedia,
    GifHttpKind.legacyRelayMedia,
    GifHttpKind.relayV2Media,
  }.contains(kind);
  bool get isAnalytics => kind == GifHttpKind.giphyAnalytics;
  bool get isPost =>
      kind == GifHttpKind.relayV2 || kind == GifHttpKind.relayShare;
  bool get isRelayShare => kind == GifHttpKind.relayShare;
  int get bodyLimit => isMedia
      ? 3000000
      : isAnalytics || isRelayShare
      ? 1024
      : 524288;
  int get errorLimit => isAnalytics || isRelayShare ? 1024 : 8192;
  Duration get budget => Duration(seconds: isMedia ? 20 : 10);
  String? get successMime => isMedia
      ? 'image/gif'
      : isAnalytics
      ? null
      : 'application/json';

  bool allows(Uri uri) {
    try {
      final original = uri.toString();
      if (uri.scheme != 'https' ||
          uri.userInfo.isNotEmpty ||
          uri.hasFragment ||
          utf8.encode(original).length > 8192 ||
          RegExp(r'[\s\\\x00-\x1f\x7f]').hasMatch(original))
        return false;
      if (relayEndpoint == null && uri.port != 443) return false;
      switch (kind) {
        case GifHttpKind.relayV2Media:
          final endpoint = validateCustomIntegrationEndpoint(original);
          return endpoint.origin == relayEndpoint!.origin;
        case GifHttpKind.relayV2:
        case GifHttpKind.relayShare:
          return uri == relayEndpoint &&
              uri.toString() == relayEndpoint.toString();
        case GifHttpKind.klipyMedia:
          KlipyMessage.checkedUrl(original);
          return true;
        case GifHttpKind.giphyMedia:
          GiphyPolicy.mediaUrl(original);
          return true;
        case GifHttpKind.klipyApi:
          if (uri.host != 'api.klipy.com' ||
              !const {
                '/v2/search',
                '/v2/featured',
                '/v2/registershare',
              }.contains(uri.path))
            return false;
          final query = _query(uri, const {
            'key',
            'q',
            'limit',
            'media_filter',
            'pos',
            'id',
            'locale',
          });
          if (!_key(query['key'])) return false;
          if (uri.path == '/v2/registershare') {
            return query['id'] != null &&
                _text(query['id']!, 256) &&
                !query.keys.any(
                  (key) => const {'limit', 'media_filter', 'pos'}.contains(key),
                );
          }
          if (query.containsKey('id') || query.containsKey('locale'))
            return false;
          return _search(
            query,
            featured: uri.path == '/v2/featured',
            klipy: true,
          );
        case GifHttpKind.giphyApi:
          if (uri.host != 'api.giphy.com') return false;
          final query = _query(uri, const {
            'api_key',
            'q',
            'limit',
            'offset',
            'rating',
            'lang',
          });
          if (!_key(query['api_key'])) return false;
          if (RegExp(r'^/v1/gifs/[A-Za-z0-9]{1,128}$').hasMatch(uri.path) &&
              !const {
                '/v1/gifs/search',
                '/v1/gifs/trending',
              }.contains(uri.path)) {
            return query.length == 1;
          }
          if (!const {
            '/v1/gifs/search',
            '/v1/gifs/trending',
          }.contains(uri.path))
            return false;
          return _search(query, featured: uri.path == '/v1/gifs/trending');
        case GifHttpKind.giphyAnalytics:
          if (uri.host != 'giphy-analytics.giphy.com' ||
              uri.path != '/v2/pingback_simple')
            return false;
          final query = _query(uri, const {
            'analytics_response_payload',
            'action_type',
            'customer_id',
            'ts',
          });
          final timestamp = int.tryParse(query['ts'] ?? '');
          return query.length == 4 &&
              _text(query['analytics_response_payload'] ?? '', 4096) &&
              const {'SEEN', 'CLICK', 'SENT'}.contains(query['action_type']) &&
              RegExp(
                r'^[A-Za-z0-9_-]{22}$',
              ).hasMatch(query['customer_id'] ?? '') &&
              RegExp(r'^[0-9]{1,16}$').hasMatch(query['ts'] ?? '') &&
              timestamp != null &&
              timestamp >= 0 &&
              timestamp <= 9007199254740991;
        case GifHttpKind.legacyRelayApi:
        case GifHttpKind.legacyRelayMedia:
          final endpoint = relayEndpoint!;
          if (uri.origin != endpoint.origin) return false;
          final base = endpoint.path.endsWith('/')
              ? endpoint.path
              : '${endpoint.path}/';
          final decoded = Uri.decodeComponent(uri.path);
          if (decoded.contains('%') ||
              decoded.contains('\\') ||
              decoded.split('/').any((part) => part == '.' || part == '..'))
            return false;
          if (kind == GifHttpKind.legacyRelayMedia) {
            return !uri.hasQuery &&
                uri.path.startsWith('${base}media/') &&
                uri.path.length > '${base}media/'.length;
          }
          if (uri.path != '${base}search') return false;
          final query = _query(uri, const {
            'q',
            'limit',
            'media_filter',
            'pos',
          });
          return _search(query, featured: false, klipy: true);
      }
    } catch (_) {
      return false;
    }
  }

  bool allowsPostBody(List<int> bytes) {
    if (!isPost ||
        bytes.isEmpty ||
        bytes.length > 8192 ||
        bytes.any((byte) => byte < 0 || byte > 255))
      return false;
    try {
      final body = parseOptionalGifJson(bytes);
      if (isRelayShare) {
        final reportId = body['report_id'];
        final id = body['id'];
        final query = body['query'];
        return body.length == 4 &&
            body.keys.every(
              (key) =>
                  const {'version', 'report_id', 'id', 'query'}.contains(key),
            ) &&
            body['version'] is int &&
            body['version'] == 1 &&
            reportId is String &&
            RegExp(r'^[A-Za-z0-9_-]{22}$').hasMatch(reportId) &&
            id is String &&
            _text(id, 256) &&
            query is String &&
            (query.isEmpty || _text(query, 256));
      }
      if (body.length != 4 ||
          body.keys.any(
            (key) =>
                !const {'version', 'query', 'limit', 'cursor'}.contains(key),
          ) ||
          body['version'] is! int ||
          body['version'] != 2 ||
          body['query'] is! String ||
          !_text(body['query'] as String, 256) ||
          (body['query'] as String).trim().isEmpty ||
          (body['query'] as String).trim() != body['query'] ||
          body['limit'] is! int ||
          (body['limit'] as int) < 1 ||
          (body['limit'] as int) > 24)
        return false;
      final cursor = body['cursor'];
      return cursor == null || cursor is String && _text(cursor, 512);
    } catch (_) {
      return false;
    }
  }

  static Map<String, String> _query(Uri uri, Set<String> allowed) {
    final output = <String, String>{};
    // Uri has already normalized unreserved escapes (for example %5f).
    // Reject residual encoded/unknown names and duplicate normalized names;
    // this boundary validates the actual outgoing credential location.
    for (final pair in uri.query.split('&')) {
      final equals = pair.indexOf('=');
      if (equals <= 0) throw const FormatException('Invalid GIF request');
      final name = pair.substring(0, equals);
      if (!allowed.contains(name) || output.containsKey(name)) {
        throw const FormatException('Invalid GIF request');
      }
      final value = Uri.decodeQueryComponent(pair.substring(equals + 1));
      if (!_text(value, 4096))
        throw const FormatException('Invalid GIF request');
      output[name] = value;
    }
    return output;
  }

  static bool _text(String value, int limit) =>
      value.isNotEmpty &&
      utf8.encode(value).length <= limit &&
      !value.runes.any((value) => value < 32 || value >= 127 && value <= 159);
  static bool _key(String? value) =>
      value != null &&
      value.length <= 512 &&
      value.isNotEmpty &&
      value.codeUnits.every((value) => value >= 33 && value <= 126);
  static bool _search(
    Map<String, String> query, {
    required bool featured,
    bool klipy = false,
  }) {
    if (featured ? query.containsKey('q') : !_text(query['q'] ?? '', 256))
      return false;
    final limit = int.tryParse(query['limit'] ?? '');
    if (limit == null || limit < 1 || limit > 24) return false;
    if (klipy) {
      if (query['media_filter'] != 'tinygif,nanogif,mediumgif,gif' &&
          query['media_filter'] != 'gif,mediumgif,tinygif,nanogif' &&
          query['media_filter'] != 'tinygif,nanogif,mediumgif,gif,webp')
        return false;
      if (query.containsKey('pos') && !_text(query['pos']!, 512)) return false;
    } else {
      if (query.containsKey('offset')) {
        final offset = int.tryParse(query['offset']!);
        if (offset == null || offset < 0 || offset > 4999) return false;
      }
      if (query.containsKey('rating') &&
          !const {'g', 'pg', 'pg-13', 'r'}.contains(query['rating']))
        return false;
      if (query.containsKey('lang') &&
          !RegExp(r'^[A-Za-z-]{2,16}$').hasMatch(query['lang']!))
        return false;
    }
    return true;
  }

  @override
  String toString() => 'GifHttpPolicy(${kind.name})';
}

final class GifHttpReply {
  GifHttpReply(this.statusCode, List<int> bytes, {this.retryAfter})
    : body = Uint8List.fromList(bytes);
  final int statusCode;
  final Uint8List body;
  final Duration? retryAfter;
  @override
  String toString() => 'GifHttpReply(statusCode: $statusCode)';
}
