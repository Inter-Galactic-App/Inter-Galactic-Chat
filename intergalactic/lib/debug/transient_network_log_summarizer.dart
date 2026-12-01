import 'dart:async';

/// Bounds callback observations, not terminal failures. Callers supply only
/// fixed category labels as keys, never exception text or identifiers.
class TransientNetworkLogSummarizer {
  TransientNetworkLogSummarizer({required this.emitSummary});

  static const interval = Duration(minutes: 1);
  static const maxCategories = 16;
  static const overflowKey = 'kind=overflow';

  final void Function(String key, int repeats) emitSummary;
  final Map<String, _CallbackBucket> _buckets = {};
  Timer? _timer;

  void record(
    String key, {
    required void Function() emitSample,
    required void Function() countRepeat,
  }) {
    // Do not retain unbounded category combinations. Overflow has one sample
    // and one count shared by all additional categories in this window.
    if (!_buckets.containsKey(key) && _buckets.length >= maxCategories) {
      key = overflowKey;
    }
    final existing = _buckets[key];
    if (existing != null) {
      existing.repeats++;
      existing.countRepeat();
      return;
    }
    _buckets[key] = _CallbackBucket(countRepeat);
    _timer ??= Timer(interval, _finishWindow);
    emitSample();
  }

  void _finishWindow() {
    final finished = Map<String, _CallbackBucket>.of(_buckets);
    _buckets.clear();
    _timer = null;
    for (final entry in finished.entries) {
      if (entry.value.repeats > 0) {
        emitSummary(entry.key, entry.value.repeats);
      }
    }
  }

  /// Clear pending observations with the log, or at an isolated test boundary.
  void reset() {
    _timer?.cancel();
    _timer = null;
    _buckets.clear();
  }
}

class _CallbackBucket {
  _CallbackBucket(this.countRepeat);
  final void Function() countRepeat;
  int repeats = 0;
}
