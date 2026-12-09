import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

@JS('Function')
external JSFunction _jsFunction(String argument, String body);

@JS('RangeError')
external JSObject _jsRangeError(String message);

/// Turns a marker object that `_generate` resolves with into a rejection:
/// a Dart future cannot reject with a raw JS error.
final JSFunction _rejectMarked = _jsFunction(
  'promise',
  'return promise.then((value) => value && value.fakeReject '
      '? Promise.reject(value.error) : value)',
);

@JS('Promise.reject')
external JSPromise<JSAny?> _reject(JSAny? reason);

@JS('Error')
external JSObject _jsError(String message);

/// A scripted `LlamaWebGpuImageBridge` the page defines as a global, with the
/// shapes of bridge releases v0.1.100+.
final class FakeWebGpuImageBridge {
  FakeWebGpuImageBridge({
    this.staticVersion = 1,
    this.capabilitiesVersion = 1,
    this.supported = true,
    this.reasons = const <String>[],
    this.missingMethods = const <String>{},
    this.supportedValue,
    this.staticFullVaeDecode = true,
    this.staticFullVaeDecodeValue,
    this.omitStaticFullVaeDecode = false,
    this.capabilitiesFullVaeDecode = true,
    this.capabilitiesFullVaeDecodeValue,
    this.omitCapabilitiesFullVaeDecode = false,
    Map<String, Uint8List> files = const <String, Uint8List>{},
  }) : files = Map<String, Uint8List>.of(files);

  /// `LlamaWebGpuImageBridge.imageGenerationApiVersion`.
  final int staticVersion;

  /// `imageGenerationApiVersion` in the capabilities.
  final int capabilitiesVersion;

  /// The capabilities' `supported` flag, unless [supportedValue] replaces it.
  final bool supported;

  /// The capabilities' `unsupportedReasons`.
  final List<String> reasons;

  /// Methods the instance lacks.
  final Set<String> missingMethods;

  /// A value for `supported` of another type, such as the string `'true'`.
  final JSAny? supportedValue;

  final bool staticFullVaeDecode;
  final JSAny? staticFullVaeDecodeValue;
  final bool omitStaticFullVaeDecode;
  final bool capabilitiesFullVaeDecode;
  final JSAny? capabilitiesFullVaeDecodeValue;
  final bool omitCapabilitiesFullVaeDecode;

  /// The model files by URL: what `prefetchImageModel` stores and
  /// `readImageModelRange` reads.
  final Map<String, Uint8List> files;

  /// Every call, as `name url-or-detail`, in order.
  final List<String> calls = <String>[];

  /// The config of each constructed bridge.
  final List<JSObject> configs = <JSObject>[];

  /// Files of the last `loadImageModel`.
  JSObject? loadedFiles;

  /// Requests `generateImage` received, as JSON.
  final List<Map<String, Object?>> requests = <Map<String, Object?>>[];

  /// Pixels of every generated image.
  int pixelValue = 127;

  /// Errors the named method rejects with, as JS objects.
  final Map<String, JSAny> failures = <String, JSAny>{};

  /// Holds `generateImage` until completed, to cancel it.
  Completer<void>? holdGeneration;

  /// Holds `prefetchImageModel` until completed, or rejects it with an
  /// `AbortError` once its signal aborts.
  Completer<void>? holdPrefetch;

  /// The abort signal of the last `prefetchImageModel`.
  JSObject? lastPrefetchSignal;

  /// Stages, besides `sampling`, that `generateImage` reports progress for
  /// before it samples, as the core does.
  List<String> extraStages = const <String>[];

  /// The abort signal of the last `generateImage`.
  JSObject? lastSignal;

  /// Calls to `dispose`.
  int disposeCount = 0;

  JSObject _capabilities() {
    final adapter = JSObject()
      ..['shaderF16'] = true.toJS
      ..['isFallbackAdapter'] = false.toJS
      ..['vendor'] = 'apple'.toJS
      ..['architecture'] = 'metal-3'.toJS
      ..['limits'] = (JSObject()
        ..['maxBufferSize'] = 4294967292.toJS
        ..['maxStorageBufferBindingSize'] = 134217728.toJS);
    final upstream = JSObject()
      ..['stableDiffusionNativeTag'] = 'v0.4.0-2'.toJS
      ..['tag'] = 'master-1104-5dcfa79'.toJS
      ..['commit'] = '5dcfa79801213f23e27b3e83617350ebb8ea93aa'.toJS
      ..['ggmlCommit'] = 'eeda9ec48fc84a3df0bb9dcc19ae9053075a2539'.toJS;
    final capabilities = JSObject()
      ..['imageGenerationApiVersion'] = capabilitiesVersion.toJS
      ..['supported'] = supportedValue ?? supported.toJS
      ..['unsupportedReasons'] = [for (final r in reasons) r.toJS].toJS
      ..['adapter'] = adapter
      ..['crossOriginIsolated'] = supported.toJS
      ..['worker'] = true.toJS
      ..['opfs'] = true.toJS
      ..['upstream'] = upstream;
    if (!omitCapabilitiesFullVaeDecode) {
      capabilities['fullVaeDecode'] =
          capabilitiesFullVaeDecodeValue ?? capabilitiesFullVaeDecode.toJS;
    }
    return capabilities;
  }

