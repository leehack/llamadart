import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' show AbortSignal;

import '../../core/exceptions.dart';
import '../../core/image/image_generation_web_policy.dart';
import '../../core/llama_logger.dart';
import 'image_interop.dart';
import 'webgpu_decision.dart' show webGpuBridgeErrorText;

export '../../core/image/image_generation_web_policy.dart'
    show webGpuImageBridgeApiVersion, webGpuImageBridgeMinimumTag;

/// The largest range `readImageModelRange` reads.
const int webGpuImageBridgeMaxRangeBytes = 16 * 1024 * 1024;

const List<String> _requiredMethods = <String>[
  'getImageGenerationCapabilities',
  'prefetchImageModel',
  'imageModelSize',
  'readImageModelRange',
  'loadImageModel',
  'generateImage',
  'cancelImageGeneration',
  'unloadImageModel',
  'dispose',
];

const Map<String, String> _reasonText = <String, String>{
  'WEBGPU_UNAVAILABLE': 'this browser has no WebGPU',
  'WEBGPU_ADAPTER_UNAVAILABLE': 'the browser granted no WebGPU adapter',
  'SHADER_F16_UNAVAILABLE':
      'the WebGPU adapter lacks the shader-f16 feature, which the image core '
      'requires',
  'CROSS_ORIGIN_ISOLATION_REQUIRED':
      'the page is not cross-origin isolated (serve it with '
      'Cross-Origin-Opener-Policy: same-origin and '
      'Cross-Origin-Embedder-Policy: require-corp)',
  'WORKER_UNAVAILABLE': 'this browser cannot start a Worker',
  'OPFS_UNAVAILABLE': 'the origin private file system (OPFS) is unavailable',
};

/// What the bridge reports about the page, as `supported` is true.
final class WebGpuImageCapabilities {
  /// The stable-diffusion.cpp build tag of the core.
  final String upstreamTag;

  /// The stable-diffusion.cpp commit of the core.
  final String upstreamCommit;

  /// The WebGPU adapter's vendor and architecture.
  final String adapter;

  /// Whether both the bridge constructor and probe report full-VAE decoding.
  final bool supportsFullVaeDecode;

  /// Creates a capability snapshot.
  const WebGpuImageCapabilities({
    required this.upstreamTag,
    required this.upstreamCommit,
    required this.adapter,
    this.supportsFullVaeDecode = false,
  });
}

/// Download progress of one model file.
final class WebGpuImageDownloadProgress {
  /// Bytes stored so far.
  final int loaded;

  /// Bytes the server announced, or `null`.
  final int? total;

  /// Creates a progress report.
  const WebGpuImageDownloadProgress(this.loaded, this.total);
}

/// A sampling progress report of one generation.
final class WebGpuImageProgress {
  /// stable-diffusion.cpp's stage name, such as `sampling`.
  final String stage;

  /// Units done in [stage].
  final int completed;

  /// Units in [stage].
  final int total;

  /// Creates a progress report.
  const WebGpuImageProgress(this.stage, this.completed, this.total);
}

/// One generation request, in the bridge's terms.
final class WebGpuImageRequest {
  /// Prompt.
  final String prompt;

  /// Negative prompt.
  final String negativePrompt;

  /// Width in pixels.
  final int width;

  /// Height in pixels.
  final int height;

  /// Seed.
  final int seed;

  /// Sampling steps.
  final int steps;

  /// Classifier-free guidance scale.
  final double cfgScale;

  /// stable-diffusion.cpp sampler name, or `null` for the model's default.
  final String? sampleMethod;

  /// stable-diffusion.cpp scheduler name, or `null` for the default.
  final String? scheduler;

  /// Creates a request.
  const WebGpuImageRequest({
    required this.prompt,
    required this.negativePrompt,
    required this.width,
    required this.height,
    required this.seed,
    required this.steps,
    required this.cfgScale,
    this.sampleMethod,
    this.scheduler,
  });
}

/// A generated image, with its bridge-side decoding checked.
final class WebGpuImageResult {
  /// Width in pixels.
  final int width;

  /// Height in pixels.
  final int height;

  /// Bytes per pixel.
  final int channels;

  /// Row-major pixels.
  final Uint8List pixels;

  /// Creates a result.
  const WebGpuImageResult({
    required this.width,
    required this.height,
    required this.channels,
    required this.pixels,
  });
}

/// A bridge call that the caller's abort signal stopped.
final class WebGpuImageAborted implements Exception {
  /// Creates the marker.
  const WebGpuImageAborted();
}

