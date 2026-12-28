import 'package:llamadart/src/core/diagnostics/web_setup_report.dart';
import 'package:test/test.dart';

void main() {
  _statusCases();
  test('the constructed runtime list cannot be replaced', () {
    final report = _report();
    final dynamic snapshot = report;
    expect(
      () => snapshot.runtimes = <LlamaWebRuntimeReport>[],
      throwsA(isA<NoSuchMethodError>()),
    );
    expect(report.runtimes.map((runtime) => runtime.name), [
      _llama,
      _lite,
      _image,
    ]);
  });

  test('Wasm CSP advice reflects where each runtime compiles', () {
    final report = _report(compile: 'blocked_csp');
    for (final runtime in report.runtimes) {
      expect(runtime.status, 'unknown');
      final issue = runtime.issues.singleWhere(
        (issue) => issue.code == 'WASM_COMPILE_BLOCKED',
      );
      expect(issue.severity, _unknown);
      if (runtime.name == _lite) {
        expect(
          issue.problem,
          contains('LiteRT-LM initializes Wasm in this page'),
        );
        expect(issue.fix, contains('page'));
        expect(issue.fix, isNot(contains('worker')));
      } else {
        expect(issue.problem, contains('separately served worker'));
      }
    }
  });

  test('lazy image bridge lists known gates and when to collect again', () {
    final image = _runtime(
      _report(imageState: _lazy, isolated: false, opfs: 'unavailable'),
      _image,
    );
    expect(image.status, 'unknown');
    expect(image.issues.map((issue) => issue.code), [
      'IMAGE_BRIDGE_MODULE_UNVERIFIED',
      'CROSS_ORIGIN_ISOLATION_REQUIRED',
      'OPFS_UNAVAILABLE',
    ]);
    expect(
      image.issues.first.fix,
      allOf(
        contains('module is preloaded'),
        contains('first using image generation'),
      ),
    );
  });

  test(
    'insecure origins put HTTPS or localhost first for configured runtimes',
    () {
      final report = _report(secure: false, isolated: false, gpu: false);
      for (final runtime in report.runtimes) {
        expect(runtime.issues.first.code, 'INSECURE_CONTEXT');
        expect(
          runtime.issues.first.fix,
          'Serve the app over HTTPS or localhost.',
        );
      }
      final absent = _runtime(
        _report(secure: false, liteState: WebSetupAssetState.absent),
        _lite,
      );
      expect(absent.status, 'not_configured');
      expect(absent.issues, isEmpty);
    },
  );

  test(
    'schema 1 includes separate runtime statuses and keeps fallback posture',
    () {
      final report = buildWebSetupReport(
        secureContext: true,
        crossOriginIsolated: true,
        sharedWasmMemory: true,
        webGpuApi: true,
        adapter: WebSetupAdapter.granted,
        shaderF16: true,
        bridgePresent: true,
        bridgeLoadErrorPresent: false,
        bridgeVersion: expectedWebBridgeAssetsTag,
        capabilities: const {
          'supportsCorePreflight': true,
          'supportsJsBackedModelStaging': true,
        },
        overrides: const {},
        limits: const {},
        wasmCompile: 'allowed',
        wasmMemory64: 'supported',
        workerApi: 'present',
        blobModuleWorker: 'allowed',
      );
      final json = report.toJson();
      expect(json['schema_version'], 1);
      expect(json['fallback_posture'], {
        'expected_compute': 'webgpu',
        'expected_threading': 'threaded',
        'expected_memory_mode': 'unknown',
      });
      expect(json['runtimes'], [
        containsPair('status', 'ready'),
        containsPair('status', 'not_configured'),
        containsPair('status', 'not_configured'),
      ]);
      expect(
        report.toText(),
        contains('core, served files and models not verified'),
      );
    },
  );

  test(
    'runtime values are deeply immutable and text shows problem and fix',
    () {
      final report = _report(isolated: false);
      final image = _runtime(report, _image);
      expect(
        report.toText(),
        allOf(
          contains('Web image bridge  BLOCKED'),
          contains('Problem [CROSS_ORIGIN_ISOLATION_REQUIRED]'),
          contains(
            'Fix: Serve COOP same-origin and COEP require-corp headers.',
          ),
        ),
      );
      expect(() => report.runtimes.clear(), throwsUnsupportedError);
      expect(() => image.assets.clear(), throwsUnsupportedError);
      expect(() => image.issues.clear(), throwsUnsupportedError);
      final json = image.toJson();
      expect(() => (json['assets'] as Map).clear(), throwsUnsupportedError);
      expect(() => (json['issues'] as List).clear(), throwsUnsupportedError);
      expect(
        () => ((json['issues'] as List).first as Map).clear(),
        throwsUnsupportedError,
      );
    },
  );
}

