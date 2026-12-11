@TestOn('vm')
library;

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/context_shift.dart';
import 'package:test/test.dart';

void main() {
  for (final (keepTokens, discardTokens, promptTokens, bos, keep, discard)
      in const [
        (0, null, 15, true, 1, 127),
        (0, null, 15, false, 0, 128),
        (-1, null, 11, true, 11, 122),
        (3, null, 11, true, 4, 126),
        (0, 5, 11, true, 1, 5),
        (1000, 1000, 15, true, 252, 3),
        (-1, null, 256, true, 252, 2),
        (-1, null, 6, true, 6, 125),
        (9223372036854775807, null, 15, true, 252, 2),
      ]) {
    test(
      'keep=$keepTokens discard=$discardTokens prompt=$promptTokens BOS=$bos',
      () {
        expect(
          contextShiftRange(
            capacity: 256,
            promptTokens: promptTokens,
            startsWithBos: bos,
            shift: ContextShift(
              keepTokens: keepTokens,
              discardTokens: discardTokens,
            ),
          ),
          (keep: keep, discard: discard),
        );
      },
    );
  }
}
