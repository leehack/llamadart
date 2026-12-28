import '../exceptions.dart';

/// A CUDA build of the llama.cpp backend published for Windows x64.
///
/// Later versions may add values, so a `switch` needs a default case.
enum LlamaCppCudaVariant {
  /// Built with CUDA 12.
  cuda12,
}

/// What installing a [variant] downloads.
final class LlamaCppCudaRuntimeDownload {
  /// Creates a download description.
  const LlamaCppCudaRuntimeDownload({
    required this.variant,
    required this.nativeTag,
    required this.archive,
    required this.url,
    required this.sha256,
    required this.sizeInBytes,
  });

  /// The CUDA variant.
  final LlamaCppCudaVariant variant;

  /// The `llamadart-native` release tag that publishes the archive.
  final String nativeTag;

  /// The archive key, such as `windows-x64-cuda12`.
  final String archive;

  /// Where the archive is downloaded from.
  final Uri url;

  /// SHA-256 the downloaded archive must have.
  final String sha256;

  /// Size of the archive. Its extracted files take more.
  final int sizeInBytes;

  /// Publisher of the CUDA runtime files: `cudart`, `cublas` and `cublasLt`.
  String get publisher => 'NVIDIA';

  /// The NVIDIA CUDA Toolkit EULA.
  Uri get licenseUrl => Uri.https('docs.nvidia.com', '/cuda/eula/index.html');

  /// What to tell whoever decides whether to download.
  String get licenseNotice =>
      'The CUDA runtime files (cudart, cublas, cublasLt) are published by '
      'NVIDIA under the CUDA Toolkit EULA: $licenseUrl. The app developer is '
      'responsible for accepting those terms and passing them on.';
}

/// A CUDA runtime directory in the cache.
final class LlamaCppCudaRuntimeInstallation {
  /// Creates an installation description.
  const LlamaCppCudaRuntimeInstallation({
    required this.variant,
    required this.nativeTag,
    required this.archiveSha256,
    required this.directory,
    required this.sizeInBytes,
    required this.isCurrent,
  });

  /// The CUDA variant.
  final LlamaCppCudaVariant variant;

  /// The `llamadart-native` release tag the files come from.
  final String nativeTag;

  /// SHA-256 of the archive the files were extracted from.
  final String archiveSha256;

  /// The directory that holds the runtime files.
  final String directory;

  /// Total size of the runtime files.
  final int sizeInBytes;

  /// Whether this package version pins the archive these files come from.
  final bool isCurrent;
}

/// The step of an install that is running.
///
/// Later versions may add values, so a `switch` needs a default case.
enum LlamaCppCudaRuntimeStage {
  /// The archive is being downloaded.
  downloading,

  /// The downloaded archive is being extracted.
  extracting,
}

/// Progress of a CUDA runtime install.
final class LlamaCppCudaRuntimeProgress {
  /// Creates progress information.
  const LlamaCppCudaRuntimeProgress({
    required this.stage,
    required this.completedBytes,
    this.totalBytes,
  });

  /// The running step.
  final LlamaCppCudaRuntimeStage stage;

  /// Archive bytes this [stage] has processed.
  final int completedBytes;

  /// Archive size, when known.
  final int? totalBytes;

  /// Completion of this [stage] in `[0, 1]`, or null without [totalBytes].
  double? get fraction {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (completedBytes / total).clamp(0, 1).toDouble();
  }
}

/// Why a CUDA runtime operation failed.
///
/// Later versions may add values, so a `switch` needs a default case.
enum LlamaCppCudaRuntimeFailure {
  /// The archive could not be downloaded.
  network,

  /// The archive or an installed file does not have the expected SHA-256.
  digestMismatch,

  /// The archive holds something other than the expected runtime files.
  invalidArchive,

  /// Another isolate or process is using the files.
  inUse,

  /// The cache could not be read or written, for example on a full disk.
  storage,

  /// The directory is not a complete installation this package version pins.
  invalidInstallation,

  /// Windows or llama.cpp could not load the installed libraries.
  loadFailed,
}

/// Exception thrown when a CUDA runtime operation fails.
final class LlamaCppCudaRuntimeException extends LlamaException {
  /// Creates a new [LlamaCppCudaRuntimeException].
  LlamaCppCudaRuntimeException(
    String message, {
    required this.reason,
    Object? details,
  }) : super(message, details);

  /// Why the operation failed.
  final LlamaCppCudaRuntimeFailure reason;
}
