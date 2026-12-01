// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ffi' as ffi;
import 'package:ffi/ffi.dart';
import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import '../lib/config/klipy_client_contract.dart';

final class KlipyBuildRefusal implements Exception {
  const KlipyBuildRefusal(this.code);
  final String code;
  @override
  String toString() => 'Klipy build refused ($code)';
}

Never refuse(String code) => throw KlipyBuildRefusal(code);

void validateKlipyDefine(String definition) {
  final equals = definition.indexOf('=');
  final name = equals < 0 ? definition : definition.substring(0, equals);
  if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name) ||
      name.toUpperCase().contains('KLIPY'))
    refuse('reserved-define');
}

void validateKlipyArguments(List<String> arguments) {
  for (var i = 0; i < arguments.length; i++) {
    final argument = arguments[i];
    final name = argument.split('=').first;
    if (name == '--dart-define') {
      if (argument == '--dart-define') {
        if (++i >= arguments.length) refuse('reserved-argument');
        validateKlipyDefine(arguments[i]);
      } else {
        validateKlipyDefine(argument.substring('--dart-define='.length));
      }
    } else if (name == '--dart-define-from-file' ||
        name.toUpperCase().contains('KLIPY')) {
      refuse('reserved-argument');
    }
  }
}

Map<String, String> parseKlipyOptions(List<String> args) {
  final result = <String, String>{};
  const switches = {
    '--enable_klipy_client',
    '--no_pub',
    '--no-pub',
    '--skip_flutter_pub',
    '--soundboard_retained_test',
    '--disable_managed_gif_relay',
  };
  for (var i = 0; i < args.length; i++) {
    final split = args[i].indexOf('=');
    final name = split < 0 ? args[i] : args[i].substring(0, split);
    if (!name.startsWith('--') || result.containsKey(name)) refuse('arguments');
    if (name == '--klipy_api_key' || name == '--allow_direct_klipy_api_key') {
      refuse('legacy-key-flag');
    }
    final String value;
    if (switches.contains(name) && split < 0) {
      value = 'true';
    } else if (split >= 0) {
      value = args[i].substring(split + 1);
    } else {
      if (++i >= args.length || args[i].startsWith('--')) refuse('arguments');
      value = args[i];
    }
    if (value.isEmpty) refuse('arguments');
    result[name] = value;
  }
  return result;
}

/// Per-stage operator budget; never disables cancellation/settlement fencing.
Duration klipyBuildStageBudget(Map<String, String> options) {
  final raw = options['--build_stage_timeout_minutes'];
  if (raw == null) return const Duration(minutes: 30);
  if (!RegExp(r'^[0-9]{1,3}$').hasMatch(raw)) refuse('stage-budget');
  final minutes = int.parse(raw);
  if (minutes < 1 || minutes > 240) refuse('stage-budget');
  return Duration(minutes: minutes);
}

final class KlipyBuildRequest {
  KlipyBuildRequest({
    required this.platform,
    required this.channel,
    required Map<String, String> options,
    required Map<String, String> environment,
  }) : environment = Map.unmodifiable(environment) {
    String? merged(String option, String variable) {
      final a = options[option], b = environment[variable];
      if (a != null && b != null && a != b) refuse('ambiguous-input');
      return a ?? b;
    }

    final envFlag = environment['INTERGALACTIC_ENABLE_KLIPY_CLIENT_BUILD'];
    if (envFlag != null && envFlag != '0' && envFlag != '1') refuse('opt-in');
    final cliFlag = options['--enable_klipy_client'];
    if (cliFlag != null && cliFlag != 'true' && cliFlag != 'false')
      refuse('opt-in');
    if (cliFlag != null &&
        envFlag != null &&
        (cliFlag == 'true') != (envFlag == '1')) {
      refuse('ambiguous-input');
    }
    enabled = cliFlag == 'true' || (cliFlag == null && envFlag == '1');
    policyId =
        merged(
          '--klipy_client_policy_id',
          'INTERGALACTIC_KLIPY_CLIENT_POLICY_ID',
        ) ??
        '';
    inputPath = merged(
      '--klipy_client_config_file',
      'INTERGALACTIC_KLIPY_CLIENT_CONFIG_FILE',
    );
    if (options['--klipy_client_channel'] != null &&
        options['--klipy_client_channel'] != channel)
      refuse('channel');
    if (environment['ENABLE_KLIPY_PRIVATE_QA'] == 'true' && enabled)
      refuse('mode-conflict');
  }
  final String platform, channel;
  final Map<String, String> environment;
  late final bool enabled;
  late final String policyId;
  late final String? inputPath;
  Map<String, String> get childEnvironment {
    final env = Map<String, String>.from(environment);
    env.removeWhere(
      (key, _) =>
          key.toUpperCase().contains('KLIPY') || key == 'GIF_API_BASE_URL',
    );
    return env;
  }

  void validateInheritedDefines() {
    // Reserved compile flags must have exactly one owner, even in disabled mode.
    final inherited = environment['DART_DEFINES'];
    if (inherited != null && inherited.isNotEmpty) {
      try {
        for (final part in inherited.split(',')) {
          final decoded = utf8.decode(base64.decode(part));
          validateKlipyDefine(decoded);
        }
      } catch (_) {
        refuse('reserved-define');
      }
    }
  }
}

