@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/exit_teardown_api.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/backends/llama_cpp/native_barrier_api.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:test/test.dart';

import '../../../support/fake_native_barrier.dart';
import '../../../support/synthetic_embedding_gguf.dart';

// The exports the exception barrier depends on.
const _symbols = [
  'llama_dart_last_error',
  'llama_dart_clear_last_error',
  'llama_dart_sampler_accept',
  'llama_dart_sampler_init_grammar_lazy_patterns',
  'llama_dart_tokenize',
  'llama_dart_token_to_piece',
  'llama_dart_memory_clear',
  'llama_dart_mtmd_bitmap_init_from_audio',
  'llama_dart_mtmd_bitmap_init_from_buf',
  'llama_dart_mtmd_bitmap_init_from_file',
  'llama_dart_ggml_backend_dev_init',
  'llama_dart_ggml_backend_dev_memory',
  'llama_dart_ggml_backend_dev_get_props',
  'llama_dart_ggml_backend_alloc_ctx_tensors',
  'llama_dart_ggml_backend_tensor_set',
  'llama_dart_ggml_backend_tensor_get',
  'llama_dart_ggml_backend_sched_alloc_graph',
  'llama_dart_ggml_backend_sched_synchronize',
];

const _gpuDeviceLostSymbol = 'llama_dart_gpu_device_lost';
const _eogSymbol = 'llama_dart_model_get_eog_tokens';
const _drySymbol = 'llama_dart_sampler_init_dry';
const _grammarTopKSymbol = 'llama_dart_sampler_init_grammar_top_k';
const _grammarTopKPSymbol = 'llama_dart_sampler_init_grammar_top_k_p';
const _grammarLazyTopKPSymbol = 'llama_dart_sampler_init_grammar_lazy_top_k_p';
const _allSymbols = [
  ..._symbols,
  _gpuDeviceLostSymbol,
  _drySymbol,
  _eogSymbol,
  _grammarTopKSymbol,
  _grammarTopKPSymbol,
  _grammarLazyTopKPSymbol,
];

final _statusException = llama_dart_status.LLAMA_DART_STATUS_EXCEPTION.value;

