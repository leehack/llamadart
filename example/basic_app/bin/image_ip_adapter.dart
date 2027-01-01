import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

Future<void> main(List<String> args) async {
  if (args.length != 4) {
    stderr.writeln(
      'Usage: image_ip_adapter.dart CHECKPOINT ADAPTER VISION_ENCODER OUTPUT.png\n'
      'ADAPTER is a classic or Plus SD 1.5 IP-Adapter.',
    );
    exitCode = 64;
    return;
  }

  final engine = await ImageGenerationEngine.load(
    ImageGenerationModel(
      ModelSource.path(args[0]),
      components: [
        ImageModelComponent.auto(ModelSource.path(args[1])),
        ImageModelComponent.auto(ModelSource.path(args[2])),
      ],
    ),
  );
  try {
    // A procedural reference. For a photo, decode it and composite alpha
    // before passing the interleaved RGB bytes to ImageIpAdapterPixels.rgb.
    const size = 224;
    final rgb = Uint8List(size * size * 3);
    for (var offset = 0; offset < rgb.length; offset += 3) {
      final x = offset ~/ 3 % size;
      rgb[offset] = 220;
      rgb[offset + 1] = (x ~/ 28).isOdd ? 40 : 160;
      rgb[offset + 2] = 20;
    }
    final result = await engine.generateImage(
      IpAdapterImageGenerationRequest(
        prompt: 'a lighthouse, photograph',
        ipAdapter: ImageIpAdapterCondition(
          image: ImageIpAdapterPixels.rgb(
            width: size,
            height: size,
            pixels: rgb,
          ),
          strength: 0.8,
        ),
        seed: 42,
        sampler: ImageGenerationSampler.euler,
        scheduler: ImageGenerationScheduler.discrete,
      ),
    );
    await File(args[3]).writeAsBytes(result.images.single.toPng());
  } finally {
    await engine.dispose();
  }
}
