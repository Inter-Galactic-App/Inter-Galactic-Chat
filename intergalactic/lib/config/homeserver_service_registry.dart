import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';
import 'package:matrix/matrix.dart';
import 'package:intergalactic/client/optional_services/optional_service_runtime.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport.dart';
import 'package:intergalactic/client/optional_services/optional_gif_v2.dart';
import 'account_integration_settings.dart';
import 'gif_client_configuration.dart';

const optionalServicesNamespace = 'space.ourgalaxy.intergalactic.services';

/// Short-lived proof returned by the selected Matrix account. Never log it.
final class GifOpenIdProof {
  const GifOpenIdProof(
    this.accessToken,
    this.matrixServerName,
    this.tokenType,
    this.expiresIn,
  );
  final String accessToken, matrixServerName, tokenType;
  final int expiresIn;
  @override
  String toString() => 'GifOpenIdProof(redacted)';
}

/// Initial public input domain: ASCII DNS labels, not a Unicode IDNA converter.
/// Explicit server-name ports remain part of binding, including explicit443.
class OptionalServiceAuthority {
  OptionalServiceAuthority._(this.serverName, this.host);
  factory OptionalServiceAuthority.parse(String raw) {
    if (raw.length > 259 ||
        !RegExp(r'^[A-Za-z0-9.-]+(?::[0-9]+)?$').hasMatch(raw)) {
      throw const FormatException('Unsupported Matrix server name.');
    }
    final uri = validateCustomIntegrationEndpoint('https://$raw');
    final portStart = raw.indexOf(':');
    final explicit = portStart < 0
        ? ''
        : ':${int.parse(raw.substring(portStart + 1))}';
    return OptionalServiceAuthority._(
      '${uri.host.toLowerCase()}$explicit',
      uri.host.toLowerCase(),
    );
  }
  final String serverName;
  final String host;
  Uri get wellKnown => Uri.https(host, '/.well-known/matrix/client');
  String get origin => Uri.https(host).origin;
}

enum ServiceDiscoveryState {
  unavailable,
  unsupported,
  loading,
  available,
  absent,
  invalid,
}

/// A configuration snapshot for a single account and generation. It is not
/// credential authority or a reusable transport permit. Consumers must resolve
/// again before EACH operation, and apply their independent consent/rights gate.
class OptionalServiceSelection {
  const OptionalServiceSelection._(
    this.integration,
    this.mode,
    this.endpoint,
    this.protocol,
    this.generation,
    this._owner,
    this._validUntil,
    this.capabilityGeneration, [
    this.gifAbsent = false,
    this.gifRelayPolicy,
  ]);
  final OptionalIntegration integration;
  final IntegrationMode mode;
  final Uri? endpoint;
  final String? protocol;
  final int generation;
  final int capabilityGeneration;

  /// True only for a validated, currently leased omission; not quarantine.
  final bool gifAbsent;
  final OptionalGifV2Policy? gifRelayPolicy;
  final Object _owner;
  final Duration? _validUntil;
}

class HomeserverServiceRegistry extends ChangeNotifier {
  HomeserverServiceRegistry({
    required this.matrixUserId,
    required this.session,
    required this.settings,
    OptionalServiceTransport? transport,
    Future<GifOpenIdProof?> Function()? gifOpenIdProof,
    Duration Function()? clock,
    bool Function()? isCurrentStore,
  }) : _transport = transport,
       _gifOpenIdProof = gifOpenIdProof,
       _isCurrentStore = isCurrentStore,
       _clock = clock ?? optionalServiceElapsed {
    final serverName = matrixUserId.startsWith('@')
        ? matrixUserId.domain
        : null;
    if (serverName != null) {
      try {
        _authority = OptionalServiceAuthority.parse(serverName);
      } on FormatException {}
    }
    _choiceSignature = _choices();
    _settingsSubscription = settings.onChanged.listen((_) {
      if (_closed) return;
      if (!settings.migrationReady) {
        _timer?.cancel();
        _drop(ServiceDiscoveryState.unavailable);
        _choiceGeneration++;
        _generation++;
        invalidateGifConfiguration();
        return;
      }
      if (!session.isCurrent) return;
      final next = _choices();
      if (next == _choiceSignature) return;
      _choiceSignature = next;
      _observedCapabilities = const {};
      _observationUntil = null;
      _choiceGeneration++;
      _generation++;
      _gifFallbackBlocked = false;
      _gifAbsentUntil = null;
      _gifAbsenceReusable = false;
      invalidateGifConfiguration();
      _timer?.cancel();
      notifyListeners();
    });
  }
  final String matrixUserId;
  final OptionalServiceSession session;
  final AccountIntegrationSettings settings;
  final OptionalServiceTransport? _transport;
  final Future<GifOpenIdProof?> Function()? _gifOpenIdProof;
  final Duration Function() _clock;
  final bool Function()? _isCurrentStore;
  OptionalServiceAuthority? get authority => _authority;
  OptionalServiceAuthority? _authority;
  late final StreamSubscription<void> _settingsSubscription;
  late String _choiceSignature;
  _DiscoverySnapshot? _snapshot;
  // Presentation evidence only: never retain no-store endpoints or permits.
  Set<OptionalIntegration> _observedCapabilities = const {};
  Duration? _observationUntil;
  String _semanticSignature = '';
  Duration? _authorizationUntil;
  int _generation = 0;
  int _choiceGeneration = 0;
  int get choiceGeneration => _choiceGeneration;
  int _previewCapabilityGeneration = 0;
  bool _previewRejected = false;
  OptionalServiceSelection? _lastRejectedPreview;
  Duration _previewRefreshAfter = Duration.zero;
  int _gifCapabilityGeneration = 0;

