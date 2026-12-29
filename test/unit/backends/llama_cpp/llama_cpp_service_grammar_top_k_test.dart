@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:mirrors';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/isolate_shutdown_releases.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

const _budgetSymbol = 'llama_dart_sampler_init_reasoning_budget';
const _budgetName = 'llamadart-reasoning-budget';
const _thinkingBudget = ThinkingBudget(
  maxTokens: 1,
  startTag: 'a',
  endTag: 'b',
);
const _topKSymbol = 'llama_dart_sampler_init_grammar_top_k';
const _topKPSymbol = 'llama_dart_sampler_init_grammar_top_k_p';
const _lazyTopKPSymbol = 'llama_dart_sampler_init_grammar_lazy_top_k_p';
const _topKWrapperName = 'llamadart-grammar-top-k';
const _topKPWrapperName = 'llamadart-grammar-top-k-p';
const _minVocab = 128 * 1024;
const _params = GenerationParams(grammar: 'root ::= "a"', topK: 1, temp: 0);
const _modelParams = ModelParams(
  gpuLayers: 0,
  preferredBackend: GpuBackend.cpu,
);

typedef _WrapTopKNative =
    Pointer<llama_sampler> Function(Pointer<llama_sampler>, Int32);
typedef _WrapTopKPNative =
    Pointer<llama_sampler> Function(
      Pointer<llama_sampler>,
      Int32,
      Float,
      Float,
      Size,
    );
typedef _InitBudgetNative =
    Pointer<llama_sampler> Function(
      Pointer<llama_vocab>,
      Pointer<Char>,
      Pointer<Char>,
      Pointer<Char>,
      Int32,
      Bool,
      Pointer<llama_sampler>,
      Pointer<Int32>,
      Int32,
    );
typedef _FreeNative = Void Function(Pointer<llama_sampler>);
typedef _TopKPCall = ({int topK, double topP, double minP, int minKeep});

