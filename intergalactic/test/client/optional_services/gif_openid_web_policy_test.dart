import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/gif_openid_web_policy.dart';

void main() {
  test(
    'authenticated browser POST omits credentials and never includes Cookie',
    () {
      expect(GifOpenIdWebPolicy.method, 'POST');
      expect(GifOpenIdWebPolicy.credentials, 'omit');
      expect(GifOpenIdWebPolicy.redirect, 'error');
      expect(GifOpenIdWebPolicy.cache, 'no-store');
      final headers = GifOpenIdWebPolicy.headers('SYNTHETIC_PROOF');
      expect(headers['Authorization'], 'Bearer SYNTHETIC_PROOF');
      expect(
        headers.keys.map((key) => key.toLowerCase()),
        isNot(contains('cookie')),
      );
      expect(headers.keys, hasLength(2));
    },
  );
}
