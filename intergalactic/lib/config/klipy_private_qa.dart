import 'package:intergalactic/client/components/gif/klipy_v2_client.dart';
import 'build_config.dart';
import 'klipy_qa_environment.dart';

/// One process-lifetime capability shared by availability and the GIF factory.
/// The designated runtime key is never read when mode/target is disabled.
final class KlipyPrivateQa {
  static final current = KlipyPrivateQa.resolve(
    enabled: BuildConfig.ENABLE_KLIPY_PRIVATE_QA,
    windows: isKlipyQaWindows,
    readRuntimeKey: readKlipyQaRuntimeKey,
  );
  final KlipyV2Client? client;
  bool get available => client != null;
  const KlipyPrivateQa._(this.client);

  static KlipyPrivateQa resolve({
    required bool enabled,
    required bool windows,
    required String? Function() readRuntimeKey,
  }) {
    if (!enabled || !windows) return const KlipyPrivateQa._(null);
    try {
      final key = readRuntimeKey();
      if (key == null || key.isEmpty || key.length > 512)
        return const KlipyPrivateQa._(null);
      return KlipyPrivateQa._(KlipyV2Client(credential: key));
    } catch (_) {
      return const KlipyPrivateQa._(null);
    }
  }

  @override
  String toString() => 'KlipyPrivateQa(credential redacted)';
}
