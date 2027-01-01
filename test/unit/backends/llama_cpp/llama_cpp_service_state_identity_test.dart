@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';
import 'package:llamadart/src/core/models/inference/state_identity.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

const _params = ModelParams(
  gpuLayers: 0,
  contextSize: 64,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);
const _build =
    'llamadart-native-build/1;owner=abc;'
    'llama.cpp=f1abd29bce8675f9c57a8d970e8a520b37f87b2a;backends=cpu';

// Runs the real llama.cpp runtime on the CPU with a synthetic model; the
// build identity reader stands in for runtimes that predate it.
void main() {
  late String modelPath;

  setUp(() {
    final dir = Directory.systemTemp.createTempSync('llamadart_state_id_');
    addTearDown(() => dir.deleteSync(recursive: true));
    modelPath = writeSyntheticLlamaGguf('${dir.path}/model.gguf').path;
  });

  (LlamaCppService, int) open(
    String? Function() buildIdentity, {
    ModelParams params = _params,
  }) {
    final service = LlamaCppService(buildIdentity: buildIdentity)
      ..initializeBackend();
    addTearDown(service.dispose);
    final model = service.loadModel(modelPath, params);
    return (service, service.createContext(model, params));
  }

  test('reports the build, session version, context size and config', () {
    final (service, context) = open(() => _build);

    final identity = service.stateIdentity(context);

    expect(identity.runtimeBuild, _build);
    expect(identity.sessionFormatVersion, LLAMA_SESSION_VERSION);
    expect(identity.contextSize, service.getContextSize(context));
    expect(identity.contextConfigDigest, matches(RegExp(r'^[0-9a-f]{64}$')));
  });

  test('reads the build identity once per service', () {
    var reads = 0;
    final (service, context) = open(() {
      reads++;
      return _build;
    });

    service.stateIdentity(context);
    service.stateIdentity(context);

    expect(reads, 1);
  });

  test(
    'v1.2.0-8 state identity does not match v1.3.0 at session version 11',
    () {
      final (service, context) = open(() => _build);
      final current = service.stateIdentity(context);
      final saved = LlamaStateIdentity(
        runtimeBuild:
            'llamadart-native-build/1;'
            'owner=64221b58e4339af53022b9ba27eb2127955df22f;'
            'llama.cpp=7b923e60af99239b876f33c192b736623ab573cf;backends=cpu',
        sessionFormatVersion: 11,
        contextSize: current.contextSize,
        contextConfigDigest: current.contextConfigDigest,
      );

      expect(current.sessionFormatVersion, saved.sessionFormatVersion);
      expect(saved.matches(current), isFalse);
    },
  );

  test('another sequence count changes only the config digest', () {
    final (service, one) = open(() => _build);
    final two = service.createContext(
      service.loadModel(modelPath, _params),
      _params.copyWith(maxParallelSequences: 2),
    );

    final a = service.stateIdentity(one);
    final b = service.stateIdentity(two);

    expect(b.runtimeBuild, a.runtimeBuild);
    expect(b.contextSize, a.contextSize);
    expect(b.contextConfigDigest, isNot(a.contextConfigDigest));
    expect(a.matches(b), isFalse);
  });

  test('a YaRN attention override changes the config digest', () {
    final (base, baseContext) = open(() => _build);
    final (overridden, overriddenContext) = open(
      () => _build,
      params: _params.copyWith(yarnExtFactor: 0, yarnAttnFactor: 4),
    );
    final a = base.stateIdentity(baseContext);
    final b = overridden.stateIdentity(overriddenContext);
    expect(b.contextConfigDigest, isNot(a.contextConfigDigest));
    expect(b.matches(a), isFalse);
  });

  test('an empty build identity is refused when the model loads', () {
    final service = LlamaCppService(buildIdentity: () => '');

    expect(
      () => service.loadModel(modelPath, _params),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });

  test('an unknown context is a state error', () {
    final (service, _) = open(() => _build);

    expect(
      () => service.stateIdentity(999),
      throwsA(isA<LlamaStateException>()),
    );
  });
}
