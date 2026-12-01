import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show Listenable, ValueNotifier;
import 'package:crypto/crypto.dart';

import '../../../debug/log.dart';

import '../../../config/account_gif_configuration.dart';
import '../../../config/account_integration_settings.dart';
import '../../../config/gif_client_configuration.dart';
import '../../../config/homeserver_service_registry.dart';
import '../../optional_services/optional_gif_json.dart';
import '../../optional_services/optional_gif_v2.dart';
import '../../optional_services/optional_service_runtime.dart';
import '../../optional_services/optional_service_transport.dart';
import 'gif_search_result.dart';
import 'giphy_message.dart';
import 'giphy_v1_client.dart';
import 'klipy_message.dart';
import 'klipy_v2_client.dart';

final class GifUnavailable implements Exception {
  const GifUnavailable(this.reason, {this.statusCode, this.retryAfter});
  final String reason;
  final int? statusCode;
  final Duration? retryAfter;
  @override
  String toString() => 'GIF unavailable ($reason)';
}

abstract interface class GifSearchConsentRequest implements Exception {
  String get providerLabel;
  String get operator;
  String get source;
  String get delivery;
  String get reporting;
  Future<void> grant();
}

final class GifConsentRequired implements GifSearchConsentRequest {
  const GifConsentRequired(this.proposal);
  final GifConsentProposal proposal;
  @override
  String get providerLabel => proposal.providerLabel;
  @override
  String get operator => proposal.operator;
  @override
  String get source => proposal.source;
  @override
  String get delivery => proposal.delivery;
  @override
  String get reporting => proposal.reporting;
  @override
  Future<void> grant() => proposal.grant();
  @override
  String toString() => 'GIF source consent is required';
}

final class GifConsentProposal {
  GifConsentProposal._(this._runtime, this._source, this.playback)
    : provider = _source.provider,
      operator = _source.operator,
      source = _source.source,
      delivery = _source.delivery,
      reporting = _source.reporting,
      signature = jsonEncode([
        'gif-consent-v1',
        _runtime.account,
        _source.source,
        _source.provider,
        _source.operator,
        _source.policyRevision,
        _source.delivery,
        _source.reporting,
        playback ? 'playback' : 'search',
      ]);
  final GifAccountRuntime _runtime;
  final GifPreparedSource _source;
  final bool playback;
  final String provider, operator, source, delivery, reporting, signature;
  String get providerLabel => provider == 'klipy' ? 'KLIPY' : 'GIPHY';
  Future<void> grant() => playback
      ? _runtime.grantPlaybackConsent(this)
      : _runtime.grantSearchConsent(this);
  @override
  String toString() => 'GifConsentProposal($provider, $source)';
}

/// A concrete reviewed relay adapter supplies this immutable policy before the
/// first query. Its implementation, not this object, owns the versioned codec.
final class GifRelayContext {
  const GifRelayContext(
    this.endpoint,
    this.protocol, {
    this.selection,
    this.setup,
  });
  final Uri endpoint;
  final String protocol;
  final OptionalServiceSelection? selection;
  final GifAccountSetup? setup;
}

final class GifRelayBinding {
  const GifRelayBinding({
    required this.provider,
    required this.operator,
    required this.policyRevision,
    required this.delivery,
    required this.reporting,
    required this.search,
  });
  final String provider, operator, policyRevision, delivery, reporting;
  final Future<List<GifSearchResult>> Function(
    String query,
    bool Function() current,
  )
  search;
}

typedef GifRelayFactory = GifRelayBinding? Function(GifRelayContext context);

final class GifPreparedSource {
  GifPreparedSource._({
    required this.provider,
    required this.operator,
    required this.source,
    required this.policyRevision,
    required this.delivery,
    required this.reporting,
    required bool Function() current,
    String? credential,
    KlipyV2Client? bundled,
    GifRelayBinding? relay,
  }) : _current = current,
       _credential = credential,
       _bundled = bundled,
       _relay = relay;
  final String provider, operator, source, policyRevision, delivery, reporting;
  final bool Function() _current;
  final String? _credential;
  final KlipyV2Client? _bundled;
  final GifRelayBinding? _relay;
  @override
  String toString() => 'GifPreparedSource($provider, $source, redacted)';
}

