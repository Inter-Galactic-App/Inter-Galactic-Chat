import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/generated/l10n/messages_all.dart';
import 'package:intergalactic/ui/pages/settings/categories/app/general_settings_page.dart';
import 'package:intl/intl.dart';

void main() {
  test('old locale catalogs cannot restore obsolete GIF setup copy', () async {
    await initializeMessages('de');
    Intl.withLocale('de', () {
      final state = GeneralSettingsPageState();
      expect(state.labelGifSearchToggleV2, 'GIF search');
      expect(
        state.labelGifSearchApiKeyDescriptionV2,
        contains('For more info see FAQ.'),
      );
      expect(
        state.labelGifPlaybackDescription,
        contains('Room encryption does not hide this request.'),
      );
    });
  });

  test(
    'generated English lookup preserves independent GIF consent copy',
    () async {
      await initializeMessages('en');
      final arb =
          jsonDecode(File('assets/l10n/intl_en.arb').readAsStringSync())
              as Map<String, dynamic>;
      Intl.withLocale('en', () {
        final state = GeneralSettingsPageState();
        expect(state.labelGifSearchToggleV2, 'GIF search');
        expect(state.labelGifSearchToggleV2, arb['labelGifSearchToggleV2']);
        expect(
          state.labelGifSearchApiKeyDescriptionV2,
          arb['labelGifSearchApiKeyDescriptionV2'],
        );
        expect(
          state.labelGifSearchApiKeyDescriptionV2,
          contains('For more info see FAQ.'),
        );
        expect(
          state.labelGifSearchApiKeyDescriptionV2,
          contains('not Matrix copies'),
        );
        expect(state.labelGifPlaybackToggle, arb['labelGifPlaybackToggle']);
        expect(
          state.labelGifPlaybackDescription,
          arb['labelGifPlaybackDescription'],
        );
        expect(
          state.labelGifPlaybackDescription,
          contains('Room encryption does not hide this request.'),
        );
        expect(
          state.labelGifSearchApiKeyDescriptionV2,
          isNot(contains('using the managed GIF relay')),
        );
      });
    },
  );
}
