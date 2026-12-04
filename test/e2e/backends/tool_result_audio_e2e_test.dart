@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

const _request = 'Call record_audio now and transcribe the recording verbatim.';
const _system =
    'You have a recorder. Call record_audio to get a recording. '
    'After you receive the recording, transcribe it verbatim.';

const _clips = {
  'jfk': (
    path: 'packages/llamadart_validation/assets/speech/jfk.wav',
    keywords: r'americans|country',
  ),
  'librispeech': (
    path: 'test/fixtures/librispeech_dev_clean/1272-128104-0000.wav',
    keywords: r'apostle|middle classes|gospel',
  ),
};

void main() {
  final env = Platform.environment;
  final model = env['LLAMADART_TOOL_MEDIA_MODEL'];
  final mmproj = env['LLAMADART_TOOL_MEDIA_MMPROJ'];
  final templatePath = env['LLAMADART_TOOL_MEDIA_CHAT_TEMPLATE'];
  final thinking = env['LLAMADART_TOOL_MEDIA_ENABLE_THINKING'] != 'false';
  final cases = env['LLAMADART_TOOL_MEDIA_CASES'] ?? 'all';
  final backend = GpuBackend.values.byName(
    env['LLAMADART_TOOL_MEDIA_BACKEND'] ?? 'cpu',
  );
  const generation = GenerationParams(
    temp: 0,
    penalty: 1,
    seed: 1,
    maxTokens: 512,
  );
  final engine = LlamaEngine(LlamaBackend());

  setUpAll(() async {
    expect(cases, isIn(['history', 'loop', 'all']));
    expect(model, isNotNull, reason: 'Set LLAMADART_TOOL_MEDIA_MODEL');
    expect(mmproj, isNotNull, reason: 'Set LLAMADART_TOOL_MEDIA_MMPROJ');
    final template = templatePath == null
        ? null
        : File(templatePath).readAsStringSync();
    await engine.loadModel(
      model!,
      modelParams: ModelParams(
        contextSize: 4096,
        gpuLayers: backend == GpuBackend.cpu ? 0 : 99,
        preferredBackend: backend,
        chatTemplate: template,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
      ),
    );
    await engine.loadMultimodalProjector(mmproj!);
    stdout.writeln(
      jsonEncode({
        'model_sha256': await _sha256(model),
        'mmproj_sha256': await _sha256(mmproj),
        if (template != null)
          'chat_template_sha256': '${sha256.convert(utf8.encode(template))}',
        'audio_sha256': {
          for (final clip in _clips.entries)
            clip.key: await _sha256(clip.value.path),
        },
        'backend': backend.name,
        'active_backend': await engine.getBackendName(),
        'resolved_gpu_layers': await engine.getResolvedGpuLayers(),
        'enable_thinking': thinking,
        'os': Platform.operatingSystemVersion,
      }),
    );
  });

  tearDownAll(engine.dispose);

  test(
    'capabilities report audio tool results on the requested backend',
    () async {
      if (backend == GpuBackend.cpu || backend == GpuBackend.metal) {
        expect((await engine.getBackendName()).toLowerCase(), backend.name);
        expect(
          await engine.getResolvedGpuLayers(),
          backend == GpuBackend.cpu ? 0 : greaterThan(0),
        );
      }
      final capabilities = await engine.capabilities;
      expect(capabilities.supportsAudio, isTrue);
      expect(
        capabilities.toolResultMedia,
        contains(LlamaToolResultMedia.audio),
      );
    },
  );

  if (cases != 'loop') {
    test('ChatSession budget agrees with projected tokens at dispatch', () async {
      final image = (await engine.capabilities).supportsVision;
      final messages = [
        LlamaChatMessage.withContent(
          role: LlamaChatRole.user,
          content: [
            const LlamaTextContent(_request),
            if (image)
              const LlamaImageContent(
                path:
                    'packages/llamadart_validation/assets/embeddings/v1/checker.png',
              ),
          ],
        ),
        const LlamaChatMessage.withContent(
          role: LlamaChatRole.assistant,
          content: [
            LlamaToolCallContent(
              id: 'call_0',
              name: 'record_audio',
              arguments: {},
              rawJson: '{}',
            ),
          ],
        ),
        LlamaChatMessage.withContent(
          role: LlamaChatRole.tool,
          content: [
            LlamaToolResultContent(
              id: 'call_0',
              name: 'record_audio',
              result: const {'ok': true},
              content: [LlamaAudioContent(path: _clips['jfk']!.path)],
            ),
          ],
        ),
      ];
      final template = await engine.chatTemplate(
        messages,
        enableThinking: thinking,
      );
      final markerTokens = (await engine.tokenize(
        template.prompt,
        addSpecial: false,
      )).length;
      final projectedTokens = template.tokenCount!;
      expect(projectedTokens, greaterThan(markerTokens + 1));
      expect(projectedTokens, greaterThan(128));
      for (final fits in [true, false]) {
        final limit = projectedTokens + 128 - (fits ? 0 : 1);
        final session = ChatSession(engine, maxContextTokens: limit);
        messages.forEach(session.addMessage);
        final chunks = await session
            .create(
              const [],
              enableThinking: thinking,
              params: const GenerationParams(temp: 0, maxTokens: 1),
            )
            .toList();
        final dispatched = chunks
            .map((chunk) => chunk.usage?.promptTokens)
            .nonNulls
            .last;
        expect(session.lastRequestFitContext, fits);
        expect(dispatched, projectedTokens);
        stdout.writeln(
          jsonEncode({
            'case': 'projected-context-budget',
            'user_image': image,
            'marker_tokens': markerTokens,
            'projected_tokens': projectedTokens,
            'dispatch_tokens': dispatched,
            'session_limit': limit,
            'fits': fits,
          }),
        );
      }
    });

    for (final (clip, source) in [
      ('jfk', 'bytes'),
      ('librispeech', 'path'),
      ('librispeech', 'samples'),
    ]) {
      test('history transcribes $clip from $source', () async {
        final path = _clips[clip]!.path;
        final audio = switch (source) {
          'bytes' => LlamaAudioContent(bytes: File(path).readAsBytesSync()),
          'path' => LlamaAudioContent(path: path),
          _ => LlamaAudioContent(samples: _pcm16(File(path).readAsBytesSync())),
        };
        final reply = await engine.complete(
          [
            const LlamaChatMessage.fromText(
              role: LlamaChatRole.system,
              text: _system,
            ),
            const LlamaChatMessage.fromText(
              role: LlamaChatRole.user,
              text: _request,
            ),
            const LlamaChatMessage.withContent(
              role: LlamaChatRole.assistant,
              content: [
                LlamaToolCallContent(
                  id: 'call_0',
                  name: 'record_audio',
                  arguments: {},
                  rawJson: '{}',
                ),
              ],
            ),
            LlamaChatMessage.withContent(
              role: LlamaChatRole.tool,
              content: [
                LlamaToolResultContent(
                  id: 'call_0',
                  name: 'record_audio',
                  result: const {'ok': true},
                  content: [audio],
                ),
              ],
            ),
          ],
          enableThinking: thinking,
          params: generation,
        );
        _expectTranscript('history-$source', clip, reply);
      });
    }
  }

  if (cases != 'history') {
    for (final clip in _clips.keys) {
      test('the next tool loop turn transcribes $clip', () async {
        final session = ChatSession(engine, systemPrompt: _system);
        var calls = 0;
        final result = await session.sendWithTools(
          _request,
          tools: [
            ToolDefinition(
              name: 'record_audio',
              description: 'Returns a recording to transcribe.',
              parameters: const [],
              handler: (_) async {
                calls++;
                return LlamaToolOutput(
                  output: const {'ok': true},
                  content: [
                    LlamaAudioContent(
                      bytes: File(_clips[clip]!.path).readAsBytesSync(),
                    ),
                  ],
                );
              },
            ),
          ],
          toolChoice: ToolChoice.required,
          enableThinking: thinking,
          params: generation,
        );
        stdout.writeln(
          jsonEncode({
            'case': 'tool-loop',
            'clip': clip,
            'calls': calls,
            'rounds': result.rounds,
            'stop': result.stopReason.name,
          }),
        );
        expect(calls, greaterThanOrEqualTo(1));
        expect(result.stopReason, LlamaToolLoopStopReason.completed);
        _expectTranscript('tool-loop-bytes', clip, result.completion);
      });
    }
  }
}