  /// Changes only when GIF authorization is invalidated, not for loading or
  /// presentation-only discovery notifications.
  (int, int) get gifAuthorizationGeneration =>
      (_generation, _gifCapabilityGeneration);
  bool _gifRejected = false;
  bool _gifFallbackBlocked = false;
  Duration _gifRefreshAfter = Duration.zero;
  Duration? _gifAbsentUntil;
  bool _gifAbsenceReusable = false;
  int _gifAbsenceReceipt = 0;
  _GifConfigurationCache? _gifConfiguration;
  int _gifCredentialGeneration = 0;
  final _gifLeases = Expando<_GifConfigurationLease>();
  int get gifCredentialGeneration => _gifCredentialGeneration;
  bool get gifIsAbsent =>
      _alive &&
      !_gifFallbackBlocked &&
      _gifAbsenceReusable &&
      settings.read(matrixUserId, OptionalIntegration.gif).mode ==
          IntegrationMode.homeserver &&
      _gifAbsentUntil != null &&
      _clock() < _gifAbsentUntil!;
  bool rejectedPreview(OptionalServiceSelection selection) =>
      _alive && identical(_lastRejectedPreview, selection);
  bool _closed = false;
  Timer? _timer;
  Future<_DiscoverySnapshot?>? _pending;
  Duration _nextAttempt = Duration.zero;
  Duration _failureCooldownUntil = Duration.zero;
  int _failures = 0;
  final _jitter = Random();
  ServiceDiscoveryState _state = ServiceDiscoveryState.unavailable;
  bool get hasCurrentStore => _isCurrentStore?.call() ?? true;
  bool get _alive =>
      !_closed &&
      session.isCurrent &&
      settings.migrationReady &&
      hasCurrentStore;
  bool get discoverySupported => authority != null && _transport != null;
  int get generation => _generation;
  ServiceDiscoveryState get state =>
      _alive ? _state : ServiceDiscoveryState.unavailable;

  /// Last validated capability presence, bounded by its original observation
  /// lifetime. This cannot supply an endpoint or authorize a consumer operation.
  ServiceDiscoveryState observedStateFor(OptionalIntegration feature) {
    if (!_alive ||
        settings.read(matrixUserId, feature).mode != IntegrationMode.homeserver)
      return ServiceDiscoveryState.unavailable;
    if (_state == ServiceDiscoveryState.available ||
        _state == ServiceDiscoveryState.absent && _observationUntil != null) {
      if (_observationUntil == null ||
          _clock() >= _observationUntil! ||
          feature == OptionalIntegration.urlPreview && _previewRejected ||
          feature == OptionalIntegration.gif && _gifRejected)
        return ServiceDiscoveryState.unavailable;
      return _observedCapabilities.contains(feature)
          ? ServiceDiscoveryState.available
          : ServiceDiscoveryState.absent;
    }
    return _state;
  }

  bool get _wantsDiscovery => OptionalIntegration.values.any(
    (feature) =>
        settings.read(matrixUserId, feature).mode == IntegrationMode.homeserver,
  );
  String _choices() => OptionalIntegration.values
      .map((feature) {
        final choice = settings.read(matrixUserId, feature);
        return '${choice.mode.name}:${choice.endpoint}:${choice.gifSetup}:${choice.provenance.name}';
      })
      .join('|');

  Future<void> save(
    OptionalIntegration feature,
    AccountIntegrationChoice choice,
  ) async {
    if (!_alive) throw StateError('Account session is no longer current.');
    await settings.save(matrixUserId, feature, choice);
  }