/// The page's image generation bridge (`LlamaWebGpuImageBridge`), behind
/// typed calls.
///
/// One instance serves the page: the bridge keeps one worker and one loaded
/// model, so a second engine loading while another is loaded fails with
/// [LlamaStateException]. [dispose] ends the worker and the next [obtain]
/// starts a fresh one; stored model files stay in OPFS.
///
/// Every shape the bridge returns is checked: a bridge release with another
/// version, a missing method or a flag of another type makes [obtain] or
/// [probe] throw [LlamaUnsupportedException] instead of guessing.
final class WebGpuImageBridge {
  static WebGpuImageBridge? _shared;

  final JSFunction _constructor;
  final WebGpuImageBridgeHandle _handle;
  bool _disposed = false;

  WebGpuImageBridge._(this._constructor, this._handle);

  /// The page's bridge, created on first use.
  ///
  /// Uses `window.LlamaWebGpuImageBridge` when a page defines it, and
  /// otherwise imports the module that `dart run llamadart:web_setup --image`
  /// names in `window.__llamadartImageBridgeModuleUrl`. Only that small module
  /// loads here; the worker and the core load with the first model.
  ///
  /// Throws [LlamaUnsupportedException] when the assets are missing, cannot
  /// load, or speak another API version or lack a method.
  static Future<WebGpuImageBridge> obtain() async {
    final constructor = await _findConstructor();
    final shared = _shared;
    // dart2wasm wraps a JS value anew on every read, so identical() misses.
    if (shared != null &&
        !shared._disposed &&
        shared._constructor.strictEquals(constructor).toDart) {
      return shared;
    }
    final version = constructor.getProperty<JSAny?>(
      webGpuImageBridgeApiProperty.toJS,
    );
    if (_intOf(version) != webGpuImageBridgeApiVersion) {
      throw LlamaUnsupportedException(
        'The image generation bridge reports API version '
        '${_describe(version)}, but this llamadart supports version '
        '$webGpuImageBridgeApiVersion. Use the bridge assets '
        '$webGpuImageBridgeMinimumTag that match this llamadart '
        '(dart run llamadart:web_setup --image).',
      );
    }
    final JSObject instance;
    try {
      instance = constructor.callAsConstructor<JSObject>(_config());
    } catch (error) {
      throw LlamaUnsupportedException(
        'The image generation bridge could not be created: '
        '${webGpuBridgeErrorText(error)}',
      );
    }
    final missing = [
      for (final name in _requiredMethods)
        if (!instance.getProperty<JSAny?>(name.toJS).typeofEquals('function'))
          name,
    ];
    if (missing.isNotEmpty) {
      throw LlamaUnsupportedException(
        'The image generation bridge lacks ${missing.join(', ')}, so its '
        'assets do not match this llamadart. Use the bridge assets '
        '$webGpuImageBridgeMinimumTag that match it '
        '(dart run llamadart:web_setup --image).',
      );
    }
    return _shared = WebGpuImageBridge._(
      constructor,
      instance as WebGpuImageBridgeHandle,
    );
  }

  /// Asks the bridge what the page supports. Never fetches the core.
  ///
  /// Throws [LlamaUnsupportedException] naming each missing requirement, or
  /// the malformed field when the bridge answers in a shape this llamadart
  /// does not know.
  Future<WebGpuImageCapabilities> probe() async {
    final JSAny? raw;
    try {
      raw = await _handle.getImageGenerationCapabilities().toDart;
    } catch (error) {
      throw LlamaUnsupportedException(
        'The image generation bridge could not probe this page: '
        '${webGpuBridgeErrorText(error)}',
      );
    }
    if (!raw.isA<JSObject>()) {
      throw _malformed(
        'getImageGenerationCapabilities() returned ${_describe(raw)}',
      );
    }
    final capabilities = raw as JSObject;
    final version = capabilities.getProperty<JSAny?>(
      webGpuImageBridgeApiProperty.toJS,
    );
    if (_intOf(version) != webGpuImageBridgeApiVersion) {
      throw _malformed(
        'its capabilities report API version ${_describe(version)}',
      );
    }
    final supported = capabilities.getProperty<JSAny?>('supported'.toJS);
    if (!supported.isA<JSBoolean>()) {
      throw _malformed('its supported flag is ${_describe(supported)}');
    }
    if (!(supported as JSBoolean).toDart) {
      throw LlamaUnsupportedException(
        'Image generation is not supported on this page: '
        '${_reasons(capabilities)}.',
      );
    }
    final upstream = capabilities.getProperty<JSAny?>('upstream'.toJS);
    final tag = _stringProperty(upstream, 'tag');
    final commit = _stringProperty(upstream, 'commit');
    if (tag == null || commit == null) {
      throw _malformed('its upstream build is ${_describe(upstream)}');
    }
    final adapter = capabilities.getProperty<JSAny?>('adapter'.toJS);
    final description = [
      _stringProperty(adapter, 'vendor'),
      _stringProperty(adapter, 'architecture'),
    ].whereType<String>().where((part) => part.isNotEmpty).join(' ');
    final supportsFullVaeDecode =
        _isJsTrue(
          _constructor.getProperty<JSAny?>(
            webGpuImageBridgeFullVaeProperty.toJS,
          ),
        ) &&
        _isJsTrue(capabilities.getProperty<JSAny?>('fullVaeDecode'.toJS));
    return WebGpuImageCapabilities(
      upstreamTag: tag,
      upstreamCommit: commit,
      adapter: description,
      supportsFullVaeDecode: supportsFullVaeDecode,
    );
  }

