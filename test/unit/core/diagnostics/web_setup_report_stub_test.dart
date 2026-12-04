@TestOn('vm')
library;

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test('Web collector directs non-Web callers to the desktop report', () async {
    await expectLater(
      collectLlamaWebSetupReport,
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'scope and desktop guidance',
          allOf(
            contains('Web'),
            contains('collectLlamaRuntimeSetupReport'),
            contains('dart run llamadart:doctor'),
          ),
        ),
      ),
    );
  });
}
