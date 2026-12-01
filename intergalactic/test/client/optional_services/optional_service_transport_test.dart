import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:intergalactic/client/optional_services/optional_service_transport.dart';

void main() {
  test('inactive default transport never resolves or sends', () async {
    expect(
      await OptionalServiceTransport().metadata(
        Uri.parse('https://optional-service.example.test/metadata'),
        account: 'synthetic',
        isCurrent: () => true,
      ),
      isNull,
    );
  });
  test('bounded strict JSON accepts braces in strings and depth eight', () {
    expect(
      parseOptionalServiceMetadata(
        utf8.encode('{"a":"{[}","b":[1,true,null]}'),
      ),
      {
        'a': '{[}',
        'b': [1, true, null],
      },
    );
    expect(
      parseOptionalServiceMetadata(utf8.encode('{"a":${'[' * 7}0${']' * 7}}')),
      isNotNull,
    );
  });
  test('escaped duplicate keys and malformed encodings fail closed', () {
    for (final input in [
      '{"a":1,"\\u0061":2}',
      '{"x":{"a":1,"a":2}}',
      '{"a":01}',
      '{}x',
      '[]',
      '{"a":"\\x00"}',
      '{"a":NaN}',
      '{"a":1,}',
    ]) {
      expect(
        parseOptionalServiceMetadata(utf8.encode(input)),
        isNull,
        reason: input,
      );
    }
    expect(
      parseOptionalServiceMetadata([123, 34, 97, 34, 58, 34, 255, 34, 125]),
      isNull,
    );
  });
  test('body and depth limits enforced before JSON allocation', () {
    expect(
      parseOptionalServiceMetadata(utf8.encode('{"a":${'[' * 8}0${']' * 8}}')),
      isNull,
    );
    expect(
      parseOptionalServiceMetadata(utf8.encode('{"a":"${'x' * 65536}"}')),
      isNull,
    );
  });
}
