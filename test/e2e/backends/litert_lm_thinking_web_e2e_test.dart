@TestOn('browser')
@Tags(<String>['local-only', 'e2e'])
@Timeout(Duration(minutes: 15))
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/litert_lm/litert_lm_backend_web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart';

void main() {
  test(
    'Qwen3 answers with default thinking and with thinking disabled',
    () async {
      const moduleUrl =
          'https://cdn.jsdelivr.net/npm/@litert-lm/core@0.21.0/+esm';
      final response = await window
          .fetch('http://127.0.0.1:5198/manifest.json'.toJS)
          .toDart;
      final manifest =
          jsonDecode((await response.text().toDart).toDart)
              as Map<String, dynamic>;
      final device = manifest['backend'] == 'cpu'
          ? ComputeDevice.cpu
          : ComputeDevice.gpu;
      final identity = <String, Object?>{
        ...manifest,
        'module': moduleUrl,
        'browser': window.navigator.userAgent,
      };
      if (device == ComputeDevice.gpu) {
        final gpu = window.navigator.getProperty<JSObject?>('gpu'.toJS);
        expect(gpu, isNotNull, reason: 'Chrome has no WebGPU API.');
        final adapter = await gpu!
            .callMethod<JSPromise<JSObject?>>('requestAdapter'.toJS)
            .toDart;
        expect(adapter, isNotNull, reason: 'Chrome granted no WebGPU adapter.');
        final info = adapter!.getProperty<JSObject>('info'.toJS);
        final fallback = info
            .getProperty<JSBoolean?>('isFallbackAdapter'.toJS)
            ?.toDart;
        identity['adapter'] = {
          for (final key in ['vendor', 'architecture', 'device', 'description'])
            key: info.getProperty<JSString>(key.toJS).toDart,
          'fallback': fallback,
        };
        expect(fallback, isFalse, reason: 'Chrome granted a fallback adapter.');
      }
      print('LITERT_THINKING_RUNTIME ${jsonEncode(identity)}');

      final backend = LiteRtLmBackend.withTextHistory(moduleUrl: moduleUrl);
      final engine = LlamaEngine(backend);
      addTearDown(engine.dispose);
      await engine.loadModelFromUrl(
        manifest['model'] as String,
        modelParams: ModelParams(contextSize: 1024, device: device),
      );
      expect((await engine.capabilities).supportsThinkingBudget, isFalse);
      expect(
        await engine.getMetadata(),
        containsPair('llamadart.litert_lm_web.thinking_off', 'true'),
      );
      const messages = [
        LlamaChatMessage.fromText(
          role: LlamaChatRole.user,
          text: 'What is 17 + 25? Answer with just the number.',
        ),
      ];
      // The adapter hides runtime reasoning channels. A short shared output cap
      // distinguishes time spent reasoning from an immediate visible answer.
      const params = GenerationParams(maxTokens: 16, temp: 0, seed: 42);

      Future<Map<String, Object?>> readTurn(
        Stream<LlamaCompletionChunk> stream,
      ) async {
        final text = StringBuffer();
        String? finishReason;
        await for (final chunk in stream) {
          text.write(chunk.text);
          finishReason =
              chunk.choices.firstOrNull?.finishReason ?? finishReason;
        }
        return {'text': text.toString(), 'finishReason': finishReason};
      }

      final defaultTurn = await readTurn(
        engine.create(messages, params: params),
      );
      final disabledTurn = await readTurn(
        engine.create(messages, params: params, enableThinking: false),
      );
      print(
        'LITERT_THINKING_RESULTS ${jsonEncode({'default': defaultTurn, 'disabled': disabledTurn})}',
      );
      expect(defaultTurn['text'], isEmpty);
      expect(defaultTurn['finishReason'], 'length');
      expect(disabledTurn['text'], contains('42'));
      expect(disabledTurn['finishReason'], 'stop');
    },
  );
}
