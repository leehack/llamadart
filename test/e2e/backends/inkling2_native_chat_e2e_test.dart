@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 10))
library;

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../support/suite_system_temp.dart';

const _modelVariable = 'LLAMADART_INKLING2_MODEL';
const _projectorVariable = 'LLAMADART_INKLING2_MMPROJ';
const _imageVariable = 'LLAMADART_INKLING2_IMAGE';
const _greedy = GenerationParams(temp: 0, penalty: 1, seed: 1, maxTokens: 256);

void main() {
  useSuiteSystemTemp();
  final env = Platform.environment;
  final model = env[_modelVariable];
  final projector = env[_projectorVariable];
  final image = env[_imageVariable];
  late LlamaEngine engine;

  group('Inkling 2 Mini CPU', () {
    setUpAll(() async {
      await _expectSha256(
        model!,
        '4d3cab7e88016548136e13f7ec465db7fc49ab8cf9559a60f3daad1f3f15c9d5',
      );
      engine = await LlamaEngine.load(
        LlamaModel(ModelSource.path(model)),
        params: const ModelParams(
          contextSize: 4096,
          gpuLayers: 0,
          preferredBackend: GpuBackend.cpu,
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
        ),
      );
      addTearDown(engine.dispose);
      expect(await engine.getBackendName(), 'CPU');
      expect(await engine.getResolvedGpuLayers(), 0);
    });

    test('answers a text prompt with separate reasoning', () async {
      final answer = await engine.complete(
        _user('What is 17 + 25? Give only the number.'),
        params: _greedy,
      );
      expect(answer.thinking.trim(), isNotEmpty, reason: '$answer');
      expect(answer.text.trim(), '42', reason: '$answer');
      expect(answer.finishReason, LlamaFinishReason.stop);
    });

    test('answers a text prompt at reasoning effort zero', () async {
      final answer = await engine.complete(
        _user('What is 17 + 25? Give only the number.'),
        params: _greedy,
        enableThinking: false,
      );
      expect(answer.text.trim(), '42', reason: '$answer');
      expect(answer.finishReason, LlamaFinishReason.stop);
    });

    test('cancels streamed generation and answers on reuse', () async {
      final chunks = StreamIterator(
        engine.create(
          _user('Write a long story about a robot.'),
          params: _greedy,
        ),
      );
      try {
        var sawOutput = false;
        while (await chunks.moveNext()) {
          final chunk = chunks.current;
          if (chunk.choices.any(
            (choice) =>
                (choice.delta.content?.isNotEmpty ?? false) ||
                (choice.delta.thinking?.isNotEmpty ?? false),
          )) {
            sawOutput = true;
            break;
          }
        }
        expect(sawOutput, isTrue);
        engine.cancelGeneration();
      } finally {
        await chunks.cancel();
      }

      final answer = await engine.complete(
        _user('What is 17 + 25? Give only the number.'),
        params: _greedy,
      );
      expect(answer.text.trim(), '42', reason: '$answer');
      expect(answer.finishReason, LlamaFinishReason.stop);
    });

    group(
      'newspaper OCR with the matching inkling2v projector',
      () {
        late List<LlamaChatMessage> messages;

        setUpAll(() async {
          expect(projector, isNotNull, reason: 'Set $_projectorVariable.');
          expect(image, isNotNull, reason: 'Set $_imageVariable.');
          await _expectSha256(
            projector!,
            'f0c269cdbffdeb2d8bdabd9d859d1ea0874f58e7783913d7ce75028eb9425d97',
          );
          await _expectSha256(
            image!,
            '2dff664c0c8aaea18aff8cbe7e868845b775e90cdd7a0bac98df709b131deaa3',
          );
          final imagePart = LlamaImageContent(
            bytes: await File(image).readAsBytes(),
          );
          const textPart = LlamaTextContent(
            'What is the headline of this newspaper? Give only the headline.',
          );
          messages = [
            LlamaChatMessage.withContent(
              role: LlamaChatRole.user,
              content: [imagePart, textPart],
            ),
          ];
        });

        setUp(() async {
          await engine.loadMultimodalProjector(projector!);
          addTearDown(engine.unloadMultimodalProjector);
          expect(await engine.supportsVision, isTrue);
        });

        test(
          'reads the headline at default effort and rejects a missing projector',
          () async {
            final answer = await engine.complete(messages, params: _greedy);
            expect(
              answer.text.trim().toUpperCase(),
              'MEN WALK ON MOON',
              reason: '$answer',
            );
            expect(answer.thinking.trim(), isNotEmpty);
            expect(answer.finishReason, LlamaFinishReason.stop);

            await engine.unloadMultimodalProjector();
            expect(await engine.supportsVision, isFalse);
            await expectLater(
              engine.complete(messages, params: _greedy),
              throwsA(isA<LlamaUnsupportedException>()),
            );
          },
        );

        for (final (request, enableThinking, kwargs) in const [
          ('enableThinking false', false, null),
          ('reasoning_effort none', true, {'reasoning_effort': 'none'}),
        ]) {
          test('reads the headline at effort zero with $request', () async {
            final answer = await engine.complete(
              messages,
              params: _greedy.copyWith(maxTokens: 512),
              enableThinking: enableThinking,
              chatTemplateKwargs: kwargs,
            );
            expect(
              answer.finishReason,
              LlamaFinishReason.stop,
              reason: '$answer',
            );
            expect(
              answer.text.trim().toUpperCase(),
              'MEN WALK ON MOON',
              reason: '$answer',
            );
          });
        }
      },
      skip: projector == null && image == null
          ? 'Set $_projectorVariable and $_imageVariable.'
          : false,
    );
  }, skip: model == null ? 'Set $_modelVariable to the pinned GGUF.' : false);
}

List<LlamaChatMessage> _user(String text) => [
  LlamaChatMessage.fromText(role: LlamaChatRole.user, text: text),
];

Future<void> _expectSha256(String path, String expected) async {
  final file = File(path);
  final digest = await sha256.bind(file.openRead()).first;
  expect(digest.toString(), expected, reason: file.uri.pathSegments.last);
}
