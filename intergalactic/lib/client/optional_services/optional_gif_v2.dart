import 'dart:convert';

import '../../config/account_integration_settings.dart';
import '../components/gif/klipy_message.dart';
import 'optional_gif_json.dart';
import 'optional_gif_protocol.dart';
import 'optional_service_transport.dart';

enum OptionalGifV2FailureKind {
  unavailable,
  authorizationRejected,
  capabilityGone,
  rateLimited,
  invalidRequest,
  requestTooLarge,
  unsupportedVersion,
  invalidResponse,
}

final class OptionalGifV2Failure implements Exception {
  const OptionalGifV2Failure(this.kind, {this.statusCode, this.retryAfter});
  final OptionalGifV2FailureKind kind;
  final int? statusCode;
  final Duration? retryAfter;
  @override
  String toString() => 'OptionalGifV2Failure(${kind.name})';
}

/// Captured before querying. This is a supported attribution policy, not an
/// assertion that an operator has provider/proxy or key-distribution rights.
final class OptionalGifV2Attribution {
  const OptionalGifV2Attribution._(this.revision);
  static const providerId = 'klipy';
  static const policyRevision = 'klipy.direct.v1';
  static const relayPolicyRevision = 'klipy.relay-link.v1';
  static const searchLabel = 'Search KLIPY';
  static const providerLabel = 'KLIPY';

  factory OptionalGifV2Attribution.fromManifest(Object? value) {
    final map = _object(value, const {
      'provider_id',
      'policy_revision',
      'search_label',
      'provider_label',
    });
    if (map['provider_id'] != providerId ||
        !{
          policyRevision,
          relayPolicyRevision,
        }.contains(map['policy_revision']) ||
        map['search_label'] != searchLabel ||
        map['provider_label'] != providerLabel) {
      _invalid();
    }
    return OptionalGifV2Attribution._(map['policy_revision'] as String);
  }
  final String revision;

  void requirePage(Object? value) {
    // Exact same compiled tuple as the separately captured manifest policy.
    final page = OptionalGifV2Attribution.fromManifest(value);
    if (page.revision != revision) _invalid();
  }
}

/// Immutable pre-query delivery/report policy. Discovery must additionally
/// validate delegation; personal setup uses the explicit selected origin.
final class OptionalGifV2Policy {
  const OptionalGifV2Policy._(
    this.endpoint,
    this.attribution,
    this.mediaDelivery,
    this.reportEndpoint,
  );
  static const reportProtocol = 'ig.gif.share.v1';
  final Uri endpoint, reportEndpoint;
  final OptionalGifV2Attribution attribution;
  final String mediaDelivery;

  factory OptionalGifV2Policy.fromCapability({
    required Uri searchEndpoint,
    required Object? attribution,
    required Object? mediaDelivery,
    required Object? reporting,
  }) {
    final endpoint = validateCustomIntegrationEndpoint(
      searchEndpoint.toString(),
    );
    final credit = OptionalGifV2Attribution.fromManifest(attribution);
    final report = _object(reporting, const {'protocol', 'endpoint'});
    if (credit.revision != OptionalGifV2Attribution.relayPolicyRevision ||
        !const {
          'direct-provider',
          'same-origin-relay',
        }.contains(mediaDelivery) ||
        report['protocol'] != reportProtocol ||
        report['endpoint'] is! String) {
      _invalid();
    }
    final destination = validateCustomIntegrationEndpoint(
      report['endpoint'] as String,
    );
    if (destination.origin != endpoint.origin) _invalid();
    return OptionalGifV2Policy._(
      endpoint,
      credit,
      mediaDelivery as String,
      destination,
    );
  }

