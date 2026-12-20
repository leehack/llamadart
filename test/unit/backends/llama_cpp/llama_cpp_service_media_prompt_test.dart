@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/chat/chat_message.dart';
import 'package:llamadart/src/core/models/chat/chat_role.dart';
import 'package:llamadart/src/core/models/chat/content_part.dart';
import 'package:llamadart/src/core/models/config/log_level.dart';
import 'package:llamadart/src/core/models/inference/generation_params.dart';
import 'package:llamadart/src/core/models/inference/model_params.dart';
import 'package:llamadart/src/core/template/chat_template_engine.dart';
import 'package:llamadart/src/core/template/media_placeholders.dart';
import 'package:test/test.dart';

import '../../../support/fake_mtmd.dart';
import '../../../support/synthetic_embedding_gguf.dart';

const _nativeLogTest = 'keeps the missing image path out of native logs';
const _nativeLogProbePath = 'LLAMADART_MEDIA_LOG_PROBE_PATH';

const _params = ModelParams(
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
  gpuLayers: 0,
  contextSize: 64,
);
const _greedy = GenerationParams(maxTokens: 1, temp: 0, topK: 1, seed: 1);

final Map<String, dynamic> _fixture =
    jsonDecode(
          File(
            'test/fixtures/media_marker_render_upstream.json',
          ).readAsStringSync(),
        )
        as Map<String, dynamic>;

final LlamaImageContent _image = LlamaImageContent(
  bytes: base64Decode(_fixture['image_png_base64'] as String),
);

List<LlamaChatMessage> _conversation(String name) => [
  for (final message
      in ((_fixture['conversations'] as Map<String, dynamic>)[name] as List)
          .cast<Map<String, dynamic>>())
    LlamaChatMessage.withContent(
      role: LlamaChatRole.values.byName(message['role'] as String),
      content: [
        for (final part
            in (message['parts'] as List).cast<Map<String, dynamic>>())
          part['image'] == true
              ? _image
              : LlamaTextContent(part['text'] as String),
      ],
    ),
];

Future<void> _drain(
  Stream<List<int>> Function(int cancelToken) generate,
) async {
  final cancel = calloc<Int8>();
  try {
    await generate(cancel.address).drain<void>();
  } finally {
    calloc.free(cancel);
  }
}

