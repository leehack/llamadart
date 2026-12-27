@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:hooks/hooks.dart';
import 'package:llamadart/src/hook/native_release_manifest.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../../hook/build.dart' as build_hook;
import '../../support/android_probe_elf_fixture.dart';
import '../../support/hook_project_root.dart';
import '../../support/hooks_runner_layout.dart';
import '../../support/native_bundle_cache.dart';

void main() {
  final nativeTag = _readHookNativeTag();
  final litertVersion = _readHookLiteRtLmVersion();
  final project = HookProjectRoot.create();
  final bundleDir = Directory(
    project.resolve(
      '.dart_tool/llamadart/native_bundles_v2/$nativeTag/android-arm64/extracted',
    ),
  );
  final litertBundleDir = Directory(
    project.resolve(
      '.dart_tool/llamadart/litert_lm/$litertVersion/android/arm64',
    ),
  );

  setUp(() async {
    if (bundleDir.existsSync()) {
      await bundleDir.delete(recursive: true);
    }
    await _writeBundleLibraries(bundleDir, _androidArm64Libraries);
    await markExtractedBundle(bundleDir);
    await _writeBundleLibraries(litertBundleDir, _androidLiteRtLibraries);
  });

  tearDownAll(project.delete);

  test(
    'rejects a pinned Android CPU dependency that is not unloadable',
    () async {
      await File(
        path.join(bundleDir.path, 'libggml-base.so'),
      ).writeAsBytes(androidProbeElfFixture(flags1: 2));
      await expectLater(
        project.testCodeBuildHook(
          mainMethod: build_hook.main,
          targetOS: OS.android,
          targetArchitecture: Architecture.arm64,
          check: (_, _) {},
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('unsafe or unverified ELF dependency closure'),
          ),
        ),
      );
    },
  );

  test('build hook defaults Android arm64 cpu profile to full', () async {
    final userDefines = PackageUserDefines(
      workspacePubspec: PackageUserDefinesSource(
        defines: {
          'llamadart_native_backends': {
            'platforms': {
              'android-arm64': {
                'backends': ['vulkan'],
              },
            },
          },
        },
        basePath: Directory.current.uri,
      ),
    );

    await project.testCodeBuildHook(
      mainMethod: build_hook.main,
      targetOS: OS.android,
      targetArchitecture: Architecture.arm64,
      userDefines: userDefines,
      check: (input, output) {
        final codeAssets = output.assets.encodedAssets
            .where((asset) => asset.isCodeAsset)
            .map((asset) => asset.asCodeAsset)
            .toList(growable: false);

        final codeAssetIds = codeAssets.map((asset) => asset.id).toSet();
        final emittedNames = codeAssets
            .map((asset) => path.basename(asset.file!.toFilePath()))
            .toSet();

        expect(emittedNames, contains('libllamadart.so'));
        expect(emittedNames, contains('libllama.so'));
        expect(emittedNames, contains('libllama-common.so'));
        expect(emittedNames, contains('libggml.so'));
        expect(emittedNames, contains('libggml-base.so'));
        expect(emittedNames, contains('libggml-vulkan.so'));

        for (final variant in _androidCpuVariantLibraries) {
          expect(emittedNames, contains(variant));
        }
        for (final library in _androidLiteRtLibraries) {
          expect(emittedNames, contains(library));
        }
        for (final assetName in _androidLiteRtAssetNames) {
          expect(codeAssetIds, contains('package:llamadart/$assetName'));
        }
      },
    );
  });

  test('build hook applies compact Android arm64 cpu profile', () async {
    final userDefines = PackageUserDefines(
      workspacePubspec: PackageUserDefinesSource(
        defines: {
          'llamadart_native_backends': {
            'platforms': {
              'android-arm64': {
                'backends': ['vulkan'],
                'cpu_profile': 'compact',
              },
            },
          },
        },
        basePath: Directory.current.uri,
      ),
    );

    await project.testCodeBuildHook(
      mainMethod: build_hook.main,
      targetOS: OS.android,
      targetArchitecture: Architecture.arm64,
      userDefines: userDefines,
      check: (input, output) {
        final codeAssets = output.assets.encodedAssets
            .where((asset) => asset.isCodeAsset)
            .map((asset) => asset.asCodeAsset)
            .toList(growable: false);

        final emittedNames = codeAssets
            .map((asset) => path.basename(asset.file!.toFilePath()))
            .toSet();

        expect(emittedNames, contains('libggml-cpu-android_armv8.0_1.so'));
        for (final variant in _androidCpuVariantLibraries) {
          if (variant == 'libggml-cpu-android_armv8.0_1.so') {
            continue;
          }
          expect(emittedNames, isNot(contains(variant)));
        }
      },
    );
  });

  test('build hook uses cpu_variants override for Android arm64', () async {
    final userDefines = PackageUserDefines(
      workspacePubspec: PackageUserDefinesSource(
        defines: {
          'llamadart_native_backends': {
            'platforms': {
              'android-arm64': {
                'backends': ['vulkan'],
                'cpu_profile': 'compact',
                'cpu_variants': ['android_armv8.6_1', 'armv9_2_2'],
              },
            },
          },
        },
        basePath: Directory.current.uri,
      ),
    );

    await project.testCodeBuildHook(
      mainMethod: build_hook.main,
      targetOS: OS.android,
      targetArchitecture: Architecture.arm64,
      userDefines: userDefines,
      check: (input, output) {
        final codeAssets = output.assets.encodedAssets
            .where((asset) => asset.isCodeAsset)
            .map((asset) => asset.asCodeAsset)
            .toList(growable: false);

        final emittedNames = codeAssets
            .map((asset) => path.basename(asset.file!.toFilePath()))
            .toSet();

        expect(emittedNames, contains('libggml-cpu-android_armv8.6_1.so'));
        expect(emittedNames, contains('libggml-cpu-android_armv9.2_2.so'));
        expect(
          emittedNames,
          isNot(contains('libggml-cpu-android_armv8.0_1.so')),
        );
        expect(
          emittedNames,
          isNot(contains('libggml-cpu-android_armv9.0_1.so')),
        );
      },
    );
  });

  test(
    'only LiteRT-LM assets follow the resolved graph',
    () => expectOnlyLiteRtLmFollowsResolvedGraph(
      hookMain: build_hook.main,
      targetOS: OS.android,
      targetArchitecture: Architecture.arm64,
      liteRtLmLibraries: _androidLiteRtLibraries,
      project: project,
    ),
  );

  group('local llamadart_native_path Hexagon bundle handling', () {
    late Directory localBundleDir;

    setUp(() {
      localBundleDir = Directory.systemTemp.createTempSync('local-hexagon-');
    });

    tearDown(() {
      if (localBundleDir.existsSync()) {
        localBundleDir.deleteSync(recursive: true);
      }
    });

    void writeLocalHexagonBundle({bool includeHexagon = true}) {
      for (final name in _androidArm64Libraries) {
        File(
          path.join(localBundleDir.path, name),
        ).writeAsStringSync('fake-$name');
      }
      if (!includeHexagon) return;
      final hexagonBytes = utf8.encode('fake-libggml-hexagon.so');
      final llamadartBytes = File(
        path.join(localBundleDir.path, 'libllamadart.so'),
      ).readAsBytesSync();
      final noticesBytes = utf8.encode('Qualcomm Hexagon Notices');
      final v75 = Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46, 75]);
      final v79 = Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46, 79]);

      File(
        path.join(localBundleDir.path, 'libggml-hexagon.so'),
      ).writeAsBytesSync(hexagonBytes);
      File(
        path.join(localBundleDir.path, 'HEXAGON-NOTICES.txt'),
      ).writeAsBytesSync(noticesBytes);
      final htpDir = Directory(
        path.join(localBundleDir.path, 'assets', 'hexagon'),
      )..createSync(recursive: true);
      File(path.join(htpDir.path, 'libggml-htp-v75.so')).writeAsBytesSync(v75);
      File(path.join(htpDir.path, 'libggml-htp-v79.so')).writeAsBytesSync(v79);
      File(
        path.join(localBundleDir.path, 'hexagon-assets.json'),
      ).writeAsStringSync(
        jsonEncode({
          'owner_build_identity': ['llamadart-native-build/1;llama.cpp=abc'],
          'toolchain_image': 'ghcr.io/snapdragon-toolchain/arm64-android',
          'android_ndk': '28.2.13676358',
          'hexagon_sdk': '6.7.0.0',
          'files': {
            'HEXAGON-NOTICES.txt': sha256.convert(noticesBytes).toString(),
            'assets/hexagon/libggml-htp-v75.so': sha256.convert(v75).toString(),
            'assets/hexagon/libggml-htp-v79.so': sha256.convert(v79).toString(),
            'libggml-hexagon.so': sha256.convert(hexagonBytes).toString(),
            'libllamadart.so': sha256.convert(llamadartBytes).toString(),
          },
        }),
      );
    }

    Future<List<CodeAsset>> runLocal({Object? backends}) async {
      final emitted = <CodeAsset>[];
      await project.testCodeBuildHook(
        mainMethod: build_hook.main,
        targetOS: OS.android,
        targetArchitecture: Architecture.arm64,
        userDefines: PackageUserDefines(
          workspacePubspec: PackageUserDefinesSource(
            defines: {
              'llamadart_native_runtimes': ['llama_cpp'],
              'llamadart_native_path': localBundleDir.path,
              'llamadart_native_backends': ?backends,
            },
            basePath: Directory.current.uri,
          ),
        ),
        check: (_, output) {
          emitted.addAll(
            output.assets.encodedAssets
                .where((asset) => asset.isCodeAsset)
                .map((asset) => asset.asCodeAsset),
          );
        },
      );
      return emitted;
    }

    test('default android-arm64 selection omits libggml-hexagon.so and DSP '
        'skeletons', () async {
      writeLocalHexagonBundle();
      final assets = await runLocal();
      final files = assets
          .map((asset) => path.basename(asset.file!.toFilePath()))
          .toSet();

      expect(files, contains('libggml-vulkan.so'));
      expect(files, isNot(contains('libggml-hexagon.so')));
      expect(files, isNot(contains('libggml-htp-v75.so')));
      expect(files, isNot(contains('libggml-htp-v79.so')));
    });

    test('opt-in hexagon emits libggml-hexagon.so as CodeAsset and never '
        'emits DSP skeletons', () async {
      writeLocalHexagonBundle();
      final assets = await runLocal(
        backends: const {
          'platforms': {
            'android-arm64': ['cpu', 'hexagon'],
          },
        },
      );
      final files = assets
          .map((asset) => path.basename(asset.file!.toFilePath()))
          .toSet();
      final ids = assets.map((asset) => asset.id).toSet();

      expect(files, contains('libggml-hexagon.so'));
      expect(ids, contains('package:llamadart/ggml-hexagon'));
      expect(files, isNot(contains('libggml-htp-v75.so')));
      expect(files, isNot(contains('libggml-htp-v79.so')));
      expect(files, isNot(contains('libggml-vulkan.so')));
    });

    test('fails when local bundle omits hexagon, tampers a skeleton, or adds '
        'an unlisted skeleton', () async {
      const optIn = {
        'platforms': {
          'android-arm64': ['cpu', 'hexagon'],
        },
      };

      writeLocalHexagonBundle(includeHexagon: false);
      await expectLater(
        runLocal(backends: optIn),
        throwsA(isA<NativeHookContractException>()),
      );

      writeLocalHexagonBundle();
      final v79 = File(
        path.join(
          localBundleDir.path,
          'assets',
          'hexagon',
          'libggml-htp-v79.so',
        ),
      );
      final tampered = v79.readAsBytesSync();
      tampered[0] = tampered[0] ^ 0xff;
      v79.writeAsBytesSync(tampered);
      await expectLater(
        runLocal(backends: optIn),
        throwsA(isA<NativeHookContractException>()),
      );

      writeLocalHexagonBundle();
      File(
        path.join(
          localBundleDir.path,
          'assets',
          'hexagon',
          'libggml-htp-v99.so',
        ),
      ).writeAsBytesSync([1, 2, 3]);
      await expectLater(
        runLocal(backends: optIn),
        throwsA(isA<NativeHookContractException>()),
      );

      writeLocalHexagonBundle();
      File(path.join(localBundleDir.path, 'hexagon-assets.json')).deleteSync();
      await expectLater(
        runLocal(backends: optIn),
        throwsA(isA<NativeHookContractException>()),
      );
    });
  });
}

