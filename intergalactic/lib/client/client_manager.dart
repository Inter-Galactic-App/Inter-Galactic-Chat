import 'package:intergalactic/client/components/activity/sources/spotify/spotify_secure_token_store.dart';
import 'package:intergalactic/client/components/push_notification/ios/notification_policy_snapshot.dart';
import 'package:intergalactic/client/components/push_notification/ios/nse_backup_version.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';

import 'package:intergalactic/client/alert.dart';
import 'package:intergalactic/client/call_manager.dart';
import 'package:intergalactic/client/client.dart';
import 'package:intergalactic/client/components/direct_messages/direct_message_aggregator.dart';
import 'package:intergalactic/client/components/direct_messages/direct_message_component.dart';
import 'package:intergalactic/client/favorite_rooms.dart';
import 'package:intergalactic/client/favorite_room_categories.dart';
import 'package:intergalactic/client/matrix/matrix_client.dart';
import 'package:intergalactic/client/matrix/matrix_identity_incarnation.dart';
import 'package:intergalactic/client/matrix/components/url_preview/url_preview_durable_cache.dart';
import 'package:intergalactic/client/matrix/web/web_restore_snapshot.dart';
import 'package:intergalactic/client/stale_info.dart';
import 'package:intergalactic/client/optional_services/optional_service_runtime.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport.dart';
import 'package:intergalactic/config/account_integration_settings.dart';
import 'package:intergalactic/config/account_gif_configuration.dart';
import 'package:intergalactic/config/klipy_build_client.dart';
import 'package:intergalactic/config/gif_api_key_store.dart';
import 'package:intergalactic/client/components/gif/gif_account_runtime.dart';
import 'package:intergalactic/config/homeserver_service_registry.dart';
import 'package:intergalactic/config/preferences/preference.dart';

import 'package:intergalactic/debug/log.dart';
import 'package:intergalactic/main.dart' show isHeadless, preferences;
import 'package:intergalactic/ui/molecules/message_input.dart';
import 'package:intergalactic/utils/notifying_list.dart';

class ClientManager {
  final OptionalServiceTransport? Function(OptionalServiceSession)
  _optionalServiceTransportFactory;

  static OptionalServiceTransport? _nativeOptionalServiceTransport(
    OptionalServiceSession session,
  ) => !kIsWeb && !isHeadless && defaultTargetPlatform != TargetPlatform.fuchsia
      ? OptionalServiceTransport.native(session: session)
      : null;

  WebRestoreSnapshot? webRestoreSnapshot;

  final Map<String, Client> _clients = {};
  // A null entry means attached but waiting for restored Matrix identity.
  // An absent entry means not attached or already entering teardown.
  final _optionalServiceSessions = <Client, OptionalServiceSession?>{};
  final _optionalMatrixIdentityChecks = <Client, bool Function()>{};
  final _optionalRegistries = <Client, HomeserverServiceRegistry>{};
  final _previewCacheAccounts = <Client, UrlPreviewCacheAccount>{};
  // Keep only real unsettled work. An idle/completed future needlessly retains
  // its construction zone and can strand teardown after that zone stops.
  Future<void>? _previewCacheCleanup;
  Future<void>? _activityCredentialCleanup;
  Future<void>? _gifCredentialCleanup;
  final GifCredentialStorage? _gifCredentialStorage;
  final _gifConfigurations = <Client, AccountGifConfiguration>{};
  final _gifConfigurationAccounts = <Client, String>{};
  final _gifRuntimes = <Client, GifAccountRuntime>{};
  final _gifSubscriptions = <Client, List<StreamSubscription<dynamic>>>{};

  String get gifPlatform => kIsWeb
      ? 'web'
      : switch (defaultTargetPlatform) {
          TargetPlatform.windows => 'windows',
          TargetPlatform.macOS => 'macos',
          TargetPlatform.iOS => 'ios',
          TargetPlatform.android => 'android',
          TargetPlatform.linux => 'linux',
          TargetPlatform.fuchsia => 'unsupported',
        };

