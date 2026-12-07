import 'package:llamadart/src/core/image/image_generation_driver.dart';
import 'package:llamadart/src/core/models/download/model_download_manager.dart';
import 'package:llamadart/src/core/models/model_file_store.dart';
import 'package:llamadart/src/core/models/model_load_options.dart';
import 'package:llamadart/src/core/models/model_source.dart';
import 'package:llamadart/src/core/models/model_target_file.dart';

/// Resolves a fake driver's files as the native driver does.
mixin NativeImageFileResolution implements ImageGenerationDriver {
  @override
  Future<List<String>> resolveFiles(
    List<ModelSource> sources, {
    required ModelFileStore store,
    required ModelLoadOptions download,
    ModelDownloadProgressCallback? onProgress,
    Map<int, int> knownSizes = const <int, int>{},
  }) => resolveModelSourceFiles(
    sources,
    store: store,
    download: download,
    onProgress: onProgress,
    operation: 'Image model loading',
    knownSizes: knownSizes,
    assetType: 'image model',
  );
}
