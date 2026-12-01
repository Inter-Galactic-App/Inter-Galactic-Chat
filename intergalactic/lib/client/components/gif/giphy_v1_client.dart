import 'dart:convert';

import 'giphy_message.dart';

/// The caller owns bounded HTTP/JSON parsing, pinned dialing and I/O settlement.
/// There is deliberately no default network implementation in this adapter.
typedef GiphyRequest = Future<GiphyReply> Function(Uri uri);

final class GiphyReply {
  const GiphyReply(this.status, this.body, {this.retryAfter});
  final int status;
  final Object? body;
  final Duration? retryAfter;
}

final class GiphyRendition {
  const GiphyRendition._(
    this.name,
    this.mediaUrl,
    this.width,
    this.height,
    this.size,
  );
  final String name, mediaUrl;
  final int width, height, size;
  String get mimeType => 'image/gif';
  @override
  String toString() => 'GiphyRendition(redacted)';
}

final class GiphyResult {
  const GiphyResult(this.message, this.preview, this.media, this.actions);
  final GiphyMessage message;
  final GiphyRendition preview, media;
  final GiphyActions actions;
  @override
  String toString() => 'GiphyResult(redacted)';
}

final class GiphyFeed {
  GiphyFeed(Iterable<GiphyResult> items, this.nextOffset)
    : items = List.unmodifiable(items);
  final List<GiphyResult> items;
  final int? nextOffset;
}

enum GiphyAction { seen, click, sent }

/// Action intents are supplied only by the actual UI/send event, never parsing.
/// A held result cannot report under a later account/credential generation.
final class GiphyActions {
  GiphyActions._(this._send);
  final Future<void> Function(GiphyAction action) _send;
  final _seen = <String>{}, _clicks = <String>{}, _sends = <String>{};

  Future<void> _once(
    Set<String> completed,
    String intent,
    GiphyAction action,
  ) async {
    giphyText(intent, 512);
    if (!completed.add(intent)) return;
    // Ambiguous or failed reporting is not replayed automatically.
    await _send(action);
  }

  Future<void> seen(String visibilityIntent) =>
      _once(_seen, visibilityIntent, GiphyAction.seen);
  Future<void> clicked(String clickIntent) =>
      _once(_clicks, clickIntent, GiphyAction.click);
  Future<void> sent(String matrixEventId) {
    if (!matrixEventId.startsWith(r'$') || matrixEventId.length < 2) {
      giphyInvalid('unconfirmed-send');
    }
    return _once(_sends, matrixEventId, GiphyAction.sent);
  }
}

final class GiphyV1Client {
  GiphyV1Client({
    required String credential,
    required String registrationId,
    required GiphyRequest request,
    required bool Function() isCurrent,
    DateTime Function()? clock,
    Iterable<String> sensitiveValues = const [],
  }) : _credential = credential,
       _registrationId = registrationId,
       _request = request,
       _isCurrent = isCurrent,
       _clock = clock ?? DateTime.now,
       _sensitive = List.unmodifiable([
         credential,
         registrationId,
         ...sensitiveValues,
       ]) {
    if (credential.isEmpty ||
        credential.length > 512 ||
        credential.codeUnits.any((c) => c < 33 || c > 126)) {
      giphyInvalid('configuration');
    }
    try {
      if (!RegExp(r'^[A-Za-z0-9_-]{22}$').hasMatch(registrationId) ||
          base64Url.decode('$registrationId==').length != 16 ||
          base64Url
                  .encode(base64Url.decode('$registrationId=='))
                  .replaceAll('=', '') !=
              registrationId) {
        giphyInvalid('configuration');
      }
    } catch (_) {
      giphyInvalid('configuration');
    }
  }

  final String _credential, _registrationId;
  final GiphyRequest _request;
  final bool Function() _isCurrent;
  final DateTime Function() _clock;
  final List<String> _sensitive;

  void _check() {
    try {
      if (!_isCurrent()) giphyInvalid('stale');
    } catch (_) {
      giphyInvalid('stale');
    }
  }

  Uri _api(String path, Map<String, String> parameters) =>
      Uri.https('api.giphy.com', path, {'api_key': _credential, ...parameters});

