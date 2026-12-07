/// Native runtime release pins consumed by `hook/build.dart`.
///
/// `tool/native/sync_native_release_pins.py` rewrites this file from published
/// release metadata. Hook logic stays in `hook/build.dart`.
library;

/// `leehack/llamadart-native` release tag downloaded for the llama.cpp runtime.
const llamaCppTag = 'v1.1.1-1';

/// The first `llamadart_llama_cpp_flutter` release whose `Package.swift` pins
/// [llamaCppTag].
///
/// Incompatible-companion build errors name it, because a caret constraint on
/// an earlier companion can never resolve it. A core from
/// `appleCompanionLockstepStart` on names it only when it shares the core's
/// `MAJOR.MINOR`, and its own minor's first release otherwise. The native pin
/// sync sets it to the companion's next release whenever it moves the
/// companion pin.
const llamaCppAppleCompanionVersion = '0.25.1';

/// Earlier `leehack/llamadart-native` tags that a published Apple llama.cpp
/// companion pins and the build still accepts, each mapped to what its
/// frameworks lack compared with [llamaCppTag].
///
/// Empty while the core admits one llama.cpp commit: earlier frameworks are
/// built from another commit and their by-value struct layouts differ. Native
/// pin sync clears this map on a pin change, so earlier tags need new
/// compatibility proof.
const llamaCppCompatibleAppleCompanionTags = <String, String>{};

/// Exact XCFramework checksums for [llamaCppTag] and any admitted earlier
/// [llamaCppCompatibleAppleCompanionTags] entries.
///
/// Native pin sync preserves this proof on a same-tag refresh and replaces it
/// with the newly published artifact's checksum when the pin moves.
const llamaCppCompatibleAppleCompanionChecksums = <String, String>{
  'v1.1.1-1':
      'ef417f6c1ce1091f96a95b1fdc91ffce8cc21e1bcbf787926860f094b8538502',
};

/// SHA-256 of each published `llamadart-native-<bundle>-<llamaCppTag>.tar.gz`
/// archive, keyed by bundle.
///
/// The hook verifies a downloaded or cached archive of the pinned release
/// against this map before extracting it.
const llamaCppBundleSha256 = <String, String>{
  'android-arm64':
      '07a2e4ca10168da5c3ddfce87e120618a2610f1610aa9433d993b322ecb6018f',
  'android-x64':
      'fffaa16a5542cf1e894a4bc58ca349770834a1c7a69b344f5fd2f529afa2fae6',
  'ios-arm64':
      '6e981d091d4da5dfb58a501063c3d34c8d8af25abe75f66cd332ea92f5d3d5e8',
  'ios-arm64-sim':
      'c14945e667ca6cd9048687a85b0de6ab655f29f7310fe76891751f88e3240ffd',
  'ios-x86_64-sim':
      '42208d06959140fa2fa512734caaaf94c9c31dc0e8e47c9f10f695878e0d2459',
  'linux-arm64':
      '9cf3416e716ee6e3d9745d69bb01fdc1c41aeb00ab6cb2febe5f5f072bbbc4e5',
  'linux-x64':
      '0922212ad240fd4599143bb6558c272eb2a292b3d5238759cdabc44b062740ef',
  'macos-arm64':
      '53731795ee6ed91e0a10973abdc98b7c582db9f832107dc2b9a7e7b1134c62d7',
  'macos-x86_64':
      'fc43d73877fe84ff26e4d694bb2cb1c65219a5841ba2ce72af4f9c9112a12095',
  'windows-arm64':
      'cbc43e0dd869b8315dc950b57e2e60acca6deb946f2ff825f67b3e88356eefd6',
  'windows-x64':
      'ba27db9f62e14a4d4764766d2b4e4430e8d450cf6881ccd9ebb6014019a5ebcb',
};

/// The `hook_contract_version` of the [llamaCppTag] release's `assets.json`.
const llamaCppHookContractVersion = 2;

/// A backend module that [llamaCppTag] publishes as its own archive,
/// `llamadart-native-<archive>-<llamaCppTag>.tar.gz`, extracted over the
/// [bundle] archive when [backend] is selected.
class LlamaCppBackendSidecarSpec {
  /// Core bundle the sidecar extends, such as `windows-x64`.
  final String bundle;

  /// Backend the sidecar adds, such as `cuda`.
  final String backend;

  /// Archive key, such as `windows-x64-cuda12`.
  final String archive;

  /// SHA-256 of the published `.tar.gz` archive.
  final String sha256;

  /// Creates a spec for the [archive] sidecar.
  const LlamaCppBackendSidecarSpec({
    required this.bundle,
    required this.backend,
    required this.archive,
    required this.sha256,
  });
}

