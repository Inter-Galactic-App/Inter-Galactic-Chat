import 'dart:io';
import 'dart:isolate';
import 'dart:ffi';

import 'package:drift/drift.dart';
import 'package:intergalactic/debug/log.dart';
import 'package:intergalactic/utils/database/database_platform_types.dart';
import 'package:intergalactic/utils/database/multiple_database_server.dart';
import 'package:sqlite3/sqlite3.dart';

// The unmanaged IO route also runs on Android, Windows and Linux. The Apple
// library is resolved only when the iOS/macOS managed writer is constructed.
final class _AppleAtomics {
  _AppleAtomics() {
    if (!Platform.isIOS && !Platform.isMacOS) {
      throw UnsupportedError(
        'Managed commit authority requires Apple OSAtomic',
      );
    }
    final system = DynamicLibrary.open('/usr/lib/libSystem.B.dylib');
    swap = system
        .lookupFunction<
          Bool Function(Int32, Int32, Pointer<Int32>),
          bool Function(int, int, Pointer<Int32>)
        >('OSAtomicCompareAndSwap32Barrier');
    atomicOr = system
        .lookupFunction<
          Uint32 Function(Uint32, Pointer<Int32>),
          int Function(int, Pointer<Int32>)
        >('OSAtomicOr32OrigBarrier');
    calloc = system
        .lookupFunction<
          Pointer<Void> Function(IntPtr, IntPtr),
          Pointer<Void> Function(int, int)
        >('calloc');
  }

  late final bool Function(int, int, Pointer<Int32>) swap;
  late final int Function(int, Pointer<Int32>) atomicOr;
  late final Pointer<Void> Function(int, int) calloc;
}

_AppleAtomics? _appleAtomics;
_AppleAtomics get _apple => _appleAtomics ??= _AppleAtomics();

/// One process-shared native word for a single physical Drift attachment.
/// The SQLite owner reads it in its synchronous COMMIT hook. Keeping these
/// words alive for the process lifetime prevents a delayed old owner from
/// dereferencing freed memory after a failed shutdown acknowledgement.
class ManagedCommitAuthority {
  ManagedCommitAuthority() : _state = _allocate();

  static Pointer<Int32> _allocate() {
    final pointer = _apple.calloc(1, 4).cast<Int32>();
    if (pointer.address == 0)
      throw StateError('Managed commit allocation failed');
    return pointer;
  }

  static const int _revoked = 1;
  static const int _claimed = 2;
  static const int _armed = 4;

  static void verifyNativeAvailable() {
    _apple;
  }

  final Pointer<Int32> _state;
  bool _busy = false;

  int get address => _state.address;
  bool get isBusy => _busy;
  bool get isRevoked => (_apple.atomicOr(0, _state) & _revoked) != 0;

  /// Called at lifecycle entry, before any asynchronous SDK teardown.
  void revoke() {
    _apple.atomicOr(_revoked, _state);
  }

  /// Called inside a Drift transaction, after BEGIN and before its first SQL.
  /// A single physical owner cannot commit an unrelated transaction while
  /// that transaction owns the connection.
  void arm() {
    if (_busy || !_apple.swap(0, _armed, _state)) {
      throw StateError('Managed commit authority unavailable');
    }
    _busy = true;
  }

  /// Only the outer transaction's confirmed completion may release the arm.
  /// A hung or uncertain settlement deliberately keeps admission closed.
  void settle() {
    if (!_busy) throw StateError('Managed commit was not armed');
    while (true) {
      final current = _apple.atomicOr(0, _state);
      if (_apple.swap(current, current & _revoked, _state)) break;
    }
    _busy = false;
  }

  /// Admit a new login lifetime only after the old transaction settled.
  void renew() {
    if (_busy || !_apple.swap(_revoked, 0, _state)) {
      throw StateError('Previous managed lifetime has not settled');
    }
  }

  /// SQLite-owner local decision. A claim before revocation linearizes the
  /// COMMIT first; revocation winning the same CAS forces SQLite to roll back.
  static bool allowCommit(int address) {
    final state = Pointer<Int32>.fromAddress(address);
    final current = _apple.atomicOr(0, state);
    if ((current & _armed) == 0) return true;
    if (_apple.swap(_armed, _claimed, state)) return true;
    // If revocation won, clear the transaction tag before a later ordinary
    // clear can commit on this same physical SQLite connection.
    _apple.swap(_armed | _revoked, _revoked, state);
    return false;
  }
}

Future<DatabaseConnection> platformConnectManagedDatabase(
  String databaseName,
  ManagedCommitAuthority authority,
) => DatabaseIsolate.connectManaged(databaseName, authority.address);

/// Proves SQLite openability without initializing Drift or running migrations.
/// The temporary handle is disposed before a replacement server is connected.
/// A missing file may be created, just as NativeDatabase would on first open;
/// an existing schema and user_version are never changed by this probe.
Future<void> platformProbeDatabaseOpenable(String databaseName) {
  return Isolate.run(() {
    final database = sqlite3.open(databaseName);
    try {
      database.select('PRAGMA user_version');
    } finally {
      database.dispose();
    }
  });
}

/// Opens a drift server connection for [databaseName], tracked for release.
Future<DatabaseConnection> platformConnectDatabase(String databaseName) {
  return DatabaseIsolate.connect(databaseName, trackForRelease: true);
}

/// Shuts the drift server for [databaseName] down. True when it is no longer
/// held, including when it was never open.
Future<bool> platformReleaseDatabase(String databaseName) {
  return DatabaseIsolate.release(databaseName);
}

/// Distinguishes "cannot read it yet" from "cannot read it at all", app-side.
///
/// Under the App Group migration the file carries
/// `completeUntilFirstUserAuthentication`, so before first unlock the open
/// fails with a permission error and that is a NORMAL state to retry, not a
/// fault. A missing file is not deferred - a database that does not exist yet
/// is created on open.
///
/// The exact errno for protected-data-unavailable on iOS is covered by the
/// batched device check ("can an extension write a
/// completeUntilFirstUserAuthentication file while locked"); EPERM and EACCES
/// are treated as deferred until that answers, which fails in the safe
/// direction — a deferred retry, rather than a permanent failure.
ReestablishResult platformProbeDatabaseReadable(String databaseName) {
  final file = File(databaseName);
  try {
    if (!file.existsSync()) {
      return ReestablishResult.established;
    }
    file.openSync(mode: FileMode.read).closeSync();
    return ReestablishResult.established;
  } on FileSystemException catch (error) {
    const eperm = 1;
    const eacces = 13;
    final code = error.osError?.errorCode;
    if (code == eperm || code == eacces) {
      Log.i(
        "Database re-establish deferred; protected data unavailable "
        "(errno $code)",
        category: LogCategory.app,
        source: 'database-release',
      );
      return ReestablishResult.deferred;
    }
    Log.w("Database re-establish probe failed (errno ${code ?? 'unknown'})");
    return ReestablishResult.failed;
  }
}
