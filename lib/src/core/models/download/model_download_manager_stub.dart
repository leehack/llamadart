import '../../exceptions.dart';
import '../model_load_options.dart';
import '../model_source.dart';
import 'model_download_manager_base.dart';

/// Non-IO placeholder for the package-managed model download manager.
class DefaultModelDownloadManager extends ThrowingModelDownloadManager {
  /// Creates a non-IO placeholder download manager.
  const DefaultModelDownloadManager({String? defaultCacheDirectory});

  /// Creates a non-IO placeholder for an automatic model cache manager.
  const DefaultModelDownloadManager.auto({
    String namespace = 'llamadart',
    String? cacheDirectory,
    String? appPrivateCacheDirectory,
    String? androidAppPrivateCacheDirectory,
    String? iosAppPrivateCacheDirectory,
    ModelCachePlatform? platform,
    Map<String, String>? environment,
    String? homeDirectory,
  });

  /// Creates a non-IO placeholder for a shared model cache manager.
  const DefaultModelDownloadManager.sharedCache({
    String namespace = 'llamadart',
    String? cacheDirectory,
    ModelCachePlatform? platform,
    Map<String, String>? environment,
    String? homeDirectory,
  });

  /// Creates a non-IO placeholder for an app-private model cache manager.
  const DefaultModelDownloadManager.appPrivate({
    required String cacheDirectory,
  });

  /// Creates a non-IO placeholder for a user-selected model library manager.
  const DefaultModelDownloadManager.userSelected({
    required String cacheDirectory,
  });

  /// Creates a non-IO placeholder for an app-group model cache manager.
  const DefaultModelDownloadManager.appGroup({required String cacheDirectory});

  /// Ignored on non-IO platforms, which have no file-backed model cache.
  static String? globalCacheDirectory;

  /// Non-IO platforms do not expose a file-backed shared cache directory.
  static String defaultSharedCacheDirectory({
    String namespace = 'llamadart',
    ModelCachePlatform? platform,
    Map<String, String>? environment,
    String? homeDirectory,
  }) {
    throw LlamaUnsupportedException(
      'File-backed shared model cache directories are not supported on this platform.',
    );
  }

  /// Default cache root used when a per-call cache directory is absent.
  String get defaultCacheDirectory => throw LlamaUnsupportedException(
    'File-backed model cache directories are not supported on this platform.',
  );

  /// Non-IO platforms have no file-backed model cache to import into.
  Future<ModelCacheEntry> importDownloadedFile(
    ModelSource source,
    String filePath, {
    ModelLoadOptions options = ModelLoadOptions.defaults,
    int? expectedBytes,
    String? etag,
    String? lastModified,
  }) async {
    throw unsupported('importDownloadedFile');
  }

  /// Non-IO platforms cannot verify and prepare a file-backed download.
  Future<PreparedModelImport> prepareDownloadedFile(
    ModelSource source,
    String filePath, {
    ModelLoadOptions options = ModelLoadOptions.defaults,
    int? expectedBytes,
    String? etag,
    String? lastModified,
  }) async => throw unsupported('prepareDownloadedFile');

  /// Non-IO platforms cannot commit a file-backed download.
  Future<ModelCacheEntry?> commitDownloadedFile(
    PreparedModelImport prepared, {
    ModelDownloadCancelToken? cancelToken,
  }) async => throw unsupported('commitDownloadedFile');

  /// Non-IO platforms have no file-backed partial downloads to remove.
  Future<bool> removePartialDownload(
    String cacheKey, {
    Duration? maxAge,
    String? cacheDirectory,
  }) async => throw unsupported('removePartialDownload');

  @override
  Object unsupported(String operation) => LlamaUnsupportedException(
    'Model download manager $operation is not supported on this platform.',
  );
}

/// A handle available only on platforms with file-backed model caches.
abstract final class PreparedModelImport {
  /// Source whose cache entry receives the file.
  ModelSource get source;

  /// Length in bytes at verification.
  int get bytes;

  /// Verified SHA-256 digest, if the caller supplied a pin.
  String? get sha256;

  /// Stages a file for commit on native platforms.
  Future<void> stageCopy({ModelDownloadCancelToken? cancelToken});

  /// Removes any unused staging copy on native platforms.
  Future<void> dispose();
}
