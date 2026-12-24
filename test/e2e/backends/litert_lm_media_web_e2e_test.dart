@TestOn('browser')
@Tags(['local-only', 'e2e'])
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';
import 'package:web/web.dart';

const _currentModule =
    'https://cdn.jsdelivr.net/npm/@litert-lm/core@0.21.0/+esm';
const _oldModule = 'https://cdn.jsdelivr.net/npm/@litert-lm/core@0.18.0/+esm';
const _nestedConfigModule =
    'https://cdn.jsdelivr.net/npm/@litert-lm/core@0.20.0/+esm';
const _moduleOption = '__llamadartLiteRtLmModuleUrl';
const _greedy = GenerationParams(maxTokens: 32, temp: 0, topK: 1, seed: 42);
const _plain = LiteRtLmModelParams(
  device: ComputeDevice.gpu,
  contextSize: 2048,
);
const _colorQuestion = LlamaTextContent(
  'What color is the square? Answer with one color word.',
);

void main() {
  test('LiteRT-LM WebGPU vision via the public chat API', () async {
    final response = await window
        .fetch('http://127.0.0.1:5198/manifest.json'.toJS)
        .toDart;
    final manifest =
        jsonDecode((await response.text().toDart).toDart)
            as Map<String, dynamic>;
    final control = manifest['expectUnsupported'];
    final model = manifest['model'] as String;
    expect(manifest['backend'], 'gpu');
    final gpu = window.navigator.getProperty<JSObject>('gpu'.toJS);
    final adapter = await gpu
        .callMethod<JSPromise<JSObject?>>('requestAdapter'.toJS)
        .toDart;
    expect(adapter, isNotNull);
    final info = adapter!.getProperty<JSObject>('info'.toJS);
    final module = switch (control) {
      'old-runtime' => _oldModule,
      'old-runtime-0.20.0' => _nestedConfigModule,
      _ => _currentModule,
    };
    print(
      jsonEncode({
        ...manifest,
        'module': module,
        'browser': window.navigator.userAgent,
        'vendor': info.getProperty<JSString>('vendor'.toJS).toDart,
        'architecture': info.getProperty<JSString>('architecture'.toJS).toDart,
        'crossOriginIsolated': window.crossOriginIsolated,
      }),
    );
    globalContext.setProperty(_moduleOption.toJS, module.toJS);
    addTearDown(() => globalContext.delete(_moduleOption.toJS));
    final engine = LlamaEngine(LlamaBackend.withTextHistory());
    addTearDown(engine.dispose);
    final vision = _plain.copyWith(enableVision: true, maxNumImages: 2);

    if (control != null) {
      await expectLater(
        engine.loadModel(model, modelParams: vision),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('WebGPU vision encoder'),
          ),
        ),
      );
      expect(await engine.supportsVision, isFalse);
      print('PASS $control load refusal');
      return;
    }

    final red = _square('#ff0000');
    final blue = _square('#0000ff');
    await engine.loadModel(model, modelParams: _plain);
    expect(await engine.supportsVision, isFalse);
    expect(await engine.supportsAudio, isFalse);
    await expectLater(
      ChatSession(engine).create([_colorQuestion, red], params: _greedy),
      emitsError(isA<LlamaUnsupportedException>()),
    );
    print('PASS text-only load refuses image input');
    await engine.unloadModel();

    await engine.loadModel(model, modelParams: vision);
    expect(await engine.supportsVision, isTrue);
    expect(await engine.supportsAudio, isFalse);
    final history = ChatSession(engine, maxContextTokens: 0);
    await _expectColor(ChatSession(engine), red, 'red');
    await _expectColor(ChatSession(engine), blue, 'blue');
    await _expectColor(
      ChatSession(engine),
      _square('#ff0000', 'image/jpeg'),
      'red',
    );
    final first = StringBuffer();
    await for (final chunk in history.create([
      red,
      const LlamaTextContent('Look at the square. Reply only with OK.'),
    ], params: _greedy)) {
      first.write(chunk.text);
    }
    expect(first.toString().toLowerCase(), contains('ok'));
    expect(first.toString().toLowerCase(), isNot(contains('red')));
    final recall = await history.send(
      'Look at the original image again. What primary color is the square? '
      'Answer with a single color word.',
      params: _greedy,
    );
    _checkColor('image history', recall.text, 'red');

    await expectLater(
      ChatSession(engine).create([
        _colorQuestion,
        LlamaImageContent(bytes: base64Decode('UklGRgQAAABXRUJQ')),
      ], params: _greedy),
      emitsError(isA<LlamaInferenceException>()),
    );
    await _expectColor(ChatSession(engine), blue, 'blue');
    print('PASS decode failure and reuse');

    var cancelled = false;
    await for (final chunk in ChatSession(engine).create([
      const LlamaTextContent('Describe the image in a long essay.'),
      red,
    ], params: _greedy.copyWith(maxTokens: 512))) {
      if (!cancelled && chunk.text.isNotEmpty) {
        cancelled = true;
        engine.cancelGeneration();
      }
    }
    expect(cancelled, isTrue);
    await _expectColor(ChatSession(engine), blue, 'blue');
    print('PASS cancellation and reuse');

    await expectLater(
      ChatSession(
        engine,
      ).create([LlamaAudioContent(bytes: red.bytes)], params: _greedy),
      emitsError(isA<LlamaUnsupportedException>()),
    );
    await engine.unloadModel();

    await engine.loadModel(
      model,
      modelParams: vision.copyWith(maxVisionTokensPerImage: 70),
    );
    await _expectColor(ChatSession(engine), red, 'red');
    print('PASS explicit image token budget');
  });
}

LlamaImageContent _square(String color, [String mime = 'image/png']) {
  final canvas = HTMLCanvasElement()
    ..width = 128
    ..height = 128;
  final context = canvas.getContext('2d')! as CanvasRenderingContext2D;
  context.fillStyle = color.toJS;
  context.fillRect(0, 0, 128, 128);
  return LlamaImageContent(
    bytes: base64Decode(canvas.toDataURL(mime).split(',').last),
  );
}

Future<void> _expectColor(
  ChatSession session,
  LlamaImageContent image,
  String expected,
) async {
  final reply = StringBuffer();
  await for (final chunk in session.create([
    _colorQuestion,
    image,
  ], params: _greedy)) {
    reply.write(chunk.text);
  }
  _checkColor('image turn', reply.toString(), expected);
}

void _checkColor(String scenario, String text, String expected) {
  expect(text.toLowerCase(), contains(expected));
  print('PASS $scenario ($expected): ${text.trim()}');
}
