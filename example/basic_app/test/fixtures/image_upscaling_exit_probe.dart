import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/llamadart.dart';

import 'image_upscaling_input.dart';

Future<void> main(List<String> args) async {
  final [model, backend] = args;
  final desktopX64 = !Platform.isMacOS;
  final engine = await ImageUpscalerEngine.load(
    ImageUpscalerModel(ModelSource.path(model)),
    params: ImageUpscalerParams(
      threads: desktopX64 ? 1 : 2,
      tileSize: desktopX64 ? null : 64,
      device: backend == 'cpu' ? ComputeDevice.cpu : ComputeDevice.gpu,
    ),
  );
  final capabilities = await engine.capabilities;
  final limit = capabilities.maxTileSize!;
  final pixels = backend == 'vulkan'
      ? upscaleInput(1024, 768)
      : desktopX64
      ? upscaleInput(limit + 1, limit)
      : upscaleInput(640, 480);
  final task = engine.startUpscale(ImageUpscaleRequest(image: pixels));
  final progress =
      await task.events.firstWhere(
            (event) =>
                event is ImageUpscaleProgressEvent &&
                event.completedTiles > 0 &&
                event.completedTiles < event.totalTiles,
          )
          as ImageUpscaleProgressEvent;
  if (desktopX64) {
    // The first full tile is done. Let the worker enter the second tile.
    final finished = await Future.any([
      task.done.then((_) => true),
      Future<bool>.delayed(const Duration(milliseconds: 200), () => false),
    ]);
    if (finished) throw StateError('The second tile finished before exit.');
  }
  stdout.writeln(
    'UPSCALE_EXIT_REACHED ${capabilities.backendName} '
    'tile=${desktopX64 ? limit : 64} threads=${desktopX64 ? 1 : 2} '
    'progress=${progress.completedTiles}/${progress.totalTiles}',
  );
  await stdout.flush();
  // dart:io's exit bypasses the C++ static destructors under test.
  final cExit =
      (Platform.isWindows
              ? DynamicLibrary.open('ucrtbase.dll')
              : DynamicLibrary.process())
          .lookupFunction<Void Function(Int), void Function(int)>('exit');
  cExit(0);
  throw StateError('C exit returned.');
}
