import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

/// A white house outline or diagonal cross on black. At 256 pixels the
/// three-pixel strokes match the SD 1.x direct-C fixture.
Uint8List controlNetEdges(int size, {bool cross = false, int stroke = 3}) {
  final rgb = Uint8List(size * size * 3);
  void line(int x0, int y0, int x1, int y1) {
    x0 = x0 * size ~/ 256;
    y0 = y0 * size ~/ 256;
    x1 = x1 * size ~/ 256;
    y1 = y1 * size ~/ 256;
    final steps = (x1 - x0).abs() > (y1 - y0).abs()
        ? (x1 - x0).abs()
        : (y1 - y0).abs();
    for (var i = 0; i <= steps; i++) {
      final x = x0 + (x1 - x0) * i ~/ steps;
      final y = y0 + (y1 - y0) * i ~/ steps;
      for (var dy = -(stroke ~/ 2); dy < (stroke + 1) ~/ 2; dy++) {
        for (var dx = -(stroke ~/ 2); dx < (stroke + 1) ~/ 2; dx++) {
          final px = x + dx;
          final py = y + dy;
          if (px < 0 || py < 0 || px >= size || py >= size) continue;
          rgb.fillRange((py * size + px) * 3, (py * size + px) * 3 + 3, 255);
        }
      }
    }
  }

  if (!cross) {
    line(64, 224, 192, 224);
    line(64, 224, 64, 128);
    line(192, 224, 192, 128);
    line(56, 128, 128, 56);
    line(128, 56, 200, 128);
    line(56, 128, 200, 128);
  } else {
    line(16, 16, 240, 240);
    line(240, 16, 16, 240);
  }
  return rgb;
}

double controlNetMae(GeneratedImage a, GeneratedImage b) {
  var sum = 0;
  for (var i = 0; i < a.pixels.length; i++) {
    sum += (a.pixels[i] - b.pixels[i]).abs();
  }
  return sum / a.pixels.length;
}

/// Mean luminance gradient of [image] on the white pixels of [edges] minus
/// its mean gradient elsewhere.
double controlNetEdgeContrast(GeneratedImage image, Uint8List edges) {
  final size = image.width;
  double luma(int x, int y) {
    final i = (y * size + x) * 3;
    return 0.299 * image.pixels[i] +
        0.587 * image.pixels[i + 1] +
        0.114 * image.pixels[i + 2];
  }

  var onSum = 0.0;
  var onCount = 0;
  var offSum = 0.0;
  var offCount = 0;
  for (var y = 1; y < size - 1; y++) {
    for (var x = 1; x < size - 1; x++) {
      final gradient =
          (luma(x + 1, y) - luma(x - 1, y)).abs() +
          (luma(x, y + 1) - luma(x, y - 1)).abs();
      if (edges[(y * size + x) * 3] == 255) {
        onSum += gradient;
        onCount++;
      } else {
        offSum += gradient;
        offCount++;
      }
    }
  }
  return onSum / onCount - offSum / offCount;
}

const unionPrompt =
    'a small wooden house in a green meadow, detailed illustration';
const unionSeed = 42;
const unionCfg = 6.0;
const unionCpuThreads = 8;

Future<ImageGenerationEngine> loadControlNetUnion(
  String model,
  String controlNet, {
  required bool metal,
}) => ImageGenerationEngine.load(
  ImageGenerationModel(
    ModelSource.path(model),
    components: [ImageModelComponent.auto(ModelSource.path(controlNet))],
  ),
  params: ImageModelParams(
    device: metal ? ComputeDevice.gpu : ComputeDevice.cpu,
    threads: metal ? 0 : unionCpuThreads,
  ),
);

ControlNetImageGenerationRequest unionControlRequest(
  ImageEditingPixels image,
  int steps,
  ImageControlNetType? type, {
  double strength = 1,
}) => ControlNetImageGenerationRequest(
  prompt: unionPrompt,
  steps: steps,
  guidanceScale: unionCfg,
  seed: unionSeed,
  sampler: ImageGenerationSampler.euler,
  scheduler: ImageGenerationScheduler.discrete,
  control: ImageControlNetCondition(
    image: image,
    strength: strength,
    type: type,
  ),
);
