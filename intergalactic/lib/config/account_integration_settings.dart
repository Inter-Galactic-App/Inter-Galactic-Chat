import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

enum OptionalIntegration { gif, urlPreview }

enum IntegrationMode { homeserver, custom, off }

enum IntegrationChoiceProvenance { defaultHomeserver, user, legacyAssignment }

/// Non-secret, device-local selection. This is not permission to issue a request.
class AccountIntegrationChoice {
  const AccountIntegrationChoice.homeserver()
    : mode = IntegrationMode.homeserver,
      endpoint = null,
      gifSetup = false,
      provenance = IntegrationChoiceProvenance.user;
  const AccountIntegrationChoice.off()
    : mode = IntegrationMode.off,
      endpoint = null,
      gifSetup = false,
      provenance = IntegrationChoiceProvenance.user;

  /// Explicit account-owned GIF configuration, without an invented URL.
  const AccountIntegrationChoice.gifCustom()
    : mode = IntegrationMode.custom,
      endpoint = null,
      gifSetup = true,
      provenance = IntegrationChoiceProvenance.user;
  factory AccountIntegrationChoice.custom(String endpoint) =>
      AccountIntegrationChoice._(
        IntegrationMode.custom,
        validateCustomIntegrationEndpoint(endpoint),
        IntegrationChoiceProvenance.user,
      );

  const AccountIntegrationChoice._(
    this.mode,
    this.endpoint,
    this.provenance, [
    this.gifSetup = false,
  ]);
  final IntegrationMode mode;
  final Uri? endpoint;
  final bool gifSetup;
  final IntegrationChoiceProvenance provenance;
}

/// Syntax validation only; DNS, origin authorization and consent remain separate.
/// Validate the original string before Uri can normalize path spelling.
Uri validateCustomIntegrationEndpoint(String value) {
  if (value.isEmpty ||
      utf8.encode(value).length > 2048 ||
      RegExp(r'[\s\\%\x00-\x1f\x7f]').hasMatch(value)) {
    throw const FormatException('Enter an unambiguous HTTPS endpoint.');
  }
  final schemeEnd = value.indexOf('://');
  final rawAuthority = schemeEnd < 0
      ? ''
      : value.substring(schemeEnd + 3).split('/').first;
  if (!RegExp(r'^[A-Za-z0-9.-]+(?::[0-9]+)?$').hasMatch(rawAuthority)) {
    throw const FormatException(
      'Endpoint authority cannot contain credentials.',
    );
  }
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.scheme != 'https' ||
      !uri.hasAuthority ||
      uri.userInfo.isNotEmpty ||
      uri.authority.contains('@') ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.port < 1 ||
      uri.port > 65535 ||
      !RegExp(r'^[a-zA-Z0-9.-]+$').hasMatch(uri.host) ||
      uri.host.length > 253 ||
      uri.host.endsWith('.')) {
    throw const FormatException('Enter an HTTPS endpoint without credentials.');
  }
  final labels = uri.host.toLowerCase().split('.');
  if (labels.length < 2 ||
      RegExp(r'^[0-9]+$').hasMatch(labels.last) ||
      {'local', 'localhost'}.contains(labels.last) ||
      labels.any(
        (label) =>
            label.length > 63 ||
            !RegExp(r'^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$').hasMatch(label),
      )) {
    throw const FormatException(
      'Use a public DNS hostname, not a local address.',
    );
  }
  final rawPath = value.substring(value.indexOf('://') + 3);
  final slash = rawPath.indexOf('/');
  if (slash >= 0 &&
      rawPath
          .substring(slash)
          .split('/')
          .any((segment) => segment == '.' || segment == '..')) {
    throw const FormatException('Endpoint paths cannot contain dot segments.');
  }
  if (uri.toString().contains('%')) {
    throw const FormatException('Use a plain endpoint path.');
  }
  return uri;
}