  OptionalServiceSelection selection(OptionalIntegration feature) =>
      _selection(feature, _snapshot);
  OptionalServiceSelection _selection(
    OptionalIntegration feature,
    _DiscoverySnapshot? snapshot, {
    bool currentOperation = false,
  }) {
    final choice = settings.read(matrixUserId, feature);
    Uri? endpoint;
    String? protocol;
    OptionalGifV2Policy? relayPolicy;
    if (_alive && choice.mode == IntegrationMode.custom) {
      endpoint = choice.endpoint;
      protocol = 'custom';
    } else if (_alive &&
        choice.mode == IntegrationMode.homeserver &&
        snapshot != null &&
        (currentOperation ||
            snapshot.reusable && _clock() < snapshot.expires)) {
      final capability =
          (feature == OptionalIntegration.urlPreview && _previewRejected) ||
              (feature == OptionalIntegration.gif && _gifRejected)
          ? null
          : snapshot.capabilities[feature];
      endpoint = capability?.endpoint;
      protocol = capability?.protocol;
      relayPolicy = capability?.gifRelayPolicy;
    }
    final gifAbsent =
        feature == OptionalIntegration.gif &&
        choice.mode == IntegrationMode.homeserver &&
        !_gifRejected &&
        !_gifFallbackBlocked &&
        _gifAbsentUntil != null &&
        _clock() < _gifAbsentUntil! &&
        (currentOperation || _gifAbsenceReusable);
    return OptionalServiceSelection._(
      feature,
      choice.mode,
      endpoint,
      protocol,
      generation,
      this,
      gifAbsent
          ? _gifAbsentUntil
          : choice.mode == IntegrationMode.homeserver && endpoint != null
          ? currentOperation
                ? snapshot!.foregroundUntil
                : snapshot!.expires
          : null,
      feature == OptionalIntegration.urlPreview
          ? _previewCapabilityGeneration
          : _gifCapabilityGeneration,
      gifAbsent,
      relayPolicy,
    );
  }

  /// Refreshes no-cache/expired metadata before returning current-operation
  /// configuration. No-store/TTL0 snapshots are returned only through this call,
  /// never held in the registry or exposed by selection().
  Future<OptionalServiceSelection> resolve(OptionalIntegration feature) async {
    final choice = settings.read(matrixUserId, feature);
    if (choice.mode != IntegrationMode.homeserver || !_alive)
      return selection(feature);
    if (feature == OptionalIntegration.urlPreview && _previewRejected) {
      _refreshRejectedPreview();
      return selection(feature);
    }
    if (feature == OptionalIntegration.gif && _gifRejected) {
      _refreshRejectedGif();
      return selection(feature);
    }
    if (feature == OptionalIntegration.gif && gifIsAbsent) {
      return selection(feature);
    }
    if (_snapshot case final snapshot?
        when snapshot.reusable && _clock() < snapshot.expires) {
      return _selection(feature, snapshot);
    }
    if (_clock() < _failureCooldownUntil &&
        !(feature == OptionalIntegration.gif &&
            _gifAbsentUntil != null &&
            !_gifAbsenceReusable)) {
      return selection(feature);
    }
    final absenceReceipt = _gifAbsenceReceipt;
    final snapshot = await _refresh(force: true);
    return _selection(
      feature,
      snapshot,
      currentOperation:
          snapshot != null ||
          feature == OptionalIntegration.gif &&
              absenceReceipt != _gifAbsenceReceipt,
    );
  }