/// Every backend sidecar archive the [llamaCppTag] release publishes.
const llamaCppBackendSidecarSpecs = <LlamaCppBackendSidecarSpec>[
  LlamaCppBackendSidecarSpec(
    bundle: 'android-arm64',
    backend: 'hexagon',
    archive: 'android-arm64-hexagon',
    sha256: '2fb875aac13b0eb953fa49d28c25436d040e71d2f1e51b09c06b503e3831cb21',
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'linux-x64',
    backend: 'openvino',
    archive: 'linux-x64-openvino',
    sha256: '8062785c226fc032db754004bbe67407e90902828c7a2d09cb550c5ad26de96b',
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'windows-x64',
    backend: 'cuda',
    archive: 'windows-x64-cuda12',
    sha256: '42259f0e47c5260373e9e97773d1d2b620774ccd98cf53d80847e400b97d4991',
  ),
];

/// `leehack/litert-lm-native` release tag downloaded for the LiteRT-LM runtime.
const liteRtLmReleaseTag = 'v0.20.1-1';

/// LiteRT-LM cache directory version derived from [liteRtLmReleaseTag].
const liteRtLmVersion = '0.20.1-1';

/// A published LiteRT-LM runtime archive and the libraries it must contain.
class LiteRtLmBundleSpec {
  /// Release bundle key such as `linux-x64`.
  final String bundle;

  /// SHA-256 of the published `.tar.gz` archive.
  final String sha256;

  /// Library file names the extracted archive must provide.
  final Set<String> requiredLibraries;

  /// Creates a spec for [bundle].
  const LiteRtLmBundleSpec(
    this.bundle, {
    required this.sha256,
    required this.requiredLibraries,
  });
}

/// Every LiteRT-LM bundle the hook can download, keyed by [LiteRtLmBundleSpec.bundle].
const liteRtLmBundleSpecs = <LiteRtLmBundleSpec>[
  LiteRtLmBundleSpec(
    'android-arm64',
    sha256: '8046247bcb0400743948338b6b22c0766df25a030081f5ba910dd868404a0374',
    requiredLibraries: {
      'libGemmaModelConstraintProvider.so',
      'libLiteRtLm.so',
      'libwebgpu_dawn.so',
    },
  ),
  LiteRtLmBundleSpec(
    'android-x64',
    sha256: '833350171b351401dd4d3ace22abcb4697a517e29a0ad86b14c05752aa7d96a9',
    requiredLibraries: {
      'libGemmaModelConstraintProvider.so',
      'libLiteRtLm.so',
      'libwebgpu_dawn.so',
    },
  ),
  LiteRtLmBundleSpec(
    'ios-arm64',
    sha256: '52d47c750dfa1d0cd6db2ad6d0c236d0d681e5767fe4b7290b4cd25492f04c05',
    requiredLibraries: {'CLiteRTLM', 'LiteRtLm'},
  ),
  LiteRtLmBundleSpec(
    'ios-arm64-sim',
    sha256: '7c4f8cbfe52c9658ce1a465ace4484ba0ca1cc87eccd2ad096d37ddba1053266',
    requiredLibraries: {'CLiteRTLM', 'LiteRtLm'},
  ),
  LiteRtLmBundleSpec(
    'macos-arm64',
    sha256: '807c7d75cf61b679e4b33f8b8112d300b64a8d65b1c271179127a6d3d92d0e9f',
    requiredLibraries: {
      'libCLiteRTLM_mac.dylib',
      'libGemmaModelConstraintProvider.dylib',
      'libLiteRtLm.dylib',
      'libwebgpu_dawn.dylib',
    },
  ),
  LiteRtLmBundleSpec(
    'linux-arm64',
    sha256: 'a7bf64822d569e09add682b4026a341f9cb5220c33e58963b02c7952f67bd871',
    requiredLibraries: {
      'libGemmaModelConstraintProvider.so',
      'libLiteRtLm.so',
      'libwebgpu_dawn.so',
    },
  ),
  LiteRtLmBundleSpec(
    'linux-x64',
    sha256: '99d6717de004d780ef2eede064325b9dc12dcb8cdec021f64eb72ff3e14c4b3d',
    requiredLibraries: {
      'libGemmaModelConstraintProvider.so',
      'libLiteRtLm.so',
      'libwebgpu_dawn.so',
    },
  ),
  LiteRtLmBundleSpec(
    'windows-x64',
    sha256: 'c7df65d09a2bfd411653abd9f3a5a8ffe6bc273cba85a362cb4f67641f39d8a4',
    requiredLibraries: {
      'LiteRtLm.dll',
      'dxcompiler.dll',
      'dxil.dll',
      'libGemmaModelConstraintProvider.dll',
      'msvcp140.dll',
      'vcruntime140.dll',
      'vcruntime140_1.dll',
      'vcruntime140_threads.dll',
      'webgpu_dawn.dll',
    },
  ),
];

