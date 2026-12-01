import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/components/gif/gif_search_result.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';
import 'package:intergalactic/client/components/gif/klipy_native_observation.dart';
import 'package:intergalactic/client/components/gif/klipy_v2_client.dart';
import 'package:intergalactic/client/matrix/components/gif/matrix_gif_component.dart';
import 'package:intergalactic/client/matrix/matrix_client.dart';
import 'package:intergalactic/client/matrix/matrix_room.dart';
import 'package:intergalactic/client/matrix/timeline_events/matrix_timeline_event_message.dart';
import 'package:intergalactic/client/timeline_events/timeline_event.dart';
import 'package:intergalactic/config/app_globals.dart';
import 'package:intergalactic/config/gif_api_key_store.dart';
import 'package:intergalactic/ui/molecules/klipy_message_card.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await preferences.init();
    await preferences.gifSearchEnabled.set(true);
    await GifApiKeyStore.setDirectSearchConsent(true);
  });

  test(
    'blank queries use Featured and nonblank search preserves input',
    () async {
      final requests = <Uri>[];
      final sdk = _SdkClient();
      final component = MatrixGifComponent(
        _AppClient(sdk),
        _AppRoom(_SdkRoom(sdk)),
        directClient: KlipyV2Client(
          credential: 'synthetic-only',
          request: (uri) async {
            requests.add(uri);
            return {'results': <Object>[]};
          },
        ),
      );
      expect(await component.search(' \t '), isEmpty);
      expect(requests.single.path, '/v2/featured');
      expect(requests.single.queryParameters.containsKey('q'), isFalse);
      expect(await component.search(' original query '), isEmpty);
      expect(requests.last.path, '/v2/search');
      expect(requests.last.queryParameters['q'], ' original query ');
      await GifApiKeyStore.setDirectSearchConsent(false);
      await expectLater(component.search(' '), throwsA(isA<KlipyRefusal>()));
      expect(requests, hasLength(2));
    },
  );

  test(
    'observer confirms only after a non-null SDK send result, before reporting',
    () async {
      for (final outcome in ['success', 'null', 'failure']) {
        final observation = KlipyNativeObservation();
        final sdk = _SdkClient();
        final room = _MarkerRoom(sdk, outcome);
        var reports = 0;
        final api = KlipyV2Client(
          credential: 'synthetic-only',
          nativeObservation: observation,
          request: (uri) async {
            if (uri.path == '/v2/registershare') {
              expect(observation.confirmed, 1);
              reports++;
              return {'result': true, 'data': []};
            }
            return {
              'results': [
                {
                  'id': 'selected',
                  'media_formats': {
                    'gif': {
                      'url': 'https://static.klipy.com/public.gif',
                      'dims': [1, 1],
                    },
                  },
                },
              ],
            };
          },
        );
        final selected = (await api.search('synthetic-query')).items.single;
        final component = MatrixGifComponent(
          _AppClient(sdk),
          _AppRoom(room),
          nativeObservation: observation,
        );
        final sending = component.sendGif(selected, null);
        expect(observation.confirmed, 0, reason: 'send has not completed yet');
        if (outcome == 'success') {
          await sending;
          await Future<void>.delayed(Duration.zero);
          expect(observation.confirmed, 1);
          expect(reports, 1);
          // Injected response is NOT native HTTP or live acceptance proof.
          expect(observation.accepted, isFalse);
        } else {
          await expectLater(
            sending,
            throwsA(anyOf(isA<Exception>(), isA<StateError>())),
          );
          expect(observation.confirmed, 0);
          expect(reports, 0);
          expect(observation.reportStarted, 0);
        }
      }
    },
  );
  for (final revoked in ['none', 'search toggle', 'direct consent']) {
    test(
      'post-send report requires current search consent: $revoked',
      () async {
        final observation = KlipyNativeObservation();
        final sdk = _SdkClient();
        final release = Completer<void>();
        final room = _MarkerRoom(sdk, 'success')..sendWait = release.future;
        var reports = 0;
        final api = KlipyV2Client(
          credential: 'synthetic-only',
          nativeObservation: observation,
          request: (uri) async {
            if (uri.path == '/v2/registershare') {
              reports++;
              return {'result': true, 'data': []};
            }
            return {
              'results': [
                {
                  'id': 'selected',
                  'media_formats': {
                    'gif': {
                      'url': 'https://static.klipy.com/public.gif',
                      'dims': [1, 1],
                    },
                  },
                },
              ],
            };
          },
        );
        final selected = (await api.search('synthetic-query')).items.single;
        final component = MatrixGifComponent(
          _AppClient(sdk),
          _AppRoom(room),
          nativeObservation: observation,
        );
        final sending = component.sendGif(selected, null);
        await room.sendStarted.future;
        expect(sdk.sent, isEmpty);
        expect(reports, 0);
        if (revoked == 'search toggle') {
          await preferences.gifSearchEnabled.set(false);
        } else if (revoked == 'direct consent') {
          await GifApiKeyStore.setDirectSearchConsent(false);
        }
        release.complete();
        await sending;
        await pumpEventQueue();
        expect(sdk.sent, hasLength(1));
        expect(observation.confirmed, 1);
        expect(reports, revoked == 'none' ? 1 : 0);
      },
    );
  }

  test(
    'confirmed-share callback receives only a current successful send',
    () async {
      for (final outcome in ['success', 'null', 'failure', 'revoked']) {
        final sdk = _SdkClient();
        final room = _MarkerRoom(
          sdk,
          outcome == 'revoked' ? 'success' : outcome,
        );
        final release = Completer<void>();
        room.sendWait = release.future;
        var current = true;
        final reports = <String>[];
        var legacyReports = 0;
        final api = KlipyV2Client(
          credential: 'synthetic-only',
          request: (_) async => {
            'results': [
              {
                'id': 'selected',
                'media_formats': {
                  'gif': {
                    'url': 'https://static.klipy.com/public.gif',
                    'dims': [1, 1],
                  },
                },
              },
            ],
          },
        );
        final source = (await api.search('synthetic-query')).items.single;
        final selected = GifSearchResult(
          source.previewUrl,
          source.fullResUrl,
          source.x,
          source.y,
          source.mimeType,
          providerMessage: source.providerMessage,
          isCurrent: () => current,
          reportConfirmedShare: (id) async => reports.add(id),
          reportShare: () async => legacyReports++,
        );
        final sending = MatrixGifComponent(
          _AppClient(sdk),
          _AppRoom(room),
        ).sendGif(selected, null);
        await room.sendStarted.future;
        expect(reports, isEmpty);
        if (outcome == 'revoked') current = false;
        release.complete();
        if (outcome == 'null' || outcome == 'failure') {
          await expectLater(sending, throwsA(anything));
        } else {
          await sending;
        }
        await pumpEventQueue();
        expect(reports, outcome == 'success' ? [r'$sent-1'] : isEmpty);
        expect(
          legacyReports,
          0,
          reason: 'a confirmed report never uses both paths',
        );
        expect(
          sdk.sent.length,
          outcome == 'null' || outcome == 'failure' ? 0 : 1,
        );
      }
    },
  );

  test(
    'actual SDK send keeps exact body and explicit plain/reply/thread relations without upload',
    () async {
      final sdk = _SdkClient();
      final room = _SdkRoom(sdk);
      final component = MatrixGifComponent(_AppClient(sdk), _AppRoom(room));
      var reports = 0;
      final api = KlipyV2Client(
        credential: 'synthetic-client-key',
        request: (uri) async {
          if (uri.path == '/v2/registershare') {
            reports++;
            return {'result': true, 'data': []};
          }
          return {
            'results': [
              {
                'id': 'selected',
                'media_formats': {
                  'gif': {
                    'url': 'https://static.klipy.com/original.gif',
                    'dims': [1, 1],
                  },
                },
              },
            ],
          };
        },
      );
      final selected = (await api.featured()).items.single;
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
          'GIF from KLIPY\nhttps://static.klipy.com/original.gif',
        );
        expect(sent['msgtype'], 'm.text');
        expect(sent['m.relates_to'], value.relation);
        expect(sent.containsKey('format'), isFalse);
        expect(sent.containsKey('formatted_body'), isFalse);
        expect(sent.containsKey('url'), isFalse);
        expect(KlipyEnvelope.read(sent).message, isNotNull);
        expect(jsonEncode(sent), isNot(contains('synthetic-client-key')));
      }
      await Future<void>.delayed(Duration.zero);
      expect(sdk.sent.length, cases.length);
      expect(
        reports,
        cases.length,
        reason: 'one ephemeral report per deliberate completed send',
      );
      expect(
        sdk.unexpectedCalls,
        isEmpty,
        reason: 'no upload, download or network API besides sendMessage',
      );
      expect(room.sendingQueue, isEmpty);
    },
  );

  test(
    'real receiver terminates invalid claimed envelopes before attachments, formatting and links',
    () async {
      final sdk = _SdkClient();
      final room = _SdkRoom(sdk);
      for (final value in [
        null,
        'invalid',
        {'version': 999},
      ]) {
        final message = MatrixTimelineEventMessage(
          matrix.Event(
            content: {
              'msgtype': 'm.image',
              'body': 'https://untrusted.example/private',
              'url': 'mxc://untrusted.example/private',
              'format': 'org.matrix.custom.html',
              'formatted_body': '<img src="https://untrusted.example/private">',
              KlipyMessage.namespace: value,
            },
            type: 'm.room.message',
            eventId: r'$received',
            senderId: '@other:example.test',
            originServerTs: DateTime(2026),
            room: room,
          ),
          client: _AppClient(sdk),
        );
        expect(message.attachments, isNull);
        expect(message.getLinks(), isNull);
        expect(message.body, 'Unsupported KLIPY message');
        expect(message.formattedBody, 'Unsupported KLIPY message');
        expect(message.plainTextBody, 'Unsupported KLIPY message');
        final card = message.buildFormattedContent();
        expect(card, isA<KlipyMessageCard>());
        expect((card as KlipyMessageCard).message, isNull);
      }
      expect(sdk.unexpectedCalls, isEmpty);
    },
  );

  test(
    'valid received links use the provider card while ordinary URLs keep generic links',
    () {
      final sdk = _SdkClient();
      final room = _SdkRoom(sdk);
      final content = KlipyMessage.fromResult({
        'id': 'public',
        'media_formats': {
          'gif': {
            'url': 'https://static.klipy.com/public.gif',
            'dims': [1, 1],
          },
        },
      }, format: 'gif').toContent();
      MatrixTimelineEventMessage wrap(Map<String, dynamic> content) =>
          MatrixTimelineEventMessage(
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
      final provider = wrap(content);
      expect(
        (provider.buildFormattedContent() as KlipyMessageCard).timeline,
        isTrue,
      );
      expect(provider.getLinks(), isNull);
      expect(provider.attachments, isNull);
      expect(
        (provider.buildFormattedContent() as KlipyMessageCard)
            .message!
            .mediaUrl,
        'https://static.klipy.com/public.gif',
      );
      expect(
        wrap({
          'msgtype': 'm.text',
          'body': 'https://example.org/page',
        }).getLinks(),
        [Uri.parse('https://example.org/page')],
      );
      expect(sdk.unexpectedCalls, isEmpty);
    },
  );

  test(
    'legacy setup never constructs a direct client and consent revocation fences an in-flight feed',
    () async {
      final sdk = _SdkClient();
      await GifApiKeyStore.setApiKey('synthetic-legacy-key');
      await GifApiKeyStore.setRelayBaseUrl('https://example.test/old-relay');
      final unavailable = MatrixGifComponent(
        _AppClient(sdk),
        _AppRoom(_SdkRoom(sdk)),
      );
      await expectLater(
        unavailable.search('hello'),
        throwsA(isA<KlipyRefusal>()),
      );
      final gate = Completer<Map<String, dynamic>>();
      final api = KlipyV2Client(
        credential: 'synthetic-approved-key',
        request: (_) => gate.future,
      );
      final component = MatrixGifComponent(
        _AppClient(sdk),
        _AppRoom(_SdkRoom(sdk)),
        directClient: api,
      );
      final pending = component.search('hello');
      final assertion = expectLater(pending, throwsA(isA<KlipyRefusal>()));
      await GifApiKeyStore.setDirectSearchConsent(false);
      gate.complete({'results': []});
      await assertion;
      expect(GifApiKeyStore.apiKey, 'synthetic-legacy-key');
      expect(
        GifApiKeyStore.savedRelayBaseUrl,
        'https://example.test/old-relay',
      );
      expect(sdk.sent, isEmpty);
    },
  );

  test(
    'receiver presentation keys bind account room and event, not only provider URL',
    () {
      final sdk = _SdkClient();
      final client = _AppClient(sdk);
      final room = _SdkRoom(sdk);
      final content = KlipyMessage.fromResult({
        'id': 'public',
        'media_formats': {
          'gif': {
            'url': 'https://static.klipy.com/public.gif',
            'dims': [1, 1],
          },
        },
      }, format: 'gif').toContent();
      KlipyMessageCard card(
        MatrixClient account,
        matrix.Room room,
        String eventId,
      ) =>
          MatrixTimelineEventMessage(
                matrix.Event(
                  content: content,
                  type: 'm.room.message',
                  eventId: eventId,
                  senderId: '@sender:example.test',
                  originServerTs: DateTime(2026),
                  room: room,
                ),
                client: account,
              ).buildFormattedContent()
              as KlipyMessageCard;
      final first = card(client, room, r'$one');
      final reparse = card(client, room, r'$one');
      expect(first.key, isNotNull);
      expect(reparse.key, first.key);
      expect(identical(first.message, reparse.message), isFalse);
      expect(card(client, room, r'$two').key, isNot(first.key));
      expect(card(_AppClient(sdk), room, r'$one').key, isNot(first.key));
      expect(
        card(
          client,
          matrix.Room(id: '!other:example.test', client: sdk),
          r'$one',
        ).key,
        isNot(first.key),
      );
    },
  );
}

