import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/client.dart';
import 'package:intergalactic/client/member.dart';
import 'package:intergalactic/client/room.dart';
import 'package:intergalactic/client/components/profile/profile_component.dart';
import 'package:intergalactic/client/components/voip/voip_session.dart';
import 'package:intergalactic/client/components/activity/activity_models.dart';
import 'package:intergalactic/client/components/activity/game_activity_overlay.dart';
import 'package:intergalactic/client/components/voip/voip_stream.dart';
import 'package:intergalactic/ui/organisms/activity/game_activity_overlay_pill.dart';
import 'package:intergalactic/ui/organisms/call_view/voip_stream_view.dart';

void main() {
  testWidgets('narrow unfocused tile handles game activity and badges', (
    tester,
  ) async {
    var opened = false;
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Center(
              child: SizedBox(
                key: const Key('compact-activity-tile'),
                width: 100,
                height: 56.25,
                child: VoipStreamView(
                  _TileStream(),
                  _TileSession(),
                  isMicrophoneMuted: true,
                  forceActionButtonsVisible: true,
                  onFullscreen: () {
                    opened = true;
                  },
                  gameActivity: const UserActivity(
                    id: 'steam',
                    kind: ActivityKind.game,
                    provider: 'steam',
                    title: 'Game title',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.bySemanticsLabel(RegExp('Playing Game title')), findsOneWidget);
    expect(find.bySemanticsLabel('Open fullscreen'), findsOneWidget);
    final tile = tester.getRect(find.byKey(const Key('compact-activity-tile')));
    for (final icon in [Icons.screen_share_rounded, Icons.mic_off_rounded]) {
      final rect = tester.getRect(find.byIcon(icon));
      expect(tile.contains(rect.topLeft), isTrue);
      expect(tile.contains(rect.bottomRight), isTrue);
    }
    await tester.tap(find.byIcon(Icons.fullscreen));
    expect(opened, isTrue);
    semantics.dispose();
  });
  testWidgets('narrow unfocused screenshare keeps badges within its tile', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              key: const Key('tile'),
              width: 76,
              height: 90,
              child: VoipStreamView(
                _TileStream(),
                _TileSession(),
                isMicrophoneMuted: true,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.screen_share_rounded), findsOneWidget);
    expect(find.byIcon(Icons.mic_off_rounded), findsOneWidget);
    final tile = tester.getRect(find.byKey(const Key('tile')));
    for (final icon in [Icons.screen_share_rounded, Icons.mic_off_rounded]) {
      final badge = tester.getRect(find.byIcon(icon));
      expect(tile.contains(badge.topLeft), isTrue);
      expect(tile.contains(badge.bottomRight), isTrue);
    }
  });
  test(
    'stream tile subscription cancellation failures are recovered',
    () async {
      final subscription = _FailingCancelSubscription();

      await expectLater(
        debugCancelVoipStreamViewSubscriptionForTesting(subscription),
        completes,
      );

      expect(subscription.cancelAttempts, 1);
    },
  );

  test('stream tile game pill falls back to remote presence summary', () {
    final pill = debugGameActivityPillForTesting(
      presenceText: formatGameActivityPresenceSummary('Meccha Chameleons'),
    );

    expect(pill, isA<GameActivityOverlayPill>());
    final typed = pill! as GameActivityOverlayPill;
    expect(typed.title, 'Meccha Chameleons');
    expect(typed.artworkUrl, isNull);
  });

  test('stream tile game pill prefers local rich activity over presence', () {
    final pill = debugGameActivityPillForTesting(
      activity: const UserActivity(
        id: 'steam',
        kind: ActivityKind.game,
        provider: 'steam',
        title: 'Cult of the Lamb',
        artworkUrl: 'https://example.invalid/cult.png',
      ),
      presenceText: formatGameActivityPresenceSummary('Other Game'),
    );

    expect(pill, isA<GameActivityOverlayPill>());
    final typed = pill! as GameActivityOverlayPill;
    expect(typed.title, 'Cult of the Lamb');
    expect(typed.artworkUrl, 'https://example.invalid/cult.png');
  });

  test('local screenshare stream options menu is shown when actions exist', () {
    expect(
      debugShouldShowLocalStreamOptionsMenuForTesting(
        isLocalUser: true,
        streamType: VoipStreamType.screenshare,
        isVideoHidden: false,
        hasStopStreaming: true,
        hasQualitySelection: false,
        hasAudioSharingSelection: false,
      ),
      isTrue,
    );
  });

  test('stream options menu stays off for remote or hidden tiles', () {
    expect(
      debugShouldShowLocalStreamOptionsMenuForTesting(
        isLocalUser: false,
        streamType: VoipStreamType.screenshare,
        isVideoHidden: false,
        hasStopStreaming: true,
        hasQualitySelection: true,
        hasAudioSharingSelection: true,
      ),
      isFalse,
    );
    expect(
      debugShouldShowLocalStreamOptionsMenuForTesting(
        isLocalUser: true,
        streamType: VoipStreamType.screenshare,
        isVideoHidden: true,
        hasStopStreaming: true,
        hasQualitySelection: true,
        hasAudioSharingSelection: true,
      ),
      isFalse,
    );
    expect(
      debugShouldShowLocalStreamOptionsMenuForTesting(
        isLocalUser: true,
        streamType: VoipStreamType.video,
        isVideoHidden: false,
        hasStopStreaming: true,
        hasQualitySelection: true,
        hasAudioSharingSelection: true,
      ),
      isFalse,
    );
  });

  test('stream tile actions remain visible while stream menu is open', () {
    expect(
      debugShouldKeepStreamTileActionsVisibleForTesting(
        mobile: false,
        hovering: false,
        streamMenuOpen: true,
        forceActionButtonsVisible: false,
      ),
      isTrue,
    );
    expect(
      debugShouldKeepStreamTileActionsVisibleForTesting(
        mobile: false,
        hovering: false,
        streamMenuOpen: false,
        forceActionButtonsVisible: false,
      ),
      isFalse,
    );
  });

  test('stream menus can use the detached window local overlay', () {
    expect(
      debugShouldUseStreamMenuRootOverlayForTesting(
        useRootOverlayForMenus: true,
      ),
      isTrue,
    );
    expect(
      debugShouldUseStreamMenuRootOverlayForTesting(
        useRootOverlayForMenus: false,
      ),
      isFalse,
    );
  });

  test('auto-paused local preview copy explains the performance pause', () {
    expect(
      debugHiddenPreviewStateLabelForTesting(
        streamType: VoipStreamType.screenshare,
        localPreviewAutoPaused: true,
      ),
      'Stream preview paused',
    );
    expect(
      debugHiddenPreviewActionLabelForTesting(
        streamType: VoipStreamType.screenshare,
        canReveal: true,
        localPreviewAutoPaused: true,
      ),
      'Show preview',
    );
    expect(
      debugHiddenPreviewDetailLabelForTesting(localPreviewAutoPaused: true),
      contains('save performance'),
    );
  });

  test('local preview warning only appears after manual reveal', () {
    expect(
      debugShouldShowLocalPreviewPerformanceWarningForTesting(
        isLocalUser: true,
        streamType: VoipStreamType.screenshare,
        isVideoHidden: false,
        showLocalPreviewPerformanceWarning: true,
      ),
      isTrue,
    );
    expect(
      debugShouldShowLocalPreviewPerformanceWarningForTesting(
        isLocalUser: true,
        streamType: VoipStreamType.screenshare,
        isVideoHidden: true,
        showLocalPreviewPerformanceWarning: true,
      ),
      isFalse,
    );
    expect(
      debugShouldShowLocalPreviewPerformanceWarningForTesting(
        isLocalUser: false,
        streamType: VoipStreamType.screenshare,
        isVideoHidden: false,
        showLocalPreviewPerformanceWarning: true,
      ),
      isFalse,
    );
  });
}

class _TileSession implements VoipSession {
  @override
  final Client client = _TileClient();
  @override
  String get roomId => 'room';
  @override
  Stream<void> get onUpdateVolumeVisualizers => const Stream<void>.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TileClient implements Client {
  @override
  Profile? get self => null;
  @override
  Room? getRoom(String identifier) => _TileRoom();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TileRoom implements Room {
  @override
  Member getMemberOrFallback(String id) => _TileMember(id);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TileMember implements Member {
  _TileMember(this.identifier);
  @override
  final String identifier;
  @override
  String get displayName => 'A long participant name';
  @override
  Color get defaultColor => Colors.blueGrey;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TileStream implements VoipStream {
  @override
  Stream<void> get onStreamChanged => const Stream<void>.empty();
  @override
  double get audiolevel => 0;
  @override
  String get streamUserId => 'user';
  @override
  VoipStreamType get type => VoipStreamType.screenshare;
  @override
  Widget? buildVideoRenderer(BoxFit fit, Key key) => const SizedBox.expand();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FailingCancelSubscription implements StreamSubscription<void> {
  int cancelAttempts = 0;

  @override
  Future<void> cancel() {
    cancelAttempts++;
    throw StateError('stream cancel failed');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
