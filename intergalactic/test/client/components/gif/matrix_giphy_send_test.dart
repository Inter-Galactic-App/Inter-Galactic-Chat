import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/gif_account_runtime.dart';
import 'package:intergalactic/client/components/gif/gif_search_result.dart';
import 'package:intergalactic/client/components/gif/giphy_message.dart';
import 'package:intergalactic/client/components/gif/giphy_v1_client.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';
import 'package:intergalactic/client/matrix/components/gif/matrix_gif_component.dart';
import 'package:intergalactic/client/matrix/matrix_client.dart';
import 'package:intergalactic/client/matrix/matrix_room.dart';
import 'package:intergalactic/client/matrix/timeline_events/matrix_timeline_event_message.dart';
import 'package:intergalactic/client/timeline_events/timeline_event.dart';
import 'package:intergalactic/config/app_globals.dart';
import 'package:intergalactic/config/gif_api_key_store.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:shared_preferences/shared_preferences.dart';

const _key = 'synthetic-giphy-client-key';
const _registration = 'AAAAAAAAAAAAAAAAAAAAAA';
const _query = 'synthetic private search text';

Future<GifSearchResult> _selection(
  List<Uri> calls,
  bool Function() current, {
  bool failReport = false,
}) async {
  final api = GiphyV1Client(
    credential: _key,
    registrationId: _registration,
    isCurrent: current,
    request: (uri) async {
      calls.add(uri);
      if (uri.host == 'giphy-analytics.giphy.com') {
        if (failReport) throw StateError('synthetic report failure');
        return const GiphyReply(200, null);
      }
      final image = {
        'url':
            'https://media1.giphy.com/media/AbC123/200.gif?cid=opaque%3Dsource&rid=giphy.gif&ct=g',
        'width': '20',
        'height': '10',
        'size': '100',
      };
      return GiphyReply(200, {
        'data': [
          {
            'type': 'gif',
            'id': 'AbC123',
            'url': 'https://giphy.com/gifs/greeting-AbC123',
            'title': 'A wave',
            'images': {'fixed_width_small': image, 'fixed_width': image},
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
        ],
        'pagination': {'offset': 0, 'count': 1, 'total_count': 1},
        'meta': {'status': 200},
      });
    },
  );
  final selected = (await api.search(_query)).items.single;
  calls.clear();
  return GifSearchResult(
    Uri.parse(selected.preview.mediaUrl),
    Uri.parse(selected.media.mediaUrl),
    selected.media.width.toDouble(),
    selected.media.height.toDouble(),
    'image/gif',
    giphyResult: selected,
    isCurrent: current,
    mediaFetch: (_) async =>
        throw StateError('Matrix link send must not fetch media'),
    reportShare: () async =>
        throw StateError('GIPHY must not use legacy reportShare'),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await preferences.init();
    await preferences.gifSearchEnabled.set(true);
    await GifApiKeyStore.setDirectSearchConsent(false);
  });

  test(
    'actual SDK sends exact GIPHY ID/link envelope and explicit reply/thread relations without upload',
    () async {
      final calls = <Uri>[];
      final runtime = _Runtime();
      final selected = await _selection(calls, () => runtime.isCurrent);
      runtime.accepted = selected;
      final sdk = _SdkClient();
      final room = _SdkRoom(sdk);
      final component = MatrixGifComponent(
        _AppClient(sdk),
        _AppRoom(room),
        runtime: runtime,
      );
      final cases =
          <
            ({
              String? root,
              String? last,
              String? reply,
              Map<String, dynamic>? relation,
            })
          >[
            (root: null, last: null, reply: null, relation: null),
            (
              root: null,
              last: null,
              reply: r'$reply',
              relation: {
                'm.in_reply_to': {'event_id': r'$reply'},
              },
            ),
            (
              root: r'$root',
              last: null,
              reply: null,
              relation: {
                'rel_type': 'm.thread',
                'event_id': r'$root',
                'is_falling_back': true,
              },
            ),
            (
              root: r'$root',
              last: r'$last',
              reply: null,
              relation: {
                'rel_type': 'm.thread',
                'event_id': r'$root',
                'is_falling_back': true,
                'm.in_reply_to': {'event_id': r'$last'},
              },
            ),
            (
              root: r'$root',
              last: r'$last',
              reply: r'$reply',
              relation: {
                'rel_type': 'm.thread',
                'event_id': r'$root',
                'is_falling_back': false,
                'm.in_reply_to': {'event_id': r'$reply'},
              },
            ),
            (
              root: r'$root',
              last: r'$root',
              reply: r'$root',
              relation: {
                'rel_type': 'm.thread',
                'event_id': r'$root',
                'is_falling_back': false,
                'm.in_reply_to': {'event_id': r'$root'},
              },
            ),
          ];
      final permitted = selected.giphyResult!.message.toContent();
      for (final value in cases) {
        await component.sendGif(
          selected,
          value.reply == null ? null : _Reply(value.reply!),
          threadRootEventId: value.root,
          threadLastEventId: value.last,
        );
        final sent = sdk.sent.last;
        expect(
          sent['body'],
          'GIF from GIPHY\nhttps://giphy.com/gifs/greeting-AbC123',
        );
        expect(sent['msgtype'], 'm.text');
        expect(sent[GiphyMessage.namespace], permitted[GiphyMessage.namespace]);
        expect(sent['m.relates_to'], value.relation);
        expect(sent.keys.toSet(), {
          'body',
          'msgtype',
          GiphyMessage.namespace,
          if (value.relation != null) 'm.relates_to',
        });
        expect(GiphyEnvelope.read(sent).message, isNotNull);
        final encoded = jsonEncode(sent);
        for (final forbidden in [
          _key,
          _registration,
          _query,
          'media1.giphy.com',
          '?cid=',
          'opaque',
          'api_key',
          'customer_id',
          'analytics_response_payload',
          'formatted_body',
          'mxc://',
        ]) {
          expect(encoded, isNot(contains(forbidden)));
        }
      }
      await pumpEventQueue();
      expect(sdk.sent, hasLength(cases.length));
      expect(calls, hasLength(cases.length));
      for (final uri in calls) {
        expect(uri.host, 'giphy-analytics.giphy.com');
        expect(uri.queryParameters['action_type'], 'SENT');
        expect(uri.queryParameters['customer_id'], _registration);
        expect(uri.queryParameters.containsKey('api_key'), isFalse);
      }
      expect(
        sdk.unexpectedCalls,
        isEmpty,
        reason:
            'SDK sendMessage is the only external sink; no upload or media fetch',
      );
      expect(room.sendingQueue, isEmpty);
    },
  );

  for (final outcome in [
    'confirmed',
    'null',
    'throw',
    'stale',
    'runtime-removed',
    'result-revoked',
  ]) {
    test(
      'only current confirmed SDK completion reports, without replay: $outcome',
      () async {
        final calls = <Uri>[];
        var resultCurrent = true;
        final runtime = _Runtime();
        final selected = await _selection(
          calls,
          () => resultCurrent && runtime.isCurrent,
        );
        runtime.accepted = selected;
        GifAccountRuntime? active = runtime;
        final sdk = _SdkClient();
        final room = _OutcomeRoom(sdk, outcome);
        room.afterSend = () {
          if (outcome == 'stale') runtime.current = false;
          if (outcome == 'runtime-removed') active = null;
          if (outcome == 'result-revoked') resultCurrent = false;
        };
        final component = MatrixGifComponent(
          _AppClient(sdk),
          _AppRoom(room),
          runtimeProvider: () => active,
        );
        final release = Completer<void>();
        room.wait = release.future;
        final sending = component.sendGif(selected, null);
        await room.started.future;
        expect(calls, isEmpty);
        expect(sdk.sent, isEmpty);
        release.complete();
        if (outcome == 'null' || outcome == 'throw') {
          await expectLater(
            sending,
            throwsA(anyOf(isA<GifSendException>(), isA<StateError>())),
          );
        } else {
          expect(
            await sending,
            isNull,
            reason: 'the SDK event lookup is deliberately absent',
          );
        }
        await pumpEventQueue();
        expect(calls, hasLength(outcome == 'confirmed' ? 1 : 0));
        expect(
          sdk.sent,
          hasLength(outcome == 'null' || outcome == 'throw' ? 0 : 1),
        );
        expect(room.sendCalls, 1);
        expect(sdk.unexpectedCalls, isEmpty);
      },
    );
  }

  test('report failure cannot retry a confirmed Matrix transaction', () async {
    final calls = <Uri>[];
    final runtime = _Runtime();
    final selected = await _selection(
      calls,
      () => runtime.isCurrent,
      failReport: true,
    );
    runtime.accepted = selected;
    final sdk = _SdkClient();
    final component = MatrixGifComponent(
      _AppClient(sdk),
      _AppRoom(_SdkRoom(sdk)),
      runtime: runtime,
    );
    await component.sendGif(selected, null);
    await pumpEventQueue();
    expect(sdk.sent, hasLength(1));
    expect(calls, hasLength(1));
    expect(calls.single.queryParameters['action_type'], 'SENT');
    expect(sdk.unexpectedCalls, isEmpty);
  });

  test(
    'same confirmed Matrix event ID is reported once across repeated confirmation',
    () async {
      final calls = <Uri>[];
      final runtime = _Runtime();
      final selected = await _selection(calls, () => runtime.isCurrent);
      runtime.accepted = selected;
      final sdk = _SdkClient()..eventIdOverride = r'$same-confirmed-event';
      final component = MatrixGifComponent(
        _AppClient(sdk),
        _AppRoom(_SdkRoom(sdk)),
        runtime: runtime,
      );
      await component.sendGif(selected, null);
      await component.sendGif(selected, null);
      await pumpEventQueue();
      expect(
        sdk.sent,
        hasLength(2),
        reason: 'two explicit calls, no automatic replay',
      );
      expect(
        calls,
        hasLength(1),
        reason: 'one report for the same confirmed event',
      );
    },
  );

  test('outgoing mixed provider result refuses before SDK dispatch', () async {
    final calls = <Uri>[];
    final runtime = _Runtime();
    final selected = await _selection(calls, () => true);
    final mixed = GifSearchResult(
      selected.previewUrl,
      selected.fullResUrl,
      selected.x,
      selected.y,
      selected.mimeType,
      giphyResult: selected.giphyResult,
      providerMessage: KlipyMessage.fromResult({
        'id': 'klipy',
        'media_formats': {
          'gif': {
            'url': 'https://static.klipy.com/public.gif',
            'dims': [1, 1],
          },
        },
      }, format: 'gif'),
    );
    runtime.accepted = mixed;
    final sdk = _SdkClient();
    final component = MatrixGifComponent(
      _AppClient(sdk),
      _AppRoom(_SdkRoom(sdk)),
      runtime: runtime,
    );
    await expectLater(
      component.sendGif(mixed, null),
      throwsA(isA<KlipyRefusal>()),
    );
    expect(sdk.sent, isEmpty);
    expect(calls, isEmpty);
    expect(sdk.unexpectedCalls, isEmpty);
  });

  test(
    'received GIPHY links bypass generic preview discovery while ordinary links remain ordinary',
    () async {
      final selected = await _selection([], () => true);
      final sdk = _SdkClient();
      final room = _SdkRoom(sdk);
      final received = _received(
        selected.giphyResult!.message.toContent(),
        sdk,
        room,
      );
      expect(received.getLinks(), isNull);
      expect(received.attachments, isNull);
      expect(
        received.body,
        'GIF from GIPHY\nhttps://giphy.com/gifs/greeting-AbC123',
      );
      expect(received.giphyEnvelope().message, isNotNull);
      expect(received.buildFormattedContent(), isA<StreamBuilder<void>>());
      expect(
        _received(
          {'msgtype': 'm.text', 'body': 'https://example.org/page'},
          sdk,
          room,
        ).getLinks(),
        [Uri.parse('https://example.org/page')],
      );
      expect(sdk.unexpectedCalls, isEmpty);
    },
  );

  test(
    'otherwise valid mixed provider namespaces remain unavailable',
    () async {
      final selected = await _selection([], () => true);
      final content = Map<String, dynamic>.from(
        selected.giphyResult!.message.toContent(),
      );
      final klipy = KlipyMessage.fromResult({
        'id': 'klipy',
        'media_formats': {
          'gif': {
            'url': 'https://static.klipy.com/public.gif',
            'dims': [1, 1],
          },
        },
      }, format: 'gif');
      content[KlipyMessage.namespace] = klipy
          .toContent()[KlipyMessage.namespace];
      final sdk = _SdkClient();
      final received = _received(content, sdk, _SdkRoom(sdk));
      expect(received.attachments, isNull);
      expect(received.getLinks(), isNull);
      expect(received.body, 'Unsupported GIPHY message');
      expect(
        (received.buildFormattedContent() as Text).data,
        'Unsupported GIPHY message',
      );
      expect(sdk.unexpectedCalls, isEmpty);
    },
  );

  for (final invalid in ['null', 'string', 'version', 'mixed']) {
    test(
      'invalid or mixed received GIPHY envelope is unavailable before attachments/formatting/links: $invalid',
      () async {
        final selected = await _selection([], () => true);
        final sdk = _SdkClient();
        final room = _SdkRoom(sdk);
        final Object? value = switch (invalid) {
          'null' => null,
          'string' => 'invalid',
          'version' => {'version': 999},
          _ =>
            selected.giphyResult!.message.toContent()[GiphyMessage.namespace],
        };
        final received = _received(
          {
            'msgtype': 'm.image',
            'body': 'https://untrusted.example/private',
            'url': 'mxc://untrusted.example/private',
            'format': 'org.matrix.custom.html',
            'formatted_body': '<img src="https://untrusted.example/private">',
            GiphyMessage.namespace: value,
            if (invalid == 'mixed') KlipyMessage.namespace: {'version': 999},
          },
          sdk,
          room,
        );
        expect(received.attachments, isNull);
        expect(received.getLinks(), isNull);
        expect(received.body, 'Unsupported GIPHY message');
        expect(received.formattedBody, 'Unsupported GIPHY message');
        expect(received.plainTextBody, 'Unsupported GIPHY message');
        expect(
          (received.buildFormattedContent() as Text).data,
          'Unsupported GIPHY message',
        );
        expect(sdk.unexpectedCalls, isEmpty);
      },
    );
  }
}

