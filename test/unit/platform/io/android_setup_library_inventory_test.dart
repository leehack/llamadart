@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:llamadart/src/platform/io/android_setup_library_inventory.dart';
import 'package:test/test.dart';

import '../../../support/android_probe_elf_fixture.dart';

void main() {
  late Directory directory;
  setUp(() => directory = Directory.systemTemp.createTempSync());
  tearDown(() => directory.deleteSync(recursive: true));

  test(
    'discovers stored APK libraries and admits only unloadable closures',
    () {
      final archive = Archive()
        ..addFile(
          ArchiveFile.noCompress(
            'lib/arm64-v8a/libllamadart.so',
            512,
            androidProbeElfFixture(dependency: 'libggml.so'),
          ),
        )
        ..addFile(
          ArchiveFile.noCompress(
            'lib/arm64-v8a/libggml.so',
            512,
            androidProbeElfFixture(),
          ),
        )
        ..addFile(
          ArchiveFile.noCompress(
            'lib/arm64-v8a/libLiteRtLm.so',
            512,
            androidProbeElfFixture(flags1: 2),
          ),
        );
      final apk = File('${directory.path}/base.apk')
        ..writeAsBytesSync(ZipEncoder().encode(archive));
      final inventory = AndroidSetupLibraryInventory(
        null,
        Abi.androidArm64,
        appDirectory: directory.path,
      );
      expect(inventory.packaging('libLiteRtLm.so'), 'apk_backed');
      expect(inventory.coldPath('libLiteRtLm.so'), isNull);
      expect(
        inventory.coldPath('libllamadart.so'),
        '${apk.path}!/lib/arm64-v8a/libllamadart.so',
      );
    },
  );

  test(
    'selects the app from mixed APK maps without exposing the package name',
    () {
      const app = '/data/app/~~token/com.example.app-token';
      const test = '/data/app/~~token/com.example.app.test-token';
      const maps =
          '0000-0001 r--p 000 00:00 1 $test/base.apk\n'
          '0001-0002 r--p 000 00:00 2 $app/base.apk';
      expect(
        androidMappedAppDirectory(maps, 'com.example.app:worker\u0000'),
        app,
      );
      expect(androidMappedAppDirectory(maps, 'com.other.app'), isNull);
      expect(androidMappedAppDirectory(maps, null), isNull);
    },
  );

  test('verifies extracted dependencies, rejecting an unsafe sidecar', () {
    final lib = Directory('${directory.path}/lib/arm64')
      ..createSync(recursive: true);
    final core = File('${lib.path}/libllamadart.so')
      ..writeAsBytesSync(androidProbeElfFixture(dependency: 'libggml.so'));
    final dep = File('${lib.path}/libggml.so')
      ..writeAsBytesSync(androidProbeElfFixture(flags1: 8));
    final inventory = AndroidSetupLibraryInventory(
      null,
      Abi.androidArm64,
      appDirectory: directory.path,
    );
    expect(inventory.packaging('libllamadart.so'), 'extracted_jnilibs');
    expect(inventory.coldPath('libllamadart.so'), isNull);
    dep.writeAsBytesSync(androidProbeElfFixture());
    expect(inventory.coldPath('libllamadart.so'), core.path);
  });
}