  factory OptionalGifV2Policy.personal({
    required Uri searchEndpoint,
    required String mediaDelivery,
    required Uri reportEndpoint,
    required bool permissionConfirmed,
  }) {
    if (!permissionConfirmed) {
      throw const FormatException('Confirm permission for this relay.');
    }
    return OptionalGifV2Policy.fromCapability(
      searchEndpoint: searchEndpoint,
      attribution: {
        'provider_id': 'klipy',
        'policy_revision': OptionalGifV2Attribution.relayPolicyRevision,
        'search_label': OptionalGifV2Attribution.searchLabel,
        'provider_label': OptionalGifV2Attribution.providerLabel,
      },
      mediaDelivery: mediaDelivery,
      reporting: {
        'protocol': reportProtocol,
        'endpoint': reportEndpoint.toString(),
      },
    );
  }

  String get signature => jsonEncode([
    endpoint.toString(),
    reportEndpoint.toString(),
    attribution.revision,
    mediaDelivery,
    OptionalGifV2Attribution.searchLabel,
    OptionalGifV2Attribution.providerLabel,
    reportProtocol,
  ]);
  @override
  String toString() => 'OptionalGifV2Policy(redacted)';
}

final class OptionalGifV2SearchRequest {
  OptionalGifV2SearchRequest({
    required String query,
    int limit = 24,
    String? cursor,
  }) : originalQuery = query,
       _base = OptionalGifSearchRequest(
         query: query,
         limit: limit,
         cursor: cursor,
       ) {
    if (utf8.encode(query).length > 256) {
      throw const FormatException('Invalid ig.gif.v2 request.');
    }
  }
  final OptionalGifSearchRequest _base;
  final String originalQuery;
  String get query => _base.query;
  int get limit => _base.limit;
  String? get cursor => _base.cursor;
  Map<String, Object?> toJson() => {..._base.toJson(), 'version': 2};
  List<int> encode() {
    final bytes = utf8.encode(jsonEncode(toJson()));
    if (bytes.length > 8192) {
      throw const OptionalGifV2Failure(
        OptionalGifV2FailureKind.requestTooLarge,
      );
    }
    return bytes;
  }
}

final class OptionalGifV2ItemAttribution {
  const OptionalGifV2ItemAttribution._(this.sourceLabel, this.creatorLabel);
  final String sourceLabel;
  final String? creatorLabel;
  String get providerId => OptionalGifV2Attribution.providerId;
}

/// Public source messages are the only Matrix-send material. Served media URLs
/// remain local, with corresponding dimensions/size checked against the source.
final class OptionalGifV2Item {
  const OptionalGifV2Item._(
    this.message,
    this.previewMessage,
    this.attribution,
    this.previewUrl,
    this.mediaUrl,
  );
  final KlipyMessage message;
  final KlipyMessage previewMessage;
  final OptionalGifV2ItemAttribution attribution;
  String get id => message.id;
  final Uri mediaUrl, previewUrl;
  @override
  String toString() => 'OptionalGifV2Item(redacted)';
}

final class OptionalGifV2Page {
  OptionalGifV2Page._(Iterable<OptionalGifV2Item> items, this.nextCursor)
    : items = List.unmodifiable(items);
  final List<OptionalGifV2Item> items;
  final String? nextCursor;
}

/// Concrete anonymous version2 POST using the shared bounded/pinned transport.
/// The owner supplies immutable pre-query attribution and consent/selection
/// guards. Construction and parsing perform no I/O; no fallback or retry exists.
final class OptionalGifV2Client {
  OptionalGifV2Client({
    required this.policy,
    required this.account,
    required this.transport,
    required this.isCurrent,
    this.onCapabilityGone,
  });
  final OptionalGifV2Policy policy;
  Uri get endpoint => policy.endpoint;
  final String account;
  final OptionalServiceTransport transport;
  OptionalGifV2Attribution get attribution => policy.attribution;
  String get mediaDelivery => policy.mediaDelivery;
  final bool Function() isCurrent;
  final Future<void> Function()? onCapabilityGone;
  int _generation = 0;
  bool _closed = false;
  final _reportAttempts = <String, (String, String)>{};
  Set<String> _reportableIds = const <String>{};
  String? _reportableQuery;
  void clear() {
    _generation++;
    _reportableIds = const <String>{};
    _reportableQuery = null;
    _reportAttempts.clear();
  }

