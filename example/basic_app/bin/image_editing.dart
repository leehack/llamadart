import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

/// Run: dart run bin/image_editing.dart /path/to/checkpoint output.png
Future<void> main(List<String> arguments) async {
  final cpu = arguments.length == 3 && arguments.last == '--cpu';
  if (arguments.length != 2 && !cpu) {
    stderr.writeln('Usage: image_editing.dart CHECKPOINT OUTPUT.png [--cpu]');
    exitCode = 64;
    return;
  }
  const size = 256;
  final rgb = Uint8List(size * size * 3);
  final mask = Uint8List(size * size);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final i = y * size + x;
      rgb[i * 3] = x;
      rgb[i * 3 + 1] = y;
      rgb[i * 3 + 2] = 128;
      mask[i] = x < size ~/ 2 ? 255 : 0;
    }
  }
  final engine = await ImageGenerationEngine.load(
    ImageGenerationModel(ModelSource.path(arguments[0])),
    params: cpu
        ? const ImageModelParams(device: ComputeDevice.cpu)
        : const ImageModelParams(),
  );
  try {
    final caps = await engine.capabilities;
    if (!caps.supportsImageEditing) {
      throw LlamaUnsupportedException(
        'Image editing is unavailable for ${caps.modelVersion ?? 'this model'} '
        'on ${caps.backendName}. Use an SD 1.x or SD 2.x checkpoint with an '
        'embedded full VAE on macOS CPU or Metal, Windows x64 CPU or Vulkan, '
        'or Linux x64 with --cpu.',
      );
    }
    final result = await engine.generateImage(
      ImageEditingRequest(
        prompt: 'a colorful painting of a small wooden house in a green meadow',
        initialImage: ImageEditingPixels.rgb(
          width: size,
          height: size,
          pixels: rgb,
        ),
        mask: ImageEditingPixels.mask(width: size, height: size, pixels: mask),
        strength: 0.75,
        steps: 4,
        guidanceScale: 1,
        seed: 42,
        sampler: ImageGenerationSampler.euler,
        scheduler: ImageGenerationScheduler.discrete,
      ),
    );
    await File(arguments[1]).writeAsBytes(result.images.single.toPng());
  } finally {
    await engine.dispose();
  }
}
