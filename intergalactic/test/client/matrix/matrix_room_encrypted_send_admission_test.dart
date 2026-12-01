import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/matrix/matrix_attachment.dart';
import 'package:intergalactic/client/matrix/matrix_client.dart';
import 'package:intergalactic/client/matrix/matrix_room.dart';
import 'package:intergalactic/client/matrix/vodozemac_single_flight.dart';
import 'package:intergalactic/client/timeline_events/timeline_event.dart';
import 'package:intergalactic/main.dart' as globals;
import 'package:matrix/matrix.dart' as matrix;
import 'package:matrix/src/utils/cached_stream_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late EncryptionAvailability previousAvailability;
  final fixtures = <_Fixture>[];

  setUp(() async {
    previousAvailability = MatrixClient.encryptionAvailability.value;
    SharedPreferences.setMockInitialValues({});
    await globals.preferences.init();
  });

  tearDown(() async {
    for (final fixture in fixtures) {
      await fixture.room.close();
      fixture.sdk.onRoomState.close();
      fixture.sdk.onSync.close();
      fixture.sdk.onTimelineEvent.close();
      fixture.sdk.onNotification.close();
    }
    fixtures.clear();
    MatrixClient.encryptionAvailability.value = previousAvailability;
  });

  _Fixture make({bool encrypted = true, bool accountReady = true}) {
    final fixture = _Fixture(encrypted, accountReady);
    fixtures.add(fixture);
    return fixture;
  }

  for (final state in [
    EncryptionAvailability.pending,
    EncryptionAvailability.unavailable,
  ]) {
    test(
      '$state refuses encrypted text/files before any SDK side effect',
      () async {
        final fixture = make();
        MatrixClient.encryptionAvailability.value = state;
        await expectLater(
          fixture.room.sendMessage(
            message: 'synthetic',
            inReplyTo: _Reply(),
            processedAttachments: [_file()],
          ),
          throwsStateError,
        );
        expect(fixture.sdkRoom.lookups, 0);
        expect(fixture.sdkRoom.files, isEmpty);
        expect(fixture.sdkRoom.messages, isEmpty);
      },
    );
  }

  test(
    'ready process crypto admits encrypted text and files for the ready account',
    () async {
      final fixture = make();
      MatrixClient.encryptionAvailability.value = EncryptionAvailability.ready;
      await fixture.room.sendMessage(
        message: 'synthetic',
        processedAttachments: [_file()],
      );
      expect(fixture.sdkRoom.files, hasLength(1));
      expect(fixture.sdkRoom.messages.single['body'], 'synthetic');
      expect(
        fixture.sdkRoom.messages.single['msgtype'],
        matrix.MessageTypes.Text,
      );
    },
  );

  test(
    'ready process state cannot authorize a different account with crypto disabled',
    () async {
      final readyAccount = make();
      final unavailableAccount = make(accountReady: false);
      MatrixClient.encryptionAvailability.value = EncryptionAvailability.ready;
      await expectLater(
        unavailableAccount.room.sendMessage(
          message: 'synthetic',
          processedAttachments: [_file()],
        ),
        throwsStateError,
      );
      expect(unavailableAccount.sdkRoom.files, isEmpty);
      expect(unavailableAccount.sdkRoom.messages, isEmpty);
      await readyAccount.room.sendMessage(message: 'synthetic');
      expect(readyAccount.sdkRoom.messages, hasLength(1));
    },
  );

  for (final state in EncryptionAvailability.values) {
    test('unencrypted text/files remain available during $state', () async {
      final fixture = make(encrypted: false, accountReady: false);
      MatrixClient.encryptionAvailability.value = state;
      await fixture.room.sendMessage(
        message: 'synthetic',
        processedAttachments: [_file()],
      );
      expect(fixture.sdkRoom.files, hasLength(1));
      expect(fixture.sdkRoom.messages, hasLength(1));
    });
  }

  test('availability is rechecked after asynchronous reply lookup', () async {
    final fixture = make();
    MatrixClient.encryptionAvailability.value = EncryptionAvailability.ready;
    final gate = Completer<matrix.Event?>();
    fixture.sdkRoom.replyGate = gate;
    final pending = fixture.room.sendMessage(
      message: 'synthetic',
      inReplyTo: _Reply(),
      processedAttachments: [_file()],
    );
    final refusal = expectLater(pending, throwsStateError);
    await fixture.sdkRoom.lookupStarted.future;
    MatrixClient.encryptionAvailability.value =
        EncryptionAvailability.unavailable;
    gate.complete(null);
    await refusal;
    expect(fixture.sdkRoom.files, isEmpty);
    expect(fixture.sdkRoom.messages, isEmpty);
  });

  test(
    'target account readiness is rechecked before text following an awaited file send',
    () async {
      final fixture = make();
      MatrixClient.encryptionAvailability.value = EncryptionAvailability.ready;
      final gate = Completer<String?>();
      fixture.sdkRoom.fileGate = gate;
      final pending = fixture.room.sendMessage(
        message: 'synthetic',
        processedAttachments: [_file()],
      );
      final refusal = expectLater(pending, throwsStateError);
      await fixture.sdkRoom.fileStarted.future;
      fixture.sdk.encryptionEnabled = false;
      gate.complete(null);
      await refusal;
      expect(fixture.sdkRoom.files, hasLength(1));
      expect(fixture.sdkRoom.messages, isEmpty);
    },
  );

  test('every attachment dispatch rechecks the target account', () async {
    final fixture = make();
    MatrixClient.encryptionAvailability.value = EncryptionAvailability.ready;
    fixture.sdkRoom.onFile = () => fixture.sdk.encryptionEnabled = false;
    await expectLater(
      fixture.room.sendMessage(processedAttachments: [_file(), _file()]),
      throwsStateError,
    );
    expect(fixture.sdkRoom.files, hasLength(1));
    expect(fixture.sdkRoom.messages, isEmpty);
  });
}