abstract interface class KlipyStagedAsset {
  void verify();
  void close();
  void retain(List<int> knownChildPids);
}

/// Injection is internal testing of the lifecycle, never an alternate CLI route.
abstract interface class KlipyBuildFiles {
  void guard();
  void prepareOutput(String platform, String channel);
  List<int> policy();
  KlipyStagedAsset stage(String inputPath, String channel);
  Future<void> verifyOutput(
    String platform,
    String channel,
    bool embedded,
    DateTime started,
  );
}

typedef KlipyChild =
    Future<int> Function(
      List<String> arguments,
      Map<String, String> environment,
      bool discardOutput,
    );

Future<int> runKlipyBuild({
  required KlipyBuildRequest request,
  required List<String> arguments,
  required KlipyBuildFiles files,
  required KlipyChild child,
}) async {
  KlipyStagedAsset? asset;
  var incomplete = false;
  try {
    files.guard();
    request.validateInheritedDefines();
    validateKlipyArguments(arguments);
    if (request.enabled) {
      if (request.platform != 'windows' ||
          (request.channel != 'debug' && request.channel != 'release'))
        refuse('target');
      final policy = KlipyClientPolicy.parse(files.policy());
      policy.require(request.policyId, request.platform, request.channel);
      final input = request.inputPath;
      if (input == null) refuse('missing-input');
      asset = files.stage(input, request.channel);
      asset.verify();
    }
    final args = [
      ...arguments,
      '--dart-define=ENABLE_KLIPY_DISTRIBUTABLE_CLIENT=${request.enabled}',
      if (request.enabled)
        '--dart-define=KLIPY_CLIENT_POLICY_ID=${request.policyId}',
      if (request.enabled)
        '--dart-define=KLIPY_CLIENT_CHANNEL=${request.channel}',
    ];
    final started = DateTime.now();
    files.prepareOutput(request.platform, request.channel);
    final code = await child(args, request.childEnvironment, request.enabled);
    if (code != 0) return code;
    asset?.verify();
    await files.verifyOutput(
      request.platform,
      request.channel,
      request.enabled,
      started,
    );
    return 0;
  } on KlipyChildIncomplete catch (e) {
    incomplete = true;
    asset?.retain(e.knownChildPids);
    rethrow;
  } finally {
    if (!incomplete) asset?.close();
  }
}

final class KlipyChildIncomplete extends KlipyBuildRefusal {
  KlipyChildIncomplete(Iterable<int> pids)
    : knownChildPids = List.unmodifiable(pids),
      super('cleanup-incomplete');
  final List<int> knownChildPids;
}

abstract interface class KlipyRunningChild {
  int get pid;
  Future<int> get exitCode;
  Stream<List<int>> get output;
  Stream<List<int>> get errors;
  Future<bool> terminateTree();
}

typedef KlipyStartChild = Future<KlipyRunningChild> Function(List<String> args);

final class _ChildDrain {
  _ChildDrain(
    Stream<List<int>> stream,
    bool discard,
    void Function(List<int>) sink,
  ) {
    _subscription = stream.listen(
      (bytes) {
        if (!discard) sink(bytes);
      },
      onError: (Object error, StackTrace stack) {
        failed = true;
        if (!_done.isCompleted) _done.complete();
      },
      onDone: () {
        if (!_done.isCompleted) _done.complete();
      },
    );
  }
  final _done = Completer<void>();
  late final StreamSubscription<List<int>> _subscription;
  bool failed = false;
  Future<void> get done => _done.future;
  Future<void> close() => _subscription.cancel();
}

/// One state machine spans config and build. Test injection changes only process
/// effects; the same cancellation, deadline and drain logic runs in production.
final class KlipyChildSession {
  KlipyChildSession({
    required this.start,
    required this.discardOutput,
    required this.outputSink,
    required this.errorSink,
    this.stageBudget = const Duration(minutes: 30),
    this.settlementBudget = const Duration(seconds: 10),
  });
  final KlipyStartChild start;
  final bool discardOutput;
  final void Function(List<int>) outputSink, errorSink;
  final Duration stageBudget, settlementBudget;
  final _cancelSignal = Completer<void>();
  final _stops = <KlipyRunningChild, Future<bool>>{};
  KlipyRunningChild? _current;
  bool cancelled = false;

  void cancel() {
    cancelled = true;
    if (!_cancelSignal.isCompleted) _cancelSignal.complete();
    final child = _current;
    if (child != null)
      _stop(child); // Tracked, exception-free and awaited by run.
  }

  Future<bool> _stop(KlipyRunningChild child) =>
      _stops.putIfAbsent(child, () async {
        try {
          return await child.terminateTree().timeout(settlementBudget);
        } catch (_) {
          return false;
        }
      });
  Future<int> run(List<List<String>> stages) async {
    for (final args in stages) {
      if (cancelled) return 130;
      final result = await _stage(args);
      if (cancelled) return 130;
      if (result != 0) return result;
    }
    return cancelled ? 130 : 0;
  }

