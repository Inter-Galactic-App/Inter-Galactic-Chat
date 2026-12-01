/// Browser POST policy for the authenticated GIF client document.
/// A same-origin Fetch also sends cookies unless credentials is explicitly omit.
final class GifOpenIdWebPolicy {
  static const method = 'POST';
  static const credentials = 'omit';
  static const redirect = 'error';
  static const cache = 'no-store';

  static Map<String, String> headers(String token) => {
    'Authorization': 'Bearer $token',
    'Accept': 'application/json',
  };
}
