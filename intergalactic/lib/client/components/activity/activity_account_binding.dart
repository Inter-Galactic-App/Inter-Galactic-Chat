import 'package:intergalactic/client/client.dart';
import 'activity_legacy_setup.dart';
import 'package:intergalactic/client/client_manager.dart';
import 'package:intergalactic/client/matrix/matrix_client.dart';
import 'package:intergalactic/client/components/activity/sources/spotify/spotify_auth.dart';
import 'package:intergalactic/client/components/activity/sources/spotify/spotify_secure_token_store.dart';
import 'package:intergalactic/client/components/activity/sources/spotify/spotify_token_store.dart';
import 'package:intergalactic/config/account_integration_settings.dart';
import 'package:intergalactic/config/preferences/preference.dart';

/// Bind existing activity clients to one explicitly focused Matrix registration.
/// With several accounts and no focused registration, provider activity is idle.
class ActivityAccountBinding {
  ActivityAccountBinding({
    required this.manager,
    required this.focusedRegistration,
    this.secureStorage = const FlutterSecureKeyValueStore(),
  });
  final SecureKeyValueStore secureStorage;
  final ClientManager? Function() manager;
  final String? Function() focusedRegistration;
  final _stores = <Object, SpotifyTokenStore>{};
  final _unavailable = InMemorySpotifyTokenStore();
  Client? _contextClient;
  int _selectionGeneration = 0;

  Client? get selectedClient {
    final clients =
        manager()?.clients
            .where((client) => client is MatrixClient && client.isLoggedIn())
            .toList() ??
        [];
    final focused = focusedRegistration();
    if (focused != null) {
      for (final client in clients) {
        if (client.identifier == focused) return client;
      }
      return null;
    }
    return clients.length == 1 ? clients.single : null;
  }

  String? get accountId {
    final client = selectedClient;
    return client is MatrixClient ? client.getMatrixClient().userID : null;
  }

  AccountActivitySettings configurationFor(Client? client) {
    final store = Preference.preferences;
    final account = client is MatrixClient
        ? client.getMatrixClient().userID
        : null;
    if (store == null ||
        client is! MatrixClient ||
        account == null ||
        !client.isLoggedIn() ||
        !(manager()?.clients.contains(client) ?? false))
      return const AccountActivitySettings();
    return AccountIntegrationSettings(store).readActivity(account);
  }

  AccountActivitySettings get configuration => configurationFor(selectedClient);

  Object? get contextKey {
    final client = selectedClient;
    if (!identical(client, _contextClient)) {
      _contextClient = client;
      _selectionGeneration++;
    }
    final store = Preference.preferences;
    if (client is! MatrixClient || store == null) return null;
    final session = manager()?.optionalServiceSession(client);
    final account = client.getMatrixClient().userID;
    if (session == null || !session.isCurrent || account == null) return null;
    return (
      client,
      session,
      store,
      Preference.storeIncarnation,
      _selectionGeneration,
      Preference.generationFor(const [
        'filter_client_id',
        'activity_show_spotify',
        'activity_show_game',
        'activity_show_locally',
        'activity_publish_basic_status',
        'activity_publish_rich',
        'activity_hide_current',
      ]),
      AccountIntegrationSettings(store).activityGeneration(account),
      configuration.spotifyRegistration,
      configuration.steamEndpoint,
      configuration.steamId,
    );
  }

  SpotifyAuthConfig get spotifyConfig {
    if (contextKey == null)
      return const SpotifyAuthConfig(clientId: '', redirectUri: '');
    final config = configuration;
    if (config.spotifyRegistration.isEmpty)
      return const SpotifyAuthConfig(clientId: '', redirectUri: '');
    return SpotifyAuthConfig(
      clientId: config.spotifyClientId,
      redirectUri: config.spotifyRedirectUri,
      scopes: SpotifyAuthScopes.activityPresenceAndControls,
    );
  }