void main() {
  group('NativeBarrierApi', () {
    test('binds every function through the lookup, and resolves none when '
        'one is missing', () {
      final requested = <String>[];
      Pointer<NativeType> exported(String name) {
        requested.add(name);
        return Pointer.fromAddress(0x1000 + requested.length);
      }

      expect(
        NativeBarrierApi.tryResolve(isWindows: false, symbol: exported),
        isNotNull,
      );
      expect(requested, unorderedEquals(_allSymbols));

      for (final missing in _symbols) {
        expect(
          NativeBarrierApi.tryResolve(
            isWindows: false,
            symbol: (name) => name == missing
                ? throw ArgumentError(
                    "Couldn't resolve native function '$name'",
                  )
                : exported(name),
          ),
          isNull,
          reason: missing,
        );
      }
    });

    test('a runtime without the loss export keeps the barrier', () {
      final api = NativeBarrierApi.tryResolve(
        isWindows: true,
        symbol: (name) => name == _gpuDeviceLostSymbol
            ? throw ArgumentError.value(name, 'name')
            : Pointer.fromAddress(0x1000),
      );
      expect(api, isNotNull);
      expect(api!.gpuDeviceLost, isNull);
    });

    test('a runtime without the guarded EOG export keeps the barrier', () {
      final exports = _RecordingExports(hasEogTokens: false);
      addTearDown(exports.close);
      final api = NativeBarrierApi.tryResolve(
        isWindows: false,
        symbol: exports.symbol,
      );

      expect(api!.modelEogTokens, isNull);
      expect(api.samplerInitDry, isNotNull);
      expect(api.caughtException(), isNull);
      expect(exports.called, ['llama_dart_last_error']);
    });

    test('a runtime without the DRY sampler wrapper keeps the rest of the '
        'barrier', () {
      final api = NativeBarrierApi.tryResolve(
        isWindows: false,
        symbol: (name) => name == _drySymbol
            ? throw ArgumentError("Couldn't resolve native function '$name'")
            : Pointer.fromAddress(0x1000),
      );

      expect(api, isNotNull);
      expect(api!.samplerInitDry, isNull);
      expect(api.samplerInitGrammarTopK, isNotNull);
      expect(api.samplerInitGrammarTopKP, isNotNull);
      expect(
        NativeBarrierApi.tryResolve(
          isWindows: false,
          symbol: (_) => Pointer.fromAddress(0x1000),
        )!.samplerInitDry,
        isNotNull,
      );
    });

    test('a runtime without grammar top-k keeps the rest of the barrier', () {
      final api = NativeBarrierApi.tryResolve(
        isWindows: false,
        symbol: (name) => name == _grammarTopKSymbol
            ? throw ArgumentError("Couldn't resolve native function '$name'")
            : Pointer.fromAddress(0x1000),
      );

      expect(api, isNotNull);
      expect(api!.samplerInitGrammarTopK, isNull);
      expect(api.samplerInitGrammarTopKP, isNotNull);
      expect(api.samplerInitDry, isNotNull);
    });

    test('a runtime without grammar top-k-p keeps the rest of the barrier', () {
      final api = NativeBarrierApi.tryResolve(
        isWindows: false,
        symbol: (name) => name == _grammarTopKPSymbol
            ? throw ArgumentError("Couldn't resolve native function '$name'")
            : Pointer.fromAddress(0x1000),
      );

      expect(api, isNotNull);
      expect(api!.samplerInitGrammarTopKP, isNull);
      expect(api.samplerInitGrammarTopK, isNotNull);
      expect(api.samplerInitDry, isNotNull);
    });

    test('resolves nothing from a library that exports none of them', () {
      final library = DynamicLibrary.open(switch (Platform.operatingSystem) {
        'macos' => '/usr/lib/libSystem.B.dylib',
        'windows' => 'kernel32.dll',
        _ => 'libc.so.6',
      });

      expect(
        NativeBarrierApi.tryResolve(isWindows: false, symbol: library.lookup),
        isNull,
      );
    });

    test('calls the function exported under the name of each of its '
        'members', () {
      final exports = _RecordingExports();
      addTearDown(exports.close);
      final api = NativeBarrierApi.tryResolve(
        isWindows: false,
        symbol: exports.symbol,
      )!;

      final members = <String, void Function()>{
        'llama_dart_last_error': () => api.lastError(),
        'llama_dart_clear_last_error': () => api.clearLastError(),
        'llama_dart_sampler_accept': () => api.samplerAccept(nullptr, 0),
        'llama_dart_sampler_init_grammar_lazy_patterns': () =>
            api.samplerInitGrammarLazyPatterns(
              nullptr,
              nullptr,
              nullptr,
              nullptr,
              0,
              nullptr,
              0,
            ),
        _grammarTopKSymbol: () => api.samplerInitGrammarTopK!(nullptr, 1),
        _grammarTopKPSymbol: () =>
            api.samplerInitGrammarTopKP!(nullptr, 1, 1.0, 0.0, 1),
        _grammarLazyTopKPSymbol: () =>
            api.samplerInitGrammarLazyTopKP!(nullptr, 1, 1.0, 0.0, 1),
        _drySymbol: () => api.samplerInitDry!(nullptr, 0, 0, 0, 0, nullptr, 0),
        _gpuDeviceLostSymbol: () => expect(api.gpuDeviceLost!(), isTrue),
        _eogSymbol: () => api.modelEogTokens!(nullptr, nullptr, nullptr, 0),
        'llama_dart_tokenize': () =>
            api.tokenize(nullptr, nullptr, 0, nullptr, 0, false, false),
        'llama_dart_token_to_piece': () =>
            api.tokenToPiece(nullptr, 0, nullptr, 0, 0, false),
        'llama_dart_memory_clear': () => api.memoryClear(nullptr, false),
        'llama_dart_mtmd_bitmap_init_from_audio': () =>
            api.mtmdBitmapInitFromAudio(0, nullptr),
        'llama_dart_mtmd_bitmap_init_from_buf': () =>
            api.mtmdBitmapInitFromBuf(nullptr, nullptr, 0),
        'llama_dart_mtmd_bitmap_init_from_file': () =>
            api.mtmdBitmapInitFromFile(nullptr, nullptr),
        'llama_dart_ggml_backend_dev_init': () =>
            api.ggmlBackendDevInit(nullptr, nullptr),
        'llama_dart_ggml_backend_dev_memory': () =>
            api.ggmlBackendDevMemory(nullptr, nullptr, nullptr),
        'llama_dart_ggml_backend_dev_get_props': () =>
            api.ggmlBackendDevGetProps(nullptr, nullptr),
        'llama_dart_ggml_backend_alloc_ctx_tensors': () =>
            api.ggmlBackendAllocCtxTensors(nullptr, nullptr),
        'llama_dart_ggml_backend_tensor_set': () =>
            api.ggmlBackendTensorSet(nullptr, nullptr, 0, 0),
        'llama_dart_ggml_backend_tensor_get': () =>
            api.ggmlBackendTensorGet(nullptr, nullptr, 0, 0),
        'llama_dart_ggml_backend_sched_alloc_graph': () =>
            api.ggmlBackendSchedAllocGraph(nullptr, nullptr),
        'llama_dart_ggml_backend_sched_synchronize': () =>
            api.ggmlBackendSchedSynchronize(nullptr),
      };
      expect(members.keys, unorderedEquals(_allSymbols));
      for (final MapEntry(key: name, value: call) in members.entries) {
        exports.called.clear();
        call();
        expect(exports.called, [name]);
      }
    });

    test('reads no exception from a null last error', () {
      final exports = _RecordingExports();
      addTearDown(exports.close);
      final api = NativeBarrierApi.tryResolve(
        isWindows: false,
        symbol: exports.symbol,
      )!;

      expect(api.caughtException(), isNull);
    });
  });

  // Runs the real llama.cpp runtime on the CPU.
  group('the pinned runtime', () {
    late Directory dir;
    late Pointer<llama_model> model;
    late LlamaCppObjectCalls calls;
    late NativeBarrierApi barrier;

    setUpAll(() => LlamaCppService().initializeBackend());

    setUp(() {
      dir = Directory.systemTemp.createTempSync('llamadart_barrier_');
      final path = writeSyntheticLlamaGguf(
        '${dir.path}/model.gguf',
      ).path.toNativeUtf8();
      calls = LlamaCppObjectCalls.resolve(isWindows: Platform.isWindows);
      barrier = calls.failures.barrier!;
      try {
        model = calls.loadModel(
          path.cast(),
          llama_model_default_params()..n_gpu_layers = 0,
        );
      } finally {
        malloc.free(path);
      }
      expect(model, isNot(nullptr));
    });

    tearDown(() {
      calls.freeModel(model);
      dir.deleteSync(recursive: true);
    });

    test('the pinned runtime exposes a clear Vulkan device-loss latch', () {
      expect(barrier.gpuDeviceLost, isNotNull);
      expect(barrier.gpuDeviceLost!(), isFalse);
    });

    test('records the message of an exception llama.cpp throws, for the '
        'next call to clear', () {
      final vocab = llama_model_get_vocab(model);
      final buffer = malloc<Char>(64);
      addTearDown(() => malloc.free(buffer));
      final known = _tokenOf(calls, vocab, 'a');
      expect(
        barrier.tokenToPiece(vocab, known, buffer, 64, 0, false),
        greaterThan(0),
      );
      expect(barrier.caughtException(), isNull);

      // llama.cpp throws std::out_of_range for a token outside the
      // vocabulary; without the barrier that ends the process.
      expect(
        barrier.tokenToPiece(vocab, LLAMA_TOKEN_NULL, buffer, 64, 0, false),
        _statusException,
      );
      expect(barrier.caughtException(), isNotEmpty);
      barrier.clearLastError();
      expect(barrier.caughtException(), isNull);

      // On Windows the vocabulary of a failed call is not used again.
      if (Platform.isWindows) return;
      barrier.tokenToPiece(vocab, LLAMA_TOKEN_NULL, buffer, 64, 0, false);
      expect(barrier.caughtException(), isNotEmpty);
      expect(
        barrier.tokenToPiece(vocab, known, buffer, 64, 0, false),
        greaterThan(0),
      );
      expect(barrier.caughtException(), isNull);
    });

    test('a token outside the vocabulary is a typed error that leaves the '
        'model usable', () {
      final vocab = llama_model_get_vocab(model);
      final buffer = malloc<Char>(64);
      addTearDown(() => malloc.free(buffer));

      expect(
        () => calls.tokenToPiece(vocab, LLAMA_TOKEN_NULL, buffer, 64, 0, false),
        throwsA(
          isA<LlamaInferenceException>()
              .having(
                (e) => e.message,
                'message',
                'llama.cpp raised an exception in llama_token_to_piece.',
              )
              .having((e) => e.details, 'details', isA<String>()),
        ),
      );
      if (Platform.isWindows) {
        expect(
          () => calls.failures.ensureUsable(vocab, 'This model'),
          throwsA(isA<LlamaStateException>()),
        );
        return;
      }
      calls.failures.ensureUsable(vocab, 'This model');
      expect(
        calls.tokenToPiece(
          vocab,
          _tokenOf(calls, vocab, 'a'),
          buffer,
          64,
          0,
          false,
        ),
        greaterThan(0),
      );
    });

    test('a trigger pattern that is not a regular expression is a typed '
        'error', () {
      final vocab = llama_model_get_vocab(model);
      final grammar = 'root ::= "a"'.toNativeUtf8();
      final root = 'root'.toNativeUtf8();
      final pattern = '('.toNativeUtf8();
      final patterns = malloc<Pointer<Char>>()..value = pattern.cast();
      addTearDown(() {
        malloc.free(grammar);
        malloc.free(root);
        malloc.free(pattern);
        malloc.free(patterns);
      });

      expect(
        () => calls.samplerInitGrammarLazyPatterns(
          vocab,
          grammar.cast(),
          root.cast(),
          patterns,
          1,
          nullptr,
          0,
        ),
        throwsA(
          isA<LlamaInferenceException>().having(
            (e) => e.message,
            'message',
            'llama.cpp raised an exception in '
                'llama_sampler_init_grammar_lazy_patterns.',
          ),
        ),
      );
    });

    test('DRY setup goes through the wrapper and builds a sampler', () {
      expect(barrier.samplerInitDry, isNotNull);
      final vocab = llama_model_get_vocab(model);
      final breaker = 'a'.toNativeUtf8();
      final breakers = malloc<Pointer<Char>>()..value = breaker.cast();
      addTearDown(() {
        malloc.free(breaker);
        malloc.free(breakers);
      });

      final sampler = calls.samplerInitDry(
        vocab,
        0.8,
        1.75,
        2,
        64,
        breakers,
        1,
      );

      expect(sampler, isNot(nullptr));
      llama_sampler_free(sampler);
    });

    test('a grammar that rejects an accepted token is a typed error', () {
      final vocab = llama_model_get_vocab(model);
      final grammar = 'root ::= "a"'.toNativeUtf8();
      final root = 'root'.toNativeUtf8();
      addTearDown(() {
        malloc.free(grammar);
        malloc.free(root);
      });
      final sampler = llama_sampler_init_grammar(
        vocab,
        grammar.cast(),
        root.cast(),
      );
      expect(sampler, isNot(nullptr));
      addTearDown(() => llama_sampler_free(sampler));
      final rejected = _tokenOf(calls, vocab, 'b');

      expect(
        () => calls.samplerAccept(sampler, rejected),
        throwsA(
          isA<LlamaInferenceException>()
              .having(
                (e) => e.message,
                'message',
                'llama.cpp raised an exception in llama_sampler_accept.',
              )
              .having(
                (e) => e.details,
                'details',
                contains('Unexpected empty grammar stack'),
              ),
        ),
      );
    });

    test('grammar top-k-p wrapper is resolved and turns invalid arguments '
        'into a typed error', () {
      expect(barrier.samplerInitGrammarTopKP, isNotNull);
      expect(calls.samplerInitGrammarTopKP, isNotNull);
      expect(
        () => calls.samplerInitGrammarTopKP!(nullptr, 1, 1.0, 0.0, 1),
        throwsA(
          isA<LlamaInferenceException>()
              .having(
                (e) => e.message,
                'message',
                'llama.cpp raised an exception in '
                    'llama_dart_sampler_init_grammar_top_k_p.',
              )
              .having((e) => e.details, 'details', isNotEmpty),
        ),
      );
    });
  });

  group('NativeCallFailures', () {
    late FakeNativeBarrier fake;

    setUp(() => fake = FakeNativeBarrier());
    tearDown(() => fake.dispose());

    final context = Pointer<Void>.fromAddress(0x10);
    final model = Pointer<Void>.fromAddress(0x20);

    test('reports nothing without a barrier', () {
      final failures = NativeCallFailures(null, isWindows: true);

      failures.throwIfCaught(
        'llama_decode',
        LlamaInferenceException.new,
        freeOnly: [context],
        windowsFreeOnly: [model],
      );
      failures.ensureUsable(context, 'This context');
      failures.ensureUsable(model, 'This model');
    });

    test('reports nothing when the barrier caught nothing', () {
      final failures = NativeCallFailures(fake.api, isWindows: false);

      failures.throwIfCaught(
        'llama_decode',
        LlamaInferenceException.new,
        freeOnly: [context],
      );
      failures.ensureUsable(context, 'This context');
    });

    test('throws the typed error with the exception message as its '
        'details', () {
      final failures = NativeCallFailures(fake.api, isWindows: false);
      fake.catchException('Unexpected empty grammar stack');

      expect(
        () => failures.throwIfCaught('llama_decode', LlamaStateException.new),
        throwsA(
          isA<LlamaStateException>()
              .having(
                (e) => e.message,
                'message',
                'llama.cpp raised an exception in llama_decode.',
              )
              .having(
                (e) => e.details,
                'details',
                'Unexpected empty grammar stack',
              ),
        ),
      );
    });

    test('a GPU failure with no diagnostic can use the exported loss flag', () {
      final pinned = FakeNativeBarrier(hasGpuDeviceLost: true);
      addTearDown(pinned.dispose);
      final failures = NativeCallFailures(pinned.api, isWindows: false);

      void project() => failures.throwIfCaught(
        'mtmd_encode_chunk',
        LlamaInferenceException.new,
        freeOnly: [context],
        checkGpuDeviceLoss: true,
      );

      project();
      pinned.gpuDeviceLost = true;
      expect(
        project,
        throwsA(
          isA<LlamaGpuDeviceLostException>()
              .having((e) => e.details, 'details', isNull)
              .having(
                (e) => e.message,
                'message',
                allOf(
                  contains('Restart the app process'),
                  contains('CPU models still work'),
                  contains('Existing models can be disposed safely'),
                ),
              ),
        ),
      );
      expect(
        () => failures.ensureUsable(context, 'This projector'),
        throwsA(isA<LlamaStateException>()),
      );

      failures.forget(context);
      pinned.catchException('GPU allocation failed');
      expect(
        project,
        throwsA(
          isA<LlamaInferenceException>().having(
            (e) => e.details,
            'details',
            'GPU allocation failed',
          ),
        ),
      );
    });

    test('reports a Vulkan allocation failure as an inference error', () {
      const message =
          'ggml_vulkan: Device memory allocation of size 4096 failed.';
      final failures = NativeCallFailures(fake.api, isWindows: false);
      fake.catchException(message);

      expect(
        () =>
            failures.throwIfCaught('llama_decode', LlamaInferenceException.new),
        throwsA(
          isA<LlamaInferenceException>().having(
            (e) => e.details,
            'details',
            message,
          ),
        ),
      );
    });

    for (final message in [
      'vk::Queue::submit: ErrorDeviceLost',
      'ggml_vulkan: device lost on Vulkan0',
      'ggml_vulkan: llamadart: device lost while synchronizing',
      'ggml_vulkan: llamadart: device lost while waiting for an event',
      'ggml_vulkan: llamadart: device lost during a buffer copy',
    ]) {
      test('reports $message without a device-loss export', () {
        final failures = NativeCallFailures(fake.api, isWindows: true);
        fake.catchException(message);

        expect(
          () => failures.throwIfCaught(
            'llama_decode',
            LlamaInferenceException.new,
            freeOnly: [context],
            windowsFreeOnly: [model],
          ),
          throwsA(
            isA<LlamaGpuDeviceLostException>()
                .having((e) => e.details, 'details', message)
                .having(
                  (e) => e.message,
                  'message',
                  allOf(
                    contains('Restart the app process'),
                    contains('CPU models still work'),
                    contains('can end the process'),
                    contains('v1.2.0-7'),
                  ),
                ),
          ),
        );
        for (final object in [context, model]) {
          expect(
            () => failures.ensureUsable(object, 'This object'),
            throwsA(isA<LlamaStateException>()),
          );
        }
      });
    }

    for (final isWindows in [false, true]) {
      test('leaves the objects of a failed call free-only '
          '(Windows rule: $isWindows)', () {
        final failures = NativeCallFailures(fake.api, isWindows: isWindows);
        fake.catchException();

        expect(
          () => failures.throwIfCaught(
            'llama_decode',
            LlamaInferenceException.new,
            freeOnly: [context, nullptr],
            windowsFreeOnly: [model],
          ),
          throwsA(isA<LlamaInferenceException>()),
        );

        expect(
          () => failures.ensureUsable(context, 'This context'),
          throwsA(
            isA<LlamaStateException>().having(
              (e) => e.message,
              'message',
              'This context is unusable after a llama.cpp exception in '
                  'llama_decode. Unload the model and load it again.',
            ),
          ),
        );
        failures.ensureUsable(nullptr, 'Nothing');
        if (isWindows) {
          expect(
            () => failures.ensureUsable(model, 'This model'),
            throwsA(isA<LlamaStateException>()),
          );
        } else {
          failures.ensureUsable(model, 'This model');
        }

        // A freed address can come back as a new object.
        failures.forget(context);
        failures.ensureUsable(context, 'This context');
      });
    }
  });
}

