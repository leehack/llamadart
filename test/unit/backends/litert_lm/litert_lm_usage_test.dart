@TestOn('vm && (mac-os || linux)')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/backends/litert_lm/litert_lm_usage.dart';
import 'package:test/test.dart';

void main() {
  late Directory directory;

  Future<DynamicLibrary> compile(String name, [String? define]) async {
    final path = '${directory.path}/$name.${Platform.isMacOS ? 'dylib' : 'so'}';
    final result = await Process.run('cc', [
      '-shared',
      '-fPIC',
      if (define != null) '-D$define',
      'test/fixtures/litert_lm/usage.c',
      '-o',
      path,
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    return DynamicLibrary.open(path);
  }

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('litert_usage_');
  });
  tearDownAll(() => directory.delete(recursive: true));

  test(
    'decodes signed counts only when the runtime reports availability',
    () async {
      final library = await compile('usage');
      expect(sizeOf<NativeLiteRtLmUsage>(), 32);
      final read = liteRtLmUsageReader(library)!;
      final mode = library
          .lookupFunction<Void Function(Int), void Function(int)>(
            'fixture_usage_mode',
          );
      expect(read(nullptr), (
        promptTokens: 27,
        completionTokens: 3,
        cachedPromptTokens: null,
      ));
      for (final unavailable in [1, 2, 3, 5]) {
        mode(unavailable);
        expect(read(nullptr), isNull, reason: 'fixture mode $unavailable');
      }
      mode(4);
      expect(read(nullptr), (
        promptTokens: 27,
        completionTokens: 3,
        cachedPromptTokens: 7,
      ));
      mode(6);
      expect(read(nullptr)?.completionTokens, 0);
    },
  );

  for (final define in [
    'USAGE_ABI=0',
    'USAGE_ABI=2',
    'USAGE_SIZE=24',
    'OMIT_USAGE_GETTER',
  ]) {
    test('refuses usage with $define', () async {
      final library = await compile(define, define);
      expect(liteRtLmUsageReader(library), isNull);
    });
  }
}
