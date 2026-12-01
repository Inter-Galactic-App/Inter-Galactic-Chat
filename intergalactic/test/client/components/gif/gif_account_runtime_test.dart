import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/gif_account_runtime.dart';
import 'package:intergalactic/client/components/gif/giphy_message.dart';
import 'package:intergalactic/client/components/gif/klipy_v2_client.dart';
import 'package:intergalactic/client/matrix/components/gif/matrix_gif_component.dart';
import 'package:intergalactic/client/matrix/matrix_client.dart';
import 'package:intergalactic/client/matrix/matrix_room.dart';
import 'package:intergalactic/client/optional_services/optional_service_runtime.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport.dart';
import 'package:intergalactic/config/account_gif_configuration.dart';
import 'package:intergalactic/config/account_integration_settings.dart';
import 'package:intergalactic/config/gif_client_configuration.dart';
import 'package:intergalactic/config/homeserver_service_registry.dart';
import 'package:intergalactic/debug/log.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'giphy_v1_client_test.dart' as giphyFixture;
import 'klipy_v2_client_test.dart' as klipyFixture;

void main() {
  const account = '@alice:example.test';
  late AccountIntegrationSettings settings;
  late AccountGifConfiguration configuration;
  late HomeserverServiceRegistry registry;
  late OptionalServiceSession session;
  late GifAccountRuntime runtime;
  late _Transport transport;
  late _Credentials credentials;
  GifOpenIdProof? openIdProof;
  var proofCalls = 0;
  late KlipyV2Client bundled;
  late SharedPreferencesStorePlatform storagePlatform;
  var enabled = true, active = true, autoplay = false;
  var klipyAutoplay = false;
  var external = 0, originalBundleCalls = 0, serial = 0;
  var now = Duration.zero;

  Map<String, dynamic> directDocument(
    String provider, {
    String key = 'SYNTHETIC_DISCOVERY_KEY',
  }) => {
    'schema': GifClientConfiguration.schema,
    'version': 1,
    'server_name': 'example.test',
    'revision': 'fixture-1',
    'provider': provider,
    'api_family': provider == 'klipy' ? 'klipy-compatible-v2' : 'giphy-v1',
    'policy_revision': '$provider.direct.v1',
    'credential_class': 'public-client',
    'client_key': key,
    'platforms': ['windows'],
    'channels': ['debug'],
    'cache_ttl_seconds': 100,
  };
  Map<String, dynamic> authority() => {
    'm.homeserver': {'base_url': 'https://matrix.example.test'},
    optionalServicesNamespace: {
      'version': 1,
      'server_name': 'example.test',
      'manifest_url': 'https://example.test/ig/v1/services',
      'allowed_origins': ['https://services.example.test'],
    },
  };
  Map<String, dynamic> manifest({
    String protocol = GifClientConfiguration.protocol,
    bool enabled = true,
  }) => {
    'schema': optionalServicesNamespace,
    'version': 1,
    'server_name': 'example.test',
    'revision': 'fixture-1',
    'cache_ttl_seconds': 100,
    'capabilities': {
      'gif': {
        'enabled': enabled,
        'protocol': protocol,
        'auth': 'none',
        'endpoint': 'https://services.example.test/ig/v1/gif-client',
      },
    },
  };
  OptionalMetadataResponse doc(Map<String, dynamic> body) =>
      OptionalMetadataResponse(
        OptionalMetadataStatus.valid,
        body: body,
        statusCode: 200,
        cacheControl: 'max-age=100',
        receivedAt: now,
      );
  Future<void> personal(String provider) async {
    await configuration.savePersonal(
      account,
      provider: provider,
      key: 'SYNTHETIC_PERSONAL_$provider',
      permissionConfirmed: true,
      platform: 'windows',
    );
    await settings.save(
      account,
      OptionalIntegration.gif,
      const AccountIntegrationChoice.gifCustom(),
    );
  }

  Future<void> personalRelay({String delivery = 'direct-provider'}) async {
    transport.relaySameOrigin = delivery == 'same-origin-relay';
    await configuration.saveRelay(
      account,
      provider: 'klipy',
      endpoint: 'https://relay.example.test/custom-search',
      protocol: 'ig.gif.v2',
      mediaDelivery: delivery,
      permissionConfirmed: true,
      profile: 'klipy.relay-link.v1',
      reportingEndpoint: 'https://relay.example.test/custom-share',
      reportingProtocol: 'ig.gif.share.v1',
    );
    await settings.save(
      account,
      OptionalIntegration.gif,
      const AccountIntegrationChoice.gifCustom(),
    );
  }

  Future<GifConsentProposal> consent() async {
    try {
      await runtime.search('hello');
    } on GifConsentRequired catch (error) {
      return error.proposal;
    }
    throw StateError('Expected source-specific consent');
  }

  Future<void> grant() async => runtime.grantSearchConsent(await consent());
  GiphyMessage message() => GiphyMessage.read({
    'version': 1,
    'provider': 'giphy',
    'gif_id': 'AbC123',
    'canonical_link': 'https://giphy.com/gifs/greeting-AbC123',
  });

  setUp(() async {
    Log.log.clear();
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    storagePlatform = SharedPreferencesStorePlatform.instance;
    enabled = active = true;
    autoplay = false;
    klipyAutoplay = false;
    external = originalBundleCalls = 0;
    now = Duration.zero;
    proofCalls = 0;
    openIdProof = const GifOpenIdProof(
      'SYNTHETIC_OPENID_PROOF',
      'example.test',
      'Bearer',
      60,
    );
    settings = AccountIntegrationSettings(store);
    await settings.migrateLegacy();
    credentials = _Credentials();
    configuration = AccountGifConfiguration(
      store,
      credentials: credentials,
      isCurrentStore: () => active,
    );
    session = OptionalServiceRuntime.instance.attach(
      'runtime-${serial++}',
      Object(),
      accountIdentity: 'matrix:$account',
    );
    transport = _Transport()
      ..authority = doc(authority())
      ..manifest = doc(manifest())
      ..configuration = doc(directDocument('klipy'));
    registry = HomeserverServiceRegistry(
      matrixUserId: account,
      session: session,
      settings: settings,
      transport: transport,
      gifOpenIdProof: () async {
        proofCalls++;
        return openIdProof;
      },
      clock: () => now,
      isCurrentStore: () => active,
    );
    bundled = KlipyV2Client(
      credential: 'SYNTHETIC_BUNDLED_KEY',
      request: (uri) async {
        originalBundleCalls++;
        throw StateError('The unbound fixture transport must not run');
      },
    );
    runtime = GifAccountRuntime(
      account: account,
      registry: registry,
      configuration: configuration,
      session: session,
      transport: transport,
      isCurrent: () => active,
      isSearchEnabled: () => enabled,
      isAutoplayEnabled: () => autoplay,
      externalGeneration: () => external,
      isKlipyAutoplayEnabled: () => klipyAutoplay,
      bundledClient: () => bundled,
    );
  });
  tearDown(() {
    Log.log.clear();
    SharedPreferencesStorePlatform.instance = storagePlatform;
    runtime.dispose();
    registry.dispose();
    session.revoke();
  });

  test(
    'unchanged discovery refresh preserves an in-flight GIF search',
    () async {
      await registry.refresh(force: true);
      await personal('klipy');
      await grant();
      var changes = 0;
      void changed() => changes++;
      runtime.listenable.addListener(changed);
      final generation = runtime.generation;
      transport.held = Completer<void>();
      final pending = runtime.search('hello');
      await transport.started.future;
      await registry.refresh(force: true);
      transport.held!.complete();
      expect(runtime.generation, generation);
      expect(changes, 0);
      expect(await pending, hasLength(1));
      runtime.listenable.removeListener(changed);
    },
  );

  test('rejected GIF capability still invalidates runtime listeners', () async {
    final selected = await registry.resolve(OptionalIntegration.gif);
    expect(selected.endpoint, isNotNull);
    final generation = runtime.generation;
    var changes = 0;
    void changed() => changes++;
    runtime.listenable.addListener(changed);
    registry.invalidateGifCapability(selected);
    expect(runtime.generation, greaterThan(generation));
    expect(changes, greaterThan(0));
    expect(registry.isCurrent(selected), isFalse);
    runtime.listenable.removeListener(changed);
  });

  test(
    'construction and personal save do not contact provider; exact consent precedes trending',
    () async {
      expect(transport.providerCalls, isEmpty);
      await personal('klipy');
      expect(transport.providerCalls, isEmpty);
      final proposal = await consent();
      expect(proposal.provider, 'klipy');
      expect(proposal.source, 'personal');
      expect(proposal.signature, isNot(contains('SYNTHETIC_PERSONAL')));
      expect(transport.providerCalls, isEmpty);
      await runtime.grantSearchConsent(proposal);
      final items = await runtime.search('');
      expect(items, hasLength(1));
      expect(transport.providerCalls.single.path, '/v2/featured');
      expect(
        transport.providerCalls.single.queryParameters['key'],
        'SYNTHETIC_PERSONAL_klipy',
      );
      expect(runtime.canSend(items.single), isTrue);
      expect(
        items.single.providerMessage!.toContent().toString(),
        isNot(contains('SYNTHETIC_')),
      );
    },
  );

  test(
    'Klipy public playback consent needs no key, configuration or provider contact',
    () async {
      klipyAutoplay = autoplay = true;
      expect(runtime.canAutoplayKlipy, isFalse);
      expect(runtime.canAutoplayGiphy, isFalse);
      await runtime.grantKlipyPlaybackConsent(enabled: true);
      expect(runtime.canAutoplayKlipy, isTrue);
      expect(runtime.canAutoplayGiphy, isFalse);
      expect(configuration.read(account), isNull);
      expect(credentials.values, isEmpty);
      expect(credentials.reads, 0);
      expect(transport.discoveryCalls, 0);
      expect(transport.metadataCalls, isEmpty);
      expect(transport.providerCalls, isEmpty);
      klipyAutoplay = false;
      expect(runtime.canAutoplayKlipy, isFalse);
      klipyAutoplay = true;
      await runtime.grantKlipyPlaybackConsent(enabled: false);
      expect(runtime.canAutoplayKlipy, isFalse);
      expect(transport.providerCalls, isEmpty);
    },
  );

  test(
    'Klipy recipient consent remains isolated between accounts with the same global master',
    () async {
      const bob = '@bob:example.test';
      klipyAutoplay = true;
      final otherSession = OptionalServiceRuntime.instance.attach(
        'bob-runtime',
        Object(),
        accountIdentity: 'matrix:$bob',
      );
      final otherRegistry = HomeserverServiceRegistry(
        matrixUserId: bob,
        session: otherSession,
        settings: settings,
        transport: transport,
        clock: () => now,
        isCurrentStore: () => active,
      );
      final other = GifAccountRuntime(
        account: bob,
        registry: otherRegistry,
        configuration: configuration,
        session: otherSession,
        transport: transport,
        isCurrent: () => active,
        isSearchEnabled: () => enabled,
        bundledClient: () => bundled,
        isKlipyAutoplayEnabled: () => klipyAutoplay,
      );
      try {
        await runtime.grantKlipyPlaybackConsent(enabled: true);
        expect(runtime.canAutoplayKlipy, isTrue);
        expect(other.canAutoplayKlipy, isFalse);
        await other.grantKlipyPlaybackConsent(enabled: true);
        await configuration.revoke(account);
        expect(runtime.canAutoplayKlipy, isFalse);
        expect(other.canAutoplayKlipy, isTrue);
        expect(transport.discoveryCalls, 0);
        expect(transport.providerCalls, isEmpty);
        expect(credentials.reads, 0);
      } finally {
        other.dispose();
        otherRegistry.dispose();
        otherSession.revoke();
      }
    },
  );

  test(
    'search and playback grants accept their own admission notification',
    () async {
      await personal('giphy');
      final proposal = await consent();
      final before = runtime.generation;
      await runtime.grantSearchConsent(proposal);
      expect(runtime.generation, greaterThan(before));
      expect(runtime.hasSearchConsent(proposal), isTrue);
      final playback = await runtime.playbackConsentProposal();
      autoplay = true;
      await runtime.grantPlaybackConsent(playback!);
      expect(runtime.canAutoplayGiphy, isTrue);
      expect(transport.providerCalls, isEmpty);
    },
  );

  test(
    'superseding revocation rejects a held app-source consent grant',
    () async {
      transport.authority = doc({
        'm.homeserver': {'base_url': 'https://matrix.example.test'},
      });
      final proposal = await consent();
      final controlled = _HeldStore(storagePlatform);
      SharedPreferencesStorePlatform.instance = controlled;
      final granting = runtime.grantSearchConsent(proposal);
      await controlled.started.future;
      final revocation = configuration.revoke(account);
      controlled.gate.complete();
      await expectLater(granting, throwsA(isA<GifUnavailable>()));
      await revocation;
      expect(runtime.hasSearchConsent(proposal), isFalse);
      expect(transport.providerCalls, isEmpty);
    },
  );

  test(
    'GIPHY playback disable is offline and preserves search and Klipy grant',
    () async {
      await personal('giphy');
      final search = await consent();
      await runtime.grantSearchConsent(search);
      final playback = await runtime.playbackConsentProposal();
      autoplay = klipyAutoplay = true;
      await runtime.grantPlaybackConsent(playback!);
      await runtime.grantKlipyPlaybackConsent(enabled: true);
      expect(runtime.canAutoplayGiphy, isTrue);
      expect(runtime.hasKlipyPlaybackConsent, isTrue);
      final reads = credentials.reads;
      final discovery = transport.discoveryCalls;
      final metadata = transport.metadataCalls.length;
      final calls = transport.providerCalls.length;
      await runtime.revokeGiphyPlaybackConsent();
      expect(runtime.canAutoplayGiphy, isFalse);
      expect(runtime.hasSearchConsent(search), isTrue);
      expect(runtime.hasKlipyPlaybackConsent, isTrue);
      expect(runtime.canAutoplayKlipy, isTrue);
      klipyAutoplay = false;
      expect(runtime.hasKlipyPlaybackConsent, isTrue);
      expect(runtime.canAutoplayKlipy, isFalse);
      expect(credentials.reads, reads);
      expect(transport.discoveryCalls, discovery);
      expect(transport.metadataCalls, hasLength(metadata));
      expect(transport.providerCalls, hasLength(calls));
    },
  );

  test(
    'disable without recipient setup does not resolve configuration or inspect key',
    () async {
      await runtime.revokeGiphyPlaybackConsent();
      expect(configuration.read(account), isNull);
      expect(credentials.reads, 0);
      expect(transport.discoveryCalls, 0);
      expect(transport.metadataCalls, isEmpty);
      expect(transport.providerCalls, isEmpty);
    },
  );

  test(
    'late component runtime binding never falls back to direct fixture client',
    () async {
      GifAccountRuntime? selected;
      final component = MatrixGifComponent(
        _Client(),
        _Room(),
        directClient: bundled,
        runtimeProvider: () => selected,
      );
      await expectLater(
        component.search('hello'),
        throwsA(isA<GifUnavailable>()),
      );
      expect(originalBundleCalls, 0);
      await personal('klipy');
      await grant();
      selected = runtime;
      expect(await component.search('hello'), hasLength(1));
      selected = null;
      await expectLater(
        component.search('hello'),
        throwsA(isA<GifUnavailable>()),
      );
      expect(originalBundleCalls, 0);
      expect(transport.providerCalls, hasLength(1));
    },
  );

  test(
    'inherited definitive absence offers bound app client with no original callback',
    () async {
      transport.authority = doc({
        'm.homeserver': {'base_url': 'https://matrix.example.test'},
      });
      final proposal = await consent();
      expect(proposal.source, 'app');
      expect(transport.providerCalls, isEmpty);
      await runtime.grantSearchConsent(proposal);
      await runtime.search('hello');
      expect(
        transport.providerCalls.single.queryParameters['key'],
        'SYNTHETIC_BUNDLED_KEY',
      );
      expect(originalBundleCalls, 0);
    },
  );

  test(
    'explicit Homeserver and disabled/malformed advertised GIF never select bundled fallback',
    () async {
      await settings.save(
        account,
        OptionalIntegration.gif,
        const AccountIntegrationChoice.homeserver(),
      );
      transport.authority = doc({
        'm.homeserver': {'base_url': 'https://matrix.example.test'},
      });
      await expectLater(
        runtime.search('hello'),
        throwsA(isA<GifUnavailable>()),
      );
      expect(transport.providerCalls, isEmpty);
      expect(originalBundleCalls, 0);
    },
  );

  test(
    'invalid advertised direct configuration remains unavailable without provider traffic',
    () async {
      transport.configuration = doc({'version': 1});
      await expectLater(
        runtime.search('hello'),
        throwsA(isA<GifUnavailable>()),
      );
      expect(transport.providerCalls, isEmpty);
      expect(originalBundleCalls, 0);
    },
  );

  test(
    'unsupported or disabled advertised entry is not discovery absence',
    () async {
      transport.manifest = doc(manifest(enabled: false));
      await expectLater(
        runtime.search('hello'),
        throwsA(isA<GifUnavailable>()),
      );
      expect(transport.providerCalls, isEmpty);
      expect(originalBundleCalls, 0);
    },
  );

  test(
    'missing personal credential and undeclared legacy relay cannot fall back',
    () async {
      await personal('klipy');
      credentials.values.clear();
      await expectLater(
        runtime.search('hello'),
        throwsA(isA<GifUnavailable>()),
      );
      await settings.save(
        account,
        OptionalIntegration.gif,
        AccountIntegrationChoice.custom('https://relay.example.test/gif'),
      );
      await expectLater(
        runtime.search('hello'),
        throwsA(isA<GifUnavailable>()),
      );
      expect(transport.providerCalls, isEmpty);
      expect(originalBundleCalls, 0);
    },
  );

  test(
    'permitted relay lacking reporting contract is recoverable upgrade-required',
    () async {
      await configuration.saveRelay(
        account,
        provider: 'klipy',
        endpoint: 'https://relay.example.test/gif',
        protocol: 'klipy-legacy.v1',
        mediaDelivery: 'same-origin-relay',
        permissionConfirmed: true,
      );
      await settings.save(
        account,
        OptionalIntegration.gif,
        const AccountIntegrationChoice.gifCustom(),
      );
      await expectLater(
        runtime.search('hello'),
        throwsA(
          isA<GifUnavailable>().having(
            (error) => error.reason,
            'reason',
            'relay-upgrade-required',
          ),
        ),
      );
      expect(configuration.read(account)!.source, GifAccountSource.relay);
      expect(transport.providerCalls, isEmpty);
    },
  );

  test(
    'blank compatible relay picker is offline and keeps consent for typed search',
    () async {
      await personalRelay();
      final proposal = await consent();
      await runtime.grantSearchConsent(proposal);
      expect(await runtime.search(''), isEmpty);
      expect(await runtime.search('   '), isEmpty);
      expect(runtime.hasSearchConsent(proposal), isTrue);
      expect(transport.providerCalls, isEmpty);
      expect(transport.postBodies, isEmpty);
      expect(transport.discoveryCalls, 0);
      final typed = await runtime.search('hello');
      expect(typed, hasLength(1));
      expect(runtime.hasSearchConsent(proposal), isTrue);
      expect(transport.postBodies, hasLength(1));
      expect(transport.postBodies.single['query'], 'hello');
    },
  );

  test(
    'personal relay uses explicit endpoints without discovery and reports confirmed sends once',
    () async {
      await personalRelay();
      final proposal = await consent();
      expect(proposal.source, 'relay');
      expect(proposal.delivery, 'direct-provider');
      expect(transport.providerCalls, isEmpty);
      await runtime.grantSearchConsent(proposal);
      const query = '  Hello, world!  ';
      final result = (await runtime.search(query)).single;
      expect(transport.discoveryCalls, 0);
      expect(transport.metadataCalls, isEmpty);
      expect(
        transport.providerCalls.single.toString(),
        'https://relay.example.test/custom-search',
      );
      expect(result.reportShare, isNull);
      expect(result.reportConfirmedShare, isNotNull);
      expect(transport.postBodies, hasLength(1));
      await expectLater(
        result.reportConfirmedShare!('not-an-event'),
        throwsA(isA<GifUnavailable>()),
      );
      expect(transport.postBodies, hasLength(1));
      await result.reportConfirmedShare!(r'$confirmed-one');
      await result.reportConfirmedShare!(r'$confirmed-one');
      expect(transport.postBodies, hasLength(2));
      final report = transport.postBodies.last;
      expect(report.keys.toSet(), {'version', 'report_id', 'id', 'query'});
      expect(report['id'], 'relay-one');
      expect(report['query'], query);
      expect(report['report_id'], matches(RegExp(r'^[A-Za-z0-9_-]{22}$')));
      expect(jsonEncode(report), isNot(contains(r'$confirmed-one')));
      expect(jsonEncode(report), isNot(contains(account)));
      expect(jsonEncode(report), isNot(contains('SYNTHETIC_')));
      expect(
        transport.providerCalls.last.toString(),
        'https://relay.example.test/custom-share',
      );
    },
  );

  test(
    'relay report failure never replays or substitutes direct provider credentials',
    () async {
      await personalRelay();
      await grant();
      final result = (await runtime.search('hello')).single;
      transport.failureStatus = 503;
      await expectLater(
        result.reportConfirmedShare!(r'$ambiguous-report'),
        throwsA(isA<GifUnavailable>()),
      );
      final attempted = transport.postBodies.length;
      await result.reportConfirmedShare!(r'$ambiguous-report');
      expect(transport.postBodies, hasLength(attempted));
      expect(
        transport.providerCalls.every(
          (uri) => uri.host == 'relay.example.test',
        ),
        isTrue,
      );
      await configuration.revoke(account);
      await expectLater(
        result.reportConfirmedShare!(r'$later-event'),
        throwsA(isA<GifUnavailable>()),
      );
      expect(transport.postBodies, hasLength(attempted));
    },
  );

  for (final route in ['klipy', 'giphy', 'relay']) {
    test('card media guard crosses runtime and transport for $route', () async {
      if (route == 'relay') {
        await personalRelay(delivery: 'same-origin-relay');
      } else {
        await personal(route);
      }
      await grant();
      final selected = (await runtime.search('hello')).single;
      final uri =
          selected.previewMessage?.mediaUrl ??
          selected.giphyResult!.preview.mediaUrl;
      var tileCurrent = false;
      Future<Object> fetch() => route == 'giphy'
          ? runtime.fetchGiphyMedia(uri, isCurrent: () => tileCurrent)
          : selected.scopedMediaFetch!(uri, () => tileCurrent);
      final before = transport.providerCalls.length;
      await expectLater(fetch(), throwsA(isA<GifUnavailable>()));
      expect(transport.providerCalls.length, before);
      tileCurrent = true;
      transport.held = Completer<void>();
      final pending = fetch();
      await transport.started.future;
      expect(transport.lastMediaCurrent!(), isTrue);
      tileCurrent = false;
      expect(transport.lastMediaCurrent!(), isFalse);
      final rejected = expectLater(pending, throwsA(isA<GifUnavailable>()));
      transport.held!.complete();
      await rejected;
      expect(transport.providerCalls.length, before + 1);
    });
  }

  test(
    'same-origin served media stays local while original provider descriptors enter Matrix',
    () async {
      await personalRelay(delivery: 'same-origin-relay');
      await grant();
      final result = (await runtime.search('hello')).single;
      expect(result.fullResUrl.host, 'relay.example.test');
      expect(
        result.providerMessage!.mediaUrl,
        'https://static.klipy.com/relay-one.gif',
      );
      expect(
        result.attributionLabel,
        'Source: KLIPY | Creator: Synthetic creator',
      );
      expect(result.providerMessage!.description, result.attributionLabel);
      expect(result.previewMessage!.description, result.attributionLabel);
      expect(result.providerMessage!.width, 200);
      expect(result.providerMessage!.height, 100);
      expect(result.providerMessage!.size, 128);
      expect(result.providerMessage!.format, 'gif');
      expect(
        jsonEncode(result.providerMessage!.toContent()),
        isNot(contains('relay.example.test')),
      );
      expect(
        jsonEncode(result.providerMessage!.toContent()),
        isNot(contains(account)),
      );
      expect(
        jsonEncode(result.providerMessage!.toContent()),
        isNot(contains('SYNTHETIC_')),
      );
      await result.mediaFetch!(result.providerMessage!.mediaUrl);
      expect(transport.providerCalls.last, result.fullResUrl);
      final count = transport.providerCalls.length;
      await expectLater(
        result.mediaFetch!('https://relay.example.test/unselected.gif'),
        throwsA(isA<GifUnavailable>()),
      );
      expect(transport.providerCalls, hasLength(count));
      expect(
        transport.postBodies,
        hasLength(1),
        reason: 'media display is not a confirmed share',
      );
    },
  );

  test(
    'delegated relay policy is frozen before query and report destination changes revoke old context',
    () async {
      final value = manifest(protocol: 'ig.gif.v2');
      final capability = (value['capabilities'] as Map)['gif'] as Map;
      capability['endpoint'] = 'https://services.example.test/custom-search';
      capability['attribution'] = {
        'provider_id': 'klipy',
        'policy_revision': 'klipy.relay-link.v1',
        'search_label': 'Search KLIPY',
        'provider_label': 'KLIPY',
      };
      capability['media_delivery'] = 'direct-provider';
      capability['reporting'] = {
        'protocol': 'ig.gif.share.v1',
        'endpoint': 'https://services.example.test/custom-share',
      };
      transport.manifest = doc(value);
      final proposal = await consent();
      expect(proposal.operator, startsWith('example.test|'));
      expect(transport.providerCalls, isEmpty);
      await runtime.grantSearchConsent(proposal);
      final prior = (await runtime.search('hello')).single;
      capability['reporting'] = {
        'protocol': 'ig.gif.share.v1',
        'endpoint': 'https://services.example.test/changed-share',
      };
      transport.manifest = doc(value);
      await registry.refresh(force: true);
      expect(runtime.canSend(prior), isFalse);
      final calls = transport.postBodies.length;
      await expectLater(
        prior.reportConfirmedShare!(r'$stale'),
        throwsA(isA<GifUnavailable>()),
      );
      expect(transport.postBodies, hasLength(calls));
      final replacement = await consent();
      expect(replacement.signature, isNot(proposal.signature));
      expect(transport.postBodies, hasLength(calls));
    },
  );

  test(
    'disabled search consent preparation makes no provider request',
    () async {
      enabled = false;
      final source = await runtime.prepare(forSearchConsent: true);
      final proposal = runtime.consentFor(source);
      expect(proposal.source, 'homeserver-direct');
      expect(runtime.hasSearchConsent(proposal), isFalse);
      expect(transport.providerCalls, isEmpty);
      expect(proofCalls, 0);
      expect(transport.authCalls, 0);
      await settings.save(
        account,
        OptionalIntegration.gif,
        const AccountIntegrationChoice.gifCustom(),
      );
      await expectLater(proposal.grant(), throwsA(isA<GifUnavailable>()));
      expect(transport.providerCalls, isEmpty);
    },
  );

  test(
    'disabled OpenID preparation requires consent and fences account changes',
    () async {
      final value = manifest(protocol: GifClientConfiguration.openIdProtocol);
      (value['capabilities'] as Map)['gif'] = {
        'enabled': true,
        'protocol': GifClientConfiguration.openIdProtocol,
        'auth': 'matrix-openid',
        'endpoint': 'https://services.example.test/ig/v1/gif-client/openid',
      };
      transport.manifest = doc(value);
      enabled = false;
      final source = await runtime.prepare(forSearchConsent: true);
      final proposal = runtime.consentFor(source);
      expect(proposal.source, 'homeserver-direct');
      expect(runtime.hasSearchConsent(proposal), isFalse);
      expect(proofCalls, 0);
      expect(transport.authCalls, 0);
      expect(transport.providerCalls, isEmpty);
      active = false;
      await expectLater(proposal.grant(), throwsA(isA<GifUnavailable>()));
      expect(proofCalls, 0);
      expect(transport.authCalls, 0);
      expect(transport.providerCalls, isEmpty);
    },
  );

  test(
    'authenticated GIF consent precedes OpenID proof and provider request',
    () async {
      final value = manifest(protocol: GifClientConfiguration.openIdProtocol);
      (value['capabilities'] as Map)['gif'] = {
        'enabled': true,
        'protocol': GifClientConfiguration.openIdProtocol,
        'auth': 'matrix-openid',
        'endpoint': 'https://services.example.test/ig/v1/gif-client/openid',
      };
      transport.manifest = doc(value);
      transport.configuration = OptionalMetadataResponse(
        OptionalMetadataStatus.valid,
        body: directDocument('klipy'),
        statusCode: 200,
        cacheControl: 'private, no-store',
        receivedAt: now,
      );
      final proposal = await consent();
      expect(proposal.source, 'homeserver-direct');
      expect(proofCalls, 0);
      expect(transport.authCalls, 0);
      expect(transport.providerCalls, isEmpty);
      await runtime.grantSearchConsent(proposal);
      final item = (await runtime.search('hello')).single;
      expect(proofCalls, 1);
      expect(transport.authCalls, 1);
      expect(transport.providerCalls, hasLength(1));
      expect(runtime.canSend(item), isTrue);
    },
  );
  test(
    'declining authenticated GIF consent makes no proof or provider request',
    () async {
      final value = manifest(protocol: GifClientConfiguration.openIdProtocol);
      (value['capabilities'] as Map)['gif'] = {
        'enabled': true,
        'protocol': GifClientConfiguration.openIdProtocol,
        'auth': 'matrix-openid',
        'endpoint': 'https://services.example.test/ig/v1/gif-client/openid',
      };
      transport.manifest = doc(value);
      transport.configuration = OptionalMetadataResponse(
        OptionalMetadataStatus.valid,
        body: directDocument('klipy'),
        statusCode: 200,
        cacheControl: 'private, no-store',
        receivedAt: now,
      );
      final proposal = await consent();
      expect(runtime.hasSearchConsent(proposal), isFalse);
      await expectLater(
        runtime.search('hello'),
        throwsA(isA<GifConsentRequired>()),
      );
      expect(proofCalls, 0);
      expect(transport.authCalls, 0);
      expect(transport.providerCalls, isEmpty);
    },
  );
  test(
    'search diagnostics report provider status without query or credentials',
    () async {
      await personal('klipy');
      await grant();
      Log.log.clear();
      transport.failureStatus = 429;
      await expectLater(
        runtime.search('SYNTHETIC_PRIVATE_QUERY'),
        throwsA(isA<GifUnavailable>()),
      );
      final logs = Log.log
          .where((entry) => entry.source == 'gif-account-runtime')
          .map((entry) => entry.content)
          .join('\n');
      expect(logs, contains('stage=provider_search_status http_status=429'));
      expect(logs, isNot(contains('SYNTHETIC_')));
      expect(logs, isNot(contains(account)));
      expect(logs, isNot(contains('https://')));
    },
  );
  test(
    'setup diagnostics identify redacted failure stage and HTTP status',
    () async {
      List<String> diagnostics() => Log.log
          .where((entry) => entry.source == 'gif-account-runtime')
          .map((entry) => entry.content)
          .toList();

      transport.configuration = OptionalMetadataResponse(
        OptionalMetadataStatus.transient,
        statusCode: 503,
        receivedAt: now,
      );
      await expectLater(runtime.prepare(), throwsA(isA<GifUnavailable>()));
      expect(
        diagnostics(),
        contains('gif_diagnostic stage=configuration_response http_status=503'),
      );
      expect(diagnostics().join(), isNot(contains('SYNTHETIC_')));

      Log.log.clear();
      final authenticated = manifest(
        protocol: GifClientConfiguration.openIdProtocol,
      );
      (authenticated['capabilities'] as Map)['gif'] = {
        'enabled': true,
        'protocol': GifClientConfiguration.openIdProtocol,
        'auth': 'matrix-openid',
        'endpoint': 'https://services.example.test/ig/v1/gif-client/openid',
      };
      transport.manifest = doc(authenticated);
      transport.configuration = doc(directDocument('klipy'));
      await registry.refresh(force: true);
      registry.invalidateGifConfiguration();
      final proposal = await consent();
      await runtime.grantSearchConsent(proposal);
      openIdProof = null;
      await expectLater(runtime.prepare(), throwsA(isA<GifUnavailable>()));
      expect(
        diagnostics(),
        contains('gif_diagnostic stage=openid_proof_creation http_status=none'),
      );
      expect(diagnostics().join(), isNot(contains('SYNTHETIC_')));

      Log.log.clear();
      openIdProof = const GifOpenIdProof(
        'SYNTHETIC_OPENID_PROOF',
        'example.test',
        'Bearer',
        60,
      );
      final incompatible = directDocument('klipy')..['platforms'] = ['android'];
      transport.manifest = doc(manifest());
      transport.configuration = doc(incompatible);
      await registry.refresh(force: true);
      registry.invalidateGifConfiguration();
      await expectLater(runtime.prepare(), throwsA(isA<GifUnavailable>()));
      expect(
        diagnostics(),
        contains(
          'gif_diagnostic stage=platform_channel_validation http_status=200',
        ),
      );
      expect(diagnostics().join(), isNot(contains('SYNTHETIC_')));

      Log.log.clear();
      enabled = false;
      await expectLater(runtime.prepare(), throwsA(isA<GifUnavailable>()));
      expect(
        diagnostics(),
        contains('gif_diagnostic stage=consent_account_state http_status=none'),
      );
      expect(diagnostics().join(), isNot(contains('SYNTHETIC_')));
    },
  );
  test(
    'discovered direct client uses declared provider only after source consent',
    () async {
      final proposal = await consent();
      expect(proposal.source, 'homeserver-direct');
      expect(proposal.operator, contains('example.test'));
      expect(transport.metadataCalls, hasLength(1));
      expect(transport.providerCalls, isEmpty);
      await runtime.grantSearchConsent(proposal);
      final item = (await runtime.search('hello')).single;
      expect(
        transport.providerCalls.single.queryParameters['key'],
        'SYNTHETIC_DISCOVERY_KEY',
      );
      now = const Duration(seconds: 101);
      expect(runtime.canSend(item), isFalse);
      await expectLater(
        item.mediaFetch!(item.previewUrl.toString()),
        throwsA(isA<GifUnavailable>()),
      );
      expect(transport.providerCalls, hasLength(1));
    },
  );

  test(
    'Off/on external admission revision rejects held provider completion without notification',
    () async {
      await personal('klipy');
      await grant();
      transport.held = Completer<void>();
      final pending = runtime.search('hello');
      await transport.started.future;
      enabled = false;
      external++;
      enabled = true;
      external++;
      transport.held!.complete();
      await expectLater(
        pending,
        throwsA(anyOf(isA<GifUnavailable>(), isA<Exception>())),
      );
      expect(transport.providerCalls, hasLength(1));
    },
  );

  test(
    'new query supersedes a held result and revocation stops report/media continuations',
    () async {
      await personal('klipy');
      await grant();
      final first = (await runtime.search('first')).single;
      final second = (await runtime.search('second')).single;
      expect(runtime.canSend(first), isFalse);
      expect(runtime.canSend(second), isTrue);
      final calls = transport.providerCalls.length;
      await expectLater(first.reportShare!(), throwsA(isA<GifUnavailable>()));
      await expectLater(
        first.mediaFetch!(first.previewUrl.toString()),
        throwsA(isA<GifUnavailable>()),
      );
      expect(transport.providerCalls, hasLength(calls));
      await configuration.revoke(account);
      expect(runtime.canSend(second), isFalse);
      await expectLater(second.reportShare!(), throwsA(isA<GifUnavailable>()));
    },
  );

  test(
    'account logout and key replacement revoke held result ownership',
    () async {
      await personal('klipy');
      await grant();
      final prior = (await runtime.search('hello')).single;
      await configuration.savePersonal(
        account,
        provider: 'klipy',
        key: 'SYNTHETIC_REPLACED_KEY',
        permissionConfirmed: true,
        platform: 'windows',
      );
      expect(runtime.canSend(prior), isFalse);
      session.revoke();
      expect(runtime.isCurrent, isFalse);
      await expectLater(
        runtime.search('hello'),
        throwsA(isA<GifUnavailable>()),
      );
    },
  );

  test(
    'GIPHY recipient uses own fresh key and transient media, never sender context',
    () async {
      await personal('giphy');
      enabled = false;
      final result = await runtime.resolveGiphy(message(), manualConsent: true);
      expect(result, isNotNull);
      expect(result!.allowSend, isFalse);
      expect(runtime.canSend(result), isFalse);
      expect(transport.providerCalls.single.path, '/v1/gifs/AbC123');
      expect(
        transport.providerCalls.single.queryParameters['api_key'],
        'SYNTHETIC_PERSONAL_giphy',
      );
      expect(
        result.giphyResult!.message.toContent().toString(),
        isNot(contains('?cid=')),
      );
      await result.mediaFetch!(result.previewUrl.toString());
      expect(
        transport.providerCalls.last.toString(),
        result.previewUrl.toString(),
      );
      expect(
        transport.providerCalls.last.queryParameters.containsKey('api_key'),
        isFalse,
      );
      final calls = transport.providerCalls.length;
      await expectLater(
        runtime.fetchGiphyMedia(
          'https://media1.giphy.com/media/unselected/giphy.gif',
        ),
        throwsA(isA<GifUnavailable>()),
      );
      expect(transport.providerCalls, hasLength(calls));
    },
  );

  test(
    'GIPHY missing recipient configuration is setup state with zero provider traffic',
    () async {
      transport.authority = doc({
        'm.homeserver': {'base_url': 'https://matrix.example.test'},
      });
      expect(
        await runtime.resolveGiphy(message(), manualConsent: true),
        isNull,
      );
      expect(transport.providerCalls, isEmpty);
    },
  );

  test(
    'search consent does not grant recipient autoplay, manual does not persist it',
    () async {
      await personal('giphy');
      await grant();
      autoplay = true;
      expect(runtime.canAutoplayGiphy, isFalse);
      await expectLater(
        runtime.resolveGiphy(message(), manualConsent: false),
        throwsA(isA<GifConsentRequired>()),
      );
      expect(transport.providerCalls, isEmpty);
      await runtime.resolveGiphy(message(), manualConsent: true);
      expect(runtime.canAutoplayGiphy, isFalse);
      final proposal = await runtime.playbackConsentProposal();
      await runtime.grantPlaybackConsent(proposal!);
      expect(runtime.canAutoplayGiphy, isTrue);
      await runtime.resolveGiphy(message(), manualConsent: false);
      expect(
        transport.providerCalls.where((uri) => uri.path == '/v1/gifs/AbC123'),
        hasLength(2),
      );
    },
  );

  test(
    'truthful 403/429 survive provider adapters and never retry or fall back',
    () async {
      for (final provider in ['klipy', 'giphy']) {
        await personal(provider);
        await grant();
        for (final status in [403, 429]) {
          transport.failureStatus = status;
          final before = transport.providerCalls.length;
          await expectLater(
            runtime.search('hello'),
            throwsA(
              isA<GifUnavailable>().having(
                (error) => error.statusCode,
                'status',
                status,
              ),
            ),
          );
          expect(transport.providerCalls, hasLength(before + 1));
        }
        transport.failureStatus = null;
      }
      expect(originalBundleCalls, 0);
    },
  );
}