void _expectTranscript(String scenario, String clip, LlamaCompletion reply) {
  stdout.writeln(
    jsonEncode({
      'case': scenario,
      'clip': clip,
      'text': reply.text,
      'thinking': reply.thinking,
      'finish': reply.finishReason?.name,
    }),
  );
  final mentioned = [
    for (final entry in _clips.entries)
      if (RegExp(
        '\\b(${entry.value.keywords})\\b',
        caseSensitive: false,
      ).hasMatch(reply.text))
        entry.key,
  ];
  expect(mentioned, [clip], reason: reply.text);
  expect(reply.finishReason, LlamaFinishReason.stop);
}

Future<String> _sha256(String path) async =>
    '${await sha256.bind(File(path).openRead()).first}';

Float32List _pcm16(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  for (var offset = 12; offset + 8 <= bytes.length;) {
    final size = data.getUint32(offset + 4, Endian.little);
    final start = offset + 8;
    if (String.fromCharCodes(bytes.sublist(offset, offset + 4)) == 'data') {
      final pcm = Float32List(size ~/ 2);
      for (var i = 0; i < pcm.length; i++) {
        pcm[i] = data.getInt16(start + i * 2, Endian.little) / 32768.0;
      }
      return pcm;
    }
    offset = start + size + (size.isOdd ? 1 : 0);
  }
  throw const FormatException('No PCM data in the WAV fixture.');
}
