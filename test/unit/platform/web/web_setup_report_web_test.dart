@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../../support/fake_navigator_gpu.dart';

void main() {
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
