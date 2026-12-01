// Drift exposes resolvedEngine as internal, but the isolated writer uses its
// identity to reject writes that escape a transaction or change attachment.
// ignore_for_file: avoid_print, depend_on_referenced_packages, implementation_imports, invalid_use_of_internal_member

library matrix_dart_sdk_drift_db;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:matrix/encryption/utils/olm_session.dart';
import 'package:matrix/encryption/utils/outbound_group_session.dart';
import 'package:matrix/encryption/utils/ssss_cache.dart';
import 'package:matrix/encryption/utils/managed_inbound_session_persistence.dart';
import 'package:matrix/encryption/utils/stored_inbound_group_session.dart';
import 'package:matrix/matrix.dart';
import 'package:matrix/src/utils/queued_to_device_event.dart';
import 'package:matrix_dart_sdk_drift_db/database.dart';
import 'package:matrix_dart_sdk_drift_db/managed_inbound_writer_authority.dart';

typedef DatabaseBenchmarkFunction = Future<T> Function<T>(
  String name,
  Future<T> Function() func, [
  int? itemCount,
]);

class _InboundTransaction {
  _InboundTransaction(this.engine, this.parent, this.attachment);

  final Object engine;
  final _InboundTransaction? parent;
  final Object? attachment;
  _InboundTransaction get root => parent?.root ?? this;
  final stagedSessions = <(String, String)>{};
  bool childActive = false;
  bool authWrite = false;
  final ownershipChecks = <bool Function()>[];
  final commits = <void Function()>[];
  final rollbacks = <void Function()>[];
  bool active = true;
}

