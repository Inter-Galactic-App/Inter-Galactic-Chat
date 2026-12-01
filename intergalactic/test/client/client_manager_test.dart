import 'package:intergalactic/client/components/activity/activity_account_binding.dart';
import 'package:intergalactic/client/components/activity/sources/spotify/spotify_secure_token_store.dart';
import 'package:intergalactic/client/components/activity/sources/spotify/spotify_token_store.dart';
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:fake_async/fake_async.dart';
import 'package:intergalactic/client/client.dart';
import 'package:intergalactic/client/client_manager.dart';
import 'package:intergalactic/debug/log.dart';
import 'package:intergalactic/main.dart' as app;
import 'package:intergalactic/client/matrix/matrix_client.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:intergalactic/client/optional_services/optional_service_runtime.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport.dart';
import 'package:intergalactic/client/matrix/components/url_preview/matrix_url_preview_component.dart';
import 'package:intergalactic/client/matrix/components/url_preview/url_preview_durable_cache.dart';
import 'package:intergalactic/client/components/url_preview/url_preview_component.dart';
import 'package:intergalactic/config/account_integration_settings.dart';
import 'package:intergalactic/config/account_gif_configuration.dart';
import 'package:intergalactic/config/homeserver_service_registry.dart';
import 'package:intergalactic/config/preferences.dart';
import 'package:intergalactic/config/preferences/preference.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intergalactic/client/components/component.dart';
import 'package:intergalactic/client/components/direct_messages/direct_message_component.dart';
import 'package:intergalactic/client/components/profile/profile_component.dart';
import 'package:intergalactic/utils/stored_stream_controller.dart';

