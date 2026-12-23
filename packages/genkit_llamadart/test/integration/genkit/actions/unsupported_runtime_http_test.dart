@TestOn('vm')
library;

import 'dart:convert';

import 'package:genkit/genkit.dart' as genkit;
import 'package:genkit/io.dart';
import 'package:genkit/plugin.dart' as api;
import 'package:genkit_llamadart/genkit_llamadart.dart';
import 'package:llamadart/llamadart.dart' as llama;
import 'package:test/test.dart';

import '../../../core/runtime/test_support/fake_runtime.dart';
import 'test_support/action_harness.dart';

const _privatePath = '/private/models/adapter.gguf';
const _token = 'fixture-token-5821';

enum _Surface { flow, model, embedder, scorer }

void main() {
  late FakeRuntime runtime;
  late LlamaDartPlugin plugin;
  late genkit.Genkit ai;
  setUp(() {
    runtime = FakeRuntime()
      ..initializeError = llama.LlamaUnsupportedException(
        'ModelParams.loras adapter $_privatePath?token=$_token is unsupported.',
      );
    plugin = LlamaDartPlugin(
      models: [testModelDefinition()],
      runtimeFactory: () => runtime,
    );
    ai = genkit.Genkit(plugins: [plugin], isDevEnv: false);
  });

  tearDown(() async {
    await plugin.dispose();
    await ai.shutdown();
  });

  for (final streaming in [false, true]) {
    for (final unsupported in [false, true]) {
      final code = unsupported ? 501 : 500;
      final status = unsupported ? 'UNIMPLEMENTED' : 'UNKNOWN';
      for (final surface in _Surface.values) {
        test(
          '${surface.name} redacts $status HTTP failures (streaming: $streaming)',
          () async {
            if (!unsupported) {
              runtime.initializeError = llama.LlamaModelException(
                'Cannot load $_privatePath?token=$_token.',
              );
            }
            final (action, input) = await _requestFor(surface, ai, plugin);
            final response = await actionHandler(action)(
              GenkitHttpRequest(
                method: 'POST',
                path: '/test',
                headers: {if (streaming) 'accept': 'text/event-stream'},
                body: Stream.value(utf8.encode(jsonEncode({'data': input}))),
              ),
            );
            final body = await utf8.decodeStream(response.body);
            expect(response.statusCode, streaming ? 200 : code);
            expect(body, isNot(contains(_privatePath)));
            expect(body, isNot(contains(_token)));
            final Object? payload;
            if (streaming) {
              final frame = body.trim().split('\n\n').last;
              expect(frame, startsWith('data: '));
              payload =
                  (jsonDecode(frame.substring('data: '.length))
                      as Map)['error'];
            } else {
              payload = jsonDecode(body);
            }
            expect(payload, containsPair('status', status));
            expect(payload, containsPair('code', code));
          },
        );
      }
    }
  }
}

Future<(api.Action, Object)> _requestFor(
  _Surface surface,
  genkit.Genkit ai,
  LlamaDartPlugin plugin,
) async {
  final actions = await plugin.init();
  final text = genkit.TextPart(text: 'hello');
  switch (surface) {
    case _Surface.flow:
      final flow = ai.defineFlow<String, String, String, void>(
        name: 'test-flow',
        fn: (input, _) async {
          final response = await ai
              .generate<Object?, LlamaDartGenerationConfig>(
                model: llamaDart.model('local'),
                prompt: input,
              );
          if (response.finishReason == genkit.FinishReason.failed) {
            throw response.cause!;
          }
          return response.text;
        },
      );
      return (flow, 'hello');
    case _Surface.model:
      return (
        actions.whereType<api.Model<LlamaDartGenerationConfig>>().single,
        genkit.ModelRequest(
          messages: [
            genkit.Message(role: genkit.Role.user, content: [text]),
          ],
        ).toJson(),
      );
    case _Surface.embedder:
      return (
        actions.whereType<api.Embedder<LlamaDartEmbedConfig>>().single,
        genkit.EmbedRequest(
          input: [
            genkit.DocumentData(content: [text]),
          ],
        ).toJson(),
      );
    case _Surface.scorer:
      return (plugin.scorer('local'), {'prompt': 'hello', 'topK': 1});
  }
}
