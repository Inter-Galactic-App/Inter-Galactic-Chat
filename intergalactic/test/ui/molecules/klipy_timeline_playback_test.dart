import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/klipy_media_loader.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';
import 'package:intergalactic/config/app_globals.dart';
import 'package:intergalactic/config/gif_api_key_store.dart';
import 'package:intergalactic/config/preferences/preference.dart';
import 'package:intergalactic/ui/accessibility/accessibility_scope.dart';
import 'package:intergalactic/ui/molecules/klipy_message_card.dart';
import 'package:intergalactic/ui/atoms/lightbox.dart';
import 'package:shared_preferences/shared_preferences.dart';

KlipyMessage message({String id = 'one'}) => KlipyMessage.fromResult({
  'id': id,
  'media_formats': {
    'gif': {
      'url': 'https://static.klipy.com/$id.gif',
      'dims': [1, 1],
    },
  },
}, format: 'gif');
const identity = ValueKey(('actual-client-instance', 'room', 'event'));
Widget shell(Widget child, {bool reduced = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduced),
    child: AccessibilityScope(
      preferences: preferences,
      child: Scaffold(
        body: SingleChildScrollView(child: SizedBox(width: 300, child: child)),
      ),
    ),
  ),
);
Widget card(
  KlipyMediaLoader loader, {
  Key? key = identity,
  KlipyMessage? value,
  bool autoLoad = false,
}) => KlipyMessageCard(
  key: key,
  message: value ?? message(),
  loader: loader,
  timeline: true,
  autoLoad: autoLoad,
);
Future<KlipyPlayback> decoded(WidgetTester tester) async =>
    (await tester.runAsync(
      () => KlipyMediaLoader(
        fetch: (_) async => base64Decode(
          'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
        ),
      ).load(message()),
    ))!;

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await preferences.init();
  });
  testWidgets('one-item timeline consent loads without enabling autoplay', (
    tester,
  ) async {
    final loader = _Loader();
    await tester.pumpWidget(
      shell(
        KlipyMessageCard(
          key: identity,
          message: message(),
          loader: loader,
          timeline: true,
          isAutoplayAllowed: () => false,
          allowManualLoad: true,
        ),
      ),
    );
    expect(loader.calls, 0);
    expect(preferences.gifPlaybackEnabled.value, isFalse);
    await tester.tap(find.text('Load once from KLIPY'));
    await tester.pump();
    expect(loader.calls, 1);
    loader.pending.complete(await decoded(tester));
    await tester.pump();
    expect(find.byType(RawImage), findsOneWidget);
    expect(preferences.gifPlaybackEnabled.value, isFalse);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('source revocation clears a manually loaded frame', (
    tester,
  ) async {
    final loader = _Loader();
    final changes = ChangeNotifier();
    var current = true;
    await tester.pumpWidget(
      shell(
        KlipyMessageCard(
          key: identity,
          message: message(),
          loader: loader,
          timeline: true,
          isCurrent: () => current,
          allowManualLoad: true,
          changes: changes,
        ),
      ),
    );
    await tester.tap(find.text('Load once from KLIPY'));
    await tester.pump();
    loader.pending.complete(await decoded(tester));
    await tester.pump();
    expect(find.byType(RawImage), findsOneWidget);
    current = false;
    changes.notifyListeners();
    await tester.pump();
    expect(find.byType(RawImage), findsNothing);
    expect(loader.calls, 1);
    await tester.pumpWidget(const SizedBox());
    changes.dispose();
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'focused GIF reuses playback, hides URL and exposes explicit link actions',
    (tester) async {
      await preferences.gifPlaybackEnabled.set(true);
      final playback = await decoded(tester);
      final loader = _Loader()..pending.complete(playback);
      final platformCalls = <MethodCall>[];
      const launcher = MethodChannel('plugins.flutter.io/url_launcher');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(launcher, (
        call,
      ) async {
        platformCalls.add(call);
        return true;
      });
      final clipboard = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          clipboard.add(call);
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          launcher,
          null,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });
      await tester.pumpWidget(shell(card(loader)));
      await tester.pumpAndSettle();
      expect(find.byType(SelectableText), findsNothing);
      await tester.tap(find.byType(RawImage));
      await tester.pumpAndSettle();
      expect(find.byType(Lightbox), findsOneWidget);
      final focused = find.descendant(
        of: find.byType(Lightbox),
        matching: find.byType(RawImage),
      );
      expect(
        tester.widget<RawImage>(focused).image,
        same(playback.firstFrame.image),
      );
      expect(loader.calls, 1);
      expect(platformCalls, isEmpty);
      expect(clipboard.where((c) => c.method == 'Clipboard.setData'), isEmpty);
      await tester.tap(find.byTooltip('Share'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy link'));
      await tester.pumpAndSettle();
      expect(
        clipboard.singleWhere((c) => c.method == 'Clipboard.setData').arguments,
        {'text': message().mediaUrl},
      );
      expect(platformCalls, isEmpty);
      await tester.tap(find.byTooltip('Share'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open link in browser'));
      await tester.pumpAndSettle();
      expect(platformCalls, hasLength(1));
      expect(platformCalls.single.arguments['url'], message().mediaUrl);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(Lightbox), findsNothing);
      expect(loader.calls, 1);
      expect(playback.firstFrame.image.debugDisposed, isFalse);
      await tester.pumpWidget(const SizedBox());
    },
  );
  for (final invalidation in [
    'revoke',
    'store ABA',
    'content',
    'identity',
    'dispose',
  ]) {
    for (final action in ['Copy link', 'Open link in browser']) {
      final invalidate = invalidation;
      testWidgets('focused GIF clears media and stale $action on $invalidate', (
        tester,
      ) async {
        await preferences.gifPlaybackEnabled.set(true);
        final playback = await decoded(tester);
        final loader = _QueueLoader();
        final contents = ValueNotifier<Widget>(card(loader));
        await tester.pumpWidget(
          shell(
            ValueListenableBuilder<Widget>(
              valueListenable: contents,
              builder: (_, child, _) => child,
            ),
          ),
        );
        await tester.pump();
        loader.pending.single.complete(playback);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(RawImage));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Share'));
        await tester.pumpAndSettle();
        final clipboard = <MethodCall>[];
        final browser = <MethodCall>[];
        const launcher = MethodChannel('plugins.flutter.io/url_launcher');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          launcher,
          (call) async {
            browser.add(call);
            return true;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            launcher,
            null,
          ),
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            clipboard.add(call);
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        switch (invalidate) {
          case 'revoke':
            await preferences.gifPlaybackEnabled.set(false);
            await preferences.gifPlaybackEnabled.set(true);
          case 'store ABA':
            final old = Preference.preferences;
            Preference.preferences = null;
            Preference.preferences = old;
          case 'content':
            contents.value = card(loader, value: message(id: 'other'));
          case 'identity':
            contents.value = card(
              loader,
              key: const ValueKey(('other-client', 'room', 'event')),
            );
          case 'dispose':
            contents.value = const SizedBox();
        }
        await tester.pumpAndSettle();
        final focused = find.descendant(
          of: find.byType(Lightbox),
          matching: find.byType(RawImage),
        );
        expect(focused, findsNothing);
        expect(find.text('GIF playback unavailable'), findsOneWidget);
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
        expect(
          clipboard.where((c) => c.method == 'Clipboard.setData'),
          isEmpty,
        );
        expect(browser, isEmpty);
        expect(find.byTooltip('Share'), findsNothing);
        expect(playback.firstFrame.image.debugDisposed, isTrue);
        await tester.tap(find.byTooltip('Close'));
        await tester.pumpAndSettle();
        expect(find.byType(Lightbox), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        contents.dispose();
      });
    }
  }
  for (final throws in [false, true]) {
    testWidgets(
      'external browser failure is sanitized and never retries GIF loading, throws=$throws',
      (tester) async {
        await preferences.gifPlaybackEnabled.set(true);
        final playback = await decoded(tester);
        final loader = _Loader()..pending.complete(playback);
        const launcher = MethodChannel('plugins.flutter.io/url_launcher');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          launcher,
          (_) async {
            if (throws)
              throw PlatformException(code: 'synthetic-private-failure');
            return false;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            launcher,
            null,
          ),
        );
        await tester.pumpWidget(shell(card(loader)));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(RawImage));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Share'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Open link in browser'));
        await tester.pumpAndSettle();
        expect(find.text('Link action unavailable'), findsOneWidget);
        expect(find.textContaining('synthetic-private-failure'), findsNothing);
        expect(loader.calls, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets(
    'focused GIF follows the existing codec without restarting playback',
    (tester) async {
      await preferences.gifPlaybackEnabled.set(true);
      final playback = await decoded(tester);
      final next = await decoded(tester);
      next.codec.dispose();
      final codec = _PendingCodec(playback.codec);
      final loader = _Loader()
        ..pending.complete(KlipyPlayback(codec, playback.firstFrame));
      await tester.pumpWidget(shell(card(loader)));
      await tester.pump(const Duration(milliseconds: 21));
      expect(codec.calls, 1);
      await tester.tap(find.byType(RawImage));
      await tester.pumpAndSettle();
      expect(codec.calls, 1);
      expect(loader.calls, 1);
      codec.pending.complete(next.firstFrame);
      await tester.pump();
      await tester.pump();
      final focused = find.descendant(
        of: find.byType(Lightbox),
        matching: find.byType(RawImage),
      );
      expect(
        tester.widget<RawImage>(focused).image,
        same(next.firstFrame.image),
      );
      await preferences.gifPlaybackEnabled.set(false);
      await tester.pumpAndSettle();
      expect(focused, findsNothing);
      expect(codec.disposed, isTrue);
      expect(next.firstFrame.image.debugDisposed, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'keyboard opens focused GIF and reduced motion does not decode another frame',
    (tester) async {
      await preferences.gifPlaybackEnabled.set(true);
      final playback = await decoded(tester);
      final codec = _PendingCodec(playback.codec);
      final loader = _Loader()
        ..pending.complete(KlipyPlayback(codec, playback.firstFrame));
      await tester.pumpWidget(shell(card(loader), reduced: true));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(Lightbox), findsOneWidget);
      expect(codec.calls, 0);
      expect(loader.calls, 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(Lightbox), findsNothing);
      await tester.pumpWidget(const SizedBox());
      expect(codec.disposed, isTrue);
    },
  );
  testWidgets(
    'focused GIF fits a narrow scaled view and system Back dismisses',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(390, 844));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await preferences.gifPlaybackEnabled.set(true);
      final playback = await decoded(tester);
      final loader = _Loader()..pending.complete(playback);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: Scaffold(body: card(loader)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(RawImage));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Share'));
      await tester.pumpAndSettle();
      expect(find.text('Open link in browser'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(Lightbox), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'off means plain link, not manual card; search/legacy autoLoad cannot opt receiver in',
    (tester) async {
      await preferences.gifSearchEnabled.set(true);
      await GifApiKeyStore.setDirectSearchConsent(true);
      final loader = _Loader();
      await tester.pumpWidget(shell(card(loader, autoLoad: true)));
      await tester.pump();
      expect(loader.calls, 0);
      expect(find.byType(RawImage), findsNothing);
      expect(find.byType(TextButton), findsNothing);
      expect(find.text('GIF from KLIPY'), findsNothing);
      final text = tester.widget<SelectableText>(find.byType(SelectableText));
      expect(text.textSpan!.toPlainText(), message().mediaUrl);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'only playback consent enables receiver; equivalent refresh preserves completed frame',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await preferences.gifSearchEnabled.set(false);
      final playback = await decoded(tester), loader = _Loader();
      await tester.pumpWidget(shell(card(loader)));
      await tester.pump();
      expect(loader.calls, 0);
      await preferences.gifPlaybackEnabled.set(true);
      await tester.pump();
      expect(loader.calls, 1);
      loader.pending.complete(playback);
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      expect(
        tester.getSemantics(find.byType(RawImage)),
        matchesSemantics(
          label: 'Open GIF in focused view\nKLIPY GIF',
          isImage: true,
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          hasSelectedState: true,
          hasTapAction: true,
        ),
      );
      semantics.dispose();
      await tester.pumpWidget(shell(card(loader, value: message())));
      await tester.pump();
      expect(loader.calls, 1);
      expect(playback.firstFrame.image.debugDisposed, isFalse);
      await preferences.gifPlaybackEnabled.set(false);
      await tester.pumpAndSettle();
      expect(find.byType(RawImage), findsNothing);
      expect(playback.firstFrame.image.debugDisposed, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'revocation discards pending fetch/decode even after consent is re-enabled',
    (tester) async {
      await preferences.gifPlaybackEnabled.set(true);
      final loader = _QueueLoader();
      final old = await decoded(tester), fresh = await decoded(tester);
      await tester.pumpWidget(shell(card(loader)));
      await tester.pump();
      await preferences.gifPlaybackEnabled.set(false);
      await tester.pumpAndSettle();
      await preferences.gifPlaybackEnabled.set(true);
      await tester.pumpAndSettle();
      expect(loader.pending.length, 2);
      loader.pending[0].complete(old);
      await tester.pump();
      expect(old.firstFrame.image.debugDisposed, isTrue);
      expect(find.byType(RawImage), findsNothing);
      loader.pending[1].complete(fresh);
      await tester.pumpAndSettle();
      expect(find.byType(RawImage), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      expect(fresh.firstFrame.image.debugDisposed, isTrue);
    },
  );
  for (final pending in [false, true]) {
    testWidgets(
      'store ABA permanently fences held timeline state, pending=$pending',
      (tester) async {
        await preferences.gifPlaybackEnabled.set(true);
        final a = Preference.preferences;
        final loader = _Loader(), playback = await decoded(tester);
        await tester.pumpWidget(shell(card(loader)));
        await tester.pump();
        if (!pending) {
          loader.pending.complete(playback);
          await tester.pump();
        }
        Preference.preferences = null;
        if (!pending)
          expect(
            playback.firstFrame.image.debugDisposed,
            isTrue,
            reason: 'synchronous store notification',
          );
        Preference.preferences = a;
        if (pending) loader.pending.complete(playback);
        await tester.pump();
        expect(find.byType(RawImage), findsNothing);
        expect(playback.firstFrame.image.debugDisposed, isTrue);
        await preferences.gifPlaybackEnabled.set(true);
        await tester.pump();
        expect(loader.calls, 1);
        expect(find.byType(RawImage), findsNothing);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  for (final nextIdentity in [
    const ValueKey(('other-client', 'room', 'event')),
    const ValueKey(('actual-client-instance', 'other-room', 'event')),
    const ValueKey(('actual-client-instance', 'room', 'other-event')),
  ]) {
    testWidgets('changed context $nextIdentity discards old pending playback', (
      tester,
    ) async {
      await preferences.gifPlaybackEnabled.set(true);
      final old = _Loader(), next = _Loader(), playback = await decoded(tester);
      await tester.pumpWidget(shell(card(old)));
      await tester.pump();
      await tester.pumpWidget(shell(card(next, key: nextIdentity)));
      await tester.pump();
      old.pending.complete(playback);
      await tester.pump();
      expect(playback.firstFrame.image.debugDisposed, isTrue);
      expect(find.byType(RawImage), findsNothing);
      expect(next.calls, 1);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets(
    'changed content invalidates pending playback even with the same event identity',
    (tester) async {
      await preferences.gifPlaybackEnabled.set(true);
      final loader = _QueueLoader(), playback = await decoded(tester);
      await tester.pumpWidget(shell(card(loader)));
      await tester.pump();
      await tester.pumpWidget(shell(card(loader, value: message(id: 'two'))));
      await tester.pump();
      loader.pending.first.complete(playback);
      await tester.pump();
      expect(playback.firstFrame.image.debugDisposed, isTrue);
      expect(find.byType(RawImage), findsNothing);
      expect(loader.pending.length, 2);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('unkeyed timeline or invalid envelope never loads', (
    tester,
  ) async {
    await preferences.gifPlaybackEnabled.set(true);
    final loader = _Loader();
    await tester.pumpWidget(shell(card(loader, key: null)));
    await tester.pump();
    expect(loader.calls, 0);
    await tester.pumpWidget(
      shell(
        KlipyMessageCard(
          key: identity,
          timeline: true,
          message: null,
          loader: loader,
        ),
      ),
    );
    await tester.pump();
    expect(loader.calls, 0);
    expect(find.text('Unsupported KLIPY message'), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'reduced motion pauses frames; revocation owns in-flight frame until completion',
    (tester) async {
      await preferences.gifPlaybackEnabled.set(true);
      final playback = await decoded(tester);
      final lateFrame = (await tester.runAsync(playback.codec.getNextFrame))!;
      final codec = _PendingCodec(playback.codec);
      final loader = _Loader()
        ..pending.complete(KlipyPlayback(codec, playback.firstFrame));
      await tester.pumpWidget(shell(card(loader), reduced: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(codec.calls, 0);
      await tester.pumpWidget(shell(card(loader)));
      await tester.pump(const Duration(milliseconds: 21));
      expect(codec.calls, 1);
      await preferences.gifPlaybackEnabled.set(false);
      await tester.pumpAndSettle();
      expect(codec.disposed, isFalse);
      expect(find.byType(RawImage), findsNothing);
      codec.pending.complete(lateFrame);
      await tester.pump();
      expect(codec.disposed, isTrue);
      expect(lateFrame.image.debugDisposed, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('picker auto previews stay separate from receiver consent', (
    tester,
  ) async {
    final loader = _Loader();
    await tester.pumpWidget(
      shell(
        KlipyMessageCard(
          key: identity,
          message: message(),
          autoLoad: true,
          loader: loader,
        ),
      ),
    );
    await tester.pump();
    expect(loader.calls, 1);
    await preferences.gifPlaybackEnabled.set(true);
    await tester.pump();
    expect(loader.calls, 1);
    await preferences.gifPlaybackEnabled.set(false);
    await tester.pump();
    expect(loader.calls, 1);
    loader.pending.complete(await decoded(tester));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(find.byType(RawImage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
    'pause-animated-media preference keeps consented timeline at its first frame',
    (tester) async {
      await preferences.gifPlaybackEnabled.set(true);
      await preferences.accessibilityPauseAnimatedMedia.set('on');
      final playback = await decoded(tester);
      final codec = _PendingCodec(playback.codec);
      final loader = _Loader()
        ..pending.complete(KlipyPlayback(codec, playback.firstFrame));
      await tester.pumpWidget(shell(card(loader)));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(codec.calls, 0);
      expect(find.byType(RawImage), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      expect(codec.disposed, isTrue);
    },
  );
  testWidgets(
    'failed receiver autoplay falls back to plain link without manual QA controls or leaked errors',
    (tester) async {
      await preferences.gifPlaybackEnabled.set(true);
      final loader = _Loader();
      await tester.pumpWidget(shell(card(loader)));
      await tester.pump();
      loader.pending.completeError(StateError('synthetic-private-error'));
      await tester.pumpAndSettle();
      expect(find.byType(RawImage), findsNothing);
      expect(find.byType(TextButton), findsNothing);
      expect(find.byType(SelectableText), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

class _Loader extends KlipyMediaLoader {
  final pending = Completer<KlipyPlayback>();
  int calls = 0;
  @override
  bool get supported => true;
  @override
  Future<KlipyPlayback> load(
    KlipyMessage message, {
    bool Function()? isCurrent,
  }) {
    calls++;
    return pending.future;
  }
}

class _QueueLoader extends KlipyMediaLoader {
  final pending = <Completer<KlipyPlayback>>[];
  @override
  bool get supported => true;
  @override
  Future<KlipyPlayback> load(
    KlipyMessage message, {
    bool Function()? isCurrent,
  }) {
    final gate = Completer<KlipyPlayback>();
    pending.add(gate);
    return gate.future;
  }
}

class _PendingCodec implements ui.Codec {
  final ui.Codec delegate;
  final pending = Completer<ui.FrameInfo>();
  int calls = 0;
  bool disposed = false;
  _PendingCodec(this.delegate);
  @override
  int get frameCount => 2;
  @override
  int get repetitionCount => 0;
  @override
  Future<ui.FrameInfo> getNextFrame() {
    calls++;
    return pending.future;
  }

  @override
  void dispose() {
    disposed = true;
    delegate.dispose();
  }
}