  Future<int> _stage(List<String> args) async {
    KlipyRunningChild? child;
    final drains = <_ChildDrain>[];
    var terminationConfirmed = false;
    try {
      final pending = start(List.unmodifiable(args));
      var abandoned = false;
      pending.then((lateChild) {
        if (abandoned) _stop(lateChild);
      }, onError: (Object _, StackTrace __) {});
      try {
        child = await pending.timeout(settlementBudget);
      } on TimeoutException {
        abandoned = true;
        throw KlipyChildIncomplete(const []);
      }
      _current = child;
      drains.add(_ChildDrain(child.output, discardOutput, outputSink));
      drains.add(_ChildDrain(child.errors, discardOutput, errorSink));
      final exited = child.exitCode;
      int code;
      try {
        code = await Future.any<int>([
          exited,
          _cancelSignal.future.then((_) => 130),
        ]).timeout(stageBudget);
      } on TimeoutException {
        cancel();
        code = 130;
      }
      if (cancelled) {
        if (!await _stop(child)) throw KlipyChildIncomplete([child.pid]);
        await exited.timeout(settlementBudget);
      }
      await Future.wait(drains.map((d) => d.done)).timeout(settlementBudget);
      if (drains.any((d) => d.failed)) throw KlipyChildIncomplete([child.pid]);
      if (cancelled) {
        if (!await _stop(child)) throw KlipyChildIncomplete([child.pid]);
        await exited.timeout(settlementBudget);
      }
      terminationConfirmed = true;
      return cancelled ? 130 : code;
    } on KlipyChildIncomplete {
      rethrow;
    } catch (_) {
      if (child != null) {
        final stopped = await _stop(child);
        try {
          await child.exitCode.timeout(settlementBudget);
          await Future.wait(
            drains.map((d) => d.done),
          ).timeout(settlementBudget);
          terminationConfirmed = stopped;
        } catch (_) {
          terminationConfirmed = false;
        }
        if (!terminationConfirmed) throw KlipyChildIncomplete([child.pid]);
      }
      refuse('child');
    } finally {
      try {
        await Future.wait(
          drains.map((d) => d.close()),
        ).timeout(settlementBudget);
      } catch (_) {
        throw KlipyChildIncomplete(child == null ? const [] : [child.pid]);
      } finally {
        _current = null;
      }
    }
  }
}

final class _FlutterChild implements KlipyRunningChild {
  _FlutterChild(this.process);
  final Process process;
  @override
  int get pid => process.pid;
  @override
  Future<int> get exitCode => process.exitCode;
  @override
  Stream<List<int>> get output => process.stdout;
  @override
  Stream<List<int>> get errors => process.stderr;
  @override
  Future<bool> terminateTree() async {
    if (!Platform.isWindows) {
      process.kill(ProcessSignal.sigterm);
      // Root exit cannot prove that Flutter's descendants have also settled.
      return false;
    }
    final result = await Process.run('taskkill', ['/PID', '$pid', '/T', '/F']);
    return result.exitCode == 0;
  }
}

/// The only CLI process route: one validated SDK executable, fixed Flutter stages.
Future<int> flutterBuildChild(
  List<String> args,
  Map<String, String> env,
  bool discardOutput, {
  Duration stageBudget = const Duration(minutes: 30),
}) async {
  final executable = flutterExecutable(env);
  final session = KlipyChildSession(
    start: (stage) async => _FlutterChild(
      await Process.start(
        executable,
        stage,
        environment: env,
        includeParentEnvironment: false,
        runInShell: Platform.isWindows,
      ),
    ),
    discardOutput: discardOutput,
    stageBudget: stageBudget,
    outputSink: stdout.add,
    errorSink: stderr.add,
  );
  final sigint = ProcessSignal.sigint.watch().listen((_) {
    session.cancel();
  });
  StreamSubscription<ProcessSignal>? sigterm;
  if (!Platform.isWindows)
    sigterm = ProcessSignal.sigterm.watch().listen((_) {
      session.cancel();
    });
  try {
    return await session.run([
      if (args.first == 'build' &&
          ['windows', 'linux', 'macos'].contains(args[1]))
        ['config', '--enable-windowing'],
      args,
    ]);
  } finally {
    await sigint.cancel();
    await sigterm?.cancel();
  }
}

String flutterExecutable(Map<String, String> env) {
  final dart = File(Platform.resolvedExecutable).absolute.path;
  final suffix = RegExp(
    r'[/\\]bin[/\\]cache[/\\]dart-sdk[/\\]bin[/\\]dart(?:\.exe)?$',
    caseSensitive: false,
  );
  final root = dart.replaceFirst(suffix, '');
  if (root == dart) refuse('sdk');
  final selected = env['IG_FLUTTER_ROOT'];
  if (selected != null &&
      !p.equals(p.normalize(p.absolute(selected)), p.normalize(root)))
    refuse('sdk');
  final result = '$root/bin/flutter${Platform.isWindows ? '.bat' : ''}';
  final configured = env['FLUTTER_EXE'];
  if (configured != null &&
      File(configured).absolute.path.toLowerCase().replaceAll('\\', '/') !=
          File(result).absolute.path.toLowerCase().replaceAll('\\', '/'))
    refuse('sdk');
  if (!File(result).existsSync()) refuse('sdk');
  return result;
}

