import 'dart:io';

import 'package:llamadart/llamadart.dart';

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    stderr.writeln(
      'Usage: dart run bin/local_diffusers.dart <directory> <output.png>',
    );
    exitCode = 64;
    return;
  }

  final engine = await ImageGenerationEngine.load(
    ImageGenerationModel.localDiffusersDirectory(args[0]),
    params: const ImageModelParams(device: ComputeDevice.cpu, threads: 2),
  );
  try {
    final family = (await engine.capabilities).modelVersion;
    final tiny = family == 'SDXS (512-DS)';
    final size = family == 'SDXL' ? 1024 : 512;
    final result = await engine.generateImage(
      ImageGenerationRequest(
        prompt: 'A red fox in autumn leaves',
        width: size,
        height: size,
        seed: 42,
        steps: tiny ? 1 : 20,
        guidanceScale: tiny ? 1 : 7,
        sampler: ImageGenerationSampler.euler,
        scheduler: ImageGenerationScheduler.discrete,
      ),
    );
    await File(args[1]).writeAsBytes(result.images.single.toPng());
  } finally {
    await engine.dispose();
  }
}
