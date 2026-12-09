import '../exceptions.dart';
import 'runtime_setup_report.dart';
import 'web_setup_report_stub.dart'
    if (dart.library.js_interop) '../../platform/web/web_setup_report_web.dart'
    as platform;

/// The bridge assets tag this package expects when vendoring default assets.
const String expectedWebBridgeAssetsTag = 'v0.1.101';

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
    required this.expectedReleaseTag,
    required this.loadedVersion,
    required this.bridgeGlobal,
    required this.bridgeLoadError,
    required Map<String, String> bridgeCapabilities,
    required Map<String, String> overrides,
    required this.expectedCompute,
    required this.expectedThreading,
  }) : bridgeCapabilities = Map.unmodifiable(bridgeCapabilities),
       overrides = Map.unmodifiable(overrides);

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
    }),
    'webgpu': Map.unmodifiable({
      'api': webGpuApi,
      'adapter': adapter,
      'shader_f16': shaderF16,
      'limits': adapterLimits.toJson(),
    }),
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
      'model_capabilities': 'not_checked',
      'inference': 'not_checked',
    },
    'remediation': remediation,
  });

  /// Human-readable output using only the report's sanitized fields.
  String toText() {
    final overridesSet = overrides.entries
        .where((entry) => entry.value == 'set')
        .map((entry) => entry.key)
        .join(', ');
    final caps = bridgeCapabilities;
    return [
      'llamadart web setup report (schema $schemaVersion; core/model not verified)',
      'Context: secure=$secureContext; crossOriginIsolated=$crossOriginIsolated; '
          'sharedWasmMemory=$sharedWasmMemory',
      'WebGPU: api=$webGpuApi; adapter=$adapter; shader-f16=$shaderF16',
      'Limits: maxBufferSize=${adapterLimits.maxBufferSize ?? 'unknown'}; '
          'maxStorageBufferBindingSize=${adapterLimits.maxStorageBufferBindingSize ?? 'unknown'}; '
          'maxComputeWorkgroupStorageSize=${adapterLimits.maxComputeWorkgroupStorageSize ?? 'unknown'}; '
          'maxComputeInvocationsPerWorkgroup=${adapterLimits.maxComputeInvocationsPerWorkgroup ?? 'unknown'}',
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
      'Unchecked: core preflight, vendored assets, LiteRT-LM Web, model capabilities, inference',
      for (final entry in remediation) '${entry['code']}: ${entry['hint']}',
    ].join('\n');
  }
}

/// Collects browser and static WebGPU bridge readiness without loading a model.
///
/// The probe requests an adapter with a short timeout and attempts to post a
/// scratch shared WebAssembly.Memory. It makes no network requests, starts no
/// workers and initializes no bridge or Wasm core. Throws
/// [LlamaUnsupportedException] outside browser Web builds.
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
    },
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
  'NO_MODEL_LOADED':
      'Browser setup checks do not instantiate Wasm cores, verify served files, or run inference; validate with the target model separately.',
};
