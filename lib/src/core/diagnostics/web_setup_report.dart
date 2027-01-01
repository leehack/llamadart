import '../exceptions.dart';
import '../image/image_generation_web_policy.dart';
import 'runtime_setup_report.dart';
import 'web_setup_report_stub.dart'
    if (dart.library.js_interop) '../../platform/web/web_setup_report_web.dart'
    as platform;

part 'web_setup_runtime_report.dart';

/// The bridge assets tag this package expects when vendoring default assets.
const String expectedWebBridgeAssetsTag = 'v0.1.118';

/// Schema names mapped to static constructor flags; other properties are private.
const webSetupBridgeFlags = {
  'supports_core_preflight': 'supportsCorePreflight',
  'supports_js_backed_model_staging': 'supportsJsBackedModelStaging',
  'supports_model_cache_query': 'supportsModelCacheQuery',
  'supports_completion_usage': 'supportsCompletionUsage',
  'supports_safari_adaptive_gpu': 'supportsSafariAdaptiveGpu',
  'supports_caller_model_source': 'supportsCallerModelSource',
};

/// Bridge URL globals whose presence can be disclosed without reading values.
const webSetupUrlOverrides = [
  '__llamadartBridgeCoreModuleUrl',
  '__llamadartBridgeCoreModuleUrlMem64',
  '__llamadartBridgeCoreModuleUrlSt',
  '__llamadartBridgeCoreModuleUrlMem64St',
  '__llamadartBridgeWasmUrl',
  '__llamadartBridgeWasmUrlMem64',
  '__llamadartBridgeWasmUrlSt',
  '__llamadartBridgeWasmUrlMem64St',
  '__llamadartBridgeWorkerUrl',
];

/// The single-thread override is the only global reported as a policy value.
const webSetupSingleThreadPolicy = '__llamadartBridgeAllowSingleThreadCore';

/// Adapter limits admitted to the report; device identity is outside its scope.
const webSetupAdapterLimitNames = [
  'maxBufferSize',
  'maxStorageBufferBindingSize',
  'maxComputeWorkgroupStorageSize',
  'maxComputeInvocationsPerWorkgroup',
];

/// Internal result of requesting the browser's default adapter.
enum WebSetupAdapter {
  /// The browser resolved a request with an adapter.
  granted('granted'),

  /// The browser resolved a request with no adapter.
  unavailable('unavailable'),

  /// The adapter request failed or returned an unexpected value.
  error('error'),

  /// The browser API was unavailable to probe.
  notChecked('not_checked');

  const WebSetupAdapter(this.wireValue);

  /// The stable schema token, independent of Dart identifier spelling.
  final String wireValue;
}

/// Bounded values observed on the browser's default WebGPU adapter.
///
/// A null value means the browser did not supply a valid limit.
final class LlamaWebAdapterLimits {
  LlamaWebAdapterLimits._(Map<String, Object?> limits)
    : maxBufferSize = _boundedLimit(limits['maxBufferSize']),
      maxStorageBufferBindingSize = _boundedLimit(
        limits['maxStorageBufferBindingSize'],
      ),
      maxComputeWorkgroupStorageSize = _boundedLimit(
        limits['maxComputeWorkgroupStorageSize'],
      ),
      maxComputeInvocationsPerWorkgroup = _boundedLimit(
        limits['maxComputeInvocationsPerWorkgroup'],
      );

  /// Maximum buffer size in bytes.
  final int? maxBufferSize;

  /// Maximum storage buffer binding size in bytes.
  final int? maxStorageBufferBindingSize;

  /// Maximum workgroup storage size in bytes.
  final int? maxComputeWorkgroupStorageSize;

  /// Maximum number of compute invocations per workgroup.
  final int? maxComputeInvocationsPerWorkgroup;

  /// An immutable JSON-compatible snapshot of the limits.
  Map<String, int?> toJson() => Map.unmodifiable({
    'max_buffer_size': maxBufferSize,
    'max_storage_buffer_binding_size': maxStorageBufferBindingSize,
    'max_compute_workgroup_storage_size': maxComputeWorkgroupStorageSize,
    'max_compute_invocations_per_workgroup': maxComputeInvocationsPerWorkgroup,
  });

