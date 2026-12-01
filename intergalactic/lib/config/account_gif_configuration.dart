import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account_integration_settings.dart';

enum GifAccountSource { personal, relay, app }

/// A storage port, not a provider client. No method here performs network I/O.
abstract interface class GifCredentialStorage {
  Future<String?> read(String reference);
  Future<void> write(String reference, String value);
  Future<void> delete(String reference);
}

final class SecureGifCredentialStorage implements GifCredentialStorage {
  const SecureGifCredentialStorage({
    FlutterSecureStorage storage = const FlutterSecureStorage(),
  }) : _storage = storage;
  final FlutterSecureStorage _storage;
  @override
  Future<String?> read(String reference) => _storage.read(key: reference);
  @override
  Future<void> write(String reference, String value) =>
      _storage.write(key: reference, value: value);
  @override
  Future<void> delete(String reference) => _storage.delete(key: reference);
}

final class GifAccountSetup {
  const GifAccountSetup._({
    required this.source,
    required this.provider,
    required this.sourceNonce,
    this.credentialReference,
    this.platform,
    this.endpoint,
    this.protocol,
    this.mediaDelivery,
    this.profile,
    this.reportingEndpoint,
    this.reportingProtocol,
  });
  final GifAccountSource source;
  final String provider;
  final String sourceNonce;
  final String? credentialReference;
  final String? platform;
  final Uri? endpoint;
  final String? protocol;
  final String? mediaDelivery;
  final String? profile;
  final Uri? reportingEndpoint;
  final String? reportingProtocol;
  String? get relayOrigin => endpoint?.origin;

  @override
  String toString() => 'GifAccountSetup(${source.name}, $provider, redacted)';
}

/// One account's local setup, secure key reference and scoped consent. Stored
/// setup is configuration only: the caller still owns route/session admission.
class AccountGifConfiguration {
  AccountGifConfiguration(
    SharedPreferences store, {
    GifCredentialStorage? credentials,
    bool Function()? isCurrentStore,
  }) : _state = _states[store] ??= _GifStoreState(store),
       _credentials = credentials ?? const SecureGifCredentialStorage(),
       _isCurrentStore = isCurrentStore ?? _alwaysCurrent;

  static final _states = Expando<_GifStoreState>();
  static bool _alwaysCurrent() => true;
  final _GifStoreState _state;
  final GifCredentialStorage _credentials;
  final bool Function() _isCurrentStore;
  static const _providers = {'klipy', 'giphy'};
  static const _platforms = {
    'windows',
    'macos',
    'linux',
    'android',
    'ios',
    'web',
  };
  static final _referencePattern = RegExp(r'^ig\.gif\.key\.[A-Za-z0-9_-]{22}$');
  static final _noncePattern = RegExp(r'^[A-Za-z0-9_-]{22}$');

  Stream<void> get onChanged => _state.changes.stream;
  int generation(String account) {
    _accountKey(account);
    return _state.generations[account] ?? 0;
  }

  bool get isCurrentStore => _isCurrentStore();

  bool isAvailable(String account) {
    if (!_isCurrentStore() || _state.blocked.contains(account)) return false;
    try {
      final value = _load(account);
      return value?.setup != null && value!.cleanup.isEmpty;
    } catch (_) {
      return false;
    }
  }

  GifAccountSetup? read(String account) {
    if (!_isCurrentStore()) return null;
    try {
      return _load(account)?.setup;
    } catch (_) {
      return null;
    }
  }

  Future<void> savePersonal(
    String account, {
    required String provider,
    required String key,
    required bool permissionConfirmed,
    required String platform,
    String credentialClass = 'public-client',
  }) {
    _provider(provider);
    if (!permissionConfirmed ||
        credentialClass != 'public-client' ||
        !_platforms.contains(platform) ||
        !_validKey(key)) {
      throw const FormatException(
        'Confirm a supported direct-client key and platform.',
      );
    }
    final reference = 'ig.gif.key.${_randomId()}';
    final setup = GifAccountSetup._(
      source: GifAccountSource.personal,
      provider: provider,
      sourceNonce: _randomId(),
      credentialReference: reference,
      platform: platform,
    );
    return _replace(account, setup, key: key);
  }

