/// Native runtime release pins consumed by `hook/build.dart`.
///
/// `tool/native/sync_native_release_pins.py` rewrites this file from published
/// release metadata. Hook logic stays in `hook/build.dart`.
library;

/// `leehack/llamadart-native` release tag downloaded for the llama.cpp runtime.
const llamaCppTag = 'v1.2.0-3';

/// The first `llamadart_llama_cpp_flutter` release whose `Package.swift` pins
/// [llamaCppTag].
///
/// Incompatible-companion build errors name it, because a caret constraint on
/// an earlier companion can never resolve it. A core from
/// `appleCompanionLockstepStart` on names it only when it shares the core's
/// `MAJOR.MINOR`, and its own minor's first release otherwise. The native pin
/// sync sets it to the companion's next release whenever it moves the
/// companion pin.
const llamaCppAppleCompanionVersion = '0.36.0';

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
  'v1.2.0-3':
      '7740f3d76037ae3922757cba756a13dcd0a8d4bdddee914d8a092af2ca355287',
};

/// SHA-256 of each published `llamadart-native-<bundle>-<llamaCppTag>.tar.gz`
/// archive, keyed by bundle.
///
/// The hook verifies a downloaded or cached archive of the pinned release
/// against this map before extracting it.
const llamaCppBundleSha256 = <String, String>{
  'android-arm64':
      'd42807ebfc4a7c69f4e3e86e3bfd5abf9f7d52213a0b04bc65331a159b7d5fac',
  'android-x64':
      '4b5be6f62808cd376a5926fba72b1667019981f0bdfe5421e847b5128dfe905d',
  'ios-arm64':
      '13114b5dcd9d63bfbbe8a96de9cd1037a79a3faf52ce258a1e634e193c749fe0',
  'ios-arm64-sim':
      '413202e6f0c37eefb3213f84cb0fd1ebec848a9786e4843a54e1119db69566bd',
  'ios-x86_64-sim':
      '692304b466b0ade603d5e561f1ad4b7295671248697d5c16e4cecf96db7d253b',
  'linux-arm64':
      'ed97b04b55dc239c4bf454eee73e6346f34df9e4663d06b30c5e124eb66cf3ec',
  'linux-x64':
      '2c66a9edc232ff5d6114f39004364fd167347b8f63eaff27420bfd67f27bd6da',
  'macos-arm64':
      '7aa83430452516b6a7e5e11d943f101871aded75a4833d4faeb1acee14bd714b',
  'macos-x86_64':
      'b5ab19b5685016c352f6a28e558b9bc1ca72ecfc1fbfaa4b4b67f84d995ced46',
  'windows-arm64':
      '77fa45b86e1608e1b71100c5f985a3b85a5d2644bca3cbbe444d157304111da7',
  'windows-x64':
      '4079cc6bcef0841e24e39163ef9f4749ae0fda49547c6a9f57f97d1f177461c1',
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
    sha256: 'aecf8fca6317c42098dc0cb7f9d8729a0c39246ce666bc21718fdca1a5feaeda',
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'linux-x64',
    backend: 'openvino',
    archive: 'linux-x64-openvino',
    sha256: '75a043e8f214d0834116f44321ebbe8ccf558e96981248cd3922d1781df0ec25',
  ),
  LlamaCppBackendSidecarSpec(
    bundle: 'windows-x64',
    backend: 'cuda',
    archive: 'windows-x64-cuda12',
    sha256: '773838371c9966430db7878c8ae662fece67e331ae1f06423119f48d81938609',
  ),
];

/// `leehack/litert-lm-native` release tag downloaded for the LiteRT-LM runtime.
const liteRtLmReleaseTag = 'v0.21.0-3';

