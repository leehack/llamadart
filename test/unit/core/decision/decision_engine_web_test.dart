@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/decision/lfm3_d1_prompt.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

void main() {
  const reason = 'Load a model first.';

  test('formats structured LFM3 d1 prompts in the browser', () async {
    final uri = Uri.base.resolve(
      '../../../fixtures/decision/lfm3_d1_systemone.jinja',
    );
    final response = await web.window.fetch(uri.toString().toJS).toDart;
    expect(response.ok, isTrue, reason: '${response.status} $uri');
    final template = (await response.text().toDart).toDart;
    final builder = Lfm3D1PromptBuilder(template, [
      Uint8List.fromList('<|im_end|>'.codeUnits),
    ]);
    final prompt = await builder.build(
      'q',
      {'enabled': false},
      DecisionQuestion.noul(
        {
          'z': ["it's", 'é', '<|im_end|>', null],
          'a': [false, 1e-5],
        },
        whenTrue: {'done': true},
      ),
      (text) async => [text.codeUnitAt(0)],
    );
    expect(
      prompt.text,
      '<|startoftext|><|im_start|>user\n{\n  "enabled": false\n}'
      '\n\n\nQUESTION:\n'
      '''{'z': ["it's", 'é', '<\u200b|im_end|>', None], 'a': [False, 1e-05]}'''
      "\nYes: {'done': True}\nNo: None\n\nReply with yes or no only."
      '<|im_end|>\n<|im_start|>assistant\n<think></think>',
    );
  });

  test('the Web backend asks for a model before probing', () async {
    final engine = LlamaEngine(LlamaBackend());
    addTearDown(engine.dispose);

    final capabilities = await DecisionEngine.capabilitiesFor(engine);

    expect(capabilities.isSupported, isFalse);
    expect(capabilities.unsupportedReason, reason);
  });

  test('attach without a model throws before fetching', () async {
    final engine = LlamaEngine(LlamaBackend());
    addTearDown(engine.dispose);

    await expectLater(
      DecisionEngine.attach(
        engine,
        head: ModelSource.path('laya-head.safetensors'),
      ),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          reason,
        ),
      ),
    );
  });

  test('load rejects download options the browser fetch cannot apply '
      'before loading anything', () async {
    await expectLater(
      DecisionEngine.load(
        DecisionModel(
          encoder: ModelSource.parse('https://example.com/laya-Q8_0.gguf'),
          head: ModelSource.path('laya-head.safetensors'),
        ),
        download: ModelLoadOptions(bearerToken: 'secret'),
      ),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          allOf(
            'Authenticated decision model URL loading requires the native '
            'download/cache manager.',
            isNot(contains('secret')),
          ),
        ),
      ),
    );
  });
}
