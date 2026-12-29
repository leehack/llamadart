import '../exceptions.dart';
import '../models/model_load_options.dart';
import 'llama_cpp_cuda_runtime.dart';

/// Downloads, verifies and caches the llama.cpp CUDA runtime for Windows x64.
///
/// The Web has no CUDA runtime, so every method throws
/// [LlamaUnsupportedException].
final class LlamaCppCudaRuntimeStore {
  /// Creates a store under [directory].
  LlamaCppCudaRuntimeStore({String? directory});

  /// What [install] would download for [variant].
  LlamaCppCudaRuntimeDownload describe(LlamaCppCudaVariant variant) =>
      _unsupported();

  /// Checks that this process can use [variant].
  Future<void> checkHost(LlamaCppCudaVariant variant) async => _unsupported();

  /// The complete installation of [variant], or null.
  Future<LlamaCppCudaRuntimeInstallation?> find(
    LlamaCppCudaVariant variant,
  ) async => _unsupported();

  /// Downloads and extracts [variant].
  Future<LlamaCppCudaRuntimeInstallation> install(
    LlamaCppCudaVariant variant, {
    void Function(LlamaCppCudaRuntimeProgress progress)? onProgress,
    ModelDownloadCancelToken? cancelToken,
  }) async => _unsupported();

  /// Every complete installation in the cache.
  Future<List<LlamaCppCudaRuntimeInstallation>> list() async => _unsupported();

  /// Re-hashes every file of [installation].
  Future<void> verify(LlamaCppCudaRuntimeInstallation installation) async =>
      _unsupported();

  /// Deletes [installation].
  Future<void> remove(LlamaCppCudaRuntimeInstallation installation) async =>
      _unsupported();

  static Never _unsupported() => throw LlamaUnsupportedException(
    'The downloadable CUDA runtime needs native llama.cpp on Windows x64; '
    'the Web has none.',
  );
}
