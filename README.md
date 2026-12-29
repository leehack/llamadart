# llamadart

[![pub package](https://img.shields.io/pub/v/llamadart.svg)](https://pub.dev/packages/llamadart)
[![pub points](https://img.shields.io/pub/points/llamadart)](https://pub.dev/packages/llamadart/score)
[![API docs](https://img.shields.io/badge/API-pub.dev-blue.svg)](https://pub.dev/documentation/llamadart/latest/)
[![Docs](https://img.shields.io/badge/docs-website-blue.svg)](https://llamadart.leehack.com/docs/intro)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/leehack/llamadart/blob/main/LICENSE)

**Run LLMs on the user's device from Flutter and Dart, with one API.**

`llamadart` runs GGUF models through llama.cpp and `.litertlm` bundles through
LiteRT-LM on Android, iOS, macOS, Linux, Windows and the web. Prompts stay on
the device: there is no inference server and no API key, and native targets
need no network once the model is downloaded. Web support is experimental.

<p align="center">
  <img src="https://raw.githubusercontent.com/leehack/llamadart/main/website/web/img/readme/overview.svg" alt="Your Flutter or Dart app calls one llamadart API. llamadart routes GGUF models to llama.cpp and .litertlm bundles to LiteRT-LM, on Android, iOS, macOS, Linux, Windows and the web." width="720">
</p>

## Features

| Feature | What you get | Guide |
| --- | --- | --- |
| Chat and text generation | Streaming replies, multi-turn `ChatSession`, cancellable tasks | [Generation and streaming](https://llamadart.leehack.com/docs/guides/generation-and-streaming) |
| Diffusion language models | Stream denoising progress and text snapshots from native LLaDA, LLaDA-MoE and Dream GGUFs | [Diffusion language models](https://llamadart.leehack.com/docs/next/guides/generation-and-streaming#diffusion-language-models) |
| Parallel generation | Up to N chats share one llama.cpp context and decode batch, native only | [Parallel generations](https://llamadart.leehack.com/docs/guides/generation-and-streaming#parallel-generations) |
| Sampler controls | Typical-p, top-n-sigma, XTC, dynamic temperature, Mirostat, DRY, logit bias and end-of-generation suppression on capable native and Web llama.cpp runtimes | [Runtime parameters](https://llamadart.leehack.com/docs/configuration/runtime-parameters#sampler-controls) |
| Browser-held GGUF files | Load a model, ordered shards, a projector or a speculative draft from browser files and OPFS handles | [Load browser files](https://llamadart.leehack.com/docs/guides/model-lifecycle#load-from-browser-files) |
| Structured output | JSON constrained to a schema | [Structured output](https://llamadart.leehack.com/docs/guides/generation-and-streaming#structured-json-output) |
| Tool calling | Function calls driven by the model's chat template | [Tool calling](https://llamadart.leehack.com/docs/guides/tool-calling) |
| Vision, audio and video input | LiteRT-LM WebGPU media, desktop FFmpeg video | [Multimodal](https://llamadart.leehack.com/docs/guides/multimodal) |
| LFM3 GGUF | 1.7B text, VL-2B OCR (Mac arm64 CPU), LFM3-Audio WAV (headless Chrome) | [Support matrix](https://llamadart.leehack.com/docs/platforms/support-matrix#features-by-runtime) |
| Inkling 2 Mini GGUF | Text and still-image OCR checked on macOS arm64 CPU | [Support matrix](https://llamadart.leehack.com/docs/platforms/support-matrix#features-by-runtime) |
| Projector image-token budget | Minimum and maximum resize budgets for supported native llama.cpp vision projectors | [Multimodal](https://llamadart.leehack.com/docs/guides/multimodal) |
| Embeddings and reranking | Vectors for search and retrieval (RAG) | [Embeddings](https://llamadart.leehack.com/docs/guides/embeddings) |
| Speech | Whole-file transcription with Qwen3-ASR, Voxtral and Granite Speech, plus live transcription and text to speech | [Speech to text](https://llamadart.leehack.com/docs/guides/speech-to-text), [Text to speech](https://llamadart.leehack.com/docs/guides/text-to-speech) |
| Image generation (Preview) | Text to image with stable-diffusion-native v0.5.0-6 on native platforms and a WebGPU runtime | [Image generation](https://llamadart.leehack.com/docs/guides/image-generation) |
| Decision models | Laya and LFM3 d1 yes/no, choice and score answers | [Decision models](https://llamadart.leehack.com/docs/guides/decision-models) |
| LoRA adapters | Load and switch adapters at runtime on llama.cpp | [LoRA adapters](https://llamadart.leehack.com/docs/guides/lora-adapters) |
| Control vectors | Steer a llama.cpp context with GGUF control vectors, native only | [Control vectors](https://llamadart.leehack.com/docs/guides/lora-adapters#control-vectors) |

What a loaded model supports depends on its runtime and platform. Check
`await engine.capabilities` instead of assuming; unsupported combinations throw
`LlamaUnsupportedException` instead of silently degrading.

## Platforms

| Platform | GGUF (llama.cpp) | `.litertlm` (LiteRT-LM) | Image generation |
| --- | --- | --- | --- |
| Android | CPU, Vulkan (experimental), [OpenCL opt-in (Adreno 750 excluded)](https://llamadart.leehack.com/docs/next/platforms/known-platform-issues#android), NPU opt-in | CPU, GPU, [NPU on arm64 with per-generation placement and resolved-settings diagnostics](https://llamadart.leehack.com/docs/next/guides/android-npu#probe-before-downloading-the-model) | CPU (arm64) |
| iOS | CPU, Metal | CPU, GPU | Metal |
| macOS | CPU, Metal | Apple silicon: CPU, GPU | Metal |
| Linux | CPU, Vulkan, CUDA opt-in | CPU; GPU on x64 | CPU, Vulkan |
| Windows | CPU, Vulkan, CUDA opt-in | x64: CPU, GPU | x64: CPU, Vulkan |
| Web (experimental) | WebGPU, WebAssembly CPU | CPU, GPU | WebGPU with `shader-f16` and cross-origin isolation |

Per-architecture details, minimum OS versions and known limits are in the
[support matrix](https://llamadart.leehack.com/docs/platforms/support-matrix).
To pick a runtime and device, see
[Choosing llama.cpp or LiteRT-LM](https://llamadart.leehack.com/docs/guides/backend-selection).

## Quick start

### 1. Install

```yaml
dependencies:
  llamadart: ^0.38.0
```

Requires Dart SDK `>=3.10.7`. Flutter apps need Flutter `>=3.38.6`, iOS `16.4`
and macOS `14.0` or newer. No C++ toolchain is needed: the build hook
downloads prebuilt native runtimes on the first build. See
[Installation](https://llamadart.leehack.com/docs/getting-started/installation).

### 2. Generate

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

On native targets the model downloads on first use and is cached. Always
dispose the engine; see
[Model lifecycle](https://llamadart.leehack.com/docs/guides/model-lifecycle).

### 3. Next steps

- [First chat session](https://llamadart.leehack.com/docs/getting-started/first-chat-session):
  multi-turn chat with `ChatSession`.
- [Finding models](https://llamadart.leehack.com/docs/getting-started/finding-models):
  local paths, URLs and Hugging Face sources.
- [Flutter chat app tutorial](https://llamadart.leehack.com/docs/tutorials/flutter-chat-app)
  and [RAG tutorial](https://llamadart.leehack.com/docs/tutorials/rag).

## Platform setup

**Flutter iOS and macOS.** Apps that link the Apple XCFrameworks through
Swift Package Manager add a companion package for each runtime they use.
Companions share the core's `MAJOR.MINOR`; see
[Apple setup](https://llamadart.leehack.com/docs/platforms/apple-setup).

```yaml
dependencies:
  llamadart: ^0.38.0
  llamadart_llama_cpp_flutter: ^0.38.0 # GGUF / llama.cpp
  llamadart_litert_lm_flutter: ^0.38.0 # Apple .litertlm / LiteRT-LM targets
  llamadart_stable_diffusion_flutter: ^0.38.0 # Apple image generation, opt-in
```

**Web.** Run `dart run llamadart:web_setup` once to add the bridge assets; see
the [WebGPU bridge](https://llamadart.leehack.com/docs/platforms/webgpu-bridge).
If a CPU-loaded model's projector overflows the Web worker stack, as seen on
iOS 18.3.2 WebKit, use a compatible browser or the native app for media input.

**Android.** LiteRT-LM GPU and NPU need a manifest entry; see
[Android LiteRT-LM setup](https://llamadart.leehack.com/docs/getting-started/installation#android-litert-lm-setup).

**Check a setup.** `dart run llamadart:doctor` reports a desktop setup without
a model; see [Diagnose setup](https://llamadart.leehack.com/docs/platforms/diagnose-setup).

## Examples

Try it without installing anything: the
[hosted chat app](https://leehack-llamadart.static.hf.space) or the
[DartPad GGUF chat](https://preview.dartpad.dev/?package=llamadart&root=example/dartpad_gguf&file=example/dartpad_gguf/lib/main.dart).

| Example | Shows |
| --- | --- |
| [Basic Dart CLI](https://github.com/leehack/llamadart/tree/main/example/basic_app) | Core API, embeddings, decision models, image generation |
| [Flutter chat app](https://github.com/leehack/llamadart/tree/main/example/chat_app) | Model downloads, multimodal input, speech, and image generation, including on the hosted app in Chromium with WebGPU `shader-f16` |
| [OpenAI-compatible server](https://github.com/leehack/llamadart/tree/main/example/llamadart_server) | Local HTTP API with streaming |
| [TUI coding agent](https://github.com/leehack/llamadart/tree/main/example/tui_coding_agent) | Terminal agent with a tool loop |
| [Laya Tetris](https://github.com/leehack/llamadart/tree/main/example/laya_tetris) | A decision model playing a real-time game |
| [Studio (experimental)](https://github.com/leehack/llamadart/tree/main/packages/llamadart_studio) | Chat, notes, coding, speech and images in one app |

More in the [examples overview](https://llamadart.leehack.com/docs/examples/overview).

## More

- **Integrations:** use llamadart directly, through
  [Genkit](https://pub.dev/packages/genkit_llamadart) or through Flutter Edge
  AI; see [Choosing an API](https://llamadart.leehack.com/docs/integrations/choosing-an-api).
- **Coding agents:** llamadart ships
  [agent skills](https://dart.dev/tools/pub/package-skills). Install them from
  your app's root with `dart run skills@ get`.
- **Tuning:** [Runtime parameters](https://llamadart.leehack.com/docs/configuration/runtime-parameters),
  [Performance tuning](https://llamadart.leehack.com/docs/guides/performance-tuning),
  [Observability](https://llamadart.leehack.com/docs/guides/observability).
- **Help:** [Troubleshooting](https://llamadart.leehack.com/docs/troubleshooting/common-issues),
  [Known platform issues](https://llamadart.leehack.com/docs/platforms/known-platform-issues),
  [Upgrade checklist](https://llamadart.leehack.com/docs/migration/upgrade-checklist).

## Bundled runtimes

| Runtime | Pin |
| --- | --- |
| Native llama.cpp / GGUF | `leehack/llamadart-native@v1.2.0-6` |
| Native LiteRT-LM / `.litertlm` | `leehack/litert-lm-native@v0.21.0-4` |
| Web llama.cpp / GGUF | `leehack/llama-web-bridge-assets@v0.1.117` |
| Web LiteRT-LM / `.litertlm` | `@litert-lm/core@0.21.0` |

Native llama.cpp and compatible WebGPU runtimes stream generated-token
logprobs with `GenerationParams.topLogprobs`. Check
`(await engine.capabilities).supportsTokenLogprobs` after loading the model.

The LiteRT-LM pin is published
[v0.21.0-4](https://github.com/leehack/litert-lm-native/releases/tag/v0.21.0-4)
(owner `7e4a1168` / upstream `a38b9962`, C API 1.2.0).

Build-hook overrides must always name an explicit tag; `latest` is limited to
maintainer synchronization and header/binding regeneration. A tag is a stable
`vMAJOR.MINOR.PATCH` release, or a nightly `bNNNN` or `bNNNN-N` artifact
(legacy `bNNNN-llamadart.N` stays consume-only; rebuild counters start at 1
without leading zeros). See
[Native runtime configuration](https://llamadart.leehack.com/docs/platforms/native-build-hooks#override-the-llamacpp-release).

## Contributing

Checks and PR expectations are in
[AGENTS.md](https://github.com/leehack/llamadart/blob/main/AGENTS.md) and the
[maintainer docs](https://llamadart.leehack.com/docs/maintainers/docs-site#validating-changes).

## License

MIT. See [LICENSE](https://github.com/leehack/llamadart/blob/main/LICENSE).
