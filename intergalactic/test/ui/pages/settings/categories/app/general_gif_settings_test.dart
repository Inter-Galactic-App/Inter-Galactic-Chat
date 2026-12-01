import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/client.dart';
import 'package:intergalactic/client/client_manager.dart';
import 'package:intergalactic/client/components/component.dart';
import 'package:intergalactic/client/components/gif/gif_account_runtime.dart';
import 'package:intergalactic/client/matrix/matrix_client.dart';
import 'package:intergalactic/client/optional_services/optional_service_runtime.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport.dart';
import 'package:intergalactic/client/stale_info.dart';
import 'package:intergalactic/config/account_gif_configuration.dart';
import 'package:intergalactic/config/account_integration_settings.dart';
import 'package:intergalactic/config/gif_api_key_store.dart';
import 'package:intergalactic/config/homeserver_service_registry.dart';
import 'package:intergalactic/config/preferences/preference.dart';
import 'package:intergalactic/main.dart' as globals;
import 'package:intergalactic/ui/pages/settings/categories/app/general_settings_page.dart';
import 'package:intergalactic/ui/pages/settings/categories/app/setting_row.dart';
import 'package:intergalactic/ui/pages/settings/settings_account_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:matrix/matrix.dart' as matrix;

class _Credentials implements GifCredentialStorage {
  final values = <String, String>{};
  int reads = 0;
  Completer<void>? heldRead;
  bool readEntered = false;

  @override
  Future<String?> read(String reference) async {
    reads++;
    readEntered = true;
    if (heldRead case final pending?) await pending.future;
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

class _Transport extends OptionalServiceTransport {
  int discoveryCalls = 0;
  int providerCalls = 0;
  @override
  Future<OptionalDiscoveryResponse?> inspectDiscovery(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required Uri? Function(Map<String, dynamic>) manifestUriFor,
  }) async {
    discoveryCalls++;
    return null;
  }

  @override
  Future<GifHttpReply?> gifGet(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required GifHttpPolicy policy,
  }) async {
    providerCalls++;
    return null;
  }
}

