@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 10))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../support/suite_system_temp.dart';

const _modelVariable = 'LLAMADART_APERTUS15_MODEL';
const _outputVocabulary = 131072;
const _greedy = GenerationParams(
  maxTokens: 256,
  temp: 0,
  topK: 1,
  topP: 1,
  penalty: 1,
  seed: 1,
  reusePromptPrefix: false,
  streamBatchTokenThreshold: 1,
);
const _sampling = {
  'temperature': 0,
  'top_k': 1,
  'top_p': 1,
  'min_p': 0,
  'repeat_penalty': 1,
  'seed': 1,
  'cache_prompt': false,
};

void main() {
  useSuiteSystemTemp();
  final env = Platform.environment;
  final model = env[_modelVariable];
  final binary = env['LLAMA_SERVER'] ?? 'llama-server';
  final backend = env['LLAMADART_APERTUS15_BACKEND'] ?? 'cpu';
  final skip = model == null ? 'Set $_modelVariable to the pinned GGUF.' : null;
  late LlamaEngine engine;
  late HttpClient client;
  late Uri origin;

  setUpAll(() async {
    final metal = switch (backend) {
      'cpu' => false,
      'metal' => true,
      _ => throw ArgumentError.value(backend, 'backend', 'Use cpu or metal.'),
    };
    expect(
      (await sha256.bind(File(model!).openRead()).single).toString(),
      'e8ddf308abe64441725dcdbfc32e7c89f2b52b94e90f24c30236694f0a90eb8c',
    );
    final version = await Process.run(binary, ['--version']);
    expect(version.exitCode, 0);
    expect('${version.stdout}${version.stderr}', contains('7b923e60'));

    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    origin = Uri.parse('http://127.0.0.1:$port');
    client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    addTearDown(() => client.close(force: true));
    final server = await Process.start(binary, [
      '-m',
      model,
      '--host',
      '127.0.0.1',
      '--port',
      '$port',
      '-c',
      '2048',
      '-t',
      '2',
      '-tb',
      '2',
      '--parallel',
      '1',
      '--device',
      metal ? 'MTL0' : 'none',
      '--gpu-layers',
      metal ? 'all' : '0',
      '--fit',
      'off',
      '--no-webui',
      '--jinja',
      '--reasoning-format',
      'deepseek',
    ]);
    unawaited(server.stdout.drain<void>());
    final logs = server.stderr.transform(utf8.decoder).join();
    addTearDown(() async {
      server.kill();
      await server.exitCode;
      await logs;
    });
    final exitedEarly = server.exitCode.then((_) => false);
    final ready = await Future.any([
      _waitForServer(client, origin),
      exitedEarly,
    ]);
    if (!ready) {
      server.kill();
      fail('llama-server failed to become ready.\n${await logs}');
    }

    engine = await LlamaEngine.load(
      LlamaModel(ModelSource.path(model)),
      params: ModelParams(
        contextSize: 2048,
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
        preferredBackend: metal ? GpuBackend.metal : GpuBackend.cpu,
        gpuLayers: metal ? 999 : 0,
      ),
    );
    addTearDown(engine.dispose);
    expect(await engine.getBackendName(), metal ? 'Metal' : 'CPU');
    expect(await engine.getResolvedGpuLayers(), metal ? greaterThan(0) : 0);
    final metadata = await engine.getMetadata();
    expect(metadata['general.architecture'], 'apertus');
    expect(metadata['apertus.vocab_size'], '266752');
    expect(metadata['apertus.vocab_size_out'], '$_outputVocabulary');
    expect(metadata['tokenizer.ggml.eot_token_id'], '68');
    expect(metadata['tokenizer.ggml.eom_token_id'], '72');
  });

  Future<HttpClientResponse> post(
    String path,
    Map<String, Object?> body,
  ) async {
    final request = await client.postUrl(origin.resolve(path));
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      fail(
        '$path returned ${response.statusCode}: '
        '${await response.transform(utf8.decoder).join()}',
      );
    }
    return response;
  }

  Future<Map<String, dynamic>> postJson(
    String path,
    Map<String, Object?> body,
  ) async =>
      jsonDecode(await (await post(path, body)).transform(utf8.decoder).join())
          as Map<String, dynamic>;

  Future<(LlamaCompletion, LlamaCompletion)> compareChat(
    String input, {
    required bool thinking,
    List<ToolDefinition>? tools,
  }) async {
    final messages = [
      LlamaChatMessage.fromText(role: LlamaChatRole.user, text: input),
    ];
    final body = {
      'messages': [
        {'role': 'user', 'content': input},
      ],
      'chat_template_kwargs': {'enable_thinking': thinking},
      if (tools != null) 'tools': tools.map((tool) => tool.toJson()).toList(),
      if (tools != null) 'parallel_tool_calls': false,
    };
    final rendered = await engine.chatTemplate(
      messages,
      tools: tools,
      enableThinking: thinking,
    );
    expect(rendered.format, ChatFormat.apertus15.index);
    final upstreamPrompt =
        (await postJson('/apply-template', body))['prompt'] as String;
    // The server inserts BOS during tokenization. Dart renders it explicitly.
    expect(rendered.prompt, '<s>$upstreamPrompt');
    expect(
      await engine.tokenize(rendered.prompt, addSpecial: false),
      (await postJson('/tokenize', {
        'content': upstreamPrompt,
        'add_special': true,
        'parse_special': true,
      }))['tokens'],
    );

    final response = await post('/v1/chat/completions', {
      ...body,
      ..._sampling,
      'stream': true,
      'max_tokens': _greedy.maxTokens,
    });
    final reference = await response
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .where((line) => line.startsWith('data: ') && line != 'data: [DONE]')
        .map((line) {
          final chunk = jsonDecode(line.substring(6)) as Map<String, dynamic>;
          for (final choice in chunk['choices'] as List) {
            final delta = choice['delta'] as Map<String, dynamic>;
            delta['thinking'] = delta['reasoning_content'];
          }
          return LlamaCompletionChunk.fromJson(chunk);
        })
        .collect();
    final ours = await engine
        .create(
          messages,
          params: _greedy,
          tools: tools,
          enableThinking: thinking,
        )
        .map((chunk) {
          final delta = chunk.choices.single.delta;
          expect(delta.content ?? '', isNot(contains('<|')));
          expect(delta.thinking ?? '', isNot(contains('<|')));
          return chunk;
        })
        .collect();
    return (ours, reference);
  }

  for (final thinking in [false, true]) {
    test(
      'matches streamed text with thinking ${thinking ? 'on' : 'off'}',
      () async {
        final (ours, upstream) = await compareChat(
          'What is 17 + 25? Give only the number.',
          thinking: thinking,
        );
        expect(ours.text, upstream.text);
        expect(ours.text.trim(), '42');
        expect(ours.thinking, upstream.thinking);
        expect(ours.thinking.trim(), thinking ? isNotEmpty : isEmpty);
        expect(ours.finishReason, LlamaFinishReason.stop);
        expect(ours.finishReason, upstream.finishReason);
      },
      skip: skip,
    );
  }

  test('matches a streamed legacy tool envelope and its stop', () async {
    final (ours, upstream) = await compareChat(
      'Use the weather tool to find the current weather in Paris.',
      thinking: false,
      tools: [
        ToolDefinition(
          name: 'weather',
          description: 'Find current weather for a city',
          parameters: [ToolParam.string('city', required: true)],
        ),
      ],
    );
    final call = ours.toolCalls.single;
    expect(call.name, 'weather');
    expect(call.arguments, {'city': 'Paris'});
    expect(call.name, upstream.toolCalls.single.name);
    expect(call.arguments, upstream.toolCalls.single.arguments);
    expect(ours.text, upstream.text);
    expect(ours.finishReason, LlamaFinishReason.toolCalls);
    expect(ours.finishReason, upstream.finishReason);
  }, skip: skip);

  test(
    'input-only IDs tokenize but remain masked under positive bias',
    () async {
      const inputOnly = '<|img_start|>';
      const prompt = 'The capital of France is$inputOnly';
      final tokens = await engine.tokenize(prompt);
      expect(tokens.last, 131073);
      expect(
        (await postJson('/tokenize', {
          'content': prompt,
          'add_special': true,
          'parse_special': true,
        }))['tokens'],
        tokens,
      );
      final paris = (await engine.tokenize(' Paris', addSpecial: false)).single;
      final scores = await engine.scoreNextToken(
        prompt,
        candidates: [paris, _outputVocabulary, tokens.last, 266751],
      );
      expect(scores.candidates.first.logprob.isFinite, isTrue);
      expect(
        scores.candidates.skip(1).map((token) => token.probability),
        everyElement(0),
      );
      final biases = <int, double>{paris: 100, tokens.last: 10000};
      final upstream = await postJson('/completion', {
        ..._sampling,
        'prompt': tokens,
        'n_predict': 1,
        'return_tokens': true,
        'logit_bias': biases.entries.map((e) => [e.key, e.value]).toList(),
      });
      final stream = engine.generateFromTokens(
        tokens,
        params: _greedy.copyWith(
          maxTokens: 1,
          logitBias: biases,
          topLogprobs: 1,
        ),
      );
      final ours = await stream.join();
      expect(upstream['tokens'], [paris]);
      expect(rawTokenLogprobs(stream)!.map((token) => token.sampled.token), [
        paris,
      ]);
      expect(ours, upstream['content']);
      expect(ours, ' Paris');
    },
    skip: skip,
  );

  test('both assistant and tool terminators end raw generation', () async {
    final prompt = await engine.tokenize('The capital of France is');
    for (final (marker, id) in [
      ('<|assistant_end|>', 68),
      ('<|tools_suffix|>', 72),
    ]) {
      expect(await engine.tokenize(marker, addSpecial: false), [id]);
      final upstream = await postJson('/completion', {
        ..._sampling,
        'prompt': prompt,
        'n_predict': 2,
        'logit_bias': [
          [id, 100],
        ],
      });
      final ours = await engine
          .generateFromTokens(
            prompt,
            params: _greedy.copyWith(maxTokens: 2, logitBias: {id: 100}),
          )
          .join();
      expect(upstream['stop_type'], 'eos', reason: marker);
      expect(upstream['content'], isEmpty, reason: marker);
      expect(ours, isEmpty, reason: marker);
    }
  }, skip: skip);
}

Future<bool> _waitForServer(HttpClient client, Uri origin) async {
  final deadline = Stopwatch()..start();
  while (deadline.elapsed < const Duration(seconds: 60)) {
    try {
      final request = await client.getUrl(origin.resolve('/health'));
      final response = await request.close();
      await response.drain<void>();
      if (response.statusCode == HttpStatus.ok) return true;
    } on SocketException {
      // The process may not have started listening.
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  return false;
}