class _MarkerRoom extends _SdkRoom {
  final String outcome;
  final sendStarted = Completer<void>();
  Future<void>? sendWait;
  _MarkerRoom(super.client, this.outcome);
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
    if (!sendStarted.isCompleted) sendStarted.complete();
    await sendWait;
    await Future<void>.delayed(Duration.zero);
    if (outcome == 'failure') throw StateError('synthetic send failure');
    if (outcome == 'null') return null;
    return super.sendEvent(content, type: type);
  }
}

class _AppClient implements MatrixClient {
  @override
  String get identifier => '@synthetic:example.test';
  final matrix.Client sdk;
  _AppClient(this.sdk);
  @override
  matrix.Client getMatrixClient() => sdk;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AppRoom implements MatrixRoom {
  @override
  final matrix.Room matrixRoom;
  _AppRoom(this.matrixRoom);
  @override
  void requireEncryptedSendAvailability() {
    // This wire-format fixture deliberately uses an unencrypted SDK room.
    // Actual encrypted admission is covered with the real MatrixRoom adapter.
    expect(matrixRoom.encrypted, isFalse);
  }

  @override
  get timeline => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Only local-echo display is disabled; the pinned SDK's mutation, queue and
// _sendContent path execute unchanged, ending at a synthetic sendMessage sink.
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
    return '\$sent-${sent.length}';
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    unexpectedCalls.add(invocation.memberName);
    return super.noSuchMethod(invocation);
  }
}

class _Reply implements TimelineEvent {
  @override
  final String eventId;
  _Reply(this.eventId);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