class _Credentials implements GifCredentialStorage {
  final values = <String, String>{};
  int reads = 0;
  @override
  Future<String?> read(String reference) async {
    reads++;
    return values[reference];
  }

  @override
  Future<void> write(String reference, String value) async {
    values[reference] = value;
  }

  @override
  Future<void> delete(String reference) async {
    values.remove(reference);
  }
}

class _Client implements MatrixClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Room implements MatrixRoom {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Transport extends OptionalServiceTransport {
  late OptionalMetadataResponse authority, manifest, configuration;
  final providerCalls = <Uri>[], metadataCalls = <Uri>[];
  int authCalls = 0;
  final started = Completer<void>();
  Completer<void>? held;
  int? failureStatus;
  int discoveryCalls = 0;
  bool relaySameOrigin = false;
  bool Function()? lastMediaCurrent;
  final postBodies = <Map<String, dynamic>>[];
  @override
  Future<OptionalDiscoveryResponse?> inspectDiscovery(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required Uri? Function(Map<String, dynamic>) manifestUriFor,
  }) async {
    if (!isCurrent()) return null;
    discoveryCalls++;
    final selected = manifestUriFor(authority.body!);
    return (authority: authority, manifest: selected == null ? null : manifest);
  }

  @override
  Future<OptionalMetadataResponse?> inspectMetadata(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    int bodyLimit = 65536,
    bool requireJsonContentType = false,
  }) async {
    if (!isCurrent()) return null;
    metadataCalls.add(uri);
    return configuration;
  }

  @override
  Future<OptionalMetadataResponse?> inspectAuthenticatedGif(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required String openIdToken,
  }) async {
    if (!isCurrent()) return null;
    authCalls++;
    expect(uri.path, '/ig/v1/gif-client/openid');
    expect(openIdToken, 'SYNTHETIC_OPENID_PROOF');
    return configuration;
  }

  @override
  Future<GifHttpReply?> gifGet(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required GifHttpPolicy policy,
  }) async {
    if (!isCurrent()) return null;
    expect(policy.allows(uri), isTrue);
    providerCalls.add(uri);
    if (policy.isMedia) lastMediaCurrent = isCurrent;
    if (held != null) {
      if (!started.isCompleted) started.complete();
      await held!.future;
    }
    if (failureStatus case final status?) {
      return GifHttpReply(
        status,
        utf8.encode('not JSON'),
        retryAfter: const Duration(seconds: 3),
      );
    }
    if (policy.isMedia) return GifHttpReply(200, [71, 73, 70]);
    if (uri.host == 'giphy-analytics.giphy.com') return GifHttpReply(200, []);
    if (uri.host == 'api.giphy.com') {
      final data = giphyFixture.item('AbC123');
      return GifHttpReply(
        200,
        utf8.encode(
          jsonEncode({
            'data': uri.path == '/v1/gifs/AbC123' ? data : [data],
            'pagination': {'offset': 0, 'count': 1, 'total_count': 1},
            'meta': {'status': 200},
          }),
        ),
      );
    }
    return GifHttpReply(
      200,
      utf8.encode(
        jsonEncode(
          uri.path == '/v2/registershare'
              ? {'result': true, 'data': []}
              : {
                  'results': [klipyFixture.item('wave')],
                },
        ),
      ),
    );
  }

  @override
  Future<GifHttpReply?> gifPost(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required GifHttpPolicy policy,
    required List<int> body,
  }) async {
    if (!isCurrent()) return null;
    expect(policy.isPost, isTrue);
    expect(policy.allows(uri), isTrue);
    expect(policy.allowsPostBody(body), isTrue);
    final request = Map<String, dynamic>.from(
      jsonDecode(utf8.decode(body)) as Map,
    );
    providerCalls.add(uri);
    postBodies.add(request);
    if (failureStatus case final status?) return GifHttpReply(status, []);
    if (request['version'] == 1) {
      return GifHttpReply(
        200,
        utf8.encode(jsonEncode({'version': 1, 'accepted': true})),
      );
    }
    Map<String, Object> descriptor(String filename, {bool served = false}) => {
      'url': served
          ? '${uri.origin}/opaque/$filename.gif'
          : 'https://static.klipy.com/$filename.gif',
      'mime_type': 'image/gif',
      'width': 200,
      'height': 100,
      'size_bytes': 128,
    };
    return GifHttpReply(
      200,
      utf8.encode(
        jsonEncode({
          'version': 2,
          'attribution': {
            'provider_id': 'klipy',
            'policy_revision': 'klipy.relay-link.v1',
            'search_label': 'Search KLIPY',
            'provider_label': 'KLIPY',
          },
          'results': [
            {
              'id': 'relay-one',
              'title': 'Synthetic GIF',
              'preview': descriptor(
                'preview-relay-one',
                served: relaySameOrigin,
              ),
              'media': descriptor('relay-one', served: relaySameOrigin),
              if (relaySameOrigin)
                'source_preview': descriptor('preview-relay-one'),
              if (relaySameOrigin) 'source_media': descriptor('relay-one'),
              'attribution': {
                'provider_id': 'klipy',
                'source_label': 'KLIPY',
                'creator_label': 'Synthetic creator',
              },
            },
          ],
          'next_cursor': null,
        }),
      ),
    );
  }
}

class _HeldStore extends SharedPreferencesStorePlatform {
  _HeldStore(this.inner);
  final SharedPreferencesStorePlatform inner;
  final started = Completer<void>(), gate = Completer<void>();
  @override
  Future<Map<String, Object>> getAll() => inner.getAll();
  @override
  Future<bool> clear() => inner.clear();
  @override
  Future<bool> remove(String key) => inner.remove(key);
  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (!started.isCompleted) started.complete();
    await gate.future;
    return inner.setValue(type, key, value);
  }
}