  AccountGifConfiguration? gifConfiguration(Client client) {
    final registry = optionalServiceRegistry(client);
    final store = Preference.preferences;
    if (registry == null || store == null) return null;
    final existing = _gifConfigurations[client];
    if (existing != null &&
        existing.isCurrentStore &&
        _gifConfigurationAccounts[client] == registry.matrixUserId)
      return existing;
    if (existing != null) _removeGifConfiguration(client);
    _disposeGifRuntime(client);
    final epoch = Preference.storeIncarnation;
    _gifConfigurationAccounts[client] = registry.matrixUserId;
    return _gifConfigurations[client] = AccountGifConfiguration(
      store,
      credentials: _gifCredentialStorage,
      isCurrentStore: () =>
          identical(Preference.preferences, store) &&
          Preference.storeIncarnation == epoch,
    );
  }

  GifAccountRuntime? gifRuntime(Client client) {
    final registry = optionalServiceRegistry(client);
    final configuration = gifConfiguration(client);
    if (registry == null || configuration == null) return null;
    final existing = _gifRuntimes[client];
    if (existing != null &&
        existing.isCurrent &&
        identical(existing.registry, registry))
      return existing;
    _disposeGifRuntime(client);
    final runtime = GifAccountRuntime(
      account: registry.matrixUserId,
      registry: registry,
      configuration: configuration,
      session: registry.session,
      transport: _optionalServiceTransportFactory(registry.session),
      isCurrent: () =>
          !_closed &&
          identical(_clients[client.identifier], client) &&
          registry.session.isCurrent &&
          registry.hasCurrentStore,
      isSearchEnabled: () => preferences.gifSearchEnabled.value,
      // GIPHY autoplay is its account/provider consent. The old global
      // preference remains a Klipy-only master and cannot grant another provider.
      isAutoplayEnabled: () => true,
      isKlipyAutoplayEnabled: () => preferences.gifPlaybackEnabled.value,
      externalGeneration: () => Preference.generationFor(const [
        'enable_tenor_gif_search',
        'gif_playback.klipy_direct_consent_v1',
        'gif_search.klipy_direct_consent_v1',
      ]),
      // A private QA capability is not an eligible distributable app default.
      bundledClient: () => KlipyBuildClient.current.client,
      platform: gifPlatform,
      channel: kDebugMode ? 'debug' : 'release',
    );
    _gifRuntimes[client] = runtime;
    _gifSubscriptions[client] = [
      preferences.gifSearchEnabled.onChanged.listen(
        (_) => runtime.invalidate(),
      ),
      preferences.gifPlaybackEnabled.onChanged.listen(
        (_) => runtime.invalidate(),
      ),
      GifApiKeyStore.onDirectSearchConsentChanged.listen(
        (_) => runtime.invalidate(),
      ),
      Preference.onStoreChanged.listen((_) => runtime.invalidate()),
    ];
    return runtime;
  }

  void _disposeGifRuntime(Client client) {
    _gifRuntimes.remove(client)?.dispose();
    for (final subscription
        in _gifSubscriptions.remove(client) ??
            <StreamSubscription<dynamic>>[]) {
      unawaited(subscription.cancel());
    }
  }

  void _removeGifConfiguration(Client client) {
    _disposeGifRuntime(client);
    final configuration = _gifConfigurations.remove(client);
    final account = _gifConfigurationAccounts.remove(client);
    if (configuration == null) return;
    if (account == null) return;
    final cleanup = configuration.remove(account);
    late final Future<void> pending;
    pending =
        Future.wait([
              if (_gifCredentialCleanup case final previous?) previous,
              cleanup,
            ])
            .then<void>(
              (_) {},
              onError: (Object _, StackTrace __) {
                Log.w(
                  'GIF credential cleanup failed; the removed setup remains unavailable.',
                );
              },
            )
            .whenComplete(() {
              if (identical(_gifCredentialCleanup, pending))
                _gifCredentialCleanup = null;
            });
    _gifCredentialCleanup = pending;
  }

  UrlPreviewCacheAccount? optionalPreviewCacheAccount(Client client) =>
      _previewCacheAccounts[client];
  HomeserverServiceRegistry? optionalServiceRegistry(Client client) {
    final session = optionalServiceSession(client);
    return session == null ? null : _optionalRegistries[client];
  }

