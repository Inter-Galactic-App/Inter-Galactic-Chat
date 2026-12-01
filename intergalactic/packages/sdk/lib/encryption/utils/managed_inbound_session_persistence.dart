import 'package:matrix/encryption/utils/stored_inbound_group_session.dart';

/// Implemented by an adapter that owns a fenced physical writer generation.
abstract interface class IsolatedInboundSessionPersistence {
  bool get isolatedInboundSessions;
  bool get inboundUsesLoginLifetime;
  Object get inboundPhysicalGeneration;
  bool acceptsIsolatedLogin(String user, String device, Uri server);
  Future<bool> prepareIsolatedLoginWriter(Object owner);
  bool resumeIsolatedLoginWriter(
      Object owner, String user, String device, Uri server);
  bool bindIsolatedLoginWriter(Object owner);
  Future<T> writeIsolatedLogin<T>(
    Object owner,
    bool Function() ownsTransition,
    Future<T> Function() write,
  );
  Future<void> clearIsolatedLogin(Object owner, bool Function() ownsTransition);
  bool get inboundGenerationUsable;
  bool get inboundTransactionBusy;
  int get inboundEpoch;
  bool bindInboundOwner(Object owner);

  /// A null outcome means the outer transaction or local savepoint rolled back.
  /// An unknown outcome invalidates the generation before notifying callers.
  Future<void> stageInboundSession(
      Object owner, StoredInboundGroupSession candidate,
      {required bool duplicate,
      required bool Function() ownsGeneration,
      required void Function(StoredInboundGroupSession?) onSettled});

  Future<void> persistOwnedReplayIndexes(
    Object owner,
    String roomId,
    String sessionId,
    String indexes, {
    required bool Function() ownsGeneration,
    required void Function() onCommitted,
  });

  void invalidateInboundGeneration();
}
