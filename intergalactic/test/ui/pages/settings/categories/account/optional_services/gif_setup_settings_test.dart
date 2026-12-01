import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/config/account_gif_configuration.dart';
import 'package:intergalactic/ui/pages/settings/categories/account/optional_services/gif_setup_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _accountA = '@alice:example.org';
const _accountB = '@bob:example.org';
const _syntheticKey = 'NOT_A_REAL_KEY_TEST_ONLY';

class _Credentials implements GifCredentialStorage {
  final values = <String, String>{};
  int reads = 0;
  int writes = 0;
  Completer<void>? heldWrite;
  bool writeEntered = false;
  Object? writeError;

  @override
  Future<String?> read(String reference) async {
    reads++;
    return values[reference];
  }

  @override
  Future<void> write(String reference, String value) async {
    writes++;
    writeEntered = true;
    if (heldWrite case final pending?) await pending.future;
    if (writeError case final error?) throw error;
    values[reference] = value;
  }

  @override
  Future<void> delete(String reference) async {
    values.remove(reference);
  }
}

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: Padding(padding: const EdgeInsets.all(16), child: child),
    ),
  ),
);

Future<void> _chooseSource(WidgetTester tester, String label) async {
  final dropdown = find.byWidgetPredicate(
    (widget) => widget is DropdownButtonFormField<GifAccountSource>,
  );
  await tester.ensureVisible(dropdown);
  await tester.tap(dropdown);
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

Future<void> _chooseValue(WidgetTester tester, String key, String label) async {
  final dropdown = find.byKey(ValueKey(key));
  await tester.ensureVisible(dropdown);
  await tester.tap(dropdown);
  await tester.pumpAndSettle();
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

Future<void> _permission(WidgetTester tester) async {
  // Text entry can still be moving the caret/scroll position and relaying
  // validation layout. Settle it before locating the actual checkbox target.
  await tester.pumpAndSettle();
  final checkbox = find.descendant(
    of: find.byKey(const ValueKey('gif-setup-permission')),
    matching: find.byType(Checkbox),
  );
  await tester.ensureVisible(checkbox);
  await tester.pumpAndSettle();
  final target = checkbox.hitTestable();
  expect(target, findsOneWidget);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _save(WidgetTester tester) async {
  final save = find.byKey(const ValueKey('gif-setup-save'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(save);
  await tester.pumpAndSettle();
  expect(tester.widget<FilledButton>(save).onPressed, isNotNull);
  await tester.tap(save);
  await tester.pump();
}

void main() {
  late _Credentials credentials;
  late SharedPreferences preferences;
  late AccountGifConfiguration configuration;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    credentials = _Credentials();
  });

  // The store's serialization queue must be born in the widget test's zone.
  // A Future created by setUp retains the outer zone for late listeners.
  void bindConfiguration() {
    configuration = AccountGifConfiguration(
      preferences,
      credentials: credentials,
    );
  }

  testWidgets(
    'opening retained personal setup never reads or displays its key',
    (tester) async {
      bindConfiguration();
      await configuration.savePersonal(
        _accountA,
        provider: 'klipy',
        key: _syntheticKey,
        permissionConfirmed: true,
        platform: 'windows',
      );
      await tester.pumpWidget(
        _host(
          GifSetupSettings(
            account: _accountA,
            configuration: configuration,
            platform: 'windows',
            isCurrent: () => true,
            onSaved: (_) async {},
          ),
        ),
      );
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('gif-setup-key')),
      );
      expect(field.obscureText, isTrue);
      expect(field.controller!.text, isEmpty);
      expect(credentials.reads, 0);
      expect(find.text(_syntheticKey), findsNothing);
      expect(find.text('Replacement client API key'), findsOneWidget);
    },
  );

  testWidgets(
    'personal GIPHY requires ownership confirmation and saves locally',
    (tester) async {
      bindConfiguration();
      final saved = <GifAccountSetup>[];
      await tester.pumpWidget(
        _host(
          GifSetupSettings(
            account: _accountA,
            configuration: configuration,
            platform: 'windows',
            isCurrent: () => true,
            onSaved: (setup) async {
              saved.add(setup);
            },
          ),
        ),
      );
      expect(credentials.reads, 0);
      expect(credentials.writes, 0);
      await _chooseSource(tester, 'Personal provider key');
      await _chooseValue(tester, 'gif-setup-provider-0', 'GIPHY');
      await tester.enterText(
        find.byKey(const ValueKey('gif-setup-key')),
        _syntheticKey,
      );
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('gif-setup-save')))
            .onPressed,
        isNull,
      );
      await _permission(tester);
      await _save(tester);
      await tester.pumpAndSettle();
      expect(saved, hasLength(1));
      expect(saved.single.provider, 'giphy');
      expect(configuration.read(_accountA)!.source, GifAccountSource.personal);
      expect(configuration.read(_accountA)!.platform, 'windows');
      expect(credentials.values.values, [_syntheticKey]);
      expect(credentials.reads, 0);
      expect(find.text('GIF setup saved locally.'), findsOneWidget);
    },
  );

  testWidgets(
    'personal relay saves exact search and reporting URLs without keys',
    (tester) async {
      bindConfiguration();
      final saved = <GifAccountSetup>[];
      await tester.pumpWidget(
        _host(
          GifSetupSettings(
            account: _accountA,
            configuration: configuration,
            platform: 'windows',
            isCurrent: () => true,
            onSaved: (setup) async {
              saved.add(setup);
            },
          ),
        ),
      );
      await _chooseSource(tester, 'Configured relay');
      await tester.enterText(
        find.byKey(const ValueKey('gif-setup-relay')),
        'https://relay.example.org/custom/search',
      );
      await tester.enterText(
        find.byKey(const ValueKey('gif-setup-reporting')),
        'https://relay.example.org/custom/confirmed-share',
      );
      await _chooseValue(tester, 'gif-setup-delivery-0', 'Through this relay');
      await _permission(tester);
      await _save(tester);
      await tester.pumpAndSettle();
      expect(saved, hasLength(1));
      expect(saved.single.source, GifAccountSource.relay);
      expect(
        saved.single.endpoint.toString(),
        'https://relay.example.org/custom/search',
      );
      expect(saved.single.protocol, 'ig.gif.v2');
      expect(saved.single.profile, 'klipy.relay-link.v1');
      expect(saved.single.reportingProtocol, 'ig.gif.share.v1');
      expect(
        saved.single.reportingEndpoint.toString(),
        'https://relay.example.org/custom/confirmed-share',
      );
      expect(saved.single.mediaDelivery, 'same-origin-relay');
      expect(credentials.reads, 0);
      expect(credentials.writes, 0);
    },
  );

  testWidgets(
    'relay requires an explicit same-origin reporting URL and permission',
    (tester) async {
      bindConfiguration();
      final saved = <GifAccountSetup>[];
      await tester.pumpWidget(
        _host(
          GifSetupSettings(
            account: _accountA,
            configuration: configuration,
            platform: 'windows',
            isCurrent: () => true,
            onSaved: (setup) async {
              saved.add(setup);
            },
          ),
        ),
      );
      await _chooseSource(tester, 'Configured relay');
      await tester.enterText(
        find.byKey(const ValueKey('gif-setup-relay')),
        'https://relay.example.org/search',
      );
      await tester.pump();
      expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('gif-setup-reporting')),
            )
            .controller!
            .text,
        isEmpty,
      );
      await _permission(tester);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('gif-setup-save')))
            .onPressed,
        isNull,
      );
      await tester.enterText(
        find.byKey(const ValueKey('gif-setup-reporting')),
        'https://other.example.org/share',
      );
      await tester.pump();
      await _permission(tester);
      expect(
        find.text('Use the same HTTPS origin as the search URL.'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('gif-setup-save')))
            .onPressed,
        isNull,
      );
      await tester.enterText(
        find.byKey(const ValueKey('gif-setup-reporting')),
        'https://relay.example.org/operator-confirmed',
      );
      await tester.pump();
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(const ValueKey('gif-setup-permission')),
            )
            .value,
        isFalse,
      );
      await _permission(tester);
      await _save(tester);
      await tester.pumpAndSettle();
      expect(saved, hasLength(1));
      expect(
        saved.single.reportingEndpoint.toString(),
        'https://relay.example.org/operator-confirmed',
      );
      expect(credentials.reads, 0);
      expect(credentials.writes, 0);
    },
  );

  testWidgets('retained legacy relay needs an explicit profile upgrade', (
    tester,
  ) async {
    bindConfiguration();
    await configuration.saveRelay(
      _accountA,
      provider: 'klipy',
      endpoint: 'https://relay.example.org/old-base',
      protocol: 'klipy-legacy.v1',
      mediaDelivery: 'same-origin-relay',
      permissionConfirmed: true,
    );
    final saved = <GifAccountSetup>[];
    await tester.pumpWidget(
      _host(
        GifSetupSettings(
          account: _accountA,
          configuration: configuration,
          platform: 'windows',
          isCurrent: () => true,
          onSaved: (setup) async {
            saved.add(setup);
          },
        ),
      ),
    );
    expect(find.textContaining('Upgrade required.'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('gif-setup-relay')))
          .controller!
          .text,
      'https://relay.example.org/old-base',
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('gif-setup-reporting')))
          .controller!
          .text,
      isEmpty,
    );
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('gif-setup-save')))
          .onPressed,
      isNull,
    );
    await _chooseValue(tester, 'gif-setup-protocol-0', 'Inter Galactic GIF v2');
    await tester.enterText(
      find.byKey(const ValueKey('gif-setup-relay')),
      'https://relay.example.org/new-search',
    );
    await tester.enterText(
      find.byKey(const ValueKey('gif-setup-reporting')),
      'https://relay.example.org/new-report',
    );
    await _permission(tester);
    await _save(tester);
    await tester.pumpAndSettle();
    expect(saved, hasLength(1));
    expect(saved.single.protocol, 'ig.gif.v2');
    expect(saved.single.profile, 'klipy.relay-link.v1');
    expect(
      saved.single.reportingEndpoint.toString(),
      'https://relay.example.org/new-report',
    );
    expect(find.textContaining('Upgrade required.'), findsNothing);
    expect(credentials.reads, 0);
    expect(credentials.writes, 0);
  });

  testWidgets('account switch during secure write cannot select setup for B', (
    tester,
  ) async {
    bindConfiguration();
    var account = _accountA;
    StateSetter? rebuild;
    final saved = <String>[];
    credentials.heldWrite = Completer<void>();
    addTearDown(() {
      if (!credentials.heldWrite!.isCompleted)
        credentials.heldWrite!.complete();
    });
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            final intendedAccount = account;
            return GifSetupSettings(
              account: intendedAccount,
              configuration: configuration,
              platform: 'windows',
              isCurrent: () => account == intendedAccount,
              onSaved: (_) async {
                saved.add(intendedAccount);
              },
            );
          },
        ),
      ),
    );
    await _chooseSource(tester, 'Personal provider key');
    await tester.enterText(
      find.byKey(const ValueKey('gif-setup-key')),
      _syntheticKey,
    );
    await _permission(tester);
    await _save(tester);
    for (var i = 0; i < 8 && !credentials.writeEntered; i++) {
      await tester.pump();
    }
    expect(credentials.writeEntered, isTrue);
    rebuild!(() => account = _accountB);
    await tester.pump();
    credentials.heldWrite!.complete();
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
    expect(configuration.read(_accountB), isNull);
    expect(find.text('GIF setup for $_accountB'), findsOneWidget);
    expect(find.text('GIF setup saved locally.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('revoked current account blocks a held save callback', (
    tester,
  ) async {
    bindConfiguration();
    var current = true;
    StateSetter? rebuild;
    var saved = 0;
    credentials.heldWrite = Completer<void>();
    addTearDown(() {
      if (!credentials.heldWrite!.isCompleted)
        credentials.heldWrite!.complete();
    });
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return GifSetupSettings(
              account: _accountA,
              configuration: configuration,
              platform: 'windows',
              isCurrent: () => current,
              onSaved: (_) async {
                saved++;
              },
            );
          },
        ),
      ),
    );
    await _chooseSource(tester, 'Personal provider key');
    await tester.enterText(
      find.byKey(const ValueKey('gif-setup-key')),
      _syntheticKey,
    );
    await _permission(tester);
    await _save(tester);
    for (var i = 0; i < 8 && !credentials.writeEntered; i++) {
      await tester.pump();
    }
    expect(credentials.writeEntered, isTrue);
    rebuild!(() => current = false);
    await tester.pump();
    credentials.heldWrite!.complete();
    await tester.pumpAndSettle();
    expect(saved, 0);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('gif-setup-save')))
          .onPressed,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('secure storage errors do not expose their private message', (
    tester,
  ) async {
    bindConfiguration();
    credentials.writeError = StateError('SENSITIVE_TEST_MARKER');
    var saved = 0;
    await tester.pumpWidget(
      _host(
        GifSetupSettings(
          account: _accountA,
          configuration: configuration,
          platform: 'windows',
          isCurrent: () => true,
          onSaved: (_) async {
            saved++;
          },
        ),
      ),
    );
    await _chooseSource(tester, 'Personal provider key');
    await tester.enterText(
      find.byKey(const ValueKey('gif-setup-key')),
      _syntheticKey,
    );
    await _permission(tester);
    await _save(tester);
    await tester.pumpAndSettle();
    expect(saved, 0);
    expect(
      find.text('Could not save GIF setup. Please try again.'),
      findsOneWidget,
    );
    expect(find.textContaining('SENSITIVE_TEST_MARKER'), findsNothing);
    expect(find.textContaining(_syntheticKey), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
