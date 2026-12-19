/// Native runtime release pins consumed by `hook/build.dart`.
///
/// `tool/native/sync_native_release_pins.py` rewrites this file from published
/// release metadata. Hook logic stays in `hook/build.dart`.
library;

/// `leehack/llamadart-native` release tag downloaded for the llama.cpp runtime.
const llamaCppTag = 'v1.1.1-6';

/// The first `llamadart_llama_cpp_flutter` release whose `Package.swift` pins
/// [llamaCppTag].
///
/// Incompatible-companion build errors name it, because a caret constraint on
/// an earlier companion can never resolve it. A core from
/// `appleCompanionLockstepStart` on names it only when it shares the core's
/// `MAJOR.MINOR`, and its own minor's first release otherwise. The native pin
/// sync sets it to the companion's next release whenever it moves the
/// companion pin.
const llamaCppAppleCompanionVersion = '0.31.0';

/// Earlier `leehack/llamadart-native` tags that a published Apple llama.cpp
/// companion pins and the build still accepts, each mapped to what its
/// frameworks lack compared with [llamaCppTag].
///
/// Native pin sync clears this map on a pin change, so earlier tags need new
/// compatibility proof.
const llamaCppCompatibleAppleCompanionTags = <String, String>{
  'v1.1.1-5':
      'session-file and n-gram cache path redaction and VoxCPM2 PCM streaming',
};

/// Exact XCFramework checksums for [llamaCppTag] and any admitted earlier
/// [llamaCppCompatibleAppleCompanionTags] entries.
///
/// Native pin sync preserves this proof on a same-tag refresh and replaces it
/// with the newly published artifact's checksum when the pin moves.
const llamaCppCompatibleAppleCompanionChecksums = <String, String>{
  'v1.1.1-5':
      '6d093ce09d8ccea95cb052453db8fe4c93926d293656deed94fc32b0c4b01677',
  'v1.1.1-6':
      '66d2edc486102be0fce7cab930b982c06257a5ae5f75abe7bf7be76fa077c52d',
};

/// SHA-256 of each published `llamadart-native-<bundle>-<llamaCppTag>.tar.gz`
/// archive, keyed by bundle.
///
/// The hook verifies a downloaded or cached archive of the pinned release
/// against this map before extracting it.
const llamaCppBundleSha256 = <String, String>{
  'android-arm64':
      'f50473d83ec00d90841e2ee3ea14e9c06dbb43800ce284d50362ad3ea6c86fe4',
  'android-x64':
      '0d044b99bcf80e318f2347ee959a9030bb78a4a54e3d158a1c4b834660b06da7',
  'ios-arm64':
      '4db4f112c7ac02ad9066984473e15249851d41199f815225b84067fdd3a9ecfd',
  'ios-arm64-sim':
      '8d3f21ef0227861054a8e0187d3fb9d73d67ab4f6a6d6044d00f1e953c781dea',
  'ios-x86_64-sim':
      '6505ae333c4dbf216914efc2380259c586f2db0554257c22058cbfeadf9300b3',
  'linux-arm64':
      '11edf8bde090e022ee818c1490a2f0ac2450db51b8cd8c0ef309f1049ea92f3c',
  'linux-x64':
      '1aa70461423c4287e94b518207d47c1b20f00e031cbe0e9ad645db34664fada0',
  'macos-arm64':
      '58c37745fc9a167a56301436a9378775449e18eb9ced534fcbd3c96bdba3b877',
  'macos-x86_64':
      '9dacc2e6001dcececefae00a90e98b4d2f20999bc58d16da448f57d4360b0ee3',
  'windows-arm64':
      '309571e371c56926f1494fea7b6b3f75d54c61f87e0980a2b1525436b90bb1ea',
  'windows-x64':
      '17b5303017c723c319aba7fd622b4c1c8a3c47575cd33cc505287e37a68b3fc9',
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
    sha256: 'ced8caf0c920aab44d8fab6056c11f37162608db2d87eb30691e547dd4fbf190',
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'linux-x64',
    backend: 'openvino',
    archive: 'linux-x64-openvino',
    sha256: 'f6d5948679ebf8ea188c63d1eb4482afbbe51b26b80705ea587afe4c79da628e',
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'windows-x64',
    backend: 'cuda',
    archive: 'windows-x64-cuda12',
    sha256: '89c94f93aa39996002bca6f4b4d8e6b766e71e7c936d35ccb11572f50a311d0d',
  ),
];

/// `leehack/litert-lm-native` release tag downloaded for the LiteRT-LM runtime.
const liteRtLmReleaseTag = 'v0.20.2';

