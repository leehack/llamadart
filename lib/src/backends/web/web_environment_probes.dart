import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart';

/// Global for the facade module URL recorded by bridge bootstrap.
const webGpuBridgeModuleUrlGlobal = '__llamadartBridgeModuleUrl';

const _browserProbeTimeout = Duration(seconds: 2);
const _workerProbeTimeout = Duration(milliseconds: 1500);

@JS('WebAssembly.Memory')
extension type _WasmMemory._(JSObject _) implements JSObject {
  external _WasmMemory(JSObject descriptor);
}

/// Tests the shared memory transfer that the bridge's pthread startup needs.
bool canPostSharedWasmMemory() {
  MessageChannel? channel;
  try {
    final memory = _WasmMemory(
      JSObject()
        ..['initial'] = 1.toJS
        ..['maximum'] = 1.toJS
        ..['shared'] = true.toJS,
    );
    channel = MessageChannel();
    channel.port1.postMessage(memory);
    return true;
  } catch (_) {
    return false;
  } finally {
    channel?.port1.close();
    channel?.port2.close();
  }
}

final _emptyWasm = Uint8List.fromList([0, 97, 115, 109, 1, 0, 0, 0]);

/// Attempts to compile the empty Wasm module in this page.
Future<String> probeWasmCompile() async {
  try {
    final wasm = globalContext['WebAssembly'];
    if (!wasm.isA<JSObject>()) return 'unavailable';
    final object = wasm as JSObject;
    if (!object['compile'].isA<JSFunction>()) return 'unavailable';

    final refused = Completer<String>();
    final removeListener = _watchCsp(refused, 'wasm-eval', 'script-src');
    try {
      Future<String> compile() async {
        try {
          final request = object.callMethod<JSAny?>(
            'compile'.toJS,
            _emptyWasm.toJS,
          );
          if (!request.isA<JSPromise>()) return 'unknown';
          final module = await (request as JSPromise<JSAny?>).toDart;
          return module.isA<JSObject>() ? 'allowed' : 'unknown';
        } catch (_) {
          return refused.future;
        }
      }

      return await compile().timeout(
        _browserProbeTimeout,
        onTimeout: () => 'unknown',
      );
    } finally {
      removeListener();
    }
  } catch (_) {
    return 'unknown';
  }
}

/// Validates the same one-memory module used by the pinned bridge.
String probeWasmMemory64() {
  try {
    final wasm = globalContext['WebAssembly'];
    if (!wasm.isA<JSObject>()) return 'unknown';
    final bytes = Uint8List.fromList([..._emptyWasm, 5, 3, 1, 4, 0]);
    final result = (wasm as JSObject).callMethod<JSAny?>(
      'validate'.toJS,
      bytes.toJS,
    );
    if (!result.isA<JSBoolean>()) return 'unknown';
    return (result as JSBoolean).toDart ? 'supported' : 'unsupported';
  } catch (_) {
    return 'unknown';
  }
}

/// Observes Worker exposure and a self-contained blob module worker start.
Future<({String api, String blob})> probeBlobModuleWorker() async {
  Worker? worker;
  String? url;
  void Function()? removeListener;
  var api = 'unknown';
  try {
    if (!globalContext['Worker'].isA<JSFunction>()) {
      return (api: 'missing', blob: 'not_checked');
    }
    api = 'present';
    final result = Completer<String>();
    final refused = Completer<String>();
    var failed = false;
    void fail() {
      failed = true;
      if (refused.isCompleted && !result.isCompleted) {
        result.complete('blocked_csp');
      }
    }

    url = URL.createObjectURL(
      Blob(
        ['postMessage(0)'.toJS].toJS,
        BlobPropertyBag(type: 'text/javascript'),
      ),
    );
    removeListener = _watchCsp(refused, 'blob', 'worker-src', exactUrl: url);
    unawaited(
      refused.future.then((_) {
        if (failed && !result.isCompleted) result.complete('blocked_csp');
      }),
    );
    try {
      worker = Worker(url.toJS, WorkerOptions(type: 'module'));
    } catch (_) {
      fail();
    }
    if (worker != null) {
      worker.onmessage = ((MessageEvent event) {
        if (!failed &&
            !result.isCompleted &&
            event.data.isA<JSNumber>() &&
            (event.data as JSNumber).toDartDouble == 0) {
          result.complete('allowed');
        }
      }).toJS;
      worker.onerror = ((Event _) => fail()).toJS;
    }
    // The CSP event can arrive after the construction failure or error event.
    final blob = await result.future.timeout(
      _workerProbeTimeout,
      onTimeout: () => failed ? 'blocked' : 'unknown',
    );
    return (api: api, blob: blob);
  } catch (_) {
    return (api: api, blob: 'unknown');
  } finally {
    _cleanup(() => worker?.terminate());
    _cleanup(() {
      if (url != null) URL.revokeObjectURL(url);
    });
    _cleanup(() => removeListener?.call());
  }
}

