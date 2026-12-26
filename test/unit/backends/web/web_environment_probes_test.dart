@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/src/backends/web/web_environment_probes.dart';
import 'package:llamadart/src/core/diagnostics/web_setup_report.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../../../support/fake_navigator_gpu.dart';

void main() {
  JSObject navigator() => globalContext['navigator'] as JSObject;
  JSObject wasm() => globalContext['WebAssembly'] as JSObject;

  for (final (kind, expected, terminates) in [
    ('message', 'allowed', 1),
    ('error', 'blocked', 1),
    ('enforce', 'blocked_csp', 1),
    ('report', 'blocked', 1),
    ('wrong-uri', 'blocked', 1),
    ('wrong-directive', 'blocked', 1),
    ('exact-url', 'blocked_csp', 1),
    ('unrelated-enforce', 'allowed', 1),
    ('late-message', 'blocked', 1),
    ('throw', 'blocked', 0),
    ('hang', 'unknown', 1),
    ('unexpected', 'unknown', 1),
  ]) {
    test(
      'blob worker $kind yields $expected and releases its resources',
      () async {
        final urlApi = globalContext['URL'] as JSObject;
        final created = <String>[];
        final revoked = <String>[];
        var terminated = 0;
        final (:added, :removed) = _trackCspListeners();
        _define(
          urlApi,
          'createObjectURL',
          ((JSObject _) {
            final url = 'blob:setup-test-${created.length}';
            created.add(url);
            return url.toJS;
          }).toJS,
        );
        _define(
          urlApi,
          'revokeObjectURL',
          ((JSString url) => revoked.add(url.toDart)).toJS,
        );
        _define(
          globalContext,
          'Worker',
          _workerConstructor(kind, (() => terminated++).toJS),
        );

        final result = await probeBlobModuleWorker();
        expect(result, (api: 'present', blob: expected));
        expect(created, hasLength(1));
        expect(revoked, created);
        expect(terminated, terminates);
        expect(added, hasLength(1));
        expect(removed.single.strictEquals(added.single).toDart, isTrue);
      },
      timeout: Timeout(Duration(seconds: 5)),
    );
  }

  test('missing Worker skips the worker probe', () async {
    _define(globalContext, 'Worker', null);
    final report = await collectLlamaWebSetupReport();
    expect(report.workerApi, 'missing');
    expect(report.blobModuleWorker, 'not_checked');
    expect(report.toText(), contains('WORKER_UNAVAILABLE:'));
  });

  test(
    'worker failure without observed CSP suggests possible causes',
    () async {
      _define(
        globalContext,
        'Worker',
        _workerConstructor('error', (() {}).toJS),
      );
      final report = await collectLlamaWebSetupReport();
      expect(report.blobModuleWorker, 'blocked');
      expect(report.toText(), contains('BLOB_WORKER_BLOCKED:'));
      expect(report.toText(), contains('Check Trusted Types for worker URLs'));
      expect(report.toText(), contains('Same-origin assets may help'));
    },
  );

  test(
    'worker refusal leaves fallback posture and override reads unchanged',
    () async {
      addTearDown(fakeNavigatorGpu(FakeWebGpu.missing));
      _define(
        globalContext,
        'Worker',
        _workerConstructor('message', (() {}).toJS),
      );
      final baseline = await collectLlamaWebSetupReport();
      expect(baseline.blobModuleWorker, 'allowed');

      const workerUrl = '__llamadartBridgeWorkerUrl';
      _define(globalContext, workerUrl, '/unused'.toJS);
      final set = await collectLlamaWebSetupReport();
      expect(set.blobModuleWorker, baseline.blobModuleWorker);
      expect(set.overrides[workerUrl], 'set');

      var reads = 0;
      JSAny trap() {
        reads++;
        throw StateError('PRIVATE_URL');
      }

      for (final name in webSetupUrlOverrides) {
        _define(globalContext, name, null, getter: trap.toJS);
      }
      final trapped = await collectLlamaWebSetupReport();
      expect(trapped.blobModuleWorker, baseline.blobModuleWorker);
      expect(trapped.overrides[workerUrl], 'set');

      _define(
        globalContext,
        'Worker',
        _workerConstructor('enforce', (() {}).toJS),
      );
      final blocked = await collectLlamaWebSetupReport();
      expect(blocked.blobModuleWorker, 'blocked_csp');
      expect(
        blocked.toJson()['fallback_posture'],
        baseline.toJson()['fallback_posture'],
      );
      expect(blocked.toText(), contains('BLOB_WORKER_CSP_BLOCKED:'));
      expect(blocked.toText(), isNot(contains('PRIVATE_URL')));
      expect(reads, 0);
    },
  );

  test(
    'Wasm checks distinguish CSP refusal and a failed memory64 validation',
    () async {
      _define(
        wasm(),
        'compile',
        ((JSUint8Array bytes) {
          expect(bytes.toDart, [0, 97, 115, 109, 1, 0, 0, 0]);
          _violate('wasm-eval', 'script-src');
          return _reject();
        }).toJS,
      );
      _define(
        wasm(),
        'validate',
        ((JSUint8Array bytes) {
          expect(bytes.toDart, [0, 97, 115, 109, 1, 0, 0, 0, 5, 3, 1, 4, 0]);
          return false.toJS;
        }).toJS,
      );
      final report = await collectLlamaWebSetupReport();
      expect(report.wasmCompile, 'blocked_csp');
      expect(report.wasmMemory64, 'unsupported');
      expect(report.toText(), contains('WASM_COMPILE_BLOCKED:'));
      expect(report.toText(), contains('WASM_MEMORY64_UNSUPPORTED:'));
    },
  );

  test('missing compile and malformed validate are independent', () async {
    _define(wasm(), 'compile', null);
    _define(wasm(), 'validate', ((JSAny _) => 'unexpected'.toJS).toJS);
    expect(await probeWasmCompile(), 'unavailable');
    expect(probeWasmMemory64(), 'unknown');
  });

  test('a hanging Wasm compile is unknown', () async {
    _define(wasm(), 'compile', ((JSAny _) => _pending()).toJS);
    expect(await probeWasmCompile(), 'unknown');
  }, timeout: Timeout(Duration(seconds: 5)));

  test(
    'non-CSP Wasm rejection stays unknown and removes its listener',
    () async {
      final (:added, :removed) = _trackCspListeners();
      _define(
        wasm(),
        'compile',
        ((JSAny _) {
          _violate('inline', 'script-src');
          return _reject();
        }).toJS,
      );

      expect(await probeWasmCompile(), 'unknown');
      expect(added, hasLength(1));
      expect(removed.single.strictEquals(added.single).toDart, isTrue);
    },
    timeout: Timeout(Duration(seconds: 5)),
  );

  test('a pending Wasm compile does not delay the other probes', () async {
    final compile = Completer<JSObject>();
    final started = <String>{};
    _define(
      wasm(),
      'compile',
      ((JSAny _) {
        started.add('wasm');
        return compile.future.toJS;
      }).toJS,
    );
    final worker = _workerConstructor('message', (() {}).toJS);
    _define(
      globalContext,
      'Worker',
      null,
      getter: (() {
        started.add('worker');
        return worker;
      }).toJS,
    );
    _define(
      navigator(),
      'gpu',
      JSObject()
        ..['requestAdapter'] = (() {
          started.add('adapter');
          return Future<JSAny?>.value(null).toJS;
        }).toJS,
    );
    _define(
      navigator(),
      'storage',
      JSObject()
        ..['estimate'] = (() {
          started.add('storage');
          return Future<JSAny?>.value(null).toJS;
        }).toJS,
    );

    final report = collectLlamaWebSetupReport();
    try {
      await Future<void>.delayed(Duration.zero);
      expect(started, {'wasm', 'worker', 'adapter', 'storage'});
    } finally {
      compile.complete(JSObject());
      await report;
    }
    expect((await report).wasmCompile, 'allowed');
  });

  test(
    'storage failures are independent and never request persistence',
    () async {
      var persistenceRequests = 0;
      int requestPersistence() => persistenceRequests++;
      JSAny blockedCache() => throw StateError('PRIVATE_STORAGE');

      final storage = JSObject()
        ..['getDirectory'] = (() => _reject()).toJS
        ..['persisted'] = (() => Future.value(false.toJS).toJS).toJS
        ..['persist'] = requestPersistence.toJS
        ..['estimate'] = (() => _pending()).toJS;
      _define(navigator(), 'storage', storage);
      _define(globalContext, 'caches', null, getter: blockedCache.toJS);
      final report = await collectLlamaWebSetupReport();
      expect(report.storage.toJson(), {
        'cache_storage': 'unknown',
        'opfs': 'unknown',
        'persistence': 'best_effort',
        'quota_headroom': 'unknown',
      });
      expect(report.toText(), isNot(contains('PRIVATE_STORAGE')));
      expect(report.blobModuleWorker, 'allowed');
      expect(persistenceRequests, 0);
    },
    timeout: Timeout(Duration(seconds: 5)),
  );

  test(
    'a hanging OPFS query does not hide the other storage results',
    () async {
      _define(
        navigator(),
        'storage',
        JSObject()
          ..['getDirectory'] = (() => _pending()).toJS
          ..['persisted'] = (() => _pending()).toJS
          ..['estimate'] = (() => Future.value(
            JSObject()
              ..['quota'] = 800000000.toJS
              ..['usage'] = 0.toJS,
          ).toJS).toJS,
      );
      final storage = await probeBrowserStorage();
      expect(storage.opfs, 'unknown');
      expect(storage.persistence, 'unknown');
      expect(storage.quotaHeadroom, 'moderate');
    },
    timeout: Timeout(Duration(seconds: 5)),
  );

  test('missing storage methods and locks remain explicit', () async {
    _define(navigator(), 'locks', null);
    var requests = 0;
    _define(
      navigator(),
      'storage',
      JSObject()..['getDirectory'] = (() => requests++).toJS,
    );
    _define(globalContext, 'caches', null);
    final report = await collectLlamaWebSetupReport();
    expect(report.storage.toJson(), {
      'cache_storage': 'unavailable',
      'opfs': 'unavailable',
      'persistence': 'unknown',
      'quota_headroom': 'unknown',
    });
    expect(report.toText(), contains('CACHE_STORAGE_UNAVAILABLE:'));
    expect(report.toText(), contains('OPFS_UNAVAILABLE:'));
    expect(requests, 0);
  });

  test('rejected persistence and estimate preserve successful OPFS', () async {
    _define(
      navigator(),
      'storage',
      JSObject()
        ..['getDirectory'] = (() => Future.value(JSObject()).toJS).toJS
        ..['persisted'] = (() => _reject()).toJS
        ..['estimate'] = (() => _reject()).toJS,
    );
    final report = await collectLlamaWebSetupReport();
    expect(report.storage.opfs, 'available');
    expect(report.storage.persistence, 'unknown');
    expect(report.storage.quotaHeadroom, 'unknown');
    expect(report.toText(), isNot(contains('PRIVATE_ERROR')));
  });

  const moderate = 512 * 1024 * 1024;
  const sufficient = 2 * 1024 * 1024 * 1024;
  const usage = 123456789;
  for (final (quota, expected) in <(num?, String)>[
    (moderate + usage - 1, 'low'),
    (moderate + usage, 'moderate'),
    (sufficient + usage - 1, 'moderate'),
    (sufficient + usage, 'sufficient'),
    (usage - 1, 'low'),
    (null, 'unknown'),
    (-1, 'unknown'),
    (double.nan, 'unknown'),
    (double.infinity, 'unknown'),
  ]) {
    test('quota result $quota is bucketed as $expected', () async {
      final estimate = JSObject()
        ..['quota'] = quota?.toJS
        ..['usage'] = usage.toJS;
      _define(
        navigator(),
        'storage',
        JSObject()
          ..['estimate'] = (() => Future.value(estimate).toJS).toJS
          ..['persisted'] = (() => Future.value(true.toJS).toJS).toJS,
      );
      final report = await collectLlamaWebSetupReport();
      expect(report.storage.quotaHeadroom, expected);
      expect(report.storage.persistence, 'persisted');
      expect(report.storage.toJson().keys, [
        'cache_storage',
        'opfs',
        'persistence',
        'quota_headroom',
      ]);
      expect(
        () => report.storage.toJson()['quota_headroom'] = 'raw',
        throwsUnsupportedError,
      );
      expect(report.toText().contains('STORAGE_QUOTA_LOW:'), expected == 'low');
      expect(report.toText(), isNot(contains('$usage')));
    });
  }
}

