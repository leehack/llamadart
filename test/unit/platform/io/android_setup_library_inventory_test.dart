@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:llamadart/src/platform/io/android_setup_library_inventory.dart';
import 'package:test/test.dart';

import '../../../support/android_probe_elf_fixture.dart';

void main() {
  late Directory directory;
  setUp(() => directory = Directory.systemTemp.createTempSync());
  tearDown(() => directory.deleteSync(recursive: true));

  String hostPath(String relative) =>
      '${directory.path}/$relative'.replaceAll('/', Platform.pathSeparator);

  Uint8List storedLibrary() {
    final library = androidProbeElfFixture();
    return Uint8List.fromList(
      ZipEncoder().encode(
        Archive()..addFile(
          ArchiveFile.noCompress(
            'lib/arm64-v8a/libllamadart.so',
            library.length,
            library,
          ),
        ),
      ),
    );
  }

  AndroidSetupLibraryInventory read() => AndroidSetupLibraryInventory(
    null,
    Abi.androidArm64,
    appDirectory: directory.path,
  );

  test('only a readable base and every split can prove absence', () {
    final apk = File('${directory.path}/base.apk');
    expect(read().isComplete, isFalse);
    apk.writeAsBytesSync(storedLibrary());
    expect(read().isComplete, isTrue);
    final split = File('${directory.path}/split_config.apk')
      ..writeAsStringSync('truncated split');
    final inventory = read();
    expect(inventory.isComplete, isFalse);
    expect(inventory.packaging('libllamadart.so'), 'apk_backed');
    split.deleteSync();
    Link('${directory.path}/lib').createSync('${directory.path}/missing');
    expect(read().isComplete, isFalse);
  }, skip: Platform.isWindows);

  test(
    'duplicate APK library names have packaging but no safe loader path',
    () {
      for (final name in ['base.apk', 'split_config.apk']) {
        File('${directory.path}/$name').writeAsBytesSync(storedLibrary());
      }
      final inventory = read();
      expect(inventory.isComplete, isTrue);
      expect(inventory.packaging('libllamadart.so'), 'apk_backed');
      expect(inventory.coldPath('libllamadart.so'), isNull);
    },
  );

  test('incomplete APK directory counts cannot establish absence', () {
    final zip = storedLibrary();
    ByteData.sublistView(zip)
      ..setUint16(zip.length - 14, 2, Endian.little)
      ..setUint16(zip.length - 12, 2, Endian.little);
    File('${directory.path}/base.apk').writeAsBytesSync(zip);
    expect(read().isComplete, isFalse);
  });

  test('an unreadable extracted directory cannot establish absence', () {
    if (Process.runSync('id', ['-u']).stdout.toString().trim() == '0') {
      markTestSkipped('Root can list unreadable directories');
      return;
    }
    File(hostPath('base.apk')).writeAsBytesSync(storedLibrary());
    final native = Directory(hostPath('lib/arm64'))
      ..createSync(recursive: true);
    expect(Process.runSync('chmod', ['000', native.path]).exitCode, 0);
    try {
      expect(read().isComplete, isFalse);
    } finally {
      expect(Process.runSync('chmod', ['700', native.path]).exitCode, 0);
    }
  }, skip: Platform.isWindows);

  test('an extracted non-file library entry cannot establish absence', () {
    File(hostPath('base.apk')).writeAsBytesSync(storedLibrary());
    Directory(hostPath('lib/arm64/libodd.so')).createSync(recursive: true);
    expect(read().isComplete, isFalse);
  });

  test('an invalid local ZIP header cannot establish absence', () {
    final zip = storedLibrary();
    ByteData.sublistView(zip).setUint32(0, 0, Endian.little);
    File(hostPath('base.apk')).writeAsBytesSync(zip);
    final inventory = read();
    expect(inventory.isComplete, isFalse);
    expect(inventory.packaging('libllamadart.so'), 'apk_backed');
    expect(inventory.coldPath('libllamadart.so'), isNull);
  });

  test('a ZIP central directory overlapping the end record is incomplete', () {
    final zip = storedLibrary();
    final fields = ByteData.sublistView(zip);
    final offset = fields.getUint32(zip.length - 6, Endian.little);
    fields.setUint32(
      zip.length - 10,
      zip.length - 22 - offset + 1,
      Endian.little,
    );
    File(hostPath('base.apk')).writeAsBytesSync(zip);
    final inventory = read();
    expect(inventory.isComplete, isFalse);
    expect(inventory.packaging('libllamadart.so'), 'apk_backed');
  });

  test('a compressed entry cannot be admitted by inspecting its raw bytes', () {
    final zip = storedLibrary();
    final fields = ByteData.sublistView(zip);
    final centralOffset = fields.getUint32(zip.length - 6, Endian.little);
    // Mark ELF bytes as compressed so inspecting the raw bytes would admit them.
    fields.setUint16(8, 8, Endian.little);
    fields.setUint16(centralOffset + 10, 8, Endian.little);
    File('${directory.path}/base.apk').writeAsBytesSync(zip);
    final inventory = read();
    expect(inventory.packaging('libllamadart.so'), 'apk_backed');
    expect(inventory.coldPath('libllamadart.so'), isNull);
  });

  test('stored APK native bytes can start after local extra-field padding', () {
    final zip = storedLibrary();
    final header = ByteData.sublistView(zip);
    final start = 30 + header.getUint16(26, Endian.little);
    final centralOffset = header.getUint32(zip.length - 6, Endian.little);
    final padding = Uint8List(20)
      ..[0] = 0x35
      ..[1] = 0xd9
      ..[2] = 16;
    final padded = Uint8List.fromList([
      ...zip.take(start),
      ...padding,
      ...zip.skip(start),
    ]);
    ByteData.sublistView(padded)
      ..setUint16(
        28,
        header.getUint16(28, Endian.little) + padding.length,
        Endian.little,
      )
      ..setUint32(
        padded.length - 6,
        centralOffset + padding.length,
        Endian.little,
      );
    final apk = File(hostPath('base.apk'))..writeAsBytesSync(padded);
    expect(
      read().coldPath('libllamadart.so'),
      '${apk.path}!/lib/arm64-v8a/libllamadart.so',
    );
  });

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
      final apk = File(hostPath('base.apk'))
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
    Directory(hostPath('lib/arm64')).createSync(recursive: true);
    final core = File(hostPath('lib/arm64/libllamadart.so'))
      ..writeAsBytesSync(androidProbeElfFixture(dependency: 'libggml.so'));
    final dep = File(hostPath('lib/arm64/libggml.so'))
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
