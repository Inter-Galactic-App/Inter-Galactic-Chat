import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../scripts/klipy_client_build.dart';
import '../../scripts/build_klipy_client.dart';
import '../../lib/config/klipy_client_contract.dart';
import '../config/klipy_build_client_test.dart' as fixture;

class Stage implements KlipyStagedAsset {
  bool closed = false;
  List<int>? retained;
  int verifies = 0;
  @override
  void close() {
    closed = true;
  }

  @override
  void verify() {
    verifies++;
  }

  @override
  void retain(List<int> pids) {
    retained = List.of(pids);
  }
}

class Files implements KlipyBuildFiles {
  bool approved = true, stale = false, outputBad = false;
  int policyReads = 0, stages = 0, outputs = 0;
  final asset = Stage();
  @override
  void prepareOutput(String p, String c) {}
  @override
  void guard() {
    if (stale) throw const KlipyBuildRefusal('stale');
  }

  @override
  List<int> policy() {
    policyReads++;
    return fixture.bytes(fixture.policy(approved: approved));
  }

  @override
  KlipyStagedAsset stage(String inputPath, String channel) {
    stages++;
    return asset;
  }

  @override
  Future<void> verifyOutput(String p, String c, bool e, DateTime t) async {
    outputs++;
    if (outputBad) throw const KlipyBuildRefusal('output');
  }
}

