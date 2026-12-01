import 'package:intergalactic/client/components/activity/sources/spotify/spotify_secure_token_store.dart';
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:intergalactic/client/components/activity/sources/spotify/spotify_api_client.dart';
import 'package:intergalactic/client/components/activity/sources/spotify/spotify_auth.dart';
import 'package:intergalactic/client/components/activity/sources/spotify/spotify_playback.dart';
import 'package:intergalactic/client/components/activity/sources/spotify/spotify_token_store.dart';
import 'package:intergalactic/debug/log.dart';

enum SpotifyConnectionState {
  disconnected,
  connecting,
  connected,
  authorizationSaved,
  cancelled,
  notConfigured,
  failed,
  reconnectRequired,
}

class SpotifyConnectionStatus {
  const SpotifyConnectionStatus({required this.state, this.message});

  final SpotifyConnectionState state;
  final String? message;

  bool get isBusy => state == SpotifyConnectionState.connecting;
  bool get isConnected => state == SpotifyConnectionState.connected;
  bool get hasAuthorization =>
      isConnected || state == SpotifyConnectionState.authorizationSaved;
}

class SpotifyConnectionService {
  SpotifyConnectionService({
    SpotifyAuthConfig? authConfig,
    SpotifyAuthConfig Function()? authConfigProvider,
    required SpotifyTokenStore tokenStore,
    SpotifyPkceAuth? pkceAuth,
    SpotifyAccountsClient? accountsClient,
    SpotifyApiClient? apiClient,
    Object? Function()? contextKey,
    Future<String> Function(SpotifyAuthRequest, SpotifyAuthConfig)?
    authenticate,
  }) : _authConfigProvider =
           authConfigProvider ??
           (() =>
               authConfig ??
               const SpotifyAuthConfig(clientId: '', redirectUri: '')),
       _contextKey = contextKey ?? (() => null),
       _authenticate = authenticate ?? _authenticateNative,
       _tokenStore = tokenStore,
       _pkceAuth = pkceAuth ?? const SpotifyPkceAuth(),
       _accountsClient = accountsClient ?? SpotifyAccountsClient(),
       _apiClient = apiClient ?? SpotifyApiClient();

  final SpotifyAuthConfig Function() _authConfigProvider;
  final SpotifyTokenStore _tokenStore;
  final SpotifyPkceAuth _pkceAuth;
  final SpotifyAccountsClient _accountsClient;
  final SpotifyApiClient _apiClient;
  final StreamController<SpotifyConnectionStatus> _controller =
      StreamController.broadcast();
  bool _disposed = false;
  int _generation = 0;
  int _statusRevision = 0;
  final Object? Function() _contextKey;
  final Future<String> Function(SpotifyAuthRequest, SpotifyAuthConfig)
  _authenticate;

  bool _current(int generation, Object? context, SpotifyAuthConfig config) {
    final now = authConfig;
    return !_disposed &&
        generation == _generation &&
        context == _contextKey() &&
        config.clientId == now.clientId &&
        config.redirectUri == now.redirectUri &&
        config.scopes.join(' ') == now.scopes.join(' ');
  }

  void invalidate() {
    _generation++;
    _setStatus(
      const SpotifyConnectionStatus(state: SpotifyConnectionState.disconnected),
    );
  }

  static Future<String> _authenticateNative(
    SpotifyAuthRequest request,
    SpotifyAuthConfig config,
  ) => FlutterWebAuth2.authenticate(
    url: request.uri.toString(),
    callbackUrlScheme: _callbackUrlScheme(config.redirectUri),
    options: const FlutterWebAuth2Options(useWebview: false),
  );

  SpotifyConnectionStatus _status = const SpotifyConnectionStatus(
    state: SpotifyConnectionState.disconnected,
  );

  Stream<SpotifyConnectionStatus> get onStatusChanged => _controller.stream;
  Object? _statusContext;
  Object? _statusRegistration;
  Object get _registration => (
    authConfig.clientId,
    authConfig.redirectUri,
    authConfig.scopes.join(' '),
  );
  SpotifyConnectionStatus get status =>
      !_disposed &&
          _statusContext == _contextKey() &&
          _statusRegistration == _registration
      ? _status
      : const SpotifyConnectionStatus(
          state: SpotifyConnectionState.disconnected,
        );
  SpotifyAuthConfig get authConfig => _authConfigProvider();

