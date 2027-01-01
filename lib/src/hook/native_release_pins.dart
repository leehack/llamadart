/// Native runtime release pins consumed by `hook/build.dart`.
///
/// `tool/native/sync_native_release_pins.py` rewrites this file from published
/// release metadata. Hook logic stays in `hook/build.dart`.
library;

/// `leehack/llamadart-native` release tag downloaded for the llama.cpp runtime.
const llamaCppTag = 'v1.2.0-8';

/// The `llamadart-native` commit the [llamaCppTag] release was built from, as
/// its `assets.json` records it, or empty for a release without one.
const llamaCppNativeCommit = '64221b58e4339af53022b9ba27eb2127955df22f';

/// The first `llamadart_llama_cpp_flutter` release whose `Package.swift` pins
/// [llamaCppTag].
///
/// Incompatible-companion build errors name it, because a caret constraint on
/// an earlier companion can never resolve it. A core from
/// `appleCompanionLockstepStart` on names it only when it shares the core's
/// `MAJOR.MINOR`, and its own minor's first release otherwise. The native pin
/// sync sets it to the companion's next release whenever it moves the
/// companion pin.
const llamaCppAppleCompanionVersion = '0.40.0';

/// Earlier `leehack/llamadart-native` tags that a published Apple llama.cpp
/// companion pins and the build still accepts, each mapped to what its
/// frameworks lack compared with [llamaCppTag].
///
/// Native pin sync clears this map on a pin change, so earlier tags need new
/// compatibility proof.
const llamaCppCompatibleAppleCompanionTags = <String, String>{};

/// Exact XCFramework checksums for [llamaCppTag] and any admitted earlier
/// [llamaCppCompatibleAppleCompanionTags] entries.
///
/// Native pin sync preserves this proof on a same-tag refresh and replaces it
/// with the newly published artifact's checksum when the pin moves.
const llamaCppCompatibleAppleCompanionChecksums = <String, String>{
  'v1.2.0-8':
      '09fc1e029a830e41af24d7ae00212d15a46f175b69c14da321ffaae62d9de493',
};

/// SHA-256 of each published `llamadart-native-<bundle>-<llamaCppTag>.tar.gz`
/// archive, keyed by bundle.
///
/// The hook verifies a downloaded or cached archive of the pinned release
/// against this map before extracting it.
const llamaCppBundleSha256 = <String, String>{
  'android-arm64':
      '791fc6f15cbd360085ae6fce0c5f6a0aa1534f152191292091e1adec31f4945f',
  'android-x64':
      '01c489809cae1fe1f8ce8fa6fc1f42b2340c51dfeb07d0db7b73a9f1d7d3d833',
  'ios-arm64':
      '9a2207430d08f51394911fc4e638f4125f39bd0620f81941192b56f175d9ea37',
  'ios-arm64-sim':
      'fbba7b573da23be1f54e9a47cdd90a591f538738aff89bdc438e2ccbdcba988f',
  'ios-x86_64-sim':
      '02f2bfb415a1343516f0e83422d0ea92ba0e991c96b7bf83f8eb664daec4444d',
  'linux-arm64':
      '5b1747edef39e44be7325c7d960f13741f41b80328caeae743eaf0255863d05c',
  'linux-x64':
      'be4f4a4f7a761191a4923bfdf3e9422118d969759906ada8bb0f8c76b0b05377',
  'macos-arm64':
      '4cee4f5215b9e6797eb5395914b7b7959b1c4f997dc362987dc78362d8c86f6d',
  'macos-x86_64':
      '1e49463d7cd2c8059c09b36ed5cc9202aad3db6d370615d076398867dcc8de23',
  'windows-arm64':
      '3a083612f506e4106824f4d80383cd01b71c55cf6d99c5f8632b6296e68a43ef',
  'windows-x64':
      '336cf02ba5836493ccb3325bceab39a3101114d45e996df874fda57b1074e601',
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

  /// Size in bytes of the published `.tar.gz` archive.
  final int size;

  /// Creates a spec for the [archive] sidecar.
  const LlamaCppBackendSidecarSpec({
    required this.bundle,
    required this.backend,
    required this.archive,
    required this.sha256,
    required this.size,
  });
}

