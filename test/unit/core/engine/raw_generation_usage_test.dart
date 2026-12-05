import 'dart:async';
import 'dart:convert';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import 'engine_test.dart';

const _usage = LlamaGenerationUsage(promptTokens: 7, completionTokens: 1);

void main() {
  Future<LlamaEngine> load(
    _UsageBackend backend, {
    List<LlamaEngineObserver> observers = const [],
  }) async {
    final engine = LlamaEngine(backend, observers: observers);
    addTearDown(engine.dispose);
    await engine.loadModel('fake.gguf');
    return engine;
  }

  test('public backend SPI reports truncation and usage on create', () async {
    final engine = await load(
      _UsageBackend()..limit = BackendGenerationLimit.runtime,
    );
    final chunks = await engine.create(const [
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hello'),
    ]).toList();

    expect(chunks.last.choices.single.finishReason, 'length');
    expect(chunks.last.usage, same(_usage));
  });

  for (final observed in [false, true]) {
    test(
      'raw usage is per stream and available only after EOF observed=$observed',
      () async {
        final backend = _UsageBackend();
        final recorder = _Observer();
        final engine = await load(
          backend,
          observers: observed ? [recorder] : [],
        );
        final stream = engine.generate('hello');
        expect(rawGenerationUsage(stream), isNull);
        await for (final text in stream) {
          expect(text, 'partial');
          expect(rawGenerationUsage(stream), isNull);
        }
        expect(rawGenerationUsage(stream), same(_usage));
        if (observed) expect(recorder.results.single.usage, same(_usage));

        backend.usage = null;
        final next = engine.generate('another request');
        await next.drain<void>();
        expect(rawGenerationUsage(next), isNull);
        expect(rawGenerationUsage(stream), same(_usage));
        expect(rawGenerationUsage(const Stream<String>.empty()), isNull);
      },
    );

    test(
      'raw subscription cancellation does not publish stale usage observed=$observed',
      () async {
        final backend = _UsageBackend()..hold = true;
        final recorder = _Observer();
        final engine = await load(
          backend,
          observers: observed ? [recorder] : [],
        );
        final stream = engine.generate('hello');
        final first = Completer<void>();
        final subscription = stream.listen((_) => first.complete());
        await first.future;
        await backend.waiting.future;
        final cancellation = subscription.cancel();
        backend.release.complete();
        await cancellation;

        expect(rawGenerationUsage(stream), isNull);
        expect(backend.usageReads, 0);
        if (observed) {
          expect(recorder.results.single.cancelled, isTrue);
          expect(recorder.results.single.usage, isNull);
        }
      },
    );
  }

  test('native chat subscription cancellation does not query usage', () async {
    final backend = _NativeChatUsageBackend()..hold = true;
    final recorder = _Observer();
    final engine = await load(backend, observers: [recorder]);
    final first = Completer<void>();
    final subscription = engine
        .create(const [
          LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'hello'),
        ])
        .listen((_) => first.complete());
    await first.future;
    await backend.waiting.future;
    final cancellation = subscription.cancel();
    backend.release.complete();
    await cancellation;

    expect(backend.usageReads, 0);
    expect(recorder.results.single.cancelled, isTrue);
    expect(recorder.results.single.usage, isNull);
  });

  for (final (mode, generate)
      in <(String, Stream<String> Function(LlamaEngine))>[
        ('token prompt', (engine) => engine.generateFromTokens([1])),
        ('infill', (engine) => engine.generateInfill(prefix: 'a', suffix: 'b')),
      ]) {
    test('$mode exposes usage on the stream and observer', () async {
      final recorder = _Observer();
      final stream = generate(
        await load(_UsageBackend(), observers: [recorder]),
      );
      expect(await stream.join(), 'partial');
      expect(rawGenerationUsage(stream), same(_usage));
      expect(recorder.results.single.usage, same(_usage));
    });
  }

  test('backend failure does not query stale raw usage', () async {
    final recorder = _Observer();
    final backend = _UsageBackend()..fail = true;
    final engine = await load(backend, observers: [recorder]);
    final stream = engine.generate('hello');
    await expectLater(
      stream.drain<void>(),
      throwsA(isA<LlamaInferenceException>()),
    );

    expect(rawGenerationUsage(stream), isNull);
    expect(backend.usageReads, 0);
    expect(recorder.results.single.error, isA<LlamaInferenceException>());
    expect(recorder.results.single.usage, isNull);
  });

  test(
    'engine cancellation preserves usage when the backend reaches EOF',
    () async {
      final recorder = _Observer();
      final backend = _UsageBackend()..hold = true;
      final engine = await load(backend, observers: [recorder]);
      final stream = engine.generate('hello');
      final done = stream.join();
      await backend.waiting.future;
      engine.cancelGeneration();
      backend.release.complete();
      expect(await done, 'partial');

      expect(rawGenerationUsage(stream), same(_usage));
      expect(backend.usageReads, 1);
      expect(recorder.results.single.cancelled, isTrue);
      expect(recorder.results.single.usage, same(_usage));
    },
  );
}