  Future<void> dispose() async {
    if (_disposed) {
      return;
    }

    _disposed = true;
    _generation++;
    await _controller.close();
  }

  /// Restore only local credential presence after account binding is ready.
  /// This does not refresh tokens, probe a provider or claim playback access.
  Future<SpotifyConnectionStatus> restoreSavedAuthorization() async {
    if (_disposed || status.isBusy) return status;
    final config = authConfig;
    final context = _contextKey();
    final generation = _generation;
    final statusRevision = _statusRevision;
    final store = captureSpotifyTokenStore(_tokenStore);
    bool current() => _current(generation, context, config);
    if (!config.isConfigured)
      return _setStatus(
        const SpotifyConnectionStatus(
          state: SpotifyConnectionState.notConfigured,
          message: 'Spotify app configuration is missing.',
        ),
      );
    try {
      final tokens = await store.read();
      if (!current() || statusRevision != _statusRevision) return status;
      if (tokens == null)
        return _setStatus(
          const SpotifyConnectionStatus(
            state: SpotifyConnectionState.disconnected,
          ),
        );
      if (tokens.isExpired &&
          (tokens.refreshToken == null || tokens.refreshToken!.isEmpty))
        return _reconnectRequired();
      return _setStatus(
        const SpotifyConnectionStatus(
          state: SpotifyConnectionState.authorizationSaved,
          message:
              'Spotify authorization is saved on this device. Playback availability has not been checked.',
        ),
      );
    } catch (_) {
      if (!current() || statusRevision != _statusRevision) return status;
      return _setStatus(
        const SpotifyConnectionStatus(
          state: SpotifyConnectionState.failed,
          message: 'Spotify connection could not be read on this device.',
        ),
      );
    }
  }

  /// Reuse evidence from the existing consented poller; never add a duplicate
  /// provider request. The caller fences its captured account before delivery.
  Future<void> observePlayback(SpotifyPlaybackSnapshot playback) async {
    if (_disposed || status.isBusy || !authConfig.isConfigured) return;
    final config = authConfig;
    final context = _contextKey();
    final generation = _generation;
    bool current() => _current(generation, context, config);
    switch (playback.state) {
      case SpotifyPlaybackState.unauthorized:
      case SpotifyPlaybackState.tokenExpired:
        await _clearTokensAndRequireReconnect(
          captureSpotifyTokenStore(_tokenStore),
          current,
        );
        return;
      case SpotifyPlaybackState.notConnected:
        _setStatus(
          const SpotifyConnectionStatus(
            state: SpotifyConnectionState.disconnected,
            message: 'Connect Spotify to show playback activity.',
          ),
        );
        return;
      case SpotifyPlaybackState.unavailable:
      case SpotifyPlaybackState.rateLimited:
      case SpotifyPlaybackState.error:
        _setStatus(
          SpotifyConnectionStatus(
            state: SpotifyConnectionState.authorizationSaved,
            message: playback.state == SpotifyPlaybackState.rateLimited
                ? 'Spotify authorization is saved. Playback is rate limited; try again later.'
                : 'Spotify authorization is saved. Playback is currently unavailable for this account.',
          ),
        );
        return;
      case SpotifyPlaybackState.playing:
      case SpotifyPlaybackState.paused:
      case SpotifyPlaybackState.privateSession:
      case SpotifyPlaybackState.deviceAvailable:
      case SpotifyPlaybackState.noActiveDevice:
        _setStatus(
          const SpotifyConnectionStatus(
            state: SpotifyConnectionState.connected,
            message: 'Spotify connection is active on this device.',
          ),
        );
    }
  }

