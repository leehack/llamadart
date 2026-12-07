@JS()
library;

import 'dart:js_interop';

/// An instance of the bridge's `LlamaWebGpuImageBridge` class.
///
/// Arguments and results are plain JS objects that `WebGpuImageBridge` builds
/// and checks, so a bridge release with another shape fails there, not here.
extension type WebGpuImageBridgeHandle._(JSObject _) implements JSObject {
  /// Probes the calling context without starting the worker.
  external JSPromise<JSAny?> getImageGenerationCapabilities();

  /// Downloads a model file into OPFS, or reports the stored copy.
  external JSPromise<JSAny?> prefetchImageModel(String url, JSObject options);

  /// Size of the stored copy of a model file, or `null`.
  external JSPromise<JSAny?> imageModelSize(String url);

  /// At most 16 MiB of the stored copy of a model file.
  external JSPromise<JSAny?> readImageModelRange(
    String url,
    int offset,
    int length,
  );

  /// Mounts prefetched files and loads them.
  external JSPromise<JSAny?> loadImageModel(JSObject options);

  /// Generates one image.
  external JSPromise<JSAny?> generateImage(JSObject request, JSObject options);

  /// Cancels the running generation between sampling steps.
  external void cancelImageGeneration();

  /// Frees the loaded model.
  external JSPromise<JSAny?> unloadImageModel();

  /// Terminates the worker.
  external JSPromise<JSAny?> dispose();
}
