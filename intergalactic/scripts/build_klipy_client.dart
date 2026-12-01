// ignore_for_file: avoid_print
import 'dart:io';
import 'build_release.dart' show validateIntergalacticUrlPreviewConfig;
import 'klipy_client_build.dart';

List<String> debugFlutterArguments(Map<String, String> options) {
  klipyBuildStageBudget(options);
  const allowed = {
    '--platform',
    '--build_mode',
    '--git_hash',
    '--enable_google_services',
    '--enable_native_detached_call_windows',
    '--no_pub',
    '--build_detail',
    '--intergalactic_url_preview_endpoint',
    '--intergalactic_url_preview_allowed_homeservers',
    '--enable_klipy_client',
    '--klipy_client_policy_id',
    '--klipy_client_channel',
    '--klipy_client_config_file',
    '--build_stage_timeout_minutes',
  };
  if (!options.keys.every(allowed.contains) ||
      options['--build_mode'] != 'debug')
    refuse('arguments');
  final platform = options['--platform'];
  if (platform != 'windows' && platform != 'android') refuse('target');
  for (final name in [
    '--enable_google_services',
    '--enable_native_detached_call_windows',
    '--no_pub',
  ]) {
    final v = options[name];
    if (v != null && v != 'true' && v != 'false') refuse('arguments');
  }
  final hash = options['--git_hash'];
  if (hash != null && !RegExp(r'^[a-fA-F0-9]{7,40}$').hasMatch(hash))
    refuse('source');
  final detail = options['--build_detail'];
  if (detail != null &&
      detail != 'google_services' &&
      detail != 'embedded_ntfy')
    refuse('detail');
  final endpoint = options['--intergalactic_url_preview_endpoint'] ?? '';
  final homeservers =
      options['--intergalactic_url_preview_allowed_homeservers'] ?? '';
  validateIntergalacticUrlPreviewConfig(
    endpoint: endpoint,
    allowedHomeservers: homeservers,
  );
  return [
    'build',
    platform == 'windows' ? 'windows' : 'apk',
    '--debug',
    if (options['--no_pub'] == 'true') '--no-pub',
    '--dart-define=BUILD_MODE=debug',
    '--dart-define=PLATFORM=$platform',
    '--dart-define=ENABLE_GOOGLE_SERVICES=${options['--enable_google_services'] ?? 'false'}',
    if (platform == 'windows')
      '--dart-define=ENABLE_NATIVE_DETACHED_CALL_WINDOWS=${options['--enable_native_detached_call_windows'] ?? 'true'}',
    if (hash != null) '--dart-define=GIT_HASH=$hash',
    if (detail != null) '--dart-define=BUILD_DETAIL=$detail',
    if (endpoint.isNotEmpty)
      '--dart-define=INTERGALACTIC_URL_PREVIEW_ENDPOINT=$endpoint',
    if (homeservers.isNotEmpty)
      '--dart-define=INTERGALACTIC_URL_PREVIEW_ALLOWED_HOMESERVERS=$homeservers',
  ];
}

Future<void> main(List<String> args) async {
  try {
    final options = parseKlipyOptions(args);
    final stageBudget = klipyBuildStageBudget(options);
    final arguments = debugFlutterArguments(options);
    final request = KlipyBuildRequest(
      platform: options['--platform']!,
      channel: 'debug',
      options: options,
      environment: Platform.environment,
    );
    exitCode = await runKlipyBuild(
      request: request,
      arguments: arguments,
      files: LocalKlipyBuildFiles(
        Directory.current,
        sourceRevision: options['--git_hash'] ?? 'unknown',
      ),
      child: (args, env, discard) =>
          flutterBuildChild(args, env, discard, stageBudget: stageBudget),
    );
  } on KlipyChildIncomplete {
    stderr.writeln(
      'Klipy build child cleanup unconfirmed; any owned input remains retained. Do not reuse until resolved.',
    );
    exit(75);
  } catch (_) {
    stderr.writeln(
      'Klipy-aware build refused; check policy and generated-asset state.',
    );
    exitCode = 64;
  }
}