// Runs the real llama.cpp runtime on the CPU and reads the prompt the service
// hands to a fake projector's mtmd_tokenize.
void main() {
  late Directory dir;
  late String modelPath;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('llamadart_media_prompt_');
    addTearDown(() => dir.deleteSync(recursive: true));
    modelPath = writeSyntheticLlamaGguf('${dir.path}/model.gguf').path;
  });

  group('with a projector', () {
    late LlamaCppService service;
    late FakeMtmd fake;
    late int context;

    setUp(() {
      service = LlamaCppService(objectCalls: LlamaCppObjectCalls.upstream)
        ..initializeBackend();
      if (Platform.environment.containsKey(_nativeLogProbePath)) {
        service.setLogLevel(LlamaLogLevel.error);
      }
      final model = service.loadModel(modelPath, _params);
      fake = FakeMtmd.install(
        service,
        tokens: service.tokenize(model, 'ab', true),
        vision: true,
      );
      addTearDown(fake.dispose);
      addTearDown(service.dispose);
      context = service.createContext(model, _params);
      final projectorPath = '${dir.path}/mmproj.gguf';
      File(projectorPath).writeAsStringSync('GGUF');
      service.createMultimodalContext(model, projectorPath);
    });

    Future<void> sendMedia(LlamaContentPart part) => _drain(
      (cancel) => service.generate(
        context,
        'Describe the input.',
        _greedy,
        cancel,
        parts: [part],
      ),
    );

    Matcher diagnostic(String description, String privateText) => throwsA(
      isA<LlamaInferenceException>()
          .having((error) => error.message, 'message', contains(description))
          .having(
            (error) => error.toString(),
            'diagnostic',
            isNot(contains(privateText)),
          ),
    );

    for (final (kind, description) in const [
      ('missing', 'audio file was not found'),
      ('unreadable', 'audio file could not be read'),
      ('empty', 'audio file is empty'),
    ]) {
      test('diagnoses a file that is $kind and recovers', () async {
        final mediaPath = '${dir.path}/private.wav';
        if (kind == 'unreadable') Directory(mediaPath).createSync();
        if (kind == 'empty') File(mediaPath).createSync();
        await expectLater(
          sendMedia(LlamaAudioContent(path: mediaPath)),
          diagnostic(description, mediaPath),
        );
        final imagePath = File('${dir.path}/valid.png')
          ..writeAsBytesSync(_image.bytes!);
        await sendMedia(LlamaImageContent(path: imagePath.path));
        expect(fake.evaluations, 1);
      });
    }

    test('diagnoses corrupt WAV bytes and recovers', () async {
      final wav = utf8.encode('RIFF\x24\x00\x00\x00WAVEPRIVATE-PAYLOAD');
      fake.encodedBitmapLoads = false;
      await expectLater(
        sendMedia(LlamaAudioContent(bytes: wav)),
        diagnostic('Could not decode audio part 0', 'PRIVATE-PAYLOAD'),
      );
      fake.encodedBitmapLoads = true;
      await sendMedia(_image);
      expect(fake.evaluations, 1);
    });

    final video = utf8.encode(
      'YUV4MPEG2 W2 H2 F4:1 Ip A1:1 C420jpeg\nFRAME\n'
      '\x10\x10\x10\x10\x80\x80',
    );
    for (final (modality, part) in [
      ('image', LlamaImageContent(bytes: video)),
      ('audio', LlamaAudioContent(bytes: video)),
    ]) {
      test('rejects video bytes submitted as $modality and recovers', () async {
        // The owner releases the lazy bitmap and decoder before returning null.
        fake.encodedBitmapLoads = false;
        await expectLater(
          _drain(
            (cancel) => service.generate(
              context,
              '<__media__><__media__>Describe the input.',
              _greedy,
              cancel,
              parts: [
                LlamaAudioContent(samples: Float32List(2)),
                part,
              ],
            ),
          ),
          throwsA(
            isA<LlamaInferenceException>().having(
              (error) => error.message,
              'message',
              contains('Could not decode $modality part 1'),
            ),
          ),
        );
        expect(fake.freedBitmaps, hasLength(1));
        expect(fake.prompts, isEmpty);

        fake.encodedBitmapLoads = true;
        await sendMedia(_image);
        expect(fake.evaluations, 1);
      });
    }

    test(_nativeLogTest, () async {
      final probePath = Platform.environment[_nativeLogProbePath];
      if (probePath != null) {
        final controlPath = '$probePath.control'.toNativeUtf8();
        try {
          // The bitmap API logs its basename, so stderr capture is exercised.
          expect(
            llama_dart_mtmd_bitmap_init_from_file(nullptr, controlPath.cast()),
            nullptr,
          );
        } finally {
          malloc.free(controlPath);
        }
        fake.encodedBitmapLoads = false;
        await expectLater(
          sendMedia(LlamaImageContent(path: probePath)),
          diagnostic('image file was not found', probePath),
        );
        return;
      }

      final mediaPath = '${dir.path}/private.png';
      final result = await Process.run(
        Platform.resolvedExecutable,
        [
          'test',
          '-p',
          'vm',
          '--plain-name',
          _nativeLogTest,
          'test/unit/backends/llama_cpp/llama_cpp_service_media_prompt_test.dart',
        ],
        environment: {_nativeLogProbePath: mediaPath},
      );
      final nativeLog = result.stderr as String;
      expect(result.exitCode, 0, reason: '${result.stdout}\n$nativeLog');
      expect(nativeLog, contains('private.png.control'));
      expect(nativeLog, isNot(contains(dir.path)));
      expect(nativeLog, isNot(contains('private.png:')));
    }, skip: !Platform.isMacOS);

    Future<String> chatPromptAtMtmd(String prompt, int images) async {
      await _drain(
        (cancel) => service.generateChatPrompt(
          context,
          prompt,
          _greedy,
          cancel,
          mediaMarker: chatPromptMediaMarker,
          parts: List.filled(images, _image),
        ),
      );
      return fake.prompts.single;
    }

    Future<String> callerPromptAtMtmd(String prompt, int images) async {
      await _drain(
        (cancel) => service.generate(
          context,
          prompt,
          _greedy,
          cancel,
          parts: List.filled(images, _image),
        ),
      );
      return fake.prompts.single;
    }

    for (final template in const ['Qwen3_5-0_8B', 'Qwen2_5-Omni-3B']) {
      final cases = (_fixture['cases'] as List)
          .cast<Map<String, dynamic>>()
          .where(
            (entry) =>
                (entry['template'] as String).endsWith('$template.jinja') &&
                entry['media_model'] == 'vision',
          );

      for (final upstream in cases) {
        final conversation = upstream['conversation'] as String;

        test('hands mtmd the $template $conversation prompt llama-server '
            'renders', () async {
          final messages = _conversation(conversation);
          final rendered = ChatTemplateEngine.render(
            templateSource: File(
              upstream['template'] as String,
            ).readAsStringSync(),
            messages: messages,
            metadata: {
              'tokenizer.ggml.bos_token': '',
              'tokenizer.ggml.eos_token': upstream['eos_token'] as String,
            },
            mediaMarker: chatPromptMediaMarker,
          );

          // mtmd would read the `<__media__>` a message quotes as a part,
          // so that one string reaches it with a zero-width space in it.
          final expected = (upstream['prompt'] as String)
              .replaceAll('<__media__>', '<\u200B__media__>')
              .replaceAll(upstream['media_marker'] as String, '<__media__>');
          expect(
            await chatPromptAtMtmd(
              rendered.prompt,
              messages
                  .expand((message) => message.parts)
                  .whereType<LlamaImageContent>()
                  .length,
            ),
            expected,
          );
        });

        test('hands mtmd the $template $conversation prompt llama-server '
            'renders when it comes as a caller prompt', () async {
          final messages = _conversation(conversation);
          final rendered = ChatTemplateEngine.render(
            templateSource: File(
              upstream['template'] as String,
            ).readAsStringSync(),
            messages: messages,
            metadata: {
              'tokenizer.ggml.bos_token': '',
              'tokenizer.ggml.eos_token': upstream['eos_token'] as String,
            },
            mediaMarker: chatPromptMediaMarker,
          );

          // The caller path reads each of these as a part, so each reaches
          // mtmd with a zero-width space in it.
          var expected = upstream['prompt'] as String;
          for (final quoted in const [
            '<__media__>',
            '<img>',
            '<image>',
            '[IMG]',
          ]) {
            expected = expected.replaceAll(
              quoted,
              '${quoted[0]}\u200B${quoted.substring(1)}',
            );
          }
          expect(
            await callerPromptAtMtmd(
              chatPromptAsCallerPrompt(
                rendered.prompt,
                chatMarker: chatPromptMediaMarker,
              ),
              messages
                  .expand((message) => message.parts)
                  .whereType<LlamaImageContent>()
                  .length,
            ),
            expected.replaceAll(
              upstream['media_marker'] as String,
              '<__media__>',
            ),
          );
        });
      }
    }

    test('puts a part the chat prompt has no marker for before the '
        'prompt', () async {
      expect(
        await chatPromptAtMtmd('${chatPromptMediaMarker}a <img> b', 2),
        '<__media__>\n<__media__>a <img> b',
      );
    });

    for (final (prompt, images, expected) in const [
      ('<__media__>a', 1, '<__media__>a'),
      ('<image>a', 1, '<__media__>a'),
      ('<img>a[IMG]b<|image_2|>', 3, '<__media__>a<__media__>b<__media__>'),
      ('a', 1, '<__media__>\na'),
      ('a', 2, '<__media__> <__media__>\na'),
      ('<image>a', 2, '<__media__>\n<__media__>a'),
      ('User: a\nAssistant:', 1, 'User: <__media__>  a\nAssistant:'),
      ('user: a', 2, 'user: <__media__> <__media__>  a'),
    ]) {
      test('hands mtmd ${jsonEncode(expected)} for the caller prompt '
          '${jsonEncode(prompt)} with $images parts', () async {
        expect(await callerPromptAtMtmd(prompt, images), expected);
      });
    }
  });
}
