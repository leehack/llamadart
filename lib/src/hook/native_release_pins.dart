/// Native runtime release pins consumed by `hook/build.dart`.
///
/// `tool/native/sync_native_release_pins.py` rewrites this file from published
/// release metadata. Hook logic stays in `hook/build.dart`.
library;

/// `leehack/llamadart-native` release tag downloaded for the llama.cpp runtime.
const llamaCppTag = 'v1.2.0-7';

/// The `llamadart-native` commit the [llamaCppTag] release was built from, as
/// its `assets.json` records it, or empty for a release without one.
const llamaCppNativeCommit = '18122d7e615e3521741ea34eddf890377c2c9629';

/// The first `llamadart_llama_cpp_flutter` release whose `Package.swift` pins
/// [llamaCppTag].
///
/// Incompatible-companion build errors name it, because a caret constraint on
/// an earlier companion can never resolve it. A core from
/// `appleCompanionLockstepStart` on names it only when it shares the core's
/// `MAJOR.MINOR`, and its own minor's first release otherwise. The native pin
/// sync sets it to the companion's next release whenever it moves the
/// companion pin.
const llamaCppAppleCompanionVersion = '0.39.0';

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
  'v1.2.0-7':
      '656d0fda8c378e1cf8839ea003074c409e9f0ab1cb1936a977027dc361c08ae4',
};

/// SHA-256 of each published `llamadart-native-<bundle>-<llamaCppTag>.tar.gz`
/// archive, keyed by bundle.
///
/// The hook verifies a downloaded or cached archive of the pinned release
/// against this map before extracting it.
const llamaCppBundleSha256 = <String, String>{
  'android-arm64':
      '14f130ed49f01a70d74f73562ccfd37fa694960fd76ea6374836c369198c7522',
  'android-x64':
      'ad98ab7459ff9daed9c05302918917513c6d2fc4fce6dc127162912826d42c07',
  'ios-arm64':
      'fb8d628dabd9fab9b4d5c487895b61a94c4a4910bd1dd38cb9489d3c143521ad',
  'ios-arm64-sim':
      'c73b337178c25df03e8ebc2531a771b610e3d3bfa857d90f544d2a13f8830c4c',
  'ios-x86_64-sim':
      '404f7221bc6d6c9023a27e72a6662a6d4c0956ebf2daeb3ef7e884c4b2bac167',
  'linux-arm64':
      '411fe0b4dc45aa169d7d713cac0ae00d0c7e04414d4f918bf22735012e24df4b',
  'linux-x64':
      '206e2c2abf5adbb8c4e086e81b2d16f262a90ebe71b089e33ccf886439f4f69b',
  'macos-arm64':
      '47c4a9c4070a497479eafea646dcf46175c4ad3f0b155f08a9eaa733dbcff8ee',
  'macos-x86_64':
      '0356081242b1f40afce6c0c03a66139a84f5dde7ba324dd829cb080eafb39764',
  'windows-arm64':
      'd72469b0ef7da3207dc1e66dabf668cc1dd33dead2782de9fe14b8e1c3fbbe75',
  'windows-x64':
      '89c6fc1cd14a8184cc921224a56703f426f9707aa0ca1e8333135bd30d5bd522',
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
    sha256: 'c2030af0460a0e1b5a31f40cb2eabbfc9ce575106a691f327c8bc1d8929fa7de',
    size: 6490940,
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'linux-x64',
    backend: 'openvino',
    archive: 'linux-x64-openvino',
    sha256: '3a7dd624d565eeea5209160c7882c486e59f873225960f11a428ab1ef5fed6ed',
    size: 12935252,
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'windows-x64',
    backend: 'cuda',
    archive: 'windows-x64-cuda12',
    sha256: '0d7e393660d9bd564e558ca37453e119419f7afc4a739a03e949f9d07120bd8d',
    size: 784380023,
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
const String? stableDiffusionAppleCompanionVersion = null;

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