KlipyBuildRequest request({
  bool enabled = true,
  String target = 'windows',
  Map<String, String> env = const {},
}) => KlipyBuildRequest(
  platform: target,
  channel: 'debug',
  options: {
    '--enable_klipy_client': '$enabled',
    '--klipy_client_policy_id': 'ig.klipy.windows-client.v1',
    '--klipy_client_config_file': 'synthetic.json',
  },
  environment: env,
);
void main() {
  test(
    'build-stage budget is explicit, bounded and not a Flutter argument',
    () {
      expect(klipyBuildStageBudget({}), const Duration(minutes: 30));
      for (final minutes in ['1', '90', '240']) {
        final options = parseKlipyOptions([
          '--platform=windows',
          '--build_mode=debug',
          '--build_stage_timeout_minutes=$minutes',
        ]);
        expect(
          klipyBuildStageBudget(options),
          Duration(minutes: int.parse(minutes)),
        );
        expect(
          debugFlutterArguments(options).join(' '),
          isNot(contains('timeout')),
        );
      }
      for (final invalid in [
        '0',
        '241',
        '-1',
        '1.5',
        'unlimited',
        '999999',
        '',
      ]) {
        expect(
          () =>
              klipyBuildStageBudget({'--build_stage_timeout_minutes': invalid}),
          throwsA(
            isA<KlipyBuildRefusal>().having(
              (e) => e.code,
              'code',
              'stage-budget',
            ),
          ),
        );
      }
    },
  );
  test(
    'retained native residue records unconfirmed child roots and refuses reuse',
    skip: !Platform.isWindows,
    () async {
      final root = Directory.systemTemp.createTempSync('ig-klipy-retain-');
      final config = Directory('${root.path}/assets/config')
        ..createSync(recursive: true);
      File(
        '${config.path}/klipy_client.policy.json',
      ).writeAsStringSync(jsonEncode(fixture.policy()));
      final input = File('${root.path}/synthetic.json')
        ..writeAsStringSync(
          jsonEncode({
            'schema': 'intergalactic.klipyClientInput/1',
            'policyId': 'ig.klipy.windows-client.v1',
            'classification': 'distributable-client',
            'key': 'SYNTHETIC-NOT-A-CREDENTIAL',
          }),
        );
      final req = KlipyBuildRequest(
        platform: 'windows',
        channel: 'debug',
        options: {
          '--enable_klipy_client': 'true',
          '--klipy_client_policy_id': 'ig.klipy.windows-client.v1',
          '--klipy_client_config_file': input.path,
        },
        environment: {},
      );
      try {
        await expectLater(
          runKlipyBuild(
            request: req,
            arguments: ['build', 'windows'],
            files: LocalKlipyBuildFiles(root),
            child: (a, e, d) async => throw KlipyChildIncomplete([2147483000]),
          ),
          throwsA(isA<KlipyChildIncomplete>()),
        );
        expect(
          File('${config.path}/klipy_client.build.json').existsSync(),
          true,
        );
        final claim =
            jsonDecode(
                  File(
                    '${root.path}/build/klipy-client.claim.json',
                  ).readAsStringSync(),
                )
                as Map;
        expect(claim['cleanupIncomplete'], true);
        expect(claim['knownChildPids'], [2147483000]);
        expect(
          LocalKlipyBuildFiles(root).guard,
          throwsA(isA<KlipyBuildRefusal>()),
        );
      } finally {
        disposeFixture(root);
      }
    },
  );
  test(
    'current output can keep old native timestamps; previous output is preserved',
    () async {
      final root = Directory.systemTemp.createTempSync('ig-klipy-incremental-');
      final bundle = Directory('${root.path}/build/windows/x64/runner/Debug')
        ..createSync(recursive: true);
      final runner = File('${bundle.path}/InterGalactic.exe')
        ..writeAsStringSync('prior native fixture');
      final old = DateTime.utc(2000);
      runner.setLastModifiedSync(old);
      final files = LocalKlipyBuildFiles(root);
      try {
        files.guard();
        files.prepareOutput('windows', 'debug');
        expect(runner.existsSync(), false);
        final prior = Directory(
          '${root.path}/build/klipy-prior',
        ).listSync().whereType<Directory>().single;
        expect(
          File('${prior.path}/previous/InterGalactic.exe').readAsStringSync(),
          'prior native fixture',
        );
        await expectLater(
          files.verifyOutput('windows', 'debug', false, DateTime.now()),
          throwsA(isA<KlipyBuildRefusal>()),
        );
        bundle.createSync(recursive: true);
        runner.writeAsStringSync('current native fixture');
        runner.setLastModifiedSync(old);
        await files.verifyOutput('windows', 'debug', false, DateTime.now());
      } finally {
        disposeFixture(root);
      }
    },
  );
  test(
    'native malformed input cleanup removes claim but preserves operator file',
    skip: !Platform.isWindows,
    () {
      final root = Directory.systemTemp.createTempSync('ig-klipy-stage-fail-');
      Directory('${root.path}/assets/config').createSync(recursive: true);
      final input = File('${root.path}/synthetic.json')
        ..writeAsStringSync('not valid json');
      try {
        expect(
          () => LocalKlipyBuildFiles(root).stage(input.path, 'debug'),
          throwsA(isA<KlipyBuildRefusal>()),
        );
        expect(input.readAsStringSync(), 'not valid json');
        expect(
          File('${root.path}/build/klipy-client.claim.json').existsSync(),
          false,
        );
        expect(
          File(
            '${root.path}/assets/config/klipy_client.build.json',
          ).existsSync(),
          false,
        );
      } finally {
        disposeFixture(root);
      }
    },
  );
  test(
    'synthetic Windows output stages exact payload with key-free metadata and fences reuse',
    skip: !Platform.isWindows,
    () async {
      final root = Directory.systemTemp.createTempSync('ig-klipy-output-');
      final source = File('${root.path}/assets/config/klipy_client.build.json');
      source.parent.createSync(recursive: true);
      source.writeAsStringSync(jsonEncode(fixture.payload()));
      final files = LocalKlipyBuildFiles(root, sourceRevision: 'abcdef123456');
      files.prepareOutput('windows', 'debug');
      final bundle = Directory('${root.path}/build/windows/x64/runner/Debug')
        ..createSync(recursive: true);
      final runner = File('${bundle.path}/InterGalactic.exe')
        ..writeAsStringSync('synthetic fixture - not executable');
      final leaf = File(
        '${bundle.path}/data/flutter_assets/assets/config/klipy_client.build.json',
      );
      leaf.parent.createSync(recursive: true);
      leaf.writeAsStringSync(source.readAsStringSync());
      try {
        await files.verifyOutput(
          'windows',
          'debug',
          true,
          DateTime.fromMillisecondsSinceEpoch(0),
        );
        final stages = Directory(
          '${root.path}/build/klipy-provisioned',
        ).listSync().whereType<Directory>().toList();
        expect(stages.length, 1);
        final metadata = File(
          '${stages.single.path}/klipy-provisioning.json',
        ).readAsStringSync();
        expect(metadata, contains('"embedded":true'));
        expect(metadata, isNot(contains('SYNTHETIC-NOT-A-CREDENTIAL')));
        expect(
          File('${stages.single.path}/InterGalactic.exe').readAsStringSync(),
          runner.readAsStringSync(),
        );
        source.deleteSync();
        leaf.deleteSync();
        // Even with the source and bundle leaf gone, marked provisioned output
        // cannot be mistaken for the next ordinary result.
        expect(files.guard, throwsA(isA<KlipyBuildRefusal>()));
      } finally {
        disposeFixture(root);
      }
    },
  );
  test(
    'synthetic Windows mismatched bundle cannot be accepted',
    skip: !Platform.isWindows,
    () async {
      final root = Directory.systemTemp.createTempSync('ig-klipy-mismatch-');
      final source = File('${root.path}/assets/config/klipy_client.build.json');
      source.parent.createSync(recursive: true);
      source.writeAsStringSync(jsonEncode(fixture.payload()));
      final files = LocalKlipyBuildFiles(root);
      try {
        files.prepareOutput('windows', 'debug');
        final bundle = Directory('${root.path}/build/windows/x64/runner/Debug')
          ..createSync(recursive: true);
        File(
          '${bundle.path}/InterGalactic.exe',
        ).writeAsStringSync('not executable');
        final leaf = File(
          '${bundle.path}/data/flutter_assets/assets/config/klipy_client.build.json',
        );
        leaf.parent.createSync(recursive: true);
        leaf.writeAsStringSync(
          jsonEncode({...fixture.payload(), 'key': 'OTHER-SYNTHETIC'}),
        );
        await expectLater(
          files.verifyOutput(
            'windows',
            'debug',
            true,
            DateTime.fromMillisecondsSinceEpoch(0),
          ),
          throwsA(
            isA<KlipyBuildRefusal>().having(
              (e) => e.code,
              'code',
              'output-inventory',
            ),
          ),
        );
      } finally {
        disposeFixture(root);
      }
    },
  );
  test(
    'native synthetic stage pins input/payload and removes only owned asset',
    skip: !Platform.isWindows,
    () {
      final root = Directory.systemTemp.createTempSync('ig-klipy-stage-');
      final config = Directory('${root.path}/assets/config')
        ..createSync(recursive: true);
      final input = File('${root.path}/synthetic.json')
        ..writeAsStringSync(
          jsonEncode({
            'schema': 'intergalactic.klipyClientInput/1',
            'policyId': 'ig.klipy.windows-client.v1',
            'classification': 'distributable-client',
            'key': 'SYNTHETIC-NOT-A-CREDENTIAL',
          }),
        );
      final unrelated = File('${config.path}/unrelated.txt')
        ..writeAsStringSync('preserve');
      final compilerCopy = File('${root.path}/compiler-copy.json');
      KlipyStagedAsset? stage;
      try {
        final files = LocalKlipyBuildFiles(root);
        stage = files.stage(input.path, 'debug');
        stage.verify();
        final leaf = File('${config.path}/klipy_client.build.json');
        expect(leaf.existsSync(), true);
        // Real SDK-style readers/copies must work while the deny-write/delete
        // pin is held. Existence alone missed the Windows sharing regression.
        expect(
          (jsonDecode(leaf.readAsStringSync()) as Map)['key'],
          'SYNTHETIC-NOT-A-CREDENTIAL',
        );
        leaf.copySync(compilerCopy.path);
        expect(compilerCopy.readAsBytesSync(), leaf.readAsBytesSync());
        expect(
          () => leaf.writeAsStringSync('replacement'),
          throwsA(isA<FileSystemException>()),
        );
        expect(
          () => leaf.renameSync('${leaf.path}.moved'),
          throwsA(isA<FileSystemException>()),
        );
        expect(
          () => input.renameSync('${input.path}.moved'),
          throwsA(isA<FileSystemException>()),
        );
        expect(() => leaf.deleteSync(), throwsA(isA<FileSystemException>()));
        expect(files.guard, throwsA(isA<KlipyBuildRefusal>()));
        stage.close();
        stage = null;
        expect(leaf.existsSync(), false);
        expect(
          File('${root.path}/build/klipy-client.claim.json').existsSync(),
          false,
        );
        expect(unrelated.readAsStringSync(), 'preserve');
        input.renameSync('${input.path}.moved').renameSync(input.path);
      } finally {
        stage?.close();
        input.deleteSync();
        unrelated.deleteSync();
        if (compilerCopy.existsSync()) compilerCopy.deleteSync();
        config.deleteSync();
        Directory('${root.path}/assets').deleteSync();
        final build = Directory('${root.path}/build');
        if (build.existsSync()) build.deleteSync();
        root.deleteSync();
      }
    },
  );
  test(
    'native stage rejects foreign asset without reading or removing it',
    skip: !Platform.isWindows,
    () {
      final root = Directory.systemTemp.createTempSync('ig-klipy-foreign-');
      final config = Directory('${root.path}/assets/config')
        ..createSync(recursive: true);
      final foreign = File('${config.path}/klipy_client.build.json')
        ..writeAsStringSync('foreign');
      try {
        expect(
          LocalKlipyBuildFiles(root).guard,
          throwsA(isA<KlipyBuildRefusal>()),
        );
        expect(foreign.readAsStringSync(), 'foreign');
      } finally {
        foreign.deleteSync();
        config.deleteSync();
        Directory('${root.path}/assets').deleteSync();
        root.deleteSync();
      }
    },
  );
  test(
    'output identity refuses missing output, preserves prior APK and rejects nested payload',
    () async {
      final root = Directory.systemTemp.createTempSync('ig-klipy-artifact-');
      final dir = Directory('${root.path}/build/app/outputs/flutter-apk')
        ..createSync(recursive: true);
      final apk = File('${dir.path}/app-debug.apk');
      final files = LocalKlipyBuildFiles(root);
      final started = DateTime.fromMillisecondsSinceEpoch(0);
      try {
        files.prepareOutput('android', 'debug');
        await expectLater(
          files.verifyOutput('android', 'debug', false, started),
          throwsA(
            isA<KlipyBuildRefusal>().having(
              (e) => e.code,
              'code',
              'output-identity',
            ),
          ),
        );
        var archive = Archive()
          ..addFile(ArchiveFile('assets/ordinary.txt', 1, [1]));
        apk.writeAsBytesSync(ZipEncoder().encode(archive)!);
        await files.verifyOutput('android', 'debug', false, started);
        final priorBytes = apk.readAsBytesSync();
        files.prepareOutput('android', 'debug');
        expect(apk.existsSync(), false);
        final prior = Directory('${root.path}/build/klipy-prior')
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.uri.pathSegments.last == 'previous')
            .single;
        expect(prior.readAsBytesSync(), priorBytes);
        await expectLater(
          files.verifyOutput('android', 'debug', false, started),
          throwsA(
            isA<KlipyBuildRefusal>().having(
              (e) => e.code,
              'code',
              'output-identity',
            ),
          ),
        );
        archive = Archive()
          ..addFile(
            ArchiveFile(
              'assets/flutter_assets/assets/config/klipy_client.build.json',
              1,
              [1],
            ),
          );
        apk.writeAsBytesSync(ZipEncoder().encode(archive)!);
        await expectLater(
          files.verifyOutput('android', 'debug', false, started),
          throwsA(
            isA<KlipyBuildRefusal>().having(
              (e) => e.code,
              'code',
              'output-inventory',
            ),
          ),
        );
      } finally {
        disposeFixture(root);
      }
    },
  );
  test(
    'disabled ordinary build permits child after zero credential reads',
    () async {
      final files = Files();
      var children = 0;
      expect(
        await runKlipyBuild(
          request: request(enabled: false),
          arguments: ['build', 'windows'],
          files: files,
          child: (a, e, d) async {
            children++;
            expect(d, false);
            return 0;
          },
        ),
        0,
      );
      expect(children, 1);
      expect(files.policyReads, 0);
      expect(files.stages, 0);
      expect(files.outputs, 1);
    },
  );
  test('invalid enabled policy refuses before key read and child', () async {
    final files = Files()..approved = false;
    var children = 0;
    await expectLater(
      runKlipyBuild(
        request: request(),
        arguments: ['build', 'windows'],
        files: files,
        child: (a, e, d) async {
          children++;
          return 0;
        },
      ),
      throwsA(isA<KlipyConfigException>()),
    );
    expect(files.stages, 0);
    expect(files.outputs, 0);
    expect(children, 0);
  });
  test('unsupported target refuses before any policy/input read', () async {
    final f = Files();
    var children = 0;
    await expectLater(
      runKlipyBuild(
        request: request(target: 'android'),
        arguments: ['build', 'apk'],
        files: f,
        child: (a, e, d) async {
          children++;
          return 0;
        },
      ),
      throwsA(isA<KlipyBuildRefusal>()),
    );
    expect(f.policyReads, 0);
    expect(f.stages, 0);
    expect(children, 0);
  });
  for (final enabled in [false, true]) {
    test('stale asset stops even disabled ordinary build $enabled', () async {
      final f = Files()..stale = true;
      await expectLater(
        runKlipyBuild(
          request: request(enabled: enabled),
          arguments: ['build', 'windows'],
          files: f,
          child: (a, e, d) async {
            fail('child');
          },
        ),
        throwsA(isA<KlipyBuildRefusal>()),
      );
      expect(f.stages, 0);
    });
  }
  for (final outcome in [
    'success',
    'failure',
    'exception',
    'cancel',
    'output',
  ]) {
    test('owned cleanup and exact output guard: $outcome', () async {
      final f = Files()..outputBad = outcome == 'output';
      final work = runKlipyBuild(
        request: request(),
        arguments: ['build', 'windows'],
        files: f,
        child: (a, e, d) async {
          expect(d, true);
          if (outcome == 'exception') throw StateError('synthetic-child');
          if (outcome == 'cancel')
            throw const KlipyBuildRefusal('synthetic-cancel');
          return outcome == 'failure' ? 23 : 0;
        },
      );
      if (outcome == 'exception') {
        await expectLater(work, throwsA(isA<StateError>()));
      } else if (outcome == 'output' || outcome == 'cancel') {
        await expectLater(
          work,
          throwsA(
            isA<KlipyBuildRefusal>().having(
              (e) => e.code,
              'code',
              outcome == 'cancel' ? 'synthetic-cancel' : 'output',
            ),
          ),
        );
      } else {
        expect(await work, outcome == 'failure' ? 23 : 0);
      }
      expect(f.asset.closed, true);
      expect(f.outputs, outcome == 'success' || outcome == 'output' ? 1 : 0);
    });
  }
  test(
    'raw encoded canary absent from child args/env; output is discarded',
    () async {
      const canary = 'SYNTHETIC-CANARY-NOT-A-KEY';
      final f = Files();
      await runKlipyBuild(
        request: request(
          env: {
            'KLIPY_API_KEY': canary,
            'INTERGALACTIC_KLIPY_QA_KEY': canary,
            'INTERGALACTIC_KLIPY_CLIENT_CONFIG_FILE': 'synthetic.json',
          },
        ),
        arguments: ['build', 'windows'],
        files: f,
        child: (a, e, d) async {
          final text = '$a$e';
          for (final value in [
            canary,
            Uri.encodeComponent(canary),
            base64.encode(utf8.encode(canary)),
          ]) {
            expect(text, isNot(contains(value)));
          }
          expect(d, true);
          return 0;
        },
      );
    },
  );
  test(
    'legacy flags, duplicates, ambiguous values and reserved defines refuse',
    () {
      for (final args in [
        ['--klipy_api_key=x'],
        ['--allow_direct_klipy_api_key'],
        ['--platform=windows', '--platform=android'],
      ]) {
        expect(
          () => parseKlipyOptions(args),
          throwsA(isA<KlipyBuildRefusal>()),
        );
      }
      expect(
        () => request(env: {'INTERGALACTIC_ENABLE_KLIPY_CLIENT_BUILD': '0'}),
        throwsA(isA<KlipyBuildRefusal>()),
      );
      final r = request(
        env: {
          'DART_DEFINES': base64.encode(utf8.encode('KLIPY_API_KEY=synthetic')),
        },
      );
      expect(r.validateInheritedDefines, throwsA(isA<KlipyBuildRefusal>()));
    },
  );
  test(
    'fixed debug adapter validates choices and preserves expected flags',
    () {
      final a = debugFlutterArguments(
        parseKlipyOptions([
          '--platform',
          'android',
          '--build_mode',
          'debug',
          '--enable_google_services',
          'true',
          '--no_pub',
          '--build_detail',
          'google_services',
        ]),
      );
      expect(a, contains('--no-pub'));
      expect(a, contains('--dart-define=ENABLE_GOOGLE_SERVICES=true'));
      expect(
        () => debugFlutterArguments({
          '--platform': 'android',
          '--build_mode': 'debug',
          '--command': 'anything',
        }),
        throwsA(isA<KlipyBuildRefusal>()),
      );
    },
  );
}

void disposeFixture(Directory root) {
  final owned = root.absolute.path;
  final entries = root.listSync(recursive: true, followLinks: false)
    ..sort((a, b) => b.path.length.compareTo(a.path.length));
  for (final entity in entries) {
    if (!entity.absolute.path.startsWith('$owned${Platform.pathSeparator}')) {
      throw StateError('Fixture cleanup escaped owned root');
    }
    entity.deleteSync(); // Each known leaf/empty directory, never recursive.
  }
  root.deleteSync();
}
