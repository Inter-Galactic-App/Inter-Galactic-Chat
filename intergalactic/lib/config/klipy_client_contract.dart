import '../client/optional_services/optional_gif_json.dart';

const klipyPolicyId = 'ig.klipy.windows-client.v1';
const klipyPolicyAsset = 'assets/config/klipy_client.policy.json';
const klipyBuildAsset = 'assets/config/klipy_client.build.json';
const klipyConfigLimit = 8192;

enum KlipyConfigFailure { invalid, unavailable, target, conflict, timeout }

final class KlipyConfigException implements Exception {
  const KlipyConfigException(this.reason);
  final KlipyConfigFailure reason;
  @override
  String toString() => 'Klipy configuration refused (${reason.name})';
}

Never klipyInvalid() =>
    throw const KlipyConfigException(KlipyConfigFailure.invalid);

Map<String, dynamic> klipyObject(List<int> bytes, Set<String> fields) {
  try {
    if (bytes.length > klipyConfigLimit) klipyInvalid();
    final map = parseOptionalGifJson(bytes);
    if (map.length != fields.length || !map.keys.every(fields.contains)) {
      klipyInvalid();
    }
    return map;
  } catch (_) {
    klipyInvalid();
  }
}

String _string(Map<String, dynamic> value, String name) {
  final result = value[name];
  if (result is! String) klipyInvalid();
  return result;
}

String _key(Map<String, dynamic> value) {
  final key = _string(value, 'key');
  if (!RegExp(r'^[\x21-\x7e]{1,512}$').hasMatch(key)) klipyInvalid();
  return key;
}

final class KlipyClientPolicy {
  const KlipyClientPolicy._(this.channels, this.approved);
  final Set<String> channels;
  final bool approved;

  factory KlipyClientPolicy.parse(List<int> bytes) {
    final v = klipyObject(bytes, {
      'schema',
      'policyId',
      'classification',
      'platform',
      'channels',
      'approved',
      'approvalRef',
    });
    final channels = v['channels'];
    if (_string(v, 'schema') != 'intergalactic.klipyClientPolicy/1' ||
        _string(v, 'policyId') != klipyPolicyId ||
        _string(v, 'platform') != 'windows' ||
        v['approved'] is! bool ||
        channels is! List ||
        !channels.every((c) => c == 'debug' || c == 'release') ||
        channels.toSet().length != channels.length)
      klipyInvalid();
    final classification = _string(v, 'classification');
    final ref = _string(v, 'approvalRef');
    final approved = v['approved'] == true;
    if (approved) {
      if (classification != 'distributable-client' ||
          channels.isEmpty ||
          !RegExp(r'^[a-zA-Z0-9._:/-]{1,256}$').hasMatch(ref))
        klipyInvalid();
    } else if (classification != 'unclassified' ||
        channels.isNotEmpty ||
        ref.isNotEmpty) {
      klipyInvalid();
    }
    return KlipyClientPolicy._(
      Set.unmodifiable(channels.cast<String>()),
      approved,
    );
  }

  void require(String policyId, String platform, String channel) {
    if (platform != 'windows' || (channel != 'debug' && channel != 'release')) {
      throw const KlipyConfigException(KlipyConfigFailure.target);
    }
    if (policyId != klipyPolicyId) klipyInvalid();
    if (!approved || !channels.contains(channel)) {
      throw const KlipyConfigException(KlipyConfigFailure.unavailable);
    }
  }
}

final class KlipyClientPayload {
  const KlipyClientPayload._(this.key);
  final String key;

  factory KlipyClientPayload.input(List<int> bytes) {
    final v = klipyObject(bytes, {
      'schema',
      'policyId',
      'classification',
      'key',
    });
    _metadata(v, 'intergalactic.klipyClientInput/1');
    return KlipyClientPayload._(_key(v));
  }

  factory KlipyClientPayload.build(List<int> bytes, String channel) {
    final v = klipyObject(bytes, {
      'schema',
      'policyId',
      'classification',
      'platform',
      'channel',
      'key',
    });
    _metadata(v, 'intergalactic.klipyClientBuild/1');
    if (_string(v, 'platform') != 'windows' ||
        _string(v, 'channel') != channel ||
        (channel != 'debug' && channel != 'release'))
      klipyInvalid();
    return KlipyClientPayload._(_key(v));
  }

  static void _metadata(Map<String, dynamic> v, String schema) {
    if (_string(v, 'schema') != schema ||
        _string(v, 'policyId') != klipyPolicyId ||
        _string(v, 'classification') != 'distributable-client')
      klipyInvalid();
  }

  Map<String, String> buildJson(String channel) => {
    'schema': 'intergalactic.klipyClientBuild/1',
    'policyId': klipyPolicyId,
    'classification': 'distributable-client',
    'platform': 'windows',
    'channel': channel,
    'key': key,
  };

  @override
  String toString() => 'KlipyClientPayload(redacted)';
}
