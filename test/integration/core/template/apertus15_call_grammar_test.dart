@TestOn('vm')
library;

import 'package:llamadart/src/core/template/tool_call_grammar_utils.dart';
import 'package:test/test.dart';

import '../../../support/apertus15_fixture.dart';
import '../../../support/gbnf_recognizer.dart';

void main() {
  for (final MapEntry(key: label, value: request)
      in apertus15Requests.entries) {
    final cases = request['grammar_cases'] as List?;
    if (cases == null) continue;
    test('$label matches compiled upstream grammar cases', () {
      final result = renderApertus15(label);
      expect(result.grammarLazy, request['grammar_lazy']);
      final grammar = GbnfRecognizer(result.grammar!);
      for (final entry in cases) {
        final output = entry['output'] as String;
        expect(grammar.accepts(output), entry['accepts'], reason: output);
      }
      expect(
        ToolCallGrammarUtils.keepsAppliedThroughThought(result.grammar!),
        !result.grammarLazy,
      );
    });
  }
}
