import 'dart:async';
import 'package:flutter/services.dart';
import '../client/components/gif/klipy_v2_client.dart';
import 'build_config.dart';
import 'klipy_client_contract.dart';
import 'klipy_private_qa.dart';
import 'klipy_qa_environment.dart' show isKlipyQaWindows;

typedef KlipyAssetReader = Future<List<int>> Function(String path);

final class KlipyBuildCapability {
  const KlipyBuildCapability._(this.client, this.reason);
  const KlipyBuildCapability.unavailable([KlipyConfigFailure? reason])
    : this._(null, reason);
  final KlipyV2Client? client;
  final KlipyConfigFailure? reason;
  bool get available => client != null;
  @override
  String toString() => 'KlipyBuildCapability(available: $available)';
}

/// Single-settlement resolver. A timed-out read cannot later publish a client.
final class KlipyBuildResolver {
  Future<KlipyBuildCapability>? _pending;
  bool _expired = false;
  KlipyBuildCapability current = const KlipyBuildCapability.unavailable();

  Future<KlipyBuildCapability> initialize({
    required bool enabled,
    required bool windows,
    required bool privateQa,
    required String policyId,
    required String channel,
    required KlipyAssetReader read,
    Duration budget = const Duration(seconds: 2),
  }) => _pending ??=
      _initialize(enabled, windows, privateQa, policyId, channel, read)
          .timeout(
            budget,
            onTimeout: () {
              _expired = true;
              return const KlipyBuildCapability.unavailable(
                KlipyConfigFailure.timeout,
              );
            },
          )
          .then((value) => current = value);

  Future<KlipyBuildCapability> _initialize(
    bool enabled,
    bool windows,
    bool privateQa,
    String policyId,
    String channel,
    KlipyAssetReader read,
  ) async {
    try {
      if (!enabled) return const KlipyBuildCapability.unavailable();
      if (privateQa)
        throw const KlipyConfigException(KlipyConfigFailure.conflict);
      if (!windows ||
          policyId != klipyPolicyId ||
          (channel != 'debug' && channel != 'release')) {
        throw const KlipyConfigException(KlipyConfigFailure.target);
      }
      final policy = KlipyClientPolicy.parse(await read(klipyPolicyAsset));
      if (_expired)
        return const KlipyBuildCapability.unavailable(
          KlipyConfigFailure.timeout,
        );
      policy.require(policyId, 'windows', channel);
      final payload = KlipyClientPayload.build(
        await read(klipyBuildAsset),
        channel,
      );
      if (_expired)
        return const KlipyBuildCapability.unavailable(
          KlipyConfigFailure.timeout,
        );
      return KlipyBuildCapability._(
        KlipyV2Client(credential: payload.key),
        null,
      );
    } on KlipyConfigException catch (e) {
      return KlipyBuildCapability.unavailable(e.reason);
    } catch (_) {
      return const KlipyBuildCapability.unavailable(KlipyConfigFailure.invalid);
    }
  }
}

final class KlipyBuildClient {
  static final _resolver = KlipyBuildResolver();
  static KlipyBuildCapability get current => _resolver.current;
  static Future<KlipyBuildCapability> initialize(AssetBundle bundle) =>
      _resolver.initialize(
        enabled: BuildConfig.ENABLE_KLIPY_DISTRIBUTABLE_CLIENT,
        windows: isKlipyQaWindows,
        privateQa: BuildConfig.ENABLE_KLIPY_PRIVATE_QA,
        policyId: BuildConfig.KLIPY_CLIENT_POLICY_ID,
        channel: BuildConfig.KLIPY_CLIENT_CHANNEL,
        read: (path) async {
          final bytes = await bundle.load(path);
          if (bytes.lengthInBytes > klipyConfigLimit) klipyInvalid();
          return bytes.buffer.asUint8List(
            bytes.offsetInBytes,
            bytes.lengthInBytes,
          );
        },
      );

  /// Failed product mode never consults private runtime keys, even if both flags
  /// were supplied by an unsupported manual build.
  static KlipyV2Client? get selectedClient =>
      BuildConfig.ENABLE_KLIPY_DISTRIBUTABLE_CLIENT
      ? current.client
      : KlipyPrivateQa.current.client;
  static bool get privateQaAvailable =>
      !BuildConfig.ENABLE_KLIPY_DISTRIBUTABLE_CLIENT &&
      KlipyPrivateQa.current.available;
}
