import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/client.dart';
import 'package:intergalactic/client/components/gif/gif_account_runtime.dart';
import 'package:intergalactic/client/components/gif/gif_component.dart';
import 'package:intergalactic/client/components/gif/gif_search_result.dart';
import 'package:intergalactic/config/gif_api_key_store.dart';
import 'package:intergalactic/main.dart' as globals;
import 'package:intergalactic/ui/molecules/emoticon_picker.dart';
import 'package:intergalactic/ui/molecules/message_input.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tiamat/config/style/theme_extensions.dart';

void main() {
  testWidgets(
    'prepared GIF entry needs no build key and preserves caller gates',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        SharedPreferences.setMockInitialValues({});
        await globals.preferences.init();
        await globals.preferences.layoutOverride.set('desktop');
        await globals.preferences.gifSearchEnabled.set(true);
        await GifApiKeyStore.setDirectSearchConsent(false);
        expect(GifApiKeyStore.hasSearchProvider, isFalse);
        final component = _PreparedGif();

        Future<void> open({bool show = true, bool send = true}) async {
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.light().copyWith(
                extensions: const [ThemeSettings()],
              ),
              home: Scaffold(
                body: Align(
                  alignment: Alignment.bottomCenter,
                  child: SizedBox(
                    height: 120,
                    child: MessageInput(
                      client: _Client(),
                      draftCacheKey: null,
                      enableKeyboardAdapter: false,
                      availibleEmoticons: const [],
                      gifComponent: component,
                      showGifSearch: show,
                      sendGif: send ? (_) async {} : null,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester
              .state<MessageInputState>(find.byType(MessageInput))
              .toggleEmojiOverlay();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        }

        await open();
        expect(
          tester
              .widget<EmoticonPicker>(find.byType(EmoticonPicker))
              .allowGifSearch,
          isTrue,
        );
        expect(find.text('GIFs'), findsOneWidget);
        await tester.tap(find.text('GIFs'));
        await tester.pumpAndSettle();
        expect(component.preparations, greaterThan(0));
        // An Off/unavailable selection stops in preparation, before provider search.
        expect(component.searches, 0);
        expect(GifApiKeyStore.directSearchConsent, isFalse);

        await open(show: false);
        expect(
          tester
              .widget<EmoticonPicker>(find.byType(EmoticonPicker))
              .allowGifSearch,
          isFalse,
        );
        await open(send: false);
        expect(
          tester
              .widget<EmoticonPicker>(find.byType(EmoticonPicker))
              .allowGifSearch,
          isFalse,
        );
        await globals.preferences.gifSearchEnabled.set(false);
        await open();
        expect(
          tester
              .widget<EmoticonPicker>(find.byType(EmoticonPicker))
              .allowGifSearch,
          isFalse,
        );
        expect(component.searches, 0);
        await tester.pumpWidget(const SizedBox.shrink());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}

class _Client implements Client {
  @override
  final String identifier = '@synthetic:example.org';
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _PreparedGif implements GifComponent, GifSearchPreparation {
  int preparations = 0;
  int searches = 0;
  @override
  String get searchPlaceholder => 'Search GIFs';
  @override
  Future<String> prepareSearch() async {
    preparations++;
    throw const GifUnavailable('selection-off');
  }

  @override
  Future<List<GifSearchResult>> search(String query) async {
    searches++;
    throw StateError('Preparation must prevent provider contact');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