  static int? _boundedLimit(Object? value) {
    if (value is! num ||
        !value.isFinite ||
        value < 0 ||
        value > 9007199254740992.0) {
      return null;
    }
    final integer = value.toInt();
    return integer == value ? integer : null;
  }
}

/// Read-only browser storage observations for the current page.
final class LlamaWebStorageReport {
  /// Creates an immutable snapshot of the supplied storage observations.
  const LlamaWebStorageReport({
    this.cacheStorage = 'unknown',
    this.opfs = 'unknown',
    this.persistence = 'unknown',
    this.quotaHeadroom = 'unknown',
  });

  /// Cache Storage exposure as `present`, `unavailable`, or `unknown`.
  final String cacheStorage;

  /// Origin Private File System access with Web Locks as `available`,
  /// `unavailable`, or `unknown`.
  final String opfs;

  /// Existing durability as `persisted`, `best_effort`, or `unknown`.
  final String persistence;

  /// Estimated free quota as `low` (below 512 MiB), `moderate` (below
  /// 2 GiB), `sufficient` (at least 2 GiB), or `unknown`.
  final String quotaHeadroom;

  /// An immutable JSON snapshot containing only coarse observations.
  Map<String, String> toJson() => Map.unmodifiable({
    'cache_storage': cacheStorage,
    'opfs': opfs,
    'persistence': persistence,
    'quota_headroom': quotaHeadroom,
  });
}

/// A model-free WebGPU and bridge setup snapshot of the current browser page.
///
/// Fallback posture describes the observed browser prerequisites. The loaded
/// bridge version identifies only its JavaScript wrapper; the actual core,
/// model, and inference remain unchecked.
final class LlamaWebSetupReport {
  LlamaWebSetupReport._({
    required this.secureContext,
    required this.crossOriginIsolated,
    required this.sharedWasmMemory,
    required this.webGpuApi,
    required this.adapter,
    required this.shaderF16,
    required this.adapterLimits,
    required this.wasmCompile,
    required this.wasmMemory64,
    required this.workerApi,
    required this.blobModuleWorker,
    required this.fallbackAdapter,
    required this.storage,
    required this.expectedReleaseTag,
    required this.loadedVersion,
    required this.bridgeGlobal,
    required this.bridgeLoadError,
    required Map<String, String> bridgeCapabilities,
    required Map<String, String> overrides,
    required this.expectedCompute,
    required this.expectedThreading,
    required WebSetupAssetState llamaAssets,
    required bool? llamaCorePreflight,
    required bool singleThreadPolicyReadable,
    required WebSetupLiteRtAssets litertLmAssets,
    required WebSetupImageAssets imageAssets,
  }) : bridgeCapabilities = Map.unmodifiable(bridgeCapabilities),
       overrides = Map.unmodifiable(overrides) {
    _runtimes = List.unmodifiable([
      _llamaRuntime(
        this,
        llamaAssets,
        llamaCorePreflight,
        singleThreadPolicyReadable,
      ),
      _liteRtRuntime(this, litertLmAssets),
      _imageRuntime(this, imageAssets),
    ]);
  }

  late final List<LlamaWebRuntimeReport> _runtimes;

  /// Static setup status for llama.cpp, LiteRT-LM Web and the Web image bridge.
  List<LlamaWebRuntimeReport> get runtimes => _runtimes;

  /// Version of the JSON report contract.
  int get schemaVersion => 1;

  /// Browser secure-context state as `true`, `false`, or `unknown`.
  final String secureContext;

  /// Browser isolation state as `true`, `false`, or `unknown`.
  final String crossOriginIsolated;

  /// Shared WebAssembly memory posting result.
  final String sharedWasmMemory;

  /// Whether the browser exposes `navigator.gpu`.
  final String webGpuApi;

  /// Result of requesting the browser's default GPU adapter.
  final String adapter;

  /// Whether the adapter exposes the `shader-f16` feature.
  final String shaderF16;

  /// Selected bounds reported by the default adapter.
  final LlamaWebAdapterLimits adapterLimits;

