import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intergalactic/client/client.dart';
import 'package:intergalactic/client/client_manager.dart';
import 'package:intergalactic/client/components/component.dart';
import 'package:intergalactic/client/stale_info.dart';
import 'package:intergalactic/ui/pages/settings/settings_account_scope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/config/gif_api_key_store.dart';
import 'package:intergalactic/config/preferences.dart';
import 'package:intergalactic/main.dart' as globals;
import 'package:intergalactic/ui/pages/settings/app_settings_page.dart';
import 'package:intergalactic/ui/pages/settings/categories/app/general_settings_page.dart';
import 'package:intergalactic/ui/pages/settings/categories/app/setting_row.dart';
import 'package:intergalactic/ui/pages/settings/categories/help/settings_category_help.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await globals.preferences.init();
    await globals.dmLockController.init(globals.preferences);
    await globals.preferences.layoutOverride.set('desktop');
    globals.clientManager = null;
  });

  Finder row(String title) => find.byWidgetPredicate(
    (widget) => widget is SettingsControlRow && widget.title == title,
  );

  Future<void> pumpPage(WidgetTester tester, {double scale = 1}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: const SingleChildScrollView(child: GeneralSettingsPage()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> activate(WidgetTester tester, String title) async {
    tester.widget<SettingsControlRow>(row(title)).onActivate!();
    await tester.pumpAndSettle();
  }

  test(
    'legacy search and animation flags never grant playback consent',
    () async {
      SharedPreferences.setMockInitialValues({
        'enable_tenor_gif_search': true,
        'gif_search.klipy_direct_consent_v1': true,
        'accessibility.pause_animated_media': 'off',
      });
      await globals.preferences.init();
      expect(GifApiKeyStore.directSearchConsent, isTrue);
      expect(globals.preferences.gifPlaybackEnabled.value, isFalse);
      await globals.preferences.gifPlaybackEnabled.set(true);
      final reloaded = Preferences();
      await reloaded.init();
      expect(reloaded.gifPlaybackEnabled.value, isTrue);
      await reloaded.gifSearchEnabled.set(false);
      expect(reloaded.gifPlaybackEnabled.value, isTrue);
    },
  );

  testWidgets('search and playback require separate cancellable choices', (
    tester,
  ) async {
    await pumpPage(tester);
    await activate(tester, 'Enable GIF playback');
    expect(find.text('Enable GIF playback?'), findsOneWidget);
    expect(
      tester.widget<SettingsControlRow>(row('GIF search')).enabled,
      isFalse,
    );
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(globals.preferences.gifPlaybackEnabled.value, isFalse);
    expect(GifApiKeyStore.directSearchConsent, isFalse);

    await activate(tester, 'GIF search');
    expect(find.text('Allow direct KLIPY search?'), findsOneWidget);
    expect(find.textContaining('This build still awaits'), findsNothing);
    expect(find.textContaining('approved client key'), findsNothing);
    expect(
      find.textContaining('Searches, previews and share reports'),
      findsOneWidget,
    );
    await tester.tap(find.text('Save direct-search consent'));
    await tester.pumpAndSettle();
    expect(GifApiKeyStore.directSearchConsent, isTrue);
    expect(globals.preferences.gifPlaybackEnabled.value, isFalse);

    await activate(tester, 'Enable GIF playback');
    await tester.tap(find.text('Enable playback'));
    await tester.pumpAndSettle();
    expect(globals.preferences.gifPlaybackEnabled.value, isTrue);
    await activate(tester, 'GIF search');
    expect(GifApiKeyStore.directSearchConsent, isFalse);
    expect(globals.preferences.gifPlaybackEnabled.value, isTrue);
    await activate(tester, 'Enable GIF playback');
    expect(globals.preferences.gifPlaybackEnabled.value, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('replacing the device store cancels a pending playback grant', (
    tester,
  ) async {
    await pumpPage(tester);
    await activate(tester, 'Enable GIF playback');
    SharedPreferences.setMockInitialValues({});
    await globals.preferences.init();
    await tester.tap(find.text('Enable playback'));
    await tester.pumpAndSettle();
    expect(globals.preferences.gifPlaybackEnabled.value, isFalse);
    expect(GifApiKeyStore.directSearchConsent, isFalse);
  });

  testWidgets('account A-B-A during consent never grants playback', (
    tester,
  ) async {
    final first = _Client('a');
    final second = _Client('b');
    final manager = _Manager([first, second]);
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
    await activate(tester, 'Enable GIF playback');
    controller.selectClient(second);
    await tester.pump();
    controller.selectClient(first);
    await tester.pump();
    await tester.tap(find.text('Enable playback'));
    await tester.pumpAndSettle();
    expect(globals.preferences.gifPlaybackEnabled.value, isFalse);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    await manager.disposeStreams();
    globals.clientManager = null;
    expect(tester.takeException(), isNull);
  });

  testWidgets('unmounted settings cannot save a pending playback grant', (
    tester,
  ) async {
    var visible = true;
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              rebuild = setState;
              return visible
                  ? const SingleChildScrollView(child: GeneralSettingsPage())
                  : const SizedBox();
            },
          ),
        ),
      ),
    );
    await activate(tester, 'Enable GIF playback');
    rebuild(() => visible = false);
    await tester.pump();
    await tester.tap(find.text('Enable playback'));
    await tester.pumpAndSettle();
    expect(globals.preferences.gifPlaybackEnabled.value, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'FAQ action opens the shared FAQ settings tab without granting consent',
    (tester) async {
      await pumpPage(tester);
      await tester.ensureVisible(find.text('FAQ: Privacy'));
      await tester.tap(find.text('FAQ: Privacy'));
      await tester.pumpAndSettle();
      final faq = tester.widget<AppSettingsPage>(find.byType(AppSettingsPage));
      expect(faq.initialTabId, SettingsCategoryHelp.tabIdFaq);
      expect(globals.preferences.gifPlaybackEnabled.value, isFalse);
      expect(GifApiKeyStore.directSearchConsent, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('narrow large-text settings retain both independent controls', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await globals.preferences.layoutOverride.set('mobile');
    await pumpPage(tester, scale: 1.5);
    expect(row('GIF search'), findsOneWidget);
    expect(row('Enable GIF playback'), findsOneWidget);
    expect(
      tester.widget<SettingsControlRow>(row('GIF search')).toggled,
      isFalse,
    );
    expect(
      tester.widget<SettingsControlRow>(row('Enable GIF playback')).toggled,
      isFalse,
    );
    expect(find.text('Review direct search privacy'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

class _Client implements Client {
  _Client(this.identifier);
  @override
  final String identifier;
  @override
  final List<Room> rooms = const [];
  @override
  T? getComponent<T extends Component>() => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Manager implements ClientManager {
  _Manager(this.clients);
  @override
  final List<Client> clients;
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