  JSObject _bridgeError(String code, String message) {
    final error = _jsError(message)..['code'] = code.toJS;
    error['name'] = 'ImageGenerationError'.toJS;
    return error;
  }

  /// Rejects the next [method] with a bridge error of [code].
  void failWith(String method, String code, String message) {
    failures[method] = _bridgeError(code, message);
  }

  /// Rejects the next [method] as an aborted call.
  void abortWith(String method) {
    final error = _jsError('aborted');
    error['name'] = 'AbortError'.toJS;
    failures[method] = error;
  }

  JSPromise<JSAny?> _answer(String method, JSAny? Function() value) {
    final failure = failures.remove(method);
    if (failure != null) return _reject(failure);
    return Future<JSAny?>.sync(value).toJS;
  }

  Future<JSAny?> _generate(
    Map<String, Object?> request,
    JSObject? signal,
    JSFunction? onProgress,
  ) async {
    final steps = (request['steps'] as num?)?.toInt() ?? 1;
    bool aborted() =>
        signal?.getProperty<JSAny?>('aborted'.toJS).dartify() == true;
    JSObject? abortMarker() {
      if (!aborted()) return null;
      final error = _jsError('aborted');
      error['name'] = 'AbortError'.toJS;
      return JSObject()
        ..['fakeReject'] = true.toJS
        ..['error'] = error;
    }

    for (final stage in extraStages) {
      onProgress?.callAsFunction(
        null,
        JSObject()
          ..['stage'] = stage.toJS
          ..['completed'] = 99.toJS
          ..['total'] = 100.toJS,
      );
    }
    for (var step = 0; step <= steps; step++) {
      if (abortMarker() case final marker?) return marker;
      onProgress?.callAsFunction(
        null,
        JSObject()
          ..['stage'] = 'sampling'.toJS
          ..['completed'] = step.toJS
          ..['total'] = steps.toJS,
      );
      final hold = holdGeneration;
      if (step == 1 && hold != null) await hold.future;
      await Future<void>.delayed(Duration.zero);
    }
    if (abortMarker() case final marker?) return marker;
    final width = (request['width'] as num?)?.toInt() ?? 512;
    final height = (request['height'] as num?)?.toInt() ?? 512;
    return (JSObject()
      ..['width'] = width.toJS
      ..['height'] = height.toJS
      ..['channels'] = 3.toJS
      ..['pixels'] = (Uint8List(
        width * height * 3,
      )..fillRange(0, width * height * 3, pixelValue)).toJS
      ..['seed'] = request['seed'].jsify()
      ..['generationMs'] = 5.toJS);
  }

  Future<JSAny?> _heldPrefetch(String url, JSObject? signal) {
    final settled = Completer<JSAny?>();
    JSObject abortError() {
      final error = _jsError('aborted');
      error['name'] = 'AbortError'.toJS;
      return JSObject()
        ..['fakeReject'] = true.toJS
        ..['error'] = error;
    }

    if (signal?.getProperty<JSAny?>('aborted'.toJS).dartify() == true) {
      return Future<JSAny?>.value(abortError());
    }
    signal?.callMethod<JSAny?>(
      'addEventListener'.toJS,
      'abort'.toJS,
      (() {
        if (!settled.isCompleted) settled.complete(abortError());
      }).toJS,
    );
    holdPrefetch!.future.then((_) {
      if (settled.isCompleted) return;
      settled.complete(
        JSObject()
          ..['url'] = url.toJS
          ..['bytes'] = (files[url]?.length ?? 1024).toJS
          ..['downloaded'] = true.toJS,
      );
    });
    return settled.future;
  }

