part of 'web_setup_report.dart';

/// How a static observation affects the indicated runtime's setup.
enum LlamaWebDiagnosticSeverity {
  /// A known runtime prerequisite refuses this setup.
  blocks,

  /// A route or capability has a known limitation.
  degrades,

  /// The effect on this runtime could not be determined.
  unknown,
}

/// A fixed diagnostic and a suggested action for the indicated runtime.
final class LlamaWebDiagnosticIssue {
  const LlamaWebDiagnosticIssue._(
    this.code,
    this.severity,
    this.problem,
    this.fix,
  );

  /// Stable, machine-readable diagnostic code.
  final String code;

  /// How the observed condition affects runtime setup.
  final LlamaWebDiagnosticSeverity severity;

  /// A sanitized description of the observed condition.
  final String problem;

  /// Suggested remediation for this condition.
  final String fix;

  /// An immutable JSON-compatible snapshot.
  Map<String, String> toJson() => Map.unmodifiable({
    'code': code,
    'severity': severity.name,
    'problem': problem,
    'fix': fix,
  });
}

/// Static browser setup observations for one inference runtime.
///
/// A ready status covers the observed prerequisites. Core startup, served
/// assets and model compatibility require separate verification.
final class LlamaWebRuntimeReport {
  LlamaWebRuntimeReport._(
    this.name,
    this.status,
    this.compute,
    this.threading,
    Map<String, String> assets,
    List<LlamaWebDiagnosticIssue> issues,
  ) : assets = Map.unmodifiable(assets),
      issues = List.unmodifiable(issues);

  /// Runtime identifier: `llama_cpp`, `litert_lm`, or `stable_diffusion`.
  final String name;

  /// `ready`, `degraded`, `blocked`, `not_configured`, or `unknown`.
  final String status;

  /// Observed compute route, without loading a model.
  final String compute;

  /// Observed threading prerequisites for this runtime.
  final String threading;

  /// Allowlisted asset and static capability observations.
  final Map<String, String> assets;

  /// Issues specific to this runtime, in display order.
  final List<LlamaWebDiagnosticIssue> issues;

  /// A deeply immutable JSON-compatible snapshot.
  Map<String, Object> toJson() => Map.unmodifiable({
    'name': name,
    'status': status,
    'compute': compute,
    'threading': threading,
    'assets': assets,
    'issues': List.unmodifiable(issues.map((issue) => issue.toJson())),
  });

  List<String> _textLines() {
    final label = switch (name) {
      'llama_cpp' => 'llama.cpp',
      'litert_lm' => 'LiteRT-LM Web',
      _ => 'Web image bridge',
    };
    final badge = switch (status) {
      'ready' => 'OK',
      'not_configured' => 'NOT SET',
      _ => status.toUpperCase(),
    };
    return [
      '$label  $badge  ($compute, $threading)',
      for (final issue in issues) ...[
        '  Problem [${issue.code}]: ${issue.problem}',
        '  Fix: ${issue.fix}',
      ],
    ];
  }
}

/// Static configuration state, before any bridge or engine is created.
enum WebSetupAssetState {
  /// No supported page configuration was observed.
  absent,

  /// The page advertises configuration without a loaded constructor.
  lazy,

  /// A constructor or required property could not be read.
  unread,

  /// The observed configuration cannot supply the required entrypoint.
  invalid,

  /// A supported constructor or entrypoint is exposed.
  present,
}

/// Observations of the LiteRT-LM Engine and Backend enum.
typedef WebSetupLiteRtAssets = ({
  WebSetupAssetState state,
  bool? cpu,
  bool? gpu,
  bool? artisan,
});

/// Observations of the image bridge constructor.
typedef WebSetupImageAssets = ({
  WebSetupAssetState state,
  bool? apiCompatible,
  bool? fullVae,
});

const _imageSetup =
    'Run dart run llamadart:web_setup --image and preload the matching image bridge.';
const _liteRtSetup =
    'Preload Engine and Backend from the same @litert-lm/core module or configure its module URL.';
const _llamaSetup =
    'Run dart run llamadart:web_setup and wait for bridge bootstrap.';
const _gpuSetup =
    'Enable WebGPU in a supported browser and check the GPU drivers.';
const _isolationSetup = 'Serve COOP same-origin and COEP require-corp headers.';
const _blocks = LlamaWebDiagnosticSeverity.blocks;
const _degrades = LlamaWebDiagnosticSeverity.degrades;
const _unknown = LlamaWebDiagnosticSeverity.unknown;

