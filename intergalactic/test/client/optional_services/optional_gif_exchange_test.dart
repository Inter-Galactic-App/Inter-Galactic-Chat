import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/optional_gif_exchange.dart';
import 'package:intergalactic/client/optional_services/optional_gif_protocol.dart';
import 'package:intergalactic/client/optional_services/optional_service_runtime.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport.dart';
import 'package:intergalactic/config/account_integration_settings.dart';
import 'package:intergalactic/config/homeserver_service_registry.dart';
import 'package:shared_preferences/shared_preferences.dart';

String response(
  String body, {
  int status = 200,
  String headers = '',
  bool chunked = false,
}) =>
    'HTTP/1.1 $status OK\r\nContent-Type: application/json\r\n$headers'
    '${chunked ? 'Transfer-Encoding: chunked' : 'Content-Length: ${utf8.encode(body).length}'}\r\n\r\n'
    '${chunked ? '${utf8.encode(body).length.toRadixString(16)}\r\n$body\r\n0\r\n\r\n' : body}';

void main() {
  const endpoint = 'https://service.example.test/exact/gif';
  const empty = '{"version":1,"results":[],"next_cursor":null}';
  late HomeserverServiceRegistry registry;
  late AccountIntegrationSettings settings;
  late OptionalServiceSession session;
  var consent = true;
  var currentStore = true;
  var now = Duration.zero;
  setUp(() async {
    consent = true;
    currentStore = true;
    now = Duration.zero;
    SharedPreferences.setMockInitialValues({});
    settings = AccountIntegrationSettings(
      await SharedPreferences.getInstance(),
    );
    await settings.migrateLegacy();
    session = OptionalServiceRuntime.instance.attach(
      'gif-api',
      Object(),
      accountIdentity: 'matrix:@gif:example.test',
    );
    registry = HomeserverServiceRegistry(
      matrixUserId: '@gif:example.test',
      session: session,
      settings: settings,
      transport: _Metadata(endpoint),
      clock: () => now,
      isCurrentStore: () => currentStore,
    );
    await registry.refresh();
    expect(
      registry.selection(OptionalIntegration.gif).endpoint,
      Uri.parse(endpoint),
    );
  });
  tearDown(() async {
    registry.dispose();
    session.revoke();
    await OptionalServiceRuntime.instance.whenDrained;
  });

  test(
    'actual SDK composes exact anonymous POST through raw guard, length and chunked',
    () async {
      for (final chunked in [false, true]) {
        final peer = _Socket(response(empty, chunked: chunked));
        final api = OptionalGifExchange(
          registry: registry,
          isAllowed: () => consent,
          openSocket: (uri, op) async {
            expect(op.budget, const Duration(seconds: 10));
            expect(uri.toString(), endpoint);
            return peer;
          },
          onCapabilityGone: (_) async => fail('Unexpected invalidation'),
        );
        final result = await api.search(
          request: OptionalGifSearchRequest(query: ' orbit '),
          isCurrent: () => true,
        );
        expect(result?.outcome, isA<OptionalGifPage>());
        expect((result!.outcome as OptionalGifPage).items, isEmpty);
        final raw = utf8.decode(peer.request);
        expect(raw, startsWith('POST /exact/gif HTTP/1.1\r\n'));
        expect(jsonDecode(raw.split('\r\n\r\n').last), {
          'version': 1,
          'query': 'orbit',
          'limit': 24,
          'cursor': null,
        });
        expect(raw.toLowerCase(), isNot(contains('user-agent')));
        expect(raw.toLowerCase(), isNot(contains('authorization')));
        expect(raw.toLowerCase(), isNot(contains('cookie')));
        expect(peer.destroyed, isTrue);
        api.dispose();
      }
    },
  );
  test(
    'submitted POST remains stable through deferred reference-retaining socket consumption',
    () async {
      final entered = Completer<void>();
      final peer = _Socket(
        response(empty),
        deferWrites: true,
        onAdd: () {
          if (!entered.isCompleted) entered.complete();
        },
      );
      final api = OptionalGifExchange(
        registry: registry,
        isAllowed: () => consent,
        openSocket: (_, __) async => peer,
        onCapabilityGone: (_) async => fail('Unexpected invalidation'),
      );
      final pending = api.search(
        request: OptionalGifSearchRequest(query: 'orbit'),
        isCurrent: () => true,
      );
      try {
        await entered.future;
        expect(peer.pendingWrites, hasLength(1));
        final submitted = peer.pendingWrites.single;
        final snapshot = peer.snapshots.single;
        expect(
          submitted,
          orderedEquals(snapshot),
          reason: 'IOSink.add may retain the original list after returning',
        );
        final raw = utf8.decode(submitted);
        expect(raw, startsWith('POST /exact/gif HTTP/1.1\r\n'));
        expect(jsonDecode(raw.split('\r\n\r\n').last), {
          'version': 1,
          'query': 'orbit',
          'limit': 24,
          'cursor': null,
        });
        expect(raw.toLowerCase(), contains('content-length: 54\r\n'));
        expect(raw.toLowerCase(), isNot(contains('authorization')));
        expect(raw.toLowerCase(), isNot(contains('cookie')));
        peer.consumePending();
        expect((await pending)?.outcome, isA<OptionalGifPage>());
        expect(peer.request, orderedEquals(snapshot));
        expect(submitted, orderedEquals(snapshot));
      } finally {
        api.dispose();
        peer.destroy();
        await pending;
      }
    },
  );
  test(
    'raw duplicate lengths rejected before SDK can normalize equal values',
    () async {
      final api = OptionalGifExchange(
        registry: registry,
        isAllowed: () => true,
        openSocket: (_, __) async => _Socket(
          response(empty, headers: 'Content-Length: ${empty.length}\r\n'),
        ),
        onCapabilityGone: (_) async => fail('Unexpected invalidation'),
      );
      final result = await api.search(
        request: OptionalGifSearchRequest(query: 'x'),
        isCurrent: () => true,
      );
      expect(
        (result?.outcome as OptionalGifFailure).kind,
        OptionalGifFailureKind.invalidResponse,
      );
      api.dispose();
    },
  );
  test(
    'stale socket completion retains admission until actual settlement and destroys late socket',
    () async {
      final held = Completer<SecureSocket>();
      final entered = Completer<void>();
      var owner = true;
      final api = OptionalGifExchange(
        registry: registry,
        isAllowed: () => consent,
        openSocket: (_, __) {
          entered.complete();
          return held.future;
        },
        onCapabilityGone: (_) async => fail('stale invalidation'),
      );
      final pending = api.search(
        request: OptionalGifSearchRequest(query: 'x'),
        isCurrent: () => owner,
      );
      await entered.future;
      owner = false;
      api.clear();
      expect(await pending, isNull);
      final busy = session.runGifApi<int>(work: (_) async => 1);
      expect(busy.busy, isTrue);
      final peer = _Socket(response(empty));
      held.complete(peer);
      await OptionalServiceRuntime.instance.whenDrained;
      expect(peer.request, isEmpty);
      expect(peer.destroyed, isTrue);
      api.dispose();
    },
  );
  test(
    'current404 callback follows raw cleanup and admission release, never query replay',
    () async {
      final cleanup = Completer<void>();
      final entered = Completer<void>();
      var callbacks = 0, dials = 0;
      final peer = _Socket(
        response('', status: 404),
        cleanup: cleanup.future,
        onDestroy: () {
          if (!entered.isCompleted) entered.complete();
        },
      );
      final selection = registry.selection(OptionalIntegration.gif);
      final api = OptionalGifExchange(
        registry: registry,
        isAllowed: () => consent,
        openSocket: (_, __) async {
          dials++;
          return peer;
        },
        onCapabilityGone: (rejected) async {
          callbacks++;
          expect(rejected.endpoint, selection.endpoint);
          expect(registry.isCurrent(rejected), isTrue);
          expect(await session.runMetadata<int>(work: (_) async => 7), 7);
        },
      );
      final pending = api.search(
        request: OptionalGifSearchRequest(query: 'x'),
        isCurrent: () => true,
      );
      await entered.future;
      await Future<void>.delayed(Duration.zero);
      expect(callbacks, 0);
      expect(session.runGifApi<int>(work: (_) async => 1).busy, isTrue);
      cleanup.complete();
      expect((await pending)?.outcome, isA<OptionalGifFailure>());
      expect(callbacks, 1);
      expect(dials, 1);
      api.dispose();
    },
  );
  test(
    'stale404 during cleanup cannot invalidate or refresh replacement selection',
    () async {
      final cleanup = Completer<void>();
      final entered = Completer<void>();
      var calls = 0;
      final api = OptionalGifExchange(
        registry: registry,
        isAllowed: () => consent,
        openSocket: (_, __) async => _Socket(
          response('', status: 404),
          cleanup: cleanup.future,
          onDestroy: () {
            if (!entered.isCompleted) entered.complete();
          },
        ),
        onCapabilityGone: (_) async {
          calls++;
        },
      );
      final pending = api.search(
        request: OptionalGifSearchRequest(query: 'x'),
        isCurrent: () => true,
      );
      await entered.future;
      await settings.save(
        registry.matrixUserId,
        OptionalIntegration.gif,
        AccountIntegrationChoice.off(),
      );
      cleanup.complete();
      expect(await pending, isNull);
      expect(calls, 0);
      api.dispose();
    },
  );
  test(
    'Retry-After raw multiplicity, date comma, body precedence and unsupported delay',
    () async {
      const body =
          '{"version":1,"error":{"code":"rate_limited","retry_after_ms":5000}}';
      final utc = DateTime.utc(2026, 10, 19, 12);
      for (final entry in <(String, Duration?, OptionalGifApiStatus)>[
        ('', const Duration(seconds: 105), OptionalGifApiStatus.completed),
        (
          'Retry-After: 0\r\n',
          const Duration(seconds: 100),
          OptionalGifApiStatus.completed,
        ),
        (
          'Retry-After: 3600\r\n',
          const Duration(seconds: 3700),
          OptionalGifApiStatus.completed,
        ),
        (
          'Retry-After: Mon, 19 Oct 2026 12:00:20 GMT\r\n',
          const Duration(seconds: 120),
          OptionalGifApiStatus.completed,
        ),
        (
          'Retry-After: Mon, 19 Oct 2026 11:59:59 GMT\r\n',
          const Duration(seconds: 100),
          OptionalGifApiStatus.completed,
        ),
        ('Retry-After: invalid\r\n', null, OptionalGifApiStatus.completed),
        (
          'Retry-After: Monday, 19-Oct-26 12:00:20 GMT\r\n',
          const Duration(seconds: 120),
          OptionalGifApiStatus.completed,
        ),
        (
          'Retry-After: Mon Oct 19 12:00:20 2026\r\n',
          const Duration(seconds: 120),
          OptionalGifApiStatus.completed,
        ),
        (
          'Retry-After: Sunday, 06-Nov-94 08:49:37 GMT\r\n',
          const Duration(seconds: 100),
          OptionalGifApiStatus.completed,
        ),
        (
          'Retry-After: Mon, 19 Oct 2026 25:00:00 GMT\r\n',
          null,
          OptionalGifApiStatus.completed,
        ),
        (
          'Retry-After: Mon, 32 Oct 2026 12:00:00 GMT\r\n',
          null,
          OptionalGifApiStatus.completed,
        ),
        (
          'Retry-After: Tue, 19 Oct 2026 12:00:20 GMT\r\n',
          null,
          OptionalGifApiStatus.completed,
        ),
        (
          'Retry-After: 00000000000000000000000001\r\n',
          const Duration(seconds: 101),
          OptionalGifApiStatus.completed,
        ),
        ('Retry-After: 1, 2\r\n', null, OptionalGifApiStatus.completed),
        (
          'Retry-After: 1\r\nRetry-After: 1\r\n',
          null,
          OptionalGifApiStatus.completed,
        ),
        (
          'Retry-After: 3601\r\n',
          null,
          OptionalGifApiStatus.unsupportedRetryDelay,
        ),
        (
          'Retry-After: 999999999999999999999999\r\n',
          null,
          OptionalGifApiStatus.unsupportedRetryDelay,
        ),
      ]) {
        final api = OptionalGifExchange(
          registry: registry,
          isAllowed: () => true,
          utcNow: () => utc,
          elapsed: () => const Duration(seconds: 100),
          openSocket: (_, __) async =>
              _Socket(response(body, status: 429, headers: entry.$1)),
          onCapabilityGone: (_) async => fail('No refresh'),
        );
        final result = await api.search(
          request: OptionalGifSearchRequest(query: 'x'),
          isCurrent: () => true,
        );
        expect(result?.status, entry.$3, reason: entry.$1);
        expect(result?.retryNotBefore, entry.$2, reason: entry.$1);
        expect(
          (result!.outcome as OptionalGifFailure).bodyRetryAfter,
          isNull,
          reason: 'HTTP result must not expose a suppressed body retry hint',
        );
        api.dispose();
      }
    },
  );
  for (final invalidation in [
    'consent',
    'store',
    'expiry',
    'off',
    'session',
    'dispose',
  ]) {
    for (final exceptional in [false, true]) {
      test(
        '$invalidation fences held ${exceptional ? 'error' : 'success'} without another dial',
        () async {
          final held = Completer<SecureSocket>();
          final entered = Completer<void>();
          var dials = 0;
          final api = OptionalGifExchange(
            registry: registry,
            isAllowed: () => consent,
            openSocket: (_, __) {
              dials++;
              entered.complete();
              return held.future;
            },
            onCapabilityGone: (_) async => fail('Stale refresh'),
          );
          final pending = api.search(
            request: OptionalGifSearchRequest(query: 'x'),
            isCurrent: () => true,
          );
          await entered.future;
          switch (invalidation) {
            case 'consent':
              consent = false;
            case 'store':
              currentStore = false;
            case 'expiry':
              now = const Duration(hours: 2);
            case 'off':
              await settings.save(
                registry.matrixUserId,
                OptionalIntegration.gif,
                const AccountIntegrationChoice.off(),
              );
            case 'session':
              session.revoke();
            case 'dispose':
              api.dispose();
          }
          final peer = _Socket(response(empty));
          if (exceptional) {
            held.completeError(StateError('Synthetic error'));
          } else {
            held.complete(peer);
          }
          expect(await pending, isNull);
          await OptionalServiceRuntime.instance.whenDrained;
          expect(dials, 1);
          expect(peer.request, isEmpty);
          if (!exceptional) expect(peer.destroyed, isTrue);
          api.dispose();
        },
      );
    }
  }
  test(
    'mixed API/metadata identities share four slots; same-identity relogin remains busy',
    () async {
      final held = Completer<int>();
      final runtime = OptionalServiceRuntime.instance;
      final others = [
        for (var i = 0; i < 4; i++)
          runtime.attach(
            'mixed-$i',
            Object(),
            accountIdentity: 'matrix:@mixed$i:example.test',
          ),
      ];
      final jobs = [
        for (var i = 0; i < others.length; i++)
          i.isEven
              ? others[i].runMetadata<int>(work: (_) => held.future)
              : others[i].runGifApi<int>(work: (_) => held.future).result,
      ];
      var dials = 0;
      final api = OptionalGifExchange(
        registry: registry,
        isAllowed: () => true,
        openSocket: (_, __) async {
          dials++;
          return _Socket(response(empty));
        },
        onCapabilityGone: (_) async => fail('No refresh'),
      );
      expect(
        (await api.search(
          request: OptionalGifSearchRequest(query: 'x'),
          isCurrent: () => true,
        ))?.status,
        OptionalGifApiStatus.busy,
      );
      expect(dials, 0);
      final relogin = runtime.attach(
        'new-local',
        Object(),
        accountIdentity: 'matrix:@mixed1:example.test',
      );
      expect(relogin.runGifApi<int>(work: (_) async => 1).busy, isTrue);
      held.complete(1);
      await Future.wait(jobs);
      await runtime.whenDrained;
      for (final other in others) {
        other.revoke();
      }
      relogin.revoke();
      api.dispose();
    },
  );
  test(
    'superseded query returns typed busy while old raw supplier remains unsettled',
    () async {
      final held = Completer<SecureSocket>();
      final entered = Completer<void>();
      final api = OptionalGifExchange(
        registry: registry,
        isAllowed: () => true,
        openSocket: (_, __) {
          entered.complete();
          return held.future;
        },
        onCapabilityGone: (_) async => fail('No refresh'),
      );
      final first = api.search(
        request: OptionalGifSearchRequest(query: 'first'),
        isCurrent: () => true,
      );
      await entered.future;
      expect(
        (await api.search(
          request: OptionalGifSearchRequest(query: 'second'),
          isCurrent: () => true,
        ))?.status,
        OptionalGifApiStatus.busy,
      );
      expect(await first, isNull);
      held.complete(_Socket(response(empty)));
      await OptionalServiceRuntime.instance.whenDrained;
      api.dispose();
    },
  );
  test(
    'no query, socket or callback admitted for Off, Custom or declined consent',
    () async {
      var dials = 0;
      final api = OptionalGifExchange(
        registry: registry,
        isAllowed: () => consent,
        openSocket: (_, __) async {
          dials++;
          throw StateError('No dial');
        },
        onCapabilityGone: (_) async => fail('No refresh'),
      );
      for (final choice in [
        const AccountIntegrationChoice.off(),
        AccountIntegrationChoice.custom('https://custom.example.test/gif'),
      ]) {
        await settings.save(
          registry.matrixUserId,
          OptionalIntegration.gif,
          choice,
        );
        expect(
          (await api.search(
            request: OptionalGifSearchRequest(query: 'x'),
            isCurrent: () => true,
          ))?.status,
          OptionalGifApiStatus.unavailable,
        );
      }
      consent = false;
      expect(
        await api.search(
          request: OptionalGifSearchRequest(query: 'x'),
          isCurrent: () => true,
        ),
        isNull,
      );
      expect(dials, 0);
      api.dispose();
    },
  );
}