void main() {
  test(
    'GIF logout revokes before held deletion and waits for settlement',
    () async {
      SharedPreferences.setMockInitialValues({});
      await Preferences().init();
      final credentials = _GifCredentials()..deleteGate = Completer<void>();
      final manager = ClientManager(gifCredentialStorage: credentials);
      final client = _FakeMatrixClient('gif-logout')
        ..sdk.userId = '@alice:example.test';
      manager.addClient(client);
      final setup = manager.gifConfiguration(client)!;
      await setup.savePersonal(
        '@alice:example.test',
        provider: 'giphy',
        key: 'synthetic-alice-key',
        permissionConfirmed: true,
        platform: 'windows',
      );
      final pending = manager.logoutClient(client);
      await credentials.deleteStarted.future;
      expect(setup.isAvailable('@alice:example.test'), isFalse);
      expect(manager.gifRuntime(client), isNull);
      expect(client.logoutCalls, 0);
      credentials.deleteGate!.complete();
      await pending;
      expect(credentials.values, isEmpty);
      expect(client.logoutCalls, 1);
      expect(manager.getClient(client.identifier), isNull);
      await manager.close();
    },
  );

  test('GIF secure deletion failure cannot prevent local logout', () async {
    SharedPreferences.setMockInitialValues({});
    await Preferences().init();
    final credentials = _GifCredentials()..failDelete = true;
    final manager = ClientManager(gifCredentialStorage: credentials);
    final client = _FakeMatrixClient('gif-delete-failure')
      ..sdk.userId = '@alice:example.test';
    manager.addClient(client);
    final setup = manager.gifConfiguration(client)!;
    await setup.savePersonal(
      '@alice:example.test',
      provider: 'klipy',
      key: 'synthetic-alice-key',
      permissionConfirmed: true,
      platform: 'windows',
    );
    await manager.logoutClient(client);
    expect(client.logoutCalls, 1);
    expect(manager.getClient(client.identifier), isNull);
    expect(setup.isAvailable('@alice:example.test'), isFalse);
    final restored = AccountGifConfiguration(
      Preference.preferences!,
      credentials: credentials,
    );
    expect(restored.isAvailable('@alice:example.test'), isFalse);
    await manager.close();
  });

  test(
    'same SDK identity change removes the captured GIF owner only',
    () async {
      SharedPreferences.setMockInitialValues({});
      await Preferences().init();
      final credentials = _GifCredentials();
      final manager = ClientManager(gifCredentialStorage: credentials);
      final client = _FakeMatrixClient('gif-sdk-reuse')
        ..sdk.userId = '@alice:example.test';
      manager.addClient(client);
      final setup = manager.gifConfiguration(client)!;
      await setup.savePersonal(
        '@alice:example.test',
        provider: 'giphy',
        key: 'synthetic-alice-key',
        permissionConfirmed: true,
        platform: 'windows',
      );
      await setup.savePersonal(
        '@bob:example.test',
        provider: 'giphy',
        key: 'synthetic-bob-key',
        permissionConfirmed: true,
        platform: 'windows',
      );
      client.sdk.userId = '@bob:example.test';
      final bob = manager.gifConfiguration(client)!;
      await credentials.deleteStarted.future;
      expect(
        await bob.readCredential('@bob:example.test'),
        'synthetic-bob-key',
      );
      expect(setup.isAvailable('@alice:example.test'), isFalse);
      await manager.disposeClientLocally(client);
      await manager.close();
    },
  );

  test(
    'actual Preferences/manager activity binding follows account, logout and replacement',
    () async {
      SharedPreferences.setMockInitialValues({});
      await Preferences().init();
      final manager = ClientManager();
      final alice = _FakeMatrixClient('activity-alice')
        ..sdk.userId = '@alice:example.test';
      final bob = _FakeMatrixClient('activity-bob')
        ..sdk.userId = '@bob:example.test';
      manager.addClient(alice);
      manager.addClient(bob);
      String? focused;
      final binding = ActivityAccountBinding(
        manager: () => manager,
        focusedRegistration: () => focused,
      );
      expect(binding.contextKey, isNull); // no implicit first-account choice
      await binding.save(
        alice,
        const AccountActivitySettings(
          spotifyClientId: 'alice-client',
          spotifyRedirectUri: 'https://callback.example.test/a',
          steamId: 'alice-steam',
          steamEndpoint: 'https://activity.example.test/steam',
        ),
      );
      await binding.save(
        bob,
        const AccountActivitySettings(
          spotifyClientId: 'bob-client',
          spotifyRedirectUri: 'https://callback.example.test/b',
        ),
      );
      focused = alice.identifier;
      final first = binding.contextKey;
      expect(binding.spotifyConfig.clientId, 'alice-client');
      expect(binding.accountId, '@alice:example.test');
      focused = bob.identifier;
      expect(binding.contextKey, isNot(first));
      expect(binding.configuration.steamId, isEmpty);
      expect(binding.spotifyConfig.clientId, 'bob-client');
      focused = alice.identifier;
      expect(binding.contextKey, isNot(first));
      final stable = binding.contextKey;
      await app.preferences.filterClient.set(bob.identifier);
      await app.preferences.filterClient.set(alice.identifier);
      expect(binding.contextKey, isNot(stable));
      await manager.disposeClientLocally(alice);
      expect(binding.contextKey, isNull);
      final replacement = _FakeMatrixClient('activity-alice-new')
        ..sdk.userId = '@alice:example.test';
      manager.addClient(replacement);
      focused = replacement.identifier;
      expect(binding.contextKey, isNot(first));
      expect(
        binding.spotifyConfig.clientId,
        'alice-client',
      ); // setup retained; credentials reconnect
      await manager.close();
    },
  );

  test(
    'manager logout awaits the account-owned Spotify credential deletion',
    () async {
      SharedPreferences.setMockInitialValues({});
      await Preferences().init();
      final manager = ClientManager();
      final client = _FakeMatrixClient('activity-cleanup')
        ..sdk.userId = '@alice:example.test';
      manager.addClient(client);
      final storage = _ActivityStorage();
      final store = AccountSpotifyTokenStore(
        account: '@alice:example.test',
        registration: client.identifier,
        clientId: 'test-client',
        redirectUri: 'https://callback.example.test/a',
        storage: storage,
        isCurrent: () =>
            manager.optionalServiceSession(client)?.isCurrent ?? false,
      );
      await store.write(const SpotifyTokenSet(accessToken: 'synthetic'));
      storage.deleteGate = Completer<void>();
      var done = false;
      final logout = manager.logoutClient(client).then((_) => done = true);
      expect(store.isCurrent, isFalse);
      await storage.deleteStarted.future;
      expect(done, isFalse);
      storage.deleteGate!.complete();
      await logout;
      expect(storage.values, isEmpty);
      await manager.close();
    },
  );

  for (final logout in [true, false]) {
    test(
      'throwing Spotify deletion still settles local teardown (logout=$logout)',
      () async {
        SharedPreferences.setMockInitialValues({});
        await Preferences().init();
        final manager = ClientManager();
        final client = _FakeMatrixClient('delete-failure-$logout')
          ..sdk.userId = '@alice:example.test';
        manager.addClient(client);
        final storage = _ActivityStorage()..throwDelete = true;
        final store = AccountSpotifyTokenStore(
          account: '@alice:example.test',
          registration: client.identifier,
          clientId: 'fixture',
          redirectUri: 'https://callback.example.test/a',
          storage: storage,
          isCurrent: () =>
              manager.optionalServiceSession(client)?.isCurrent ?? false,
        );
        await store.write(const SpotifyTokenSet(accessToken: 'synthetic'));
        if (logout) {
          await manager.logoutClient(client);
          expect(client.logoutCalls, 1);
        } else {
          manager.removeClient(client);
        }
        await manager.close();
        expect(manager.clients, isEmpty);
        expect(store.isCurrent, isFalse);
        expect(await store.read(), isNull);
        expect(
          storage.values,
          isNotEmpty,
        ); // failed deletion is not claimed as erased
      },
    );
  }

  test('idle manager closes after its construction clock stops', () async {
    final clock = FakeAsync();
    late ClientManager manager;
    clock.run((_) => manager = ClientManager());
    clock.flushMicrotasks();
    addTearDown(manager.close);
    try {
      // Matches package teardown after the widget clock has stopped. A deadline
      // makes the pre-fix failure actionable rather than hanging the whole suite.
      await manager.close().timeout(const Duration(seconds: 2));
    } finally {
      clock.flushMicrotasks();
    }
    expect(manager.clients, isEmpty);
  });

  test(
    'actual account removal evicts only its preview owner before restart',
    () async {
      SharedPreferences.setMockInitialValues({});
      await Preferences().init();
      final manager = ClientManager();
      final alice = _FakeMatrixClient('alice-local')
        ..sdk.userId = '@alice:example.test';
      final bob = _FakeMatrixClient('bob-local')
        ..sdk.userId = '@bob:example.test';
      manager.addClient(alice);
      manager.addClient(bob);
      UrlPreviewCacheScope scope(
        String account,
        UrlPreviewCacheAccount owner,
      ) => UrlPreviewCacheScope(
        matrixUserId: account,
        provider: 'https://preview.example.test',
        sessionGeneration: 0,
        storeGeneration: 0,
        providerGeneration: 0,
        consentGeneration: 0,
        isCurrent: () => true,
        cacheAccount: owner,
      );
      final first = manager.optionalPreviewCacheAccount(alice)!;
      final other = manager.optionalPreviewCacheAccount(bob)!;
      final cache = UrlPreviewDurableCache();
      final uri = Uri.parse('https://news.example.org/account-removal');
      await cache.put(
        uri,
        UrlPreviewData(uri, title: 'Alice'),
        scope: scope('@alice:example.test', first),
      );
      await cache.put(
        uri,
        UrlPreviewData(uri, title: 'Bob'),
        scope: scope('@bob:example.test', other),
      );
      manager.removeClient(alice);
      await manager.disposeClientLocally(alice);
      final store = await SharedPreferences.getInstance();
      expect(
        store.getKeys().any(
          (key) => key.startsWith('url_preview_cache.v4.${first.accountKey}.'),
        ),
        isFalse,
      );
      await manager.close();
      final saved = {for (final key in store.getKeys()) key: store.get(key)!};
      SharedPreferences.setMockInitialValues(saved);
      await Preferences().init();
      final restored = ClientManager();
      addTearDown(restored.close);
      final login = _FakeMatrixClient('alice-local')
        ..sdk.userId = '@alice:example.test';
      final bobAgain = _FakeMatrixClient('bob-local')
        ..sdk.userId = '@bob:example.test';
      restored.addClient(login);
      restored.addClient(bobAgain);
      final next = restored.optionalPreviewCacheAccount(login)!;
      expect(next.namespace, isNot(first.namespace));
      expect(
        await cache.get(
          uri,
          login.sdk,
          scope: scope('@alice:example.test', next),
        ),
        isNull,
      );
      expect(
        (await cache.get(
          uri,
          bobAgain.sdk,
          scope: scope(
            '@bob:example.test',
            restored.optionalPreviewCacheAccount(bobAgain)!,
          ),
        ))?.data.title,
        'Bob',
      );
    },
  );
  test(
    'preview uses restored manager choices and drops a logged-out reply',
    () async {
      SharedPreferences.setMockInitialValues({});
      await Preferences().init();
      final store = await SharedPreferences.getInstance();
      final settings = AccountIntegrationSettings(store);
      await settings.save(
        '@alice:example.test',
        OptionalIntegration.gif,
        const AccountIntegrationChoice.off(),
      );
      await settings.save(
        '@alice:example.test',
        OptionalIntegration.urlPreview,
        AccountIntegrationChoice.custom('https://chosen.example.test/preview'),
      );
      final previous = app.clientManager;
      final transport = _PreviewTransport();
      final manager = ClientManager(
        optionalServiceTransportFactory: (_) => transport,
      );
      app.clientManager = manager;
      addTearDown(() async {
        app.clientManager = previous;
        await manager.close();
      });
      final client = _FakeMatrixClient('restored-preview')
        ..sdk.userId = '@alice:example.test';
      manager.addClient(client);
      final room = _PreviewRoom(client);
      // No registry/provider override: this follows the production global manager.
      final component = MatrixUrlPreviewComponent(
        client,
        matrixClientProvider: (_) => client.sdk,
        uriNormalizer: (uri) async => uri,
      );
      final url = Uri.parse('https://news.example.org/restored');
      expect((await component.getPreviewForUrl(room, url))?.title, 'Chosen');
      expect(transport.endpoints.single.host, 'chosen.example.test');
      transport.held = Completer<Map<String, Object?>?>();
      final late = component.getPreviewForUrl(
        room,
        Uri.parse('https://news.example.org/pending'),
      );
      await transport.entered.future;
      manager.removeClient(client);
      transport.held!.complete({'og:title': 'Too late'});
      expect(await late, isNull);
      expect(await component.getPreviewForUrl(room, url), isNull);
      expect(transport.endpoints.length, 2);
      await client.close();
    },
  );
  test('production discovery attaches on foreground native sessions', () async {
    SharedPreferences.setMockInitialValues({});
    await Preferences().init();
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final platform in [
      TargetPlatform.windows,
      TargetPlatform.macOS,
      TargetPlatform.linux,
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.fuchsia,
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      final manager = ClientManager();
      final client = _FakeMatrixClient('discovery-${platform.name}')
        ..sdk.userId = '@alice:example.test';
      manager.addClient(client);
      final registry = manager.optionalServiceRegistry(client)!;
      expect(registry.discoverySupported, platform != TargetPlatform.fuchsia);
      // Attach performs no discovery and creates no background refresh timer.
      expect(registry.state, ServiceDiscoveryState.unavailable);
      await manager.close();
    }
  });
  test('headless restoration never selects native discovery', () async {
    SharedPreferences.setMockInitialValues({});
    await Preferences().init();
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    app.isHeadless = true;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      app.isHeadless = false;
    });
    final manager = ClientManager();
    addTearDown(manager.close);
    final client = _FakeMatrixClient('headless-discovery')
      ..sdk.userId = '@alice:example.test';
    manager.addClient(client);
    expect(
      manager.optionalServiceRegistry(client)!.discoverySupported,
      isFalse,
    );
  });
  test(
    'optional failure warning is once per client until successful setup',
    () async {
      SharedPreferences.setMockInitialValues({});
      await Preferences().init();
      final manager = ClientManager();
      addTearDown(manager.close);
      final client = _FakeMatrixClient('optional-repeat')
        ..sdk.userId = 'invalid';
      Log.log.clear();
      int warnings() => Log.log
          .where(
            (e) => e.content.contains(
              'Optional services unavailable; core client lifecycle continues.',
            ),
          )
          .fold(0, (n, e) => n + e.count);
      Future<void> sync() async {
        final observed = expectLater(manager.onSync.stream, emits(anything));
        client._onSync.add(null);
        await observed;
      }

      manager.addClient(client);
      await sync();
      await sync();
      expect(warnings(), 1);
      client.sdk.userId = '@ready:example.test';
      await sync();
      SharedPreferences.setMockInitialValues({});
      await Preferences().init();
      client.sdk.userId = 'invalid-again';
      await sync();
      expect(warnings(), 2);
    },
  );
  test(
    'optional registry failure cannot interrupt core account events',
    () async {
      SharedPreferences.setMockInitialValues({});
      await Preferences().init();
      final manager = ClientManager();
      addTearDown(manager.close);
      final client = _FakeMatrixClient('synthetic-optional-failure')
        ..sdk.userId = 'synthetic-invalid-matrix-id';
      manager.addClient(client);
      expect(manager.clients, contains(same(client)));
      final update = expectLater(manager.onClientUpdated.stream, emits(client));
      client.publishSelfUpdated(const _FakeProfile());
      await update;
      final sync = expectLater(manager.onSync.stream, emits(anything));
      client._onSync.add(null);
      await sync;
      // Repairing only the optional account identity can attach on a later pass.
      client.sdk.userId = '@restored:example.test';
      expect(manager.optionalServiceRegistry(client), isNotNull);
    },
  );
  for (final useReplacementStore in [true, false]) {
    test(
      'production binding never revives held registry after A-${useReplacementStore ? 'B' : 'null'}-A',
      () async {
        SharedPreferences.setMockInitialValues({});
        await Preferences().init();
        final firstStore = await SharedPreferences.getInstance();
        final manager = ClientManager();
        addTearDown(manager.close);
        final client = _FakeMatrixClient('production-store-aba')
          ..sdk.userId = '@alice:example.test';
        manager.addClient(client);
        final old = manager.optionalServiceRegistry(client)!;
        await old.save(
          OptionalIntegration.gif,
          AccountIntegrationChoice.custom('https://manual.example.org/gif'),
        );
        final issued = old.selection(OptionalIntegration.gif);
        // A distinct Preferences wrapper on the same shared store is not replacement.
        await Preferences().init();
        expect(old.isCurrent(issued), isTrue);
        if (useReplacementStore) {
          SharedPreferences.setMockInitialValues({});
          await Preferences().init();
        } else {
          Preference.preferences = null;
        }
        expect(old.isCurrent(issued), isFalse);
        // Use the actual shared-store installation surface, without a manager lookup.
        Preference.preferences = firstStore;
        expect(old.isCurrent(issued), isFalse);
        expect(old.hasCurrentStore, isFalse);
        expect(old.selection(OptionalIntegration.gif).endpoint, isNull);
        final current = manager.optionalServiceRegistry(client)!;
        expect(identical(old, current), isFalse);
        final fresh = current.selection(OptionalIntegration.gif);
        expect(fresh.endpoint.toString(), 'https://manual.example.org/gif');
        expect(current.isCurrent(fresh), isTrue);
      },
    );
  }
  test(
    'replacing the actual preference store fences registry and loads new choices',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues({});
      await Preferences().init();
      final manager = ClientManager();
      addTearDown(manager.close);
      final client = _FakeMatrixClient('store-replacement')
        ..sdk.userId = '@alice:example.test';
      manager.addClient(client);
      final old = manager.optionalServiceRegistry(client)!;
      await old.save(
        OptionalIntegration.gif,
        AccountIntegrationChoice.custom('https://old.example.org/gif'),
      );
      final oldSelection = old.selection(OptionalIntegration.gif);
      await Preferences().init();
      expect(old.isCurrent(oldSelection), isTrue);
      SharedPreferences.setMockInitialValues({});
      await Preferences().init();
      // A held registry must be invalid before any manager getter can dispose it.
      expect(old.isCurrent(oldSelection), isFalse);
      expect(old.selection(OptionalIntegration.gif).endpoint, isNull);
      expect(old.session.isCurrent, isTrue);
      await expectLater(
        old.save(OptionalIntegration.gif, const AccountIntegrationChoice.off()),
        throwsStateError,
      );
      final settings = AccountIntegrationSettings(
        await SharedPreferences.getInstance(),
      );
      await settings.save(
        '@alice:example.test',
        OptionalIntegration.gif,
        const AccountIntegrationChoice.off(),
      );
      await settings.save(
        '@alice:example.test',
        OptionalIntegration.urlPreview,
        AccountIntegrationChoice.custom('https://new.example.org/preview'),
      );
      final current = manager.optionalServiceRegistry(client)!;
      expect(identical(old, current), isFalse);
      expect(old.isCurrent(oldSelection), isFalse);
      expect(
        current.selection(OptionalIntegration.gif).mode,
        IntegrationMode.off,
      );
      expect(
        current.selection(OptionalIntegration.urlPreview).endpoint.toString(),
        'https://new.example.org/preview',
      );
      expect(current.discoverySupported, isTrue);
      expect(current.session.isCurrent, isTrue);
    },
  );
  test(
    'registry attaches after actual Preferences migration and restored identity; removal closes it',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      SharedPreferences.setMockInitialValues({
        'gif_search.relay_base_url': 'https://saved.example.org/gif',
      });
      await Preferences().init();
      final manager = ClientManager();
      addTearDown(manager.close);
      final alice = _FakeMatrixClient('registry-alice');
      manager.addClient(alice);
      expect(manager.optionalServiceRegistry(alice), isNull);
      alice.sdk.userId = '@alice:example.test';
      final registry = manager.optionalServiceRegistry(alice)!;
      expect(
        registry.settings.retainedLegacyGifRelay,
        'https://saved.example.org/gif',
      );
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
      await registry.save(
        OptionalIntegration.gif,
        AccountIntegrationChoice.custom('https://personal.example.org/gif'),
      );
      final bob = _FakeMatrixClient('registry-bob')
        ..sdk.userId = '@bob:other.test';
      manager.addClient(bob);
      final other = manager.optionalServiceRegistry(bob)!;
      expect(other.selection(OptionalIntegration.gif).endpoint, isNull);
      expect(other.authority!.serverName, 'other.test');
      await registry.refresh();
      expect(registry.discoverySupported, isTrue);
      manager.removeClient(alice);
      expect(manager.optionalServiceRegistry(alice), isNull);
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
      expect(other.session.isCurrent, isTrue);
    },
  );
  test('native restoration attaches after Matrix identity loads', () async {
    final manager = ClientManager();
    addTearDown(manager.close);
    final client = _FakeMatrixClient('restored-local');
    manager.addClient(client);
    expect(manager.optionalServiceSession(client), isNull);
    client.sdk.userId = '@restored:example.org';
    final update = expectLater(manager.onClientUpdated.stream, emits(client));
    client.publishSelfUpdated(_FakeProfile());
    await update;
    final session = manager.optionalServiceSession(client)!;
    expect(session.isCurrent, isTrue);
    expect(session.account, 'restored-local');
    expect(await session.runMetadata<int>(work: (_) async => 1), 1);
  });

  test('Matrix relogin cannot bypass the original account admission', () async {
    final manager = ClientManager();
    final first = _FakeMatrixClient('random-local-one');
    first.sdk.userId = '@same:example.org';
    first.logoutGate = Completer<void>();
    manager.addClient(first);
    final held = Completer<int>();
    final old = manager.optionalServiceSession(first)!;
    final pending = old.runMetadata<int>(work: (_) => held.future);
    final logout = manager.logoutClient(first);
    expect(old.isCurrent, isFalse);
    expect(manager.optionalServiceSession(first), isNull);
    expect(await pending, isNull);
    final second = _FakeMatrixClient('random-local-two');
    second.sdk.userId = first.sdk.userId;
    manager.addClient(second);
    final current = manager.optionalServiceSession(second)!;
    var called = false;
    expect(
      await current.runMetadata<int>(
        work: (_) async {
          called = true;
          return 2;
        },
      ),
      isNull,
    );
    expect(called, isFalse);
    first.logoutGate!.complete();
    await logout;
    expect(current.isCurrent, isTrue);
    held.complete(1);
    await OptionalServiceRuntime.instance.whenDrained;
    expect(await current.runMetadata<int>(work: (_) async => 2), 2);
    await manager.close();
  });

  for (final logout in [false, true]) {
    test(
      'late identity cannot attach after removal/logout ($logout)',
      () async {
        final manager = ClientManager();
        final client = _FakeMatrixClient('late-local-$logout');
        manager.addClient(client);
        expect(manager.optionalServiceSession(client), isNull);
        Future<void>? closing;
        if (logout) {
          client.logoutGate = Completer<void>();
          closing = manager.logoutClient(client);
        } else {
          manager.removeClient(client);
        }
        client.sdk.userId = '@late:example.org';
        client.publishSelfUpdated(_FakeProfile());
        await Future<void>.delayed(Duration.zero);
        expect(manager.optionalServiceSession(client), isNull);
        client.logoutGate?.complete();
        await closing;
        await client.close();
        await manager.close();
      },
    );
  }
  test(
    'replacement and manager recreation do not reset unsettled admission',
    () async {
      final firstManager = ClientManager();
      final first = _FakeClient();
      firstManager.addClient(first);
      final session = firstManager.optionalServiceSession(first)!;
      final held = Completer<int>();
      final pending = session.runMetadata<int>(work: (_) => held.future);
      final replacement = _FakeClient();
      firstManager.addClient(replacement);
      expect(await pending, isNull);
      expect(session.isCurrent, isFalse);
      final replacementSession = firstManager.optionalServiceSession(
        replacement,
      )!;
      await Future<void>.delayed(Duration.zero);
      expect(replacementSession.isCurrent, isTrue);
      await firstManager.close();
      expect(replacementSession.isCurrent, isFalse);
      final secondManager = ClientManager();
      final restored = _FakeClient();
      secondManager.addClient(restored);
      var started = false;
      expect(
        await secondManager
            .optionalServiceSession(restored)!
            .runMetadata<int>(
              work: (_) async {
                started = true;
                return 2;
              },
            ),
        isNull,
      );
      expect(started, isFalse);
      held.complete(1);
      await OptionalServiceRuntime.instance.whenDrained;
      expect(
        await secondManager
            .optionalServiceSession(restored)!
            .runMetadata<int>(work: (_) async => 2),
        2,
      );
      await secondManager.close();
    },
  );

  test('logout revokes optional work before awaiting the server', () async {
    final manager = ClientManager();
    final client = _FakeClient();
    client.logoutGate = Completer<void>();
    manager.addClient(client);
    final session = manager.optionalServiceSession(client)!;
    final held = Completer<int>();
    final pending = session.runMetadata<int>(work: (_) => held.future);
    final logout = manager.logoutClient(client);
    expect(session.isCurrent, isFalse);
    expect(await pending, isNull);
    client.logoutGate!.complete();
    await logout;
    held.complete(1);
    await OptionalServiceRuntime.instance.whenDrained;
    await manager.close();
  });
  for (final disposeLocally in [false, true]) {
    test(
      'local removal revokes optional work synchronously (dispose=$disposeLocally)',
      () async {
        final manager = ClientManager();
        final client = _FakeClient();
        manager.addClient(client);
        final session = manager.optionalServiceSession(client)!;
        final held = Completer<int>();
        final pending = session.runMetadata<int>(work: (_) => held.future);
        Future<void>? disposal;
        if (disposeLocally) {
          disposal = manager.disposeClientLocally(client);
        } else {
          manager.removeClient(client);
        }
        expect(session.isCurrent, isFalse);
        expect(await pending, isNull);
        await disposal;
        held.complete(1);
        await OptionalServiceRuntime.instance.whenDrained;
        await client.close();
        await manager.close();
      },
    );
  }
  test('addClient publishes an already-loaded self profile', () async {
    final manager = ClientManager();
    addTearDown(manager.close);
    final client = _FakeClient(
      self: _FakeProfile(avatar: MemoryImage(Uint8List.fromList(const [1]))),
    );

    final update = expectLater(
      manager.onClientUpdated.stream,
      emits(
        predicate<Client>(
          (updated) =>
              identical(updated, client) && updated.self?.avatar != null,
          'the added client with its loaded self avatar',
        ),
      ),
    );

    manager.addClient(client);

    await update;
  });

  test('forwards self profile refreshes after a client is added', () async {
    final manager = ClientManager();
    addTearDown(manager.close);
    final client = _FakeClient();
    manager.addClient(client);

    final update = expectLater(
      manager.onClientUpdated.stream,
      emits(
        predicate<Client>(
          (updated) =>
              identical(updated, client) && updated.self?.avatar != null,
          'the existing client after its self avatar refreshes',
        ),
      ),
    );

    client.publishSelfUpdated(
      _FakeProfile(avatar: MemoryImage(Uint8List.fromList(const [2]))),
    );

    await update;
  });

  test('close cancels space subscriptions owned by the manager', () async {
    final manager = ClientManager();
    final client = _FakeClient();
    final space = _FakeSpace(client);
    client.spacesInternal.add(space);

    manager.addClient(client);
    await Future<void>.delayed(Duration.zero);

    await manager.close();

    expect(space.updateCancelCount, 1);
    expect(space.childRoomCancelCount, 1);
  });

  test(
    'close cancels direct message aggregate component subscriptions',
    () async {
      final manager = ClientManager();
      final directMessages = _FakeDirectMessagesComponent();
      final client = _FakeClient(directMessages: directMessages);
      directMessages.client = client;

      manager.addClient(client);
      await Future<void>.delayed(Duration.zero);

      expect(directMessages.roomsListListenCount, 1);
      expect(directMessages.highlightedListListenCount, 1);

      await manager.close();

      expect(directMessages.roomsListCancelCount, 1);
      expect(directMessages.highlightedListCancelCount, 1);
    },
  );
}