MatrixTimelineEventMessage _received(
  Map<String, dynamic> content,
  _SdkClient sdk,
  _SdkRoom room,
) => MatrixTimelineEventMessage(
  matrix.Event(
    content: content,
    type: 'm.room.message',
    eventId: r'$received',
    senderId: '@other:example.test',
    originServerTs: DateTime(2026),
    room: room,
  ),
  client: _AppClient(sdk),
);

// Only account admission is fake. The component and actual pinned SDK room
// mutation/queue/sendContent path execute against a synthetic sendMessage sink.
class _Runtime implements GifAccountRuntime {
  bool current = true;
  GifSearchResult? accepted;
  @override
  bool get isCurrent => current;
  @override
  bool canSend(GifSearchResult value) =>
      current &&
      identical(value, accepted) &&
      value.allowSend &&
      (value.isCurrent?.call() ?? true);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OutcomeRoom extends _SdkRoom {
  _OutcomeRoom(super.client, this.outcome);
  final String outcome;
  final started = Completer<void>();
  Future<void>? wait;
  void Function()? afterSend;
  int sendCalls = 0;
  @override
  Future<String?> sendEvent(
    Map<String, dynamic> content, {
    String type = matrix.EventTypes.Message,
    String? txid,
    matrix.Event? inReplyTo,
    String? editEventId,
    String? threadRootEventId,
    String? threadLastEventId,
    bool displayPendingEvent = true,
  }) async {
    sendCalls++;
    if (!started.isCompleted) started.complete();
    await wait;
    if (outcome == 'throw') throw StateError('synthetic send failure');
    if (outcome == 'null') return null;
    final id = await super.sendEvent(content, type: type);
    afterSend?.call();
    return id;
  }
}

class _AppClient implements MatrixClient {
  _AppClient(this.sdk);
  final matrix.Client sdk;
  @override
  String get identifier => '@synthetic:example.test';
  @override
  matrix.Client getMatrixClient() => sdk;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AppRoom implements MatrixRoom {
  _AppRoom(this.matrixRoom);
  @override
  final matrix.Room matrixRoom;
  @override
  void requireEncryptedSendAvailability() =>
      expect(matrixRoom.encrypted, isFalse);
  @override
  get timeline => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SdkRoom extends matrix.Room {
  _SdkRoom(matrix.Client client)
    : super(id: '!room:example.test', client: client);
  @override
  Future<String?> sendEvent(
    Map<String, dynamic> content, {
    String type = matrix.EventTypes.Message,
    String? txid,
    matrix.Event? inReplyTo,
    String? editEventId,
    String? threadRootEventId,
    String? threadLastEventId,
    bool displayPendingEvent = true,
  }) => super.sendEvent(
    content,
    type: type,
    txid: txid,
    inReplyTo: inReplyTo,
    editEventId: editEventId,
    threadRootEventId: threadRootEventId,
    threadLastEventId: threadLastEventId,
    displayPendingEvent: false,
  );
  @override
  Future<matrix.Event?> getEventById(String eventID) async => null;
}

class _SdkClient implements matrix.Client {
  final sent = <Map<String, dynamic>>[];
  final unexpectedCalls = <Symbol>[];
  String? eventIdOverride;
  @override
  String get userID => '@sender:example.test';
  @override
  Duration get sendTimelineEventTimeout => const Duration(seconds: 1);
  @override
  String generateUniqueTransactionId() => 'tx-${sent.length}';
  @override
  Future<String> sendMessage(
    String roomId,
    String eventType,
    String txnId,
    Map<String, Object?> body,
  ) async {
    expect(roomId, '!room:example.test');
    expect(eventType, matrix.EventTypes.Message);
    sent.add(jsonDecode(jsonEncode(body)) as Map<String, dynamic>);
    return eventIdOverride ?? '\$sent-${sent.length}';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpectedCalls.add(invocation.memberName);
    return super.noSuchMethod(invocation);
  }
}

class _Reply implements TimelineEvent {
  _Reply(this.eventId);
  @override
  final String eventId;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
