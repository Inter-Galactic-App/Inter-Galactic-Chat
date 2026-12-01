import 'optional_service_operation.dart';

/// One admission owner per app isolate, not per manager, registry or session.
/// No networking is started here. Headless isolates do not use discovery.
class OptionalServiceRuntime {
  OptionalServiceRuntime._();
  static final instance = OptionalServiceRuntime._();
  final _admission = OptionalServiceAdmission();
  final _sessions = <String, OptionalServiceSession>{};
  int _nextGeneration = 0;
  Future<void> get whenDrained => _admission.whenDrained;

  OptionalServiceSession attach(
    String account,
    Object owner, {
    String? accountIdentity,
  }) {
    // Matrix identity survives logout/relogin's newly generated local client ID.
    final admissionKey = accountIdentity ?? 'local:$account';
    final old = _sessions[admissionKey];
    if (old != null && identical(old._owner, owner)) return old;
    old?.revoke();
    final session = OptionalServiceSession._(
      this,
      account,
      owner,
      admissionKey,
      ++_nextGeneration,
    );
    _sessions[admissionKey] = session;
    return session;
  }
}

/// Identity-bound account incarnation. Revocation is synchronous and cannot
/// cancel a later incarnation; unsettled work stays in the runtime's pool.
class OptionalServiceSession {
  OptionalServiceSession._(
    this._runtime,
    this.account,
    this._owner,
    this._admissionKey,
    this.generation,
  );
  final OptionalServiceRuntime _runtime;
  final String account;
  final Object _owner;
  final String _admissionKey;

  /// Isolate-local cache incarnation, never an authorization credential.
  final int generation;
  bool get isCurrent => identical(_runtime._sessions[_admissionKey], this);

  void revoke() {
    if (!isCurrent) return;
    _runtime._sessions.remove(_admissionKey);
    _runtime._admission.cancelAccount(_admissionKey);
  }

  Future<T?> runMetadata<T>({
    required Future<T> Function(OptionalServiceOperation) work,
    bool Function()? isCurrent,
  }) => _runtime._admission.run<T>(
    _admissionKey,
    budget: const Duration(seconds: 4),
    isCurrent: () => this.isCurrent && (isCurrent?.call() ?? true),
    work: work,
  );

  Future<T?> runDiscovery<T>({
    required Future<T> Function(OptionalServiceOperation) work,
    bool Function()? isCurrent,
  }) => _runtime._admission.runDiscovery<T>(
    _admissionKey,
    isCurrent: () => this.isCurrent && (isCurrent?.call() ?? true),
    work: work,
  );

  OptionalServiceAttempt<T> runGifApi<T>({
    required Future<T> Function(OptionalServiceOperation) work,
    bool Function()? isCurrent,
  }) => _runtime._admission.runGifApi<T>(
    _admissionKey,
    isCurrent: () => this.isCurrent && (isCurrent?.call() ?? true),
    work: work,
  );

  OptionalServiceAttempt<T> runGifMedia<T>({
    required Future<T> Function(OptionalServiceOperation) work,
    bool Function()? isCurrent,
  }) => _runtime._admission.runGifMedia<T>(
    _admissionKey,
    isCurrent: () => this.isCurrent && (isCurrent?.call() ?? true),
    work: work,
  );

  Future<T?> runGifMediaDeferred<T>({
    required Future<T> Function(OptionalServiceOperation) work,
    bool Function()? isCurrent,
  }) => _runtime._admission.runGifMediaDeferred<T>(
    _admissionKey,
    isCurrent: () => this.isCurrent && (isCurrent?.call() ?? true),
    work: work,
  );
}
