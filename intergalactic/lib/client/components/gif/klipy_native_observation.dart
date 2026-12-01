enum KlipyNativeOperation { search, featured, registerShare, media }

enum KlipyNativeLayer { applicationRequest, nativeIo }

enum KlipyNativeRefusal {
  none,
  transport,
  schema,
  unconfirmed,
  mismatch,
  notObserved,
}

// The maintenance release does not ship the private QA file writer.
KlipyNativeObservation? get currentKlipyNativeObservation => null;

/// Session aggregates only. Remote values stay in selection matching state and
/// NEVER enter snapshots. Capture faults are isolated from the observed action.
final class KlipyNativeObservation {
  static const schema = 'intergalactic.klipyNativeObservation/1';
  static const maxCount = 1000000000;
  final void Function()? onChanged;
  final _rows = <(KlipyNativeOperation, KlipyNativeLayer), _Row>{};
  Expando<KlipyNativeSelection> _selections = Expando();
  bool overflow = false, sealed = false;
  int _active = 0;
  int confirmed = 0, reportStarted = 0, reportFinished = 0, ordinal = 0;
  bool idMatches = false,
      queryMatches = false,
      resultTrue = false,
      dataIsList = false;
  int reportStatus = 0;
  KlipyNativeRefusal refusal = KlipyNativeRefusal.notObserved;
  int decodeStarted = 0,
      decodeCompleted = 0,
      decodeFailed = 0,
      decodeActive = 0;
  int codecsCreated = 0, codecsDisposed = 0, liveCodecs = 0;
  int decodedBytes = 0,
      maxFrameCount = 0,
      maxFramePixels = 0,
      decodeElapsedMs = 0;
  KlipyNativeObservation({this.onChanged});

  int _bounded(int value) {
    if (value < 0 || value > maxCount) overflow = true;
    return value.clamp(0, maxCount);
  }

  void _changed() {
    try {
      onChanged?.call();
    } catch (_) {
      /* No raw errors. */
    }
  }

  void guard(void Function() action) {
    try {
      action();
    } catch (_) {
      overflow = true;
      _changed();
    }
  }

  bool get readyToSeal =>
      !sealed &&
      reportFinished > 0 &&
      _active == 0 &&
      decodeActive == 0 &&
      liveCodecs == 0;
  bool get accepted =>
      !overflow &&
      confirmed == 1 &&
      reportStarted == 1 &&
      reportFinished == 1 &&
      ordinal == 1 &&
      idMatches &&
      queryMatches &&
      reportStatus == 200 &&
      resultTrue &&
      dataIsList;

  KlipyNativeRequest? begin(
    KlipyNativeOperation operation,
    KlipyNativeLayer layer,
  ) {
    if (sealed) return null;
    final row = _rows.putIfAbsent((
      operation,
      layer,
    ), () => _Row(operation, layer));
    row.started = _bounded(row.started + 1);
    _active = _bounded(_active + 1);
    _changed();
    return KlipyNativeRequest._(this, row);
  }

  KlipyNativeSelection selection(String id, String? query) =>
      KlipyNativeSelection._(id, query);
  void bind(Object result, KlipyNativeSelection selection) {
    if (!sealed) _selections[result] = selection;
  }

  void confirmSend(Object result) {
    if (sealed) return;
    final selection = _selections[result];
    if (selection == null || selection._confirmed) return;
    confirmed = _bounded(confirmed + 1);
    selection._confirmed = true;
    selection._ordinal = confirmed;
    _changed();
  }

  void startReport(KlipyNativeSelection? selection, String id, String? query) {
    if (sealed) return;
    reportStarted = _bounded(reportStarted + 1);
    ordinal = selection?._ordinal ?? 0;
    idMatches = selection != null && selection._id == id;
    queryMatches = selection != null && selection._query == query;
    refusal = selection?._confirmed != true
        ? KlipyNativeRefusal.unconfirmed
        : !idMatches || !queryMatches
        ? KlipyNativeRefusal.mismatch
        : KlipyNativeRefusal.notObserved;
    _changed();
  }

  void finishReport({
    required bool result,
    required bool list,
    required bool transport,
  }) {
    if (sealed) return;
    reportFinished = _bounded(reportFinished + 1);
    resultTrue = result;
    dataIsList = list;
    reportStatus =
        _rows[(
              KlipyNativeOperation.registerShare,
              KlipyNativeLayer.applicationRequest,
            )]
            ?.status ??
        0;
    if (refusal != KlipyNativeRefusal.unconfirmed &&
        refusal != KlipyNativeRefusal.mismatch) {
      refusal = !transport || reportStatus != 200
          ? KlipyNativeRefusal.transport
          : !result || !list
          ? KlipyNativeRefusal.schema
          : KlipyNativeRefusal.none;
    }
    _selections = Expando();
    _changed();
  }

  void beginDecode(int bytes) {
    if (sealed) return;
    decodeStarted = _bounded(decodeStarted + 1);
    decodeActive = _bounded(decodeActive + 1);
    decodedBytes = _bounded(decodedBytes + bytes);
    _changed();
  }

  void endDecode({required bool success, required int elapsedMs}) {
    if (sealed) return;
    decodeActive = _bounded(decodeActive - 1);
    if (success) {
      decodeCompleted = _bounded(decodeCompleted + 1);
    } else {
      decodeFailed = _bounded(decodeFailed + 1);
    }
    decodeElapsedMs = _bounded(decodeElapsedMs + elapsedMs);
    _changed();
  }