  /// Minimal Wasm compilation as `allowed`, `blocked_csp`,
  /// `unavailable`, or `unknown`.
  final String wasmCompile;

  /// Validation of a minimal memory64 module as `supported`,
  /// `unsupported`, or `unknown`.
  final String wasmMemory64;

  /// Worker constructor exposure as `present`, `missing`, or `unknown`.
  final String workerApi;

  /// Scratch blob module worker startup as `allowed`, `blocked_csp`,
  /// `blocked`, `not_checked` (no Worker API), or `unknown`.
  final String blobModuleWorker;

  /// The adapter's fallback indicator as `true`, `false`, or `unknown`.
  final String fallbackAdapter;

  /// The two buffer limits, classified against 256 MiB as `ok`, `low`,
  /// or `unknown` when either limit is missing. Model fit is load-specific.
  String get adapterLimitsStatus {
    final buffer = adapterLimits.maxBufferSize;
    final binding = adapterLimits.maxStorageBufferBindingSize;
    if (buffer == null || binding == null) return 'unknown';
    const threshold = 256 * 1024 * 1024;
    return buffer < threshold || binding < threshold ? 'low' : 'ok';
  }

  /// Cache Storage, OPFS access, persistence and bucketed quota observations.
  final LlamaWebStorageReport storage;

  /// The default bridge assets release tag expected by this package.
  final String expectedReleaseTag;

  /// Release tag from the loaded `LlamaWebGpuBridge.version` static.
  ///
  /// `unknown` when the bridge is absent, predates the static, was built
  /// without release metadata, or reports a value outside `vMAJOR.MINOR.PATCH`
  /// or `bNNNN`. Compare with [expectedReleaseTag] to detect a different
  /// deployed bridge release.
  final String loadedVersion;

  /// Whether the browser exposes a `LlamaWebGpuBridge` constructor.
  final String bridgeGlobal;

  /// Whether the bridge bootstrap recorded an error.
  final String bridgeLoadError;

  /// Allowlisted bridge flags as `true`, `false`, or `unknown`.
  final Map<String, String> bridgeCapabilities;

  /// Allowlisted asset override presence and normalized single-thread policy.
  final Map<String, String> overrides;

  /// Whether browser prerequisites indicate WebGPU or WebAssembly CPU fallback.
  final String expectedCompute;

  /// Threading posture from the shared-memory probe and single-thread policy.
  final String expectedThreading;

  /// Selected Wasm memory mode, currently `unknown` without a core load.
  String get expectedMemoryMode => 'unknown';

  /// Fixed diagnostic codes and hints, in display order.
  late final List<Map<String, String>> remediation = List.unmodifiable([
    for (final code in [
      if (secureContext == 'false') 'INSECURE_CONTEXT',
      if (webGpuApi == 'missing') 'WEBGPU_API_MISSING',
      if (adapter == 'unavailable' || adapter == 'error')
        'WEBGPU_ADAPTER_UNAVAILABLE',
      if (adapter == 'granted' && shaderF16 == 'unsupported')
        'SHADER_F16_UNSUPPORTED',
      if (expectedThreading == 'single_thread_fallback')
        'NOT_CROSS_ORIGIN_ISOLATED',
      if (expectedThreading == 'blocked_by_single_thread_opt_out')
        'SINGLE_THREAD_OPTED_OUT',
      if (bridgeLoadError == 'present') 'BRIDGE_LOAD_ERROR',
      if (bridgeGlobal == 'missing') 'BRIDGE_NOT_LOADED',
      if (bridgeGlobal == 'present' &&
          (bridgeCapabilities['supports_core_preflight'] != 'true' ||
              bridgeCapabilities['supports_js_backed_model_staging'] != 'true'))
        'BRIDGE_CAPABILITIES_LIMITED',
      if (wasmCompile == 'blocked_csp') 'WASM_COMPILE_BLOCKED',
      if (wasmMemory64 == 'unsupported') 'WASM_MEMORY64_UNSUPPORTED',
      if (workerApi == 'missing') 'WORKER_UNAVAILABLE',
      if (blobModuleWorker == 'blocked_csp') 'BLOB_WORKER_CSP_BLOCKED',
      if (blobModuleWorker == 'blocked') 'BLOB_WORKER_BLOCKED',
      if (fallbackAdapter == 'true') 'WEBGPU_FALLBACK_ADAPTER',
      if (adapterLimitsStatus == 'low') 'WEBGPU_LIMITS_LOW',
      if (loadedVersion != 'unknown' && loadedVersion != expectedReleaseTag)
        'BRIDGE_VERSION_MISMATCH',
      if (expectedThreading == 'single_thread_fallback' &&
          overrides['__llamadartBridgeCoreModuleUrl'] == 'set' &&
          overrides['__llamadartBridgeCoreModuleUrlSt'] == 'unset')
        'SINGLE_THREAD_ASSETS_MISSING',
      if (storage.cacheStorage == 'unavailable') 'CACHE_STORAGE_UNAVAILABLE',
      if (storage.opfs == 'unavailable') 'OPFS_UNAVAILABLE',
      if (storage.quotaHeadroom == 'low') 'STORAGE_QUOTA_LOW',
      'NO_MODEL_LOADED',
    ])
      Map<String, String>.unmodifiable({'code': code, 'hint': _hints[code]!}),
  ]);