class _FakeClient implements Client {
  Completer<void>? logoutGate;
  int logoutCalls = 0;
  @override
  Future<void> logout() async {
    logoutCalls++;
    await logoutGate?.future;
  }

  _FakeClient({
    this.self,
    this.directMessages,
    this.identifier = 'fake-client',
  });

  final _onSync = StreamController<void>.broadcast();
  final _onSelfUpdated = StreamController<void>.broadcast();
  final _onRoomAdded = StreamController<int>.broadcast();
  final _onRoomRemoved = StreamController<int>.broadcast();
  final _onSpaceAdded = StreamController<int>.broadcast();
  final _onSpaceRemoved = StreamController<int>.broadcast();

  @override
  final String identifier;

  @override
  Profile? self;
  final List<Space> spacesInternal = [];
  final DirectMessagesComponent<_FakeClient>? directMessages;
  bool _closed = false;

  @override
  final StoredStreamController<ClientConnectionStatusUpdate>
  connectionStatusChanged = StoredStreamController();

  @override
  List<Room> get rooms => const [];

  @override
  List<Space> get spaces => spacesInternal;

  void publishSelfUpdated(Profile profile) {
    self = profile;
    _onSelfUpdated.add(null);
  }

  @override
  Stream<void> get onSync => _onSync.stream;