/// `leehack/stable-diffusion-native` release tag downloaded for the opt-in
/// stable-diffusion.cpp runtime.
const stableDiffusionReleaseTag = 'v0.4.0-2';

/// First Apple companion release containing [stableDiffusionReleaseTag], when known.
const String? stableDiffusionAppleCompanionVersion = null;

/// Explicitly qualified older Apple SD pins that preserve existing app locks.
///
/// The v0.4.0 image generation parameter layout is incompatible with the
/// v0.3.0 line. Clear and requalify this map whenever
/// [stableDiffusionReleaseTag] changes.
const stableDiffusionCompatibleAppleCompanionTags = <String, String>{};

/// Checksums of the exact published XCFrameworks accepted by the SD hook.
const stableDiffusionAppleCompanionChecksums = <String, String>{
  'v0.4.0-2':
      'bb9e5fb002297185299bfae8b7001d96ea99f03a54b9fda8c351cf2d570e0c2b',
};

/// stable_diffusion cache directory version derived from
/// [stableDiffusionReleaseTag].
const stableDiffusionVersion = '0.4.0-2';

/// A published stable-diffusion-native runtime archive and its required libraries.
class StableDiffusionBundleSpec {
  /// Release bundle key such as `linux-x64-vulkan`.
  final String bundle;

  /// SHA-256 of the published `.tar.gz` archive.
  final String sha256;

  /// Library file names the archive must provide under `lib/`.
  final Set<String> requiredLibraries;

  /// Library that exposes the stable-diffusion.cpp API.
  String get primaryLibrary => switch (bundle.split('-').first) {
    'windows' => 'stable-diffusion.dll',
    'android' || 'linux' => 'libstable-diffusion.so',
    _ => 'libstable-diffusion.dylib',
  };

  /// Creates a spec for [bundle].
  const StableDiffusionBundleSpec(
    this.bundle, {
    required this.sha256,
    required this.requiredLibraries,
  });
}

/// Every stable_diffusion bundle the hook can download, keyed by
/// [StableDiffusionBundleSpec.bundle].
const stableDiffusionBundleSpecs = <StableDiffusionBundleSpec>[
  StableDiffusionBundleSpec(
    'android-arm64',
    sha256: '38903baa7c40b18c91d358d31fcf3e0c02094bb547ed250b813ef70577467ea3',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'ios-arm64',
    sha256: '53f25c847be5a65fda97b9380b93bbcfa6dfb33a797edbaf31be3ccfaf408e8a',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'ios-arm64-sim',
    sha256: 'e8a3a02387df489ce9c101796c6b3fa1946352278260ab869235547d254da2b3',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'ios-x64-sim',
    sha256: '330611edfb5a8e471849e736961d328d99a2f80552fa6897a429ba37349fbf8f',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'macos-arm64',
    sha256: 'ff59a1df6a5941eceffb61ac593dc3f6256554b1131f50c02233d13ff6a1aeb5',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'macos-x64',
    sha256: '61c8bad915fc35087a8fc6cb5c7f89088504cf62219d45840bde7a3903c6051c',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'linux-arm64',
    sha256: '67f2d84a66a5fd3d004c9067dc43ce2bfa7ac39bb08dddcd48773061975742a9',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-arm64-vulkan',
    sha256: '88bb0b66674cfef7620bc5e720395b80487ad9f99ca0ebdb6e561ee9538bc3ae',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-x64',
    sha256: 'e128c39cd9cf3d293423a9fbc530f099ec8886b3a18b6b441678c686a3d0697b',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-x64-vulkan',
    sha256: '2f7034c3bcdd6b2512da41b7d98355a4df79bf0e5835e15a6b3dac3234c517cb',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'windows-x64',
    sha256: '8735b4dc8f34148f73800bca4186625a562b543cfc96ed31997d0d4d68c7ab02',
    requiredLibraries: {
      'msvcp140.dll',
      'msvcp140_codecvt_ids.dll',
      'stable-diffusion.dll',
      'vcruntime140.dll',
      'vcruntime140_1.dll',
    },
  ),
  StableDiffusionBundleSpec(
    'windows-x64-vulkan',
    sha256: 'fdc0cffd83919501d40ee65a7fc9e578bbf3a247ac6b293a5c71330c3bf79d18',
    requiredLibraries: {
      'msvcp140.dll',
      'msvcp140_codecvt_ids.dll',
      'stable-diffusion.dll',
      'vcruntime140.dll',
      'vcruntime140_1.dll',
    },
  ),
];
