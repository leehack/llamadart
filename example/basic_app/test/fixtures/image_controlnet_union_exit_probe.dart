import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/llamadart.dart';

import 'image_controlnet_inputs.dart';

Future<void> main(List<String> args) async {
  final [model, controlNet, mode] = args;
  final engine = await loadControlNetUnion(model, controlNet, metal: true);
  final caps = await engine.capabilities;
  if (caps.backendName?.startsWith('MTL') != true ||
      !caps.supportedControlNetTypes.contains(ImageControlNetType.canny)) {
    throw StateError('Expected a loaded SDXL ControlNet Union on Metal.');
  }
  if (mode == 'sampling') {
    const size = 1024;
    final task = await engine.generate(
      unionControlRequest(
        ImageEditingPixels.rgb(
          width: size,
          height: size,
          pixels: controlNetEdges(size, stroke: 6),
        ),
        20,
        ImageControlNetType.canny,
      ),
    );
    await task.events.firstWhere(
      (event) =>
          event is ImageGenerationProgressEvent &&
          event.phase == ImageGenerationPhase.sampling &&
          event.step > 0,
    );
  }
  stdout.writeln('UNION_EXIT_REACHED $mode ${caps.backendName}');
  await stdout.flush();
  // dart:io exit bypasses the C++ static destructors under test.
  DynamicLibrary.process()
      .lookupFunction<Void Function(Int), void Function(int)>('exit')(0);
  throw StateError('C exit returned.');
}