class MatrixSdkDriftDatabase
    implements DatabaseApi, IsolatedInboundSessionPersistence {
  @override
  int get maxFileSize => 0;

  @override
  bool get supportsFileStoring => false;

  MatrixSdkDriftDBImplementation _db;

  // Managed mode restricts inbound writes to one physical attachment.
  @override
  final bool isolatedInboundSessions;
  @override
  final bool inboundUsesLoginLifetime;
  Object _physicalGeneration = Object();
  @override
  Object get inboundPhysicalGeneration => _physicalGeneration;
  final ManagedInboundWriterAuthority? _managedAuthority;
  Object? _managedAttachment;
  (String, String, String)? _loginBinding;
  Future<void>? _closed;
  bool _inboundUsable = true;
  bool _clearedForNextLogin = false;
  final _inboundZone = Object();
  bool _inboundBusy = false;
  Completer<void>? _inboundSettlement;
  Future<void>? _ownedClear;
  int _inboundEpoch = 0;
  Object? _inboundOwner;
  Object? _authWriter;

  @override
  int get inboundEpoch => _inboundEpoch;

  @override
  bool bindInboundOwner(Object owner) {
    if (!inboundGenerationUsable) return false;
    _inboundOwner ??= owner;
    return identical(_inboundOwner, owner);
  }

  void _verifyInboundOwner(Object owner) {
    if (!identical(_inboundOwner, owner)) {
      throw StateError('Foreign isolated inbound writer');
    }
  }

  MatrixSdkDriftDBImplementation get db {
    if (isolatedInboundSessions)
      throw StateError('Raw isolated database access');
    return _db;
  }

  set db(MatrixSdkDriftDBImplementation value) {
    if (isolatedInboundSessions)
      throw StateError('Isolated database replacement');
    _db = value;
  }

  @override
  bool get inboundGenerationUsable =>
      isolatedInboundSessions &&
      _inboundUsable &&
      (_managedAuthority == null ||
          (_managedAttachment != null &&
              _managedAuthority.owns(_managedAttachment!)));

  @override
  bool get inboundTransactionBusy => _inboundBusy;

  @override
  void invalidateInboundGeneration() {
    _inboundUsable = false;
    _managedAuthority?.revoke();
  }

  /// Synchronous native COMMIT fence for the app's close and logout entry.
  /// The SDK retires its own login generation at the corresponding transition.
  void revokeManagedCommitAuthority() => _managedAuthority?.revoke();

  @override
  bool acceptsIsolatedLogin(String user, String device, Uri server) {
    final identity = (user, device, server.toString());
    if (_managedAuthority != null && _loginBinding == null) {
      _loginBinding = identity;
    }
    return _loginBinding == null || _loginBinding == identity;
  }

  void _refuseLegacyInboundWrite() {
    if (isolatedInboundSessions) throw StateError('Untracked isolated writer');
  }

  String clientName;

  MatrixSdkDriftDatabase._(this._db, this.clientName,
      {this.benchmarkRunner = _benchmark,
      this.isolatedInboundSessions = false,
      this.inboundUsesLoginLifetime = false,
      ManagedInboundWriterAuthority? managedAuthority})
      : _managedAuthority = managedAuthority;

  DatabaseBenchmarkFunction benchmarkRunner;

  static Future<T> _benchmark<T>(
    String name,
    Future<T> Function() func, [
    int? itemCount,
  ]) {
    return func();
  }

  Future<T> runBenchmarked<T>(
    String name,
    Future<T> Function() func, [
    int? itemCount,
  ]) {
    return benchmarkRunner(
        "(${clientName.substring(0, 4)}) - $name", func, itemCount);
  }

  static Future<MatrixSdkDriftDatabase> init(
      QueryExecutor executor, String clientName,
      {DatabaseBenchmarkFunction benchmark = _benchmark}) async {
    return MatrixSdkDriftDatabase._(
        MatrixSdkDriftDBImplementation(executor), clientName,
        benchmarkRunner: benchmark);
  }

  /// Opt-in attachment-bound writer for an app-owned DatabaseConnection.
  /// The app must install the native SQLite COMMIT fence before this call.
  static Future<MatrixSdkDriftDatabase> initManaged(
    QueryExecutor executor,
    String clientName,
    ManagedInboundWriterAuthority authority, {
    DatabaseBenchmarkFunction benchmark = _benchmark,
  }) async {
    final attachment = authority.capture();
    if (!authority.owns(attachment)) {
      throw StateError('Managed SQLite attachment unavailable');
    }
    final adapter = MatrixSdkDriftDatabase._(
      MatrixSdkDriftDBImplementation(executor),
      clientName,
      benchmarkRunner: benchmark,
      isolatedInboundSessions: true,
      inboundUsesLoginLifetime: true,
      managedAuthority: authority,
    );
    adapter._managedAttachment = attachment;
    return adapter;
  }

  @override
  Future<void> addSeenDeviceId(
      String userId, String deviceId, String publicKeys) {
    return runBenchmarked("Add Seen Device ID", () {
      return _db.into(_db.seenDeviceId).insertOnConflictUpdate(
          SeenDeviceIdCompanion.insert(
              userId: userId, deviceId: deviceId, publicKeys: publicKeys));
    });
  }

  @override
  Future<void> addSeenPublicKey(String publicKey, String deviceId) {
    return runBenchmarked("Add Seen Public Key", () {
      return _db.into(_db.seenPublicKey).insertOnConflictUpdate(
          SeenPublicKeyCompanion.insert(
              publicKey: publicKey, deviceId: deviceId));
    });
  }

  @override
  Future<void> clear() {
    _refuseLegacyInboundWrite();
    return _clearTables();
  }

  @override
  Future<void> clearIsolatedLogin(
      Object owner, bool Function() ownsTransition) async {
    if (!inboundUsesLoginLifetime ||
        !ownsTransition() ||
        !identical(owner, _authWriter) ||
        _closed != null ||
        _ownedClear != null ||
        !identical(_db.resolvedEngine, _db)) {
      throw StateError('Unowned or concurrent isolated clear');
    }
    invalidateInboundGeneration();

    bool ownsClear() => _closed == null && ownsTransition();
    final clear = () async {
      await _inboundSettlement?.future;
      final authority = _managedAuthority;
      final attachment = _managedAttachment;
      if (authority != null) await authority.waitForSettlement();
      if (!ownsClear()) throw StateError('Isolated clear authority lost');
      if (authority == null) {
        await _clearTables();
      } else {
        if (attachment == null || !authority.owns(attachment)) {
          throw StateError('Managed clear attachment unavailable');
        }
        authority.renew();
        var armed = false;
        try {
          await authority.runWithAttachment(
              attachment,
              () => _clearTables(
                    onTransactionStart: () {
                      if (!ownsClear())
                        throw StateError('Managed clear authority lost');
                      authority.arm(attachment);
                      armed = true;
                    },
                  ));
        } finally {
          if (armed) authority.settle(attachment);
          authority.revoke();
        }
      }
      if (!ownsClear())
        throw StateError('Isolated clear authority lost after settlement');
      _clearedForNextLogin = true;
    }();
    _ownedClear = clear;
    try {
      await clear;
    } finally {
      _ownedClear = null;
    }
  }

  Future<void> _clearTables({void Function()? onTransactionStart}) {
    return runBenchmarked("Clear", () async {
      await _db.customStatement('PRAGMA foreign_keys = OFF');
      try {
        await _db.transaction(() async {
          onTransactionStart?.call();
          for (final table in _db.allTables) {
            await _db.delete(table).go();
          }
        });
      } finally {
        await _db.customStatement('PRAGMA foreign_keys = ON');
      }
    });
  }

  @override
  Future<void> clearCache() async {
    await _db.delete(_db.customCacheData).go();
    await _db.delete(_db.cachedProfileData).go();
  }

  @override
  Future clearSSSSCache() {
    return runBenchmarked("Clear SSSS Cache", () {
      return _db.delete(_db.sSSSCacheData).go();
    });
  }

  @override
  Future close() {
    if (!isolatedInboundSessions) return _db.close();
    invalidateInboundGeneration();
    return _closed ??= () async {
      await _inboundSettlement?.future;
      final clear = _ownedClear;
      if (clear != null) await clear;
      await _db.close();
    }();
  }

  @override
  Future<void> delete() async {
    await clear();
    await _db.close();

    //TODO: Actually delete the file
  }

  @override
  Future deleteFromToDeviceQueue(int id) async {
    return runBenchmarked("Delete from To Device Queue", () {
      return _db.transaction(
        () async {
          await (_db.delete(_db.toDeviceQueue)..where((t) => t.id.equals(id)))
              .go();
        },
      );
    });
  }

  @override
  Future deleteOldFiles(int savedAt) async {
    return null;
  }

  @override
  Future<void> deleteTimelineForRoom(String roomId) {
    return runBenchmarked("Delete timeline for room", () {
      return (_db.delete(_db.timelineFragmentData)
            ..where((tbl) => tbl.roomId.equals(roomId)))
          .go();
    });
  }

  @override
  Future<String?> deviceIdSeen(userId, deviceId) async {
    return runBenchmarked("Get Device Id Seen", () async {
      return (await (_db.select(_db.seenDeviceId)
                ..where((tbl) =>
                    tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
              .getSingleOrNull())
          ?.publicKeys;
    });
  }

  @override
  Future<String> exportDump() {
    // TODO: implement exportDump
    throw UnimplementedError();
  }

  @override
  Future<void> forgetRoom(String roomId) async {
    return runBenchmarked("Forget Room", () async {
      await _db.transaction(() async {
        await (_db.delete(_db.eventData)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();

        await (_db.delete(_db.preloadRoomState)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();

        await (_db.delete(_db.nonPreloadRoomState)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();

        await (_db.delete(_db.roomMembers)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();

        await (_db.delete(_db.roomAccountData)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();

        await (_db.delete(_db.roomData)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();

        await (_db.delete(_db.readReceiptStateData)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();
      });
    });
  }

  @override
  Future<Map<String, BasicEvent>> getAccountData() async {
    return runBenchmarked("Get account data", () async {
      final result = <String, BasicEvent>{};

      await _db.transaction(() async {
        var data = await _db.select(_db.accountData).get();
        for (var entry in data) {
          result[entry.type] =
              BasicEvent(type: entry.type, content: jsonDecode(entry.content));
        }
      });

      return result;
    });
  }

  @override
  Future<List<StoredInboundGroupSession>> getAllInboundGroupSessions() async {
    return runBenchmarked("Get all inbound group sessions", () async {
      var data = await _db.select(_db.inboundGroupSession).get();

      return (data.map((e) => StoredInboundGroupSession(
          roomId: e.roomId,
          sessionId: e.sessionId,
          pickle: e.pickle,
          content: e.content,
          indexes: e.indexes,
          allowedAtIndex: e.allowedAtIndex,
          uploaded: e.uploaded,
          senderKey: e.senderKey,
          senderClaimedKeys: e.senderClaimedKey))).toList();
    });
  }

  @override
  Future<Map<String, Map>> getAllOlmSessions() async {
    return runBenchmarked("Get all Olm Sessions", () async {
      var data = await _db.select(_db.olmSessionData).get();

      var result = <String, Map>{};
      for (var entry in data) {
        if (result.containsKey(entry.identityKey) == false) {
          result[entry.identityKey] = {};
        }
        result[entry.identityKey]![entry.sessionId] = {
          "identity_key": entry.identityKey,
          "pickle": entry.pickle,
          "session_id": entry.sessionId,
          "last_received": entry.lastReceived,
        };
      }

      return result;
    });
  }

  @override
  Future<Map<String, dynamic>?> getClient(String name) async {
    return runBenchmarked("Get Client", () async {
      Map<String, dynamic>? result;
      var entry = await (_db.select(_db.clientData)
            ..where((tbl) => tbl.id.equals(0)))
          .getSingleOrNull();

      if (entry == null) {
        return null;
      }
      if (inboundUsesLoginLifetime &&
          (name != clientName || entry.name != clientName)) {
        throw StateError('Managed client store binding mismatch');
      }

      result = {};
      result["homeserver_url"] = entry.homeserverUrl;
      result["token"] = entry.token;
      result["token_expires_at"] =
          entry.tokenExpiresAt?.millisecondsSinceEpoch.toString();
      result["refresh_token"] = entry.refreshToken;
      result["user_id"] = entry.userId;
      result["device_id"] = entry.deviceId;
      result["device_name"] = entry.deviceName;
      result["prev_batch"] = entry.prevBatch;
      result["olm_account"] = entry.olmAccount;
      result["sync_filter_id"] = entry.syncFilterId;
      result["oidc_client_id"] = entry.oidcClientId;
      result.removeWhere((key, value) => value == null);

      return result;
    });
  }

  @override
  Future<Event?> getEventById(String eventId, Room room) async {
    return runBenchmarked("Get event by id", () async {
      var data = await (_db.select(_db.eventData)
            ..where((tbl) =>
                tbl.roomId.equals(room.id) & tbl.eventId.equals(eventId))
            ..limit(1))
          .getSingleOrNull();

      if (data == null) {
        return null;
      }

      return Event.fromJson(jsonDecode(data.content), room);
    });
  }

  @override
  Future<List<String>> getEventIdList(Room room,
      {int start = 0, bool includeSending = false, int? limit}) async {
    return runBenchmarked("Get event id list", () async {
      return await _db.transaction(() async {
        var sending = includeSending
            ? await (_db.select(_db.timelineFragmentData)
                  ..where((tbl) =>
                      tbl.roomId.equals(room.id) & tbl.sending.equals(true)))
                .getSingleOrNull()
            : null;

        var sent = await (_db.select(_db.timelineFragmentData)
              ..where((tbl) =>
                  tbl.roomId.equals(room.id) & tbl.sending.equals(false)))
            .getSingleOrNull();

        if (sent == null) return <String>[];

        var sendingFragments = sending == null
            ? null
            : (jsonDecode(sending.fragmentsList) as List);

        var sentFragments = jsonDecode(sent.fragmentsList) as List;

        final eventIds = sendingFragments != null
            ? sendingFragments + sentFragments
            : sentFragments;
        if (limit != null && eventIds.length > limit) {
          eventIds.removeRange(limit, eventIds.length);
        }

        return List<String>.from(eventIds);
      });
    });
  }

  @override
  Future<List<Event>> getEventList(Room room,
      {int start = 0, bool onlySending = false, int? limit}) async {
    return runBenchmarked("Get event list", () async {
      var data = await _db.transaction(() async {
        TimelineFragmentDataData? sending;

        if (start == 0) {
          sending = await (_db.select(_db.timelineFragmentData)
                ..where((tbl) =>
                    tbl.roomId.equals(room.id) & tbl.sending.equals(true)))
              .getSingleOrNull();
        }

        var sent = await (_db.select(_db.timelineFragmentData)
              ..where((tbl) =>
                  tbl.roomId.equals(room.id) & tbl.sending.equals(false)))
            .getSingleOrNull();

        if (sent == null) {
          return <String>[];
        }

        var sentFragments = jsonDecode(sent.fragmentsList) as List<dynamic>;
        var sendingFragments = sending == null
            ? null
            : jsonDecode(sending.fragmentsList) as List<dynamic>;

        final end =
            min(sentFragments.length, start + (limit ?? sentFragments.length));

        final eventIds = [
          if (sendingFragments != null) ...sendingFragments,
          if (!onlySending && start < sentFragments.length)
            ...sentFragments.getRange(start, end),
        ];

        return eventIds;
      });

      return _getEventsByIds(List<String>.from(data), room);
    });
  }

  Future<List<Event>> _getEventsByIds(List<String> eventIds, Room room) async {
    var data = await (_db.select(_db.eventData)
          ..where(
              (tbl) => tbl.roomId.equals(room.id) & tbl.eventId.isIn(eventIds)))
        .get();

    var sorted = List<EventDataData>.empty(growable: true);
    for (var i = 0; i < eventIds.length; i++) {
      sorted.insert(i, data.firstWhere((e) => e.eventId == eventIds[i]));
    }

    return sorted
        .map((e) => Event.fromJson(jsonDecode(e.content), room))
        .toList();
  }

  @override
  Future<Uint8List?> getFile(Uri mxcUri) async {
    return null;
  }

  @override
  Future<StoredInboundGroupSession?> getInboundGroupSession(
      String roomId, String sessionId) async {
    return runBenchmarked("Get inbound group session", () async {
      var data = await (_db.select(_db.inboundGroupSession)
            ..where((tbl) =>
                tbl.roomId.equals(roomId) & tbl.sessionId.equals(sessionId)))
          .getSingleOrNull();

      if (data == null) {
        return null;
      }

      return StoredInboundGroupSession(
          roomId: data.roomId,
          sessionId: data.sessionId,
          pickle: data.pickle,
          content: data.content,
          indexes: data.indexes,
          allowedAtIndex: data.allowedAtIndex,
          uploaded: data.uploaded,
          senderKey: data.senderKey,
          senderClaimedKeys: data.senderClaimedKey);
    });
  }

  @override
  Future<List<StoredInboundGroupSession>>
      getInboundGroupSessionsToUpload() async {
    return runBenchmarked("Get inbound group sessions to upload", () async {
      var data = await (_db.select(_db.inboundGroupSession)
            ..where((tbl) => tbl.uploaded.equals(false)))
          .get();

      return (data.map((e) => StoredInboundGroupSession(
          roomId: e.roomId,
          sessionId: e.sessionId,
          pickle: e.pickle,
          content: e.content,
          indexes: e.indexes,
          allowedAtIndex: e.allowedAtIndex,
          uploaded: e.uploaded,
          senderKey: e.senderKey,
          senderClaimedKeys: e.senderClaimedKey))).toList();
    });
  }

  @override
  Future<List<String>> getLastSentMessageUserDeviceKey(
      String userId, String deviceId) async {
    return runBenchmarked("Get last sent message user device key", () async {
      var data = await (_db.select(_db.userDeviceKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
          .getSingleOrNull();
      if (data == null) return [];

      return [data.lastSentMessage];
    });
  }

  @override
  Future<List<OlmSession>> getOlmSessions(
      String identityKey, String userId) async {
    return runBenchmarked("Get olm sessions", () async {
      var data = await (_db.select(_db.olmSessionData)
            ..where((tbl) => tbl.identityKey.equals(identityKey)))
          .get();

      return data
          .map((e) => OlmSession.fromJson({
                'identity_key': e.identityKey,
                'pickle': e.pickle,
                'session_id': e.sessionId,
                'last_received': e.lastReceived
              }, userId))
          .toList();
    });
  }

  @override
  Future<List<OlmSession>> getOlmSessionsForDevices(
      List<String> identityKeys, String userId) async {
    return runBenchmarked("Get olm sessions for devices", () async {
      final sessions =
          await Future.wait(identityKeys.map((e) => getOlmSessions(e, userId)));
      return <OlmSession>[for (final sublist in sessions) ...sublist];
    });
  }

  @override
  Future<OutboundGroupSession?> getOutboundGroupSession(
      String roomId, String userId) async {
    return runBenchmarked("Get outbound group session", () async {
      var data = await (_db.select(_db.outboundGroupSessionData)
            ..where((tbl) => tbl.roomId.equals(roomId)))
          .getSingleOrNull();

      if (data == null) return null;

      return OutboundGroupSession.fromJson({
        "room_id": data.roomId,
        "pickle": data.pickle,
        "device_ids": data.deviceIds,
        "creation_time": data.creationTime,
      }, userId);
    });
  }

  @override
  Future<CachedPresence?> getPresence(String userId) async {
    return runBenchmarked("Get presence", () async {
      var data = await (_db.select(_db.presenceData)
            ..where((tbl) => tbl.userId.equals(userId)))
          .getSingleOrNull();

      if (data == null) return null;

      return CachedPresence.fromJson(jsonDecode(data.presence));
    });
  }

  @override
  Future<List<Room>> getRoomList(Client client) async {
    return runBenchmarked("Get room list", () async {
      final rooms = <String, Room>{};

      await _db.transaction(() async {
        var allRooms = await _db.select(_db.roomData).get();
        var allReceipts = await _db.select(_db.readReceiptStateData).get();

        for (var data in allRooms) {
          var room = Room.fromJson(jsonDecode(data.content), client);

          var receipt =
              allReceipts.where((i) => i.roomId == room.id).firstOrNull;
          if (receipt != null) {
            room.receiptState =
                LatestReceiptState.fromJson(jsonDecode(receipt.content));
          }

          rooms[room.id] = room;
        }

        var preloadStates = await _db.select(_db.preloadRoomState).get();

        for (var state in preloadStates) {
          var room = rooms[state.roomId];
          if (room == null) {
            continue;
          }

          var content = jsonDecode(state.content) as Map<String, dynamic>;
          var event = Event.fromJson(content, room);
          room.setState(event);
        }

        var accountDatas = await _db.select(_db.roomAccountData).get();

        for (var accountData in accountDatas) {
          var event = BasicEvent.fromJson(jsonDecode(accountData.content));

          var room = rooms[accountData.roomId];
          if (room == null) {
            print("Found account data for unknown room ${accountData.roomId}");
            continue;
          }

          room.roomAccountData[event.type] = event;
        }
      });

      return rooms.values.toList();
    });
  }

  @override
  Future<SSSSCache?> getSSSSCache(String type) async {
    return runBenchmarked("Get SSSS Cache", () async {
      var data = await (_db.select(_db.sSSSCacheData)
            ..where((tbl) => tbl.type.equals(type)))
          .getSingleOrNull();

      if (data == null) {
        return null;
      }

      return SSSSCache(
          type: data.type,
          keyId: data.keyId,
          ciphertext: data.cipherText,
          content: data.content);
    });
  }

  @override
  Future<Room?> getSingleRoom(Client client, String roomId,
      {bool loadImportantStates = true}) {
    return runBenchmarked("Get single room", () async {
      return _db.transaction(() async {
        var roomData = await (_db.select(_db.roomData)
              ..where((tbl) => tbl.roomId.equals(roomId))
              ..limit(1))
            .getSingleOrNull();

        if (roomData == null) {
          return null;
        }

        final room = Room.fromJson(jsonDecode(roomData.content), client);

        var receiptState = await (_db.select(_db.readReceiptStateData)
              ..where((tbl) => tbl.roomId.equals(roomId))
              ..limit(1))
            .getSingleOrNull();

        var roomAccountData = await (_db.select(_db.roomAccountData)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .get();

        for (var data in roomAccountData) {
          final event = BasicEvent.fromJson(jsonDecode(data.content));
          room.roomAccountData[event.type] = event;
        }

        if (receiptState != null) {
          room.receiptState =
              LatestReceiptState.fromJson(jsonDecode(receiptState.content));
        }

        if (loadImportantStates) {
          var states = await (_db.select(_db.preloadRoomState)
                ..where((tbl) => tbl.roomId.equals(roomId)))
              .get();
          for (var state in states) {
            var content = jsonDecode(state.content);
            room.setState(Event.fromJson(content, room));
          }
        }

        return room;
      });
    });
  }

  @override
  Future<List<QueuedToDeviceEvent>> getToDeviceEventQueue() async {
    return runBenchmarked("Get to device event queue", () async {
      var data =
          await _db.transaction(() => _db.select(_db.toDeviceQueue).get());
      return data
          .map((e) => QueuedToDeviceEvent(
              id: e.id,
              type: e.type,
              txnId: e.txnId,
              content: jsonDecode(e.content)))
          .toList();
    });
  }

  @override
  Future<List<Event>> getUnimportantRoomEventStatesForRoom(
      List<String> events, Room room) async {
    return runBenchmarked("Get unimportant room event states for room",
        () async {
      var states = await (_db.select(_db.nonPreloadRoomState)
            ..where(
                (tbl) => tbl.roomId.equals(room.id) & tbl.type.isNotIn(events)))
          .get();

      return states
          .map((e) => Event.fromJson(jsonDecode(e.content), room))
          .toList();
    });
  }

  @override
  Future<User?> getUser(String userId, Room room) async {
    return runBenchmarked("Get user", () async {
      var data = await (_db.select(_db.roomMembers)
            ..where((tbl) =>
                tbl.roomId.equals(room.id) & tbl.userId.equals(userId)))
          .getSingleOrNull();

      if (data == null) {
        return null;
      }

      return Event.fromJson(jsonDecode(data.content), room).asUser;
    });
  }

  @override
  Future<Map<String, DeviceKeysList>> getUserDeviceKeys(Client client) async {
    // TODO: Why is this not implemented
    return {};
    // return _db.transaction(() async {
    //   var keyInfos = await _db.select(_db.userDeviceKeyInfo).get();
    //   if (keyInfos.isEmpty) {
    //     return {};
    //   }

    //   final keyIsOutdated = <String, bool>{
    //     for (var entry in keyInfos) entry.userId: entry.outdated
    //   };

    //   final userDeviceKeys = await _db.select(_db.userDeviceKey).get();

    // final userCrossSigningKeys = await _db.select(_db.userCrossSigningKeys).get()
    // final userCrossSigningKeys =
    //     await instance.userCrossSigningKeys.where().findAll();

    // final res = <String, DeviceKeysList>{};

    // for (final entry in keyInfos) {
    //   var crossSigningKeys = userCrossSigningKeys
    //       .where((element) => element.userId == entry.userId)
    //       .toList();

    //   var childEntries = userDeviceKeys
    //       .where((element) => element.userId == entry.userId)
    //       .toList();

    //   res[entry.userId] = DeviceKeysList.fromDbJson(
    //       {
    //         'client_id': client.id,
    //         'user_id': entry.userId,
    //         'outdated': keyIsOutdated[entry.userId],
    //       },
    //       childEntries
    //           .map((e) => {
    //                 "device_id": e.deviceId,
    //                 "verified": e.verified,
    //                 "blocked": e.blocked,
    //                 "content": jsonDecode(e.content)
    //               })
    //           .toList(),
    //       crossSigningKeys
    //           .map((e) => <String, dynamic>{
    //                 "public_key": e.publicKey,
    //                 "verified": e.verified,
    //                 "blocked": e.blocked,
    //                 "content": jsonDecode(e.content ?? "{}")
    //               })
    //           .toList(),
    //       client);
    // }

    // return res;
    // });
  }

  @override
  Future<List<User>> getUsers(Room room) async {
    return runBenchmarked("Get users", () async {
      var users = await (_db.select(_db.roomMembers)
            ..where((tbl) => tbl.roomId.equals(room.id)))
          .get();

      return users
          .map((e) => Event.fromJson(jsonDecode(e.content), room).asUser)
          .toList();
    });
  }

  @override
  Future<bool> importDump(String export) {
    // TODO: implement importDump
    throw UnimplementedError();
  }

  @override
  Future insertClient(
    String name,
    String homeserverUrl,
    String token,
    DateTime? tokenExpiresAt,
    String? refreshToken,
    String userId,
    String? deviceId,
    String? deviceName,
    String? prevBatch,
    String? olmAccount,
    String? oidcClientId,
  ) async {
    if (inboundUsesLoginLifetime &&
        _currentInboundTransaction()?.authWrite != true) {
      throw StateError('Unowned isolated credential write');
    }
    if (inboundUsesLoginLifetime && name != clientName) {
      throw StateError('Managed client store binding mismatch');
    }
    return runBenchmarked("Insert client", () async {
      await _db.into(_db.clientData).insertOnConflictUpdate(
          ClientDataCompanion.insert(
              id: const Value(0),
              name: name,
              homeserverUrl: homeserverUrl,
              token: token,
              tokenExpiresAt: Value(tokenExpiresAt),
              refreshToken: Value(refreshToken),
              userId: userId,
              deviceId: Value(deviceId),
              deviceName: Value(deviceName),
              prevBatch: Value(prevBatch),
              oidcClientId: Value(oidcClientId),
              olmAccount: Value(olmAccount)));
    });
  }

  @override
  Future insertIntoToDeviceQueue(String type, String txnId, String content) {
    return runBenchmarked("Insert into to device queue", () async {
      return _db.transaction(() async {
        return await _db.into(_db.toDeviceQueue).insert(
            ToDeviceQueueCompanion.insert(
                type: type, txnId: txnId, content: content));
      });
    });
  }

  @override
  Future markInboundGroupSessionAsUploaded(
      String roomId, String sessionId) async {
    _refuseLegacyInboundWrite();
    return runBenchmarked("Mark inbound group session as uploaded", () async {
      await _db.transaction(() async {
        var existing = await (_db.select(_db.inboundGroupSession)
              ..where((tbl) =>
                  tbl.roomId.equals(roomId) & tbl.sessionId.equals(sessionId)))
            .getSingleOrNull();

        if (existing == null) {
          return;
        }

        await _db
            .into(_db.inboundGroupSession)
            .insertOnConflictUpdate(existing.copyWith(uploaded: true));
      });
    });
  }

  @override
  Future markInboundGroupSessionsAsNeedingUpload() async {
    _refuseLegacyInboundWrite();
    return runBenchmarked("Mark inbound group sessions as needing upload",
        () async {
      return _db.update(_db.inboundGroupSession)
        ..write(const InboundGroupSessionCompanion(uploaded: Value(false)));
    });
  }

  @override
  Future<String?> publicKeySeen(String publicKey) async {
    return runBenchmarked("public key seen", () async {
      return (await (_db.select(_db.seenPublicKey)
                ..where((tbl) => tbl.publicKey.equals(publicKey)))
              .getSingleOrNull())
          ?.deviceId;
    });
  }

  @override
  Future removeEvent(String eventId, String roomId) {
    return runBenchmarked("Remove event", () async {
      return _db.transaction(() async {
        await (_db.delete(_db.eventData)
              ..where((tbl) =>
                  tbl.roomId.equals(roomId) & tbl.eventId.equals(eventId)))
            .go();

        var frags = await (_db.select(_db.timelineFragmentData)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .get();

        for (var frag in frags) {
          var fragments = jsonDecode(frag.fragmentsList) as List<dynamic>;
          fragments.remove(eventId);

          await _db.into(_db.timelineFragmentData).insertOnConflictUpdate(
              frag.copyWith(fragmentsList: jsonEncode(fragments)));
        }
      });
    });
  }

  @override
  Future removeOutboundGroupSession(String roomId) {
    return runBenchmarked("Remove outbound group session", () async {
      return (_db.delete(_db.outboundGroupSessionData)
            ..where((tbl) => tbl.roomId.equals(roomId)))
          .go();
    });
  }

  @override
  Future removeUserCrossSigningKey(String userId, String publicKey) {
    return runBenchmarked("remove user cross signing key", () async {
      return (_db.delete(_db.userCrossSigningKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.publicKey.equals(publicKey)))
          .go();
    });
  }

  @override
  Future removeUserDeviceKey(String userId, String deviceId) {
    return runBenchmarked("Remove user device key", () async {
      return (_db.delete(_db.userDeviceKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
          .go();
    });
  }

  @override
  Future setBlockedUserCrossSigningKey(
      bool blocked, String userId, String publicKey) async {
    return runBenchmarked("set blocked user cross signing key", () async {
      var existing = await (_db.select(_db.userCrossSigningKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.publicKey.equals(publicKey)))
          .getSingleOrNull();

      if (existing == null) {
        return;
      }
      await _db
          .into(_db.userCrossSigningKey)
          .insertOnConflictUpdate(existing.copyWith(blocked: blocked));
    });
  }

  @override
  Future setBlockedUserDeviceKey(
      bool blocked, String userId, String deviceId) async {
    return runBenchmarked("set blocked user device key", () async {
      var existing = await (_db.select(_db.userDeviceKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
          .getSingleOrNull();

      if (existing == null) {
        return;
      }

      await _db
          .into(_db.userDeviceKey)
          .insertOnConflictUpdate(existing.copyWith(blocked: blocked));
    });
  }

  @override
  Future setLastActiveUserDeviceKey(
      int lastActive, String userId, String deviceId) async {
    return runBenchmarked("set last active user device key", () async {
      var key = await (_db.select(_db.userDeviceKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
          .getSingleOrNull();

      if (key == null) {
        return;
      }

      await _db
          .into(_db.userDeviceKey)
          .insertOnConflictUpdate(key.copyWith(lastActive: lastActive));
    });
  }

  @override
  Future setLastSentMessageUserDeviceKey(
      String lastSentMessage, String userId, String deviceId) async {
    return runBenchmarked("Set last sent message user device key", () async {
      var key = await (_db.select(_db.userDeviceKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
          .getSingleOrNull();

      if (key == null) {
        return;
      }

      await _db.into(_db.userDeviceKey).insertOnConflictUpdate(
          key.copyWith(lastSentMessage: lastSentMessage));
    });
  }

  @override
  Future setRoomPrevBatch(
      String? prevBatch, String roomId, Client client) async {
    return runBenchmarked("set room prev batch", () async {
      await _db.transaction(() async {
        var existing = await (_db.select(_db.roomData)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .getSingleOrNull();

        if (existing == null) {
          return;
        }

        var room = Room.fromJson(jsonDecode(existing.content), client);
        room.prev_batch = prevBatch;
        var content = jsonEncode(room.toJson());

        await _db
            .into(_db.roomData)
            .insertOnConflictUpdate(existing.copyWith(content: content));
      });
    });
  }

  @override
  Future setVerifiedUserCrossSigningKey(
      bool verified, String userId, String publicKey) async {
    return runBenchmarked("set verified user cross signing key", () async {
      var existing = await (_db.select(_db.userCrossSigningKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.publicKey.equals(publicKey)))
          .getSingleOrNull();

      if (existing == null) {
        return;
      }

      await _db
          .into(_db.userCrossSigningKey)
          .insertOnConflictUpdate(existing.copyWith(verified: verified));
    });
  }

  @override
  Future setVerifiedUserDeviceKey(
      bool verified, String userId, String deviceId) async {
    return runBenchmarked("set verified user device key", () async {
      var existing = await (_db.select(_db.userDeviceKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
          .getSingleOrNull();

      if (existing == null) {
        return;
      }

      await _db
          .into(_db.userDeviceKey)
          .insertOnConflictUpdate(existing.copyWith(verified: verified));
    });
  }

  @override
  Future storeAccountData(String type, Map<String, Object?> content) async {
    return runBenchmarked("Store account data", () async {
      return _db.transaction(() async {
        await _db.into(_db.accountData).insertOnConflictUpdate(
            AccountDataCompanion.insert(
                type: type, content: jsonEncode(content)));
      });
    });
  }

  @override
  Future<void> storeEventUpdate(
    String roomId,
    StrippedStateEvent event,
    EventUpdateType type,
    Client client,
  ) async {
    return runBenchmarked("Store event update", () async {
      final tmpRoom =
          client.getRoomById(roomId) ?? Room(id: roomId, client: client);

      if (event.type == EventTypes.Redaction && event is MatrixEvent) {
        final redactionEvent = Event.fromMatrixEvent(event, tmpRoom);

        final eventId = redactionEvent.redacts;

        final redactedEvent =
            eventId != null ? await getEventById(eventId, tmpRoom) : null;

        if (redactedEvent != null) {
          redactedEvent.setRedactionEvent(redactionEvent);

          await _db.transaction(() async {
            var data = EventDataCompanion.insert(
                roomId: roomId,
                eventId: eventId!,
                content: jsonEncode(redactedEvent.toJson()));

            await _db.into(_db.eventData).insertOnConflictUpdate(data);
          });
        }
      }

      if ([EventUpdateType.timeline, EventUpdateType.history].contains(type) &&
          event is MatrixEvent) {
        final timelineEvent = Event.fromMatrixEvent(event, tmpRoom);
        final eventId = event.eventId;

        final prevEvent = await (_db.select(_db.eventData)
              ..where((tbl) =>
                  tbl.roomId.equals(roomId) & tbl.eventId.equals(eventId))
              ..limit(1))
            .getSingleOrNull();

        EventStatus? prevStatus;
        if (prevEvent != null) {
          var content = jsonDecode(prevEvent.content) as Map<String, dynamic>;
          final statusInt = content.tryGet<int>('status') ??
              content
                  .tryGetMap<String, dynamic>('unsigned')
                  ?.tryGet<int>(messageSendingStatusKey);

          prevStatus = statusInt == null ? null : eventStatusFromInt(statusInt);
        }

        final newStatus = timelineEvent.status;

        if (!newStatus.isSynced && prevStatus != null && prevStatus.isSynced) {
          return;
        }

        final status = newStatus.isError || prevStatus == null
            ? newStatus
            : latestEventStatus(
                prevStatus,
                newStatus,
              );

        final transactionId = timelineEvent.transactionId;

        await _db.transaction(() async {
          await _db.into(_db.eventData).insertOnConflictUpdate(
              EventDataCompanion.insert(
                  roomId: roomId,
                  eventId: eventId,
                  content: jsonEncode(timelineEvent)));
        });

        await _db.transaction(() async {
          var prevData = await (_db.select(_db.timelineFragmentData)
                ..where((tbl) =>
                    tbl.roomId.equals(roomId) &
                    tbl.sending.equals(!status.isSent))
                ..limit(1))
              .getSingleOrNull();

          List fragments = prevData != null
              ? jsonDecode(prevData.fragmentsList)
              : List<String>.empty(growable: true);

          bool sending = !status.isSent;

          if (fragments.contains(eventId) == false) {
            if (type == EventUpdateType.history) {
              fragments.add(eventId);
            } else {
              fragments.insert(0, eventId);
            }
          } else if (status.isSynced &&
              prevStatus != null &&
              prevStatus.isSent &&
              type != EventUpdateType.history) {
            fragments.remove(eventId);
            fragments.insert(0, eventId);
          }

          await _db.into(_db.timelineFragmentData).insertOnConflictUpdate(
              TimelineFragmentDataCompanion.insert(
                  roomId: roomId,
                  sending: sending,
                  fragmentsList: jsonEncode(fragments)));
        });

        if (status.isSent) {
          var sending = await (_db.select(_db.timelineFragmentData)
                ..where((tbl) =>
                    tbl.roomId.equals(roomId) & tbl.sending.equals(true)))
              .getSingleOrNull();

          if (sending != null) {
            var ids = jsonDecode(sending.fragmentsList) as List;
            var index = ids.indexOf(eventId);
            if (index != -1) {
              ids.removeAt(index);
              await _db.into(_db.timelineFragmentData).insertOnConflictUpdate(
                  TimelineFragmentDataCompanion.insert(
                      roomId: roomId,
                      sending: true,
                      fragmentsList: jsonEncode(ids)));
            }
          }
        }

        if (!status.isError && !status.isSending && transactionId != null) {
          await removeEvent(transactionId, roomId);
        }
      }

      final stateKey = event.stateKey;
      // Store a common state event
      if (stateKey != null &&
          // Don't store events as state updates when paginating backwards.
          {
            EventUpdateType.timeline,
            EventUpdateType.state,
            EventUpdateType.inviteState,
          }.contains(type)) {
        if (event.type == EventTypes.RoomMember) {
          await _db.transaction(() async {
            await _db.into(_db.roomMembers).insertOnConflictUpdate(
                RoomMembersCompanion.insert(
                    roomId: roomId,
                    userId: stateKey,
                    content: jsonEncode(event.toJson())));
          });
        } else {
          final type = event.type;

          await _db.transaction(() async {
            if (client.importantStateEvents.contains(type)) {
              var content = event.toJson();
              await _db.into(_db.preloadRoomState).insertOnConflictUpdate(
                  PreloadRoomStateCompanion.insert(
                      roomId: roomId,
                      type: type,
                      stateKey: stateKey,
                      content: jsonEncode(content)));
            } else {
              var content = event.toJson();
              await _db.into(_db.nonPreloadRoomState).insertOnConflictUpdate(
                  NonPreloadRoomStateCompanion.insert(
                      roomId: roomId,
                      type: type,
                      stateKey: stateKey,
                      content: jsonEncode(content)));
            }
          });
        }
      }
    });
  }

  @override
  Future storeFile(Uri mxcUri, Uint8List bytes, int time) async {
    return null;
  }

  @override
  Future storeInboundGroupSession(
      String roomId,
      String sessionId,
      String pickle,
      String content,
      String indexes,
      String allowedAtIndex,
      String senderKey,
      String senderClaimedKey) {
    _refuseLegacyInboundWrite();
    return runBenchmarked("Store inbound group session", () async {
      return _db.into(_db.inboundGroupSession).insertOnConflictUpdate(
          InboundGroupSessionCompanion.insert(
              roomId: roomId,
              sessionId: sessionId,
              pickle: pickle,
              content: content,
              indexes: indexes,
              allowedAtIndex: allowedAtIndex,
              senderKey: senderKey,
              senderClaimedKey: senderClaimedKey,
              uploaded: false));
    });
  }

  @override
  Future storeOlmSession(
      String identityKey, String sessionId, String pickle, int lastReceived) {
    return runBenchmarked("Store olm session", () async {
      return _db.into(_db.olmSessionData).insertOnConflictUpdate(
          OlmSessionDataCompanion.insert(
              identityKey: identityKey,
              sessionId: sessionId,
              pickle: pickle,
              lastReceived: lastReceived));
    });
  }

  @override
  Future storeOutboundGroupSession(
      String roomId, String pickle, String deviceIds, int creationTime) {
    return runBenchmarked("Store outbound group session", () async {
      return _db.into(_db.outboundGroupSessionData).insertOnConflictUpdate(
          OutboundGroupSessionDataCompanion.insert(
              roomId: roomId,
              pickle: pickle,
              deviceIds: deviceIds,
              creationTime: creationTime));
    });
  }

  @override
  Future<void> storePresence(String userId, CachedPresence presence) {
    return runBenchmarked("Store presence", () {
      return _db.into(_db.presenceData).insertOnConflictUpdate(
          PresenceDataCompanion.insert(
              userId: userId, presence: jsonEncode(presence.toJson())));
    });
  }

  @override
  Future storePrevBatch(String prevBatch) async {
    return runBenchmarked("Store prev batch", () async {
      var data = await (_db.select(_db.clientData)).getSingleOrNull();

      if (data == null) {
        return null;
      }

      await (_db
          .into(_db.clientData)
          .insertOnConflictUpdate(data.copyWith(prevBatch: Value(prevBatch))));
    });
  }

  @override
  Future<void> storeRoomUpdate(String roomId, SyncRoomUpdate roomUpdate,
      Event? lastEvent, Client client) async {
    return runBenchmarked("Store room update", () async {
      // Leave room if membership is leave
      if (roomUpdate is LeftRoomUpdate) {
        await forgetRoom(roomId);
        return;
      }
      final membership = roomUpdate is LeftRoomUpdate
          ? Membership.leave
          : roomUpdate is InvitedRoomUpdate
              ? Membership.invite
              : Membership.join;

      await _db.transaction(() async {
        var existing = await (_db.select(_db.roomData)
              ..where((tbl) => tbl.roomId.equals(roomId))
              ..limit(1))
            .getSingleOrNull();

        if (existing == null) {
          var content = roomUpdate is JoinedRoomUpdate
              ? Room(
                  client: client,
                  id: roomId,
                  membership: membership,
                  highlightCount:
                      roomUpdate.unreadNotifications?.highlightCount?.toInt() ??
                          0,
                  notificationCount: roomUpdate
                          .unreadNotifications?.notificationCount
                          ?.toInt() ??
                      0,
                  prev_batch: roomUpdate.timeline?.prevBatch,
                  summary: roomUpdate.summary,
                  lastEvent: lastEvent,
                ).toJson()
              : Room(
                  client: client,
                  id: roomId,
                  membership: membership,
                  lastEvent: lastEvent,
                ).toJson();

          var data = RoomDataCompanion.insert(
              roomId: roomId, content: jsonEncode(content));
          await _db.into(_db.roomData).insertOnConflictUpdate(data);
        } else if (roomUpdate is JoinedRoomUpdate) {
          var current = existing.toCompanion(true);
          final currentRoom =
              Room.fromJson(jsonDecode(current.content.value), client);
          var content = Room(
            client: client,
            id: roomId,
            membership: membership,
            highlightCount:
                roomUpdate.unreadNotifications?.highlightCount?.toInt() ??
                    currentRoom.highlightCount,
            notificationCount:
                roomUpdate.unreadNotifications?.notificationCount?.toInt() ??
                    currentRoom.notificationCount,
            prev_batch:
                roomUpdate.timeline?.prevBatch ?? currentRoom.prev_batch,
            summary: RoomSummary.fromJson(currentRoom.summary.toJson()
              ..addAll(roomUpdate.summary?.toJson() ?? {})),
            lastEvent: lastEvent,
          ).toJson();

          await _db.into(_db.roomData).insertOnConflictUpdate(
              current.copyWith(content: Value(jsonEncode(content))));
        }
      });
    });
  }

  @override
  Future storeSSSSCache(
      String type, String keyId, String ciphertext, String content) {
    return runBenchmarked("Store ssss cache", () async {
      return _db.sSSSCacheData.insertOnConflictUpdate(
          SSSSCacheDataCompanion.insert(
              type: type,
              keyId: keyId,
              cipherText: ciphertext,
              content: content));
    });
  }

  @override
  Future storeSyncFilterId(String syncFilterId) async {
    return runBenchmarked("store sync filter id", () async {
      var existing = await (_db.select(_db.clientData)
            ..where((tbl) => tbl.id.equals(0)))
          .getSingle();

      var data = existing.copyWith(syncFilterId: Value(syncFilterId));
      await _db.into(_db.clientData).insertOnConflictUpdate(data);
    });
  }

  @override
  Future storeUserCrossSigningKey(String userId, String publicKey,
      String content, bool verified, bool blocked) {
    return runBenchmarked("Store user cross signing key", () async {
      return _db.into(_db.userCrossSigningKey).insertOnConflictUpdate(
          UserCrossSigningKeyCompanion.insert(
              userId: userId,
              publicKey: publicKey,
              verified: verified,
              blocked: blocked));
    });
  }

  @override
  Future storeUserDeviceKey(String userId, String deviceId, String content,
      bool verified, bool blocked, int lastActive) {
    return _db.into(_db.userDeviceKey).insertOnConflictUpdate(
        UserDeviceKeyCompanion.insert(
            userId: userId,
            deviceId: deviceId,
            content: content,
            lastSentMessage: "",
            verified: verified,
            blocked: blocked,
            lastActive: lastActive));
  }

  @override
  Future storeUserDeviceKeysInfo(String userId, bool outdated) {
    return runBenchmarked("Store user device keys info", () async {
      return _db.into(_db.userDeviceKeyInfo).insertOnConflictUpdate(
          UserDeviceKeyInfoCompanion.insert(
              userId: userId, outdated: outdated));
    });
  }

  @override
  Future<void> transaction(Future<void> Function() action) {
    if (!isolatedInboundSessions) return _db.transaction(action);
    return _isolatedTransaction(action);
  }

  _InboundTransaction? _currentInboundTransaction() {
    final current = Zone.current[_inboundZone] as _InboundTransaction?;
    if (current != null &&
        (!current.active || !identical(current.engine, _db.resolvedEngine))) {
      throw StateError('Inactive or foreign isolated transaction');
    }
    return current;
  }

  Future<T> _isolatedTransaction<T>(Future<T> Function() action) {
    final authority = _managedAuthority;
    if (authority == null) return _isolatedTransactionBody(action, null);
    final attachment = _managedAttachment;
    if (attachment == null || !authority.owns(attachment)) {
      throw StateError('Managed SQLite attachment unavailable');
    }
    return authority.runWithAttachment(
        attachment, () => _isolatedTransactionBody(action, attachment));
  }

  Future<T> _isolatedTransactionBody<T>(
      Future<T> Function() action, Object? attachment) async {
    if (!inboundGenerationUsable)
      throw StateError('Isolated generation unavailable');
    final parent = _currentInboundTransaction();
    if (parent != null && !identical(parent.root.attachment, attachment)) {
      throw StateError('Foreign managed attachment in savepoint');
    }
    if (parent == null) {
      if (_inboundBusy || !identical(_db.resolvedEngine, _db)) {
        throw StateError('Unrecognized or concurrent isolated transaction');
      }
      _inboundBusy = true;
      _inboundSettlement = Completer<void>();
      _inboundEpoch++;
    } else {
      if (parent.childActive) throw StateError('Concurrent isolated savepoint');
      parent.childActive = true;
    }

    _InboundTransaction? frame;
    var armed = false;
    Object? callbackFailure;
    try {
      final result = await _db.transaction(() {
        final current =
            frame = _InboundTransaction(_db.resolvedEngine, parent, attachment);
        if (parent == null && attachment != null) {
          if (!inboundGenerationUsable) {
            throw StateError('Managed generation lost before transaction');
          }
          _managedAuthority!.arm(attachment);
          armed = true;
        }
        return runZoned(() async {
          try {
            final value = await action();
            if (current.childActive) {
              invalidateInboundGeneration();
              throw StateError('Unsettled isolated savepoint');
            }
            if (current.ownershipChecks.any((owns) => !owns())) {
              throw StateError('Isolated writer generation changed');
            }
            return value;
          } catch (error) {
            callbackFailure = error;
            rethrow;
          } finally {
            current.active = false;
          }
        }, zoneValues: {_inboundZone: current});
      }, requireNew: true);
      if (!inboundGenerationUsable)
        throw StateError('Isolated generation invalidated');
      final completed = frame!;
      if (parent == null) {
        for (final commit in completed.commits) {
          commit();
        }
      } else {
        parent.ownershipChecks.addAll(completed.ownershipChecks);
        parent.commits.addAll(completed.commits);
        parent.rollbacks.addAll(completed.rollbacks);
      }
      return result;
    } catch (error) {
      // Drift rethrows the callback error only after successful rollback.
      // A failed rollback is wrapped; a failed commit is also distinct.
      if (callbackFailure == null || !identical(error, callbackFailure)) {
        invalidateInboundGeneration();
      }
      for (final rollback in frame?.rollbacks ?? const <void Function()>[]) {
        rollback();
      }
      rethrow;
    } finally {
      if (parent == null) {
        if (armed) _managedAuthority!.settle(attachment!);
        _inboundBusy = false;
        _inboundSettlement!.complete();
        _inboundSettlement = null;
      } else {
        parent.childActive = false;
      }
    }
  }

  @override
  Future<void> stageInboundSession(
    Object owner,
    StoredInboundGroupSession candidate, {
    required bool duplicate,
    required bool Function() ownsGeneration,
    required void Function(StoredInboundGroupSession?) onSettled,
  }) =>
      _isolatedTransaction(() async {
        _verifyInboundOwner(owner);
        final frame = _currentInboundTransaction()!;
        final identity = (candidate.roomId, candidate.sessionId);
        if (!frame.root.stagedSessions.add(identity)) {
          throw StateError(
              'Duplicate isolated session write in outer transaction');
        }
        frame.rollbacks.add(() => frame.root.stagedSessions.remove(identity));
        frame.ownershipChecks.add(ownsGeneration);
        frame.rollbacks.add(() => onSettled(null));
        final table = _db.inboundGroupSession;
        final inserted = await _db.into(table).insertReturningOrNull(
              InboundGroupSessionCompanion.insert(
                roomId: candidate.roomId,
                sessionId: candidate.sessionId,
                pickle: candidate.pickle,
                content: candidate.content,
                indexes: candidate.indexes,
                allowedAtIndex: candidate.allowedAtIndex,
                senderKey: candidate.senderKey,
                senderClaimedKey: candidate.senderClaimedKeys,
                uploaded: !duplicate && candidate.uploaded == true,
              ),
              onConflict: DoNothing(target: [table.roomId, table.sessionId]),
            );
        final selected = inserted == null
            ? await getInboundGroupSession(
                candidate.roomId, candidate.sessionId)
            : null;
        if (inserted == null && selected == null) {
          throw StateError('Conflicting isolated row unavailable');
        }
        frame.commits.add(() => onSettled(selected ?? candidate));
      });

  @override
  Future<void> persistOwnedReplayIndexes(
    Object owner,
    String roomId,
    String sessionId,
    String indexes, {
    required bool Function() ownsGeneration,
    required void Function() onCommitted,
  }) =>
      _isolatedTransaction(() async {
        _verifyInboundOwner(owner);
        if (!ownsGeneration())
          throw StateError('Isolated replay generation unavailable');
        final frame = _currentInboundTransaction()!;
        frame.ownershipChecks.add(ownsGeneration);
        frame.rollbacks.add(invalidateInboundGeneration);
        final table = _db.inboundGroupSession;
        final count = await (_db.update(table)
              ..where((row) =>
                  row.roomId.equals(roomId) & row.sessionId.equals(sessionId)))
            .write(InboundGroupSessionCompanion(indexes: Value(indexes)));
        if (count != 1) throw StateError('Owned replay row unavailable');
        frame.commits.add(onCommitted);
      });

  @override
  Future<bool> prepareIsolatedLoginWriter(Object owner) async {
    if (!inboundUsesLoginLifetime || _closed != null) return false;
    if (_inboundUsable)
      return _authWriter == null || identical(_authWriter, owner);
    if (!_clearedForNextLogin) return false;
    await _inboundSettlement?.future;
    await _managedAuthority?.waitForSettlement();
    if (_closed != null ||
        !_clearedForNextLogin ||
        _inboundBusy ||
        _ownedClear != null) {
      return false;
    }
    final authority = _managedAuthority;
    final attachment = _managedAttachment;
    if (authority != null) {
      if (attachment == null || !authority.owns(attachment)) return false;
      authority.renew();
    }
    _physicalGeneration = Object();
    _inboundUsable = true;
    _clearedForNextLogin = false;
    _loginBinding = null;
    _inboundOwner = null;
    _authWriter = null;
    return true;
  }

  @override
  bool resumeIsolatedLoginWriter(
      Object owner, String user, String device, Uri server) {
    if (!inboundUsesLoginLifetime ||
        _inboundUsable ||
        _clearedForNextLogin ||
        _closed != null ||
        _ownedClear != null ||
        _inboundBusy ||
        _inboundSettlement != null ||
        !identical(owner, _authWriter) ||
        _loginBinding != (user, device, server.toString()) ||
        !identical(_db.resolvedEngine, _db)) return false;
    final authority = _managedAuthority;
    if (authority == null) return false;
    final attachment = authority.capture();
    if (!authority.owns(attachment)) return false;
    authority.renew();
    _managedAttachment = attachment;
    _physicalGeneration = Object();
    _inboundUsable = true;
    return true;
  }

  @override
  bool bindIsolatedLoginWriter(Object owner) {
    if (!inboundUsesLoginLifetime || !inboundGenerationUsable) return false;
    _authWriter ??= owner;
    return identical(_authWriter, owner);
  }

  @override
  Future<T> writeIsolatedLogin<T>(
    Object owner,
    bool Function() ownsTransition,
    Future<T> Function() write,
  ) =>
      _isolatedTransaction(() async {
        if (!identical(owner, _authWriter) || !ownsTransition()) {
          throw StateError('Managed auth transition unavailable');
        }
        final frame = _currentInboundTransaction()!;
        frame.authWrite = true;
        frame.ownershipChecks.add(ownsTransition);
        return await write();
      });

  @override
  Future updateClient(
    String homeserverUrl,
    String token,
    DateTime? tokenExpiresAt,
    String? refreshToken,
    String userId,
    String? deviceId,
    String? deviceName,
    String? prevBatch,
    String? olmAccount,
    String? oidcClientId,
  ) async {
    if (inboundUsesLoginLifetime &&
        _currentInboundTransaction()?.authWrite != true) {
      throw StateError('Unowned isolated credential write');
    }
    return runBenchmarked("Update client", () async {
      var existing = await (_db.select(_db.clientData)
            ..where((tbl) => tbl.id.equals(0)))
          .getSingleOrNull();

      if (existing == null) {
        return;
      }
      if (inboundUsesLoginLifetime && existing.name != clientName) {
        throw StateError('Managed client store binding mismatch');
      }

      await _db.into(_db.clientData).insertOnConflictUpdate(
          ClientDataCompanion.insert(
              id: const Value(0),
              name: existing.name,
              homeserverUrl: homeserverUrl,
              token: token,
              tokenExpiresAt: Value(tokenExpiresAt),
              refreshToken: Value(refreshToken),
              userId: userId,
              deviceId: Value(deviceId),
              deviceName: Value(deviceName),
              prevBatch: Value(prevBatch),
              olmAccount: Value(olmAccount),
              oidcClientId: Value(oidcClientId)));
    });
  }

  @override
  Future updateClientKeys(String olmAccount) async {
    return runBenchmarked("Update client keys", () async {
      var existing = await (_db.select(_db.clientData)
            ..where((tbl) => tbl.id.equals(0)))
          .getSingle();

      var data = existing.copyWith(olmAccount: Value(olmAccount));
      await _db.into(_db.clientData).insertOnConflictUpdate(data);
    });
  }

  @override
  Future updateInboundGroupSessionAllowedAtIndex(
      String allowedAtIndex, String roomId, String sessionId) async {
    _refuseLegacyInboundWrite();
    return runBenchmarked("update inbound group session allowed at index",
        () async {
      await _db.transaction(() async {
        var data = await (_db.select(_db.inboundGroupSession)
              ..where((tbl) =>
                  tbl.roomId.equals(roomId) & tbl.sessionId.equals(sessionId))
              ..limit(1))
            .getSingleOrNull();

        if (data == null) {
          print(
              "tried to update group session allowed indices of a session which was not found in db");
          return;
        }

        await _db.into(_db.inboundGroupSession).insertOnConflictUpdate(
            data.copyWith(allowedAtIndex: allowedAtIndex));
      });
    });
  }

  @override
  Future updateInboundGroupSessionIndexes(
      String indexes, String roomId, String sessionId) async {
    _refuseLegacyInboundWrite();
    return runBenchmarked("Update inbound group session indexes", () async {
      await _db.transaction(() async {
        var data = await (_db.select(_db.inboundGroupSession)
              ..where((tbl) =>
                  tbl.roomId.equals(roomId) & tbl.sessionId.equals(sessionId))
              ..limit(1))
            .getSingleOrNull();

        if (data == null) {
          print(
              "tried to update group session indices of a session which was not found in db");
          return;
        }

        await _db
            .into(_db.inboundGroupSession)
            .insertOnConflictUpdate(data.copyWith(indexes: indexes));
      });
    });
  }

  @override
  Future<CachedProfileInformation?> getUserProfile(String userId) {
    return runBenchmarked("Get user profile", () async {
      var data = await (_db.select(_db.cachedProfileData)
            ..where((tbl) => tbl.userId.equals(userId))
            ..limit(1))
          .getSingleOrNull();

      if (data == null) {
        return null;
      }

      return CachedProfileInformation.fromJson(jsonDecode(data.content));
    });
  }

  @override
  Future<void> markUserProfileAsOutdated(String userId) async {
    return runBenchmarked("Mark user profile as outdated", () async {
      final profile = await getUserProfile(userId);
      if (profile == null) return;

      await storeUserProfile(
          userId,
          CachedProfileInformation.fromProfile(profile,
              outdated: true, updated: profile.updated));
    });
  }

  @override
  Future<void> storeUserProfile(
      String userId, CachedProfileInformation profile) {
    return runBenchmarked("Store user profile", () {
      return _db.into(_db.cachedProfileData).insertOnConflictUpdate(
          CachedProfileDataCompanion.insert(
              userId: userId, content: jsonEncode(profile.toJson())));
    });
  }

  @override
  Future<bool> deleteFile(Uri mxcUri) async {
    // TODO: implement deleteFile
    return false;
  }

  @override
  Future storeRoomAccountData(String roomId, BasicEvent event) async {
    await _db.transaction(() async {
      await _db.into(_db.roomAccountData).insertOnConflictUpdate(
          RoomAccountDataCompanion.insert(
              roomId: roomId,
              type: event.type,
              content: jsonEncode(event.toJson())));
    });
  }

  @override
  Future<void> cacheCustomObject(
      String cacheKey, Map<String, Object?> object) async {
    var time = DateTime.now();

    await _db.transaction(() async {
      await _db.into(_db.customCacheData).insertOnConflictUpdate(
          CustomCacheDataCompanion.insert(
              key: cacheKey, content: jsonEncode(object), savedAt: time));
    });
  }

  @override
  Future<({Map<String, Object?> content, DateTime savedAt})?>
      getCustomCacheObject(String cacheKey) async {
    var data = await (_db.select(_db.customCacheData)
          ..where((tbl) => tbl.key.equals(cacheKey))
          ..limit(1))
        .getSingleOrNull();

    if (data == null) return null;

    return (
      content: jsonDecode(data.content) as Map<String, Object?>,
      savedAt: data.savedAt
    );
  }

  @override
  Future<void> storeLatestReceiptState(
      String roomId, LatestReceiptState receiptState) async {
    await _db.transaction(() async {
      await _db.into(_db.readReceiptStateData).insertOnConflictUpdate(
          ReadReceiptStateDataCompanion.insert(
              roomId: roomId, content: jsonEncode(receiptState.toJson())));
    });
  }
}
