/// Browser metadata transport policy. Fetch still relies on browser CORS and
/// cannot enforce native DNS pinning, so this is not platform qualification.
final class OptionalWebDiscoveryPolicy {
  static const credentials = 'omit';
  static const redirect = 'error';
  static const cache = 'no-store';

  static bool allows(Uri uri) =>
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasQuery &&
      !uri.hasFragment;
}