/// Every backend sidecar archive the [llamaCppTag] release publishes.
const llamaCppBackendSidecarSpecs = <LlamaCppBackendSidecarSpec>[
  LlamaCppBackendSidecarSpec(
    bundle: 'android-arm64',
    backend: 'hexagon',
    archive: 'android-arm64-hexagon',
    sha256: '1120f1b7dc78f6e082eed3f6b3fcaf7723a3c7a5ecb0cdc02bd1b5b472de1196',
    size: 6490939,
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'linux-x64',
    backend: 'openvino',
    archive: 'linux-x64-openvino',
    sha256: '997f8b1040840fa743389786c3a53ce3fd08f11991896523730980558f5e606c',
    size: 12935252,
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'windows-x64',
    backend: 'cuda',
    archive: 'windows-x64-cuda12',
    sha256: 'ee5df42ab494b16e3b6d4ae3ffe70ee4e9b17287aee471b6a0bf13f8c156b6e5',
    size: 784390617,
  ),
];

/// `leehack/litert-lm-native` release tag downloaded for the LiteRT-LM runtime.
const liteRtLmReleaseTag = 'v0.21.0-4';

/// LiteRT-LM cache directory version derived from [liteRtLmReleaseTag].
const liteRtLmVersion = '0.21.0-4';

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
    sha256: '005ffac60f660f6049efeacf9f6873fd440e7b0d22d1cf65b0774704e460d7df',
    requiredLibraries: {'libLiteRtLm.so', 'libwebgpu_dawn.so'},
  ),
  LiteRtLmBundleSpec(
    'android-x64',
    sha256: 'd213ff7f02e0fef633897690ddb695d9e4e5ffcfec97366da1ac95a353dc0966',
    requiredLibraries: {'libLiteRtLm.so', 'libwebgpu_dawn.so'},
  ),
  LiteRtLmBundleSpec(
    'ios-arm64',
    sha256: '9173395027c7deb23a655bf8d9ed7ed62f23384d97ba2eae36a6f4d038de9b35',
    requiredLibraries: {'CLiteRTLM', 'LiteRtLm'},
  ),
  LiteRtLmBundleSpec(
    'ios-arm64-sim',
    sha256: '1e8a7a2f4d18177812bb603c2f13fb1979a5bc2901f7a53115a1e4f1778c8820',
    requiredLibraries: {'CLiteRTLM', 'LiteRtLm'},
  ),
  LiteRtLmBundleSpec(
    'macos-arm64',
    sha256: '4fc45c7d09a4f8c13aa81e0920787c9a4c806c5ec991e6b071a87cbda72e7a14',
    requiredLibraries: {
      'libCLiteRTLM_mac.dylib',
      'libLiteRtLm.dylib',
      'libwebgpu_dawn.dylib',
    },
  ),
  LiteRtLmBundleSpec(
    'linux-arm64',
    sha256: '9c1903ae1f6ab824bac3815f573039d4e032cfa720c9a2078b84d715a701deb8',
    requiredLibraries: {'libLiteRtLm.so', 'libwebgpu_dawn.so'},
  ),
  LiteRtLmBundleSpec(
    'linux-x64',
    sha256: '77821b1cae0efb8eb13e31ef2f1e9d38a1ef3e835f7be8b0520a37d0a0a0648f',
    requiredLibraries: {'libLiteRtLm.so', 'libwebgpu_dawn.so'},
  ),
  LiteRtLmBundleSpec(
    'windows-x64',
    sha256: '1687ecf0cff9cccd4d3d07758103735891ee129b0122cf5713fdc58ea616a7f9',
    requiredLibraries: {
      'LiteRtLm.dll',
      'dxcompiler.dll',
      'dxil.dll',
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
const stableDiffusionReleaseTag = 'v0.5.0-8';

/// stable-diffusion.cpp source commit whose wrapper ABI this package expects.
const stableDiffusionRuntimeCommit = 'da52b0f2ccd6310d0466acc3add1402bdde4d3ed';

/// First Apple companion release containing [stableDiffusionReleaseTag], when known.
const stableDiffusionAppleCompanionVersion = '0.39.0';

/// Explicitly qualified older Apple SD pins that preserve existing app locks.
///
/// The v0.4.0 image generation parameter layout is incompatible with the
/// v0.3.0 line. Clear and requalify this map whenever
/// [stableDiffusionReleaseTag] changes.
const stableDiffusionCompatibleAppleCompanionTags = <String, String>{};

/// Checksums of the exact published XCFrameworks accepted by the SD hook.
const stableDiffusionAppleCompanionChecksums = <String, String>{
  'v0.5.0-8':
      'ee5a66b4088d2d14664ea87d25df5442c11dc106754d191a7a65f49ec1287bb3',
};

/// stable_diffusion cache directory version derived from
/// [stableDiffusionReleaseTag].
const stableDiffusionVersion = '0.5.0-8';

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
    sha256: 'f242c1382d269d3ba8ce18d02b19cd1c406c75764c662a2f263f3689abe80ffc',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'ios-arm64',
    sha256: 'af16c881f9c1e48e5ab8ed6442344d69431cfa8300dfffc559ba77b64ae2f827',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'ios-arm64-sim',
    sha256: '3d8db8b7db349e1e92733f9e1ed56fda6389cfc75b636445cef39067e9a777fc',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'ios-x64-sim',
    sha256: '06fb4eadeb300affe7edd540ac5c3953bb2d0226b9b7d2eca8b5e06cc7131436',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'macos-arm64',
    sha256: '75a9f9f463a6ea7925722de7505c511b703bb3017c887b6fc91ee35ab4a0f55f',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'macos-x64',
    sha256: 'dd6e8f29f379cd468996082f058507850ac779f90e2db6e43640997c07730c9b',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'linux-arm64',
    sha256: '969da842905677dc20f936ffcf4305e2e7d2b93b077c5613f2274d1344788f71',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-arm64-vulkan',
    sha256: '103e644dd443e6e8050e12602099b6478c65a50890a3354fc7e8b1a688d8652e',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-x64',
    sha256: '0459e2e562d165ab6156578cb5c5f496e2de041fd251cab31e74e106095e3c29',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-x64-vulkan',
    sha256: '03ffdc7410b21d4e56fd6a9122352934a7999b62eb4271f6fba076f020e8bd92',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'windows-x64',
    sha256: '448a47c1e614a310e8d16a24ecb22e89d881d85ace0371cb6a3a1fb95ab19f35',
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
    sha256: 'f383617f23e600bd72d668e4ddd32d8ae1e24e5798dc5b2a2cd9182ccd971e04',
    requiredLibraries: {
      'msvcp140.dll',
      'msvcp140_codecvt_ids.dll',
      'stable-diffusion.dll',
      'vcruntime140.dll',
      'vcruntime140_1.dll',
    },
  ),
];

/// The only llama.cpp commit whose struct layouts the generated bindings
/// match. Every `llamadart-native` release built from it is admitted and no
/// other runtime is: a mismatched runtime reads and writes by-value structs at
/// the wrong offsets, so there is deliberately no override.
const String admittedLlamaCppCommit =
    '7b923e60af99239b876f33c192b736623ab573cf';

/// The llama.cpp release [admittedLlamaCppCommit] is tagged as.
const String admittedLlamaCppRelease = 'v1.2.0';

const String _identityPrefix = 'llamadart-native-build/1;';
const String _commitKey = ';llama.cpp=';

/// Whether [identity], as reported by `llama_dart_build_identity`, names a
/// runtime built from [admittedLlamaCppCommit].
bool admitsRuntimeBuildIdentity(String? identity) {
  if (identity == null || !identity.startsWith(_identityPrefix)) return false;
  final start = identity.indexOf(_commitKey);
  if (start < 0 || identity.indexOf(_commitKey, start + 1) >= 0) return false;
  final valueStart = start + _commitKey.length;
  final end = identity.indexOf(';', valueStart);
  return end >= 0 &&
      identity.substring(valueStart, end) == admittedLlamaCppCommit;
}
