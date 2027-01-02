@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:crypto/crypto.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_runtime.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import 'package:llamadart/src/hook/native_bundle_config.dart';
import 'package:llamadart/src/hook/native_release_manifest.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void main() {
  final sha256Pattern = RegExp(r'^[0-9a-f]{64}$');

  test('llama.cpp pins the approved v1.3.0 release', () {
    expect(llamaCppTag, 'v1.3.0');
  });

  test('llama.cpp tag follows the native release tag grammar', () {
    expect(isValidNativeReleaseTag(llamaCppTag), isTrue, reason: llamaCppTag);
  });

  group('Apple llama.cpp compatibility', () {
    test('binds the current XCFramework checksum to the companion pin', () {
      final manifest = File(
        'packages/llamadart_llama_cpp_flutter/darwin/'
        'llamadart_llama_cpp_flutter/Package.swift',
      ).readAsStringSync();
      expect(
        llamaCppCompatibleAppleCompanionChecksums[llamaCppTag],
        matches(sha256Pattern),
      );
      expect(
        manifest,
        contains(
          'checksum: "${llamaCppCompatibleAppleCompanionChecksums[llamaCppTag]}"',
        ),
      );
      expect(manifest, contains('let llamaCppTag = "$llamaCppTag"'));
    });

    test('admits no earlier companion without its own checksum proof', () {
      expect(
        llamaCppCompatibleAppleCompanionChecksums.keys,
        unorderedEquals({
          llamaCppTag,
          ...llamaCppCompatibleAppleCompanionTags.keys,
        }),
      );
    });
  });

  test('Apple companion floor accepts the minor release after a backport', () {
    final pinningSections = _llamaCppPinningSections("""
## 0.34.0

- Updated Apple SwiftPM native pin to `leehack/llamadart-native@$llamaCppTag`.

## 0.33.1

- Updated Apple SwiftPM native pin to `leehack/llamadart-native@$llamaCppTag`.

## 0.33.0

- Require core 0.33.x.
""").toList();
    final minorFloor = _releasedLlamaCppCompanionFloor(
      pinningSections,
      coreVersion: '0.34.0',
    );
    expect('0.34.0', minorFloor);
    expect('0.33.1', minorFloor);
    expect('0.33.0', isNot(minorFloor));
    expect('0.34.1', isNot(minorFloor));
    expect(
      '0.34.0',
      _releasedLlamaCppCompanionFloor(pinningSections, coreVersion: '0.34.1'),
    );

    final backportSections = pinningSections.skip(1).toList();
    final patchFloor = _releasedLlamaCppCompanionFloor(
      backportSections,
      coreVersion: '0.33.1',
    );
    expect('0.33.1', patchFloor);
    expect('0.34.0', isNot(patchFloor));
    expect(
      '0.34.0',
      isNot(
        _releasedLlamaCppCompanionFloor(
          backportSections,
          coreVersion: '0.34.0',
        ),
      ),
    );
  });

  test('Apple companion floor follows the llama.cpp pin history', () {
    const companion = 'packages/llamadart_llama_cpp_flutter';
    final changelog = File('$companion/CHANGELOG.md').readAsStringSync();
    final pinningSections = _llamaCppPinningSections(changelog).toList();
    final firstPinning = pinningSections.lastOrNull;
    if (firstPinning == 'Unreleased') {
      final inGitCheckout =
          FileSystemEntity.typeSync('.git') != FileSystemEntityType.notFound;
      var branch = Platform.environment['GITHUB_BASE_REF'] ?? '';
      if (branch.isEmpty && inGitCheckout) {
        final checkout = Process.runSync('git', ['branch', '--show-current']);
        expect(checkout.exitCode, 0, reason: checkout.stderr.toString());
        branch = checkout.stdout.toString().trim();
      }
      final patch = RegExp(r'^release/\d+\.\d+\.x$').hasMatch(branch);
      final version = RegExp(r'^version: (\d+)\.(\d+)\.(\d+)$', multiLine: true)
          .firstMatch(
            File(
              patch ? '$companion/pubspec.yaml' : 'pubspec.yaml',
            ).readAsStringSync(),
          )!;
      final major = version.group(1);
      final minor = int.parse(version.group(2)!);
      if (patch) {
        // Later tags in this series may already have used the next patches.
        final parts = llamaCppAppleCompanionVersion.split('.');
        expect(parts.take(2).join('.'), '$major.$minor');
        expect(int.parse(parts[2]), greaterThan(int.parse(version.group(3)!)));
      } else {
        expect(llamaCppAppleCompanionVersion, '$major.${minor + 1}.0');
      }

      if (inGitCheckout) {
        final tag =
            'llamadart_llama_cpp_flutter-v$llamaCppAppleCompanionVersion';
        final tags = Process.runSync('git', ['tag', '--list', tag]);
        expect(tags.exitCode, 0, reason: tags.stderr.toString());
        expect(
          tags.stdout.toString().trim(),
          isEmpty,
          reason: '$tag already exists',
        );
      }
    } else {
      final pubspec =
          loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
      expect(
        llamaCppAppleCompanionVersion,
        _releasedLlamaCppCompanionFloor(
          pinningSections,
          coreVersion: pubspec['version'] as String,
        ),
      );
    }
  });

  test('llama.cpp pins a sha256 for exactly the bundles the hook selects', () {
    final selectable = <String>{
      for (final os in OS.values)
        for (final arch in Architecture.values)
          for (final isIosSimulator in const [false, true])
            ?resolveNativeBundleSpec(
              os: os,
              arch: arch,
              isIosSimulator: isIosSimulator,
            )?.bundle,
    };
    expect(llamaCppBundleSha256.keys.toSet(), selectable);
    for (final MapEntry(key: bundle, value: digest)
        in llamaCppBundleSha256.entries) {
      expect(digest, matches(sha256Pattern), reason: bundle);
    }
  });

  test('llama.cpp pins the native commit of its release', () {
    expect(llamaCppNativeCommit, matches(RegExp(r'^[0-9a-f]{40}$')));
  });

  test('llama.cpp pins a hook contract this hook supports', () {
    expect(
      supportedNativeHookContractVersions,
      contains(llamaCppHookContractVersion),
    );
  });

  test('llama.cpp backend sidecars extend a pinned bundle once each', () {
    final keys = <String>{};
    for (final spec in llamaCppBackendSidecarSpecs) {
      expect(llamaCppBundleSha256, contains(spec.bundle), reason: spec.archive);
      expect(spec.archive, startsWith('${spec.bundle}-'));
      expect(llamaCppBundleSha256, isNot(contains(spec.archive)));
      expect(spec.sha256, matches(sha256Pattern), reason: spec.archive);
      expect(spec.size, isPositive, reason: spec.archive);
      expect(keys.add('${spec.bundle}/${spec.backend}'), isTrue);
    }
    if (llamaCppHookContractVersion < 2) {
      expect(llamaCppBackendSidecarSpecs, isEmpty);
    }
  });

  test('LiteRT-LM cache version is the release tag without its v prefix', () {
    expect(liteRtLmReleaseTag, startsWith('v'));
    expect(liteRtLmVersion, liteRtLmReleaseTag.substring(1));
  });

  test('LiteRT-LM pins match the published owner manifest and assets', () {
    final manifestBytes = File(
      'test/fixtures/native/litert_lm_v0_21_0_5_manifest.json',
    ).readAsBytesSync();
    final manifest =
        jsonDecode(utf8.decode(manifestBytes)) as Map<String, dynamic>;
    final release =
        jsonDecode(
              File(
                'tool/native/fixtures/litert_lm_v0210_5_owner_release.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final tag = (manifest['release'] as Map<String, dynamic>)['tag'];
    expect(liteRtLmReleaseTag, tag);
    expect(release['tag_name'], tag);
    expect(release['draft'], isFalse);
    expect(release['target_commitish'], (manifest['native'] as Map)['commit']);
    final platforms = (manifest['platforms'] as List)
        .cast<Map<String, dynamic>>();
    final assetNames = {
      for (final platform in platforms)
        '${platform['platform']}-${platform['arch']}':
            platform['releaseAsset'] as String,
    };
    final assetDigests = {
      for (final asset in (release['assets'] as List).cast<Map>())
        asset['name'] as String: (asset['digest'] as String).substring(
          'sha256:'.length,
        ),
    };
    expect(
      assetDigests['manifest.json'],
      sha256.convert(manifestBytes).toString(),
    );
    final bundleDigests = {
      for (final MapEntry(key: name, value: digest) in assetDigests.entries)
        if (name.startsWith('litert-lm-native-runtime-')) name: digest,
    };
    expect(bundleDigests.keys, unorderedEquals(assetNames.values));
    expect(
      liteRtLmBundleSpecs.map((spec) => spec.bundle),
      unorderedEquals(assetNames.keys),
    );
    for (final spec in liteRtLmBundleSpecs) {
      final assetName = assetNames[spec.bundle]!;
      expect(spec.sha256, bundleDigests[assetName], reason: assetName);
    }
    final artifacts = (manifest['artifacts'] as List)
        .cast<Map<String, dynamic>>();
    final swift = File(
      'packages/llamadart_litert_lm_flutter/darwin/'
      'llamadart_litert_lm_flutter/Package.swift',
    ).readAsStringSync();
    expect(swift, contains('let liteRtLmTag = "$tag"'));
    expect(
      swift,
      contains(
        r'url: "https://github.com/\(repository)/releases/download/\(tag)/\(artifactName)"',
      ),
    );
    final targets = RegExp(
      r'nativeRepoBinaryTarget\(\s*name: "([^"]+)",\s*'
      r'repository: "([^"]+)",\s*artifactName: "([^"]+)",\s*'
      r'tag: liteRtLmTag,\s*checksum: "([^"]+)"\s*\)',
    ).allMatches(swift).toList();
    const names = ['LiteRtLm', 'CLiteRTLM', 'CLiteRTLMMac', 'WebgpuDawn'];
    expect(targets.map((target) => target.group(1)), unorderedEquals(names));
    expect(
      RegExp(r'nativeRepoBinaryTarget\(').allMatches(swift).length,
      names.length + 1,
      reason: 'one helper declaration and four target calls',
    );
    for (final name in names) {
      final target = targets.singleWhere((target) => target.group(1) == name);
      final fileName = 'litert-lm-native-apple-$name-xcframework-$tag.zip';
      final artifact = artifacts.singleWhere(
        (artifact) => artifact['fileName'] == fileName,
      );
      expect(artifact['releaseTag'], tag, reason: name);
      expect(
        target.group(2),
        (manifest['native'] as Map)['repository'],
        reason: name,
      );
      expect(
        target.group(3)!.replaceAll(r'\(liteRtLmTag)', '$tag'),
        fileName,
        reason: name,
      );
      expect(target.group(4), artifact['sha256'], reason: '$name checksum');
      expect(assetDigests[fileName], artifact['sha256'], reason: fileName);
    }
  });

  test('LiteRT-LM bundle specs are unique and pin a sha256 each', () {
    final bundles = liteRtLmBundleSpecs.map((spec) => spec.bundle).toList();
    expect(bundles.toSet(), hasLength(bundles.length));
    for (final spec in liteRtLmBundleSpecs) {
      expect(spec.bundle, matches(RegExp(r'^[a-z]+-[a-z0-9]+(-sim)?$')));
      expect(spec.sha256, matches(sha256Pattern), reason: spec.bundle);
      expect(spec.requiredLibraries, isNotEmpty, reason: spec.bundle);
    }
  });

  test('LiteRT-LM bundle specs cover every hook-selectable bundle', () {
    expect(
      liteRtLmBundleSpecs.map((spec) => spec.bundle),
      unorderedEquals(const [
        'android-arm64',
        'android-x64',
        'ios-arm64',
        'ios-arm64-sim',
        'macos-arm64',
        'linux-arm64',
        'linux-x64',
        'windows-x64',
      ]),
    );
  });

  test('iOS inventory excludes the provider and the Metal accelerator', () {
    for (final bundle in const ['ios-arm64', 'ios-arm64-sim']) {
      final spec = liteRtLmBundleSpecs.singleWhere(
        (spec) => spec.bundle == bundle,
      );
      expect(
        spec.requiredLibraries,
        unorderedEquals(const ['CLiteRTLM', 'LiteRtLm']),
        reason: bundle,
      );
    }
  });

  test(
    'packaged LiteRT-LM bundles do not require the removed FST provider',
    () {
      for (final spec in liteRtLmBundleSpecs) {
        expect(
          spec.requiredLibraries.where(
            (library) => library.contains('GemmaModelConstraintProvider'),
          ),
          isEmpty,
          reason: spec.bundle,
        );
      }
    },
  );

  test('desktop bundle specs agree with the C API 1 required lists', () {
    const desktopBundles = {
      'macos-arm64': Abi.macosArm64,
      'linux-arm64': Abi.linuxArm64,
      'linux-x64': Abi.linuxX64,
      'windows-x64': Abi.windowsX64,
    };
    for (final entry in desktopBundles.entries) {
      final spec = liteRtLmBundleSpecs.singleWhere(
        (spec) => spec.bundle == entry.key,
      );
      expect(
        liteRtLmRequiredLibrariesForAbi(entry.value, cApiV1: true),
        unorderedEquals(spec.requiredLibraries),
        reason: entry.key,
      );
    }
  });

  test(
    'legacy overrides retain their prebuilt accelerator and sampler requirements',
    () {
      const samplers = {
        Abi.macosArm64: [
          'libGemmaModelConstraintProvider.dylib',
          'libLiteRt.dylib',
          'libLiteRtMetalAccelerator.dylib',
          'libLiteRtTopKMetalSampler.dylib',
          'libLiteRtTopKWebGpuSampler.dylib',
          'libLiteRtWebGpuAccelerator.dylib',
        ],
        Abi.linuxArm64: [
          'libGemmaModelConstraintProvider.so',
          'libLiteRtTopKWebGpuSampler.so',
        ],
        Abi.linuxX64: [
          'libGemmaModelConstraintProvider.so',
          'libLiteRtTopKWebGpuSampler.so',
        ],
        Abi.windowsX64: [
          'libGemmaModelConstraintProvider.dll',
          'libLiteRtTopKWebGpuSampler.dll',
        ],
      };
      // v0.18.x Linux and Windows hosts import the prebuilt libLiteRt that
      // C API 1 hosts from v0.19.1-1 link in.
      const liteRt = {
        Abi.linuxArm64: ['libLiteRt.so'],
        Abi.linuxX64: ['libLiteRt.so'],
        Abi.windowsX64: ['libLiteRt.dll'],
      };
      for (final entry in samplers.entries) {
        final modern = liteRtLmRequiredLibrariesForAbi(entry.key, cApiV1: true);
        expect(
          liteRtLmRequiredLibrariesForAbi(entry.key),
          unorderedEquals({
            ...modern,
            ...entry.value,
            ...?liteRt[entry.key],
            ...liteRtLmOptionalCompanionLibrariesForAbi(entry.key),
          }),
          reason: entry.key.toString(),
        );
        for (final sampler in entry.value) {
          expect(
            modern,
            isNot(contains(sampler)),
            reason: entry.key.toString(),
          );
        }
      }
    },
  );

  test('stable_diffusion pins the published v0.5.0-9 release artifacts', () {
    // Exact published owner manifest, independently checked against GitHub
    // asset digests before adoption. This also binds the Apple binary target.
    final manifestBytes = File(
      'test/fixtures/native/stable_diffusion_v0_5_0_9_manifest.json',
    ).readAsBytesSync();
    expect(
      sha256.convert(manifestBytes).toString(),
      '4e9bca0a74bdceaf35eb91503fbcdeaba71257aff5ece429bc71202aff64942d',
    );
    final manifest =
        jsonDecode(utf8.decode(manifestBytes)) as Map<String, dynamic>;
    expect(stableDiffusionReleaseTag, manifest['tag']);
    final upstream = manifest['upstream'] as Map<String, dynamic>;
    expect(
      manifest['source']['commit'],
      'd49497fad07b5628255e768f831ec84e5874db47',
    );
    expect(stableDiffusionRuntimeCommit, upstream['commit']);
    expect(
      upstream['patches'],
      containsAll([
        'adapter_weight_types.patch',
        'diffusers_fp16_variant.patch',
        'lora_variant_cache_bound.patch',
        'upscaler_detection_bounds.patch',
        'ctx_run_program_v1.patch',
        'eval_callback_before_alloc.patch',
        'flash_attention_split.patch',
        'ggml_ext_cleanup_device_lost.patch',
        'loader_worker_catch.patch',
        'residency_cleanup_device_lost.patch',
        'vulkan_cleanup_device_lost.patch',
        'weight_cleanup_device_lost.patch',
        'one_step_schedulers.patch',
      ]),
    );
    if (stableDiffusionMayStreamWeightsFromDisk(stableDiffusionReleaseTag)) {
      expect(
        upstream['patches'],
        contains('auto_fit_disk_fallback.patch'),
        reason: 'The Apple Metal memory preflight relies on disk streaming.',
      );
    }
    final artifacts = (manifest['artifacts'] as List)
        .cast<Map<String, dynamic>>();
    final runtimes = {
      for (final artifact in artifacts)
        if (artifact['kind'] == 'runtime') artifact['target']: artifact,
    };
    expect(
      stableDiffusionBundleSpecs.map((spec) => spec.bundle).toSet(),
      runtimes.keys.toSet(),
    );
    for (final spec in stableDiffusionBundleSpecs) {
      expect(
        spec.sha256,
        runtimes[spec.bundle]!['sha256'],
        reason: spec.bundle,
      );
      final artifact = runtimes[spec.bundle]!;
      expect(spec.primaryLibrary, artifact['library'], reason: spec.bundle);
      expect(
        spec.requiredLibraries,
        unorderedEquals(
          artifact['libraries'] as List? ?? [artifact['library']],
        ),
        reason: spec.bundle,
      );
    }
    final apple = artifacts.singleWhere(
      (artifact) =>
          artifact['file'] ==
          'stable-diffusion-native-apple-xcframework-v0.5.0-9.zip',
    );
    final swift = File(
      'packages/llamadart_stable_diffusion_flutter/darwin/'
      'llamadart_stable_diffusion_flutter/Package.swift',
    ).readAsStringSync();
    expect(swift, contains('let stableDiffusionTag = "${manifest['tag']}"'));
    expect(swift, contains('checksum: "${apple['sha256']}"'));
    expect(stableDiffusionCompatibleAppleCompanionTags, isEmpty);
    expect(stableDiffusionAppleCompanionChecksums, {
      stableDiffusionReleaseTag: apple['sha256'],
    });
  });

  test('Apple SD companion version is the first release pinning '
      'stableDiffusionReleaseTag', () {
    const companion = 'packages/llamadart_stable_diffusion_flutter';
    final changelog = File('$companion/CHANGELOG.md').readAsStringSync();
    final sections = RegExp(
      r'^## (.+)$',
      multiLine: true,
    ).allMatches(changelog).toList();
    String? firstPinning;
    for (final (index, section) in sections.indexed) {
      final end = index + 1 < sections.length
          ? sections[index + 1].start
          : changelog.length;
      if (changelog
          .substring(section.end, end)
          .contains(
            'leehack/stable-diffusion-native@$stableDiffusionReleaseTag`',
          )) {
        firstPinning = section.group(1);
      }
    }
    expect(firstPinning, isNotNull);
    expect(
      stableDiffusionAppleCompanionVersion,
      firstPinning == 'Unreleased' ? null : firstPinning,
    );
  });

  test('stable_diffusion cache version is the release tag without its v', () {
    expect(
      stableDiffusionReleaseTag,
      matches(RegExp(r'^v\d+\.\d+\.\d+(?:-[1-9]\d*)?$')),
    );
    expect(stableDiffusionVersion, stableDiffusionReleaseTag.substring(1));
  });

  test('stable_diffusion specs cover every bundle the hook can select', () {
    final specs = stableDiffusionBundleSpecs.map((spec) => spec.bundle).toSet();
    final selectable = <String>{};
    for (final os in OS.values) {
      for (final arch in Architecture.values) {
        for (final isIosSimulator in const [false, true]) {
          final nativeSpec = resolveNativeBundleSpec(
            os: os,
            arch: arch,
            isIosSimulator: isIosSimulator,
          );
          if (nativeSpec == null) continue;
          for (final rawBackendConfig in [
            null,
            {
              'platforms': {nativeSpec.bundle: 'cpu'},
            },
          ]) {
            final bundle = stableDiffusionBundleForNativeBundle(
              spec: nativeSpec,
              rawBackendConfig: rawBackendConfig,
            );
            if (bundle != null) selectable.add(bundle);
          }
        }
      }
    }
    expect(selectable, specs);
  });
}

Iterable<String> _llamaCppPinningSections(String changelog) sync* {
  final sections = RegExp(
    r'^## (.+)$',
    multiLine: true,
  ).allMatches(changelog).toList();
  for (final (index, section) in sections.indexed) {
    final end = index + 1 < sections.length
        ? sections[index + 1].start
        : changelog.length;
    if (changelog
        .substring(section.end, end)
        .contains('leehack/llamadart-native@$llamaCppTag`')) {
      yield section.group(1)!;
    }
  }
}

Matcher _releasedLlamaCppCompanionFloor(
  List<String> pinningSections, {
  required String coreVersion,
}) {
  final firstPinning = pinningSections.lastOrNull;
  final core = Version.parse(coreVersion);
  final coreMinor = Version(core.major, core.minor, 0);
  final minorFloor = coreMinor.toString();
  // A patch backport can predate the first matching companion in this minor.
  if (firstPinning != null && pinningSections.contains(minorFloor)) {
    final first = Version.parse(firstPinning);
    if (Version(first.major, first.minor, 0) < coreMinor) {
      return anyOf(firstPinning, minorFloor);
    }
  }
  return equals(firstPinning);
}
