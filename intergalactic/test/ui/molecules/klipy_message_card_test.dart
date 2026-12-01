import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/klipy_media_loader.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';
import 'package:intergalactic/ui/molecules/klipy_message_card.dart';
import 'package:intergalactic/config/app_globals.dart';
import 'package:shared_preferences/shared_preferences.dart';

KlipyMessage message() => KlipyMessage.fromResult({
  'id': 'public',
  'title': 'https://untrusted.example/title',
  'media_formats': {
    'gif': {
      'url': 'https://static.klipy.com/public.gif',
      'dims': [1, 1],
    },
  },
}, format: 'gif');
Widget shell(Widget child, {double scale = 1}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(textScaler: TextScaler.linear(scale)),
    child: Scaffold(
      body: SingleChildScrollView(child: SizedBox(width: 260, child: child)),
    ),
  ),
);

void main() {
  const identity = ValueKey(('account', '!room:example.test', r'$event'));
  Future<KlipyPlayback> decoded(WidgetTester tester) async =>
      (await tester.runAsync(
        () => KlipyMediaLoader(
          fetch: (_) async => base64Decode(
            'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
          ),
        ).load(message()),
      ))!;

  testWidgets(
    'multiple timeline GIFs resolve without moving a scrolled viewport',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await preferences.init();
      await preferences.gifPlaybackEnabled.set(true);
      final playback = <KlipyPlayback>[
        await decoded(tester),
        await decoded(tester),
        await decoded(tester),
      ];
      final loaders = List.generate(3, (_) => _GatedLoader());
      final controller = ScrollController();
      final center = GlobalKey();
      final marker = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 400,
              child: CustomScrollView(
                controller: controller,
                reverse: true,
                center: center,
                slivers: [
                  SliverToBoxAdapter(
                    child: Column(
                      children: [
                        for (var i = 0; i < 3; i++)
                          KlipyMessageCard(
                            key: ValueKey('gif-$i'),
                            message: message(),
                            timeline: true,
                            loader: loaders[i],
                          ),
                        SizedBox(key: marker, height: 80),
                      ],
                    ),
                  ),
                  SliverToBoxAdapter(
                    key: center,
                    child: const SizedBox(height: 500),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      controller.jumpTo(-100);
      await tester.pump();
      final offset = controller.offset;
      final markerY = tester.getTopLeft(find.byKey(marker)).dy;
      expect(offset, isNot(0));
      for (final i in [2, 0, 1]) {
        loaders[i].pending.complete(playback[i]);
        await tester.pumpAndSettle();
        expect(controller.offset, closeTo(offset, 0.01));
        expect(
          tester.getTopLeft(find.byKey(marker)).dy,
          closeTo(markerY, 0.01),
        );
      }
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );

  testWidgets(
    'timeline GIF retains its layout height as the first frame loads',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await preferences.init();
      final playback = await decoded(tester);
      final loader = _GatedLoader();
      await tester.pumpWidget(
        shell(
          KlipyMessageCard(
            key: identity,
            message: message(),
            loader: loader,
            timeline: true,
            allowManualLoad: true,
          ),
        ),
      );
      await tester.tap(find.text('Load once from KLIPY'));
      await tester.pump();
      final loadingHeight = tester.getSize(find.byKey(identity)).height;
      loader.pending.complete(playback);
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byKey(identity)).height, loadingHeight);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'independent equivalent reparse preserves completed playback for the same event',
    (tester) async {
      final playback = await decoded(tester);
      final loader = _FixedLoader(playback);
      await tester.pumpWidget(
        shell(
          KlipyMessageCard(key: identity, message: message(), loader: loader),
        ),
      );
      await tester.tap(find.text('Load once from KLIPY'));
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      await tester.pumpWidget(
        shell(
          KlipyMessageCard(key: identity, message: message(), loader: loader),
        ),
      );
      expect(find.byType(RawImage), findsOneWidget);
      expect(playback.firstFrame.image.debugDisposed, isFalse);
      expect(find.text('Load once from KLIPY'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      expect(playback.firstFrame.image.debugDisposed, isTrue);
    },
  );

  testWidgets(
    'independent equivalent reparse preserves pending load for the same event',
    (tester) async {
      final playback = await decoded(tester);
      final loader = _GatedLoader();
      await tester.pumpWidget(
        shell(
          KlipyMessageCard(key: identity, message: message(), loader: loader),
        ),
      );
      await tester.tap(find.text('Load once from KLIPY'));
      await tester.pump();
      await tester.pumpWidget(
        shell(
          KlipyMessageCard(key: identity, message: message(), loader: loader),
        ),
      );
      expect(find.text('Loading GIF from provider…'), findsOneWidget);
      loader.pending.complete(playback);
      await tester.pumpAndSettle();
      expect(find.byType(RawImage), findsOneWidget);
      expect(loader.calls, 1);
      expect(playback.firstFrame.image.debugDisposed, isFalse);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'distinct account room or event using the same URL requires fresh consent',
    (tester) async {
      for (final other in [
        const ValueKey(('other-account', '!room:example.test', r'$event')),
        const ValueKey(('account', '!other:example.test', r'$event')),
        const ValueKey(('account', '!room:example.test', r'$other-event')),
      ]) {
        final playback = await decoded(tester);
        final loader = _FixedLoader(playback);
        await tester.pumpWidget(
          shell(
            KlipyMessageCard(key: identity, message: message(), loader: loader),
          ),
        );
        await tester.tap(find.text('Load once from KLIPY'));
        await tester.pump();
        await tester.pumpWidget(
          shell(
            KlipyMessageCard(key: other, message: message(), loader: loader),
          ),
        );
        expect(find.byType(RawImage), findsNothing);
        expect(find.text('Load once from KLIPY'), findsOneWidget);
        expect(playback.firstFrame.image.debugDisposed, isTrue);
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  testWidgets(
    'changed or invalid content and loader changes invalidate pending results',
    (tester) async {
      for (final change in ['content', 'invalid', 'loader']) {
        final playback = await decoded(tester);
        final loader = _GatedLoader();
        await tester.pumpWidget(
          shell(
            KlipyMessageCard(key: identity, message: message(), loader: loader),
          ),
        );
        await tester.tap(find.text('Load once from KLIPY'));
        await tester.pump();
        final content = message().toContent();
        (content[KlipyMessage.namespace] as Map)['title'] =
            'Changed attribution, same URL';
        final replacement = change == 'invalid'
            ? null
            : change == 'content'
            ? KlipyEnvelope.read(content).message
            : message();
        await tester.pumpWidget(
          shell(
            KlipyMessageCard(
              key: identity,
              message: replacement,
              loader: change == 'loader' ? _GatedLoader() : loader,
            ),
          ),
        );
        loader.pending.complete(playback);
        await tester.pumpAndSettle();
        expect(find.byType(RawImage), findsNothing);
        expect(playback.firstFrame.image.debugDisposed, isTrue);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  testWidgets(
    'changed or invalid content and loader changes dispose completed playback',
    (tester) async {
      for (final change in ['content', 'invalid', 'loader']) {
        final playback = await decoded(tester);
        final loader = _FixedLoader(playback);
        await tester.pumpWidget(
          shell(
            KlipyMessageCard(key: identity, message: message(), loader: loader),
          ),
        );
        await tester.tap(find.text('Load once from KLIPY'));
        await tester.pumpAndSettle();
        expect(find.byType(RawImage), findsOneWidget);
        final content = message().toContent();
        (content[KlipyMessage.namespace] as Map)['title'] =
            'Changed attribution, same URL';
        await tester.pumpWidget(
          shell(
            KlipyMessageCard(
              key: identity,
              message: change == 'invalid'
                  ? null
                  : change == 'content'
                  ? KlipyEnvelope.read(content).message
                  : message(),
              loader: change == 'loader' ? _GatedLoader() : loader,
            ),
          ),
        );
        expect(find.byType(RawImage), findsNothing);
        expect(playback.firstFrame.image.debugDisposed, isTrue);
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  testWidgets(
    'distinct event discards late pending result despite an identical provider URL',
    (tester) async {
      final playback = await decoded(tester);
      final loader = _GatedLoader();
      await tester.pumpWidget(
        shell(
          KlipyMessageCard(key: identity, message: message(), loader: loader),
        ),
      );
      await tester.tap(find.text('Load once from KLIPY'));
      await tester.pump();
      await tester.pumpWidget(
        shell(
          KlipyMessageCard(
            key: const ValueKey(('account', '!room:example.test', r'$other')),
            message: message(),
            loader: loader,
          ),
        ),
      );
      loader.pending.complete(playback);
      await tester.pumpAndSettle();
      expect(find.byType(RawImage), findsNothing);
      expect(find.text('Load once from KLIPY'), findsOneWidget);
      expect(playback.firstFrame.image.debugDisposed, isTrue);
      expect(loader.calls, 1);
    },
  );

  testWidgets(
    'invalid replacement waits for an old decode and discards its late frame',
    (tester) async {
      final playback = await decoded(tester);
      final late = (await tester.runAsync(playback.codec.getNextFrame))!;
      final codec = _PendingCodec(playback.codec);
      final loader = _FixedLoader(KlipyPlayback(codec, playback.firstFrame));
      await tester.pumpWidget(
        shell(
          KlipyMessageCard(key: identity, message: message(), loader: loader),
        ),
      );
      await tester.tap(find.text('Load once from KLIPY'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 21));
      expect(codec.calls, 1);
      await tester.pumpWidget(
        shell(KlipyMessageCard(key: identity, loader: loader)),
      );
      expect(codec.disposed, isFalse);
      expect(playback.firstFrame.image.debugDisposed, isTrue);
      codec.pending.complete(late);
      await tester.pumpAndSettle();
      expect(codec.disposed, isTrue);
      expect(late.image.debugDisposed, isTrue);
      expect(find.text('Unsupported KLIPY message'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'recipient does not contact provider until deliberate load once',
    (tester) async {
      var calls = 0;
      final loader = KlipyMediaLoader(
        fetch: (_) async {
          calls++;
          throw Exception('synthetic');
        },
      );
      await tester.pumpWidget(
        shell(KlipyMessageCard(message: message(), loader: loader), scale: 2),
      );
      await tester.pump();
      expect(calls, 0);
      expect(find.byType(RawImage), findsNothing);
      expect(find.text('Load once from KLIPY'), findsOneWidget);
      await tester.ensureVisible(find.text('Load once from KLIPY'));
      await tester.tap(find.text('Load once from KLIPY'));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.text('Retry provider playback'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'invalid envelope renders sanitized plain text without links or controls',
    (tester) async {
      await tester.pumpWidget(shell(const KlipyMessageCard()));
      expect(find.text('Unsupported KLIPY message'), findsOneWidget);
      expect(find.byType(SelectableText), findsNothing);
      expect(find.byType(TextButton), findsNothing);
      expect(find.byType(Image), findsNothing);
    },
  );
  testWidgets(
    'late provider failure after disposal never reaches framework diagnostics',
    (tester) async {
      final gate = Completer<Uint8List>();
      await tester.pumpWidget(
        shell(
          KlipyMessageCard(
            message: message(),
            loader: KlipyMediaLoader(fetch: (_) => gate.future),
          ),
        ),
      );
      await tester.tap(find.text('Load once from KLIPY'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      gate.completeError(Exception('private URL must not escape'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'disposal waits for an in-flight frame then discards the late image and codec',
    (tester) async {
      final playback = (await tester.runAsync(
        () => KlipyMediaLoader(
          fetch: (_) async => base64Decode(
            'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
          ),
        ).load(message()),
      ))!;
      final late = (await tester.runAsync(playback.codec.getNextFrame))!;
      final codec = _PendingCodec(playback.codec);
      await tester.pumpWidget(
        shell(
          Offstage(
            child: KlipyMessageCard(
              message: message(),
              autoLoad: true,
              loader: _FixedLoader(KlipyPlayback(codec, playback.firstFrame)),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 21));
      expect(codec.calls, 1);
      await tester.pumpWidget(const SizedBox());
      expect(
        codec.disposed,
        isFalse,
        reason: 'pending decode still owns the codec',
      );
      codec.pending.complete(late);
      await tester.pump();
      expect(codec.disposed, isTrue);
      expect(late.image.debugDisposed, isTrue);
      expect(playback.firstFrame.image.debugDisposed, isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}

class _FixedLoader extends KlipyMediaLoader {
  final KlipyPlayback playback;
  _FixedLoader(this.playback);
  @override
  bool get supported => true;
  @override
  Future<KlipyPlayback> load(
    KlipyMessage message, {
    bool Function()? isCurrent,
  }) async => playback;
}

class _GatedLoader extends KlipyMediaLoader {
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

class _PendingCodec implements ui.Codec {
  final ui.Codec delegate;
  final pending = Completer<ui.FrameInfo>();
  bool disposed = false;
  int calls = 0;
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
