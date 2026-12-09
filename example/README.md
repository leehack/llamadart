# llamadart examples

Load a GGUF model and generate a reply:

```dart
import 'package:llamadart/llamadart.dart';

Future<void> main() async {
  final engine = await LlamaEngine.load(
    LlamaModel(
      ModelSource.parse(
        'hf://unsloth/SmolLM2-135M-Instruct-GGUF/'
        'SmolLM2-135M-Instruct-Q2_K.gguf',
      ),
    ),
  );

  try {
    final reply = await engine.create(
      const [
        LlamaChatMessage.fromText(
          role: LlamaChatRole.user,
          text: 'Explain local inference in one sentence.',
        ),
      ],
      params: const GenerationParams(maxTokens: 48),
    ).text();
    print(reply);
  } finally {
    await engine.dispose();
  }
}
```

Try it in the browser without installing anything: the
[hosted chat app](https://leehack-llamadart.static.hf.space) or the
[DartPad GGUF chat](https://preview.dartpad.dev/?package=llamadart&root=example/dartpad_gguf&file=example/dartpad_gguf/lib/main.dart).

## Runnable examples

Each example lives in the
[repository](https://github.com/leehack/llamadart/tree/main/example) and has
its own README with models, options and tests. Run the command from the
example's directory after `dart pub get` or `flutter pub get`.

| Example | Shows | Platforms | Run |
| --- | --- | --- | --- |
| [Basic app](https://github.com/leehack/llamadart/tree/main/example/basic_app) | Core API CLIs: chat, embeddings, SQLite vector retrieval, decision models, image generation | Dart on desktop | `dart run` |
| [Chat app](https://github.com/leehack/llamadart/tree/main/example/chat_app) | Flutter chat with model downloads, GGUF and LiteRT-LM, multimodal input, speech, image generation | Android, iOS, macOS, Linux, Windows, Web | `flutter run` |
| [DartPad GGUF](https://github.com/leehack/llamadart/tree/main/example/dartpad_gguf) | Multi-turn browser chat with selectable GGUF models | Web | `flutter create --platforms=web .`, then `flutter run -d chrome` |
| [OpenAI-compatible server](https://github.com/leehack/llamadart/tree/main/example/llamadart_server) | `/v1/chat/completions` with SSE streaming, OpenAPI and Swagger UI | Dart on desktop | `dart run llamadart_server --model model.gguf` |
| [llama.cpp-style CLI](https://github.com/leehack/llamadart/tree/main/example/llamadart_cli) | Terminal chat with llama.cpp-style options and Hugging Face shorthand | Dart on desktop | `dart run bin/llamadart_cli.dart --help` |
| [TUI coding agent](https://github.com/leehack/llamadart/tree/main/example/tui_coding_agent) | Terminal coding agent with a `read`, `write`, `edit` and `bash` tool loop | Dart on desktop | `dart run bin/tui_coding_agent.dart` |
| [Laya Tetris](https://github.com/leehack/llamadart/tree/main/example/laya_tetris) | A decision model playing real-time Tetris through `DecisionEngine` | macOS, iOS, Android, Web | `flutter run -d macos` |
| [Laya Command Bar](https://github.com/leehack/llamadart/tree/main/example/laya_command_bar) | A text field reshaped as you type by a decision model, embeddings or next-token scores | macOS, iOS, Android, Web | `flutter run -d macos` |

Web runs need the WebGPU bridge assets, and most need cross-origin isolation
headers; each example's README has its Web steps.

For Android LiteRT-LM NPU, the
[NPU guide](https://llamadart.leehack.com/docs/next/guides/android-npu)
shows the dispatch probe, executor settings diagnostics, and turn verification.

## More

- [Examples overview](https://llamadart.leehack.com/docs/examples/overview):
  which example to start with, by task.
- [Installation](https://llamadart.leehack.com/docs/getting-started/installation):
  SDK, Flutter and platform requirements.
- [Finding models](https://llamadart.leehack.com/docs/getting-started/finding-models):
  local paths, URLs and Hugging Face sources.

## License

MIT, like the rest of llamadart. See
[LICENSE](https://github.com/leehack/llamadart/blob/main/LICENSE).