/// Account/session-owned provider admission. Construction and saves do no I/O.
/// Anonymous routing/configuration retrieval identifies a provider on deliberate
/// use; that does not grant provider, media, trending or analytics consent.
class GifAccountRuntime {
  GifAccountRuntime({
    required this.account,
    required this.registry,
    required this.configuration,
    required this.session,
    required OptionalServiceTransport? transport,
    required bool Function() isCurrent,
    required bool Function() isSearchEnabled,
    required KlipyV2Client? Function() bundledClient,
    bool Function()? isAutoplayEnabled,
    bool Function()? isKlipyAutoplayEnabled,
    int Function()? externalGeneration,
    this.platform = 'windows',
    this.channel = 'debug',
    GifRelayFactory? relayBinding,
  }) : _transport = transport,
       _ownerCurrent = isCurrent,
       _searchEnabled = isSearchEnabled,
       _autoplayEnabled = isAutoplayEnabled ?? _disabled,
       _klipyAutoplayEnabled = isKlipyAutoplayEnabled ?? _disabled,
       _externalGeneration = externalGeneration ?? _zero,
       _bundledClient = bundledClient,
       _relayBinding = relayBinding {
    _storeGeneration = configuration.generation(account);
    _configurationSubscription = configuration.onChanged.listen((_) {
      final next = configuration.generation(account);
      if (next == _storeGeneration) return;
      _storeGeneration = next;
      _invalidate();
    });
    _registryGeneration = registry.gifAuthorizationGeneration;
    registry.addListener(_registryChanged);
  }

  static bool _disabled() => false;
  static int _zero() => 0;
  final String account, platform, channel;
  final HomeserverServiceRegistry registry;
  final AccountGifConfiguration configuration;
  final OptionalServiceSession session;
  final OptionalServiceTransport? _transport;
  final bool Function() _ownerCurrent, _searchEnabled, _autoplayEnabled;
  final bool Function() _klipyAutoplayEnabled;
  final int Function() _externalGeneration;
  final KlipyV2Client? Function() _bundledClient;
  final GifRelayFactory? _relayBinding;
  late final StreamSubscription<void> _configurationSubscription;
  final _changes = StreamController<void>.broadcast();
  final _notifier = ValueNotifier<int>(0);
  final _results = Expando<_GifResultLease>();
  final _giphyFetches =
      LinkedHashMap<
        String,
        Future<Uint8List> Function(String, bool Function())
      >();
  int _generation = 0, _searchEpoch = 0;
  late int _storeGeneration;
  late (int, int) _registryGeneration;
  bool _closed = false;
  GifConsentProposal? _lastPlayback;
  String? _searchProvider;
  String get searchPlaceholder => switch (_searchProvider) {
    'klipy' => 'Search KLIPY',
    'giphy' => 'Search GIPHY',
    _ => 'Search GIFs',
  };
  int get generation => _generation + _externalGeneration();
  Stream<void> get changes => _changes.stream;
  Stream<void> get onChanged => changes;
  Listenable get listenable => _notifier;
  bool get isCurrent {
    try {
      return !_closed &&
          session.isCurrent &&
          registry.matrixUserId == account &&
          identical(registry.session, session) &&
          configuration.isCurrentStore &&
          _ownerCurrent();
    } catch (_) {
      return false;
    }
  }

  void invalidate() => _invalidate();

  void _registryChanged() {
    final next = registry.gifAuthorizationGeneration;
    if (next == _registryGeneration && isCurrent) return;
    _registryGeneration = next;
    _invalidate();
  }

  void _invalidate() {
    if (_closed) return;
    _generation++;
    _giphyFetches.clear();
    _notify();
  }

  void _notify() {
    if (_closed) return;
    _changes.add(null);
    _notifier.value++;
  }

  void clear() {
    _searchEpoch++;
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    _generation++;
    _searchEpoch++;
    _giphyFetches.clear();
    registry.removeListener(_registryChanged);
    unawaited(_configurationSubscription.cancel());
    _notifier.dispose();
    unawaited(_changes.close());
  }

  void _check() {
    if (!isCurrent) throw const GifUnavailable('stale');
  }

  void _reportDiagnostic(GifDiagnosticStage stage, {int? statusCode}) {
    if (!Log.verboseDiagnosticsEnabled) return;
    Log.add(
      LogEntry(
        LogType.warning,
        'gif_diagnostic stage=${stage.logValue} '
        'http_status=${statusCode?.toString() ?? 'none'}',
        category: LogCategory.app,
        source: 'gif-account-runtime',
      ),
    );
  }

  GifConsentProposal consentFor(
    GifPreparedSource source, {
    bool playback = false,
  }) => GifConsentProposal._(this, source, playback);

  bool hasSearchConsent(GifConsentProposal proposal) =>
      identical(proposal._runtime, this) &&
      !proposal.playback &&
      isCurrent &&
      proposal._source._current() &&
      configuration.hasConsent(account, signature: proposal.signature);

  Future<void> grantSearchConsent(GifConsentProposal proposal) async {
    if (!identical(proposal._runtime, this) ||
        proposal.playback ||
        !isCurrent ||
        !proposal._source._current())
      throw const GifUnavailable('stale');
    final write = configuration.setConsent(
      account,
      signature: proposal.signature,
      enabled: true,
    );
    final admitted = configuration.generation(account);
    await write;
    if (!isCurrent ||
        configuration.generation(account) != admitted ||
        !proposal._source._current() ||
        !hasSearchConsent(proposal)) {
      throw const GifUnavailable('stale');
    }
  }

