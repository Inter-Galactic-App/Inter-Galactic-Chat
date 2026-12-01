part 'optional_service_address_ranges.dart';

/// Eligibility only for the inactive anonymous optional-service transport.
///
/// This does not authorize a hostname or prove a connection is pinned. Matrix
/// and explicit legacy/Custom traffic must not inherit this address policy.
class OptionalServiceAddressPolicy {
  const OptionalServiceAddressPolicy();

  static const policyId = 'ig-optional-public-address-v1';
  static const digest =
      'fdc606cd4ebda6f9dd0f5d1b73cf54d5574ea1475d648b098479560758f14698';
  static const maxRawAnswers = 16;

  static final _v4Denied = _ipv4Deny.map(_Subnet.parse).toList(growable: false);
  static final _v6Allowed = _ipv6Allow
      .map(_Subnet.parse)
      .toList(growable: false);
  static final _v6Denied = _ipv6Deny.map(_Subnet.parse).toList(growable: false);

  /// Accepts only strict numeric text, never hostnames or URL syntax.
  bool allows(String text) {
    final bytes = _parseAddress(text);
    if (bytes == null) return false;
    return allowsBytes(bytes, family: bytes.length == 4 ? 4 : 6);
  }

  /// [family] is the resolver's original family (4 or 6), not inferred after
  /// downcasting. A supplied zone, including an empty one, always fails closed.
  bool allowsBytes(List<int> bytes, {required int family, String? zone}) {
    if (zone != null || (family != 4 && family != 6)) return false;
    if (bytes.length != (family == 4 ? 4 : 16)) return false;
    if (bytes.any((byte) => byte < 0 || byte > 255)) return false;
    if (family == 4) return !_v4Denied.any((range) => range.contains(bytes));
    // Preserve mapped-family refusal even if a future allow list changes.
    if (bytes.take(10).every((byte) => byte == 0) &&
        bytes[10] == 255 &&
        bytes[11] == 255)
      return false;
    return !_v6Denied.any((range) => range.contains(bytes)) &&
        _v6Allowed.any((range) => range.contains(bytes));
  }

  /// Validates the complete bounded raw collection before reporting success.
  /// Duplicates consume the same cap; callers may deduplicate only afterwards.
  /// A partially failed collection is unavailable, not a safe-looking subset.
  bool allowsAll(Iterable<String> addresses) {
    var count = 0;
    try {
      for (final address in addresses) {
        count++;
        if (count > maxRawAnswers || !allows(address)) return false;
      }
    } catch (_) {
      return false;
    }
    return count > 0;
  }
}

final _decimalOctet = RegExp(r'(?:0|[1-9][0-9]{0,2})');
final _hexWord = RegExp(r'[0-9a-fA-F]{1,4}');

bool _matchesWhole(RegExp pattern, String text) {
  final match = pattern.matchAsPrefix(text);
  return match != null && match.end == text.length;
}

List<int>? _parseAddress(String text) {
  if (text.isEmpty || text.length > 39) return null;
  if (!text.contains(':')) {
    final octets = text.split('.');
    if (octets.length != 4) return null;
    final bytes = <int>[];
    for (final octet in octets) {
      if (!_matchesWhole(_decimalOctet, octet)) return null;
      final value = int.parse(octet);
      if (value > 255) return null;
      bytes.add(value);
    }
    return bytes;
  }

  final halves = text.split('::');
  if (halves.length > 2) return null;
  List<String> words(String half) => half.isEmpty ? [] : half.split(':');
  final left = words(halves[0]);
  final right = halves.length == 2 ? words(halves[1]) : <String>[];
  final count = left.length + right.length;
  // Compression replaces at least one word. Otherwise there are exactly eight.
  if (halves.length == 1 ? count != 8 : count >= 8) return null;
  final values = <int>[];
  for (final word in left) {
    if (!_matchesWhole(_hexWord, word)) return null;
    values.add(int.parse(word, radix: 16));
  }
  if (halves.length == 2) values.addAll(List.filled(8 - count, 0));
  for (final word in right) {
    if (!_matchesWhole(_hexWord, word)) return null;
    values.add(int.parse(word, radix: 16));
  }
  return [
    for (final value in values) ...[value >> 8, value & 255],
  ];
}

class _Subnet {
  const _Subnet(this.bytes, this.prefix);
  factory _Subnet.parse(String cidr) {
    final parts = cidr.split('/');
    // Only immutable reviewed source constants call this factory.
    return _Subnet(_parseAddress(parts[0])!, int.parse(parts[1]));
  }
  final List<int> bytes;
  final int prefix;

  bool contains(List<int> address) {
    if (address.length != bytes.length) return false;
    final fullBytes = prefix ~/ 8;
    for (var index = 0; index < fullBytes; index++) {
      if (address[index] != bytes[index]) return false;
    }
    final remaining = prefix % 8;
    if (remaining == 0) return true;
    final mask = (255 << (8 - remaining)) & 255;
    return (address[fullBytes] & mask) == (bytes[fullBytes] & mask);
  }
}