  static bool _isJsTrue(JSAny? value) =>
      value != null && value.isA<JSBoolean>() && (value as JSBoolean).toDart;

  /// Downloads [url] into OPFS, or finds the stored copy. Returns its size.
  ///
  /// Throws [WebGpuImageAborted] when [signal] aborts, and
  /// [LlamaModelException] when the download fails.
  Future<int> prefetch(
    String url, {
    AbortSignal? signal,
    void Function(WebGpuImageDownloadProgress progress)? onProgress,
  }) async {
    final options = JSObject();
    if (signal != null) options['signal'] = signal;
    if (onProgress != null) {
      options['progressCallback'] = ((JSAny? payload) {
        if (!payload.isA<JSObject>()) return;
        final object = payload as JSObject;
        final loaded = _intOf(object.getProperty<JSAny?>('loaded'.toJS));
        if (loaded == null) return;
        onProgress(
          WebGpuImageDownloadProgress(
            loaded,
            _intOf(object.getProperty<JSAny?>('total'.toJS)),
          ),
        );
      }).toJS;
    }
    final result = await _call(
      () => _handle.prefetchImageModel(url, options).toDart,
      urls: [url],
      fallback: LlamaModelException.new,
    );
    final bytes = _intProperty(result, 'bytes');
    if (bytes == null || bytes <= 0) {
      throw LlamaModelException(
        'The image generation bridge reported an image model file of '
        '${_describe(result)} instead of its size.',
      );
    }
    return bytes;
  }

  /// Up to [length] bytes of the stored copy of [url] from [offset].
  Future<Uint8List> readRange(String url, int offset, int length) async {
    final result = await _call(
      () => _handle.readImageModelRange(url, offset, length).toDart,
      urls: [url],
      fallback: LlamaModelException.new,
    );
    if (!result.isA<JSUint8Array>()) {
      throw LlamaModelException(
        'The image generation bridge returned ${_describe(result)} for a '
        'model file range.',
      );
    }
    return (result as JSUint8Array).toDart;
  }

  /// Mounts the prefetched files and loads them. Returns the load time.
  ///
  /// Throws [LlamaStateException] when another model is loaded,
  /// [LlamaUnsupportedException] when the page lost a requirement, and
  /// [LlamaModelException] when the core rejects the files.
  Future<Duration> load({required String model, String? taesd}) async {
    final files = JSObject()..['model'] = model.toJS;
    if (taesd != null) files['taesd'] = taesd.toJS;
    final options = JSObject()..['files'] = files;
    final result = await _call(
      () => _handle.loadImageModel(options).toDart,
      urls: [model, ?taesd],
      fallback: LlamaModelException.new,
    );
    final ms = result.isA<JSObject>()
        ? (result as JSObject).getProperty<JSAny?>('loadMs'.toJS)
        : null;
    return Duration(
      microseconds: ms.isA<JSNumber>()
          ? ((ms as JSNumber).toDartDouble * 1000).round()
          : 0,
    );
  }

