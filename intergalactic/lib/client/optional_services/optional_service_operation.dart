import 'dart:async';

/// Busy is distinguishable from cancellation/unavailability; no queued work.
class OptionalServiceAttempt<T> {
  const OptionalServiceAttempt(this.busy, this.result);
  final bool busy;
  final Future<T?> result;
}

/// Admission counts actual unsettled work, not just futures exposed to callers.
class OptionalServiceAdmission {
  final _active = <String, OptionalServiceOperation>{};
  final _mediaWaiting = <_GifMediaWait>[];
  static const _mediaBudget = Duration(seconds: 20);
  static const _mediaWaitingLimit = 64;
  static const _accountMediaWaitingLimit = 24;
  bool _closed = false;
  bool _pumpingMedia = false;
  Completer<void>? _drained;
  int get activeCount => _active.length;
  int get pendingGifMediaCount => _mediaWaiting.length;
  Future<void> get whenDrained => _active.isEmpty && _mediaWaiting.isEmpty
      ? Future<void>.value()
      : (_drained ??= Completer<void>()).future;

  Future<T?> run<T>(
    String account, {
    required Duration budget,
    required bool Function() isCurrent,
    required Future<T> Function(OptionalServiceOperation) work,
  }) => _run(
    account,
    budget: budget,
    maximum: const Duration(seconds: 4),
    isCurrent: isCurrent,
    work: work,
  );

  Future<T?> runDiscovery<T>(
    String account, {
    Duration budget = const Duration(seconds: 8),
    required bool Function() isCurrent,
    required Future<T> Function(OptionalServiceOperation) work,
  }) => _run(
    account,
    budget: budget,
    maximum: const Duration(seconds: 8),
    isCurrent: isCurrent,
    work: work,
  );

  OptionalServiceAttempt<T> runGifApi<T>(
    String account, {
    required bool Function() isCurrent,
    required Future<T> Function(OptionalServiceOperation) work,
  }) {
    if (_closed || !isCurrent()) {
      return OptionalServiceAttempt(false, Future<T?>.value());
    }
    if (_active.length >= 4 || _active.containsKey(account)) {
      return OptionalServiceAttempt(true, Future<T?>.value());
    }
    return OptionalServiceAttempt(
      false,
      _run(
        account,
        budget: const Duration(seconds: 10),
        maximum: const Duration(seconds: 10),
        isCurrent: isCurrent,
        work: work,
      ),
    );
  }

  OptionalServiceAttempt<T> runGifMedia<T>(
    String account, {
    required bool Function() isCurrent,
    required Future<T> Function(OptionalServiceOperation) work,
  }) {
    if (_closed || !isCurrent()) {
      return OptionalServiceAttempt(false, Future<T?>.value());
    }
    if (_active.length >= 4 || _active.containsKey(account)) {
      return OptionalServiceAttempt(true, Future<T?>.value());
    }
    return OptionalServiceAttempt(
      false,
      _run(
        account,
        budget: const Duration(seconds: 20),
        maximum: const Duration(seconds: 20),
        isCurrent: isCurrent,
        work: work,
      ),
    );
  }

  /// Visible media may wait for capacity, without starting DNS or resetting its
  /// twenty-second deadline. API/discovery admission keeps its fail-fast policy.
  Future<T?> runGifMediaDeferred<T>(
    String account, {
    required bool Function() isCurrent,
    required Future<T> Function(OptionalServiceOperation) work,
  }) {
    _pumpMedia();
    if (_closed || !isCurrent()) return Future<T?>.value();
    if (_active.length < 4 && !_active.containsKey(account)) {
      return runGifMedia(account, isCurrent: isCurrent, work: work).result;
    }
    if (_mediaWaiting.length >= _mediaWaitingLimit ||
        _mediaWaiting.where((entry) => entry.account == account).length >=
            _accountMediaWaitingLimit)
      return Future<T?>.value();
    final result = Completer<T?>();
    late final _GifMediaWait entry;
    entry = _GifMediaWait(account, isCurrent, (remaining) {
      unawaited(
        _run<T>(
          account,
          budget: remaining,
          maximum: _mediaBudget,
          isCurrent: isCurrent,
          work: work,
        ).then(result.complete),
      );
    }, () => result.complete(null));
    _mediaWaiting.add(entry);
    entry.timer = Timer(_mediaBudget, () {
      if (_mediaWaiting.remove(entry)) entry.cancel();
      _pumpMedia();
    });
    return result.future;
  }

