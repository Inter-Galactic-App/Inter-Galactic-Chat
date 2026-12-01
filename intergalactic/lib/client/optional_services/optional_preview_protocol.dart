import 'dart:convert';

const _trustedImageOriginKey = 'org.intergalactic.preview.trusted_image_origin';

/// The existing ig.url-preview.v1 profile, projected onto the Matrix preview
/// field names. URLs in a response are data, never another discovery target.
Map<String, Object?>? decodeOptionalPreview(
  Map<String, dynamic> body,
  Uri endpoint,
) {
  if (body['version'] is! int || body['version'] != 1) return null;
  final preview = body['preview'];
  if (preview is! Map<String, dynamic>) return null;
  final result = <String, Object?>{};
  for (final (field, target, limit) in [
    ('title', 'og:title', 1024),
    ('description', 'og:description', 4096),
    ('site_name', 'og:site_name', 256),
    ('canonical_url', 'og:url', 4096),
    ('image_url', 'og:image', 4096),
  ]) {
    final value = preview[field];
    if (value == null) continue;
    if (value is! String || utf8.encode(value).length > limit) return null;
    if (field.endsWith('_url')) {
      final uri = Uri.tryParse(value);
      if (uri == null || !uri.hasAuthority || uri.userInfo.isNotEmpty) {
        return null;
      }
      if (field == 'image_url') {
        if (uri.scheme != 'mxc' &&
            (uri.scheme != 'https' || uri.origin != endpoint.origin)) {
          return null;
        }
        if (uri.scheme == 'https') {
          result[_trustedImageOriginKey] = endpoint.origin;
        }
      } else if (uri.scheme != 'http' && uri.scheme != 'https') {
        return null;
      }
    }
    if (value.trim().isNotEmpty) result[target] = value;
  }
  // Dimensions are descriptive metadata for the already accepted image, not
  // another fetch target. Ignore malformed values and old v1 servers that
  // omit them; never let an untrusted value determine an unbounded layout.
  if (result.containsKey('og:image')) {
    for (final (field, target) in [
      ('image_width', 'og:image:width'),
      ('image_height', 'og:image:height'),
    ]) {
      final value = preview[field];
      if (value is int && value > 0 && value <= 20000) {
        result[target] = value;
      }
    }
  }
  return result.isEmpty ? null : result;
}

/// Returns the HTTPS image that protocol validation proved is served by the
/// selected Optional Services origin, rather than by arbitrary page metadata.
Uri? trustedOptionalPreviewImageUri(Map<String, Object?> response) {
  final rawImage = response['og:image'];
  final trustedOrigin = response[_trustedImageOriginKey];
  if (rawImage is! String || trustedOrigin is! String) return null;
  final image = Uri.tryParse(rawImage);
  if (image == null ||
      image.scheme != 'https' ||
      image.userInfo.isNotEmpty ||
      image.origin != trustedOrigin) {
    return null;
  }
  return image;
}

List<int>? encodeOptionalPreviewRequest(Uri target) {
  if (!['http', 'https'].contains(target.scheme) ||
      !target.hasAuthority ||
      target.host.isEmpty ||
      target.userInfo.isNotEmpty ||
      utf8.encode(target.toString()).length > 4096) {
    return null;
  }
  return utf8.encode(jsonEncode({'version': 1, 'url': target.toString()}));
}
