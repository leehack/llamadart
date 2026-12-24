import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

const _params = ModelParams(
  device: ComputeDevice.cpu,
  gpuLayers: 0,
  contextSize: 512,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
  preferMemory64: false,
);
const _greedy = GenerationParams(maxTokens: 8, temp: 0, topK: 1, seed: 7);
const _prompt = 'Once upon a time in a quiet land';
const _continuation = '$_prompt there lived';
const _volatile = '/volatile.state';

void main() {
  globalContext['saveState'] = ((String url) => _save(url).toJS).toJS;
  globalContext['restoreState'] = ((String url, JSObject snapshot) => _restore(
    url,
    snapshot,
  ).toJS).toJS;
  globalContext['checkOldBridge'] = ((String url) => _legacy(url).toJS).toJS;
}

Future<String?> _execution(LlamaEngine engine) async =>
    (await engine.getMetadata())['llamadart.webgpu.execution'];

Future<JSObject> _save(String url) async {
  final engine = LlamaEngine(LlamaBackend());
  try {
    await engine.loadModelFromUrl(url, modelParams: _params);
    if (!engine.supportsStateBytesPersistence ||
        !(await engine.capabilities).supportsStateBytesPersistence) {
      throw StateError('The pinned bridge must support state bytes.');
    }
    final baseline = await engine
        .generate(_continuation, params: _greedy)
        .join();
    final tokens = await engine.tokenize(_prompt);
    await engine
        .generate(_prompt, params: _greedy.copyWith(maxTokens: 1))
        .drain<void>();
    final identity = await engine.stateIdentity();
    final bytes = await engine.stateSaveBytes(tokens: tokens);
    if (bytes.length <= tokens.length * 8 ||
        !await engine.stateSaveFile(_volatile, tokens: tokens)) {
      throw StateError('The prompt state was not saved.');
    }
    return JSObject()
      ..['baseline'] = baseline.toJS
      ..['bytes'] = bytes.toJS
      ..['execution'] = (await _execution(engine))?.toJS
      ..['tokens'] = tokens.map((token) => token.toJS).toList().toJS
      ..['identity'] = (JSObject()
        ..['runtimeBuild'] = identity.runtimeBuild.toJS
        ..['sessionFormatVersion'] = identity.sessionFormatVersion.toJS
        ..['contextSize'] = identity.contextSize.toJS
        ..['contextConfigDigest'] = identity.contextConfigDigest.toJS);
  } finally {
    await engine.dispose();
  }
}

Future<void> _rejectState(Future<StateLoadResult> Function() load) async {
  try {
    await load();
  } on LlamaModelUnloadedException {
    rethrow;
  } on LlamaStateException {
    return;
  }
  throw StateError('The invalid snapshot was accepted.');
}

Future<JSObject> _restore(String url, JSObject snapshot) async {
  final engine = LlamaEngine(LlamaBackend());
  try {
    final record = snapshot['identity'] as JSObject;
    final identity = LlamaStateIdentity(
      runtimeBuild: (record['runtimeBuild'] as JSString).toDart,
      sessionFormatVersion:
          (record['sessionFormatVersion'] as JSNumber).toDartInt,
      contextSize: (record['contextSize'] as JSNumber).toDartInt,
      contextConfigDigest: (record['contextConfigDigest'] as JSString).toDart,
    );
    await engine.loadModelFromUrl(url, modelParams: _params);
    if (!identity.matches(await engine.stateIdentity())) {
      throw StateError('Restoring the original model settings must match.');
    }
    await _rejectState(
      () =>
          engine.stateLoadFile(_volatile, tokenCapacity: identity.contextSize),
    );

    final bytes = (snapshot['bytes'] as JSUint8Array).toDart;
    final viewBuffer = Uint8List(bytes.length + 2)
      ..setRange(1, bytes.length + 1, bytes);
    final view = Uint8List.sublistView(viewBuffer, 1, bytes.length + 1);
    await _rejectState(
      () => engine.stateLoadBytes(
        Uint8List.sublistView(view, 0, view.length - 1),
      ),
    );
    final restored = await engine.stateLoadBytes(view);
    final actual = engine.generate(_continuation, params: _greedy);
    final output = await actual.join();
    final execution = await _execution(engine);
    await engine.unloadModel();
    await engine.loadModelFromUrl(
      url,
      modelParams: _params.copyWith(ropeFrequencyScale: 0.5),
    );
    if (identity.matches(await engine.stateIdentity())) {
      throw StateError('Changing RoPE scale must change the identity.');
    }
    return JSObject()
      ..['output'] = output.toJS
      ..['execution'] = execution?.toJS
      ..['tokens'] = restored.tokens.map((token) => token.toJS).toList().toJS
      ..['cachedTokens'] = rawGenerationUsage(actual)?.cachedPromptTokens?.toJS
      ..['callerBufferIntact'] =
          (view.length == bytes.length &&
                  view.first == bytes.first &&
                  view.last == bytes.last)
              .toJS;
  } finally {
    await engine.dispose();
  }
}

Future<JSBoolean> _legacy(String url) async {
  final engine = LlamaEngine(LlamaBackend());
  try {
    await engine.loadModelFromUrl(url, modelParams: _params);
    if (engine.supportsStateBytesPersistence ||
        (await engine.capabilities).supportsStateBytesPersistence ||
        !engine.supportsStatePersistence) {
      throw StateError(
        'The compatibility control must only support file state.',
      );
    }
    try {
      await engine.stateSaveBytes(tokens: []);
    } on LlamaUnsupportedException catch (error) {
      if (!error.message.contains('v0.1.15') ||
          !error.message.contains('llamadart:web_setup')) {
        rethrow;
      }
      return true.toJS;
    }
    throw StateError('An outdated bridge accepted a byte save.');
  } finally {
    await engine.dispose();
  }
}
