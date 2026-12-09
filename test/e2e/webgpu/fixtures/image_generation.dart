import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/llamadart.dart';

ImageGenerationRequest _request(int steps) => ImageGenerationRequest(
  prompt: 'a red fox in autumn leaves',
  width: 512,
  height: 512,
  steps: steps,
  guidanceScale: 1,
  seed: 42,
);

void main() {
  globalContext['runImageGeneration'] = ((String modelUrl) => _run(
    modelUrl,
    null,
    1,
  ).toJS).toJS;
  globalContext['runImageGenerationModel'] =
      ((String modelUrl, String? taesdUrl, int steps) => _run(
        modelUrl,
        taesdUrl,
        steps,
      ).toJS).toJS;
  globalContext['runImageGenerationUnsupported'] =
      ((String modelUrl) => _unsupported(modelUrl).toJS).toJS;
}

Future<JSString> _run(String modelUrl, String? taesdUrl, int steps) async {
  final request = _request(steps);
  final report = <String, Object?>{};
  try {
    final runtime = await ImageGenerationEngine.checkRuntime();
    report['runtime'] = {
      'supported': runtime.isSupported,
      'reason': runtime.unsupportedReason,
      'backend': runtime.backendName,
      'devices': runtime.deviceNames,
      'version': runtime.runtimeVersion,
    };
    final model = ImageGenerationModel(
      ModelSource.url(Uri.parse(modelUrl)),
      components: [
        if (taesdUrl != null && taesdUrl.isNotEmpty)
          ImageModelComponent.auto(ModelSource.url(Uri.parse(taesdUrl))),
      ],
    );
    final loadWatch = Stopwatch()..start();
    var engine = await ImageGenerationEngine.load(model);
    report['firstLoadMs'] = loadWatch.elapsedMilliseconds;
    try {
      final first = await engine.generateImage(request);
      report['first'] = _image(first);
      final second = await engine.generateImage(request);
      report['warm'] = _image(second);

      // Four steps leave a step boundary to stop at.
      final task = await engine.generate(_request(4));
      final sampled = <int>[];
      final listening = task.events.listen((event) {
        if (event is ImageGenerationProgressEvent &&
            event.phase == ImageGenerationPhase.sampling) {
          sampled.add(event.step);
          if (event.step >= 1) task.cancel();
        }
      }).asFuture<void>();
      final completion = await task.done;
      await listening;
      report['cancel'] = {
        'state': completion.state.name,
        'sampledSteps': sampled,
      };
      final after = await engine.generateImage(request);
      report['afterCancel'] = _image(after);
    } finally {
      await engine.dispose();
    }

    final reloadWatch = Stopwatch()..start();
    engine = await ImageGenerationEngine.load(model);
    report['reloadMs'] = reloadWatch.elapsedMilliseconds;
    try {
      report['reloaded'] = _image(await engine.generateImage(request));
    } finally {
      await engine.dispose();
    }
  } catch (error) {
    report['error'] = '${error.runtimeType}: $error';
  }
  return jsonEncode(report).toJS;
}

Future<JSString> _unsupported(String modelUrl) async {
  final report = <String, Object?>{};
  try {
    final runtime = await ImageGenerationEngine.checkRuntime();
    report['supported'] = runtime.isSupported;
    report['reason'] = runtime.unsupportedReason;
    await ImageGenerationEngine.load(
      ImageGenerationModel(ModelSource.url(Uri.parse(modelUrl))),
    );
    report['loaded'] = true;
  } on LlamaUnsupportedException catch (error) {
    report['unsupportedLoad'] = error.message;
  } catch (error) {
    report['error'] = '${error.runtimeType}: $error';
  }
  return jsonEncode(report).toJS;
}

Map<String, Object?> _image(ImageGenerationResult result) {
  final image = result.images.single;
  return {
    'width': image.width,
    'height': image.height,
    'channels': image.channels,
    'seed': result.seed,
    'elapsedMs': result.elapsed.inMilliseconds,
    'pixels': base64Encode(image.pixels),
  };
}