/// LiteRT-LM cache directory version derived from [liteRtLmReleaseTag].
const liteRtLmVersion = '0.21.0-3';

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
    sha256: '4c19d39846d246237ed86fd4407b283076d444d48d56f5bd66a95203c28a1af2',
    requiredLibraries: {'libLiteRtLm.so', 'libwebgpu_dawn.so'},
  ),
  LiteRtLmBundleSpec(
    'android-x64',
    sha256: '7a8ad414dc676020daf57b5dcb50cd9188e57c3262b8e6ee1119707dbbe93e4c',
    requiredLibraries: {'libLiteRtLm.so', 'libwebgpu_dawn.so'},
  ),
  LiteRtLmBundleSpec(
    'ios-arm64',
    sha256: 'cb4799d417f6160982aa00b7ad3ce471bc954e7c0f96d05779beff9ef1567973',
    requiredLibraries: {'CLiteRTLM', 'LiteRtLm'},
  ),
  LiteRtLmBundleSpec(
    'ios-arm64-sim',
    sha256: 'ef61d2d0f3d473d9a7a80a3b6973c6accce51e74578171ffc74ba2edfef3a484',
    requiredLibraries: {'CLiteRTLM', 'LiteRtLm'},
  ),
  LiteRtLmBundleSpec(
    'macos-arm64',
    sha256: '6cc996ceb5c60786307bf4ba68c77757a5c5051efccb6a507db2185011fa4afc',
    requiredLibraries: {
      'libCLiteRTLM_mac.dylib',
      'libLiteRtLm.dylib',
      'libwebgpu_dawn.dylib',
    },
  ),
  LiteRtLmBundleSpec(
    'linux-arm64',
    sha256: '089b0e11ef1942e2cc96f7dc8c6248d8f748271dc62b05acafb07105a091e28c',
    requiredLibraries: {'libLiteRtLm.so', 'libwebgpu_dawn.so'},
  ),
  LiteRtLmBundleSpec(
    'linux-x64',
    sha256: '800f3513fa4db7a89c0361eead62d8d24209b51a660e4f3e925614579f91fd29',
    requiredLibraries: {'libLiteRtLm.so', 'libwebgpu_dawn.so'},
  ),
  LiteRtLmBundleSpec(
    'windows-x64',
    sha256: '7188b22b0bac16d69201d6e4132c3282ddf802ab0fa5c7dd8becd13f34b0f2bb',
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
const stableDiffusionReleaseTag = 'v0.5.0-2';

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
  'v0.5.0-2':
      '4a319c0aa4c23fbd69b8dac189d8bd6e43137d662bc990cfe37974b32e1b233d',
};

/// stable_diffusion cache directory version derived from
/// [stableDiffusionReleaseTag].
const stableDiffusionVersion = '0.5.0-2';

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
    sha256: 'c292898a1d7b91d8c63670bda9ab7d15fff03066dd23634db0865dc51edae606',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'ios-arm64',
    sha256: 'f2c851bf95b12000aebf92a463f4320f8480baa498a8c4270c5627e55642a354',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'ios-arm64-sim',
    sha256: '2fde7014112d29af6c019122a306b64cf43e7bcb59bb86c523f0647b771c3082',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'ios-x64-sim',
    sha256: 'e0a3f2a854028aaa3ed4f549733e5544774425b9075ddfbc8190b889ab308861',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'macos-arm64',
    sha256: 'e331bd5ad89beeb27fdcb19aa3313120f06b835967bdc503854185de8df7f156',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'macos-x64',
    sha256: '69eeaa4acf21d432f02ca8913d8a03759d8b95d6f450f77a38ebc1060446e598',
    requiredLibraries: {'libstable-diffusion.dylib'},
  ),
  StableDiffusionBundleSpec(
    'linux-arm64',
    sha256: '941d37ec90785dc80c266004f9db074ad1ebaf6e9013fe8cc28b70d7f0a0b193',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-arm64-vulkan',
    sha256: '3f617c5b7847ef3ae5839ef8f1aa3bec8c981b065c8a7b977b5e7c4760cc979a',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-x64',
    sha256: 'f846c446249113f88ba84e21669eedd7188bbfca714f6c6134a185ffeaf4359d',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'linux-x64-vulkan',
    sha256: '5650863c1247454a367cd46bffca0f24a252847f9e9d4c89f56e55b091b4ea79',
    requiredLibraries: {'libstable-diffusion.so'},
  ),
  StableDiffusionBundleSpec(
    'windows-x64',
    sha256: 'eb2393f7d3bf050385a43736a30a6b9c4b1f9e3c8e5fe139fec9bdf0b57622ab',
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
    sha256: '8b9e23a0759e1cbc3fa21c9ea553360c25d6a87f4fdc633a5ec74aa6184fcc53',
    requiredLibraries: {
      'msvcp140.dll',
      'msvcp140_codecvt_ids.dll',
      'stable-diffusion.dll',
      'vcruntime140.dll',
      'vcruntime140_1.dll',
    },
  ),
];