  HomeserverServiceRegistry? _attachOptionalRegistry(
    Client client,
    OptionalServiceSession session,
  ) {
    if (client is! MatrixClient ||
        !session.isCurrent ||
        _optionalMatrixIdentityChecks[client]?.call() != true)
      return null;
    final store = Preference.preferences;
    final userId = client.getMatrixClient().userID;
    if (store == null || userId == null) return null;
    final cacheAccount = _previewCacheAccounts[client];
    if (cacheAccount != null && !identical(cacheAccount.preferences, store)) {
      _previewCacheAccounts.remove(client)?.detach();
    }
    _previewCacheAccounts.putIfAbsent(
      client,
      () => UrlPreviewCacheAccount(
        preferences: store,
        matrixUserId: userId,
        registrationId: client.identifier,
      ),
    );
    final settings = AccountIntegrationSettings(store);
    final existing = _optionalRegistries[client];
    if (existing != null &&
        (!existing.hasCurrentStore ||
            !existing.settings.sharesStoreWith(settings))) {
      _optionalRegistries.remove(client)?.dispose();
    }
    if (!settings.migrationReady) return null;
    final storeIncarnation = Preference.storeIncarnation;
    final identityCurrent = _optionalMatrixIdentityChecks[client]!;
    // Attachment never starts discovery. Resolve only for a consented consumer
    // operation (or an explicit settings retry); unqualified targets stay off.
    return _optionalRegistries[client] ??= HomeserverServiceRegistry(
      matrixUserId: userId,
      session: session,
      settings: settings,
      transport: _optionalServiceTransportFactory(session),
      gifOpenIdProof: () async {
        if (!session.isCurrent ||
            !identityCurrent() ||
            client.getMatrixClient().userID != userId)
          return null;
        final token = await client.getMatrixClient().requestOpenIdToken(
          userId,
          {},
        );
        if (!session.isCurrent ||
            !identityCurrent() ||
            client.getMatrixClient().userID != userId)
          return null;
        return GifOpenIdProof(
          token.accessToken,
          token.matrixServerName,
          token.tokenType,
          token.expiresIn,
        );
      },
      isCurrentStore: () =>
          identical(Preference.preferences, store) &&
          Preference.storeIncarnation == storeIncarnation &&
          identityCurrent(),
    );
  }

  void _revokeOptionalServices(Client client) {
    _removeGifConfiguration(client);
    final credentials = AccountSpotifyTokenStore.revokeRegistration(
      client.identifier,
    );
    if (credentials != null) {
      late final Future<void> pending;
      pending =
          Future.wait([
                if (_activityCredentialCleanup case final previous?) previous,
                credentials,
              ])
              .then<void>(
                (_) {},
                onError: (Object _, StackTrace __) {
                  // The store is already revoked. Await deletion settlement, report
                  // a redacted failure and continue local teardown.
                  Log.w(
                    'Spotify credential deletion failed; the removed registration remains unavailable.',
                  );
                },
              )
              .whenComplete(() {
                if (identical(_activityCredentialCleanup, pending))
                  _activityCredentialCleanup = null;
              });
      _activityCredentialCleanup = pending;
    }
    final cacheAccount = _previewCacheAccounts.remove(client);
    if (cacheAccount != null) {
      final cleanup = cacheAccount.remove();
      late final Future<void> pending;
      pending =
          Future.wait([
            if (_previewCacheCleanup case final previous?) previous,
            cleanup,
          ]).then((_) {
            if (identical(_previewCacheCleanup, pending)) {
              _previewCacheCleanup = null;
            }
          });
      _previewCacheCleanup = pending;
    }
    _optionalServiceFailureLogged.remove(client);
    _optionalRegistries.remove(client)?.dispose();
    _optionalServiceSessions.remove(client)?.revoke();
    _optionalMatrixIdentityChecks.remove(client);
  }

  bool Function() _captureOptionalMatrixIdentity(MatrixClient client) {
    final sdk = client.getMatrixClient();
    final userId = sdk.userID;
    final homeserver = sdk.homeserver;
    final baseUri = sdk.baseUri;
    final incarnation = sdk is MatrixIdentityClient
        ? sdk.identityIncarnation
        : sdk;
    return () {
      try {
        return userId != null &&
            incarnation != null &&
            client.isLoggedIn() &&
            identical(client.getMatrixClient(), sdk) &&
            sdk.userID == userId &&
            sdk.homeserver == homeserver &&
            sdk.baseUri == baseUri &&
            (sdk is! MatrixIdentityClient ||
                identical(sdk.identityIncarnation, incarnation));
      } catch (_) {
        return false;
      }
    };
  }

