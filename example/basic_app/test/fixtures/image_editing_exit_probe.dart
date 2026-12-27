import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

Future<void> main(List<String> args) async {
  final [path, backend, sizeText] = args;
  final size = int.parse(sizeText);
  final engine = await ImageGenerationEngine.load(
    ImageGenerationModel(ModelSource.path(path)),
    params: ImageModelParams(
      device: ComputeDevice.values.byName(backend),
      threads: Platform.isWindows ? 1 : 4,
    ),
  );
  final capabilities = await engine.capabilities;
  final task = await engine.generate(
    ImageEditingRequest(
      prompt: 'a wooden house',
      initialImage: ImageEditingPixels.rgb(
        width: size,
        height: size,
        pixels: Uint8List(size * size * 3),
      ),
      mask: ImageEditingPixels.mask(
        width: size,
        height: size,
        pixels: Uint8List(size * size)..fillRange(0, size * size ~/ 2, 255),
      ),
      strength: 0.5,
      steps: 20,
      seed: 42,
    ),
  );
  await task.events.firstWhere(
    (event) =>
        event is ImageGenerationProgressEvent &&
        event.phase == ImageGenerationPhase.sampling &&
        event.step > 0 &&
        event.step < event.steps,
  );
  stdout.writeln('EDITING_EXIT_REACHED ${capabilities.backendName}');
  await stdout.flush();
  // dart:io's exit bypasses the C++ static destructors under test.
  (Platform.isWindows
          ? DynamicLibrary.open('ucrtbase.dll')
          : DynamicLibrary.process())
      .lookupFunction<Void Function(Int), void Function(int)>('exit')(0);
  throw StateError('C exit returned.');
}
