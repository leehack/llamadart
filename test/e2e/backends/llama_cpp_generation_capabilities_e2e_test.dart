@TestOn('vm')
@Tags(['local-only', 'e2e'])
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_backend.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

void main() {
  final models = Platform.environment['LLAMADART_TEST_MODELS_DIR'];

  test(
    'Stories15M CPU matches llama-server on an exact integer prompt',
    () async {
      final model = File(path.join(models!, 'stories15M.gguf'));
      final binary = Platform.environment['LLAMA_SERVER']!;
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      final server = await Process.start(binary, [
        '-m',
        model.path,
        '--host',
        '127.0.0.1',
        '--port',
        '$port',
        '-ngl',
        '0',
        '-c',
        '256',
        '-np',
        '1',
        '-t',
        '2',
        '-tb',
        '2',
        '--no-webui',
      ]);
      final diagnostics = StringBuffer();
      final stderr = server.stderr
          .transform(utf8.decoder)
          .listen(diagnostics.write);
      final stdout = server.stdout.drain<void>();
      final serverExit = server.exitCode;
      addTearDown(() async {
        server.kill();
        await serverExit;
        await stdout;
        await stderr.cancel();
      });
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final base = Uri.parse('http://127.0.0.1:$port');
      var ready = false;
      for (var attempt = 0; attempt < 60; attempt++) {
        try {
          final request = await client.getUrl(base.resolve('/health'));
          final response = await request.close();
          await response.drain<void>();
          if (response.statusCode == HttpStatus.ok) {
            ready = true;
            break;
          }
        } on SocketException {
          // The server has not opened its socket yet.
        }
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      expect(ready, isTrue, reason: diagnostics.toString());

      final observer = _TokenPromptObserver();
      final engine = LlamaEngine(LlamaBackend(), observers: [observer]);
      addTearDown(engine.dispose);
      await engine.loadModel(
        model.path,
        modelParams: const ModelParams(
          preferredBackend: GpuBackend.cpu,
          contextSize: 256,
          gpuLayers: 0,
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
        ),
      );
      expect((await engine.capabilities).supportsTokenPromptGeneration, isTrue);
      expect(await engine.getBackendName(), contains('CPU'));
      final ids = [
        0,
        0,
        ...await engine.tokenize(
          'Once upon a time, there was a',
          addSpecial: false,
        ),
      ];
      final roundTrip = await engine.tokenize(
        await engine.detokenize(ids),
        addSpecial: false,
      );
      expect(roundTrip, isNot(ids));
      final request = await client.postUrl(base.resolve('/completion'));
      request.headers.contentType = ContentType.json;
      request.write(
        jsonEncode({
          'prompt': ids,
          'n_predict': 1,
          'temperature': 0,
          'top_k': 1,
          'repeat_penalty': 1,
          'cache_prompt': false,
          'return_tokens': true,
        }),
      );
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      expect(response.statusCode, HttpStatus.ok, reason: body);
      final reference = jsonDecode(body) as Map<String, dynamic>;
      expect(reference['tokens_evaluated'], ids.length);
      final referenceIds = (reference['tokens'] as List<dynamic>).cast<int>();
      expect(referenceIds, hasLength(1));

      final output = engine.generateFromTokens(
        ids,
        params: const GenerationParams(
          maxTokens: 1,
          temp: 0,
          topK: 1,
          penalty: 1,
          topLogprobs: 0,
          reusePromptPrefix: false,
        ),
      );
      expect(await output.join(), reference['content']);
      expect(
        rawTokenLogprobs(output)!.map((t) => t.sampled.token),
        referenceIds,
      );
      expect(observer.operation!.promptTokenCount, ids.length);
      expect(observer.result!.usage!.promptTokens, ids.length);
      expect(observer.result!.usage!.cachedPromptTokens, 0);
      expect(observer.result!.usage!.completionTokens, 1);

      final prefill = engine.generateFromTokens([
        ...ids,
        referenceIds.single,
      ], params: const GenerationParams(maxTokens: 0, reusePromptPrefix: true));
      expect(await prefill.toList(), isEmpty);
      expect(observer.result!.finishReason, 'stop');
      expect(observer.result!.usage!.promptTokens, ids.length + 1);
      expect(observer.result!.usage!.cachedPromptTokens, ids.length);
      expect(observer.result!.usage!.completionTokens, 0);
      final perf = (await engine.getPerformanceContext())!;
      expect(perf.promptEvalTokens, 1);
      expect(perf.evalTokens, 0);
      expect(perf.sampleCount, 0);
    },
    skip: models == null || Platform.environment['LLAMA_SERVER'] == null
        ? 'Set LLAMADART_TEST_MODELS_DIR and LLAMA_SERVER.'
        : null,
  );

  test(
    'Qwen2.5 Metal capabilities match the native reasoning-budget export',
    () async {
      final file = File(
        path.join(models ?? 'models', 'qwen2.5-0.5b-instruct-q4_k_m.gguf'),
      );
      if (!Platform.isMacOS || !file.existsSync()) {
        markTestSkipped('Requires macOS and local Qwen2.5-0.5B weights');
        return;
      }
      final backend = NativeLlamaBackend();
      final engine = LlamaEngine(backend);
      addTearDown(engine.dispose);
      expect((await backend.generationCapabilities()).thinkingBudget, isFalse);
      await engine.loadModel(
        file.path,
        modelParams: const ModelParams(
          preferredBackend: GpuBackend.metal,
          contextSize: 512,
        ),
      );
      expect(await engine.getBackendName(), 'Metal');
      final wrapper = DynamicLibrary.open(
        path.absolute('.dart_tool', 'lib', 'libllamadart.dylib'),
      );
      final hasBudget = wrapper.providesSymbol(
        'llama_dart_sampler_init_reasoning_budget',
      );
      final caps = await engine.capabilities;
      expect(caps.supportsThinkingBudget, hasBudget);
      expect(
        caps.speculativeDecodingStrategies,
        contains(SpeculativeDecodingStrategy.mtp),
      );
      await expectLater(
        engine
            .generate(
              'Hello',
              params: const GenerationParams(
                speculativeDecodingConfig: SpeculativeDecodingConfig.mixed(
                  strategies: [SpeculativeDecodingStrategy.draftEagle3],
                ),
              ),
            )
            .drain<void>(),
        throwsA(isA<LlamaArgumentException>()),
      );
      final output = await engine
          .generate(
            'The capital of France is',
            params: const GenerationParams(
              maxTokens: 8,
              temp: 0,
              topK: 1,
              topP: 1,
              penalty: 1,
            ),
          )
          .join();
      expect(output, isNotEmpty);
      final withDraft = await engine
          .generate(
            'The capital of France is',
            params: GenerationParams(
              maxTokens: 8,
              temp: 0,
              topK: 1,
              topP: 1,
              penalty: 1,
              speculativeDecodingConfig: SpeculativeDecodingConfig.draftSimple(
                draftModel: ModelSource.path(file.path),
                draftTokenMax: 1,
              ),
            ),
          )
          .join();
      expect(withDraft, isNotEmpty);
      print(
        'Qwen2.5 Metal: supportsThinkingBudget=$hasBudget; typed missing draft; ordinary and external-draft generation passed',
      );
    },
  );

  test(
    'Gemma 4 Metal accepts external MTP without loading an in-file head',
    () async {
      final target = File(
        path.join(models ?? 'models', 'gemma-4-E2B-it-qat-UD-Q2_K_XL.gguf'),
      );
      final draft = File(
        path.join(models ?? 'models', 'mtp-gemma-4-E2B-it.gguf'),
      );
      if (!Platform.isMacOS || !target.existsSync() || !draft.existsSync()) {
        markTestSkipped(
          'Requires macOS, Gemma 4 E2B and its external MTP draft weights',
        );
        return;
      }
      final engine = LlamaEngine(NativeLlamaBackend());
      addTearDown(engine.dispose);
      await engine.loadModel(
        target.path,
        modelParams: const ModelParams(
          preferredBackend: GpuBackend.metal,
          contextSize: 1024,
          loadMtp: false,
        ),
      );
      expect(await engine.getBackendName(), 'Metal');
      expect(
        (await engine.capabilities).speculativeDecodingStrategies,
        contains(SpeculativeDecodingStrategy.mtp),
      );
      final output = await engine
          .generate(
            'The capital of France is',
            params: GenerationParams(
              maxTokens: 8,
              temp: 0,
              topK: 1,
              topP: 1,
              penalty: 1,
              speculativeDecodingConfig: SpeculativeDecodingConfig.mtp(
                draftModel: ModelSource.path(draft.path),
                draftTokenMax: 1,
              ),
            ),
          )
          .join();
      expect(output, isNotEmpty);
      print(
        'Gemma 4 E2B Metal: external MTP generation passed with loadMtp=false',
      );
    },
  );
}

final class _TokenPromptObserver extends LlamaEngineObserver {
  LlamaTokenCompletionOperation? operation;
  LlamaOperationResult? result;

  @override
  LlamaOperationObserver? onStart(LlamaOperation operation) {
    if (operation is! LlamaTokenCompletionOperation) return null;
    this.operation = operation;
    return _TokenPromptEnd(this);
  }
}

final class _TokenPromptEnd extends LlamaOperationObserver {
  _TokenPromptEnd(this.observer);

  final _TokenPromptObserver observer;

  @override
  void onEnd(LlamaOperationResult result) => observer.result = result;
}