/// Explicit non-secret activity configuration for one Matrix identity. Legacy
/// global registration and tokens are retained, never assigned by guessing.
class AccountActivitySettings {
  const AccountActivitySettings({
    this.spotifyClientId = '',
    this.spotifyRedirectUri = '',
    this.spotifyRegistration = '',
    this.steamId = '',
    this.steamEndpoint = '',
  });
  final String spotifyClientId;
  final String spotifyRedirectUri;
  final String spotifyRegistration;
  final String steamId;
  final String steamEndpoint;
}

/// A prepared import is not runtime configuration. Its epoch is published only
/// with a consumed receipt after credential I/O settles.
class ActivityImportReservation {
  ActivityImportReservation(this.account, this.registration, this.receipts);
  final String account, registration;
  final Map<String, Map<String, dynamic>> receipts;
  String get spotifyEpoch => receipts['spotify']?['epoch'] as String? ?? '';
}

/// Immutable account binding, explicit legacy retention, and serialized durable
/// writes. No credentials are copied and no optional consumer is activated here.
class AccountIntegrationSettings {
  AccountIntegrationSettings(SharedPreferences store)
    : _state = _states[store] ??= _PreferenceState(store);
  static final _states = Expando<_PreferenceState>();
  static const _legacyKey = 'optional_services.legacy.v1';
  static const _relayKey = 'gif_search.relay_base_url';
  static const _apiKey = 'gif_search.klipy_api_key';
  final _PreferenceState _state;
  bool sharesStoreWith(AccountIntegrationSettings other) =>
      identical(_state, other._state);

  /// Shared synchronous notification after persistence or successful cache refresh.
  Stream<void> get onChanged => _state.changes.stream;

  /// Serialize clear/reload with all writes, including saves invoked while the
  /// action is awaiting. Callers must throw if their store operation reports false.
  /// Successful refresh invalidates old settings instances; failure preserves
  /// committed snapshots and does not announce a successful preference change.
  static Future<void> synchronizeStore(
    SharedPreferences store,
    Future<void> Function() action,
  ) {
    final state = _states[store] ??= _PreferenceState(store);
    return state.enqueue(() async {
      await action();
      state._committed.clear();
      state.changes.add(null);
    });
  }

  String _key(String matrixUserId, OptionalIntegration integration) {
    if (!matrixUserId.startsWith('@') ||
        matrixUserId.indexOf(':') < 2 ||
        matrixUserId.endsWith(':') ||
        matrixUserId.length > 512 ||
        RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(matrixUserId)) {
      throw const FormatException('An immutable Matrix user ID is required.');
    }
    final account = base64Url.encode(utf8.encode(matrixUserId));
    return 'optional_services.account.$account.${integration.name}';
  }

  AccountIntegrationChoice read(
    String matrixUserId,
    OptionalIntegration integration,
  ) {
    final raw = _state.read(_key(matrixUserId, integration));
    if (raw == null) {
      return const AccountIntegrationChoice._(
        IntegrationMode.homeserver,
        null,
        IntegrationChoiceProvenance.defaultHomeserver,
      );
    }
    try {
      final value = jsonDecode(raw);
      if (value is! Map ||
          value['version'] is! int ||
          value['version'] != 1 ||
          value['account'] != matrixUserId ||
          value['integration'] != integration.name) {
        throw const FormatException('Invalid account selection.');
      }
      final mode = IntegrationMode.values.byName(value['mode'] as String);
      final provenance = IntegrationChoiceProvenance.values.byName(
        value['provenance'] as String,
      );
      final gifSetup = value['gifSetup'] == true;
      if ((value.containsKey('gifSetup') && value['gifSetup'] is! bool) ||
          (gifSetup &&
              (integration != OptionalIntegration.gif ||
                  mode != IntegrationMode.custom ||
                  value['endpoint'] != null))) {
        throw const FormatException('Invalid account GIF selection.');
      }
      final endpoint = mode == IntegrationMode.custom && !gifSetup
          ? validateCustomIntegrationEndpoint(value['endpoint'] as String)
          : null;
      if (mode != IntegrationMode.custom && value['endpoint'] != null) {
        throw const FormatException('Unexpected endpoint.');
      }
      return AccountIntegrationChoice._(mode, endpoint, provenance, gifSetup);
    } catch (_) {
      return const AccountIntegrationChoice.off();
    }
  }