JSAny _pending() => Completer<JSAny?>().future.toJS;

JSPromise<JSAny?> _reject() => (globalContext['Promise'] as JSObject)
    .callMethod('reject'.toJS, 'PRIVATE_ERROR'.toJS);

void _violate(String uri, String directive) {
  web.window.dispatchEvent(
    web.SecurityPolicyViolationEvent(
      'securitypolicyviolation',
      web.SecurityPolicyViolationEventInit(
        blockedURI: uri,
        effectiveDirective: directive,
        disposition: 'enforce',
      ),
    ),
  );
}

JSFunction _workerConstructor(String behavior, JSFunction terminate) {
  final constructor = globalContext['Function'] as JSFunction;
  final factory = constructor.callAsConstructor<JSFunction>(
    'behavior'.toJS,
    'terminate'.toJS,
    '''
return function Worker(url, options) {
  if (options.type !== 'module' || !url.startsWith('blob:')) {
    throw new Error('Expected a blob module worker');
  }
  if (behavior === 'throw') throw new Error('Worker disabled');
  this.terminate = terminate;
  setTimeout(() => {
    if (behavior === 'message' || behavior === 'unexpected') {
      this.onmessage(new MessageEvent('message', {data: behavior === 'message' ? 0 : 'unexpected'}));
    }
    if (['error', 'enforce', 'report', 'wrong-uri', 'wrong-directive',
         'exact-url', 'late-message'].includes(behavior)) {
      this.onerror(new Event('error'));
    }
    if (['enforce', 'report', 'wrong-uri', 'wrong-directive',
         'exact-url', 'unrelated-enforce'].includes(behavior)) {
      dispatchEvent(new SecurityPolicyViolationEvent('securitypolicyviolation', {
        blockedURI: behavior === 'exact-url' ? url : behavior === 'wrong-uri' ? 'inline' : 'blob',
        effectiveDirective: behavior === 'wrong-directive' ? 'script-src' : 'worker-src',
        disposition: behavior === 'report' ? 'report' : 'enforce',
      }));
    }
    if (behavior === 'unrelated-enforce' || behavior === 'late-message') {
      setTimeout(() => this.onmessage(new MessageEvent('message', {data: 0})), 0);
    }
  }, 0);
};
'''
        .toJS,
  );
  return factory.callAsFunction(null, behavior.toJS, terminate) as JSFunction;
}