  Future<void> grantPlaybackConsent(GifConsentProposal proposal) async {
    if (!identical(proposal._runtime, this) ||
        !proposal.playback ||
        !isCurrent ||
        !proposal._source._current())
      throw const GifUnavailable('stale');
    final write = configuration.setConsent(
      account,
      signature: proposal.signature,
      playback: true,
      enabled: true,
    );
    final admitted = configuration.generation(account);
    await write;
    if (!isCurrent ||
        configuration.generation(account) != admitted ||
        !proposal._source._current() ||
        !configuration.hasConsent(
          account,
          signature: proposal.signature,
          playback: true,
        )) {
      throw const GifUnavailable('stale');
    }
    _lastPlayback = proposal;
    _notify();
  }

  String get _klipyPlaybackSignature => jsonEncode([
    'gif-playback-v1',
    account,
    'klipy',
    'direct-public-media',
    const [
      'https://static.klipy.com',
      'https://static1.klipy.com',
      'https://static2.klipy.com',
    ],
    'no-api/no-identifier/no-report-v1',
  ]);

  /// Public selected Klipy media does not require provider configuration, a
  /// recipient API key, an identifier or reporting. The account grant is still
  /// separate from the old Klipy-specific global autoplay master.
  bool get hasKlipyPlaybackConsent =>
      isCurrent &&
      configuration.hasConsent(
        account,
        signature: _klipyPlaybackSignature,
        playback: true,
      );

  bool get canAutoplayKlipy =>
      isCurrent && _klipyAutoplayEnabled() && hasKlipyPlaybackConsent;

  Future<void> grantKlipyPlaybackConsent({required bool enabled}) async {
    _check();
    final write = configuration.setConsent(
      account,
      signature: _klipyPlaybackSignature,
      playback: true,
      enabled: enabled,
    );
    final admitted = configuration.generation(account);
    await write;
    if (!isCurrent ||
        configuration.generation(account) != admitted ||
        configuration.hasConsent(
              account,
              signature: _klipyPlaybackSignature,
              playback: true,
            ) !=
            enabled)
      throw const GifUnavailable('stale');
    _notify();
  }

  Future<void> revokeGiphyPlaybackConsent() async {
    _check();
    final write = configuration.revokePlaybackProvider(
      account,
      provider: 'giphy',
    );
    final admitted = configuration.generation(account);
    _lastPlayback = null;
    await write;
    if (!isCurrent || configuration.generation(account) != admitted) {
      throw const GifUnavailable('stale');
    }
    _notify();
  }

  bool get canAutoplayGiphy {
    var proposal = _lastPlayback;
    if (proposal == null) {
      final retained = configuration.read(account);
      if (retained?.provider == 'giphy' &&
          retained?.source == GifAccountSource.personal &&
          configuration.isAvailable(account)) {
        proposal = consentFor(
          GifPreparedSource._(
            provider: 'giphy',
            operator: 'personal',
            source: 'personal',
            policyRevision: 'giphy.direct.v1',
            delivery: 'direct',
            reporting: _reports('giphy'),
            current: () =>
                isCurrent &&
                configuration.isAvailable(account) &&
                configuration.read(account)?.sourceNonce ==
                    retained!.sourceNonce,
          ),
          playback: true,
        );
      }
    }
    return isCurrent &&
        _autoplayEnabled() &&
        proposal != null &&
        proposal.provider == 'giphy' &&
        proposal._source._current() &&
        configuration.hasConsent(
          account,
          signature: proposal.signature,
          playback: true,
        );
  }

  Future<GifPreparedSource> prepare({
    String? playbackProvider,
    bool forSearchConsent = false,
  }) async {
    final GifPreparedSource source;
    try {
      source = await _prepareSource(
        playbackProvider: playbackProvider,
        forSearchConsent: forSearchConsent,
      );
    } on GifUnavailable catch (error) {
      _reportDiagnostic(
        error.reason == 'configuration-unavailable'
            ? GifDiagnosticStage.configurationResponse
            : GifDiagnosticStage.consentAccountState,
        statusCode: error.statusCode,
      );
      rethrow;
    }
    if (!isCurrent || !source._current()) throw const GifUnavailable('stale');
    if (playbackProvider == null && _searchProvider != source.provider) {
      _searchProvider = source.provider;
      _notify();
    }
    return source;
  }

  Future<GifConsentProposal?> playbackConsentProposal() async {
    try {
      final source = await prepare(playbackProvider: 'giphy');
      final proposal = consentFor(source, playback: true);
      _lastPlayback = proposal;
      _notify();
      return proposal;
    } on GifUnavailable {
      return null;
    }
  }

