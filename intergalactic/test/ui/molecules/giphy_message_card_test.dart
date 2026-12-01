import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/giphy_message.dart';
import 'package:intergalactic/client/components/gif/giphy_v1_client.dart';
import 'package:intergalactic/client/components/gif/gif_search_result.dart';
import 'package:intergalactic/client/components/gif/klipy_media_loader.dart';
import 'package:intergalactic/client/optional_services/optional_service_operation.dart';
import 'package:intergalactic/ui/molecules/gif_picker.dart';
import 'package:intergalactic/ui/molecules/giphy_message_card.dart';

Uint8List gifBytes() =>
    base64Decode('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7');
GiphyMessage message([String id = 'A']) => GiphyMessage.create(
  id: id,
  canonicalLink: 'https://giphy.com/gifs/greeting-$id',
);

Future<GiphyResult> result(
  List<Uri> calls, {
  bool Function()? current,
  GiphyRequest? report,
  String id = 'A',
  bool distinctRenditions = false,
}) async {
  final client = GiphyV1Client(
    credential: 'synthetic-giphy-key',
    registrationId: 'AAAAAAAAAAAAAAAAAAAAAA',
    isCurrent: current ?? () => true,
    request: (uri) async {
      calls.add(uri);
      if (uri.host != 'api.giphy.com') {
        return report != null ? report(uri) : const GiphyReply(200, null);
      }
      final rendition = {
        'url':
            'https://media1.giphy.com/media/$id/200.gif?cid=opaque%3Dsource&rid=giphy.gif&ct=g',
        'width': '1',
        'height': '1',
        'size': '${gifBytes().length}',
      };
      return GiphyReply(200, {
        'data': {
          'type': 'gif',
          'id': id,
          'url': message(id).canonicalLink,
          'images': {
            'fixed_width_small': distinctRenditions
                ? {
                    ...rendition,
                    'url':
                        'https://media1.giphy.com/media/$id/preview.gif?cid=opaque%3Dsource&rid=giphy.gif&ct=g',
                  }
                : rendition,
            'fixed_width': rendition,
          },
          'analytics': {
            for (final action in {
              'onload': 'SEEN',
              'onclick': 'CLICK',
              'onsent': 'SENT',
            }.entries)
              action.key: {
                'url':
                    'https://giphy-analytics.giphy.com/v2/pingback_simple?analytics_response_payload=opaque&action_type=${action.value}',
              },
          },
        },
      });
    },
  );
  final selected = await client.resolve(message(id));
  calls.clear();
  return selected;
}

Widget shell(Widget child) => MaterialApp(
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(width: 280, child: SingleChildScrollView(child: child)),
    ),
  ),
);

Future<KlipyPlayback> decoded(
  WidgetTester tester,
  GiphyResult selected,
) async => (await tester.runAsync(
  () => KlipyMediaLoader().loadGiphy(
    selected.media,
    fetch: (_) async => gifBytes(),
    isCurrent: () => true,
  ),
))!;

