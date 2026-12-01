import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:intergalactic/client/client_manager.dart';
import 'package:intergalactic/client/components/push_notification/ios/ios_notifier.dart';
import 'package:intergalactic/client/components/push_notification/notification_content.dart';
import 'package:intergalactic/client/components/push_notification/notification_identity.dart';
import 'package:intergalactic/client/components/push_notification/notification_manager.dart';
import 'package:intergalactic/client/components/push_notification/modifiers/notification_modifiers.dart';
import 'package:intergalactic/client/components/push_notification/modifiers/coalesce_photo_stack.dart';
import 'package:intergalactic/config/app_globals.dart' as globals;
import 'package:intergalactic/main.dart' as app;
import 'package:shared_preferences/shared_preferences.dart';

class _Plugin extends Fake implements FlutterLocalNotificationsPlugin {
  int shown = 0;
  final shownIds = <int>[];
  final canceledIds = <int>[];
  final deliveredIds = <int>{};
  final pendingIds = <int>{};
  Future<void> Function()? onShow;
  Future<void> Function(int)? onCancel;
  Future<void> Function()? onActiveRead;

  @override
  Future<void> show(
    int id,
    String? title,
    String? body,
    NotificationDetails? details, {
    String? payload,
  }) async {
    shown++;
    shownIds.add(id);
    deliveredIds.add(id);
    await onShow?.call();
  }

  @override
  Future<void> cancel(int id, {String? tag}) async {
    canceledIds.add(id);
    await onCancel?.call(id);
    deliveredIds.remove(id);
  }

  @override
  Future<List<ActiveNotification>> getActiveNotifications() async {
    final snapshot = [
      for (final id in deliveredIds) ActiveNotification(id: id),
    ];
    await onActiveRead?.call();
    return snapshot;
  }

  @override
  Future<List<PendingNotificationRequest>>
  pendingNotificationRequests() async => [
    for (final id in pendingIds)
      PendingNotificationRequest(id, null, null, null),
  ];
}

class _PassModifier implements NotificationModifier {
  int seen = 0;