/// LiteRT-LM cache directory version derived from [liteRtLmReleaseTag].
const liteRtLmVersion = '0.20.2';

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
    sha256: 'b3e16d23347bc16cfcc97c2a139e28d2fcae9e5bb70767fc7d0815a8b8c769cf',
    requiredLibraries: {
      'libGemmaModelConstraintProvider.so',
      'libLiteRtLm.so',
      'libwebgpu_dawn.so',
    },
  ),
  LiteRtLmBundleSpec(
    'android-x64',
    sha256: '2a4b0902a19ecf2bfd62c854c29f3bb7c49089ccec778165aa8dfd415a8dabb7',
    requiredLibraries: {
      'libGemmaModelConstraintProvider.so',
      'libLiteRtLm.so',
      'libwebgpu_dawn.so',
    },
  ),
  LiteRtLmBundleSpec(
    'ios-arm64',
    sha256: '83240dbd971c31012e84feca49c01c98241f54be95178ac76c863105b7c53c03',
    requiredLibraries: {'CLiteRTLM', 'LiteRtLm'},
  ),
  LiteRtLmBundleSpec(
    'ios-arm64-sim',
    sha256: 'b6b0554869fd8ce068af56239765f34115cb17e03a25636408af088e63bd1022',
    requiredLibraries: {'CLiteRTLM', 'LiteRtLm'},
  ),
  LiteRtLmBundleSpec(
    'macos-arm64',
    sha256: 'cd54985b97262abfc7fec1561097eb5f43f1dbb6b720522117c404aa0581049a',
    requiredLibraries: {
      'libCLiteRTLM_mac.dylib',
      'libGemmaModelConstraintProvider.dylib',
      'libLiteRtLm.dylib',
      'libwebgpu_dawn.dylib',
    },
  ),
  LiteRtLmBundleSpec(
    'linux-arm64',
    sha256: 'd50499609723b4aba6243d221878a002190d2e41f710bc6d2d9d6bcd93ca5402',
    requiredLibraries: {
      'libGemmaModelConstraintProvider.so',
      'libLiteRtLm.so',
      'libwebgpu_dawn.so',
    },
  ),
  LiteRtLmBundleSpec(
    'linux-x64',
    sha256: '5f6bb8ed84b9680accf09a018b1103fd386efe72e581f74910e51585003122e7',
    requiredLibraries: {
      'libGemmaModelConstraintProvider.so',
      'libLiteRtLm.so',
      'libwebgpu_dawn.so',
    },
  ),
  LiteRtLmBundleSpec(
    'windows-x64',
    sha256: '983d53956bfd0d4e222ddce5d1067056d31538e5f79c56eb30f5ffb534d055e4',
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
const stableDiffusionReleaseTag = 'v0.5.0';

/// First Apple companion release containing [stableDiffusionReleaseTag], when known.
const stableDiffusionAppleCompanionVersion = '0.29.0';

/// Explicitly qualified older Apple SD pins that preserve existing app locks.
///
/// The v0.4.0 image generation parameter layout is incompatible with the
/// v0.3.0 line. Clear and requalify this map whenever
/// [stableDiffusionReleaseTag] changes.
const stableDiffusionCompatibleAppleCompanionTags = <String, String>{};

/// Checksums of the exact published XCFrameworks accepted by the SD hook.
const stableDiffusionAppleCompanionChecksums = <String, String>{
  'v0.5.0': 'e5438ef4478da6663b101e34ede072d3e69b880a6e3f7ade44523bf87169957a',
};

/// stable_diffusion cache directory version derived from
/// [stableDiffusionReleaseTag].
const stableDiffusionVersion = '0.5.0';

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
    sha256: 'cf3cfeea6cf57ff00c446168eb11b064097822d11492fac16014a26f4db518e0',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'ios-arm64',
    sha256: '398a69d5efa8f85587228baa323f45976da4dfa534bb03934b134bf132981359',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'ios-arm64-sim',
    sha256: 'b6d8540d2b9059f2e942ca3dcfcb6cb46d5f06207fe12fd0cb6c0e804ba525c9',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'ios-x64-sim',
    sha256: '1593919d632c44fc0503fba4b2a4b44dac59b66c02d3c56f8723eacebf9f044e',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'macos-arm64',
    sha256: '0a3a157cdc65f6b900f5c3052ee985445f91e36d9c4a9d1692b7a2e36140f061',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'macos-x64',
    sha256: 'a5e770c4a222309aece0b9cc7f7e270861ee5e22188808fc77f4e4d6dfe747eb',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'linux-arm64',
    sha256: 'aa44be82e60e1088f198c6f8a1242d7e59d5108d31090e09f0a1ffa6f2afa311',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-arm64-vulkan',
    sha256: '6c42a3bd33058b38447a041f01a478a955eee9051b949664166b8255c95f3746',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-x64',
    sha256: '31727e0c79b50e3c45d60415d232a35e76f1a43788364021a662b54684cd19d7',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-x64-vulkan',
    sha256: 'f480f03368cf9f4c015de45d250d5e6be99a4fec0b7ee1170e7c90432dea2946',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'windows-x64',
    sha256: 'f3a925fe708269d9321caec2d4063bbfdc0ca8a93cdd1eccd6cca2c3f2fccdab',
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
    sha256: '4119234ad7fd9e43b71454fd52ff2eaf894695352db9cbff60acf402255974a0',
    requiredLibraries: {
      'msvcp140.dll',
      'msvcp140_codecvt_ids.dll',
      'stable-diffusion.dll',
      'vcruntime140.dll',
      'vcruntime140_1.dll',
    },
  ),
];
