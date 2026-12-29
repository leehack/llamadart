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

  final download = LlamaCppCudaRuntimeDownload(
    variant: variant,
    nativeTag: installation.nativeTag,
    archive: 'cuda-test',
    url: Uri.https('example.invalid', '/cuda'),
    sha256: installation.archiveSha256,
    sizeInBytes: size,
  );
  LlamaException? hostError;
  LlamaException? removeError;
  Completer<void>? removeWait;
  LlamaCppCudaRuntimeInstallation? stored;
  int installs = 0;
  int removes = 0;
  Completer<LlamaCppCudaRuntimeInstallation>? pending;
  ModelDownloadCancelToken? token;
  void Function(LlamaCppCudaRuntimeProgress)? onProgress;

  CudaRuntimeController createController() => CudaRuntimeController(
    download: download,
    checkHost: (_) async {
      if (hostError case final error?) throw error;
    },
    find: (_) async => stored,
    install: (_, {onProgress, cancelToken}) async {
      installs++;
      this.onProgress = onProgress;
      token = cancelToken;
      pending = Completer<LlamaCppCudaRuntimeInstallation>();
      return stored = await pending!.future;
    },
    remove: (_) async {
      removes++;
      await removeWait?.future;
      if (removeError case final error?) throw error;
      stored = null;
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
