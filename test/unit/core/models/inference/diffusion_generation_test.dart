import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../engine/engine_test.dart' show MockLlamaBackend;

void main() {
  test('engine forwards raw prompts and replacement snapshots', () async {
    final backend = _DiffusionBackend();
    final engine = LlamaEngine(backend);
    addTearDown(engine.dispose);
    expect((await engine.capabilities).supportsDiffusionGeneration, isFalse);
    await engine.loadModel('diffusion.gguf');
    expect((await engine.capabilities).supportsDiffusionGeneration, isTrue);
    const params = DiffusionGenerationParams(
      schedule: DiffusionSchedule.timestep(epsilon: 0.01),
    );
    final progress = await engine
        .generateDiffusion('raw prompt', params: params)
        .toList();
    expect(backend.prompt, 'raw prompt');
    expect(backend.params, same(params));
    expect(progress.map((value) => value.text), ['world', 'hello world']);
    expect(progress.map((value) => value.isFinal), [false, true]);
  });

  test(
    'backend without diffusion reports the native floor on the stream',
    () async {
      final backend = MockLlamaBackend();
      final engine = LlamaEngine(backend);
      addTearDown(engine.dispose);
      await engine.loadModel('model.gguf');
      expect((await engine.capabilities).supportsDiffusionGeneration, isFalse);
      await expectLater(
        engine.generateDiffusion('prompt'),
        emitsInOrder([
          emitsError(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              allOf(contains('v1.2.0-6'), contains('Web and LiteRT-LM')),
            ),
          ),
          emitsDone,
        ]),
      );
      expect(backend.lastGenerationPrompt, isNull);
    },
  );
}

class _DiffusionBackend extends MockLlamaBackend
    implements BackendDiffusionGeneration {
  String? prompt;
  DiffusionGenerationParams? params;

  @override
  Future<bool> supportsDiffusionGeneration(int contextHandle) async => true;

  @override
  Stream<DiffusionGenerationUpdate> generateDiffusion(
    int contextHandle,
    String prompt,
    DiffusionGenerationParams params,
  ) async* {
    this.prompt = prompt;
    this.params = params;
    yield const DiffusionGenerationUpdate(
      step: 1,
      totalSteps: 2,
      text: 'world',
      maskedTokens: 1,
      isFinal: false,
    );
    yield const DiffusionGenerationUpdate(
      step: 2,
      totalSteps: 2,
      text: 'hello world',
      maskedTokens: 0,
      isFinal: true,
    );
  }
}
