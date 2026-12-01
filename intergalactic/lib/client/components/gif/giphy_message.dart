import 'dart:convert';

/// Fixed, redacted failure. Provider bodies, URLs and keys are never diagnostics.
final class GiphyRefusal implements Exception {
  const GiphyRefusal(this.reason, {this.status, this.retryAfter});
  final String reason;
  final int? status;
  final Duration? retryAfter;
  @override
  String toString() => 'GIPHY content unavailable ($reason)';
}

Never giphyInvalid([String reason = 'unsupported-selection']) =>
    throw GiphyRefusal(reason);

Map<String, dynamic> giphyObject(Object? value, Set<String> keys) {
  if (value is! Map ||
      value.keys.any((key) => key is! String || !keys.contains(key))) {
    giphyInvalid();
  }
  return Map<String, dynamic>.from(value);
}

String giphyText(
  Object? value,
  int limit, {
  bool empty = false,
  Iterable<String> sensitiveValues = const [],
}) {
  if (value is! String ||
      (!empty && value.isEmpty) ||
      utf8.encode(value).length > limit ||
      value.runes.any(
        (c) =>
            c < 32 ||
            (c >= 127 && c <= 159) ||
            (c >= 0xd800 && c <= 0xdfff) ||
            (c >= 0x2028 && c <= 0x202e) ||
            (c >= 0x2066 && c <= 0x2069),
      ) ||
      sensitiveValues.where((s) => s.isNotEmpty).any(value.contains)) {
    giphyInvalid();
  }
  return value;
}

String giphyId(Object? value) {
  final id = giphyText(value, 128);
  if (!RegExp(r'^[A-Za-z0-9]{1,128}$').hasMatch(id)) giphyInvalid();
  return id;
}

int giphyInteger(Object? value, int minimum, int maximum) {
  if (value is! int || value < minimum || value > maximum) giphyInvalid();
  return value;
}

/// GIPHY policy is separate from Klipy's query-free URL policy.
final class GiphyPolicy {
  static const mediaHosts = {
    'media.giphy.com',
    'media0.giphy.com',
    'media1.giphy.com',
    'media2.giphy.com',
    'media3.giphy.com',
    'media4.giphy.com',
  };
  static const maxMediaBytes = 3000000;
  static const maxPixels = 1048576;

  static Uri _uri(String original, Set<String> hosts) {
    final uri = Uri.tryParse(original);
    if (uri == null ||
        uri.scheme != 'https' ||
        !hosts.contains(uri.host) ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        !hosts.any(
          (host) =>
              original.startsWith('https://$host/') ||
              original.startsWith('https://$host:443/'),
        )) {
      giphyInvalid();
    }
    try {
      final rawPath = original
          .substring(original.indexOf('/', 8))
          .split('?')
          .first;
      final path = Uri.decodeComponent(rawPath);
      giphyText(path, 4096);
      if (path.contains('\\') ||
          path.contains('%') ||
          path.split('/').any((part) => part == '.' || part == '..')) {
        giphyInvalid();
      }
    } catch (_) {
      giphyInvalid();
    }
    return uri;
  }

  static String canonicalLink(
    Object? value,
    String id, {
    Iterable<String> sensitiveValues = const [],
  }) {
    final original = giphyText(value, 2048, sensitiveValues: sensitiveValues);
    final uri = _uri(original, const {'giphy.com'});
    final slug = uri.path.startsWith('/gifs/') ? uri.path.substring(6) : '';
    if (uri.hasQuery ||
        !RegExp(r'^[A-Za-z0-9-]{1,256}$').hasMatch(slug) ||
        !(slug == id || slug.endsWith('-$id'))) {
      giphyInvalid();
    }
    return original;
  }

  /// Returns the exact original URL; never reconstructs or strips its query.
  static String mediaUrl(
    Object? value, {
    Iterable<String> sensitiveValues = const [],
  }) {
    final original = giphyText(value, 4096, sensitiveValues: sensitiveValues);
    final uri = _uri(original, mediaHosts);
    if (uri.toString() != original) giphyInvalid();
    if (!uri.path.startsWith('/media/')) giphyInvalid();
    if (uri.hasQuery) {
      final query = original.substring(original.indexOf('?') + 1);
      final pairs = query.split('&');
      if (utf8.encode(query).length > 2048 || pairs.length > 16) giphyInvalid();
      final names = <String>{};
      for (final pair in pairs) {
        final separator = pair.indexOf('=');
        if (separator < 1) giphyInvalid();
        final name = pair.substring(0, separator);
        if (!const {'cid', 'rid', 'ct'}.contains(name) || !names.add(name)) {
          giphyInvalid();
        }
        try {
          giphyText(
            Uri.decodeQueryComponent(pair.substring(separator + 1)),
            1024,
            empty: true,
            sensitiveValues: sensitiveValues,
          );
        } catch (_) {
          giphyInvalid();
        }
      }
    }
    return original;
  }
}