  /// Resolve only after the current account's source-specific consent. The
  /// anonymous configuration endpoint is never a receiver for a provider key.
  Future<GifClientConfiguration?> resolveGifClientConfiguration({
    required String platform,
    required String channel,
    required bool Function() isAllowed,
    GifDiagnosticReporter? onDiagnostic,
  }) async {
    void report(GifDiagnosticStage stage, {int? statusCode}) =>
        onDiagnostic?.call(stage, statusCode: statusCode);
    if (!_alive || !isAllowed()) {
      report(GifDiagnosticStage.configurationResponse);
      return null;
    }
    final selected = await resolve(OptionalIntegration.gif);
    bool current() => isCurrent(selected) && isAllowed();
    final endpoint = selected.endpoint;
    if (!current() ||
        selected.mode != IntegrationMode.homeserver ||
        !{
          GifClientConfiguration.protocol,
          GifClientConfiguration.openIdProtocol,
        }.contains(selected.protocol) ||
        endpoint == null) {
      report(GifDiagnosticStage.configurationSelectionInvalid);
      return null;
    }
    final cached = _gifConfiguration;
    if (cached != null &&
        cached.platform == platform &&
        cached.channel == channel &&
        cached.selection.generation == selected.generation &&
        cached.selection.endpoint == endpoint &&
        isCurrent(cached.selection) &&
        _clock() < cached.expires) {
      return _gifLease(cached.value, selected, cached.expires, isAllowed);
    }
    final authenticated =
        selected.protocol == GifClientConfiguration.openIdProtocol;
    OptionalMetadataResponse? response;
    Duration? proofUntil;
    if (authenticated) {
      final requestProof = _gifOpenIdProof;
      if (requestProof == null) {
        report(GifDiagnosticStage.openIdProofCreation);
        return null;
      }
      final started = _clock();
      GifOpenIdProof? proof;
      try {
        proof = await requestProof();
      } catch (_) {
        report(GifDiagnosticStage.openIdProofCreation);
        _gifFallbackBlocked = true;
        invalidateGifConfiguration();
        return null;
      }
      if (!current() ||
          proof == null ||
          proof.tokenType != 'Bearer' ||
          proof.expiresIn < 1 ||
          proof.expiresIn > 3600 ||
          proof.accessToken.isEmpty ||
          proof.accessToken.length > 4089 ||
          proof.accessToken.codeUnits.any((unit) => unit < 33 || unit > 126)) {
        report(GifDiagnosticStage.openIdProofCreation);
        _gifFallbackBlocked = true;
        invalidateGifConfiguration();
        return null;
      }
      try {
        if (OptionalServiceAuthority.parse(proof.matrixServerName).serverName !=
            authority!.serverName)
          throw const FormatException('OpenID issuer mismatch.');
      } catch (_) {
        report(GifDiagnosticStage.openIdProofCreation);
        _gifFallbackBlocked = true;
        invalidateGifConfiguration();
        return null;
      }
      proofUntil = started + Duration(seconds: proof.expiresIn);
      if (!current() || _clock() >= proofUntil) {
        report(GifDiagnosticStage.openIdProofCreation);
        return null;
      }
      response = await _transport?.inspectAuthenticatedGif(
        endpoint,
        account: session.account,
        isCurrent: current,
        openIdToken: proof.accessToken,
      );
    } else {
      response = await _transport?.inspectMetadata(
        endpoint,
        account: session.account,
        isCurrent: current,
        bodyLimit: GifClientConfiguration.bodyLimit,
        requireJsonContentType: true,
      );
    }
    if (!current()) {
      report(GifDiagnosticStage.configurationSelectionChanged);
      return null;
    }
    if (response == null) {
      report(GifDiagnosticStage.configurationTransportUnavailable);
    }
    // inspectMetadata completes after actual transport cleanup. A refresh
    // must not compete for the account slot before that settlement.
    if (response?.statusCode == 404 || response?.statusCode == 410) {
      report(
        GifDiagnosticStage.configurationResponse,
        statusCode: response?.statusCode,
      );
      invalidateGifCapability(selected);
      return null;
    }
    if (response?.status != OptionalMetadataStatus.valid ||
        response?.body == null ||
        response?.statusCode != null && response!.statusCode != 200) {
      report(
        GifDiagnosticStage.configurationResponse,
        statusCode: response?.statusCode,
      );
      _gifFallbackBlocked = true;
      invalidateGifConfiguration();
      return null;
    }
    try {
      final value = GifClientConfiguration.fromJson(
        response!.body!,
        serverName: authority!.serverName,
        platform: platform,
        channel: channel,
      );
      if (authenticated &&
          (value.provider != 'klipy' ||
              value.cacheTtl > const Duration(seconds: 300)))
        throw const FormatException('Unsupported authenticated GIF document.');
      final evidence = _CacheEvidence(response, strict: true);
      final expires = [
        response.receivedAt + value.cacheTtl,
        evidence.expires,
        if (proofUntil != null) proofUntil,
        if (selected._validUntil != null) selected._validUntil,
        if (_authorizationUntil != null) _authorizationUntil!,
      ].reduce((a, b) => a < b ? a : b);
      if (!current() || _clock() >= expires) {
        invalidateGifConfiguration();
        return null;
      }
      // Every fresh key document starts a new credential incarnation, including
      // a changed key whose operator forgot to advance the declared revision.
      _gifCredentialGeneration++;
      _gifFallbackBlocked = false;
      _gifConfiguration = evidence.reusable
          ? _GifConfigurationCache(value, selected, expires, platform, channel)
          : null;
      return _gifLease(value, selected, expires, isAllowed);
    } catch (_) {
      report(
        GifDiagnosticStage.platformChannelValidation,
        statusCode: response?.statusCode,
      );
      _gifFallbackBlocked = true;
      invalidateGifConfiguration();
      return null;
    }
  }

  GifClientConfiguration _gifLease(
    GifClientConfiguration value,
    OptionalServiceSelection selection,
    Duration expires,
    bool Function() isAllowed,
  ) {
    final copy = value.copy();
    _gifLeases[copy] = _GifConfigurationLease(
      selection,
      _gifCredentialGeneration,
      expires,
      isAllowed,
    );
    return copy;
  }

  bool isCurrentGifConfiguration(GifClientConfiguration value) {
    final lease = _gifLeases[value];
    return lease != null &&
        lease.credentialGeneration == _gifCredentialGeneration &&
        _clock() < lease.expires &&
        isCurrent(lease.selection) &&
        lease.isAllowed();
  }