void Function() _watchCsp(
  Completer<String> refused,
  String blockedUri,
  String directive, {
  String? exactUrl,
}) {
  final listener = ((SecurityPolicyViolationEvent event) {
    if ((event.blockedURI == blockedUri || event.blockedURI == exactUrl) &&
        event.disposition == 'enforce' &&
        event.effectiveDirective == directive &&
        !refused.isCompleted) {
      refused.complete('blocked_csp');
    }
  }).toJS;
  window.addEventListener('securitypolicyviolation', listener);
  return () => _cleanup(() {
    window.removeEventListener('securitypolicyviolation', listener);
  });
}

void _cleanup(void Function() release) {
  try {
    release();
  } catch (_) {
    // Each browser resource still needs its own cleanup attempt.
  }
}

/// Reads browser storage capabilities and quota without opening or writing data.
Future<
  ({String cacheStorage, String opfs, String persistence, String quotaHeadroom})
>
probeBrowserStorage() async {
  final cache = _readStatus(() {
    final value = globalContext['caches'];
    return value.isA<JSObject>() ? 'present' : 'unavailable';
  });
  final navigator = _readObject(globalContext, 'navigator');
  final storage = _readObject(navigator, 'storage');
  final opfs = _probeOpfs(navigator);
  final persistence = _callBrowserPromise(storage, 'persisted');
  final quota = _callBrowserPromise(storage, 'estimate');

  final persisted = await persistence;
  return (
    cacheStorage: cache,
    opfs: await opfs,
    persistence: persisted.isA<JSBoolean>()
        ? ((persisted as JSBoolean).toDart ? 'persisted' : 'best_effort')
        : 'unknown',
    quotaHeadroom: _quotaHeadroom(await quota),
  );
}

Future<String> _probeOpfs(JSObject? navigator) async {
  try {
    if (navigator == null) return 'unknown';
    final storage = navigator['storage'];
    if (!storage.isA<JSObject>() ||
        !navigator['locks'].isA<JSObject>() ||
        !(storage as JSObject)['getDirectory'].isA<JSFunction>()) {
      return 'unavailable';
    }
    final root = await _callBrowserPromise(storage, 'getDirectory');
    return root.isA<JSObject>() ? 'available' : 'unknown';
  } catch (_) {
    return 'unknown';
  }
}

String _quotaHeadroom(JSAny? estimate) {
  if (!estimate.isA<JSObject>()) return 'unknown';
  return _readStatus(() {
    final object = estimate as JSObject;
    final quota = _size(object['quota']);
    final usage = _size(object['usage']);
    if (quota == null || usage == null) return 'unknown';
    final headroom = quota - usage;
    if (headroom < 512 * 1024 * 1024) return 'low';
    if (headroom < 2 * 1024 * 1024 * 1024) return 'moderate';
    return 'sufficient';
  });
}

double? _size(JSAny? value) {
  if (!value.isA<JSNumber>()) return null;
  final size = (value as JSNumber).toDartDouble;
  return size.isFinite && size >= 0 ? size : null;
}

String _readStatus(String Function() read) {
  try {
    return read();
  } catch (_) {
    return 'unknown';
  }
}

JSObject? _readObject(JSObject? object, String property) {
  try {
    final value = object?[property];
    return value.isA<JSObject>() ? value as JSObject : null;
  } catch (_) {
    return null;
  }
}

Future<JSAny?> _callBrowserPromise(JSObject? object, String method) async {
  if (object == null) return null;
  try {
    if (!object[method].isA<JSFunction>()) return null;
    final result = object.callMethod<JSAny?>(method.toJS);
    if (!result.isA<JSPromise>()) return null;
    return await (result as JSPromise<JSAny?>).toDart.timeout(
      _browserProbeTimeout,
    );
  } catch (_) {
    return null;
  }
}