void main() {
  late Directory directory;
  late String path;
  late final Pointer<llama_sampler> Function(Pointer<llama_sampler>, int)
  nativeWrapTopK;
  late final Pointer<llama_sampler> Function(
    Pointer<llama_sampler>,
    int,
    double,
    double,
    int,
  )
  nativeWrapTopKP;

  setUpAll(() {
    LlamaCppService().initializeBackend();
    nativeWrapTopK =
        NativeBarrierApi.symbolAddress(
              _topKSymbol,
              isWindows: Platform.isWindows,
            )
            .cast<NativeFunction<_WrapTopKNative>>()
            .asFunction<
              Pointer<llama_sampler> Function(Pointer<llama_sampler>, int)
            >();
    nativeWrapTopKP =
        NativeBarrierApi.symbolAddress(
              _topKPSymbol,
              isWindows: Platform.isWindows,
            )
            .cast<NativeFunction<_WrapTopKPNative>>()
            .asFunction<
              Pointer<llama_sampler> Function(
                Pointer<llama_sampler>,
                int,
                double,
                double,
                int,
              )
            >();
    directory = Directory.systemTemp.createTempSync('llamadart_grammar_top_k_');
    path = writeSyntheticLlamaGguf('${directory.path}/model.gguf').path;
  });
  tearDownAll(() => directory.deleteSync(recursive: true));

  LlamaCppService serviceWith({
    Pointer<NativeType>? wrapTopKP,
    Pointer<NativeType>? wrapTopK,
    Pointer<NativeType>? wrapLazyTopKP,
    bool missingTopKP = false,
    bool missingTopK = false,
  }) {
    final isWindows = Platform.isWindows;
    final exit = ExitTeardownApi.tryResolve(isWindows: isWindows)!;
    final barrier = NativeBarrierApi.tryResolve(
      isWindows: isWindows,
      symbol: (name) {
        if (name == _lazyTopKPSymbol) {
          // Older-runtime cases must stay independent of the default pin.
          return wrapLazyTopKP ??
              (throw ArgumentError.value(name, 'name', 'missing'));
        }
        if (name == _topKPSymbol) {
          if (missingTopKP) throw ArgumentError.value(name, 'name', 'missing');
          if (wrapTopKP != null) return wrapTopKP;
        }
        if (name == _topKSymbol) {
          if (missingTopK) throw ArgumentError.value(name, 'name', 'missing');
          if (wrapTopK != null) return wrapTopK;
        }
        return NativeBarrierApi.symbolAddress(name, isWindows: isWindows);
      },
    )!;
    final service = LlamaCppService(
      objectCalls: LlamaCppObjectCalls.tracked(
        exit,
        barrier: barrier,
        isWindows: isWindows,
      ),
    )..initializeBackend();
    addTearDown(service.dispose);
    return service;
  }

  Pointer<llama_vocab> loadVocab(LlamaCppService service) {
    final id = service.loadModel(path, _modelParams);
    final mirror = reflect(service);
    final models =
        mirror.getField(_privateSymbol(mirror, '_models')).reflectee
            as Map<int, Object>;
    final model =
        reflect(models[id]).getField(#pointer).reflectee
            as Pointer<llama_model>;
    return llama_model_get_vocab(model);
  }

  Pointer<llama_sampler> chain(
    LlamaCppService service,
    Pointer<llama_vocab> vocab,
    GenerationParams params, {
    int vocabSize = _minVocab,
    Pointer<NativeType> Function(String)? budgetSymbol,
  }) {
    final grammar = params.grammar?.toNativeUtf8() ?? nullptr;
    final root = params.grammarRoot.toNativeUtf8();
    final config = _invoke<Object?>(
      service,
      '_resolveLlamaCppThinkingBudgetConfig',
      [params],
      {#hasMediaParts: false},
    );
    final budgetApi = config == null
        ? null
        : _invoke<Object>(service, '_resolveReasoningBudgetApi', [], {
            #requireMultiEnd: false,
            #assetSymbol: ?budgetSymbol,
          });
    final lazy = params.grammarTriggers.isEmpty
        ? null
        : _invoke<Object?>(service, '_buildLazyGrammarConfig', [params]);
    try {
      return _invoke<Pointer<llama_sampler>>(service, '_initializeSampler', [
        params,
        vocab,
        vocabSize,
        1024,
        [23],
        grammar,
        root,
        lazy,
        config,
        budgetApi,
        0,
        nullptr,
        false,
      ]);
    } finally {
      if (grammar != nullptr) malloc.free(grammar);
      malloc.free(root);
      if (lazy != null) reflect(lazy).invoke(#dispose, []);
    }
  }

  for (final (label, params, vocabSize, usesWrapper) in [
    ('greedy K=1', _params, _minVocab, true),
    (
      'Studio Gemma 4 stochastic K=64 P=0.95',
      _params.copyWith(
        topK: 64,
        topP: 0.95,
        minP: 0.0,
        temp: 1.0,
        penalty: 1.0,
      ),
      _minVocab,
      true,
    ),
    (
      'seeded K=64 with bias and penalties',
      _params.copyWith(topK: 64, temp: 0.8, seed: 7, logitBias: {22: 1}),
      _minVocab,
      true,
    ),
    (
      'disabled top-k with topP < 1',
      _params.copyWith(topK: 0, topP: 0.95, minP: 0.0, temp: 0.8),
      _minVocab,
      true,
    ),
    (
      'K=65 with topP < 1',
      _params.copyWith(topK: 65, topP: 0.95, minP: 0.0, temp: 0.8),
      _minVocab,
      true,
    ),
    (
      'K=128 with topP < 1',
      _params.copyWith(topK: 128, topP: 0.95, minP: 0.0, temp: 0.8),
      _minVocab,
      true,
    ),
    (
      'K=129 stochastic',
      _params.copyWith(topK: 129, topP: 0.95, minP: 0.0, temp: 0.8),
      _minVocab,
      false,
    ),
    (
      'pure un-truncated stochastic',
      _params.copyWith(topK: 0, topP: 1.0, minP: 0.0, temp: 0.8),
      _minVocab,
      false,
    ),
    (
      'topK=0 minP-only stochastic',
      _params.copyWith(topK: 0, topP: 1.0, minP: 0.05, temp: 0.8),
      _minVocab,
      false,
    ),
    ('small vocabulary', _params, _minVocab - 1, true),
    ('synthetic vocabulary', _params, null, true),
    ('plain text', const GenerationParams(topK: 1, temp: 0), _minVocab, false),
    (
      'lazy flag without triggers',
      _params.copyWith(grammarLazy: true),
      _minVocab,
      false,
    ),
    (
      'lazy tool trigger',
      _params.copyWith(
        grammarLazy: true,
        grammarTriggers: const [
          GenerationGrammarTrigger.typed(
            type: GrammarTriggerType.word,
            value: '<tool>',
          ),
        ],
      ),
      _minVocab,
      false,
    ),
    ('DRY', _params.copyWith(dryMultiplier: 0.8), _minVocab, true),
    (
      'DRY with stochastic K=64 P=0.95',
      _params.copyWith(dryMultiplier: 0.8, topK: 64, topP: 0.95, temp: 0.8),
      _minVocab,
      true,
    ),
    (
      'DRY with a lazy tool trigger',
      _params.copyWith(
        dryMultiplier: 0.8,
        grammarLazy: true,
        grammarTriggers: const [
          GenerationGrammarTrigger.typed(
            type: GrammarTriggerType.word,
            value: '<tool>',
          ),
        ],
      ),
      _minVocab,
      false,
    ),
    ('top-n-sigma', _params.copyWith(topNSigma: 1), _minVocab, false),
    ('Mirostat', _params.copyWith(temp: 0.8, mirostat: 2), _minVocab, false),
    (
      'adaptive-p',
      _params.copyWith(temp: 0.8, adaptiveTarget: 0.5),
      _minVocab,
      false,
    ),
    ('requested logprobs', _params.copyWith(topLogprobs: 0), _minVocab, true),
    (
      'requested top 5 logprobs with K=64 P=0.95',
      _params.copyWith(topLogprobs: 5, topK: 64, topP: 0.95, temp: 0.8),
      _minVocab,
      true,
    ),
    (
      'speculation',
      _params.copyWith(
        speculativeDecodingConfig: const SpeculativeDecodingConfig.ngramMod(),
      ),
      _minVocab,
      false,
    ),
  ]) {
    test('sampler routing for $label', () {
      final service = serviceWith();
      final vocab = loadVocab(service);
      final sampler = chain(
        service,
        vocab,
        params,
        vocabSize: vocabSize ?? llama_vocab_n_tokens(vocab),
      );
      try {
        final names = _names(sampler);
        expect(names.contains(_topKPWrapperName), usesWrapper);
        expect(names, isNot(contains(_topKWrapperName)));
        final dryOrSuppression = params.dryMultiplier != 0
            ? 'dry'
            : 'logit-bias';
        if (usesWrapper) {
          final grammar = names.indexOf(_topKPWrapperName);
          expect(names[grammar - 1], dryOrSuppression);
          expect(names[grammar + 1], params.topK <= 0 ? '?top-k' : 'top-k');
        } else if (params.grammar != null && params.thinkingBudget == null) {
          expect(names[names.indexOf('grammar') - 1], dryOrSuppression);
        }
        expect(
          names.where((name) => name == 'dry'),
          hasLength(params.dryMultiplier != 0 ? 1 : 0),
        );
      } finally {
        _invoke<void>(service, '_freeSamplerChain', [sampler]);
      }
    });
  }

  for (final (label, params, expectedCalls)
      in <(String, GenerationParams, List<_TopKPCall>)>[
        (
          'greedy thinking budget',
          _params.copyWith(thinkingBudget: _thinkingBudget),
          [(topK: 1, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'stochastic thinking budget',
          _params.copyWith(
            thinkingBudget: _thinkingBudget,
            topK: 64,
            topP: 0.95,
            temp: 0.8,
          ),
          [(topK: 64, topP: _f32(0.95), minP: 0.0, minKeep: 1)],
        ),
        (
          'stochastic DRY thinking budget',
          _params.copyWith(
            thinkingBudget: _thinkingBudget,
            dryMultiplier: 0.8,
            topK: 64,
            topP: 0.95,
            temp: 0.8,
          ),
          [(topK: 64, topP: _f32(0.95), minP: 0.0, minKeep: 1)],
        ),
        (
          'greedy DRY',
          _params.copyWith(dryMultiplier: 0.8, topK: 40),
          [(topK: 1, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'DRY with temp: 0.01',
          _params.copyWith(
            dryMultiplier: 0.8,
            topK: 40,
            topP: 0.95,
            minP: 0.05,
            temp: 0.01,
          ),
          [(topK: 40, topP: _f32(0.95), minP: _f32(0.05), minKeep: 1)],
        ),
        (
          'thinking budget with lazy grammar',
          _params.copyWith(
            thinkingBudget: _thinkingBudget,
            grammarLazy: true,
            grammarTriggers: const [
              GenerationGrammarTrigger.typed(
                type: GrammarTriggerType.word,
                value: 'a',
              ),
            ],
          ),
          [],
        ),
        (
          'greedy topK: 40',
          _params.copyWith(topK: 40),
          [(topK: 1, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'greedy topK: 0',
          _params.copyWith(topK: 0),
          [(topK: 1, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'greedy topK: 65',
          _params.copyWith(topK: 65),
          [(topK: 1, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'greedy topK: 200 with topP/minP',
          _params.copyWith(topK: 200, topP: 0.95, minP: 0.05),
          [(topK: 1, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'greedy topK: 40 with out-of-range topP/minP',
          _params.copyWith(topK: 40, topP: 0.0, minP: 1.5),
          [(topK: 1, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'greedy topK: 1',
          _params,
          [(topK: 1, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'Studio Gemma 4 stochastic preset',
          _params.copyWith(
            topK: 64,
            topP: 0.95,
            minP: 0.0,
            temp: 1.0,
            penalty: 1.0,
          ),
          [(topK: 64, topP: _f32(0.95), minP: 0.0, minKeep: 1)],
        ),
        (
          'temp: 0.01',
          _params.copyWith(topK: 40, topP: 0.95, minP: 0.05, temp: 0.01),
          [(topK: 40, topP: _f32(0.95), minP: _f32(0.05), minKeep: 1)],
        ),
        (
          'temp: 0.1',
          _params.copyWith(topK: 40, topP: 0.95, minP: 0.05, temp: 0.1),
          [(topK: 40, topP: _f32(0.95), minP: _f32(0.05), minKeep: 1)],
        ),
        (
          'temp: 0.8',
          _params.copyWith(topK: 40, topP: 0.95, minP: 0.05, temp: 0.8),
          [(topK: 40, topP: _f32(0.95), minP: _f32(0.05), minKeep: 1)],
        ),
        (
          'stochastic topK: 0 with topP < 1',
          _params.copyWith(topK: 0, topP: 0.95, minP: 0.05, temp: 0.8),
          [(topK: 0, topP: _f32(0.95), minP: _f32(0.05), minKeep: 1)],
        ),
        (
          'stochastic topK: 65 with topP < 1',
          _params.copyWith(topK: 65, topP: 0.95, minP: 0.0, temp: 0.8),
          [(topK: 65, topP: _f32(0.95), minP: 0.0, minKeep: 1)],
        ),
        (
          'stochastic topK: 128 with topP < 1',
          _params.copyWith(topK: 128, topP: 0.95, minP: 0.0, temp: 0.8),
          [(topK: 128, topP: _f32(0.95), minP: 0.0, minKeep: 1)],
        ),
        (
          'stochastic topK: 129',
          _params.copyWith(topK: 129, topP: 0.95, minP: 0.0, temp: 0.8),
          [(topK: 129, topP: _f32(0.95), minP: 0.0, minKeep: 1)],
        ),
        (
          'stochastic topK: 1023',
          _params.copyWith(topK: 1023, topP: 0.95, temp: 0.8),
          [(topK: 1023, topP: _f32(0.95), minP: 0.0, minKeep: 1)],
        ),
        (
          'stochastic topK: 1024 beyond native probe',
          _params.copyWith(topK: 1024, topP: 0.95, temp: 0.8),
          [],
        ),
        (
          'stochastic topK: 40 with topP: 1.0 and minP: 0.05',
          _params.copyWith(topK: 40, topP: 1.0, minP: 0.05, temp: 0.8),
          [(topK: 40, topP: 1.0, minP: _f32(0.05), minKeep: 1)],
        ),
        (
          'stochastic topK: 40 with topP: 1.0 and minP: 0.0',
          _params.copyWith(topK: 40, topP: 1.0, minP: 0.0, temp: 0.8),
          [(topK: 40, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'stochastic topK: 0 with topP: 1.0 and minP: 0.05',
          _params.copyWith(topK: 0, topP: 1.0, minP: 0.05, temp: 0.8),
          [(topK: 0, topP: 1.0, minP: _f32(0.05), minKeep: 1)],
        ),
        (
          'min-p alone cannot certify typical sampling',
          _params.copyWith(
            topK: 0,
            topP: 1.0,
            minP: 0.05,
            temp: 0.8,
            typicalP: 0.9,
          ),
          [],
        ),
        (
          'stochastic adaptive-p',
          _params.copyWith(
            topK: 40,
            topP: 0.95,
            temp: 0.8,
            adaptiveTarget: 0.5,
          ),
          [(topK: 40, topP: _f32(0.95), minP: 0.0, minKeep: 1)],
        ),
        (
          'adaptive-p at zero temperature does not certify greedy',
          _params.copyWith(topK: 40, topP: 0.95, adaptiveTarget: 0.5),
          [(topK: 40, topP: _f32(0.95), minP: 0.0, minKeep: 1)],
        ),
        (
          'stochastic topK: 0 with topP: 1.0 and minP: 0.0',
          _params.copyWith(topK: 0, topP: 1.0, minP: 0.0, temp: 0.8),
          [],
        ),
        (
          'stochastic topK: 40 with topP: 0.0 and minP: 0.05',
          _params.copyWith(topK: 40, topP: 0.0, minP: 0.05, temp: 0.8),
          [(topK: 40, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'stochastic topK: 0 with topP: 0.0 and minP: 0.05',
          _params.copyWith(topK: 0, topP: 0.0, minP: 0.05, temp: 0.8),
          [],
        ),
        (
          'stochastic topK: 40 with out-of-range topP > 1 and minP > 1',
          _params.copyWith(topK: 40, topP: 1.5, minP: 1.5, temp: 0.8),
          [(topK: 40, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'stochastic topK: 40 with subnormal topP rounding to 0 in float32',
          _params.copyWith(topK: 40, topP: 1e-46, minP: 0.0, temp: 0.8),
          [(topK: 40, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'greedy with typicalP: 0.9',
          _params.copyWith(topK: 40, topP: 0.95, minP: 0.05, typicalP: 0.9),
          [(topK: 40, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'stochastic with typicalP: 0.9',
          _params.copyWith(
            topK: 64,
            topP: 0.95,
            minP: 0.05,
            temp: 0.8,
            typicalP: 0.9,
          ),
          [(topK: 64, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'topK: 0, typicalP: 0.9, temp: 0',
          _params.copyWith(topK: 0, topP: 0.95, typicalP: 0.9),
          [],
        ),
        (
          'topK: 0, typicalP: 0.9, temp: 0.8',
          _params.copyWith(topK: 0, topP: 0.95, temp: 0.8, typicalP: 0.9),
          [],
        ),
        (
          'topK: 129, typicalP: 0.9',
          _params.copyWith(topK: 129, topP: 0.95, temp: 0.8, typicalP: 0.9),
          [(topK: 129, topP: 1.0, minP: 0.0, minKeep: 1)],
        ),
        (
          'xtcProbability: 0.5',
          _params.copyWith(
            topK: 40,
            topP: 0.95,
            minP: 0.05,
            xtcProbability: 0.5,
          ),
          [(topK: 40, topP: _f32(0.95), minP: _f32(0.05), minKeep: 1)],
        ),
        (
          'dynatempRange: 0.5',
          _params.copyWith(
            topK: 40,
            topP: 0.95,
            minP: 0.05,
            dynatempRange: 0.5,
          ),
          [(topK: 40, topP: _f32(0.95), minP: _f32(0.05), minKeep: 1)],
        ),
      ]) {
    test('top-k-p grammar wrapper arguments for $label', () {
      final receivedTopKP = <_TopKPCall>[];
      final receivedTopK = <int>[];
      final wrapTopKP = NativeCallable<_WrapTopKPNative>.isolateLocal((
        Pointer<llama_sampler> grammar,
        int topK,
        double topP,
        double minP,
        int minKeep,
      ) {
        receivedTopKP.add((
          topK: topK,
          topP: topP,
          minP: minP,
          minKeep: minKeep,
        ));
        return nativeWrapTopKP(grammar, topK, topP, minP, minKeep);
      });
      final wrapTopK = NativeCallable<_WrapTopKNative>.isolateLocal((
        Pointer<llama_sampler> grammar,
        int topK,
      ) {
        receivedTopK.add(topK);
        return nativeWrapTopK(grammar, topK);
      });
      addTearDown(() {
        wrapTopKP.close();
        wrapTopK.close();
      });
      final service = serviceWith(
        wrapTopKP: wrapTopKP.nativeFunction,
        wrapTopK: wrapTopK.nativeFunction,
        wrapLazyTopKP: params.grammarLazy ? null : wrapTopKP.nativeFunction,
      );
      final sampler = chain(service, loadVocab(service), params);
      try {
        expect(receivedTopK, isEmpty);
        expect(receivedTopKP, expectedCalls);
        final names = _names(sampler);
        final String grammar;
        if (params.thinkingBudget != null) {
          grammar = _budgetName;
          expect(names, isNot(contains('grammar')));
          expect(names, isNot(contains(_topKPWrapperName)));
        } else {
          grammar = expectedCalls.isEmpty ? 'grammar' : _topKPWrapperName;
        }
        expect(names, contains(grammar));
        expect(names, isNot(contains(_topKWrapperName)));
        expect(
          names[names.indexOf(grammar) - 1],
          params.dryMultiplier != 0 ? 'dry' : 'logit-bias',
        );
        // llama.cpp installs a named no-op sampler when top-k is disabled.
        expect(
          names[names.indexOf(grammar) + 1],
          params.topK <= 0 ? '?top-k' : 'top-k',
        );
      } finally {
        _invoke<void>(service, '_freeSamplerChain', [sampler]);
      }
    });
  }

  final lazyParams = _params.copyWith(
    grammarLazy: true,
    grammarTriggers: const [
      GenerationGrammarTrigger.typed(
        type: GrammarTriggerType.word,
        value: '<tool>',
      ),
    ],
    topK: 40,
    topP: 0.95,
    temp: 0.8,
  );
  for (final (label, params, expectedCalls) in [
    ('tool trigger', lazyParams, 1),
    ('tool trigger after DRY', lazyParams.copyWith(dryMultiplier: 0.8), 1),
    (
      'tool trigger inside thinking budget',
      lazyParams.copyWith(thinkingBudget: _thinkingBudget),
      1,
    ),
    ('no trigger', _params.copyWith(grammarLazy: true), 0),
    (
      'strict adaptive-p without the progressive strict export',
      _params.copyWith(adaptiveTarget: 0.5, topK: 40, temp: 0.8),
      0,
    ),
    ('untruncated', lazyParams.copyWith(topK: 0, topP: 1.0, minP: 0.0), 0),
    ('top-n-sigma', lazyParams.copyWith(topNSigma: 1), 0),
    ('Mirostat', lazyParams.copyWith(mirostat: 2), 0),
    (
      'speculation',
      lazyParams.copyWith(
        speculativeDecodingConfig: const SpeculativeDecodingConfig.ngramMod(),
      ),
      0,
    ),
  ]) {
    test('lazy grammar wrapper routing for $label', () {
      final received = <_TopKPCall>[];
      final wrapLazy = NativeCallable<_WrapTopKPNative>.isolateLocal((
        Pointer<llama_sampler> grammar,
        int topK,
        double topP,
        double minP,
        int minKeep,
      ) {
        received.add((topK: topK, topP: topP, minP: minP, minKeep: minKeep));
        return grammar;
      });
      addTearDown(wrapLazy.close);
      final service = serviceWith(
        wrapLazyTopKP: wrapLazy.nativeFunction,
        missingTopKP: true,
      );
      final sampler = chain(service, loadVocab(service), params);
      try {
        expect(
          received,
          expectedCalls == 0
              ? isEmpty
              : [(topK: 40, topP: _f32(0.95), minP: 0.0, minKeep: 1)],
        );
        expect(_names(sampler), isNot(contains(_topKWrapperName)));
      } finally {
        _invoke<void>(service, '_freeSamplerChain', [sampler]);
      }
    });
  }

  for (final (label, params, expectedTopK) in [
    (
      'greedy thinking budget',
      _params.copyWith(thinkingBudget: _thinkingBudget),
      [1],
    ),
    (
      'stochastic thinking budget',
      _params.copyWith(
        thinkingBudget: _thinkingBudget,
        topK: 64,
        topP: 0.95,
        temp: 0.8,
      ),
      [64],
    ),
    (
      'stochastic top logprobs',
      _params.copyWith(topLogprobs: 5, topK: 64, topP: 0.95, temp: 0.8),
      [64],
    ),
    ('greedy topK: 40', _params.copyWith(topK: 40, topP: 0.95), [1]),
    ('greedy topK: 0', _params.copyWith(topK: 0, topP: 0.95), [1]),
    ('greedy topK: 65', _params.copyWith(topK: 65, topP: 0.95), [1]),
    (
      'stochastic topK: 64',
      _params.copyWith(topK: 64, topP: 0.95, temp: 0.8),
      [64],
    ),
    (
      'stochastic typicalP: 0.9 topK: 40',
      _params.copyWith(topK: 40, topP: 0.95, temp: 0.8, typicalP: 0.9),
      [40],
    ),
    (
      'stochastic topK: 0',
      _params.copyWith(topK: 0, topP: 0.95, temp: 0.8),
      <int>[],
    ),
    (
      'stochastic topK: 65',
      _params.copyWith(topK: 65, topP: 0.95, temp: 0.8),
      <int>[],
    ),
  ]) {
    test('falls back to legacy top-k when top-k-p is missing for $label', () {
      final receivedTopK = <int>[];
      final wrapTopK = NativeCallable<_WrapTopKNative>.isolateLocal((
        Pointer<llama_sampler> grammar,
        int topK,
      ) {
        receivedTopK.add(topK);
        return nativeWrapTopK(grammar, topK);
      });
      addTearDown(wrapTopK.close);
      final service = serviceWith(
        wrapTopK: wrapTopK.nativeFunction,
        missingTopKP: true,
      );
      final sampler = chain(service, loadVocab(service), params);
      try {
        expect(receivedTopK, expectedTopK);
        final names = _names(sampler);
        final String grammar;
        if (params.thinkingBudget != null) {
          grammar = _budgetName;
          expect(names, isNot(contains('grammar')));
          expect(names, isNot(contains(_topKWrapperName)));
        } else {
          grammar = expectedTopK.isEmpty ? 'grammar' : _topKWrapperName;
        }
        expect(names, contains(grammar));
        expect(names, isNot(contains(_topKPWrapperName)));
        expect(
          names[names.indexOf(grammar) + 1],
          params.topK <= 0 ? '?top-k' : 'top-k',
        );
      } finally {
        _invoke<void>(service, '_freeSamplerChain', [sampler]);
      }
    });
  }

  for (final (label, params) in [
    ('greedy', _params),
    ('requested logprobs', _params.copyWith(topLogprobs: 5)),
    ('stochastic K=64', _params.copyWith(topK: 64, topP: 0.95, temp: 0.8)),
  ]) {
    test('missing both grammar wrappers keeps grammar immediately before top-k '
        '($label)', () {
      final service = serviceWith(missingTopKP: true, missingTopK: true);
      final sampler = chain(service, loadVocab(service), params);
      try {
        final names = _names(sampler);
        expect(names, containsAllInOrder(['grammar', 'top-k']));
        expect(names, isNot(contains(_topKWrapperName)));
        expect(names, isNot(contains(_topKPWrapperName)));
      } finally {
        _invoke<void>(service, '_freeSamplerChain', [sampler]);
      }
    });
  }

  for (final (lazy, rejectWrapper) in [
    (false, false),
    (false, true),
    (true, false),
    (true, true),
  ]) {
    final kind = lazy ? 'lazy' : 'strict';
    final constructor = rejectWrapper ? 'grammar wrapper' : 'reasoning budget';
    test('frees $kind grammar once on $constructor failure', () {
      final iface = calloc<llama_sampler_i>();
      var grammarFrees = 0;
      var budgetCalls = 0;
      late Pointer<llama_sampler_i> original;
      final free = NativeCallable<_FreeNative>.isolateLocal((
        Pointer<llama_sampler> grammar,
      ) {
        grammarFrees++;
        grammar.ref.iface = original;
        original.ref.free.asFunction<void Function(Pointer<llama_sampler>)>()(
          grammar,
        );
      });
      final wrap = NativeCallable<_WrapTopKPNative>.isolateLocal((
        Pointer<llama_sampler> grammar,
        int topK,
        double topP,
        double minP,
        int minKeep,
      ) {
        original = grammar.ref.iface;
        iface.ref = original.ref;
        iface.ref.free = free.nativeFunction;
        grammar.ref.iface = iface;
        return nativeWrapTopKP(
          grammar,
          topK,
          rejectWrapper ? 0.0 : topP,
          minP,
          minKeep,
        );
      });
      String? receivedGrammar;
      final rejectBudget = NativeCallable<_InitBudgetNative>.isolateLocal((
        Pointer<llama_vocab> vocab,
        Pointer<Char> start,
        Pointer<Char> end,
        Pointer<Char> forcedMessage,
        int maxTokens,
        bool pauseGrammar,
        Pointer<llama_sampler> grammar,
        Pointer<Int32> promptTokens,
        int promptCount,
      ) {
        budgetCalls++;
        receivedGrammar = llama_sampler_name(
          grammar,
        ).cast<Utf8>().toDartString();
        return nullptr;
      });
      addTearDown(() {
        rejectBudget.close();
        wrap.close();
        free.close();
        calloc.free(iface);
      });

      final service = serviceWith(
        wrapTopKP: lazy ? null : wrap.nativeFunction,
        wrapLazyTopKP: lazy ? wrap.nativeFunction : null,
      );
      final vocab = loadVocab(service);
      final holds = IsolateShutdownReleases.current.debugHeldForTesting;
      expect(
        () => chain(
          service,
          vocab,
          (lazy ? lazyParams : _params).copyWith(
            thinkingBudget: _thinkingBudget,
          ),
          budgetSymbol: (name) => name == _budgetSymbol
              ? rejectBudget.nativeFunction
              : throw ArgumentError.value(name, 'name', 'missing'),
        ),
        throwsA(
          rejectWrapper
              ? isA<LlamaInferenceException>()
              : isA<LlamaUnsupportedException>(),
        ),
      );
      expect(budgetCalls, rejectWrapper ? 0 : 1);
      expect(receivedGrammar, rejectWrapper ? isNull : _topKPWrapperName);
      expect(grammarFrees, 1);
      expect(IsolateShutdownReleases.current.debugHeldForTesting, holds);
    });
  }

  group('DRY ahead of a strict grammar', () {
    const decodeParams = ModelParams(
      gpuLayers: 0,
      preferredBackend: GpuBackend.cpu,
      numberOfThreads: 2,
      numberOfThreadsBatch: 2,
      contextSize: 1024,
    );
    const base = GenerationParams(
      grammar: 'root ::= [ab]{16}',
      maxTokens: 24,
      penalty: 1,
      topK: 40,
      temp: 0,
      seed: 7,
      reusePromptPrefix: false,
    );

    Future<String> generate(
      LlamaCppService service,
      GenerationParams params,
    ) async {
      final model = service.loadModel(path, decodeParams);
      final context = service.createContext(model, decodeParams);
      final cancel = calloc<Int8>();
      try {
        return String.fromCharCodes(
          await service
              .generate(context, 'ab', params, cancel.address)
              .expand((piece) => piece)
              .toList(),
        );
      } finally {
        calloc.free(cancel);
      }
    }

    for (final (label, params) in [
      ('greedy', base),
      ('temp: 0.1', base.copyWith(temp: 0.1)),
      ('seeded K=64 P=0.95', base.copyWith(topK: 64, topP: 0.95, temp: 0.8)),
    ]) {
      test('raw and wrapped grammar chains match with DRY ($label)', () async {
        var wraps = 0;
        final wrapTopKP = NativeCallable<_WrapTopKPNative>.isolateLocal((
          Pointer<llama_sampler> grammar,
          int topK,
          double topP,
          double minP,
          int minKeep,
        ) {
          wraps++;
          return nativeWrapTopKP(grammar, topK, topP, minP, minKeep);
        });
        addTearDown(wrapTopKP.close);
        final wrapped = serviceWith(wrapTopKP: wrapTopKP.nativeFunction);
        final raw = serviceWith(missingTopKP: true, missingTopK: true);
        final dry = params.copyWith(dryMultiplier: 0.8);

        final output = await generate(wrapped, dry);
        expect(wraps, 1);
        expect(output, matches(RegExp(r'^[ab]{16}$')));
        expect(await generate(raw, dry), output);
        expect(output, isNot(await generate(raw, params)));
      });
    }
  });

  for (final useTopKP in [true, false]) {
    for (final rejected in [false, true]) {
      final wrapperLabel = useTopKP ? 'top-k-p' : 'legacy top-k';
      final outcomeLabel = rejected ? 'rejected' : 'owned by the chain';
      test(
        'grammar is freed exactly once when $wrapperLabel is $outcomeLabel',
        () {
          final iface = calloc<llama_sampler_i>();
          var frees = 0;
          late Pointer<llama_sampler_i> original;
          final free = NativeCallable<_FreeNative>.isolateLocal((
            Pointer<llama_sampler> grammar,
          ) {
            frees++;
            final originalFree = original.ref.free
                .asFunction<void Function(Pointer<llama_sampler>)>();
            grammar.ref.iface = original;
            originalFree(grammar);
          });
          final receivedTopK = <int>[];
          final receivedTopKP = <_TopKPCall>[];
          final wrapTopKP = NativeCallable<_WrapTopKPNative>.isolateLocal((
            Pointer<llama_sampler> grammar,
            int topK,
            double topP,
            double minP,
            int minKeep,
          ) {
            receivedTopKP.add((
              topK: topK,
              topP: topP,
              minP: minP,
              minKeep: minKeep,
            ));
            original = grammar.ref.iface;
            iface.ref = original.ref;
            iface.ref.free = free.nativeFunction;
            grammar.ref.iface = iface;
            return nativeWrapTopKP(
              grammar,
              topK,
              rejected ? 0.0 : topP,
              minP,
              minKeep,
            );
          });
          final wrapTopK = NativeCallable<_WrapTopKNative>.isolateLocal((
            Pointer<llama_sampler> grammar,
            int topK,
          ) {
            receivedTopK.add(topK);
            original = grammar.ref.iface;
            iface.ref = original.ref;
            iface.ref.free = free.nativeFunction;
            grammar.ref.iface = iface;
            return nativeWrapTopK(grammar, rejected ? 0 : topK);
          });
          addTearDown(() {
            wrapTopKP.close();
            wrapTopK.close();
            free.close();
            calloc.free(iface);
          });
          final service = serviceWith(
            wrapTopKP: wrapTopKP.nativeFunction,
            wrapTopK: wrapTopK.nativeFunction,
            missingTopKP: !useTopKP,
          );
          final vocab = loadVocab(service);
          final before = IsolateShutdownReleases.current.debugHeldForTesting;
          final params = _params.copyWith(topK: 64, topP: 0.95, temp: 0.8);
          if (rejected) {
            expect(
              () => chain(service, vocab, params),
              throwsA(
                isA<LlamaInferenceException>().having(
                  (e) => e.details,
                  'native error',
                  useTopKP
                      ? endsWith(
                          ' and valid top-k, top-p, min-p and min-keep required',
                        )
                      : contains(
                          'Strict grammar and top-k in [1, 64] required',
                        ),
                ),
              ),
            );
          } else {
            final sampler = chain(service, vocab, params);
            _invoke<void>(service, '_freeSamplerChain', [sampler]);
          }
          if (useTopKP) {
            expect(receivedTopKP, [
              (topK: 64, topP: _f32(0.95), minP: 0.0, minKeep: 1),
            ]);
            expect(receivedTopK, isEmpty);
          } else {
            expect(receivedTopK, [64]);
            expect(receivedTopKP, isEmpty);
          }
          expect(frees, 1);
          expect(IsolateShutdownReleases.current.debugHeldForTesting, before);
        },
      );
    }
  }
}

double _f32(double value) => (Float32List(1)..[0] = value)[0];

List<String> _names(Pointer<llama_sampler> sampler) => [
  for (var i = 0; i < llama_sampler_chain_n(sampler); i++)
    llama_sampler_name(
      llama_sampler_chain_get(sampler, i),
    ).cast<Utf8>().toDartString(),
];

Symbol _privateSymbol(InstanceMirror mirror, String name) =>
    MirrorSystem.getSymbol(name, mirror.type.owner! as LibraryMirror);

T _invoke<T>(
  LlamaCppService service,
  String name,
  List<Object?> args, [
  Map<Symbol, Object?> named = const {},
]) {
  final mirror = reflect(service);
  return mirror.invoke(_privateSymbol(mirror, name), args, named).reflectee
      as T;
}