  /// A stable, deeply immutable JSON-compatible snapshot.
  Map<String, Object> toJson() => Map.unmodifiable({
    'schema_version': schemaVersion,
    'scope': 'web_browser_setup',
    'context': Map.unmodifiable({
      'secure_context': secureContext,
      'cross_origin_isolated': crossOriginIsolated,
      'shared_wasm_memory': sharedWasmMemory,
      'wasm_compile': wasmCompile,
      'wasm_memory64': wasmMemory64,
      'worker_api': workerApi,
      'blob_module_worker': blobModuleWorker,
    }),
    'webgpu': Map.unmodifiable({
      'api': webGpuApi,
      'adapter': adapter,
      'shader_f16': shaderF16,
      'limits': adapterLimits.toJson(),
      'fallback_adapter': fallbackAdapter,
      'limits_status': adapterLimitsStatus,
    }),
    'storage': storage.toJson(),
    'bridge': Map.unmodifiable({
      'expected_release_tag': expectedReleaseTag,
      'loaded_version': loadedVersion,
      'global': bridgeGlobal,
      'load_error': bridgeLoadError,
      'capabilities': bridgeCapabilities,
    }),
    'overrides': overrides,
    'fallback_posture': Map.unmodifiable({
      'expected_compute': expectedCompute,
      'expected_threading': expectedThreading,
      'expected_memory_mode': expectedMemoryMode,
    }),
    'observations': const {
      'core_preflight': 'not_checked',
      'vendored_assets': 'not_checked',
      'litert_lm_web': 'not_checked',
      'litert_lm_web_assets': 'static_only',
      'image_bridge': 'static_only',
      'model_capabilities': 'not_checked',
      'inference': 'not_checked',
    },
    'remediation': remediation,
    'runtimes': List.unmodifiable(runtimes.map((runtime) => runtime.toJson())),
  });

