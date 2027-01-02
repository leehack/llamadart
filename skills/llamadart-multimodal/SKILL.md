---
name: llamadart-multimodal
description: >-
  Use when sending images, audio or video to a model with llamadart: loading
  a GGUF multimodal projector (mmproj), building media messages, checking
  engine.capabilities for vision and audio or engine.supportsVideo, using
  LiteRT-LM bundle-native media, handling web limits, or debugging media that
  is ignored or rejected.
---

# Multimodal input with llamadart

With a llama.cpp runtime older than ggml `0.28.0` (llamadart-native
`v0.8.0`), native Android Vulkan Qwen3.5 (`general.architecture=qwen35`) on a
GPU with a subgroup size below 32 other than 8 permits only ordinary text with
`microBatchSize` unset or `1..8`; media, speculation and embeddings are typed
unsupported (#948). The bundled runtime lifts this, but the Qwen3.5 image
encoder stays on the CPU on those GPUs. Probe loaded-model modalities and
speculative strategies before offering them.

## Guidelines

- Loading, chat and streaming basics are in the llamadart-getting-started and
  llamadart-chat-streaming skills; this skill only covers media.
- Pick the flow by model format:
  - GGUF (llama.cpp): load the model and its matching projector in one call,
    `LlamaModel(source, projector: projectorSource)` passed to
    `LlamaEngine.load` or `setModel`. The projector must come from the same
    model family and release as the model.
  - `.litertlm` (LiteRT-LM): the bundle carries its own media processors. Do
    not pass a projector: `LlamaModel.projector` throws
    `LlamaUnsupportedException`, before any download when the file name,
    `ModelSource.format` or a custom backend's fixed runtime identity names
    LiteRT-LM. A refused replacement keeps the previous model loaded.
    `loadMultimodalProjectorSource` also throws on LiteRT-LM.
- Cancelling native LiteRT-LM image chat causes the next request to reinitialize
  its native engine once work settles, including a late subscription cancel.
  Keep using the public engine; allow for initialization latency on that request.
- Use `engine.loadMultimodalProjectorSource(source, download: ...)` only to
  change the projector of a model that is already loaded; before a model is
  loaded it throws `LlamaContextException`. A missing projector throws
  `LlamaModelException`. With Web bridge assets v0.1.102+, a projector load on
  a CPU-loaded model that overflows the worker stack throws
  `LlamaUnsupportedException` (observed on iOS 18.3.2 WebKit). Use a compatible
  browser or a native build for media input.
- On native llama.cpp with llamadart-native `v1.1.1-4` or later, set
  `projectorImageMinTokens` / `projectorImageMaxTokens` on `LlamaModel`, or
  `imageMinTokens` / `imageMaxTokens` on `loadMultimodalProjectorSource`.
  These bounds guide image resizing. Use values in 1..2147483647, keep
  minimum ≤ maximum, and leave either side null to keep its default.
  Unsupported runtimes or projectors throw `LlamaUnsupportedException`.
  A projector can reject an otherwise valid integer bound with
  `LlamaArgumentException`.
- After loading the model and any projector, read
  `final caps = await engine.capabilities;` and check `caps.supportsVision`
  and `caps.supportsAudio` before offering image or audio input. A
  projector can expose only some of a family's modalities; never infer support
  from the model card. `engine.hasMultimodalProjector` only says a projector is
  loaded.
- For a GGUF model they report the loaded projector; for a native `.litertlm`
  bundle they report the modalities the bundle declares. A `false` there does
  not block the request; only a custom runtime older than LiteRT-LM v0.18.0 can
  under-report it. The
  `engine.supportsVision` and `engine.supportsAudio` getters report the same
  values as `capabilities`.
- Always check before sending media to a GGUF model. With no projector loaded,
  image or audio parts throw `LlamaUnsupportedException` on llama.cpp, native
  and WebGPU; on native so does input the loaded projector cannot encode.
- Native llama.cpp reports missing, unreadable, empty, or undecodable media
  files with a `LlamaInferenceException` that identifies the part without
  exposing its local path. Check the file and its encoding before retrying.
- Put media in a message with
  `LlamaChatMessage.withContent(role: ..., content: [...])`, or pass the parts
  to `ChatSession.create`. Place media before the text that refers to it.
- Put user input media in user messages. Put a tool's images or audio in
  `LlamaToolResultContent.content` when
  `(await engine.capabilities).toolResultMedia` reports the modality.
  Native llama.cpp needs the corresponding projector and a Hermes-style,
  Qwen XML or Gemma 4 template. WebGPU supports image tool results with
  bridge assets v0.1.75+ reporting `lazyGrammar` and non-empty image bytes.
  Tool-role media and media alongside
  `LlamaToolResultContent` under any role throw `LlamaUnsupportedException` in
  `create` and `chatTemplate`, including session history budgeting.
- Media sources that each runtime actually reads:
  - `LlamaImageContent(path: ...)` or `LlamaImageContent(bytes: ...)` with
    encoded image bytes. Prefer `path` on native. Native llama.cpp `v1.3.0`
    and the pinned Web bridge decode BMP, GIF, JPEG, Netpbm (PNM), PNG, and TGA.
    Convert PSD, Radiance HDR, and Softimage PIC before use. Desktop WebP on
    llama.cpp v1.2.0-3+ needs `ffmpeg` and `ffprobe`; unavailable tools yield
    a typed image decode error (`LlamaInferenceException`).
  - `LlamaAudioContent(path: ...)`, `LlamaAudioContent(bytes: ...)` with
    encoded audio (for example WAV), or `samples:` (raw PCM `Float32List`).
    For LFM3-Audio on Web, use encoded WAV bytes with `LlamaAudioContent`
    in a user message. LFM3-Audio-2B Q4_K_M and its Q8_0 projector were
    checked in headless desktop Chrome 159 on Apple M4 Max with CPU Wasm
    and WebGPU, direct and worker, wasm32 and memory64. Check
    `capabilities.supportsAudio` after loading the projector. Web returns
    chat text and rejects audio tool results with `LlamaUnsupportedException`.
  - `LlamaImageContent.url` is consumed only by the web bridge. Native
    llama.cpp and native LiteRT-LM throw `LlamaUnsupportedException` for it;
    download the image and pass bytes instead.
  - Native LiteRT-LM also rejects raw PCM `samples` and `bytes` combined with
    `width`/`height` (raw RGB). Do not set `width`/`height` on encoded bytes.
- Desktop llama.cpp accepts `LlamaVideoContent(path: ...)` or encoded
  `bytes` with a vision projector, native video API v1 (llamadart-native
  v1.2.0-3+) and `ffmpeg` plus `ffprobe` on PATH. Check
  `await engine.supportsVideo` after loading the projector. A sandboxed macOS
  app can find the tools and report true while launch fails with
  `LlamaUnsupportedException`. Missing tools raise the same type and name the
  executable.
- `LlamaVideoContent.fps` requests a sampling rate and `maxFrames` limits
  sampled frames. Models may override sampling. The defaults are 4 fps,
  256 frames and 256 MiB of decoded data. Exceeding a limit throws
  `LlamaInferenceException`. Built-in backends on Android, iOS and Web,
  and LiteRT-LM throw `LlamaUnsupportedException` for video.
- To use extracted frames, send them as `LlamaImageContent` in a user
  message. Use a vision-capable LiteRT-LM bundle on native or with the WebGPU
  image opt-in below. The llama.cpp WebGPU bridge uses a vision projector.
- On desktop llama.cpp, cancelling a `ChatSession.create` subscription stops
  that turn's video token count or generation. Use `engine.cancelGeneration()`
  or disposal to stop a standalone `engine.chatTemplate(..., includeTokenCount: true)` count.
- Custom backends can implement `BackendVideoRuntimeSupport` from
  `package:llamadart/backend.dart` and report video support for the loaded
  projector. The video and its sampling options arrive in `parts` for
  `generate` and `generateChatPrompt`, or inside `messages` for
  `BackendNativeChatGeneration.generateChat`.
  Stop decoding on stream cancellation or `LlamaBackend.cancelGeneration()`.
  Custom backend session budgets and template counts use media placeholders
  for all media types. Enforce the actual context limit in the backend.
- Loading a second projector replaces the first. `unloadMultimodalProjector()`
  drops only the projector; `unloadModel()` and `dispose()` also release it.
  `setModel` replaces the loaded model and its projector, with no
  `unloadModel()` first: pass the new model's projector in its `LlamaModel`,
  because the old one is gone and must not be reused.
- Projector offload follows the model load: `ModelParams(gpuLayers: 0)` or
  `preferredBackend: GpuBackend.cpu` keeps the projector on CPU. A native
  projector uses the model's GPU backend. Native llama.cpp projectors and
  decision heads use the CPU if the model selects no GPU device, including
  `splitMode: ModelSplitMode.none` with a negative `mainGpu`, a host without a
  GPU, or an accelerator-only backend such as `GpuBackend.blas`. If multimodal
  output is wrong or crashes on GPU, get a CPU baseline first.
- On llama.cpp, `GenerationParams.thinkingBudget` and speculative decoding
  throw `LlamaUnsupportedException` for requests that contain media. Leave
  them unset for multimodal turns.
- llama.cpp decodes the images of some projectors with non-causal attention
  (Gemma 3 and Gemma 4 other than E2B and E4B, among others) and cannot
  split one across micro-batches. An image with more tokens than
  `ModelParams.microBatchSize` (512 by default) then throws
  `LlamaInferenceException` naming the token count: load the model with
  `microBatchSize` of at least that and `batchSize` no smaller, or downscale
  the image. Gemma 4 gives an image up to 1120 tokens. When `batchSize`
  equals `microBatchSize` there is no error; the image is decoded in several
  batches with a logged warning, and answers can be less accurate.
- The package does not resize media. Downscale large images (the example chat
  app caps the long edge at 384px) and keep `maxTokens` and context budgets
  tighter than for text; images in history keep consuming context on later
  turns.
- Web:
  - WebGPU loads projectors from a remote unauthenticated URL, a
    `ModelSource.path` with a document-relative or `blob:` URL, or
    `WebModelSource.file(blobOrHandle)` with matching v0.1.106+ bridge assets
    that report `callerModelSourceListsAndCompanions`. Keep a browser file
    readable and unchanged until the projector unloads.
    `ModelLoadOptions` that need the native cache
    (`bearerToken`/`headers`, `sha256`, `cachePolicy`, `cacheDirectory`,
    `cancelToken`, `resume: false`, custom `maxRetries`) throw
    `LlamaUnsupportedException`.
  - Media file paths are native-only; on web pass browser file bytes or URLs.
  - LiteRT-LM WebGPU accepts encoded user images and WAV, MP3 or FLAC audio
    with `LiteRtLmModelParams(enableVision: true, enableAudio: true)` for
    the corresponding encoders, a compatible bundle, `@litert-lm/core@0.21.0`
    or later and either text-history factory. Check `supportsVision` and
    `supportsAudio` after load. CPU-only audio bundles refuse the opt-in.
- `LlamaAudioContent` is generic audio routed through generation, not a
  transcript API. For transcription use `SpeechToTextEngine.load` or
  `SpeechToTextEngine.attach` with a model adapter, such as
  `Qwen3AsrAdapter` or your own `SpeechToTextPromptAdapter` (llamadart-speech
  skill).

- LFM3-VL-2B and LFM3-Omni-2B Q4_K_M still-image OCR passed on macOS arm64
  CPU and Metal with llamadart-native v1.3.0 and matching Q8_0 projectors.
  Check `engine.supportsVision` and put the image in the user message. Use
  `enableThinking: false` for OCR on a small token budget. Omni-2B also
  passed English ASR. Check `engine.supportsAudio` and send
  `LlamaAudioContent` with WAV bytes and the prompt `Perform ASR in English.`.
- AtomicChat's Inkling 2 Mini AD-IQ1_S GGUF and matching Q8_0 `inkling2v`
  projector passed still-image OCR on macOS arm64 CPU with llamadart-native
  v1.1.1-5. Put the image in the user message. This quant still reasons at
  effort zero, so CPU OCR can exhaust a 256-token limit before emitting visible
  text. Use `GenerationParams(maxTokens: 512)` for the tested OCR prompt.
  `ModelParams(flashAttention: FlashAttention.enabled)` also completed that
  prompt within 256 tokens on the tested Mac. Metal and Web qualification is
  pending. Audio, video and typed tool-result content are unavailable for Inkling.

## Examples

Load an LFM2-VL model with an explicit projector resize budget:

```dart
import 'package:llamadart/llamadart.dart';

Future<LlamaEngine> loadVisionModel(String modelPath, String projectorPath) {
  return LlamaEngine.load(
    LlamaModel(
      ModelSource.path(modelPath),
      projector: ModelSource.path(projectorPath),
      projectorImageMinTokens: 64,
      projectorImageMaxTokens: 128,
    ),
  );
}
```

GGUF model plus projector, with capability checks before sending an image:

```dart
import 'package:llamadart/llamadart.dart';

Future<void> main() async {
  final LlamaEngine engine = await LlamaEngine.load(
    LlamaModel(
      ModelSource.path('/models/gemma-3-4b-it-Q4_K_M.gguf'),
      projector: ModelSource.path('/models/mmproj-gemma-3-4b-it.gguf'),
    ),
  );
  try {
    final LlamaEngineCapabilities caps = await engine.capabilities;
    if (!caps.supportsVision) {
      throw StateError('This projector does not provide vision input.');
    }
    print('audio input: ${caps.supportsAudio}');

    final LlamaChatMessage message = LlamaChatMessage.withContent(
      role: LlamaChatRole.user,
      content: const [
        LlamaImageContent(path: '/photos/receipt.jpg'),
        LlamaTextContent('What is the total on this receipt?'),
      ],
    );

    final String answer = await engine.create(
      [message],
      params: const GenerationParams(maxTokens: 128),
    ).text();
    print(answer);
  } finally {
    await engine.dispose();
  }
}
```

Switching GGUF models that each need their own projector:

```dart
import 'package:llamadart/llamadart.dart';

Future<bool> switchVisionModel(
  LlamaEngine engine, {
  required String modelUri,
  required String projectorUri,
}) async {
  // setModel replaces the loaded model and its projector.
  await engine.setModel(
    LlamaModel(
      ModelSource.parse(modelUri),
      projector: ModelSource.parse(projectorUri),
    ),
  );
  return (await engine.capabilities).supportsVision;
}
```

Image and audio bytes with a native `.litertlm` bundle (no projector):

```dart
import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

Future<String> describeClip(
  LlamaEngine engine,
  String imagePath,
  String wavPath,
) async {
  await engine.setModel(
    LlamaModel(ModelSource.path('/models/gemma-4-E2B-it.litertlm')),
  );

  final Uint8List imageBytes = await File(imagePath).readAsBytes();
  final Uint8List audioBytes = await File(wavPath).readAsBytes();
  return engine.create(
    [
      LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: [
          LlamaImageContent(bytes: imageBytes),
          LlamaAudioContent(bytes: audioBytes),
          const LlamaTextContent('Does the audio match the picture?'),
        ],
      ),
    ],
    params: const GenerationParams(maxTokens: 160),
  ).text();
}
```

## More

- Media embeddings use `LlamaEmbeddingInput`, `embedContent` / `embedContentBatch`
  and `await engine.embeddingCapabilities`, separately from chat capabilities.
  Model/projector and backend requirements:
  https://llamadart.leehack.com/docs/guides/embeddings
- Multimodal guide: https://llamadart.leehack.com/docs/guides/multimodal
- Speech to text: https://llamadart.leehack.com/docs/guides/speech-to-text
- Support matrix: https://llamadart.leehack.com/docs/platforms/support-matrix
- Performance tuning: https://llamadart.leehack.com/docs/guides/performance-tuning