  void invalidateGifConfiguration() {
    _gifConfiguration = null;
    _gifCredentialGeneration++;
  }

  /// Called only after the matching consumer's transport has settled. It
  /// cannot convert an explicitly advertised failed capability into absence.
  void invalidateGifCapability(OptionalServiceSelection selection) {
    if (selection.integration != OptionalIntegration.gif ||
        selection.mode != IntegrationMode.homeserver ||
        !isCurrent(selection)) {
      return;
    }
    _gifRejected = true;
    _gifFallbackBlocked = true;
    _gifCapabilityGeneration++;
    _gifAbsentUntil = null;
    _gifAbsenceReusable = false;
    invalidateGifConfiguration();
    notifyListeners();
    _refreshRejectedGif();
  }

  void _refreshRejectedGif() {
    if (!_alive ||
        _clock() < _gifRefreshAfter ||
        _clock() < _failureCooldownUntil ||
        settings.read(matrixUserId, OptionalIntegration.gif).mode !=
            IntegrationMode.homeserver) {
      return;
    }
    _gifRefreshAfter = _clock() + const Duration(seconds: 30);
    unawaited(_refresh(force: true));
  }

  Future<Map<String, Object?>?> preview(
    OptionalServiceSelection selection,
    Uri target, {
    required bool Function() isAllowed,
    void Function(int status)? onStatus,
  }) async {
    bool current() => isCurrent(selection) && isAllowed();
    final endpoint = selection.endpoint;
    if (selection.integration != OptionalIntegration.urlPreview ||
        endpoint == null ||
        !['ig.url-preview.v1', 'custom'].contains(selection.protocol) ||
        !current())
      return null;
    int? status;
    final result = await _transport?.preview(
      endpoint,
      target,
      account: session.account,
      isCurrent: current,
      onStatus: (value) {
        status = value;
        onStatus?.call(value);
      },
    );
    // A normal status is delivered only after response/socket cleanup. Await
    // transport completion before refresh: metadata shares this account's slot.
    if (current() &&
        selection.mode == IntegrationMode.homeserver &&
        (status == 404 || status == 410)) {
      _previewRejected = true;
      _previewCapabilityGeneration++;
      _lastRejectedPreview = selection;
      notifyListeners();
      _refreshRejectedPreview();
      return null;
    }
    return current() ? result : null;
  }

  void _refreshRejectedPreview() {
    if (!_alive ||
        _clock() < _previewRefreshAfter ||
        _clock() < _failureCooldownUntil ||
        settings.read(matrixUserId, OptionalIntegration.urlPreview).mode !=
            IntegrationMode.homeserver)
      return;
    _previewRefreshAfter = _clock() + const Duration(seconds: 30);
    unawaited(_refresh(force: true));
  }

  bool isCurrent(OptionalServiceSelection value) =>
      _alive &&
      identical(value._owner, this) &&
      value.generation == generation &&
      (value.integration != OptionalIntegration.gif ||
          value.mode != IntegrationMode.homeserver ||
          value.capabilityGeneration == _gifCapabilityGeneration) &&
      (value.mode != IntegrationMode.homeserver ||
          value.integration != OptionalIntegration.urlPreview ||
          value.capabilityGeneration == _previewCapabilityGeneration) &&
      (value._validUntil == null || _clock() < value._validUntil) &&
      (value.mode != IntegrationMode.homeserver ||
          value.endpoint == null ||
          _authorizationUntil != null && _clock() < _authorizationUntil!);

  Future<void> refresh({bool force = false}) async {
    await _refresh(force: force);
  }

  Future<_DiscoverySnapshot?> _refresh({required bool force}) {
    if (_pending case final pending?) return pending;
    if (!_alive || !_wantsDiscovery) return Future.value(null);
    if (!discoverySupported) {
      _state = ServiceDiscoveryState.unsupported;
      notifyListeners();
      return Future.value(null);
    }
    if (!force && _clock() < _nextAttempt) return Future.value(_reusable());
    final completion = Completer<_DiscoverySnapshot?>();
    _pending = completion.future;
    unawaited(() async {
      try {
        completion.complete(await _load());
      } catch (_) {
        completion.complete(null);
      } finally {
        if (identical(_pending, completion.future)) _pending = null;
      }
    }());
    return completion.future;
  }

  _DiscoverySnapshot? _reusable() {
    final snapshot = _snapshot;
    return snapshot != null && snapshot.reusable && _clock() < snapshot.expires
        ? snapshot
        : null;
  }