  Future<void> saveRelay(
    String account, {
    required String provider,
    required String endpoint,
    required String protocol,
    required String mediaDelivery,
    required bool permissionConfirmed,
    String? profile,
    String? reportingEndpoint,
    String? reportingProtocol,
  }) {
    // Public GIPHY policy does not permit a standard proxy. A checkbox cannot
    // manufacture an unreviewed exception or a new provider/relay profile.
    if (provider != 'klipy' ||
        !permissionConfirmed ||
        !{'ig.gif.v2', 'klipy-legacy.v1'}.contains(protocol) ||
        !{'direct-provider', 'same-origin-relay'}.contains(mediaDelivery)) {
      throw const FormatException(
        'A supported, permitted relay profile is required.',
      );
    }
    final uri = validateCustomIntegrationEndpoint(endpoint);
    Uri? reporting;
    if (protocol == 'ig.gif.v2') {
      if (profile != 'klipy.relay-link.v1' ||
          reportingProtocol != 'ig.gif.share.v1' ||
          reportingEndpoint == null) {
        throw const FormatException(
          'An explicit supported relay sharing profile is required.',
        );
      }
      reporting = validateCustomIntegrationEndpoint(reportingEndpoint);
      if (reporting.origin != uri.origin) {
        throw const FormatException(
          'Search and share URLs must have the same HTTPS origin.',
        );
      }
    } else if (profile != null ||
        reportingEndpoint != null ||
        reportingProtocol != null) {
      throw const FormatException(
        'Retained legacy relay setup requires explicit upgrade.',
      );
    }
    return _replace(
      account,
      GifAccountSetup._(
        source: GifAccountSource.relay,
        provider: provider,
        sourceNonce: _randomId(),
        endpoint: uri,
        protocol: protocol,
        mediaDelivery: mediaDelivery,
        profile: profile,
        reportingEndpoint: reporting,
        reportingProtocol: reportingProtocol,
      ),
    );
  }

  Future<void> saveApp(String account) => _replace(
    account,
    GifAccountSetup._(
      source: GifAccountSource.app,
      provider: 'klipy',
      sourceNonce: _randomId(),
    ),
  );

  Future<String?> readCredential(
    String account, {
    int? expectedGeneration,
  }) async {
    final admitted = expectedGeneration ?? generation(account);
    if (!isAvailable(account) || generation(account) != admitted) return null;
    final setup = read(account);
    if (setup?.source != GifAccountSource.personal) return null;
    final reference = setup!.credentialReference!;
    try {
      final value = await _credentials.read(reference);
      if (!isAvailable(account) ||
          generation(account) != admitted ||
          read(account)?.sourceNonce != setup.sourceNonce ||
          !_validKey(value)) {
        return null;
      }
      return value;
    } catch (_) {
      return null;
    }
  }

