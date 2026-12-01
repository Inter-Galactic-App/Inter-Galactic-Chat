import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/config/build_config.dart';
import 'package:intergalactic/config/gif_api_key_store.dart';
import 'package:intergalactic/config/klipy_build_client.dart';
import 'package:intergalactic/config/klipy_client_contract.dart';
import 'package:intergalactic/config/klipy_qa_environment.dart';
import 'klipy_build_client_test.dart' as fixture;

class Bundle extends CachingAssetBundle {
  final reads = <String>[];
  @override
  Future<ByteData> load(String key) async {
    reads.add(key);
    final data = fixture.bytes(
      key == klipyPolicyAsset ? fixture.policy() : fixture.payload(),
    );
    return ByteData.sublistView(Uint8List.fromList(data));
  }
}

void main() {
  test(
    'production initialization, availability and factory share one capability',
    () async {
      final bundle = Bundle();
      final result = await KlipyBuildClient.initialize(bundle);
      final enabled = BuildConfig.ENABLE_KLIPY_DISTRIBUTABLE_CLIENT;
      final conflict = BuildConfig.ENABLE_KLIPY_PRIVATE_QA;
      if (enabled && !conflict && isKlipyQaWindows) {
        expect(result.available, true);
        expect(bundle.reads, [klipyPolicyAsset, klipyBuildAsset]);
        expect(GifApiKeyStore.hasApprovedDirectClient, true);
        expect(identical(KlipyBuildClient.selectedClient, result.client), true);
      } else {
        expect(bundle.reads, isEmpty);
        expect(result.available, false);
        expect(GifApiKeyStore.hasApprovedDirectClient, false);
        expect(KlipyBuildClient.selectedClient, isNull);
      }
      expect(
        identical(await KlipyBuildClient.initialize(Bundle()), result),
        true,
      );
    },
  );
}