  OptionalServiceSession? optionalServiceSession(Client client) {
    if (_closed ||
        !_optionalServiceSessions.containsKey(client) ||
        !identical(_clients[client.identifier], client)) {
      return null;
    }
    final existing = _optionalServiceSessions[client];
    if (existing != null) {
      if (client is! MatrixClient ||
          _optionalMatrixIdentityChecks[client]?.call() == true) {
        _attachOptionalRegistry(client, existing);
        return existing;
      }
      _revokeOptionalServices(client);
      _optionalServiceSessions[client] = null;
    }
    final matrixUserId = client is MatrixClient
        ? client.getMatrixClient().userID
        : null;
    // Native restoration registers the client before SDK init loads userID.
    // Never substitute its random local ID while authentication is pending.
    if (client is MatrixClient && matrixUserId == null) return null;
    if (client is MatrixClient) {
      final current = _captureOptionalMatrixIdentity(client);
      if (!current()) return null;
      _optionalMatrixIdentityChecks[client] = current;
    }
    final session = _optionalServiceSessions[client] = OptionalServiceRuntime
        .instance
        .attach(
          client.identifier,
          client,
          accountIdentity: matrixUserId == null ? null : 'matrix:$matrixUserId',
        );
    _attachOptionalRegistry(client, session);
    return session;
  }

  final NotifyingList<Room> _rooms = NotifyingList.empty(growable: true);

  final NotifyingList<Space> _spaces = NotifyingList.empty(growable: true);

  final AlertManager alertManager = AlertManager();
  late CallManager callManager;

  late final DirectMessagesAggregator directMessages;

  ClientManager({
    OptionalServiceTransport? Function(OptionalServiceSession)?
    optionalServiceTransportFactory,
    GifCredentialStorage? gifCredentialStorage,
  }) : _gifCredentialStorage = gifCredentialStorage,
       _optionalServiceTransportFactory =
           optionalServiceTransportFactory ?? _nativeOptionalServiceTransport {
    directMessages = DirectMessagesAggregator(this);
    callManager = CallManager(this);
  }

  List<Room> get rooms => _rooms;

  List<Room> singleRooms({Client? filterClient}) {
    var result = List<Room>.empty(growable: true);
    for (var client in clients) {
      if (filterClient != null && client != filterClient) {
        continue;
      }

      var dmComp = client.getComponent<DirectMessagesComponent>();

      for (var room in client.rooms) {
        if (dmComp != null) {
          if (dmComp.isRoomDirectMessage(room)) {
            continue;
          }
        }

        if (client.spaces.any((space) => space.containsRoom(room.identifier))) {
          continue;
        }

        result.add(room);
      }
    }

    return result;
  }

  List<Space> get spaces => _spaces;

  final List<Client> _clientsList = List.empty(growable: true);
  final Map<Client, List<StreamSubscription>> _clientSubscriptions = {};
  final Map<Space, List<StreamSubscription>> _spaceSubscriptions = {};
  bool _closed = false;
  final _activityShutdownSessions = <Client, OptionalServiceSession>{};

  /// Closed-manager retention is limited to sessions proven current before
  /// close itself revokes them. A pre-existing SDK revocation cannot opt in.
  bool retainsActivityCredentialSession(
    Client client,
    OptionalServiceSession session,
  ) =>
      identical(_clients[client.identifier], client) &&
      (_closed
          ? identical(_activityShutdownSessions[client], session)
          : session.isCurrent &&
                identical(_optionalServiceSessions[client], session) &&
                _optionalMatrixIdentityChecks[client]?.call() == true);

  List<Client> get clients => _clientsList;

  late StreamController<void> onSync = StreamController.broadcast();

  Stream<int> get onRoomAdded => _rooms.onAdd;

  Stream<int> get onRoomRemoved => _rooms.onRemove;

  Stream<int> get onSpaceAdded => _spaces.onAdd;

  Stream<int> get onSpaceRemoved => _spaces.onRemove;

  late StreamController<int> onClientAdded = StreamController.broadcast();

  late StreamController<StalePeerInfo> onClientRemoved =
      StreamController.broadcast();

  late StreamController<Client> onClientUpdated = StreamController.broadcast();

  late StreamController<Space> onSpaceUpdated = StreamController.broadcast();
  late StreamController<Space> onSpaceChildUpdated =
      StreamController.broadcast();

  late StreamController<Room> onDirectMessageRoomUpdated =
      StreamController.broadcast();

  // int get directMessagesNotificationCount => directMessages.fold(
  //     0,
  //     (previousValue, element) =>
  //         previousValue + element.displayNotificationCount);