  Future<SpotifyConnectionStatus> refreshStatus() async {
    if (_disposed)
      return const SpotifyConnectionStatus(
        state: SpotifyConnectionState.disconnected,
      );
    final config = authConfig;
    final context = _contextKey();
    final generation = _generation;
    final store = captureSpotifyTokenStore(_tokenStore);
    bool current() => _current(generation, context, config);

    if (!config.isConfigured) {
      return _setStatus(
        const SpotifyConnectionStatus(
          state: SpotifyConnectionState.notConfigured,
          message: 'Spotify app configuration is missing.',
        ),
      );
    }

    SpotifyTokenSet? tokens;
    try {
      tokens = await store.read();
      if (!current()) return status;
    } catch (error, stackTrace) {
      if (!current()) return status;
      Log.onError(
        error,
        stackTrace,
        content: 'Failed to read Spotify connection status',
      );
      return _setStatus(
        const SpotifyConnectionStatus(
          state: SpotifyConnectionState.disconnected,
          message: 'Spotify connection could not be read on this device.',
        ),
      );
    }

    if (!current()) return status;
    if (tokens == null) {
      if (_status.state == SpotifyConnectionState.reconnectRequired) {
        return _status;
      }
      return _setStatus(
        const SpotifyConnectionStatus(
          state: SpotifyConnectionState.disconnected,
        ),
      );
    }

    if (tokens.isExpired) {
      final refreshToken = tokens.refreshToken;
      if (refreshToken == null || refreshToken.isEmpty) {
        return await _clearTokensAndRequireReconnect(store, current);
      }

      try {
        tokens = await _accountsClient.refreshToken(
          config: config,
          refreshToken: refreshToken,
          previousScopes: tokens.scopes,
        );
        if (!current()) return status;
        await store.write(tokens);
        if (!current()) return status;
      } on SpotifyAuthException catch (error) {
        if (!current()) return status;
        if (error.isInvalidGrant) {
          return await _clearTokensAndRequireReconnect(store, current);
        }
        return _setStatus(
          const SpotifyConnectionStatus(
            state: SpotifyConnectionState.failed,
            message:
                'Spotify connection could not be checked. Try again later.',
          ),
        );
      } catch (_) {
        if (!current()) return status;
        return _setStatus(
          const SpotifyConnectionStatus(
            state: SpotifyConnectionState.failed,
            message:
                'Spotify connection could not be checked. Try again later.',
          ),
        );
      }
    }

    final SpotifyPlaybackSnapshot playback;
    try {
      playback = await _apiClient.getCurrentPlayback(tokens.accessToken);
    } catch (_) {
      if (!current()) return status;
      // A transport failure says nothing about the authorization, so it must
      // not clear the token store the way an unauthorized answer below does.
      // It must also not escape: main.dart drives refreshStatus through an
      // unawaited call, where an exception becomes an unhandled async error and
      // leaves the reported status stale.
      return _setStatus(
        const SpotifyConnectionStatus(
          state: SpotifyConnectionState.failed,
          message: 'Spotify connection could not be checked. Try again later.',
        ),
      );
    }
    if (!current()) return status;
    if (playback.state == SpotifyPlaybackState.unauthorized ||
        playback.state == SpotifyPlaybackState.tokenExpired) {
      return await _clearTokensAndRequireReconnect(store, current);
    }

    if (playback.state == SpotifyPlaybackState.error ||
        playback.state == SpotifyPlaybackState.rateLimited ||
        playback.state == SpotifyPlaybackState.unavailable) {
      // SpotifyApiClient contains its own transport and decode failures and
      // reports them as `error` rather than throwing, so reaching here means
      // the check did not complete. Falling through to `connected` announced
      // that the connection was active on the strength of a request that
      // failed. The tokens are not implicated, so they are left alone.
      return _setStatus(
        const SpotifyConnectionStatus(
          state: SpotifyConnectionState.failed,
          message: 'Spotify connection could not be checked. Try again later.',
        ),
      );
    }

    return _setStatus(
      const SpotifyConnectionStatus(
        state: SpotifyConnectionState.connected,
        message: 'Spotify connection is active on this device.',
      ),
    );
  }

  /// Clears the stored credentials, then reports that a reconnect is needed.
  ///
  /// `reconnectRequired` is only honest once the tokens are actually gone, and
  /// the clear can fail. It used to escape `refreshStatus`, which main.dart
  /// drives through an unawaited call - so a failed clear became an unhandled
  /// asynchronous error at startup and left the status stale.
  Future<SpotifyConnectionStatus> _clearTokensAndRequireReconnect(
    SpotifyTokenStore store,
    bool Function() current,
  ) async {
    if (!current()) return status;
    try {
      await store.clear();
      if (!current()) return status;
    } catch (_) {
      if (!current()) return status;
      return _setStatus(
        const SpotifyConnectionStatus(
          state: SpotifyConnectionState.failed,
          message: 'Spotify connection could not be checked. Try again later.',
        ),
      );
    }
    return _reconnectRequired();
  }

  SpotifyConnectionStatus _reconnectRequired() {
    return _setStatus(
      const SpotifyConnectionStatus(
        state: SpotifyConnectionState.reconnectRequired,
        message:
            'Spotify authorization expired. Reconnect Spotify to continue.',
      ),
    );
  }

