@TestOn('vm')
@Tags(['local-only'])
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/isolate_shutdown_releases.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:llamadart/src/core/grammar/json_schema_converter.dart';
import 'package:llamadart/src/core/template/handlers/gemma4_handler.dart';
import 'package:test/test.dart';

const _sampleSymbol = 'llama_dart_sampler_sample';
const _topKSymbol = 'llama_dart_sampler_init_grammar_top_k';
const _topKPSymbol = 'llama_dart_sampler_init_grammar_top_k_p';
const _lazyTopKPSymbol = 'llama_dart_sampler_init_grammar_lazy_top_k_p';
const _lazyWrapperName = 'llamadart-grammar-lazy-top-k-p';
const _wrapperName = 'llamadart-grammar-top-k-p';
const _budgetName = 'llamadart-reasoning-budget';
const _thoughtStart = '<|channel>thought\n';
const _thoughtEnd = '<channel|>';
const _forcedClose = '\nBudget exhausted.\n';
const _modelParams = ModelParams(
  gpuLayers: 0,
  preferredBackend: GpuBackend.cpu,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
  contextSize: 1024,
);
const _prompt =
    'Write a short summary about a lighthouse, give its sentiment, '
    'and list two actions. Output only JSON with summary, sentiment and actionItems.\n';
const _restrictedPrompt =
    'Return only a JSON object with keys name, age, and tags, in that order. '
    'Use name Ada Lovelace, age 36, and two tags: mathematics and computing. '
    'Each tag has a k string and a v number.\n';
const _restrictedGrammar = '''
root ::= "{" ws "\\"name\\"" ws ":" ws string ws "," ws "\\"age\\"" ws ":" ws integer ws "," ws "\\"tags\\"" ws ":" ws "[" ws tag ws "," ws tag ws "]" ws "}"
tag ::= "{" ws "\\"k\\"" ws ":" ws string ws "," ws "\\"v\\"" ws ":" ws number ws "}"
string ::= "\\"" [a-zA-Z0-9 .'_-]{1,48} "\\""
integer ::= [0-9]{1,3}
number ::= "-"? integer ("." [0-9]{1,4})?
ws ::= [ \\t\\n\\r]{0,4}
''';
const _toolTrigger = '<tool_call>';
const _gemmaToolTrigger = '<|tool_call>';
const _gemmaToolEnd = '<tool_call|>';
const _toolPrompt =
    '<|im_start|>system\n'
    '# Tools\n\nYou may call one or more functions to assist with the user query.\n'
    'You are provided with function signatures within <tools></tools> XML tags:\n'
    '<tools>\n{"type":"function","function":{"name":"get_weather",'
    '"description":"Get the current weather in a city.",'
    '"parameters":{"type":"object","properties":{"city":{"type":"string"}},'
    '"required":["city"]}}}\n</tools>\n\n'
    'For each function call, return a json object with function name and arguments '
    'within <tool_call></tool_call> XML tags:\n'
    '<tool_call>\n{"name": <function-name>, "arguments": <args-json-object>}\n'
    '</tool_call><|im_end|>\n'
    '<|im_start|>user\nCall get_weather with city Paris. Return only the tool call.'
    '<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n';
const _toolGrammar = r'''
root ::= "<tool_call>" ws "{" ws "\"name\"" ws ":" ws "\"get_weather\"" ws "," ws "\"arguments\"" ws ":" ws "{" ws "\"city\"" ws ":" ws string ws "}" ws "}" ws "</tool_call>"
string ::= "\"" [a-zA-Z .'-]{1,48} "\""
ws ::= [ \t\n\r]{0,4}
''';
const _repeatPrompt =
    'Repeat the word echo ten times, separated by commas. '
    'Output only the words.\necho, echo, echo, echo, echo, echo, echo, echo, '
    'echo, echo\nAgain:\n';
