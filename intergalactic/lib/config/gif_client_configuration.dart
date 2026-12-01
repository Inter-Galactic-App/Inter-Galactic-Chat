import 'dart:convert';

import '../client/optional_services/optional_service_transport.dart';

/// Bounded diagnostic stages for GIF setup. Values are intentionally free of
/// account, endpoint, credential, token, and response-body data.
enum GifDiagnosticStage {
  freshDiscovery,
  consentAccountState,
  openIdProofCreation,
  configurationResponse,
  platformChannelValidation,
  discoverySelectionInvalid,
  discoveryCapabilityMissing,
  configurationSelectionInvalid,
  configurationTransportUnavailable,
  configurationSelectionChanged,
  providerSearchStatus,
  providerSearchTransport,
  providerSearchInvalidated,
  providerSearchOther;

  String get logValue => switch (this) {
    freshDiscovery => 'fresh_discovery',
    consentAccountState => 'consent_account_state',
    openIdProofCreation => 'openid_proof_creation',
    configurationResponse => 'configuration_response',
    platformChannelValidation => 'platform_channel_validation',
    discoverySelectionInvalid => 'discovery_selection_invalid',
    discoveryCapabilityMissing => 'discovery_capability_missing',
    configurationSelectionInvalid => 'configuration_selection_invalid',
    configurationTransportUnavailable => 'configuration_transport_unavailable',
    configurationSelectionChanged => 'configuration_selection_changed',
    providerSearchStatus => 'provider_search_status',
    providerSearchTransport => 'provider_search_transport',
    providerSearchInvalidated => 'provider_search_invalidated',
    providerSearchOther => 'provider_search_other',
  };
}

typedef GifDiagnosticReporter =
    void Function(GifDiagnosticStage stage, {int? statusCode});

/// A declared public client capability, not proof of provider permission.
/// Credentials remain local and must only enter the matching provider API.
final class GifClientConfiguration {
  GifClientConfiguration._(
    this.serverName,
    this.revision,
    this.provider,
    this.apiFamily,
    this.policyRevision,
    this.credential,
    this.platforms,
    this.channels,
    this.cacheTtl,
  );

  static const schema = 'space.ourgalaxy.intergalactic.gif-client';
  static const protocol = 'ig.gif.direct.v1';
  static const openIdProtocol = 'ig.gif.direct.openid.v1';
  static const bodyLimit = 8192;
  static const _fields = {
    'schema',
    'version',
    'server_name',
    'revision',
    'provider',
    'api_family',
    'policy_revision',
    'credential_class',
    'client_key',
    'platforms',
    'channels',
    'cache_ttl_seconds',
  };

  final String serverName;
  final String revision;
  final String provider;
  final String apiFamily;
  final String policyRevision;
  final String credential;
  final Set<String> platforms;
  final Set<String> channels;
  final Duration cacheTtl;

  factory GifClientConfiguration.parse(
    List<int> bytes, {
    required String serverName,
    required String platform,
    required String channel,
  }) {
    if (bytes.length > bodyLimit ||
        bytes.length >= 3 &&
            bytes[0] == 239 &&
            bytes[1] == 187 &&
            bytes[2] == 191) {
      _invalid();
    }
    // The existing strict reader rejects duplicate names, BOM and malformed
    // UTF-8 before JSON normalization can erase the evidence.
    final json = parseOptionalServiceMetadata(bytes);
    if (json == null) _invalid();
    return GifClientConfiguration.fromJson(
      json,
      serverName: serverName,
      platform: platform,
      channel: channel,
    );
  }

  factory GifClientConfiguration.fromJson(
    Map<String, dynamic> json, {
    required String serverName,
    required String platform,
    required String channel,
  }) {
    var nodes = 0;
    void inspect(Object? value, int depth) {
      if (++nodes > 64 || depth > 4) _invalid();
      if (value is Map) {
        for (final entry in value.entries) {
          if (entry.key is! String) _invalid();
          inspect(entry.value, depth + 1);
        }
      } else if (value is List) {
        for (final item in value) {
          inspect(item, depth + 1);
        }
      } else if (value is num && !value.isFinite) {
        _invalid();
      } else if (value != null &&
          value is! String &&
          value is! num &&
          value is! bool) {
        _invalid();
      }
    }

    inspect(json, 1);
    if (json.length != _fields.length ||
        !json.keys.every(_fields.contains) ||
        json['schema'] != schema ||
        json['version'] is! int ||
        json['version'] != 1 ||
        json['server_name'] != serverName ||
        json['credential_class'] != 'public-client') {
      _invalid();
    }
    // A caller supplying an already-decoded object receives the same encoded
    // size ceiling; the transport additionally enforces raw response bytes.
    if (utf8.encode(jsonEncode(json)).length > bodyLimit) _invalid();
    final revision = json['revision'];
    final credential = json['client_key'];
    final ttl = json['cache_ttl_seconds'];
    final provider = json['provider'];
    final api = json['api_family'];
    final policy = json['policy_revision'];
    if (revision is! String ||
        !RegExp(r'^[A-Za-z0-9._-]{1,64}$').hasMatch(revision) ||
        credential is! String ||
        credential.isEmpty ||
        credential.length > 512 ||
        credential.codeUnits.any((unit) => unit < 33 || unit > 126) ||
        ttl is! int ||
        ttl < 1 ||
        ttl > 3600 ||
        !((provider == 'klipy' &&
                api == 'klipy-compatible-v2' &&
                policy == 'klipy.direct.v1') ||
            (provider == 'giphy' &&
                api == 'giphy-v1' &&
                policy == 'giphy.direct.v1'))) {
      _invalid();
    }
    Set<String> members(String field, Set<String> allowed, String target) {
      final raw = json[field];
      if (raw is! List ||
          raw.isEmpty ||
          raw.length > allowed.length ||
          raw.any((value) => value is! String || !allowed.contains(value)) ||
          raw.toSet().length != raw.length ||
          !raw.contains(target)) {
        _invalid();
      }
      return Set.unmodifiable(raw.cast<String>());
    }

    final platforms = members('platforms', const {
      'windows',
      'macos',
      'linux',
      'android',
      'ios',
      'web',
    }, platform);
    final channels = members('channels', const {'debug', 'release'}, channel);
    return GifClientConfiguration._(
      serverName,
      revision,
      provider as String,
      api as String,
      policy as String,
      credential,
      platforms,
      channels,
      Duration(seconds: ttl),
    );
  }

  /// Independent returned operation lease without another key store/cache.
  GifClientConfiguration copy() => GifClientConfiguration._(
    serverName,
    revision,
    provider,
    apiFamily,
    policyRevision,
    credential,
    platforms,
    channels,
    cacheTtl,
  );

  bool hasSameConfigurationAs(GifClientConfiguration other) =>
      serverName == other.serverName &&
      revision == other.revision &&
      provider == other.provider &&
      apiFamily == other.apiFamily &&
      policyRevision == other.policyRevision &&
      credential == other.credential &&
      setEquals(platforms, other.platforms) &&
      setEquals(channels, other.channels) &&
      cacheTtl == other.cacheTtl;

  static bool setEquals(Set<String> first, Set<String> second) =>
      first.length == second.length && first.containsAll(second);

  static Never _invalid() =>
      throw const FormatException('Unsupported GIF client configuration.');

  @override
  String toString() =>
      'GifClientConfiguration(provider: $provider, credential: redacted)';
}
