import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/llamadart.dart';

void main() {
  globalContext['runJsBackedModelStaging'] = ((JSObject options) => _run(
    options,
  ).toJS).toJS;
}

Future<JSString> _run(JSObject options) async {
  final modelUrl = (options['modelUrl'] as JSString).toDart;
  final mmprojUrl = (options['mmprojUrl'] as JSString?)?.toDart;
  final staging = (options['jsBackedModelStaging'] as JSBoolean?)?.toDart;
  final preferMemory64 = (options['preferMemory64'] as JSBoolean).toDart;
  final modelBytesHint = (options['modelBytesHint'] as JSNumber?)?.toDartInt;
  final gpu = (options['gpu'] as JSBoolean).toDart;
  final reuse = (options['reuse'] as JSBoolean).toDart;
  final prompt = (options['prompt'] as JSString?)?.toDart;
  final model = LlamaModel(ModelSource.parse(modelUrl));
  final params = LlamaCppModelParams(
    contextSize: 512,
    batchSize: prompt == null ? 0 : 4,
    microBatchSize: prompt == null ? 0 : 4,
    device: gpu ? ComputeDevice.gpu : ComputeDevice.cpu,
    gpuLayers: gpu ? ModelParams.maxGpuLayers : 0,
    numberOfThreads: 2,
    numberOfThreadsBatch: 2,
    preferMemory64: preferMemory64,
    modelBytesHint: modelBytesHint,
    jsBackedModelStaging: staging,
  );

  final engine = LlamaEngine(LlamaBackend());
  try {
    Future<Map<String, String?>> loadAndGenerate() async {
      await engine.setModel(model, params: params);
      if (mmprojUrl != null) {
        await engine.loadMultimodalProjectorSource(
          ModelSource.parse(mmprojUrl),
        );
      }
      final output = await engine
          .generate(
            prompt ?? 'Once upon a time',
            params: GenerationParams(
              maxTokens: prompt == null ? 8 : 1,
              temp: 0,
              seed: 7,
            ),
          )
          .join();
      final metadata = await engine.getMetadata();
      return {
        'output': output,
        for (final key in [
          'core_variant',
          'execution',
          'worker_fallback_reason',
          'runtime_notes',
          'model_bytes',
          'model_source',
          'mmproj_loaded',
          'backends',
        ])
          key: metadata['llamadart.webgpu.$key'],
      };
    }

    final first = await loadAndGenerate();
    if (!reuse) return jsonEncode(first).toJS;
    await engine.unloadModel();
    return jsonEncode({...first, 'reloaded': await loadAndGenerate()}).toJS;
  } on LlamaUnsupportedException catch (error) {
    return jsonEncode({'unsupported': error.message}).toJS;
  } on LlamaModelException catch (error) {
    return jsonEncode({'model_error': error.toString()}).toJS;
  } catch (error) {
    return jsonEncode({'error': error.toString()}).toJS;
  } finally {
    await engine.dispose();
  }
}
