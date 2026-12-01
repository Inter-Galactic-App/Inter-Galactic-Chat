import 'dart:async';
import 'dart:convert';

import 'package:intergalactic/config/account_gif_configuration.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:test/test.dart';

void main() {
  const alice = '@alice:example.org';
  const bob = '@bob:example.org';
  const scope = 'personal/klipy/operator-a/direct/search-report-v1';
  late SharedPreferences store;
  late SharedPreferencesStorePlatform platform;
  late _Credentials credentials;
  late AccountGifConfiguration config;
  var current = true;

  Future<void> personal(
    String account, {
    String key = 'SYNTHETIC_CLIENT_KEY',
  }) => config.savePersonal(
    account,
    provider: 'klipy',
    key: key,
    permissionConfirmed: true,
    platform: 'windows',
  );

  Future<AccountGifConfiguration> restarted() async {
    final saved = await SharedPreferencesStorePlatform.instance.getAll();
    final values = <String, Object>{};
    for (final entry in saved.entries) {
      final key = entry.key.startsWith('flutter.')
          ? entry.key.substring('flutter.'.length)
          : entry.key;
      values[key] = entry.value;
    }
    SharedPreferences.setMockInitialValues(values);
    final next = await SharedPreferences.getInstance();
    return AccountGifConfiguration(next, credentials: credentials);
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = await SharedPreferences.getInstance();
    platform = SharedPreferencesStorePlatform.instance;
    credentials = _Credentials();
    current = true;
    config = AccountGifConfiguration(
      store,
      credentials: credentials,
      isCurrentStore: () => current,
    );
  });
  tearDown(() => SharedPreferencesStorePlatform.instance = platform);

  test(
    'saves are local, keep key out of preferences and bind one account',
    () async {
      await personal(alice);
      expect(config.isAvailable(alice), isTrue);
      expect(config.read(alice)!.source, GifAccountSource.personal);
      expect(config.read(bob), isNull);
      expect(await config.readCredential(alice), 'SYNTHETIC_CLIENT_KEY');
      expect(await config.readCredential(bob), isNull);
      expect(credentials.values, hasLength(1));
      expect(credentials.writes, 1);
      for (final key in store.getKeys()) {
        expect(
          store.get(key).toString(),
          isNot(contains('SYNTHETIC_CLIENT_KEY')),
        );
      }
      expect(
        config.read(alice).toString(),
        isNot(contains('SYNTHETIC_CLIENT_KEY')),
      );
      expect(config.hasConsent(alice, signature: scope), isFalse);
      expect(
        await config.registration(alice, provider: 'klipy', signature: scope),
        isNull,
      );
    },
  );

  test(
    'personal setup requires supported category, permission and platform',
    () {
      for (final arguments in [
        ('klipy', false, 'windows', 'public-client'),
        ('giphy', true, 'unknown', 'public-client'),
        ('unknown', true, 'windows', 'public-client'),
        ('klipy', true, 'windows', 'server-secret'),
      ]) {
        expect(
          () => config.savePersonal(
            alice,
            provider: arguments.$1,
            key: 'SYNTHETIC_CLIENT_KEY',
            permissionConfirmed: arguments.$2,
            platform: arguments.$3,
            credentialClass: arguments.$4,
          ),
          throwsFormatException,
        );
      }
      for (final key in [
        '',
        List.filled(513, 'a').join(),
        'bad key',
        'bad\nkey',
        'non-ascii-λ',
      ]) {
        expect(
          () => config.savePersonal(
            alice,
            provider: 'klipy',
            key: key,
            permissionConfirmed: true,
            platform: 'windows',
          ),
          throwsFormatException,
        );
      }
      expect(credentials.writes, 0);
      expect(store.getKeys(), isEmpty);
    },
  );

  test(
    'boundary client key is stored securely and provider choice is explicit',
    () async {
      await config.savePersonal(
        alice,
        provider: 'giphy',
        key: List.filled(512, 'a').join(),
        permissionConfirmed: true,
        platform: 'android',
      );
      expect(config.read(alice)!.provider, 'giphy');
      expect(config.read(alice)!.platform, 'android');
      expect((await config.readCredential(alice))!.length, 512);
    },
  );

  test(
    'relay and app setup never inspect secure credentials or infer GIPHY exception',
    () async {
      await config.saveRelay(
        alice,
        provider: 'klipy',
        endpoint: 'https://relay.example.org/gif',
        protocol: 'ig.gif.v2',
        mediaDelivery: 'same-origin-relay',
        permissionConfirmed: true,
        profile: 'klipy.relay-link.v1',
        reportingEndpoint: 'https://relay.example.org/custom/share',
        reportingProtocol: 'ig.gif.share.v1',
      );
      expect(
        config.read(alice)!.endpoint.toString(),
        'https://relay.example.org/gif',
      );
      expect(await config.readCredential(alice), isNull);
      expect(config.read(alice)!.relayOrigin, 'https://relay.example.org');
      expect(
        config.read(alice)!.reportingEndpoint.toString(),
        'https://relay.example.org/custom/share',
      );
      expect(credentials.reads, 0);
      expect(credentials.writes, 0);
      await config.saveApp(bob);
      expect(config.read(bob)!.source, GifAccountSource.app);
      expect(config.read(bob)!.provider, 'klipy');
      expect(credentials.values, isEmpty);
      expect(
        () => config.saveRelay(
          bob,
          provider: 'giphy',
          endpoint: 'https://relay.example.org/gif',
          protocol: 'ig.gif.v2',
          mediaDelivery: 'direct-provider',
          permissionConfirmed: true,
        ),
        throwsFormatException,
      );
      expect(
        () => config.saveRelay(
          bob,
          provider: 'klipy',
          endpoint: 'http://relay.example.org',
          protocol: 'ig.gif.v2',
          mediaDelivery: 'direct-provider',
          permissionConfirmed: true,
        ),
        throwsFormatException,
      );
      expect(
        () => config.saveRelay(
          bob,
          provider: 'klipy',
          endpoint: 'https://relay.example.org',
          protocol: 'guessed',
          mediaDelivery: 'direct-provider',
          permissionConfirmed: true,
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'supported relay requires explicit same-origin reporting and preserves exact paths',
    () async {
      Future<void> save(String reporting) => config.saveRelay(
        alice,
        provider: 'klipy',
        endpoint: 'https://relay.example.org:8448/exact-search',
        protocol: 'ig.gif.v2',
        mediaDelivery: 'direct-provider',
        permissionConfirmed: true,
        profile: 'klipy.relay-link.v1',
        reportingProtocol: 'ig.gif.share.v1',
        reportingEndpoint: reporting,
      );
      expect(
        () => save('https://other.example.org/share'),
        throwsFormatException,
      );
      expect(
        () => save('https://relay.example.org/share'),
        throwsFormatException,
      );
      expect(
        () => save('https://relay.example.org:8448/share?key=not-allowed'),
        throwsFormatException,
      );
      expect(
        () => config.saveRelay(
          alice,
          provider: 'klipy',
          endpoint: 'https://relay.example.org/search',
          protocol: 'ig.gif.v2',
          mediaDelivery: 'direct-provider',
          permissionConfirmed: true,
        ),
        throwsFormatException,
      );
      expect(credentials.writes, 0);
      expect(config.read(alice), isNull);
      await save('https://relay.example.org:8448/exact-share');
      final setup = config.read(alice)!;
      expect(
        setup.endpoint.toString(),
        'https://relay.example.org:8448/exact-search',
      );
      expect(
        setup.reportingEndpoint.toString(),
        'https://relay.example.org:8448/exact-share',
      );
      expect(setup.profile, 'klipy.relay-link.v1');
      expect(setup.reportingProtocol, 'ig.gif.share.v1');
      expect(credentials.reads, 0);
      final restartedConfig = await restarted();
      expect(
        restartedConfig.read(alice)!.reportingEndpoint,
        setup.reportingEndpoint,
      );
    },
  );

  test(
    'old search-only v2 setup stays recoverable without invented reporting URL',
    () async {
      await config.saveRelay(
        alice,
        provider: 'klipy',
        endpoint: 'https://relay.example.org/search',
        protocol: 'ig.gif.v2',
        mediaDelivery: 'direct-provider',
        permissionConfirmed: true,
        profile: 'klipy.relay-link.v1',
        reportingEndpoint: 'https://relay.example.org/share',
        reportingProtocol: 'ig.gif.share.v1',
      );
      final pref = store.getKeys().single;
      final value = jsonDecode(store.getString(pref)!) as Map<String, dynamic>;
      final setup = value['setup'] as Map<String, dynamic>;
      setup.remove('profile');
      setup.remove('reportingEndpoint');
      setup.remove('reportingProtocol');
      SharedPreferences.setMockInitialValues({pref: jsonEncode(value)});
      final old = AccountGifConfiguration(
        await SharedPreferences.getInstance(),
        credentials: credentials,
      );
      expect(old.read(alice)!.source, GifAccountSource.relay);
      expect(
        old.read(alice)!.endpoint.toString(),
        'https://relay.example.org/search',
      );
      expect(old.read(alice)!.profile, isNull);
      expect(old.read(alice)!.reportingEndpoint, isNull);
      expect(credentials.values, isEmpty);
    },
  );

  test('source change retires prior key, consent and registration', () async {
    await personal(alice);
    final prior = config.read(alice)!;
    await config.setConsent(alice, signature: scope, enabled: true);
    final identifier = await config.registration(
      alice,
      provider: 'klipy',
      signature: scope,
    );
    expect(identifier, matches(RegExp(r'^[A-Za-z0-9_-]{22}$')));
    await config.saveApp(alice);
    expect(credentials.values.containsKey(prior.credentialReference), isFalse);
    expect(config.hasConsent(alice, signature: scope), isFalse);
    expect(
      await config.registration(alice, provider: 'klipy', signature: scope),
      isNull,
    );
    expect(config.read(alice)!.sourceNonce, isNot(prior.sourceNonce));
  });

  test(
    'held credential completion is rejected after revoke and regrant A-B-A',
    () async {
      await personal(alice);
      await config.setConsent(alice, signature: scope, enabled: true);
      credentials.readGate = Completer<void>();
      final pending = config.readCredential(alice);
      await credentials.readStarted.future;
      final admitted = config.generation(alice);
      await config.revoke(alice);
      await config.setConsent(alice, signature: scope, enabled: true);
      expect(config.generation(alice), greaterThan(admitted));
      credentials.readGate!.complete();
      expect(await pending, isNull);
      expect(await config.readCredential(alice), 'SYNTHETIC_CLIENT_KEY');
    },
  );

  test(
    'store replacement rejects held credential even with same account data',
    () async {
      await personal(alice);
      credentials.readGate = Completer<void>();
      final pending = config.readCredential(alice);
      await credentials.readStarted.future;
      current = false;
      credentials.readGate!.complete();
      expect(await pending, isNull);
      expect(config.isAvailable(alice), isFalse);
      expect(config.read(alice), isNull);
    },
  );

  test(
    'queued removal revokes held secure write immediately and cleans settled key',
    () async {
      await personal(alice);
      credentials.writeGate = Completer<void>();
      credentials.writeStarted = Completer<void>();
      final pendingSave = personal(alice, key: 'SYNTHETIC_REPLACEMENT_KEY');
      await credentials.writeStarted.future;
      final removal = config.remove(alice);
      expect(config.isAvailable(alice), isFalse);
      credentials.writeGate!.complete();
      await pendingSave;
      await removal;
      expect(config.read(alice), isNull);
      expect(credentials.values, isEmpty);
      expect(store.getKeys(), isEmpty);
      expect((await restarted()).read(alice), isNull);
    },
  );

  test(
    'failed replacement retains prior ownership, blocks use and has durable cleanup',
    () async {
      await personal(alice);
      final prior = config.read(alice)!;
      credentials.failWrite = true;
      await expectLater(
        personal(alice, key: 'SYNTHETIC_REPLACEMENT_KEY'),
        throwsStateError,
      );
      expect(config.read(alice)!.sourceNonce, prior.sourceNonce);
      expect(config.isAvailable(alice), isFalse);
      expect(await config.readCredential(alice), isNull);
      final next = await restarted();
      expect(next.read(alice)!.sourceNonce, prior.sourceNonce);
      expect(next.isAvailable(alice), isFalse);
      credentials.failWrite = false;
      await next.retryCleanup(alice);
      expect(await next.readCredential(alice), 'SYNTHETIC_CLIENT_KEY');
    },
  );

  test(
    'failed association commit does not replace prior account owner',
    () async {
      await personal(alice);
      final prior = config.read(alice)!;
      final controlled = _ControlledStore(platform)..failAt = 2;
      SharedPreferencesStorePlatform.instance = controlled;
      await expectLater(
        personal(alice, key: 'SYNTHETIC_REPLACEMENT_KEY'),
        throwsStateError,
      );
      expect(config.read(alice)!.sourceNonce, prior.sourceNonce);
      expect(config.read(bob), isNull);
      expect(config.isAvailable(alice), isFalse);
      expect(credentials.values.values, ['SYNTHETIC_CLIENT_KEY']);
      final next = await restarted();
      expect(next.isAvailable(alice), isFalse);
      await next.retryCleanup(alice);
      expect(await next.readCredential(alice), 'SYNTHETIC_CLIENT_KEY');
    },
  );

  test(
    'delete error persists removal before erasure and restart cannot revive key',
    () async {
      await personal(alice);
      await config.setConsent(alice, signature: scope, enabled: true);
      credentials.failDelete = true;
      await expectLater(
        config.remove(alice),
        throwsA(
          isA<StateError>().having(
            (error) => error.toString(),
            'redaction',
            isNot(contains('SYNTHETIC_CLIENT_KEY')),
          ),
        ),
      );
      expect(config.read(alice), isNull);
      expect(config.hasConsent(alice, signature: scope), isFalse);
      expect(credentials.values, hasLength(1));
      final next = await restarted();
      expect(next.read(alice), isNull);
      expect(await next.readCredential(alice), isNull);
      credentials.failDelete = false;
      await next.retryCleanup(alice);
      expect(credentials.values, isEmpty);
      expect(next.read(alice), isNull);
    },
  );

  test(
    'interrupted secure creation has a recovery intent without new source association',
    () async {
      await personal(alice);
      final prior = config.read(alice)!;
      credentials.writeStarted = Completer<void>();
      credentials.writeGate = Completer<void>();
      final pending = personal(alice, key: 'SYNTHETIC_REPLACEMENT_KEY');
      await credentials.writeStarted.future;
      final next = await restarted();
      expect(next.read(alice)!.sourceNonce, prior.sourceNonce);
      expect(next.isAvailable(alice), isFalse);
      current = false;
      credentials.writeGate!.complete();
      await pending;
      await next.retryCleanup(alice);
      expect(await next.readCredential(alice), 'SYNTHETIC_CLIENT_KEY');
      expect(credentials.values, hasLength(1));
    },
  );

  test(
    'consent is exact account, signature and search/playback scope',
    () async {
      await config.setConsent(alice, signature: scope, enabled: true);
      expect(config.hasConsent(alice, signature: scope), isTrue);
      expect(config.hasConsent(bob, signature: scope), isFalse);
      expect(config.hasConsent(alice, signature: '$scope/new-origin'), isFalse);
      expect(
        config.hasConsent(alice, signature: scope, playback: true),
        isFalse,
      );
      await config.setConsent(
        alice,
        signature: scope,
        playback: true,
        enabled: true,
      );
      final search = await config.registration(
        alice,
        provider: 'klipy',
        signature: scope,
      );
      final playback = await config.registration(
        alice,
        provider: 'klipy',
        signature: scope,
        playback: true,
      );
      expect(search, isNot(playback));
      await config.setConsent(alice, signature: scope, enabled: false);
      expect(config.hasConsent(alice, signature: scope), isFalse);
      expect(
        config.hasConsent(alice, signature: scope, playback: true),
        isTrue,
      );
      expect(
        await config.registration(alice, provider: 'klipy', signature: scope),
        isNull,
      );
      expect(
        await config.registration(
          alice,
          provider: 'klipy',
          signature: scope,
          playback: true,
        ),
        playback,
      );
    },
  );

  test(
    'registration is shared across wrappers, random and retired on revoke',
    () async {
      final other = AccountGifConfiguration(store, credentials: credentials);
      expect(
        await other.registration(alice, provider: 'giphy', signature: scope),
        isNull,
      );
      await config.setConsent(alice, signature: scope, enabled: true);
      final first = await other.registration(
        alice,
        provider: 'giphy',
        signature: scope,
      );
      expect(first, matches(RegExp(r'^[A-Za-z0-9_-]{22}$')));
      expect(first, isNot(contains('alice')));
      expect(
        await config.registration(alice, provider: 'giphy', signature: scope),
        first,
      );
      await other.revoke(alice);
      expect(config.hasConsent(alice, signature: scope), isFalse);
      await config.setConsent(alice, signature: scope, enabled: true);
      expect(
        await config.registration(alice, provider: 'giphy', signature: scope),
        isNot(first),
      );
    },
  );

  test(
    'held registration persistence cannot publish after revocation',
    () async {
      await config.setConsent(alice, signature: scope, enabled: true);
      final controlled = _ControlledStore(platform)..gate = Completer<void>();
      SharedPreferencesStorePlatform.instance = controlled;
      final pending = config.registration(
        alice,
        provider: 'giphy',
        signature: scope,
      );
      await controlled.started.future;
      final revocation = config.revoke(alice);
      controlled.gate!.complete();
      expect(await pending, isNull);
      await revocation;
      expect(config.hasConsent(alice, signature: scope), isFalse);
      expect(
        await config.registration(alice, provider: 'giphy', signature: scope),
        isNull,
      );
    },
  );

  test(
    'overlapping Off/on retires search registration without revoking playback',
    () async {
      await config.setConsent(alice, signature: scope, enabled: true);
      await config.setConsent(
        alice,
        signature: scope,
        playback: true,
        enabled: true,
      );
      final oldSearch = await config.registration(
        alice,
        provider: 'giphy',
        signature: scope,
      );
      final oldPlayback = await config.registration(
        alice,
        provider: 'giphy',
        signature: scope,
        playback: true,
      );
      final off = config.setConsent(alice, signature: scope, enabled: false);
      final on = config.setConsent(alice, signature: scope, enabled: true);
      await off;
      await on;
      expect(
        await config.registration(alice, provider: 'giphy', signature: scope),
        isNot(oldSearch),
      );
      expect(
        await config.registration(
          alice,
          provider: 'giphy',
          signature: scope,
          playback: true,
        ),
        oldPlayback,
      );
    },
  );

  test(
    'overlapping revoke/regrant cannot retain old provider identifier',
    () async {
      await config.setConsent(alice, signature: scope, enabled: true);
      await config.setConsent(
        alice,
        signature: scope,
        playback: true,
        enabled: true,
      );
      final old = await config.registration(
        alice,
        provider: 'giphy',
        signature: scope,
      );
      final revoke = config.revoke(alice);
      final regrant = config.setConsent(alice, signature: scope, enabled: true);
      await revoke;
      await regrant;
      expect(
        config.hasConsent(alice, signature: scope, playback: true),
        isFalse,
      );
      expect(
        await config.registration(alice, provider: 'giphy', signature: scope),
        isNot(old),
      );
    },
  );

  test(
    'failed preference consent write cannot grant registration through cache',
    () async {
      SharedPreferencesStorePlatform.instance = _ControlledStore(platform)
        ..failAt = 1;
      await expectLater(
        config.setConsent(alice, signature: scope, enabled: true),
        throwsStateError,
      );
      expect(config.hasConsent(alice, signature: scope), isFalse);
      expect(
        await config.registration(alice, provider: 'giphy', signature: scope),
        isNull,
      );
    },
  );

  test(
    'provider playback disable preserves search, Klipy and other account grants',
    () async {
      String signature(
        String owner,
        String provider,
        String role, {
        String source = 'personal',
      }) => jsonEncode([
        'gif-consent-v1',
        owner,
        source,
        provider,
        'operator-giphy.example',
        '$provider.direct.v1',
        'direct',
        'reporting-v1',
        role,
      ]);
      final search = signature(alice, 'giphy', 'search');
      final playback = signature(alice, 'giphy', 'playback');
      final otherSource = signature(
        alice,
        'giphy',
        'playback',
        source: 'homeserver-direct',
      );
      final klipy = signature(alice, 'klipy', 'playback');
      final otherAccount = signature(bob, 'giphy', 'playback');
      await config.setConsent(alice, signature: search, enabled: true);
      for (final slot in [playback, otherSource, klipy]) {
        await config.setConsent(
          alice,
          signature: slot,
          playback: true,
          enabled: true,
        );
      }
      await config.setConsent(
        bob,
        signature: otherAccount,
        playback: true,
        enabled: true,
      );
      final searchId = await config.registration(
        alice,
        provider: 'giphy',
        signature: search,
      );
      final klipyId = await config.registration(
        alice,
        provider: 'klipy',
        signature: klipy,
        playback: true,
      );
      final bobId = await config.registration(
        bob,
        provider: 'giphy',
        signature: otherAccount,
        playback: true,
      );
      await config.registration(
        alice,
        provider: 'giphy',
        signature: playback,
        playback: true,
      );
      await config.revokePlaybackProvider(alice, provider: 'giphy');
      expect(
        config.hasConsent(alice, signature: playback, playback: true),
        isFalse,
      );
      expect(
        config.hasConsent(alice, signature: otherSource, playback: true),
        isFalse,
      );
      expect(config.hasConsent(alice, signature: search), isTrue);
      expect(
        config.hasConsent(alice, signature: klipy, playback: true),
        isTrue,
      );
      expect(
        config.hasConsent(bob, signature: otherAccount, playback: true),
        isTrue,
      );
      expect(
        await config.registration(alice, provider: 'giphy', signature: search),
        searchId,
      );
      expect(
        await config.registration(
          alice,
          provider: 'klipy',
          signature: klipy,
          playback: true,
        ),
        klipyId,
      );
      expect(
        await config.registration(
          bob,
          provider: 'giphy',
          signature: otherAccount,
          playback: true,
        ),
        bobId,
      );
      expect(credentials.reads, 0);
      expect(credentials.writes, 0);
    },
  );

  test(
    'overlapping provider playback disable and regrant retires only its old identifier',
    () async {
      final signature = jsonEncode([
        'gif-consent-v1',
        alice,
        'personal',
        'giphy',
        'personal',
        'giphy.direct.v1',
        'direct',
        'reporting-v1',
        'playback',
      ]);
      await config.setConsent(
        alice,
        signature: signature,
        playback: true,
        enabled: true,
      );
      final old = await config.registration(
        alice,
        provider: 'giphy',
        signature: signature,
        playback: true,
      );
      final off = config.revokePlaybackProvider(alice, provider: 'giphy');
      final on = config.setConsent(
        alice,
        signature: signature,
        playback: true,
        enabled: true,
      );
      await off;
      await on;
      expect(
        await config.registration(
          alice,
          provider: 'giphy',
          signature: signature,
          playback: true,
        ),
        isNot(old),
      );
    },
  );

  test(
    'corrupt metadata and foreign account envelope never activate setup',
    () async {
      await personal(alice);
      final key = store.getKeys().single;
      final raw = jsonDecode(store.getString(key)!) as Map<String, dynamic>;
      raw['account'] = bob;
      SharedPreferences.setMockInitialValues({key: jsonEncode(raw)});
      final nextStore = await SharedPreferences.getInstance();
      final next = AccountGifConfiguration(nextStore, credentials: credentials);
      expect(next.read(alice), isNull);
      expect(await next.readCredential(alice), isNull);
      expect(next.hasConsent(alice, signature: scope), isFalse);
      await expectLater(next.saveApp(alice), throwsStateError);
    },
  );
}

class _Credentials implements GifCredentialStorage {
  final values = <String, String>{};
  int reads = 0, writes = 0;
  bool failWrite = false, failDelete = false;
  Completer<void>? readGate, writeGate;
  var readStarted = Completer<void>();
  var writeStarted = Completer<void>();
  @override
  Future<String?> read(String reference) async {
    reads++;
    final value = values[reference];
    if (!readStarted.isCompleted) readStarted.complete();
    await readGate?.future;
    return value;
  }

  @override
  Future<void> write(String reference, String value) async {
    writes++;
    if (!writeStarted.isCompleted) writeStarted.complete();
    await writeGate?.future;
    if (failWrite)
      throw StateError(
        'SYNTHETIC_CLIENT_KEY deliberately in backing-store failure',
      );
    values[reference] = value;
  }

  @override
  Future<void> delete(String reference) async {
    if (failDelete)
      throw StateError(
        'SYNTHETIC_CLIENT_KEY deliberately in backing-store failure',
      );
    values.remove(reference);
  }
}

class _ControlledStore extends SharedPreferencesStorePlatform {
  _ControlledStore(this.inner);
  final SharedPreferencesStorePlatform inner;
  int writes = 0;
  int? failAt;
  Completer<void>? gate;
  final started = Completer<void>();
  @override
  Future<Map<String, Object>> getAll() => inner.getAll();
  @override
  Future<bool> clear() => inner.clear();
  @override
  Future<bool> remove(String key) => inner.remove(key);
  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    writes++;
    if (!started.isCompleted) started.complete();
    await gate?.future;
    if (writes == failAt) return false;
    return inner.setValue(valueType, key, value);
  }
}
