import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/gif_account_runtime.dart';
import 'package:intergalactic/client/components/gif/gif_search_result.dart';
import 'package:intergalactic/client/components/gif/klipy_media_loader.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';
import 'package:intergalactic/client/components/gif/klipy_native_observation.dart';
import 'package:intergalactic/client/components/gif/klipy_v2_client.dart';
import 'package:intergalactic/ui/molecules/gif_picker.dart';
import 'package:intergalactic/ui/molecules/klipy_message_card.dart';
import 'package:tiamat/tiamat.dart' as tiamat;

Future<List<GifSearchResult>> feed(List<String> ids) async =>
    (await KlipyV2Client(
      credential: 'synthetic-client-key',
      request: (_) async => {
        'results': [
          for (final id in ids)
            {
              'id': id,
              'media_formats': {
                'gif': {
                  'url': 'https://static.klipy.com/$id.gif',
                  'dims': [1, 1],
                },
              },
            },
        ],
      },
    ).featured()).items;

Widget shell(GifPicker picker) => MaterialApp(
  home: Scaffold(body: SizedBox(width: 700, height: 550, child: picker)),
);
KlipyMediaLoader get noNetwork => KlipyMediaLoader(
  fetch: (_) async => throw StateError('synthetic preview failure'),
);

void main() {
  testWidgets(
    'relay source credit remains visible and selects the original item',
    (tester) async {
      final original = (await feed(['credited'])).single;
      const credit = 'Source: KLIPY | Creator: Synthetic Artist';
      final item = GifSearchResult(
        original.previewUrl,
        original.fullResUrl,
        original.x,
        original.y,
        original.mimeType,
        providerMessage: original.providerMessage,
        previewMessage: original.previewMessage,
        attributionLabel: credit,
      );
      GifSearchResult? picked;
      await tester.pumpWidget(
        shell(
          GifPicker(
            showSearchBar: false,
            previewLoader: noNetwork,
            search: (_) async => [item],
            gifPicked: (value) async => picked = value,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(credit), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is tiamat.Tooltip && widget.text == credit,
        ),
        findsOneWidget,
      );
      await tester.tap(find.text(credit));
      await tester.pumpAndSettle();
      expect(picked, same(item));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'hidden initial mount and edits defer; hiding cancels debounce and re-entry dispatches latest once',
    (tester) async {
      final calls = <String>[], controller = TextEditingController();
      Widget content(bool active) => shell(
        GifPicker(
          active: active,
          showSearchBar: false,
          searchController: controller,
          search: (q) async {
            calls.add(q);
            return [];
          },
        ),
      );
      await tester.pumpWidget(content(false));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      controller.text = 'hidden';
      await tester.pump(const Duration(milliseconds: 600));
      expect(calls, isEmpty);
      await tester.pumpWidget(content(true));
      await tester.pumpAndSettle();
      expect(calls, ['hidden']);
      controller.text = 'cancelled';
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpWidget(content(false));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 600));
      expect(calls, ['hidden']);
      controller.text = 'latest';
      await tester.pump(const Duration(milliseconds: 600));
      expect(calls, ['hidden']);
      await tester.pumpWidget(content(true));
      await tester.pumpAndSettle();
      expect(calls, ['hidden', 'latest']);
      await tester.pumpWidget(content(false));
      await tester.pumpWidget(content(true));
      await tester.pumpAndSettle();
      expect(calls, ['hidden', 'latest']);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );
  testWidgets(
    'hiding a retained picker really disposes its caller-owned preview codec',
    (tester) async {
      final results = await feed(['one']);
      final observation = KlipyNativeObservation();
      final playback = (await tester.runAsync(
        () => KlipyMediaLoader(
          nativeObservation: observation,
          fetch: (_) async => base64Decode(
            'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
          ),
        ).load(results.single.previewMessage!),
      ))!;
      final loader = _FixedPlaybackLoader(playback);
      Widget content(bool active) => shell(
        GifPicker(
          active: active,
          showSearchBar: false,
          previewLoader: loader,
          search: (_) async => results,
        ),
      );
      await tester.pumpWidget(content(true));
      await tester.pumpAndSettle();
      expect(observation.liveCodecs, 1);
      await tester.pumpWidget(content(false));
      await tester.pumpAndSettle();
      expect(observation.liveCodecs, 0);
      expect(observation.codecsDisposed, 1);
      expect(playback.firstFrame.image.debugDisposed, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'hidden tab removes preview widgets and reactivation reuses feed without API search',
    (tester) async {
      final results = await feed(['one']);
      var searches = 0, mediaCalls = 0;
      final loader = KlipyMediaLoader(
        fetch: (_) async {
          mediaCalls++;
          throw StateError('synthetic only');
        },
      );
      Widget content(bool active) => shell(
        GifPicker(
          active: active,
          showSearchBar: false,
          previewLoader: loader,
          search: (_) async {
            searches++;
            return results;
          },
        ),
      );
      await tester.pumpWidget(content(true));
      await tester.pumpAndSettle();
      expect(searches, 1);
      expect(mediaCalls, 1);
      expect(find.byType(KlipyMessageCard), findsOneWidget);
      await tester.pumpWidget(content(false));
      await tester.pumpAndSettle();
      expect(find.byType(KlipyMessageCard), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      expect(mediaCalls, 1);
      expect(searches, 1);
      await tester.pumpWidget(content(true));
      await tester.pumpAndSettle();
      expect(searches, 1);
      expect(mediaCalls, 2);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('feed completion while hidden cannot mount previews', (
    tester,
  ) async {
    final pending = Completer<List<GifSearchResult>>();
    final results = await feed(['one']);
    var searches = 0, mediaCalls = 0;
    final loader = KlipyMediaLoader(
      fetch: (_) async {
        mediaCalls++;
        throw StateError('synthetic only');
      },
    );
    Widget content(bool active) => shell(
      GifPicker(
        active: active,
        showSearchBar: false,
        previewLoader: loader,
        search: (_) {
          searches++;
          return pending.future;
        },
      ),
    );
    await tester.pumpWidget(content(true));
    await tester.pump();
    await tester.pumpWidget(content(false));
    pending.complete(results);
    await tester.pumpAndSettle();
    expect(searches, 1);
    expect(mediaCalls, 0);
    expect(find.byType(KlipyMessageCard), findsNothing);
    await tester.pumpWidget(content(true));
    await tester.pumpAndSettle();
    expect(searches, 1);
    expect(mediaCalls, 1);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('live picker keeps duplicate order and one send while pending', (
    tester,
  ) async {
    final results = await feed(['b', 'a', 'b']);
    final sent = <String>[];
    final pending = Completer<void>();
    await tester.pumpWidget(
      shell(
        GifPicker(
          showSearchBar: false,
          previewLoader: noNetwork,
          search: (query) async {
            expect(query, '');
            return results;
          },
          gifPicked: (result) {
            sent.add(result.providerMessage!.id);
            return pending.future;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widgetList<KlipyMessageCard>(find.byType(KlipyMessageCard))
          .map((card) => card.message!.id),
      ['b', 'a', 'b'],
    );
    final tap = tester.widget<InkWell>(find.byType(InkWell).first).onTap!;
    tap();
    tap();
    expect(sent, ['b']);
    pending.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'query change clears old tiles and ignores stale completion, preserving query text',
    (tester) async {
      final controller = TextEditingController();
      final calls = <String>[];
      final initial = Completer<List<GifSearchResult>>();
      final latest = Completer<List<GifSearchResult>>();
      await tester.pumpWidget(
        shell(
          GifPicker(
            showSearchBar: false,
            searchController: controller,
            previewLoader: noNetwork,
            search: (query) {
              calls.add(query);
              return query.isEmpty ? initial.future : latest.future;
            },
          ),
        ),
      );
      controller.text = '  original query!  ';
      await tester.pump(const Duration(milliseconds: 501));
      initial.complete(await feed(['stale']));
      await tester.pump();
      expect(find.byType(KlipyMessageCard), findsNothing);
      latest.complete(await feed(['current']));
      await tester.pumpAndSettle();
      expect(calls, ['', '  original query!  ']);
      expect(
        tester
            .widget<KlipyMessageCard>(find.byType(KlipyMessageCard))
            .message!
            .id,
        'current',
      );
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );

  testWidgets(
    'failure is sanitized and retry requests a fresh feed, then renders empty state',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        shell(
          GifPicker(
            showSearchBar: false,
            previewLoader: noNetwork,
            search: (_) async {
              if (++calls == 1)
                throw Exception('private query/key/provider URL');
              return [];
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('private query'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('No GIFs found. Try another search.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'overlay picker keeps consent clickable and retries the current query',
    (tester) async {
      final request = _FakeSearchConsentRequest();
      var calls = 0;
      OverlayEntry? entry;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  entry = OverlayEntry(
                    builder: (_) => Positioned(
                      right: 12,
                      bottom: 60,
                      width: 430,
                      height: 390,
                      child: Material(
                        child: GifPicker(
                          showSearchBar: false,
                          previewLoader: noNetwork,
                          search: (_) async {
                            if (++calls == 1) throw request;
                            return [];
                          },
                        ),
                      ),
                    ),
                  );
                  Overlay.of(context).insert(entry!);
                },
                child: const Text('Open picker'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open picker'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final allow = find.descendant(
        of: find.byType(GifPicker),
        matching: find.text('Allow'),
      );
      expect(allow.hitTestable(), findsOneWidget);
      expect(request.grants, 0);
      expect(calls, 1);
      expect(find.text('Allow KLIPY GIF search?'), findsOneWidget);
      expect(find.textContaining('Example Operator'), findsOneWidget);
      expect(find.textContaining('account relay'), findsOneWidget);
      expect(find.textContaining('GIF search is unavailable'), findsNothing);

      await tester.tap(allow);
      await tester.pumpAndSettle();

      expect(request.grants, 1);
      expect(calls, 2);
      expect(find.text('No GIFs found. Try another search.'), findsOneWidget);
      expect(tester.takeException(), isNull);
      entry!.remove();
      entry!.dispose();
      await tester.pump();
    },
  );

  testWidgets('deferring consent does not grant or retry search', (
    tester,
  ) async {
    final request = _FakeSearchConsentRequest();
    var calls = 0;
    await tester.pumpWidget(
      shell(
        GifPicker(
          showSearchBar: false,
          search: (_) async {
            calls++;
            throw request;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Not now').hitTestable());
    await tester.pumpAndSettle();
    expect(
      find.text('GIF search is paused until you allow it.'),
      findsOneWidget,
    );
    expect(find.text('Allow'), findsNothing);
    expect(find.textContaining('GIF search is unavailable'), findsNothing);

    await tester.tap(find.text('Review consent').hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('Allow').hitTestable(), findsOneWidget);
    expect(request.grants, 0);
    expect(calls, 1);
  });

  testWidgets('finishing consent while hidden does not retry until re-entry', (
    tester,
  ) async {
    final request = _FakeSearchConsentRequest();
    final pendingGrant = Completer<void>();
    request.pendingGrant = pendingGrant.future;
    var calls = 0;
    Widget content(bool active) => shell(
      GifPicker(
        active: active,
        showSearchBar: false,
        search: (_) async {
          if (++calls == 1) throw request;
          return [];
        },
      ),
    );
    await tester.pumpWidget(content(true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Allow').hitTestable());
    await tester.pumpWidget(content(false));
    pendingGrant.complete();
    await tester.pumpAndSettle();
    expect(request.grants, 1);
    expect(calls, 1);

    await tester.pumpWidget(content(true));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('No GIFs found. Try another search.'), findsOneWidget);
  });

  testWidgets(
    'late query failure after disposal is consumed without framework errors',
    (tester) async {
      final pending = Completer<List<GifSearchResult>>();
      await tester.pumpWidget(
        shell(
          GifPicker(
            showSearchBar: false,
            previewLoader: noNetwork,
            search: (_) => pending.future,
          ),
        ),
      );
      await tester.pumpWidget(const SizedBox());
      pending.completeError(Exception('private data'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}

class _FixedPlaybackLoader extends KlipyMediaLoader {
  final KlipyPlayback playback;
  _FixedPlaybackLoader(this.playback);
  @override
  Future<KlipyPlayback> load(
    KlipyMessage message, {
    bool Function()? isCurrent,
  }) async => playback;
}

class _FakeSearchConsentRequest implements GifSearchConsentRequest {
  int grants = 0;
  Future<void>? pendingGrant;

  @override
  String get providerLabel => 'KLIPY';
  @override
  String get operator => 'Example Operator';
  @override
  String get source => 'account relay';
  @override
  String get delivery => 'same-origin';
  @override
  String get reporting => 'confirmed shares only';
  @override
  Future<void> grant() async {
    grants++;
    await pendingGrant;
  }
}
