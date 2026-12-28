import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/llamadart.dart';

Future<void> main(List<String> args) async {
  final [model, lora, device] = args;
  final engine = await ImageGenerationEngine.load(
    ImageGenerationModel(
      ModelSource.path(model),
      loras: [ImageLoraAdapter(ModelSource.path(lora), id: 'lcm')],
    ),
    params: ImageModelParams(
      device: ComputeDevice.values.byName(device),
      threads: 4,
    ),
  );
  final capabilities = await engine.capabilities;
  final task = await engine.generate(
    const LoraImageGenerationRequest(
      prompt: 'a red apple on a wooden table, photograph',
      loras: [ImageLoraWeight('lcm', 1)],
      width: 256,
      height: 256,
      steps: 32,
      guidanceScale: 1,
      seed: 42,
      sampler: ImageGenerationSampler.lcm,
      scheduler: ImageGenerationScheduler.discrete,
    ),
  );
  await for (final event in task.events) {
    if (event case ImageGenerationProgressEvent(
      phase: ImageGenerationPhase.sampling,
      :final step,
      :final steps,
    ) when step > 0 && step < steps) {
      stdout.writeln(
        'LORA_EXIT_REACHED ${capabilities.backendName} $step/$steps',
      );
      await stdout.flush();
      // dart:io exit bypasses the native destructors under test.
      final cExit =
          (Platform.isWindows
                  ? DynamicLibrary.open('ucrtbase.dll')
                  : DynamicLibrary.process())
              .lookupFunction<Void Function(Int), void Function(int)>('exit');
      cExit(0);
      throw StateError('C exit returned');
    }
  }
  throw StateError('LoRA sampling ended before C exit');
}