  @override
  Future<NotificationContent?> process(NotificationContent content) async {
    seen++;
    return content;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('chat.intergalactic.app/ios_notifications');
  late _Plugin plugin;
  late IosNotifier notifier;
  final calls = <MethodCall>[];
  Object? remoteAnswer;

  MessageNotificationContent message({
    String clientId = 'account-a',
    String roomId = '!room:example.org',
    String eventId = r'$event',
    bool photo = false,
  }) => MessageNotificationContent(
    senderName: 'Sender',
    senderId: '@sender:example.org',
    roomName: 'Room',
    roomId: roomId,
    content: 'harmless test',
    clientId: clientId,
    eventId: eventId,
    isDirectMessage: false,
    isStackablePhoto: photo,
  );

  setUp(() async {
    calls.clear();
    remoteAnswer = false;
    plugin = _Plugin();
    notifier = IosNotifier(plugin: plugin);
    app.clientManager = ClientManager();
    SharedPreferences.setMockInitialValues({});
    await globals.preferences.init();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'prepareLocalMessageNotification') {
            return remoteAnswer;
          }
          return true;
        });
  });

  tearDown(() {
    app.clientManager = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test(
    'late rendered remote suppresses the local copy at final dispatch',
    () async {
      remoteAnswer = true;
      await notifier.notify(message());
      expect(plugin.shown, 0);
      final decision = calls.single;
      expect(decision.method, 'prepareLocalMessageNotification');
      expect(decision.arguments, {
        'client_id': 'account-a',
        'room_id': '!room:example.org',
        'event_id': r'$event',
      });
    },
  );

  test('generic fallback removal permits the decrypted local copy', () async {
    await notifier.notify(message());
    expect(plugin.shown, 1);
    expect(calls.first.method, 'prepareLocalMessageNotification');
    expect(calls.last.method, 'removeGenericRemoteMessageNotification');
  });

  for (final sameRoom in [true, false]) {
    test(
      'rapid ${sameRoom ? 'same-room' : 'different-room'} messages reconcile late private remotes',
      () async {
        final rendered = <(String, String, String)>{};
        final entered = Completer<void>();
        final release = Completer<void>();
        final events = <String>[r'$first', sameRoom ? r'$second' : r'$first'];
        final messages = [
          message(eventId: events[0]),
          message(
            roomId: sameRoom ? '!room:example.org' : '!other:example.org',
            eventId: events[1],
          ),
        ];
        var showsEntered = 0;
        plugin.onShow = () async {
          final index = showsEntered++;
          if (index == 0) {
            entered.complete();
            await release.future;
          }
          final shown = messages[index];
          rendered.add((shown.clientId, shown.roomId, shown.eventId));
        };
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              if (call.method == 'prepareLocalMessageNotification') {
                final route = call.arguments as Map;
                return rendered.contains((
                  route['client_id'] as String,
                  route['room_id'] as String,
                  route['event_id'] as String,
                ));
              }
              return true;
            });
        try {
          final first = NotificationManager.notify(
            messages[0],
            notifierOverride: notifier,
          );
          await entered.future.timeout(const Duration(seconds: 2));
          final second = NotificationManager.notify(
            messages[1],
            notifierOverride: notifier,
          );
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(plugin.shown, sameRoom ? 1 : 2);
          release.complete();
          await Future.wait([first, second]);
          expect(plugin.shownIds.length, 2);
          expect(
            plugin.shownIds.toSet().length,
            2,
            reason: 'each account-room-event route needs its own local ID',
          );
          expect(
            plugin.canceledIds,
            containsAll(plugin.shownIds),
            reason: 'each local copy must yield to its late NSE private alert',
          );
          expect(
            calls.where(
              (call) => call.method == 'removeGenericRemoteMessageNotification',
            ),
            isEmpty,
            reason: 'private remote alerts must not be removed',
          );
        } finally {
          if (!release.isCompleted) release.complete();
        }
      },
    );
  }

  test(
    'held cancellation releases the room for another event but retains its ID',
    () async {
      final cancelEntered = Completer<void>();
      final releaseCancel = Completer<void>();
      notifier = IosNotifier(
        plugin: plugin,
        operationTimeout: const Duration(milliseconds: 40),
      );
      var firstRendered = false;
      plugin.onShow = () async {
        if (plugin.shown == 1) firstRendered = true;
      };
      plugin.onCancel = (_) async {
        cancelEntered.complete();
        await releaseCancel.future;
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'prepareLocalMessageNotification') {
              final route = call.arguments as Map;
              return firstRendered && route['event_id'] == r'$first';
            }
            return true;
          });
      try {
        final first = NotificationManager.notify(
          message(eventId: r'$first'),
          notifierOverride: notifier,
        );
        await cancelEntered.future.timeout(const Duration(seconds: 2));
        await first.timeout(const Duration(seconds: 2));
        await NotificationManager.notify(
          message(eventId: r'$second'),
          notifierOverride: notifier,
        ).timeout(const Duration(seconds: 2));
        expect(
          plugin.shown,
          2,
          reason: 'an unanswered old cancellation cannot hold this room',
        );
        expect(plugin.canceledIds.length, 1);
      } finally {
        if (!releaseCancel.isCompleted) releaseCancel.complete();
      }
    },
  );

  test(
    'a colliding route gets another local ID while old cancel is held',
    () async {
      final first = message(
        roomId: '!other:example.org',
        eventId: r'$9lWWqr64bmXW',
      );
      final collision = message(eventId: r'$8Ucbn24vZYj4');
      expect(
        NotificationIdentity.messageNotificationId(first),
        NotificationIdentity.messageNotificationId(collision),
      );
      final occupiedSpare =
          (NotificationIdentity.messageNotificationId(first) + 1) & 0x7FFFFFFF;
      await plugin.show(occupiedSpare, 'unrelated', 'unrelated', null);
      final movingId = (occupiedSpare + 1) & 0x7FFFFFFF;
      plugin.pendingIds.add(movingId);
      plugin.onActiveRead = () async {
        if (plugin.pendingIds.remove(movingId)) {
          plugin.deliveredIds.add(movingId);
        }
      };
      final cancelEntered = Completer<void>();
      final releaseCancel = Completer<void>();
      notifier = IosNotifier(
        plugin: plugin,
        operationTimeout: const Duration(milliseconds: 40),
      );
      var firstRendered = false;
      plugin.onShow = () async {
        if (plugin.shown == 2) firstRendered = true;
      };
      plugin.onCancel = (_) async {
        cancelEntered.complete();
        await releaseCancel.future;
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'prepareLocalMessageNotification') {
              final route = call.arguments as Map;
              return firstRendered && route['room_id'] == first.roomId;
            }
            return true;
          });
      try {
        final older = notifier.notifyMessage(first);
        await cancelEntered.future.timeout(const Duration(seconds: 2));
        await older.timeout(const Duration(seconds: 2));
        expect(await notifier.notifyMessage(collision), isTrue);
        expect(
          plugin.shown,
          3,
          reason: 'the other room must keep its own local alert',
        );
        expect(
          plugin.shownIds[2],
          isNot(plugin.shownIds[1]),
          reason: 'the old numeric cancel must not address the new route',
        );
        expect(
          plugin.shownIds[2],
          isNot(occupiedSpare),
          reason: 'the first spare is already delivered to an unrelated alert',
        );
        expect(
          plugin.shownIds[2],
          lessThan(0),
          reason: 'spare messages use a separate range from other producers',
        );
        expect(plugin.pendingIds, isEmpty);
        expect(
          plugin.deliveredIds,
          contains(movingId),
          reason: 'pending-to-delivered transition must not lose that alert',
        );
        releaseCancel.complete();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(plugin.canceledIds, [plugin.shownIds[1]]);
        expect(plugin.deliveredIds, contains(occupiedSpare));
        expect(plugin.deliveredIds, contains(movingId));
        expect(await notifier.notifyMessage(collision), isTrue);
        expect(
          plugin.shownIds.last,
          isNot(plugin.shownIds[1]),
          reason: 'the plugin reply cannot prove iOS removal has taken effect',
        );
      } finally {
        if (!releaseCancel.isCompleted) releaseCancel.complete();
      }
    },
  );

  test('unavailable native decision preserves local delivery', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await notifier.notify(message());
    expect(plugin.shown, 1);
  });

  test(
    'modifier-to-notifier dispatch keeps same event separate by account',
    () async {
      final pass = _PassModifier();
      NotificationManager.addModifier(pass);
      try {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              if (call.method == 'prepareLocalMessageNotification') {
                return (call.arguments as Map)['client_id'] == 'account-a';
              }
              return true;
            });
        await NotificationManager.notify(message(), notifierOverride: notifier);
        await NotificationManager.notify(
          message(clientId: 'account-b'),
          notifierOverride: notifier,
        );
        expect(
          pass.seen,
          1,
          reason: 'the already rendered account skips modifiers',
        );
        expect(plugin.shown, 1);
        expect(
          calls
              .where((call) => call.method == 'prepareLocalMessageNotification')
              .map((call) => (call.arguments as Map)['client_id']),
          ['account-a', 'account-b', 'account-b', 'account-b'],
        );
      } finally {
        NotificationManager.removeModifier(pass);
      }
    },
  );

  test(
    'rendered first photo cannot consume the next generic photo stack slot',
    () async {
      final coalescer = NotificationModifierCoalescePhotoStack();
      NotificationManager.addModifier(coalescer);
      try {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              if (call.method == 'prepareLocalMessageNotification') {
                final route = call.arguments as Map;
                return route['query_only'] == true &&
                    route['event_id'] == r'$first';
              }
              return true;
            });
        await NotificationManager.notify(
          message(eventId: r'$first', photo: true),
          notifierOverride: notifier,
        );
        await NotificationManager.notify(
          message(eventId: r'$second', photo: true),
          notifierOverride: notifier,
        );
        expect(plugin.shown, 1);
        expect(
          calls
              .where((call) => call.method == 'prepareLocalMessageNotification')
              .map((call) => (call.arguments as Map)['event_id']),
          [r'$first', r'$second', r'$second', r'$second'],
        );
      } finally {
        NotificationManager.removeModifier(coalescer);
      }
    },
  );

  test('late rendered first photo rolls back its provisional stack', () async {
    final coalescer = NotificationModifierCoalescePhotoStack();
    NotificationManager.addModifier(coalescer);
    try {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'prepareLocalMessageNotification') {
              final route = call.arguments as Map;
              return route['query_only'] != true &&
                  route['event_id'] == r'$first';
            }
            return true;
          });
      await NotificationManager.notify(
        message(eventId: r'$first', photo: true),
        notifierOverride: notifier,
      );
      await NotificationManager.notify(
        message(eventId: r'$second', photo: true),
        notifierOverride: notifier,
      );
      expect(plugin.shown, 1);
      expect(
        calls
            .where((call) => call.method == 'prepareLocalMessageNotification')
            .length,
        5,
      );
    } finally {
      NotificationManager.removeModifier(coalescer);
    }
  });

  test('failed first local photo leaves the next photo eligible', () async {
    final coalescer = NotificationModifierCoalescePhotoStack();
    NotificationManager.addModifier(coalescer);
    plugin.onShow = () async {
      if (plugin.shown == 1) {
        throw StateError('synthetic first local show failed');
      }
    };
    try {
      await expectLater(
        NotificationManager.notify(
          message(eventId: r'$first', photo: true),
          notifierOverride: notifier,
        ),
        throwsStateError,
      );
      await NotificationManager.notify(
        message(eventId: r'$second', photo: true),
        notifierOverride: notifier,
      );
      expect(
        plugin.shown,
        2,
        reason: 'the first failed display cannot consume the photo stack',
      );
      expect(
        calls
            .where(
              (call) => call.method == 'removeGenericRemoteMessageNotification',
            )
            .length,
        1,
        reason: 'only the successful second display can remove its fallback',
      );
    } finally {
      NotificationManager.removeModifier(coalescer);
    }
  });

  test('overlapping second photo waits for first NSE verdict', () async {
    final coalescer = NotificationModifierCoalescePhotoStack();
    NotificationManager.addModifier(coalescer);
    final firstFinalEntered = Completer<void>();
    final firstFinalReply = Completer<bool>();
    try {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'prepareLocalMessageNotification') {
              final route = call.arguments as Map;
              if (route['event_id'] == r'$first' &&
                  route['query_only'] != true) {
                firstFinalEntered.complete();
                return firstFinalReply.future;
              }
              return false;
            }
            return true;
          });
      final first = NotificationManager.notify(
        message(eventId: r'$first', photo: true),
        notifierOverride: notifier,
      );
      await firstFinalEntered.future.timeout(const Duration(seconds: 2));
      await NotificationManager.notify(
        message(roomId: '!other:example.org', eventId: r'$other'),
        notifierOverride: notifier,
      );
      expect(plugin.shown, 1, reason: 'another room must progress');
      final second = NotificationManager.notify(
        message(eventId: r'$second', photo: true),
        notifierOverride: notifier,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        calls
            .where((call) => call.method == 'prepareLocalMessageNotification')
            .length,
        5,
        reason: 'second photo must not enter unresolved stack',
      );
      firstFinalReply.complete(true);
      await Future.wait([first, second]);
      expect(plugin.shown, 2);
      expect(
        calls
            .where((call) => call.method == 'prepareLocalMessageNotification')
            .length,
        8,
      );
    } finally {
      if (!firstFinalReply.isCompleted) firstFinalReply.complete(false);
      NotificationManager.removeModifier(coalescer);
    }
  });

  test('forced local message bypasses both NSE checks', () async {
    remoteAnswer = true;
    await NotificationManager.notify(
      message(),
      forceShow: true,
      notifierOverride: notifier,
    );
    expect(plugin.shown, 1);
    expect(
      calls.where((call) => call.method == 'prepareLocalMessageNotification'),
      isEmpty,
    );
  });

  test(
    'unresolved local show bounds callers and fences the same room',
    () async {
      final showEntered = Completer<void>();
      final releaseShow = Completer<void>();
      plugin.onShow = () async {
        if (plugin.shown == 1) {
          showEntered.complete();
          await releaseShow.future;
        }
      };
      const shortWait = Duration(milliseconds: 70);
      try {
        final first = NotificationManager.notify(
          message(eventId: r'$first'),
          notifierOverride: notifier,
          decisionTimeoutOverride: shortWait,
        );
        await showEntered.future.timeout(const Duration(seconds: 2));
        await first;
        final before = calls.length;
        await NotificationManager.notify(
          message(eventId: r'$second'),
          notifierOverride: notifier,
          decisionTimeoutOverride: shortWait,
        );
        expect(calls.length, before, reason: 'same room remains fenced');
        await NotificationManager.notify(
          message(roomId: '!other:example.org', eventId: r'$other'),
          notifierOverride: notifier,
          decisionTimeoutOverride: shortWait,
        );
        expect(plugin.shown, 2, reason: 'another room progresses');
        releaseShow.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await NotificationManager.notify(
          message(eventId: r'$third'),
          notifierOverride: notifier,
          decisionTimeoutOverride: shortWait,
        );
        expect(plugin.shown, 3);
      } finally {
        if (!releaseShow.isCompleted) releaseShow.complete();
      }
    },
  );

  test('best-effort badge wait cannot hold the message room', () async {
    final badgeReply = Completer<Object?>();
    notifier = IosNotifier(
      plugin: plugin,
      operationTimeout: const Duration(milliseconds: 40),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          if (call.method == 'prepareLocalMessageNotification') return false;
          if (call.method == 'setBadgeCount') return badgeReply.future;
          return true;
        });
    await NotificationManager.notify(
      message(eventId: r'$first'),
      notifierOverride: notifier,
    );
    await NotificationManager.notify(
      message(eventId: r'$second'),
      notifierOverride: notifier,
    );
    expect(plugin.shown, 2);
    badgeReply.complete(true);
  });

  test(
    'late final read cannot remove fallback after local show fails',
    () async {
      final lateReply = Completer<bool>();
      plugin.onShow = () async =>
          throw StateError('synthetic local show failed');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'prepareLocalMessageNotification') {
              return lateReply.future;
            }
            return true;
          });
      await expectLater(notifier.notify(message()), throwsStateError);
      lateReply.complete(false);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(
        calls.where(
          (call) => call.method == 'removeGenericRemoteMessageNotification',
        ),
        isEmpty,
      );
    },
  );

  test('one deadline spans successive same-room owners', () async {
    final entered = List.generate(3, (_) => Completer<void>());
    final release = List.generate(3, (_) => Completer<void>());
    plugin.onShow = () async {
      final index = plugin.shown - 1;
      if (index < 3) {
        entered[index].complete();
        await release[index].future;
      }
    };
    const limit = Duration(milliseconds: 220);
    final first = NotificationManager.notify(
      message(eventId: r'$first'),
      notifierOverride: notifier,
      decisionTimeoutOverride: limit * 2,
    );
    await entered[0].future.timeout(const Duration(seconds: 2));
    final clock = Stopwatch()..start();
    final second = NotificationManager.notify(
      message(eventId: r'$second'),
      notifierOverride: notifier,
      decisionTimeoutOverride: limit,
    );
    final third = NotificationManager.notify(
      message(eventId: r'$third'),
      notifierOverride: notifier,
      decisionTimeoutOverride: limit,
    );
    try {
      await Future<void>.delayed(const Duration(milliseconds: 65));
      release[0].complete();
      await entered[1].future.timeout(const Duration(seconds: 2));
      await Future<void>.delayed(const Duration(milliseconds: 65));
      release[1].complete();
      await entered[2].future.timeout(const Duration(seconds: 2));
      await third;
      expect(
        clock.elapsed,
        lessThan(const Duration(milliseconds: 310)),
        reason: 'the third caller must not restart its budget at each owner',
      );
      expect(plugin.shown, 3);
    } finally {
      for (final gate in release) {
        if (!gate.isCompleted) gate.complete();
      }
      await Future.wait([first, second]);
    }
  });
}
