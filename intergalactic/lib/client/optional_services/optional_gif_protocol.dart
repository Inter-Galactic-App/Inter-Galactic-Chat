import 'dart:convert';

import 'package:intergalactic/config/account_integration_settings.dart';

/// Semantic ig.gif.v1 models only. This does not read HTTP, enforce wire/body
/// budgets, establish provider permission, or authorize image loading.
class OptionalGifSearchRequest {
  factory OptionalGifSearchRequest({
    required String query,
    int limit = 24,
    String? cursor,
  }) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) _invalid();
    return OptionalGifSearchRequest._(
      _string(trimmed, 256),
      _integer(limit, 1, maximum: 24),
      cursor == null ? null : _string(cursor, 512),
    );
  }
  const OptionalGifSearchRequest._(this.query, this.limit, this.cursor);
  final String query;
  final int limit;
  final String? cursor;
  Map<String, Object?> toJson() => Map.unmodifiable({
    'version': 1,
    'query': query,
    'limit': limit,
    'cursor': cursor,
  });
}

/// Already-decoded injected data, not a raw-response reader. Future transport
/// must enforce its separately accepted byte/JSON/header/deadline contract first.
class OptionalGifReply {
  const OptionalGifReply({required this.status, required this.body});
  final int status;
  final Object? body;
}

sealed class OptionalGifOutcome {
  const OptionalGifOutcome();
}

class OptionalGifPage extends OptionalGifOutcome {
  OptionalGifPage._(Iterable<OptionalGifItem> items, this.nextCursor)
    : items = List.unmodifiable(items);
  final List<OptionalGifItem> items;
  final String? nextCursor;
}

class OptionalGifItem {
  const OptionalGifItem._(this.id, this.title, this.preview, this.media);
  final String id;
  final String title;
  final OptionalGifMedia preview;
  final OptionalGifMedia media;
}

/// Untrusted hints. Dimensions/advertised size are never allocation authority.
class OptionalGifMedia {
  const OptionalGifMedia._(
    this.url,
    this.mimeType,
    this.width,
    this.height,
    this.sizeBytes,
  );
  final Uri url;
  final String mimeType;
  final int width;
  final int height;
  final int? sizeBytes;
}

enum OptionalGifFailureKind {
  invalidRequest,
  requestTooLarge,
  rateLimited,
  serviceUnavailable,
  unsupportedVersion,
  authorizationRejected,
  capabilityGone,
  invalidResponse,
  exchangeFailed,
}

class OptionalGifFailure extends OptionalGifOutcome {
  const OptionalGifFailure(this.kind, {this.bodyRetryAfter});
  final OptionalGifFailureKind kind;

  /// Body hint only: a future HTTP layer must prefer a valid Retry-After header.
  final Duration? bodyRetryAfter;
}

OptionalGifOutcome decodeOptionalGifReply(
  OptionalGifReply reply, {
  required OptionalGifSearchRequest request,
  required Uri endpoint,
}) {
  if (reply.status == 401 || reply.status == 403) {
    return const OptionalGifFailure(
      OptionalGifFailureKind.authorizationRejected,
    );
  }
  if (reply.status == 404 || reply.status == 410) {
    return const OptionalGifFailure(OptionalGifFailureKind.capabilityGone);
  }
  final body = _map(reply.body);
  _integer(body['version'], 1, maximum: 1);
  if (reply.status != 200) {
    final error = _map(body['error']);
    final kind = switch ((reply.status, error['code'])) {
      (400, 'invalid_request') => OptionalGifFailureKind.invalidRequest,
      (413, 'request_too_large') => OptionalGifFailureKind.requestTooLarge,
      (429, 'rate_limited') => OptionalGifFailureKind.rateLimited,
      (503, 'service_unavailable') => OptionalGifFailureKind.serviceUnavailable,
      (501, 'unsupported_version') => OptionalGifFailureKind.unsupportedVersion,
      _ => _invalid(),
    };
    final retry = error.containsKey('retry_after_ms')
        ? Duration(
            milliseconds: _integer(
              error['retry_after_ms'],
              1000,
              maximum: 3600000,
            ),
          )
        : null;
    return OptionalGifFailure(kind, bodyRetryAfter: retry);
  }
  final results = body['results'];
  if (results is! List || results.length > request.limit) _invalid();
  final origin = validateCustomIntegrationEndpoint(endpoint.toString()).origin;
  final items = <OptionalGifItem>[];
  for (final value in results) {
    final item = _map(value);
    items.add(
      OptionalGifItem._(
        _string(item['id'], 256),
        _string(item['title'], 512),
        _media(item['preview'], origin, preview: true),
        _media(item['media'], origin, preview: false),
      ),
    );
  }
  final cursor = body['next_cursor'];
  return OptionalGifPage._(items, cursor == null ? null : _string(cursor, 512));
}

OptionalGifMedia _media(Object? value, String origin, {required bool preview}) {
  final data = _map(value);
  final url = validateCustomIntegrationEndpoint(_string(data['url'], 2048));
  if (url.origin != origin) _invalid();
  final mime = _string(data['mime_type'], 64);
  final allowed = preview
      ? const {'image/webp', 'image/gif', 'image/png', 'image/jpeg'}
      : const {'image/gif', 'image/webp'};
  if (!allowed.contains(mime)) _invalid();
  return OptionalGifMedia._(
    url,
    mime,
    _integer(data['width'], 1, maximum: 16384),
    _integer(data['height'], 1, maximum: 16384),
    data.containsKey('size_bytes') ? _integer(data['size_bytes'], 1) : null,
  );
}

Map<String, dynamic> _map(Object? value) {
  if (value is! Map<String, dynamic>) _invalid();
  return value;
}

String _string(Object? value, int maxBytes) {
  if (value is! String ||
      value.length > maxBytes ||
      utf8.encode(value).length > maxBytes)
    _invalid();
  return value;
}

int _integer(Object? value, int minimum, {int? maximum}) {
  if (value is! int || value < minimum || maximum != null && value > maximum)
    _invalid();
  return value;
}

Never _invalid() => throw const FormatException('Invalid ig.gif.v1 data.');
