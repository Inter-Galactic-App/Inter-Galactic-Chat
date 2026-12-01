import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:intergalactic/config/preferences.dart';
import 'package:intergalactic/config/preferences/preference.dart';
import 'package:intergalactic/config/account_integration_settings.dart';

void main() {
  test(
    'store incarnation changes only for actual store replacement, not repeat init',
    () async {
      SharedPreferences.setMockInitialValues({});
      await Preferences().init();
      final firstStore = await SharedPreferences.getInstance();
      final original = Preference.storeIncarnation;
      await Preferences().init();
      expect(Preference.storeIncarnation, original);
      SharedPreferences.setMockInitialValues({});
      await Preferences().init();
      expect(Preference.storeIncarnation, greaterThan(original));
      final replacement = Preference.storeIncarnation;
      await Preferences().init();
      expect(Preference.storeIncarnation, replacement);
      Preference.preferences = firstStore;
      expect(Preference.storeIncarnation, greaterThan(replacement));
      final restored = Preference.storeIncarnation;
      Preference.preferences = firstStore;
      expect(Preference.storeIncarnation, restored);
    },
  );
  test(
    'actual Preferences init retains explicit values without assigning any account',
    () async {
      SharedPreferences.setMockInitialValues({
        'gif_search.relay_base_url': 'https://saved.example.test/gif',
        'gif_search.last_build_relay_base_url':
            'https://managed.example.test/gif',
        'gif_search.klipy_api_key': 'synthetic-legacy-key',
      });
      final preferences = Preferences();
      await preferences.init();
      await preferences.init();
      final store = await SharedPreferences.getInstance();
      final settings = AccountIntegrationSettings(store);
      expect(settings.migrationReady, isTrue);
      expect(settings.retainedLegacyGifRelay, 'https://saved.example.test/gif');
      expect(settings.hasRetainedLegacyGifKey, isTrue);
      expect(
        settings.read('@a:example.test', OptionalIntegration.gif).endpoint,
        isNull,
      );
      expect(
        settings.read('@b:example.test', OptionalIntegration.gif).endpoint,
        isNull,
      );
      expect(
        store.getString('gif_search.klipy_api_key'),
        'synthetic-legacy-key',
      );
    },
  );
  test(
    'corrupt optional migration does not break ordinary startup or overwrite legacy recovery data',
    () async {
      SharedPreferences.setMockInitialValues({
        'optional_services.legacy.v1': '{invalid',
        'gif_search.relay_base_url': 'https://saved.example.test/gif',
      });
      final preferences = Preferences();
      await preferences.init();
      final store = await SharedPreferences.getInstance();
      expect(preferences.isInit, isTrue);
      expect(AccountIntegrationSettings(store).migrationReady, isFalse);
      expect(store.getString('optional_services.legacy.v1'), '{invalid');
      expect(
        store.getString('gif_search.relay_base_url'),
        'https://saved.example.test/gif',
      );
    },
  );
  test(
    'actual Preferences clear fences old choices; init safely recreates empty migration',
    () async {
      SharedPreferences.setMockInitialValues({});
      final preferences = Preferences();
      await preferences.init();
      final settings = AccountIntegrationSettings(
        await SharedPreferences.getInstance(),
      );
      await settings.save(
        '@a:example.test',
        OptionalIntegration.gif,
        const AccountIntegrationChoice.off(),
      );
      await preferences.clear();
      expect(settings.migrationReady, isFalse);
      await preferences.init();
      expect(settings.migrationReady, isTrue);
      expect(
        settings.read('@a:example.test', OptionalIntegration.gif).mode,
        IntegrationMode.homeserver,
      );
    },
  );
}