  Future<GiphyReply> _exchange(Uri uri) async {
    _check();
    final GiphyReply reply;
    try {
      reply = await _request(uri);
    } catch (_) {
      _check();
      giphyInvalid('request');
    }
    _check();
    if (reply.status == 401 || reply.status == 403) {
      throw GiphyRefusal('authorization-rejected', status: reply.status);
    }
    if (reply.status == 429) {
      final retry = reply.retryAfter;
      if (retry != null &&
          (retry.isNegative || retry > const Duration(seconds: 3600))) {
        giphyInvalid('unsupported-delay');
      }
      throw GiphyRefusal('rate-limited', status: 429, retryAfter: retry);
    }
    if (reply.status != 200) {
      throw GiphyRefusal('service-unavailable', status: reply.status);
    }
    return reply;
  }

  Future<GiphyFeed> search(String query, {int offset = 0, int limit = 24}) {
    giphyText(query, 256);
    if (query.trim().isEmpty) giphyInvalid('query');
    return _feed('/v1/gifs/search', offset, limit, query: query);
  }

  Future<GiphyFeed> trending({int offset = 0, int limit = 24}) =>
      _feed('/v1/gifs/trending', offset, limit);

  Future<GiphyFeed> _feed(
    String path,
    int offset,
    int limit, {
    String? query,
  }) async {
    giphyInteger(offset, 0, 4999);
    giphyInteger(limit, 1, 24);
    final reply = await _exchange(
      _api(path, {
        if (query != null) 'q': query,
        'limit': '$limit',
        'offset': '$offset',
      }),
    );
    final root = _root(reply.body);
    final data = root['data'];
    if (data is! List || data.length > limit) giphyInvalid('unsupported-feed');
    final pagination = _map(root['pagination']);
    final actualOffset = giphyInteger(pagination['offset'], 0, 4999);
    final count = giphyInteger(pagination['count'], 0, 24);
    final total = giphyInteger(pagination['total_count'], 0, 9007199254740991);
    if (actualOffset != offset ||
        count != data.length ||
        total < offset + count) {
      giphyInvalid('unsupported-feed');
    }
    final items = <GiphyResult>[];
    for (final value in data) {
      items.add(_result(value));
    }
    _check();
    final next = offset + count;
    return GiphyFeed(
      items,
      count > 0 && next < total && next <= 4999 ? next : null,
    );
  }

  /// Recipient resolution uses this client's credential, never sender context.
  Future<GiphyResult> resolve(GiphyMessage expected) async {
    final reply = await _exchange(_api('/v1/gifs/${giphyId(expected.id)}', {}));
    final result = _result(_root(reply.body)['data']);
    if (result.message.id != expected.id ||
        result.message.canonicalLink != expected.canonicalLink) {
      giphyInvalid('selection-mismatch');
    }
    _check();
    return result;
  }

  Map<String, dynamic> _root(Object? value) {
    final root = giphyObject(value, {'data', 'meta', 'pagination'});
    if (root.containsKey('meta')) {
      final meta = _map(root['meta']);
      if (meta['status'] is! int || meta['status'] != 200)
        giphyInvalid('unsupported-feed');
    }
    return root;
  }

  Map<String, dynamic> _map(Object? value) {
    if (value is! Map || value.keys.any((key) => key is! String))
      giphyInvalid('unsupported-feed');
    return Map<String, dynamic>.from(value);
  }

  int _integer(Object? value) {
    if (value is String) {
      if (!RegExp(r'^[0-9]{1,16}$').hasMatch(value))
        giphyInvalid('unsupported-feed');
      value = int.tryParse(value);
    }
    return giphyInteger(value, 1, 9007199254740991);
  }