  bool hasConsent(
    String account, {
    required String signature,
    bool playback = false,
  }) {
    _signature(signature);
    if (!_isCurrentStore() || _state.blocked.contains(account)) return false;
    try {
      return _load(account)?.consents[_consentKey(signature, playback)] == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> setConsent(
    String account, {
    required String signature,
    bool playback = false,
    required bool enabled,
  }) {
    _signature(signature);
    return _mutate(account, (prior) async {
      final value = prior.copy();
      final slot = _consentKey(signature, playback);
      if (enabled) {
        value.consents[slot] = true;
      } else {
        value.consents.remove(slot);
        value.registrations.removeWhere((key, _) => key.endsWith(':$slot'));
      }
      return value;
    }, retireSlot: enabled ? null : _consentKey(signature, playback));
  }

  /// Creation is deliberate and consented; no provider random-ID endpoint.
  Future<String?> registration(
    String account, {
    required String provider,
    required String signature,
    bool playback = false,
  }) async {
    _provider(provider);
    _signature(signature);
    if (!hasConsent(account, signature: signature, playback: playback))
      return null;
    final admitted = generation(account);
    return _state.enqueue(() async {
      if (!_current(account, admitted) ||
          !hasConsent(account, signature: signature, playback: playback))
        return null;
      final prior = _load(account) ?? _GifEnvelope.empty();
      final slot = '$provider:${_consentKey(signature, playback)}';
      if (prior.registrations[slot] case final existing?) return existing;
      final identifier = _randomId();
      final next = prior.copy()..registrations[slot] = identifier;
      await _persist(account, next, admitted);
      if (!_current(account, admitted) ||
          !hasConsent(account, signature: signature, playback: playback))
        return null;
      return identifier;
    });
  }

  /// Invalidates held work immediately; setup itself can be retained for review.
  Future<void> revoke(String account) => _mutate(
    account,
    (prior) async => prior.copy()
      ..consents.clear()
      ..registrations.clear(),
    retireAll: true,
  );

  /// Disable only the named provider's playback role, entirely offline.
  Future<void> revokePlaybackProvider(
    String account, {
    required String provider,
  }) {
    _provider(provider);
    final retired = (_load(account)?.consents.keys ?? const <String>[])
        .where((slot) => _providerPlaybackSlot(slot, account, provider))
        .toSet();
    return _mutate(account, (prior) async {
      final next = prior.copy();
      next.consents.removeWhere(
        (slot, _) => _providerPlaybackSlot(slot, account, provider),
      );
      next.registrations.removeWhere((slot, _) {
        final separator = slot.indexOf(':');
        return separator > 0 &&
            _providerPlaybackSlot(
              slot.substring(separator + 1),
              account,
              provider,
            );
      });
      return next;
    }, retireSlots: retired);
  }

  static bool _providerPlaybackSlot(
    String slot,
    String account,
    String provider,
  ) {
    if (!slot.startsWith('playback:')) return false;
    try {
      final signature = jsonDecode(slot.substring('playback:'.length));
      return signature is List &&
          signature.length == 9 &&
          signature.every((value) => value is String) &&
          signature[0] == 'gif-consent-v1' &&
          signature[1] == account &&
          signature[3] == provider &&
          signature[8] == 'playback';
    } catch (_) {
      return false;
    }
  }

  Future<void> remove(String account) {
    final admitted = _admit(account);
    _state.retireAll[account] = admitted;
    return _state.enqueue(() async {
      if (!_current(account, admitted)) return;
      final prior = _load(account) ?? _GifEnvelope.empty();
      final cleanup = {
        ...prior.cleanup,
        if (prior.setup?.credentialReference case final ref?) ref,
      };
      // Persist revocation before attempting secure erasure, so failed deletion
      // cannot revive a key after process restart or same-account sign-in.
      final tombstone = _GifEnvelope(null, {}, {}, cleanup);
      await _persist(account, tombstone, admitted);
      await _cleanup(account, tombstone, admitted);
    });
  }

  Future<void> retryCleanup(String account) {
    final admitted = _admit(account);
    return _state.enqueue(() async {
      if (!_current(account, admitted)) return;
      await _cleanup(account, _load(account) ?? _GifEnvelope.empty(), admitted);
    });
  }

  Future<void> _replace(String account, GifAccountSetup setup, {String? key}) {
    final admitted = _admit(account);
    _state.retireAll[account] = admitted;
    return _state.enqueue(() async {
      if (!_current(account, admitted)) return;
      final prior = _load(account) ?? _GifEnvelope.empty();
      final reference = setup.credentialReference;
      var keyWritten = false;
      try {
        if (reference != null) {
          // Persist only a recovery intent before creating a secure entry. The
          // prior setup remains the owner until the later association commit.
          final pending = prior.copy()..cleanup.add(reference);
          await _persist(account, pending, admitted);
          if (!_current(account, admitted)) return;
          await _credentials.write(reference, key!);
          keyWritten = true;
          if (!_current(account, admitted)) {
            await _credentials.delete(reference);
            return;
          }
        }
        final next = _GifEnvelope(setup, {}, {}, {
          ...prior.cleanup,
          if (prior.setup?.credentialReference case final old?) old,
        });
        await _persist(account, next, admitted);
        if (!_current(account, admitted)) return;
        await _cleanup(account, next, admitted);
      } catch (_) {
        _state.blocked.add(account);
        // A failed metadata commit never transfers ownership to another account.
        if (keyWritten &&
            reference != null &&
            _load(account)?.setup?.credentialReference != reference) {
          try {
            await _credentials.delete(reference);
          } catch (_) {
            /* Retain safe refusal. */
          }
        }
        throw StateError('GIF configuration could not be saved.');
      }
    });
  }

  Future<void> _mutate(
    String account,
    Future<_GifEnvelope> Function(_GifEnvelope) change, {
    String? retireSlot,
    Set<String> retireSlots = const {},
    bool retireAll = false,
  }) {
    final admitted = _admit(account);
    if (retireAll) _state.retireAll[account] = admitted;
    if (retireSlot != null) {
      (_state.retiredSlots[account] ??= {})[retireSlot] = admitted;
    }
    for (final slot in retireSlots) {
      (_state.retiredSlots[account] ??= {})[slot] = admitted;
    }
    return _state.enqueue(() async {
      if (!_current(account, admitted)) return;
      try {
        final next = await change(_load(account) ?? _GifEnvelope.empty());
        await _persist(account, next, admitted);
        if (next.cleanup.isEmpty && _current(account, admitted)) {
          _state.blocked.remove(account);
          _state.notify();
        }
      } catch (_) {
        _state.blocked.add(account);
        throw StateError('GIF configuration could not be saved.');
      }
    });
  }

  Future<void> _cleanup(
    String account,
    _GifEnvelope value,
    int admitted,
  ) async {
    if (value.cleanup.isEmpty) {
      if (_current(account, admitted)) {
        _state.blocked.remove(account);
        _state.notify();
      }
      return;
    }
    for (final reference in value.cleanup) {
      if (!_current(account, admitted)) return;
      try {
        await _credentials.delete(reference);
      } catch (_) {
        throw StateError('GIF credential cleanup did not complete.');
      }
    }
    if (!_current(account, admitted)) return;
    final next = value.copy()..cleanup.clear();
    await _persist(account, next, admitted);
    if (_current(account, admitted)) {
      _state.blocked.remove(account);
      _state.notify();
    }
  }

  Future<void> _persist(
    String account,
    _GifEnvelope value,
    int admitted,
  ) async {
    if (!_current(account, admitted)) return;
    final pref = _accountKey(account);
    final encoded = _encode(account, value);
    final empty =
        value.setup == null &&
        value.consents.isEmpty &&
        value.registrations.isEmpty &&
        value.cleanup.isEmpty;
    if (utf8.encode(encoded).length > 32768 ||
        value.consents.length > 16 ||
        value.registrations.length > 32 ||
        value.cleanup.length > 16) {
      throw StateError('GIF configuration storage limit exceeded.');
    }
    await AccountIntegrationSettings.synchronizeStore(_state.store, () async {
      if (!_current(account, admitted)) return;
      final written = empty
          ? await _state.store.remove(pref)
          : await _state.store.setString(pref, encoded);
      if (!written) {
        throw StateError('GIF configuration write failed.');
      }
      // Record successful settlement even if a newer revocation arrived while
      // the platform write was held. That queued mutation must see what exists.
      _state.committed[pref] = empty ? null : encoded;
      if (_current(account, admitted)) {
        _state.retireAll.remove(account);
        _state.retiredSlots.remove(account);
      }
    });
    _state.notify();
  }

  int _admit(String account) {
    _accountKey(account);
    if (!_isCurrentStore())
      throw StateError('GIF account store is no longer current.');
    final next = ++_state.revision;
    _state.generations[account] = next;
    _state.blocked.add(account);
    _state.notify();
    return next;
  }

  bool _current(String account, int admitted) =>
      _isCurrentStore() && generation(account) == admitted;

  _GifEnvelope? _load(String account) {
    final key = _accountKey(account);
    final raw = _state.committed.putIfAbsent(
      key,
      () => _state.store.getString(key),
    );
    if (raw == null) return null;
    try {
      if (utf8.encode(raw).length > 32768) throw const FormatException();
      final data = jsonDecode(raw);
      if (data is! Map<String, dynamic> ||
          data['version'] != 1 ||
          data['account'] != account ||
          data.keys.any(
            (key) => !{
              'version',
              'account',
              'setup',
              'consents',
              'registrations',
              'cleanup',
            }.contains(key),
          )) {
        throw const FormatException();
      }
      final rawSetup = data['setup'];
      GifAccountSetup? setup;
      if (rawSetup != null) {
        if (rawSetup is! Map<String, dynamic> ||
            rawSetup['permissionConfirmed'] != true ||
            rawSetup.keys.any(
              (key) => !{
                'source',
                'provider',
                'sourceNonce',
                'reference',
                'platform',
                'endpoint',
                'protocol',
                'mediaDelivery',
                'profile',
                'reportingEndpoint',
                'reportingProtocol',
                'permissionConfirmed',
              }.contains(key),
            )) {
          throw const FormatException();
        }
        final source = GifAccountSource.values.byName(
          rawSetup['source'] as String,
        );
        final provider = rawSetup['provider'] as String;
        _provider(provider);
        final nonce = rawSetup['sourceNonce'] as String;
        if (!_noncePattern.hasMatch(nonce)) throw const FormatException();
        final reference = rawSetup['reference'] as String?;
        final platform = rawSetup['platform'] as String?;
        final endpoint = rawSetup['endpoint'] as String?;
        final protocol = rawSetup['protocol'] as String?;
        final delivery = rawSetup['mediaDelivery'] as String?;
        final profile = rawSetup['profile'] as String?;
        final reportingEndpoint = rawSetup['reportingEndpoint'] as String?;
        final reportingProtocol = rawSetup['reportingProtocol'] as String?;
        Uri? reporting;
        if (source == GifAccountSource.personal) {
          if (reference == null ||
              !_referencePattern.hasMatch(reference) ||
              !_platforms.contains(platform) ||
              endpoint != null ||
              protocol != null ||
              delivery != null) {
            throw const FormatException();
          }
        } else if (source == GifAccountSource.relay) {
          if (provider != 'klipy' ||
              reference != null ||
              platform != null ||
              endpoint == null ||
              !{'ig.gif.v2', 'klipy-legacy.v1'}.contains(protocol) ||
              !{'direct-provider', 'same-origin-relay'}.contains(delivery))
            throw const FormatException();
          final declarationPresent =
              profile != null ||
              reportingEndpoint != null ||
              reportingProtocol != null;
          if (declarationPresent) {
            if (protocol != 'ig.gif.v2' ||
                profile != 'klipy.relay-link.v1' ||
                reportingProtocol != 'ig.gif.share.v1' ||
                reportingEndpoint == null) {
              throw const FormatException();
            }
            reporting = validateCustomIntegrationEndpoint(reportingEndpoint);
            if (reporting.origin !=
                validateCustomIntegrationEndpoint(endpoint).origin) {
              throw const FormatException();
            }
          }
        } else if (provider != 'klipy' ||
            reference != null ||
            platform != null ||
            endpoint != null ||
            protocol != null ||
            delivery != null) {
          throw const FormatException();
        }
        if (source != GifAccountSource.relay &&
            (profile != null ||
                reportingEndpoint != null ||
                reportingProtocol != null)) {
          throw const FormatException();
        }
        setup = GifAccountSetup._(
          source: source,
          provider: provider,
          sourceNonce: nonce,
          credentialReference: reference,
          platform: platform,
          endpoint: endpoint == null
              ? null
              : validateCustomIntegrationEndpoint(endpoint),
          protocol: protocol,
          mediaDelivery: delivery,
          profile: profile,
          reportingEndpoint: reporting,
          reportingProtocol: reportingProtocol,
        );
      }
      final consents = Map<String, bool>.from(data['consents'] as Map);
      final registrations = Map<String, String>.from(
        data['registrations'] as Map,
      );
      final cleanup = (data['cleanup'] as List).cast<String>().toSet();
      if (consents.length > 16 ||
          registrations.length > 32 ||
          cleanup.length > 16 ||
          consents.entries.any(
            (entry) => !entry.value || !_validSlot(entry.key),
          ) ||
          registrations.entries.any(
            (entry) =>
                !_validRegistrationSlot(entry.key) ||
                !_noncePattern.hasMatch(entry.value),
          ) ||
          cleanup.any((value) => !_referencePattern.hasMatch(value)))
        throw const FormatException();
      // Retirement happens at admission, even if a later queued regrant
      // supersedes the revocation's write. Regrant cannot reuse the old ID.
      if (_state.retireAll.containsKey(account)) {
        consents.clear();
        registrations.clear();
      }
      for (final slot in (_state.retiredSlots[account] ?? {}).keys) {
        consents.remove(slot);
        registrations.removeWhere((key, _) => key.endsWith(':$slot'));
      }
      return _GifEnvelope(setup, consents, registrations, cleanup);
    } catch (_) {
      throw StateError('GIF account configuration is invalid.');
    }
  }

  static bool _validSlot(String value) =>
      (value.startsWith('search:') || value.startsWith('playback:')) &&
      _validSignature(value.substring(value.indexOf(':') + 1));
  static bool _validRegistrationSlot(String value) {
    final separator = value.indexOf(':');
    return separator > 0 &&
        _providers.contains(value.substring(0, separator)) &&
        _validSlot(value.substring(separator + 1));
  }

  static String _consentKey(String signature, bool playback) =>
      '${playback ? 'playback' : 'search'}:$signature';
  static bool _validSignature(String value) =>
      value.isNotEmpty &&
      utf8.encode(value).length <= 4096 &&
      !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value);
  static void _signature(String value) {
    if (!_validSignature(value))
      throw const FormatException(
        'A bounded GIF consent identity is required.',
      );
  }

  static void _provider(String value) {
    if (!_providers.contains(value))
      throw const FormatException('Unsupported GIF provider.');
  }

  static bool _validKey(String? value) =>
      value != null &&
      value.isNotEmpty &&
      value.length <= 512 &&
      value.codeUnits.every((unit) => unit >= 33 && unit <= 126);
  static String _accountKey(String account) {
    if (!account.startsWith('@') ||
        account.indexOf(':') < 2 ||
        account.endsWith(':') ||
        account.length > 512 ||
        RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(account)) {
      throw const FormatException('An immutable Matrix account is required.');
    }
    return 'optional_services.gif.v1.${base64Url.encode(utf8.encode(account))}';
  }

  static String _randomId() {
    final random = Random.secure();
    return base64Url
        .encode(List<int>.generate(16, (_) => random.nextInt(256)))
        .replaceAll('=', '');
  }

  static String _encode(String account, _GifEnvelope value) => jsonEncode({
    'version': 1,
    'account': account,
    'setup': value.setup == null
        ? null
        : {
            'source': value.setup!.source.name,
            'provider': value.setup!.provider,
            'sourceNonce': value.setup!.sourceNonce,
            'reference': value.setup!.credentialReference,
            'platform': value.setup!.platform,
            'endpoint': value.setup!.endpoint?.toString(),
            'protocol': value.setup!.protocol,
            'mediaDelivery': value.setup!.mediaDelivery,
            'profile': value.setup!.profile,
            'reportingEndpoint': value.setup!.reportingEndpoint?.toString(),
            'reportingProtocol': value.setup!.reportingProtocol,
            'permissionConfirmed': true,
          },
    'consents': value.consents,
    'registrations': value.registrations,
    'cleanup': value.cleanup.toList(),
  });
}

class _GifEnvelope {
  _GifEnvelope(this.setup, this.consents, this.registrations, this.cleanup);
  factory _GifEnvelope.empty() => _GifEnvelope(null, {}, {}, {});
  final GifAccountSetup? setup;
  final Map<String, bool> consents;
  final Map<String, String> registrations;
  final Set<String> cleanup;
  _GifEnvelope copy() =>
      _GifEnvelope(setup, {...consents}, {...registrations}, {...cleanup});
}

class _GifStoreState {
  _GifStoreState(this.store);
  final SharedPreferences store;
  final Map<String, String?> committed = {};
  final Map<String, int> generations = {};
  final Map<String, int> retireAll = {};
  final Map<String, Map<String, int>> retiredSlots = {};
  final Set<String> blocked = {};
  final changes = StreamController<void>.broadcast(sync: true);
  int revision = 0;
  int _pendingNotifications = 0;
  bool _notifying = false;
  Future<void> _tail = Future.value();
  Future<T> enqueue<T>(Future<T> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return next;
  }

  void notify() {
    _pendingNotifications++;
    if (_notifying) return;
    _notifying = true;
    try {
      while (_pendingNotifications > 0) {
        _pendingNotifications--;
        changes.add(null);
      }
    } finally {
      _notifying = false;
    }
  }
}
