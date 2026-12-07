import 'dart:io';

import 'package:llamadart/llamadart.dart';

/// Run: dart run bin/image_lora.dart /path/to/sd15.safetensors
/// /path/to/lcm-lora-sdv1-5.safetensors output.png
///
/// Generates one 512x512 image in four LCM steps with the LCM-LoRA applied.
Future<void> main(List<String> arguments) async {
  if (arguments.length != 3) {
    stderr.writeln('Usage: image_lora.dart CHECKPOINT LORA OUTPUT.png');
    exitCode = 64;
    return;
  }
  final engine = await ImageGenerationEngine.load(
    ImageGenerationModel(
      ModelSource.path(arguments[0]),
      loras: [ImageLoraAdapter(ModelSource.path(arguments[1]), id: 'lcm')],
    ),
    params: const ImageModelParams(device: ComputeDevice.cpu, threads: 4),
  );
  try {
    if (!(await engine.capabilities).supportsLoras) {
      throw LlamaUnsupportedException('Use the Linux x64 SD 1.x LoRA recipe.');
    }
    final result = await engine.generateImage(
      const LoraImageGenerationRequest(
        prompt: 'a red apple on a wooden table, photograph',
        loras: [ImageLoraWeight('lcm', 1)],
        steps: 4,
        guidanceScale: 1,
        seed: 42,
        sampler: ImageGenerationSampler.lcm,
        scheduler: ImageGenerationScheduler.discrete,
      ),
    );
    await File(arguments[2]).writeAsBytes(result.images.single.toPng());
  } on LlamaImageLoraException catch (error) {
    stderr.writeln('LoRA ${error.loraId} changes nothing: ${error.message}');
    exitCode = 1;
  } finally {
    await engine.dispose();
  }
}
