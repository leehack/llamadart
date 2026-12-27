@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/src/hook/android_probe_elf.dart';
import 'package:test/test.dart';

import '../../support/android_probe_elf_fixture.dart';

void main() {
  late Directory directory;
  setUp(() => directory = Directory.systemTemp.createTempSync());
  tearDown(() => directory.deleteSync(recursive: true));

  test('refuses filter tags and an unterminated dynamic table', () {
    final core = File('${directory.path}/libllamadart.so');
    for (final tag in [0x7ffffffd, 0x7fffffff]) {
      final elf = androidProbeElfFixture();
      ByteData.sublistView(elf).setInt64(192, tag, Endian.little);
      core.writeAsBytesSync(elf);
      expect(readAndroidProbeElf(core.path), isNull);
    }
    final elf = androidProbeElfFixture();
    // End the segment before DT_NULL.
    ByteData.sublistView(elf).setUint64(152, 32, Endian.little);
    core.writeAsBytesSync(elf);
    expect(readAndroidProbeElf(core.path), isNull);
  });

  test(
    'a pinned dependency gaining GLOBAL or NODELETE fails the build check',
    () {
      final core = File('${directory.path}/libllamadart.so')
        ..writeAsBytesSync(androidProbeElfFixture(dependency: 'libprivate.so'));
      final private = File('${directory.path}/libprivate.so')
        ..writeAsBytesSync(androidProbeElfFixture());
      final files = {
        'libllamadart.so': core.path,
        'libprivate.so': private.path,
      };
      expect(() => verifyAndroidProbeLibraries(files), returnsNormally);
      for (final flag in [2, 8]) {
        private.writeAsBytesSync(androidProbeElfFixture(flags1: flag));
        expect(readAndroidProbeElf(private.path)?.unloadable, isFalse);
        expect(() => verifyAndroidProbeLibraries(files), throwsStateError);
      }
      private.writeAsBytesSync(androidProbeElfFixture(flags: 0x10));
      expect(() => verifyAndroidProbeLibraries(files), throwsStateError);
    },
  );

  test(
    'an incomplete ELF or missing private dependency admits no cold probe',
    () {
      final core = File('${directory.path}/libllamadart.so')
        ..writeAsBytesSync(androidProbeElfFixture(dependency: 'libprivate.so'));
      expect(readAndroidProbeElf(core.path, length: 250), isNull);
      expect(
        () => verifyAndroidProbeLibraries({'libllamadart.so': core.path}),
        throwsStateError,
      );
    },
  );
}