  Future<GifPreparedSource> _prepareSource({
    String? playbackProvider,
    bool forSearchConsent = false,
  }) async {
    _check();
    if (playbackProvider != null) {
      if (playbackProvider != 'giphy')
        throw const GifUnavailable('unsupported-provider');
      final retained = configuration.read(account);
      if (configuration.isAvailable(account) &&
          retained?.source == GifAccountSource.personal &&
          retained?.provider == playbackProvider) {
        return _personal(retained!);
      }
      final source = await _discovered(playback: true);
      if (source.provider != playbackProvider)
        throw const GifUnavailable('setup-required');
      return source;
    }
    if (!forSearchConsent && !_searchEnabled())
      throw const GifUnavailable('disabled');
    final choice = registry.settings.read(account, OptionalIntegration.gif);
    if (choice.mode == IntegrationMode.off)
      throw const GifUnavailable('disabled');
    if (choice.mode == IntegrationMode.custom) {
      if (!choice.gifSetup)
        throw const GifUnavailable('relay-setup-review-required');
      final setup = configuration.read(account);
      if (!configuration.isAvailable(account) || setup == null) {
        throw const GifUnavailable('setup-required');
      }
      switch (setup.source) {
        case GifAccountSource.personal:
          return _personal(setup);
        case GifAccountSource.app:
          return _app(setup: setup);
        case GifAccountSource.relay:
          final selected = registry.selection(OptionalIntegration.gif);
          final context = GifRelayContext(
            setup.endpoint!,
            setup.protocol!,
            selection: selected,
            setup: setup,
          );
          final binding =
              _relayBinding?.call(context) ?? _productionRelayBinding(context);
          if (binding == null)
            throw const GifUnavailable('relay-upgrade-required');
          return _relay(
            binding,
            () =>
                isCurrent &&
                registry.isCurrent(selected) &&
                configuration.isAvailable(account) &&
                configuration.read(account)?.sourceNonce == setup.sourceNonce,
          );
      }
    }
    return _discovered();
  }

  Future<GifPreparedSource> _personal(GifAccountSetup setup) async {
    final admitted = configuration.generation(account);
    final key = await configuration.readCredential(
      account,
      expectedGeneration: admitted,
    );
    if (!isCurrent ||
        key == null ||
        configuration.generation(account) != admitted ||
        configuration.read(account)?.sourceNonce != setup.sourceNonce) {
      throw const GifUnavailable('credential-unavailable');
    }
    return GifPreparedSource._(
      provider: setup.provider,
      operator: 'personal',
      source: 'personal',
      policyRevision: '${setup.provider}.direct.v1',
      delivery: 'direct',
      reporting: _reports(setup.provider),
      credential: key,
      current: () =>
          isCurrent &&
          configuration.isAvailable(account) &&
          configuration.read(account)?.sourceNonce == setup.sourceNonce,
    );
  }

  GifPreparedSource _app({
    GifAccountSetup? setup,
    OptionalServiceSelection? selection,
  }) {
    final client = _bundledClient();
    if (client == null) throw const GifUnavailable('app-client-unavailable');
    return GifPreparedSource._(
      provider: 'klipy',
      operator: 'app',
      source: 'app',
      policyRevision: 'klipy.direct.v1',
      delivery: 'direct',
      reporting: _reports('klipy'),
      bundled: client,
      current: () =>
          isCurrent &&
          identical(_bundledClient(), client) &&
          (setup == null ||
              configuration.isAvailable(account) &&
                  configuration.read(account)?.sourceNonce ==
                      setup.sourceNonce) &&
          (selection == null || registry.isCurrent(selection)),
    );
  }

  Future<GifPreparedSource> _discovered({bool playback = false}) async {
    final OptionalServiceSelection selected;
    try {
      selected = await registry.resolve(OptionalIntegration.gif);
    } catch (_) {
      _reportDiagnostic(GifDiagnosticStage.freshDiscovery);
      rethrow;
    }
    if (!isCurrent || !registry.isCurrent(selected)) {
      _reportDiagnostic(GifDiagnosticStage.discoverySelectionInvalid);
      throw const GifUnavailable('stale');
    }
    final choice = registry.settings.read(account, OptionalIntegration.gif);
    String? proofConsentSignature;
    if (selected.protocol == GifClientConfiguration.openIdProtocol &&
        selected.endpoint != null) {
      final candidate = GifPreparedSource._(
        provider: 'klipy',
        operator:
            '${registry.authority!.serverName}|${selected.endpoint!.origin}',
        source: 'homeserver-direct',
        policyRevision: 'klipy.direct.v1',
        delivery: 'direct',
        reporting: _reports('klipy'),
        current: () => isCurrent && registry.isCurrent(selected),
      );
      proofConsentSignature = consentFor(candidate).signature;
      if (!configuration.hasConsent(account, signature: proofConsentSignature))
        return candidate;
    }
    if ({
      GifClientConfiguration.protocol,
      GifClientConfiguration.openIdProtocol,
    }.contains(selected.protocol)) {
      final value = await registry.resolveGifClientConfiguration(
        platform: platform,
        channel: channel,
        isAllowed: () =>
            isCurrent &&
            registry.isCurrent(selected) &&
            (proofConsentSignature == null ||
                configuration.hasConsent(
                  account,
                  signature: proofConsentSignature,
                )),
        onDiagnostic: _reportDiagnostic,
      );
      if (value == null ||
          !isCurrent ||
          !registry.isCurrentGifConfiguration(value)) {
        throw const GifUnavailable('configuration-unavailable');
      }
      return GifPreparedSource._(
        provider: value.provider,
        operator:
            '${registry.authority!.serverName}|${selected.endpoint!.origin}',
        source: 'homeserver-direct',
        policyRevision: value.policyRevision,
        delivery: 'direct',
        reporting: _reports(value.provider),
        credential: value.credential,
        current: () =>
            isCurrent &&
            registry.isCurrent(selected) &&
            registry.isCurrentGifConfiguration(value),
      );
    }
    if (selected.protocol == 'ig.gif.v2' && selected.endpoint != null) {
      final context = GifRelayContext(
        selected.endpoint!,
        selected.protocol!,
        selection: selected,
      );
      final binding =
          _relayBinding?.call(context) ?? _productionRelayBinding(context);
      if (binding == null) throw const GifUnavailable('relay-upgrade-required');
      return _relay(binding, () => isCurrent && registry.isCurrent(selected));
    }
    if (!playback &&
        selected.gifAbsent &&
        choice.provenance == IntegrationChoiceProvenance.defaultHomeserver) {
      return _app(selection: selected);
    }
    _reportDiagnostic(GifDiagnosticStage.discoveryCapabilityMissing);
    throw const GifUnavailable('setup-required');
  }

