import 'case_catalog.dart';

/// Version of the image capability catalog. It is independent of
/// [validationCatalogVersion], so text and embedding journals keep their
/// catalog identity.
const imageCapabilityCatalogVersion = 1;

/// Cases recorded by the locked SDXS `assets/image_profiles/` profiles.
const imageCapabilityCases = [
  ValidationCaseDefinition(
    'I01.capabilities',
    ['image_capabilities'],
    ['image_capabilities'],
  ),
  ValidationCaseDefinition(
    'I02.generate',
    ['image_capabilities'],
    ['image_capabilities'],
  ),
];

/// Every public `ImageGenerationCapabilities` member this pack binds, as the
/// coverage inventory names it.
const imageCapabilityFields = [
  'isSupported',
  'unsupportedReason',
  'backendName',
  'deviceNames',
  'runtimeVersion',
  'modelVersion',
  'supportsCancellation',
  'maxConcurrentTasks',
];

/// Exact values the locked SDXS checkpoint and the pinned stable_diffusion
/// runtime report. `hosts` pins, per `Abi.current()` of the host, the device
/// `ComputeDevice.auto` picks and every device the runtime lists; a host
/// without an entry fails `I01.capabilities`.
const imageCapabilityFixture = <String, Object>{
  'model_sha256':
      '409ab23582ee074c6b9d5395784fc0741b0599fb9d138686c69087c71678eb6a',
  'model_bytes': 682847200,
  'model_version': 'SDXS (512-DS)',
  'runtime_version': 'unknown',
  'loaded_backend_names': {'cpu': 'CPU', 'metal': 'MTL0'},
  'hosts': {
    'macos_arm64': {
      'runtime_backend_name': 'MTL0',
      'device_names': ['MTL0', 'BLAS', 'CPU'],
    },
  },
  'disposed_reason': 'The ImageGenerationEngine is disposed.',
};

/// The seeded `I02.generate` requests: the first seed twice, then another.
const imageGenerationFixture = <String, Object>{
  'prompt': 'a red fox in a green forest, watercolor painting',
  'width': 512,
  'height': 512,
  'steps': 1,
  'guidance_scale': 1.0,
  'sampler': 'euler',
  'scheduler': 'discrete',
  'seeds': [42, 42, 7],
  'channels': 3,
  'min_distinct_colors': 4096,
};

/// The locked SDXS capability profiles and the backend each one must load.
const imageCapabilityProfileBackends = {
  'image-sdxs-cpu': 'cpu',
  'image-sdxs-metal': 'metal',
};

/// The cases an image [profile] selects: both for a locked SDXS
/// text-to-image profile on its pinned backend, none otherwise (including the
/// settings-comparison profiles).
List<String> imageProfileCaseIds(Map<dynamic, dynamic> profile) {
  final model = profile['model'];
  final selected =
      profile['schema_version'] == 1 &&
      profile['runtime'] == 'stable_diffusion' &&
      !profile.containsKey('suite') &&
      imageCapabilityProfileBackends[profile['id']] == profile['backend'] &&
      model is Map &&
      model['kind'] == 'image' &&
      model['sha256'] == imageCapabilityFixture['model_sha256'] &&
      model['bytes'] == imageCapabilityFixture['model_bytes'];
  return selected
      ? [for (final definition in imageCapabilityCases) definition.id]
      : const [];
}