  static Future<ClientManager> init({bool isBackgroundService = false}) async {
    final newClientManager = ClientManager();

    newClientManager.webRestoreSnapshot = await MatrixClient.loadFromDB(
      newClientManager,
      isBackgroundService: isBackgroundService,
    );

    return newClientManager;
  }

  final _optionalServiceFailureLogged = <Client>{};

  void _ensureOptionalServices(Client client) {
    try {
      optionalServiceSession(client);
      _optionalServiceFailureLogged.remove(client);
    } catch (_) {
      // Optional configuration cannot interrupt account registration or sync.
      // Do not log account identities or raw preference/constructor errors.
      if (_optionalServiceFailureLogged.add(client)) {
        Log.w(
          'Optional services unavailable; core client lifecycle continues.',
        );
      }
    }
  }

  void addClient(Client client) {
    try {
      if (_closed) {
        return;
      }

      final existing = _clients[client.identifier];
      if (identical(existing, client)) {
        return;
      }

      if (existing != null) {
        Log.w(
          'Replacing an existing live client for ${client.identifier} so only one owner remains attached to that Matrix session.',
        );
        _detachClientSync(existing);
        unawaited(_detachClientInternal(existing, close: true));
      }

      _clients[client.identifier] = client;
      _optionalServiceSessions[client] = null;
      _ensureOptionalServices(client);

      _clientsList.removeWhere(
        (entry) => entry.identifier == client.identifier,
      );
      _clientsList.add(client);

      for (int i = 0; i < client.rooms.length; i++) {
        _onClientAddedRoom(client, i);
      }

      for (int i = 0; i < client.spaces.length; i++) {
        _addSpace(client, i);
      }

      _clientSubscriptions[client] = [
        client.onSync.listen((_) {
          _ensureOptionalServices(client);
          _synced();
          // Keep the original favourites migration alongside category
          // migration. Categories derive their assignments from m.tag, but
          // the room store still owns moving legacy device-local favourites
          // into that Matrix tag for accounts that have not migrated yet.
          final favoriteMigration = favoriteRoomStore.migrateClient(client);
          unawaited(
            favoriteRoomCategoryStore.onClientSync(client).catchError((
              Object error,
              StackTrace trace,
            ) {
              Log.onError(
                error,
                trace,
                content: 'Failed to sync favorite categories',
              );
            }),
          );
          // Categories derive their assignments from m.tag. Wait for the
          // legacy migration to complete before taking that snapshot, or a
          // first-sync race can permanently seed empty categories.
          unawaited(
            favoriteMigration
                .then((result) async {
                  if (result.outcome == FavoriteMigrationOutcome.failed ||
                      result.outcome == FavoriteMigrationOutcome.notReady) {
                    return;
                  }
                  await favoriteRoomCategoryStore.migrateClient(
                    client,
                    favoriteRoomIds: client.rooms
                        .where(favoriteRoomStore.isFavorite)
                        .map((room) => room.favoriteStorageId),
                  );
                })
                .catchError((Object error, StackTrace trace) {
                  Log.onError(
                    error,
                    trace,
                    content: 'Failed to migrate favorites',
                  );
                }),
          );
        }),
        client.onSelfUpdated.listen((_) => _clientUpdated(client)),
        client.onRoomAdded.listen((index) => _onClientAddedRoom(client, index)),
        client.onRoomRemoved.listen(
          (index) => _onClientRemovedRoom(client, index),
        ),
        client.onSpaceAdded.listen((index) => _addSpace(client, index)),
        client.onSpaceRemoved.listen(
          (index) => _onClientRemovedSpace(client, index),
        ),
      ];

      onClientAdded.add(_clients.length - 1);
      _synchronizeNseBackupVersions();
      if (client.self != null) {
        _clientUpdated(client);
      }
    } catch (error, trace) {
      Log.onError(
        error,
        trace,
        content: 'Failed to add client ${client.identifier} to ClientManager',
      );
    }
  }

  void _onClientAddedRoom(Client client, int index) {
    rooms.add(client.rooms[index]);
  }

  void _onClientRemovedRoom(Client client, int index) {
    var room = client.rooms[index];
    _rooms.remove(room);
  }

  void _onClientRemovedSpace(Client client, int index) {
    if (_closed || index < 0 || index >= client.spaces.length) {
      return;
    }

    var space = client.spaces[index];
    _cancelSpaceSubscriptionsSync(space);
    _spaces.remove(space);
  }