const _liteRtWasmCspIssue = (
  _unknown,
  'CSP refused Wasm compilation. LiteRT-LM initializes Wasm in this page.',
  'Check whether the page policy allows Wasm compilation for LiteRT-LM.',
);

const _runtimeIssues = {
  'INSECURE_CONTEXT': (
    _unknown,
    'This page is not a secure context. The browser can withhold required APIs.',
    'Serve the app over HTTPS or localhost.',
  ),
  'WASM_COMPILE_BLOCKED': (
    _unknown,
    'CSP refused Wasm compilation in the page. A separately served worker can have its own policy.',
    'Check whether the policy on the page or worker allows Wasm compilation.',
  ),
  'BLOB_WORKER_CSP_BLOCKED': (
    _unknown,
    'CSP refused a blob worker. A directly served worker can still load.',
    'Check the worker policy if the app needs a blob wrapper.',
  ),
  'BLOB_WORKER_BLOCKED': (
    _unknown,
    'The scratch blob worker failed. A directly served worker can still load.',
    'Check Trusted Types for worker URLs if the app needs a blob wrapper.',
  ),
  'WEBGPU_FALLBACK_ADAPTER': (
    _degrades,
    'The browser granted a fallback adapter.',
    'Check hardware acceleration if GPU performance is poor.',
  ),
  'WEBGPU_ADAPTER_UNVERIFIED': (
    _unknown,
    'The WebGPU adapter request failed or did not finish.',
    'Retry the report and check WebGPU availability if the request keeps failing.',
  ),
  'WEBGPU_LIMITS_LOW': (
    _unknown,
    'The adapter reports small buffer limits. Model fit depends on the load.',
    'Check the target model on this adapter or try a smaller model.',
  ),
  'BRIDGE_NOT_CONSTRUCTIBLE': (
    _blocks,
    'The preloaded llama.cpp bridge global is not a constructor.',
    _llamaSetup,
  ),
  'BRIDGE_NOT_LOADED': (
    _unknown,
    'The page advertises bridge setup but has no loaded constructor.',
    _llamaSetup,
  ),
  'BRIDGE_LOAD_ERROR': (
    _unknown,
    'Bridge bootstrap recorded a load error.',
    _llamaSetup,
  ),
  'SINGLE_THREAD_OPTED_OUT': (
    _blocks,
    'Shared Wasm memory is unavailable and single-thread fallback is disabled.',
    'Enable shared memory or clear the single-thread opt-out.',
  ),
  'SINGLE_THREAD_ASSETS_MISSING': (
    _blocks,
    'The required single-thread loader URL is absent.',
    _llamaSetup,
  ),
  'SINGLE_THREAD_PREFLIGHT_UNAVAILABLE': (
    _blocks,
    'This bridge does not expose the required single-thread core preflight.',
    _llamaSetup,
  ),
  'SINGLE_THREAD_PREFLIGHT_UNREADABLE': (
    _unknown,
    'The bridge single-thread preflight flag could not be read.',
    'Check that the loaded bridge exposes its static preflight support.',
  ),
  'SINGLE_THREAD_POLICY_UNREADABLE': (
    _unknown,
    'The page single-thread fallback policy could not be read.',
    'Check that __llamadartBridgeAllowSingleThreadCore is readable and configured as intended.',
  ),
  'LLAMA_WORKER_UNAVAILABLE': (
    _unknown,
    'The page does not expose Worker. The default threaded llama.cpp core uses it for pthreads.',
    'Use a browser context that provides the Worker API.',
  ),
  'NOT_CROSS_ORIGIN_ISOLATED': (
    _degrades,
    'The page requires the single-thread fallback.',
    _isolationSetup,
  ),
  'WEBGPU_CPU_FALLBACK': (
    _degrades,
    'WebGPU is unavailable for llama.cpp. Automatic selection can use Wasm CPU.',
    _gpuSetup,
  ),
  'WASM_MEMORY64_UNSUPPORTED': (
    _degrades,
    'The browser could not validate memory64. The Wasm address space is limited to 32 bits.',
    'Use a smaller GGUF or a browser that supports memory64.',
  ),
  'BRIDGE_VERSION_MISMATCH': (
    _unknown,
    'The loaded wrapper differs from the default bridge pin.',
    'Check the intended custom deployment or rerun dart run llamadart:web_setup.',
  ),
  'BRIDGE_VERSION_UNVERIFIED': (
    _unknown,
    'The loaded llama.cpp bridge has no readable release tag.',
    'Check the bridge release or rerun dart run llamadart:web_setup.',
  ),
  'LITERT_LM_ENGINE_INVALID': (
    _blocks,
    'The preloaded LiteRT-LM Engine does not expose a callable create method.',
    _liteRtSetup,
  ),
  'LITERT_LM_MODULE_UNVERIFIED': (
    _unknown,
    'The page configures a module URL. Its Engine and Backend exports have not been inspected.',
    'Collect the report again after the module is preloaded or first used.',
  ),
  'LITERT_LM_BACKEND_ENUM_MISSING': (
    _degrades,
    'Some Backend IDs are unavailable. Explicit CPU or WebGPU media loads can require them.',
    _liteRtSetup,
  ),
  'LITERT_LM_WEBGPU_UNAVAILABLE': (
    _degrades,
    'The browser exposes no usable WebGPU adapter. A compatible bundle can load explicitly on CPU.',
    'Set ComputeDevice.cpu for a CPU-compatible bundle or enable WebGPU.',
  ),
  'LITERT_LM_COMPUTE_UNVERIFIED': (
    _unknown,
    'The browser exposes no usable WebGPU adapter and an explicit CPU route is unverified.',
    _liteRtSetup,
  ),
  'IMAGE_BRIDGE_INVALID': (
    _blocks,
    'The preloaded image bridge global is not a constructor and no module URL is configured.',
    _imageSetup,
  ),
  'IMAGE_BRIDGE_MODULE_UNVERIFIED': (
    _unknown,
    'The page configures an image module URL. Its bridge API has not been inspected.',
    'Collect the report again after the module is preloaded or after first using image generation.',
  ),
  'IMAGE_BRIDGE_API_MISMATCH': (
    _blocks,
    'The image bridge does not advertise the required API version $webGpuImageBridgeApiVersion.',
    _imageSetup,
  ),
  'CROSS_ORIGIN_ISOLATION_REQUIRED': (
    _blocks,
    'The image bridge requires a cross-origin isolated page.',
    _isolationSetup,
  ),
  'WORKER_UNAVAILABLE': (
    _blocks,
    'The image bridge requires Web Workers.',
    'Use a browser context that provides the Worker API.',
  ),
  'OPFS_UNAVAILABLE': (
    _blocks,
    'The image bridge requires OPFS and Web Locks.',
    'Serve the app in a browser context with OPFS and Web Locks enabled.',
  ),
  'IMAGE_WEBGPU_UNAVAILABLE': (
    _blocks,
    'The image bridge requires a WebGPU adapter.',
    _gpuSetup,
  ),
  'SHADER_F16_UNSUPPORTED': (
    _blocks,
    'The image bridge requires an adapter with shader-f16.',
    _gpuSetup,
  ),
  'IMAGE_BRIDGE_FULL_VAE_UNSUPPORTED': (
    _degrades,
    'The image bridge does not advertise full-VAE decoding.',
    'Use TAESD decoding or install assets $webGpuImageFullVaeMinimumTag.',
  ),
};