final class LocalKlipyBuildFiles implements KlipyBuildFiles {
  LocalKlipyBuildFiles(this.package, {this.sourceRevision = 'unknown'});
  final Directory package;
  final String sourceRevision;
  String? _preparedOutput;
  String get payload => '${package.path}/$klipyBuildAsset';
  @override
  void prepareOutput(String platform, String channel) {
    final relative = switch (platform) {
      'windows' =>
        'build/windows/x64/runner/${channel == 'debug' ? 'Debug' : 'Release'}',
      'android' =>
        'build/app/outputs/flutter-apk/app-${channel == 'debug' ? 'debug' : 'release'}.apk',
      _ => null,
    };
    if (relative == null) return;
    final path = '${package.path}/$relative';
    final packageRoot = package.resolveSymbolicLinksSync();
    final kind = FileSystemEntity.typeSync(path, followLinks: false);
    if (kind == FileSystemEntityType.link) refuse('output-inventory');
    if (kind != FileSystemEntityType.notFound) {
      final entity = platform == 'windows' ? Directory(path) : File(path);
      final resolved = entity.resolveSymbolicLinksSync();
      final prefix = '$packageRoot${Platform.pathSeparator}';
      if (!resolved.startsWith(prefix)) refuse('output-location');
      if (entity is Directory &&
          entity
              .listSync(recursive: true, followLinks: false)
              .any((e) => e is Link))
        refuse('output-inventory');
      final parent = Directory('${package.path}/build/klipy-prior')
        ..createSync(recursive: true);
      if (!parent.resolveSymbolicLinksSync().startsWith(prefix))
        refuse('output-location');
      final owned = parent.createTempSync('v1-');
      final destination = '${owned.path}/previous';
      if (!owned.resolveSymbolicLinksSync().startsWith(prefix))
        refuse('output-location');
      // Both resolved endpoints are within this package's known build roots.
      // Preserve only this prior output; never recursively delete shared caches.
      if (entity is Directory) {
        entity.renameSync(destination);
      } else {
        (entity as File).renameSync(destination);
      }
      File('${owned.path}/prior.json').writeAsStringSync(
        jsonEncode({
          'schema': 'intergalactic.klipyPriorOutput/1',
          'platform': platform,
          'channel': channel,
          'acceptedForCurrentInvocation': false,
        }),
        flush: true,
      );
    }
    if (FileSystemEntity.typeSync(path, followLinks: false) !=
        FileSystemEntityType.notFound)
      refuse('output-identity');
    _preparedOutput = File(path).absolute.path;
  }

  @override
  void guard() {
    if (FileSystemEntity.typeSync(
          '${package.path}/build/klipy-client.claim.json',
          followLinks: false,
        ) !=
        FileSystemEntityType.notFound)
      refuse('stale-owner-claim');
    if (FileSystemEntity.typeSync(payload, followLinks: false) !=
        FileSystemEntityType.notFound) {
      refuse('stale-asset');
    }
    for (final mode in ['Debug', 'Profile', 'Release']) {
      for (final path in [
        'build/windows/x64/runner/$mode/klipy-provisioning.json',
        'build/windows/x64/runner/$mode/data/flutter_assets/$klipyBuildAsset',
        'build/app/intermediates/flutter/${mode.toLowerCase()}/flutter_assets/$klipyBuildAsset',
        'build/flutter_assets/$klipyBuildAsset',
      ]) {
        if (FileSystemEntity.typeSync(
              '${package.path}/$path',
              followLinks: false,
            ) !=
            FileSystemEntityType.notFound)
          refuse('stale-output');
      }
    }
  }

  @override
  List<int> policy() => _boundedFile('${package.path}/$klipyPolicyAsset');
  @override
  KlipyStagedAsset stage(String inputPath, String channel) {
    // Native handle protection is mandatory. No Dart check-then-write substitute.
    if (!Platform.isWindows) refuse('filesystem-protection');
    return _WindowsAsset.create(package.path, inputPath, channel);
  }

