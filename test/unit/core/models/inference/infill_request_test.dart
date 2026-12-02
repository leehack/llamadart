import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test('LlamaInfillPattern exposes PSM and SPM ordering values', () {
    expect(LlamaInfillPattern.values, [
      LlamaInfillPattern.prefixSuffixMiddle,
      LlamaInfillPattern.suffixPrefixMiddle,
    ]);
  });

  test('LlamaInfillContextChunk implements value equality and toString', () {
    const a = LlamaInfillContextChunk(text: 'int x = 1;', filename: 'a.dart');
    const aCopy = LlamaInfillContextChunk(
      text: 'int x = 1;',
      filename: 'a.dart',
    );
    const b = LlamaInfillContextChunk(text: 'int x = 1;');
    const c = LlamaInfillContextChunk(text: 'int y = 2;', filename: 'a.dart');

    expect(a, equals(aCopy));
    expect(a.hashCode, equals(aCopy.hashCode));
    expect(a, isNot(equals(b)));
    expect(a, isNot(equals(c)));
    expect(b.filename, isNull);
    expect(a.toString(), contains('a.dart'));
    expect(b.toString(), contains('LlamaInfillContextChunk'));
  });
}
