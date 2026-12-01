import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intergalactic/config/account_integration_settings.dart';
import 'package:intergalactic/config/homeserver_service_registry.dart';
import 'package:intergalactic/config/gif_client_configuration.dart';
import 'package:intergalactic/client/optional_services/optional_gif_v2.dart';
import 'package:intergalactic/client/optional_services/optional_service_runtime.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport.dart';

void main() {
  late AccountIntegrationSettings settings;
  late OptionalServiceSession session;
  late _Transport transport;
  late HomeserverServiceRegistry registry;
  GifOpenIdProof? openIdProof;
  var now = Duration.zero;
  Map<String, dynamic> authority({String server = 'example.test'}) => {
    'm.homeserver': {'base_url': 'https://delegated.example.net'},
    'space.ourgalaxy.intergalactic.services': {
      'version': 1,
      'server_name': server,
      'manifest_url': 'https://example.test/config/services',
      'allowed_origins': ['https://services.example.test'],
    },
  };
  Map<String, dynamic> manifest({
    String endpoint = 'https://services.example.test/search',
  }) => {
    'schema': 'space.ourgalaxy.intergalactic.services',
    'version': 1,
    'server_name': 'example.test',
    'revision': 'fixture-1',
    'cache_ttl_seconds': 100,
    'capabilities': {
      'gif': {
        'enabled': true,
        'protocol': 'ig.gif.v1',
        'auth': 'none',
        'endpoint': endpoint,
      },
      'url_preview': {
        'enabled': true,
        'protocol': 'unsupported',
        'auth': 'none',
        'endpoint': endpoint,
      },
      'recovery': {'enabled': true, 'endpoint': 'https://ignored.example.test'},
    },
  };
  OptionalMetadataResponse doc(
    Map<String, dynamic> body, {
    String? cache,
    String? age,
  }) => OptionalMetadataResponse(
    OptionalMetadataStatus.valid,
    body: body,
    cacheControl: cache,
    age: age,
    receivedAt: now,
  );
  Map<String, dynamic> directConfiguration({
    String key = 'NOT_A_REAL_KEY_TEST_ONLY',
    int ttl = 100,
  }) => {
    'schema': GifClientConfiguration.schema,
    'version': 1,
    'server_name': 'example.test',
    'revision': 'fixture-1',
    'provider': 'klipy',
    'api_family': 'klipy-compatible-v2',
    'policy_revision': 'klipy.direct.v1',
    'credential_class': 'public-client',
    'client_key': key,
    'platforms': ['windows'],
    'channels': ['debug'],
    'cache_ttl_seconds': ttl,
  };
  Map<String, dynamic> directManifest() {
    final value = manifest();
    (value['capabilities'] as Map)['gif']['protocol'] =
        GifClientConfiguration.protocol;
    return value;
  }

  Map<String, dynamic> openIdManifest() {
    final value = directManifest();
    (value['capabilities'] as Map)['gif'] = {
      'enabled': true,
      'protocol': GifClientConfiguration.openIdProtocol,
      'auth': 'matrix-openid',
      'endpoint': 'https://services.example.test/ig/v1/gif-client/openid',
    };
    return value;
  }

  Map<String, dynamic> relayManifest() {
    // Match decoded wire JSON, including maps whose values may be replaced by
    // malformed/null fixture values without a Dart generic-type failure first.
    final value = jsonDecode(jsonEncode(manifest())) as Map<String, dynamic>;
    (value['capabilities'] as Map)['gif'] = {
      'enabled': true,
      'protocol': 'ig.gif.v2',
      'auth': 'none',
      'endpoint': 'https://services.example.test/search',
      'attribution': {
        'provider_id': 'klipy',
        'policy_revision': 'klipy.relay-link.v1',
        'search_label': 'Search KLIPY',
        'provider_label': 'KLIPY',
      },
      'media_delivery': 'direct-provider',
      'reporting': {
        'protocol': 'ig.gif.share.v1',
        'endpoint': 'https://services.example.test/report',
      },
    };
    (value['capabilities'] as Map)['url_preview']['protocol'] =
        'ig.url-preview.v1';
    return value;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    settings = AccountIntegrationSettings(
      await SharedPreferences.getInstance(),
    );
    await settings.migrateLegacy();
    session = OptionalServiceRuntime.instance.attach(
      'registry',
      Object(),
      accountIdentity: 'matrix:@a:example.test',
    );
    now = Duration.zero;
    openIdProof = null;
    transport = _Transport()
      ..authority = doc(authority())
      ..manifest = doc(manifest());
    registry = HomeserverServiceRegistry(
      matrixUserId: '@a:example.test',
      session: session,
      settings: settings,
      transport: transport,
      gifOpenIdProof: () async => openIdProof,
      clock: () => now,
    );
  });
  tearDown(() {
    registry.dispose();
    session.revoke();
  });

  for (final policy in ['TTL0', 'no-store', 'no-cache']) {
    test(
      '$policy observation is endpoint-free and cannot replace resolve or consent',
      () async {
        final value = manifest();
        (value['capabilities'] as Map)['url_preview']['protocol'] =
            'ig.url-preview.v1';
        if (policy == 'TTL0') value['cache_ttl_seconds'] = 0;
        transport.manifest = doc(
          value,
          cache: policy == 'TTL0' ? null : policy,
        );
        await registry.refresh();
        expect(registry.state, ServiceDiscoveryState.available);
        expect(
          registry.observedStateFor(OptionalIntegration.urlPreview),
          ServiceDiscoveryState.available,
        );
        expect(
          registry.selection(OptionalIntegration.urlPreview).endpoint,
          isNull,
        );
        final first = await registry.resolve(OptionalIntegration.urlPreview);
        expect(first.endpoint, isNotNull);
        expect(
          await registry.preview(
            first,
            Uri.parse('https://link.example.org/'),
            isAllowed: () => false,
          ),
          isNull,
        );
        final second = await registry.resolve(OptionalIntegration.urlPreview);
        expect(second.endpoint, isNotNull);
        expect(
          transport.urls.length,
          3,
          reason: 'Observation never substitutes for discovery',
        );
        expect(
          registry.selection(OptionalIntegration.urlPreview).endpoint,
          isNull,
        );
      },
    );
  }
  test(
    'capability observation distinguishes disabled or absent preview from advertised GIF',
    () async {
      for (final present in [false, true]) {
        final value = manifest();
        if (present) {
          (value['capabilities'] as Map)['url_preview'] = {'enabled': false};
        } else {
          (value['capabilities'] as Map).remove('url_preview');
        }
        value['cache_ttl_seconds'] = 0;
        transport.manifest = doc(value, cache: 'no-store');
        await registry.refresh(force: true);
        expect(registry.state, ServiceDiscoveryState.available);
        expect(
          registry.observedStateFor(OptionalIntegration.gif),
          ServiceDiscoveryState.available,
        );
        expect(
          registry.observedStateFor(OptionalIntegration.urlPreview),
          ServiceDiscoveryState.absent,
        );
      }
    },
  );
  test(
    'expired, failed and rejected observations cannot retain positive status',
    () async {
      final value = manifest();
      (value['capabilities'] as Map)['url_preview']['protocol'] =
          'ig.url-preview.v1';
      value['cache_ttl_seconds'] = 0;
      transport.manifest = doc(value, cache: 'no-store, max-age=2');
      final selected = await registry.resolve(OptionalIntegration.urlPreview);
      expect(selected.endpoint, isNotNull);
      now = const Duration(seconds: 3);
      expect(
        registry.observedStateFor(OptionalIntegration.urlPreview),
        ServiceDiscoveryState.unavailable,
      );
      expect(registry.isCurrent(selected), isFalse);
      transport.manifest = OptionalMetadataResponse(
        OptionalMetadataStatus.transient,
      );
      await registry.refresh(force: true);
      expect(
        registry.observedStateFor(OptionalIntegration.urlPreview),
        ServiceDiscoveryState.unavailable,
      );
      transport.manifest = OptionalMetadataResponse(
        OptionalMetadataStatus.invalid,
      );
      await registry.refresh(force: true);
      expect(
        registry.observedStateFor(OptionalIntegration.urlPreview),
        ServiceDiscoveryState.invalid,
      );
    },
  );
  test(
    'source choice, store and session fences also revoke observation only status',
    () async {
      final value = manifest();
      (value['capabilities'] as Map)['url_preview']['protocol'] =
          'ig.url-preview.v1';
      value['cache_ttl_seconds'] = 0;
      transport.manifest = doc(value, cache: 'no-store');
      await registry.refresh();
      await registry.save(
        OptionalIntegration.urlPreview,
        const AccountIntegrationChoice.off(),
      );
      await registry.save(
        OptionalIntegration.urlPreview,
        const AccountIntegrationChoice.homeserver(),
      );
      expect(
        registry.observedStateFor(OptionalIntegration.urlPreview),
        ServiceDiscoveryState.unavailable,
      );
      await registry.refresh(force: true);
      expect(
        registry.observedStateFor(OptionalIntegration.urlPreview),
        ServiceDiscoveryState.available,
      );
      var currentStore = true;
      final bound = HomeserverServiceRegistry(
        matrixUserId: registry.matrixUserId,
        session: session,
        settings: settings,
        transport: transport,
        clock: () => now,
        isCurrentStore: () => currentStore,
      );
      await bound.refresh();
      currentStore = false;
      expect(
        bound.observedStateFor(OptionalIntegration.urlPreview),
        ServiceDiscoveryState.unavailable,
      );
      bound.dispose();
      session.revoke();
      expect(
        registry.observedStateFor(OptionalIntegration.urlPreview),
        ServiceDiscoveryState.unavailable,
      );
    },
  );

  test(
    'frozen operator v1 fixture selects independent GIF and preview endpoints',
    () async {
      final fixture =
          jsonDecode(
                File(
                  'test/client/optional_services/fixtures/service_metadata_v1.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      transport.authority = doc({
        optionalServicesNamespace: fixture['authority'],
      });
      transport.manifest = doc(
        Map<String, dynamic>.from(fixture['manifest'] as Map),
      );
      final preview = await registry.resolve(OptionalIntegration.urlPreview);
      expect(preview.protocol, 'ig.url-preview.v1');
      expect(
        preview.endpoint.toString(),
        'https://services.example.test/ig/v1/url-preview',
      );
      expect(registry.selection(OptionalIntegration.gif).protocol, 'ig.gif.v1');
      expect(
        registry.selection(OptionalIntegration.gif).endpoint.toString(),
        'https://services.example.test/ig/v1/gif/search',
      );
      expect(
        transport.manifestUrls.single.toString(),
        'https://example.test/.well-known/intergalactic/services/v1',
      );
    },
  );

  test(
    'preview uses only its selected capability and discards revoked delivery',
    () async {
      final target = Uri.parse('https://news.example.org/page');
      await registry.save(
        OptionalIntegration.gif,
        AccountIntegrationChoice.custom('https://gif.example.org/search'),
      );
      expect(
        await registry.preview(
          registry.selection(OptionalIntegration.gif),
          target,
          isAllowed: () => true,
        ),
        isNull,
      );
      expect(transport.previewTargets, isEmpty);

      await registry.save(
        OptionalIntegration.urlPreview,
        AccountIntegrationChoice.custom('https://preview.example.org/exact'),
      );
      final selection = registry.selection(OptionalIntegration.urlPreview);
      transport.previewHeld = Completer<Map<String, Object?>?>();
      var allowed = true;
      final pending = registry.preview(
        selection,
        target,
        isAllowed: () => allowed,
      );
      expect(transport.previewTargets, [target]);
      expect(transport.previewAccounts, [session.account]);
      expect(
        transport.previewEndpoints.single.toString(),
        'https://preview.example.org/exact',
      );
      allowed = false;
      transport.previewHeld!.complete({'og:title': 'late'});
      expect(await pending, isNull);
      expect(
        await registry.preview(selection, target, isAllowed: () => false),
        isNull,
      );
      expect(transport.previewTargets.length, 1);

      await registry.save(
        OptionalIntegration.urlPreview,
        const AccountIntegrationChoice.off(),
      );
      expect(
        await registry.preview(selection, target, isAllowed: () => true),
        isNull,
      );
      expect(transport.previewTargets.length, 1);
    },
  );

  testWidgets(
    'scheduled positive refresh obeys floor; all manual choices cancel it',
    (tester) async {
      transport.manifest = doc({...manifest(), 'cache_ttl_seconds': 10});
      await registry.refresh();
      now = const Duration(seconds: 11);
      await tester.pump(const Duration(seconds: 11));
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
      expect(transport.urls.length, 1);
      now = const Duration(seconds: 30);
      transport.authority = doc(authority());
      transport.manifest = doc(manifest());
      await tester.pump(const Duration(seconds: 19));
      expect(transport.urls.length, 2);
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNotNull);
      await tester.runAsync(() async {
        await registry.save(
          OptionalIntegration.gif,
          const AccountIntegrationChoice.off(),
        );
        await registry.save(
          OptionalIntegration.urlPreview,
          AccountIntegrationChoice.custom('https://manual.example.org/preview'),
        );
      });
      now = const Duration(seconds: 400);
      await tester.pump(const Duration(seconds: 370));
      expect(transport.urls.length, 2);
    },
  );
  testWidgets(
    'scheduled Retry-After waits to deadline and disposal cancels retry',
    (tester) async {
      transport.authority = OptionalMetadataResponse(
        OptionalMetadataStatus.transient,
        retryAfter: '3600',
      );
      await registry.refresh();
      now = const Duration(seconds: 3599);
      await tester.pump(const Duration(seconds: 3599));
      expect(transport.urls.length, 1);
      now = const Duration(seconds: 3600);
      await tester.pump(const Duration(seconds: 1));
      expect(transport.urls.length, 2);
      // Use a separate disposable registry so the fixture teardown stays single-owner.
      final disposable = HomeserverServiceRegistry(
        matrixUserId: '@a:example.test',
        session: session,
        settings: settings,
        transport: transport,
        clock: () => now,
      );
      await disposable.refresh();
      disposable.dispose();
      expect(transport.urls.length, 3);
      now = const Duration(seconds: 7200);
      await tester.pump(const Duration(seconds: 3600));
      expect(
        transport.urls.length,
        4,
        reason: 'only the live registry retries',
      );
      await tester.runAsync(() async {
        await registry.save(
          OptionalIntegration.gif,
          const AccountIntegrationChoice.off(),
        );
        await registry.save(
          OptionalIntegration.urlPreview,
          const AccountIntegrationChoice.off(),
        );
      });
      now = const Duration(seconds: 11000);
      await tester.pump(const Duration(seconds: 3800));
      expect(transport.urls.length, 4);
    },
  );

  test(
    'server parser preserves explicit port but well-known uses default443',
    () {
      final parsed = OptionalServiceAuthority.parse('EXAMPLE.test:00443');
      expect(parsed.serverName, 'example.test:443');
      expect(
        parsed.wellKnown.toString(),
        'https://example.test/.well-known/matrix/client',
      );
      expect(
        OptionalServiceAuthority.parse('example.test').serverName,
        'example.test',
      );
      expect(
        OptionalServiceAuthority.parse('example.test:8448').wellKnown.port,
        443,
      );
      expect(
        OptionalServiceAuthority.parse('xn--bcher-kva.example').serverName,
        'xn--bcher-kva.example',
      );
    },
  );
  test('server parser rejects ambiguous and unsupported raw authorities', () {
    for (final input in [
      'example.test:',
      'example.test:0',
      'example.test:65536',
      'example.test:+443',
      'example.test:1e3',
      'example.test:443/',
      'example.test.',
      'user@example.test',
      'example%2etest',
      'bücher.example',
      '[2001:4860:4860::8888]:443',
      '127.0.0.1',
      'localhost',
      'a.local',
    ]) {
      expect(
        () => OptionalServiceAuthority.parse(input),
        throwsFormatException,
        reason: input,
      );
    }
  });
  test(
    'uses Matrix server name not delegated API host; quarantines bad capability',
    () async {
      await registry.refresh();
      expect(
        transport.urls.single.toString(),
        'https://example.test/.well-known/matrix/client',
      );
      expect(
        transport.manifestUrls.single.toString(),
        'https://example.test/config/services',
      );
      expect(
        registry.selection(OptionalIntegration.gif).endpoint.toString(),
        'https://services.example.test/search',
      );
      expect(
        registry.selection(OptionalIntegration.urlPreview).endpoint,
        isNull,
      );
    },
  );
  test('Off and Custom saved during refresh survive late metadata', () async {
    transport.held = Completer<void>();
    final pending = registry.refresh();
    await registry.save(
      OptionalIntegration.gif,
      const AccountIntegrationChoice.off(),
    );
    await registry.save(
      OptionalIntegration.urlPreview,
      AccountIntegrationChoice.custom('https://manual.example.org/preview'),
    );
    transport.held!.complete();
    await pending;
    expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
    expect(
      registry.selection(OptionalIntegration.urlPreview).endpoint.toString(),
      'https://manual.example.org/preview',
    );
  });
  test(
    'transient failure retains permitted lease but never extends expiry',
    () async {
      await registry.refresh();
      final first = registry.selection(OptionalIntegration.gif);
      now = const Duration(seconds: 50);
      transport.authority = OptionalMetadataResponse(
        OptionalMetadataStatus.transient,
      );
      await registry.refresh(force: true);
      expect(
        registry.selection(OptionalIntegration.gif).endpoint,
        first.endpoint,
      );
      expect(registry.generation, first.generation);
      now = const Duration(seconds: 101);
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
      expect(registry.isCurrent(first), isFalse);
    },
  );
  for (final change in [
    'origin',
    'manifest',
    'no-cache',
    'no-store',
    'expiry',
  ]) {
    test(
      'fresh authority $change fences old endpoint after manifest failure',
      () async {
        await registry.refresh();
        final old = registry.selection(OptionalIntegration.gif);
        now = const Duration(seconds: 50);
        final body = authority();
        final entry = body[optionalServicesNamespace] as Map;
        if (change == 'origin') entry['allowed_origins'] = <String>[];
        if (change == 'manifest')
          entry['manifest_url'] = 'https://example.test/new-manifest';
        transport.authority = doc(
          body,
          cache: switch (change) {
            'no-cache' => 'no-cache',
            'no-store' => 'no-store',
            'expiry' => 'max-age=0',
            _ => null,
          },
        );
        transport.manifest = OptionalMetadataResponse(
          OptionalMetadataStatus.transient,
        );
        await registry.refresh(force: true);
        expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
        expect(registry.isCurrent(old), isFalse);
      },
    );
  }
  test(
    'ordinary resolve honors Retry-After; explicit user retry may override',
    () async {
      transport.authority = OptionalMetadataResponse(
        OptionalMetadataStatus.transient,
        retryAfter: '3600',
      );
      expect(
        (await registry.resolve(OptionalIntegration.gif)).endpoint,
        isNull,
      );
      expect(
        (await registry.resolve(OptionalIntegration.gif)).endpoint,
        isNull,
      );
      expect(transport.urls.length, 1);
      now = const Duration(seconds: 3599);
      await registry.resolve(OptionalIntegration.gif);
      expect(transport.urls.length, 1);
      await registry.refresh(force: true);
      expect(transport.urls.length, 2);
      now = const Duration(seconds: 7200);
      await registry.resolve(OptionalIntegration.gif);
      expect(transport.urls.length, 3);
    },
  );
  test('ordinary resolve honors negative absence cooldown', () async {
    transport.authority = OptionalMetadataResponse(
      OptionalMetadataStatus.absent,
    );
    await registry.resolve(OptionalIntegration.gif);
    await registry.resolve(OptionalIntegration.gif);
    expect(transport.urls.length, 1);
    now = const Duration(seconds: 299);
    await registry.resolve(OptionalIntegration.gif);
    expect(transport.urls.length, 1);
    now = const Duration(seconds: 300);
    await registry.resolve(OptionalIntegration.gif);
    expect(transport.urls.length, 2);
  });
  for (final change in [
    'origin',
    'manifest',
    'no-cache',
    'no-store',
    'absence',
  ]) {
    test(
      'canceled manifest after fresh authority $change revokes old authorization',
      () async {
        await registry.refresh();
        final old = registry.selection(OptionalIntegration.gif);
        now = const Duration(seconds: 50);
        final body = change == 'absence' ? <String, dynamic>{} : authority();
        if (change == 'origin')
          (body[optionalServicesNamespace] as Map)['allowed_origins'] =
              <String>[];
        if (change == 'manifest')
          (body[optionalServicesNamespace] as Map)['manifest_url'] =
              'https://example.test/replaced';
        transport.authority = doc(
          body,
          cache: change == 'no-cache' || change == 'no-store' ? change : null,
        );
        transport.cancelAfterAuthority = true;
        await registry.refresh(force: true);
        expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
        expect(registry.isCurrent(old), isFalse);
      },
    );
  }
  for (final policy in ['TTL0', 'TTL1', 'authority HTTP', 'manifest HTTP']) {
    test(
      'contracting $policy lifetime fences previously issued selection',
      () async {
        await registry.refresh();
        final old = registry.selection(OptionalIntegration.gif);
        now = const Duration(seconds: 50);
        transport.authority = doc(
          authority(),
          cache: policy == 'authority HTTP' ? 'max-age=1' : null,
        );
        transport.manifest = doc({
          ...manifest(),
          'cache_ttl_seconds': switch (policy) {
            'TTL0' => 0,
            'TTL1' => 1,
            _ => 100,
          },
        }, cache: policy == 'manifest HTTP' ? 'max-age=1' : null);
        await registry.refresh(force: true);
        now = const Duration(seconds: 52);
        expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
        expect(registry.isCurrent(old), isFalse);
      },
    );
  }
  test(
    'ordinary identical renewal preserves current generation and old bounded selection',
    () async {
      await registry.refresh();
      final old = registry.selection(OptionalIntegration.gif);
      now = const Duration(seconds: 50);
      transport.authority = doc(authority());
      transport.manifest = doc(manifest());
      await registry.refresh(force: true);
      now = const Duration(seconds: 52);
      expect(registry.generation, old.generation);
      expect(registry.isCurrent(old), isTrue);
      expect(
        registry.selection(OptionalIntegration.gif).endpoint,
        old.endpoint,
      );
      now = const Duration(seconds: 101);
      expect(registry.isCurrent(old), isFalse);
      expect(
        registry.selection(OptionalIntegration.gif).endpoint,
        old.endpoint,
      );
    },
  );
  test(
    'renewal after a contracted lease cannot revive an older issued selection',
    () async {
      await registry.refresh();
      final old = registry.selection(OptionalIntegration.gif);
      now = const Duration(seconds: 50);
      transport.authority = doc(authority());
      transport.manifest = doc({...manifest(), 'cache_ttl_seconds': 1});
      await registry.refresh(force: true);
      now = const Duration(seconds: 52);
      expect(registry.isCurrent(old), isFalse);
      now = const Duration(seconds: 60);
      transport.authority = doc(authority());
      transport.manifest = doc(manifest());
      await registry.refresh(force: true);
      expect(registry.isCurrent(old), isFalse);
      expect(
        registry.isCurrent(registry.selection(OptionalIntegration.gif)),
        isTrue,
      );
    },
  );
  test(
    'null before authority observation retains only the original unexpired lease',
    () async {
      await registry.refresh();
      final old = registry.selection(OptionalIntegration.gif);
      now = const Duration(seconds: 50);
      transport.cancelBeforeAuthority = true;
      await registry.refresh(force: true);
      expect(
        registry.selection(OptionalIntegration.gif).endpoint,
        old.endpoint,
      );
      expect(registry.isCurrent(old), isTrue);
      expect(registry.generation, old.generation);
      now = const Duration(seconds: 101);
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
      expect(registry.isCurrent(old), isFalse);
    },
  );
  test(
    'store incarnation fence suppresses held Custom selection and pending metadata without lookup',
    () async {
      registry.dispose();
      var incarnation = 1;
      final captured = incarnation;
      registry = HomeserverServiceRegistry(
        matrixUserId: '@a:example.test',
        session: session,
        settings: settings,
        transport: transport,
        clock: () => now,
        isCurrentStore: () => incarnation == captured,
      );
      await registry.save(
        OptionalIntegration.gif,
        AccountIntegrationChoice.custom('https://manual.example.org/gif'),
      );
      final custom = registry.selection(OptionalIntegration.gif);
      transport.held = Completer<void>();
      final pending = registry.refresh();
      incarnation++;
      expect(registry.isCurrent(custom), isFalse);
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
      transport.held!.complete();
      await pending;
      expect(transport.manifestUrls, isEmpty);
      expect(
        registry.selection(OptionalIntegration.urlPreview).endpoint,
        isNull,
      );
      // A later incarnation must not revive the old registry against the same data.
      incarnation++;
      await registry.refresh(force: true);
      expect(transport.urls.length, 1);
      await expectLater(
        registry.save(
          OptionalIntegration.gif,
          const AccountIntegrationChoice.off(),
        ),
        throwsStateError,
      );
    },
  );
  test(
    'disabled capabilities use negative cooldown rather than short positive TTL',
    () async {
      transport.manifest = doc({
        ...manifest(),
        'capabilities': {},
        'cache_ttl_seconds': 1,
      });
      expect(
        (await registry.resolve(OptionalIntegration.gif)).endpoint,
        isNull,
      );
      now = const Duration(seconds: 2);
      await registry.resolve(OptionalIntegration.gif);
      expect(transport.urls.length, 1);
      now = const Duration(seconds: 300);
      await registry.resolve(OptionalIntegration.gif);
      expect(transport.urls.length, 2);
    },
  );
  test(
    'successful no-cache operations revalidate despite positive scheduling floor',
    () async {
      transport.authority = doc(authority(), cache: 'no-cache');
      expect(
        (await registry.resolve(OptionalIntegration.gif)).endpoint,
        isNotNull,
      );
      expect(
        (await registry.resolve(OptionalIntegration.gif)).endpoint,
        isNotNull,
      );
      expect(transport.urls.length, 2);
    },
  );
  test(
    'no-cache fails required revalidation; no-store and TTL0 never reusable',
    () async {
      transport.authority = doc(authority(), cache: 'max-age=200, no-cache');
      await registry.refresh();
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
      expect(
        (await registry.resolve(OptionalIntegration.gif)).endpoint,
        isNotNull,
      );
      transport.manifest = OptionalMetadataResponse(
        OptionalMetadataStatus.transient,
      );
      expect(
        (await registry.resolve(OptionalIntegration.gif)).endpoint,
        isNull,
      );
      transport.authority = doc(authority(), cache: 'max-age=200, no-store');
      transport.manifest = doc(manifest());
      // Recovery before the failure cooldown requires an explicit user retry.
      await registry.refresh(force: true);
      expect(
        (await registry.resolve(OptionalIntegration.gif)).endpoint,
        isNotNull,
      );
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
      transport.authority = doc(authority());
      transport.manifest = doc({...manifest(), 'cache_ttl_seconds': 0});
      expect(
        (await registry.resolve(OptionalIntegration.gif)).endpoint,
        isNotNull,
      );
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
    },
  );
  test('authority freshness Age and manifest TTL use minimum', () async {
    transport.authority = doc(authority(), cache: 'max-age=30', age: '20');
    transport.manifest = doc(manifest(), cache: 'max-age=300');
    await registry.refresh();
    expect(registry.selection(OptionalIntegration.gif).endpoint, isNotNull);
    now = const Duration(seconds: 11);
    expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
  });
  test(
    'absence, trust failure, wrong binding and unlisted origin revoke immediately',
    () async {
      for (final failure in [
        OptionalMetadataStatus.absent,
        OptionalMetadataStatus.invalid,
      ]) {
        transport.authority = doc(authority());
        transport.manifest = doc(manifest());
        await registry.refresh(force: true);
        final old = registry.selection(OptionalIntegration.gif);
        transport.authority = OptionalMetadataResponse(failure);
        await registry.refresh(force: true);
        expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
        expect(registry.isCurrent(old), isFalse);
      }
      transport.authority = doc(authority(server: 'other.test'));
      transport.manifest = doc(manifest());
      await registry.refresh(force: true);
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
      transport.authority = doc(authority());
      transport.manifest = doc(
        manifest(endpoint: 'https://unlisted.example.test/search'),
      );
      await registry.refresh(force: true);
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
    },
  );
  test(
    'identical refresh keeps generation; removal/readd cannot revive old result',
    () async {
      await registry.refresh();
      final old = registry.selection(OptionalIntegration.gif);
      await registry.refresh(force: true);
      expect(registry.generation, old.generation);
      transport.manifest = doc({...manifest(), 'capabilities': {}});
      await registry.refresh(force: true);
      transport.manifest = doc(manifest());
      await registry.refresh(force: true);
      expect(registry.isCurrent(old), isFalse);
    },
  );
  test(
    'logout/replacement fences late delivery and another account preferences',
    () async {
      transport.held = Completer<void>();
      final pending = registry.refresh();
      session.revoke();
      transport.held!.complete();
      await pending;
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
      expect(
        settings.read('@b:other.test', OptionalIntegration.gif).mode,
        IntegrationMode.homeserver,
      );
      await expectLater(
        registry.save(
          OptionalIntegration.gif,
          const AccountIntegrationChoice.off(),
        ),
        throwsStateError,
      );
    },
  );
  test(
    'default transport is unavailable without a selected endpoint',
    () async {
      final inactive = HomeserverServiceRegistry(
        matrixUserId: '@b:other.test',
        session: session,
        settings: settings,
      );
      addTearDown(inactive.dispose);
      await inactive.refresh();
      expect(inactive.discoverySupported, isFalse);
      expect(inactive.selection(OptionalIntegration.gif).endpoint, isNull);
    },
  );
  test(
    'expired authority during manifest fetch cannot authorize foreground use',
    () async {
      transport.authority = doc(authority(), cache: 'max-age=1');
      transport.held = Completer<void>();
      final pending = registry.resolve(OptionalIntegration.gif);
      now = const Duration(seconds: 2);
      transport.held!.complete();
      expect((await pending).endpoint, isNull);
    },
  );
  test(
    'raw manifest path/origin tricks and invalid envelope types never select service',
    () async {
      for (final raw in [
        'https://other.example.test/config',
        'https://example.test/a/../config',
        'https://example.test/a%2fconfig',
        'https://@example.test/config',
        'https://example.test/config?key=not-a-credential-permit',
      ]) {
        final body = authority();
        (body[optionalServicesNamespace] as Map)['manifest_url'] = raw;
        transport.authority = doc(body);
        await registry.refresh(force: true);
        expect(
          registry.selection(OptionalIntegration.gif).endpoint,
          isNull,
          reason: raw,
        );
      }
      for (final body in [
        {...manifest(), 'version': 1.0},
        {...manifest(), 'cache_ttl_seconds': 1.0},
        {...manifest(), 'cache_ttl_seconds': null},
        {...manifest(), 'cache_ttl_seconds': 3601},
        {...manifest(), 'revision': ''},
        {...manifest(), 'server_name': 'example.test:443'},
      ]) {
        transport.authority = doc(authority());
        transport.manifest = doc(body);
        await registry.refresh(force: true);
        expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
      }
    },
  );
  test(
    'absence stops manifest request; user retries deduplicate; all Off/Custom stops discovery',
    () async {
      transport.authority = doc({
        'm.homeserver': {'base_url': 'https://delegated.example.org'},
      });
      await registry.refresh();
      expect(transport.manifestUrls, isEmpty);
      transport.authority = doc(authority());
      transport.held = Completer<void>();
      final first = registry.refresh(force: true);
      final second = registry.refresh(force: true);
      expect(transport.urls.length, 2);
      transport.held!.complete();
      await Future.wait([first, second]);
      await registry.save(
        OptionalIntegration.gif,
        const AccountIntegrationChoice.off(),
      );
      await registry.save(
        OptionalIntegration.urlPreview,
        AccountIntegrationChoice.custom(
          'https://personal.example.test/preview',
        ),
      );
      await registry.refresh(force: true);
      expect(transport.urls.length, 2);
    },
  );
  test(
    'store clear invalidates attached registry before any subsequent request',
    () async {
      await registry.refresh();
      final old = registry.selection(OptionalIntegration.gif);
      final store = await SharedPreferences.getInstance();
      await AccountIntegrationSettings.synchronizeStore(store, () async {
        await store.clear();
      });
      expect(registry.selection(OptionalIntegration.gif).endpoint, isNull);
      expect(registry.isCurrent(old), isFalse);
      await registry.refresh(force: true);
      expect(transport.urls.length, 1);
    },
  );

  test(
    'GIF omission is absence while configured quarantine is unavailable',
    () async {
      transport.manifest = doc({...manifest(), 'capabilities': {}});
      final absent = await registry.resolve(OptionalIntegration.gif);
      expect(absent.gifAbsent, isTrue);
      expect(registry.gifIsAbsent, isTrue);
      expect(registry.isCurrent(absent), isTrue);
      for (final gif in [
        null,
        {'enabled': false},
        {'enabled': true, 'protocol': 'other'},
        {
          'enabled': true,
          'protocol': 'ig.gif.v1',
          'auth': 'none',
          'endpoint': 'https://untrusted.example.net/search',
        },
      ]) {
        transport.manifest = doc({
          ...manifest(),
          'capabilities': {'gif': gif},
        });
        await registry.refresh(force: true);
        expect(registry.selection(OptionalIntegration.gif).gifAbsent, isFalse);
        expect(registry.gifIsAbsent, isFalse);
      }
    },
  );

  test(
    'valid namespace omission differs from HTTP absence or malformed authority',
    () async {
      transport.authority = doc({
        'm.homeserver': {'base_url': 'https://matrix.example.net'},
      });
      expect(
        (await registry.resolve(OptionalIntegration.gif)).gifAbsent,
        isTrue,
      );
      transport.authority = OptionalMetadataResponse(
        OptionalMetadataStatus.absent,
        statusCode: 404,
      );
      await registry.refresh(force: true);
      expect(registry.gifIsAbsent, isFalse);
      transport.authority = doc({
        optionalServicesNamespace: {'version': 1},
      });
      await registry.refresh(force: true);
      expect(registry.gifIsAbsent, isFalse);
    },
  );

  test(
    'no-store omission only grants its returned operation, not cached absence',
    () async {
      transport.authority = doc({
        'm.homeserver': {'base_url': 'https://matrix.example.net'},
      }, cache: 'no-store');
      final selected = await registry.resolve(OptionalIntegration.gif);
      expect(selected.gifAbsent, isTrue);
      expect(registry.isCurrent(selected), isTrue);
      expect(registry.gifIsAbsent, isFalse);
      expect(registry.selection(OptionalIntegration.gif).gifAbsent, isFalse);
      await registry.resolve(OptionalIntegration.gif);
      expect(transport.urls.length, 2);
    },
  );

  test(
    'explicit Homeserver revokes held inherited-default absence selection',
    () async {
      transport.authority = doc({
        'm.homeserver': {'base_url': 'https://matrix.example.net'},
      });
      final inherited = await registry.resolve(OptionalIntegration.gif);
      expect(inherited.gifAbsent, isTrue);
      expect(registry.isCurrent(inherited), isTrue);
      await registry.save(
        OptionalIntegration.gif,
        const AccountIntegrationChoice.homeserver(),
      );
      expect(registry.isCurrent(inherited), isFalse);
    },
  );

  test(
    'authenticated GIF requires matching issued proof before POST and expires with token',
    () async {
      transport.manifest = doc(openIdManifest());
      transport.configuration = doc(
        directConfiguration(ttl: 100),
        cache: 'private, no-store',
      );
      expect(
        await registry.resolveGifClientConfiguration(
          platform: 'windows',
          channel: 'debug',
          isAllowed: () => false,
        ),
        isNull,
      );
      expect(transport.openIdTokens, isEmpty);
      openIdProof = const GifOpenIdProof(
        'SYNTHETIC_PROOF',
        'remote.example',
        'Bearer',
        30,
      );
      expect(
        await registry.resolveGifClientConfiguration(
          platform: 'windows',
          channel: 'debug',
          isAllowed: () => true,
        ),
        isNull,
      );
      expect(transport.openIdTokens, isEmpty);
      openIdProof = const GifOpenIdProof(
        'SYNTHETIC_PROOF',
        'example.test',
        'Bearer',
        30,
      );
      final value = await registry.resolveGifClientConfiguration(
        platform: 'windows',
        channel: 'debug',
        isAllowed: () => true,
      );
      expect(value, isNotNull);
      expect(transport.openIdTokens, ['SYNTHETIC_PROOF']);
      expect(transport.configUrls.single.path, '/ig/v1/gif-client/openid');
      expect(registry.isCurrentGifConfiguration(value!), isTrue);
      now = const Duration(seconds: 31);
      expect(registry.isCurrentGifConfiguration(value), isFalse);
    },
  );

  test(
    'authenticated GIF proof rejection and session revocation send no POST',
    () async {
      transport.manifest = doc(openIdManifest());
      transport.configuration = doc(
        directConfiguration(),
        cache: 'private, no-store',
      );
      for (final proof in [
        const GifOpenIdProof(
          'SYNTHETIC_PROOF',
          'example.test',
          'not-Bearer',
          30,
        ),
        const GifOpenIdProof('SYNTHETIC_PROOF', 'example.test', 'Bearer', 0),
      ]) {
        openIdProof = proof;
        expect(
          await registry.resolveGifClientConfiguration(
            platform: 'windows',
            channel: 'debug',
            isAllowed: () => true,
          ),
          isNull,
        );
      }
      expect(transport.openIdTokens, isEmpty);
      openIdProof = const GifOpenIdProof(
        'SYNTHETIC_PROOF',
        'example.test',
        'Bearer',
        30,
      );
      session.revoke();
      expect(
        await registry.resolveGifClientConfiguration(
          platform: 'windows',
          channel: 'debug',
          isAllowed: () => true,
        ),
        isNull,
      );
      expect(transport.openIdTokens, isEmpty);
    },
  );
  test(
    'direct config target bounded transport, cache, leases and TTL are account bound',
    () async {
      transport.manifest = doc(directManifest());
      transport.configuration = doc(directConfiguration(ttl: 1));
      final first = await registry.resolveGifClientConfiguration(
        platform: 'windows',
        channel: 'debug',
        isAllowed: () => true,
      );
      expect(first, isNotNull);
      expect(registry.isCurrentGifConfiguration(first!), isTrue);
      expect(transport.configLimits, [8192]);
      expect(transport.configJsonRequired, [true]);
      final second = await registry.resolveGifClientConfiguration(
        platform: 'windows',
        channel: 'debug',
        isAllowed: () => true,
      );
      expect(identical(first, second), isFalse);
      expect(transport.configUrls.length, 1);
      expect(registry.isCurrentGifConfiguration(first), isTrue);
      now = const Duration(seconds: 2);
      expect(registry.isCurrentGifConfiguration(first), isFalse);
      transport.configuration = doc(
        directConfiguration(key: 'SYNTHETIC_ROTATED_KEY', ttl: 1),
      );
      final third = await registry.resolveGifClientConfiguration(
        platform: 'windows',
        channel: 'debug',
        isAllowed: () => true,
      );
      expect(third!.credential, 'SYNTHETIC_ROTATED_KEY');
      expect(transport.configUrls.length, 2);
      expect(registry.isCurrentGifConfiguration(first), isFalse);
      session.revoke();
      expect(registry.isCurrentGifConfiguration(third), isFalse);
    },
  );

  test(
    'direct config does no work before consent or for Off/typed custom',
    () async {
      expect(
        await registry.resolveGifClientConfiguration(
          platform: 'windows',
          channel: 'debug',
          isAllowed: () => false,
        ),
        isNull,
      );
      expect(transport.urls, isEmpty);
      await registry.save(
        OptionalIntegration.gif,
        const AccountIntegrationChoice.gifCustom(),
      );
      expect(
        await registry.resolveGifClientConfiguration(
          platform: 'windows',
          channel: 'debug',
          isAllowed: () => true,
        ),
        isNull,
      );
      expect(transport.configUrls, isEmpty);
      await registry.save(
        OptionalIntegration.gif,
        const AccountIntegrationChoice.off(),
      );
      expect(
        await registry.resolveGifClientConfiguration(
          platform: 'windows',
          channel: 'debug',
          isAllowed: () => true,
        ),
        isNull,
      );
      expect(transport.configUrls, isEmpty);
    },
  );

  test(
    'held direct config response cannot publish after consent loss or choice change',
    () async {
      transport.manifest = doc(directManifest());
      transport.configuration = doc(directConfiguration());
      var allowed = true;
      transport.configHeld = Completer<void>();
      final pending = registry.resolveGifClientConfiguration(
        platform: 'windows',
        channel: 'debug',
        isAllowed: () => allowed,
      );
      await Future<void>.delayed(Duration.zero);
      expect(transport.configUrls.length, 1);
      allowed = false;
      transport.configHeld!.complete();
      expect(await pending, isNull);
      transport.configHeld = Completer<void>();
      allowed = true;
      final next = registry.resolveGifClientConfiguration(
        platform: 'windows',
        channel: 'debug',
        isAllowed: () => allowed,
      );
      await Future<void>.delayed(Duration.zero);
      await registry.save(
        OptionalIntegration.gif,
        const AccountIntegrationChoice.off(),
      );
      transport.configHeld!.complete();
      expect(await next, isNull);
    },
  );

  test(
    'direct no-store configuration never becomes a reusable provider cache',
    () async {
      transport.manifest = doc(directManifest());
      transport.configuration = doc(directConfiguration(), cache: 'no-store');
      final first = await registry.resolveGifClientConfiguration(
        platform: 'windows',
        channel: 'debug',
        isAllowed: () => true,
      );
      expect(registry.isCurrentGifConfiguration(first!), isTrue);
      final second = await registry.resolveGifClientConfiguration(
        platform: 'windows',
        channel: 'debug',
        isAllowed: () => true,
      );
      expect(second, isNotNull);
      expect(transport.configUrls.length, 2);
      expect(registry.isCurrentGifConfiguration(first), isFalse);
    },
  );

  test(
    'direct config failure never falls back after404/410 refresh omission',
    () async {
      for (final status in [404, 410]) {
        await registry.save(
          OptionalIntegration.gif,
          const AccountIntegrationChoice.homeserver(),
        );
        transport.manifest = doc(directManifest());
        await registry.refresh(force: true);
        transport.configuration = OptionalMetadataResponse(
          OptionalMetadataStatus.absent,
          statusCode: status,
        );
        // The response callback simulates an operator removing the advertised
        // capability before the bounded automatic refresh sees its manifest.
        transport.afterConfiguration = () {
          transport.manifest = doc({...manifest(), 'capabilities': {}});
        };
        expect(
          await registry.resolveGifClientConfiguration(
            platform: 'windows',
            channel: 'debug',
            isAllowed: () => true,
          ),
          isNull,
        );
        await Future<void>.delayed(Duration.zero);
        expect(registry.gifIsAbsent, isFalse);
        expect(registry.selection(OptionalIntegration.gif).gifAbsent, isFalse);
        now += const Duration(seconds: 31);
      }
    },
  );

  test(
    'direct configuration cannot borrow mismatched server, target or shorter discovery lease',
    () async {
      transport.manifest = doc(directManifest());
      transport.configuration = doc({
        ...directConfiguration(),
        'server_name': 'example.test:8448',
      });
      expect(
        await registry.resolveGifClientConfiguration(
          platform: 'windows',
          channel: 'debug',
          isAllowed: () => true,
        ),
        isNull,
      );
      transport.configuration = doc(directConfiguration());
      expect(
        await registry.resolveGifClientConfiguration(
          platform: 'android',
          channel: 'debug',
          isAllowed: () => true,
        ),
        isNull,
      );
      transport.authority = doc(authority(), cache: 'max-age=1');
      await registry.refresh(force: true);
      final selected = await registry.resolveGifClientConfiguration(
        platform: 'windows',
        channel: 'debug',
        isAllowed: () => true,
      );
      expect(selected, isNotNull);
      now = const Duration(seconds: 2);
      expect(registry.isCurrentGifConfiguration(selected!), isFalse);
    },
  );

  test(
    'direct configuration retains full server port while metadata uses HTTPS443',
    () async {
      registry.dispose();
      session.revoke();
      session = OptionalServiceRuntime.instance.attach(
        'port-registry',
        Object(),
        accountIdentity: 'matrix:@a:example.test:8448',
      );
      registry = HomeserverServiceRegistry(
        matrixUserId: '@a:example.test:8448',
        session: session,
        settings: settings,
        transport: transport,
        clock: () => now,
      );
      transport.authority = doc(authority(server: 'example.test:8448'));
      transport.manifest = doc({
        ...directManifest(),
        'server_name': 'example.test:8448',
      });
      transport.configuration = doc({
        ...directConfiguration(),
        'server_name': 'example.test:8448',
      });
      final config = await registry.resolveGifClientConfiguration(
        platform: 'windows',
        channel: 'debug',
        isAllowed: () => true,
      );
      expect(config!.serverName, 'example.test:8448');
      expect(transport.urls.single.origin, 'https://example.test');
      expect(transport.manifestUrls.single.origin, 'https://example.test');
    },
  );

  test(
    'direct configuration refuses conflicting freshness instead of retaining longer cache',
    () async {
      transport.manifest = doc(directManifest());
      for (final cache in [
        'max-age=1, max-age=300',
        'max-age=-1',
        'max-age=not-an-age',
      ]) {
        transport.configuration = doc(directConfiguration(), cache: cache);
        expect(
          await registry.resolveGifClientConfiguration(
            platform: 'windows',
            channel: 'debug',
            isAllowed: () => true,
          ),
          isNull,
        );
      }
      for (final status in [204, 304]) {
        transport.configuration = OptionalMetadataResponse(
          OptionalMetadataStatus.valid,
          body: directConfiguration(),
          statusCode: status,
          receivedAt: now,
        );
        expect(
          await registry.resolveGifClientConfiguration(
            platform: 'windows',
            channel: 'debug',
            isAllowed: () => true,
          ),
          isNull,
        );
      }
    },
  );
  test(
    'discovered relay exposes immutable pre-query profile only under verified origin',
    () async {
      transport.manifest = doc(relayManifest());
      final selected = await registry.resolve(OptionalIntegration.gif);
      expect(selected.gifRelayPolicy, isA<OptionalGifV2Policy>());
      expect(
        selected.gifRelayPolicy!.endpoint.toString(),
        'https://services.example.test/search',
      );
      expect(
        selected.gifRelayPolicy!.reportEndpoint.toString(),
        'https://services.example.test/report',
      );
      expect(
        selected.gifRelayPolicy!.attribution.revision,
        'klipy.relay-link.v1',
      );
      expect(selected.gifAbsent, isFalse);
      expect(
        registry.selection(OptionalIntegration.urlPreview).protocol,
        'ig.url-preview.v1',
      );
    },
  );

  test(
    'invalid relay profile quarantines GIF without erasing preview or declaring absence',
    () async {
      for (final change in <Map<String, dynamic>>[
        {'reporting': null},
        {
          'reporting': {
            'protocol': 'ig.gif.share.v1',
            'endpoint': 'https://other.example.test/report',
          },
        },
        {
          'reporting': {
            'protocol': 'unknown',
            'endpoint': 'https://services.example.test/report',
          },
        },
        {'media_delivery': 'unknown'},
        {
          'attribution': {
            'provider_id': 'klipy',
            'policy_revision': 'klipy.direct.v1',
            'search_label': 'Search KLIPY',
            'provider_label': 'KLIPY',
          },
        },
      ]) {
        final value = relayManifest();
        (value['capabilities'] as Map)['gif'] = {
          ...((value['capabilities'] as Map)['gif'] as Map<String, dynamic>),
          ...change,
        };
        transport.manifest = doc(value);
        await registry.refresh(force: true);
        final selected = registry.selection(OptionalIntegration.gif);
        expect(selected.endpoint, isNull);
        expect(selected.gifRelayPolicy, isNull);
        expect(selected.gifAbsent, isFalse);
        expect(registry.gifIsAbsent, isFalse);
        expect(
          registry.selection(OptionalIntegration.urlPreview).protocol,
          'ig.url-preview.v1',
        );
      }
    },
  );

  test(
    'relay report or media policy renewal revokes old selections without endpoint change',
    () async {
      transport.manifest = doc(relayManifest());
      var selected = await registry.resolve(OptionalIntegration.gif);
      for (final change in [
        {
          'reporting': {
            'protocol': 'ig.gif.share.v1',
            'endpoint': 'https://services.example.test/new-report',
          },
        },
        {'media_delivery': 'same-origin-relay'},
      ]) {
        final value = relayManifest();
        (value['capabilities'] as Map)['gif'] = {
          ...((value['capabilities'] as Map)['gif'] as Map<String, dynamic>),
          ...change,
        };
        transport.manifest = doc(value);
        await registry.refresh(force: true);
        expect(registry.isCurrent(selected), isFalse);
        selected = registry.selection(OptionalIntegration.gif);
        expect(selected.gifRelayPolicy, isNotNull);
      }
    },
  );
}

