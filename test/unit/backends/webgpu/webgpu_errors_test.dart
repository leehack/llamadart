@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/webgpu/webgpu_errors.dart';
import 'package:test/test.dart';

void main() {
  test('a sampler capability refusal after the load probe stays typed', () {
    const prefix = 'The loaded WebGPU core does not support';
    final error = JSObject()
      ..['name'] = 'Error'.toJS
      ..['message'] =
          '$prefix CompletionOptions.dynatempRange or CompletionOptions.logitBias.'
              .toJS;
    expect(
      webGpuBridgeRequestError(error),
      isA<LlamaUnsupportedException>().having(
        (e) => e.message,
        'message',
        allOf(
          contains('dynatempRange'),
          contains('logitBias'),
          contains('v0.1.104+'),
        ),
      ),
    );
    error['message'] = '$prefix CompletionOptions.unknownSampler.'.toJS;
    expect(webGpuBridgeRequestError(error), isNull);
  });

  group('JS-backed staging errors', () {
    const url = 'https://alice:private@example.com/model.gguf?signature=signed';

    for (final (code, guidance) in [
      ('MODEL_STAGING_UNSUPPORTED', 'v0.1.92+'),
      ('MODEL_TENSOR_SIZE_LIMIT_EXCEEDED', 'preferMemory64: true'),
    ]) {
      test('$code maps to unsupported with guidance', () {
        final error = JSObject()
          ..['name'] = 'ModelStagingError'.toJS
          ..['code'] = code.toJS
          ..['message'] = 'Failed to open $url'.toJS;
        expect(
          webGpuModelStagingError(error, sourceUrls: [url]),
          isA<LlamaUnsupportedException>()
              .having((e) => e.message, 'code', contains(code))
              .having((e) => e.message, 'guidance', contains(guidance)),
        );
      });
    }

    test(
      'describes individual and combined tensor sizes at the wasm32 limit',
      () {
        final error = JSObject()
          ..['name'] = 'ModelStagingError'.toJS
          ..['code'] = 'MODEL_TENSOR_SIZE_LIMIT_EXCEEDED'.toJS;
        expect(
          webGpuModelStagingError(error),
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'wasm32 limit',
            contains('individually or in total, exceed the wasm32 4 GiB limit'),
          ),
        );
      },
    );

    test('recognizes the legacy name with a bridge transfer-length message', () {
      for (final message in [
        'Model response did not match its declared decoded size.',
        'Model response ended before its declared byte length.',
        'Model response exceeded its declared byte length.',
        'Model response reported conflicting Content-Range and X-Linked-Size totals.',
        'Model response staged 16 bytes, expected 32.',
        'Model response staged 16 bytes, expected at least 32.',
      ]) {
        final error = JSObject()
          ..['name'] = 'ModelTransferLengthError'.toJS
          ..['message'] = message.toJS;
        expect(
          webGpuModelStagingError(error),
          isA<LlamaModelException>()
              .having(
                (e) => e.message,
                'code',
                contains('MODEL_TRANSFER_LENGTH_ERROR'),
              )
              .having((e) => e.details, 'detail', message),
        );
        error['code'] = 'OTHER'.toJS;
        expect(webGpuModelStagingError(error), isNull);
        error.delete('code'.toJS);
        error['name'] = 'Error'.toJS;
        expect(webGpuModelStagingError(error), isNull);
      }
    });

    for (final (name, code, expectedCode) in [
      (
        'ModelStagingError',
        'MODEL_STAGING_ALLOCATION_FAILED',
        'MODEL_STAGING_ALLOCATION_FAILED',
      ),
      (
        'ModelStagingError',
        'MODEL_STAGING_MOUNT_FAILED',
        'MODEL_STAGING_MOUNT_FAILED',
      ),
      (
        'ModelTransferLengthError',
        'MODEL_TRANSFER_LENGTH_ERROR',
        'MODEL_TRANSFER_LENGTH_ERROR',
      ),
    ]) {
      test('$name ($code) maps to a redacted model error', () {
        final error = JSObject()
          ..['name'] = name.toJS
          ..['code'] = code.toJS
          ..['message'] =
              'Failed to open $url (signed) at /jsmodels-7/hidden.gguf'.toJS;
        expect(
          webGpuModelStagingError(error, sourceUrls: [url]),
          isA<LlamaModelException>()
              .having((e) => e.message, 'code', contains(expectedCode))
              .having(
                (e) => e.details,
                'detail',
                allOf(
                  contains('Failed to open <path>'),
                  isNot(contains('example.com')),
                  isNot(contains('hidden.gguf')),
                  isNot(contains('alice')),
                  isNot(contains('private')),
                  isNot(contains('signed')),
                ),
              ),
        );
      });
    }

    test('does not classify unrelated error types or message text', () {
      for (final (name, code) in [
        ('Error', 'OTHER'),
        ('ModelTransferLengthError', 'OTHER'),
        ('Error', 'MODEL_TRANSFER_LENGTH_ERROR'),
        ('Error', 'MODEL_STAGING_UNSUPPORTED'),
      ]) {
        final error = JSObject()
          ..['name'] = name.toJS
          ..['code'] = code.toJS
          ..['message'] = 'ModelStagingError MODEL_STAGING_UNSUPPORTED'.toJS;
        expect(webGpuModelStagingError(error), isNull);
      }
      expect(
        webGpuModelStagingError(StateError('ModelTransferLengthError')),
        isNull,
      );
      final error = JSObject()
        ..['name'] = 'ModelTransferLengthError'.toJS
        ..['message'] = 'Model response could not be downloaded.'.toJS;
      expect(webGpuModelStagingError(error), isNull);
    });
  });

  test('grammar failures preserve the typed category without loose matching', () {
    for (final (message, matcher) in <(String, Matcher)>[
      (
        'The loaded WebGPU core does not support CompletionOptions.penaltyPromptTokensWithGrammar.',
        isA<LlamaUnsupportedException>(),
      ),
      (
        'The loaded WebGPU core does not support CompletionOptions.thinkingBudget.',
        isA<LlamaUnsupportedException>(),
      ),
      (
        'The loaded WebGPU core does not support CompletionOptions.thinkingBudget.pauseGrammar.',
        isA<LlamaUnsupportedException>(),
      ),
      (
        'The loaded WebGPU core does not support CompletionOptions.grammarLazy.',
        isA<LlamaUnsupportedException>(),
      ),
      (
        'The loaded WebGPU core does not support CompletionOptions.grammarRoot.',
        isA<LlamaUnsupportedException>(),
      ),
      (
        'The loaded WebGPU core does not support CompletionOptions.grammarLazy or CompletionOptions.grammarRoot.',
        isA<LlamaUnsupportedException>(),
      ),
      (
        'The loaded WebGPU core does not support CompletionOptions.minP or CompletionOptions.grammarLazy or CompletionOptions.grammarRoot.',
        isA<LlamaUnsupportedException>(),
      ),
      (
        'Failed to start generation: Failed to initialize sampler chain (invalid grammar)',
        isA<LlamaInferenceException>(),
      ),
      (
        'Generation step failed: The lazy grammar rejected the text that triggered it',
        isA<LlamaInferenceException>(),
      ),
    ]) {
      final error = JSObject()
        ..setProperty('name'.toJS, 'Error'.toJS)
        ..setProperty('message'.toJS, message.toJS);
      expect(webGpuBridgeRequestError(error), matcher);
      error.setProperty('message'.toJS, 'Network failed: $message'.toJS);
      expect(webGpuBridgeRequestError(error), isNull);
    }
  });

  test('does not classify unsupported-option messages with trailing text', () {
    const message =
        'The loaded WebGPU core does not support '
        'CompletionOptions.thinkingBudget.';
    for (final suffix in [' Retry later.', ' or something else.', '\n']) {
      final error = JSObject()
        ..setProperty('name'.toJS, 'Error'.toJS)
        ..setProperty('message'.toJS, '$message$suffix'.toJS);
      expect(
        webGpuBridgeRequestError(error),
        isNull,
        reason: 'suffix: $suffix',
      );
    }
  });

  test('preserves typed unsupported errors', () {
    final error = LlamaUnsupportedException('unsupported model');
    expect(webGpuBridgeRequestError(error), same(error));
  });

  test('leaves unknown codes, names and non-JS errors to the operation', () {
    for (final error in <Object>[
      StateError('invalid argument'),
      'TypeError: invalid argument',
      JSObject()..setProperty('code'.toJS, 'INVALID_EMBEDDING_INPUT'.toJS),
      JSObject()..setProperty('name'.toJS, 42.toJS),
    ]) {
      expect(webGpuBridgeRequestError(error), isNull);
    }
  });

  test('does not infer arguments from JS runtime names or unknown options', () {
    for (final name in ['RangeError', 'TypeError', 'Error']) {
      for (final message in [
        'Failed to fetch',
        'Maximum call stack size exceeded',
        'Array buffer allocation failed',
        "Cannot read properties of null (reading 'ccall')",
        'CompletionOptions.futureOption must be a finite number; got NaN.',
        'CompletionOptions.speculativeDecoding.futureOption must be an integer from 0 to 1;',
        'LoRA adapter runtime failed',
        'Next-token candidates allocation failed',
      ]) {
        final error = JSObject()
          ..setProperty('name'.toJS, name.toJS)
          ..setProperty('message'.toJS, message.toJS);
        expect(
          webGpuBridgeRequestError(error),
          isNull,
          reason: '$name: $message',
        );
      }
    }
  });

  test('redacts argument diagnostics', () {
    final error = JSObject()
      ..setProperty('name'.toJS, 'RangeError'.toJS)
      ..setProperty(
        'message'.toJS,
        'CompletionOptions.minP must be a finite number; got https://example.com/model?token=secret'
            .toJS,
      );
    expect(webGpuBridgeRequestError(error)!.message, isNot(contains('secret')));
  });

  test('redacts secrets echoed separately from the source URL', () {
    const source = 'private-adapter.gguf?token=source-secret';
    final error = JSObject()
      ..setProperty('name'.toJS, 'TypeError'.toJS)
      ..setProperty(
        'message'.toJS,
        'LoRA adapter scale must be a finite number, got source-secret.'.toJS,
      );
    final classified = webGpuBridgeRequestError(error, sourceUrls: [source]);
    expect(classified, isA<LlamaArgumentException>());
    expect(classified!.message, isNot(contains('source-secret')));
    expect(
      classified.message,
      startsWith('LoRA adapter scale must be a finite number'),
    );
  });

  test('direct and worker errors recognize pinned validators only', () {
    for (final message in <String>[
      'CompletionOptions.minP must be a finite number from 0 to 1; got 2.',
      'CompletionOptions.presencePenalty must be a finite number; got NaN.',
      'CompletionOptions.grammar contains U+0000, which the core cannot read.',
      'CompletionOptions.grammarRoot contains U+0000, which the core cannot read.',
      'CompletionOptions.grammarRoot must be a non-empty string.',
      'CompletionOptions.grammarLazy must be a boolean; got 1.',
      'CompletionOptions.grammarLazy needs a non-empty CompletionOptions.grammar.',
      'CompletionOptions.grammarRoot needs a non-empty CompletionOptions.grammar.',
      'CompletionOptions.grammarLazy needs at least one CompletionOptions.grammarTriggers entry.',
      'CompletionOptions.grammarTriggers must be an array.',
      'CompletionOptions.grammarTriggers[0] must be an object.',
      'CompletionOptions.grammarTriggers[0].type must be one of token, word, pattern, pattern-full; got 9.',
      'CompletionOptions.grammarTriggers[0].token must be an integer from 0 to 2147483647; got -1.',
      'CompletionOptions.grammarTriggers[0].value must be a non-empty string.',
      'CompletionOptions.grammarTriggers[0].value contains U+0000, which the core cannot read.',
      'CompletionOptions.thinkingBudget must be an object.',
      'CompletionOptions.thinkingBudget.startTag must be a non-empty string.',
      'CompletionOptions.thinkingBudget.endTag must be a non-empty string.',
      'CompletionOptions.thinkingBudget.forcedMessage must be a string.',
      'CompletionOptions.thinkingBudget.maxTokens must be an integer from 0 to 2147483647; got -1.',
      'CompletionOptions.speculativeDecoding must be an object.',
      'CompletionOptions.speculativeDecoding.strategies must be a non-empty array.',
      'CompletionOptions.speculativeDecoding.strategies has an unknown strategy "bogus"; expected one of draft-simple.',
      'CompletionOptions.speculativeDecoding.draftTokenMax must be an integer from 0 to 2147483647; got -1.',
      'CompletionOptions.speculativeDecoding.draftTokenMin must be an integer from 0 to 2147483647; got -1.',
      'CompletionOptions.speculativeDecoding.ngramSizeN must be an integer from 1 to 65535; got -1.',
      'CompletionOptions.speculativeDecoding.ngramSizeM must be an integer from 1 to 65535; got -1.',
      'CompletionOptions.speculativeDecoding.ngramMinHits must be an integer from 1 to 65535; got -1.',
      'CompletionOptions.speculativeDecoding.ngramMatch must be an integer from 1 to 65535; got -1.',
      'CompletionOptions.speculativeDecoding.ngramTokenMin must be an integer from 0 to 2147483647; got -1.',
      'CompletionOptions.speculativeDecoding.ngramTokenMax must be an integer from 0 to 2147483647; got -1.',
      'CompletionOptions.speculativeDecoding.ngramTokenMin (9) must not exceed ngramTokenMax (3).',
      'CompletionOptions.speculativeDecoding.draftTokenMin (9) must not exceed the draft token maximum (3).',
      'CompletionOptions.speculativeDecoding.minProbability must be a number from 0 to 1; got 2.',
      'CompletionOptions.speculativeDecoding.draftSplitProbability must be a number from 0 to 1; got 2.',
      'CompletionOptions.speculativeDecoding.ngramCacheStatic is empty.',
      'CompletionOptions.speculativeDecoding.ngramCacheStatic must be a URL string, an ArrayBuffer or a typed array.',
      'CompletionOptions.speculativeDecoding.ngramCacheDynamic is empty.',
      'CompletionOptions.speculativeDecoding.ngramCacheDynamic must be a URL string, an ArrayBuffer or a typed array.',
      'LoRA adapter handle must be a positive integer, got -1.',
      'LoRA adapter scale must be a finite number, got NaN.',
      'LoRA adapter scale 1e40 is outside the 32-bit float range.',
      'LoRA adapter source must be a URL string, an ArrayBuffer or a typed array.',
      'Next-token candidates must be an array or typed array of token ids.',
      'Next-token candidates[0] is 2147483648; expected a 32-bit integer.',
      'Next-token scoring prompt must be a string.',
      'Next-token topK is 2147483648; expected a 32-bit integer.',
    ]) {
      for (final name in ['RangeError', 'TypeError', 'Error']) {
        final error = JSObject()
          ..setProperty('name'.toJS, name.toJS)
          ..setProperty('message'.toJS, message.toJS);
        expect(
          webGpuBridgeRequestError(error),
          isA<LlamaArgumentException>(),
          reason: message,
        );
        error.setProperty('message'.toJS, 'GPU dispatch failed: $message'.toJS);
        expect(webGpuBridgeRequestError(error), isNull);
        error.setProperty('message'.toJS, message.toJS);
        error.setProperty('name'.toJS, 'RuntimeError'.toJS);
        expect(webGpuBridgeRequestError(error), isNull);
      }
    }
  });
}
