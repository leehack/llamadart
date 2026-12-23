@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/webgpu/webgpu_backend.dart';
import 'package:test/test.dart';

import '../../../support/fake_cross_origin_isolation.dart';
import '../../../support/fake_webgpu_feature_bridge.dart';

@JS('Function')
external JSFunction _function(String argument, String body);

@JS('Promise.reject')
external JSPromise<JSAny?> _reject(JSAny error);

const _params = LlamaCppModelParams(gpuLayers: 0);

Map<String, Object?> _caps({
  Object? version = 1,
  Object? supported = true,
  Object? labels = const ['yes', null],
  Object? tokens = 512,
  Object? sequences = 4,
  String? reason,
}) => {
  'apiVersion': version,
  'supported': supported,
  'classifierLabels': labels,
  'maxInputTokens': tokens,
  'maxParallelSequences': sequences,
  'reason': ?reason,
};

JSObject _error(
  String? code, {
  String name = 'RerankingError',
  String message = 'internal bridge diagnostic',
  Map<String, int> fields = const {},
}) =>
    {'name': name, 'code': ?code, 'message': message, ...fields}.jsify()
        as JSObject;

Matcher _unsupported(String hint) => isA<LlamaUnsupportedException>().having(
  (error) => error.message,
  'message',
  contains(hint),
);

Matcher _inference(String hint) => isA<LlamaInferenceException>().having(
  (error) => error.message,
  'message',
  contains(hint),
);