  Future<_DiscoverySnapshot?> _load() async {
    _state = ServiceDiscoveryState.loading;
    notifyListeners();
    _Delegation? delegation;
    var authorityObserved = false;
    try {
      final response = await _transport!.inspectDiscovery(
        authority!.wellKnown,
        account: session.account,
        isCurrent: () => _alive && _wantsDiscovery,
        manifestUriFor: (body) {
          authorityObserved = true;
          delegation = _decodeDelegation(body);
          return delegation?.manifest;
        },
      );
      if (!_alive) return null;
      if (response == null) {
        // Child cancellation erases the transport result, not the fresh
        // authority already observed by this callback. Never restore that lease.
        if (authorityObserved) _drop(ServiceDiscoveryState.unavailable);
        return _transient(null);
      }
      final result = response.manifest ?? response.authority;
      if (result.status == OptionalMetadataStatus.transient) {
        // A fresh authority may have revoked delegation or tightened its cache
        // permission. Without a valid new manifest, fail closed rather than
        // reuse authorization derived from an older authority document.
        if (response.authority.status == OptionalMetadataStatus.valid)
          _drop(ServiceDiscoveryState.unavailable);
        return _transient(result.retryAfter);
      }
      if (result.status == OptionalMetadataStatus.absent ||
          response.authority.status == OptionalMetadataStatus.valid &&
              delegation == null) {
        _drop(ServiceDiscoveryState.absent);
        // Only a valid fresh authority document with the namespace omitted
        // establishes absence. HTTP absence at either advertised endpoint is
        // not permission to contact an app-provisioned provider.
        if (response.authority.status == OptionalMetadataStatus.valid &&
            delegation == null) {
          final evidence = _CacheEvidence(response.authority);
          if (_clock() < evidence.expires) {
            _gifAbsentUntil = evidence.expires;
            _gifAbsenceReusable = evidence.reusable;
            _gifAbsenceReceipt++;
          }
        }
        _schedule(const Duration(seconds: 300), failure: true);
        return null;
      }
      if (result.status != OptionalMetadataStatus.valid ||
          delegation == null ||
          response.manifest == null) {
        _drop(ServiceDiscoveryState.invalid);
        _schedule(const Duration(seconds: 300), failure: true);
        return null;
      }
      final snapshot = _decodeSnapshot(
        delegation!,
        response.authority,
        response.manifest!,
      );
      _previewRejected = false;
      _gifRejected = false;
      // A later renewal must not revive selections revoked by a shorter lease.
      if (_authorizationUntil != null &&
          snapshot.foregroundUntil < _authorizationUntil!)
        _generation++;
      _authorizationUntil = snapshot.foregroundUntil;
      _setSemantics(snapshot.signature);
      if (!snapshot.gifPresent) {
        _gifAbsentUntil = snapshot.foregroundUntil;
        _gifAbsenceReusable = snapshot.reusable;
        _gifAbsenceReceipt++;
      } else {
        _gifAbsentUntil = null;
        _gifAbsenceReusable = false;
      }
      _observedCapabilities = Set.unmodifiable(snapshot.capabilities.keys);
      _observationUntil = snapshot.foregroundUntil;
      final absent = snapshot.capabilities.isEmpty;
      _snapshot = !absent && snapshot.reusable ? snapshot : null;
      _state = absent
          ? ServiceDiscoveryState.absent
          : ServiceDiscoveryState.available;
      _failures = 0;
      _failureCooldownUntil = Duration.zero;
      final remaining = snapshot.expires - _clock();
      _schedule(
        absent
            ? const Duration(seconds: 300)
            : Duration(
                milliseconds: max(
                  30000,
                  (remaining.inMilliseconds *
                          (.72 + _jitter.nextDouble() * .16))
                      .floor(),
                ),
              ),
        failure: absent,
      );
      notifyListeners();
      return snapshot;
    } on _ExpiredMetadata {
      if (!_alive) return null;
      _drop(ServiceDiscoveryState.unavailable);
      _schedule(const Duration(seconds: 30), failure: true);
      return null;
    } catch (_) {
      if (!_alive) return null;
      _drop(ServiceDiscoveryState.invalid);
      _schedule(const Duration(seconds: 300), failure: true);
      return null;
    }
  }

  _DiscoverySnapshot? _transient(String? retryAfter) {
    final old = _reusable();
    if (old == null)
      _drop(ServiceDiscoveryState.unavailable);
    else {
      _state = ServiceDiscoveryState.available;
      notifyListeners();
    }
    final seconds = int.tryParse(retryAfter ?? '');
    final backoff = const [30, 60, 120, 300][min(_failures++, 3)];
    final delay = seconds != null && seconds >= 1 && seconds <= 3600
        ? seconds
        : (backoff * (.9 + _jitter.nextDouble() * .2)).ceil();
    _schedule(Duration(seconds: delay), failure: true);
    return old;
  }

  void _setSemantics(String signature) {
    if (signature == _semanticSignature) return;
    _semanticSignature = signature;
    _generation++;
    invalidateGifConfiguration();
  }

