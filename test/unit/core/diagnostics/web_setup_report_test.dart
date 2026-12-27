import 'dart:convert';

import 'package:llamadart/src/core/diagnostics/web_setup_report.dart';
import 'package:test/test.dart';

void main() {
  LlamaWebSetupReport report({
    bool? secure = true,
    bool? isolated = true,
    bool? shared = true,
    bool? gpu = true,
    WebSetupAdapter adapter = WebSetupAdapter.granted,
    bool? f16 = true,
    bool bridge = true,
    bool loadError = false,
    Object? bridgeVersion,
    Map<String, Object?> capabilities = const {
      'supportsCorePreflight': true,
      'supportsJsBackedModelStaging': true,
    },
    Map<String, Object?> overrides = const {},
    Map<String, Object?> limits = const {},
    LlamaWebStorageReport storage = const LlamaWebStorageReport(),
  }) => buildWebSetupReport(
    secureContext: secure,
    crossOriginIsolated: isolated,
    sharedWasmMemory: shared,
    webGpuApi: gpu,
    adapter: adapter,
    shaderF16: f16,
    bridgePresent: bridge,
    bridgeLoadErrorPresent: loadError,
    bridgeVersion: bridgeVersion,
    capabilities: capabilities,
    overrides: overrides,
    limits: limits,
    storage: storage,
  );

  test('only observed adapter limits and bridge versions produce hints', () {
    const threshold = 256 * 1024 * 1024;
    final missing = report(limits: {'maxBufferSize': threshold});
    expect(
      missing.toJson()['webgpu'],
      containsPair('limits_status', 'unknown'),
    );
    expect(missing.toText(), isNot(contains('BRIDGE_VERSION_MISMATCH')));
    expect(
      report(bridgeVersion: expectedWebBridgeAssetsTag).toText(),
      isNot(contains('BRIDGE_VERSION_MISMATCH')),
    );

    LlamaWebSetupReport withLimit(int binding) => report(
      bridgeVersion: 'v0.1.96',
      limits: {
        'maxBufferSize': threshold,
        'maxStorageBufferBindingSize': binding,
      },
    );

    final low = withLimit(threshold - 1);
    expect(low.toJson()['webgpu'], containsPair('limits_status', 'low'));
    expect(low.toText(), contains('WEBGPU_LIMITS_LOW:'));
    expect(low.toText(), contains('BRIDGE_VERSION_MISMATCH:'));
    expect(
      withLimit(threshold).toJson()['webgpu'],
      containsPair('limits_status', 'ok'),
    );
  });

  test('a small maxBufferSize alone marks adapter limits low', () {
    const threshold = 256 * 1024 * 1024;
    final smallBuffer = report(
      limits: {
        'maxBufferSize': threshold - 1,
        'maxStorageBufferBindingSize': threshold,
      },
    );
    expect(smallBuffer.adapterLimitsStatus, 'low');
    expect(smallBuffer.toText(), contains('WEBGPU_LIMITS_LOW:'));
  });

  test('text includes all four storage observations', () {
    final result = report(
      storage: const LlamaWebStorageReport(
        cacheStorage: 'present',
        opfs: 'available',
        persistence: 'best_effort',
        quotaHeadroom: 'moderate',
      ),
    );
    expect(
      result.toText().split('\n'),
      contains(
        'Storage: cacheStorage=present; opfs=available; '
        'persistence=best_effort; quotaHeadroom=moderate',
      ),
    );
  });

  test('missing single-thread assets is conditional on the engine route', () {
    const oldOverrides = {'__llamadartBridgeCoreModuleUrl': true};
    for (final (isolated, shared, overrides, expected) in [
      (false, false, oldOverrides, true),
      (true, false, oldOverrides, false),
      (false, true, oldOverrides, false),
      (
        false,
        false,
        {...oldOverrides, '__llamadartBridgeCoreModuleUrlSt': true},
        false,
      ),
      (
        false,
        false,
        {...oldOverrides, webSetupSingleThreadPolicy: false},
        false,
      ),
    ]) {
      expect(
        report(
          isolated: isolated,
          shared: shared,
          overrides: overrides,
        ).toText().contains('SINGLE_THREAD_ASSETS_MISSING:'),
        expected,
      );
    }
  });

  test(
    'schema 1 preserves key order and nullable limits with additive probes',
    () {
      final output = report().toJson();
      const keys = {
        'context': [
          'secure_context',
          'cross_origin_isolated',
          'shared_wasm_memory',
          'wasm_compile',
          'wasm_memory64',
          'worker_api',
          'blob_module_worker',
        ],
        'webgpu': [
          'api',
          'adapter',
          'shader_f16',
          'limits',
          'fallback_adapter',
          'limits_status',
        ],
        'storage': ['cache_storage', 'opfs', 'persistence', 'quota_headroom'],
        'bridge': [
          'expected_release_tag',
          'loaded_version',
          'global',
          'load_error',
          'capabilities',
        ],
        'overrides': [
          '__llamadartBridgeCoreModuleUrl',
          '__llamadartBridgeCoreModuleUrlMem64',
          '__llamadartBridgeCoreModuleUrlSt',
          '__llamadartBridgeCoreModuleUrlMem64St',
          '__llamadartBridgeWasmUrl',
          '__llamadartBridgeWasmUrlMem64',
          '__llamadartBridgeWasmUrlSt',
          '__llamadartBridgeWasmUrlMem64St',
          '__llamadartBridgeWorkerUrl',
          '__llamadartBridgeAllowSingleThreadCore',
        ],
        'fallback_posture': [
          'expected_compute',
          'expected_threading',
          'expected_memory_mode',
        ],
        'observations': [
          'core_preflight',
          'vendored_assets',
          'litert_lm_web',
          'litert_lm_web_assets',
          'image_bridge',
          'model_capabilities',
          'inference',
        ],
      };
      expect(output.keys, [
        'schema_version',
        'scope',
        ...keys.keys,
        'remediation',
        'runtimes',
      ]);
      expect(output['schema_version'], 1);
      expect(output['scope'], 'web_browser_setup');
      for (final entry in keys.entries) {
        expect((output[entry.key] as Map).keys, entry.value);
      }
      final webGpu = output['webgpu'] as Map;
      expect((webGpu['limits'] as Map).entries.map((e) => (e.key, e.value)), [
        ('max_buffer_size', null),
        ('max_storage_buffer_binding_size', null),
        ('max_compute_workgroup_storage_size', null),
        ('max_compute_invocations_per_workgroup', null),
      ]);
      final bridge = output['bridge'] as Map;
      expect(bridge['expected_release_tag'], expectedWebBridgeAssetsTag);
      expect(bridge['loaded_version'], 'unknown');
      expect((bridge['capabilities'] as Map).keys, [
        'supports_core_preflight',
        'supports_js_backed_model_staging',
        'supports_model_cache_query',
        'supports_completion_usage',
        'supports_safari_adaptive_gpu',
        'supports_caller_model_source',
      ]);
      expect(output['observations'], {
        'core_preflight': 'not_checked',
        'vendored_assets': 'not_checked',
        'litert_lm_web': 'not_checked',
        'litert_lm_web_assets': 'static_only',
        'image_bridge': 'static_only',
        'model_capabilities': 'not_checked',
        'inference': 'not_checked',
      });
      expect((output['remediation'] as List).single.keys, ['code', 'hint']);
    },
  );

  test('loaded bridge version stays separate from the expected tag', () {
    for (final (version, loaded) in [
      (expectedWebBridgeAssetsTag, expectedWebBridgeAssetsTag),
      ('v0.1.96', 'v0.1.96'),
      ('v10.0.0', 'v10.0.0'),
      ('b8123', 'b8123'),
      ('b0', 'b0'),
      ('v9007199254740991.0.0', 'v9007199254740991.0.0'),
      ('b9007199254740991', 'b9007199254740991'),
    ]) {
      final setup = report(bridgeVersion: version);
      expect(setup.loadedVersion, loaded);
      expect(setup.expectedReleaseTag, expectedWebBridgeAssetsTag);
      final bridge = setup.toJson()['bridge'] as Map;
      expect(bridge['expected_release_tag'], expectedWebBridgeAssetsTag);
      expect(bridge['loaded_version'], loaded);
      expect(
        setup.toText(),
        contains(
          'Bridge: expected $expectedWebBridgeAssetsTag; loaded $loaded;',
        ),
      );
    }
  });

  test('missing, legacy and malformed bridge versions are unknown', () {
    for (final version in <Object?>[
      null,
      '',
      1.23,
      true,
      'unversioned/local',
      '1.2.3',
      'v0.1',
      'v1.2.3.1',
      'v1.2.3-2',
      'v01.2.3',
      'v1.02.3',
      'b0123',
      'b',
      'V1.2.3',
      ' v1.2.3',
      'v1.2.3\n',
      'v9007199254740992.0.0',
      'v0.0.${'1' * 17}',
      'b${'9' * 16}',
      'v0.1.${'1' * 200}',
    ]) {
      final setup = report(bridgeVersion: version);
      expect(setup.loadedVersion, 'unknown', reason: '$version');
      expect(
        setup.toJson()['bridge'],
        containsPair('loaded_version', 'unknown'),
      );
      expect(setup.toText(), contains('loaded unknown;'));
    }
  });

  test('secret-bearing bridge versions are never echoed', () {
    const canary = 'CANARY_SECRET';
    for (final version in [
      'v1.2.3?token=$canary',
      'https://private.example/$canary/v1.2.3',
      'v1.2.3 Bearer $canary',
      'b8123#$canary',
    ]) {
      final setup = report(bridgeVersion: version);
      expect(setup.loadedVersion, 'unknown');
      expect(jsonEncode(setup.toJson()), isNot(contains(canary)));
      expect(setup.toText(), isNot(contains(canary)));
    }
  });

  test('report fields and all JSON collections are deeply immutable', () {
    void check(Object? value) {
      switch (value) {
        case Map():
          expect(() => value.clear(), throwsUnsupportedError);
          value.values.forEach(check);
        case List():
          expect(() => value.clear(), throwsUnsupportedError);
          value.forEach(check);
      }
    }

    final overrides = <String, Object?>{'__llamadartBridgeWorkerUrl': true};
    final capabilities = <String, Object?>{'supportsCorePreflight': true};
    final setup = report(overrides: overrides, capabilities: capabilities);
    overrides.clear();
    capabilities.clear();
    expect(setup.overrides['__llamadartBridgeWorkerUrl'], 'set');
    expect(setup.bridgeCapabilities['supports_core_preflight'], 'true');
    check(setup.overrides);
    check(setup.bridgeCapabilities);
    check(setup.remediation);
    check(setup.adapterLimits.toJson());
    check(setup.toJson());
  });

  test('compute posture depends on context, adapter and shader-f16', () {
    expect(report().expectedCompute, 'webgpu');
    for (final setup in [
      report(secure: false),
      report(gpu: false, adapter: WebSetupAdapter.notChecked),
      report(adapter: WebSetupAdapter.unavailable),
      report(adapter: WebSetupAdapter.error),
      report(f16: false),
    ]) {
      expect(setup.expectedCompute, 'wasm_cpu_fallback');
    }
    expect(report(f16: null).expectedCompute, 'unknown');
    expect(report(secure: null).expectedCompute, 'unknown');
  });

  test('threading posture mirrors non-isolated shared-memory fallback', () {
    const policy = '__llamadartBridgeAllowSingleThreadCore';
    expect(report().expectedThreading, 'threaded');
    expect(report(isolated: false).expectedThreading, 'threaded');
    expect(report(shared: false).expectedThreading, 'unknown');
    expect(report(isolated: null, shared: false).expectedThreading, 'unknown');
    expect(report(isolated: false, shared: null).expectedThreading, 'unknown');
    expect(
      report(isolated: false, shared: false).expectedThreading,
      'single_thread_fallback',
    );
    for (final value in [true, 'true', 1, 'yes', ' On ']) {
      expect(
        report(
          isolated: false,
          shared: false,
          overrides: {policy: value},
        ).expectedThreading,
        'single_thread_fallback',
      );
    }
    for (final value in [false, 'false', 0, 'no', ' OFF ']) {
      final setup = report(
        isolated: false,
        shared: false,
        overrides: {policy: value},
      );
      expect(setup.expectedThreading, 'blocked_by_single_thread_opt_out');
      expect(setup.remediation.first['code'], 'SINGLE_THREAD_OPTED_OUT');
    }
  });

  test('bridge and fallback hints are fixed and ordered', () {
    List<String?> codes(LlamaWebSetupReport setup) =>
        setup.remediation.map((entry) => entry['code']).toList();

    expect(
      codes(
        report(
          secure: false,
          gpu: false,
          adapter: WebSetupAdapter.notChecked,
          isolated: false,
          shared: false,
          bridge: false,
          loadError: true,
        ),
      ),
      [
        'INSECURE_CONTEXT',
        'WEBGPU_API_MISSING',
        'NOT_CROSS_ORIGIN_ISOLATED',
        'BRIDGE_LOAD_ERROR',
        'BRIDGE_NOT_LOADED',
        'NO_MODEL_LOADED',
      ],
    );
    expect(codes(report(adapter: WebSetupAdapter.error)), [
      'WEBGPU_ADAPTER_UNAVAILABLE',
      'NO_MODEL_LOADED',
    ]);
    expect(codes(report(f16: false, capabilities: {})), [
      'SHADER_F16_UNSUPPORTED',
      'BRIDGE_CAPABILITIES_LIMITED',
      'NO_MODEL_LOADED',
    ]);
  });

  test('adapter limits only retain bounded nonnegative integers', () {
    const key = 'maxBufferSize';
    for (final value in [
      -1,
      2.5,
      double.nan,
      double.infinity,
      9007199254740994,
      '42',
    ]) {
      final setup = report(limits: {key: value});
      expect(setup.adapterLimits.maxBufferSize, isNull);
      expect(setup.toText(), contains('maxBufferSize=unknown'));
    }
    for (final value in [0, 42, 9007199254740992]) {
      final setup = report(limits: {key: value});
      expect(setup.adapterLimits.maxBufferSize, value);
      expect(setup.toText(), contains('maxBufferSize=$value'));
    }
  });

  test(
    'allowlisted presence never discloses values or selects memory mode',
    () {
      const memory = '__llamadartBridgeCoreModuleUrlMem64';
      const canary = 'SECRET_CANARY';
      final setup = report(
        capabilities: {'supportsCorePreflight': 'Bearer $canary\n'},
        overrides: {
          memory: 'https://cdn.example/core.wasm?token=$canary',
          '__llamadartBridgeAllowSingleThreadCore': '/private/$canary',
          canary: 'Bearer $canary',
        },
        limits: {'maxBufferSize': 'Bearer $canary'},
      );
      expect(setup.overrides[memory], 'set');
      expect(setup.bridgeCapabilities['supports_core_preflight'], 'unknown');
      expect(
        (setup.toJson()['fallback_posture'] as Map)['expected_memory_mode'],
        'unknown',
      );
      expect(
        (report().toJson()['fallback_posture'] as Map)['expected_memory_mode'],
        'unknown',
      );
      for (final output in [jsonEncode(setup.toJson()), setup.toText()]) {
        expect(output, isNot(contains(canary)));
      }
    },
  );
}
