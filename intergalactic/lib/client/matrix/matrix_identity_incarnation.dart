import 'package:matrix/matrix.dart' as matrix;

/// Foreground SDK identity fence. This neither authenticates an actor nor
/// protects unmanaged SDK clients, remote writes, or service custody.
class MatrixIdentityClient extends matrix.Client {
  MatrixIdentityClient(
    super.clientName, {
    required super.database,
    this.onRevokeManagedWrite,
    super.verificationMethods,
    super.importantStateEvents,
    super.supportedLoginTypes,
    super.onSoftLogout,
    super.httpClient,
    super.nativeImplementations,
    super.logLevel,
    super.shareKeysWith,
  });

  /// Synchronous native COMMIT fence supplied only by the opt-in writer.
  /// It runs at app close entry, before call teardown crosses an await.
  final void Function()? onRevokeManagedWrite;

  Object _incarnation = Object();
  int _pending = 0;
  bool _settled = false;
  bool _closed = false;

  /// A token is obtainable only after a successful, fully settled init.
  Object? get identityIncarnation =>
      !_closed && _settled && _pending == 0 && userID != null && isLogged()
      ? _incarnation
      : null;

  void _invalidate() {
    _incarnation = Object();
  }

  /// Permanently revoke local capture without calling out or awaiting work.
  void revokeIdentity() {
    if (_closed) return;
    _closed = true;
    onRevokeManagedWrite?.call();
    _invalidate();
  }

  @override
  void setUserId(String s) {
    _invalidate();
    super.setUserId(s);
  }

  @override
  Future<void> init({
    String? newToken,
    DateTime? newTokenExpiresAt,
    String? newRefreshToken,
    Uri? newHomeserver,
    String? newUserID,
    String? newDeviceName,
    String? newDeviceID,
    String? newOlmAccount,
    String? newOidcClientId,
    bool waitForFirstSync = true,
    bool waitUntilLoadCompletedLoaded = true,
    void Function()? onMigration,
    void Function(matrix.InitState)? onInitStateChanged,
  }) async {
    _invalidate();
    final startingIncarnation = _incarnation;
    _pending++;
    _settled = false;
    try {
      await super.init(
        newToken: newToken,
        newTokenExpiresAt: newTokenExpiresAt,
        newRefreshToken: newRefreshToken,
        newHomeserver: newHomeserver,
        newUserID: newUserID,
        newDeviceName: newDeviceName,
        newDeviceID: newDeviceID,
        newOlmAccount: newOlmAccount,
        newOidcClientId: newOidcClientId,
        waitForFirstSync: waitForFirstSync,
        waitUntilLoadCompletedLoaded: waitUntilLoadCompletedLoaded,
        // Required to preserve the pinned SDK's public init signature.
        // ignore: deprecated_member_use
        onMigration: onMigration,
        onInitStateChanged: onInitStateChanged,
      );
      if (_pending == 1 &&
          !_closed &&
          isLogged() &&
          userID != null &&
          identical(startingIncarnation, _incarnation)) {
        _settled = true;
      }
    } catch (_) {
      _settled = false;
      rethrow;
    } finally {
      _pending--;
    }
  }

  @override
  Future<void> clear() async {
    _invalidate();
    _settled = false;
    _pending++;
    try {
      await super.clear();
    } finally {
      _pending--;
    }
  }

  @override
  Future<void> logout() async {
    onRevokeManagedWrite?.call();
    _invalidate();
    _settled = false;
    _pending++;
    try {
      await super.logout();
    } finally {
      _pending--;
    }
  }

  @override
  Future<void> logoutAll() async {
    onRevokeManagedWrite?.call();
    _invalidate();
    _settled = false;
    _pending++;
    try {
      await super.logoutAll();
    } finally {
      _pending--;
    }
  }

  @override
  Future<void> dispose({bool closeDatabase = true}) async {
    revokeIdentity();
    await super.dispose(closeDatabase: closeDatabase);
  }
}