  void dispose() {
    _closed = true;
    clear();
  }

  Future<OptionalGifV2Page?> search(OptionalGifV2SearchRequest request) async {
    final generation = ++_generation;
    _reportableIds = const <String>{};
    _reportableQuery = null;
    bool current() => !_closed && generation == _generation && isCurrent();
    if (!current()) return null;
    final body = request.encode();
    GifHttpReply? reply;
    try {
      reply = await transport.gifPost(
        endpoint,
        account: account,
        isCurrent: current,
        policy: GifHttpPolicy.relayV2(endpoint),
        body: body,
      );
    } catch (_) {
      if (!current()) return null;
      throw const OptionalGifV2Failure(OptionalGifV2FailureKind.unavailable);
    }
    if (!current()) return null;
    if (reply == null) {
      throw const OptionalGifV2Failure(OptionalGifV2FailureKind.unavailable);
    }
    if (reply.statusCode == 404 || reply.statusCode == 410) {
      // gifPost returns only after actual I/O settlement. This callback must
      // remain scoped to the captured current registry selection.
      if (onCapabilityGone != null && current()) {
        try {
          await onCapabilityGone!();
        } catch (_) {}
      }
      if (!current()) return null;
      throw OptionalGifV2Failure(
        OptionalGifV2FailureKind.capabilityGone,
        statusCode: reply.statusCode,
      );
    }
    if (reply.statusCode != 200) _failure(reply);
    final page = decodeOptionalGifV2Page(
      reply.body,
      request: request,
      attribution: attribution,
      mediaDelivery: mediaDelivery,
      relayEndpoint: endpoint,
    );
    if (current()) {
      _reportableIds = page.items.map((item) => item.id).toSet();
      _reportableQuery = request.originalQuery;
    }
    return current() ? page : null;
  }

  /// Runtime calls once only after a confirmed Matrix send. Matrix identifiers
  /// are local dedup data and are deliberately absent from this API/payload.
  Future<bool> share({
    required String id,
    required String originalQuery,
    required String reportId,
  }) async {
    final generation = _generation;
    bool current() => !_closed && generation == _generation && isCurrent();
    if (!current()) return false;
    _text(id, 256);
    _text(originalQuery, 256, empty: true);
    if (!_validReportId(reportId) ||
        !_reportableIds.contains(id) ||
        originalQuery != _reportableQuery) {
      throw const OptionalGifV2Failure(OptionalGifV2FailureKind.invalidRequest);
    }
    final prior = _reportAttempts[reportId];
    if (prior != null) {
      if (prior != (id, originalQuery)) {
        throw const OptionalGifV2Failure(
          OptionalGifV2FailureKind.invalidRequest,
        );
      }
      return false;
    }
    if (_reportAttempts.length >= 256) return false;
    final body = utf8.encode(
      jsonEncode({
        'version': 1,
        'report_id': reportId,
        'id': id,
        'query': originalQuery,
      }),
    );
    if (body.length > 8192) {
      throw const OptionalGifV2Failure(
        OptionalGifV2FailureKind.requestTooLarge,
      );
    }
    _reportAttempts[reportId] = (id, originalQuery);
    try {
      final reply = await transport.gifPost(
        policy.reportEndpoint,
        account: account,
        isCurrent: current,
        policy: GifHttpPolicy.relayShare(
          searchEndpoint: endpoint,
          reportingEndpoint: policy.reportEndpoint,
        ),
        body: body,
      );
      if (!current() ||
          reply == null ||
          reply.statusCode != 200 ||
          reply.body.length > 1024)
        return false;
      final response = _object(parseOptionalGifJson(reply.body), const {
        'version',
        'accepted',
      });
      return response['version'] is int &&
          response['version'] == 1 &&
          response['accepted'] == true;
    } catch (_) {
      return false;
    }
  }

