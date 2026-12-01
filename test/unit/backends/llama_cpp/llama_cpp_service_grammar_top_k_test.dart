@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:mirrors';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/isolate_shutdown_releases.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

const _symbol = 'llama_dart_sampler_init_grammar_top_k';
const _wrapperName = 'llamadart-grammar-top-k';
const _minVocab = 128 * 1024;
const _params = GenerationParams(grammar: 'root ::= "a"', topK: 1, temp: 0);
const _modelParams = ModelParams(
  gpuLayers: 0,
  preferredBackend: GpuBackend.cpu,
);

typedef _WrapNative =
    Pointer<llama_sampler> Function(Pointer<llama_sampler>, Int32);
typedef _FreeNative = Void Function(Pointer<llama_sampler>);

void main() {
  late Directory directory;
  late String path;
  late final Pointer<llama_sampler> Function(Pointer<llama_sampler>, int)
  nativeWrap;

  setUpAll(() {
    LlamaCppService().initializeBackend();
    nativeWrap =
        NativeBarrierApi.symbolAddress(_symbol, isWindows: Platform.isWindows)
            .cast<NativeFunction<_WrapNative>>()
            .asFunction<
              Pointer<llama_sampler> Function(Pointer<llama_sampler>, int)
            >();
    directory = Directory.systemTemp.createTempSync('llamadart_grammar_top_k_');
    path = writeSyntheticLlamaGguf('${directory.path}/model.gguf').path;
  });
  tearDownAll(() => directory.deleteSync(recursive: true));

  LlamaCppService serviceWith({
    Pointer<NativeType>? wrap,
    bool missing = false,
  }) {
    final isWindows = Platform.isWindows;
    final exit = ExitTeardownApi.tryResolve(isWindows: isWindows)!;
    final barrier = NativeBarrierApi.tryResolve(
      isWindows: isWindows,
      symbol: (name) {
        if (name == _symbol) {
          if (missing) throw ArgumentError.value(name, 'name', 'missing');
          if (wrap != null) return wrap;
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
      'seeded K=64 with bias and penalties',
      _params.copyWith(topK: 64, temp: 0.8, seed: 7, logitBias: {22: 1}),
      _minVocab,
      true,
    ),
    ('vocabulary below the floor', _params, _minVocab - 1, false),
    ('disabled top-k', _params.copyWith(topK: 0, temp: 0.8), _minVocab, false),
    ('K=65', _params.copyWith(topK: 65, temp: 0.8), _minVocab, false),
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
    ('DRY', _params.copyWith(dryMultiplier: 0.8), _minVocab, false),
    ('top-n-sigma', _params.copyWith(topNSigma: 1), _minVocab, false),
    ('Mirostat', _params.copyWith(temp: 0.8, mirostat: 2), _minVocab, false),
    ('requested logprobs', _params.copyWith(topLogprobs: 0), _minVocab, false),
    (
      'speculation',
      _params.copyWith(
        speculativeDecodingConfig: const SpeculativeDecodingConfig.ngramMod(),
      ),
      _minVocab,
      false,
    ),
    (
      'thinking budget',
      _params.copyWith(
        thinkingBudget: const ThinkingBudget(
          maxTokens: 1,
          startTag: 'a',
          endTag: 'b',
        ),
      ),
      _minVocab,
      false,
    ),
  ]) {
    test('sampler routing for $label', () {
      final service = serviceWith();
      final sampler = chain(
        service,
        loadVocab(service),
        params,
        vocabSize: vocabSize,
      );
      try {
        final names = _names(sampler);
        expect(names.contains(_wrapperName), usesWrapper);
        if (usesWrapper) {
          final grammar = names.indexOf(_wrapperName);
          expect(names[grammar - 1], 'logit-bias');
          expect(names[grammar + 1], 'top-k');
        } else if (params.grammar != null && params.thinkingBudget == null) {
          expect(names, contains('grammar'));
        }
      } finally {
        _invoke<void>(service, '_freeSamplerChain', [sampler]);
      }
    });
  }

  for (final (label, params, expectedTopK) in [
    ('topK: 40', _params.copyWith(topK: 40), [1]),
    ('topK: 0', _params.copyWith(topK: 0), [1]),
    ('topK: 65', _params.copyWith(topK: 65), [1]),
    ('topK: 1', _params, [1]),
    ('temp: 0.01', _params.copyWith(topK: 40, temp: 0.01), [40]),
    ('temp: 0.1', _params.copyWith(topK: 40, temp: 0.1), [40]),
    ('temp: 0.8', _params.copyWith(topK: 40, temp: 0.8), [40]),
    ('typicalP: 0.9', _params.copyWith(topK: 40, typicalP: 0.9), [40]),
    (
      'xtcProbability: 0.5',
      _params.copyWith(topK: 40, xtcProbability: 0.5),
      [40],
    ),
    (
      'dynatempRange: 0.5',
      _params.copyWith(topK: 40, dynatempRange: 0.5),
      [40],
    ),
    (
      'topK: 0, typicalP: 0.9',
      _params.copyWith(topK: 0, typicalP: 0.9),
      <int>[],
    ),
  ]) {
    test('grammar wrapper shortlist for $label', () {
      final receivedTopK = <int>[];
      final wrap = NativeCallable<_WrapNative>.isolateLocal((
        Pointer<llama_sampler> grammar,
        int topK,
      ) {
        receivedTopK.add(topK);
        return nativeWrap(grammar, topK);
      });
      addTearDown(wrap.close);
      final service = serviceWith(wrap: wrap.nativeFunction);
      final sampler = chain(service, loadVocab(service), params);
      try {
        expect(receivedTopK, expectedTopK);
        final names = _names(sampler);
        final grammar = expectedTopK.isEmpty ? 'grammar' : _wrapperName;
        expect(names, contains(grammar));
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

  test('a missing export keeps grammar immediately before top-k', () {
    final service = serviceWith(missing: true);
    final sampler = chain(service, loadVocab(service), _params);
    try {
      final names = _names(sampler);
      expect(names, containsAllInOrder(['grammar', 'top-k']));
      expect(names, isNot(contains(_wrapperName)));
    } finally {
      _invoke<void>(service, '_freeSamplerChain', [sampler]);
    }
  });

  for (final rejected in [false, true]) {
    test(
      'grammar is freed exactly once when the wrapper is ${rejected ? 'rejected' : 'owned by the chain'}',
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
        final wrap = NativeCallable<_WrapNative>.isolateLocal((
          Pointer<llama_sampler> grammar,
          int topK,
        ) {
          receivedTopK.add(topK);
          original = grammar.ref.iface;
          iface.ref = original.ref;
          iface.ref.free = free.nativeFunction;
          grammar.ref.iface = iface;
          return nativeWrap(grammar, rejected ? 0 : topK);
        });
        addTearDown(() {
          wrap.close();
          free.close();
          calloc.free(iface);
        });
        final service = serviceWith(wrap: wrap.nativeFunction);
        final vocab = loadVocab(service);
        final before = IsolateShutdownReleases.current.debugHeldForTesting;
        final params = _params.copyWith(topK: 64, temp: 0.8);
        if (rejected) {
          expect(
            () => chain(service, vocab, params),
            throwsA(
              isA<LlamaInferenceException>().having(
                (e) => e.details,
                'native error',
                contains('Strict grammar and top-k in [1, 64] required'),
              ),
            ),
          );
        } else {
          final sampler = chain(service, vocab, params);
          _invoke<void>(service, '_freeSamplerChain', [sampler]);
        }
        expect(receivedTopK, [64]);
        expect(frees, 1);
        expect(IsolateShutdownReleases.current.debugHeldForTesting, before);
      },
    );
  }
}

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