  @override
  Future<void> verifyOutput(
    String platform,
    String channel,
    bool embedded,
    DateTime started,
  ) async {
    if (platform == 'windows') {
      final mode = channel == 'debug' ? 'Debug' : 'Release';
      final root = Directory('${package.path}/build/windows/x64/runner/$mode');
      final runners = root.existsSync()
          ? root
                .listSync()
                .whereType<File>()
                .where((f) => f.path.endsWith('.exe'))
                .toList()
          : <File>[];
      if (_preparedOutput != File(root.path).absolute.path ||
          runners.length != 1 ||
          runners.single.uri.pathSegments.last != 'InterGalactic.exe' ||
          FileSystemEntity.typeSync(root.path, followLinks: false) !=
              FileSystemEntityType.directory) {
        refuse('output-identity');
      }
      final leaf = File('${root.path}/data/flutter_assets/$klipyBuildAsset');
      if (!embedded &&
          FileSystemEntity.typeSync(
                '${root.path}/klipy-provisioning.json',
                followLinks: false,
              ) !=
              FileSystemEntityType.notFound)
        refuse('output-inventory');
      final inventory = root.listSync(recursive: true, followLinks: false);
      if (inventory.any((e) => e is Link)) refuse('output-inventory');
      final payloads = inventory
          .whereType<File>()
          .where(
            (f) => f.path
                .replaceAll('\\', '/')
                .toLowerCase()
                .endsWith(klipyBuildAsset),
          )
          .toList();
      if (leaf.existsSync() != embedded ||
          payloads.length != (embedded ? 1 : 0))
        refuse('output-inventory');
      if (embedded) {
        final expected = KlipyClientPayload.build(
          _boundedFile(payload),
          channel,
        );
        final bundled = KlipyClientPayload.build(
          _boundedFile(leaf.path),
          channel,
        );
        if (expected.key != bundled.key) refuse('output-inventory');
        _stageWindowsOutput(root, inventory, channel, started, expected.key);
      }
      return;
    }
    if (embedded) refuse('target');
    if (platform == 'android') {
      final suffix = channel == 'debug' ? 'debug' : 'release';
      final apk = File(
        '${package.path}/build/app/outputs/flutter-apk/app-$suffix.apk',
      );
      if (_preparedOutput != apk.absolute.path ||
          !apk.existsSync() ||
          FileSystemEntity.typeSync(apk.path, followLinks: false) !=
              FileSystemEntityType.file)
        refuse('output-identity');
      final archive = ZipDecoder().decodeBytes(apk.readAsBytesSync());
      if (archive.files.any(
        (f) => f.name
            .replaceAll('\\', '/')
            .toLowerCase()
            .endsWith(klipyBuildAsset),
      ))
        refuse('output-inventory');
      return;
    }
    if (!['web', 'linux', 'macos', 'ios'].contains(platform))
      refuse('output-format-unqualified');
    final roots = _ordinaryProductRoots(platform, channel);
    if (roots.isEmpty) refuse('output-identity');
    var fresh = false, count = 0;
    for (final root in roots) {
      if (FileSystemEntity.typeSync(root.path, followLinks: false) !=
          FileSystemEntityType.directory)
        refuse('output-identity');
      final canonicalRoot = root.resolveSymbolicLinksSync();
      if (!p.isWithin(package.resolveSymbolicLinksSync(), canonicalRoot))
        refuse('output-location');
      for (final entity in root.listSync(recursive: true, followLinks: false)) {
        if (++count > 100000) refuse('output-inventory');
        final name = entity.path.replaceAll('\\', '/').toLowerCase();
        if (name.endsWith(klipyBuildAsset)) refuse('output-inventory');
        if (entity is Link) {
          if (name.endsWith('.ipa') || name.endsWith('.zip'))
            refuse('output-inventory');
          final String target;
          try {
            target = entity.resolveSymbolicLinksSync();
          } catch (_) {
            refuse('output-inventory');
          }
          if (!p.equals(canonicalRoot, target) &&
              !p.isWithin(canonicalRoot, target))
            refuse('output-inventory');
          continue;
        }
        if (entity is! File) continue;
        if (entity.path.endsWith('.ipa') || entity.path.endsWith('.zip')) {
          final archive = ZipDecoder().decodeBytes(entity.readAsBytesSync());
          if (archive.files.any(
            (f) => f.name.toLowerCase().endsWith(klipyBuildAsset),
          ))
            refuse('output-inventory');
        }
        if (!entity.lastModifiedSync().isBefore(started)) fresh = true;
      }
    }
    if (!fresh) refuse('output-identity');
  }

  List<Directory> _ordinaryProductRoots(String platform, String channel) {
    final build = Directory('${package.path}/build/$platform');
    if (!build.existsSync()) refuse('output-identity');
    if (platform == 'macos') {
      final products = Directory(
        '${build.path}/Build/Products/${channel == 'debug' ? 'Debug' : 'Release'}',
      );
      if (!products.existsSync()) refuse('output-identity');
      return [
        for (final entry in products.listSync(followLinks: false))
          if (p.extension(entry.path).toLowerCase() == '.app')
            Directory(entry.path),
      ];
    }
    if (platform == 'linux') {
      return [
        for (final arch in build.listSync(followLinks: false))
          if (arch is Directory &&
              Directory('${arch.path}/$channel/bundle').existsSync())
            Directory('${arch.path}/$channel/bundle'),
      ];
    }
    return [platform == 'ios' ? Directory('${build.path}/ipa') : build];
  }

