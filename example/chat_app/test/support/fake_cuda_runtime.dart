import 'dart:async';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_chat_example/services/cuda_runtime_controller.dart';

class FakeCudaRuntime {
  static const size = 768 * 1024 * 1024;
  static const variant = LlamaCppCudaVariant.cuda12;
  static const installation = LlamaCppCudaRuntimeInstallation(
    variant: variant,
    nativeTag: 'test-tag',
    archiveSha256: 'test-digest',
    directory: r'C:\runtime\cuda',
    sizeInBytes: 1024 * 1024 * 1024,
    isCurrent: true,
  );
  static const olderInstallation = LlamaCppCudaRuntimeInstallation(
    variant: variant,
    nativeTag: 'older-tag',
    archiveSha256: 'older-digest',
    directory: r'C:\runtime\old',
    sizeInBytes: size,
    isCurrent: false,
  );

  final download = LlamaCppCudaRuntimeDownload(
    variant: variant,
    nativeTag: installation.nativeTag,
    archive: 'cuda-test',
    url: Uri.https('example.invalid', '/cuda'),
    sha256: installation.archiveSha256,
    sizeInBytes: size,
  );
  Object? hostError;
  Completer<void>? hostWait;
  bool? bundled = false;
  LlamaException? removeError;
  Completer<void>? removeWait;
  LlamaCppCudaRuntimeInstallation? stored;
  final List<LlamaCppCudaRuntimeInstallation> older = [];
  int checks = 0;
  int installs = 0;
  int removes = 0;
  Completer<LlamaCppCudaRuntimeInstallation>? pending;
  ModelDownloadCancelToken? token;
  void Function(LlamaCppCudaRuntimeProgress)? onProgress;

  CudaRuntimeController createController() => CudaRuntimeController(
    download: download,
    bundled: bundled,
    checkHost: (_) async {
      checks++;
      await hostWait?.future;
      if (hostError case final error?) throw error;
    },
    list: () async => [?stored, ...older],
    install: (_, {onProgress, cancelToken}) async {
      installs++;
      this.onProgress = onProgress;
      token = cancelToken;
      pending = Completer<LlamaCppCudaRuntimeInstallation>();
      return stored = await pending!.future;
    },
    remove: (installation) async {
      removes++;
      await removeWait?.future;
      if (removeError case final error?) throw error;
      if (stored == installation) stored = null;
      older.remove(installation);
    },
  );

  void report(LlamaCppCudaRuntimeStage stage, {bool knownTotal = true}) {
    onProgress!(
      LlamaCppCudaRuntimeProgress(
        stage: stage,
        completedBytes: size ~/ 2,
        totalBytes: knownTotal ? size : null,
      ),
    );
  }
}