  GifPreparedSource _relay(GifRelayBinding binding, bool Function() current) {
    if (binding.provider != 'klipy' ||
        binding.policyRevision.isEmpty ||
        !{'direct-provider', 'same-origin-relay'}.contains(binding.delivery)) {
      throw const GifUnavailable('unsupported-relay-policy');
    }
    return GifPreparedSource._(
      provider: binding.provider,
      operator: binding.operator,
      source: 'relay',
      policyRevision: binding.policyRevision,
      delivery: binding.delivery,
      reporting: binding.reporting,
      relay: binding,
      current: current,
    );
  }

  GifRelayBinding? _productionRelayBinding(GifRelayContext context) {
    final transport = _transport;
    if (transport == null || context.protocol != 'ig.gif.v2') return null;
    final OptionalGifV2Policy policy;
    final setup = context.setup;
    try {
      if (setup != null) {
        if (setup.provider != 'klipy' ||
            setup.profile != 'klipy.relay-link.v1' ||
            setup.reportingProtocol != OptionalGifV2Policy.reportProtocol ||
            setup.reportingEndpoint == null)
          return null;
        policy = OptionalGifV2Policy.personal(
          searchEndpoint: context.endpoint,
          mediaDelivery: setup.mediaDelivery!,
          reportEndpoint: setup.reportingEndpoint!,
          permissionConfirmed: true,
        );
      } else {
        final captured = context.selection?.gifRelayPolicy;
        if (captured == null || captured.endpoint != context.endpoint)
          return null;
        policy = captured;
      }
    } catch (_) {
      return null;
    }
    final operator = setup == null
        ? '${registry.authority!.serverName}|${policy.endpoint.origin}'
        : 'personal-relay|${policy.endpoint.origin}';
    // Only the public routing/report declaration is fingerprinted, never a key.
    final reporting =
        '${OptionalGifV2Policy.reportProtocol}|${sha256.convert(utf8.encode(policy.signature))}';
    return GifRelayBinding(
      provider: 'klipy',
      operator: operator,
      policyRevision: OptionalGifV2Attribution.relayPolicyRevision,
      delivery: policy.mediaDelivery,
      reporting: reporting,
      search: (originalQuery, current) async {
        if (!current()) throw const GifUnavailable('stale');
        // This relay profile supports typed search, not Featured. The initial
        // empty picker remains a valid offline state after source consent.
        if (originalQuery.trim().isEmpty) return const <GifSearchResult>[];
        final selected = context.selection;
        Future<void> invalidateCaptured() async {
          if (selected == null ||
              selected.mode != IntegrationMode.homeserver ||
              !current() ||
              !registry.isCurrent(selected))
            return;
          registry.invalidateGifCapability(selected);
        }

        final client = OptionalGifV2Client(
          policy: policy,
          account: session.account,
          transport: transport,
          isCurrent: current,
          onCapabilityGone: invalidateCaptured,
        );
        final OptionalGifV2Page? page;
        try {
          page = await client.search(
            OptionalGifV2SearchRequest(query: originalQuery),
          );
        } on OptionalGifV2Failure catch (error) {
          throw GifUnavailable(
            'relay-status',
            statusCode: error.statusCode,
            retryAfter: error.retryAfter,
          );
        }
        if (!current()) throw const GifUnavailable('stale');
        if (page == null) throw const GifUnavailable('relay-unavailable');
        final items = <GifSearchResult>[];
        for (final item in page.items) {
          final credit =
              'Source: ${item.attribution.sourceLabel}'
              '${item.attribution.creatorLabel == null ? '' : ' | Creator: ${item.attribution.creatorLabel}'}';
          final publicMedia = _creditedRelayMessage(item.message, credit);
          final publicPreview = _creditedRelayMessage(
            item.previewMessage,
            credit,
          );
          final aliases = <String, String>{};
          void alias(String source, String served) {
            if (aliases.containsKey(source) && aliases[source] != served) {
              throw const GifUnavailable('relay-provenance-conflict');
            }
            aliases[source] = served;
          }

          alias(item.previewUrl.toString(), item.previewUrl.toString());
          alias(item.mediaUrl.toString(), item.mediaUrl.toString());
          alias(item.previewMessage.mediaUrl, item.previewUrl.toString());
          alias(item.message.mediaUrl, item.mediaUrl.toString());
          final reportedEvents = <String>{};
          items.add(
            GifSearchResult(
              item.previewUrl,
              item.mediaUrl,
              item.message.width.toDouble(),
              item.message.height.toDouble(),
              'image/gif',
              providerMessage: publicMedia,
              previewMessage: publicPreview,
              isCurrent: current,
              attributionLabel: credit,
              scopedMediaFetch: (requested, localCurrent) async {
                bool active() => current() && localCurrent();
                final target = aliases[requested];
                if (!active() || target == null)
                  throw const GifUnavailable('stale-or-media');
                final response = await _http(
                  Uri.parse(target),
                  policy.mediaDelivery == 'same-origin-relay'
                      ? GifHttpPolicy.relayV2Media(policy.endpoint)
                      : GifHttpPolicy.klipyMedia,
                  active,
                );
                if (response.statusCode != 200)
                  throw GifUnavailable(
                    'relay-media-status',
                    statusCode: response.statusCode,
                    retryAfter: response.retryAfter,
                  );
                return response.body;
              },
              reportConfirmedShare: (matrixEventId) async {
                if (!current() ||
                    !matrixEventId.startsWith(r'$') ||
                    utf8.encode(matrixEventId).length > 512 ||
                    matrixEventId.length < 2 ||
                    matrixEventId.runes.any(
                      (unit) => unit < 32 || unit >= 127 && unit <= 159,
                    )) {
                  throw const GifUnavailable('unconfirmed-or-stale-send');
                }
                if (reportedEvents.contains(matrixEventId)) return;
                if (reportedEvents.length >= 128)
                  throw const GifUnavailable('share-intent-limit');
                reportedEvents.add(matrixEventId);
                final reportId = _randomRegistration();
                final accepted = await client.share(
                  id: item.id,
                  originalQuery: originalQuery,
                  reportId: reportId,
                );
                if (!current()) throw const GifUnavailable('stale');
                if (!accepted)
                  throw const GifUnavailable('relay-report-not-accepted');
              },
            ),
          );
        }
        return items;
      },
    );
  }