/// The token of the one-byte [text] in [vocab].
int _tokenOf(
  LlamaCppObjectCalls calls,
  Pointer<llama_vocab> vocab,
  String text,
) {
  final native = text.toNativeUtf8();
  final tokens = malloc<Int32>(4);
  try {
    final count = calls.tokenize(
      vocab,
      native.cast(),
      native.length,
      tokens,
      4,
      false,
      false,
    );
    expect(count, greaterThan(0));
    return tokens[count - 1];
  } finally {
    malloc.free(native);
    malloc.free(tokens);
  }
}

/// Stands in for a runtime's exports: one native function per name, each of
/// which records its name in [called] and returns zero.
final class _RecordingExports {
  _RecordingExports({this.hasEogTokens = true});

  final bool hasEogTokens;
  final List<String> called = <String>[];

  late final Map<String, NativeCallable<Function>> _functions = {
    _gpuDeviceLostSymbol: NativeCallable<Bool Function()>.isolateLocal(
      () => _record(_gpuDeviceLostSymbol, true),
      exceptionalReturn: false,
    ),
    'llama_dart_last_error':
        NativeCallable<Pointer<Char> Function()>.isolateLocal(
          () => _record('llama_dart_last_error', nullptr.cast<Char>()),
        ),
    'llama_dart_clear_last_error': NativeCallable<Void Function()>.isolateLocal(
      () => _record('llama_dart_clear_last_error', null),
    ),
    'llama_dart_sampler_accept':
        NativeCallable<
          Bool Function(Pointer<llama_sampler>, Int32)
        >.isolateLocal(
          (Pointer<llama_sampler> _, int _) =>
              _record('llama_dart_sampler_accept', false),
          exceptionalReturn: false,
        ),
    'llama_dart_sampler_init_grammar_lazy_patterns':
        NativeCallable<
          Pointer<llama_sampler> Function(
            Pointer<llama_vocab>,
            Pointer<Char>,
            Pointer<Char>,
            Pointer<Pointer<Char>>,
            Size,
            Pointer<Int32>,
            Size,
          )
        >.isolateLocal(
          (
            Pointer<llama_vocab> _,
            Pointer<Char> _,
            Pointer<Char> _,
            Pointer<Pointer<Char>> _,
            int _,
            Pointer<Int32> _,
            int _,
          ) => _record(
            'llama_dart_sampler_init_grammar_lazy_patterns',
            nullptr.cast<llama_sampler>(),
          ),
        ),
    _grammarTopKSymbol:
        NativeCallable<
          Pointer<llama_sampler> Function(Pointer<llama_sampler>, Int32)
        >.isolateLocal(
          (Pointer<llama_sampler> _, int _) =>
              _record(_grammarTopKSymbol, nullptr.cast<llama_sampler>()),
        ),
    for (final symbol in [_grammarTopKPSymbol, _grammarLazyTopKPSymbol])
      symbol:
          NativeCallable<
            Pointer<llama_sampler> Function(
              Pointer<llama_sampler>,
              Int32,
              Float,
              Float,
              Size,
            )
          >.isolateLocal(
            (Pointer<llama_sampler> _, int _, double _, double _, int _) =>
                _record(symbol, nullptr.cast<llama_sampler>()),
          ),
    'llama_dart_sampler_init_dry':
        NativeCallable<
          Pointer<llama_sampler> Function(
            Pointer<llama_vocab>,
            Float,
            Float,
            Int32,
            Int32,
            Pointer<Pointer<Char>>,
            Size,
          )
        >.isolateLocal(
          (
            Pointer<llama_vocab> _,
            double _,
            double _,
            int _,
            int _,
            Pointer<Pointer<Char>> _,
            int _,
          ) => _record(
            'llama_dart_sampler_init_dry',
            nullptr.cast<llama_sampler>(),
          ),
        ),
    if (hasEogTokens)
      _eogSymbol:
          NativeCallable<
            Int32 Function(
              Pointer<llama_model>,
              Pointer<Int32>,
              Pointer<llama_token>,
              Int32,
            )
          >.isolateLocal(
            (
              Pointer<llama_model> _,
              Pointer<Int32> _,
              Pointer<llama_token> _,
              int _,
            ) => _record(_eogSymbol, -1),
            exceptionalReturn: -1,
          ),
    'llama_dart_tokenize':
        NativeCallable<
          Int32 Function(
            Pointer<llama_vocab>,
            Pointer<Char>,
            Int32,
            Pointer<Int32>,
            Int32,
            Bool,
            Bool,
          )
        >.isolateLocal(
          (
            Pointer<llama_vocab> _,
            Pointer<Char> _,
            int _,
            Pointer<Int32> _,
            int _,
            bool _,
            bool _,
          ) => _record('llama_dart_tokenize', 0),
          exceptionalReturn: 0,
        ),
    'llama_dart_token_to_piece':
        NativeCallable<
          Int32 Function(
            Pointer<llama_vocab>,
            Int32,
            Pointer<Char>,
            Int32,
            Int32,
            Bool,
          )
        >.isolateLocal(
          (
            Pointer<llama_vocab> _,
            int _,
            Pointer<Char> _,
            int _,
            int _,
            bool _,
          ) => _record('llama_dart_token_to_piece', 0),
          exceptionalReturn: 0,
        ),
    'llama_dart_memory_clear':
        NativeCallable<Bool Function(llama_memory_t, Bool)>.isolateLocal(
          (llama_memory_t _, bool _) =>
              _record('llama_dart_memory_clear', false),
          exceptionalReturn: false,
        ),
    'llama_dart_mtmd_bitmap_init_from_audio':
        NativeCallable<
          Pointer<mtmd_bitmap> Function(Size, Pointer<Float>)
        >.isolateLocal(
          (int _, Pointer<Float> _) => _record(
            'llama_dart_mtmd_bitmap_init_from_audio',
            nullptr.cast<mtmd_bitmap>(),
          ),
        ),
    'llama_dart_mtmd_bitmap_init_from_buf':
        NativeCallable<
          Pointer<mtmd_bitmap> Function(
            Pointer<mtmd_context>,
            Pointer<UnsignedChar>,
            Size,
          )
        >.isolateLocal(
          (Pointer<mtmd_context> _, Pointer<UnsignedChar> _, int _) => _record(
            'llama_dart_mtmd_bitmap_init_from_buf',
            nullptr.cast<mtmd_bitmap>(),
          ),
        ),
    'llama_dart_mtmd_bitmap_init_from_file':
        NativeCallable<
          Pointer<mtmd_bitmap> Function(Pointer<mtmd_context>, Pointer<Char>)
        >.isolateLocal(
          (Pointer<mtmd_context> _, Pointer<Char> _) => _record(
            'llama_dart_mtmd_bitmap_init_from_file',
            nullptr.cast<mtmd_bitmap>(),
          ),
        ),
    'llama_dart_ggml_backend_dev_init':
        NativeCallable<
          ggml_backend_t Function(ggml_backend_dev_t, Pointer<Char>)
        >.isolateLocal(
          (ggml_backend_dev_t _, Pointer<Char> _) => _record(
            'llama_dart_ggml_backend_dev_init',
            nullptr.cast<ggml_backend>(),
          ),
        ),
    'llama_dart_ggml_backend_dev_memory':
        NativeCallable<
          Bool Function(ggml_backend_dev_t, Pointer<Size>, Pointer<Size>)
        >.isolateLocal(
          (ggml_backend_dev_t _, Pointer<Size> _, Pointer<Size> _) =>
              _record('llama_dart_ggml_backend_dev_memory', false),
          exceptionalReturn: false,
        ),
    'llama_dart_ggml_backend_dev_get_props':
        NativeCallable<
          Bool Function(ggml_backend_dev_t, Pointer<ggml_backend_dev_props>)
        >.isolateLocal(
          (ggml_backend_dev_t _, Pointer<ggml_backend_dev_props> _) =>
              _record('llama_dart_ggml_backend_dev_get_props', false),
          exceptionalReturn: false,
        ),
    'llama_dart_ggml_backend_alloc_ctx_tensors':
        NativeCallable<
          ggml_backend_buffer_t Function(Pointer<ggml_context>, ggml_backend_t)
        >.isolateLocal(
          (Pointer<ggml_context> _, ggml_backend_t _) => _record(
            'llama_dart_ggml_backend_alloc_ctx_tensors',
            nullptr.cast<ggml_backend_buffer>(),
          ),
        ),
    for (final name in [
      'llama_dart_ggml_backend_tensor_set',
      'llama_dart_ggml_backend_tensor_get',
    ])
      name:
          NativeCallable<
            Bool Function(Pointer<ggml_tensor>, Pointer<Void>, Size, Size)
          >.isolateLocal(
            (Pointer<ggml_tensor> _, Pointer<Void> _, int _, int _) =>
                _record(name, false),
            exceptionalReturn: false,
          ),
    'llama_dart_ggml_backend_sched_alloc_graph':
        NativeCallable<
          Bool Function(ggml_backend_sched_t, Pointer<ggml_cgraph>)
        >.isolateLocal(
          (ggml_backend_sched_t _, Pointer<ggml_cgraph> _) =>
              _record('llama_dart_ggml_backend_sched_alloc_graph', false),
          exceptionalReturn: false,
        ),
    'llama_dart_ggml_backend_sched_synchronize':
        NativeCallable<Bool Function(ggml_backend_sched_t)>.isolateLocal(
          (ggml_backend_sched_t _) =>
              _record('llama_dart_ggml_backend_sched_synchronize', false),
          exceptionalReturn: false,
        ),
  };

  T _record<T>(String name, T result) {
    called.add(name);
    return result;
  }

  /// The address of the function exported as [name].
  Pointer<NativeType> symbol(String name) {
    final function = _functions[name];
    if (function == null) throw ArgumentError.value(name, 'name');
    return function.nativeFunction;
  }

  void close() {
    for (final function in _functions.values) {
      function.close();
    }
  }
}
