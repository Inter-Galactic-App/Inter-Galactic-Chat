import 'dart:convert';
import 'klipy_diagnostics.dart';

final class KlipyRefusal implements Exception {
  final String reason;
  final KlipyRefusalStage stage;
  const KlipyRefusal(
    this.reason, {
    this.stage = KlipyRefusalStage.unsupportedSelection,
  });
  @override
  String toString() => 'KLIPY content unavailable ($reason)';
}

final class KlipyMessage {
  static const namespace = 'space.ourgalaxy.intergalactic.klipy';
  static const maxMediaBytes = 3000000;
  static const formats = {'gif', 'mediumgif', 'tinygif', 'nanogif'};
  final String id, format, mediaUrl;
  final int width, height;
  final int? size;
  final num? duration;
  final String? title, description, itemUrl;

  const KlipyMessage._(
    this.id,
    this.format,
    this.mediaUrl,
    this.width,
    this.height,
    this.size,
    this.duration,
    this.title,
    this.description,
    this.itemUrl,
  );

  bool hasSameContentAs(KlipyMessage other) =>
      (
        id,
        format,
        mediaUrl,
        width,
        height,
        size,
        duration,
        title,
        description,
        itemUrl,
      ) ==
      (
        other.id,
        other.format,
        other.mediaUrl,
        other.width,
        other.height,
        other.size,
        other.duration,
        other.title,
        other.description,
        other.itemUrl,
      );

  static Never _refuse([
    KlipyRefusalStage stage = KlipyRefusalStage.unsupportedSelection,
  ]) => throw KlipyRefusal('unsupported-selection', stage: stage);

  static void _keys(
    Map value,
    Set<String> allowed, {
    KlipyRefusalStage stage = KlipyRefusalStage.entryUnknownField,
  }) {
    if (value.keys.any((key) => key is! String || !allowed.contains(key)))
      _refuse(stage);
  }

  static String _text(
    dynamic value,
    int limit,
    Iterable<String> sensitive, {
    bool empty = false,
  }) {
    if (value is! String ||
        (!empty && value.isEmpty) ||
        utf8.encode(value).length > limit ||
        value.runes.any(
          (c) =>
              c < 32 ||
              (c >= 127 && c <= 159) ||
              (c >= 0x2028 && c <= 0x202e) ||
              (c >= 0x2066 && c <= 0x2069),
        ))
      _refuse(KlipyRefusalStage.text);
    if (sensitive.where((s) => s.isNotEmpty).any(value.contains))
      _refuse(KlipyRefusalStage.sensitive);
    return value;
  }

  static String checkedUrl(
    dynamic value, {
    bool item = false,
    Iterable<String> sensitiveValues = const [],
  }) {
    final original = _text(value, 4096, sensitiveValues);
    if (RegExp(r'\s').hasMatch(original) || !original.startsWith('https://'))
      _refuse(KlipyRefusalStage.urlEncoding);
    final uri = Uri.tryParse(original);
    final hosts = item
        ? {'klipy.com'}
        : {'static.klipy.com', 'static1.klipy.com', 'static2.klipy.com'};
    if (uri?.hasQuery == true) _refuse(KlipyRefusalStage.urlQuery);
    if (uri == null ||
        !hosts.contains(uri.host) ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443 ||
        uri.hasQuery ||
        uri.hasFragment ||
        !hosts.any(
          (host) =>
              original.startsWith('https://$host/') ||
              original.startsWith('https://$host:443/'),
        ))
      _refuse(KlipyRefusalStage.urlHost);
    String decoded;
    // Uri parsing normalizes dot segments, so inspect the original path first.
    try {
      decoded = Uri.decodeComponent(
        original.substring(original.indexOf('/', 8)),
      );
    } catch (_) {
      _refuse(KlipyRefusalStage.urlEncoding);
    }
    _text(decoded, 4096, sensitiveValues);
    if (decoded.contains('%') ||
        decoded.contains('\\') ||
        decoded.split('/').any((part) => part == '.' || part == '..'))
      _refuse(KlipyRefusalStage.urlEncoding);
    if (RegExp(
      r'(^|[/;=])(?:api|apikey|api_key|key|token|secret|auth|authorization|bearer|session|access_token|refresh_token)(?:[/;=]|$)',
      caseSensitive: false,
    ).hasMatch(decoded))
      _refuse(KlipyRefusalStage.sensitive);
    return original;
  }