  void _addSpace(Client client, int index) {
    if (_closed || index < 0 || index >= client.spaces.length) {
      return;
    }

    var space = client.spaces[index];
    _cancelSpaceSubscriptionsSync(space);
    _spaceSubscriptions[space] = [
      space.onUpdate.listen((_) => spaceUpdated(space)),
      space.onChildRoomUpdated.listen((_) => spaceChildUpdated(space)),
    ];
    spaces.add(space);
  }

  void spaceUpdated(Space space) {
    if (_closed) {
      return;
    }

    onSpaceUpdated.add(space);
  }

  void spaceChildUpdated(Space space) {
    if (_closed) {
      return;
    }

    onSpaceChildUpdated.add(space);
  }

  void directMessageRoomUpdated(Room room) {
    if (_closed) {
      return;
    }

    onDirectMessageRoomUpdated.add(room);
  }

  Future<void> logoutClient(Client client) async {
    _revokeOptionalServices(client);
    await _previewCacheCleanup;
    await _activityCredentialCleanup;
    await _gifCredentialCleanup;
    var closeDuringDetach = true;

    try {
      await client.logout();
    } catch (e, s) {
      // Server logout can fail when the account is in an error/disconnected
      // state (invalid token, unreachable homeserver).  Proceed with local
      // removal regardless — the client is already unusable and the user
      // cannot otherwise clear it from the account list.
      Log.onError(
        e,
        s,
        content:
            "logoutClient: server logout failed — force-removing account locally",
      );
      closeDuringDetach = false;
      try {
        await client.close();
      } catch (e, s) {
        Log.onError(
          e,
          s,
          content:
              "logoutClient: fallback client.close() failed while force-removing account locally",
        );
      }
    }

    await _detachClientInternal(
      client,
      close: closeDuringDetach,
      emitRemoved: true,
    );
    // The iOS notification policy snapshot is deleted with the last account
    // and rewritten otherwise (S&C C3, "deleted on logout"). No-op elsewhere.
    await NotificationPolicySnapshot.onAccountsChanged(
      clientCount: _clients.length,
    );
  }

  void removeClient(Client client) {
    _detachClientFromCollections(client);
  }

  Future<void> disposeClientLocally(
    Client client, {
    bool emitRemoved = true,
  }) async {
    await _detachClientInternal(client, close: true, emitRemoved: emitRemoved);
  }

  bool isLoggedIn() {
    return _clients.values.any((element) => element.isLoggedIn());
  }

  Future<void> close() async {
    if (_closed) {
      return;
    }

    // Validate synchronously before our own session/SDK invalidation. Keep
    // only identity/session references, never credential values or permits.
    for (final entry in _optionalServiceSessions.entries) {
      final session = entry.value;
      if (session != null &&
          retainsActivityCredentialSession(entry.key, session)) {
        _activityShutdownSessions[entry.key] = session;
      }
    }
    _closed = true;
    for (final client in _gifRuntimes.keys.toList()) {
      _disposeGifRuntime(client);
    }
    _gifConfigurations.clear();
    _gifConfigurationAccounts.clear();
    final cacheWrites = _previewCacheAccounts.values
        .map((owner) => owner.ready)
        .toList();
    for (final owner in _previewCacheAccounts.values) {
      owner.detach();
    }
    _previewCacheAccounts.clear();
    for (final registry in _optionalRegistries.values) {
      registry.dispose();
    }
    _optionalRegistries.clear();
    for (final session in _optionalServiceSessions.values) {
      session?.revoke();
    }
    _optionalServiceSessions.clear();
    _optionalMatrixIdentityChecks.clear();
    _optionalServiceFailureLogged.clear();
    await _previewCacheCleanup;
    await _activityCredentialCleanup;
    await _gifCredentialCleanup;
    await Future.wait(cacheWrites);
    await directMessages.dispose();
    await callManager.dispose();
    await _cancelClientSubscriptions();
    await _cancelAllSpaceSubscriptions();
    await Future.wait(_clients.values.map((client) => client.close()));
  }

  void _synced() {
    onSync.add(null);
    _synchronizeNseBackupVersions();
  }