  static KlipyMessage _creditedRelayMessage(
    KlipyMessage original,
    String credit,
  ) => KlipyMessage.fromResult({
    'id': original.id,
    if (original.title != null) 'title': original.title,
    'content_description': original.description == null
        ? credit
        : '${original.description} • $credit',
    if (original.itemUrl != null) 'itemurl': original.itemUrl,
    'media_formats': {
      original.format: {
        'url': original.mediaUrl,
        'dims': [original.width, original.height],
        if (original.size != null) 'size': original.size,
        if (original.duration != null) 'duration': original.duration,
      },
    },
  }, format: original.format);

  static String _reports(String provider) => provider == 'giphy'
      ? 'giphy-seen-click-confirmed-send-v1|giphy-analytics.giphy.com'
      : 'klipy-confirmed-send-v1|api.klipy.com';

  Future<List<GifSearchResult>> search(String query) async {
    if (utf8.encode(query).length > 256 ||
        query.runes.any(
          (value) => value < 32 || value >= 127 && value <= 159,
        )) {
      throw const GifUnavailable('invalid-query');
    }
    final epoch = ++_searchEpoch;
    final external = _externalGeneration();
    final choiceGeneration = registry.choiceGeneration;
    final storeGeneration = configuration.generation(account);
    final source = await prepare();
    if (external != _externalGeneration() ||
        choiceGeneration != registry.choiceGeneration ||
        storeGeneration != configuration.generation(account))
      throw const GifUnavailable('stale');
    final proposal = consentFor(source);
    if (!hasSearchConsent(proposal)) {
      _reportDiagnostic(GifDiagnosticStage.consentAccountState);
      throw GifConsentRequired(proposal);
    }
    final admitted = generation;
    bool current() =>
        isCurrent &&
        _searchEnabled() &&
        epoch == _searchEpoch &&
        admitted == generation &&
        source._current() &&
        hasSearchConsent(proposal);
    if (!current()) throw const GifUnavailable('stale');
    try {
      if (source._relay case final relay?) {
        final items = await relay.search(query, current);
        if (!current()) throw const GifUnavailable('stale');
        return items.map((item) => _bind(item, current, search: true)).toList();
      }
      if (source.provider == 'klipy') {
        Future<Map<String, dynamic>> request(Uri uri) async {
          final reply = await _http(uri, GifHttpPolicy.klipyApi, current);
          if (reply.statusCode != 200) {
            throw KlipyRequestFailure(
              reply.statusCode,
              retryAfter: reply.retryAfter,
            );
          }
          return parseOptionalGifJson(reply.body);
        }

        final original =
            source._bundled ??
            KlipyV2Client(credential: source._credential!, request: request);
        final client = original.boundRequest(request, isCurrent: current);
        final feed = query.trim().isEmpty
            ? await client.featured()
            : await client.search(query);
        if (!current()) throw const GifUnavailable('stale');
        return feed.items
            .map((item) => _bind(item, current, search: true))
            .toList();
      }
      final identifier = await configuration.registration(
        account,
        provider: 'giphy',
        signature: proposal.signature,
      );
      if (!current() || identifier == null) throw const GifUnavailable('stale');
      final client = _giphy(source, identifier, current);
      final feed = query.trim().isEmpty
          ? await client.trending()
          : await client.search(query);
      if (!current()) throw const GifUnavailable('stale');
      return feed.items
          .map((item) => _fromGiphy(item, current, search: true))
          .toList();
    } on KlipyRequestFailure catch (error) {
      _reportDiagnostic(
        GifDiagnosticStage.providerSearchStatus,
        statusCode: error.statusCode,
      );
      throw GifUnavailable(
        'provider-status',
        statusCode: error.statusCode,
        retryAfter: error.retryAfter,
      );
    } on GiphyRefusal catch (error) {
      _reportDiagnostic(
        GifDiagnosticStage.providerSearchStatus,
        statusCode: error.status,
      );
      throw GifUnavailable(
        error.status == null ? 'provider-unavailable' : 'provider-status',
        statusCode: error.status,
        retryAfter: error.retryAfter,
      );
    } on GifUnavailable catch (error) {
      _reportDiagnostic(
        error.statusCode != null
            ? GifDiagnosticStage.providerSearchStatus
            : !current()
            ? GifDiagnosticStage.providerSearchInvalidated
            : error.reason == 'transport-unavailable' ||
                  error.reason == 'relay-unavailable'
            ? GifDiagnosticStage.providerSearchTransport
            : GifDiagnosticStage.providerSearchOther,
        statusCode: error.statusCode,
      );
      rethrow;
    } catch (_) {
      _reportDiagnostic(GifDiagnosticStage.providerSearchOther);
      rethrow;
    }
  }