  void _drop(ServiceDiscoveryState state) {
    _observedCapabilities = const {};
    _observationUntil = null;
    _snapshot = null;
    _authorizationUntil = null;
    _gifAbsentUntil = null;
    _gifAbsenceReusable = false;
    invalidateGifConfiguration();
    _setSemantics('');
    _state = state;
    notifyListeners();
  }

  void _schedule(Duration delay, {bool failure = false}) {
    _timer?.cancel();
    _nextAttempt = _clock() + delay;
    if (failure) _failureCooldownUntil = _nextAttempt;
    if (!_alive || !_wantsDiscovery || !discoverySupported) return;
    _timer = Timer(delay, () {
      if (_alive && _wantsDiscovery) unawaited(refresh());
    });
  }

  _Delegation? _decodeDelegation(Map<String, dynamic> body) {
    if (!body.containsKey(optionalServicesNamespace)) return null;
    final entry = body[optionalServicesNamespace];
    if (entry is! Map ||
        entry['version'] is! int ||
        entry['version'] != 1 ||
        entry['server_name'] is! String ||
        OptionalServiceAuthority.parse(entry['server_name']).serverName !=
            authority!.serverName ||
        entry['manifest_url'] is! String ||
        entry['allowed_origins'] is! List ||
        (entry['allowed_origins'] as List).length > 8)
      throw const FormatException('Invalid service authority.');
    final manifest = validateCustomIntegrationEndpoint(entry['manifest_url']);
    if (manifest.origin != authority!.origin)
      throw const FormatException('Manifest authority mismatch.');
    final origins = <String>{authority!.origin};
    for (final raw in entry['allowed_origins']) {
      if (raw is! String)
        throw const FormatException('Invalid delegated origin.');
      final uri = validateCustomIntegrationEndpoint(raw);
      if (uri.path.isNotEmpty && uri.path != '/')
        throw const FormatException('Expected origin only.');
      origins.add(uri.origin);
    }
    return _Delegation(manifest, origins);
  }

  _DiscoverySnapshot _decodeSnapshot(
    _Delegation delegation,
    OptionalMetadataResponse authorityDoc,
    OptionalMetadataResponse manifestDoc,
  ) {
    final body = manifestDoc.body!;
    final revision = body['revision'];
    final ttl = body.containsKey('cache_ttl_seconds')
        ? body['cache_ttl_seconds']
        : 300;
    final rawCapabilities = body['capabilities'];
    if (body['schema'] != optionalServicesNamespace ||
        body['version'] is! int ||
        body['version'] != 1 ||
        body['server_name'] is! String ||
        OptionalServiceAuthority.parse(body['server_name']).serverName !=
            authority!.serverName ||
        revision is! String ||
        !RegExp(r'^[A-Za-z0-9._-]{1,64}$').hasMatch(revision) ||
        ttl is! int ||
        ttl < 0 ||
        ttl > 3600 ||
        rawCapabilities is! Map ||
        rawCapabilities.length > 16) {
      throw const FormatException('Invalid service manifest.');
    }
    final capabilities = <OptionalIntegration, _Capability>{};
    for (final feature in OptionalIntegration.values) {
      final name = feature == OptionalIntegration.gif ? 'gif' : 'url_preview';
      final entry = rawCapabilities[name];
      final protocol = entry is Map ? entry['protocol'] : null;
      final supported = feature == OptionalIntegration.gif
          ? const {
              'ig.gif.v1',
              'ig.gif.v2',
              GifClientConfiguration.protocol,
              GifClientConfiguration.openIdProtocol,
            }
          : const {'ig.url-preview.v1'};
      if (entry is! Map ||
          entry['enabled'] != true ||
          entry['enabled'] is! bool ||
          !supported.contains(protocol) ||
          entry['auth'] !=
              (protocol == GifClientConfiguration.openIdProtocol
                  ? 'matrix-openid'
                  : 'none') ||
          entry['endpoint'] is! String)
        continue;
      try {
        final endpoint = validateCustomIntegrationEndpoint(entry['endpoint']);
        if (!delegation.origins.contains(endpoint.origin)) continue;
        OptionalGifV2Policy? relayPolicy;
        if (protocol == 'ig.gif.v2') {
          relayPolicy = OptionalGifV2Policy.fromCapability(
            searchEndpoint: endpoint,
            attribution: entry['attribution'],
            mediaDelivery: entry['media_delivery'],
            reporting: entry['reporting'],
          );
          if (!delegation.origins.contains(relayPolicy.reportEndpoint.origin))
            continue;
        }
        capabilities[feature] = _Capability(
          endpoint,
          protocol as String,
          relayPolicy,
        );
      } catch (_) {}
    }
    final authorityCache = _CacheEvidence(authorityDoc);
    final manifestCache = _CacheEvidence(manifestDoc);
    if (authorityCache.expires <= _clock() ||
        manifestCache.expires <= _clock()) {
      throw const _ExpiredMetadata();
    }
    final expires = [
      authorityCache.expires,
      manifestCache.expires,
      manifestDoc.receivedAt + Duration(seconds: ttl),
    ].reduce((a, b) => a < b ? a : b);
    final reusable =
        ttl > 0 &&
        authorityCache.reusable &&
        manifestCache.reusable &&
        expires > _clock();
    // Even no-store metadata leaves only a one-way semantic fingerprint, not
    // retained body, endpoint strings, validators or a reusable authorization.
    final signature = sha256
        .convert(
          utf8.encode(
            jsonEncode([
              delegation.manifest.toString(),
              delegation.origins.toList()..sort(),
              for (final feature in OptionalIntegration.values)
                [
                  feature.name,
                  capabilities[feature]?.endpoint.toString(),
                  capabilities[feature]?.protocol,
                  capabilities[feature]?.gifRelayPolicy?.signature,
                ],
              authorityCache.permission,
              manifestCache.permission,
              reusable,
              rawCapabilities.containsKey('gif'),
            ]),
          ),
        )
        .toString();
    final foregroundUntil = ttl == 0
        ? (authorityCache.expires < manifestCache.expires
              ? authorityCache.expires
              : manifestCache.expires)
        : expires;
    return _DiscoverySnapshot(
      Map.unmodifiable(capabilities),
      expires,
      foregroundUntil,
      reusable,
      signature,
      rawCapabilities.containsKey('gif'),
    );
  }

