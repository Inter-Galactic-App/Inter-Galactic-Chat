import 'dart:async';

import 'package:intergalactic/config/build_config.dart';
import 'package:intergalactic/config/integration_defaults.dart';
import 'package:intergalactic/config/preferences.dart';
import 'package:intergalactic/config/preferences/string_preference.dart';
import 'package:intergalactic/config/preferences/bool_preference.dart';
import 'package:intergalactic/config/klipy_build_client.dart';

class GifApiKeyStore {
  static final _directConsent = BoolPreference(
    'gif_search.klipy_direct_consent_v1',
    defaultValue: false,
  );

  static bool get directSearchConsent => _directConsent.value;
  static Stream<bool> get onDirectSearchConsentChanged =>
      _directConsent.onChanged;
  static Future<void> setDirectSearchConsent(bool value) =>
      _directConsent.set(value);

  // Legacy keys have no approved distributable-key classification. Provisioning
  // an approved direct client is a separate activation gate, not key migration.
  static bool get hasApprovedDirectClient => KlipyBuildClient.current.available;
  static const String preferenceKey = "gif_search.klipy_api_key";
  static const String relayPreferenceKey = "gif_search.relay_base_url";

  static final NullableStringPreference _apiKeyPreference =
      NullableStringPreference(preferenceKey, defaultValue: null);
  static final NullableStringPreference _relayBaseUrlPreference =
      NullableStringPreference(relayPreferenceKey, defaultValue: null);
  static final NullableStringPreference _lastBuildRelayBaseUrlPreference =
      NullableStringPreference(
        Preferences.gifSearchLastBuildRelayBaseUrlKey,
        defaultValue: null,
      );

  static String? get apiKey => _normalize(_apiKeyPreference.value);

  static bool get hasApiKey => apiKey != null;

  static String? get savedRelayBaseUrl =>
      normalizeGifRelayBaseUrl(_relayBaseUrlPreference.value);

  static String? get bundledRelayBaseUrl =>
      normalizeGifRelayBaseUrl(BuildConfig.GIF_API_BASE_URL);

  static String? get preservedRelayBaseUrl =>
      normalizeGifRelayBaseUrl(_lastBuildRelayBaseUrlPreference.value);

  static String? get relayBaseUrl => null;

  static bool get hasSavedRelayBaseUrl => savedRelayBaseUrl != null;

  static bool get hasBundledRelayBaseUrl => bundledRelayBaseUrl != null;

  static bool get hasPreservedRelayBaseUrl => preservedRelayBaseUrl != null;

  static bool get hasRelayBaseUrl => relayBaseUrl != null;

  static bool get hasSearchProvider =>
      directSearchConsent && KlipyBuildClient.selectedClient != null;

  static Stream<String?> get onChanged =>
      _apiKeyPreference.onChanged.map(_normalize);

  static Stream<String?> get onRelayChanged =>
      _relayBaseUrlPreference.onChanged.map(normalizeGifRelayBaseUrl);

  static Future<void> setApiKey(String value) async {
    await _apiKeyPreference.set(_normalize(value));
  }

  static Future<void> clearApiKey() async {
    await _apiKeyPreference.set(null);
  }

  static Future<void> setRelayBaseUrl(String value) async {
    final normalized = normalizeGifRelayBaseUrl(value);
    if (normalized == null) {
      throw const FormatException("Enter a valid http or https GIF relay URL.");
    }

    await _relayBaseUrlPreference.set(normalized);
  }

  static Future<void> clearRelayBaseUrl() async {
    await _relayBaseUrlPreference.set(null);
    await _lastBuildRelayBaseUrlPreference.set(null);
  }

  static String get statusLabel {
    final key = apiKey;
    if (key == null) {
      return "No API key saved";
    }

    final suffix = key.length <= 4 ? key : key.substring(key.length - 4);
    return "Saved key ending in $suffix";
  }

  static String get providerStatusLabel {
    if (hasApprovedDirectClient) {
      return directSearchConsent
          ? 'Direct GIF client available'
          : 'Direct GIF client awaiting search consent';
    }
    if (KlipyBuildClient.privateQaAvailable) {
      return directSearchConsent
          ? 'Private Windows QA client available; production is not approved'
          : 'Private Windows QA client awaiting direct-search consent';
    }
    if (directSearchConsent) {
      return 'Direct consent saved; awaiting an approved client key';
    }
    // Initialization also records this build's default on a fresh install.
    final hasPriorRelay =
        hasPreservedRelayBaseUrl &&
        preservedRelayBaseUrl != bundledRelayBaseUrl;
    if (hasSavedRelayBaseUrl || hasPriorRelay || hasApiKey) {
      return 'Previous GIF setup is retained but inactive';
    }
    return 'Direct GIF search is not set up';
  }

  static String? _normalize(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return null;
    }

    return trimmed;
  }

  static String? normalizeRelayBaseUrl(String? value) =>
      normalizeGifRelayBaseUrl(value);
}
