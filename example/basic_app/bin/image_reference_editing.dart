import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

/// Run: dart run bin/image_reference_editing.dart
/// flux-2-klein-4b-Q4_0.gguf Qwen3-4B-Q4_K_M.gguf flux2-vae.safetensors output.png
Future<void> main(List<String> arguments) async {
  if (arguments.length != 4) {
    stderr.writeln(
      'Usage: image_reference_editing.dart KLEIN_TRANSFORMER QWEN3_4B '
      'FLUX2_VAE OUTPUT.png',
    );
    exitCode = 64;
    return;
  }
  // A decoded reference: a red disk on a light gray background. Crop or
  // resize real photos to the output size first.
  const size = 512;
  final rgb = Uint8List(size * size * 3);
  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final inside = (x - 256) * (x - 256) + (y - 256) * (y - 256) <= 14400;
      rgb.setAll((y * size + x) * 3, inside ? [200, 30, 30] : [225, 225, 225]);
    }
  }
  final engine = await ImageGenerationEngine.load(
    ImageGenerationModel(
      ModelSource.path(arguments[0]),
      components: [
        for (final path in arguments.sublist(1, 3))
          ImageModelComponent.auto(ModelSource.path(path)),
      ],
    ),
    params: const ImageModelParams(device: ComputeDevice.gpu, threads: 2),
  );
  try {
    const recipe = ImageReferenceEditingRecipe.flux2Klein;
    if (!(await engine.capabilities).supportedReferenceEditingRecipes.contains(
      recipe,
    )) {
      throw LlamaUnsupportedException(
        'Use the distilled FLUX.2 klein 4B transformer with Qwen3-4B and the '
        'standard FLUX.2 VAE on macOS arm64 Metal or Linux or Windows x64 Vulkan.',
      );
    }
    final result = await engine.generateImage(
      ReferenceImageEditingRequest(
        prompt: 'Change the red circle to blue.',
        recipe: recipe,
        references: [
          ImageEditingPixels.rgb(width: size, height: size, pixels: rgb),
        ],
        steps: 4,
        guidanceScale: 1,
        seed: 42,
      ),
    );
    await File(arguments[3]).writeAsBytes(result.images.single.toPng());
  } finally {
    await engine.dispose();
  }
}
