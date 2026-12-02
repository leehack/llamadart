@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/hook/openvino_sidecar_manifest.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../support/openvino_sidecar_fixture.dart';

void main() {
  const manifestName = 'llamadart-sidecar.json';
  final invalid = throwsA(isA<OpenVinoSidecarManifestException>());
  final archive = openVinoArchiveFiles();
  late Map<String, Object?> manifest;

  setUp(() {
    manifest =
        jsonDecode(utf8.decode(archive[manifestName]!)) as Map<String, Object?>;
  });

  test('accepts the pinned schema and informational build identity', () {
    manifest['build_identity'] = 'different;backends=cpu,openvino;options=new';
    final parsed = OpenVinoSidecarManifest.parse(jsonEncode(manifest));
    expect(
      parsed.files.map((entry) => entry.name),
      unorderedEquals(openVinoFiles),
    );
    expect(parsed.notices.keys, unorderedEquals(openVinoNotices));
  });

  for (final MapEntry(:key, :value) in {
    'schema': 2,
    'bundle': 'linux-arm64',
    'backend': 'vulkan',
    'module': 'libggml-openvino.so',
    'owner_api_version': 2,
    'shim_abi': 2,
    'build_identity': '',
    'llama_cpp_commit': '',
    'ggml_backend_api_version': 0,
    'glibc_floor': '',
    'openvino': {'version': '1', 'archive_sha256': 'invalid'},
    'devices': ['CPU'],
    'notices': [],
  }.entries) {
    test('rejects invalid $key', () {
      manifest[key] = value;
      expect(
        () => OpenVinoSidecarManifest.parse(jsonEncode(manifest)),
        invalid,
      );
    });
  }

  for (final name in ['plugins.xml', 'libOpenCL.so.1', 'libtbb.so.12']) {
    test('requires $name in the manifest', () {
      (manifest['files']! as List).removeWhere(
        (Object? entry) => (entry! as Map)['name'] == name,
      );
      expect(
        () => OpenVinoSidecarManifest.parse(jsonEncode(manifest)),
        invalid,
      );
    });
  }

  for (final name in [
    '../plugins.xml',
    'libggml-openvino.so',
    'libtbb.so.12',
  ]) {
    test('rejects a forbidden or duplicate runtime filename $name', () {
      final files = manifest['files']! as List;
      files.add({...files.first as Map, 'name': name});
      expect(
        () => OpenVinoSidecarManifest.parse(jsonEncode(manifest)),
        invalid,
      );
    });
  }

  for (final name in [
    'licenses/../notice',
    '/licenses/notice',
    'licenses/openvino/../notice',
    r'licenses/\notice',
    'licenses/NOTICE.md',
  ]) {
    test('rejects an unsafe or duplicate notice $name', () {
      (manifest['notices']! as List).add(name);
      expect(
        () => OpenVinoSidecarManifest.parse(jsonEncode(manifest)),
        invalid,
      );
    });
  }

  group('installed directory', () {
    late Directory dir;
    File file(String name) =>
        File(path.joinAll([dir.path, ...name.split('/')]));
    OpenVinoVerifiedSidecar verify() =>
        verifyOpenVinoSidecarDirectorySync(sidecarDir: dir.path);

    setUp(() {
      dir = Directory.systemTemp.createTempSync('openvino-manifest-');
      addTearDown(() => dir.delete(recursive: true));
      for (final MapEntry(:key, :value) in archive.entries) {
        file(key)
          ..createSync(recursive: true)
          ..writeAsBytesSync(value);
      }
    });

    test('returns the payload and the notices separately', () {
      final verified = verify();
      expect(
        verified.verifiedFilePaths,
        unorderedEquals(openVinoFiles.map((name) => file(name).path)),
      );
      expect(
        verified.verifiedNoticePaths.keys,
        unorderedEquals(openVinoNotices),
      );
    });

    for (final name in [
      'openvino-2026.4.1',
      'glibc-hwcaps',
      'libggml-openvino.so',
    ]) {
      test('rejects forbidden local entry $name', () {
        Directory(path.join(dir.path, name)).createSync();
        expect(
          () => verifyOpenVinoSidecarDirectorySync(
            sidecarDir: dir.path,
            includesCore: true,
          ),
          invalid,
        );
      });
    }

    for (final name in ['plugins.xml', manifestName, 'licenses/NOTICE.md']) {
      test(
        'rejects symlinked $name',
        () {
          final source = file(name)..renameSync(file('link-target').path);
          Link(source.path).createSync(file('link-target').path);
          expect(verify, invalid);
        },
        skip: Platform.isWindows
            ? 'Requires symlink privileges on Windows'
            : null,
      );
    }

    test(
      'rejects a symlinked notice directory',
      () {
        final original = Directory(path.join(dir.path, 'licenses', 'openvino'));
        final relocated = original.renameSync(path.join(dir.path, 'notices'));
        Link(original.path).createSync(relocated.path);
        expect(
          () => verifyOpenVinoSidecarDirectorySync(
            sidecarDir: dir.path,
            includesCore: true,
          ),
          invalid,
        );
      },
      skip: Platform.isWindows
          ? 'Requires symlink privileges on Windows'
          : null,
    );

    test('rejects a missing notice', () {
      file('licenses/NOTICE.md').deleteSync();
      expect(verify, invalid);
    });

    test('verifies SHA-256 when the manifest supplies a notice digest', () {
      const notice = 'licenses/NOTICE.md';
      (manifest['notices']! as List)[0] = {
        'path': notice,
        'sha256': sha256.convert(archive[notice]!).toString(),
      };
      file(manifestName).writeAsStringSync(jsonEncode(manifest));
      expect(verify().verifiedNoticePaths, contains(notice));
      file(notice).writeAsStringSync('tampered');
      expect(verify, invalid);
    });

    test('rejects a payload of a different size', () {
      file('plugins.xml').writeAsStringSync('short');
      expect(verify, invalid);
    });

    test('rejects a one-byte tamper with identical length', () {
      file('plugins.xml').writeAsStringSync('Sidecar-plugins.xml');
      expect(verify, invalid);
    });
  });
}
