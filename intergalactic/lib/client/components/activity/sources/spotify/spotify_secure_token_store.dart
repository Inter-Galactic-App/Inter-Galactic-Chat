import 'dart:convert';
import 'package:crypto/crypto.dart';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intergalactic/client/components/activity/sources/spotify/spotify_token_store.dart';

const defaultSpotifySecureTokenKey = 'intergalactic.spotify.tokens.v1';

abstract class SecureKeyValueStore {
  Future<String?> read({required String key});
  Future<void> write({required String key, required String value});
  Future<void> delete({required String key});
}

class FlutterSecureKeyValueStore implements SecureKeyValueStore {
  const FlutterSecureKeyValueStore({
    FlutterSecureStorage storage = const FlutterSecureStorage(),
  }) : _storage = storage;

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read({required String key}) => _storage.read(key: key);

  @override
  Future<void> write({required String key, required String value}) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete({required String key}) => _storage.delete(key: key);
}

class SecureSpotifyTokenStore implements SpotifyTokenStore {
  SecureSpotifyTokenStore({
    SecureKeyValueStore storage = const FlutterSecureKeyValueStore(),
    this.key = defaultSpotifySecureTokenKey,
  }) : _storage = storage;

  final SecureKeyValueStore _storage;
  final String key;

  @override
  Future<void> clear() => _storage.delete(key: key);

  @override
  Future<SpotifyTokenSet?> read() async {
    final raw = await _storage.read(key: key);
    if (raw == null || raw.trim().isEmpty) {
      return null;
    }

    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        await clear();
        return null;
      }
      final payload = decoded.map(
        (key, value) => MapEntry(key.toString(), value),
      );

      final accessToken = payload['access_token'];
      if (accessToken is! String || accessToken.trim().isEmpty) {
        await clear();
        return null;
      }

      return SpotifyTokenSet(
        accessToken: accessToken,
        refreshToken: _stringValue(payload['refresh_token']),
        expiresAt: _dateTimeValue(payload['expires_at']),
        scopes: _scopes(payload['scopes']),
      );
    } catch (_) {
      await clear();
      return null;
    }
  }

  /// Explicit legacy association only. Malformed source data remains retained;
  /// storage errors propagate, and syntax is not provider validation.
  Future<SpotifyTokenSet?> readRetainedForImport() async {
    final raw = await _storage.read(key: key);
    if (raw == null || raw.isEmpty || raw.length > 65536) return null;
    try {
      final value = jsonDecode(raw);
      if (value is! Map<String, dynamic>) return null;
      bool token(Object? v) =>
          v is String &&
          v.isNotEmpty &&
          v.length <= 16384 &&
          !RegExp(r'[\x00-\x20\x7f]').hasMatch(v);
      if (!token(value['access_token']) ||
          (value['refresh_token'] != null && !token(value['refresh_token'])) ||
          (value['expires_at'] != null &&
              (value['expires_at'] is! String ||
                  DateTime.tryParse(value['expires_at'] as String) == null)) ||
          value['scopes'] is! List ||
          (value['scopes'] as List).length > 128 ||
          (value['scopes'] as List).any(
            (s) =>
                s is! String ||
                s.length > 256 ||
                RegExp(r'[\x00-\x20\x7f]').hasMatch(s),
          ))
        return null;
      return SpotifyTokenSet(
        accessToken: value['access_token'] as String,
        refreshToken: value['refresh_token'] as String?,
        expiresAt: value['expires_at'] == null
            ? null
            : DateTime.parse(value['expires_at'] as String),
        scopes: (value['scopes'] as List).cast<String>(),
      );
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(SpotifyTokenSet tokens) {
    return _storage.write(
      key: key,
      value: jsonEncode({
        'access_token': tokens.accessToken,
        if (tokens.refreshToken != null) 'refresh_token': tokens.refreshToken,
        if (tokens.expiresAt != null)
          'expires_at': tokens.expiresAt!.toUtc().toIso8601String(),
        'scopes': tokens.scopes,
      }),
    );
  }

  String? _stringValue(Object? value) {
    if (value is String && value.isNotEmpty) {
      return value;
    }

    return null;
  }

  DateTime? _dateTimeValue(Object? value) {
    if (value is String && value.isNotEmpty) {
      return DateTime.tryParse(value);
    }

    return null;
  }

  List<String> _scopes(Object? value) {
    if (value is! List) {
      return const [];
    }

    return value.whereType<String>().toList(growable: false);
  }
}

/// A fixed account/local-registration/OAuth-registration namespace. Old global
/// credentials remain untouched and inactive. The same key serializes I/O across
/// replacements. Unowned/revoked writes settle and are erased; retained runtime
/// ownership may preserve a completed write without reviving its stale handle.
class AccountSpotifyTokenStore implements SpotifyTokenStore {
  AccountSpotifyTokenStore({
    required String account,
    required String registration,
    required String clientId,
    required String redirectUri,
    String credentialEpoch = '',
    required bool Function() isCurrent,
    bool Function()? retainsCredentialOwnership,
    SecureKeyValueStore storage = const FlutterSecureKeyValueStore(),
  }) : _isCurrent = isCurrent,
       _retainsCredentialOwnership = retainsCredentialOwnership,
       _store = SecureSpotifyTokenStore(
         storage: storage,
         key:
             'intergalactic.spotify.account.v2.${sha256.convert(utf8.encode(jsonEncode([account, registration, clientId, redirectUri, credentialEpoch])))}',
       ) {
    (_registrations[registration] ??= {}).add(this);
  }
  final bool Function() _isCurrent;
  final bool Function()? _retainsCredentialOwnership;
  final SecureSpotifyTokenStore _store;
  bool _revoked = false;
  static final _pending = <String, Future<void>>{};
  static final _registrations = <String, Set<AccountSpotifyTokenStore>>{};
  static Future<void>? revokeRegistration(String registration) {
    final stores = _registrations.remove(registration);
    return stores == null
        ? null
        : Future.wait(stores.map((store) => store.revoke()));
  }

  bool get isCurrent => !_revoked && _isCurrent();

  Future<T> _serialize<T>(Future<T> Function() action) async {
    final prior = _pending[_store.key];
    late final Future<T> result;
    result = (() async {
      if (prior != null) await prior;
      return await action();
    })();
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _pending[_store.key] = settled;
    try {
      return await result;
    } finally {
      if (identical(_pending[_store.key], settled)) _pending.remove(_store.key);
    }
  }

  @override
  Future<SpotifyTokenSet?> read() => _serialize(() async {
    if (!isCurrent) return null;
    final tokens = await _store.read();
    return isCurrent ? tokens : null;
  });
  @override
  Future<void> write(SpotifyTokenSet tokens) => _serialize(() async {
    if (!isCurrent) return;
    await _store.write(tokens);
    if (!isCurrent) {
      // A focus/privacy transition or ordinary app close does not revoke an
      // account-owned persisted credential. Explicit revoke always wins;
      // staged imports do not opt into this retention predicate.
      final retained = _retainsCredentialOwnership?.call() ?? false;
      if (_revoked || !retained) await _store.clear();
    }
  });
  @override
  Future<void> clear() => _serialize(() async {
    if (isCurrent) await _store.clear();
  });
  Future<void> revoke() {
    _revoked = true;
    return _serialize(_store.clear);
  }
}