const List<String> _androidCpuVariantLibraries = [
  'libggml-cpu-android_armv8.0_1.so',
  'libggml-cpu-android_armv8.2_1.so',
  'libggml-cpu-android_armv8.2_2.so',
  'libggml-cpu-android_armv8.6_1.so',
  'libggml-cpu-android_armv9.0_1.so',
  'libggml-cpu-android_armv9.2_1.so',
  'libggml-cpu-android_armv9.2_2.so',
];

const List<String> _androidArm64Libraries = [
  'libllamadart.so',
  'libllama.so',
  'libllama-common.so',
  'libggml.so',
  'libggml-base.so',
  'libggml-vulkan.so',
  ..._androidCpuVariantLibraries,
];

const List<String> _androidLiteRtLibraries = [
  'libLiteRtLm.so',
  'libwebgpu_dawn.so',
];

const List<String> _androidLiteRtAssetNames = [
  'litert_lm_LiteRtLm',
  'litert_lm_webgpu_dawn',
];

String _readHookNativeTag() {
  final source = File(
    'lib/src/hook/native_release_pins.dart',
  ).readAsStringSync();
  final match = RegExp(r"const llamaCppTag = '([^']+)';").firstMatch(source);
  if (match == null) {
    throw StateError(
      'Could not locate llamaCppTag in lib/src/hook/native_release_pins.dart',
    );
  }
  return match.group(1)!;
}

String _readHookLiteRtLmVersion() {
  final source = File(
    'lib/src/hook/native_release_pins.dart',
  ).readAsStringSync();
  final match = RegExp(
    r"const liteRtLmVersion = '([^']+)';",
  ).firstMatch(source);
  if (match == null) {
    throw StateError(
      'Could not locate liteRtLmVersion in lib/src/hook/native_release_pins.dart',
    );
  }
  return match.group(1)!;
}

Future<void> _writeBundleLibraries(
  Directory bundleDir,
  List<String> fileNames,
) async {
  if (bundleDir.existsSync()) {
    await bundleDir.delete(recursive: true);
  }
  await bundleDir.create(recursive: true);
  for (final name in fileNames) {
    await File(path.join(bundleDir.path, name)).writeAsBytes(
      androidProbeElfFixture(
        flags1: name == 'libLiteRtLm.so' ? 2 : 0,
        dependency: name.startsWith('libggml-cpu') ? 'libggml-base.so' : null,
      ),
    );
  }
}