  /// Human-readable output using only the report's sanitized fields.
  String toText() {
    final overridesSet = overrides.entries
        .where((entry) => entry.value == 'set')
        .map((entry) => entry.key)
        .join(', ');
    final caps = bridgeCapabilities;
    return [
      'llamadart web setup report (schema $schemaVersion; core, served files and models not verified)',
      'Context: secure=$secureContext; crossOriginIsolated=$crossOriginIsolated; '
          'sharedWasmMemory=$sharedWasmMemory; wasmCompile=$wasmCompile; '
          'wasmMemory64=$wasmMemory64; workerApi=$workerApi; blobModuleWorker=$blobModuleWorker',
      'WebGPU: api=$webGpuApi; adapter=$adapter; shader-f16=$shaderF16; '
          'fallbackAdapter=$fallbackAdapter; limitsStatus=$adapterLimitsStatus',
      'Limits: maxBufferSize=${adapterLimits.maxBufferSize ?? 'unknown'}; '
          'maxStorageBufferBindingSize=${adapterLimits.maxStorageBufferBindingSize ?? 'unknown'}; '
          'maxComputeWorkgroupStorageSize=${adapterLimits.maxComputeWorkgroupStorageSize ?? 'unknown'}; '
          'maxComputeInvocationsPerWorkgroup=${adapterLimits.maxComputeInvocationsPerWorkgroup ?? 'unknown'}',
      'Storage: cacheStorage=${storage.cacheStorage}; opfs=${storage.opfs}; '
          'persistence=${storage.persistence}; quotaHeadroom=${storage.quotaHeadroom}',
      'Bridge: expected $expectedReleaseTag; loaded $loadedVersion; '
          'global=$bridgeGlobal; loadError=$bridgeLoadError',
      'Bridge capabilities: corePreflight=${caps['supports_core_preflight']}; '
          'jsStaging=${caps['supports_js_backed_model_staging']}; '
          'cacheQuery=${caps['supports_model_cache_query']}; '
          'usage=${caps['supports_completion_usage']}; '
          'safariAdaptiveGpu=${caps['supports_safari_adaptive_gpu']}; '
          'callerSource=${caps['supports_caller_model_source']}',
      'Fallback posture: compute=$expectedCompute; threading=$expectedThreading; '
          'memory=$expectedMemoryMode',
      'Overrides set: ${overridesSet.isEmpty ? 'none' : overridesSet}; '
          'allowSingleThreadCore=${overrides[webSetupSingleThreadPolicy]}',
      '',
      for (final runtime in runtimes) ...runtime._textLines(),
      '',
      'Unchecked: core preflight, served assets, model capabilities, inference',
      for (final entry in remediation) '${entry['code']}: ${entry['hint']}',
    ].join('\n');
  }
}

/// Collects browser and static WebGPU bridge readiness without loading a model.
///
/// The probes request a GPU adapter, test minimal Wasm modules and read storage
/// capabilities. When Worker is available, the report starts and immediately
/// terminates a tiny blob module worker. A CSP that forbids blob workers logs
/// one policy violation and sends it to the page's CSP reporting endpoint if
/// configured.
///
/// The probes make no asset requests, write no storage entries and initialize
/// no bridge or Wasm core. Throws [LlamaUnsupportedException] outside browser
/// Web builds.
Future<LlamaWebSetupReport> collectLlamaWebSetupReport() =>
    platform.collectWebSetupReport();