class _UsageBackend extends MockLlamaBackend
    implements
        BackendGenerationUsageReporting,
        BackendGenerationLimitReporting,
        BackendGenerationCapabilitiesSupport,
        BackendTokenPromptGeneration,
        BackendInfillGeneration {
  final waiting = Completer<void>();
  final release = Completer<void>();
  bool hold = false;
  bool fail = false;
  LlamaGenerationUsage? usage = _usage;
  BackendGenerationLimit? limit;
  int usageReads = 0;

  @override
  Future<BackendGenerationCapabilities> generationCapabilities() async =>
      const BackendGenerationCapabilities(
        presencePenalty: false,
        minP: false,
        thinkingBudget: false,
        tokenPromptGeneration: true,
        infill: true,
      );

  @override
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) => _emit();

  @override
  Stream<List<int>> generateFromTokens(
    int contextHandle,
    List<int> tokenIds,
    GenerationParams params,
  ) => _emit();

  @override
  Stream<List<int>> generateInfill(
    int contextHandle, {
    required String prefix,
    required String suffix,
    List<LlamaInfillContextChunk> extraContext = const [],
    String? repositoryName,
    String? filename,
    LlamaInfillPattern pattern = LlamaInfillPattern.prefixSuffixMiddle,
    required GenerationParams params,
  }) => _emit();

  Stream<List<int>> _emit() async* {
    yield utf8.encode('partial');
    if (hold) {
      waiting.complete();
      await release.future;
    }
    if (fail) throw StateError('generation failed');
  }

  @override
  LlamaGenerationUsage? generationUsageOf(Stream<List<int>> generation) {
    usageReads++;
    return usage;
  }

  @override
  BackendGenerationLimit? generationLimitOf(Stream<List<int>> generation) =>
      limit;
}

final class _NativeChatUsageBackend extends _UsageBackend
    implements BackendNativeChatGeneration {
  @override
  bool get supportsNativeChatGeneration => true;

  @override
  Stream<List<int>> generateChat(
    int contextHandle,
    List<LlamaChatMessage> messages,
    GenerationParams params, {
    List<ToolDefinition>? tools,
    ToolChoice toolChoice = ToolChoice.auto,
    bool parallelToolCalls = false,
    bool enableThinking = true,
    Map<String, dynamic>? chatTemplateKwargs,
    String? sourceLangCode,
    String? targetLangCode,
    DateTime? templateNow,
  }) => _emit();
}

final class _Observer extends LlamaEngineObserver {
  final results = <LlamaOperationResult>[];

  @override
  LlamaOperationObserver? onStart(LlamaOperation operation) =>
      operation is LlamaModelLoadOperation ? null : _Operation(results);
}

final class _Operation extends LlamaOperationObserver {
  _Operation(this.results);

  final List<LlamaOperationResult> results;

  @override
  void onEnd(LlamaOperationResult result) => results.add(result);
}