void main() {
  const identity = ValueKey(('account', '!room:example.test', r'$event'));
  const binding = 'account-session-provider-consent-1';

  testWidgets(
    'visible picker previews wait for account capacity and all paint without retry',
    (tester) async {
      final admission = OptionalServiceAdmission();
      final held = Completer<Uint8List>();
      final started = <String>[];
      final selected = [
        for (final id in ['A', 'B', 'C'])
          await result([], id: id, distinctRenditions: true),
      ];
      final loader = _FetchingLoader([
        for (final item in selected) await decoded(tester, item),
      ]);
      final items = [
        for (final item in selected)
          GifSearchResult(
            Uri.parse(item.preview.mediaUrl),
            Uri.parse(item.media.mediaUrl),
            1,
            1,
            'image/gif',
            giphyResult: item,
            isCurrent: () => true,
            scopedMediaFetch: (uri, current) async {
              final bytes = await admission.runGifMediaDeferred<Uint8List>(
                'picker',
                isCurrent: current,
                work: (_) {
                  started.add(uri);
                  return started.length == 1
                      ? held.future
                      : Future.value(gifBytes());
                },
              );
              if (bytes == null) throw StateError('unavailable');
              return bytes;
            },
          ),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 700,
              height: 550,
              child: GifPicker(
                showSearchBar: false,
                search: (_) async => items,
                previewLoader: loader,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(started, hasLength(1));
      expect(admission.pendingGifMediaCount, 2);
      held.complete(gifBytes());
      await tester.pumpAndSettle();
      expect(started, [for (final item in selected) item.preview.mediaUrl]);
      expect(find.byType(RawImage), findsNWidgets(3));
      expect(find.text('Retry provider playback'), findsNothing);
      expect(loader.renditions, [
        for (final item in selected) item.preview.mediaUrl,
      ]);
      expect(
        items.map((item) => item.giphyResult!.media.mediaUrl),
        selected.map((item) => item.media.mediaUrl),
      );
      await tester.pumpWidget(const SizedBox());
      await admission.whenDrained;
      admission.shutdown();
    },
  );

  testWidgets(
    'timeline still fetches playback rendition while preview-only tile fetches preview',
    (tester) async {
      final selected = await result([], distinctRenditions: true);
      for (final previewOnly in [false, true]) {
        final loader = _FetchingLoader([await decoded(tester, selected)]);
        final fetched = <String>[];
        await tester.pumpWidget(
          shell(
            GiphyMessageCard(
              key: ValueKey(previewOnly),
              message: message(),
              autoLoad: true,
              previewOnly: previewOnly,
              loader: loader,
              isCurrent: () => true,
              resolve: (_, {required manualConsent}) async => selected,
              fetch: (uri) async {
                fetched.add(uri);
                return gifBytes();
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(fetched, [
          previewOnly ? selected.preview.mediaUrl : selected.media.mediaUrl,
        ]);
        expect(find.byType(RawImage), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  testWidgets('removed picker cards cannot dispatch their queued fetches', (
    tester,
  ) async {
    final admission = OptionalServiceAdmission();
    final held = Completer<int>();
    final active = admission.runGifMedia<int>(
      'account',
      isCurrent: () => true,
      work: (_) => held.future,
    );
    final selected = await result([], distinctRenditions: true);
    final loader = _FetchingLoader([await decoded(tester, selected)]);
    var dispatched = false;
    await tester.pumpWidget(
      shell(
        GiphyMessageCard(
          key: identity,
          message: message(),
          autoLoad: true,
          loader: loader,
          isCurrent: () => true,
          resolve: (_, {required manualConsent}) async => selected,
          fetch: (_) async => throw StateError('unscoped fetch must not run'),
          scopedFetch: (uri, current) async {
            final bytes = await admission.runGifMediaDeferred<Uint8List>(
              'account',
              isCurrent: current,
              work: (_) async {
                dispatched = true;
                return gifBytes();
              },
            );
            if (bytes == null) throw StateError('retired');
            return bytes;
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(admission.pendingGifMediaCount, 1);
    await tester.pumpWidget(const SizedBox());
    held.complete(1);
    await active.result;
    await tester.pump();
    await admission.whenDrained;
    expect(dispatched, isFalse);
    expect(admission.pendingGifMediaCount, 0);
    admission.shutdown();
  });

  testWidgets(
    'construction is offline and absent recipient setup stays truthful',
    (tester) async {
      var resolves = 0, fetches = 0, setups = 0;
      bool? manual;
      await tester.pumpWidget(
        shell(
          GiphyMessageCard(
            key: identity,
            message: message(),
            isCurrent: () => true,
            resolve: (_, {required manualConsent}) async {
              resolves++;
              manual = manualConsent;
              return null;
            },
            fetch: (_) async {
              fetches++;
              return gifBytes();
            },
            onSetup: () {
              setups++;
            },
          ),
        ),
      );
      await tester.pump();
      expect(resolves, 0);
      expect(fetches, 0);
      expect(find.text('Load once from GIPHY'), findsOneWidget);
      await tester.tap(find.text('Load once from GIPHY'));
      await tester.pump();
      expect(resolves, 1);
      expect(manual, isTrue);
      expect(fetches, 0);
      expect(
        find.text(
          'Set up GIPHY to play this GIF here. The link remains available.',
        ),
        findsOneWidget,
      );
      expect(find.text(message().canonicalLink), findsOneWidget);
      await tester.tap(find.text('Set up GIPHY'));
      expect(setups, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'manual resolved playback reports only after actual painting and once across rebuild',
    (tester) async {
      final calls = <Uri>[];
      final selected = await result(calls);
      final playback = await decoded(tester, selected);
      final codec = _TrackedCodec(playback.codec);
      final loader = _FixedLoader(KlipyPlayback(codec, playback.firstFrame));
      var manual = false;
      Future<GiphyResult?> resolve(
        GiphyMessage _, {
        required bool manualConsent,
      }) async {
        manual = manualConsent;
        return selected;
      }

      Future<Uint8List> fetch(String _) async => gifBytes();
      Widget card() => GiphyMessageCard(
        key: identity,
        binding: binding,
        message: message(),
        resolve: resolve,
        fetch: fetch,
        isCurrent: () => true,
        loader: loader,
      );
      await tester.pumpWidget(shell(card()));
      expect(calls, isEmpty);
      await tester.tap(find.text('Load once from GIPHY'));
      await tester.pump();
      await tester.pump();
      expect(manual, isTrue);
      expect(find.byType(RawImage), findsOneWidget);
      expect(
        calls.where((uri) => uri.queryParameters['action_type'] == 'SEEN'),
        hasLength(1),
      );
      await tester.pumpWidget(shell(card()));
      await tester.pump();
      expect(loader.calls, 1);
      expect(calls, hasLength(1));
      await tester.pumpWidget(const SizedBox());
      expect(codec.disposed, isTrue);
      expect(playback.firstFrame.image.debugDisposed, isTrue);
    },
  );

  testWidgets('offstage autoplay never resolves or reports', (tester) async {
    var resolves = 0;
    await tester.pumpWidget(
      shell(
        Offstage(
          child: GiphyMessageCard(
            key: identity,
            message: message(),
            autoLoad: true,
            isCurrent: () => true,
            resolve: (_, {required manualConsent}) async {
              resolves++;
              return null;
            },
            fetch: (_) async => gifBytes(),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(resolves, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('decoded offstage asset reports only when visible later', (
    tester,
  ) async {
    final calls = <Uri>[];
    final selected = await result(calls);
    final playback = await decoded(tester, selected);
    final loader = _GatedLoader();
    Widget card(bool hidden) => shell(
      Offstage(
        offstage: hidden,
        child: GiphyMessageCard(
          key: identity,
          binding: binding,
          message: message(),
          autoLoad: true,
          loader: loader,
          isCurrent: () => true,
          resolve: (_, {required manualConsent}) async => selected,
          fetch: (_) async => gifBytes(),
        ),
      ),
    );
    await tester.pumpWidget(card(false));
    await tester.pump();
    expect(loader.calls, 1);
    await tester.pumpWidget(card(true));
    loader.pending.complete(playback);
    await tester.pump();
    await tester.pump();
    expect(calls, isEmpty);
    await tester.pumpWidget(card(false));
    await tester.pump();
    expect(
      calls.where((uri) => uri.queryParameters['action_type'] == 'SEEN'),
      hasLength(1),
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('card header visibility is not asset visibility', (tester) async {
    final calls = <Uri>[];
    final selected = await result(calls);
    final playback = await decoded(tester, selected);
    final loader = _FixedLoader(playback);
    final scroll = ScrollController();
    await tester.pumpWidget(
      shell(
        SizedBox(
          height: 80,
          child: SingleChildScrollView(
            controller: scroll,
            child: GiphyMessageCard(
              key: identity,
              binding: binding,
              message: message(),
              autoLoad: true,
              loader: loader,
              isCurrent: () => true,
              resolve: (_, {required manualConsent}) async => selected,
              fetch: (_) async => gifBytes(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.byType(RawImage), findsOneWidget);
    expect(calls, isEmpty);
    scroll.jumpTo(120);
    await tester.pump();
    await tester.pump();
    expect(
      calls.where((uri) => uri.queryParameters['action_type'] == 'SEEN'),
      hasLength(1),
    );
    await tester.pumpWidget(const SizedBox());
    scroll.dispose();
  });

  testWidgets('revocation after held resolution cannot start media', (
    tester,
  ) async {
    final calls = <Uri>[];
    var current = true;
    final selected = await result(calls, current: () => current);
    final pending = Completer<GiphyResult?>();
    final changes = ChangeNotifier();
    var fetches = 0;
    await tester.pumpWidget(
      shell(
        GiphyMessageCard(
          key: identity,
          message: message(),
          changes: changes,
          isCurrent: () => current,
          resolve: (_, {required manualConsent}) => pending.future,
          fetch: (_) async {
            fetches++;
            return gifBytes();
          },
        ),
      ),
    );
    await tester.tap(find.text('Load once from GIPHY'));
    await tester.pump();
    current = false;
    changes.notifyListeners();
    pending.complete(selected);
    await tester.pump();
    expect(fetches, 0);
    expect(calls, isEmpty);
    expect(find.byType(RawImage), findsNothing);
    await tester.pumpWidget(const SizedBox());
    changes.dispose();
  });

  testWidgets(
    'late decoder settlement after disposal releases image and codec',
    (tester) async {
      final calls = <Uri>[];
      final selected = await result(calls);
      final playback = await decoded(tester, selected);
      final codec = _TrackedCodec(playback.codec);
      final loader = _GatedLoader();
      await tester.pumpWidget(
        shell(
          GiphyMessageCard(
            key: identity,
            message: message(),
            loader: loader,
            isCurrent: () => true,
            resolve: (_, {required manualConsent}) async => selected,
            fetch: (_) async => gifBytes(),
          ),
        ),
      );
      await tester.tap(find.text('Load once from GIPHY'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      loader.pending.complete(KlipyPlayback(codec, playback.firstFrame));
      await tester.pump();
      expect(codec.disposed, isTrue);
      expect(playback.firstFrame.image.debugDisposed, isTrue);
      expect(calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'focused view borrows the existing image and reports an actual click',
    (tester) async {
      final calls = <Uri>[];
      final selected = await result(calls);
      final playback = await decoded(tester, selected);
      final loader = _FixedLoader(playback);
      await tester.pumpWidget(
        shell(
          GiphyMessageCard(
            key: identity,
            message: message(),
            loader: loader,
            isCurrent: () => true,
            resolve: (_, {required manualConsent}) async => selected,
            fetch: (_) async => gifBytes(),
          ),
        ),
      );
      await tester.tap(find.text('Load once from GIPHY'));
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byType(RawImage));
      await tester.pumpAndSettle();
      expect(find.byType(RawImage), findsWidgets);
      expect(loader.calls, 1);
      expect(
        calls.where((uri) => uri.queryParameters['action_type'] == 'CLICK'),
        hasLength(1),
      );
      await tester.tap(find.byTooltip('Close').first);
      await tester.pumpAndSettle();
      expect(playback.firstFrame.image.debugDisposed, isFalse);
      await tester.pumpWidget(const SizedBox());
      expect(playback.firstFrame.image.debugDisposed, isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'picker activation selects once without awaiting or replaying failed CLICK reporting',
    (tester) async {
      final calls = <Uri>[];
      final heldReport = Completer<GiphyReply>();
      final selected = await result(
        calls,
        report: (uri) async {
          if (uri.queryParameters['action_type'] == 'CLICK') {
            return heldReport.future;
          }
          return const GiphyReply(200, null);
        },
      );
      final playback = await decoded(tester, selected);
      var selections = 0, outerSelections = 0;
      await tester.pumpWidget(
        shell(
          InkWell(
            onTap: () {
              outerSelections++;
            },
            child: GiphyMessageCard(
              key: identity,
              binding: binding,
              message: message(),
              autoLoad: true,
              loader: _FixedLoader(playback),
              isCurrent: () => true,
              resolve: (_, {required manualConsent}) async => selected,
              fetch: (_) async => gifBytes(),
              onSelected: () {
                selections++;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byType(RawImage));
      await tester.pump();
      expect(selections, 1);
      expect(outerSelections, 0);
      expect(heldReport.isCompleted, isFalse);
      expect(find.byTooltip('Close'), findsNothing);
      expect(
        calls.where((uri) => uri.queryParameters['action_type'] == 'CLICK'),
        hasLength(1),
      );
      heldReport.complete(const GiphyReply(403, null));
      await tester.pumpAndSettle();
      expect(selections, 1);
      expect(outerSelections, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'stale picker activation cannot select or report from a retained image',
    (tester) async {
      final calls = <Uri>[];
      var current = true;
      final selected = await result(calls, current: () => current);
      final playback = await decoded(tester, selected);
      var selections = 0;
      await tester.pumpWidget(
        shell(
          GiphyMessageCard(
            key: identity,
            binding: binding,
            message: message(),
            autoLoad: true,
            loader: _FixedLoader(playback),
            isCurrent: () => current,
            resolve: (_, {required manualConsent}) async => selected,
            fetch: (_) async => gifBytes(),
            onSelected: () {
              selections++;
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      calls.clear();
      current = false;
      await tester.tap(find.byType(RawImage));
      await tester.pump();
      expect(selections, 0);
      expect(calls, isEmpty);
      expect(find.byTooltip('Close'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'picker revocation during CLICK dispatch blocks selection continuation',
    (tester) async {
      final calls = <Uri>[];
      var current = true;
      var selections = 0;
      final selected = await result(
        calls,
        current: () => current,
        report: (uri) async {
          if (uri.queryParameters['action_type'] == 'CLICK') current = false;
          return const GiphyReply(200, null);
        },
      );
      final playback = await decoded(tester, selected);
      await tester.pumpWidget(
        shell(
          GiphyMessageCard(
            key: identity,
            binding: binding,
            message: message(),
            autoLoad: true,
            loader: _FixedLoader(playback),
            isCurrent: () => current,
            resolve: (_, {required manualConsent}) async => selected,
            fetch: (_) async => gifBytes(),
            onSelected: () {
              selections++;
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byType(RawImage));
      await tester.pump();
      expect(selections, 0);
      expect(
        calls.where((uri) => uri.queryParameters['action_type'] == 'CLICK'),
        hasLength(1),
      );
      expect(find.byTooltip('Close'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'shared loader rejects revoked fetched bytes before returning playback',
    (tester) async {
      final selected = await result([]);
      var current = true;
      await tester.runAsync(() async {
        final pending = Completer<Uint8List>();
        final operation = KlipyMediaLoader().loadGiphy(
          selected.media,
          fetch: (_) => pending.future,
          isCurrent: () => current,
        );
        final rejection = expectLater(operation, throwsA(isA<GiphyRefusal>()));
        current = false;
        pending.complete(gifBytes());
        await rejection;
      });
    },
  );
}

class _FetchingLoader extends KlipyMediaLoader {
  _FetchingLoader(this.playbacks);
  final List<KlipyPlayback> playbacks;
  final renditions = <String>[];
  @override
  Future<KlipyPlayback> loadGiphy(
    GiphyRendition rendition, {
    required Future<Uint8List> Function(String) fetch,
    required bool Function() isCurrent,
  }) async {
    final playback = playbacks[renditions.length];
    renditions.add(rendition.mediaUrl);
    try {
      await fetch(rendition.mediaUrl);
      if (!isCurrent()) throw StateError('retired');
      return playback;
    } catch (_) {
      playback.firstFrame.image.dispose();
      playback.codec.dispose();
      rethrow;
    }
  }
}

class _FixedLoader extends KlipyMediaLoader {
  _FixedLoader(this.playback);
  final KlipyPlayback playback;
  var calls = 0;
  @override
  Future<KlipyPlayback> loadGiphy(
    GiphyRendition rendition, {
    required Future<Uint8List> Function(String) fetch,
    required bool Function() isCurrent,
  }) async {
    calls++;
    return playback;
  }
}

class _GatedLoader extends KlipyMediaLoader {
  final pending = Completer<KlipyPlayback>();
  var calls = 0;
  @override
  Future<KlipyPlayback> loadGiphy(
    GiphyRendition rendition, {
    required Future<Uint8List> Function(String) fetch,
    required bool Function() isCurrent,
  }) {
    calls++;
    return pending.future;
  }
}

class _TrackedCodec implements ui.Codec {
  _TrackedCodec(this.delegate);
  final ui.Codec delegate;
  var disposed = false;
  @override
  int get frameCount => delegate.frameCount;
  @override
  int get repetitionCount => delegate.repetitionCount;
  @override
  Future<ui.FrameInfo> getNextFrame() => delegate.getNextFrame();
  @override
  void dispose() {
    disposed = true;
    delegate.dispose();
  }
}
