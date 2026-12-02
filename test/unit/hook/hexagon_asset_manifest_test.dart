@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/hook/hexagon_asset_manifest.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

void main() {
  group('HexagonAssetManifest.parse', () {
    Map<String, Object?> validJson() => {
      'owner_build_identity': [
        'llamadart-native-build/1;owner=1eb8d501d1f20e1a0311c1d1727c42d393b5a6a9;'
            'llama.cpp=171527522610996f5f0acf12334e185156ca8f44;ggml=10fcd50d;'
            'backends=cpu,hexagon',
      ],
      'toolchain_image':
          'ghcr.io/snapdragon-toolchain/arm64-android@sha256:89a351c93efff825c0a4fb3c34dc037339eb80e11b63f8fd21f02b419dc65418',
      'android_ndk': '28.2.13676358',
      'hexagon_sdk': '6.7.0.0',
      'files': {
        'HEXAGON-NOTICES.txt': _sha('notices'),
        'assets/hexagon/libggml-htp-v73.so': _sha('v73'),
        'assets/hexagon/libggml-htp-v75.so': _sha('v75'),
        'assets/hexagon/libggml-htp-v79.so': _sha('v79'),
        'assets/hexagon/libggml-htp-v81.so': _sha('v81'),
        'assets/hexagon/libggml-htp-v85.so': _sha('v85'),
        'libggml-hexagon.so': _sha('hexagon'),
        'libllamadart.so': _sha('llamadart'),
      },
    };

    test(
      'parses an owner hexagon-assets.json manifest and skeleton digests',
      () {
        final manifest = HexagonAssetManifest.parse(jsonEncode(validJson()));

        expect(manifest.ownerBuildIdentity, hasLength(1));
        expect(manifest.androidNdk, '28.2.13676358');
        expect(manifest.hexagonSdk, '6.7.0.0');
        expect(
          manifest.toolchainImage,
          startsWith('ghcr.io/snapdragon-toolchain/arm64-android@sha256:'),
        );
        expect(manifest.skeletonDigests.keys, [
          'libggml-htp-v73.so',
          'libggml-htp-v75.so',
          'libggml-htp-v79.so',
          'libggml-htp-v81.so',
          'libggml-htp-v85.so',
        ]);
        expect(manifest.skeletonDigests['libggml-htp-v79.so'], _sha('v79'));
      },
    );

    test('rejects malformed JSON and non-object manifests', () {
      for (final raw in ['{', '[]', '123', '"text"']) {
        expect(
          () => HexagonAssetManifest.parse(raw),
          throwsA(isA<HexagonAssetManifestException>()),
          reason: raw,
        );
      }
    });

    test('rejects missing or empty owner metadata', () {
      for (final key in [
        'owner_build_identity',
        'toolchain_image',
        'android_ndk',
        'hexagon_sdk',
        'files',
      ]) {
        final missing = validJson()..remove(key);
        expect(
          () => HexagonAssetManifest.parse(jsonEncode(missing)),
          throwsA(isA<HexagonAssetManifestException>()),
          reason: 'missing $key',
        );
      }

      for (final badIdentity in [
        const <String>[],
        const [''],
        'string',
      ]) {
        final json = validJson()..['owner_build_identity'] = badIdentity;
        expect(
          () => HexagonAssetManifest.parse(jsonEncode(json)),
          throwsA(isA<HexagonAssetManifestException>()),
        );
      }
    });

    test('rejects invalid SHA-256 digests and unsafe relative paths', () {
      for (final digest in ['ABCD' * 16, 'deadbeef', 'z' * 64, 123]) {
        final json = validJson();
        final files = Map<String, Object?>.from(json['files']! as Map);
        files['libggml-hexagon.so'] = digest;
        json['files'] = files;
        expect(
          () => HexagonAssetManifest.parse(jsonEncode(json)),
          throwsA(isA<HexagonAssetManifestException>()),
          reason: '$digest',
        );
      }

      for (final badPath in [
        '../evil.so',
        '/abs/libggml-htp-v79.so',
        r'assets\hexagon\libggml-htp-v79.so',
        'assets/hexagon/\x00bad.so',
        'assets/hexagon/./libggml-htp-v79.so',
        'assets/hexagon/',
      ]) {
        final json = validJson();
        final files = Map<String, Object?>.from(json['files']! as Map);
        files[badPath] = _sha('bad');
        json['files'] = files;
        expect(
          () => HexagonAssetManifest.parse(jsonEncode(json)),
          throwsA(isA<HexagonAssetManifestException>()),
          reason: badPath,
        );
      }
    });

    test('requires host module, primary runtime, notices and skeletons', () {
      for (final requiredKey in [
        'libggml-hexagon.so',
        'libllamadart.so',
        'HEXAGON-NOTICES.txt',
      ]) {
        final json = validJson();
        final files = Map<String, Object?>.from(json['files']! as Map)
          ..remove(requiredKey);
        json['files'] = files;
        expect(
          () => HexagonAssetManifest.parse(jsonEncode(json)),
          throwsA(isA<HexagonAssetManifestException>()),
          reason: 'missing $requiredKey',
        );
      }

      final noSkeletons = validJson();
      final files = Map<String, Object?>.from(noSkeletons['files']! as Map)
        ..removeWhere((key, _) => key.startsWith('assets/hexagon/'));
      noSkeletons['files'] = files;
      expect(
        () => HexagonAssetManifest.parse(jsonEncode(noSkeletons)),
        throwsA(isA<HexagonAssetManifestException>()),
      );
    });
  });

  group('verifyHexagonBundleDirectorySync', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('hexagon-manifest-test-');
    });

    tearDown(() {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    });

    void writeValidBundle({String? primaryLibraryPath}) {
      final hexagonBytes = utf8.encode('fake-libggml-hexagon');
      final llamadartBytes = utf8.encode('fake-libllamadart');
      final noticesBytes = utf8.encode('Qualcomm Hexagon Notices');
      final v75Bytes = Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46, 75]);
      final v79Bytes = Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46, 79]);

      File(
        path.join(dir.path, 'libggml-hexagon.so'),
      ).writeAsBytesSync(hexagonBytes);
      File(
        primaryLibraryPath ?? path.join(dir.path, 'libllamadart.so'),
      ).writeAsBytesSync(llamadartBytes);
      File(
        path.join(dir.path, 'HEXAGON-NOTICES.txt'),
      ).writeAsBytesSync(noticesBytes);
      final htpDir = Directory(path.join(dir.path, 'assets', 'hexagon'))
        ..createSync(recursive: true);
      File(
        path.join(htpDir.path, 'libggml-htp-v75.so'),
      ).writeAsBytesSync(v75Bytes);
      File(
        path.join(htpDir.path, 'libggml-htp-v79.so'),
      ).writeAsBytesSync(v79Bytes);

      File(path.join(dir.path, 'hexagon-assets.json')).writeAsStringSync(
        jsonEncode({
          'owner_build_identity': ['llamadart-native-build/1;llama.cpp=abc'],
          'toolchain_image': 'ghcr.io/snapdragon-toolchain/arm64-android',
          'android_ndk': '28.2.13676358',
          'hexagon_sdk': '6.7.0.0',
          'files': {
            'HEXAGON-NOTICES.txt': sha256.convert(noticesBytes).toString(),
            'assets/hexagon/libggml-htp-v75.so': sha256
                .convert(v75Bytes)
                .toString(),
            'assets/hexagon/libggml-htp-v79.so': sha256
                .convert(v79Bytes)
                .toString(),
            'libggml-hexagon.so': sha256.convert(hexagonBytes).toString(),
            'libllamadart.so': sha256.convert(llamadartBytes).toString(),
          },
        }),
      );
    }

    test('verifies valid bundle and split primary libllamadart.so', () {
      final coreDir = Directory.systemTemp.createTempSync('hexagon-core-');
      addTearDown(() => coreDir.deleteSync(recursive: true));
      final primary = path.join(coreDir.path, 'libllamadart.so');
      writeValidBundle(primaryLibraryPath: primary);

      final verified = verifyHexagonBundleDirectorySync(
        bundleDir: dir.path,
        primaryLibraryPath: primary,
      );

      expect(verified.verifiedSkeletons, [
        'libggml-htp-v75.so',
        'libggml-htp-v79.so',
      ]);
      expect(
        verified.dspAssetDirectory,
        path.join(dir.path, 'assets', 'hexagon'),
      );
    });

    test('rejects 1-byte flipped skeleton, host library, or notices', () {
      for (final rel in [
        'assets/hexagon/libggml-htp-v79.so',
        'libggml-hexagon.so',
        'libllamadart.so',
        'HEXAGON-NOTICES.txt',
      ]) {
        writeValidBundle();
        final file = File(path.join(dir.path, rel));
        final bytes = file.readAsBytesSync();
        bytes[0] = bytes[0] ^ 0xff;
        file.writeAsBytesSync(bytes);

        expect(
          () => verifyHexagonBundleDirectorySync(bundleDir: dir.path),
          throwsA(isA<HexagonAssetManifestException>()),
          reason: 'tampered $rel',
        );
      }
    });

    test('rejects unlisted extra skeleton file and missing files', () {
      writeValidBundle();
      File(
        path.join(dir.path, 'assets', 'hexagon', 'libggml-htp-v99.so'),
      ).writeAsBytesSync([1, 2, 3]);
      expect(
        () => verifyHexagonBundleDirectorySync(bundleDir: dir.path),
        throwsA(isA<HexagonAssetManifestException>()),
      );

      writeValidBundle();
      File(path.join(dir.path, 'HEXAGON-NOTICES.txt')).deleteSync();
      expect(
        () => verifyHexagonBundleDirectorySync(bundleDir: dir.path),
        throwsA(isA<HexagonAssetManifestException>()),
      );
    });

    test('rejects symlinked skeleton files', () {
      writeValidBundle();
      final target = File(
        path.join(dir.path, 'assets', 'hexagon', 'libggml-htp-v79.so'),
      );
      final targetCopy = File(path.join(dir.path, 'outside.so'))
        ..writeAsBytesSync(target.readAsBytesSync());
      target.deleteSync();
      Link(target.path).createSync(targetCopy.path);

      expect(
        () => verifyHexagonBundleDirectorySync(bundleDir: dir.path),
        throwsA(isA<HexagonAssetManifestException>()),
      );
    });
  });

  group('Hexagon DSP path classification', () {
    test('identifies DSP skeleton filenames and asset directory files', () {
      expect(isHexagonDspSkeletonName('libggml-htp-v73.so'), isTrue);
      expect(isHexagonDspSkeletonName('libggml-htp-v85.so'), isTrue);
      expect(isHexagonDspSkeletonName('libggml-hexagon.so'), isFalse);
      expect(isHexagonDspSkeletonName('libllamadart.so'), isFalse);

      expect(
        isHexagonDspAssetPath(
          '/bundle',
          '/bundle/assets/hexagon/libggml-htp-v79.so',
        ),
        isTrue,
      );
      expect(
        isHexagonDspAssetPath('/bundle', '/bundle/assets/hexagon/extra.so'),
        isTrue,
      );
      expect(
        isHexagonDspAssetPath('/bundle', '/bundle/libggml-htp-v75.so'),
        isTrue,
      );
      expect(
        isHexagonDspAssetPath('/bundle', '/bundle/libggml-hexagon.so'),
        isFalse,
      );
    });
  });
}

String _sha(String label) => sha256.convert(utf8.encode(label)).toString();
