@TestOn('vm')
@Tags(['local-only'])
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/isolate_shutdown_releases.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:llamadart/src/core/grammar/json_schema_converter.dart';
import 'package:test/test.dart';

const _sampleSymbol = 'llama_dart_sampler_sample';
const _wrapSymbol = 'llama_dart_sampler_init_grammar_top_k';
const _wrapperName = 'llamadart-grammar-top-k';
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

void main() {
  final modelPath = Platform.environment['LLAMADART_GEMMA4_GRAMMAR_MODEL'];

  test(
    'Gemma 4 token parity and sampling cost for greedy and seeded JSON',
    () async {
      if (modelPath == null || !File(modelPath).existsSync()) {
        fail('Set LLAMADART_GEMMA4_GRAMMAR_MODEL to a Gemma 4 GGUF.');
      }
      LlamaCppService().initializeBackend();
      final cancel = calloc<Int8>();
      addTearDown(() => calloc.free(cancel));

      final full = _GenerationProbe(modelPath, fast: false);
      addTearDown(full.dispose);
      final fast = _GenerationProbe(modelPath, fast: true);
      addTearDown(fast.dispose);
      final grammar = JsonSchemaConverter.convert(_schema);

      for (final (label, params) in [
        (
          'greedy typical',
          _params.copyWith(grammar: grammar, topK: 40, typicalP: 0.9),
        ),
        ('greedy', _params.copyWith(grammar: grammar)),
        ('greedy K=40', _params.copyWith(grammar: grammar, topK: 40)),
        ('greedy K=0', _params.copyWith(grammar: grammar, topK: 0)),
        ('greedy K=65', _params.copyWith(grammar: grammar, topK: 65)),
        ('seeded', _params.copyWith(grammar: grammar, topK: 64, temp: 0.8)),
      ]) {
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

        for (final fastFirst in [false, true, false, true]) {
          final first = await (fastFirst ? fast : full).run(params, cancel);
          final second = await (fastFirst ? full : fast).run(params, cancel);
          final fullResult = fastFirst ? second : first;
          final fastResult = fastFirst ? first : second;
          expect(fastResult.ids, fullWarmup.ids);
          expect(fullResult.ids, fullWarmup.ids);
          expect(fastResult.text, fullWarmup.text);
          stdout.writeln(
            '$label, ${fullResult.ids.length} samples including EOG, '
            'full ${fullResult.sampleMs.toStringAsFixed(3)} ms/token, '
            'fast ${fastResult.sampleMs.toStringAsFixed(3)} ms/token',
          );
        }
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
    },
    timeout: const Timeout(Duration(minutes: 12)),
  );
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
      final token = sample(chain, ctx, index);
      _ids.add(token);
      return token;
    }, exceptionalReturn: LLAMA_TOKEN_NULL);
    final exit = ExitTeardownApi.tryResolve(
      isWindows: isWindows,
      symbol: (name) => name == _sampleSymbol
          ? _sample.nativeFunction
          : ExitTeardownApi.symbolAddress(name, isWindows: isWindows),
    )!;
    final barrier = NativeBarrierApi.tryResolve(
      isWindows: isWindows,
      symbol: (name) {
        if (!fast && name == _wrapSymbol) {
          throw ArgumentError.value(name, 'name', 'missing');
        }
        return NativeBarrierApi.symbolAddress(name, isWindows: isWindows);
      },
    )!;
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
  late final LlamaCppService service;
  late int _model;
  late int context;
  final _ids = <int>[];
  late List<String> _names;

  Future<({String text, List<int> ids, double sampleMs})> run(
    GenerationParams params,
    Pointer<Int8> cancel,
  ) async {
    _ids.clear();
    final text = await utf8.decoder
        .bind(
          service.generate(
            context,
            _prompt,
            params,
            cancel.address,
            countPromptTokensInPenalties: true,
            onLimit: (limit) => fail('Expected EOG, reached $limit'),
          ),
        )
        .join();
    final perf = service.getPerformanceContext(context)!;
    expect(_names, contains(fast ? _wrapperName : 'grammar'));
    expect(_ids, hasLength(perf.evalTokens + 1));
    return (
      text: text,
      ids: List.of(_ids),
      sampleMs: perf.sampleMs / _ids.length,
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
  }
}