LlamaWebRuntimeReport _runtime(
  LlamaWebSetupReport report,
  String name,
  WebSetupAssetState state,
  Map<String, String> assets, {
  String compute = 'unknown',
  String threading = 'unknown',
  bool prerequisitesKnown = false,
  List<String> issueCodes = const [],
}) {
  final codes = [
    if (state != WebSetupAssetState.absent && report.secureContext == 'false')
      'INSECURE_CONTEXT',
    ...issueCodes,
  ];
  final issues = codes.map((code) {
    final (
      severity,
      problem,
      fix,
    ) = name == 'litert_lm' && code == 'WASM_COMPILE_BLOCKED'
        ? _liteRtWasmCspIssue
        : _runtimeIssues[code]!;
    return LlamaWebDiagnosticIssue._(code, severity, problem, fix);
  }).toList();
  final status = switch (state) {
    WebSetupAssetState.absent => 'not_configured',
    WebSetupAssetState.lazy || WebSetupAssetState.unread => 'unknown',
    _ when issues.any((issue) => issue.severity == _blocks) => 'blocked',
    _ when !prerequisitesKnown => 'unknown',
    _ when issues.any((issue) => issue.severity == _degrades) => 'degraded',
    _ => 'ready',
  };
  return LlamaWebRuntimeReport._(
    name,
    status,
    status == 'blocked' ? 'unavailable' : compute,
    threading,
    {'configuration': state.name, ...assets},
    issues,
  );
}