  void _pumpMedia() {
    if (_pumpingMedia) return;
    _pumpingMedia = true;
    try {
      for (final entry in _mediaWaiting.toList()) {
        final remaining = _mediaBudget - entry.clock.elapsed;
        if (_closed || !entry.current || remaining <= Duration.zero) {
          _mediaWaiting.remove(entry);
          entry.cancel();
        } else if (_active.length < 4 && !_active.containsKey(entry.account)) {
          _mediaWaiting.remove(entry);
          entry.timer.cancel();
          entry.start(remaining);
        }
      }
    } finally {
      _pumpingMedia = false;
      if (_active.isEmpty && _mediaWaiting.isEmpty) {
        _drained?.complete();
        _drained = null;
      }
    }
  }

  Future<T?> _run<T>(
    String account, {
    required Duration budget,
    required Duration maximum,
    required bool Function() isCurrent,
    required Future<T> Function(OptionalServiceOperation) work,
  }) {
    if (_closed ||
        _active.length >= 4 ||
        _active.containsKey(account) ||
        budget <= Duration.zero ||
        budget > maximum) {
      return Future<T?>.value();
    }
    final result = Completer<T?>();
    final op = OptionalServiceOperation._(budget, isCurrent, () {
      if (!result.isCompleted) result.complete(null);
    });
    _active[account] = op;
    // No timeout wrapper around work: its settlement alone releases admission.
    unawaited(() async {
      try {
        op.check();
        final value = await work(op);
        op.check();
        if (!result.isCompleted) result.complete(value);
      } catch (_) {
        if (!result.isCompleted) result.complete(null);
      } finally {
        op._dispose();
        _active.remove(account);
        _pumpMedia();
      }
    }());
    return result.future;
  }

  void cancelAccount(String account) {
    for (final entry
        in _mediaWaiting.where((e) => e.account == account).toList()) {
      _mediaWaiting.remove(entry);
      entry.cancel();
    }
    _active[account]?.cancel();
    _pumpMedia();
  }

  void shutdown() {
    _closed = true;
    _pumpMedia();
    for (final op in _active.values.toList()) {
      op.cancel();
    }
  }
}

class _GifMediaWait {
  _GifMediaWait(this.account, this.isCurrent, this.start, this.complete);
  final String account;
  final bool Function() isCurrent;
  final void Function(Duration) start;
  final void Function() complete;
  final clock = Stopwatch()..start();
  late final Timer timer;
  bool get current {
    try {
      return isCurrent();
    } catch (_) {
      return false;
    }
  }

  void cancel() {
    timer.cancel();
    complete();
  }
}

class OptionalServiceOperation {
  OptionalServiceOperation._(this.budget, this._isCurrent, this._onCancel) {
    _timer = Timer(budget, cancel);
  }
  final Duration budget;
  final bool Function() _isCurrent;
  final void Function() _onCancel;
  final _clock = Stopwatch()..start();
  final _abort = <void Function()>{};
  late final Timer _timer;
  bool _cancelled = false;
  Duration get remaining => budget - _clock.elapsed;

  /// A request gets at most four seconds, never a fresh discovery deadline.
  /// Child cancellation fences the chain, while its raw future still owns
  /// admission until settlement. A timeout never detaches that future.
  Future<T> metadataRequest<T>(
    Future<T> Function(OptionalServiceOperation) work,
  ) async {
    check();
    final left = remaining;
    final child = OptionalServiceOperation._(
      left < const Duration(seconds: 4) ? left : const Duration(seconds: 4),
      () {
        check();
        return true;
      },
      cancel,
    );
    onAbort(child.cancel);
    try {
      child.check();
      final result = await work(child);
      child.check();
      check();
      return result;
    } finally {
      removeAbort(child.cancel);
      child._dispose();
    }
  }

  void check() {
    if (_cancelled || remaining <= Duration.zero || !_isCurrent()) {
      cancel();
      throw const OptionalServiceUnavailable();
    }
  }

  void onAbort(void Function() abort) {
    if (_cancelled) {
      abort();
    } else {
      _abort.add(abort);
    }
  }

  void removeAbort(void Function() abort) => _abort.remove(abort);

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _onCancel();
    for (final abort in _abort.toList()) {
      try {
        abort();
      } catch (_) {
        /* Still retain unsettled admission. */
      }
    }
    _abort.clear();
  }

  void _dispose() {
    _timer.cancel();
    _abort.clear();
    _clock.stop();
  }
}

class OptionalServiceUnavailable implements Exception {
  const OptionalServiceUnavailable();
  @override
  String toString() => 'Optional service unavailable';
}