typedef _Case = ({
  String label,
  LlamaWebSetupReport Function() report,
  String name,
  String status,
  String? compute,
  String? issue,
  LlamaWebDiagnosticSeverity? severity,
});

_Case _case(
  String label,
  LlamaWebSetupReport Function() report,
  String name,
  String status, {
  String? compute,
  String? issue,
  LlamaWebDiagnosticSeverity? severity,
}) => (
  label: label,
  report: report,
  name: name,
  status: status,
  compute: compute,
  issue: issue,
  severity: severity,
);

const _llama = 'llama_cpp';
const _lite = 'litert_lm';
const _image = 'stable_diffusion';
const _blocks = LlamaWebDiagnosticSeverity.blocks;
const _degrades = LlamaWebDiagnosticSeverity.degrades;
const _unknown = LlamaWebDiagnosticSeverity.unknown;
const _present = WebSetupAssetState.present;
const _lazy = WebSetupAssetState.lazy;
const _unread = WebSetupAssetState.unread;
const _invalid = WebSetupAssetState.invalid;

LlamaWebSetupReport _report({
  bool secure = true,
  bool? isolated = true,
  bool? shared = true,
  bool? gpu = true,
  WebSetupAdapter adapter = WebSetupAdapter.granted,
  bool? f16 = true,
  String compile = 'allowed',
  String memory64 = 'supported',
  String worker = 'present',
  String blob = 'allowed',
  String opfs = 'available',
  String version = expectedWebBridgeAssetsTag,
  bool? preflight = true,
  bool policyReadable = true,
  bool loadError = false,
  bool? fallbackAdapter,
  int? adapterLimit,
  Map<String, Object?> overrides = const {},
  WebSetupAssetState llamaState = _present,
  WebSetupAssetState liteState = _present,
  WebSetupAssetState imageState = _present,
  bool? cpu = true,
  bool? mediaGpu = true,
  bool? apiCompatible = true,
  bool? fullVae = true,
}) => buildWebSetupReport(
  secureContext: secure,
  crossOriginIsolated: isolated,
  sharedWasmMemory: shared,
  webGpuApi: gpu,
  adapter: adapter,
  shaderF16: f16,
  bridgePresent: llamaState == _present,
  bridgeVersion: version,
  bridgeLoadErrorPresent: loadError,
  capabilities: const {},
  overrides: overrides,
  limits: adapterLimit == null
      ? const {}
      : {
          'maxBufferSize': adapterLimit,
          'maxStorageBufferBindingSize': adapterLimit,
        },
  wasmCompile: compile,
  wasmMemory64: memory64,
  workerApi: worker,
  blobModuleWorker: blob,
  fallbackAdapter: fallbackAdapter,
  storage: LlamaWebStorageReport(opfs: opfs),
  llamaAssets: llamaState,
  llamaCorePreflight: preflight,
  singleThreadPolicyReadable: policyReadable,
  litertLmAssets: (state: liteState, cpu: cpu, gpu: mediaGpu, artisan: null),
  imageAssets: (
    state: imageState,
    apiCompatible: apiCompatible,
    fullVae: fullVae,
  ),
);

LlamaWebRuntimeReport _runtime(LlamaWebSetupReport report, String name) =>
    report.runtimes.singleWhere((runtime) => runtime.name == name);