  /// Defines `window.LlamaWebGpuImageBridge` and returns a function that
  /// restores the previous one.
  void Function() install() {
    final constructor =
        _jsFunction(
              'hook',
              'return function LlamaWebGpuImageBridge(config) { '
                  'this.config = config; hook(config); }',
            ).callAsFunction(
              null,
              ((JSObject config) => configs.add(config)).toJS,
            )
            as JSFunction;
    constructor['imageGenerationApiVersion'] = staticVersion.toJS;
    if (!omitStaticFullVaeDecode) {
      constructor['supportsFullVaeDecode'] =
          staticFullVaeDecodeValue ?? staticFullVaeDecode.toJS;
    }
    final prototype = constructor.getProperty<JSObject>('prototype'.toJS);
    final methods = <String, JSFunction>{
      'getImageGenerationCapabilities': (() {
        calls.add('getImageGenerationCapabilities');
        return _answer('getImageGenerationCapabilities', _capabilities);
      }).toJS,
      'prefetchImageModel': ((String url, [JSObject? options]) {
        calls.add('prefetchImageModel $url');
        final signal = options?.getProperty<JSAny?>('signal'.toJS);
        lastPrefetchSignal = signal.isA<JSObject>() ? signal as JSObject : null;
        if (holdPrefetch != null &&
            !failures.containsKey('prefetchImageModel')) {
          return _rejectMarked.callAsFunction(
                null,
                _heldPrefetch(url, lastPrefetchSignal).toJS,
              )
              as JSPromise<JSAny?>;
        }
        return _answer('prefetchImageModel', () {
          final bytes = files[url]?.length ?? 1024;
          final callback = options?.getProperty<JSAny?>(
            'progressCallback'.toJS,
          );
          if (callback.typeofEquals('function')) {
            (callback as JSFunction).callAsFunction(
              null,
              (JSObject()
                ..['url'] = url.toJS
                ..['loaded'] = (bytes ~/ 2).toJS
                ..['total'] = bytes.toJS),
            );
          }
          return JSObject()
            ..['url'] = url.toJS
            ..['bytes'] = bytes.toJS
            ..['downloaded'] = true.toJS;
        });
      }).toJS,
      'imageModelSize': ((String url) {
        calls.add('imageModelSize $url');
        return _answer('imageModelSize', () => files[url]?.length.toJS);
      }).toJS,
      'readImageModelRange': ((String url, int offset, int length) {
        calls.add('readImageModelRange $url $offset $length');
        final bytes = files[url];
        if (bytes == null) {
          return _reject(_bridgeError('MODEL_NOT_PREFETCHED', url));
        }
        if (length > 16 * 1024 * 1024) {
          return _reject(_jsRangeError('length is over 16 MiB'));
        }
        if (offset + length > bytes.length) {
          return _reject(_jsRangeError('range is past the model'));
        }
        return _answer(
          'readImageModelRange',
          () => Uint8List.sublistView(bytes, offset, offset + length).toJS,
        );
      }).toJS,
      'loadImageModel': ((JSObject options) {
        calls.add('loadImageModel');
        return _answer('loadImageModel', () {
          loadedFiles = options.getProperty<JSObject>('files'.toJS);
          return JSObject()..['loadMs'] = 12.5.toJS;
        });
      }).toJS,
      'generateImage': ((JSObject request, [JSObject? options]) {
        calls.add('generateImage');
        final parsed = (request.dartify()! as Map).cast<String, Object?>();
        requests.add(parsed);
        final signal = options?.getProperty<JSAny?>('signal'.toJS);
        lastSignal = signal.isA<JSObject>() ? signal as JSObject : null;
        final onProgress = options?.getProperty<JSAny?>('onProgress'.toJS);
        final failure = failures.remove('generateImage');
        if (failure != null) return _reject(failure);
        return _rejectMarked.callAsFunction(
              null,
              _generate(
                parsed,
                lastSignal,
                onProgress.typeofEquals('function')
                    ? onProgress as JSFunction
                    : null,
              ).toJS,
            )
            as JSPromise<JSAny?>;
      }).toJS,
      'cancelImageGeneration': (() {
        calls.add('cancelImageGeneration');
      }).toJS,
      'unloadImageModel': (() {
        calls.add('unloadImageModel');
        return Future<JSAny?>.value().toJS;
      }).toJS,
      'dispose': (() {
        calls.add('dispose');
        disposeCount++;
        return Future<JSAny?>.value().toJS;
      }).toJS,
    };
    for (final MapEntry(:key, :value) in methods.entries) {
      if (!missingMethods.contains(key)) prototype[key] = value;
    }
    final previous = globalContext.getProperty<JSAny?>(
      'LlamaWebGpuImageBridge'.toJS,
    );
    globalContext['LlamaWebGpuImageBridge'] = constructor;
    return () {
      if (previous == null || previous.isUndefinedOrNull) {
        globalContext.delete('LlamaWebGpuImageBridge'.toJS);
      } else {
        globalContext['LlamaWebGpuImageBridge'] = previous;
      }
    };
  }
}
