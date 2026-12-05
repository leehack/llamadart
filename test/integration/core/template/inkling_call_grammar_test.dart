@TestOn('vm')
library;

import 'package:test/test.dart';

import '../../../support/gbnf_recognizer.dart';
import '../../../support/inkling_upstream.dart';

void main() {
  for (final MapEntry(key: version, value: oracle)
      in inklingUpstreamVersions.entries) {
    final source = inklingTemplate(version);
    for (final MapEntry(key: mode, value: expected)
        in (oracle['modes'] as Map<String, dynamic>).entries) {
      final cases = expected['grammarCases'] as List<dynamic>?;
      if (cases == null) continue;
      test('Inkling $version $mode grammar matches upstream validator', () {
        final result = renderInkling(source, mode);
        expect(result.grammarLazy, isFalse);
        expect(result.grammarTriggers, isEmpty);
        final grammar = GbnfRecognizer(result.grammar!);
        for (final row in cases) {
          expect(
            grammar.accepts(row['input'] as String),
            row['accepted'],
            reason: row['case'] as String,
          );
        }
      });
    }
  }
}