class _Metadata extends OptionalServiceTransport {
  _Metadata(this.endpoint);
  final String endpoint;
  @override
  Future<OptionalDiscoveryResponse?> inspectDiscovery(
    Uri uri, {
    required String account,
    required bool Function() isCurrent,
    required Uri? Function(Map<String, dynamic>) manifestUriFor,
  }) async {
    final authority = <String, dynamic>{
      optionalServicesNamespace: {
        'version': 1,
        'server_name': 'example.test',
        'manifest_url': 'https://example.test/manifest',
        'allowed_origins': ['https://service.example.test'],
      },
    };
    manifestUriFor(authority);
    return (
      authority: OptionalMetadataResponse(
        OptionalMetadataStatus.valid,
        body: authority,
      ),
      manifest: OptionalMetadataResponse(
        OptionalMetadataStatus.valid,
        body: {
          'schema': optionalServicesNamespace,
          'version': 1,
          'server_name': 'example.test',
          'cache_ttl_seconds': 300,
          'revision': 'fixture-1',
          'capabilities': {
            'gif': {
              'enabled': true,
              'endpoint': endpoint,
              'protocol': 'ig.gif.v1',
              'auth': 'none',
            },
          },
        },
      ),
    );
  }
}

/// In-memory peer; actual HttpClient parses its raw bytes. Not TLS/DNS proof.
class _Socket extends Stream<Uint8List> implements SecureSocket {
  _Socket(
    this.response, {
    this.cleanup,
    this.onDestroy,
    this.deferWrites = false,
    this.onAdd,
  });
  final String response;
  final Future<void>? cleanup;
  final void Function()? onDestroy;
  final bool deferWrites;
  final void Function()? onAdd;
  final pendingWrites = <List<int>>[];
  final snapshots = <List<int>>[];
  final request = <int>[];
  final _input = StreamController<Uint8List>();
  final _done = Completer<void>();
  bool destroyed = false, _sent = false;
  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _input.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  void add(List<int> bytes) {
    if (deferWrites) {
      snapshots.add(List<int>.of(bytes));
      pendingWrites.add(bytes);
      onAdd?.call();
      return;
    }
    _consume(bytes);
  }