void _statusCases() {
  const st = {'__llamadartBridgeCoreModuleUrlSt': true};
  for (final c in [
    _case('compatible llama.cpp', _report, _llama, 'ready'),
    _case(
      'lazy llama.cpp is unverified',
      () => _report(llamaState: _lazy),
      _llama,
      'unknown',
      issue: 'BRIDGE_NOT_LOADED',
      severity: _unknown,
    ),
    _case(
      'unread llama.cpp constructor stays unknown',
      () => _report(llamaState: _unread),
      _llama,
      'unknown',
    ),
    _case(
      'invalid llama.cpp constructor cannot load',
      () => _report(llamaState: _invalid),
      _llama,
      'blocked',
      issue: 'BRIDGE_NOT_CONSTRUCTIBLE',
      severity: _blocks,
    ),
    _case(
      'llama.cpp single-thread opt-out refuses a nonisolated page',
      () => _report(
        isolated: false,
        shared: false,
        overrides: {webSetupSingleThreadPolicy: false},
      ),
      _llama,
      'blocked',
      issue: 'SINGLE_THREAD_OPTED_OUT',
      severity: _blocks,
    ),
    _case(
      'llama.cpp single-thread route requires its loader URL',
      () => _report(isolated: false, shared: false),
      _llama,
      'blocked',
      issue: 'SINGLE_THREAD_ASSETS_MISSING',
      severity: _blocks,
    ),
    _case(
      'llama.cpp single-thread route requires preflight support',
      () => _report(
        isolated: false,
        shared: false,
        preflight: false,
        overrides: st,
      ),
      _llama,
      'blocked',
      issue: 'SINGLE_THREAD_PREFLIGHT_UNAVAILABLE',
      severity: _blocks,
    ),
    _case(
      'unread single-thread preflight stays unknown',
      () => _report(
        isolated: false,
        shared: false,
        preflight: null,
        overrides: st,
      ),
      _llama,
      'unknown',
      issue: 'SINGLE_THREAD_PREFLIGHT_UNREADABLE',
      severity: _unknown,
    ),
    _case(
      'unread single-thread policy stays unknown',
      () => _report(
        isolated: false,
        shared: false,
        policyReadable: false,
        overrides: st,
      ),
      _llama,
      'unknown',
      issue: 'SINGLE_THREAD_POLICY_UNREADABLE',
      severity: _unknown,
    ),
    _case(
      'llama.cpp supports a configured single-thread fallback',
      () => _report(isolated: false, shared: false, overrides: st),
      _llama,
      'degraded',
      issue: 'NOT_CROSS_ORIGIN_ISOLATED',
      severity: _degrades,
    ),
    _case(
      'llama.cpp can fall back to CPU without shader-f16',
      () => _report(f16: false),
      _llama,
      'degraded',
      compute: 'wasm_cpu',
      issue: 'WEBGPU_CPU_FALLBACK',
      severity: _degrades,
    ),
    _case(
      'llama.cpp adapter errors are indeterminate',
      () => _report(adapter: WebSetupAdapter.error),
      _llama,
      'unknown',
      compute: 'unknown',
      issue: 'WEBGPU_ADAPTER_UNVERIFIED',
      severity: _unknown,
    ),
    _case(
      'a llama.cpp wrapper without version metadata has unknown setup',
      () => _report(version: 'unknown'),
      _llama,
      'unknown',
      issue: 'BRIDGE_VERSION_UNVERIFIED',
      severity: _unknown,
    ),
    _case(
      'a mismatched llama.cpp wrapper has unknown setup',
      () => _report(version: 'v0.1.95'),
      _llama,
      'unknown',
      issue: 'BRIDGE_VERSION_MISMATCH',
      severity: _unknown,
    ),
    _case(
      'a stale llama.cpp bootstrap error leaves its setup unknown',
      () => _report(loadError: true),
      _llama,
      'unknown',
      issue: 'BRIDGE_LOAD_ERROR',
      severity: _unknown,
    ),
    _case(
      'llama.cpp memory64 absence leaves a smaller address space',
      () => _report(memory64: 'unsupported'),
      _llama,
      'degraded',
      issue: 'WASM_MEMORY64_UNSUPPORTED',
      severity: _degrades,
    ),
    _case(
      'llama.cpp with unread threading remains unknown',
      () => _report(isolated: null, shared: null),
      _llama,
      'unknown',
    ),
    _case(
      'llama.cpp threaded setup needs a Worker observation',
      () => _report(worker: 'unknown'),
      _llama,
      'unknown',
    ),
    _case(
      'llama.cpp threaded setup explains the missing Worker API',
      () => _report(worker: 'missing'),
      _llama,
      'unknown',
      issue: 'LLAMA_WORKER_UNAVAILABLE',
      severity: _unknown,
    ),
    _case(
      'llama.cpp blob refusal leaves the configured route unverified',
      () => _report(blob: 'blocked'),
      _llama,
      'unknown',
      issue: 'BLOB_WORKER_BLOCKED',
      severity: _unknown,
    ),
    _case(
      'llama.cpp Wasm refusal does not prove worker refusal',
      () => _report(compile: 'blocked_csp'),
      _llama,
      'unknown',
      issue: 'WASM_COMPILE_BLOCKED',
      severity: _unknown,
    ),
    _case(
      'LiteRT-LM readiness does not require shader-f16',
      () => _report(f16: false),
      _lite,
      'ready',
      compute: 'webgpu',
    ),
    _case(
      'lazy LiteRT-LM does not claim readiness',
      () => _report(liteState: _lazy),
      _lite,
      'unknown',
      issue: 'LITERT_LM_MODULE_UNVERIFIED',
      severity: _unknown,
    ),
    _case(
      'invalid LiteRT-LM create cannot load',
      () => _report(liteState: _invalid),
      _lite,
      'blocked',
      issue: 'LITERT_LM_ENGINE_INVALID',
      severity: _blocks,
    ),
    _case(
      'LiteRT-LM still has its default GPU path without enums',
      () => _report(cpu: false, mediaGpu: false),
      _lite,
      'degraded',
      compute: 'webgpu',
      issue: 'LITERT_LM_BACKEND_ENUM_MISSING',
      severity: _degrades,
    ),
    _case(
      'LiteRT-LM media needs Backend.GPU even when CPU is available',
      () => _report(mediaGpu: false),
      _lite,
      'degraded',
      issue: 'LITERT_LM_BACKEND_ENUM_MISSING',
      severity: _degrades,
    ),
    _case(
      'LiteRT-LM without an adapter needs an explicit CPU choice',
      () => _report(gpu: false),
      _lite,
      'degraded',
      compute: 'wasm_cpu',
      issue: 'LITERT_LM_WEBGPU_UNAVAILABLE',
      severity: _degrades,
    ),
    _case(
      'LiteRT-LM with no adapter and no CPU enum has no verified route',
      () => _report(gpu: false, cpu: false),
      _lite,
      'unknown',
      compute: 'unknown',
      issue: 'LITERT_LM_COMPUTE_UNVERIFIED',
      severity: _unknown,
    ),
    _case(
      'LiteRT-LM with an unread enum stays unknown',
      () => _report(cpu: null),
      _lite,
      'unknown',
    ),
    _case(
      'LiteRT-LM with GPU but no CPU ID has a limited setup',
      () => _report(cpu: false),
      _lite,
      'degraded',
      issue: 'LITERT_LM_BACKEND_ENUM_MISSING',
      severity: _degrades,
    ),
    _case(
      'LiteRT-LM with an unread media GPU ID stays unknown',
      () => _report(mediaGpu: null),
      _lite,
      'unknown',
    ),
    _case(
      'LiteRT-LM cannot infer CPU selection from an adapter timeout',
      () => _report(adapter: WebSetupAdapter.error),
      _lite,
      'unknown',
      compute: 'unknown',
      issue: 'WEBGPU_ADAPTER_UNVERIFIED',
      severity: _unknown,
    ),
    _case(
      'LiteRT-LM probe results do not rely on the blob worker check',
      () => _report(blob: 'blocked'),
      _lite,
      'ready',
    ),
    _case(
      'LiteRT-LM with indeterminate Wasm compile stays unknown',
      () => _report(compile: 'unknown'),
      _lite,
      'unknown',
    ),
    _case(
      'compatible image bridge',
      _report,
      _image,
      'ready',
      compute: 'webgpu',
    ),
    _case(
      'lazy image bridge stays unknown even with a known environmental gate',
      () => _report(imageState: _lazy, isolated: false),
      _image,
      'unknown',
      issue: 'IMAGE_BRIDGE_MODULE_UNVERIFIED',
      severity: _unknown,
    ),
    _case(
      'invalid image bridge with no module URL cannot load',
      () => _report(imageState: _invalid),
      _image,
      'blocked',
      issue: 'IMAGE_BRIDGE_INVALID',
      severity: _blocks,
    ),
    _case(
      'image bridge rejects incompatible static API',
      () => _report(apiCompatible: false),
      _image,
      'blocked',
      issue: 'IMAGE_BRIDGE_API_MISMATCH',
      severity: _blocks,
    ),
    _case(
      'image bridge refuses nonisolated pages',
      () => _report(isolated: false),
      _image,
      'blocked',
      issue: 'CROSS_ORIGIN_ISOLATION_REQUIRED',
      severity: _blocks,
    ),
    _case(
      'image bridge requires Worker',
      () => _report(worker: 'missing'),
      _image,
      'blocked',
      issue: 'WORKER_UNAVAILABLE',
      severity: _blocks,
    ),
    _case(
      'image bridge requires OPFS and Web Locks',
      () => _report(opfs: 'unavailable'),
      _image,
      'blocked',
      issue: 'OPFS_UNAVAILABLE',
      severity: _blocks,
    ),
    _case(
      'image bridge requires an exposed WebGPU API',
      () => _report(gpu: false, adapter: WebSetupAdapter.notChecked),
      _image,
      'blocked',
      issue: 'IMAGE_WEBGPU_UNAVAILABLE',
      severity: _blocks,
    ),
    _case(
      'image bridge rejects a resolved null adapter',
      () => _report(adapter: WebSetupAdapter.unavailable),
      _image,
      'blocked',
      issue: 'IMAGE_WEBGPU_UNAVAILABLE',
      severity: _blocks,
    ),
    _case(
      'image bridge requires shader-f16',
      () => _report(f16: false),
      _image,
      'blocked',
      issue: 'SHADER_F16_UNSUPPORTED',
      severity: _blocks,
    ),
    _case(
      'image bridge can decode TAESD without full VAE',
      () => _report(fullVae: false),
      _image,
      'degraded',
      issue: 'IMAGE_BRIDGE_FULL_VAE_UNSUPPORTED',
      severity: _degrades,
    ),
    _case(
      'image bridge reports a fallback adapter as a limitation',
      () => _report(fallbackAdapter: true),
      _image,
      'degraded',
      compute: 'webgpu_fallback_adapter',
      issue: 'WEBGPU_FALLBACK_ADAPTER',
      severity: _degrades,
    ),
    _case(
      'image bridge can still use a directly served worker under blob CSP',
      () => _report(blob: 'blocked_csp'),
      _image,
      'unknown',
      issue: 'BLOB_WORKER_CSP_BLOCKED',
      severity: _unknown,
    ),
    _case(
      'image bridge low limits do not prove a load failure',
      () => _report(adapterLimit: 128 * 1024 * 1024),
      _image,
      'ready',
      issue: 'WEBGPU_LIMITS_LOW',
      severity: _unknown,
    ),
    _case(
      'image bridge adapter timeout is indeterminate',
      () => _report(adapter: WebSetupAdapter.error),
      _image,
      'unknown',
      issue: 'WEBGPU_ADAPTER_UNVERIFIED',
      severity: _unknown,
    ),
    _case(
      'image bridge unknown OPFS is indeterminate',
      () => _report(opfs: 'unknown'),
      _image,
      'unknown',
    ),
    _case(
      'image bridge unknown static API is indeterminate',
      () => _report(apiCompatible: null),
      _image,
      'unknown',
    ),
    _case(
      'image bridge unknown isolation is indeterminate',
      () => _report(isolated: null),
      _image,
      'unknown',
    ),
    _case(
      'image bridge unknown Worker is indeterminate',
      () => _report(worker: 'unknown'),
      _image,
      'unknown',
    ),
    _case(
      'image bridge unknown feature set is indeterminate',
      () => _report(f16: null),
      _image,
      'unknown',
    ),
    _case(
      'image bridge unknown full VAE flag is indeterminate',
      () => _report(fullVae: null),
      _image,
      'unknown',
    ),
    _case(
      'image bridge page Wasm CSP does not prove worker CSP',
      () => _report(compile: 'blocked_csp'),
      _image,
      'unknown',
      issue: 'WASM_COMPILE_BLOCKED',
      severity: _unknown,
    ),
  ]) {
    test(c.label, () {
      final runtime = _runtime(c.report(), c.name);
      expect(runtime.status, c.status);
      if (c.status == 'blocked') expect(runtime.compute, 'unavailable');
      if (c.compute != null) expect(runtime.compute, c.compute);
      if (c.issue != null) {
        final issue = runtime.issues.singleWhere(
          (issue) => issue.code == c.issue,
        );
        expect(issue.severity, c.severity);
        expect(issue.problem, isNotEmpty);
        expect(issue.fix, isNotEmpty);
      }
    });
  }
}