  void codecCreated(int frames, int pixels) {
    if (sealed) return;
    codecsCreated = _bounded(codecsCreated + 1);
    liveCodecs = _bounded(liveCodecs + 1);
    if (frames > maxFrameCount) maxFrameCount = _bounded(frames);
    if (pixels > maxFramePixels) maxFramePixels = _bounded(pixels);
    _changed();
  }

  void codecDisposed() {
    if (sealed) return;
    codecsDisposed = _bounded(codecsDisposed + 1);
    liveCodecs = _bounded(liveCodecs - 1);
    _changed();
  }

  Map<String, Object> snapshot({bool seal = false}) {
    if (seal) sealed = true;
    return {
      'schema': schema,
      'sealed': sealed,
      'overflow': overflow,
      'rows': [for (final row in _rows.values) row.json()],
      'share': {
        'confirmed': confirmed,
        'started': reportStarted,
        'finished': reportFinished,
        'ordinal': ordinal,
        'idMatches': idMatches,
        'queryMatches': queryMatches,
        'status': reportStatus,
        'resultTrue': resultTrue,
        'dataIsList': dataIsList,
        'accepted': accepted,
        'refusal': refusal.name,
      },
      'decode': {
        'started': decodeStarted,
        'completed': decodeCompleted,
        'failures': decodeFailed,
        'active': decodeActive,
        'codecsCreated': codecsCreated,
        'codecsDisposed': codecsDisposed,
        'liveCodecs': liveCodecs,
        'bytes': decodedBytes,
        'maxFrameCount': maxFrameCount,
        'maxFramePixels': maxFramePixels,
        'elapsedMs': decodeElapsedMs,
      },
    };
  }
}

final class KlipyNativeSelection {
  final String _id;
  final String? _query;
  bool _confirmed = false;
  int _ordinal = 0;
  KlipyNativeSelection._(this._id, this._query);
  @override
  String toString() => 'KlipyNativeSelection(redacted)';
}

final class KlipyNativeRequest {
  final KlipyNativeObservation _owner;
  final _Row _row;
  final _clock = Stopwatch()..start();
  bool _closed = false, _outcome = false, _observed = false;
  KlipyNativeRequest._(this._owner, this._row);
  void request({
    required bool expectedDestination,
    required bool redirectsDisabled,
    required bool cookiePresent,
    required bool refererPresent,
    required bool authorizationPresent,
    required bool userAgentPresent,
    required bool apiKeyQueryPresent,
    required bool mediaQueryAbsent,
  }) {
    if (_owner.sealed) return;
    _observed = true;
    _row.expectedDestination &= expectedDestination;
    _row.redirectsDisabled &= redirectsDisabled;
    _row.cookiePresent |= cookiePresent;
    _row.refererPresent |= refererPresent;
    _row.authorizationPresent |= authorizationPresent;
    _row.userAgentPresent |= userAgentPresent;
    _row.apiKeyQueryPresent &= apiKeyQueryPresent;
    _row.mediaQueryAbsent &= mediaQueryAbsent;
    _owner._changed();
  }

  void response(int status, {required bool setCookiePresent}) {
    if (_owner.sealed) return;
    if (status < 100 || status > 599) {
      _owner.overflow = true;
      return;
    }
    _row.status = status;
    if (status != 200) _row.non200 = _owner._bounded(_row.non200 + 1);
    _row.setCookiePresent |= setCookiePresent;
    _owner._changed();
  }

  void bytes(int count) {
    if (_owner.sealed) return;
    _row.bytes = _owner._bounded(_row.bytes + count);
    _owner._changed();
  }

  void outcome(bool success) {
    if (_owner.sealed || _outcome) return;
    _outcome = true;
    if (success) {
      _row.completed = _owner._bounded(_row.completed + 1);
    } else {
      _row.failures = _owner._bounded(_row.failures + 1);
    }
    _owner._changed();
  }

  void close() {
    if (_owner.sealed || _closed) return;
    if (!_observed) _owner.overflow = true;
    _closed = true;
    _clock.stop();
    _row.closed = _owner._bounded(_row.closed + 1);
    _row.elapsedMs = _owner._bounded(
      _row.elapsedMs + _clock.elapsedMilliseconds,
    );
    _owner._active = _owner._bounded(_owner._active - 1);
    _owner._changed();
  }
}

final class _Row {
  final KlipyNativeOperation operation;
  final KlipyNativeLayer layer;
  int started = 0,
      completed = 0,
      failures = 0,
      closed = 0,
      non200 = 0,
      bytes = 0,
      elapsedMs = 0,
      status = 0;
  bool expectedDestination = true, redirectsDisabled = true;
  bool cookiePresent = false,
      refererPresent = false,
      authorizationPresent = false,
      userAgentPresent = false,
      setCookiePresent = false;
  bool apiKeyQueryPresent, mediaQueryAbsent;
  _Row(this.operation, this.layer)
    : apiKeyQueryPresent = operation != KlipyNativeOperation.media,
      mediaQueryAbsent = operation == KlipyNativeOperation.media;
  Map<String, Object> json() => {
    'operation': operation.name,
    'layer': layer.name,
    'started': started,
    'completed': completed,
    'failures': failures,
    'closed': closed,
    'non200': non200,
    'bytes': bytes,
    'elapsedMs': elapsedMs,
    'status': status,
    'expectedDestination': expectedDestination,
    'redirectsDisabled': redirectsDisabled,
    'cookiePresent': cookiePresent,
    'refererPresent': refererPresent,
    'authorizationPresent': authorizationPresent,
    'userAgentPresent': userAgentPresent,
    'apiKeyQueryPresent': apiKeyQueryPresent,
    'mediaQueryAbsent': mediaQueryAbsent,
    'setCookiePresent': setCookiePresent,
  };
}
