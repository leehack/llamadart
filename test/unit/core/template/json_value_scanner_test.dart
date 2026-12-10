import 'package:llamadart/src/core/template/json_value_scanner.dart';
import 'package:test/test.dart';

void main() {
  for (final (input, consumed, complete) in [
    (
      ' \t\n\r{"nested":[{"quote":"a\\"b","slash":"a\\\\"},"} ]"]}<|end|>',
      ' \t\n\r{"nested":[{"quote":"a\\"b","slash":"a\\\\"},"} ]"]}',
      true,
    ),
    (r'["<|end|>",{"":"x"}]<|end|>', r'["<|end|>",{"":"x"}]', true),
    (r'"a\"<|end|>b\\"<|end|>', r'"a\"<|end|>b\\"', true),
    (' 42<|end|>', ' ', true),
    ('true<|end|>', '', true),
    ('null<|end|>', '', true),
    (r'{"note":"<|end|>', r'{"note":"<|end|>', false),
    ('  ', '  ', false),
  ]) {
    test('scans ${input.isEmpty ? 'empty input' : input} at every split', () {
      final whole = JsonValueScanner();
      expect(whole.consume(input), consumed.length);
      expect(whole.isComplete, complete);

      for (var i = 0; i <= input.length; i++) {
        final incremental = JsonValueScanner();
        final first = incremental.consume(input.substring(0, i));
        final second = incremental.consume(input.substring(i));
        expect(first + second, consumed.length, reason: 'split at $i');
        expect(incremental.isComplete, complete, reason: 'split at $i');
      }

      final offset = JsonValueScanner();
      expect(offset.consume('prefix$input', 6), 6 + consumed.length);
      expect(offset.isComplete, complete);
    });
  }
}
