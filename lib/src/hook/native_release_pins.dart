/// Native runtime release pins consumed by `hook/build.dart`.
///
/// `tool/native/sync_native_release_pins.py` rewrites this file from published
/// release metadata. Hook logic stays in `hook/build.dart`.
library;

/// `leehack/llamadart-native` release tag downloaded for the llama.cpp runtime.
const llamaCppTag = 'v1.3.0';

/// The `llamadart-native` commit the [llamaCppTag] release was built from, as
/// its `assets.json` records it, or empty for a release without one.
const llamaCppNativeCommit = '60ac9fbebb8e4d6d6be8a49e6bdfec34afa7f3d6';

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
  'v1.3.0': '1bf3b46ac9dd3892419cfa6029b91d91b4efdb89c26907e3469cadba09de295d',
};

/// SHA-256 of each published `llamadart-native-<bundle>-<llamaCppTag>.tar.gz`
/// archive, keyed by bundle.
///
/// The hook verifies a downloaded or cached archive of the pinned release
/// against this map before extracting it.
const llamaCppBundleSha256 = <String, String>{
  'android-arm64':
      '99100961d88db38b3e5464deb2585a80bbd522bcaff81a1abe6de10716359a29',
  'android-x64':
      'c9c85c4dc59a2b3919855714505865df92f5c4f7aa6da40e949b9e6cf8873c39',
  'ios-arm64':
      'bc8964a0b2a4dc96625dcf44c7e02a1afc0ef23368d9f502139755b64b48f663',
  'ios-arm64-sim':
      'c3339562c7ab6bb12a803ba479d8cddff90464a350f30cb2e6dadaeac2e7d4e8',
  'ios-x86_64-sim':
      '945bb83b479cc06af2134d27469a3d18ce91e952a8f763e13232fbcd067864f4',
  'linux-arm64':
      '2468b9c4d8bc09315ca67c8979f87146de97f2106723227d47395fea71a085d6',
  'linux-x64':
      '818144d9040e33bd9b918065f0855802845c418ff170dd54ec6d4b5fcaa7fd48',
  'macos-arm64':
      '8cf40189ec4ae77489779d1f2c06e79ce6db3586987cb426fda0f4705fd6ad75',
  'macos-x86_64':
      'ec874c5fd0155bed3149feb9edd9f3b555ce78d485c5941bf7c6a7e8c6021b1e',
  'windows-arm64':
      '57fd186bdba5f994a53381d1410e5514ecb1b146f574db40536fb53c99de051a',
  'windows-x64':
      '0b60b6725730496077c5ce594fbeac51d8e4e5a6978d398e3754365db9b70023',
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
    sha256: '4dba4df86e97034e97f1670c3c628bdff7b4d867da5edf0ad7c95aaee2e1f81e',
    size: 6502985,
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'linux-x64',
    backend: 'openvino',
    archive: 'linux-x64-openvino',
    sha256: '0e69c30707eaec493bbd4f72bb3499e1ce707e30137ab761fa22733e2ecf488c',
    size: 13103511,
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'windows-x64',
    backend: 'cuda',
    archive: 'windows-x64-cuda12',
    sha256: '05d07a4dd3f269d4015d6cf2fd0205afcc5729d468b0bd463e1789ca11f4518c',
    size: 786929218,
  ),
];

/// `leehack/litert-lm-native` release tag downloaded for the LiteRT-LM runtime.
const liteRtLmReleaseTag = 'v0.21.0-5';

/// LiteRT-LM cache directory version derived from [liteRtLmReleaseTag].
const liteRtLmVersion = '0.21.0-5';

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
    sha256: 'b6e27ae845178ac81cbbae5072ce93267a3d3dbcd5ff5a128c879d8f1648f608',
    requiredLibraries: {'libLiteRtLm.so', 'libwebgpu_dawn.so'},
  ),
  LiteRtLmBundleSpec(
    'android-x64',
    sha256: 'c9acf1478fc7c80d6260badf0f4e83648fd519979dff6a4f593c2697a1938102',
    requiredLibraries: {'libLiteRtLm.so', 'libwebgpu_dawn.so'},
  ),
  LiteRtLmBundleSpec(
    'ios-arm64',
    sha256: '67afbe60123b706595401dd396df804a46da1ce316a2f1c32bc147075ddb89d0',
    requiredLibraries: {'CLiteRTLM', 'LiteRtLm'},
  ),
  LiteRtLmBundleSpec(
    'ios-arm64-sim',
    sha256: '3a33e7c61453c88d1175680a4df7ab3a79dcead5d0ff053a99d17faf1d699b7c',
    requiredLibraries: {'CLiteRTLM', 'LiteRtLm'},
  ),
  LiteRtLmBundleSpec(
    'macos-arm64',
    sha256: '55421ca379c94289d86357440f50857a9f7a42206084b83bca81b767472a35cb',
    requiredLibraries: {
      'libCLiteRTLM_mac.dylib',
      'libLiteRtLm.dylib',
      'libwebgpu_dawn.dylib',
    },
  ),
  LiteRtLmBundleSpec(
    'linux-arm64',
    sha256: 'f3706bd89d6a8436052fa0c56a15410705df6e4b08707d6661d7ec08b180e473',
    requiredLibraries: {'libLiteRtLm.so', 'libwebgpu_dawn.so'},
  ),
  LiteRtLmBundleSpec(
    'linux-x64',
    sha256: '5334c31becbde8d39034827593162e91ef1b5108bf1354bc8034bd172c14dbdd',
    requiredLibraries: {'libLiteRtLm.so', 'libwebgpu_dawn.so'},
  ),
  LiteRtLmBundleSpec(
    'windows-x64',
    sha256: 'a6188993bb218d822c24daf80cb5eae4423b7ac1a0c3de4b3d3a86b60d66a3f9',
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
    'f1abd29bce8675f9c57a8d970e8a520b37f87b2a';

/// The llama.cpp release [admittedLlamaCppCommit] is tagged as.
const String admittedLlamaCppRelease = 'v1.3.0';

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