  Future<void> save(
    String matrixUserId,
    OptionalIntegration integration,
    AccountIntegrationChoice choice,
  ) {
    if (choice.gifSetup && integration != OptionalIntegration.gif) {
      throw const FormatException(
        'GIF setup cannot select another integration.',
      );
    }
    final key = _key(matrixUserId, integration);
    return _state.write(
      key,
      () => jsonEncode({
        'version': 1,
        'account': matrixUserId,
        'integration': integration.name,
        'mode': choice.mode.name,
        'endpoint': choice.endpoint?.toString(),
        'provenance': choice.provenance.name,
        if (choice.gifSetup) 'gifSetup': true,
      }),
    );
  }

  String _activityKey(String account) =>
      '${_key(account, OptionalIntegration.gif)}.activity.v1';

  int activityGeneration(String account) =>
      _state.revisions[_activityKey(account)] ?? 0;

  // Receipts live outside removable account setup. One atomic write publishes
  // imported settings and consumed receipts; old per-account records are retained.
  static const activityDocumentKey = 'optional_services.activity.v2';
  int activityIntent(String account) => _state.activityIntents[account] ?? 0;

  Map<String, dynamic> _activityDocument() {
    final raw = _state.read(activityDocumentKey);
    if (raw == null)
      return {
        'version': 2,
        'accounts': <String, dynamic>{},
        'receipts': <String, dynamic>{},
      };
    final doc = jsonDecode(raw);
    if (doc is! Map<String, dynamic> ||
        doc['version'] != 2 ||
        doc['accounts'] is! Map<String, dynamic> ||
        doc['receipts'] is! Map<String, dynamic>)
      throw const FormatException('Unsupported activity retention envelope.');
    return doc;
  }

  Map<String, dynamic> _encodeActivity(
    String account,
    AccountActivitySettings value,
  ) => {
    'version': 1,
    'account': account,
    'spotifyClientId': value.spotifyClientId.trim(),
    'spotifyRedirectUri': value.spotifyRedirectUri.trim(),
    'spotifyRegistration': value.spotifyRegistration,
    'steamId': value.steamId.trim(),
    'steamEndpoint': value.steamEndpoint.trim(),
  };