/// Internal construction boundary that only retains allowlisted observations.
LlamaWebSetupReport buildWebSetupReport({
  required bool? secureContext,
  required bool? crossOriginIsolated,
  required bool? sharedWasmMemory,
  required bool? webGpuApi,
  required WebSetupAdapter adapter,
  required bool? shaderF16,
  required bool bridgePresent,
  required bool bridgeLoadErrorPresent,
  required Object? bridgeVersion,
  required Map<String, Object?> capabilities,
  required Map<String, Object?> overrides,
  required Map<String, Object?> limits,
  String wasmCompile = 'unknown',
  String wasmMemory64 = 'unknown',
  String workerApi = 'unknown',
  String blobModuleWorker = 'unknown',
  bool? fallbackAdapter,
  LlamaWebStorageReport storage = const LlamaWebStorageReport(),
  WebSetupAssetState? llamaAssets,
  bool? llamaCorePreflight,
  bool singleThreadPolicyReadable = true,
  WebSetupLiteRtAssets litertLmAssets = (
    state: WebSetupAssetState.absent,
    cpu: null,
    gpu: null,
    artisan: null,
  ),
  WebSetupImageAssets imageAssets = (
    state: WebSetupAssetState.absent,
    apiCompatible: null,
    fullVae: null,
  ),
  Iterable<String> additionalUrlOverrides = const [],
}) {
  final singleThread = _singleThreadPolicy(
    overrides[webSetupSingleThreadPolicy],
  );
  final compute = switch ((secureContext, webGpuApi, adapter, shaderF16)) {
    (false, _, _, _) ||
    (_, false, _, _) ||
    (_, _, WebSetupAdapter.unavailable || WebSetupAdapter.error, _) ||
    (_, _, WebSetupAdapter.granted, false) => 'wasm_cpu_fallback',
    (true, true, WebSetupAdapter.granted, true) => 'webgpu',
    _ => 'unknown',
  };
  final threading = switch ((crossOriginIsolated, sharedWasmMemory)) {
    (_, true) => 'threaded',
    (false, false) =>
      singleThread == 'false'
          ? 'blocked_by_single_thread_opt_out'
          : 'single_thread_fallback',
    _ => 'unknown',
  };

  return LlamaWebSetupReport._(
    secureContext: _booleanText(secureContext),
    crossOriginIsolated: _booleanText(crossOriginIsolated),
    sharedWasmMemory: _probeText(
      sharedWasmMemory,
      'transferable',
      'unavailable',
    ),
    webGpuApi: _probeText(webGpuApi, 'present', 'missing'),
    adapter: adapter.wireValue,
    shaderF16: _probeText(shaderF16, 'supported', 'unsupported'),
    adapterLimits: LlamaWebAdapterLimits._(limits),
    wasmCompile: wasmCompile,
    wasmMemory64: wasmMemory64,
    workerApi: workerApi,
    blobModuleWorker: blobModuleWorker,
    fallbackAdapter: _booleanText(fallbackAdapter),
    storage: storage,
    expectedReleaseTag: normalizeSetupVersion(
      expectedWebBridgeAssetsTag,
      releaseTag: true,
    ),
    loadedVersion: _loadedBridgeVersion(bridgeVersion),
    bridgeGlobal: bridgePresent ? 'present' : 'missing',
    bridgeLoadError: bridgeLoadErrorPresent ? 'present' : 'none',
    bridgeCapabilities: {
      for (final flag in webSetupBridgeFlags.entries)
        flag.key: _booleanText(capabilities[flag.value]),
    },
    overrides: {
      for (final name in webSetupUrlOverrides)
        name: overrides.containsKey(name) ? 'set' : 'unset',
      webSetupSingleThreadPolicy: singleThread,
      for (final name in additionalUrlOverrides)
        name: overrides.containsKey(name) ? 'set' : 'unset',
    },
    llamaAssets:
        llamaAssets ??
        (bridgePresent
            ? WebSetupAssetState.present
            : WebSetupAssetState.absent),
    llamaCorePreflight: llamaCorePreflight,
    singleThreadPolicyReadable: singleThreadPolicyReadable,
    litertLmAssets: litertLmAssets,
    imageAssets: imageAssets,
    expectedCompute: compute,
    expectedThreading: threading,
  );
}

String _probeText(bool? value, String trueText, String falseText) =>
    switch (value) {
      true => trueText,
      false => falseText,
      null => 'unknown',
    };

String _booleanText(Object? value) =>
    _probeText(value is bool ? value : null, 'true', 'false');

// The bridge documents `vMAJOR.MINOR.PATCH` or `bNNNN`, each component a
// decimal safe integer without leading zeros.
final _bridgeVersionPattern = RegExp(
  r'^(?:v(0|[1-9][0-9]{0,15})\.(0|[1-9][0-9]{0,15})\.(0|[1-9][0-9]{0,15})|b(0|[1-9][0-9]{0,15}))$',
);

String _loadedBridgeVersion(Object? value) {
  if (value is! String || value.length > 64) return 'unknown';
  final match = _bridgeVersionPattern.firstMatch(value);
  if (match == null) return 'unknown';
  for (var group = 1; group <= match.groupCount; group++) {
    final component = match.group(group);
    if (component != null && !_isSafeInteger(component)) return 'unknown';
  }
  return value;
}

bool _isSafeInteger(String digits) =>
    digits.length < 16 ||
    (digits.length == 16 && digits.compareTo('9007199254740991') <= 0);

String _singleThreadPolicy(Object? value) {
  final normalized = switch (value) {
    String() => value.trim().toLowerCase(),
    bool() => value.toString(),
    num() when value == 0 => '0',
    num() when value == 1 => '1',
    _ => '',
  };
  return switch (normalized) {
    'true' || '1' || 'yes' || 'on' => 'true',
    'false' || '0' || 'no' || 'off' => 'false',
    _ => 'unset',
  };
}