({List<JSFunction> added, List<JSFunction> removed}) _trackCspListeners() {
  final added = <JSFunction>[];
  final removed = <JSFunction>[];
  final add = globalContext['addEventListener'] as JSFunction;
  final remove = globalContext['removeEventListener'] as JSFunction;
  void forwardAdd(JSString name, JSFunction listener) {
    if (name.toDart == 'securitypolicyviolation') added.add(listener);
    add.callAsFunction(globalContext, name, listener);
  }

  void forwardRemove(JSString name, JSFunction listener) {
    if (name.toDart == 'securitypolicyviolation') removed.add(listener);
    remove.callAsFunction(globalContext, name, listener);
  }

  _define(globalContext, 'addEventListener', forwardAdd.toJS);
  _define(globalContext, 'removeEventListener', forwardRemove.toJS);
  return (added: added, removed: removed);
}

void _define(JSObject target, String name, JSAny? value, {JSFunction? getter}) {
  final object = globalContext['Object'] as JSObject;
  final key = name.toJS;
  final previous = object.callMethod<JSObject?>(
    'getOwnPropertyDescriptor'.toJS,
    target,
    key,
  );
  final next = JSObject()..['configurable'] = true.toJS;
  if (getter == null) {
    next['value'] = value;
  } else {
    next['get'] = getter;
  }
  object.callMethod<JSObject>('defineProperty'.toJS, target, key, next);
  addTearDown(() {
    if (previous == null) {
      target.delete(key);
    } else {
      object.callMethod<JSObject>('defineProperty'.toJS, target, key, previous);
    }
  });
}
