import '../exceptions.dart';
import '../models/config/compute_device.dart';
import '../models/model_load_options.dart';
import '../models/model_target_file.dart';
import 'image_generation_model.dart';
import 'image_model_classifier.dart';
import 'image_model_params.dart';
import 'image_model_placement.dart';
import 'local_diffusers_model.dart';
import 'local_image_set_model.dart';

/// The bridge assets releases with the image generation entry (a floor).
const String webGpuImageBridgeMinimumTag = 'v0.1.98+';

/// The only image bridge API version this package accepts.
const int webGpuImageBridgeApiVersion = 1;

/// Global used for a preloaded image bridge constructor.
const webGpuImageBridgeGlobal = 'LlamaWebGpuImageBridge';

/// Static property compared with the bundled image API version.
const webGpuImageBridgeApiProperty = 'imageGenerationApiVersion';

/// Static capability required alongside the runtime full-VAE flag.
const webGpuImageBridgeFullVaeProperty = 'supportsFullVaeDecode';

/// Module URL global consulted for a lazily loaded image bridge.
const webGpuImageBridgeModuleUrlGlobal = '__llamadartImageBridgeModuleUrl';

/// Override global for the image worker entrypoint.
const webGpuImageBridgeWorkerUrlGlobal = '__llamadartImageBridgeWorkerUrl';

/// Override global for the image core loader.
const webGpuImageBridgeCoreUrlGlobal = '__llamadartImageBridgeCoreModuleUrl';

/// Override global for the image core Wasm binary.
const webGpuImageBridgeWasmUrlGlobal = '__llamadartImageBridgeWasmUrl';

/// The bridge asset release floor for the full-VAE decode capability.
const String webGpuImageFullVaeMinimumTag = 'v0.1.100+';

/// Refuses a local directory even when the bridge is unavailable.
void checkWebLocalDiffusers(ImageGenerationModel model) {
  if (model is LocalDiffusersModel) {
    throw LlamaUnsupportedException(
      'Local Diffusers directories are unsupported on Web. '
      'Use a supported HTTP(S) or Hugging Face checkpoint file.',
    );
  }
}

/// Throws [LlamaUnsupportedException] for what the web image bridge cannot
/// honour, before any file resolves or downloads.
///
/// The web core runs one fixed stable-diffusion.cpp configuration on WebGPU
/// and loads only http(s) and Hugging Face files that the bridge downloads
/// into OPFS.
void checkWebImageLoad(
  ImageGenerationModel model, {
  required ImageModelParams params,
  required ImageModelPlacement placement,
  required ModelLoadOptions download,
}) {
  checkWebLocalDiffusers(model);
  if (params.device == ComputeDevice.cpu) {
    throw LlamaUnsupportedException(
      'ComputeDevice.cpu is not supported for image generation on the web: '
      'the image core runs on WebGPU only and has no CPU path. Use '
      'ComputeDevice.auto or ComputeDevice.gpu.',
    );
  }
  final fixed = [
    if (params.flashAttention == true) 'flashAttention: true',
    if (params.vaeDirectConvolution == true) 'vaeDirectConvolution: true',
    if (params.threads != 0) 'threads',
    if (params is ImageConditioningCacheParams) 'ImageConditioningCacheParams',
  ];
  if (fixed.isNotEmpty) {
    throw LlamaUnsupportedException(
      'ImageModelParams ${fixed.join(', ')} cannot be applied on the web: '
      'the image core runs a fixed configuration with one thread, no flash '
      'attention, no direct VAE convolution and no conditioning cache. Leave '
      'them at their defaults.',
    );
  }
  final moved = [
    if (placement.textEncoderOnCpu) 'textEncoderOnCpu',
    if (placement.vaeOnCpu) 'vaeOnCpu',
    if (placement.maxGpuMemoryGiB != null) 'maxGpuMemoryGiB',
    if (!placement.autoFit) 'autoFit: false',
  ];
  if (moved.isNotEmpty) {
    throw LlamaUnsupportedException(
      'ImageModelPlacement ${moved.join(', ')} is not supported on the web: '
      'the image core places the whole model on WebGPU and the browser '
      'reports no memory budget. Load with the default ImageModelPlacement.',
    );
  }
  if (model is LocalImageSetModel) {
    throw LlamaUnsupportedException(
      'Local checkpoint sets are not supported on the web: the image bridge '
      'reads only files it downloaded into the browser. Load an http(s) or '
      'Hugging Face source.',
    );
  }
  final sources = [
    model.source,
    for (final component in model.components) component.source,
  ];
  if (sources.any((source) => source.isLocal)) {
    throw LlamaUnsupportedException(
      'Local image model paths are not supported on the web: the image '
      'bridge downloads each file into the browser (OPFS). Use '
      'ModelSource.url or ModelSource.huggingFace.',
    );
  }
  rejectUnsupportedUrlBackendOptions(
    download,
    assetType: 'image model',
    allowCancelToken: true,
  );
}

/// Throws [LlamaUnsupportedException] for a checked file set the web core
/// cannot load or decode.
///
/// The core takes one checkpoint and optionally a tiny autoencoder. Full-VAE
/// decoding requires the bridge's full-VAE decode capability.
void checkWebImageAssignment(
  ImageModelAssignment assignment, {
  bool supportsFullVaeDecode = false,
}) {
  final unsupported = [
    for (final role in assignment.roles.keys)
      if (role != ImageModelRole.checkpoint && role != ImageModelRole.taesd)
        role.name,
  ];
  if (unsupported.isNotEmpty) {
    throw LlamaUnsupportedException(
      'Image generation on the web loads one checkpoint and optionally a '
      'tiny autoencoder, but this model also has ${unsupported.join(', ')} '
      'files.',
    );
  }
  if (!assignment.decodesWithTinyAutoencoder && !supportsFullVaeDecode) {
    throw LlamaUnsupportedException(
      'Full-VAE decoding on the web requires bridge assets '
      '$webGpuImageFullVaeMinimumTag that report full-VAE decode support '
      '(LlamaWebGpuImageBridge.supportsFullVaeDecode and '
      'capabilities.fullVaeDecode). Some earlier cores produce all-white '
      'images on WebGPU. Update the bridge assets '
      '(`dart run llamadart:web_setup --image`), use a checkpoint with an '
      'embedded tiny autoencoder, or add a tiny autoencoder (TAESD) file as '
      'a component.',
    );
  }
}
