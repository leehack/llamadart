@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:genkit/genkit.dart';
import 'package:genkit_llamadart/genkit_llamadart.dart';
import 'package:llamadart/llamadart.dart' as llama;
import 'package:test/test.dart';

void main() {
  late LlamaPreparedModel prepared;
  late Genkit ai;
  late int prompts;

  setUp(() {
    prompts = 0;
    _installLiteRtPreload(() => prompts++);
    const definition = LlamaModelDefinition(
      name: 'local',
      modelPath: 'https://example.com/model.litertlm',
      modelParams: llama.ModelParams(device: llama.ComputeDevice.cpu),
    );
    final source = llama.ModelSource.path(definition.modelPath);
    prepared = LlamaPreparedModel(
      definition: definition,
      plugin: LlamaDartPlugin(models: [definition]),
      modelRef: llamaDart.model(definition.name),
      modelEntry: llama.ModelCacheEntry(
        sourceCanonicalKey: source.metadataSourceKey,
        cacheKey: source.cacheKey,
        fileName: source.fileName,
        filePath: definition.modelPath,
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      ),
    );
    ai = prepared.createGenkit(isDevEnv: false);
    addTearDown(() async {
      await prepared.dispose();
      await ai.shutdown();
    });
  });

  for (final (name, config) in [
    ('no config', null),
    ('omitted flag', const LlamaDartGenerationConfig(maxTokens: 4)),
    ('explicit true', const LlamaDartGenerationConfig(enableThinking: true)),
  ]) {
    test('$name runs legacy LiteRT-LM Web chat with model defaults', () async {
      final result = await ai.generate<Object?, LlamaDartGenerationConfig>(
        prompt: 'Hi',
        config: config,
      );
      expect(result.text, 'ready', reason: result.finishMessage);
      expect(prompts, 1);
    });
  }

  test('explicit false refuses legacy LiteRT-LM Web chat', () async {
    await expectLater(
      prepared.warmUp<Object?>(
        ai,
        config: const LlamaDartGenerationConfig(enableThinking: false),
      ),
      throwsA(
        isA<llama.LlamaUnsupportedException>().having(
          (error) => error.message,
          'message',
          contains('enableThinking: false'),
        ),
      ),
    );
    expect(prompts, 0);
  });

  test('default warmUp runs legacy LiteRT-LM Web chat', () async {
    expect((await prepared.warmUp<Object?>(ai)).text, 'ready');
    expect(prompts, 1);
  });
}

void _installLiteRtPreload(void Function() onPrompt) {
  final names = ['LiteRtLmEngine', 'LiteRtLmBackendEnum'];
  final previous = {
    for (final name in names)
      name: globalContext.getProperty<JSAny?>(name.toJS),
  };
  addTearDown(() {
    for (final entry in previous.entries) {
      if (entry.value == null) {
        globalContext.delete(entry.key.toJS);
      } else {
        globalContext.setProperty(entry.key.toJS, entry.value);
      }
    }
  });

  final engine = JSObject()
    ..setProperty('delete'.toJS, (() => Future<void>.value().toJS).toJS)
    ..setProperty(
      'createConversation'.toJS,
      ((JSObject _) {
        final conversation = JSObject()
          ..setProperty('cancel'.toJS, (() {}).toJS)
          ..setProperty('delete'.toJS, (() => Future<void>.value().toJS).toJS)
          ..setProperty(
            'sendMessageStreaming'.toJS,
            ((JSAny _) {
              onPrompt();
              var sent = false;
              final reader = JSObject()
                ..setProperty('releaseLock'.toJS, (() {}).toJS)
                ..setProperty(
                  'cancel'.toJS,
                  (() => Future<void>.value().toJS).toJS,
                )
                ..setProperty(
                  'read'.toJS,
                  (() {
                    final result = JSObject()
                      ..setProperty('done'.toJS, sent.toJS);
                    if (!sent) result.setProperty('value'.toJS, 'ready'.toJS);
                    sent = true;
                    return Future.value(result).toJS;
                  }).toJS,
                );
              return JSObject()
                ..setProperty('getReader'.toJS, (() => reader).toJS);
            }).toJS,
          );
        return Future.value(conversation).toJS;
      }).toJS,
    );
  globalContext.setProperty(
    'LiteRtLmEngine'.toJS,
    JSObject()..setProperty(
      'create'.toJS,
      ((JSObject _) => Future.value(engine).toJS).toJS,
    ),
  );
  globalContext.setProperty(
    'LiteRtLmBackendEnum'.toJS,
    {'CPU': 3, 'GPU_ARTISAN': 2, 'GPU': 4}.jsify(),
  );
}