  void _stageWindowsOutput(
    Directory root,
    List<FileSystemEntity> inventory,
    String channel,
    DateTime started,
    String expectedKey,
  ) {
    if (!Platform.isWindows) refuse('filesystem-protection');
    final api = _WindowsFiles();
    final handles = <int>[];
    Directory? owned;
    try {
      final parent = Directory('${package.path}/build/klipy-provisioned')
        ..createSync();
      api.pinAncestors('${parent.path}/sentinel', handles);
      owned = parent.createTempSync(
        'v1-',
      ); // Exclusive, invocation-owned namespace.
      api.pinAncestors('${owned.path}/sentinel', handles);
      for (final entity in inventory) {
        final relative = entity.path.substring(root.path.length + 1);
        final destination = '${owned.path}/$relative';
        if (entity is Directory) {
          Directory(destination).createSync(recursive: true);
        } else if (entity is File) {
          api.pinAncestors(entity.path, handles);
          handles.add(api.open(entity.path, 0x80000000, 3, false));
          File(destination).parent.createSync(recursive: true);
          entity.copySync(destination);
          if (File(destination).lengthSync() != entity.lengthSync())
            refuse('output-copy');
        } else {
          refuse('output-inventory');
        }
      }
      final copied = KlipyClientPayload.build(
        _boundedFile('${owned.path}/data/flutter_assets/$klipyBuildAsset'),
        channel,
      );
      if (copied.key != expectedKey) refuse('output-inventory');
      final metadata = jsonEncode({
        'schema': 'intergalactic.klipyClientOutput/1',
        'source': sourceRevision,
        'platform': 'windows',
        'channel': channel,
        'policyId': klipyPolicyId,
        'embedded': true,
        'started': started.toUtc().toIso8601String(),
        'files': inventory.whereType<File>().length + 1,
      });
      // This metadata contains no credential value, suffix or fingerprint.
      File(
        '${owned.path}/klipy-provisioning.json',
      ).writeAsStringSync(metadata, flush: true);
      File(
        '${root.path}/klipy-provisioning.json',
      ).writeAsStringSync(metadata, flush: true);
    } catch (_) {
      // Preserve a failed owned namespace as unaccepted residue. It is never a
      // normal build output and cannot be selected by the maintained wrappers.
      refuse('output-stage');
    } finally {
      for (final h in handles.reversed) {
        api.close(h);
      }
    }
  }
}

List<int> _boundedFile(String path) {
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.file)
    refuse('file');
  final f = File(path).openSync();
  try {
    if (f.lengthSync() > klipyConfigLimit) refuse('size');
    final bytes = f.readSync(klipyConfigLimit + 1);
    if (bytes.length > klipyConfigLimit) refuse('size');
    return bytes;
  } finally {
    f.closeSync();
  }
}

// System Win32 APIs, no shipped native payload. Handles deny replacement for
// input/payload and every ancestor until cleanup; reparse nodes are refused.
final class _SecurityAttributes extends ffi.Struct {
  @ffi.Uint32()
  external int length;
  external ffi.Pointer<ffi.Void> descriptor;
  @ffi.Int32()
  external int inherit;
}

final class _WindowsAsset implements KlipyStagedAsset {
  _WindowsAsset(
    this.api,
    this.handles,
    this.leaf,
    this.claim,
    this.claimMetadata,
    this.path,
    this.fileIdentity,
  );
  final _WindowsFiles api;
  final List<int> handles;
  final int leaf;
  final int claim;
  final Map<String, Object> claimMetadata;
  final String path, fileIdentity;
  bool closed = false;
  static _WindowsAsset create(String package, String input, String channel) {
    final api = _WindowsFiles();
    final handles = <int>[];
    int? leaf;
    int? claim;
    String? createdIdentity;
    var readerPin = false;
    final target = '$package/$klipyBuildAsset';
    final claimMetadata = <String, Object>{
      'schema': 'intergalactic.klipyClientClaim/1',
      'pid': pid,
      'started': DateTime.now().toUtc().toIso8601String(),
      'channel': channel,
    };
    try {
      final claimPath = '$package/build/klipy-client.claim.json';
      Directory('$package/build').createSync();
      api.pinAncestors(claimPath, handles);
      claim = api.open(claimPath, 0xc0010000, 1, true);
      handles.add(claim);
      api.write(claim, utf8.encode(jsonEncode(claimMetadata)));
      api.pinAncestors(input, handles);
      final source = api.open(input, 0x80000000, 3, false);
      handles.add(source);
      final payload = KlipyClientPayload.input(api.read(source));
      api.pinAncestors(target, handles);
      leaf = api.open(target, 0xc0010000, 1, true);
      handles.add(leaf);
      createdIdentity = api.identity(leaf);
      api.write(leaf, utf8.encode(jsonEncode(payload.buildJson(channel))));
      api.flush(leaf);
      // Compiler readers must not have to share our WRITE/DELETE access. The
      // owner-only ACL, exclusive claim and ancestor pins cover this handoff;
      // reject any different physical file before adopting the read-only pin.
      api.close(leaf);
      handles.remove(leaf);
      leaf = null;
      readerPin = true;
      leaf = api.open(target, 0x80000000, 3, false);
      handles.add(leaf);
      if (api.identity(leaf) != createdIdentity) refuse('stage-identity');
      return _WindowsAsset(
        api,
        handles,
        leaf,
        claim,
        claimMetadata,
        target,
        createdIdentity,
      );
    } catch (_) {
      var incomplete = false;
      try {
        if (readerPin) {
          if (leaf != null) {
            api.close(leaf);
            handles.remove(leaf);
            leaf = null;
          }
          if (createdIdentity != null) api.deleteOwned(target, createdIdentity);
        } else if (leaf != null) {
          api.markDelete(leaf);
        }
      } catch (_) {
        incomplete = true;
      }
      try {
        if (claim != null && !incomplete) api.markDelete(claim);
      } catch (_) {
        incomplete = true;
      } finally {
        if (incomplete && claim != null)
          _recordIncomplete(api, claim, claimMetadata, const []);
        for (final h in handles.reversed) {
          api.close(h);
        }
      }
      if (incomplete) throw KlipyChildIncomplete(const []);
      refuse('protected-stage');
    }
  }

