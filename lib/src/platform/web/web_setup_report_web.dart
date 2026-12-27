import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import '../../backends/litert_lm/litert_lm_backend_web.dart';
import '../../backends/web/web_environment_probes.dart';
import '../../core/diagnostics/web_setup_report.dart';
import '../../core/image/image_generation_web_policy.dart';

const _runtimeUrlOverrides = [
  liteRtLmWebModuleUrlGlobal,
  webGpuImageBridgeModuleUrlGlobal,
  webGpuImageBridgeWorkerUrlGlobal,
  webGpuImageBridgeCoreUrlGlobal,
  webGpuImageBridgeWasmUrlGlobal,
];

/// Collects browser observations without initializing the inference runtime.
Future<LlamaWebSetupReport> collectWebSetupReport() async {
  final secureContext = _boolProperty(globalContext, 'isSecureContext');
  final isolated = _boolProperty(globalContext, 'crossOriginIsolated');
  final shared = _probeSharedMemory();
  final loadError =
      _property(globalContext, '__llamadartBridgeLoadError') != null;
  final (policy, policyReadable) = _readPolicy();
  final overrides = {
    for (final name in [...webSetupUrlOverrides, ..._runtimeUrlOverrides])
      if (globalContext.has(name)) name: true,
    webSetupSingleThreadPolicy: policy,
  };
  final (llamaAssets, constructor) = _readConstructor(
    'LlamaWebGpuBridge',
    lazy:
        loadError ||
        globalContext.has(webGpuBridgeModuleUrlGlobal) ||
        webSetupUrlOverrides.any(overrides.containsKey),
  );
  final liteRt = _liteRtAssets(
    overrides.containsKey(liteRtLmWebModuleUrlGlobal),
  );
  final image = _imageAssets(
    overrides.containsKey(webGpuImageBridgeModuleUrlGlobal),
  );
  const corePreflightFlag = 'supportsCorePreflight';
  final corePreflight = constructor == null
      ? null
      : _observed(() => (_boolValue(constructor[corePreflightFlag]),));
  final capabilities = {
    for (final flag in webSetupBridgeFlags.values)
      flag: flag == corePreflightFlag
          ? corePreflight?.$1
          : _boolProperty(constructor, flag),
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
    llamaAssets: llamaAssets,
    llamaCorePreflight: corePreflight == null ? null : corePreflight.$1 == true,
    singleThreadPolicyReadable: policyReadable,
    litertLmAssets: liteRt,
    imageAssets: image,
    additionalUrlOverrides: _runtimeUrlOverrides,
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

(Object?, bool) _readPolicy() {
  try {
    final value = globalContext[webSetupSingleThreadPolicy];
    if (value == null) return (null, true);
    if (value.isA<JSBoolean>()) return ((value as JSBoolean).toDart, true);
    if (value.isA<JSString>()) return ((value as JSString).toDart, true);
    if (value.isA<JSNumber>()) return ((value as JSNumber).toDartDouble, true);
  } catch (_) {
    return (null, false);
  }
  return (null, false);
}

(WebSetupAssetState, JSObject?) _readConstructor(
  String global, {
  required bool lazy,
  bool liteRt = false,
  bool lazyOnInvalid = false,
}) {
  try {
    if (!globalContext.has(global)) {
      return (lazy ? WebSetupAssetState.lazy : WebSetupAssetState.absent, null);
    }
    final value = globalContext[global];
    final valid = liteRt
        ? value.isA<JSObject>() &&
              (value as JSObject)['create'].isA<JSFunction>()
        : value.isA<JSFunction>();
    if (valid) return (WebSetupAssetState.present, value as JSObject);
    return (
      lazy && lazyOnInvalid
          ? WebSetupAssetState.lazy
          : WebSetupAssetState.invalid,
      null,
    );
  } catch (_) {
    return (WebSetupAssetState.unread, null);
  }
}

WebSetupLiteRtAssets _liteRtAssets(bool lazy) {
  final (state, constructor) = _readConstructor(
    liteRtLmWebEngineGlobal,
    lazy: lazy,
    liteRt: true,
  );
  if (constructor == null) {
    return (state: state, cpu: null, gpu: null, artisan: null);
  }
  JSObject? backend;
  try {
    backend = liteRtLmWebBackendEnum(constructor);
  } catch (_) {
    return (state: state, cpu: null, gpu: null, artisan: null);
  }
  bool? has(String key) => _observed(
    () => backend != null && liteRtLmWebBackendId(backend, key) != null,
  );

  return (
    state: state,
    cpu: has('CPU'),
    gpu: has('GPU'),
    artisan: has('GPU_ARTISAN'),
  );
}

WebSetupImageAssets _imageAssets(bool lazy) {
  final (state, constructor) = _readConstructor(
    webGpuImageBridgeGlobal,
    lazy: lazy,
    lazyOnInvalid: true,
  );
  if (constructor == null) {
    return (state: state, apiCompatible: null, fullVae: null);
  }
  final apiCompatible = _observed(() {
    final raw = constructor[webGpuImageBridgeApiProperty];
    return raw.isA<JSNumber>() &&
        (raw as JSNumber).toDartDouble == webGpuImageBridgeApiVersion;
  });
  return (
    state: state,
    apiCompatible: apiCompatible,
    fullVae: _observed(
      () => _boolValue(constructor[webGpuImageBridgeFullVaeProperty]) == true,
    ),
  );
}

T? _observed<T>(T Function() read) {
  try {
    return read();
  } catch (_) {
    return null;
  }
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

bool? _boolProperty(JSObject? object, String name) =>
    _boolValue(_property(object, name));

bool? _boolValue(JSAny? value) =>
    value.isA<JSBoolean>() ? (value as JSBoolean).toDart : null;

String? _stringProperty(JSObject? object, String name) {
  final value = _property(object, name);
  return value.isA<JSString>() ? (value as JSString).toDart : null;
}

double? _numberProperty(JSObject? object, String name) {
  final value = _property(object, name);
  return value.isA<JSNumber>() ? (value as JSNumber).toDartDouble : null;
}