  @override
  String toString() => 'OptionalGifV2Client(redacted)';
}

OptionalGifV2Page decodeOptionalGifV2Page(
  List<int> bytes, {
  required OptionalGifV2SearchRequest request,
  required OptionalGifV2Attribution attribution,
  required String mediaDelivery,
  Uri? relayEndpoint,
}) {
  if (!const {'direct-provider', 'same-origin-relay'}.contains(mediaDelivery) ||
      mediaDelivery == 'same-origin-relay' && relayEndpoint == null) {
    throw const OptionalGifV2Failure(OptionalGifV2FailureKind.unavailable);
  }
  try {
    final body = _object(parseOptionalGifJson(bytes), const {
      'version',
      'attribution',
      'results',
      'next_cursor',
    });
    if (body['version'] is! int || body['version'] != 2) _invalid();
    attribution.requirePage(body['attribution']);
    final results = body['results'];
    if (results is! List || results.length > request.limit) _invalid();
    final items = <OptionalGifV2Item>[];
    for (final raw in results) {
      final sameOrigin = mediaDelivery == 'same-origin-relay';
      final item = _object(raw, {
        'id',
        'title',
        'preview',
        'media',
        'attribution',
        if (sameOrigin) ...{'source_preview', 'source_media'},
      });
      final id = _text(item['id'], 256);
      final title = _text(item['title'], 512, empty: true);
      final credit = _object(
        item['attribution'],
        const {'provider_id', 'source_label', 'creator_label'},
        optional: const {'creator_label'},
      );
      if (credit['provider_id'] != OptionalGifV2Attribution.providerId)
        _invalid();
      final source = _label(credit['source_label'], 256);
      final creator = credit.containsKey('creator_label')
          ? _label(credit['creator_label'], 128)
          : null;
      final sourceMedia = _message(
        sameOrigin ? item['source_media'] : item['media'],
        id,
        title,
      );
      final sourcePreview = _message(
        sameOrigin ? item['source_preview'] : item['preview'],
        id,
        title,
      );
      final servedMedia = sameOrigin
          ? _served(item['media'], relayEndpoint!, sourceMedia)
          : Uri.parse(sourceMedia.mediaUrl);
      final servedPreview = sameOrigin
          ? _served(item['preview'], relayEndpoint!, sourcePreview)
          : Uri.parse(sourcePreview.mediaUrl);
      items.add(
        OptionalGifV2Item._(
          sourceMedia,
          sourcePreview,
          OptionalGifV2ItemAttribution._(source, creator),
          servedPreview,
          servedMedia,
        ),
      );
    }
    final cursor = body['next_cursor'];
    return OptionalGifV2Page._(
      items,
      cursor == null ? null : _text(cursor, 512, empty: true),
    );
  } catch (_) {
    throw const OptionalGifV2Failure(OptionalGifV2FailureKind.invalidResponse);
  }
}

KlipyMessage _message(Object? raw, String id, String title) {
  final media = _object(
    raw,
    const {'url', 'mime_type', 'width', 'height', 'size_bytes'},
    optional: const {'size_bytes'},
  );
  final width = media['width'],
      height = media['height'],
      size = media['size_bytes'];
  if (media['mime_type'] != 'image/gif' ||
      width is! int ||
      height is! int ||
      width < 1 ||
      height < 1 ||
      width > 2048 ||
      height > 2048 ||
      width * height > 1048576 ||
      media.containsKey('size_bytes') &&
          (size is! int || size < 1 || size > 3000000)) {
    _invalid();
  }
  final url = KlipyMessage.checkedUrl(media['url']);
  return KlipyMessage.fromResult({
    'id': id,
    'title': title,
    'media_formats': {
      'gif': {
        'url': url,
        'dims': [width, height],
        if (media.containsKey('size_bytes')) 'size': size,
      },
    },
  }, format: 'gif');
}

