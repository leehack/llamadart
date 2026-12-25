import '../exceptions.dart';
import '../models/download/model_download_manager.dart';
import '../models/model_load_options.dart';
import 'local_diffusers_model.dart';

/// Refuses in-place validation on platforms without a native filesystem.
Future<ResolvedLocalDiffusersDirectory> resolveLocalDiffusersDirectory(
  LocalDiffusersModel model, {
  required ModelLoadOptions options,
  bool supportsSdxl = true,
  bool supportsFp16Variant = false,
  ModelDownloadProgressCallback? onProgress,
}) async => throw LlamaUnsupportedException(
  'Local Diffusers directories require native filesystem access on macOS arm64.',
);