  Future<SpotifyConnectionStatus> connect() async {
    if (_disposed || status.isBusy) return status;
    final config = authConfig;
    final context = _contextKey();
    final generation = ++_generation;
    final store = captureSpotifyTokenStore(_tokenStore);
    bool current() => _current(generation, context, config);

    if (!config.isConfigured) {
      return _setStatus(
        const SpotifyConnectionStatus(
          state: SpotifyConnectionState.notConfigured,
          message: 'Configure your Spotify app Client ID and Redirect URI.',
        ),
      );
    }

    _setStatus(
      const SpotifyConnectionStatus(
        state: SpotifyConnectionState.connecting,
        message: 'Opening Spotify sign in...',
      ),
    );

    final request = _pkceAuth.createAuthorizationRequest(config);

    try {
      final result = await _authenticate(request, config);
      if (!current()) return status;

      final callback = Uri.parse(result);
      final expected = Uri.parse(config.redirectUri);
      if (callback.scheme != expected.scheme ||
          callback.authority != expected.authority ||
          callback.path != expected.path ||
          callback.hasFragment ||
          callback.queryParametersAll.values.any(
            (values) => values.length != 1,
          )) {
        throw StateError(
          'Spotify callback did not match the registered redirect.',
        );
      }
      final error = callback.queryParameters['error'];
      if (error != null && error.isNotEmpty) {
        return _setStatus(
          SpotifyConnectionStatus(
            state: SpotifyConnectionState.failed,
            message: 'Spotify authorization was not completed.',
          ),
        );
      }

      final state = callback.queryParameters['state'];
      if (state != request.state) {
        return _setStatus(
          const SpotifyConnectionStatus(
            state: SpotifyConnectionState.failed,
            message: 'Spotify authorization returned an unexpected state.',
          ),
        );
      }

      final code = callback.queryParameters['code'];
      if (code == null || code.isEmpty) {
        return _setStatus(
          const SpotifyConnectionStatus(
            state: SpotifyConnectionState.failed,
            message: 'Spotify authorization did not return a code.',
          ),
        );
      }

      final tokens = await _accountsClient.exchangeCode(
        config: config,
        code: code,
        codeVerifier: request.pkce.verifier,
      );

      if (!current()) return status;
      await store.write(tokens);
      if (!current()) return status;
      return _setStatus(
        const SpotifyConnectionStatus(
          state: SpotifyConnectionState.connected,
          message: 'Spotify connection is saved on this device.',
        ),
      );
    } catch (error) {
      if (!current()) return status;
      if (error is PlatformException && error.code == 'CANCELED') {
        return _setStatus(
          const SpotifyConnectionStatus(
            state: SpotifyConnectionState.cancelled,
            message: 'Spotify sign in was cancelled.',
          ),
        );
      }

      return _setStatus(
        SpotifyConnectionStatus(
          state: SpotifyConnectionState.failed,
          message: 'Spotify sign in could not be completed. Try again.',
        ),
      );
    }
  }

  Future<void> disconnect({SpotifyTokenStore? capturedStore}) async {
    _generation++;
    final generation = _generation;
    final context = _contextKey();
    final store = capturedStore ?? captureSpotifyTokenStore(_tokenStore);
    _setStatus(
      const SpotifyConnectionStatus(
        state: SpotifyConnectionState.disconnected,
        message: 'Spotify activity is disconnected.',
      ),
    );
    try {
      if (store is AccountSpotifyTokenStore) {
        await store.revoke();
      } else {
        await store.clear();
      }
    } catch (_) {
      if (_disposed || generation != _generation || context != _contextKey())
        return;
      _setStatus(
        const SpotifyConnectionStatus(
          state: SpotifyConnectionState.failed,
          message:
              'Spotify activity stopped, but saved credentials could not be removed. Retry disconnecting.',
        ),
      );
    }
  }

  SpotifyConnectionStatus _setStatus(SpotifyConnectionStatus status) {
    _statusRevision++;
    _statusContext = _contextKey();
    _statusRegistration = _registration;
    _status = status;
    if (!_disposed && !_controller.isClosed) {
      _controller.add(status);
    }
    return status;
  }

  static String _callbackUrlScheme(String redirectUri) {
    final uri = Uri.parse(redirectUri);
    if ((uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty) {
      final port = uri.hasPort ? ':${uri.port}' : '';
      return '${uri.scheme}://${uri.host}$port';
    }

    return uri.scheme;
  }
}