/// Matrix data only. No media URL, credential or analytics context is retained.
final class GiphyMessage {
  static const namespace = 'space.ourgalaxy.intergalactic.giphy';
  const GiphyMessage._(
    this.id,
    this.canonicalLink,
    this.title,
    this.description,
    this.width,
    this.height,
  );
  final String id, canonicalLink;
  final String? title, description;
  final int? width, height;

  factory GiphyMessage.create({
    required String id,
    required String canonicalLink,
    String? title,
    String? description,
    int? width,
    int? height,
    Iterable<String> sensitiveValues = const [],
  }) => GiphyMessage.read({
    'version': 1,
    'provider': 'giphy',
    'gif_id': id,
    'canonical_link': canonicalLink,
    if (title != null || description != null || width != null || height != null)
      'display': {
        if (title != null) 'title': title,
        if (description != null) 'description': description,
        if (width != null) 'width': width,
        if (height != null) 'height': height,
      },
  }, sensitiveValues: sensitiveValues);

  factory GiphyMessage.read(
    Object? value, {
    Iterable<String> sensitiveValues = const [],
  }) {
    final data = giphyObject(value, {
      'version',
      'provider',
      'gif_id',
      'canonical_link',
      'display',
    });
    try {
      if (utf8.encode(jsonEncode(data)).length > 4096) giphyInvalid();
    } catch (_) {
      giphyInvalid();
    }
    if (data['version'] is! int ||
        data['version'] != 1 ||
        data['provider'] != 'giphy') {
      giphyInvalid();
    }
    final id = giphyId(data['gif_id']);
    final link = GiphyPolicy.canonicalLink(
      data['canonical_link'],
      id,
      sensitiveValues: sensitiveValues,
    );
    String? title, description;
    int? width, height;
    if (data.containsKey('display')) {
      final display = giphyObject(data['display'], {
        'title',
        'description',
        'width',
        'height',
      });
      if (display.containsKey('title')) {
        title = giphyText(
          display['title'],
          512,
          empty: true,
          sensitiveValues: sensitiveValues,
        );
      }
      if (display.containsKey('description')) {
        description = giphyText(
          display['description'],
          1024,
          empty: true,
          sensitiveValues: sensitiveValues,
        );
      }
      if (display.containsKey('width') != display.containsKey('height'))
        giphyInvalid();
      if (display.containsKey('width')) {
        width = giphyInteger(display['width'], 1, 16384);
        height = giphyInteger(display['height'], 1, 16384);
      }
    }
    return GiphyMessage._(id, link, title, description, width, height);
  }

  Map<String, Object?> toContent() => {
    'msgtype': 'm.text',
    'body': 'GIF from GIPHY\n$canonicalLink',
    namespace: {
      'version': 1,
      'provider': 'giphy',
      'gif_id': id,
      'canonical_link': canonicalLink,
      if (title != null ||
          description != null ||
          width != null ||
          height != null)
        'display': {
          if (title != null) 'title': title,
          if (description != null) 'description': description,
          if (width != null) 'width': width,
          if (height != null) 'height': height,
        },
    },
  };

  bool hasSameContentAs(GiphyMessage other) =>
      (id, canonicalLink, title, description, width, height) ==
      (
        other.id,
        other.canonicalLink,
        other.title,
        other.description,
        other.width,
        other.height,
      );

  @override
  String toString() => 'GiphyMessage(redacted)';
}

final class GiphyEnvelope {
  const GiphyEnvelope._(this.present, this.message);
  final bool present;
  final GiphyMessage? message;

  factory GiphyEnvelope.read(
    Map<String, dynamic> content, {
    Iterable<String> sensitiveValues = const [],
  }) {
    if (!content.containsKey(GiphyMessage.namespace))
      return const GiphyEnvelope._(false, null);
    try {
      final message = GiphyMessage.read(
        content[GiphyMessage.namespace],
        sensitiveValues: sensitiveValues,
      );
      if (content['msgtype'] != 'm.text' ||
          content['body'] != 'GIF from GIPHY\n${message.canonicalLink}' ||
          content.containsKey('formatted_body') ||
          content.containsKey('space.ourgalaxy.intergalactic.klipy')) {
        giphyInvalid();
      }
      return GiphyEnvelope._(true, message);
    } catch (_) {
      return const GiphyEnvelope._(true, null);
    }
  }
}
