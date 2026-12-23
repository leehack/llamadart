import 'dart:io';

import 'package:llamadart/llamadart.dart';

/// Saves the last available sampling projection and the final decoded image.
Future<void> main(List<String> args) async {
  final device = switch (args.elementAtOrNull(2)) {
    'gpu' => ComputeDevice.gpu,
    null || 'cpu' => ComputeDevice.cpu,
    _ => null,
  };
  if (args.length < 2 || args.length > 3 || device == null) {
    stderr.writeln(
      'Usage: image_sampling_previews.dart CHECKPOINT OUTPUT_PREFIX [cpu|gpu]',
    );
    exitCode = 64;
    return;
  }
  final engine = await ImageGenerationEngine.load(
    ImageGenerationModel(ModelSource.path(args[0])),
    params: ImageModelParams(device: device, threads: 2),
  );
  try {
    final capabilities = await engine.capabilities;
    stdout.writeln(
      '${capabilities.modelVersion} on ${capabilities.backendName}: '
      'sampling previews supported = ${capabilities.supportsSamplingPreviews}',
    );
    final task = await engine.generate(
      const PreviewImageGenerationRequest(
        prompt: 'a red fox in a snowy forest, photograph',
        width: 512,
        height: 512,
        steps: 4,
        guidanceScale: 1,
        seed: 42,
        preview: ImagePreviewOptions(interval: 2),
      ),
    );
    ImageGenerationPreview? latest;
    await for (final frame in task.previews) {
      latest = frame;
      stdout.writeln(
        'Sample ${frame.step}/${frame.steps}, frame ${frame.sequence}, '
        '${frame.droppedCount} dropped',
      );
    }
    final preview = latest;
    if (preview != null) {
      await File('${args[1]}-preview.png').writeAsBytes(preview.toPng());
    } else {
      stdout.writeln('Generation finished without a preview frame.');
    }
    await File(
      '${args[1]}.png',
    ).writeAsBytes((await task.result).images.single.toPng());
  } finally {
    await engine.dispose();
  }
}
