import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intergalactic/client/components/gif/klipy_native_observation.dart';
import 'package:intergalactic/client/components/gif/klipy_v2_client.dart';
import 'package:intergalactic/client/components/gif/klipy_message.dart';
import 'package:intergalactic/client/components/gif/klipy_media_loader.dart';
import 'package:intergalactic/client/components/gif/klipy_media_loader_stub.dart'
    as stub;

const canary = 'synthetic-private-native-canary-39217';
void request(
  KlipyNativeRequest token, {
  bool media = false,
  bool querySafe = true,
  bool cookie = false,
  bool referer = false,
  bool auth = false,
}) {
  token.request(
    expectedDestination: true,
    redirectsDisabled: true,
    cookiePresent: cookie,
    refererPresent: referer,
    authorizationPresent: auth,
    userAgentPresent: true,
    apiKeyQueryPresent: !media && querySafe,
    mediaQueryAbsent: media && querySafe,
  );
}

Map row(KlipyNativeObservation observation) =>
    (observation.snapshot()['rows'] as List).single as Map;
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'default observer is disabled and unsupported platform still refuses with optional hook',
    () async {
      expect(currentKlipyNativeObservation, isNull);
      final observation = KlipyNativeObservation();
      await expectLater(
        stub.fetchKlipyMedia(
          'https://static.klipy.com/public.gif',
          nativeObservation: observation,
        ),
        throwsA(isA<KlipyRefusal>()),
      );
      expect(observation.snapshot()['rows'], isEmpty);
    },
  );
  test(
    'real codec remains caller owned; frame decode and disposal settle observation',
    () async {
      final observation = KlipyNativeObservation(
        onChanged: () => throw StateError(canary),
      );
      final message = KlipyMessage.fromResult({
        'id': 'synthetic',
        'media_formats': {
          'gif': {
            'url': 'https://static.klipy.com/public.gif',
            'dims': [1, 1],
          },
        },
      }, format: 'gif');
      final loader = KlipyMediaLoader(
        nativeObservation: observation,
        fetch: (_) async => base64Decode(
          'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
        ),
      );
      final playback = await loader.load(message);
      expect(observation.liveCodecs, 1);
      expect(observation.decodeActive, 0);
      final frame = await playback.codec.getNextFrame();
      frame.image.dispose();
      playback.firstFrame.image.dispose();
      playback.codec.dispose();
      expect(observation.liveCodecs, 0);
      expect(observation.codecsCreated, 1);
      expect(observation.codecsDisposed, 1);
      expect(observation.maxFramePixels, 1);
      expect(observation.decodeStarted, observation.decodeCompleted);
      expect(observation.decodeFailed, 0);
    },
  );
  test(
    'ALL query policy never hides a bad request; forbidden header presence is ANY',
    () {
      for (final operation in [
        KlipyNativeOperation.media,
        KlipyNativeOperation.search,
      ]) {
        final obs = KlipyNativeObservation();
        for (final good in [false, true]) {
          final token = obs.begin(
            operation,
            KlipyNativeLayer.applicationRequest,
          )!;
          request(
            token,
            media: operation == KlipyNativeOperation.media,
            querySafe: good,
            cookie: !good,
            referer: !good,
            auth: !good,
          );
          token.response(200, setCookiePresent: !good);
          token.outcome(true);
          token.close();
        }
        final result = row(obs);
        expect(
          result[operation == KlipyNativeOperation.media
              ? 'mediaQueryAbsent'
              : 'apiKeyQueryPresent'],
          isFalse,
        );
        for (final name in [
          'cookiePresent',
          'refererPresent',
          'authorizationPresent',
          'setCookiePresent',
        ]) {
          expect(result[name], isTrue);
        }
      }
    },
  );
  test(
    'missing request observation and invalid metrics invalidate evidence, not business work',
    () {
      final obs = KlipyNativeObservation();
      obs.begin(KlipyNativeOperation.media, KlipyNativeLayer.nativeIo)!.close();
      expect(obs.overflow, isTrue);
      expect(obs.accepted, isFalse);
      final other = KlipyNativeObservation();
      final token = other.begin(
        KlipyNativeOperation.media,
        KlipyNativeLayer.nativeIo,
      )!;
      request(token, media: true);
      token.bytes(KlipyNativeObservation.maxCount + 1);
      token.close();
      expect(other.overflow, isTrue);
      expect(row(other)['bytes'], KlipyNativeObservation.maxCount);
    },
  );
  test('throwing observer callbacks and guarded failures never escape', () {
    final obs = KlipyNativeObservation(
      onChanged: () => throw StateError(canary),
    );
    final token = obs.begin(
      KlipyNativeOperation.media,
      KlipyNativeLayer.nativeIo,
    )!;
    request(token, media: true);
    token.response(200, setCookiePresent: false);
    token.outcome(true);
    token.close();
    expect(row(obs)['completed'], 1);
    obs.guard(() => throw StateError(canary));
    expect(obs.overflow, isTrue);
    expect(jsonEncode(obs.snapshot()), isNot(contains(canary)));
  });
  test(
    'all operations aggregate within row/byte bound and snapshot copies cannot inject values',
    () {
      final obs = KlipyNativeObservation();
      for (final op in KlipyNativeOperation.values) {
        for (final layer in KlipyNativeLayer.values) {
          for (var i = 0; i < 80; i++) {
            final token = obs.begin(op, layer)!;
            request(token, media: op == KlipyNativeOperation.media);
            token.response(200, setCookiePresent: false);
            token.bytes(3000000);
            token.outcome(true);
            token.close();
          }
        }
      }
      final snapshot = obs.snapshot();
      expect((snapshot['rows'] as List).length, lessThanOrEqualTo(16));
      expect(utf8.encode(jsonEncode(snapshot)).length, lessThanOrEqualTo(8192));
      (snapshot['rows'] as List).clear();
      expect((obs.snapshot()['rows'] as List).length, 8);
    },
  );
  test(
    'ownership settlement waits for client/decode/real codec disposal and seals once',
    () {
      final obs = KlipyNativeObservation();
      final result = Object(), selection = obs.selection(canary, canary);
      obs.bind(result, selection);
      obs.confirmSend(result);
      obs.startReport(selection, canary, canary);
      final token = obs.begin(
        KlipyNativeOperation.registerShare,
        KlipyNativeLayer.applicationRequest,
      )!;
      request(token);
      token.response(200, setCookiePresent: false);
      token.outcome(true);
      obs.beginDecode(10);
      obs.codecCreated(1, 1);
      obs.finishReport(result: true, list: true, transport: true);
      expect(obs.readyToSeal, isFalse);
      token.close();
      expect(obs.readyToSeal, isFalse);
      obs.endDecode(success: true, elapsedMs: 1);
      expect(obs.readyToSeal, isFalse);
      obs.codecDisposed();
      expect(obs.readyToSeal, isTrue);
      expect(obs.accepted, isTrue);
      final snapshot = obs.snapshot(seal: true);
      expect(jsonEncode(snapshot), isNot(contains(canary)));
      expect(
        obs.begin(KlipyNativeOperation.media, KlipyNativeLayer.nativeIo),
        isNull,
      );
    },
  );

  // Synthetic fixtures exercise correlation logic, NOT a real send/report proof.
  test(
    'HTTP report refusal remains rejected and closes the observed client',
    () async {
      final observation = KlipyNativeObservation();
      final clients = <_Client>[];
      await http.runWithClient(
        () async {
          final api = KlipyV2Client(
            credential: canary,
            nativeObservation: observation,
          );
          final item = (await api.search('synthetic-query')).items.single;
          observation.confirmSend(item);
          await expectLater(item.reportShare!(), throwsA(isA<KlipyRefusal>()));
        },
        () {
          final client = _Client(reportStatus: 403);
          clients.add(client);
          return client;
        },
      );
      expect(observation.accepted, isFalse);
      expect((observation.snapshot()['share'] as Map)['refusal'], 'transport');
      expect((observation.snapshot()['share'] as Map)['status'], 403);
      expect(clients.every((client) => client.closed), isTrue);
    },
  );
  for (final confirmed in [false, true]) {
    test(
      'synthetic native adapter/report binds to confirmed selection: $confirmed',
      () async {
        final obs = KlipyNativeObservation(
          onChanged: () => throw StateError(canary),
        );
        final clients = <_Client>[];
        await http.runWithClient(
          () async {
            final api = KlipyV2Client(
              credential: canary,
              nativeObservation: obs,
            );
            final item = (await api.search(
              'original private query',
            )).items.single;
            if (confirmed) obs.confirmSend(item);
            await item.reportShare!();
          },
          () {
            final c = _Client();
            clients.add(c);
            return c;
          },
        );
        final snapshot = obs.snapshot();
        expect((snapshot['share'] as Map)['accepted'], confirmed);
        expect((snapshot['share'] as Map)['status'], 200);
        expect(clients.length, 2);
        expect(clients.every((c) => c.closed), isTrue);
        final text = jsonEncode(snapshot);
        for (final secret in [
          canary,
          'original private query',
          'https:',
          'public-id',
        ]) {
          expect(text, isNot(contains(secret)));
        }
      },
    );
  }
  test(
    'wrong selection/query and HTTP/schema refusal are never accepted evidence',
    () async {
      final obs = KlipyNativeObservation();
      final result = Object(), selection = obs.selection(canary, 'original');
      obs.bind(result, selection);
      obs.confirmSend(result);
      obs.startReport(selection, 'different', 'different');
      final token = obs.begin(
        KlipyNativeOperation.registerShare,
        KlipyNativeLayer.applicationRequest,
      )!;
      request(token);
      token.response(200, setCookiePresent: false);
      token.outcome(true);
      token.close();
      obs.finishReport(result: true, list: true, transport: true);
      expect(obs.accepted, isFalse);
      expect((obs.snapshot()['share'] as Map)['refusal'], 'mismatch');
      for (final bad in [
        {'result': false, 'data': []},
        {'result': true, 'data': {}},
        {'error': canary},
      ]) {
        final observed = KlipyNativeObservation();
        await http.runWithClient(() async {
          final api = KlipyV2Client(
            credential: canary,
            nativeObservation: observed,
          );
          final item = (await api.featured()).items.single;
          observed.confirmSend(item);
          await expectLater(item.reportShare!(), throwsA(isA<KlipyRefusal>()));
        }, () => _Client(report: bad));
        expect(observed.accepted, isFalse);
        expect((observed.snapshot()['share'] as Map)['refusal'], 'schema');
      }
    },
  );
}

class _Client extends http.BaseClient {
  final Map<String, dynamic> report;
  final int reportStatus;
  bool closed = false;
  _Client({
    this.report = const {'result': true, 'data': []},
    this.reportStatus = 200,
  });
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode(
              request.url.path == '/v2/registershare'
                  ? report
                  : {
                      'results': [
                        {
                          'id': 'public-id',
                          'media_formats': {
                            'gif': {
                              'url': 'https://static.klipy.com/public.gif',
                              'dims': [1, 1],
                            },
                          },
                        },
                      ],
                    },
            ),
          ),
        ),
        request.url.path == '/v2/registershare' ? reportStatus : 200,
      );
  @override
  void close() {
    closed = true;
  }
}