  factory KlipyMessage.fromResult(
    Map<String, dynamic> result, {
    required String format,
    Iterable<String> sensitiveValues = const [],
  }) {
    _keys(result, {
      'id',
      'title',
      'content_description',
      'itemurl',
      'media_formats',
      'created',
      'tags',
      'bg_color',
      'hasaudio',
      'hascaption',
      'flags',
      'url',
      'content_description_source',
    });
    if (result.containsKey('hasaudio') && result['hasaudio'] != false)
      _refuse(KlipyRefusalStage.audio);
    if (result.containsKey('content_description_source') &&
        result['content_description_source'] != '')
      _refuse(KlipyRefusalStage.source);
    if (result.containsKey('flags') &&
        result['flags'] != '' &&
        !(result['flags'] is List && (result['flags'] as List).isEmpty))
      _refuse(KlipyRefusalStage.flags);
    if (!formats.contains(format) || result['media_formats'] is! Map)
      _refuse(KlipyRefusalStage.formatType);
    final media = (result['media_formats'] as Map)[format];
    if (media is! Map) _refuse(KlipyRefusalStage.formatType);
    _keys(media, {
      'url',
      'dims',
      'duration',
      'size',
      'preview',
    }, stage: KlipyRefusalStage.formatUnknownField);
    if (media.containsKey('preview') && media['preview'] != '')
      _refuse(KlipyRefusalStage.preview);
    return KlipyMessage._fromFields(result, media, format, sensitiveValues);
  }

  factory KlipyMessage._fromFields(
    Map result,
    Map media,
    String format,
    Iterable<String> sensitive,
  ) {
    final id = _text(result['id'], 256, sensitive);
    if (!formats.contains(format)) _refuse(KlipyRefusalStage.formatType);
    final url = checkedUrl(media['url'], sensitiveValues: sensitive);
    final dims = media['dims'];
    if (dims is! List ||
        dims.length != 2 ||
        dims.any((v) => v is! int || v <= 0 || v > 2048))
      _refuse(KlipyRefusalStage.dimensions);
    final size = media['size'];
    final duration = media['duration'];
    if (media.containsKey('duration') &&
        (duration is! num ||
            !duration.isFinite ||
            duration < 0 ||
            duration > 120))
      _refuse(KlipyRefusalStage.duration);
    String? optional(String key, int limit) => result.containsKey(key)
        ? _text(result[key], limit, sensitive, empty: true)
        : null;
    final title = optional('title', 1024);
    final description = optional('content_description', 2048);
    final item = result.containsKey('itemurl')
        ? checkedUrl(result['itemurl'], item: true, sensitiveValues: sensitive)
        : null;
    // Check size last: a typed oversized-only refusal may authorize trying a
    // smaller format, but must never hide invalid duration, text or item links.
    if (media.containsKey('size') &&
        (size is! int || size < 0 || size > maxMediaBytes))
      _refuse(KlipyRefusalStage.mediaSize);
    return KlipyMessage._(
      id,
      format,
      url,
      dims[0],
      dims[1],
      size,
      duration,
      title,
      description,
      item,
    );
  }

  Map<String, dynamic> toContent() => {
    'msgtype': 'm.text',
    'body': 'GIF from KLIPY\n$mediaUrl',
    namespace: {
      'version': 1,
      'provider': 'klipy',
      'api': 'klipy-compatible-v2',
      'id': id,
      'format': format,
      'media': {
        'url': mediaUrl,
        'dims': [width, height],
        if (size != null) 'size': size,
      },
      if (title != null) 'title': title,
      if (description != null) 'content_description': description,
      if (itemUrl != null) 'itemurl': itemUrl,
    },
  };

  @override
  String toString() => 'KlipyMessage(redacted)';
}

final class KlipyEnvelope {
  final bool present;
  final KlipyMessage? message;
  const KlipyEnvelope._(this.present, this.message);

  factory KlipyEnvelope.read(
    Map<String, dynamic> content, {
    Iterable<String> sensitiveValues = const [],
  }) {
    if (!content.containsKey(KlipyMessage.namespace))
      return const KlipyEnvelope._(false, null);
    try {
      final value = content[KlipyMessage.namespace];
      if (value is! Map ||
          content['msgtype'] != 'm.text' ||
          [
            'format',
            'formatted_body',
            'url',
            'file',
            'info',
          ].any(content.containsKey))
        KlipyMessage._refuse();
      KlipyMessage._keys(value, {
        'version',
        'provider',
        'api',
        'id',
        'format',
        'media',
        'title',
        'content_description',
        'itemurl',
      });
      if (value['version'] is! int ||
          value['version'] != 1 ||
          value['provider'] != 'klipy' ||
          value['api'] != 'klipy-compatible-v2' ||
          value['format'] is! String ||
          value['media'] is! Map)
        KlipyMessage._refuse();
      final media = value['media'] as Map;
      KlipyMessage._keys(media, {'url', 'dims', 'duration', 'size'});
      final message = KlipyMessage._fromFields(
        value,
        media,
        value['format'],
        sensitiveValues,
      );
      if (content['body'] != 'GIF from KLIPY\n${message.mediaUrl}')
        KlipyMessage._refuse();
      return KlipyEnvelope._(true, message);
    } catch (_) {
      return const KlipyEnvelope._(true, null);
    }
  }
}
