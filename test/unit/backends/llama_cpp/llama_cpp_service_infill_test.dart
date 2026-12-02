@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:mirrors';

import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/backend.dart';
import 'package:llamadart/src/backends/isolate_shutdown_releases.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_backend.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/worker.dart';
import 'package:llamadart/src/backends/native/native_backend.dart';
import 'package:llamadart/src/core/engine/engine.dart' show rawGenerationLimit;
import 'package:llamadart/src/core/template/resolved_thinking_budget.dart';
import 'package:test/test.dart';

import '../../../support/synthetic_embedding_gguf.dart';

const _modelParams = ModelParams(
  contextSize: 128,
  batchSize: 16,
  microBatchSize: 8,
  gpuLayers: 0,
  preferredBackend: GpuBackend.cpu,
  numberOfThreads: 2,
  numberOfThreadsBatch: 2,
);

const _prefill = GenerationParams(maxTokens: 0, reusePromptPrefix: false);
const _reuse = GenerationParams(maxTokens: 0, reusePromptPrefix: true);

const _fimPre = 243;
const _fimSuf = 244;
const _fimMid = 245;
const _fimPad = 246;
const _fimRep = 247;
const _fimSep = 248;

const _fullFimMetadata = <String, int>{
  'tokenizer.ggml.fim_pre_token_id': _fimPre,
  'tokenizer.ggml.fim_suf_token_id': _fimSuf,
  'tokenizer.ggml.fim_mid_token_id': _fimMid,
  'tokenizer.ggml.fim_pad_token_id': _fimPad,
  'tokenizer.ggml.fim_rep_token_id': _fimRep,
  'tokenizer.ggml.fim_sep_token_id': _fimSep,
};

