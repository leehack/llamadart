import 'dart:async';
import 'dart:convert';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

Future<LlamaEngine> _load(LlamaBackend backend) async {
  final engine = LlamaEngine(backend);
  addTearDown(engine.dispose);
  await engine.loadModel(
    'model.gguf',
    modelParams: const ModelParams(
      chatTemplate: '{% for m in messages %}{{ m.content }}{% endfor %}',
    ),
  );
  await engine.loadMultimodalProjector('projector.gguf');
  return engine;
}

void main() {
  for (final (name, part) in [
    ('image', LlamaImageContent(path: 'image.png')),
    ('audio', LlamaAudioContent(path: 'audio.wav')),
  ]) {
    test(
      'custom $name input budgets the placeholder and forwards the part',
      () async {
        final backend = _CustomMediaBackend();
        final engine = await _load(backend);
        await _expectPlaceholderBudget(backend, engine, part);
      },
    );
  }

  test(
    'custom video input budgets the placeholder and forwards its options',
    () async {
      final backend = _CustomVideoBackend();
      final engine = await _load(backend);
      expect(await engine.supportsVideo, isTrue);
      expect(backend.probedProjector, 2);

      final video = LlamaVideoContent(path: 'clip.mp4', fps: 2, maxFrames: 10);
      await _expectPlaceholderBudget(backend, engine, video);
      final received = backend.receivedParts!
          .whereType<LlamaVideoContent>()
          .single;
      expect(received.fps, 2);
      expect(received.maxFrames, 10);
    },
  );

  test(
    'refuses video with a projector when the backend has no probe',
    () async {
      final backend = _CustomMediaBackend();
      final engine = await _load(backend);
      expect(await engine.supportsVideo, isFalse);
      await expectLater(
        engine
            .generate(
              'Describe it.',
              parts: [LlamaVideoContent(path: 'clip.mp4')],
            )
            .drain<void>(),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('desktop llama.cpp with a vision projector'),
              contains('extract and send image frames'),
            ),
          ),
        ),
      );
      expect(backend.receivedParts, isNull);
    },
  );

  test(
    'cancelling a custom video turn before output stops backend generation',
    () async {
      final started = Completer<void>();
      var stops = 0;
      final response = StreamController<List<int>>(
        onListen: started.complete,
        onCancel: () => stops++,
      );
      final backend = _CustomVideoBackend(response: response.stream);
      final engine = await _load(backend);
      final session = ChatSession(engine, maxContextTokens: 64);
      final output = <LlamaCompletionChunk>[];
      final subscription = session
          .create([LlamaVideoContent(path: 'clip.mp4')])
          .listen(
            output.add,
            onError: (Object error, StackTrace stackTrace) {
              if (!started.isCompleted) {
                started.completeError(error, stackTrace);
              }
            },
            onDone: () {
              if (!started.isCompleted) {
                started.completeError(
                  StateError('Backend generation never started.'),
                );
              }
            },
          );
      addTearDown(() async {
        await subscription.cancel();
        final closed = response.close();
        if (stops != 0) await closed;
      });
      await started.future;
      await subscription.cancel();
      expect(stops, 1);
      expect(output, isEmpty);
      expect(session.history, isEmpty);
    },
  );
}

Future<void> _expectPlaceholderBudget(
  _CustomMediaBackend backend,
  LlamaEngine engine,
  LlamaContentPart part,
) async {
  const instruction = LlamaTextContent('Describe it.');
  final parts = [part, instruction];
  final template = await engine.chatTemplate([
    LlamaChatMessage.withContent(role: LlamaChatRole.user, content: parts),
  ]);
  expect(template.tokenCount, 2);
  expect(backend.tokenizedPrompts.single, contains('<__media__>'));

  final session = ChatSession(engine, maxContextTokens: 64);
  expect(await session.create(parts).text(), 'response');
  expect(session.lastRequestFitContext, isTrue);
  expect(backend.tokenizedPrompts, [template.prompt, template.prompt]);
  expect(backend.receivedParts, [same(part), same(instruction)]);
}

class _CustomMediaBackend implements LlamaBackend, BackendMultimodalSupport {
  _CustomMediaBackend({this.response});

  final Stream<List<int>>? response;
  final tokenizedPrompts = <String>[];
  List<LlamaContentPart>? receivedParts;

  @override
  bool get isReady => true;

  @override
  bool get supportsUrlLoading => false;

  @override
  Future<int> modelLoad(String path, ModelParams params) async => 1;

  @override
  Future<void> modelFree(int modelHandle) async {}

  @override
  Future<int> contextCreate(int modelHandle, ModelParams params) async => 1;

  @override
  Future<void> contextFree(int contextHandle) async {}

  @override
  Future<void> setLogLevel(LlamaLogLevel level) async {}

  @override
  Future<Map<String, String>> modelMetadata(int modelHandle) async => {};

  @override
  Future<int?> multimodalContextCreate(
    int modelHandle,
    String mmProjPath,
  ) async => 2;

  @override
  Future<void> multimodalContextFree(int mmContextHandle) async {}

  @override
  Future<bool> supportsVision(int mmContextHandle) async => true;

  @override
  Future<bool> supportsAudio(int mmContextHandle) async => true;

  @override
  Future<List<int>> tokenize(
    int modelHandle,
    String text, {
    bool addSpecial = true,
  }) async {
    tokenizedPrompts.add(text);
    return [1, 2];
  }

  @override
  Stream<List<int>> generate(
    int contextHandle,
    String prompt,
    GenerationParams params, {
    List<LlamaContentPart>? parts,
  }) {
    receivedParts = parts;
    return response ?? Stream.value(utf8.encode('response'));
  }

  @override
  void cancelGeneration() {}

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _CustomVideoBackend extends _CustomMediaBackend
    implements BackendVideoRuntimeSupport {
  _CustomVideoBackend({super.response});

  int? probedProjector;

  @override
  Future<bool> supportsVideoRuntime(int mmContextHandle) async {
    probedProjector = mmContextHandle;
    return true;
  }
}
