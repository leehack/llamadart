/// Native runtime release pins consumed by `hook/build.dart`.
///
/// `tool/native/sync_native_release_pins.py` rewrites this file from published
/// release metadata. Hook logic stays in `hook/build.dart`.
library;

/// `leehack/llamadart-native` release tag downloaded for the llama.cpp runtime.
const llamaCppTag = 'v1.2.0-6';

/// The `llamadart-native` commit the [llamaCppTag] release was built from, as
/// its `assets.json` records it, or empty for a release without one.
const llamaCppNativeCommit = '167a41139af08dbc71cffdc2ad4255afb3bc1b6f';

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
  'v1.2.0-6':
      '6f20dd7aa1ba21a9d889102be24b315962fc85889564b59920abc7e08d17ee32',
};

/// SHA-256 of each published `llamadart-native-<bundle>-<llamaCppTag>.tar.gz`
/// archive, keyed by bundle.
///
/// The hook verifies a downloaded or cached archive of the pinned release
/// against this map before extracting it.
const llamaCppBundleSha256 = <String, String>{
  'android-arm64':
      '8603722362ca45d8667a3f3b94799f3a430c37c671061e018623d5d7493e4ce9',
  'android-x64':
      'abcf281595a020465c4362b33ac03662216f478c5162c7dfd91bd3b1729432e8',
  'ios-arm64':
      'b6fee77715b6b9eb252eb25b705926f6811525a2fa193e811b7239c9f0657df3',
  'ios-arm64-sim':
      '632d326996c979283f1d61f9563c5f1b15c10e970c1c0b8aeb71853967fb7458',
  'ios-x86_64-sim':
      '5a8b65b7b88887d0c36df7ad497f6bf2564ed47dbf98a597fd2b3171ae7047e5',
  'linux-arm64':
      'a364854dd4d5e138ac0b7d14ab76bb2bb7fbecdd28eb7bca9eaf1079e56699ff',
  'linux-x64':
      'ef42471b8af9f223054981124579d021ae344fd67ee4cd5b21923a66b67083d1',
  'macos-arm64':
      'b6f73ad5d432adf6292c0dfbe05257824fc65825ed229966002a60cc48bd6c00',
  'macos-x86_64':
      '2a9e4293958a39875642b441d167ba50ad5e48ab51388bd453bb17e1d9fa9c8e',
  'windows-arm64':
      '9093a6701ac7ef299fb1296533eaace4a5d112ef61d9db5a08dafd4746341802',
  'windows-x64':
      '9bddf417d4271ea089f60f3da7f153c303262ba113a4e9e4b79cfed9edb8c3cf',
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
    sha256: '63b485c0b44e2c076c13a011db25e52d014c5bfbf0349af273cc9b118f915f9d',
    size: 6490944,
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'linux-x64',
    backend: 'openvino',
    archive: 'linux-x64-openvino',
    sha256: '48972fbe5973ef4af921e21f9e0f1cda3f1a3881b96bd2dbb5426032c4d448e1',
    size: 12935243,
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'windows-x64',
    backend: 'cuda',
    archive: 'windows-x64-cuda12',
    sha256: 'e210d2bfa80074d1b008afa3b16155d1a0b08e88a0b6edf650790285716d0184',
    size: 784385465,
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
const stableDiffusionReleaseTag = 'v0.5.0-7';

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
  'v0.5.0-7':
      '22a043aae42dfbf873f5afa8d511fdf44cbecfb4919ad1047bc4750a9f60fcc3',
};

/// stable_diffusion cache directory version derived from
/// [stableDiffusionReleaseTag].
const stableDiffusionVersion = '0.5.0-7';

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
    sha256: 'a3e24301a7c02b1f5141170a5117a22c77016e7d25dee94a301bac8021efe391',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'ios-arm64',
    sha256: '920a81cd15ff6df9c3f0b6ebca727207159cb1bd5157713e426b1530b465ffb8',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'ios-arm64-sim',
    sha256: 'd736322f9213fbbc6b004cf9c9e46216df785ae5a776ff866ff7dee2379d3f2e',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'ios-x64-sim',
    sha256: 'c03fc07182254da2b2bab994d67ee03f49e4ecf902bbc64ff684c8e22e027ebf',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'macos-arm64',
    sha256: '7a635ac76c881082fe3ac876a2c3ac435b680cb6c649bcb08a7f3018498bee45',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'macos-x64',
    sha256: 'e94608600360c8e2e9f18eb9f8ca328744b577acdf364de4ca34a7b4d92d9425',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'linux-arm64',
    sha256: 'e40a8e1c01ffe9dc507b24ea409952485a05da38cea6f8c7b99abca3095ea7f8',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-arm64-vulkan',
    sha256: '12a2a5f45c9501a6ef53c9e83d702e7fee2092f2c78f4fb27fbb242347d501dd',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-x64',
    sha256: 'df0dbd88325afac3bfb5312e39102af7acedcd31c428e9dc893d31182970d5d7',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-x64-vulkan',
    sha256: '1d9914ae007ab0c5e168c026b97f934faa477b9cb6a11c4a414ef09a723f232b',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'windows-x64',
    sha256: '6a5625db6f8f38c0ab9157cd8e311615416a1a3f39645d2cd9824ddc8d65227c',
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
    sha256: 'd3d880e1b51f5a1a9ab0fb9fac7336ed404b2befa0cd5b893a22f0e193d7719b',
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
