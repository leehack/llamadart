import '../exceptions.dart';
import '../models/model_source.dart';
import 'image_generation_model.dart';

/// Index used to identify the pipeline and its component classes.
const diffusersIndexPath = 'model_index.json';

/// The scheduler config records the training noise schedule.
const diffusersSchedulerPath = 'scheduler/scheduler_config.json';

/// The native directory loader opens the unsharded UNet at this path.
const diffusersUnetPath = 'unet/diffusion_pytorch_model.safetensors';

/// The native directory loader opens the full or tiny VAE at this path.
const diffusersVaePath = 'vae/diffusion_pytorch_model.safetensors';

/// The native directory loader opens the first CLIP encoder at this path.
const diffusersTextEncoderPath = 'text_encoder/model.safetensors';

/// The native directory loader opens the SDXL CLIP-G encoder at this path.
const diffusersTextEncoder2Path = 'text_encoder_2/model.safetensors';

/// SD 1.x and SDXS weight locations, in component inspection order.
const diffusersWeightPaths = [
  diffusersUnetPath,
  diffusersVaePath,
  diffusersTextEncoderPath,
];

/// SDXL Base weight locations, in component inspection order.
const diffusersSdxlWeightPaths = [
  ...diffusersWeightPaths,
  diffusersTextEncoder2Path,
];

/// Matches the native fallback filename for a canonical weight path.
String diffusersFp16Path(String canonical) =>
    canonical.replaceFirst('.safetensors', '.fp16.safetensors');

/// Internal load specification for the public Diffusers directory factory.
final class LocalDiffusersModel extends ImageGenerationModel {
  /// Optional immutable digest for each active file.
  final Map<String, String>? sha256;

  /// Builds a local load specification without accessing the filesystem.
  LocalDiffusersModel(String path, {Map<String, String>? sha256})
    : sha256 = sha256 == null ? null : _identities(sha256),
      super(_localSource(path), role: ImageModelRole.checkpoint);
}

/// Validated directory data shared across the conditional resolver boundary.
typedef ResolvedLocalDiffusersDirectory = ({
  String path,
  int weightBytes,
  String expectedModelVersion,
  String? prediction,
  bool usesTinyAutoencoder,
  Map<ImageModelRole, ({String path, int size})> weightFiles,
  Future<void> Function() recheck,
});

ModelSource _localSource(String path) {
  if (path.trim().isEmpty || path.contains('://') || path.contains('\u0000')) {
    throw LlamaArgumentException(
      'A Diffusers directory requires a local path.',
    );
  }
  return ModelSource.path(path);
}

Map<String, String> _identities(Map<String, String> values) {
  final digest = RegExp(r'^[0-9a-fA-F]{64}$');
  final sdxl =
      values.containsKey(diffusersTextEncoder2Path) ||
      values.containsKey(diffusersFp16Path(diffusersTextEncoder2Path));
  final weights = sdxl ? diffusersSdxlWeightPaths : diffusersWeightPaths;
  if (values.length != weights.length + 2 ||
      !values.containsKey(diffusersIndexPath) ||
      !values.containsKey(diffusersSchedulerPath) ||
      weights.any(
        (path) =>
            values.containsKey(path) ==
            values.containsKey(diffusersFp16Path(path)),
      ) ||
      values.values.any(
        (value) => value.length != 64 || !digest.hasMatch(value),
      )) {
    throw LlamaArgumentException(
      'Diffusers identities require SHA-256 digests for model_index.json, '
      'scheduler/scheduler_config.json and one weight file per component.',
    );
  }
  return Map.unmodifiable(
    values.map((key, value) => MapEntry(key, value.toLowerCase())),
  );
}
