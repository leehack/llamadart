import '../exceptions.dart';
import '../models/model_source.dart';
import 'image_generation_model.dart';

/// Index used to identify the pipeline and its component classes.
const diffusersIndexPath = 'model_index.json';

/// The native directory loader opens the unsharded UNet at this path.
const diffusersUnetPath = 'unet/diffusion_pytorch_model.safetensors';

/// The native directory loader opens the full or tiny VAE at this path.
const diffusersVaePath = 'vae/diffusion_pytorch_model.safetensors';

/// The first CLIP encoder is the only encoder admitted by this recipe.
const diffusersTextEncoderPath = 'text_encoder/model.safetensors';

/// All admitted weight locations, in component inspection order.
const diffusersWeightPaths = [
  diffusersUnetPath,
  diffusersVaePath,
  diffusersTextEncoderPath,
];

const _diffusersPaths = {diffusersIndexPath, ...diffusersWeightPaths};

/// Internal load specification for the public Diffusers directory factory.
final class LocalDiffusersModel extends ImageGenerationModel {
  /// Optional immutable digest for each canonical file.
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
  bool usesTinyAutoencoder,
  List<String> weightPaths,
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
  if (values.length != _diffusersPaths.length ||
      !_diffusersPaths.containsAll(values.keys) ||
      values.values.any(
        (value) => value.length != 64 || !digest.hasMatch(value),
      )) {
    throw LlamaArgumentException(
      'Diffusers identities require a SHA-256 digest for model_index.json '
      'and each of the three canonical weights.',
    );
  }
  return Map.unmodifiable(
    values.map((key, value) => MapEntry(key, value.toLowerCase())),
  );
}
