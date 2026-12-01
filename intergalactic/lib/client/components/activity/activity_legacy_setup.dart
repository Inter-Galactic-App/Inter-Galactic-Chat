import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../config/account_integration_settings.dart';
import '../../../config/preferences.dart';
import 'sources/spotify/spotify_auth.dart';
import 'sources/spotify/spotify_secure_token_store.dart';

/// Non-secret review data only. Reading never inspects tokens or contacts a
/// provider, and an explicit empty preference never revives a build value.
class RetainedActivitySetup {
  const RetainedActivitySetup({
    required this.spotifyClientId,
    required this.spotifyRedirectUri,
    required this.steamId,
    required this.steamEndpoint,
    required this.hasSpotifyState,
    required this.hasSteamState,
    required this.spotifyUsesPreviousBuild,
  });

  factory RetainedActivitySetup.read(SharedPreferences? store) {
    if (store == null)
      return const RetainedActivitySetup(
        spotifyClientId: '',
        spotifyRedirectUri: '',
        steamId: '',
        steamEndpoint: '',
        hasSpotifyState: false,
        hasSteamState: false,
        spotifyUsesPreviousBuild: false,
      );
    ({String value, bool previous}) setting(String key, [String? previousKey]) {
      if (store.containsKey(key))
        return (value: _text(store.get(key)), previous: false);
      final previous = previousKey == null ? '' : _text(store.get(previousKey));
      return (value: previous, previous: previous.isNotEmpty);
    }

    final client = setting(
      'activity_spotify_client_id',
      Preferences.activitySpotifyLastBuildClientIdKey,
    );
    final redirect = setting(
      'activity_spotify_redirect_uri',
      Preferences.activitySpotifyLastBuildRedirectUriKey,
    );
    final steamId = setting('activity_steam_id').value;
    final endpoint = _text(
      store.get(Preferences.activitySteamLastBuildApiBaseUrlKey),
    );
    return RetainedActivitySetup(
      spotifyClientId: client.value,
      spotifyRedirectUri: redirect.value,
      steamId: steamId,
      steamEndpoint: endpoint,
      hasSpotifyState: client.value.isNotEmpty || redirect.value.isNotEmpty,
      hasSteamState: steamId.isNotEmpty || endpoint.isNotEmpty,
      spotifyUsesPreviousBuild: client.previous || redirect.previous,
    );
  }

  final String spotifyClientId, spotifyRedirectUri, steamId, steamEndpoint;
  final bool hasSpotifyState, hasSteamState, spotifyUsesPreviousBuild;
  bool get hasAny => hasSpotifyState || hasSteamState;

  bool get spotifyUsable => SpotifyAuthConfig(
    clientId: spotifyClientId,
    redirectUri: spotifyRedirectUri,
  ).isConfigured;

  bool get steamUsable {
    if (steamId.isEmpty) return false;
    try {
      validateCustomIntegrationEndpoint(steamEndpoint);
      return true;
    } on FormatException {
      return false;
    }
  }

  static String _text(Object? value) =>
      value is String &&
          value.length <= 2048 &&
          !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)
      ? value.trim()
      : '';
}

class ActivityLegacyImportResult {
  const ActivityLegacyImportResult({required this.spotifyCredentialCopied});

  /// Structural copy only, never proof of provider acceptance or connectivity.
  final bool spotifyCredentialCopied;
}

/// One small local association operation. The caller captures the immutable
/// Matrix session/settings selection; provider traffic is deliberately absent.
class RetainedActivityImporter {
  RetainedActivityImporter({
    required this.store,
    required this.account,
    required this.registration,
    required this.isCurrent,
    this.secureStorage = const FlutterSecureKeyValueStore(),
  });
  final SharedPreferences store;
  final String account, registration;
  final bool Function() isCurrent;
  final SecureKeyValueStore secureStorage;

  Future<ActivityLegacyImportResult> import({
    required RetainedActivitySetup reviewed,
    required bool spotify,
    required bool steam,
    required bool confirmed,
  }) {
    final settings = AccountIntegrationSettings(store);
    final intent = settings.activityIntent(account);
    final snapshot = _snapshot(reviewed);
    bool current() =>
        isCurrent() &&
        settings.activityIntent(account) == intent &&
        _snapshot(RetainedActivitySetup.read(store)) == snapshot;
    // Check explicit confirmation before any secure-store or preferences I/O.
    if (!confirmed ||
        (!spotify && !steam) ||
        (spotify && !reviewed.spotifyUsable) ||
        (steam && !reviewed.steamUsable) ||
        !current())
      return Future.error(
        StateError('Confirm usable previous setup for this account.'),
      );
    return settings.serializeActivityImport(() async {
      final reservation = await settings.prepareActivityImport(
        account: account,
        registration: registration,
        isCurrent: current,
        metadata: {
          if (spotify)
            'spotify': {
              'clientId': reviewed.spotifyClientId,
              'redirectUri': reviewed.spotifyRedirectUri,
            },
          if (steam)
            'steam': {
              'id': reviewed.steamId,
              'endpoint': reviewed.steamEndpoint,
            },
        },
      );
      AccountSpotifyTokenStore? staged;
      var copied = false;
      var published = false;
      try {
        if (!current()) throw StateError('Account or setup changed.');
        if (spotify) {
          // This exact destination belongs to the prepared receipt. It is not
          // visible to runtime until the envelope below publishes its epoch.
          staged = AccountSpotifyTokenStore(
            account: account,
            registration: registration,
            clientId: reviewed.spotifyClientId,
            redirectUri: reviewed.spotifyRedirectUri,
            credentialEpoch: reservation.spotifyEpoch,
            isCurrent: current,
            storage: secureStorage,
          );
          final retained = await SecureSpotifyTokenStore(
            storage: secureStorage,
          ).readRetainedForImport();
          if (!current() || !staged.isCurrent)
            throw StateError('Account or setup changed.');
          if (retained != null) {
            await staged.write(retained);
            copied = true;
          } else {
            // A prior interrupted attempt may have staged data. No current
            // source means setup-only; never revive that orphaned copy.
            await staged.clear();
          }
          if (!current() || !staged.isCurrent)
            throw StateError('Account or setup changed.');
        }
        final prior = settings.readActivity(account);
        await settings.publishActivityImport(
          reservation,
          AccountActivitySettings(
            spotifyClientId: spotify
                ? reviewed.spotifyClientId
                : prior.spotifyClientId,
            spotifyRedirectUri: spotify
                ? reviewed.spotifyRedirectUri
                : prior.spotifyRedirectUri,
            spotifyRegistration: spotify
                ? reservation.spotifyEpoch
                : prior.spotifyRegistration.isEmpty
                ? reservation.receipts.values.first['epoch'] as String
                : prior.spotifyRegistration,
            steamId: steam ? reviewed.steamId : prior.steamId,
            steamEndpoint: steam ? reviewed.steamEndpoint : prior.steamEndpoint,
          ),
          isCurrent: () => current() && (staged == null || staged.isCurrent),
        );
        published = true;
        return ActivityLegacyImportResult(spotifyCredentialCopied: copied);
      } finally {
        // Await all owned I/O. Only this receipt's staged destination may be
        // deleted; legacy source is never altered, even when malformed.
        if (!published && staged != null) await staged.revoke();
      }
    });
  }

  static String _snapshot(RetainedActivitySetup value) => jsonEncode([
    value.spotifyClientId,
    value.spotifyRedirectUri,
    value.steamId,
    value.steamEndpoint,
  ]);
}
