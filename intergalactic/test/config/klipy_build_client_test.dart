import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/config/klipy_build_client.dart';
import 'package:intergalactic/config/klipy_client_contract.dart';

Map<String, Object> policy({bool approved = true}) => {
  'schema': 'intergalactic.klipyClientPolicy/1',
  'policyId': klipyPolicyId,
  'classification': approved ? 'distributable-client' : 'unclassified',
  'platform': 'windows',
  'channels': approved ? ['debug'] : [],
  'approved': approved,
  'approvalRef': approved ? 'synthetic-test-only' : '',
};
List<int> bytes(Object v) => utf8.encode(jsonEncode(v));
Map<String, Object> payload() => {
  'schema': 'intergalactic.klipyClientBuild/1',
  'policyId': klipyPolicyId,
  'classification': 'distributable-client',
  'platform': 'windows',
  'channel': 'debug',
  'key': 'SYNTHETIC-NOT-A-CREDENTIAL',
};
void main() {
  test('checked-in policy approves only Windows debug client input', () {
    final p = KlipyClientPolicy.parse(File(klipyPolicyAsset).readAsBytesSync());
    expect(p.approved, true);
    expect(p.channels, {'debug'});
    p.require(klipyPolicyId, 'windows', 'debug');
    expect(
      () => p.require(klipyPolicyId, 'windows', 'release'),
      throwsA(isA<KlipyConfigException>()),
    );
    expect(
      () => p.require(klipyPolicyId, 'android', 'debug'),
      throwsA(isA<KlipyConfigException>()),
    );
  });
  for (final args in [
    (false, true, false),
    (true, false, false),
    (true, true, true),
  ]) {
    test(
      'disabled/actual target/conflicting mode: zero asset reads $args',
      () async {
        var reads = 0;
        final resolver = KlipyBuildResolver();
        final result = await resolver.initialize(
          enabled: args.$1,
          windows: args.$2,
          privateQa: args.$3,
          policyId: klipyPolicyId,
          channel: 'debug',
          read: (_) async {
            reads++;
            throw StateError('must not read');
          },
        );
        expect(result.available, false);
        expect(reads, 0);
      },
    );
  }
  test('unclassified policy never reads payload', () async {
    final reads = <String>[];
    final r = await KlipyBuildResolver().initialize(
      enabled: true,
      windows: true,
      privateQa: false,
      policyId: klipyPolicyId,
      channel: 'debug',
      read: (path) async {
        reads.add(path);
        return bytes(policy(approved: false));
      },
    );
    expect(r.available, false);
    expect(reads, [klipyPolicyAsset]);
  });
  test(
    'policy then payload; same immutable client and no repeat lookup',
    () async {
      final reads = <String>[];
      final resolver = KlipyBuildResolver();
      Future<KlipyBuildCapability> run() => resolver.initialize(
        enabled: true,
        windows: true,
        privateQa: false,
        policyId: klipyPolicyId,
        channel: 'debug',
        read: (path) async {
          reads.add(path);
          return bytes(path == klipyPolicyAsset ? policy() : payload());
        },
      );
      final results = await Future.wait([run(), run()]);
      expect(results.first.available, true);
      expect(identical(results.first, results.last), true);
      expect(identical(resolver.current.client, results.first.client), true);
      expect(reads, [klipyPolicyAsset, klipyBuildAsset]);
    },
  );
  test(
    'timeout settles unavailable; late completion never activates',
    () async {
      final gate = Completer<List<int>>();
      final resolver = KlipyBuildResolver();
      final result = await resolver.initialize(
        enabled: true,
        windows: true,
        privateQa: false,
        policyId: klipyPolicyId,
        channel: 'debug',
        budget: const Duration(milliseconds: 1),
        read: (path) async =>
            path == klipyPolicyAsset ? bytes(policy()) : gate.future,
      );
      expect(result.reason, KlipyConfigFailure.timeout);
      gate.complete(bytes(payload()));
      await Future<void>.delayed(Duration.zero);
      expect(resolver.current.available, false);
    },
  );
  test('missing malformed or mismatched payload stays unavailable', () async {
    for (final bad in [
      <int>[255],
      bytes({...payload(), 'channel': 'release'}),
      bytes({...payload(), 'key': ' leading'}),
      List<int>.filled(8193, 32),
    ]) {
      final r = await KlipyBuildResolver().initialize(
        enabled: true,
        windows: true,
        privateQa: false,
        policyId: klipyPolicyId,
        channel: 'debug',
        read: (p) async => p == klipyPolicyAsset ? bytes(policy()) : bad,
      );
      expect(r.available, false);
    }
  });
  for (final failedAsset in [klipyPolicyAsset, klipyBuildAsset]) {
    test('asset read failure settles unavailable: $failedAsset', () async {
      final resolver = KlipyBuildResolver();
      final reads = <String>[];
      final result = await resolver.initialize(
        enabled: true,
        windows: true,
        privateQa: false,
        policyId: klipyPolicyId,
        channel: 'debug',
        read: (asset) async {
          reads.add(asset);
          if (asset == failedAsset) throw StateError('synthetic missing asset');
          return bytes(policy());
        },
      );
      expect(result.available, isFalse);
      expect(result.reason, KlipyConfigFailure.invalid);
      expect(resolver.current, same(result));
      expect(
        reads,
        failedAsset == klipyPolicyAsset
            ? [klipyPolicyAsset]
            : [klipyPolicyAsset, klipyBuildAsset],
      );
    });
  }
  test(
    'strict JSON rejects duplicate/unknown fields and nonliteral approval',
    () {
      for (final input in [
        utf8.encode(
          jsonEncode(
            policy(),
          ).replaceFirst('"approved":true', '"approved":true,"approved":true'),
        ),
        bytes({...policy(), 'extra': false}),
        bytes({...policy(), 'approved': 'true'}),
        bytes({
          ...policy(),
          'channels': ['debug', 'debug'],
        }),
      ]) {
        expect(
          () => KlipyClientPolicy.parse(input),
          throwsA(isA<KlipyConfigException>()),
        );
      }
    },
  );
  test('key bounds and errors do not disclose canary', () {
    for (final key in ['', 'x' * 513, 'a b', 'x\n', 'é']) {
      expect(
        () => KlipyClientPayload.build(
          bytes({...payload(), 'key': key}),
          'debug',
        ),
        throwsA(isA<KlipyConfigException>()),
      );
    }
    final parsed = KlipyClientPayload.build(bytes(payload()), 'debug');
    expect(parsed.toString(), isNot(contains('SYNTHETIC')));
    expect(
      KlipyClientPayload.build(
        bytes({...payload(), 'key': 'x' * 512}),
        'debug',
      ).key.length,
      512,
    );
  });
}
