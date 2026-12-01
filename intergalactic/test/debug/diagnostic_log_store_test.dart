import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/debug/diagnostic_log_store.dart';
import 'package:path/path.dart' as path;

void main() {
  test(
    'captures the guarded run before the restart writes and prunes logs',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'ig_pre_restart_test_',
      );
      addTearDown(() => temp.delete(recursive: true));
      final older = DiagnosticLogStore();
      await older.initialize(directoryPath: temp.path);
      await older.append('older unrelated process\n', flush: true);
      final previous = DiagnosticLogStore();
      await previous.initialize(directoryPath: temp.path);
      final guardAt = DateTime.now().toUtc();
      await previous.append('native audio capture started\n', flush: true);
      await previous.append('last streaming breadcrumb\n', flush: true);

      final restarted = DiagnosticLogStore();
      await restarted.initialize(
        directoryPath: temp.path,
        pendingCrashAt: guardAt,
        maxTotalBytes: 1,
      );
      await restarted.append('new launch DNS warning\n', flush: true);

      expect(restarted.preRestartLog, contains('last streaming breadcrumb'));
      expect(
        restarted.preRestartLog,
        isNot(contains('older unrelated process')),
      );
      expect(
        restarted.preRestartLog,
        isNot(contains('new launch DNS warning')),
      );
      expect(previous.preRestartLog, isEmpty);
      await restarted.clear();
      expect(restarted.preRestartLog, isEmpty);
    },
  );

  test('skips a newer run than the stored crash marker', () async {
    final temp = await Directory.systemTemp.createTemp('ig_stale_crash_test_');
    addTearDown(() => temp.delete(recursive: true));
    final store = DiagnosticLogStore();
    await store.initialize(directoryPath: temp.path);
    await store.append('intervening launch\n', flush: true);
    final restarted = DiagnosticLogStore();
    await restarted.initialize(
      directoryPath: temp.path,
      pendingCrashAt: DateTime.utc(2000),
    );
    expect(restarted.preRestartLog, isEmpty);
  });

  test(
    'fails closed when the restart log tail has no startup header',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'ig_crash_tail_limit_',
      );
      addTearDown(() => temp.delete(recursive: true));
      final previous = DiagnosticLogStore();
      await previous.initialize(directoryPath: temp.path);
      final guardAt = DateTime.now().toUtc();
      await previous.append('earlier line\n${'x' * (60 * 1024)}\nlast line\n');
      final restarted = DiagnosticLogStore();
      await restarted.initialize(
        directoryPath: temp.path,
        pendingCrashAt: guardAt,
      );
      expect(restarted.preRestartLog, isEmpty);
    },
  );

  test(
    'fails closed when a newer startup header is outside the tail budget',
    () async {
      final temp = await Directory.systemTemp.createTemp(
        'ig_crash_tail_missing_header_',
      );
      addTearDown(() => temp.delete(recursive: true));
      final logFile = File(path.join(temp.path, 'intergalactic-retained.log'));
      await logFile.writeAsString(
        '--- Inter Galactic diagnostic log started '
        '${DateTime.utc(2030).toIso8601String()} ---\n'
        '${'x' * (49 * 1024)}\n'
        'newer run breadcrumb\n',
        flush: true,
      );

      final restarted = DiagnosticLogStore();
      await restarted.initialize(
        directoryPath: temp.path,
        pendingCrashAt: DateTime.utc(2000),
      );

      expect(restarted.preRestartLog, isEmpty);
    },
  );

  test('writes and reads recent diagnostic log text', () async {
    final temp = await Directory.systemTemp.createTemp('ig_logs_test_');
    addTearDown(() async {
      if (await temp.exists()) {
        await temp.delete(recursive: true);
      }
    });

    final store = DiagnosticLogStore();
    await store.initialize(directoryPath: temp.path);
    await store.append('warning line\n', flush: true);

    final recent = await store.recentText();
    expect(recent, contains('warning line'));
  });

  test('rotates logs and keeps only the configured log files', () async {
    final temp = await Directory.systemTemp.createTemp('ig_logs_rotate_test_');
    addTearDown(() async {
      if (await temp.exists()) {
        await temp.delete(recursive: true);
      }
    });

    final store = DiagnosticLogStore();
    await store.initialize(
      directoryPath: temp.path,
      maxFileBytes: 120,
      maxFiles: 3,
      maxTotalBytes: 1024,
    );

    final payload = List.filled(80, 'x').join();
    for (var i = 0; i < 12; i++) {
      await store.append('line-$i $payload\n', flush: true);
    }

    final logFiles = temp
        .listSync()
        .whereType<File>()
        .where((file) => path.basename(file.path).startsWith('intergalactic-'))
        .toList();

    expect(logFiles.length, lessThanOrEqualTo(3));
    expect(await store.recentText(), contains('line-11'));
  });

  test('clear removes only diagnostic log files', () async {
    final temp = await Directory.systemTemp.createTemp('ig_logs_clear_test_');
    addTearDown(() async {
      if (await temp.exists()) {
        await temp.delete(recursive: true);
      }
    });

    final sentinel = File(path.join(temp.path, 'keep.txt'));
    await sentinel.writeAsString('do not delete');

    final store = DiagnosticLogStore();
    await store.initialize(directoryPath: temp.path);
    await store.append('clear me\n', flush: true);
    await store.clear();

    expect(await sentinel.exists(), isTrue);
    final remainingLogs = temp.listSync().whereType<File>().where(
      (file) => path.basename(file.path).startsWith('intergalactic-'),
    );
    expect(remainingLogs, isEmpty);
  });
}