  void consumePending() {
    for (final bytes in pendingWrites) {
      _consume(bytes);
    }
    pendingWrites.clear();
  }

  void _consume(List<int> bytes) {
    request.addAll(bytes);
    final text = latin1.decode(request);
    final split = text.indexOf('\r\n\r\n');
    if (split < 0 || _sent) return;
    final length = int.parse(
      RegExp(
        r'content-length: (\d+)',
        caseSensitive: false,
      ).firstMatch(text)![1]!,
    );
    if (request.length < split + 4 + length) return;
    _sent = true;
    scheduleMicrotask(() {
      if (!destroyed) _input.add(Uint8List.fromList(utf8.encode(response)));
    });
  }

  @override
  void destroy() {
    if (destroyed) return;
    destroyed = true;
    onDestroy?.call();
    unawaited(() async {
      await cleanup;
      if (!_done.isCompleted) _done.complete();
      unawaited(_input.close());
    }());
  }

  @override
  Future<dynamic> get done => _done.future;
  @override
  Future<dynamic> close() async {
    destroy();
    await done;
  }

  @override
  Future<void> flush() async {}
  @override
  InternetAddress get address => InternetAddress('8.8.8.8');
  @override
  InternetAddress get remoteAddress => address;
  @override
  int get port => 443;
  @override
  int get remotePort => 443;
  @override
  X509Certificate? get peerCertificate => null;
  @override
  String? get selectedProtocol => 'http/1.1';
  @override
  bool setOption(SocketOption option, bool enabled) => true;
  @override
  Encoding get encoding => utf8;
  @override
  set encoding(Encoding value) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