void main() {
  late FakeFeatureBridge fake;
  late WebGpuLlamaBackend backend;
  late LlamaEngine engine;
  late LlamaReranker reranker;
  late int replacements;
  late int calls;
  late Map<String, Object?> caps;
  late JSObject? probeError;
  late JSObject? createError;
  late JSObject? scoreError;
  late Completer<void>? pendingProbe;
  late Completer<void>? pendingScore;
  late JSAny? output;
  late String query;
  late List<String> documents;

  setUp(() {
    addTearDown(fakeCrossOriginIsolation());
    fake = FakeFeatureBridge();
    backend = WebGpuLlamaBackend(bridgeFactory: ([_]) => fake.bridge);
    engine = LlamaEngine(backend);
    reranker = LlamaReranker(engine);
    addTearDown(engine.dispose);
    replacements = calls = 0;
    caps = _caps();
    probeError = createError = scoreError = null;
    pendingProbe = pendingScore = null;
    output = {
      'scores': [
        [0.2, 0.8],
        [0.9, 0.1],
      ],
      'classifierLabels': ['yes', null],
    }.jsify();
    fake.object
      ..['getRerankingCapabilities'] = (() {
        if (probeError case final error?) return _reject(error);
        return (() async {
          await pendingProbe?.future;
          return caps.jsify();
        })().toJS;
      }).toJS
      ..['createRerankingContext'] = (() {
        replacements++;
        if (createError case final error?) return _reject(error);
        caps = _caps();
        return Future<JSAny?>.value().toJS;
      }).toJS
      ..['rerank'] = ((JSString q, JSArray<JSString> docs) {
        calls++;
        query = q.toDart;
        documents = docs.toDart.map((doc) => doc.toDart).toList();
        if (scoreError case final error?) return _reject(error);
        return (() async {
          await pendingScore?.future;
          return output;
        })().toJS;
      }).toJS;
  });

  Future<void> load() => engine.loadModel(
    'https://example.test/reranker.gguf',
    modelParams: _params,
  );

  Future<LlamaReranker> loadOwned() async {
    final previous = globalContext['LlamaWebGpuBridge'];
    globalContext['LlamaWebGpuBridge'] = _function(
      'bridge',
      'return function () { return bridge; };',
    ).callAsFunction(null, fake.object);
    try {
      return await LlamaReranker.load(
        LlamaModel(
          ModelSource.url(Uri.parse('https://example.test/reranker.gguf')),
        ),
        params: _params,
      );
    } finally {
      globalContext['LlamaWebGpuBridge'] = previous;
    }
  }

  test('unloaded and invalid context handles are unsupported', () async {
    expect(
      await reranker.capabilities,
      isA<LlamaRerankingCapabilities>().having(
        (caps) => caps.unsupportedReason,
        'reason',
        contains('Load a reranker'),
      ),
    );
    await load();
    final spi = backend as BackendReranking;
    expect((await spi.getRerankingCapabilities(42)).isSupported, isFalse);
  });

  test(
    'probe and results preserve limits, nullable labels and score order',
    () async {
      await load();
      final support = await reranker.capabilities;
      expect(support.isSupported, isTrue);
      expect(support.classifierLabels, ['yes', null]);
      expect(support.maxInputTokens, 512);
      expect(support.maxParallelSequences, 4);
      expect(calls, 0);
      final rows = await reranker.rerank('  q {document}', ['d', '한글 ']);
      expect(query, '  q {document}');
      expect(documents, ['d', '한글 ']);
      expect(rows.map((row) => row.index), [1, 0]);
      expect(rows.last.classifierScores, [0.2, 0.8]);
      expect(rows.last.classifierLabels, ['yes', null]);
    },
  );

  test('owning Web load replaces a non-RANK context', () async {
    caps = _caps(supported: false, reason: 'NOT_RANK_POOLED');
    final owned = await loadOwned();
    addTearDown(owned.dispose);
    expect(replacements, 1);
    expect((await owned.capabilities).isSupported, isTrue);
  });

  test('missing facade method reports the minimum asset version', () async {
    fake.object.delete('getRerankingCapabilities'.toJS);
    await load();
    expect(
      (await reranker.capabilities).unsupportedReason,
      contains('v0.1.115+'),
    );
    await expectLater(
      reranker.rerank('q', ['d']),
      throwsA(_unsupported('v0.1.115+')),
    );
    await expectLater(loadOwned(), throwsA(_unsupported('v0.1.115+')));
    expect(replacements, 0);
  });

  test('typed capability rejections report the bridge floor', () async {
    await load();
    probeError = _error('RERANKING_CAPABILITY_UNAVAILABLE');
    expect(
      (await reranker.capabilities).unsupportedReason,
      contains('v0.1.115+'),
    );
    await expectLater(loadOwned(), throwsA(_unsupported('v0.1.115+')));
    expect(calls, 0);
    probeError = null;
    scoreError = _error('RERANKING_CAPABILITY_UNAVAILABLE');
    await expectLater(
      reranker.rerank('q', ['d']),
      throwsA(_unsupported('v0.1.115+')),
    );
    scoreError = _error(
      null,
      name: 'TypeError',
      message: 'e[c] is not a function',
    );
    await expectLater(
      reranker.rerank('q', ['d']),
      throwsA(_inference('The Web runtime could not rerank.')),
    );
  });

  test('direct probe TypeError preserves the original diagnostic', () async {
    await load();
    const message = 'this._rerankingCore is not a function';
    probeError = _error(null, name: 'TypeError', message: message);
    scoreError = _error(null, name: 'Error', message: 'e[c] is not a function');
    await expectLater(
      reranker.capabilities,
      throwsA(
        isA<LlamaInferenceException>().having(
          (e) => e.details,
          'details',
          message,
        ),
      ),
    );
    expect(calls, 0);
  });

  test(
    'worker probe failure preserves the diagnostic when rerank exists',
    () async {
      await load();
      const message = 'a[b] is not a function';
      probeError = _error(null, name: 'Error', message: message);
      for (final error in [null, _error('RERANKING_UNSUPPORTED')]) {
        scoreError = error;
        await expectLater(
          reranker.capabilities,
          throwsA(
            isA<LlamaInferenceException>().having(
              (e) => e.details,
              'details',
              message,
            ),
          ),
        );
        expect(query, isEmpty);
        expect(documents, isEmpty);
      }
      expect(calls, 2);
    },
  );

  test(
    'an unrelated empty rerank rejection preserves the original probe error',
    () async {
      await load();
      const message = 'a[b] is not a function';
      probeError = _error(null, name: 'Error', message: message);
      scoreError = _error(
        null,
        name: 'Error',
        message: 'memory access out of bounds',
      );
      await expectLater(
        reranker.capabilities,
        throwsA(
          isA<LlamaInferenceException>().having(
            (e) => e.details,
            'details',
            message,
          ),
        ),
      );
      expect(calls, 1);
      expect(query, isEmpty);
      expect(documents, isEmpty);
    },
  );

  test('unrelated probe errors skip worker confirmation', () async {
    await load();
    const message = 'memory access out of bounds';
    probeError = _error(null, name: 'Error', message: message);
    scoreError = _error(null, name: 'Error', message: 'e[c] is not a function');
    await expectLater(
      reranker.capabilities,
      throwsA(
        isA<LlamaInferenceException>().having(
          (e) => e.details,
          'details',
          message,
        ),
      ),
    );
    expect(calls, 0);
  });

  test('worker scoring errors skip worker confirmation', () async {
    await load();
    const message = 'a[b] is not a function';
    scoreError = _error(null, name: 'Error', message: message);
    await expectLater(
      reranker.rerank('q', ['d']),
      throwsA(
        isA<LlamaInferenceException>().having(
          (e) => e.details,
          'details',
          message,
        ),
      ),
    );
    expect(calls, 1);
    expect(query, 'q');
    expect(documents, ['d']);
  });

  test(
    'old worker reports the bridge floor after both methods reject',
    () async {
      await load();
      probeError = scoreError = _error(
        null,
        name: 'Error',
        message: 'e[c] is not a function',
      );
      expect(
        (await reranker.capabilities).unsupportedReason,
        contains('v0.1.115+'),
      );
      await expectLater(
        reranker.rerank('q', ['d']),
        throwsA(_unsupported('v0.1.115+')),
      );
      await expectLater(loadOwned(), throwsA(_unsupported('v0.1.115+')));
      expect(calls, 3);
      expect(query, isEmpty);
      expect(documents, isEmpty);
      expect(replacements, 0);
    },
  );

  test('coded probe failure keeps its type without an empty rerank', () async {
    await load();
    probeError = _error(
      'RERANKING_CONTEXT_FAILED',
      name: 'Error',
      message: 'a[b] is not a function',
    );
    scoreError = _error(null, name: 'Error', message: 'e[c] is not a function');
    await expectLater(
      reranker.capabilities,
      throwsA(isA<LlamaContextException>()),
    );
    expect(calls, 0);
  });

  test('cancellation during worker confirmation takes precedence', () async {
    await load();
    probeError = _error(null, name: 'Error', message: 'a[b] is not a function');
    final held = pendingScore = Completer<void>();
    final cancelled = expectLater(
      reranker.capabilities,
      throwsA(_inference('cancelled')),
    );
    await pumpEventQueue();
    expect(calls, 1);
    reranker.cancel();
    held.complete();
    await cancelled;
  });

  test(
    'invalid capability version and malformed fields report the bridge floor',
    () async {
      await load();
      for (final invalid in [
        _caps(version: 2),
        _caps(version: '1'),
        _caps(supported: 1),
        _caps(labels: [true]),
        _caps(labels: []),
        _caps(tokens: 512.5),
        _caps(tokens: -1),
        _caps(sequences: 0),
      ]) {
        caps = invalid;
        expect(
          (await reranker.capabilities).unsupportedReason,
          contains('v0.1.115+'),
        );
      }
      await expectLater(loadOwned(), throwsA(_unsupported('v0.1.115+')));
      expect(replacements, 0);
    },
  );

  test(
    'GPU refusal tells borrowed and owning callers how to load on CPU',
    () async {
      await load();
      caps = _caps(
        supported: false,
        labels: [],
        tokens: 0,
        sequences: 0,
        reason: 'GPU_DISABLED',
      );
      expect(
        (await reranker.capabilities).unsupportedReason,
        contains('gpuLayers: 0'),
      );
      await expectLater(
        reranker.rerank('q', ['d']),
        throwsA(_unsupported('gpuLayers: 0')),
      );
      await expectLater(loadOwned(), throwsA(_unsupported('gpuLayers: 0')));
      expect(replacements, 0);
      expect(calls, 0);
    },
  );

  test('unsupported model and context reasons are actionable', () async {
    await load();
    for (final (reason, hint) in [
      ('NO_MODEL', 'Load a reranker'),
      ('NOT_RANK_POOLED', 'RANK'),
      ('ENCODER_DECODER', 'encoder-decoder'),
      ('NO_CLASSIFIER_OUTPUTS', 'classifier'),
    ]) {
      caps = _caps(supported: false, reason: reason);
      await expectLater(
        reranker.rerank('q', ['d']),
        throwsA(_unsupported(hint)),
      );
    }
    expect(calls, 0);
    caps = _caps();
    for (final code in [
      'RERANKING_CONTEXT_UNAVAILABLE',
      'RERANKING_UNSUPPORTED',
    ]) {
      createError = _error(code);
      await expectLater(loadOwned(), throwsA(_unsupported('reranking')));
    }
    createError = _error('RERANKING_CONTEXT_FAILED');
    await expectLater(loadOwned(), throwsA(isA<LlamaContextException>()));
  });

  test('invalid input and token and byte overflows are typed', () async {
    await load();
    scoreError = _error('INVALID_RERANKING_INPUT');
    await expectLater(
      reranker.rerank('q', ['d']),
      throwsA(isA<LlamaArgumentException>()),
    );
    scoreError = _error(
      'RERANKING_INPUT_TOO_LARGE',
      fields: {'index': 1, 'tokenCount': 700, 'maxInputTokens': 512},
    );
    await expectLater(
      reranker.rerank('q', ['d', 'e']),
      throwsA(
        allOf(_inference('pair 1'), _inference('700'), _inference('512')),
      ),
    );
    scoreError = _error(
      'RERANKING_INPUT_TOO_LARGE',
      message: 'A reranking query or document must fit in 512 KiB of UTF-8.',
    );
    await expectLater(
      reranker.rerank('q', ['d']),
      throwsA(_inference('512 KiB of UTF-8')),
    );
    scoreError = _error('RERANKING_INPUT_TOO_LARGE');
    await expectLater(
      reranker.rerank('q', ['d']),
      throwsA(_inference('too large for the Web runtime')),
    );
    scoreError = _error('WORKER_METHOD_UNSUPPORTED');
    probeError = scoreError;
    expect(
      (await reranker.capabilities).unsupportedReason,
      contains('v0.1.115+'),
    );
    await expectLater(
      reranker.rerank('q', ['d']),
      throwsA(_unsupported('web_setup')),
    );
  });

  test('reranking maps a shared core size rejection', () async {
    await load();
    scoreError = _error('CORE_INPUT_TOO_LARGE');
    await expectLater(
      reranker.rerank('q', ['d']),
      throwsA(_inference('Shorten it')),
    );
  });

  test(
    'malformed output is an inference error at the backend boundary',
    () async {
      await load();
      final spi = backend as BackendReranking;
      for (final (scores, labels) in <(Object?, Object?)>[
        (null, ['yes', null]),
        (
          [
            [1, 2],
          ],
          ['yes', null],
        ),
        (
          [
            [1],
            [1],
          ],
          ['yes', null],
        ),
        (
          [
            [1, 2],
            [3, double.infinity],
          ],
          ['yes', null],
        ),
        (
          [
            [1, 2],
            [3, '4'],
          ],
          ['yes', null],
        ),
        (
          [
            [1, 2],
            [3, 4],
          ],
          ['yes', false],
        ),
      ]) {
        output = {'scores': scores, 'classifierLabels': labels}.jsify();
        await expectLater(
          spi.rerank(1, 'q', ['d', 'e']),
          throwsA(_inference('invalid')),
        );
      }
    },
  );

  test(
    'cancelled probe never dispatches and cancelled scores are discarded',
    () async {
      await load();
      pendingProbe = Completer<void>();
      final probe = reranker.rerank('q', ['d', 'e']);
      final cancelledProbe = expectLater(
        probe,
        throwsA(_inference('cancelled')),
      );
      reranker.cancel();
      pendingProbe!.complete();
      await cancelledProbe;
      expect(calls, 0);

      pendingScore = Completer<void>();
      final spi = backend as BackendReranking;
      final scoring = spi.rerank(1, 'q', ['d', 'e']);
      final cancelledScores = expectLater(
        scoring,
        throwsA(_inference('cancelled')),
      );
      expect(calls, 1);
      reranker.cancel();
      pendingScore!.complete();
      await cancelledScores;

      scoreError = _error('', name: 'AbortError');
      await expectLater(
        spi.rerank(1, 'q', ['d', 'e']),
        throwsA(_inference('cancelled')),
      );
      scoreError = null;
      expect(await reranker.rerank('q', ['d', 'e']), hasLength(2));
    },
  );

  test('bridge rejection after cancellation reports cancellation', () async {
    await load();
    final held = pendingScore = Completer<void>();
    final spi = backend as BackendReranking;
    final cancelled = expectLater(
      spi.rerank(1, 'q', ['d', 'e']),
      throwsA(_inference('cancelled')),
    );
    expect(calls, 1);
    reranker.cancel();
    held.completeError(LlamaContextException('The bridge rejected scoring.'));
    await cancelled;
  });

  test('cancelled second reranker never dispatches scoring', () async {
    await load();
    final held = pendingScore = Completer<void>();
    final cancelled = throwsA(_inference('cancelled'));
    final first = expectLater(reranker.rerank('first', ['a', 'b']), cancelled);
    await pumpEventQueue();
    expect(calls, 1);

    final second = expectLater(
      LlamaReranker(engine).rerank('second', ['c', 'd']),
      cancelled,
    );
    await pumpEventQueue();
    reranker.cancel();
    held.complete();
    await Future.wait([first, second]);
    expect(calls, 1);

    expect(await reranker.rerank('q', ['d', 'e']), hasLength(2));
    expect(calls, 2);
  });

  test(
    'unknown failures redact URL secrets and direct core retirement stays typed',
    () async {
      await load();
      probeError = _error(
        '',
        message: 'Failed at https://example.test/rank?token=secret',
      );
      await expectLater(
        reranker.capabilities,
        throwsA(
          isA<LlamaInferenceException>().having(
            (error) => error.toString(),
            'diagnostic',
            isNot(contains('secret')),
          ),
        ),
      );
      fake.object['getModelMetadata'] = (() => {
        'llamadart.webgpu.execution': 'main-thread',
        'llamadart.webgpu.model_bytes': '0',
        'llamadart.webgpu.runtime_notes': 'core_retired',
      }.jsify()).toJS;
      await expectLater(
        reranker.capabilities,
        throwsA(isA<LlamaModelUnloadedException>()),
      );
    },
  );
}
