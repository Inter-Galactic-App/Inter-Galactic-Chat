import 'dart:async';

import 'package:intergalactic/config/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Preference<T> {
  static SharedPreferences? _preferences;
  static int _storeIncarnation = 0;
  static final _storeChanges = StreamController<int>.broadcast(sync: true);
  static final _pendingStoreChanges = <int>[];
  static bool _notifyingStoreChange = false;

  /// Identity-only notification; pointer and epoch are coherent before listeners
  /// run. Nested replacements queue their notification, not a reentrant add.
  static Stream<int> get onStoreChanged => _storeChanges.stream;

  static SharedPreferences? get preferences => _preferences;
  static set preferences(SharedPreferences? store) {
    if (identical(_preferences, store)) return;
    _storeIncarnation++;
    _preferences = store;
    _pendingStoreChanges.add(_storeIncarnation);
    if (_notifyingStoreChange) return;
    _notifyingStoreChange = true;
    try {
      while (_pendingStoreChanges.isNotEmpty) {
        _storeChanges.add(_pendingStoreChanges.removeAt(0));
      }
    } finally {
      _notifyingStoreChange = false;
    }
  }

  /// Belongs to the shared store slot, not a Preferences wrapper. Every identity
  /// transition, including null and A-B-A, permanently fences older bindings.
  static int get storeIncarnation => _storeIncarnation;
  static int _nextWriteGeneration = 0;
  static final _writeGenerations = <String, int>{};

  /// Admission-time revision shared across wrappers, including failed writes.
  /// A revoke/regrant must not revive work admitted before the revoke.
  static int generationFor(Iterable<String> keys) {
    var generation = 0;
    for (final key in keys) {
      final value = _writeGenerations[key] ?? 0;
      if (value > generation) generation = value;
    }
    return generation;
  }

  final String key;
  final T defaultValue;
  late T? Function() _getter;
  late T Function()? _defaultGetter;
  late Future<void> Function(T value) _setter;

  Stream<T> get onChanged => _controller.stream;

  StreamController<T> _controller = StreamController.broadcast();

  Preference(
    this.key, {
    required this.defaultValue,
    required T? Function() getter,
    required Future<void> Function(T value) setter,
    T Function()? defaultGetter,
  }) {
    _getter = getter;
    _setter = setter;
    _defaultGetter = defaultGetter;
  }

  /// Runs after a preference is persisted and BEFORE [set] returns, with the
  /// preference key. Installed by startup on iOS for the notification policy
  /// snapshot (S&C C3: "written in the same operation as the preference
  /// change"). A listener on [onChanged] would fire after the caller
  /// continued, which is the window the condition closes.
  static Future<void> Function(String key)? afterWrite;

  /// Runs after the whole store is cleared.
  static Future<void> Function()? afterClear;

  Future<void> set(T value) async {
    _writeGenerations[key] = ++_nextWriteGeneration;
    await _setter(value);
    final hook = afterWrite;
    if (hook != null) {
      try {
        await hook(key);
      } catch (_) {
        // The hook owns its own logging; a preference write never fails
        // because a derived artefact could not be written.
      }
    }
    Preferences.onSettingChangedController.add(null);
    _controller.add(value);
  }

  T get value => _getter() ?? _defaultGetter?.call() ?? defaultValue;

  @override
  bool operator ==(Object other) {
    throw Exception(
      "Do not check for equality on a preference, check the preferences value",
    );
  }

  @override
  String toString() {
    throw Exception(
      "Do not convert a preference to string, use the preferences value",
    );
  }
}