  GiphyV1Client _giphy(
    GifPreparedSource source,
    String identifier,
    bool Function() current,
  ) => GiphyV1Client(
    credential: source._credential!,
    registrationId: identifier,
    isCurrent: current,
    request: (uri) async {
      final policy = uri.host == 'giphy-analytics.giphy.com'
          ? GifHttpPolicy.giphyAnalytics
          : GifHttpPolicy.giphyApi;
      final reply = await _http(uri, policy, current);
      return GiphyReply(
        reply.statusCode,
        reply.statusCode != 200 || reply.body.isEmpty
            ? <String, dynamic>{}
            : parseOptionalGifJson(reply.body),
        retryAfter: reply.retryAfter,
      );
    },
  );

  Future<GifSearchResult?> resolveGiphy(
    GiphyMessage message, {
    required bool manualConsent,
  }) async {
    final external = _externalGeneration();
    final choiceGeneration = registry.choiceGeneration;
    final storeGeneration = configuration.generation(account);
    final GifPreparedSource source;
    try {
      source = await prepare(playbackProvider: 'giphy');
    } on GifUnavailable {
      return null;
    }
    if (external != _externalGeneration() ||
        choiceGeneration != registry.choiceGeneration ||
        storeGeneration != configuration.generation(account))
      throw const GifUnavailable('stale');
    final proposal = consentFor(source, playback: true);
    _lastPlayback = proposal;
    final granted = configuration.hasConsent(
      account,
      signature: proposal.signature,
      playback: true,
    );
    if (!manualConsent && !(_autoplayEnabled() && granted))
      throw GifConsentRequired(proposal);
    final admitted = generation;
    bool current() =>
        isCurrent &&
        admitted == generation &&
        source._current() &&
        (manualConsent ||
            _autoplayEnabled() &&
                configuration.hasConsent(
                  account,
                  signature: proposal.signature,
                  playback: true,
                ));
    if (!current()) throw const GifUnavailable('stale');
    final identifier = granted
        ? await configuration.registration(
            account,
            provider: 'giphy',
            signature: proposal.signature,
            playback: true,
          )
        : _randomRegistration();
    if (!current() || identifier == null) throw const GifUnavailable('stale');
    final result = await _giphy(source, identifier, current).resolve(message);
    if (!current()) throw const GifUnavailable('stale');
    return _fromGiphy(result, current, search: false);
  }