  @override
  void dispose() {
    if (_closed) return;
    _closed = true;
    _observedCapabilities = const {};
    _observationUntil = null;
    _timer?.cancel();
    unawaited(_settingsSubscription.cancel());
    _snapshot = null;
    _authorizationUntil = null;
    _gifAbsentUntil = null;
    invalidateGifConfiguration();
    _generation++;
    super.dispose();
  }
}

class _Delegation {
  _Delegation(this.manifest, this.origins);
  final Uri manifest;
  final Set<String> origins;
}

class _Capability {
  const _Capability(this.endpoint, this.protocol, [this.gifRelayPolicy]);
  final Uri endpoint;
  final String protocol;
  final OptionalGifV2Policy? gifRelayPolicy;
}

class _DiscoverySnapshot {
  _DiscoverySnapshot(
    this.capabilities,
    this.expires,
    this.foregroundUntil,
    this.reusable,
    this.signature,
    this.gifPresent,
  );
  final Map<OptionalIntegration, _Capability> capabilities;
  final Duration expires;
  final Duration foregroundUntil;
  final bool reusable;
  final String signature;
  final bool gifPresent;
}

final class _GifConfigurationCache {
  const _GifConfigurationCache(
    this.value,
    this.selection,
    this.expires,
    this.platform,
    this.channel,
  );
  final GifClientConfiguration value;
  final OptionalServiceSelection selection;
  final Duration expires;
  final String platform, channel;
}

final class _GifConfigurationLease {
  const _GifConfigurationLease(
    this.selection,
    this.credentialGeneration,
    this.expires,
    this.isAllowed,
  );
  final OptionalServiceSelection selection;
  final int credentialGeneration;
  final Duration expires;
  final bool Function() isAllowed;
}

class _CacheEvidence {
  _CacheEvidence(OptionalMetadataResponse document, {bool strict = false}) {
    final directives = (document.cacheControl ?? '')
        .toLowerCase()
        .split(',')
        .map((s) => s.trim())
        .toList();
    final names = directives.map((s) => s.split('=').first.trim()).toSet();
    permission = names.contains('no-store')
        ? 'no-store'
        : names.contains('no-cache')
        ? 'no-cache'
        : 'reusable';
    reusable = permission == 'reusable';
    final ages = directives.where((s) => s.startsWith('max-age=')).toList();
    final maxAge = ages.length == 1
        ? int.tryParse(ages.single.substring(8).replaceAll('"', ''))
        : null;
    if (strict &&
        (ages.length > 1 ||
            ages.isNotEmpty && (maxAge == null || maxAge < 0) ||
            document.age != null &&
                (int.tryParse(document.age!) == null ||
                    int.parse(document.age!) < 0))) {
      throw const FormatException('Invalid GIF client cache evidence.');
    }
    final freshness = maxAge != null && maxAge >= 0 ? min(maxAge, 3600) : 300;
    final age = document.age == null ? 0 : int.tryParse(document.age!) ?? 3600;
    expires =
        document.receivedAt +
        Duration(seconds: max(0, freshness - max(0, age)));
  }
  late final Duration expires;
  late final bool reusable;
  late final String permission;
}

class _ExpiredMetadata implements Exception {
  const _ExpiredMetadata();
}
