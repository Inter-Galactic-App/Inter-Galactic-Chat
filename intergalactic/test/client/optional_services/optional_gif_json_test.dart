import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/optional_gif_json.dart';

void main() {
  Map<String, dynamic> parse(String text) =>
      parseOptionalGifJson(utf8.encode(text));
  test(
    'strict JSON accepts unknown fields without losing duplicate evidence',
    () {
      expect(parse('{"version":1,"unknown":{"a":true},"n":1.25}'), {
        'version': 1,
        'unknown': {'a': true},
        'n': 1.25,
      });
      for (final text in [
        '{"x":1,"\\u0078":2}',
        '{"unknown":{"a":1,"a":2}}',
        '\ufeff{}',
        '{} true',
        '[]',
        '{"a":"\\ud800"}',
        '{"a":"\\udc00"}',
        '{"n":1e999}',
        '{"n":01}',
      ]) {
        expect(() => parse(text), throwsFormatException, reason: text);
      }
      expect(parse('{"a":"\\ud83d\\ude80"}')['a'], '🚀');
      expect(
        () => parseOptionalGifJson([123, 34, 97, 34, 58, 34, 255, 34, 125]),
        throwsFormatException,
      );
    },
  );
  test(
    'JSON body, depth, nodes, string and numeric caps discriminate independently',
    () {
      expect(parse('{}${' ' * (524288 - 2)}'), isEmpty);
      expect(() => parse('{}${' ' * (524289 - 2)}'), throwsFormatException);
      String nested(int count) => '${'{"a":' * count}0${'}' * count}';
      expect(parse(nested(7)), isNotEmpty);
      expect(() => parse(nested(8)), throwsFormatException);
      expect(parse('${'{"a":' * 7}{}${'}' * 7}'), isNotEmpty);
      expect(() => parse('${'{"a":' * 8}{}${'}' * 8}'), throwsFormatException);
      String nodes(int count) => '{"a":[${List.filled(count, '0').join(',')}]}';
      expect(parse(nodes(4094)), isNotEmpty); // root + array + scalar nodes
      expect(() => parse(nodes(4095)), throwsFormatException);
      expect(parse(jsonEncode({'a': 'x' * 65536}))['a'], hasLength(65536));
      expect(
        () => parse(jsonEncode({'a': 'x' * 65537})),
        throwsFormatException,
      );
      expect(parse(jsonEncode({'a': '🚀' * 16384}))['a'], '🚀' * 16384);
      expect(
        () => parse(jsonEncode({'a': '🚀' * 16385})),
        throwsFormatException,
      );
      expect(parse('{"n":1.${'0' * 62}}')['n'], 1.0);
      expect(() => parse('{"n":1.${'0' * 63}}'), throwsFormatException);
    },
  );
}
