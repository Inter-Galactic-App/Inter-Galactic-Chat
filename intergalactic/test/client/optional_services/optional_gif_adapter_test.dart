import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/optional_gif_adapter.dart';
import 'package:intergalactic/client/optional_services/optional_gif_protocol.dart';
import 'package:intergalactic/client/optional_services/optional_service_runtime.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport.dart';
import 'package:intergalactic/config/account_integration_settings.dart';
import 'package:intergalactic/config/homeserver_service_registry.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final fixture =
      jsonDecode(
            File(
              'test/client/optional_services/fixtures/gif_v1.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  final endpoint = fixture['endpoint'] as String;
  OptionalGifReply reply() => OptionalGifReply(
    status: 200,
    body: jsonDecode(jsonEncode(fixture['response'])),
  );
  late AccountIntegrationSettings settings;
  late SharedPreferences store;
  final registries = <HomeserverServiceRegistry>[];
  var now = Duration.zero;
  Future<HomeserverServiceRegistry> registry(
    String user, {
    bool discover = true,
    bool Function()? currentStore,
  }) async {
    final session = OptionalServiceRuntime.instance.attach(
      user,
      Object(),
      accountIdentity: 'matrix:$user',
    );
    final value = HomeserverServiceRegistry(
      matrixUserId: user,
      session: session,
      settings: settings,
      transport: discover ? _Metadata(endpoint) : null,
      clock: () => now,
      isCurrentStore: currentStore,
    );
    registries.add(value);
    if (discover) await value.refresh();
    return value;
  }

  setUp(() async {
    now = Duration.zero;
    SharedPreferences.setMockInitialValues({
      'gif_search.klipy_api_key': 'synthetic-unassigned-key',
    });
    store = await SharedPreferences.getInstance();
    settings = AccountIntegrationSettings(store);
    await settings.migrateLegacy();
  });
  tearDown(() {
    for (final value in registries) {
      value.dispose();
      value.session.revoke();
    }
    registries.clear();
  });

  test(
    'prepared invocation pins exact endpoint/account/generation and only v1 body',
    () async {
      final owner = await registry('@alice:example.test');
      final selection = owner.selection(OptionalIntegration.gif);
      late OptionalGifInvocation sent;
      final adapter = OptionalGifAdapter(
        registry: owner,
        isAllowed: () => true,
        exchange: (value) async {
          sent = value;
          return reply();
        },
      );
      final result = await adapter.search(
        selection: selection,
        request: OptionalGifSearchRequest(query: ' orbit '),
      );
      expect(result, isA<OptionalGifPage>());
      expect(sent.endpoint.toString(), endpoint);
      expect(sent.matrixUserId, '@alice:example.test');
      expect(sent.selectionGeneration, selection.generation);
      expect(sent.method, 'POST');
      expect(sent.body, fixture['request']);
      expect(sent.isCurrent, isTrue);
      expect(() => sent.body['key'] = 'not-allowed', throwsUnsupportedError);
      expect(
        store.getString('gif_search.klipy_api_key'),
        'synthetic-unassigned-key',
      );
    },
  );
  test(
    'unsupported, Off, legacy Custom and refused permission admit no exchange',
    () async {
      var calls = 0;
      final owner = await registry('@alice:example.test');
      var allowed = false;
      final adapter = OptionalGifAdapter(
        registry: owner,
        isAllowed: () => allowed,
        exchange: (_) async {
          calls++;
          return reply();
        },
      );
      final request = OptionalGifSearchRequest(query: 'orbit');
      expect(
        await adapter.search(
          selection: owner.selection(OptionalIntegration.gif),
          request: request,
        ),
        isNull,
      );
      allowed = true;
      await owner.save(
        OptionalIntegration.gif,
        const AccountIntegrationChoice.off(),
      );
      expect(
        await adapter.search(
          selection: owner.selection(OptionalIntegration.gif),
          request: request,
        ),
        isNull,
      );
      await owner.save(
        OptionalIntegration.gif,
        AccountIntegrationChoice.custom('https://legacy.example.test/search'),
      );
      expect(
        await adapter.search(
          selection: owner.selection(OptionalIntegration.gif),
          request: request,
        ),
        isNull,
      );
      final absent = await registry('@bob:example.test', discover: false);
      final unsupported = OptionalGifAdapter(
        registry: absent,
        isAllowed: () => true,
        exchange: (_) async {
          calls++;
          return reply();
        },
      );
      expect(
        await unsupported.search(
          selection: absent.selection(OptionalIntegration.gif),
          request: request,
        ),
        isNull,
      );
      expect(calls, 0);
    },
  );
  test(
    'foreign account snapshot cannot be exchanged through another owner',
    () async {
      final alice = await registry('@alice:example.test');
      final bob = await registry('@bob:example.test');
      var calls = 0;
      final adapter = OptionalGifAdapter(
        registry: bob,
        isAllowed: () => true,
        exchange: (_) async {
          calls++;
          return reply();
        },
      );
      expect(
        await adapter.search(
          selection: alice.selection(OptionalIntegration.gif),
          request: OptionalGifSearchRequest(query: 'orbit'),
        ),
        isNull,
      );
      expect(calls, 0);
      expect(
        await adapter.search(
          selection: bob.selection(OptionalIntegration.gif),
          request: OptionalGifSearchRequest(query: 'orbit'),
        ),
        isA<OptionalGifPage>(),
      );
      expect(calls, 1);
    },
  );
  for (final invalidation in [
    'Off',
    'session replacement',
    'store replacement',
    'permission',
    'expiry',
    'dispose',
  ]) {
    for (final completion in ['success', 'state error', 'format error']) {
      test('late $completion cannot publish after $invalidation', () async {
        var allowed = true;
        var currentStore = true;
        final owner = await registry(
          '@alice:example.test',
          currentStore: () => currentStore,
        );
        final held = Completer<OptionalGifReply>();
        late OptionalGifInvocation invocation;
        final adapter = OptionalGifAdapter(
          registry: owner,
          isAllowed: () => allowed,
          exchange: (value) {
            invocation = value;
            return held.future;
          },
        );
        final pending = adapter.search(
          selection: owner.selection(OptionalIntegration.gif),
          request: OptionalGifSearchRequest(query: 'orbit'),
        );
        expect(invocation.isCurrent, isTrue);
        switch (invalidation) {
          case 'Off':
            await owner.save(
              OptionalIntegration.gif,
              const AccountIntegrationChoice.off(),
            );
          case 'session replacement':
            await registry('@alice:example.test');
          case 'store replacement':
            currentStore = false;
          case 'permission':
            allowed = false;
          case 'expiry':
            now = const Duration(seconds: 101);
          case 'dispose':
            adapter.dispose();
        }
        expect(invocation.isCurrent, isFalse);
        switch (completion) {
          case 'success':
            held.complete(reply());
          case 'state error':
            held.completeError(StateError('synthetic failure'));
          case 'format error':
            held.completeError(const FormatException('synthetic failure'));
        }
        expect(await pending, isNull);
      });
    }
  }
  test('new query suppresses older completion without auto retry', () async {
    final owner = await registry('@alice:example.test');
    final replies = <Completer<OptionalGifReply>>[];
    final adapter = OptionalGifAdapter(
      registry: owner,
      isAllowed: () => true,
      exchange: (_) {
        final held = Completer<OptionalGifReply>();
        replies.add(held);
        return held.future;
      },
    );
    final selection = owner.selection(OptionalIntegration.gif);
    final first = adapter.search(
      selection: selection,
      request: OptionalGifSearchRequest(query: 'first'),
    );
    final second = adapter.search(
      selection: selection,
      request: OptionalGifSearchRequest(query: 'second'),
    );
    replies[1].complete(reply());
    expect(await second, isA<OptionalGifPage>());
    replies[0].complete(reply());
    expect(await first, isNull);
    expect(replies, hasLength(2));
  });
  test(
    'failure never switches protocol, reads global key or retries automatically',
    () async {
      final owner = await registry('@alice:example.test');
      var calls = 0;
      final adapter = OptionalGifAdapter(
        registry: owner,
        isAllowed: () => true,
        exchange: (_) async {
          calls++;
          throw StateError('synthetic failure');
        },
      );
      final result =
          await adapter.search(
                selection: owner.selection(OptionalIntegration.gif),
                request: OptionalGifSearchRequest(query: 'orbit'),
              )
              as OptionalGifFailure;
      expect(result.kind, OptionalGifFailureKind.exchangeFailed);
      expect(calls, 1);
      expect(
        store.getString('gif_search.klipy_api_key'),
        'synthetic-unassigned-key',
      );
    },
  );
  test(
    'malformed injected result is a bounded failure, not a blank success',
    () async {
      final owner = await registry('@alice:example.test');
      final adapter = OptionalGifAdapter(
        registry: owner,
        isAllowed: () => true,
        exchange: (_) async => const OptionalGifReply(status: 200, body: {}),
      );
      final result =
          await adapter.search(
                selection: owner.selection(OptionalIntegration.gif),
                request: OptionalGifSearchRequest(query: 'orbit'),
              )
              as OptionalGifFailure;
      expect(result.kind, OptionalGifFailureKind.invalidResponse);
    },
  );
}

class _Metadata implements OptionalServiceTransport {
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
      'space.ourgalaxy.intergalactic.services': {
        'version': 1,
        'server_name': 'example.test',
        'manifest_url': 'https://example.test/manifest',
        'allowed_origins': ['https://services.example.test'],
      },
    };
    final manifest = <String, dynamic>{
      'schema': 'space.ourgalaxy.intergalactic.services',
      'version': 1,
      'server_name': 'example.test',
      'revision': 'fixture-1',
      'cache_ttl_seconds': 100,
      'capabilities': {
        'gif': {
          'enabled': true,
          'protocol': 'ig.gif.v1',
          'auth': 'none',
          'endpoint': endpoint,
        },
      },
    };
    if (!isCurrent() || manifestUriFor(authority) == null) return null;
    return (
      authority: OptionalMetadataResponse(
        OptionalMetadataStatus.valid,
        body: authority,
        receivedAt: Duration.zero,
      ),
      manifest: OptionalMetadataResponse(
        OptionalMetadataStatus.valid,
        body: manifest,
        receivedAt: Duration.zero,
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
