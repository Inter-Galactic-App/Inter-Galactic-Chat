import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/optional_gif_wire.dart';
import 'package:intergalactic/client/optional_services/optional_service_operation.dart';
import 'package:intergalactic/client/optional_services/optional_service_bounded_socket.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport_io.dart';

void main() {
  test(
    'media transport defers busy tiles and checks their guard before DNS',
    () async {
      final admission = OptionalServiceAdmission();
      final held = Completer<int>();
      final active = admission.runGifMedia<int>(
        'tiles',
        isCurrent: () => true,
        work: (_) => held.future,
      );
      var lookups = 0, staleCurrent = true, completed = false;
      final transport = OptionalServiceTransport.forTesting(
        admission: admission,
        resolver: (_) async {
          lookups++;
          throw StateError('synthetic DNS failure');
        },
        connector: (_, __) async => throw StateError('must not dial'),
      );
      final uri = Uri.parse('https://media1.giphy.com/media/A/preview.gif');
      final first = transport.gifGet(
        uri,
        account: 'tiles',
        isCurrent: () => true,
        policy: GifHttpPolicy.giphyMedia,
      )..then((_) => completed = true);
      final stale = transport.gifGet(
        uri,
        account: 'tiles',
        isCurrent: () => staleCurrent,
        policy: GifHttpPolicy.giphyMedia,
      );
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);
      expect(lookups, 0);
      expect(admission.pendingGifMediaCount, 2);
      staleCurrent = false;
      held.complete(1);
      await active.result;
      expect(await first, isNull);
      expect(await stale, isNull);
      await admission.whenDrained;
      expect(lookups, 1);
      expect(admission.activeCount, 0);
      expect(admission.pendingGifMediaCount, 0);
    },
  );
  test(
    'destroyed flushed sink is closed and held closure retains admission',
    () async {
      final admission = OptionalServiceAdmission();
      final raw = _SyntheticFlushedSocket();
      final entered = Completer<void>();
      final work = admission.runGifMedia<int>(
        'sink-close',
        isCurrent: () => true,
        work: (op) async {
          final socket = OptionalServiceBoundedSocket(raw, op);
          socket.destroy();
          entered.complete();
          await socket.gifSettled;
          return 1;
        },
      );
      try {
        await entered.future;
        await Future<void>.delayed(Duration.zero);
        expect(raw.destroyed, isTrue);
        expect(raw.closeCalls, 1);
        expect(admission.activeCount, 1);
        admission.cancelAccount('sink-close');
        expect(await work.result, isNull);
        expect(admission.activeCount, 1);
        expect(
          admission
              .runGifApi<int>(
                'sink-close',
                isCurrent: () => true,
                work: (_) async => 2,
              )
              .busy,
          isTrue,
        );
      } finally {
        raw.finishClose();
        await admission.whenDrained;
        admission.shutdown();
      }
      expect(admission.activeCount, 0);
    },
  );
  final providerUri = Uri.https('api.giphy.com', '/v1/gifs/AbC123', {
    'api_key': 'SYNTHETIC_PUBLIC_KEY',
  });
  test('inactive transport and wrong fixed origin perform no lookup', () async {
    expect(
      await OptionalServiceTransport().gifGet(
        providerUri,
        account: 'synthetic',
        isCurrent: () => true,
        policy: GifHttpPolicy.giphyApi,
      ),
      isNull,
    );
    var lookups = 0;
    final admission = OptionalServiceAdmission();
    final transport = OptionalServiceTransport.forTesting(
      admission: admission,
      resolver: (_) async {
        lookups++;
        return [InternetAddress('8.8.8.8')];
      },
      connector: (_, __) async => throw StateError('Must not dial'),
    );
    expect(
      await transport.gifGet(
        Uri.parse('https://evil.example/v1/gifs/AbC123?api_key=x'),
        account: 'synthetic',
        isCurrent: () => true,
        policy: GifHttpPolicy.giphyApi,
      ),
      isNull,
    );
    expect(lookups, 0);
    expect(admission.activeCount, 0);
  });
  test(
    'GET cannot select relay POST and POST cannot select a provider or invalid body',
    () async {
      var lookups = 0;
      final admission = OptionalServiceAdmission();
      final transport = OptionalServiceTransport.forTesting(
        admission: admission,
        resolver: (_) async {
          lookups++;
          return [InternetAddress('8.8.8.8')];
        },
        connector: (_, __) async => throw StateError('Must not dial'),
      );
      final endpoint = Uri.parse('https://relay.example/ig/v2/search');
      final relay = GifHttpPolicy.relayV2(endpoint);
      final body = utf8.encode(
        '{"version":2,"query":"hello","limit":24,"cursor":null}',
      );
      expect(
        await transport.gifGet(
          endpoint,
          account: 'a',
          isCurrent: () => true,
          policy: relay,
        ),
        isNull,
      );
      expect(
        await transport.gifPost(
          providerUri,
          account: 'a',
          isCurrent: () => true,
          policy: GifHttpPolicy.giphyApi,
          body: body,
        ),
        isNull,
      );
      expect(
        await transport.gifPost(
          endpoint,
          account: 'a',
          isCurrent: () => true,
          policy: relay,
          body: utf8.encode('{"version":2,"key":"synthetic"}'),
        ),
        isNull,
      );
      expect(lookups, 0);
    },
  );
  test(
    'versioned relay POST holds cancelled DNS in the same admission pool',
    () async {
      final lookup = Completer<List<InternetAddress>>();
      final entered = Completer<void>();
      final admission = OptionalServiceAdmission();
      var current = true, dials = 0;
      final transport = OptionalServiceTransport.forTesting(
        admission: admission,
        resolver: (_) {
          entered.complete();
          return lookup.future;
        },
        connector: (_, __) async {
          dials++;
          throw StateError('Must not dial');
        },
      );
      final endpoint = Uri.parse('https://relay.example/ig/v2/search');
      final pending = transport.gifPost(
        endpoint,
        account: 'a',
        isCurrent: () => current,
        policy: GifHttpPolicy.relayV2(endpoint),
        body: utf8.encode(
          '{"version":2,"query":"hello","limit":24,"cursor":null}',
        ),
      );
      await entered.future;
      current = false;
      admission.cancelAccount('a');
      expect(await pending, isNull);
      expect(admission.activeCount, 1);
      lookup.complete([InternetAddress('8.8.8.8')]);
      await admission.whenDrained;
      expect(dials, 0);
      expect(admission.activeCount, 0);
    },
  );
  test(
    'held DNS cancellation retains admission and rejects A-B-A continuation',
    () async {
      final admission = OptionalServiceAdmission();
      final lookup = Completer<List<InternetAddress>>();
      final entered = Completer<void>();
      var generation = 1, dials = 0;
      final captured = generation;
      final transport = OptionalServiceTransport.forTesting(
        admission: admission,
        resolver: (_) {
          entered.complete();
          return lookup.future;
        },
        connector: (_, __) async {
          dials++;
          throw StateError('Must not dial');
        },
      );
      final pending = transport.gifGet(
        providerUri,
        account: 'a',
        isCurrent: () => generation == captured,
        policy: GifHttpPolicy.giphyApi,
      );
      await entered.future;
      generation++;
      admission.cancelAccount('a');
      expect(await pending, isNull);
      expect(admission.activeCount, 1);
      var replacementStarted = false;
      final replacement = admission.runGifMedia<int>(
        'a',
        isCurrent: () => true,
        work: (_) async {
          replacementStarted = true;
          return 1;
        },
      );
      expect(replacement.busy, isTrue);
      expect(await replacement.result, isNull);
      generation++;
      lookup.complete([InternetAddress('8.8.8.8')]);
      await admission.whenDrained;
      expect(dials, 0);
      expect(replacementStarted, isFalse);
      expect(admission.activeCount, 0);
    },
  );
  test(
    'every original DNS answer must be public before numeric connect',
    () async {
      var dials = 0;
      final admission = OptionalServiceAdmission();
      final transport = OptionalServiceTransport.forTesting(
        admission: admission,
        resolver: (_) async => [
          InternetAddress('8.8.8.8'),
          InternetAddress('127.0.0.1'),
        ],
        connector: (_, __) async {
          dials++;
          throw StateError('Must not dial');
        },
      );
      expect(
        await transport.gifGet(
          providerUri,
          account: 'a',
          isCurrent: () => true,
          policy: GifHttpPolicy.giphyApi,
        ),
        isNull,
      );
      await admission.whenDrained;
      expect(dials, 0);
    },
  );
  test(
    'media admission shares account/global pool and its ceiling is twenty seconds',
    () async {
      final admission = OptionalServiceAdmission();
      final held = Completer<int>();
      final entered = Completer<void>();
      final media = admission.runGifMedia<int>(
        'a',
        isCurrent: () => true,
        work: (op) {
          expect(op.budget, const Duration(seconds: 20));
          entered.complete();
          return held.future;
        },
      );
      await entered.future;
      final api = admission.runGifApi<int>(
        'a',
        isCurrent: () => true,
        work: (_) async => 1,
      );
      expect(api.busy, isTrue);
      expect(await api.result, isNull);
      admission.cancelAccount('a');
      expect(await media.result, isNull);
      expect(admission.activeCount, 1);
      held.complete(1);
      await admission.whenDrained;
      expect(admission.activeCount, 0);
    },
  );
  test(
    'compiled GET guard forwards only a complete credential-bounded request',
    () {
      final request = OptionalGifRequestGuard.get(providerUri);
      final target = '${providerUri.path}?${providerUri.query}';
      final headers =
          'GET $target HTTP/1.1\r\nHost: api.giphy.com\r\nAccept-Encoding: identity\r\nConnection: close\r\n\r\n';
      final bytes = ascii.encode(headers);
      for (final byte in bytes) {
        request.add([byte]);
      }
      expect(request.isComplete, isTrue);
      request.finish();
      for (final forbidden in [
        'Cookie: a=b',
        'Authorization: Bearer synthetic',
        'Referer: https://elsewhere.example/',
        'User-Agent: inherited',
      ]) {
        expect(
          () => OptionalGifRequestGuard.get(providerUri).add(
            ascii.encode(
              headers.replaceFirst(
                'Connection: close\r\n',
                'Connection: close\r\n$forbidden\r\n',
              ),
            ),
          ),
          throwsFormatException,
        );
      }
      expect(
        () => OptionalGifRequestGuard.get(
          providerUri,
        ).add(ascii.encode(headers.replaceFirst('GET ', 'POST '))),
        throwsFormatException,
      );
    },
  );
  test(
    'parameterized raw media bound permits GIF bytes but rejects one-byte overflow',
    () {
      OptionalGifResponseGuard guard() => OptionalGifResponseGuard(
        successBodyLimit: 3000000,
        errorBodyLimit: 8192,
        successMime: 'image/gif',
      );
      final accepted = guard();
      accepted.add(
        ascii.encode(
          'HTTP/1.1 200 OK\r\nContent-Type: image/gif\r\nContent-Length: 3000000\r\n\r\n',
        ),
      );
      for (var offset = 0; offset < 3000000; offset += 1000) {
        accepted.add(List.filled(1000, 0));
      }
      accepted.finish();
      expect(accepted.bodyBytes, 3000000);
      expect(
        () => guard().add(
          ascii.encode(
            'HTTP/1.1 200 OK\r\nContent-Type: image/gif\r\nContent-Length: 3000001\r\n\r\n',
          ),
        ),
        throwsFormatException,
      );
      expect(
        () => guard().add(
          ascii.encode(
            'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 0\r\n\r\n',
          ),
        ),
        throwsFormatException,
      );
      expect(
        () => guard().add(
          ascii.encode('HTTP/1.1 429 Busy\r\nContent-Length: 8193\r\n\r\n'),
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'relay share method refusal and held DNS preserve actual admission',
    () async {
      final lookup = Completer<List<InternetAddress>>();
      final entered = Completer<void>();
      final admission = OptionalServiceAdmission();
      var lookups = 0, dials = 0, current = true;
      final transport = OptionalServiceTransport.forTesting(
        admission: admission,
        resolver: (_) {
          lookups++;
          entered.complete();
          return lookup.future;
        },
        connector: (_, __) async {
          dials++;
          throw StateError('Must not dial');
        },
      );
      final search = Uri.parse('https://relay.example/search');
      final reporting = Uri.parse('https://relay.example/report');
      final policy = GifHttpPolicy.relayShare(
        searchEndpoint: search,
        reportingEndpoint: reporting,
      );
      final body = utf8.encode(
        '{"version":1,"report_id":"abcdefghijklmnopqrstuv","id":"gif-id","query":"hello"}',
      );
      expect(
        await transport.gifGet(
          reporting,
          account: 'share',
          isCurrent: () => current,
          policy: policy,
        ),
        isNull,
      );
      expect(
        await transport.gifPost(
          search,
          account: 'share',
          isCurrent: () => current,
          policy: policy,
          body: body,
        ),
        isNull,
      );
      expect(
        await transport.gifPost(
          reporting,
          account: 'share',
          isCurrent: () => current,
          policy: policy,
          body: utf8.encode('{"version":1,"key":"synthetic"}'),
        ),
        isNull,
      );
      expect(lookups, 0);
      final pending = transport.gifPost(
        reporting,
        account: 'share',
        isCurrent: () => current,
        policy: policy,
        body: body,
      );
      await entered.future;
      current = false;
      admission.cancelAccount('share');
      expect(await pending, isNull);
      expect(admission.activeCount, 1);
      lookup.complete([InternetAddress('8.8.8.8')]);
      await admission.whenDrained;
      expect(dials, 0);
      expect(lookups, 1);
      expect(admission.activeCount, 0);
    },
  );
  test('GET and response parameterization preserve prior POST/JSON defaults', () {
    final response = OptionalGifResponseGuard();
    response.add(
      ascii.encode(
        'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}',
      ),
    );
    response.finish();
    expect(response.bodyBytes, 2);
    expect(
      () => OptionalGifResponseGuard().add(
        ascii.encode(
          'HTTP/1.1 200 OK\r\nContent-Type: image/gif\r\nContent-Length: 0\r\n\r\n',
        ),
      ),
      throwsFormatException,
    );
    final analytics = OptionalGifResponseGuard(
      successBodyLimit: 1024,
      errorBodyLimit: 1024,
      successMime: null,
    );
    analytics.add(ascii.encode('HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n'));
    analytics.finish();
  });
}

/// Models the installed SDK's flushed IOSink: destroy alone never completes
/// done; an explicit close plus actual close settlement is required.
class _SyntheticFlushedSocket extends Stream<Uint8List>
    implements SecureSocket {
  final _closed = Completer<void>();
  var destroyed = false;
  var closeCalls = 0;
  void finishClose() {
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  void destroy() {
    destroyed = true;
  }

  @override
  Future<dynamic> close() {
    closeCalls++;
    return _closed.future;
  }

  @override
  Future<dynamic> get done => _closed.future;
  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => const Stream<Uint8List>.empty().listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Synthetic socket member');
}
