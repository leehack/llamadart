@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/src/core/diagnostics/web_setup_report.dart';
import 'package:llamadart/src/core/image/image_generation_web_policy.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../../support/fake_navigator_gpu.dart';

void main() {
  for (final key in [
    '__llamadartBridgeWasmUrl',
    '__llamadartBridgeModuleUrl',
  ]) {
    test('llama.cpp recognizes lazy setup from $key alone', () async {
      var reads = 0;
      JSString forbiddenUrl() {
        reads++;
        throw StateError('private bridge URL');
      }

      _define(globalContext, key, null, getter: forbiddenUrl.toJS);
      final report = await collectLlamaWebSetupReport();
      final llama = report.runtimes.first;
      expect(llama.assets['configuration'], 'lazy');
      expect(llama.status, 'unknown');
      expect(
        llama.issues.map((issue) => issue.code),
        contains('BRIDGE_NOT_LOADED'),
      );
      expect(reads, 0);
    });
  }

  for (final flag in [webSetupSingleThreadPolicy, 'supportsCorePreflight']) {
    test(
      'llama.cpp explains unreadable $flag without inferring failure',
      () async {
        _define(globalContext, 'crossOriginIsolated', false.toJS);
        final wasm = globalContext['WebAssembly'] as JSObject;
        _define(wasm, 'Memory', null);
        addTearDown(fakeNavigatorGpu(FakeWebGpu.missing));
        _define(
          globalContext,
          '__llamadartBridgeCoreModuleUrlSt',
          'unused'.toJS,
        );
        final bridge = (() {}).toJS
          ..['version'] = expectedWebBridgeAssetsTag.toJS
          ..['supportsCorePreflight'] = true.toJS;
        _define(globalContext, 'LlamaWebGpuBridge', bridge);
        var reads = 0;
        JSAny unreadable() {
          reads++;
          throw StateError('private setup property');
        }

        final policy = flag == webSetupSingleThreadPolicy;
        _define(
          policy ? globalContext : bridge,
          flag,
          null,
          getter: unreadable.toJS,
        );
        final report = await collectLlamaWebSetupReport();
        final llama = report.runtimes.first;
        expect(report.expectedThreading, 'single_thread_fallback');
        expect(llama.status, 'unknown');
        expect(llama.threading, policy ? 'unknown' : 'single_thread');
        expect(
          llama.issues.map((issue) => issue.code),
          contains(
            policy
                ? 'SINGLE_THREAD_POLICY_UNREADABLE'
                : 'SINGLE_THREAD_PREFLIGHT_UNREADABLE',
          ),
        );
        expect(reads, 1);
        expect(
          jsonEncode(report.toJson()),
          isNot(contains('private setup property')),
        );
      },
    );
  }

  test('reports lazy runtime settings without reading URL getters', () async {
    var reads = 0;
    JSString privateUrl() {
      reads++;
      return 'PRIVATE_MODULE_URL'.toJS;
    }

    for (final key in [
      '__llamadartLiteRtLmModuleUrl',
      '__llamadartImageBridgeModuleUrl',
      '__llamadartImageBridgeWorkerUrl',
      '__llamadartImageBridgeCoreModuleUrl',
      '__llamadartImageBridgeWasmUrl',
    ]) {
      _define(globalContext, key, null, getter: privateUrl.toJS);
    }
    final output = (await collectLlamaWebSetupReport()).toJson();
    expect(output['runtimes'], [
      containsPair('name', 'llama_cpp'),
      allOf(
        containsPair('name', 'litert_lm'),
        containsPair('status', 'unknown'),
      ),
      allOf(
        containsPair('name', 'stable_diffusion'),
        containsPair('status', 'unknown'),
      ),
    ]);
    expect(reads, 0);
    expect(jsonEncode(output), isNot(contains('PRIVATE_MODULE_URL')));
  });

  test(
    'reads preloads and matching LiteRT-LM enums without runtime calls',
    () async {
      var calls = 0;
      void forbidden() {
        calls++;
        throw StateError('runtime activation');
      }

      final backend = JSObject()
        ..['CPU'] = 2.toJS
        ..['GPU'] = 3.toJS;
      final engine = forbidden.toJS..['create'] = forbidden.toJS;
      final image = forbidden.toJS
        ..['imageGenerationApiVersion'] = webGpuImageBridgeApiVersion.toJS
        ..['supportsFullVaeDecode'] = true.toJS;
      _define(globalContext, 'fetch', forbidden.toJS);
      _define(globalContext, 'LiteRtLmEngine', engine);
      _define(globalContext, 'LlamaWebGpuImageBridge', image);
      _define(
        globalContext,
        'LiteRtLmBackendEnum',
        JSObject()..['GPU_ARTISAN'] = 5.toJS,
      );
      _define(
        globalContext,
        '__llamadartLiteRtLmModule',
        JSObject()
          ..['Engine'] = engine
          ..['Backend'] = backend,
      );
      final gpu = JSObject()
        ..['requestAdapter'] = (() => Future.value(
          JSObject()..['requestDevice'] = forbidden.toJS,
        ).toJS).toJS;
      _define(globalContext['navigator'] as JSObject, 'gpu', gpu);

      final report = await collectLlamaWebSetupReport();
      expect(report.runtimes[1].assets, {
        'configuration': 'present',
        'cpu_backend': 'true',
        'gpu_backend': 'true',
        'gpu_artisan_backend': 'false',
      });
      expect(report.runtimes[2].assets, {
        'configuration': 'present',
        'api_compatible': 'true',
        'full_vae_decode': 'true',
      });
      expect(calls, 0);

      _define(
        globalContext,
        'LiteRtLmEngine',
        forbidden.toJS..['create'] = forbidden.toJS,
      );
      final replaced = await collectLlamaWebSetupReport();
      expect(replaced.runtimes[1].assets, {
        'configuration': 'present',
        'cpu_backend': 'false',
        'gpu_backend': 'false',
        'gpu_artisan_backend': 'true',
      });
      expect(calls, 0);
    },
  );

  test(
    'LiteRT-LM validates enum IDs and ignores a global enum when its module matches',
    () async {
      final engine = JSObject()..['create'] = (() {}).toJS;
      final module = JSObject()..['Engine'] = engine;
      _define(globalContext, 'LiteRtLmEngine', engine);
      _define(globalContext, '__llamadartLiteRtLmModule', module);
      _define(
        globalContext,
        'LiteRtLmBackendEnum',
        JSObject()
          ..['CPU'] = 1.toJS
          ..['GPU'] = 2.toJS,
      );

      final missing = (await collectLlamaWebSetupReport()).runtimes[1];
      expect(missing.assets, containsPair('cpu_backend', 'false'));
      expect(missing.assets, containsPair('gpu_backend', 'false'));
      module['Backend'] = JSObject()
        ..['CPU'] = 0.toJS
        ..['GPU'] = 2.5.toJS
        ..['GPU_ARTISAN'] = 2147483648.toJS;
      final invalid = (await collectLlamaWebSetupReport()).runtimes[1];
      expect(invalid.assets, {
        'configuration': 'present',
        'cpu_backend': 'false',
        'gpu_backend': 'false',
        'gpu_artisan_backend': 'false',
      });
    },
  );

  test(
    'unreadable runtime static properties stay unknown without leaking errors',
    () async {
      JSString inaccessible() => throw StateError('PRIVATE_RUNTIME_PROPERTY');
      final engine = (() {}).toJS;
      _define(engine, 'create', null, getter: inaccessible.toJS);
      _define(globalContext, 'LiteRtLmEngine', engine);
      final image = (() {}).toJS;
      _define(
        image,
        'imageGenerationApiVersion',
        null,
        getter: inaccessible.toJS,
      );
      _define(globalContext, 'LlamaWebGpuImageBridge', image);
      _define(globalContext, 'crossOriginIsolated', true.toJS);
      final report = await collectLlamaWebSetupReport();
      expect(report.runtimes[1].status, 'unknown');
      expect(
        report.runtimes[2].assets,
        containsPair('api_compatible', 'unknown'),
      );
      expect(report.toText(), isNot(contains('PRIVATE_RUNTIME_PROPERTY')));
      expect(
        jsonEncode(report.toJson()),
        isNot(contains('PRIVATE_RUNTIME_PROPERTY')),
      );
    },
  );

  test(
    'malformed LiteRT-LM preload prevents lazy configuration from winning',
    () async {
      _define(globalContext, 'LiteRtLmEngine', JSObject());
      _define(
        globalContext,
        '__llamadartLiteRtLmModuleUrl',
        '/ignored.js'.toJS,
      );
      _define(globalContext, 'LlamaWebGpuImageBridge', JSObject());
      _define(
        globalContext,
        '__llamadartImageBridgeModuleUrl',
        '/ignored.js'.toJS,
      );

      final report = await collectLlamaWebSetupReport();
      expect(report.runtimes[1].status, 'blocked');
      expect(report.runtimes[1].issues.single.code, 'LITERT_LM_ENGINE_INVALID');
      expect(report.runtimes[2].status, 'unknown');
      expect(
        report.runtimes[2].issues.map((issue) => issue.code),
        contains('IMAGE_BRIDGE_MODULE_UNVERIFIED'),
      );
    },
  );

  test('image bridge API refuses missing and mismatched versions', () async {
    final image = (() {}).toJS;
    _define(globalContext, 'LlamaWebGpuImageBridge', image);

    final missing = (await collectLlamaWebSetupReport()).runtimes[2];
    expect(missing.assets, containsPair('api_compatible', 'false'));
    expect(
      missing.issues.map((issue) => issue.code),
      contains('IMAGE_BRIDGE_API_MISMATCH'),
    );

    image['imageGenerationApiVersion'] = (webGpuImageBridgeApiVersion + 1).toJS;
    final wrongVersion = (await collectLlamaWebSetupReport()).runtimes[2];
    expect(wrongVersion.status, 'blocked');
    expect(
      wrongVersion.issues.map((issue) => issue.code),
      contains('IMAGE_BRIDGE_API_MISMATCH'),
    );

    image['imageGenerationApiVersion'] = webGpuImageBridgeApiVersion.toJS;
    image['supportsFullVaeDecode'] = 'true'.toJS;
    final invalidFlag = (await collectLlamaWebSetupReport()).runtimes[2];
    expect(invalidFlag.assets, containsPair('full_vae_decode', 'false'));
    expect(
      invalidFlag.issues.map((issue) => issue.code),
      contains('IMAGE_BRIDGE_FULL_VAE_UNSUPPORTED'),
    );
  });

  test(
    'collects schema 1 in Chrome without fetching or creating a bridge',
    () async {
      var sideEffects = 0;
      void blocked() {
        sideEffects++;
        throw StateError('unexpected side effect');
      }

      _define(globalContext, 'fetch', blocked.toJS);
      _define(globalContext, 'LlamaWebGpuBridge', blocked.toJS);
      final report = await collectLlamaWebSetupReport();
      expect(report.toJson()['scope'], 'web_browser_setup');
      expect(report.schemaVersion, 1);
      expect(sideEffects, 0);
    },
  );

  test(
    'real Chrome observes Wasm, workers and storage without adding entries',
    () async {
      final cacheBefore = (await web.window.caches.keys().toDart).toDart;
      final directory = await web.window.navigator.storage
          .getDirectory()
          .toDart;
      Future<List<String>> entries() async {
        final iterator = directory.callMethod<JSObject>('keys'.toJS);
        final result = <String>[];
        while (true) {
          final next = await iterator
              .callMethod<JSPromise<JSObject>>('next'.toJS)
              .toDart;
          if ((next['done'] as JSBoolean).toDart) return result;
          result.add((next['value'] as JSString).toDart);
        }
      }

      final entriesBefore = await entries();
      final report = await collectLlamaWebSetupReport();
      final output = report.toJson();
      expect(jsonDecode(jsonEncode(output)), output);
      expect(output['context'], containsPair('secure_context', 'true'));
      expect(output['context'], containsPair('wasm_compile', 'allowed'));
      expect(output['context'], containsPair('worker_api', 'present'));
      expect(output['context'], containsPair('blob_module_worker', 'allowed'));
      expect(output['storage'], containsPair('cache_storage', 'present'));
      expect(output['storage'], containsPair('opfs', 'available'));
      expect((await web.window.caches.keys().toDart).toDart, cacheBefore);
      expect(await entries(), entriesBefore);
    },
  );

  for (final (fake, api, adapter) in [
    (FakeWebGpu.missing, 'missing', 'not_checked'),
    (FakeWebGpu.noAdapter, 'present', 'unavailable'),
    (FakeWebGpu.failingAdapter, 'present', 'error'),
    (FakeWebGpu.adapter, 'present', 'granted'),
  ]) {
    test('reports WebGPU request outcome: ${fake.name}', () async {
      addTearDown(fakeNavigatorGpu(fake));
      final report = await collectLlamaWebSetupReport();
      final gpu = report.toJson()['webgpu'] as Map;
      expect(gpu['api'], api);
      expect(gpu['adapter'], adapter);
      expect(gpu['shader_f16'], 'unknown');
      expect(report.adapterLimits.maxBufferSize, isNull);
    });
  }

  for (final rejects in [false, true]) {
    test(
      'reports a pending adapter request before late ${rejects ? 'rejection' : 'resolution'}',
      () async {
        _define(globalContext, 'isSecureContext', true.toJS);
        _define(globalContext, 'crossOriginIsolated', false.toJS);
        final bridge = (() {}).toJS
          ..['supportsCorePreflight'] = true.toJS
          ..['supportsJsBackedModelStaging'] = true.toJS;
        _define(globalContext, 'LlamaWebGpuBridge', bridge);
        final pending = Completer<JSAny?>();
        _define(
          globalContext['navigator'] as JSObject,
          'gpu',
          JSObject()..['requestAdapter'] = (() => pending.future.toJS).toJS,
        );

        final report = await collectLlamaWebSetupReport();
        expect(report.webGpuApi, 'present');
        expect(report.adapter, 'error');
        expect(report.shaderF16, 'unknown');
        expect(report.adapterLimits.maxBufferSize, isNull);
        expect(report.toText(), contains('WEBGPU_ADAPTER_UNAVAILABLE'));
        expect(report.secureContext, 'true');
        expect(report.crossOriginIsolated, 'false');
        expect(report.bridgeGlobal, 'present');
        expect(report.bridgeCapabilities['supports_core_preflight'], 'true');
        final snapshot = report.toJson();

        if (rejects) {
          pending.completeError(StateError('late browser error'));
        } else {
          pending.complete(
            JSObject()
              ..['limits'] = (JSObject()..['maxBufferSize'] = 268435456.toJS),
          );
        }
        await Future<void>.delayed(Duration.zero);
        expect(report.toJson(), snapshot);
      },
      timeout: Timeout(Duration(seconds: 8)),
    );
  }

  for (final supported in [true, false]) {
    test(
      'reads shader-f16 and validates adapter limits ($supported)',
      () async {
        _define(globalContext, 'isSecureContext', true.toJS);
        final adapter = JSObject()
          ..['features'] = (JSObject()
            ..['has'] =
                ((JSString name) =>
                        (name.toDart == 'shader-f16' && supported).toJS)
                    .toJS)
          ..['limits'] = (JSObject()
            ..['maxBufferSize'] = 268435456.toJS
            ..['maxStorageBufferBindingSize'] = 134217728.toJS
            ..['maxComputeWorkgroupStorageSize'] = '16384'.toJS
            ..['maxComputeInvocationsPerWorkgroup'] = (-1).toJS);
        _define(
          globalContext['navigator'] as JSObject,
          'gpu',
          JSObject()
            ..['requestAdapter'] = (() => Future<JSObject>.value(
              adapter,
            ).toJS).toJS,
        );
        final report = await collectLlamaWebSetupReport();
        final gpu = report.toJson()['webgpu'] as Map;
        expect(gpu['shader_f16'], supported ? 'supported' : 'unsupported');
        expect(report.adapterLimits.maxBufferSize, 268435456);
        expect(report.adapterLimits.maxStorageBufferBindingSize, 134217728);
        expect(report.adapterLimits.maxComputeWorkgroupStorageSize, isNull);
        expect(report.adapterLimits.maxComputeInvocationsPerWorkgroup, isNull);
        expect(
          report.expectedCompute,
          supported ? 'webgpu' : 'wasm_cpu_fallback',
        );
        if (!supported) {
          expect(report.toText(), contains('SHADER_F16_UNSUPPORTED'));
        }
      },
    );
  }

  for (final (modern, legacy, expected) in [
    (true, false, 'true'),
    (false, true, 'false'),
    (null, true, 'true'),
    (null, null, 'unknown'),
  ]) {
    test(
      'reads only the fallback bit on a WebGPU adapter ($modern, $legacy)',
      () async {
        var identityReads = 0;
        JSAny identity() {
          identityReads++;
          throw StateError('PRIVATE_ADAPTER_IDENTITY');
        }

        final info = JSObject()..['isFallbackAdapter'] = modern?.toJS;
        for (final name in [
          'vendor',
          'architecture',
          'device',
          'description',
        ]) {
          _define(info, name, null, getter: identity.toJS);
        }
        final adapter = JSObject()
          ..['info'] = info
          ..['isFallbackAdapter'] = legacy?.toJS;
        _define(
          globalContext['navigator'] as JSObject,
          'gpu',
          JSObject()
            ..['requestAdapter'] = (() => Future.value(adapter).toJS).toJS,
        );

        final report = await collectLlamaWebSetupReport();
        expect(report.fallbackAdapter, expected);
        expect(
          report.toText().contains('WEBGPU_FALLBACK_ADAPTER:'),
          expected == 'true',
        );
        expect(identityReads, 0);
      },
    );
  }

  test('shared memory post failure is recorded on an isolated page', () async {
    _define(globalContext, 'crossOriginIsolated', true.toJS);
    var posts = 0;
    final messagePort = globalContext['MessagePort'] as JSObject;
    void failPost(JSAny value) {
      posts++;
      throw StateError('raw memory failure');
    }

    _define(messagePort['prototype'] as JSObject, 'postMessage', failPost.toJS);

    final report = await collectLlamaWebSetupReport();
    expect(posts, 1);
    expect(
      report.toJson()['context'],
      containsPair('shared_wasm_memory', 'unavailable'),
    );
    expect(report.expectedThreading, 'unknown');
  });

  for (final policy in [false.toJS, ' OFF '.toJS]) {
    test(
      'reports insecure context and single-thread opt-out ($policy)',
      () async {
        _define(globalContext, 'isSecureContext', false.toJS);
        _define(globalContext, 'crossOriginIsolated', false.toJS);
        _define(
          globalContext,
          '__llamadartBridgeAllowSingleThreadCore',
          policy,
        );
        final messagePort = globalContext['MessagePort'] as JSObject;
        void failPost(JSAny value) {
          throw StateError('unavailable');
        }

        _define(
          messagePort['prototype'] as JSObject,
          'postMessage',
          failPost.toJS,
        );
        final report = await collectLlamaWebSetupReport();
        expect(report.expectedCompute, 'wasm_cpu_fallback');
        expect(report.expectedThreading, 'blocked_by_single_thread_opt_out');
        expect(report.toText(), contains('INSECURE_CONTEXT'));
        expect(report.toText(), contains('SINGLE_THREAD_OPTED_OUT'));
      },
    );
  }

  test(
    'bridge absence and legacy capabilities produce distinct hints',
    () async {
      addTearDown(fakeNavigatorGpu(FakeWebGpu.missing));
      _define(globalContext, 'LlamaWebGpuBridge', null);
      final missing = await collectLlamaWebSetupReport();
      expect(missing.bridgeGlobal, 'missing');
      expect(
        missing.toText(),
        allOf(
          contains('BRIDGE_NOT_LOADED: window.LlamaWebGpuBridge is absent.'),
          contains('after bootstrap settles'),
          contains('bridgeScriptUrl'),
          contains('dart run llamadart:web_setup'),
        ),
      );
      _define(globalContext, 'LlamaWebGpuBridge', (() {}).toJS);
      final legacy = await collectLlamaWebSetupReport();
      expect(legacy.bridgeCapabilities.values, everyElement('unknown'));
      expect(legacy.toText(), contains('BRIDGE_CAPABILITIES_LIMITED'));
    },
  );

  test(
    'reports limited bridge flags when only core preflight exists',
    () async {
      addTearDown(fakeNavigatorGpu(FakeWebGpu.missing));
      final bridge = (() {}).toJS..['supportsCorePreflight'] = true.toJS;
      _define(globalContext, 'LlamaWebGpuBridge', bridge);

      final report = await collectLlamaWebSetupReport();
      expect(report.bridgeCapabilities['supports_core_preflight'], 'true');
      expect(
        report.bridgeCapabilities['supports_js_backed_model_staging'],
        'unknown',
      );
      expect(report.toText(), contains('BRIDGE_CAPABILITIES_LIMITED'));
    },
  );

  test('ignores a cleared bootstrap error on a healthy bridge page', () async {
    final bridge = (() {}).toJS
      ..['supportsCorePreflight'] = true.toJS
      ..['supportsJsBackedModelStaging'] = true.toJS;
    _define(globalContext, 'LlamaWebGpuBridge', bridge);
    _define(globalContext, '__llamadartBridgeLoadError', null);
    final report = await collectLlamaWebSetupReport();
    expect(report.toJson()['bridge'], containsPair('global', 'present'));
    expect(report.toJson()['bridge'], containsPair('load_error', 'none'));
    expect(report.toText(), isNot(contains('BRIDGE_LOAD_ERROR')));
  });

  group('loaded bridge version', () {
    Future<LlamaWebSetupReport> collectWith(
      JSAny? version, {
      JSFunction? getter,
    }) async {
      addTearDown(fakeNavigatorGpu(FakeWebGpu.missing));
      var sideEffects = 0;
      void blocked() {
        sideEffects++;
        throw StateError('unexpected side effect');
      }

      final bridge = blocked.toJS;
      if (version != null || getter != null) {
        _define(bridge, 'version', version, getter: getter);
      }
      _define(globalContext, 'fetch', blocked.toJS);
      _define(globalContext, 'LlamaWebGpuBridge', bridge);
      final report = await collectLlamaWebSetupReport();
      expect(sideEffects, 0);
      return report;
    }

    for (final version in [expectedWebBridgeAssetsTag, 'v0.1.96', 'b8123']) {
      test('reads the static version $version without a bridge', () async {
        final report = await collectWith(version.toJS);
        expect(report.loadedVersion, version);
        expect(report.expectedReleaseTag, expectedWebBridgeAssetsTag);
        expect(
          report.toJson()['bridge'],
          containsPair('loaded_version', version),
        );
      });
    }

    test('reads a static version getter like the published bridge', () async {
      final report = await collectWith(
        null,
        getter: (() => expectedWebBridgeAssetsTag.toJS).toJS,
      );
      expect(report.loadedVersion, expectedWebBridgeAssetsTag);
    });

    test('reports a legacy bridge without the static as unknown', () async {
      final report = await collectWith(null);
      expect(report.bridgeGlobal, 'present');
      expect(report.loadedVersion, 'unknown');
    });

    test('reports a missing bridge version as unknown', () async {
      addTearDown(fakeNavigatorGpu(FakeWebGpu.missing));
      _define(globalContext, 'LlamaWebGpuBridge', null);
      final report = await collectLlamaWebSetupReport();
      expect(report.loadedVersion, 'unknown');
    });

    for (final version in <JSAny>[
      'v1.2.3-2'.toJS,
      'v01.2.3'.toJS,
      ''.toJS,
      97.toJS,
      true.toJS,
      JSObject(),
    ]) {
      test('reports malformed version $version as unknown', () async {
        final report = await collectWith(version);
        expect(report.loadedVersion, 'unknown');
      });
    }

    test('reports a throwing version getter as unknown', () async {
      JSString failingGetter() => throw StateError('getter failure');
      final report = await collectWith(null, getter: failingGetter.toJS);
      expect(report.loadedVersion, 'unknown');
    });

    test('never echoes a secret-bearing version', () async {
      const canary = 'CANARY_SECRET';
      final report = await collectWith(
        'https://private.example/$expectedWebBridgeAssetsTag?token=$canary'
            .toJS,
      );
      expect(report.loadedVersion, 'unknown');
      expect(jsonEncode(report.toJson()), isNot(contains(canary)));
      expect(report.toText(), isNot(contains(canary)));
    });
  });

  test(
    'reads all static flags and only presence for private globals',
    () async {
      const canary = 'CANARY_SECRET';
      const memory = '__llamadartBridgeCoreModuleUrlMem64';
      final bridge = (() {}).toJS;
      for (final flag in [
        'supportsCorePreflight',
        'supportsJsBackedModelStaging',
        'supportsModelCacheQuery',
        'supportsCompletionUsage',
        'supportsSafariAdaptiveGpu',
        'supportsCallerModelSource',
      ]) {
        bridge[flag] = true.toJS;
      }
      _define(globalContext, 'LlamaWebGpuBridge', bridge);
      _define(
        globalContext,
        '__llamadartBridgeLoadError',
        'Bearer $canary'.toJS,
      );
      _define(
        globalContext,
        memory,
        'https://private.example/mem64.js?token=$canary'.toJS,
      );
      var valueReads = 0;
      _define(
        globalContext,
        '__llamadartBridgeWorkerUrl',
        null,
        getter: (() {
          valueReads++;
          return '/private/$canary'.toJS;
        }).toJS,
      );
      final report = await collectLlamaWebSetupReport();
      final output = report.toJson();
      expect(report.bridgeCapabilities.values, everyElement('true'));
      expect(output['bridge'], containsPair('load_error', 'present'));
      expect(report.toText(), contains('BRIDGE_LOAD_ERROR'));
      expect(output['bridge'], containsPair('loaded_version', 'unknown'));
      expect(report.overrides[memory], 'set');
      expect(report.overrides['__llamadartBridgeWorkerUrl'], 'set');
      expect(
        output['fallback_posture'],
        containsPair('expected_memory_mode', 'unknown'),
      );
      expect(valueReads, 0);
      expect(jsonEncode(output), isNot(contains(canary)));
      expect(report.toText(), isNot(contains(canary)));
    },
  );
}

void _define(JSObject object, String name, JSAny? value, {JSFunction? getter}) {
  final reflect = globalContext['Object'] as JSObject;
  final key = name.toJS;
  final previous = reflect.callMethod<JSObject?>(
    'getOwnPropertyDescriptor'.toJS,
    object,
    key,
  );
  final descriptor = JSObject()..['configurable'] = true.toJS;
  if (getter == null) {
    descriptor['value'] = value;
  } else {
    descriptor['get'] = getter;
  }
  reflect.callMethod<JSObject>('defineProperty'.toJS, object, key, descriptor);
  addTearDown(() {
    if (previous == null) {
      object.delete(key);
    } else {
      reflect.callMethod<JSObject>(
        'defineProperty'.toJS,
        object,
        key,
        previous,
      );
    }
  });
}
