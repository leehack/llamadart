import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/webgpu/interop.dart';
import 'package:llamadart/src/backends/webgpu/webgpu_backend.dart';

const _cacheName = 'llamadart-webgpu-model-cache-v1';

void main() {
  globalContext['runSafariCacheWarmReload'] = ((JSObject options) => _run(
    options,
  ).toJS).toJS;
}

Future<JSString> _run(JSObject options) async {
  final phase = (options['phase'] as JSString).toDart;
  final modelUrl = (options['modelUrl'] as JSString).toDart;
  final projectorUrl = (options['projectorUrl'] as JSString).toDart;
  final gpu = (options['gpu'] as JSBoolean).toDart;
  try {
    final result = switch (phase) {
      'cold' || 'cached' => await _checkCache(
        modelUrl,
        projectorUrl,
        prefetch: phase == 'cold',
      ),
      'direct' || 'worker' => await _load(
        modelUrl,
        projectorUrl,
        gpu: gpu,
        worker: phase == 'worker',
      ),
      _ => throw ArgumentError.value(phase, 'phase'),
    };
    return jsonEncode(result).toJS;
  } catch (error) {
    return jsonEncode({'error': error.toString()}).toJS;
  }
}

LlamaWebGpuBridge _createBridge(
  WebGpuBridgeConfig config, {
  required bool worker,
}) {
  config['disableWorker'] = (!worker).toJS;
  return LlamaWebGpuBridge(config);
}

Future<Map<String, bool>> _checkCache(
  String modelUrl,
  String projectorUrl, {
  required bool prefetch,
}) async {
  final bridge = _createBridge(WebGpuBridgeConfig(), worker: false);
  try {
    final cacheOptions = WebGpuCacheOptions(
      useCache: true,
      cacheName: _cacheName.toJS,
    );
    final queryOptions = WebGpuCacheQueryOptions(cacheName: _cacheName);
    if (prefetch) {
      for (final url in [modelUrl, projectorUrl]) {
        await bridge.evictModelFromCache(url, cacheOptions)?.toDart;
        await bridge.prefetchModelToCache(url, cacheOptions)?.toDart;
      }
    }

    Future<bool> cached(String url) async {
      final result = await bridge.isModelCached(url, queryOptions)?.toDart;
      return result.isA<JSBoolean>() && (result as JSBoolean).toDart;
    }

    return {
      'model': await cached(modelUrl),
      'mmproj': await cached(projectorUrl),
    };
  } finally {
    await bridge.dispose()?.toDart;
  }
}

Future<Map<String, Object?>> _load(
  String modelUrl,
  String projectorUrl, {
  required bool gpu,
  required bool worker,
}) async {
  final backend = WebGpuLlamaBackend(
    bridgeFactory: ([config]) =>
        _createBridge(config ?? WebGpuBridgeConfig(), worker: worker),
  );
  final engine = LlamaEngine(backend);
  try {
    await engine.setModel(
      LlamaModel(
        ModelSource.parse(modelUrl),
        projector: ModelSource.parse(projectorUrl),
      ),
      params: LlamaCppModelParams(
        contextSize: 512,
        device: gpu ? ComputeDevice.gpu : ComputeDevice.cpu,
        gpuLayers: gpu ? ModelParams.maxGpuLayers : 0,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    final metadata = await engine.getMetadata();
    return {
      'supportsVision': await engine.supportsVision,
      'supportsAudio': await engine.supportsAudio,
      'tokenCount': (await engine.tokenize('Hello')).length,
      'isGpuActive': await backend.isGpuSupported(),
      for (final key in [
        'execution',
        'worker_fallback_reason',
        'core_variant',
        'model_source',
        'model_cache_state',
        'runtime_notes',
        'mmproj_loaded',
        'backends',
        'n_gpu_layers',
      ])
        key: metadata['llamadart.webgpu.$key'],
    };
  } finally {
    await engine.dispose();
  }
}