  /// Generates one image.
  ///
  /// Throws [WebGpuImageAborted] when [signal] aborts, and
  /// [LlamaInferenceException] when the core fails.
  Future<WebGpuImageResult> generate(
    WebGpuImageRequest request, {
    AbortSignal? signal,
    void Function(WebGpuImageProgress progress)? onProgress,
  }) async {
    final json = JSObject()
      ..['prompt'] = request.prompt.toJS
      ..['negativePrompt'] = request.negativePrompt.toJS
      ..['width'] = request.width.toJS
      ..['height'] = request.height.toJS
      ..['seed'] = request.seed.toJS
      ..['steps'] = request.steps.toJS
      ..['cfgScale'] = request.cfgScale.toJS;
    if (request.sampleMethod case final method?) {
      json['sampleMethod'] = method.toJS;
    }
    if (request.scheduler case final scheduler?) {
      json['scheduler'] = scheduler.toJS;
    }
    final options = JSObject();
    if (signal != null) options['signal'] = signal;
    if (onProgress != null) {
      options['onProgress'] = ((JSAny? payload) {
        if (!payload.isA<JSObject>()) return;
        final object = payload as JSObject;
        final stage = _stringOf(object.getProperty<JSAny?>('stage'.toJS));
        final completed = _intOf(object.getProperty<JSAny?>('completed'.toJS));
        final total = _intOf(object.getProperty<JSAny?>('total'.toJS));
        if (stage == null || completed == null || total == null) return;
        onProgress(WebGpuImageProgress(stage, completed, total));
      }).toJS;
    }
    final result = await _call(
      () => _handle.generateImage(json, options).toDart,
      fallback: LlamaInferenceException.new,
    );
    if (!result.isA<JSObject>()) {
      throw LlamaInferenceException(
        'The image generation bridge returned ${_describe(result)} instead of '
        'an image.',
      );
    }
    final image = result as JSObject;
    final width = _intOf(image.getProperty<JSAny?>('width'.toJS));
    final height = _intOf(image.getProperty<JSAny?>('height'.toJS));
    final channels = _intOf(image.getProperty<JSAny?>('channels'.toJS));
    final raw = image.getProperty<JSAny?>('pixels'.toJS);
    final pixels = raw.isA<JSUint8Array>()
        ? (raw as JSUint8Array).toDart
        : null;
    if (width == null ||
        height == null ||
        channels == null ||
        pixels == null ||
        pixels.length != width * height * channels) {
      throw LlamaInferenceException(
        'The image generation bridge returned a malformed image: '
        '${width}x$height with $channels channels and ${_describe(raw)}.',
      );
    }
    return WebGpuImageResult(
      width: width,
      height: height,
      channels: channels,
      pixels: pixels,
    );
  }

  /// Cancels the running generation between sampling steps.
  void cancel() {
    if (_disposed) return;
    try {
      _handle.cancelImageGeneration();
    } catch (_) {
      // A worker that already stopped has nothing to cancel.
    }
  }

