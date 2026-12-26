import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import '../../backends/web/web_environment_probes.dart';
import '../../core/diagnostics/web_setup_report.dart';

/// Collects browser observations without initializing the inference runtime.
Future<LlamaWebSetupReport> collectWebSetupReport() async {
  final secureContext = _boolProperty(globalContext, 'isSecureContext');
  final isolated = _boolProperty(globalContext, 'crossOriginIsolated');
  final shared = _probeSharedMemory();
  final bridge = _property(globalContext, 'LlamaWebGpuBridge');
  final constructor = bridge.isA<JSFunction>() ? bridge as JSFunction : null;
  final loadError =
      _property(globalContext, '__llamadartBridgeLoadError') != null;
  final overrides = {
    for (final name in webSetupUrlOverrides)
      if (globalContext.has(name)) name: true,
    webSetupSingleThreadPolicy: _readPolicy(),
  };
  final capabilities = {
    for (final flag in webSetupBridgeFlags.values)
      flag: _boolProperty(constructor, flag),
  };
  final wasmCompile = probeWasmCompile();
  final wasmMemory64 = probeWasmMemory64();
  final worker = probeBlobModuleWorker();
  final storageProbe = probeBrowserStorage();
  final (webGpuApi, adapter, handle) = await _requestAdapter();
  final workerStatus = await worker;
  final storage = await storageProbe;
  final features = _objectProperty(handle, 'features');
  final limits = _objectProperty(handle, 'limits');

  return buildWebSetupReport(
    secureContext: secureContext,
    crossOriginIsolated: isolated,
    sharedWasmMemory: shared,
    webGpuApi: webGpuApi,
    adapter: adapter,
    shaderF16: _hasShaderF16(features),
    wasmCompile: await wasmCompile,
    wasmMemory64: wasmMemory64,
    workerApi: workerStatus.api,
    blobModuleWorker: workerStatus.blob,
    fallbackAdapter:
        _boolProperty(_objectProperty(handle, 'info'), 'isFallbackAdapter') ??
        _boolProperty(handle, 'isFallbackAdapter'),
    storage: LlamaWebStorageReport(
      cacheStorage: storage.cacheStorage,
      opfs: storage.opfs,
      persistence: storage.persistence,
      quotaHeadroom: storage.quotaHeadroom,
    ),
    bridgePresent: constructor != null,
    bridgeLoadErrorPresent: loadError,
    bridgeVersion: _stringProperty(constructor, 'version'),
    capabilities: capabilities,
    overrides: overrides,
    limits: {
      for (final name in webSetupAdapterLimitNames)
        name: _numberProperty(limits, name),
    },
  );
}

bool? _probeSharedMemory() {
  try {
    return canPostSharedWasmMemory();
  } catch (_) {
    return null;
  }
}

Future<(bool?, WebSetupAdapter, JSObject?)> _requestAdapter() async {
  final navigator = _objectProperty(globalContext, 'navigator');
  if (navigator == null) return (null, WebSetupAdapter.notChecked, null);

  final JSAny? gpu;
  try {
    gpu = navigator['gpu'];
  } catch (_) {
    return (null, WebSetupAdapter.notChecked, null);
  }
  if (!gpu.isA<JSObject>()) return (false, WebSetupAdapter.notChecked, null);

  try {
    final request = (gpu as JSObject).callMethod<JSAny?>('requestAdapter'.toJS);
    if (!request.isA<JSPromise>()) return (true, WebSetupAdapter.error, null);
    final adapter = await (request as JSPromise<JSAny?>).toDart.timeout(
      const Duration(seconds: 2),
    );
    if (adapter == null) return (true, WebSetupAdapter.unavailable, null);
    if (!adapter.isA<JSObject>()) return (true, WebSetupAdapter.error, null);
    return (true, WebSetupAdapter.granted, adapter as JSObject);
  } catch (_) {
    return (true, WebSetupAdapter.error, null);
  }
}

bool? _hasShaderF16(JSObject? features) {
  try {
    final present = features?.callMethod<JSAny?>('has'.toJS, 'shader-f16'.toJS);
    return present.isA<JSBoolean>() ? (present as JSBoolean).toDart : null;
  } catch (_) {
    return null;
  }
}

Object? _readPolicy() {
  final value = _property(globalContext, webSetupSingleThreadPolicy);
  if (value.isA<JSBoolean>()) return (value as JSBoolean).toDart;
  if (value.isA<JSString>()) return (value as JSString).toDart;
  if (value.isA<JSNumber>()) return (value as JSNumber).toDartDouble;
  return null;
}

JSAny? _property(JSObject? object, String name) {
  try {
    return object?[name];
  } catch (_) {
    return null;
  }
}

JSObject? _objectProperty(JSObject? object, String name) {
  final value = _property(object, name);
  return value.isA<JSObject>() ? value as JSObject : null;
}

bool? _boolProperty(JSObject? object, String name) {
  final value = _property(object, name);
  return value.isA<JSBoolean>() ? (value as JSBoolean).toDart : null;
}

String? _stringProperty(JSObject? object, String name) {
  final value = _property(object, name);
  return value.isA<JSString>() ? (value as JSString).toDart : null;
}

double? _numberProperty(JSObject? object, String name) {
  final value = _property(object, name);
  return value.isA<JSNumber>() ? (value as JSNumber).toDartDouble : null;
}