String _gpuCompute(LlamaWebSetupReport report, {bool requiresF16 = false}) =>
    switch ((report.webGpuApi, report.adapter, report.shaderF16)) {
      ('missing', _, _) || (_, 'unavailable', _) => 'unavailable',
      (_, 'granted', 'unsupported') when requiresF16 => 'unavailable',
      (_, 'granted', 'unknown') when requiresF16 => 'unknown',
      (_, 'granted', _) =>
        report.fallbackAdapter == 'true' ? 'webgpu_fallback_adapter' : 'webgpu',
      _ => 'unknown',
    };

List<String> _browserIssues(
  LlamaWebSetupReport report,
  String compute, {
  bool workerRelevant = true,
}) => [
  if (report.wasmCompile == 'blocked_csp') 'WASM_COMPILE_BLOCKED',
  if (workerRelevant && report.blobModuleWorker == 'blocked_csp')
    'BLOB_WORKER_CSP_BLOCKED',
  if (workerRelevant && report.blobModuleWorker == 'blocked')
    'BLOB_WORKER_BLOCKED',
  if (report.adapter == 'error') 'WEBGPU_ADAPTER_UNVERIFIED',
  if (compute == 'webgpu_fallback_adapter') 'WEBGPU_FALLBACK_ADAPTER',
  if (compute.startsWith('webgpu') && report.adapterLimitsStatus == 'low')
    'WEBGPU_LIMITS_LOW',
];

LlamaWebRuntimeReport _llamaRuntime(
  LlamaWebSetupReport report,
  WebSetupAssetState state,
  bool? corePreflight,
  bool policyReadable,
) {
  final assets = {
    'loaded_release_tag': report.loadedVersion,
    'expected_release_tag': report.expectedReleaseTag,
  };
  if (state != WebSetupAssetState.present) {
    return _runtime(
      report,
      'llama_cpp',
      state,
      assets,
      issueCodes: [
        if (state == WebSetupAssetState.invalid) 'BRIDGE_NOT_CONSTRUCTIBLE',
        if (state == WebSetupAssetState.lazy) 'BRIDGE_NOT_LOADED',
        if (state != WebSetupAssetState.absent &&
            report.bridgeLoadError == 'present')
          'BRIDGE_LOAD_ERROR',
      ],
    );
  }

  final gpu = _gpuCompute(report, requiresF16: true);
  final compute = gpu == 'unavailable' ? 'wasm_cpu' : gpu;
  final threading = switch (report.expectedThreading) {
    'threaded' => 'threaded',
    'single_thread_fallback' => policyReadable ? 'single_thread' : 'unknown',
    'blocked_by_single_thread_opt_out' => 'unavailable',
    _ => 'unknown',
  };
  final singleThread = threading == 'single_thread';
  final singleThreadAssets =
      report.overrides['__llamadartBridgeCoreModuleUrlSt'] == 'set';
  return _runtime(
    report,
    'llama_cpp',
    state,
    assets,
    compute: compute,
    threading: threading,
    prerequisitesKnown:
        report.wasmCompile == 'allowed' &&
        compute != 'unknown' &&
        threading != 'unknown' &&
        (singleThread
            ? corePreflight == true
            : report.workerApi == 'present' &&
                  report.blobModuleWorker == 'allowed') &&
        report.loadedVersion == report.expectedReleaseTag &&
        report.bridgeLoadError == 'none',
    issueCodes: [
      if (threading == 'unavailable') 'SINGLE_THREAD_OPTED_OUT',
      if (report.expectedThreading == 'single_thread_fallback' &&
          !policyReadable)
        'SINGLE_THREAD_POLICY_UNREADABLE',
      if (singleThread && !singleThreadAssets) 'SINGLE_THREAD_ASSETS_MISSING',
      if (singleThread && corePreflight == false)
        'SINGLE_THREAD_PREFLIGHT_UNAVAILABLE',
      if (singleThread && corePreflight == null)
        'SINGLE_THREAD_PREFLIGHT_UNREADABLE',
      if (singleThread && singleThreadAssets && corePreflight == true)
        'NOT_CROSS_ORIGIN_ISOLATED',
      if (threading == 'threaded' && report.workerApi == 'missing')
        'LLAMA_WORKER_UNAVAILABLE',
      if (compute == 'wasm_cpu') 'WEBGPU_CPU_FALLBACK',
      if (report.wasmMemory64 == 'unsupported') 'WASM_MEMORY64_UNSUPPORTED',
      if (report.loadedVersion == 'unknown')
        'BRIDGE_VERSION_UNVERIFIED'
      else if (report.loadedVersion != report.expectedReleaseTag)
        'BRIDGE_VERSION_MISMATCH',
      if (report.bridgeLoadError == 'present') 'BRIDGE_LOAD_ERROR',
      ..._browserIssues(report, compute),
    ],
  );
}