  /// E3: the host is the only component allowed to obtain the current backup
  /// version. The extension receives the protected handoff later; it never
  /// discovers a version endpoint itself.
  void _synchronizeNseBackupVersions() {
    unawaited(
      NseBackupVersion.synchronize(
        _clientsList.whereType<MatrixClient>().map((client) async {
          final sdk = client.getMatrixClient();
          final keyManager = sdk.encryption?.keyManager;
          if (keyManager == null || !keyManager.enabled) return null;
          final info = await keyManager.getRoomKeysBackupInfo();
          return NseBackupVersionEntry(
            clientId: client.identifier,
            version: info.version,
          );
        }),
      ),
    );
  }

  void _clientUpdated(Client client) {
    if (!identical(_clients[client.identifier], client)) {
      return;
    }

    _ensureOptionalServices(client);
    onClientUpdated.add(client);
  }

  Client? getClient(String identifier) {
    return _clients[identifier];
  }

  Future<void> _detachClientInternal(
    Client client, {
    required bool close,
    bool emitRemoved = false,
  }) async {
    _revokeOptionalServices(client);
    await _previewCacheCleanup;
    await _activityCredentialCleanup;
    await _gifCredentialCleanup;
    final clientInfo = emitRemoved
        ? _buildClientInfo(client, _staleClientIndex(client))
        : null;

    final subs = _clientSubscriptions.remove(client);
    if (subs != null) {
      for (final sub in subs) {
        await sub.cancel();
      }
    }

    _removeClientRoomsAndSpaces(client);
    _detachClientFromCollections(client);
    _synchronizeNseBackupVersions();

    // Plaintext taken out of that account's encrypted rooms, cached process-
    // wide for seven days of process lifetime. Cleared here because this is
    // the one funnel every removal reaches - logout, local disposal, and the
    // replace-an-existing-client path - and it is synchronous, so the close
    // below failing cannot skip it.
    ComposerDraftCache.clearForClient(client.identifier);

    if (close) {
      try {
        await client.close();
      } catch (error, trace) {
        Log.onError(
          error,
          trace,
          content:
              'Failed to close the local client ${client.identifier} while detaching it from ClientManager',
        );
      }
    }

    if (emitRemoved && clientInfo != null) {
      onClientRemoved.add(clientInfo);
    }
  }

  /// Synchronously removes [client]'s rooms/spaces from shared collections and
  /// detaches it from the identity maps.  Safe to call before scheduling the
  /// async close path via [_detachClientInternal].
  void _detachClientSync(Client client) {
    _removeClientRoomsAndSpaces(client);
    _detachClientFromCollections(client);
  }

  void _removeClientRoomsAndSpaces(Client client) {
    for (int i = rooms.length - 1; i >= 0; i--) {
      if (rooms[i].client == client) {
        rooms.removeAt(i);
      }
    }

    for (int i = spaces.length - 1; i >= 0; i--) {
      if (spaces[i].client == client) {
        _cancelSpaceSubscriptionsSync(spaces[i]);
        spaces.removeAt(i);
      }
    }
  }

  Future<void> _cancelClientSubscriptions() async {
    final subscriptions = _clientSubscriptions.values
        .expand((subscriptions) => subscriptions)
        .toList();
    _clientSubscriptions.clear();

    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
  }

  Future<void> _cancelAllSpaceSubscriptions() async {
    final subscriptions = _spaceSubscriptions.values
        .expand((subscriptions) => subscriptions)
        .toList();
    _spaceSubscriptions.clear();

    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
  }

  void _cancelSpaceSubscriptionsSync(Space space) {
    final subscriptions = _spaceSubscriptions.remove(space);
    if (subscriptions == null) {
      return;
    }

    for (final subscription in subscriptions) {
      unawaited(subscription.cancel());
    }
  }

  void _detachClientFromCollections(Client client) {
    _revokeOptionalServices(client);
    final current = _clients[client.identifier];
    if (identical(current, client)) {
      _clients.remove(client.identifier);
    }

    _clientsList.removeWhere((entry) => identical(entry, client));
  }

  int _staleClientIndex(Client client) {
    final clientIndex = _clientsList.indexWhere(
      (entry) => identical(entry, client),
    );
    if (clientIndex >= 0) {
      return clientIndex;
    }

    if (_clientsList.isEmpty) {
      return 0;
    }

    return _clientsList.length - 1;
  }

  StalePeerInfo _buildClientInfo(Client client, int index) {
    final self = client.self;
    return StalePeerInfo(
      index: index,
      displayName: self?.displayName,
      identifier: self?.identifier ?? client.identifier,
      localClientId: client.identifier,
      avatar: self?.avatar,
    );
  }
}
