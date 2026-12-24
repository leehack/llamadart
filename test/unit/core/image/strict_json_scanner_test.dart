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

  test('decodes non-finite values while preserving JSON strings', () {
    final config =
        decodeDiffusersSchedulerJson(
              r'{"values":[NaN,Infinity,-Infinity],"Infinity":"NaN",'
              r'"text":"quote: \"Infinity\" and -Infinity",'
              r'"marker":"\u0023diffusers-nonfinite-0"}',
            )
            as Map<String, dynamic>;
    final values = config['values'] as List<dynamic>;
    expect((values.first as double).isNaN, isTrue);
    expect(values.skip(1), [double.infinity, double.negativeInfinity]);
    expect(config['Infinity'], 'NaN');
    expect(config['text'], 'quote: "Infinity" and -Infinity');
    expect(config['marker'], '#diffusers-nonfinite-0');
  });

  test('requires complete non-finite tokens in value positions', () {
    for (final json in [
      '{Infinity: 0}',
      '{NaN : Infinity}',
      '[Infinity0]',
      '[-NaN]',
      '{"key": "Infinity}',
      r'{"key":NaN,"\u006bey":Infinity}',
      'NaNNaNNaN',
    ]) {
      expect(() => decodeDiffusersSchedulerJson(json), throwsFormatException);
    }
    expect(decodeDiffusersSchedulerJson('-Infinity'), double.negativeInfinity);
    expect(() => decodeStrictImageJson('[-Infinity]'), throwsFormatException);
  });
}