void main() {
  late Directory directory;
  late Pointer<Int8> cancel;
  late List<List<({int id, int position, int logits})>> batches;
  late List<BackendGenerationLimit> limits;
  late List<List<LlamaGeneratedTokenLogprobs>> recordedLogprobs;
  late int samples;
  late int infillSamplerCalls;
  late bool cancelAfterDecode;
  late int? forcedNextToken;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('infill_service_');
    addTearDown(() => directory.deleteSync(recursive: true));
    cancel = calloc<Int8>();
    addTearDown(() => calloc.free(cancel));
    batches = [];
    limits = [];
    recordedLogprobs = [];
    samples = 0;
    infillSamplerCalls = 0;
    cancelAfterDecode = false;
    forcedNextToken = null;
  });

  LlamaCppService createService({
    Pointer<llama_sampler> Function(Pointer<llama_vocab>)? samplerInitInfill,
    bool? infillSamplerAvailable = true,
    LlamaCppFimTokens? Function(Pointer<llama_model>)? fimTokens,
  }) {
    final service = LlamaCppService(
      objectCalls: LlamaCppObjectCalls.untracked(
        decode: (ctx, batch) {
          batches.add([
            for (var i = 0; i < batch.n_tokens; i++)
              (
                id: batch.token[i],
                position: batch.pos[i],
                logits: batch.logits[i],
              ),
          ]);
          final status = llama_decode(ctx, batch);
          if (cancelAfterDecode) cancel.value = 1;
          return status;
        },
        samplerSample: (sampler, ctx, index) {
          samples++;
          final token = llama_sampler_sample(sampler, ctx, index);
          return forcedNextToken ?? token;
        },
        samplerInitInfill: (vocab) {
          infillSamplerCalls++;
          if (samplerInitInfill != null) {
            return samplerInitInfill(vocab);
          }
          return llama_sampler_init_infill(vocab);
        },
        infillSamplerAvailable: infillSamplerAvailable,
        fimTokens: fimTokens,
      ),
    )..initializeBackend();
    addTearDown(service.dispose);
    return service;
  }

  String writeFimModel(
    String filename, {
    Map<String, int> uint32Metadata = _fullFimMetadata,
    Map<String, bool> boolMetadata = const {},
    String tokenizerModel = 'llama',
    String? bosText = '<|fim_prefix|>',
    bool byteFallback = true,
    int contextLength = 1024,
  }) {
    return writeSyntheticLlamaGguf(
      '${directory.path}/$filename',
      uint32Metadata: uint32Metadata,
      boolMetadata: boolMetadata,
      bosText: bosText,
      tokenizerModel: tokenizerModel,
      byteFallback: byteFallback,
      contextLength: contextLength,
    ).path;
  }

  List<int> tokenizeLiteral(Pointer<llama_vocab> vocab, String text) {
    if (text.isEmpty) return const <int>[];
    final bytes = utf8.encode(text);
    final ptr = malloc<Uint8>(bytes.length);
    ptr.asTypedList(bytes.length).setAll(0, bytes);
    try {
      final required = -llama_tokenize(
        vocab,
        ptr.cast(),
        bytes.length,
        nullptr,
        0,
        false,
        false,
      );
      if (required <= 0) return const <int>[];
      final out = malloc<Int32>(required);
      try {
        final actual = llama_tokenize(
          vocab,
          ptr.cast(),
          bytes.length,
          out,
          required,
          false,
          false,
        );
        return List<int>.generate(actual, (i) => out[i]);
      } finally {
        malloc.free(out);
      }
    } finally {
      malloc.free(ptr);
    }
  }

  Pointer<llama_vocab> vocabOf(LlamaCppService service, int modelHandle) {
    final mirror = reflect(service);
    final models =
        mirror.getField(_privateSymbol(mirror, '_models')).reflectee
            as Map<int, Object>;
    final modelPtr =
        reflect(models[modelHandle]).getField(#pointer).reflectee
            as Pointer<llama_model>;
    return llama_model_get_vocab(modelPtr);
  }

  Stream<List<int>> generateInfill(
    LlamaCppService service,
    int context, {
    required String prefix,
    required String suffix,
    List<LlamaInfillContextChunk> extraContext =
        const <LlamaInfillContextChunk>[],
    String? repositoryName,
    String? filename,
    LlamaInfillPattern pattern = LlamaInfillPattern.prefixSuffixMiddle,
    GenerationParams params = _prefill,
  }) => service.generateInfill(
    context,
    LlamaCppInfillInput(
      prefix: prefix,
      suffix: suffix,
      extraContext: extraContext,
      repositoryName: repositoryName,
      filename: filename,
      pattern: pattern,
    ),
    params,
    cancel.address,
    onLimit: limits.add,
    onTokenLogprobs: recordedLogprobs.add,
  );

  List<int> decodedIds() => [
    for (final batch in batches)
      for (final entry in batch) entry.id,
  ];

  void expectExactPositions(List<int> expectedIds, {int offset = 0}) {
    expect(batches.expand((batch) => batch), [
      for (final (i, id) in expectedIds.indexed)
        (
          id: id,
          position: i + offset,
          logits: i == expectedIds.length - 1 ? 1 : 0,
        ),
    ]);
  }

  test('frames PSM and SPM orderings, BOS, and empty spans', () async {
    final service = createService();
    final psmPath = writeFimModel('fim_bos.gguf');
    final model = service.loadModel(psmPath, _modelParams);
    final context = service.createContext(model, _modelParams);
    final vocab = vocabOf(service, model);
    expect(service.generationCapabilities(model).infill, isTrue);

    final prefixIds = tokenizeLiteral(vocab, 'ab');
    final suffixIds = tokenizeLiteral(vocab, 'cd');

    expect(
      await generateInfill(
        service,
        context,
        prefix: 'ab',
        suffix: 'cd',
      ).toList(),
      isEmpty,
    );
    expectExactPositions([
      1,
      _fimPre,
      ...prefixIds,
      _fimSuf,
      ...suffixIds,
      _fimMid,
    ]);

    batches.clear();
    expect(
      await generateInfill(
        service,
        context,
        prefix: 'ab',
        suffix: 'cd',
        pattern: LlamaInfillPattern.suffixPrefixMiddle,
      ).toList(),
      isEmpty,
    );
    expectExactPositions([
      1,
      _fimSuf,
      ...suffixIds,
      _fimPre,
      ...prefixIds,
      _fimMid,
    ]);

    batches.clear();
    expect(
      await generateInfill(service, context, prefix: '', suffix: '').toList(),
      isEmpty,
    );
    expectExactPositions([1, _fimPre, _fimSuf, _fimMid]);

    final noBosPath = writeFimModel(
      'fim_no_bos.gguf',
      boolMetadata: {'tokenizer.ggml.add_bos_token': false},
    );
    final noBosModel = service.loadModel(noBosPath, _modelParams);
    final noBosContext = service.createContext(noBosModel, _modelParams);
    expect(service.generationCapabilities(noBosModel).infill, isTrue);

    batches.clear();
    expect(
      await generateInfill(
        service,
        noBosContext,
        prefix: 'ab',
        suffix: 'cd',
      ).toList(),
      isEmpty,
    );
    expectExactPositions([
      _fimPre,
      ...prefixIds,
      _fimSuf,
      ...suffixIds,
      _fimMid,
    ]);
  });

  test(
    'frames extraContext with fim_rep/fim_sep and falls back when fim_sep is absent',
    () async {
      final service = createService();
      final fullPath = writeFimModel('fim_full_extra.gguf');
      final model = service.loadModel(fullPath, _modelParams);
      final context = service.createContext(model, _modelParams);
      final vocab = vocabOf(service, model);

      await generateInfill(
        service,
        context,
        prefix: 'x',
        suffix: 'y',
        repositoryName: 'repo',
        filename: 'cur.dart',
        extraContext: const [
          LlamaInfillContextChunk(text: 'h1', filename: 'a.dart'),
          LlamaInfillContextChunk(text: 'h2'),
        ],
      ).drain<void>();

      expect(decodedIds(), [
        1,
        _fimRep,
        ...tokenizeLiteral(vocab, 'repo\n'),
        _fimSep,
        ...tokenizeLiteral(vocab, 'a.dart\n'),
        ...tokenizeLiteral(vocab, 'h1'),
        _fimSep,
        ...tokenizeLiteral(vocab, 'tmp\n'),
        ...tokenizeLiteral(vocab, 'h2'),
        _fimSep,
        ...tokenizeLiteral(vocab, 'cur.dart\n'),
        _fimPre,
        ...tokenizeLiteral(vocab, 'x'),
        _fimSuf,
        ...tokenizeLiteral(vocab, 'y'),
        _fimMid,
      ]);

      // Without extraContext/repositoryName/filename, no spurious headers appear.
      batches.clear();
      await generateInfill(
        service,
        context,
        prefix: 'x',
        suffix: 'y',
      ).drain<void>();
      expect(decodedIds(), [
        1,
        _fimPre,
        ...tokenizeLiteral(vocab, 'x'),
        _fimSuf,
        ...tokenizeLiteral(vocab, 'y'),
        _fimMid,
      ]);

      // When fim_sep is absent, extra chunks use the upstream snippet fallback.
      final noSepPath = writeFimModel(
        'fim_no_sep.gguf',
        uint32Metadata: {
          'tokenizer.ggml.fim_pre_token_id': _fimPre,
          'tokenizer.ggml.fim_suf_token_id': _fimSuf,
          'tokenizer.ggml.fim_mid_token_id': _fimMid,
          'tokenizer.ggml.fim_rep_token_id': _fimRep,
        },
      );
      final noSepModel = service.loadModel(noSepPath, _modelParams);
      final noSepContext = service.createContext(noSepModel, _modelParams);
      final noSepVocab = vocabOf(service, noSepModel);
      batches.clear();

      await generateInfill(
        service,
        noSepContext,
        prefix: 'x',
        suffix: 'y',
        filename: 'ignored.dart',
        extraContext: const [
          LlamaInfillContextChunk(text: 'snippet', filename: 'a.dart'),
        ],
      ).drain<void>();

      expect(decodedIds(), [
        1,
        ...tokenizeLiteral(noSepVocab, '\n\n--- snippet ---\n\n'),
        ...tokenizeLiteral(noSepVocab, 'snippet'),
        _fimPre,
        ...tokenizeLiteral(noSepVocab, 'x'),
        _fimSuf,
        ...tokenizeLiteral(noSepVocab, 'y'),
        _fimMid,
      ]);
    },
  );

  test(
    'tokenizes user text literally without parsing special tokens',
    () async {
      final service = createService();
      final path = writeFimModel(
        'fim_literal.gguf',
        boolMetadata: {'tokenizer.ggml.add_bos_token': false},
      );
      final model = service.loadModel(path, _modelParams);
      final context = service.createContext(model, _modelParams);
      final vocab = vocabOf(service, model);

      // Confirm regular parseSpecial=true tokenization turns these into [1, 2].
      expect(service.tokenize(model, '<|fim_prefix|></s>', false), [1, 2]);

      await generateInfill(
        service,
        context,
        prefix: '<|fim_prefix|>',
        suffix: '</s>',
        repositoryName: '<|fim_prefix|>',
        filename: '</s>',
        extraContext: const [
          LlamaInfillContextChunk(text: '</s>', filename: '<|fim_prefix|>'),
        ],
      ).drain<void>();

      final ids = decodedIds();
      expect(ids, [
        _fimRep,
        ...tokenizeLiteral(vocab, '<|fim_prefix|>\n'),
        _fimSep,
        ...tokenizeLiteral(vocab, '<|fim_prefix|>\n'),
        ...tokenizeLiteral(vocab, '</s>'),
        _fimSep,
        ...tokenizeLiteral(vocab, '</s>\n'),
        _fimPre,
        ...tokenizeLiteral(vocab, '<|fim_prefix|>'),
        _fimSuf,
        ...tokenizeLiteral(vocab, '</s>'),
        _fimMid,
      ]);
      // Special tokens 1 and 2 must never be injected by user code or headers.
      expect(ids, isNot(contains(1)));
      expect(ids, isNot(contains(2)));
    },
  );

  test(
    'runs real llama_sampler_init_infill for greedy and dist sampling',
    () async {
      final service = createService();
      final path = writeFimModel('fim_sample.gguf');
      final model = service.loadModel(path, _modelParams);
      final context = service.createContext(model, _modelParams);

      await generateInfill(
        service,
        context,
        prefix: 'a',
        suffix: 'b',
        params: const GenerationParams(
          maxTokens: 2,
          temp: 0,
          reusePromptPrefix: false,
        ),
      ).drain<void>();
      expect(infillSamplerCalls, 1);

      await generateInfill(
        service,
        context,
        prefix: 'a',
        suffix: 'b',
        params: const GenerationParams(
          maxTokens: 2,
          temp: 0.8,
          seed: 7,
          reusePromptPrefix: false,
        ),
      ).drain<void>();
      expect(infillSamplerCalls, 2);

      // Verify exact sampler placement in _initializeSampler via mirrors.
      final vocab = vocabOf(service, model);
      for (final (temp, tailName) in [(0.0, 'greedy'), (0.8, 'dist')]) {
        final sampler = _buildSampler(
          service,
          vocab,
          GenerationParams(temp: temp, minP: 0.1, seed: 7),
          useInfillSampler: true,
        );
        try {
          final names = _samplerNames(sampler);
          expect(
            names,
            containsAllInOrder([
              'top-k',
              'top-p',
              'min-p',
              'temp',
              'infill',
              tailName,
            ]),
          );
          expect(names.indexOf('infill'), names.indexOf(tailName) - 1);
        } finally {
          _invoke<void>(service, '_freeSamplerChain', [sampler]);
        }
      }
    },
  );

  test(
    'releases sampler chain and throws LlamaInferenceException when samplerInitInfill returns nullptr',
    () async {
      final service = createService(samplerInitInfill: (_) => nullptr);
      final path = writeFimModel('fim_null_sampler.gguf');
      final model = service.loadModel(path, _modelParams);
      final context = service.createContext(model, _modelParams);
      final heldBefore = IsolateShutdownReleases.current.debugHeldForTesting;

      await expectLater(
        generateInfill(
          service,
          context,
          prefix: 'a',
          suffix: 'b',
          params: const GenerationParams(maxTokens: 2, temp: 0),
        ),
        emitsError(isA<LlamaInferenceException>()),
      );
      expect(infillSamplerCalls, 1);
      expect(IsolateShutdownReleases.current.debugHeldForTesting, heldBefore);
    },
  );

  test(
    'refuses strict, lazy, and thinking-budget-wrapped grammar without mutating KV prefix',
    () async {
      final service = createService();
      final path = writeFimModel('fim_grammar_guards.gguf');
      final model = service.loadModel(path, _modelParams);
      final context = service.createContext(model, _modelParams);
      final vocab = vocabOf(service, model);

      // Seed KV cache with an initial prefill.
      await generateInfill(
        service,
        context,
        prefix: 'abc',
        suffix: 'd',
        params: _reuse,
      ).drain<void>();
      batches.clear();
      infillSamplerCalls = 0;
      samples = 0;

      final grammarCases = <(String, GenerationParams)>[
        (
          'strict grammar temp 0.8',
          const GenerationParams(
            grammar: 'root ::= [0-9a-f] [0-9a-f]',
            maxTokens: 4,
            temp: 0.8,
            seed: 1,
          ),
        ),
        (
          'strict grammar temp 0',
          const GenerationParams(
            grammar: 'root ::= "a"',
            maxTokens: 4,
            temp: 0,
          ),
        ),
        (
          'strict grammar maxTokens 0',
          const GenerationParams(grammar: 'root ::= "a"', maxTokens: 0),
        ),
        (
          'lazy grammar',
          const GenerationParams(
            grammar: 'root ::= [0-9a-f] [0-9a-f]',
            grammarLazy: true,
            grammarTriggers: [
              GenerationGrammarTrigger.typed(
                type: GrammarTriggerType.word,
                value: 'a',
              ),
            ],
            maxTokens: 4,
            temp: 0.8,
            seed: 1,
          ),
        ),
        (
          'thinkingBudget with grammar',
          const GenerationParams(
            grammar: 'root ::= "a"',
            thinkingBudget: ThinkingBudget(
              maxTokens: 8,
              startTag: '<think>',
              endTag: '</think>',
            ),
            maxTokens: 4,
            temp: 0.8,
            seed: 1,
          ),
        ),
        (
          'ResolvedThinkingBudget with grammar',
          GenerationParams(
            grammar: 'root ::= "a"',
            thinkingBudget: ResolvedThinkingBudget(
              maxTokens: 8,
              startTag: '<think>',
              endTag: '</think>',
              forcedMessage: '',
              originalForcedMessage: null,
              naturalEndTags: const ['</think>'],
              grammarBinding: (
                grammar: 'root ::= "a"',
                root: 'root',
                lazy: false,
                replay: false,
              ),
            ),
            maxTokens: 4,
            temp: 0.8,
            seed: 1,
          ),
        ),
      ];

      for (final (label, params) in grammarCases) {
        await expectLater(
          generateInfill(
            service,
            context,
            prefix: 'abc',
            suffix: 'd',
            params: params,
          ),
          emitsError(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'message',
              allOf(contains('infill'), contains('grammar'), contains('EOT')),
            ),
          ),
          reason: label,
        );
        expect(batches, isEmpty, reason: label);
        expect(infillSamplerCalls, 0, reason: label);
        expect(samples, 0, reason: label);
      }

      // Existing KV prefix remains intact: appending to prefix reuses leading tokens.
      await generateInfill(
        service,
        context,
        prefix: 'abce',
        suffix: 'd',
        params: _reuse,
      ).drain<void>();
      final expectedPrefixLen =
          1 + 1 + tokenizeLiteral(vocab, 'abc').length; // BOS + pre + 'abc'
      final fullIds = [
        1,
        _fimPre,
        ...tokenizeLiteral(vocab, 'abce'),
        _fimSuf,
        ...tokenizeLiteral(vocab, 'd'),
        _fimMid,
      ];
      expectExactPositions(
        fullIds.sublist(expectedPrefixLen),
        offset: expectedPrefixLen,
      );

      // Empty grammar string counts as none.
      await generateInfill(
        service,
        context,
        prefix: 'abc',
        suffix: 'd',
        params: const GenerationParams(
          maxTokens: 2,
          temp: 0.8,
          seed: 1,
          grammar: '',
        ),
      ).drain<void>();
    },
  );

  test(
    'refuses grammarPtr in _initializeSampler when useInfillSampler is true without leaking sampler chain',
    () {
      final service = createService();
      final path = writeFimModel('fim_sampler_grammar_guard.gguf');
      final model = service.loadModel(path, _modelParams);
      final vocab = vocabOf(service, model);
      final heldBefore = IsolateShutdownReleases.current.debugHeldForTesting;

      expect(
        () => _buildSampler(
          service,
          vocab,
          const GenerationParams(grammar: 'root ::= "a"', temp: 0.8),
          useInfillSampler: true,
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            allOf(contains('infill'), contains('grammar'), contains('EOT')),
          ),
        ),
      );
      expect(IsolateShutdownReleases.current.debugHeldForTesting, heldBefore);
    },
  );

  for (final missing in [
    (key: 'tokenizer.ggml.fim_pre_token_id', name: 'fim_pre'),
    (key: 'tokenizer.ggml.fim_suf_token_id', name: 'fim_suf'),
    (key: 'tokenizer.ggml.fim_mid_token_id', name: 'fim_mid'),
  ]) {
    test('refuses model missing ${missing.name} before decode', () async {
      final service = createService();
      final meta = Map<String, int>.from(_fullFimMetadata)..remove(missing.key);
      final path = writeFimModel(
        'missing_${missing.name}.gguf',
        uint32Metadata: meta,
        bosText: null,
      );
      final model = service.loadModel(path, _modelParams);
      final context = service.createContext(model, _modelParams);

      expect(service.generationCapabilities(model).infill, isFalse);
      await expectLater(
        generateInfill(service, context, prefix: 'a', suffix: 'b'),
        emitsError(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            contains(missing.name),
          ),
        ),
      );
      expect(batches, isEmpty);
    });
  }

  test('refuses model missing both EOT and EOS without native abort', () async {
    final service = createService();
    final path = writeFimModel(
      'missing_eog.gguf',
      tokenizerModel: 'bert',
      byteFallback: false,
      bosText: null,
      uint32Metadata: const {
        'tokenizer.ggml.fim_pre_token_id': 3,
        'tokenizer.ggml.fim_suf_token_id': 4,
        'tokenizer.ggml.fim_mid_token_id': 5,
      },
    );
    final model = service.loadModel(path, _modelParams);
    final context = service.createContext(model, _modelParams);

    expect(service.generationCapabilities(model).infill, isFalse);
    await expectLater(
      generateInfill(service, context, prefix: 'a', suffix: 'b'),
      emitsError(
        isA<LlamaUnsupportedException>().having(
          (e) => e.message,
          'message',
          allOf(contains('eot'), contains('eos')),
        ),
      ),
    );
    expect(batches, isEmpty);
  });

  test('refuses encoder-only models before decode', () async {
    final service = createService();
    for (final (name, path) in [
      (
        'ModernBERT',
        writeSyntheticModernBertGguf('${directory.path}/modernbert.gguf').path,
      ),
      (
        'T5Encoder',
        writeSyntheticT5EncoderGguf('${directory.path}/t5enc.gguf').path,
      ),
    ]) {
      final encoder = service.loadModel(path, _modelParams);
      final context = service.createContext(encoder, _modelParams);
      expect(service.generationCapabilities(encoder).infill, isFalse);
      await expectLater(
        generateInfill(service, context, prefix: 'a', suffix: 'b'),
        emitsError(isA<LlamaUnsupportedException>()),
        reason: name,
      );
    }
    expect(batches, isEmpty);
  });

  test(
    'refuses version-skewed runtimes missing FIM or infill symbols',
    () async {
      final skewSamplerService = createService(
        samplerInitInfill: (_) => throw ArgumentError('missing infill symbol'),
        infillSamplerAvailable: null,
      );
      final path = writeFimModel('fim_skew.gguf');
      final modelA = skewSamplerService.loadModel(path, _modelParams);
      final ctxA = skewSamplerService.createContext(modelA, _modelParams);
      expect(skewSamplerService.generationCapabilities(modelA).infill, isFalse);
      await expectLater(
        generateInfill(skewSamplerService, ctxA, prefix: 'a', suffix: 'b'),
        emitsError(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            contains('llama_sampler_init_infill'),
          ),
        ),
      );

      final skewVocabService = createService(fimTokens: (_) => null);
      final modelB = skewVocabService.loadModel(path, _modelParams);
      final ctxB = skewVocabService.createContext(modelB, _modelParams);
      expect(skewVocabService.generationCapabilities(modelB).infill, isFalse);
      await expectLater(
        generateInfill(skewVocabService, ctxB, prefix: 'a', suffix: 'b'),
        emitsError(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'message',
            contains('llama_vocab_fim'),
          ),
        ),
      );
      expect(batches, isEmpty);
    },
  );

  test(
    'refuses speculation, Mirostat, invalid params, and overflow without mutating KV prefix',
    () async {
      final service = createService();
      final path = writeFimModel('fim_guards.gguf');
      final model = service.loadModel(path, _modelParams);
      final context = service.createContext(model, _modelParams);
      final vocab = vocabOf(service, model);

      // Seed KV cache with an initial prefill.
      await generateInfill(
        service,
        context,
        prefix: 'abc',
        suffix: 'd',
        params: _reuse,
      ).drain<void>();
      batches.clear();

      // Speculative decoding
      await expectLater(
        generateInfill(
          service,
          context,
          prefix: 'abc',
          suffix: 'd',
          params: const GenerationParams(speculativeDecoding: true),
        ),
        emitsError(isA<LlamaUnsupportedException>()),
      );
      await expectLater(
        generateInfill(
          service,
          context,
          prefix: 'abc',
          suffix: 'd',
          params: const GenerationParams(
            speculativeDecodingConfig: SpeculativeDecodingConfig.ngramSimple(),
          ),
        ),
        emitsError(isA<LlamaUnsupportedException>()),
      );

      // Mirostat
      for (final mirostat in [1, 2]) {
        await expectLater(
          generateInfill(
            service,
            context,
            prefix: 'abc',
            suffix: 'd',
            params: GenerationParams(mirostat: mirostat),
          ),
          emitsError(isA<LlamaUnsupportedException>()),
        );
      }

      // Invalid GenerationParams
      await expectLater(
        generateInfill(
          service,
          context,
          prefix: 'abc',
          suffix: 'd',
          params: const GenerationParams(maxTokens: -1),
        ),
        emitsError(isA<LlamaArgumentException>()),
      );
      await expectLater(
        generateInfill(
          service,
          context,
          prefix: 'abc',
          suffix: 'd',
          params: const GenerationParams(temp: double.nan),
        ),
        emitsError(isA<LlamaArgumentException>()),
      );

      // Prompt overflow
      final capacity = service.getContextSize(context);
      await expectLater(
        generateInfill(
          service,
          context,
          prefix: 'x' * (capacity + 1),
          suffix: '',
        ),
        emitsError(
          isA<LlamaContextException>().having(
            (e) => e.message,
            'message',
            contains('$capacity'),
          ),
        ),
      );
      expect(batches, isEmpty);

      // Existing KV prefix remains usable: appending to prefix reuses leading tokens.
      await generateInfill(
        service,
        context,
        prefix: 'abce',
        suffix: 'd',
        params: _reuse,
      ).drain<void>();
      final expectedPrefixLen =
          1 + 1 + tokenizeLiteral(vocab, 'abc').length; // BOS + pre + 'abc'
      final fullIds = [
        1,
        _fimPre,
        ...tokenizeLiteral(vocab, 'abce'),
        _fimSuf,
        ...tokenizeLiteral(vocab, 'd'),
        _fimMid,
      ];
      expectExactPositions(
        fullIds.sublist(expectedPrefixLen),
        offset: expectedPrefixLen,
      );
    },
  );

  test(
    'supports maxTokens == 0 prefill, KV reuse, topLogprobs, onLimit, and mid-prefill cancellation',
    () async {
      final service = createService();
      final path = writeFimModel('fim_flow.gguf');
      final model = service.loadModel(path, _modelParams);
      final context = service.createContext(model, _modelParams);
      final vocab = vocabOf(service, model);

      // maxTokens == 0 prefill without sampler calls
      expect(
        await generateInfill(
          service,
          context,
          prefix: 'abcd',
          suffix: 'ef',
          params: _prefill,
        ).toList(),
        isEmpty,
      );
      final expectedCount =
          4 +
          tokenizeLiteral(vocab, 'abcd').length +
          tokenizeLiteral(vocab, 'ef').length;
      final counts = service.lastGenerationTokenCounts(context)!;
      expect(counts.promptTokens, expectedCount);
      expect(counts.cachedPromptTokens, 0);
      expect(counts.completionTokens, 0);
      final perf = service.getPerformanceContext(context)!;
      expect(perf.promptEvalTokens, expectedCount);
      expect(perf.evalTokens, 0);
      expect(perf.sampleCount, 0);
      expect(samples, 0);
      expect(infillSamplerCalls, 0);
      expect(limits, isEmpty);

      // topLogprobs and onLimit (force non-EOG token 100 so generation reaches maxTokens)
      batches.clear();
      limits.clear();
      recordedLogprobs.clear();
      forcedNextToken = 100;
      final generated = await generateInfill(
        service,
        context,
        prefix: 'abcd',
        suffix: 'ef',
        params: const GenerationParams(
          maxTokens: 2,
          temp: 0,
          ignoreEos: true,
          topLogprobs: 2,
          reusePromptPrefix: false,
        ),
      ).toList();
      expect(generated, hasLength(2));
      expect(limits, [BackendGenerationLimit.maxTokens]);
      expect(recordedLogprobs.expand((e) => e), hasLength(2));
      expect(recordedLogprobs.first.first.sampled.token, 100);
      expect(recordedLogprobs.first.first.top, hasLength(2));
      forcedNextToken = null;

      // Mid-prefill cancellation followed by resumed generation
      batches.clear();
      limits.clear();
      samples = 0;
      cancelAfterDecode = true;
      expect(
        await generateInfill(
          service,
          context,
          prefix: 'abcdefghij',
          suffix: 'klmn',
          params: const GenerationParams(
            maxTokens: 2,
            reusePromptPrefix: false,
          ),
        ).toList(),
        isEmpty,
      );
      expect(batches, hasLength(1));
      final decoded = batches.single.length;
      expect(samples, 0);
      expect(limits, isEmpty);
      expect(service.lastGenerationTokenCounts(context)!.promptTokens, decoded);

      cancel.value = 0;
      cancelAfterDecode = false;
      batches.clear();
      await generateInfill(
        service,
        context,
        prefix: 'abcdefghij',
        suffix: 'klmn',
        params: _reuse,
      ).drain<void>();
      final fullResumed = [
        1,
        _fimPre,
        ...tokenizeLiteral(vocab, 'abcdefghij'),
        _fimSuf,
        ...tokenizeLiteral(vocab, 'klmn'),
        _fimMid,
      ];
      expectExactPositions(fullResumed.sublist(decoded), offset: decoded);
    },
  );

  test(
    'routes generateInfill end-to-end through NativeAutoBackend, NativeLlamaBackend, and worker isolate',
    () async {
      final path = writeFimModel('fim_worker_roundtrip.gguf');
      final engine = LlamaEngine(
        NativeAutoBackend(
          llamaCppFactory: () =>
              NativeLlamaBackend(workerEntrypoint: _infillWorkerEntry),
        ),
      );
      addTearDown(engine.dispose);
      await engine.loadModelSource(
        ModelSource.path(path),
        modelParams: _modelParams,
      );
      expect((await engine.capabilities).supportsInfill, isTrue);

      final stream = engine.generateInfill(
        prefix: 'ab',
        suffix: 'cd',
        extraContext: const [
          LlamaInfillContextChunk(text: 'ctx', filename: 'ctx.dart'),
        ],
        repositoryName: 'repo',
        filename: 'main.dart',
        params: const GenerationParams(
          maxTokens: 2,
          temp: 0,
          ignoreEos: true,
          topLogprobs: 1,
        ),
      );
      await stream.drain<void>();
      expect(rawGenerationLimit(stream), BackendGenerationLimit.maxTokens);
      expect(rawTokenLogprobs(stream), hasLength(2));
    },
  );

  test(
    'refuses grammar through direct NativeLlamaBackend.generateInfill worker SPI',
    () async {
      final path = writeFimModel('fim_direct_spi_grammar.gguf');
      final backend = NativeLlamaBackend(workerEntrypoint: _infillWorkerEntry);
      addTearDown(backend.dispose);
      final modelHandle = await backend.modelLoad(path, _modelParams);
      final contextHandle = await backend.contextCreate(
        modelHandle,
        _modelParams,
      );

      final grammarCases = <(String, GenerationParams)>[
        (
          'strict grammar',
          const GenerationParams(
            grammar: 'root ::= [0-9a-f] [0-9a-f]',
            maxTokens: 4,
            temp: 0.8,
            seed: 1,
          ),
        ),
        (
          'lazy grammar',
          const GenerationParams(
            grammar: 'root ::= [0-9a-f] [0-9a-f]',
            grammarLazy: true,
            grammarTriggers: [
              GenerationGrammarTrigger.typed(
                type: GrammarTriggerType.word,
                value: 'a',
              ),
            ],
            maxTokens: 4,
            temp: 0.8,
            seed: 1,
          ),
        ),
        (
          'thinkingBudget with grammar',
          const GenerationParams(
            grammar: 'root ::= "a"',
            thinkingBudget: ThinkingBudget(
              maxTokens: 8,
              startTag: '<think>',
              endTag: '</think>',
            ),
            maxTokens: 4,
            temp: 0.8,
            seed: 1,
          ),
        ),
        (
          'ResolvedThinkingBudget with grammar',
          GenerationParams(
            grammar: 'root ::= "a"',
            thinkingBudget: ResolvedThinkingBudget(
              maxTokens: 8,
              startTag: '<think>',
              endTag: '</think>',
              forcedMessage: '',
              originalForcedMessage: null,
              naturalEndTags: const ['</think>'],
              grammarBinding: (
                grammar: 'root ::= "a"',
                root: 'root',
                lazy: false,
                replay: false,
              ),
            ),
            maxTokens: 4,
            temp: 0.8,
            seed: 1,
          ),
        ),
      ];

      for (final (label, params) in grammarCases) {
        await expectLater(
          backend.generateInfill(
            contextHandle,
            prefix: 'ab',
            suffix: 'cd',
            params: params,
          ),
          emitsError(
            isA<LlamaUnsupportedException>().having(
              (e) => e.message,
              'message',
              allOf(contains('infill'), contains('grammar'), contains('EOT')),
            ),
          ),
          reason: label,
        );
      }

      // Worker and context remain usable for non-grammar infill afterwards.
      await backend
          .generateInfill(
            contextHandle,
            prefix: 'ab',
            suffix: 'cd',
            params: const GenerationParams(
              maxTokens: 2,
              temp: 0,
              ignoreEos: true,
            ),
          )
          .drain<void>();
    },
  );
}

void _infillWorkerEntry(SendPort initialSendPort) {
  runLlamaWorkerForTesting(initialSendPort, LlamaCppService());
}

Pointer<llama_sampler> _buildSampler(
  LlamaCppService service,
  Pointer<llama_vocab> vocab,
  GenerationParams params, {
  int vocabSize = 259,
  required bool useInfillSampler,
}) {
  final grammar = params.grammar?.toNativeUtf8() ?? nullptr;
  final root = params.grammarRoot.toNativeUtf8();
  try {
    return _invoke<Pointer<llama_sampler>>(
      service,
      '_initializeSampler',
      [
        params,
        vocab,
        vocabSize,
        1024,
        const <int>[],
        grammar,
        root,
        null,
        null,
        null,
        0,
        nullptr,
        false,
      ],
      {#useInfillSampler: useInfillSampler},
    );
  } finally {
    if (grammar != nullptr) malloc.free(grammar);
    malloc.free(root);
  }
}

List<String> _samplerNames(Pointer<llama_sampler> sampler) => [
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