  @override
  void verify() {
    if (closed) refuse('stage-closed');
    api.check(leaf, directory: false);
    if (api.identity(leaf) != fileIdentity) refuse('stage-identity');
  }

  @override
  void close() {
    if (closed) return;
    closed = true;
    var incomplete = false;
    try {
      api.check(leaf, directory: false);
      if (api.identity(leaf) != fileIdentity) refuse('cleanup-identity');
      // Retain the claim/ancestor pins while reopening only for verified deletion.
      api.close(leaf);
      handles.remove(leaf);
      api.deleteOwned(path, fileIdentity);
    } catch (_) {
      incomplete = true;
    }
    try {
      if (!incomplete) api.markDelete(claim);
    } catch (_) {
      incomplete = true;
    } finally {
      if (incomplete) _recordIncomplete(api, claim, claimMetadata, const []);
      for (final h in handles.reversed) {
        api.close(h);
      }
    }
    if (incomplete) throw KlipyChildIncomplete(const []);
  }

  @override
  void retain(List<int> knownChildPids) {
    if (closed) return;
    closed = true;
    try {
      _recordIncomplete(api, claim, claimMetadata, knownChildPids);
    } finally {
      for (final h in handles.reversed) {
        api.close(h);
      }
    }
  }

  static void _recordIncomplete(
    _WindowsFiles api,
    int claim,
    Map<String, Object> metadata,
    List<int> knownChildPids,
  ) {
    try {
      api.rewrite(
        claim,
        utf8.encode(
          jsonEncode({
            ...metadata,
            'cleanupIncomplete': true,
            'knownChildPids': knownChildPids,
          }),
        ),
      );
    } catch (_) {
      /* Original claim still forces refusal; never remove residue. */
    }
  }
}

final class _WindowsFiles {
  final kernel = ffi.DynamicLibrary.open('kernel32.dll');
  final advapi = ffi.DynamicLibrary.open('advapi32.dll');
  late final close = kernel
      .lookupFunction<ffi.Int32 Function(ffi.IntPtr), int Function(int)>(
        'CloseHandle',
      );
  late final create = kernel
      .lookupFunction<
        ffi.IntPtr Function(
          ffi.Pointer<Utf16>,
          ffi.Uint32,
          ffi.Uint32,
          ffi.Pointer<_SecurityAttributes>,
          ffi.Uint32,
          ffi.Uint32,
          ffi.IntPtr,
        ),
        int Function(
          ffi.Pointer<Utf16>,
          int,
          int,
          ffi.Pointer<_SecurityAttributes>,
          int,
          int,
          int,
        )
      >('CreateFileW');
  late final info = kernel
      .lookupFunction<
        ffi.Int32 Function(ffi.IntPtr, ffi.Pointer<ffi.Uint8>),
        int Function(int, ffi.Pointer<ffi.Uint8>)
      >('GetFileInformationByHandle');
  void check(int handle, {required bool directory}) {
    final buf = calloc<ffi.Uint8>(52);
    try {
      if (info(handle, buf) == 0) refuse('file-identity');
      final flags = buf.cast<ffi.Uint32>().value;
      if ((flags & 0x400) != 0 || ((flags & 0x10) != 0) != directory)
        refuse('reparse');
    } finally {
      calloc.free(buf);
    }
  }

  String identity(int handle) {
    final buf = calloc<ffi.Uint8>(52);
    try {
      if (info(handle, buf) == 0) refuse('file-identity');
      final fields = buf.cast<ffi.Uint32>();
      if (fields[11] == 0 && fields[12] == 0) refuse('file-identity');
      return '${fields[7]}:${fields[11]}:${fields[12]}'; // volume + 64-bit file index
    } finally {
      calloc.free(buf);
    }
  }

  void flush(int handle) {
    final flushFile = kernel
        .lookupFunction<ffi.Int32 Function(ffi.IntPtr), int Function(int)>(
          'FlushFileBuffers',
        );
    if (flushFile(handle) == 0) refuse('stage-flush');
  }

  void deleteOwned(String path, String expectedIdentity) {
    final handle = open(
      path,
      0x10080,
      3,
      false,
    ); // DELETE + READ_ATTRIBUTES, never file data.
    try {
      if (identity(handle) != expectedIdentity) refuse('cleanup-identity');
      markDelete(handle);
    } finally {
      close(handle);
    }
  }

