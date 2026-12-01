import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intergalactic/client/components/component_registry.dart';
import 'package:intergalactic/client/components/component.dart';
import 'package:intergalactic/client/matrix/components/gif/matrix_gif_component.dart';
import 'package:intergalactic/client/matrix/matrix_client.dart';
import 'package:intergalactic/client/matrix/matrix_room.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:intergalactic/config/build_config.dart';
import 'package:intergalactic/config/klipy_private_qa.dart';
import 'package:intergalactic/config/klipy_qa_environment.dart';
import 'package:intergalactic/config/gif_api_key_store.dart';
import 'package:intergalactic/config/preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await Preferences().init();
  });
  test(
    'actual room factory binds the same immutable capability without a request',
    () async {
      final transport = _Client();
      final sdk = matrix.Client('synthetic-factory', database: _Database());
      final app = _AppClient(sdk);
      final room = _AppRoom(
        matrix.Room(id: '!synthetic:example.test', client: sdk),
      );
      await http.runWithClient(() async {
        final components = ComponentRegistry.getMatrixRoomComponents(app, room);
        final gif = components.whereType<MatrixGifComponent>().single;
        expect(
          identical(gif.directClient, KlipyPrivateQa.current.client),
          isTrue,
        );
        expect(
          gif.directClient != null,
          BuildConfig.ENABLE_KLIPY_PRIVATE_QA && isKlipyQaWindows,
        );
        expect(transport.calls, 0);
        for (final component in components.whereType<DisposableComponent>()) {
          await component.dispose();
        }
      }, () => transport);
      await room.onTimelineLoaded.close();
      await sdk.dispose(closeDatabase: false);
    },
  );
  test(
    'disabled mode and non-Windows target stop BEFORE the runtime-key lookup',
    () {
      var reads = 0;
      for (final mode in [(false, true), (false, false), (true, false)]) {
        final qa = KlipyPrivateQa.resolve(
          enabled: mode.$1,
          windows: mode.$2,
          readRuntimeKey: () {
            reads++;
            throw StateError('private synthetic value');
          },
        );
        expect(qa.available, isFalse);
        expect(qa.client, isNull);
      }
      expect(reads, 0);
    },
  );
  test(
    'missing invalid or failed runtime input is unavailable with no fallback or logs',
    () async {
      final logs = <String>[];
      await GifApiKeyStore.setApiKey('synthetic-retained-key');
      await GifApiKeyStore.setRelayBaseUrl(
        'https://example.test/retained-relay',
      );
      await runZoned(
        () async {
          for (final key in [null, '', 'x' * 513]) {
            final qa = KlipyPrivateQa.resolve(
              enabled: true,
              windows: true,
              readRuntimeKey: () => key,
            );
            expect(qa.available, isFalse);
          }
          expect(
            KlipyPrivateQa.resolve(
              enabled: true,
              windows: true,
              readRuntimeKey: () => throw StateError('synthetic-secret'),
            ).available,
            isFalse,
          );
        },
        zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => logs.add(line),
        ),
      );
      expect(logs, isEmpty);
      expect(GifApiKeyStore.apiKey, 'synthetic-retained-key');
      expect(GifApiKeyStore.relayBaseUrl, isNull);
      expect(GifApiKeyStore.hasApprovedDirectClient, isFalse);
    },
  );
  test(
    'capability construction and saving consent make ZERO requests and do not persist key',
    () async {
      final transport = _Client();
      const canary = 'synthetic-runtime-only-key-284173';
      var reads = 0;
      await http.runWithClient(() async {
        final qa = KlipyPrivateQa.resolve(
          enabled: true,
          windows: true,
          readRuntimeKey: () {
            reads++;
            return canary;
          },
        );
        expect(qa.available, isTrue);
        expect(identical(qa.client, qa.client), isTrue);
        expect(reads, 1);
        await GifApiKeyStore.setDirectSearchConsent(true);
        expect(transport.calls, 0);
        expect(qa.toString(), isNot(contains(canary)));
        expect(qa.client.toString(), isNot(contains(canary)));
        expect(GifApiKeyStore.apiKey, isNull);
        final prefs = await SharedPreferences.getInstance();
        for (final key in prefs.getKeys()) {
          expect('${prefs.get(key)}', isNot(contains(canary)));
        }
        // Explicit synthetic action, not construction or consent save.
        await qa.client!.featured();
        expect(transport.calls, 1);
      }, () => transport);
    },
  );
  test(
    'real process capability and UI availability share the explicit build gate and fresh consent',
    () async {
      final qa = KlipyPrivateQa.current;
      expect(
        qa.available,
        BuildConfig.ENABLE_KLIPY_PRIVATE_QA && isKlipyQaWindows,
      );
      expect(GifApiKeyStore.hasSearchProvider, isFalse);
      await GifApiKeyStore.setDirectSearchConsent(true);
      expect(GifApiKeyStore.hasSearchProvider, qa.available);
      expect(GifApiKeyStore.hasApprovedDirectClient, isFalse);
      await GifApiKeyStore.setDirectSearchConsent(false);
      expect(GifApiKeyStore.hasSearchProvider, isFalse);
      expect(GifApiKeyStore.apiKey, isNull);
    },
  );
}

class _AppClient implements MatrixClient {
  @override
  final matrix.Client matrixClient;
  _AppClient(this.matrixClient);
  @override
  matrix.Client getMatrixClient() => matrixClient;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Database implements matrix.DatabaseApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AppRoom implements MatrixRoom {
  @override
  final matrix.Room matrixRoom;
  _AppRoom(this.matrixRoom);
  @override
  bool get isE2EE => false;
  @override
  final StreamController<void> onTimelineLoaded = StreamController.broadcast();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Client extends http.BaseClient {
  int calls = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    calls++;
    expect(request.url.host, 'api.klipy.com');
    expect(
      request.url.queryParameters['key'],
      'synthetic-runtime-only-key-284173',
    );
    return http.StreamedResponse(
      Stream.value(utf8.encode('{"results":[]}')),
      200,
    );
  }
}