  GiphyResult _result(Object? value) {
    final raw = _map(value);
    if (raw['type'] != 'gif' ||
        (raw.containsKey('is_sticker') && raw['is_sticker'] != 0)) {
      giphyInvalid('unsupported-feed');
    }
    final id = giphyId(raw['id']);
    final link = GiphyPolicy.canonicalLink(
      raw['url'],
      id,
      sensitiveValues: _sensitive,
    );
    final images = _map(raw['images']);
    final preview = _select(images, const ['fixed_width_small', 'fixed_width']);
    final media = _select(images, const [
      'fixed_width',
      'downsized',
      'original',
    ]);
    final message = GiphyMessage.create(
      id: id,
      canonicalLink: link,
      title: raw.containsKey('title')
          ? giphyText(
              raw['title'],
              512,
              empty: true,
              sensitiveValues: _sensitive,
            )
          : null,
      description: raw.containsKey('alt_text')
          ? giphyText(
              raw['alt_text'],
              1024,
              empty: true,
              sensitiveValues: _sensitive,
            )
          : null,
      width: media.width,
      height: media.height,
      sensitiveValues: _sensitive,
    );
    final analytics = _map(raw['analytics']);
    final tracking = <GiphyAction, Uri>{};
    for (final entry in const {
      GiphyAction.seen: 'onload',
      GiphyAction.click: 'onclick',
      GiphyAction.sent: 'onsent',
    }.entries) {
      final data = giphyObject(analytics[entry.value], {'url'});
      tracking[entry.key] = _tracking(data['url'], entry.key);
    }
    return GiphyResult(
      message,
      preview,
      media,
      GiphyActions._((action) async {
        _check();
        final original = tracking[action]!;
        final stamp = giphyInteger(
          _clock().toUtc().millisecondsSinceEpoch,
          0,
          9007199254740991,
        );
        // Append the documented local fields without re-encoding opaque data.
        final uri = Uri.parse(
          '${original.toString()}&customer_id=$_registrationId&ts=$stamp',
        );
        if (utf8.encode(uri.toString()).length > 8192) giphyInvalid('report');
        await _exchange(uri);
      }),
    );
  }

  GiphyRendition _select(
    Map<String, dynamic> images,
    List<String> preferences,
  ) {
    for (final name in preferences) {
      if (!images.containsKey(name)) continue;
      final data = _map(images[name]);
      final url = GiphyPolicy.mediaUrl(
        data['url'],
        sensitiveValues: _sensitive,
      );
      final width = _integer(data['width']);
      final height = _integer(data['height']);
      final size = _integer(data['size']);
      if (width > 16384 || height > 16384) giphyInvalid('unsupported-feed');
      if (size > GiphyPolicy.maxMediaBytes ||
          width * height > GiphyPolicy.maxPixels)
        continue;
      return GiphyRendition._(name, url, width, height, size);
    }
    giphyInvalid('unsupported-feed');
  }

  Uri _tracking(Object? value, GiphyAction action) {
    final original = giphyText(value, 8192, sensitiveValues: _sensitive);
    final uri = Uri.tryParse(original);
    if (uri == null ||
        !(original.startsWith(
              'https://giphy-analytics.giphy.com/v2/pingback_simple?',
            ) ||
            original.startsWith(
              'https://giphy-analytics.giphy.com:443/v2/pingback_simple?',
            )) ||
        uri.scheme != 'https' ||
        uri.host != 'giphy-analytics.giphy.com' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        uri.path != '/v2/pingback_simple' ||
        uri.queryParametersAll.length != 2 ||
        !uri.queryParametersAll.keys.every(
          const {'analytics_response_payload', 'action_type'}.contains,
        ) ||
        uri.queryParametersAll.values.any((values) => values.length != 1)) {
      giphyInvalid('report');
    }
    final rawNames = original
        .substring(original.indexOf('?') + 1)
        .split('&')
        .map((p) => p.split('=').first);
    if (rawNames.any((name) => name.contains('%') || name.contains('+')))
      giphyInvalid('report');
    giphyText(
      uri.queryParameters['analytics_response_payload'],
      4096,
      sensitiveValues: _sensitive,
    );
    final expected = switch (action) {
      GiphyAction.seen => 'SEEN',
      GiphyAction.click => 'CLICK',
      GiphyAction.sent => 'SENT',
    };
    if (uri.queryParameters['action_type'] != expected) giphyInvalid('report');
    return uri;
  }

  @override
  String toString() => 'GiphyV1Client(redacted)';
}