  int open(
    String path,
    int access,
    int disposition,
    bool restricted, {
    bool directory = false,
  }) {
    final name = File(path).absolute.path.toNativeUtf16();
    final sa = calloc<_SecurityAttributes>();
    final descriptor = calloc<ffi.Pointer<ffi.Void>>();
    final sddl = 'D:P(A;;GA;;;OW)'.toNativeUtf16();
    try {
      if (restricted) {
        final convert = advapi
            .lookupFunction<
              ffi.Int32 Function(
                ffi.Pointer<Utf16>,
                ffi.Uint32,
                ffi.Pointer<ffi.Pointer<ffi.Void>>,
                ffi.Pointer<ffi.Uint32>,
              ),
              int Function(
                ffi.Pointer<Utf16>,
                int,
                ffi.Pointer<ffi.Pointer<ffi.Void>>,
                ffi.Pointer<ffi.Uint32>,
              )
            >('ConvertStringSecurityDescriptorToSecurityDescriptorW');
        if (convert(sddl, 1, descriptor, ffi.nullptr) == 0) refuse('acl');
        sa.ref
          ..length = ffi.sizeOf<_SecurityAttributes>()
          ..descriptor = descriptor.value
          ..inherit = 0;
      }
      final h = create(
        name,
        access,
        directory ? 3 : 1,
        restricted ? sa : ffi.nullptr,
        disposition,
        0x00200000 | (directory ? 0x02000000 : 0),
        0,
      );
      if (h == -1) refuse('exclusive-file');
      try {
        check(h, directory: directory);
      } catch (_) {
        close(h);
        rethrow;
      }
      return h;
    } finally {
      if (descriptor.value != ffi.nullptr) {
        kernel.lookupFunction<
          ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>),
          ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Void>)
        >('LocalFree')(descriptor.value);
      }
      calloc.free(sddl);
      calloc.free(descriptor);
      calloc.free(sa);
      calloc.free(name);
    }
  }

  void pinAncestors(String path, List<int> handles) {
    if (!RegExp(r'^[a-zA-Z]:[/\\]').hasMatch(path) || path.contains('..'))
      refuse('local-path');
    final ancestors = <String>[];
    var dir = File(path).absolute.parent;
    while (true) {
      ancestors.add(dir.path);
      if (dir.parent.path == dir.path) break;
      dir = dir.parent;
    }
    for (final p in ancestors.reversed) {
      handles.add(open(p, 0x80, 3, false, directory: true));
    }
  }

  List<int> read(int h) {
    final size = calloc<ffi.Int64>();
    final done = calloc<ffi.Uint32>();
    final data = calloc<ffi.Uint8>(klipyConfigLimit + 1);
    try {
      final sizeFn = kernel
          .lookupFunction<
            ffi.Int32 Function(ffi.IntPtr, ffi.Pointer<ffi.Int64>),
            int Function(int, ffi.Pointer<ffi.Int64>)
          >('GetFileSizeEx');
      final readFn = kernel
          .lookupFunction<
            ffi.Int32 Function(
              ffi.IntPtr,
              ffi.Pointer<ffi.Uint8>,
              ffi.Uint32,
              ffi.Pointer<ffi.Uint32>,
              ffi.Pointer<ffi.Void>,
            ),
            int Function(
              int,
              ffi.Pointer<ffi.Uint8>,
              int,
              ffi.Pointer<ffi.Uint32>,
              ffi.Pointer<ffi.Void>,
            )
          >('ReadFile');
      if (sizeFn(h, size) == 0 ||
          size.value > klipyConfigLimit ||
          size.value < 0 ||
          readFn(h, data, klipyConfigLimit + 1, done, ffi.nullptr) == 0 ||
          done.value != size.value)
        refuse('input-read');
      return List.of(data.asTypedList(done.value));
    } finally {
      calloc.free(data);
      calloc.free(done);
      calloc.free(size);
    }
  }

  void write(int h, List<int> bytes) {
    final data = calloc<ffi.Uint8>(bytes.length);
    final done = calloc<ffi.Uint32>();
    try {
      data.asTypedList(bytes.length).setAll(0, bytes);
      final writeFn = kernel
          .lookupFunction<
            ffi.Int32 Function(
              ffi.IntPtr,
              ffi.Pointer<ffi.Uint8>,
              ffi.Uint32,
              ffi.Pointer<ffi.Uint32>,
              ffi.Pointer<ffi.Void>,
            ),
            int Function(
              int,
              ffi.Pointer<ffi.Uint8>,
              int,
              ffi.Pointer<ffi.Uint32>,
              ffi.Pointer<ffi.Void>,
            )
          >('WriteFile');
      if (writeFn(h, data, bytes.length, done, ffi.nullptr) == 0 ||
          done.value != bytes.length)
        refuse('stage-write');
    } finally {
      calloc.free(done);
      calloc.free(data);
    }
  }

  void rewrite(int h, List<int> bytes) {
    final seek = kernel
        .lookupFunction<
          ffi.Int32 Function(
            ffi.IntPtr,
            ffi.Int64,
            ffi.Pointer<ffi.Int64>,
            ffi.Uint32,
          ),
          int Function(int, int, ffi.Pointer<ffi.Int64>, int)
        >('SetFilePointerEx');
    final end = kernel
        .lookupFunction<ffi.Int32 Function(ffi.IntPtr), int Function(int)>(
          'SetEndOfFile',
        );
    if (seek(h, 0, ffi.nullptr, 0) == 0 || end(h) == 0) refuse('retain-record');
    write(h, bytes);
  }

  void markDelete(int h) {
    final flag = calloc<ffi.Uint8>()..value = 1;
    try {
      final remove = kernel
          .lookupFunction<
            ffi.Int32 Function(
              ffi.IntPtr,
              ffi.Int32,
              ffi.Pointer<ffi.Void>,
              ffi.Uint32,
            ),
            int Function(int, int, ffi.Pointer<ffi.Void>, int)
          >('SetFileInformationByHandle');
      if (remove(h, 4, flag.cast(), 1) == 0) refuse('cleanup');
    } finally {
      calloc.free(flag);
    }
  }
}