const _repeatGrammar = '''
root ::= word ("," " " word){9}
word ::= [a-z]{1,10}
''';
const _params = GenerationParams(
  maxTokens: 128,
  topK: 1,
  topP: 0.95,
  minP: 0.05,
  temp: 0,
  seed: 7,
  penalty: 1.1,
  reusePromptPrefix: false,
);
const _studioParams = GenerationParams(
  maxTokens: 128,
  temp: 1.0,
  topK: 64,
  topP: 0.95,
  minP: 0.0,
  penalty: 1.0,
  seed: 7,
  reusePromptPrefix: false,
);
const _schema = {
  'type': 'object',
  'properties': {
    'summary': {'type': 'string'},
    'sentiment': {
      'enum': ['positive', 'neutral', 'negative'],
    },
    'actionItems': {
      'type': 'array',
      'items': {'type': 'string'},
      'maxItems': 2,
    },
  },
  'required': ['summary', 'sentiment', 'actionItems'],
  'additionalProperties': false,
};

typedef _SampleNative =
    Int32 Function(Pointer<llama_sampler>, Pointer<llama_context>, Int32);

typedef _WrapTopKPNative =
    Pointer<llama_sampler> Function(
      Pointer<llama_sampler>,
      Int32,
      Float,
      Float,
      Size,
    );

typedef _ProbeResult = ({
  String text,
  List<int> ids,
  double sampleMs,
  List<int> sampleMicros,
  List<LlamaGeneratedTokenLogprobs> logprobs,
});

