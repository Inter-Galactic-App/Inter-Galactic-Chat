import 'package:tiamat/tiamat.dart' as tiamat;
import 'package:intergalactic/ui/pages/settings/categories/app/activity_settings_page.dart';
import 'package:intergalactic/client/components/activity/sources/spotify/spotify_connection_service.dart';
import 'package:intergalactic/client/components/activity/sources/spotify/spotify_api_client.dart';
import 'package:intergalactic/client/components/activity/sources/spotify/spotify_token_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/client.dart';
import 'package:intergalactic/client/client_manager.dart';
import 'package:intergalactic/client/components/component.dart';
import 'package:intergalactic/client/components/profile/profile_component.dart';
import 'package:intergalactic/client/matrix/matrix_client.dart';
import 'package:intergalactic/client/optional_services/optional_service_runtime.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport.dart';
import 'package:intergalactic/config/account_integration_settings.dart';
import 'package:intergalactic/config/homeserver_service_registry.dart';
import 'package:intergalactic/config/preferences/preference.dart';
import 'package:intergalactic/main.dart' as app;
import 'package:intergalactic/ui/pages/settings/categories/account/optional_services/optional_services_settings_tab.dart';
import 'package:intergalactic/ui/pages/settings/categories/account/optional_services/optional_services_strings.dart';
import 'package:intergalactic/ui/pages/settings/settings_account_scope.dart';
import 'package:intergalactic/ui/pages/settings/categories/app/setting_row.dart';
import 'package:intergalactic/utils/stored_stream_controller.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:tiamat/config/style/theme_base.dart';
import 'package:tiamat/config/style/theme_dark_matter.dart';