  SpotifyTokenStore captureTokenStore() {
    final context = contextKey;
    final client = selectedClient;
    final config = configuration;
    if (context == null ||
        client is! MatrixClient ||
        config.spotifyRegistration.isEmpty)
      return _unavailable;
    final owner = manager();
    final store = Preference.preferences;
    final storeIncarnation = Preference.storeIncarnation;
    final account = client.getMatrixClient().userID!;
    final registration = client.identifier;
    final session = owner?.optionalServiceSession(client);
    bool retainsOwnership() {
      if (owner == null ||
          store == null ||
          !identical(manager(), owner) ||
          !identical(Preference.preferences, store) ||
          Preference.storeIncarnation != storeIncarnation ||
          !owner.clients.contains(client) ||
          client.identifier != registration ||
          client.getMatrixClient().userID != account)
        return false;
      final current = AccountIntegrationSettings(store).readActivity(account);
      if (current.spotifyRegistration != config.spotifyRegistration ||
          current.spotifyClientId != config.spotifyClientId ||
          current.spotifyRedirectUri != config.spotifyRedirectUri)
        return false;
      return session != null &&
          owner.retainsActivityCredentialSession(client, session);
    }

    return _stores.putIfAbsent(
      context,
      () => AccountSpotifyTokenStore(
        storage: secureStorage,
        account: client.getMatrixClient().userID!,
        registration: client.identifier,
        credentialEpoch: config.spotifyRegistration,
        clientId: config.spotifyClientId,
        redirectUri: config.spotifyRedirectUri,
        isCurrent: () => contextKey == context,
        retainsCredentialOwnership: retainsOwnership,
      ),
    );
  }

  String? accountIdFor(Client? client) =>
      client is MatrixClient ? client.getMatrixClient().userID : null;

  Future<ActivityLegacyImportResult> importRetainedSetup(
    Client client, {
    required RetainedActivitySetup reviewed,
    required bool spotify,
    required bool steam,
    required bool confirmed,
    required bool Function() isCurrent,
  }) {
    final capturedManager = manager();
    final store = Preference.preferences;
    final incarnation = Preference.storeIncarnation;
    final account = accountIdFor(client);
    final session = capturedManager?.optionalServiceSession(client);
    final registration = client.identifier;
    const importPreferences = [
      'activity_show_spotify',
      'activity_show_game',
      'activity_show_locally',
      'activity_publish_basic_status',
      'activity_publish_rich',
      'activity_hide_current',
      'activity_spotify_client_id',
      'activity_spotify_redirect_uri',
      'activity_steam_id',
      'activity_spotify.last_build_client_id',
      'activity_spotify.last_build_redirect_uri',
      'activity_steam.last_build_api_base_url',
    ];
    final preferenceRevision = Preference.generationFor(importPreferences);
    if (store == null ||
        account == null ||
        session == null ||
        !session.isCurrent)
      return Future.error(StateError('Select an active Matrix account.'));
    bool current() =>
        isCurrent() &&
        identical(manager(), capturedManager) &&
        identical(Preference.preferences, store) &&
        Preference.storeIncarnation == incarnation &&
        client.identifier == registration &&
        accountIdFor(client) == account &&
        client.isLoggedIn() &&
        (capturedManager?.clients.contains(client) ?? false) &&
        session.isCurrent &&
        identical(capturedManager?.optionalServiceSession(client), session) &&
        Preference.generationFor(importPreferences) == preferenceRevision;
    return RetainedActivityImporter(
      store: store,
      account: account,
      registration: registration,
      isCurrent: current,
      secureStorage: secureStorage,
    ).import(
      reviewed: reviewed,
      spotify: spotify,
      steam: steam,
      confirmed: confirmed,
    );
  }

  Future<void> rotateSpotifyCredentials(Client client) async {
    final store = Preference.preferences;
    final account = client is MatrixClient
        ? client.getMatrixClient().userID
        : null;
    if (store == null ||
        account == null ||
        !client.isLoggedIn() ||
        !(manager()?.clients.contains(client) ?? false))
      throw StateError('Account changed.');
    final settings = AccountIntegrationSettings(store);
    await settings.saveActivity(
      account,
      settings.readActivity(account),
      reconnect: true,
    );
  }

  /// Pure local persistence: saving never asks a provider or starts a poller.
  Future<void> save(Client client, AccountActivitySettings value) async {
    final store = Preference.preferences;
    final account = client is MatrixClient
        ? client.getMatrixClient().userID
        : null;
    if (store == null ||
        account == null ||
        !client.isLoggedIn() ||
        !(manager()?.clients.contains(client) ?? false))
      throw StateError('Select an active Matrix account.');
    await AccountIntegrationSettings(store).saveActivity(account, value);
  }
}
