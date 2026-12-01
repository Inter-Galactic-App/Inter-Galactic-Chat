import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/config/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('direct URL preview fallback migration', () {
    test('existing account without legacy grants remains off', () async {
      SharedPreferences.setMockInitialValues({
        Preferences.registeredMatrixClients: <String>['client-a'],
      });
      final preferences = Preferences();
      await preferences.init();
      expect(
        preferences.directUrlPreviewFallbackMode.value,
        Preferences.directUrlPreviewFallbackOff,
      );
    });

    test('new empty store remains off after account registration', () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = Preferences();
      await preferences.init();
      expect(
        preferences.directUrlPreviewFallbackMode.value,
        Preferences.directUrlPreviewFallbackOff,
      );
      await preferences.setRegisteredMatrixClients(['client-a']);
      final restarted = Preferences();
      await restarted.init();
      expect(
        restarted.directUrlPreviewFallbackMode.value,
        Preferences.directUrlPreviewFallbackOff,
      );
    });

    test(
      'nonempty existing store without account marker remains off',
      () async {
        SharedPreferences.setMockInitialValues({'existing_setting': true});
        final preferences = Preferences();
        await preferences.init();
        expect(
          preferences.directUrlPreviewFallbackMode.value,
          Preferences.directUrlPreviewFallbackOff,
        );
      },
    );

    for (final entry in <(bool, bool, String)>[
      (false, false, Preferences.directUrlPreviewFallbackOff),
      (false, true, Preferences.directUrlPreviewFallbackUnencryptedOnly),
      (true, false, Preferences.directUrlPreviewFallbackOff),
      (true, true, Preferences.directUrlPreviewFallbackAllChats),
    ]) {
      test('legacy encrypted=${entry.$1}, unencrypted=${entry.$2}', () async {
        SharedPreferences.setMockInitialValues({
          'allow_direct_url_preview_fallback_e2ee': entry.$1,
          'allow_direct_url_preview_fallback_unencrypted': entry.$2,
        });
        final preferences = Preferences();
        await preferences.init();
        expect(preferences.directUrlPreviewFallbackMode.value, entry.$3);
      });
    }

    test('already unified mode is not overwritten', () async {
      SharedPreferences.setMockInitialValues({
        'direct_url_preview_fallback_mode':
            Preferences.directUrlPreviewFallbackAllChats,
        'allow_direct_url_preview_fallback_e2ee': false,
        'allow_direct_url_preview_fallback_unencrypted': false,
      });
      final preferences = Preferences();
      await preferences.init();
      expect(
        preferences.directUrlPreviewFallbackMode.value,
        Preferences.directUrlPreviewFallbackAllChats,
      );
    });
  });

  group('encrypted URL preview preferences', () {
    test('new installs wait for first-use consent before fetching', () async {
      SharedPreferences.setMockInitialValues({});

      final preferences = Preferences();
      await preferences.init();

      expect(preferences.shouldShowUrlPreviewE2EEConsentChoice, isTrue);
      expect(preferences.urlPreviewInE2EEChat.value, isFalse);
      expect(preferences.shouldAllowUrlPreviewInE2EEChat, isFalse);
    });

    test(
      'existing account state keeps previous enabled-by-default behavior',
      () async {
        SharedPreferences.setMockInitialValues({
          Preferences.registeredMatrixClients: <String>['client-a'],
        });

        final preferences = Preferences();
        await preferences.init();

        expect(preferences.shouldShowUrlPreviewE2EEConsentChoice, isFalse);
        expect(preferences.urlPreviewInE2EEChat.value, isTrue);
        expect(preferences.shouldAllowUrlPreviewInE2EEChat, isTrue);
      },
    );

    test(
      'existing explicit encrypted preview preference is preserved',
      () async {
        SharedPreferences.setMockInitialValues({
          'use_url_preview_in_e2ee_chat': false,
        });

        final preferences = Preferences();
        await preferences.init();

        expect(preferences.shouldShowUrlPreviewE2EEConsentChoice, isFalse);
        expect(preferences.urlPreviewInE2EEChat.value, isFalse);
        expect(preferences.shouldAllowUrlPreviewInE2EEChat, isFalse);
      },
    );

    test('first-use choice records consent and updates fetch gate', () async {
      SharedPreferences.setMockInitialValues({});

      final preferences = Preferences();
      await preferences.init();
      await preferences.applyUrlPreviewE2EEConsentChoice(allow: true);

      expect(preferences.shouldShowUrlPreviewE2EEConsentChoice, isFalse);
      expect(preferences.urlPreviewInE2EEChat.value, isTrue);
      expect(preferences.shouldAllowUrlPreviewInE2EEChat, isTrue);

      await preferences.applyUrlPreviewE2EEConsentChoice(allow: false);

      expect(preferences.shouldShowUrlPreviewE2EEConsentChoice, isFalse);
      expect(preferences.urlPreviewInE2EEChat.value, isFalse);
      expect(preferences.shouldAllowUrlPreviewInE2EEChat, isFalse);
    });
  });
}