void main() {
  late AccountIntegrationSettings settings;
  late SharedPreferences store;
  final registries = <HomeserverServiceRegistry>[];
  HomeserverServiceRegistry makeRegistry(
    String account, {
    _Metadata? transport,
    Duration Function()? clock,
  }) {
    final session = OptionalServiceRuntime.instance.attach(
      account,
      Object(),
      accountIdentity: 'matrix:$account',
    );
    final registry = HomeserverServiceRegistry(
      matrixUserId: account,
      session: session,
      settings: settings,
      transport: transport,
      clock: clock,
    );
    registries.add(registry);
    return registry;
  }

  Widget host(
    HomeserverServiceRegistry registry, {
    double scale = 1,
    ThemeData? theme,
  }) => MaterialApp(
    theme: theme ?? ThemeDarkMatter.theme,
    home: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(scale)),
      child: Scaffold(
        body: SingleChildScrollView(
          child: OptionalServicesAccountPanel(registry: registry),
        ),
      ),
    ),
  );
  Finder control(String key) => find.byKey(ValueKey(key));
  Future<void> tap(WidgetTester tester, String key) async {
    await tester.ensureVisible(control(key));
    await tester.tap(control(key));
    // AccountIntegrationSettings' serialized tail is initialized by Preferences
    // in setUp, outside the widget fake-async zone. Drain that real microtask
    // queue before asserting durable completion; pumping frames alone cannot.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  Future<void> editGif(WidgetTester tester, String url) async {
    await tap(tester, 'gif-custom');
    await tester.enterText(control('gif-url'), url);
    await tap(tester, 'gif-save');
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'gif_search.relay_base_url': 'https://retained.example.org/gif',
      'gif_search.klipy_api_key': 'never-display-this-key',
    });
    await app.preferences.init();
    await app.preferences.layoutOverride.set('desktop');
    store = Preference.preferences!;
    settings = AccountIntegrationSettings(store);
  });
  tearDown(() {
    for (final registry in registries) {
      registry.session.revoke();
      registry.dispose();
    }
    registries.clear();
  });

  OptionalDiscoveryResponse metadata({
    bool preview = true,
    bool omit = false,
    int ttl = 0,
    Duration at = Duration.zero,
    String cache = 'no-store',
  }) => (
    authority: OptionalMetadataResponse(
      OptionalMetadataStatus.valid,
      receivedAt: at,
      body: {
        optionalServicesNamespace: {
          'version': 1,
          'server_name': 'example.org',
          'manifest_url': 'https://example.org/ig/v1/services',
          'allowed_origins': ['https://services.example.org'],
        },
      },
    ),
    manifest: OptionalMetadataResponse(
      OptionalMetadataStatus.valid,
      cacheControl: cache,
      receivedAt: at,
      body: {
        'schema': optionalServicesNamespace,
        'version': 1,
        'server_name': 'example.org',
        'revision': 'observed-fixture',
        'cache_ttl_seconds': ttl,
        'capabilities': {
          if (!omit)
            'url_preview': {
              'enabled': preview,
              'protocol': 'ig.url-preview.v1',
              'auth': 'none',
              'endpoint': 'https://services.example.org/ig/v1/url-preview',
            },
        },
      },
    ),
  );
  Finder previewSection() => find.ancestor(
    of: control('urlPreview-homeserver'),
    matching: find.byType(SettingsSection),
  );
  Finder inPreview(String label) =>
      find.descendant(of: previewSection(), matching: find.text(label));

  for (final policy in ['TTL0', 'no-store', 'no-cache']) {
    testWidgets(
      '$policy settings shows observed advertised status without retaining destination',
      (tester) async {
        final transport = _Metadata()
          ..response = metadata(
            ttl: policy == 'TTL0' ? 0 : 100,
            cache: policy == 'TTL0' ? 'max-age=100' : policy,
          );
        final registry = makeRegistry(
          '@alice:example.org',
          transport: transport,
          clock: () => Duration.zero,
        );
        final before = {for (final key in store.getKeys()) key: store.get(key)};
        await tester.runAsync(() => registry.refresh());
        await tester.pumpWidget(host(registry));
        expect(
          inPreview(OptionalServicesStrings.optionalServicesRevalidated),
          findsNWidgets(2),
        );
        expect(
          inPreview(OptionalServicesStrings.optionalServicesMissingTitle),
          findsNothing,
        );
        expect(
          inPreview(OptionalServicesStrings.optionalServicesNone),
          findsOneWidget,
        );
        expect(
          registry.selection(OptionalIntegration.urlPreview).endpoint,
          isNull,
        );
        expect(
          find.text('https://services.example.org/ig/v1/url-preview'),
          findsNothing,
        );
        expect(
          transport.calls,
          1,
          reason: 'Showing status does not resolve or contact a provider',
        );
        expect({
          for (final key in store.getKeys()) key: store.get(key),
        }, before);
      },
    );
  }
  for (final omit in [false, true]) {
    testWidgets('disabled/omitted preview is not offered: omission=$omit', (
      tester,
    ) async {
      final transport = _Metadata()
        ..response = metadata(preview: false, omit: omit);
      final registry = makeRegistry(
        '@alice:example.org',
        transport: transport,
        clock: () => Duration.zero,
      );
      await tester.runAsync(() => registry.refresh());
      await tester.pumpWidget(host(registry));
      expect(
        inPreview(OptionalServicesStrings.optionalServicesNotOffered),
        findsOneWidget,
      );
      expect(
        inPreview(OptionalServicesStrings.optionalServicesMissingTitle),
        findsOneWidget,
      );
      expect(
        inPreview(OptionalServicesStrings.optionalServicesRevalidated),
        findsNothing,
      );
    });
  }
  testWidgets(
    'expired or failed observation is unavailable rather than absent',
    (tester) async {
      var elapsed = Duration.zero;
      final transport = _Metadata()
        ..response = metadata(cache: 'no-store, max-age=1');
      final registry = makeRegistry(
        '@alice:example.org',
        transport: transport,
        clock: () => elapsed,
      );
      await tester.runAsync(() => registry.refresh());
      await tester.pumpWidget(host(registry));
      elapsed = const Duration(seconds: 2);
      await tester.pumpWidget(host(registry, scale: 1.01));
      expect(
        inPreview(OptionalServicesStrings.optionalServicesUnavailable),
        findsOneWidget,
      );
      expect(
        inPreview(OptionalServicesStrings.optionalServicesRevalidated),
        findsNothing,
      );
      for (final status in [
        OptionalMetadataStatus.transient,
        OptionalMetadataStatus.invalid,
      ]) {
        transport.response = (
          authority: OptionalMetadataResponse(status),
          manifest: null,
        );
        await tester.runAsync(() => registry.refresh(force: true));
        await tester.pumpAndSettle();
        expect(
          inPreview(OptionalServicesStrings.optionalServicesUnavailable),
          findsOneWidget,
        );
        expect(
          inPreview(OptionalServicesStrings.optionalServicesMissingTitle),
          findsNothing,
        );
      }
    },
  );
  testWidgets(
    'late observed result stays with account A after panel selects B',
    (tester) async {
      final transport = _Metadata()
        ..response = metadata()
        ..gate = Completer<void>();
      final first = makeRegistry(
        '@alice:example.org',
        transport: transport,
        clock: () => Duration.zero,
      );
      final second = makeRegistry(
        '@bob:example.org',
        transport: _Metadata(),
        clock: () => Duration.zero,
      );
      await tester.pumpWidget(host(first));
      final pending = first.refresh();
      await tester.pumpWidget(host(second));
      transport.gate!.complete();
      await tester.runAsync(() => pending);
      await tester.pumpAndSettle();
      expect(find.text('@bob:example.org'), findsOneWidget);
      expect(
        inPreview(OptionalServicesStrings.optionalServicesRevalidated),
        findsNothing,
      );
      expect(
        second.observedStateFor(OptionalIntegration.urlPreview),
        ServiceDiscoveryState.unavailable,
      );
      first.session.revoke();
      expect(
        first.observedStateFor(OptionalIntegration.urlPreview),
        ServiceDiscoveryState.unavailable,
      );
      expect(second.selection(OptionalIntegration.urlPreview).endpoint, isNull);
      // Settle this widget-zone refresh timer before Flutter checks invariants.
      first.dispose();
      registries.remove(first);
    },
  );

  testWidgets(
    'defaults show account-specific Homeserver, current routing copy and no discovery on opening',
    (tester) async {
      final transport = _Metadata();
      final registry = makeRegistry('@alice:example.org', transport: transport);
      await tester.pumpWidget(host(registry));
      expect(
        tester.widget<ChoiceChip>(control('gif-homeserver')).selected,
        isTrue,
      );
      expect(
        tester.widget<ChoiceChip>(control('urlPreview-homeserver')).selected,
        isTrue,
      );
      expect(
        find.text(OptionalServicesStrings.optionalServicesNotActive),
        findsOneWidget,
      );
      expect(
        find.text(OptionalServicesStrings.optionalServicesNotActiveDetail),
        findsOneWidget,
      );
      expect(find.text(registry.matrixUserId), findsOneWidget);
      expect(transport.calls, 0);
    },
  );

  testWidgets(
    'Custom validates using the backend and persists without network or global preference changes',
    (tester) async {
      final transport = _Metadata();
      final registry = makeRegistry('@alice:example.org', transport: transport);
      final globalRelay = store.get('gif_search.relay_base_url');
      final globalKey = store.get('gif_search.klipy_api_key');
      await tester.pumpWidget(host(registry));
      for (final invalid in [
        'http://relay.example.org',
        'https://localhost/',
        'https://127.0.0.1/',
        'https://user:pass@relay.example.org',
        'https://relay.example.org/?key=secret',
        'https://relay.example.org/#fragment',
        'https://relay.example.org/a/../b',
        'https://relay.example.org/a%2fb',
      ]) {
        await editGif(tester, invalid);
        expect(
          find.text(OptionalServicesStrings.optionalServicesInvalidUrl),
          findsOneWidget,
          reason: invalid,
        );
        expect(
          settings.read(registry.matrixUserId, OptionalIntegration.gif).mode,
          IntegrationMode.homeserver,
        );
      }
      await editGif(tester, 'https://personal.example.org/gif');
      expect(
        find.text(OptionalServicesStrings.optionalServicesSaving),
        findsNothing,
        reason: 'the durable save must settle before reading the selection',
      );
      expect(
        settings
            .read(registry.matrixUserId, OptionalIntegration.gif)
            .endpoint
            .toString(),
        'https://personal.example.org/gif',
      );
      expect(
        find.text(OptionalServicesStrings.optionalServicesSaved),
        findsOneWidget,
      );
      expect(
        find.text(OptionalServicesStrings.optionalServicesInvalidUrl),
        findsNothing,
      );
      expect(transport.calls, 0);
      expect(store.get('gif_search.relay_base_url'), globalRelay);
      expect(store.get('gif_search.klipy_api_key'), globalKey);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(host(registry));
      expect(
        tester.widget<TextField>(control('gif-url')).controller!.text,
        'https://personal.example.org/gif',
      );
    },
  );

  testWidgets(
    'canonical custom URL reports Saved immediately without reopening',
    (tester) async {
      final registry = makeRegistry('@alice:example.org');
      await tester.pumpWidget(host(registry));
      await editGif(tester, 'https://RELAY.example.org/gif');
      expect(
        settings
            .read(registry.matrixUserId, OptionalIntegration.gif)
            .endpoint
            .toString(),
        'https://relay.example.org/gif',
      );
      expect(
        find.text(OptionalServicesStrings.optionalServicesSaved),
        findsOneWidget,
      );
      expect(
        tester.widget<TextField>(control('gif-url')).controller!.text,
        'https://relay.example.org/gif',
      );
    },
  );

  testWidgets(
    'optional preview Off changes only its account choice and keeps direct fallback available',
    (tester) async {
      final registry = makeRegistry('@alice:example.org');
      final before = {for (final key in store.getKeys()) key: store.get(key)};
      await tester.pumpWidget(host(registry));
      await tap(tester, 'urlPreview-off');
      expect(
        settings
            .read(registry.matrixUserId, OptionalIntegration.urlPreview)
            .mode,
        IntegrationMode.off,
      );
      expect(
        settings.read(registry.matrixUserId, OptionalIntegration.gif).mode,
        IntegrationMode.homeserver,
      );
      for (final entry in before.entries) {
        expect(store.get(entry.key), entry.value, reason: entry.key);
      }
      expect(
        find.text(OptionalServicesStrings.optionalServicesPrivacyDetail),
        findsOneWidget,
      );
      expect(
        find.text(OptionalServicesStrings.optionalServicesPrivacy),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'changing account clears custom drafts and preserves separate saved choices',
    (tester) async {
      final alice = makeRegistry('@alice:example.org');
      final bob = makeRegistry('@bob:matrix.org');
      await tester.runAsync(
        () => bob.save(
          OptionalIntegration.gif,
          const AccountIntegrationChoice.off(),
        ),
      );
      await tester.pumpWidget(host(alice));
      await editGif(tester, 'https://alice.example.org/gif');
      await tester.enterText(
        control('gif-url'),
        'https://unsaved.example.org/gif',
      );
      await tester.pumpWidget(host(bob));
      expect(find.text(bob.matrixUserId), findsOneWidget);
      expect(control('gif-url'), findsNothing);
      expect(tester.widget<ChoiceChip>(control('gif-off')).selected, isTrue);
      await tester.pumpWidget(host(alice));
      expect(
        tester.widget<TextField>(control('gif-url')).controller!.text,
        'https://alice.example.org/gif',
      );
      expect(
        settings.read(bob.matrixUserId, OptionalIntegration.gif).mode,
        IntegrationMode.off,
      );
    },
  );

  testWidgets(
    'failed persistence keeps prior committed selection and reports a retryable inline failure',
    (tester) async {
      final registry = makeRegistry('@alice:example.org');
      final controlled = _ControlledStore(
        SharedPreferencesStorePlatform.instance,
      )..fail = true;
      SharedPreferencesStorePlatform.instance = controlled;
      addTearDown(
        () => SharedPreferencesStorePlatform.instance = controlled.inner,
      );
      await tester.pumpWidget(host(registry));
      await editGif(tester, 'https://personal.example.org/gif');
      expect(
        find.text(OptionalServicesStrings.optionalServicesSaveFailed),
        findsOneWidget,
      );
      expect(
        settings.read(registry.matrixUserId, OptionalIntegration.gif).mode,
        IntegrationMode.homeserver,
      );
      expect(
        find.text(OptionalServicesStrings.optionalServicesSaved),
        findsNothing,
      );
      controlled.fail = false;
      await tap(tester, 'gif-save');
      expect(
        find.text(OptionalServicesStrings.optionalServicesSaveFailed),
        findsNothing,
      );
      expect(
        settings
            .read(registry.matrixUserId, OptionalIntegration.gif)
            .endpoint
            .toString(),
        'https://personal.example.org/gif',
      );
    },
  );

  testWidgets('pending save cannot publish into a replacement account panel', (
    tester,
  ) async {
    final alice = makeRegistry('@alice:example.org');
    final bob = makeRegistry('@bob:example.org');
    final controlled = _ControlledStore(SharedPreferencesStorePlatform.instance)
      ..gate = Completer<void>();
    SharedPreferencesStorePlatform.instance = controlled;
    addTearDown(
      () => SharedPreferencesStorePlatform.instance = controlled.inner,
    );
    await tester.pumpWidget(host(alice));
    await tap(tester, 'gif-custom');
    await tester.enterText(control('gif-url'), 'https://alice.example.org/gif');
    await tester.tap(control('gif-save'));
    await tester.pump();
    expect(
      find.text(OptionalServicesStrings.optionalServicesSaving),
      findsOneWidget,
    );
    await tester.pumpWidget(host(bob));
    controlled.gate!.complete();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(find.text(bob.matrixUserId), findsOneWidget);
    expect(control('gif-url'), findsNothing);
    expect(
      settings.read(bob.matrixUserId, OptionalIntegration.gif).mode,
      IntegrationMode.homeserver,
    );
    expect(
      settings
          .read(alice.matrixUserId, OptionalIntegration.gif)
          .endpoint
          .toString(),
      'https://alice.example.org/gif',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('late discovery does not overwrite Off saved while loading', (
    tester,
  ) async {
    final transport = _Metadata()..gate = Completer<void>();
    final registry = makeRegistry('@alice:example.org', transport: transport);
    final pending = registry.refresh();
    await tester.pumpWidget(host(registry));
    expect(
      find.text(OptionalServicesStrings.optionalServicesLoadingTitle),
      findsNWidgets(2),
    );
    await tap(tester, 'gif-off');
    transport.gate!.complete();
    await pending;
    await tester.pumpAndSettle();
    expect(
      settings.read(registry.matrixUserId, OptionalIntegration.gif).mode,
      IntegrationMode.off,
    );
    expect(tester.widget<ChoiceChip>(control('gif-off')).selected, isTrue);
    expect(transport.calls, 1);
    registry.dispose();
    registries.remove(registry);
    registry.session.revoke();
  });

  testWidgets(
    'unsupported discovery has no retry network action but Custom and Off remain usable',
    (tester) async {
      final registry = makeRegistry('@alice:matrix.org');
      await tester.pumpWidget(host(registry));
      expect(
        find.text(OptionalServicesStrings.optionalServicesInactiveDetail),
        findsNWidgets(2),
      );
      expect(
        find.widgetWithText(
          TextButton,
          OptionalServicesStrings.optionalServicesRetry,
        ),
        findsNothing,
      );
      await tap(tester, 'gif-off');
      expect(
        settings.read(registry.matrixUserId, OptionalIntegration.gif).mode,
        IntegrationMode.off,
      );
    },
  );

  testWidgets(
    'legacy review assigns only the visible account relay and never reveals or copies the key',
    (tester) async {
      final alice = makeRegistry('@alice:example.org');
      await tester.pumpWidget(host(alice));
      await tester.ensureVisible(
        find.widgetWithText(
          TextButton,
          OptionalServicesStrings.optionalServicesLegacyReview,
        ),
      );
      await tester.tap(
        find.widgetWithText(
          TextButton,
          OptionalServicesStrings.optionalServicesLegacyReview,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(OptionalServicesStrings.optionalServicesLegacyAccount),
        findsOneWidget,
      );
      expect(find.text('never-display-this-key'), findsNothing);
      expect(
        settings.read(alice.matrixUserId, OptionalIntegration.gif).mode,
        IntegrationMode.homeserver,
      );
      await tester.tap(
        find.widgetWithText(
          FilledButton,
          OptionalServicesStrings.optionalServicesAssignRelay,
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(
        settings.read(alice.matrixUserId, OptionalIntegration.gif).provenance,
        IntegrationChoiceProvenance.legacyAssignment,
      );
      expect(
        settings.read('@bob:example.org', OptionalIntegration.gif).mode,
        IntegrationMode.homeserver,
      );
      expect(
        store.getString('gif_search.klipy_api_key'),
        'never-display-this-key',
      );
      expect(settings.hasRetainedLegacyGifKey, isTrue);
      const retainedSetupDetail =
          'Older explicit setup is retained. Review it to choose whether to use a saved relay for this account.';
      expect(settings.retainedLegacyGifRelay, isNotNull);
      expect(find.text(retainedSetupDetail), findsOneWidget);
      await tester.pumpWidget(host(makeRegistry('@bob:example.org')));
      expect(find.text(retainedSetupDetail), findsOneWidget);
      expect(
        settings.read('@bob:example.org', OptionalIntegration.gif).mode,
        IntegrationMode.homeserver,
      );
    },
  );

  testWidgets(
    'changing account while legacy review is open does not apply its confirmation',
    (tester) async {
      final alice = makeRegistry('@alice:example.org');
      final bob = makeRegistry('@bob:example.org');
      var displayed = alice;
      late StateSetter change;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeDarkMatter.theme,
          home: StatefulBuilder(
            builder: (context, setState) {
              change = setState;
              return Scaffold(
                body: SingleChildScrollView(
                  child: OptionalServicesAccountPanel(registry: displayed),
                ),
              );
            },
          ),
        ),
      );
      await tester.ensureVisible(
        find.widgetWithText(
          TextButton,
          OptionalServicesStrings.optionalServicesLegacyReview,
        ),
      );
      await tester.tap(
        find.widgetWithText(
          TextButton,
          OptionalServicesStrings.optionalServicesLegacyReview,
        ),
      );
      await tester.pumpAndSettle();
      change(() => displayed = bob);
      await tester.pump();
      await tester.tap(
        find.widgetWithText(
          FilledButton,
          OptionalServicesStrings.optionalServicesAssignRelay,
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(
        settings.read(alice.matrixUserId, OptionalIntegration.gif).mode,
        IntegrationMode.homeserver,
      );
      expect(
        settings.read(bob.matrixUserId, OptionalIntegration.gif).mode,
        IntegrationMode.homeserver,
      );
    },
  );

  testWidgets('expired session cannot admit settings writes', (tester) async {
    final registry = makeRegistry('@alice:example.org');
    await tester.pumpWidget(host(registry));
    registry.session.revoke();
    // A control held from the old frame must reject writes before a rebuild.
    tester.widget<ChoiceChip>(control('gif-off')).onSelected!(true);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(
      settings.read(registry.matrixUserId, OptionalIntegration.gif).mode,
      IntegrationMode.homeserver,
    );
    expect(
      find.text(OptionalServicesStrings.optionalServicesAccountUnavailable),
      findsOneWidget,
    );
    expect(
      find.text(OptionalServicesStrings.optionalServicesPrivacy),
      findsOneWidget,
    );
  });

  for (final mobile in [false, true]) {
    testWidgets(
      '${mobile ? 'mobile' : 'desktop'} large text and theme retain controls without overflow',
      (tester) async {
        await app.preferences.layoutOverride.set(mobile ? 'mobile' : 'desktop');
        tester.view.resetPhysicalSize();
        tester.view.physicalSize = Size(mobile ? 320 : 1360, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final registry = makeRegistry('@alice:example.org');
        for (final theme in [
          ThemeBase.theme(const ColorScheme.light()),
          ThemeDarkMatter.theme,
          ThemeBase.theme(ColorScheme.fromSeed(seedColor: Colors.purple)),
        ]) {
          await tester.pumpWidget(host(registry, scale: 2, theme: theme));
          await tap(tester, 'gif-custom');
          expect(tester.takeException(), isNull);
          expect(
            tester.widget<TextField>(control('gif-url')).decoration!.labelText,
            OptionalServicesStrings.optionalServicesCustomGifUrl,
          );
        }
      },
    );
  }

  testWidgets(
    'retained GIF key association is explicit, inactive and sends no discovery',
    (tester) async {
      final transport = _Metadata();
      final registry = makeRegistry('@alice:example.org', transport: transport);
      await tester.pumpWidget(host(registry));
      final review = find.widgetWithText(
        TextButton,
        OptionalServicesStrings.optionalServicesLegacyReview,
      );
      await tester.ensureVisible(review);
      await tester.tap(review);
      await tester.pumpAndSettle();
      expect(find.text('never-display-this-key'), findsNothing);
      await tester.tap(
        find.text(OptionalServicesStrings.optionalServicesAssignKey),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(settings.retainedLegacyGifKeyAccount, '@alice:example.org');
      expect(
        settings.read('@alice:example.org', OptionalIntegration.gif).mode,
        IntegrationMode.homeserver,
      );
      expect(
        store.getString('gif_search.klipy_api_key'),
        'never-display-this-key',
      );
      expect(transport.calls, 0);
    },
  );

  testWidgets(
    'activity setup saves for the selected account without checking a provider',
    (tester) async {
      final previousManager = app.clientManager;
      final previousSpotify = app.spotifyConnectionService;
      final previousTokens = app.spotifyTokenStore;
      final (manager, bob) = (await tester.runAsync(() async {
        final manager = ClientManager();
        final bob = _MatrixAccount('activity-bob-ui', '@bob:example.org');
        manager.addClient(bob);
        return (manager, bob);
      }))!;
      app.clientManager = manager;
      final tokens = InMemorySpotifyTokenStore();
      await tokens.write(const SpotifyTokenSet(accessToken: 'synthetic'));
      var providerRequests = 0;
      final service = SpotifyConnectionService(
        authConfigProvider: app.spotifyAuthConfig,
        tokenStore: tokens,
        apiClient: SpotifyApiClient(
          httpClient: MockClient((_) async {
            providerRequests++;
            return http.Response('', 403);
          }),
        ),
      );
      app.spotifyConnectionService = service;
      app.spotifyTokenStore = tokens;
      addTearDown(() async {
        app.clientManager = previousManager;
        app.spotifyConnectionService = previousSpotify;
        app.spotifyTokenStore = previousTokens;
        await service.dispose();
        await manager.close();
      });
      await app.preferences.filterClient.set(bob.identifier);
      await tester.runAsync(
        () => settings.saveActivity(
          '@bob:example.org',
          const AccountActivitySettings(
            spotifyClientId: 'old-client',
            spotifyRedirectUri: 'https://callback.example.test/old',
          ),
        ),
      );
      final controller = SettingsAccountController(clientManager: manager)
        ..selectClient(bob);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeDarkMatter.theme,
          home: SettingsAccountScope(
            controller: controller,
            child: const Scaffold(
              body: SingleChildScrollView(child: ActivitySettingsPage()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final beforeSave = providerRequests;
      expect(
        beforeSave,
        0,
        reason: 'Opening settings must not probe a provider',
      );
      final configure = find.text('Configure').first;
      await tester.ensureVisible(configure);
      await tester.tap(configure);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'new-client');
      await tester.enterText(fields.at(1), 'https://callback.example.test/new');
      await tester.tap(find.text('Save'));
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      expect(
        settings.readActivity('@bob:example.org').spotifyClientId,
        'new-client',
      );
      expect(
        settings.readActivity('@alice:example.org').spotifyClientId,
        isEmpty,
      );
      expect(providerRequests, beforeSave);
      expect(service.status.isConnected, isFalse);
      // Calibrate the injected spy with an explicit check after the save;
      // opening/saving no longer depends on an implicit provider request.
      await tester.runAsync(service.refreshStatus);
      expect(providerRequests, greaterThan(beforeSave));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final heldPreference in [
    'activity_show_spotify',
    'activity_show_locally',
  ]) {
    testWidgets(
      'Spotify connect stays with intended A while $heldPreference write is held',
      (tester) async {
        final previousManager = app.clientManager;
        final previousService = app.spotifyConnectionService;
        final previousTokens = app.spotifyTokenStore;
        final originalPlatform = SharedPreferencesStorePlatform.instance;
        final (manager, alice, bob) = (await tester.runAsync(() async {
          final manager = ClientManager();
          final alice = _MatrixAccount('connect-a', '@alice:example.org');
          final bob = _MatrixAccount('connect-b', '@bob:example.org');
          manager.addClient(alice);
          manager.addClient(bob);
          return (manager, alice, bob);
        }))!;
        app.clientManager = manager;
        final tokens = InMemorySpotifyTokenStore();
        var opened = 0;
        final service = SpotifyConnectionService(
          authConfigProvider: app.spotifyAuthConfig,
          contextKey: () => app.activityAccountBinding.contextKey,
          tokenStore: tokens,
          authenticate: (_, __) async {
            opened++;
            return 'https://invalid.example.test';
          },
        );
        app.spotifyConnectionService = service;
        app.spotifyTokenStore = tokens;
        final controlled = _HeldPreferenceStore(
          originalPlatform,
          heldPreference,
        );
        addTearDown(() async {
          if (!controlled.release.isCompleted) controlled.release.complete();
          SharedPreferencesStorePlatform.instance = originalPlatform;
          app.clientManager = previousManager;
          app.spotifyConnectionService = previousService;
          app.spotifyTokenStore = previousTokens;
          await service.dispose();
          await manager.close();
        });
        await tester.runAsync(() async {
          await app.preferences.filterClient.set(alice.identifier);
          await settings.saveActivity(
            '@alice:example.org',
            const AccountActivitySettings(
              spotifyClientId: 'client-a',
              spotifyRedirectUri: 'https://callback.example.test/a',
            ),
          );
          await settings.saveActivity(
            '@bob:example.org',
            const AccountActivitySettings(
              spotifyClientId: 'client-b',
              spotifyRedirectUri: 'https://callback.example.test/b',
            ),
          );
        });
        final controller = SettingsAccountController(clientManager: manager)
          ..selectClient(alice);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeDarkMatter.theme,
            home: SettingsAccountScope(
              controller: controller,
              child: const Scaffold(
                body: SingleChildScrollView(child: ActivitySettingsPage()),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        SharedPreferencesStorePlatform.instance = controlled;
        final toggle = tester.widget<tiamat.Switch>(
          find
              .descendant(
                of: find.byType(ActivityConnectionCard),
                matching: find.byType(tiamat.Switch),
              )
              .first,
        );
        toggle.onChanged!(true);
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        await tester.runAsync(
          () => controlled.started.future.timeout(const Duration(seconds: 3)),
        );
        await tester.runAsync(
          () => app.preferences.filterClient.set(bob.identifier),
        );
        expect(controller.selectedClient, same(alice));
        controlled.release.complete();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pumpAndSettle();
        expect(opened, 0);
        expect(app.preferences.filterClient.value, bob.identifier);
        if (heldPreference == 'activity_show_spotify')
          expect(app.preferences.activityShowLocally.value, isFalse);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'inactive account Disconnect cannot disable focused account Spotify',
    (tester) async {
      final previousManager = app.clientManager;
      final previousService = app.spotifyConnectionService;
      final previousTokens = app.spotifyTokenStore;
      final (manager, alice, bob) = (await tester.runAsync(() async {
        final manager = ClientManager();
        final alice = _MatrixAccount('disconnect-a', '@alice:example.org');
        final bob = _MatrixAccount('disconnect-b', '@bob:example.org');
        manager.addClient(alice);
        manager.addClient(bob);
        return (manager, alice, bob);
      }))!;
      app.clientManager = manager;
      final tokens = InMemorySpotifyTokenStore();
      await tokens.write(const SpotifyTokenSet(accessToken: 'synthetic-b'));
      final service = SpotifyConnectionService(
        authConfigProvider: app.spotifyAuthConfig,
        tokenStore: tokens,
      );
      app.spotifyConnectionService = service;
      app.spotifyTokenStore = tokens;
      addTearDown(() async {
        app.clientManager = previousManager;
        app.spotifyConnectionService = previousService;
        app.spotifyTokenStore = previousTokens;
        await service.dispose();
        await manager.close();
      });
      await tester.runAsync(() async {
        await app.preferences.filterClient.set(bob.identifier);
        await app.preferences.activityShowSpotify.set(true);
        await settings.saveActivity(
          '@alice:example.org',
          const AccountActivitySettings(
            spotifyClientId: 'client-a',
            spotifyRedirectUri: 'https://callback.example.test/a',
          ),
        );
        await settings.saveActivity(
          '@bob:example.org',
          const AccountActivitySettings(
            spotifyClientId: 'client-b',
            spotifyRedirectUri: 'https://callback.example.test/b',
          ),
        );
      });
      final originalBob = settings
          .readActivity('@bob:example.org')
          .spotifyRegistration;
      final controller = SettingsAccountController(clientManager: manager)
        ..selectClient(alice);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeDarkMatter.theme,
          home: SettingsAccountScope(
            controller: controller,
            child: const Scaffold(
              body: SingleChildScrollView(child: ActivitySettingsPage()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final card = tester.widget<ActivityConnectionCard>(
        find.byType(ActivityConnectionCard).first,
      );
      await tester.runAsync(() => card.onDisconnect!());
      await tester.pumpAndSettle();
      expect(app.preferences.activityShowSpotify.value, isTrue);
      expect((await tokens.read())?.accessToken, 'synthetic-b');
      expect(
        settings.readActivity('@bob:example.org').spotifyRegistration,
        originalBob,
      );
      expect(app.preferences.filterClient.value, bob.identifier);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

class _ControlledStore extends SharedPreferencesStorePlatform {
  _ControlledStore(this.inner);
  final SharedPreferencesStorePlatform inner;
  bool fail = false;
  Completer<void>? gate;
  @override
  Future<Map<String, Object>> getAll() => inner.getAll();
  @override
  Future<bool> clear() => inner.clear();
  @override
  Future<bool> remove(String key) => inner.remove(key);
  @override
  Future<bool> setValue(String type, String key, Object value) async {
    await gate?.future;
    return fail ? false : inner.setValue(type, key, value);
  }
}

class _Metadata implements OptionalServiceTransport {
  OptionalDiscoveryResponse? response;
  int calls = 0;
  Completer<void>? gate;
  @override
  Future<OptionalDiscoveryResponse?> inspectDiscovery(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required Uri? Function(Map<String, dynamic>) manifestUriFor,
  }) async {
    calls++;
    await gate?.future;
    final value = response;
    if (value != null) {
      if (value.authority.status == OptionalMetadataStatus.valid &&
          manifestUriFor(value.authority.body!) == null)
        return (authority: value.authority, manifest: null);
      return value;
    }
    return (
      authority: OptionalMetadataResponse(OptionalMetadataStatus.absent),
      manifest: null,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MatrixAccount implements MatrixClient {
  _MatrixAccount(this.identifier, String userId) : sdk = _Sdk(userId);
  final _Sdk sdk;
  @override
  final String identifier;
  @override
  matrix.Client getMatrixClient() => sdk;
  @override
  bool isLoggedIn() => true;
  @override
  Profile? get self => null;
  @override
  List<Room> get rooms => [];
  @override
  List<Space> get spaces => [];
  @override
  final connectionStatusChanged =
      StoredStreamController<ClientConnectionStatusUpdate>();
  @override
  Stream<void> get onSync => const Stream.empty();
  @override
  Stream<void> get onSelfUpdated => const Stream.empty();
  @override
  Stream<int> get onRoomAdded => const Stream.empty();
  @override
  Stream<int> get onRoomRemoved => const Stream.empty();
  @override
  Stream<int> get onSpaceAdded => const Stream.empty();
  @override
  Stream<int> get onSpaceRemoved => const Stream.empty();
  @override
  T? getComponent<T extends Component>() => null;
  @override
  Future<void> close() => connectionStatusChanged.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Sdk implements matrix.Client {
  _Sdk(this.userID);
  @override
  final String userID;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _HeldPreferenceStore extends SharedPreferencesStorePlatform {
  _HeldPreferenceStore(this.inner, this.suffix);
  final SharedPreferencesStorePlatform inner;
  final String suffix;
  final started = Completer<void>();
  final release = Completer<void>();
  @override
  Future<Map<String, Object>> getAll() => inner.getAll();
  @override
  Future<bool> clear() => inner.clear();
  @override
  Future<bool> remove(String key) => inner.remove(key);
  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (key.endsWith(suffix)) {
      if (!started.isCompleted) started.complete();
      await release.future;
    }
    return inner.setValue(type, key, value);
  }
}