const _hints = {
  'INSECURE_CONTEXT':
      'Serve over HTTPS, localhost, or 127.0.0.1 so the browser exposes WebGPU.',
  'WEBGPU_API_MISSING':
      'Browser does not expose navigator.gpu; GGUF falls back to WebAssembly CPU.',
  'WEBGPU_ADAPTER_UNAVAILABLE':
      'Browser granted no WebGPU adapter; check GPU drivers/browser settings or expect WebAssembly CPU fallback.',
  'SHADER_F16_UNSUPPORTED':
      'WebGPU adapter lacks shader-f16 required by llama.cpp WebGPU; expect WebAssembly CPU fallback (Linux NVIDIA Chrome needs driver 615.71+).',
  'NOT_CROSS_ORIGIN_ISOLATED':
      'Shared Wasm memory is unavailable; serve COOP same-origin and COEP require-corp headers for threaded inference.',
  'SINGLE_THREAD_OPTED_OUT':
      'Shared Wasm memory is unavailable and single-thread fallback is opted out; serve COOP/COEP headers or clear __llamadartBridgeAllowSingleThreadCore.',
  'BRIDGE_LOAD_ERROR':
      'Bridge bootstrap recorded a load error; inspect browser console and run dart run llamadart:web_setup --check on desktop.',
  'BRIDGE_NOT_LOADED':
      'window.LlamaWebGpuBridge is absent. Collect again after bootstrap settles. '
      'If the app configures bridgeScriptUrl, the bridge can load on demand. '
      'To preload it, run dart run llamadart:web_setup.',
  'BRIDGE_CAPABILITIES_LIMITED':
      'Loaded bridge lacks modern static capability flags; refresh assets with dart run llamadart:web_setup to match the pinned release.',
  'WASM_COMPILE_BLOCKED':
      'The page CSP refused minimal Wasm compilation. Allow Wasm compilation with wasm-unsafe-eval in script-src if appropriate for this app.',
  'WASM_MEMORY64_UNSUPPORTED':
      'The browser did not validate a memory64 module. Use a browser with memory64 or a model that fits the wasm32 core.',
  'WORKER_UNAVAILABLE':
      'This context lacks a Worker constructor. Use a browser context with Web Workers for worker-backed bridge execution.',
  'BLOB_WORKER_CSP_BLOCKED':
      'The page CSP refused the scratch blob worker. This can matter when bridge assets are served from another origin or a direct worker start fails. Serve the bridge assets from the page’s own origin or allow blob: in worker-src.',
  'BLOB_WORKER_BLOCKED':
      'The scratch blob worker failed to start. Check Trusted Types for worker URLs. Same-origin assets may help when only blob worker startup fails.',
  'WEBGPU_FALLBACK_ADAPTER':
      'The browser reported a fallback WebGPU adapter. Check browser hardware acceleration and GPU drivers if inference is slow.',
  'WEBGPU_LIMITS_LOW':
      'The default adapter has a buffer or storage binding limit below 256 MiB. Check the target model on this adapter or try a smaller model.',
  'BRIDGE_VERSION_MISMATCH':
      'The loaded wrapper differs from the default pinned release. Run dart run llamadart:web_setup --check or verify your custom bridge pin.',
  'SINGLE_THREAD_ASSETS_MISSING':
      'Shared memory is unavailable and the threaded core override has no single-thread counterpart. Run dart run llamadart:web_setup or supply the single-thread core URL.',
  'CACHE_STORAGE_UNAVAILABLE':
      'This page does not expose Cache Storage. Check the browser context and site storage settings if models are downloaded again.',
  'OPFS_UNAVAILABLE':
      'OPFS or Web Locks are unavailable. Check the browser context and site storage settings before using OPFS-backed model storage.',
  'STORAGE_QUOTA_LOW':
      'The browser estimates less than 512 MiB of storage headroom. Free site storage before caching large model files.',
  'NO_MODEL_LOADED':
      'Browser setup checks do not instantiate Wasm cores, verify served files, or run inference; validate with the target model separately.',
};
