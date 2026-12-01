import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/optional_service_address_policy.dart';

// Expectations are the S&C snapshot plus independently subtracted network sets.
// No production classifier or parser is used to produce an expected result.
void main() {
  final snapshot = File(
    'test/client/optional_services/fixtures/address_policy_v1.json',
  ).readAsBytesSync();
  final fixture = jsonDecode(utf8.decode(snapshot)) as Map<String, dynamic>;
  final policy = OptionalServiceAddressPolicy();

  test('accepted policy identity and byte-for-byte snapshot digest', () {
    expect(fixture['policyId'], OptionalServiceAddressPolicy.policyId);
    expect(
      sha256.convert(snapshot).toString(),
      OptionalServiceAddressPolicy.digest,
    );
    expect(
      OptionalServiceAddressPolicy.digest,
      'fdc606cd4ebda6f9dd0f5d1b73cf54d5574ea1475d648b098479560758f14698',
    );
    expect(fixture['denyOverridesAllow'], isTrue);
    expect(fixture['allowSpecialPurposeExceptions'], isFalse);
  });

  final fixed = fixture['vectors'] as List<dynamic>;
  test('production CIDR lists exactly match the accepted snapshot', () {
    // Inspect the private data without adding a production test-only export.
    // Behavioral boundary probes alone miss an inserted interior prefix.
    final source = File(
      'lib/client/optional_services/optional_service_address_ranges.dart',
    ).readAsStringSync();
    for (final entry in [
      ('_ipv4Deny', 'ipv4', 'deny'),
      ('_ipv6Allow', 'ipv6', 'allow'),
      ('_ipv6Deny', 'ipv6', 'deny'),
    ]) {
      final declaration = RegExp(
        'const ${entry.$1} = <String>\\[([\\s\\S]*?)\\];',
      ).firstMatch(source);
      expect(declaration, isNotNull, reason: entry.$1);
      final body = declaration!.group(1)!;
      final literal = RegExp("'([^']*)'");
      expect(
        body.replaceAll(literal, '').replaceAll(RegExp(r'[\s,]'), ''),
        isEmpty,
        reason: 'Only literal CIDRs allowed in ${entry.$1}',
      );
      expect(
        literal.allMatches(body).map((match) => match.group(1)!).toList(),
        fixture[entry.$2][entry.$3],
        reason: entry.$1,
      );
    }
  });

  test('all 84 independently specified input vectors', () {
    expect(fixed.length, 84);
    for (final vector in fixed) {
      expect(
        policy.allows(vector[0] as String),
        vector[1],
        reason: '${vector[0]}',
      );
    }
  });

  test('391 independently subtracted boundary vectors, text and raw bytes', () {
    var count = 0;
    for (final family in [4, 6]) {
      final width = family == 4 ? 32 : 128;
      final input = fixture['ipv$family'] as Map<String, dynamic>;
      final allow = (input['allow'] as List<dynamic>)
          .map((x) => _network(x as String))
          .toList();
      final deny = (input['deny'] as List<dynamic>)
          .map((x) => _network(x as String))
          .toList();
      var intervals = allow;
      for (final removed in deny) {
        final remaining = <_Interval>[];
        for (final candidate in intervals) {
          if (removed.high < candidate.low || removed.low > candidate.high) {
            remaining.add(candidate);
          } else {
            if (candidate.low < removed.low) {
              remaining.add(_Interval(candidate.low, removed.low - BigInt.one));
            }
            if (candidate.high > removed.high) {
              remaining.add(
                _Interval(removed.high + BigInt.one, candidate.high),
              );
            }
          }
        }
        intervals = remaining;
      }
      final max = (BigInt.one << width) - BigInt.one;
      final points = <BigInt>{BigInt.zero, max};
      for (final range in [...allow, ...deny]) {
        for (final edge in [range.low, range.high]) {
          for (final offset in [-1, 0, 1]) {
            final point = edge + BigInt.from(offset);
            if (point >= BigInt.zero && point <= max) points.add(point);
          }
        }
      }
      for (final point in points) {
        final expected = intervals.any(
          (x) => point >= x.low && point <= x.high,
        );
        final bytes = _bytes(point, width ~/ 8);
        final address = InternetAddress.fromRawAddress(
          Uint8List.fromList(bytes),
        ).address;
        expect(policy.allows(address), expected, reason: address);
        expect(
          policy.allowsBytes(bytes, family: family),
          expected,
          reason: '$address raw',
        );
        count++;
      }
    }
    expect(count, 391);
  });

  test('all eight whole-answer vectors', () {
    final vectors = fixture['answerSetVectors'] as List<dynamic>;
    expect(vectors.length, 8);
    for (final vector in vectors) {
      expect(
        policy.allowsAll((vector['addresses'] as List<dynamic>).cast<String>()),
        vector['accept'],
      );
    }
  });

  test('raw family, invalid byte, scoped and mapped inputs fail closed', () {
    expect(policy.allowsBytes([8, 8, 8, 8], family: 4), isTrue);
    expect(policy.allowsBytes([8, 8, 8, 8], family: 6), isFalse);
    expect(policy.allowsBytes(List.filled(16, 0), family: 4), isFalse);
    expect(policy.allowsBytes([8, 8, 8, 8], family: 0), isFalse);
    expect(policy.allowsBytes([8, 8, 8, 256], family: 4), isFalse);
    expect(policy.allowsBytes([8, 8, 8, -1], family: 4), isFalse);
    for (final zone in ['', '0', 'eth0']) {
      expect(policy.allowsBytes([8, 8, 8, 8], family: 4, zone: zone), isFalse);
    }
    expect(
      policy.allowsBytes([
        ...List.filled(10, 0),
        255,
        255,
        8,
        8,
        8,
        8,
      ], family: 6),
      isFalse,
    );
  });

  test('raw answer cap applies before any duplicate deduplication', () {
    expect(policy.allowsAll(List.filled(16, '8.8.8.8')), isTrue);
    expect(policy.allowsAll(List.filled(17, '8.8.8.8')), isFalse);
    expect(
      policy.allowsAll([...List.filled(15, '8.8.8.8'), '127.0.0.1']),
      isFalse,
    );
    expect(policy.allowsAll(_throwsAfterFirst()), isFalse);
  });

  test('strict grammar rejects malformed compression and hidden suffixes', () {
    for (final text in [
      '',
      '1.1.1.1\n',
      '1.1.1.1\r',
      '+1.1.1.1',
      '1.1.1.01',
      '2606:::1',
      '2606:4700:0:0:0:0:0',
      '2606:4700:0:0:0:0:0:0:1',
      '2606:4700:0:0:0:0:0::1',
      '2606::4700::1',
      ':2606:4700:0:0:0:0:1',
      '2606:4700:0:0:0:0:0:1:',
      '2606::1\n',
      '2606::1\u0000',
    ]) {
      expect(policy.allows(text), isFalse, reason: text);
    }
    expect(policy.allows('2606:4700:4700:0000:0000:0000:0000:1111'), isTrue);
    expect(policy.allows('2606:4700:4700::ABCD'), isTrue);
  });

  test('fixed vectors catch each of five specified planted relaxations', () {
    // These must remain denied even when a broader allocation includes them.
    for (final text in [
      '100.64.0.0',
      '224.0.0.0',
      '2001:db8::1',
      '3000::1',
      '2620:4f:8000::1',
    ]) {
      expect(fixed.any((x) => x[0] == text && x[1] == false), isTrue);
      expect(policy.allows(text), isFalse, reason: text);
    }
  });
}

Iterable<String> _throwsAfterFirst() sync* {
  yield '8.8.8.8';
  throw const FormatException('incomplete resolver collection');
}

class _Interval {
  const _Interval(this.low, this.high);
  final BigInt low;
  final BigInt high;
}

_Interval _network(String cidr) {
  final parts = cidr.split('/');
  final raw = InternetAddress(parts[0]).rawAddress;
  var low = BigInt.zero;
  for (final byte in raw) {
    low = (low << 8) | BigInt.from(byte);
  }
  final hostBits = raw.length * 8 - int.parse(parts[1]);
  return _Interval(low, low + (BigInt.one << hostBits) - BigInt.one);
}

List<int> _bytes(BigInt point, int length) {
  final result = List<int>.filled(length, 0);
  for (var index = length - 1; index >= 0; index--) {
    result[index] = (point & BigInt.from(255)).toInt();
    point >>= 8;
  }
  return result;
}