class _Database implements matrix.DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client implements MatrixClient {
  _Client(this.identifier);
  final matrix.Client sdk = matrix.Client(
    'synthetic-settings-test',
    database: _Database(),
  );
  @override
  matrix.Client getMatrixClient() => sdk;
  @override
  final String identifier;
  @override
  final List<Room> rooms = const [];
  @override
  T? getComponent<T extends Component>() => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Fixture {
  _Fixture(
    this.client,
    this.configuration,
    this.registry,
    this.session,
    this.runtime,
    this.transport,
    this.credentials,
  );
  final _Client client;
  final AccountGifConfiguration configuration;
  final HomeserverServiceRegistry registry;
  final OptionalServiceSession session;
  final GifAccountRuntime runtime;
  final _Transport transport;
  final _Credentials credentials;
  bool _disposed = false;

  static Future<_Fixture> create(String id, {bool giphy = false}) async {
    final account = '@$id:example.org';
    final client = _Client(id);
    final store = Preference.preferences!;
    final epoch = Preference.storeIncarnation;
    final credentials = _Credentials();
    final configuration = AccountGifConfiguration(
      store,
      credentials: credentials,
      isCurrentStore: () =>
          identical(store, Preference.preferences) &&
          epoch == Preference.storeIncarnation,
    );
    final settings = AccountIntegrationSettings(store);
    await settings.migrateLegacy();
    final session = OptionalServiceRuntime.instance.attach(account, Object());
    final transport = _Transport();
    final registry = HomeserverServiceRegistry(
      matrixUserId: account,
      session: session,
      settings: settings,
      transport: transport,
      isCurrentStore: () => configuration.isCurrentStore,
    );
    if (giphy) {
      await configuration.savePersonal(
        account,
        provider: 'giphy',
        key: 'SYNTHETIC_GIPHY_TEST_KEY',
        permissionConfirmed: true,
        platform: 'windows',
      );
      await settings.save(
        account,
        OptionalIntegration.gif,
        const AccountIntegrationChoice.gifCustom(),
      );
    }
    final runtime = GifAccountRuntime(
      account: account,
      registry: registry,
      configuration: configuration,
      session: session,
      transport: transport,
      isCurrent: () => session.isCurrent && configuration.isCurrentStore,
      isSearchEnabled: () => globals.preferences.gifSearchEnabled.value,
      isAutoplayEnabled: () => true,
      isKlipyAutoplayEnabled: () =>
          globals.preferences.gifPlaybackEnabled.value,
      bundledClient: () => null,
    );
    return _Fixture(
      client,
      configuration,
      registry,
      session,
      runtime,
      transport,
      credentials,
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    runtime.dispose();
    registry.dispose();
    session.revoke();
    if (credentials.heldRead case final pending? when !pending.isCompleted) {
      pending.complete();
    }
  }
}

class _Manager implements ClientManager {
  _Manager(this.fixtures);
  final List<_Fixture> fixtures;
  @override
  List<Client> get clients =>
      fixtures.map((fixture) => fixture.client).toList();
  @override
  GifAccountRuntime? gifRuntime(Client client) {
    for (final fixture in fixtures) {
      if (identical(fixture.client, client)) return fixture.runtime;
    }
    return null;
  }

  @override
  StreamController<int> onClientAdded = StreamController.broadcast();
  @override
  StreamController<StalePeerInfo> onClientRemoved =
      StreamController.broadcast();
  @override
  StreamController<Client> onClientUpdated = StreamController.broadcast();
  Future<void> disposeStreams() async {
    await onClientAdded.close();
    await onClientRemoved.close();
    await onClientUpdated.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Finder _row(String title) => find.byWidgetPredicate(
  (widget) => widget is SettingsControlRow && widget.title == title,
);

Future<void> _activate(WidgetTester tester, String title) async {
  tester.widget<SettingsControlRow>(_row(title)).onActivate!();
  await tester.pumpAndSettle();
}

Future<SettingsAccountController> _pumpPage(
  WidgetTester tester,
  _Manager manager,
) async {
  globals.clientManager = manager;
  final controller = SettingsAccountController(clientManager: manager);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SettingsAccountScope(
          controller: controller,
          child: const SingleChildScrollView(child: GeneralSettingsPage()),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return controller;
}

Future<void> _close(
  WidgetTester tester,
  _Manager manager,
  SettingsAccountController controller,
) async {
  await tester.pumpWidget(const SizedBox());
  controller.dispose();
  for (final fixture in manager.fixtures) {
    fixture.dispose();
  }
  await manager.disposeStreams();
  globals.clientManager = null;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    globals.clientManager = null;
  });

  // Preferences.init also creates AccountIntegrationSettings' serialized
  // queue. Keep that initialization in the same FakeAsync zone as the widget
  // and its later configuration/consent writes, rather than outer setUp.
  Future<void> initializePreferences() async {
    await globals.preferences.init();
    await globals.dmLockController.init(globals.preferences);
    await globals.preferences.layoutOverride.set('desktop');
  }

  testWidgets(
    'search consent is required before enabling and can be declined or granted',
    (tester) async {
      await initializePreferences();
      final fixture = await _Fixture.create('alice', giphy: true);
      addTearDown(fixture.dispose);
      final manager = _Manager([fixture]);
      final controller = await _pumpPage(tester, manager);
      expect(fixture.transport.discoveryCalls, 0);
      expect(fixture.transport.providerCalls, 0);
      expect(
        tester.widget<SettingsControlRow>(_row('Show GIF search')).toggled,
        isTrue,
      );
      await _activate(tester, 'Show GIF search');
      expect(globals.preferences.gifSearchEnabled.value, isFalse);
      await _activate(tester, 'Show GIF search');
      expect(find.text('Allow GIPHY GIF search?'), findsOneWidget);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(globals.preferences.gifSearchEnabled.value, isFalse);
      await _activate(tester, 'Show GIF search');
      await tester.tap(find.text('Allow this source'));
      await tester.pumpAndSettle();
      expect(globals.preferences.gifSearchEnabled.value, isTrue);
      await _activate(tester, 'Show GIF search');
      expect(globals.preferences.gifSearchEnabled.value, isFalse);
      await tester.tap(find.text('Check GIF search setup'));
      await tester.pumpAndSettle();
      expect(find.text('GIF search setup'), findsOneWidget);
      expect(find.textContaining('allowed for this account'), findsOneWidget);
      expect(
        find.textContaining('GIPHY · Personal configuration'),
        findsOneWidget,
      );
      expect(globals.preferences.gifSearchEnabled.value, isFalse);
      Navigator.of(tester.element(find.text('GIF search setup'))).pop();
      await tester.pumpAndSettle();
      expect(GifApiKeyStore.directSearchConsent, isFalse);
      expect(find.text('Allow direct KLIPY search?'), findsNothing);
      expect(fixture.transport.providerCalls, 0);
      await _close(tester, manager, controller);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Klipy revoke affects only selected account and preserves master',
    (tester) async {
      await initializePreferences();
      final first = await _Fixture.create('alice');
      final second = await _Fixture.create('bob');
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final manager = _Manager([first, second]);
      final controller = await _pumpPage(tester, manager);
      await _activate(tester, 'Enable GIF playback');
      await tester.tap(find.text('Enable playback'));
      await tester.pumpAndSettle();
      expect(first.runtime.canAutoplayKlipy, isTrue);
      expect(second.runtime.canAutoplayKlipy, isFalse);
      controller.selectClient(second.client);
      await tester.pump();
      await _activate(tester, 'Enable GIF playback');
      await tester.tap(find.text('Enable playback'));
      await tester.pumpAndSettle();
      expect(second.runtime.canAutoplayKlipy, isTrue);
      controller.selectClient(first.client);
      await tester.pump();
      await _activate(tester, 'Enable GIF playback');
      expect(first.runtime.canAutoplayKlipy, isFalse);
      expect(second.runtime.canAutoplayKlipy, isTrue);
      expect(globals.preferences.gifPlaybackEnabled.value, isTrue);
      expect(first.credentials.reads + second.credentials.reads, 0);
      expect(first.transport.providerCalls + second.transport.providerCalls, 0);
      await _close(tester, manager, controller);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('GIPHY grant and revoke never change the legacy Klipy master', (
    tester,
  ) async {
    await initializePreferences();
    final fixture = await _Fixture.create('alice', giphy: true);
    addTearDown(fixture.dispose);
    final manager = _Manager([fixture]);
    final controller = await _pumpPage(tester, manager);
    expect(fixture.runtime.canAutoplayGiphy, isFalse);
    await _activate(tester, 'Automatically play GIPHY GIFs');
    expect(find.text('Automatically play GIPHY GIFs?'), findsOneWidget);
    expect(find.textContaining('random provider identifier'), findsWidgets);
    await tester.tap(find.text('Enable playback'));
    await tester.pumpAndSettle();
    expect(fixture.runtime.canAutoplayGiphy, isTrue);
    expect(globals.preferences.gifPlaybackEnabled.value, isFalse);
    expect(GifApiKeyStore.directSearchConsent, isFalse);
    await _activate(tester, 'Automatically play GIPHY GIFs');
    expect(fixture.runtime.canAutoplayGiphy, isFalse);
    expect(globals.preferences.gifPlaybackEnabled.value, isFalse);
    expect(fixture.transport.providerCalls, 0);
    await _close(tester, manager, controller);
    expect(tester.takeException(), isNull);
  });

  testWidgets('A-B-A during the GIPHY dialog cannot grant either account', (
    tester,
  ) async {
    await initializePreferences();
    final first = await _Fixture.create('alice', giphy: true);
    final second = await _Fixture.create('bob', giphy: true);
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    final manager = _Manager([first, second]);
    final controller = await _pumpPage(tester, manager);
    await _activate(tester, 'Automatically play GIPHY GIFs');
    controller.selectClient(second.client);
    await tester.pump();
    controller.selectClient(first.client);
    await tester.pump();
    await tester.tap(find.text('Enable playback'));
    await tester.pumpAndSettle();
    expect(first.runtime.canAutoplayGiphy, isFalse);
    expect(second.runtime.canAutoplayGiphy, isFalse);
    expect(globals.preferences.gifPlaybackEnabled.value, isFalse);
    await _close(tester, manager, controller);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'account switching while preparing GIPHY cannot open stale consent',
    (tester) async {
      await initializePreferences();
      final first = await _Fixture.create('alice', giphy: true);
      final second = await _Fixture.create('bob');
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final manager = _Manager([first, second]);
      final controller = await _pumpPage(tester, manager);
      first.credentials.heldRead = Completer<void>();
      await _activate(tester, 'Automatically play GIPHY GIFs');
      expect(first.credentials.readEntered, isTrue);
      controller.selectClient(second.client);
      await tester.pump();
      controller.selectClient(first.client);
      await tester.pump();
      first.credentials.heldRead!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Automatically play GIPHY GIFs?'), findsNothing);
      expect(first.runtime.canAutoplayGiphy, isFalse);
      expect(second.runtime.canAutoplayGiphy, isFalse);
      expect(first.transport.providerCalls + second.transport.providerCalls, 0);
      await _close(tester, manager, controller);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'missing GIPHY setup gives a truthful state without provider traffic',
    (tester) async {
      await initializePreferences();
      final fixture = await _Fixture.create('alice');
      addTearDown(fixture.dispose);
      final manager = _Manager([fixture]);
      final controller = await _pumpPage(tester, manager);
      await _activate(tester, 'Automatically play GIPHY GIFs');
      expect(find.text('Configure GIPHY playback'), findsOneWidget);
      expect(find.textContaining('eligible GIPHY configuration'), findsWidgets);
      expect(fixture.runtime.canAutoplayGiphy, isFalse);
      expect(fixture.transport.providerCalls, 0);
      expect(globals.preferences.gifPlaybackEnabled.value, isFalse);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await _close(tester, manager, controller);
      expect(tester.takeException(), isNull);
    },
  );
}