Uri _served(Object? raw, Uri endpoint, KlipyMessage source) {
  final media = _object(
    raw,
    const {'url', 'mime_type', 'width', 'height', 'size_bytes'},
    optional: const {'size_bytes'},
  );
  final width = media['width'],
      height = media['height'],
      size = media['size_bytes'];
  if (media['mime_type'] != 'image/gif' ||
      width is! int ||
      height is! int ||
      width != source.width ||
      height != source.height ||
      media.containsKey('size_bytes') &&
          (size is! int || size < 1 || size > 3000000) ||
      size != source.size)
    _invalid();
  final url = validateCustomIntegrationEndpoint(_text(media['url'], 2048));
  if (url.origin != endpoint.origin) _invalid();
  return url;
}

bool _validReportId(String value) {
  if (!RegExp(r'^[A-Za-z0-9_-]{22}$').hasMatch(value)) return false;
  try {
    final bytes = base64Url.decode('$value==');
    return bytes.length == 16 &&
        base64Url.encode(bytes).replaceAll('=', '') == value;
  } catch (_) {
    return false;
  }
}

Never _failure(GifHttpReply reply) {
  final status = reply.statusCode;
  if (status == 401 || status == 403) {
    throw OptionalGifV2Failure(
      OptionalGifV2FailureKind.authorizationRejected,
      statusCode: status,
    );
  }
  if (reply.body.length > 8192) _invalid();
  try {
    final body = _object(parseOptionalGifJson(reply.body), const {
      'version',
      'error',
    });
    if (body['version'] is! int || body['version'] != 2) _invalid();
    final error = _object(
      body['error'],
      const {'code', 'retry_after_ms'},
      optional: const {'retry_after_ms'},
    );
    final kind = switch ((status, error['code'])) {
      (400, 'invalid_request') => OptionalGifV2FailureKind.invalidRequest,
      (413, 'request_too_large') => OptionalGifV2FailureKind.requestTooLarge,
      (429, 'rate_limited') => OptionalGifV2FailureKind.rateLimited,
      (503, 'service_unavailable') => OptionalGifV2FailureKind.unavailable,
      (501, 'unsupported_version') =>
        OptionalGifV2FailureKind.unsupportedVersion,
      _ => OptionalGifV2FailureKind.invalidResponse,
    };
    final retry = reply.retryAfter;
    throw OptionalGifV2Failure(
      kind,
      statusCode: status,
      retryAfter:
          retry != null &&
              retry >= Duration.zero &&
              retry <= const Duration(seconds: 3600)
          ? retry
          : null,
    );
  } on OptionalGifV2Failure {
    rethrow;
  } catch (_) {
    _invalid();
  }
}

Map<String, dynamic> _object(
  Object? raw,
  Set<String> fields, {
  Set<String> optional = const <String>{},
}) {
  if (raw is! Map<String, dynamic> ||
      raw.keys.any((key) => !fields.contains(key)) ||
      fields.difference(optional).any((key) => !raw.containsKey(key))) {
    _invalid();
  }
  return raw;
}

String _text(Object? raw, int maximum, {bool empty = false}) {
  if (raw is! String ||
      !empty && raw.isEmpty ||
      utf8.encode(raw).length > maximum ||
      raw.runes.any(
        (c) =>
            c < 32 ||
            c >= 127 && c <= 159 ||
            c >= 0x2028 && c <= 0x202e ||
            c >= 0x2066 && c <= 0x2069,
      )) {
    _invalid();
  }
  return raw;
}

String _label(Object? raw, int maximum) {
  final text = _text(raw, maximum);
  if (text.contains('<') ||
      text.contains('>') ||
      text.contains('`') ||
      text.contains('](') ||
      RegExp(r'https?://|www\.', caseSensitive: false).hasMatch(text)) {
    _invalid();
  }
  return text;
}

Never _invalid() =>
    throw const OptionalGifV2Failure(OptionalGifV2FailureKind.invalidResponse);