class _Transport implements OptionalServiceTransport {
  OptionalMetadataResponse? configuration;
  Completer<void>? configHeld;
  void Function()? afterConfiguration;
  final configUrls = <Uri>[];
  final openIdTokens = <String>[];
  final configLimits = <int>[];
  final configJsonRequired = <bool>[];
  @override
  Future<OptionalMetadataResponse?> inspectMetadata(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    int bodyLimit = 65536,
    bool requireJsonContentType = false,
  }) async {
    if (!isCurrent()) return null;
    configUrls.add(uri);
    configLimits.add(bodyLimit);
    configJsonRequired.add(requireJsonContentType);
    if (configHeld != null) await configHeld!.future;
    final response = configuration;
    afterConfiguration?.call();
    return isCurrent() ? response : null;
  }

  @override
  Future<OptionalMetadataResponse?> inspectAuthenticatedGif(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required String openIdToken,
  }) async {
    if (!isCurrent()) return null;
    configUrls.add(uri);
    openIdTokens.add(openIdToken);
    if (configHeld != null) await configHeld!.future;
    final response = configuration;
    afterConfiguration?.call();
    return isCurrent() ? response : null;
  }

  Completer<Map<String, Object?>?>? previewHeld;
  final previewTargets = <Uri>[];
  final previewEndpoints = <Uri>[];
  final previewAccounts = <String>[];
  @override
  Future<Map<String, Object?>?> preview(
    Uri endpoint,
    Uri target, {
    required String account,
    required bool Function() isCurrent,
    void Function(int status)? onStatus,
  }) async {
    if (!isCurrent()) return null;
    previewEndpoints.add(endpoint);
    previewAccounts.add(account);
    previewTargets.add(target);
    return previewHeld?.future ?? Future.value({'og:title': 'Example'});
  }

  late OptionalMetadataResponse authority;
  late OptionalMetadataResponse manifest;
  Completer<void>? held;
  bool cancelAfterAuthority = false;
  bool cancelBeforeAuthority = false;
  final urls = <Uri>[];
  final manifestUrls = <Uri>[];
  @override
  Future<OptionalDiscoveryResponse?> inspectDiscovery(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required Uri? Function(Map<String, dynamic>) manifestUriFor,
  }) async {
    urls.add(uri);
    if (held != null) await held!.future;
    if (!isCurrent()) return null;
    if (cancelBeforeAuthority) return null;
    if (authority.status != OptionalMetadataStatus.valid)
      return (authority: authority, manifest: null);
    try {
      final selected = manifestUriFor(authority.body!);
      if (cancelAfterAuthority) return null;
      if (selected == null) return (authority: authority, manifest: null);
      manifestUrls.add(selected);
      return (authority: authority, manifest: manifest);
    } catch (_) {
      return (
        authority: OptionalMetadataResponse(OptionalMetadataStatus.invalid),
        manifest: null,
      );
    }
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}