void main() {
  final modelPath = Platform.environment['LLAMADART_GEMMA4_GRAMMAR_MODEL'];
  final gemmaThinking =
      Platform.environment['LLAMADART_GRAMMAR_BENCH_THINKING'] != '0';

  test(
    'strict grammar token parity and sampling cost for greedy and stochastic JSON',
    () async {
      if (modelPath == null || !File(modelPath).existsSync()) {
        fail('Set LLAMADART_GEMMA4_GRAMMAR_MODEL to an existing GGUF.');
      }
      final receiptPath = Platform.environment['LLAMADART_GRAMMAR_BENCH_JSON'];
      final receiptFile = receiptPath == null || receiptPath.isEmpty
          ? null
          : File(receiptPath);
      if (receiptFile != null &&
          FileSystemEntity.typeSync(receiptFile.path, followLinks: false) !=
              FileSystemEntityType.notFound) {
        fail('Set LLAMADART_GRAMMAR_BENCH_JSON to a new file path.');
      }
      LlamaCppService().initializeBackend();
      final cancel = calloc<Int8>();
      addTearDown(() => calloc.free(cancel));

      final full = _GenerationProbe(modelPath, fast: false);
      addTearDown(full.dispose);
      final fast = _GenerationProbe(modelPath, fast: true);
      addTearDown(fast.dispose);
      final grammar = JsonSchemaConverter.convert(_schema);
      final modelBasename = File(modelPath).uri.pathSegments.last;
      final receipt = StringBuffer();

      void recordTiming(
        String label,
        int samplesWithEog,
        List<double> fullSamples,
        List<double> fastSamples,
      ) {
        final fullMedian = _median(fullSamples);
        final fastMedian = _median(fastSamples);
        expect(fastMedian, lessThan(fullMedian), reason: label);
        if (receiptFile == null) return;
        receipt.writeln(
          jsonEncode({
            'label': label,
            'pairs': fullSamples.length,
            'samplesWithEog': samplesWithEog,
            'fullMedianMsPerToken': fullMedian,
            'fastMedianMsPerToken': fastMedian,
            'speedup': fastMedian == 0 ? null : fullMedian / fastMedian,
            'exactTokenParity': true,
            'exactLogprobParity': null,
            'modelBasename': modelBasename,
          }),
        );
      }

      final threeFieldCases = [
        (
          'greedy typical',
          _params.copyWith(grammar: grammar, topK: 40, typicalP: 0.9),
          4,
        ),
        ('greedy', _params.copyWith(grammar: grammar), 4),
        ('greedy K=40', _params.copyWith(grammar: grammar, topK: 40), 4),
        ('greedy K=0', _params.copyWith(grammar: grammar, topK: 0), 4),
        ('greedy K=65', _params.copyWith(grammar: grammar, topK: 65), 4),
        ('seeded', _params.copyWith(grammar: grammar, topK: 64, temp: 0.8), 4),
        (
          'studio 3-field seed=1',
          _studioParams.copyWith(grammar: grammar, seed: 1),
          2,
        ),
        (
          'studio 3-field seed=7',
          _studioParams.copyWith(grammar: grammar, seed: 7),
          4,
        ),
        (
          'studio 3-field seed=42',
          _studioParams.copyWith(grammar: grammar, seed: 42),
          2,
        ),
        (
          'topP-only K=0 P=0.95',
          _studioParams.copyWith(grammar: grammar, topK: 0, topP: 0.95),
          2,
        ),
        (
          'minP-only K=64 P=1.0 minP=0.05',
          _studioParams.copyWith(
            grammar: grammar,
            topK: 64,
            topP: 1.0,
            minP: 0.05,
          ),
          2,
        ),
      ];

      for (final (label, params, pairs) in threeFieldCases) {
        final fullWarmup = await full.run(params, cancel);
        final fastWarmup = await fast.run(params, cancel);
        expect(fastWarmup.text, fullWarmup.text);
        expect(fastWarmup.ids, fullWarmup.ids);
        expect(
          jsonDecode(fullWarmup.text),
          isA<Map<String, dynamic>>()
              .having(
                (value) => value.keys,
                'keys',
                unorderedEquals(_schema['required']! as List<String>),
              )
              .having((value) => value['summary'], 'summary', isNotEmpty),
        );

        final fullSamples = <double>[];
        final fastSamples = <double>[];
        for (var i = 0; i < pairs; i++) {
          final fastFirst = i.isOdd;
          final first = await (fastFirst ? fast : full).run(params, cancel);
          final second = await (fastFirst ? full : fast).run(params, cancel);
          final fullResult = fastFirst ? second : first;
          final fastResult = fastFirst ? first : second;
          expect(fastResult.ids, fullWarmup.ids);
          expect(fullResult.ids, fullWarmup.ids);
          expect(fastResult.text, fullWarmup.text);
          fullSamples.add(fullResult.sampleMs);
          fastSamples.add(fastResult.sampleMs);
          stdout.writeln(
            '$label, ${fullResult.ids.length} samples including EOG, '
            'full ${fullResult.sampleMs.toStringAsFixed(3)} ms/token, '
            'fast ${fastResult.sampleMs.toStringAsFixed(3)} ms/token',
          );
        }
        recordTiming(label, fullWarmup.ids.length, fullSamples, fastSamples);
      }

      for (final seed in [1, 7, 42]) {
        final params = _studioParams.copyWith(
          grammar: _restrictedGrammar,
          seed: seed,
        );
        final fullWarmup = await full.run(
          params,
          cancel,
          prompt: _restrictedPrompt,
        );
        final fastWarmup = await fast.run(
          params,
          cancel,
          prompt: _restrictedPrompt,
        );
        expect(fastWarmup.text, fullWarmup.text);
        expect(fastWarmup.ids, fullWarmup.ids);
        expect(
          jsonDecode(fullWarmup.text),
          isA<Map<String, dynamic>>()
              .having(
                (value) => value.keys,
                'keys',
                unorderedEquals(['name', 'age', 'tags']),
              )
              .having((value) => value['tags'], 'tags', hasLength(2)),
        );

        final fullSamples = <double>[];
        final fastSamples = <double>[];
        for (final fastFirst in [false, true]) {
          final first = await (fastFirst ? fast : full).run(
            params,
            cancel,
            prompt: _restrictedPrompt,
          );
          final second = await (fastFirst ? full : fast).run(
            params,
            cancel,
            prompt: _restrictedPrompt,
          );
          final fullResult = fastFirst ? second : first;
          final fastResult = fastFirst ? first : second;
          expect(fastResult.ids, fullWarmup.ids);
          expect(fullResult.ids, fullWarmup.ids);
          expect(fastResult.text, fullWarmup.text);
          fullSamples.add(fullResult.sampleMs);
          fastSamples.add(fastResult.sampleMs);
          stdout.writeln(
            'studio restricted seed=$seed, '
            '${fullResult.ids.length} samples including EOG, '
            'full ${fullResult.sampleMs.toStringAsFixed(3)} ms/token, '
            'fast ${fastResult.sampleMs.toStringAsFixed(3)} ms/token',
          );
        }
        recordTiming(
          'studio restricted seed=$seed',
          fullWarmup.ids.length,
          fullSamples,
          fastSamples,
        );
      }

      final escaped = jsonEncode({'summary': 'A quoted "line" beside 𰻞.\n'});
      final escapedParams = _params.copyWith(
        grammar: 'root ::= ${jsonEncode(escaped)}',
      );
      final fullEscaped = await full.run(escapedParams, cancel);
      final fastEscaped = await fast.run(escapedParams, cancel);
      expect(fastEscaped.text, escaped);
      expect(fastEscaped.ids, fullEscaped.ids);
      expect(
        fastEscaped.ids.any(fast.hasPartialUtf8),
        isTrue,
        reason: 'The Unicode scalar should span token pieces.',
      );

      final held = IsolateShutdownReleases.current.debugHeldForTesting;
      expect(
        await fast.cancelAfterFirst(escapedParams, cancel),
        lessThan(fastEscaped.ids.length),
      );
      expect(IsolateShutdownReleases.current.debugHeldForTesting, held);
      fast.reload(modelPath);
      expect((await fast.run(escapedParams, cancel)).ids, fullEscaped.ids);
      if (receiptFile != null) {
        await receiptFile.create(exclusive: true);
        await receiptFile.writeAsString(receipt.toString());
      }
    },
    timeout: const Timeout(Duration(minutes: 15)),
  );

  test(
    'extended grammar routing preserves tokens and reduces sample time on the pinned runtime',
    () async {
      if (modelPath == null || !File(modelPath).existsSync()) {
        fail('Set LLAMADART_GEMMA4_GRAMMAR_MODEL to an existing GGUF.');
      }
      LlamaCppService().initializeBackend();
      final cancel = calloc<Int8>();
      addTearDown(() => calloc.free(cancel));
      final raw = _GenerationProbe(modelPath, fast: false);
      addTearDown(raw.dispose);
      final routed = _GenerationProbe(modelPath, fast: true);
      addTearDown(routed.dispose);

      final structured = _studioParams.copyWith(grammar: _restrictedGrammar);
      final qwen3 =
          Platform.environment['LLAMADART_GRAMMAR_BENCH_QWEN3'] == '1';
      expect(routed.hasLazyWrapper, isTrue, reason: 'Requires v1.2.0-6.');
      final gemma4 = !qwen3 && gemmaThinking;
      final gemmaHandler = Gemma4Handler();
      final tools = [
        ToolDefinition(
          name: 'get_weather',
          description: 'Get the current weather in a city.',
          parameters: [ToolParam.string('city', required: true)],
          handler: (_) async => 'Sunny',
        ),
      ];
      final toolMarker = gemma4 ? _gemmaToolTrigger : _toolTrigger;
      final triggers = qwen3 || gemma4
          ? raw.service.tokenize(raw._model, toolMarker, false)
          : const <int>[];
      if (qwen3 || gemma4) expect(triggers, hasLength(1));
      var toolPrompt = _toolPrompt;
      if (gemma4) {
        final metadata = raw.service.getMetadata(raw._model);
        toolPrompt = gemmaHandler
            .render(
              templateSource: metadata['tokenizer.chat_template']!,
              metadata: metadata,
              messages: const [
                LlamaChatMessage.fromText(
                  role: LlamaChatRole.user,
                  text:
                      'Call get_weather with city Paris. Return only the tool call.',
                ),
              ],
              tools: tools,
              enableThinking: false,
            )
            .prompt;
      }
      final cases = [
        (
          'min-p only',
          structured.copyWith(topK: 0, topP: 1.0, minP: 0.05),
          _restrictedPrompt,
          null,
        ),
        (
          'top-k 200',
          structured.copyWith(topK: 200, topP: 0.9),
          _restrictedPrompt,
          null,
        ),
        (
          'adaptive-p',
          structured.copyWith(topK: 40, topP: 0.9, adaptiveTarget: 0.5),
          _restrictedPrompt,
          null,
        ),
        if (qwen3 || gemma4)
          (
            'lazy tool call',
            _studioParams.copyWith(
              grammar: gemma4
                  ? gemmaHandler.buildGrammar(tools)!
                  : _toolGrammar,
              grammarLazy: true,
              preservedTokens: gemma4 ? [_gemmaToolTrigger, _gemmaToolEnd] : [],
              grammarTriggers: [
                GenerationGrammarTrigger.typed(
                  type: GrammarTriggerType.token,
                  value: toolMarker,
                  token: triggers.single,
                ),
              ],
              topK: 40,
              topP: 0.9,
              temp: 0.8,
              seed: 1234,
            ),
            toolPrompt,
            triggers.single,
          ),
      ];
      for (final (label, params, prompt, trigger) in cases) {
        Future<_ProbeResult> run(_GenerationProbe probe) =>
            probe.run(params, cancel, prompt: prompt);

        final reference = await run(raw);
        final warm = await run(routed);
        expect(warm.ids, reference.ids, reason: label);
        expect(warm.text, reference.text, reason: label);
        final triggerIndex = trigger == null
            ? -1
            : reference.ids.indexOf(trigger);
        if (trigger == null) {
          expect(jsonDecode(reference.text), isA<Map<String, dynamic>>());
        } else {
          expect(
            triggerIndex,
            inInclusiveRange(0, reference.ids.length - 2),
            reason: reference.text,
          );
          if (gemma4) {
            final parsed = gemmaHandler.parseWithTools(
              reference.text,
              tools: tools,
            );
            expect(parsed.toolCalls, hasLength(1), reason: reference.text);
            final call = parsed.toolCalls.single.function!;
            expect(call.name, 'get_weather');
            expect(jsonDecode(call.arguments!), {'city': 'Paris'});
          } else {
            final tool = RegExp(
              r'<tool_call>\s*(\{.*?\})\s*</tool_call>',
              dotAll: true,
            ).firstMatch(reference.text);
            expect(tool, isNotNull, reason: reference.text);
            expect(jsonDecode(tool!.group(1)!), {
              'name': 'get_weather',
              'arguments': {'city': 'Paris'},
            });
          }
        }

        final rawSamples = <_ProbeResult>[];
        final routedSamples = <_ProbeResult>[];
        for (final routedFirst in [false, true, false, true]) {
          final first = await run(routedFirst ? routed : raw);
          final second = await run(routedFirst ? raw : routed);
          expect(first.ids, reference.ids, reason: label);
          expect(second.ids, reference.ids, reason: label);
          rawSamples.add(routedFirst ? second : first);
          routedSamples.add(routedFirst ? first : second);
        }

        final rawTiming = _timing(rawSamples.map((r) => r.sampleMs));
        final routedTiming = _timing(routedSamples.map((r) => r.sampleMs));
        stdout.writeln(
          '$label, ${reference.ids.length} samples including EOG, '
          'raw ${_formatTiming(rawTiming)}, routed ${_formatTiming(routedTiming)}',
        );
        expect(routedTiming.median, lessThan(rawTiming.median), reason: label);
        if (triggerIndex >= 0) {
          final awaitingCount = triggerIndex + 1;
          final constrainedCount = reference.ids.length - awaitingCount;
          ({double median, double minimum}) phaseTiming(
            List<_ProbeResult> results,
            int start,
            int count,
          ) => _timing(
            results.map(
              (result) =>
                  result.sampleMicros
                      .skip(start)
                      .take(count)
                      .reduce((a, b) => a + b) /
                  count /
                  1000,
            ),
          );
          final rawAwaiting = phaseTiming(rawSamples, 0, awaitingCount);
          final routedAwaiting = phaseTiming(routedSamples, 0, awaitingCount);
          final rawConstrained = phaseTiming(
            rawSamples,
            awaitingCount,
            constrainedCount,
          );
          final routedConstrained = phaseTiming(
            routedSamples,
            awaitingCount,
            constrainedCount,
          );
          stdout.writeln(
            'lazy awaiting ($awaitingCount tokens) raw ${_formatTiming(rawAwaiting)}, '
            'routed ${_formatTiming(routedAwaiting)}; '
            'constrained ($constrainedCount tokens) raw ${_formatTiming(rawConstrained)}, '
            'routed ${_formatTiming(routedConstrained)}',
          );
          expect(routedConstrained.median, lessThan(rawConstrained.median));
        }
      }
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );

  test(
    'DRY ahead of strict grammar keeps raw and wrapped token parity',
    () async {
      if (modelPath == null || !File(modelPath).existsSync()) {
        fail('Set LLAMADART_GEMMA4_GRAMMAR_MODEL to an existing GGUF.');
      }
      LlamaCppService().initializeBackend();
      final cancel = calloc<Int8>();
      addTearDown(() => calloc.free(cancel));
      final full = _GenerationProbe(modelPath, fast: false);
      addTearDown(full.dispose);
      final fast = _GenerationProbe(modelPath, fast: true);
      addTearDown(fast.dispose);

      for (final (label, base) in [
        ('greedy', _params.copyWith(topK: 40)),
        ('temp 0.1', _studioParams.copyWith(temp: 0.1)),
        ('studio seed=7', _studioParams),
      ]) {
        final withoutDry = base.copyWith(grammar: _repeatGrammar);
        final params = withoutDry.copyWith(dryMultiplier: 0.8);
        final baseline = await full.run(
          withoutDry,
          cancel,
          prompt: _repeatPrompt,
        );
        final reference = await full.run(params, cancel, prompt: _repeatPrompt);
        expect(full._names, containsAllInOrder(['dry', 'grammar', 'top-k']));
        expect(reference.ids, isNot(baseline.ids), reason: label);
        expect(
          reference.text,
          matches(RegExp(r'^[a-z]{1,10}(, [a-z]{1,10}){9}$')),
          reason: label,
        );

        final fullSamples = <double>[];
        final fastSamples = <double>[];
        for (final fastFirst in [false, true, false, true]) {
          final first = await (fastFirst ? fast : full).run(
            params,
            cancel,
            prompt: _repeatPrompt,
          );
          final second = await (fastFirst ? full : fast).run(
            params,
            cancel,
            prompt: _repeatPrompt,
          );
          expect(first.ids, reference.ids, reason: label);
          expect(second.ids, reference.ids, reason: label);
          fullSamples.add((fastFirst ? second : first).sampleMs);
          fastSamples.add((fastFirst ? first : second).sampleMs);
        }
        expect(fast._names, containsAllInOrder(['dry', _wrapperName, 'top-k']));
        final fullMedian = _median(fullSamples);
        final fastMedian = _median(fastSamples);
        expect(fastMedian, lessThan(fullMedian), reason: label);
        stdout.writeln(
          'DRY $label, ${fullSamples.length} pairs, '
          '${reference.ids.length} samples including EOG, '
          'without DRY "${baseline.text}", with DRY "${reference.text}", '
          'full ${fullMedian.toStringAsFixed(3)} ms/token, '
          'fast ${fastMedian.toStringAsFixed(3)} ms/token',
        );
      }
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );

  for (final (withBudget, withDry) in [
    if (gemmaThinking) (true, false),
    if (gemmaThinking) (true, true),
    (false, false),
  ]) {
    final label = withBudget
        ? 'Gemma 4 thinking budget${withDry ? ' and DRY' : ''}'
        : 'top logprobs';
    test('strict grammar parity with $label', () async {
      if (modelPath == null || !File(modelPath).existsSync()) {
        fail('Set LLAMADART_GEMMA4_GRAMMAR_MODEL to an existing GGUF.');
      }
      LlamaCppService().initializeBackend();
      final cancel = calloc<Int8>();
      addTearDown(() => calloc.free(cancel));
      final full = _GenerationProbe(modelPath, fast: false);
      addTearDown(full.dispose);
      final fast = _GenerationProbe(modelPath, fast: true);
      addTearDown(fast.dispose);

      final grammar = JsonSchemaConverter.convert(_schema);
      final params = withBudget
          ? _studioParams.copyWith(
              grammar: grammar,
              maxTokens: 256,
              thinkingBudget: const ThinkingBudget(
                maxTokens: 24,
                startTag: _thoughtStart,
                endTag: _thoughtEnd,
                forcedMessage: _forcedClose,
              ),
              preservedTokens: const [_thoughtEnd],
              dryMultiplier: withDry ? 0.8 : 0,
            )
          : _studioParams.copyWith(grammar: grammar, topLogprobs: 5);
      final prompt = withBudget
          ? '<|turn>system\n<|think|>\n<turn|>\n'
                '<|turn>user\n$_prompt'
                'Think in detail about the possible actions before answering.'
                '<turn|>\n<|turn>model\n$_thoughtStart'
          : _prompt;

      final reference = await full.run(params, cancel, prompt: prompt);
      final String json;
      if (withBudget) {
        final close = reference.text.indexOf('$_forcedClose$_thoughtEnd');
        expect(close, greaterThan(0), reason: 'Expected forced thought close');
        json = reference.text.substring(
          close + _forcedClose.length + _thoughtEnd.length,
        );
      } else {
        json = reference.text;
        expect(
          reference.logprobs.map((entry) => entry.sampled.token),
          reference.ids.take(reference.ids.length - 1),
        );
        expect(
          reference.logprobs.map((entry) => entry.top.length),
          everyElement(5),
        );
        expect(
          reference.logprobs.expand((entry) => entry.sampled.bytes),
          utf8.encode(reference.text),
        );
      }
      expect(
        jsonDecode(json),
        isA<Map<String, dynamic>>()
            .having(
              (value) => value.keys,
              'keys',
              unorderedEquals(_schema['required']! as List<String>),
            )
            .having((value) => value['summary'], 'summary', isNotEmpty),
      );

      final referenceLogprobs = _logprobBits(reference.logprobs);
      void expectParity(_ProbeResult result) {
        expect(result.ids, reference.ids);
        expect(result.text, reference.text);
        expect(_logprobBits(result.logprobs), referenceLogprobs);
      }

      expectParity(await fast.run(params, cancel, prompt: prompt));
      final fullSamples = <double>[];
      final fastSamples = <double>[];
      for (final fastFirst in [false, true]) {
        final first = await (fastFirst ? fast : full).run(
          params,
          cancel,
          prompt: prompt,
        );
        final second = await (fastFirst ? full : fast).run(
          params,
          cancel,
          prompt: prompt,
        );
        expectParity(first);
        expectParity(second);
        fullSamples.add((fastFirst ? second : first).sampleMs);
        fastSamples.add((fastFirst ? first : second).sampleMs);
      }
      final fullMedian = _median(fullSamples);
      final fastMedian = _median(fastSamples);
      expect(fastMedian, lessThan(fullMedian));
      stdout.writeln(
        '$label, ${fullSamples.length} pairs, '
        '${reference.ids.length} samples including EOG, '
        '${reference.logprobs.length} logprob entries, '
        'full ${fullMedian.toStringAsFixed(3)} ms/token, '
        'fast ${fastMedian.toStringAsFixed(3)} ms/token',
      );
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
}

double _median(List<double> values) {
  final sorted = List<double>.of(values)..sort();
  return sorted[sorted.length ~/ 2];
}

({double median, double minimum}) _timing(Iterable<double> values) {
  final sorted = values.toList()..sort();
  return (
    median: (sorted[(sorted.length - 1) ~/ 2] + sorted[sorted.length ~/ 2]) / 2,
    minimum: sorted.first,
  );
}

String _formatTiming(({double median, double minimum}) timing) =>
    '${timing.median.toStringAsFixed(3)} median / '
    '${timing.minimum.toStringAsFixed(3)} min ms/token';

List<Object> _logprobBits(List<LlamaGeneratedTokenLogprobs> entries) {
  final bits = ByteData(8);
  List<Object> encode(LlamaTokenLogprob entry) {
    bits.setFloat64(0, entry.logprob);
    return [entry.token, entry.bytes, bits.getUint64(0)];
  }

  return [
    for (final entry in entries)
      [encode(entry.sampled), for (final token in entry.top) encode(token)],
  ];
}

final class _GenerationProbe {
  _GenerationProbe(String path, {required this.fast}) {
    final isWindows = Platform.isWindows;
    final sampleAddress = ExitTeardownApi.symbolAddress(
      _sampleSymbol,
      isWindows: isWindows,
    );
    final sample = sampleAddress
        .cast<NativeFunction<_SampleNative>>()
        .asFunction<
          int Function(Pointer<llama_sampler>, Pointer<llama_context>, int)
        >();
    _sample = NativeCallable<_SampleNative>.isolateLocal((
      Pointer<llama_sampler> chain,
      Pointer<llama_context> ctx,
      int index,
    ) {
      if (_ids.isEmpty) {
        _names = [
          for (var i = 0; i < llama_sampler_chain_n(chain); i++)
            llama_sampler_name(
              llama_sampler_chain_get(chain, i),
            ).cast<Utf8>().toDartString(),
        ];
      }
      _sampleTimer
        ..reset()
        ..start();
      final token = sample(chain, ctx, index);
      _sampleTimer.stop();
      _sampleMicros.add(_sampleTimer.elapsedMicroseconds);
      _ids.add(token);
      return token;
    }, exceptionalReturn: LLAMA_TOKEN_NULL);
    final exit = ExitTeardownApi.tryResolve(
      isWindows: isWindows,
      symbol: (name) => name == _sampleSymbol
          ? _sample.nativeFunction
          : ExitTeardownApi.symbolAddress(name, isWindows: isWindows),
    )!;
    NativeCallable<_WrapTopKPNative> recordWrapper(String name) {
      final wrap = NativeBarrierApi.symbolAddress(name, isWindows: isWindows)
          .cast<NativeFunction<_WrapTopKPNative>>()
          .asFunction<GrammarTopKPInitializer>();
      return NativeCallable<_WrapTopKPNative>.isolateLocal((
        Pointer<llama_sampler> grammar,
        int topK,
        double topP,
        double minP,
        int minKeep,
      ) {
        _wraps++;
        return wrap(grammar, topK, topP, minP, minKeep);
      });
    }

    final barrier = NativeBarrierApi.tryResolve(
      isWindows: isWindows,
      symbol: (name) {
        if (!fast &&
            (name == _topKPSymbol ||
                name == _topKSymbol ||
                name == _lazyTopKPSymbol)) {
          throw ArgumentError.value(name, 'name', 'missing');
        }
        if (name == _topKPSymbol || name == _lazyTopKPSymbol) {
          final wrapper = recordWrapper(name);
          _wrappers.add(wrapper);
          return wrapper.nativeFunction;
        }
        return NativeBarrierApi.symbolAddress(name, isWindows: isWindows);
      },
    )!;
    hasLazyWrapper = barrier.samplerInitGrammarLazyTopKP != null;
    service = LlamaCppService(
      objectCalls: LlamaCppObjectCalls.tracked(
        exit,
        barrier: barrier,
        isWindows: isWindows,
      ),
    )..initializeBackend();
    _model = service.loadModel(path, _modelParams);
    context = service.createContext(_model, _modelParams);
  }

  final bool fast;
  late final NativeCallable<_SampleNative> _sample;
  final _wrappers = <NativeCallable<_WrapTopKPNative>>[];
  late final bool hasLazyWrapper;
  var _wraps = 0;
  late final LlamaCppService service;
  late int _model;
  late int context;
  final _ids = <int>[];
  final _sampleTimer = Stopwatch();
  final _sampleMicros = <int>[];
  late List<String> _names;

  Future<_ProbeResult> run(
    GenerationParams params,
    Pointer<Int8> cancel, {
    String prompt = _prompt,
  }) async {
    _ids.clear();
    _sampleMicros.clear();
    final wraps = _wraps;
    final logprobs = <LlamaGeneratedTokenLogprobs>[];
    final text = await utf8.decoder
        .bind(
          service.generate(
            context,
            prompt,
            params,
            cancel.address,
            countPromptTokensInPenalties: true,
            onLimit: (limit) => fail('Expected EOG, reached $limit'),
            onTokenLogprobs: logprobs.addAll,
          ),
        )
        .join();
    final perf = service.getPerformanceContext(context)!;
    expect(_wraps - wraps, fast ? 1 : 0);
    final grammarName = fast
        ? (params.grammarLazy ? _lazyWrapperName : _wrapperName)
        : 'grammar';
    expect(
      _names,
      contains(params.thinkingBudget != null ? _budgetName : grammarName),
    );
    expect(_ids, hasLength(perf.evalTokens + 1));
    return (
      text: text,
      ids: List.of(_ids),
      sampleMs: perf.sampleMs / _ids.length,
      sampleMicros: List.of(_sampleMicros),
      logprobs: logprobs,
    );
  }

  void reload(String path) {
    service.freeModel(_model);
    _model = service.loadModel(path, _modelParams);
    context = service.createContext(_model, _modelParams);
  }

  bool hasPartialUtf8(int token) =>
      service.detokenize(_model, [token], false).contains('\uFFFD');

  Future<int> cancelAfterFirst(
    GenerationParams params,
    Pointer<Int8> cancel,
  ) async {
    _ids.clear();
    await service.generate(context, _prompt, params, cancel.address).first;
    return _ids.length;
  }

  void dispose() {
    service.dispose();
    _sample.close();
    for (final wrapper in _wrappers) {
      wrapper.close();
    }
  }
}