  /// Terminates the worker, which frees the loaded model. Safe to repeat.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    if (identical(_shared, this)) _shared = null;
    try {
      await _handle.dispose().toDart;
    } catch (_) {
      // The worker is gone either way.
    }
  }

  Future<JSAny?> _call(
    Future<JSAny?> Function() call, {
    List<String> urls = const <String>[],
    required LlamaException Function(String message) fallback,
  }) async {
    try {
      return await call();
    } catch (error) {
      throw _mapError(error, urls, fallback);
    }
  }

  static Future<JSFunction> _findConstructor() async {
    final defined = globalContext.getProperty<JSAny?>(
      webGpuImageBridgeGlobal.toJS,
    );
    if (defined.typeofEquals('function')) return defined as JSFunction;
    final moduleUrl = _globalString(webGpuImageBridgeModuleUrlGlobal);
    if (moduleUrl == null) {
      throw LlamaUnsupportedException(
        'Image generation on the web needs the image bridge assets '
        '($webGpuImageBridgeMinimumTag): run '
        '`dart run llamadart:web_setup --image` so the page names them, or '
        'define window.LlamaWebGpuImageBridge. window.LlamaWebGpuImageBridge '
        'and window.__llamadartImageBridgeModuleUrl are both unset.',
      );
    }
    final JSObject module;
    try {
      module = await importModule(moduleUrl.toJS).toDart;
    } catch (error) {
      throw LlamaUnsupportedException(
        'The image generation bridge module could not be loaded from '
        '${webGpuBridgeErrorText(moduleUrl)}: '
        '${webGpuBridgeErrorText(error, sourceUrls: [moduleUrl])}. Rerun '
        '`dart run llamadart:web_setup --image` and serve the vendored '
        'files.',
      );
    }
    final exported = module.getProperty<JSAny?>(webGpuImageBridgeGlobal.toJS);
    if (!exported.typeofEquals('function')) {
      throw LlamaUnsupportedException(
        'The image generation bridge module does not export '
        'LlamaWebGpuImageBridge. Use the bridge assets '
        '$webGpuImageBridgeMinimumTag that match this llamadart '
        '(dart run llamadart:web_setup --image).',
      );
    }
    return exported as JSFunction;
  }

  static JSObject _config() {
    final config = JSObject();
    for (final (key, global) in [
      ('workerUrl', webGpuImageBridgeWorkerUrlGlobal),
      ('coreModuleUrl', webGpuImageBridgeCoreUrlGlobal),
      ('wasmUrl', webGpuImageBridgeWasmUrlGlobal),
    ]) {
      if (_globalString(global) case final url?) config[key] = url.toJS;
    }
    config['logger'] = ((JSAny? level, JSAny? message) {
      final text = _stringOf(message) ?? '';
      switch (_stringOf(level)) {
        case 'error':
          LlamaLogger.instance.error(text);
        case 'warn':
          LlamaLogger.instance.warn(text);
        default:
          LlamaLogger.instance.debug(text);
      }
    }).toJS;
    return config;
  }

  static String _reasons(JSObject capabilities) {
    final raw = capabilities.getProperty<JSAny?>('unsupportedReasons'.toJS);
    final reasons = raw.isA<JSArray>()
        ? [
            for (final reason in (raw as JSArray<JSAny?>).toDart)
              if (_stringOf(reason) case final code?) _reasonText[code] ?? code,
          ]
        : const <String>[];
    return reasons.isEmpty ? 'it reports no reason' : reasons.join('; ');
  }

  static LlamaUnsupportedException _malformed(String what) =>
      LlamaUnsupportedException(
        'The image generation bridge answers in a shape this llamadart does '
        'not know: $what. Use the bridge assets '
        '$webGpuImageBridgeMinimumTag that match this llamadart '
        '(dart run llamadart:web_setup --image).',
      );

  static Object _mapError(
    Object error,
    List<String> urls,
    LlamaException Function(String message) fallback,
  ) {
    if (error is LlamaException) return error;
    final object = _asObject(error);
    final name = _stringProperty(object, 'name');
    final code = _stringProperty(object, 'code');
    if (name == 'AbortError') return const WebGpuImageAborted();
    final message = webGpuBridgeErrorText(error, sourceUrls: urls);
    return switch (code) {
      'UNSUPPORTED' => LlamaUnsupportedException(message),
      'MODEL_ALREADY_LOADED' => LlamaStateException(
        'An image model is already loaded in this page. Dispose the '
        'ImageGenerationEngine that holds it before loading another. '
        '($message)',
      ),
      'BUSY' || 'NO_MODEL_LOADED' || 'DISPOSED' => LlamaStateException(message),
      'MODEL_NOT_PREFETCHED' ||
      'MODEL_LOAD_FAILED' ||
      'DOWNLOAD_FAILED' => LlamaModelException(message),
      'GENERATION_FAILED' || 'WORKER_FAILED' => fallback(message),
      _ => fallback(message),
    };
  }

  static String? _globalString(String name) {
    final value = _stringOf(globalContext.getProperty<JSAny?>(name.toJS));
    return value == null || value.trim().isEmpty ? null : value.trim();
  }

  static JSObject? _asObject(Object value) {
    try {
      return value as JSObject;
    } catch (_) {
      return null;
    }
  }

  static String? _stringProperty(JSAny? object, String name) =>
      object.isA<JSObject>()
      ? _stringOf((object as JSObject).getProperty<JSAny?>(name.toJS))
      : null;

  static int? _intProperty(JSAny? object, String name) => object.isA<JSObject>()
      ? _intOf((object as JSObject).getProperty<JSAny?>(name.toJS))
      : null;

  static String? _stringOf(JSAny? value) =>
      value.isA<JSString>() ? (value as JSString).toDart : null;

  static int? _intOf(JSAny? value) {
    if (!value.isA<JSNumber>()) return null;
    final number = (value as JSNumber).toDartDouble;
    return number.isFinite && number == number.truncateToDouble()
        ? number.toInt()
        : null;
  }

  static String _describe(JSAny? value) {
    final text = '${value.dartify()}';
    return text.length <= 40 ? text : '${text.substring(0, 40)}...';
  }
}
