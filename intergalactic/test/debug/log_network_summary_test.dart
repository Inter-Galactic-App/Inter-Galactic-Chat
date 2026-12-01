import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:intergalactic/client/matrix/matrix_user_agent_http_client.dart';
import 'package:intergalactic/debug/log.dart';
import 'package:intergalactic/debug/transient_network_log_summarizer.dart';

void main() {
  setUp(() {
    Log.resetNetworkCallbackSummariesForTesting();
    Log.log.clear();
  });
  tearDown(Log.resetNetworkCallbackSummariesForTesting);

  test('unlabelled endpoint classes retain distinct samples', () async {
    for (final path in ['sync', 'keys/query', 'sync']) {
      await _observe(
        HttpException(
          'Connection closed before full header was received',
          uri: Uri.parse(
            'https://synthetic.example/_matrix/client/v3/$path?access_token=private-canary',
          ),
        ),
      );
    }
    final samples = Log.log
        .where((e) => e.source == 'zone-network-callback')
        .toList();
    expect(samples, hasLength(2));
    expect(samples.map((e) => e.count), [2, 1]);
    expect(samples[0].content, contains('request_path=sync'));
    expect(samples[1].content, contains('request_path=keys'));
  });

  test(
    'callback burst stays bounded despite interleaved unrelated logs',
    () async {
      Log.log.clear();
      final error = SocketException(
        "Failed host lookup: 'synthetic.example'",
        osError: const OSError('NODATA', 11004),
      );
      final trace = StackTrace.fromString('synthetic original stack');
      for (var i = 0; i < 120; i++) {
        await runZoned(() async {
          try {
            await Future<void>.error(error, trace);
          } catch (actual, actualTrace) {
            expect(identical(actual, error), isTrue);
            expect(identical(actualTrace, trace), isTrue);
          }
        }, zoneSpecification: Log.spec);
        Log.add(LogEntry(LogType.info, 'unrelated event $i'));
      }
      expect(
        Log.log.where((entry) => entry.source == 'zone-network-callback'),
        hasLength(1),
      );
      expect(Log.log.first.count, 120);
      expect(await Log.recentText(), contains('zone-network-callback x120'));
    },
  );

  testWidgets(
    'quiet tail writes counts and the next window gets a new sample',
    (tester) async {
      final error = const SocketException(
        "Failed host lookup: 'private-canary'",
      );
      for (var i = 0; i < 4; i++) {
        await _observe(error);
      }
      expect(Log.log.single.count, 4);
      await tester.pump(const Duration(seconds: 59));
      expect(Log.log.where((e) => e.source == 'zone-network-summary'), isEmpty);
      await tester.pump(const Duration(seconds: 1));
      final summary = Log.log.singleWhere(
        (e) => e.source == 'zone-network-summary',
      );
      expect(summary.type, LogType.warning);
      expect(summary.content, contains('repeats=3'));
      expect(summary.content, contains('observation=error_introduction'));
      expect(summary.content, isNot(contains('private-canary')));
      await _observe(error);
      expect(
        Log.log.where((e) => e.source == 'zone-network-callback'),
        hasLength(2),
      );
      Log.resetNetworkCallbackSummariesForTesting();
    },
  );

  testWidgets('one sample does not produce an empty repeat summary', (
    tester,
  ) async {
    await _observe(const SocketException('Connection refused'));
    await tester.pump(const Duration(minutes: 1));
    expect(Log.log.where((e) => e.source == 'zone-network-summary'), isEmpty);
  });

  test(
    'platform DNS wording and changing hosts do not split the category',
    () async {
      for (final code in [11004, 8, -5]) {
        await _observe(
          SocketException(
            "Failed host lookup: 'private-host-$code.example'",
            osError: OSError('synthetic platform resolver wording', code),
          ),
        );
      }
      expect(
        Log.log.where((e) => e.source == 'zone-network-callback'),
        hasLength(1),
      );
      expect(Log.log.single.count, 3);
    },
  );

  testWidgets(
    'startup changes and private zone values do not create new buckets',
    (tester) async {
      Log.beginStartupTelemetry();
      Log.recordStartupPhase('first');
      final error = HttpException(
        'Connection closed before full header was received',
        uri: Uri.parse(
          'https://private-canary.example/path?access_token=secret-canary',
        ),
      );
      await _observe(error, operation: 'private-operation-one');
      Log.recordStartupPhase('second');
      await _observe(error, operation: 'private-operation-two');
      expect(Log.log.single.count, 2);
      await tester.pump(const Duration(minutes: 1));
      final summary = Log.log.singleWhere(
        (e) => e.source == 'zone-network-summary',
      );
      expect(summary.content, contains('operation=unknown'));
      expect(summary.content, contains('repeats=1'));
      expect(summary.content, isNot(contains('private')));
      expect(summary.content, isNot(contains('secret-canary')));
      expect(summary.content, isNot(contains('https://')));
      expect(summary.content, isNot(contains('startup_ms=')));
    },
  );

  test(
    'different error kinds and fixed operations retain their first samples',
    () async {
      await _observe(const SocketException('Connection refused'));
      await _observe(const SocketException('Connection timed out'));
      const error = SocketException(
        "Failed host lookup: 'matrix.ourgalaxy.space'",
      );
      await _observe(error, operation: Log.matrixHttpSyncOperation);
      await _observe(error, operation: Log.matrixHttpPresenceOperation);
      expect(
        Log.log.where((e) => e.source == 'zone-network-callback'),
        hasLength(4),
      );
    },
  );

  test(
    'handled optional requests still produce no callback sample or summary',
    () async {
      await runZoned(
        () => _observe(const SocketException("Failed host lookup: 'optional'")),
        zoneValues: {Log.handledOptionalNetworkRequestZoneKey: true},
      );
      expect(Log.log, isEmpty);
    },
  );

  testWidgets(
    'category overflow is bounded and counted without retaining new keys',
    (tester) async {
      var samples = 0;
      var countedRepeats = 0;
      final summaries = <String>[];
      final summarizer = TransientNetworkLogSummarizer(
        emitSummary: (key, count) => summaries.add('$key repeats=$count'),
      );
      for (var i = 0; i < 100; i++) {
        summarizer.record(
          'synthetic-category-$i',
          emitSample: () => samples++,
          countRepeat: () => countedRepeats++,
        );
      }
      expect(samples, TransientNetworkLogSummarizer.maxCategories + 1);
      expect(countedRepeats, 83);
      await tester.pump(const Duration(minutes: 1));
      expect(summaries, ['kind=overflow repeats=83']);
      summarizer.reset();
    },
  );

  testWidgets('clearing the log cancels stale tail summaries', (tester) async {
    const error = SocketException('Connection reset');
    await _observe(error);
    await _observe(error);
    await Log.clear();
    await tester.pump(const Duration(minutes: 1));
    expect(Log.log, isEmpty);
  });

  test(
    'terminal HTTP failures and uncaught errors bypass callback aggregation',
    () async {
      const error = SocketException("Failed host lookup: 'synthetic.example'");
      final trace = StackTrace.fromString('original terminal stack');
      final client = MatrixUserAgentHttpClient(_FailingClient(error, trace));
      for (final path in ['sync', 'keys/query']) {
        await runZoned(() async {
          try {
            await client.send(
              http.Request(
                'GET',
                Uri.parse(
                  'https://matrix.ourgalaxy.space/_matrix/client/v3/$path',
                ),
              ),
            );
            fail('the terminal error must still reach its consumer');
          } catch (actual, actualTrace) {
            expect(identical(actual, error), isTrue);
            expect(identical(actualTrace, trace), isTrue);
          }
        }, zoneSpecification: Log.spec);
      }
      client.close();
      expect(Log.log.where((e) => e.source == 'matrix-http'), hasLength(2));
      for (var i = 0; i < 2; i++) {
        runZoned(
          () => Completer<void>().completeError(error, trace),
          zoneSpecification: Log.spec,
        );
        await Future<void>.delayed(Duration.zero);
      }
      final uncaught = Log.log.where((e) => e.source == 'zone-uncaught-error');
      // The unchanged generic adjacent deduper may count consecutive copies.
      expect(uncaught.fold<int>(0, (n, e) => n + e.count), 2);
      for (final entry in uncaught.cast<LogEntryException>()) {
        expect(identical(entry.exception, error), isTrue);
        expect(identical(entry.trace, trace), isTrue);
      }
    },
  );
}

Future<void> _observe(Object error, {String? operation}) => runZoned(
  () async {
    final trace = StackTrace.fromString('synthetic callback stack');
    try {
      await Future<void>.error(error, trace);
    } catch (actual, actualTrace) {
      expect(identical(actual, error), isTrue);
      expect(identical(actualTrace, trace), isTrue);
    }
  },
  zoneValues: {Log.matrixNetworkOperationZoneKey: operation},
  zoneSpecification: Log.spec,
);

class _FailingClient extends http.BaseClient {
  _FailingClient(this.error, this.trace);
  final Object error;
  final StackTrace trace;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      Future<http.StreamedResponse>.error(error, trace);
}