  static String _randomRegistration() {
    final random = Random.secure();
    return base64Url
        .encode(List.generate(16, (_) => random.nextInt(256)))
        .replaceAll('=', '');
  }

  Future<GifHttpReply> _http(
    Uri uri,
    GifHttpPolicy policy,
    bool Function() current,
  ) async {
    if (!current() || _transport == null)
      throw const GifUnavailable('stale-or-transport');
    final response = await _transport.gifGet(
      uri,
      account: session.account,
      isCurrent: current,
      policy: policy,
    );
    if (!current()) throw const GifUnavailable('stale');
    if (response == null) throw const GifUnavailable('transport-unavailable');
    return response;
  }

  GifSearchResult _fromGiphy(
    GiphyResult value,
    bool Function() current, {
    required bool search,
  }) => _bind(
    GifSearchResult(
      Uri.parse(value.preview.mediaUrl),
      Uri.parse(value.media.mediaUrl),
      value.media.width.toDouble(),
      value.media.height.toDouble(),
      'image/gif',
      giphyResult: value,
      allowSend: search,
    ),
    current,
    search: search,
  );

  GifSearchResult _bind(
    GifSearchResult value,
    bool Function() current, {
    required bool search,
  }) {
    final oldCurrent = value.isCurrent;
    bool bound() => current() && (oldCurrent?.call() ?? true);
    final permitted = {
      value.previewUrl.toString(),
      value.fullResUrl.toString(),
      if ((value.mediaFetch != null || value.scopedMediaFetch != null) &&
          value.previewMessage != null)
        value.previewMessage!.mediaUrl,
      if ((value.mediaFetch != null || value.scopedMediaFetch != null) &&
          value.providerMessage != null)
        value.providerMessage!.mediaUrl,
    };
    final originalFetch = value.mediaFetch;
    final originalScoped = value.scopedMediaFetch;
    Future<Uint8List> fetch(
      String original,
      bool Function() localCurrent,
    ) async {
      bool active() => bound() && localCurrent();
      if (!active() || !permitted.contains(original))
        throw const GifUnavailable('stale-or-media');
      if (originalScoped != null) {
        final bytes = await originalScoped(original, active);
        if (!active()) throw const GifUnavailable('stale');
        return bytes;
      }
      if (originalFetch != null) {
        final bytes = await originalFetch(original);
        if (!active()) throw const GifUnavailable('stale');
        return bytes;
      }
      final reply = await _http(
        Uri.parse(original),
        value.giphyResult == null
            ? GifHttpPolicy.klipyMedia
            : GifHttpPolicy.giphyMedia,
        active,
      );
      if (reply.statusCode != 200)
        throw GifUnavailable(
          'provider-status',
          statusCode: reply.statusCode,
          retryAfter: reply.retryAfter,
        );
      return reply.body;
    }

    final result = GifSearchResult(
      value.previewUrl,
      value.fullResUrl,
      value.x,
      value.y,
      value.mimeType,
      providerMessage: value.providerMessage,
      previewMessage: value.previewMessage,
      giphyResult: value.giphyResult,
      allowSend: search && value.allowSend,
      isCurrent: bound,
      changes: _notifier,
      attributionLabel: value.attributionLabel,
      reportShare: value.reportShare == null
          ? null
          : () async {
              if (!bound()) throw const GifUnavailable('stale');
              await value.reportShare!();
              if (!bound()) throw const GifUnavailable('stale');
            },
      reportConfirmedShare: value.reportConfirmedShare == null
          ? null
          : (eventId) async {
              if (!bound()) throw const GifUnavailable('stale');
              await value.reportConfirmedShare!(eventId);
              if (!bound()) throw const GifUnavailable('stale');
            },
      mediaFetch: (original) => fetch(original, () => true),
      scopedMediaFetch: fetch,
    );
    _results[result] = _GifResultLease(bound, search);
    if (result.giphyResult != null) {
      for (final original in permitted) {
        _giphyFetches.remove(original);
        _giphyFetches[original] = result.scopedMediaFetch!;
      }
      while (_giphyFetches.length > 128) {
        _giphyFetches.remove(_giphyFetches.keys.first);
      }
    }
    return result;
  }

  bool canSend(GifSearchResult value) {
    final lease = _results[value];
    return isCurrent &&
        _searchEnabled() &&
        value.allowSend &&
        lease != null &&
        lease.search &&
        lease.current();
  }

  Future<Uint8List> fetchGiphyMedia(
    String original, {
    bool Function()? isCurrent,
  }) async {
    final fetch = _giphyFetches[original];
    if (!this.isCurrent || fetch == null)
      throw const GifUnavailable('result-media-lease-required');
    return fetch(original, isCurrent ?? () => true);
  }
}

final class _GifResultLease {
  const _GifResultLease(this.current, this.search);
  final bool Function() current;
  final bool search;
}
