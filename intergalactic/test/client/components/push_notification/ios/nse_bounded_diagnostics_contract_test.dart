import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final sourceFile = [
    File('ios/InterGalactic Notification Extension/NotificationService.swift'),
    File(
      'intergalactic/ios/InterGalactic Notification Extension/NotificationService.swift',
    ),
  ].firstWhere((file) => file.existsSync());
  final source = sourceFile.readAsStringSync();

  test('event fetch count is bridged only in Developer Mode', () {
    expect(
      source,
      contains(
        'if rendering.developerMode { eventFetchAttempts = fetch.eventAttempts }',
      ),
    );
    expect(source, contains('eventAttempts += 1\n    task.resume()'));
    expect(source, contains('attempts=\\(fetchAttempts, privacy: .public)'));
  });

  test('unsupported-event family is a Developer Mode closed set', () {
    expect(
      source,
      contains(
        'rendering.developerMode\n          ? NSERender.unsupportedFamily(type: effectiveType)\n          : "unsupported_type"',
      ),
    );
    final family = source.substring(
      source.indexOf('static func unsupportedFamily(type:'),
      source.indexOf('/// The text presentation of a message'),
    );
    expect(
      family,
      contains('default: return type.hasPrefix("m.call.") ? "call" : "other"'),
    );
    expect(family, isNot(contains('logger.')));
  });

  test('backup prerequisite diagnostics remain behind Developer Mode', () {
    final decrypt = source.substring(
      source.indexOf(
        'guard developerMode else {\n      return .failure(NSEFailure(reason: "session_missing"',
      ),
      source.indexOf('defer { wipe(&privateKey) }'),
    );
    expect(decrypt, contains('backup_event_oversize'));
    expect(decrypt, contains('backup_version_unavailable'));
    expect(decrypt, contains('backup_key_unavailable'));
  });

  test(
    'critical SQLite reads preserve the failing phase and extended code',
    () {
      final database = source.substring(
        source.indexOf('final class NSEDatabase'),
        source.indexOf('// MARK: - Fetch (C4, C5)'),
      );
      expect(database, contains('private func queryChecked('));
      expect(database, contains('db_prepare_\\(Self.classify(extended))'));
      expect(database, contains('db_bind_\\(Self.classify(extended))'));
      expect(database, contains('db_step_\\(Self.classify(extended))'));
      expect(
        database,
        contains('if extended == 776 { return "readonly_rollback" }'),
      );
      expect(database, contains('return .success(rows.first?.first ?? nil)'));
    },
  );

  test('account SQL failure is distinct from a missing account row', () {
    final pipeline = source.substring(
      source.indexOf('final class NSEPipeline'),
      source.indexOf('// MARK: - Payload (C4)'),
    );
    expect(
      pipeline,
      contains(
        'case .failure(let failure):\n      return .generic(stage: "db_account", reason: failure.reason, code: failure.code)',
      ),
    );
    expect(
      pipeline,
      contains(
        'return .generic(stage: "db_account", reason: "missing", code: 0)',
      ),
    );
  });

  test('backup key absence is distinct from malformed and ambiguous rows', () {
    final database = source.substring(
      source.indexOf('func backupPrivateKey()'),
      source.indexOf('func memberDisplayName('),
    );
    expect(
      database,
      contains('if firstStep == SQLITE_DONE { return .success(nil) }'),
    );
    expect(
      database,
      contains('NSEFailure(reason: "backup_key_malformed", code: 0)'),
    );
    expect(
      database,
      contains('NSEFailure(reason: "backup_key_ambiguous", code: 0)'),
    );
  });
}