MatrixProcessedAttachment _file() => MatrixProcessedAttachment(
  matrix.MatrixFile(
    bytes: Uint8List.fromList([1, 2, 3]),
    name: 'synthetic.txt',
  ),
);

class _Fixture {
  _Fixture(bool encrypted, bool accountReady) {
    sdk.encryptionEnabled = accountReady;
    sdkRoom = _SdkRoom(sdk, encrypted);
    room = MatrixRoom(_Client(sdk), sdkRoom, sdk);
  }
  final sdk = _SdkClient();
  late final _SdkRoom sdkRoom;
  late final MatrixRoom room;
}

class _Client implements MatrixClient {
  _Client(this.matrixClient);
  @override
  final matrix.Client matrixClient;
  @override
  String get identifier => 'synthetic';
  @override
  bool get firstSyncComplete => false;
  @override
  matrix.Client getMatrixClient() => matrixClient;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _SdkClient implements matrix.Client {
  @override
  bool encryptionEnabled = true;
  @override
  String get userID => '@synthetic:example.org';
  @override
  final onRoomState =
      CachedStreamController<
        ({String roomId, matrix.StrippedStateEvent state})
      >();
  @override
  final onSync = CachedStreamController<matrix.SyncUpdate>();
  @override
  final onTimelineEvent = CachedStreamController<matrix.Event>();
  @override
  final onNotification = CachedStreamController<matrix.Event>();
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _SdkRoom implements matrix.Room {
  _SdkRoom(this.client, this.encrypted);
  @override
  final _SdkClient client;
  @override
  final bool encrypted;
  @override
  String get id => '!synthetic:example.org';
  @override
  String get name => 'Synthetic';
  @override
  String getLocalizedDisplayname([dynamic i18n, dynamic fallback]) => name;
  @override
  matrix.Event? get lastEvent => null;
  @override
  Map<String, Map<String, matrix.StrippedStateEvent>> get states => const {};
  @override
  Map<String, matrix.BasicEvent> get roomAccountData => const {};
  @override
  matrix.Membership get membership => matrix.Membership.join;
  @override
  bool get isSpace => false;
  @override
  bool get isDirectChat => false;
  @override
  Uri? get avatar => null;
  @override
  Future<void> postLoad() async {}

  final messages = <Map<String, dynamic>>[];
  final files = <matrix.MatrixFile>[];
  var lookups = 0;
  final lookupStarted = Completer<void>();
  final fileStarted = Completer<void>();
  Completer<matrix.Event?>? replyGate;
  Completer<String?>? fileGate;
  void Function()? onFile;

  @override
  Future<matrix.Event?> getEventById(String eventId) async {
    lookups++;
    if (!lookupStarted.isCompleted) lookupStarted.complete();
    return await replyGate?.future;
  }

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
    messages.add(Map.of(content));
    return null;
  }

  @override
  Future<String?> sendFileEvent(
    matrix.MatrixFile file, {
    String? txid,
    matrix.Event? inReplyTo,
    String? editEventId,
    int? shrinkImageMaxDimension,
    matrix.MatrixImageFile? thumbnail,
    Map<String, dynamic>? extraContent,
    String? threadRootEventId,
    String? threadLastEventId,
    bool displayPendingEvent = true,
  }) async {
    files.add(file);
    if (!fileStarted.isCompleted) fileStarted.complete();
    onFile?.call();
    return await fileGate?.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Reply implements TimelineEvent {
  @override
  String get eventId => r'$synthetic';
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
