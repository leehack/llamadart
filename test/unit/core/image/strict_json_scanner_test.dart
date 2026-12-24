import 'package:llamadart/src/core/image/strict_json_scanner.dart';
import 'package:test/test.dart';

void main() {
  test('decodes values and permits the same key in different objects', () {
    expect(
      decodeStrictImageJson(r'{"a":[{"a":null},{"a":"\u0022"}],"b":true}'),
      {
        'a': [
          {'a': null},
          {'a': '"'},
        ],
        'b': true,
      },
    );
  });

  test('rejects duplicate names including escaped equivalents', () {
    for (final source in [
      r'{"key":1,"key":2}',
      r'{"outer":[{"key":1,"\u006bey":2}]}',
    ]) {
      expect(() => decodeStrictImageJson(source), throwsFormatException);
    }
  });

  test('rejects malformed input and bounds nesting', () {
    expect(() => decodeStrictImageJson('{"missing":'), throwsFormatException);
    expect(
      () => decodeStrictImageJson('${'[' * 32}0${']' * 32}'),
      returnsNormally,
    );
    expect(
      () => decodeStrictImageJson('${'[' * 33}0${']' * 33}'),
      throwsFormatException,
    );
  });
}
