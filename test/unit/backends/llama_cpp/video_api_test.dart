@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/video_api.dart';
import 'package:test/test.dart';

import '../../../support/fake_mtmd.dart';

void main() {
  late DynamicLibrary library;
  setUpAll(() async => library = await openVideoSessionFixture());

  test('admits v1 only and resolves all native exports before use', () {
    final configure = library
        .lookupFunction<
          Void Function(Int, Int, Int),
          void Function(int, int, int)
        >('configure_video');
    final lookedUp = <String>[];
    configure(1, 0, 7);
    expect(
      VideoApi.tryResolve(
        isWindows: Platform.isWindows,
        symbol: (name) {
          lookedUp.add(name);
          return library.lookup(name);
        },
      ),
      isNotNull,
    );
    expect(lookedUp, hasLength(11));
    for (final missing in lookedUp) {
      expect(
        VideoApi.tryResolve(
          isWindows: Platform.isWindows,
          symbol: (name) {
            if (name == missing) throw ArgumentError(name);
            return library.lookup(name);
          },
        ),
        isNull,
        reason: missing,
      );
    }

    for (final version in [0, 2]) {
      configure(version, 0, 7);
      expect(
        VideoApi.tryResolve(
          isWindows: Platform.isWindows,
          symbol: library.lookup,
        ),
        isNull,
      );
    }
  });
}