LlamaWebRuntimeReport _liteRtRuntime(
  LlamaWebSetupReport report,
  WebSetupLiteRtAssets input,
) {
  const name = 'litert_lm';
  const threading = 'not_applicable';
  final assets = {
    'cpu_backend': _booleanText(input.cpu),
    'gpu_backend': _booleanText(input.gpu),
    'gpu_artisan_backend': _booleanText(input.artisan),
  };
  if (input.state != WebSetupAssetState.present) {
    return _runtime(
      report,
      name,
      input.state,
      assets,
      threading: threading,
      issueCodes: [
        if (input.state == WebSetupAssetState.invalid)
          'LITERT_LM_ENGINE_INVALID',
        if (input.state == WebSetupAssetState.lazy)
          'LITERT_LM_MODULE_UNVERIFIED',
      ],
    );
  }

  final gpu = _gpuCompute(report);
  final cpuOnly = gpu == 'unavailable' && input.cpu == true;
  final compute = cpuOnly
      ? 'wasm_cpu'
      : gpu == 'unavailable'
      ? 'unknown'
      : gpu;
  return _runtime(
    report,
    name,
    input.state,
    assets,
    compute: compute,
    threading: threading,
    prerequisitesKnown:
        report.wasmCompile == 'allowed' &&
        compute != 'unknown' &&
        input.cpu != null &&
        input.gpu != null,
    issueCodes: [
      if (input.cpu == false || input.gpu == false)
        'LITERT_LM_BACKEND_ENUM_MISSING',
      if (cpuOnly) 'LITERT_LM_WEBGPU_UNAVAILABLE',
      if (gpu == 'unavailable' && !cpuOnly) 'LITERT_LM_COMPUTE_UNVERIFIED',
      ..._browserIssues(report, compute, workerRelevant: false),
    ],
  );
}

LlamaWebRuntimeReport _imageRuntime(
  LlamaWebSetupReport report,
  WebSetupImageAssets input,
) {
  const name = 'stable_diffusion';
  final assets = {
    'api_compatible': _booleanText(input.apiCompatible),
    'full_vae_decode': _booleanText(input.fullVae),
  };
  final gates = [
    if (report.crossOriginIsolated == 'false')
      'CROSS_ORIGIN_ISOLATION_REQUIRED',
    if (report.workerApi == 'missing') 'WORKER_UNAVAILABLE',
    if (report.storage.opfs == 'unavailable') 'OPFS_UNAVAILABLE',
    if (report.webGpuApi == 'missing' || report.adapter == 'unavailable')
      'IMAGE_WEBGPU_UNAVAILABLE',
    if (report.adapter == 'granted' && report.shaderF16 == 'unsupported')
      'SHADER_F16_UNSUPPORTED',
  ];
  if (input.state != WebSetupAssetState.present) {
    return _runtime(
      report,
      name,
      input.state,
      assets,
      issueCodes: [
        if (input.state == WebSetupAssetState.invalid) 'IMAGE_BRIDGE_INVALID',
        if (input.state == WebSetupAssetState.lazy) ...[
          'IMAGE_BRIDGE_MODULE_UNVERIFIED',
          ...gates,
        ],
      ],
    );
  }

  final gpu = _gpuCompute(report, requiresF16: true);
  final isolated = report.crossOriginIsolated == 'true';
  final worker = report.workerApi == 'present';
  return _runtime(
    report,
    name,
    input.state,
    assets,
    compute: gpu,
    threading: isolated && worker ? 'threaded' : 'unknown',
    prerequisitesKnown:
        report.wasmCompile == 'allowed' &&
        gpu.startsWith('webgpu') &&
        isolated &&
        worker &&
        report.blobModuleWorker == 'allowed' &&
        report.storage.opfs == 'available' &&
        input.apiCompatible == true &&
        input.fullVae != null,
    issueCodes: [
      if (input.apiCompatible == false) 'IMAGE_BRIDGE_API_MISMATCH',
      ...gates,
      if (input.apiCompatible == true && input.fullVae == false)
        'IMAGE_BRIDGE_FULL_VAE_UNSUPPORTED',
      ..._browserIssues(report, gpu),
    ],
  );
}