  static String _nonce() {
    final random = Random.secure();
    return List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  AccountActivitySettings readActivity(String account) {
    try {
      _activityKey(account);
      final doc = _activityDocument();
      final accounts = doc['accounts'] as Map<String, dynamic>;
      final old = _state.read(_activityKey(account));
      final value = accounts.containsKey(account)
          ? accounts[account]
          : old == null
          ? null
          : jsonDecode(old);
      if (value == null) return const AccountActivitySettings();
      if (value is! Map ||
          value['version'] != 1 ||
          value['account'] != account ||
          value['spotifyRegistration'] is! String ||
          !RegExp(
            r'^[a-f0-9]{64}$',
          ).hasMatch(value['spotifyRegistration'] as String))
        return const AccountActivitySettings();
      final endpoint = value['steamEndpoint'] as String;
      if (endpoint.isNotEmpty) validateCustomIntegrationEndpoint(endpoint);
      return AccountActivitySettings(
        spotifyClientId: value['spotifyClientId'] as String,
        spotifyRedirectUri: value['spotifyRedirectUri'] as String,
        spotifyRegistration: value['spotifyRegistration'] as String,
        steamId: value['steamId'] as String,
        steamEndpoint: endpoint,
      );
    } catch (_) {
      return const AccountActivitySettings();
    }
  }

  Future<void> saveActivity(
    String account,
    AccountActivitySettings value, {
    bool reconnect = false,
  }) {
    _activityKey(account);
    final endpoint = value.steamEndpoint.trim();
    if (endpoint.isNotEmpty) validateCustomIntegrationEndpoint(endpoint);
    // Invalidate held imports when user intent changes, before an awaited save.
    _state.activityIntents[account] = activityIntent(account) + 1;
    return _state.write(activityDocumentKey, () {
      final doc = _activityDocument();
      final prior = readActivity(account);
      final same =
          prior.spotifyClientId == value.spotifyClientId.trim() &&
          prior.spotifyRedirectUri == value.spotifyRedirectUri.trim();
      (doc['accounts'] as Map<String, dynamic>)[account] = _encodeActivity(
        account,
        AccountActivitySettings(
          spotifyClientId: value.spotifyClientId,
          spotifyRedirectUri: value.spotifyRedirectUri,
          spotifyRegistration:
              !reconnect && same && prior.spotifyRegistration.isNotEmpty
              ? prior.spotifyRegistration
              : _nonce(),
          steamId: value.steamId,
          steamEndpoint: endpoint,
        ),
      );
      return jsonEncode(doc);
    }, revisionKey: _activityKey(account));
  }

  /// Activity-specific serialization prevents two retries from sharing/erasing
  /// the same staged destination. Ordinary settings writes retain their queue.
  Future<T> serializeActivityImport<T>(Future<T> Function() action) async {
    final prior = _state.activityImportTail;
    final result = prior.then((_) => action());
    _state.activityImportTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  void _requireEmptyProviders(String account, Iterable<String> providers) {
    final doc = _activityDocument();
    final entries = doc['accounts'] as Map<String, dynamic>;
    final old = _state.read(_activityKey(account));
    final stored = entries.containsKey(account)
        ? entries[account]
        : old == null
        ? null
        : jsonDecode(old);
    if (stored != null &&
        (stored is! Map ||
            stored['version'] != 1 ||
            stored['account'] != account ||
            stored['spotifyClientId'] is! String ||
            stored['spotifyRedirectUri'] is! String ||
            stored['steamId'] is! String ||
            stored['steamEndpoint'] is! String ||
            stored['spotifyRegistration'] is! String ||
            !RegExp(
              r'^[a-f0-9]{64}$',
            ).hasMatch(stored['spotifyRegistration'] as String)))
      throw StateError('Existing activity setup requires review.');
    if (stored != null && (stored['steamEndpoint'] as String).isNotEmpty)
      validateCustomIntegrationEndpoint(stored['steamEndpoint'] as String);
    final config = readActivity(account);
    for (final provider in providers) {
      if (provider == 'spotify'
          ? config.spotifyClientId.isNotEmpty ||
                config.spotifyRedirectUri.isNotEmpty
          : config.steamId.isNotEmpty || config.steamEndpoint.isNotEmpty)
        throw StateError('Existing connection must not be overwritten.');
    }
  }

  Future<ActivityImportReservation> prepareActivityImport({
    required String account,
    required String registration,
    required Map<String, Map<String, String>> metadata,
    required bool Function() isCurrent,
  }) async {
    _activityKey(account);
    if (registration.isEmpty ||
        metadata.isEmpty ||
        metadata.keys.any((p) => p != 'spotify' && p != 'steam'))
      throw StateError('Select retained setup for a confirmed account.');
    late ActivityImportReservation reservation;
    await _state.write(activityDocumentKey, () {
      if (!isCurrent()) throw StateError('Account or setup changed.');
      _requireEmptyProviders(account, metadata.keys);
      final doc = _activityDocument();
      final receipts = doc['receipts'] as Map<String, dynamic>;
      final selected = <String, Map<String, dynamic>>{};
      for (final provider in metadata.keys) {
        final existing = receipts[provider];
        if (existing != null) {
          if (existing is! Map<String, dynamic> ||
              existing['status'] != 'prepared' ||
              existing['account'] != account ||
              existing['registration'] != registration ||
              jsonEncode(existing['metadata']) !=
                  jsonEncode(metadata[provider]) ||
              existing['id'] is! String ||
              existing['epoch'] is! String ||
              !RegExp(r'^[a-f0-9]{64}$').hasMatch(existing['id'] as String) ||
              !RegExp(r'^[a-f0-9]{64}$').hasMatch(existing['epoch'] as String))
            throw StateError('Previous setup is already reserved or imported.');
          selected[provider] = Map<String, dynamic>.from(existing);
        } else {
          selected[provider] = {
            'status': 'prepared',
            'account': account,
            'registration': registration,
            'metadata': metadata[provider],
            'id': _nonce(),
            'epoch': _nonce(),
          };
          receipts[provider] = selected[provider];
        }
      }
      reservation = ActivityImportReservation(account, registration, selected);
      return jsonEncode(doc);
    });
    return reservation;
  }

  Future<void> publishActivityImport(
    ActivityImportReservation reservation,
    AccountActivitySettings value, {
    required bool Function() isCurrent,
  }) => _state.enqueue(() async {
    if (!isCurrent()) throw StateError('Account or setup changed.');
    _requireEmptyProviders(reservation.account, reservation.receipts.keys);
    final doc = _activityDocument();
    final receipts = doc['receipts'] as Map<String, dynamic>;
    for (final entry in reservation.receipts.entries) {
      if (jsonEncode(receipts[entry.key]) != jsonEncode(entry.value))
        throw StateError('Import reservation changed.');
      receipts[entry.key] = {...entry.value, 'status': 'consumed'};
    }
    final accounts = doc['accounts'] as Map<String, dynamic>;
    final prior = readActivity(reservation.account);
    accounts[reservation.account] = _encodeActivity(reservation.account, value);
    final encoded = jsonEncode(doc);
    if (!await _state.store.setString(activityDocumentKey, encoded))
      throw StateError('Preference save failed.');
    if (!isCurrent()) {
      // Cache never exposes staged credentials. Persist the consumed receipt
      // with the previous setup; a revoked import cannot be resurrected.
      accounts[reservation.account] = _encodeActivity(
        reservation.account,
        AccountActivitySettings(
          spotifyClientId: prior.spotifyClientId,
          spotifyRedirectUri: prior.spotifyRedirectUri,
          spotifyRegistration: prior.spotifyRegistration.isEmpty
              ? _nonce()
              : prior.spotifyRegistration,
          steamId: prior.steamId,
          steamEndpoint: prior.steamEndpoint,
        ),
      );
      final rollback = jsonEncode(doc);
      if (!await _state.store.setString(activityDocumentKey, rollback))
        throw StateError('Import cancellation could not be saved.');
      _state._committed[activityDocumentKey] = rollback;
      throw StateError('Account changed during publication.');
    }
    _state._committed[activityDocumentKey] = encoded;
    final key = _activityKey(reservation.account);
    _state.revisions[key] = (_state.revisions[key] ?? 0) + 1;
    _state.changes.add(null);
  });

  /// One atomic envelope; originals remain untouched for recovery and rollback.
  Future<void> migrateLegacy() => _state.write(_legacyKey, () {
    final existing = _state.read(_legacyKey);
    if (existing != null) {
      _decodeLegacy(
        existing,
      ); // Corruption is not permission to overwrite data.
      return null;
    }
    final rawRelay = _state.store.get(_relayKey);
    String? relay;
    if (rawRelay is String) {
      try {
        relay = validateCustomIntegrationEndpoint(rawRelay).toString();
      } on FormatException {}
    }
    final key = _state.store.get(_apiKey);
    return jsonEncode({
      'version': 1,
      'provenance': 'explicitLegacy',
      'relayPresent': rawRelay != null,
      'relay': relay,
      'keyPresent': key is String && key.trim().isNotEmpty,
    });
  });

  Map<String, dynamic> _decodeLegacy(String raw) {
    final value = jsonDecode(raw);
    if (value is! Map<String, dynamic> ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['provenance'] != 'explicitLegacy' ||
        value['relayPresent'] is! bool ||
        value['keyPresent'] is! bool ||
        (value['relay'] != null && value['relay'] is! String)) {
      throw const FormatException('Unsupported legacy retention envelope.');
    }
    if (value['keyAccount'] != null)
      _key(value['keyAccount'] as String, OptionalIntegration.gif);
    if (value['relay'] != null)
      validateCustomIntegrationEndpoint(value['relay'] as String);
    return value;
  }

  Map<String, dynamic>? get _legacy {
    try {
      final raw = _state.read(_legacyKey);
      return raw == null ? null : _decodeLegacy(raw);
    } catch (_) {
      return null;
    }
  }

  String? get retainedLegacyGifRelay => _legacy?['relay'] as String?;
  bool get hasRetainedLegacyGifKey => _legacy?['keyPresent'] == true;
  bool get migrationReady => _legacy != null;

  /// Association only. The original secret stays retained and inactive; this
  /// does not classify it as an approved direct key or grant relay forwarding.
  String? get retainedLegacyGifKeyAccount => _legacy?['keyAccount'] as String?;

  Future<void> assignLegacyGifKey(String account) {
    _key(account, OptionalIntegration.gif);
    return _state.write(_legacyKey, () {
      final retained = _legacy;
      if (retained == null || retained['keyPresent'] != true)
        throw StateError('No retained GIF credential.');
      final owner = retained['keyAccount'];
      if (owner != null && owner != account)
        throw StateError('Credential belongs to another account.');
      return jsonEncode({...retained, 'keyAccount': account});
    });
  }

  Future<void> clearLegacyGifKeyAssignment(String account) =>
      _state.write(_legacyKey, () {
        final retained = _legacy;
        if (retained == null || retained['keyAccount'] != account) return null;
        return jsonEncode({...retained, 'keyAccount': null});
      });

  Future<void> assignLegacyGifRelay(String matrixUserId) async {
    final relay = retainedLegacyGifRelay;
    if (relay == null) throw StateError('No validated retained GIF relay.');
    await save(
      matrixUserId,
      OptionalIntegration.gif,
      AccountIntegrationChoice._(
        IntegrationMode.custom,
        validateCustomIntegrationEndpoint(relay),
        IntegrationChoiceProvenance.legacyAssignment,
      ),
    );
  }
}

class _PreferenceState {
  _PreferenceState(this.store);
  final SharedPreferences store;
  final _committed = <String, String?>{};
  final revisions = <String, int>{};
  Future<void> _tail = Future<void>.value();
  Future<void> activityImportTail = Future<void>.value();
  final activityIntents = <String, int>{};
  final changes = StreamController<void>.broadcast(sync: true);

  String? read(String key) {
    if (!_committed.containsKey(key)) {
      final value = store.get(key);
      _committed[key] = value is String
          ? value
          : value == null
          ? null
          : '!invalid';
    }
    return _committed[key];
  }

  Future<void> write(
    String key,
    String? Function() encode, {
    String? revisionKey,
  }) {
    return enqueue(() async {
      // Snapshot at execution, after any preceding reset and before the store's
      // optimistic setString cache mutation (even when persistence fails).
      read(key);
      final value = encode();
      if (value == null) return;
      if (!await store.setString(key, value))
        throw StateError('Preference save failed.');
      _committed[key] = value;
      final revision = revisionKey ?? key;
      revisions[revision] = (revisions[revision] ?? 0) + 1;
      changes.add(null);
    });
  }

  Future<void> enqueue(Future<void> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }
}