  @override
  Stream<void> get onSelfUpdated => _onSelfUpdated.stream;

  @override
  Stream<int> get onRoomAdded => _onRoomAdded.stream;

  @override
  Stream<int> get onRoomRemoved => _onRoomRemoved.stream;

  @override
  Stream<int> get onSpaceAdded => _onSpaceAdded.stream;

  @override
  Stream<int> get onSpaceRemoved => _onSpaceRemoved.stream;

  @override
  T? getComponent<T extends Component>() {
    final directMessagesComponent = directMessages;
    if (directMessagesComponent is T) {
      return directMessagesComponent as T;
    }

    return null;
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }

    _closed = true;
    final fakeSpaces = spacesInternal.whereType<_FakeSpace>().toList();
    final fakeDirectMessages = directMessages is _FakeDirectMessagesComponent
        ? directMessages as _FakeDirectMessagesComponent
        : null;
    await Future.wait([
      _onSync.close(),
      _onSelfUpdated.close(),
      _onRoomAdded.close(),
      _onRoomRemoved.close(),
      _onSpaceAdded.close(),
      _onSpaceRemoved.close(),
      connectionStatusChanged.close(),
      ...fakeSpaces.map((space) => space.close()),
      if (fakeDirectMessages != null) fakeDirectMessages.close(),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeMatrixClient extends _FakeClient implements MatrixClient {
  _FakeMatrixClient(String identifier) : super(identifier: identifier);
  @override
  bool isLoggedIn() => !_closed;
  final sdk = _FakeMatrixSdk();

  @override
  matrix.Client getMatrixClient() => sdk;
}

class _GifCredentials implements GifCredentialStorage {
  final values = <String, String>{};
  final deleteStarted = Completer<void>();
  Completer<void>? deleteGate;
  bool failDelete = false;
  @override
  Future<String?> read(String reference) async => values[reference];
  @override
  Future<void> write(String reference, String value) async {
    values[reference] = value;
  }

  @override
  Future<void> delete(String reference) async {
    if (!deleteStarted.isCompleted) deleteStarted.complete();
    await deleteGate?.future;
    if (failDelete)
      throw StateError('Synthetic secure storage deletion failure');
    values.remove(reference);
  }
}

class _FakeMatrixSdk implements matrix.Client {
  String? userId;
  @override
  String? get userID => userId;
  @override
  Uri get homeserver => Uri.parse('https://example.test');
  @override
  Uri get baseUri => homeserver;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _PreviewTransport implements OptionalServiceTransport {
  final endpoints = <Uri>[];
  Completer<Map<String, Object?>?>? held;
  final entered = Completer<void>();
  @override
  Future<OptionalDiscoveryResponse?> inspectDiscovery(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required Uri? Function(Map<String, dynamic>) manifestUriFor,
  }) async => null;
  @override
  Future<Map<String, Object?>?> preview(
    Uri endpoint,
    Uri target, {
    required String account,
    required bool Function() isCurrent,
    void Function(int status)? onStatus,
  }) async {
    if (!isCurrent()) return null;
    endpoints.add(endpoint);
    onStatus?.call(200);
    if (held != null) {
      entered.complete();
      return held!.future;
    }
    return {'og:title': 'Chosen'};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PreviewRoom implements Room {
  _PreviewRoom(this.client);
  @override
  final Client client;
  @override
  String get identifier => '!preview:example.test';
  @override
  bool get isE2EE => false;
  @override
  bool get shouldPreviewMedia => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSpace implements Space {
  _FakeSpace(this.client);

  late final StreamController<void> _onUpdate =
      StreamController<void>.broadcast(
        onListen: () => updateListenCount += 1,
        onCancel: () => updateCancelCount += 1,
      );
  late final StreamController<Room> _onChildRoomUpdated =
      StreamController<Room>.broadcast(
        onListen: () => childRoomListenCount += 1,
        onCancel: () => childRoomCancelCount += 1,
      );
  int updateListenCount = 0;
  int updateCancelCount = 0;
  int childRoomListenCount = 0;
  int childRoomCancelCount = 0;
  bool _closed = false;

  @override
  final Client client;

  @override
  String get identifier => 'fake-space';

  @override
  Stream<void> get onUpdate => _onUpdate.stream;

  @override
  Stream<Room> get onChildRoomUpdated => _onChildRoomUpdated.stream;

  Future<void> close() async {
    if (_closed) {
      return;
    }

    _closed = true;
    await Future.wait([_onUpdate.close(), _onChildRoomUpdated.close()]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeDirectMessagesComponent
    implements DirectMessagesComponent<_FakeClient> {
  @override
  late _FakeClient client;
  int roomsListListenCount = 0;
  int roomsListCancelCount = 0;
  int highlightedListListenCount = 0;
  int highlightedListCancelCount = 0;

  late final StreamController<void> _roomsListController =
      StreamController<void>.broadcast(
        onListen: () => roomsListListenCount += 1,
        onCancel: () => roomsListCancelCount += 1,
      );
  late final StreamController<void> _highlightedListController =
      StreamController<void>.broadcast(
        onListen: () => highlightedListListenCount += 1,
        onCancel: () => highlightedListCancelCount += 1,
      );

  @override
  List<Room> directMessageRooms = const [];

  @override
  List<Room> highlightedRoomsList = const [];

  @override
  Stream<void> get onRoomsListUpdated => _roomsListController.stream;

  @override
  Stream<void> get onHighlightedRoomsListUpdated =>
      _highlightedListController.stream;

  @override
  bool isRoomDirectMessage(Room room) => false;

  Future<void> close() async {
    await Future.wait([
      _roomsListController.close(),
      _highlightedListController.close(),
    ]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeProfile implements Profile {
  const _FakeProfile({this.avatar});

  @override
  final ImageProvider? avatar;

  @override
  String get identifier => '@user:example.org';

  @override
  String get userName => identifier;

  @override
  String get displayName => 'Test User';

  @override
  String? get detail => identifier;

  @override
  ImageProvider? get banner => null;

  @override
  Color get defaultColor => Colors.blue;

  @override
  String get source => '';
}

class _ActivityStorage implements SecureKeyValueStore {
  bool throwDelete = false;
  final values = <String, String>{};
  Completer<void>? deleteGate;
  final deleteStarted = Completer<void>();
  @override
  Future<String?> read({required String key}) async => values[key];
  @override
  Future<void> write({required String key, required String value}) async {
    values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    if (!deleteStarted.isCompleted) deleteStarted.complete();
    await deleteGate?.future;
    if (throwDelete) throw StateError('synthetic deletion failure');
    values.remove(key);
  }
}
