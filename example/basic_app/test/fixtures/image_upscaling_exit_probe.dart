import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/llamadart.dart';

import 'image_upscaling_input.dart';

Future<void> main(List<String> args) async {
  final [model, backend] = args;
  final engine = await ImageUpscalerEngine.load(
    ImageUpscalerModel(ModelSource.path(model)),
    params: ImageUpscalerParams(
      threads: 2,
      tileSize: 64,
      device: backend == 'cpu' ? ComputeDevice.cpu : ComputeDevice.gpu,
    ),
  );
  final task = engine.startUpscale(
    ImageUpscaleRequest(image: upscaleInput(640, 480)),
  );
  await task.events.firstWhere(
    (event) => event is ImageUpscaleProgressEvent && event.completedTiles == 0,
  );
  stdout.writeln(
    'UPSCALE_EXIT_REACHED ${(await engine.capabilities).backendName}',
  );
  await stdout.flush();
  // dart:io's exit bypasses the C++ static destructors under test.
  final cExit = DynamicLibrary.process()
      .lookupFunction<Void Function(Int), void Function(int)>('exit');
  cExit(0);
  throw StateError('C exit returned.');
}
