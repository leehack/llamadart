@TestOn('vm')
library;

import 'package:genkit_llamadart/genkit_llamadart.dart';
import 'package:llamadart/llamadart.dart' as llama;
import 'package:test/test.dart';

import '../../core/runtime/test_support/fake_runtime.dart';

void main() {
  test(
    'custom cache runtimes reject before model or filesystem access',
    () async {
      final runtime = FakeRuntime();
      final pool = LlamaDartRuntimePool(
        model: const LlamaModelDefinition(
          name: 'guard',
          modelPath: '/SECRET/missing.gguf',
        ),
        runtimeFactory: () => runtime,
        enablePromptCache: true,
        enablePromptCacheExport: true,
      );
      addTearDown(pool.close);
      await expectLater(
        pool.open(),
        throwsA(
          predicate<Object>(
            (e) =>
                e is LlamaUnsupportedException &&
                !e.toString().contains('SECRET'),
          ),
        ),
      );
      expect(runtime.initializeCount, 0);
      expect(runtime.disposeCount, 1);
    },
  );

  for (final model in [
    const LlamaModelDefinition(
      name: 'litert',
      modelPath: '/SECRET/missing.litertlm',
    ),
    const LlamaModelDefinition(
      name: 'projector',
      modelPath: '/SECRET/missing.gguf',
      mmprojPath: '/SECRET/missing-projector.gguf',
    ),
    LlamaModelDefinition(
      name: 'lora',
      modelPath: '/SECRET/missing.gguf',
      modelParams: llama.ModelParams(
        loras: [
          llama.LoraAdapterConfig.source(
            llama.ModelSource.path('/SECRET/missing-lora.gguf'),
          ),
        ],
      ),
    ),
  ]) {
    test('${model.name} refuses export before model access', () async {
      final pool = LlamaDartRuntimePool(
        model: model,
        enablePromptCache: true,
        enablePromptCacheExport: true,
      );
      addTearDown(pool.close);
      await expectLater(
        pool.open(),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.toString(),
            'redacted',
            isNot(contains('SECRET')),
          ),
        ),
      );
    });
  }

  test('disabled prompt caches never evaluate custom runtimes', () async {
    final runtime = FakeRuntime()
      ..capabilitySnapshot = const llama.LlamaEngineCapabilities(
        isSupported: true,
        runtime: llama.LlamaRuntime.llamaCpp,
      );
    final pool = LlamaDartRuntimePool(
      model: const LlamaModelDefinition(
        name: 'guard',
        modelPath: '/SECRET/missing.gguf',
      ),
      runtimeFactory: () => runtime,
    );
    addTearDown(pool.close);
    final owner = await pool.open();
    await expectLater(
      owner.cachePrompt('never evaluates'),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    expect(runtime.generateCallCount, 0);
    expect(runtime.disposeCount, 1);
  });
}
