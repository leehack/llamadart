import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

void main() {
  test('LiteRT-LM ASR config keeps bounded streaming defaults', () {
    const config = LiteRtLmAsrRuntimeConfig(
      modelPath: '/models/moonshine.tflite',
      tokenizerPath: '/models/tokenizer.json',
      modelPreset: LiteRtLmAsrModelPreset.moonshineTiny,
    );

    expect(config.backend, LiteRtLmAsrBackend.cpu);
    expect(LiteRtLmAsrBackend.values, [LiteRtLmAsrBackend.cpu]);
    expect(config.numberOfThreads, 4);
    expect(config.maxBufferedAudio, const Duration(seconds: 30));
    expect(config.overlapRatio, 0.4);
  });

  test('LiteRT-LM ASR source config names its files as the runtime paths', () {
    final config = LiteRtLmAsrRuntimeConfig.source(
      model: ModelSource.path('/models/moonshine.tflite'),
      tokenizer: ModelSource.parse('https://example.com/tokenizer.json'),
      modelPreset: LiteRtLmAsrModelPreset.moonshineTiny,
      numberOfThreads: 2,
    );

    expect(config.model!.path, '/models/moonshine.tflite');
    expect(config.modelPath, '/models/moonshine.tflite');
    expect(config.tokenizerPath, 'https://example.com/tokenizer.json');
    expect(config.numberOfThreads, 2);
    expect(config.overlapRatio, 0.4);
  });

  test('LiteRT-LM ASR updates default to non-final', () {
    const update = LiteRtLmAsrProcessResult(
      state: LiteRtLmAsrProcessState.update,
    );
    expect(update.isFinal, isFalse);
  });
}
