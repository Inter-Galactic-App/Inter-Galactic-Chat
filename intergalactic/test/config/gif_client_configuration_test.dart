import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/config/gif_client_configuration.dart';

void main() {
  Map<String, dynamic> fixture() => {
    'schema': GifClientConfiguration.schema,
    'version': 1,
    'server_name': 'example.org:8448',
    'revision': 'fixture-1',
    'provider': 'klipy',
    'api_family': 'klipy-compatible-v2',
    'policy_revision': 'klipy.direct.v1',
    'credential_class': 'public-client',
    'client_key': 'NOT_A_REAL_KEY_TEST_ONLY',
    'platforms': ['windows'],
    'channels': ['debug'],
    'cache_ttl_seconds': 300,
  };
  GifClientConfiguration parse(Map<String, dynamic> value) =>
      GifClientConfiguration.parse(
        utf8.encode(jsonEncode(value)),
        serverName: 'example.org:8448',
        platform: 'windows',
        channel: 'debug',
      );

  test('exact public tuples parse and retain no mutable collections', () {
    for (final provider in ['klipy', 'giphy']) {
      final value = fixture();
      if (provider == 'giphy') {
        value['provider'] = 'giphy';
        value['api_family'] = 'giphy-v1';
        value['policy_revision'] = 'giphy.direct.v1';
      }
      final config = parse(value);
      expect(config.provider, provider);
      expect(config.cacheTtl, const Duration(seconds: 300));
      expect(config.copy().hasSameConfigurationAs(config), isTrue);
      expect(() => config.platforms.add('web'), throwsUnsupportedError);
      expect(config.toString(), isNot(contains(value['client_key'])));
    }
  });

  test('server binding includes explicit full Matrix port', () {
    expect(
      () => parse({...fixture(), 'server_name': 'example.org'}),
      throwsFormatException,
    );
    expect(
      () => parse({...fixture(), 'server_name': 'example.org:443'}),
      throwsFormatException,
    );
  });

  test('required exact fields and coherent provider family are enforced', () {
    for (final key in fixture().keys) {
      final value = fixture()..remove(key);
      expect(() => parse(value), throwsFormatException, reason: key);
    }
    for (final change in <Map<String, dynamic>>[
      {'extra': true},
      {'version': 1.0},
      {'schema': 'other'},
      {'credential_class': 'server-only'},
      {'provider': 'unknown'},
      {'provider': 'giphy'},
      {'api_family': 'giphy-v1'},
      {'policy_revision': 'giphy.direct.v1'},
      {'revision': ''},
      {'revision': List.filled(65, 'r').join()},
    ]) {
      expect(() => parse({...fixture(), ...change}), throwsFormatException);
    }
  });

  test(
    'printable key and TTL boundaries are exact without value-bearing errors',
    () {
      for (final size in [1, 512]) {
        expect(
          parse({
            ...fixture(),
            'client_key': List.filled(size, 'k').join(),
          }).credential.length,
          size,
        );
      }
      for (final key in [
        '',
        List.filled(513, 'k').join(),
        'a b',
        'a\nb',
        'é',
      ]) {
        expect(
          () => parse({...fixture(), 'client_key': key}),
          throwsFormatException,
        );
      }
      for (final ttl in [1, 3600]) {
        expect(
          parse({...fixture(), 'cache_ttl_seconds': ttl}).cacheTtl.inSeconds,
          ttl,
        );
      }
      for (final ttl in [0, 3601, 1.0, '300', null]) {
        expect(
          () => parse({...fixture(), 'cache_ttl_seconds': ttl}),
          throwsFormatException,
        );
      }
    },
  );

  test('platform and channel arrays are finite unique and target bound', () {
    for (final change in <Map<String, dynamic>>[
      {'platforms': []},
      {
        'platforms': ['windows', 'windows'],
      },
      {
        'platforms': ['windows', 'other'],
      },
      {
        'platforms': ['android'],
      },
      {'channels': []},
      {
        'channels': ['debug', 'debug'],
      },
      {
        'channels': ['release'],
      },
      {
        'channels': ['profile'],
      },
    ]) {
      expect(() => parse({...fixture(), ...change}), throwsFormatException);
    }
    expect(
      parse({
        ...fixture(),
        'platforms': ['windows', 'web'],
        'channels': ['debug', 'release'],
      }).channels.length,
      2,
    );
  });

  test(
    'raw size UTF-8 duplicate and BOM evidence is checked before decoding',
    () {
      final text = jsonEncode(fixture());
      final padded = '${' ' * (8192 - utf8.encode(text).length)}$text';
      expect(
        GifClientConfiguration.parse(
          utf8.encode(padded),
          serverName: 'example.org:8448',
          platform: 'windows',
          channel: 'debug',
        ).provider,
        'klipy',
      );
      for (final bytes in [
        utf8.encode(' $padded'),
        [0xff],
        utf8.encode('\ufeff$text'),
        utf8.encode('{"version":1,${text.substring(1)}'),
        utf8.encode('{"ver\\u0073ion":1,${text.substring(1)}'),
      ]) {
        expect(
          () => GifClientConfiguration.parse(
            bytes,
            serverName: 'example.org:8448',
            platform: 'windows',
            channel: 'debug',
          ),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'decoded input also rejects excessive depth nodes and nonfinite numbers',
    () {
      for (final value in [
        {
          ...fixture(),
          'extra': {
            'a': {
              'b': {'c': true},
            },
          },
        },
        {...fixture(), 'extra': List.filled(65, true)},
        {...fixture(), 'cache_ttl_seconds': double.infinity},
      ]) {
        expect(
          () => GifClientConfiguration.fromJson(
            value,
            serverName: 'example.org:8448',
            platform: 'windows',
            channel: 'debug',
          ),
          throwsFormatException,
        );
      }
    },
  );
}
