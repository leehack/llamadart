import 'dart:ffi';
import 'dart:mirrors';

import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/llama_cpp_service.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/inference/generation_params.dart';

void main(List<String> arguments) {
  final [mode, expected, libraryPath] = arguments;
  final library = DynamicLibrary.open(libraryPath);
  final contextSize = library.lookupFunction<Int32 Function(), int Function()>(
    'fixture_context_params_size',
  );
  final batchSize = library.lookupFunction<Int32 Function(), int Function()>(
    'fixture_batch_size',
  );
  final calls = library
      .lookupFunction<Int32 Function(Int32), int Function(int)>(
        'fixture_call_count',
      );
  if (contextSize() != sizeOf<llama_context_params>() ||
      batchSize() != sizeOf<llama_batch>()) {
    throw StateError('Fixture ABI size mismatch');
  }
  final owner = reflectClass(LlamaCppService).owner as LibraryMirror;
  final apiType =
      owner.declarations[MirrorSystem.getSymbol('_SpeculativeApi', owner)]
          as ClassMirror;
  final service = LlamaCppService(isWindows: mode == 'windows');
  final Object? api;
  if (mode == 'dynamic') {
    api = apiType.invoke(const Symbol('tryLoad'), [library]).reflectee;
    if (expected == 'missing') {
      if (api != null) throw StateError('Incomplete dynamic API was accepted');
      var opened = false;
      try {
        reflect(LlamaCppService(isWindows: false)).invoke(
          MirrorSystem.getSymbol('_resolveSpeculativeApi', owner),
          [],
          {
            #candidates: [libraryPath],
            #open: (String candidate) {
              opened = true;
              return library;
            },
          },
        );
        throw StateError('Incomplete dynamic API was accepted by the service');
      } on LlamaUnsupportedException catch (error) {
        if (!opened ||
            !error.message.contains('package-pinned native runtime')) {
          rethrow;
        }
      }
      return;
    }
    if (api == null) throw StateError('Complete dynamic API was rejected');
    reflect(api).invoke(const Symbol('probe'), []);
  } else {
    try {
      api = reflect(service).invoke(
        MirrorSystem.getSymbol('_resolveSpeculativeApi', owner),
        [],
        {#candidates: <String>[]},
      ).reflectee;
      if (expected == 'missing') {
        throw StateError('Incomplete $mode API was accepted');
      }
    } on LlamaUnsupportedException catch (error) {
      if (expected != 'missing' ||
          !error.message.contains('missing llama_dart_speculative_*') ||
          !error.message.contains('package-pinned native runtime')) {
        rethrow;
      }
      return;
    }
  }
  if (calls(8) != 0 || calls(9) != 0) {
    throw StateError('Legacy embedding queries were consumed');
  }
  for (var index = 0; index < 8; index++) {
    if (calls(index) != 1) {
      throw StateError('$mode did not safely probe required call $index');
    }
  }

  final config = reflect(service)
      .invoke(
        MirrorSystem.getSymbol('_resolveLlamaCppSpeculativeConfig', owner),
        [
          const GenerationParams(
            speculativeDecodingConfig: SpeculativeDecodingConfig.ngramSimple(),
          ),
        ],
        {#hasMediaParts: false},
      )
      .reflectee;
  final contextDefaults = library
      .lookupFunction<
        llama_context_params Function(),
        llama_context_params Function()
      >('llama_context_default_params');
  reflect(api).invoke(#initSession, [], {
    #targetModel: nullptr.cast<llama_model>(),
    #draftModel: null,
    #targetContext: nullptr.cast<llama_context>(),
    #contextParams: contextDefaults(),
    #config: config,
    #logitBias: {7: 1000.0, 3: double.negativeInfinity},
    #suppressedTokens: [5, 8],
    #vocabSize: 8,
    #ignoreEos: true,
  });

  if (expected != 'ext') {
    if (calls(10) != 1 || calls(11) != 0 || calls(12) != 0) {
      throw StateError('$mode did not initialize through the legacy export');
    }
    return;
  }
  if (calls(10) != 0 || calls(11) != 1 || calls(12) != 1) {
    throw StateError('$mode did not probe and initialize through init_ext');
  }
  final biasCount = library.lookupFunction<Int32 Function(), int Function()>(
    'fixture_bias_count',
  );
  final ignoreEos = library.lookupFunction<Bool Function(), bool Function()>(
    'fixture_ignore_eos',
  );
  final biasToken = library
      .lookupFunction<Int32 Function(Int32), int Function(int)>(
        'fixture_bias_token',
      );
  final biasValue = library
      .lookupFunction<Float Function(Int32), double Function(int)>(
        'fixture_bias_value',
      );
  if (biasCount() != 3 || !ignoreEos()) {
    throw StateError('$mode passed the wrong bias count or ignore_eos');
  }
  final expectedBiases = [
    (7, 1000.0),
    (3, double.negativeInfinity),
    (5, double.negativeInfinity),
  ];
  for (final (index, bias) in expectedBiases.indexed) {
    if ((biasToken(index), biasValue(index)) != bias) {
      throw StateError('$mode passed the wrong bias at index $index');
    }
  }
}
