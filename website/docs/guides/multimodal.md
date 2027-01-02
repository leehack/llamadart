---
title: "Multimodal input: vision and audio"
sidebar_label: Multimodal
description: "Send images and audio to multimodal models: GGUF model plus projector pairs, LiteRT-LM bundles, capability checks and web notes."
---

Multimodal inference requires a model/runtime path that supports vision or
audio behavior. GGUF models use a model plus projector pair. Native
`.litertlm` bundles use LiteRT-LM's bundle-native media processors and do not
load a separate projector.

With a llama.cpp runtime older than ggml `0.28.0` (llamadart-native
`v0.8.0`), native Qwen3.5 loaded with Vulkan GPU layers on Android is limited
to ordinary text on some GPUs; check loaded-model capabilities and see
[Android Vulkan](../platforms/known-platform-issues#android). The bundled
runtime has no such limit, but keeps the Qwen3.5 image encoder on the CPU on
those GPUs.

## GGUF projector flow

Load the model and its projector in one call:

```dart
final engine = await LlamaEngine.load(
  LlamaModel(
    ModelSource.path('/path/to/model.gguf'),
    projector: ModelSource.path('/path/to/mmproj.gguf'),
  ),
);
```

Remote sources are resolved, downloaded and cached together, and `setModel`
takes the same `LlamaModel` on an existing engine:

```dart
await engine.setModel(
  LlamaModel(
    ModelSource.parse('hf://owner/repo/model-Q4_K_M.gguf'),
    projector: ModelSource.parse('hf://owner/repo/mmproj.gguf'),
  ),
);
```

To change only the projector of a loaded model, call
`loadMultimodalProjectorSource`:

```dart
await engine.loadMultimodalProjectorSource(
  ModelSource.parse('hf://owner/repo/other-mmproj.gguf'),
  download: ModelLoadOptions(maxRetries: 3),
);
```

Native/file-backed backends download remote projectors through the configured
`ModelDownloadManager` before loading the cached local path. URL-loading web
backends fetch the projector themselves, from a remote unauthenticated URL or
a `ModelSource.path` that is a URL relative to the document or a `blob:` URL,
and reject options that require native cache IO such as auth headers, a
`cancelToken`, checksum verification, explicit cache policy changes, custom
cache directories, disabled resume, and custom retry counts.

Projector offload follows effective model-load configuration. If the model
loads on the CPU (`preferredBackend: GpuBackend.cpu` or `gpuLayers: 0`), the
projector also runs on the CPU. Native llama.cpp projectors and decision heads
also use the CPU when the model selects no GPU device, including
`splitMode: ModelSplitMode.none` with a negative `mainGpu`, a host without a
GPU, or an accelerator-only backend such as `GpuBackend.blas`. A native
projector uses the model's GPU backend even when the process registers another
one, such as OpenCL beside Vulkan. With Web bridge assets v0.1.102+, a
projector load that overflows the worker stack throws
`LlamaUnsupportedException`. This was observed on iOS 18.3.2 WebKit. Use a
compatible browser or a native build for media input.

`unloadModel()`, `dispose()` and a `setModel` that replaces the model release
the projector with the model.
`unloadMultimodalProjector()` releases only the projector and keeps the model
loaded. Loading another projector replaces the active one.

### Image-token budgets

With native llama.cpp and llamadart-native `v1.1.1-4` or later, set
`projectorImageMinTokens` and `projectorImageMaxTokens` on `LlamaModel`, or
`imageMinTokens` and `imageMaxTokens` on `loadMultimodalProjectorSource`
when replacing a loaded projector:

```dart
await engine.setModel(
  LlamaModel(
    ModelSource.path('/models/LFM2-VL-450M-Q4_0.gguf'),
    projector: ModelSource.path('/models/mmproj-LFM2-VL-450M-Q8_0.gguf'),
    projectorImageMinTokens: 64,
    projectorImageMaxTokens: 128,
  ),
);
```

Each supplied bound must be in 1..2147483647, and the minimum must be no
larger than the maximum. An omitted bound keeps the projector's default.
These settings guide resizing. An encoded image chunk can contain more
tokens, and context and batch limits still apply.
For example, LFM2-VL-450M with its Q8_0 projector generated with bounds
64–128 on a 512×512 image. Bounds 32–32 initialized the projector but failed
to decode that image in a 1024-token context on both Dart and the pinned
llama.cpp CLI.

The runtime checks the actual GGUF metadata and bounds. Candidate vision
projector types at this llama.cpp pin are `idefics3`, `lightonocr`, `lfm2`,
`d1omni_v`, `pixtral`, `kimivl`, `kimik25`, `kimik31`, `deepseek4v`,
`deepseek41v`, `gemma4v`, `gemma4uv`, `qwen2vl_merger`,
`qwen2.5vl_merger`, `qwen2.5o`, `qwen3vl_merger`, `ling3vl`,
`sensenova_u1`, `lfm3vl`, `minimax_m3`, `inkling2v`, `muse-glimmer`,
`youtuvl`, `glm4v`, `glm5v`, `hunyuanvl`, and `hy_v4_flash`.
Saved metadata can override either bound on some of these types.

- `LlamaUnsupportedException` means the projector does not apply the
  requested bounds, or the backend or runtime lacks the capability. Web,
  LiteRT-LM, and custom backends without the capability refuse before
  download. Older native runtimes refuse at projector creation, which
  may follow download.
- `LlamaArgumentException` means the supplied bounds are invalid or the
  projector rejects them. If the maximum is below the default minimum,
  also set a minimum. Some families, including `idefics3` and `lightonocr`,
  require a maximum whenever you set a minimum. For Gemma 4 the maximum
  is limited to 1120.
- `LlamaModelException` means the runtime could not read, check, or load
  the projector.

### LFM3-VL

Load `LFM3-VL-2B-Q4_K_M.gguf` with
`mmproj-LFM3-VL-2B-Q8_0.gguf` from the same Liquid AI release. Pass the
projector in `LlamaModel`, check `await engine.supportsVision`, and send the
still image as `LlamaImageContent` in a user message. For OCR with a small
token budget, set `enableThinking: false`. Qualified on macOS arm64 CPU
and Metal with llamadart-native v1.3.0.
[Model and projector revisions](../maintainers/feature-validation#native-lfm3-chat).

### LFM3-Omni

Load `LFM3-Omni-2B-Q4_K_M.gguf` with its matching
`mmproj-LFM3-Omni-2B-Q8_0.gguf` and check `supportsVision` or `supportsAudio`
before sending media. Send a still image with `LlamaImageContent`, or pair
`LlamaAudioContent` containing WAV bytes with the text `Perform ASR in English.`
for transcription. Both passed on macOS arm64 CPU and Metal with
llamadart-native v1.3.0.
[Model and projector revisions](../maintainers/feature-validation#native-lfm3-chat).

### Inkling 2

Pair the Inkling 2 text GGUF with an `inkling2v` projector for the same model
variant. AtomicChat's `Inkling-2-Mini-AD-IQ1_S.gguf` and
`mmproj-Inkling-2-Mini-Q8_0.gguf` passed still-image OCR on macOS arm64 CPU
with llamadart-native v1.1.1-5. Pass the image as `LlamaImageContent` in a
user message. This quant still reasons at effort zero, so CPU OCR may need
more than 256 tokens to produce visible text. Set `GenerationParams(maxTokens: 512)`
for the tested OCR prompt. `ModelParams(flashAttention: FlashAttention.enabled)`
also completed that prompt within 256 tokens on the tested Mac.
[Artifact hashes and runnable check](../maintainers/feature-validation#native-inkling-2-mini-chat).

NVFP4 and MXFP8 describe checkpoint or quantization variants of the family.
Inkling rejects audio, video and typed tool-result content. Metal and Web
qualification is pending.

## LiteRT-LM bundle flow

```dart
final engine = await LlamaEngine.load(
  LlamaModel(ModelSource.path('/path/to/model.litertlm')),
);
```

A `.litertlm` model takes no projector: passing one throws
`LlamaUnsupportedException`, before any download when `ModelSource.format`,
the file name or a custom backend's fixed runtime identity identifies
LiteRT-LM. A rejected replacement leaves the loaded model ready to use.

Native LiteRT-LM accepts `LlamaImageContent` and `LlamaAudioContent` backed by
local paths or encoded media bytes. Remote image URLs and raw PCM
`Float32List` audio samples are rejected with `LlamaUnsupportedException`
before native generation because the current LiteRT-LM C message loader
expects a local `path` or base64 `blob`.

Native LiteRT-LM starts audio preprocessing on the selected backend (CPU when
NPU is selected). If that fails, it retries on CPU and keeps CPU audio for the
loaded model; with the GPU backend, the Gemma 4 E2B bundle resolves to GPU text
and vision with CPU audio.

### LiteRT-LM WebGPU images

Load a vision-capable bundle with `LiteRtLmModelParams(enableVision: true)`.
Use either text-history backend factory and `@litert-lm/core@0.21.0` or later
with a runtime that reports the resolved WebGPU vision encoder.

```dart
final engine = await LlamaEngine.load(
  LlamaModel(ModelSource.parse(modelUrl)),
  backend: LlamaBackend.withTextHistory(),
  params: const LiteRtLmModelParams(
    device: ComputeDevice.gpu,
    enableVision: true,
  ),
);
final session = ChatSession(engine);
await for (final chunk in session.create([
  LlamaImageContent(bytes: pngBytes),
  const LlamaTextContent('What color is the square?'),
])) {
  print(chunk.text);
}
```

Use encoded image bytes in user messages. PNG and JPEG were exercised on
headed Chrome 159 on macOS arm64, with Apple Metal WebGPU,
`@litert-lm/core@0.21.0` and `gemma-4-E2B-it-gpu.litertlm` from bundle
revision `c6a1202a829d`. The decoder also accepts BMP, GIF, TGA and Netpbm
(PNM). WebP decode fails. Video, image paths, URLs, raw RGB, tool-result
images and images passed to low-level `generate` throw
`LlamaUnsupportedException`.

Vision adds encoder memory and compiles WebGPU shaders at load.
`maxNumImages` reserves executor capacity. `maxVisionTokensPerImage`
requests the per-image token budget. Keep individual images and history
small: `ChatSession` estimates the text transcript without counting encoded
image tokens. The runtime enforces the context limit.

### LiteRT-LM WebGPU audio

Use either text-history backend factory and load an audio-capable WebGPU
bundle with `LiteRtLmModelParams(enableAudio: true)` on `@litert-lm/core@0.21.0`
or later. Check `await engine.supportsAudio` after loading. Send encoded WAV,
MP3 or FLAC bytes as `LlamaAudioContent(bytes: audioBytes)` in a user message.
Set `enableVision: true` as well to include images and audio in the same turn
or chat history. The GPU Gemma 4 E2B bundle supports both encoders.

Headed Chrome 159 on macOS arm64 with `@litert-lm/core@0.21.0` answered WAV,
MP3, FLAC and mixed turns on GPU Gemma 4 E2B revision `c6a1202a829d`. The
Wasm heap measured 1.53 GiB after audio-only requests and 1.77 GiB after a
mixed request with a 70-token image budget, below the 4 GiB wasm32 limit.

An explicit audio load throws `LlamaUnsupportedException` if the runtime
cannot verify GPU audio or the bundle constrains the audio encoder to CPU.
Web CPU, legacy backends and a simultaneous `loadMtp` request also throw.
Audio paths, raw PCM samples, tool-result media and audio sent to low-level
`generate` are unsupported. `SpeechToTextEngine` does not use LiteRT-LM Web.

The runtime counts audio tokens toward the context limit. The `ChatSession`
history estimate excludes audio and image tokens. An audio decode failure
throws `LlamaInferenceException` and rolls back that `ChatSession` turn.
Check clip length before sending, since near-empty or truncated clips can
produce a reply as if no audio was sent, without raising an error.

## Build multimodal message

Send image/audio input in a user message. Tool-result images and audio go in
`LlamaToolResultContent.content` when `LlamaEngineCapabilities.toolResultMedia`
reports the modality. Audio tool results require native llama.cpp and an
audio projector. See [tool-result media](./tool-calling#tool-result-media). Tool-role image/audio
parts, and image/audio siblings of `LlamaToolResultContent` under any role,
throw `LlamaUnsupportedException` in `create` and `chatTemplate` before
rendering or dispatch.

```dart
final message = LlamaChatMessage.withContent(
  role: LlamaChatRole.user,
  content: const [
    LlamaImageContent(path: '/path/to/image.jpg'),
    LlamaTextContent('Describe this image in one sentence.'),
  ],
);

final description = await engine.create([message]).text();
print(description);
```

On native `llama.cpp`, a request that carries image, audio or video parts and sets
`GenerationParams.thinkingBudget` or speculative decoding
(`speculativeDecoding` or `speculativeDecodingConfig`) throws
`LlamaUnsupportedException`; both are text-only there. Leave them unset for
media turns.

## Capability checks

Media embeddings use a separate contract from chat input. Use
`embedContent` / `embedContentBatch` with ordered `LlamaEmbeddingInput` parts,
and probe `await engine.embeddingCapabilities`. Chat vision/audio support does
not imply embedding support. See [Embeddings](./embeddings#ordered-content-inputs)
for model, projector, CPU/backend and batching requirements.

```dart
final capabilities = await engine.capabilities;
final supportsVision = capabilities.supportsVision;
final supportsAudio = capabilities.supportsAudio;
final supportsVideo = await engine.supportsVideo;
```

Always prefer these runtime checks over model-card assumptions. Read
`capabilities` again after loading or unloading a projector. With no
projector loaded, a GGUF model (native `llama.cpp` or WebGPU) rejects image
and audio parts with `LlamaUnsupportedException` instead of answering from the
text alone. A loaded projector can expose only a subset of the family-level
modalities, and on native `llama.cpp` input it has no encoder for (audio with
a vision-only projector, for example) is rejected the same way. The current
Gemma 4 E2B GGUF projector path in native `llama.cpp`
mtmd reports both vision and audio support; audio remains experimental
upstream. Web continues to rely
on the loaded bridge's runtime capability report.

Native `.litertlm` bundles process media themselves, without a projector.
`capabilities.supportsVision` and `supportsAudio` report the modalities the
bundle declares. A `false` does not block the request: a custom runtime
older than LiteRT-LM v0.18.0 can under-report bundles whose section types are not
lowercase ([litert-lm-native#60](https://github.com/leehack/litert-lm-native/issues/60)). `LlamaModel.projector` and `loadMultimodalProjectorSource` apply only
to GGUF models; the
`engine.supportsVision` and `engine.supportsAudio` getters report what
`capabilities` reports, for both formats.

`LlamaAudioContent` is generic audio input routed through normal generation; it
does not by itself provide a transcript contract. For typed transcription, see
[Speech to Text](./speech-to-text).

## Desktop video

Use `LlamaVideoContent` with a local file or encoded bytes on macOS, Linux or
Windows. Load the matching vision projector and use llamadart-native
`v1.2.0-3` or later with the desktop video session API. Install FFmpeg and
put both `ffmpeg` and `ffprobe` on the app's PATH. Desktop apps started
from a launcher can inherit a different PATH than an interactive shell.
The built-in backends on Android, iOS and Web, LiteRT-LM and older native
libraries throw `LlamaUnsupportedException` for video requests.

For LiteRT-LM, extract still frames and send them as `LlamaImageContent` in
a user message with a vision-capable bundle. The browser supports this with
[LiteRT-LM WebGPU images](#litert-lm-webgpu-images) or the
[llama.cpp WebGPU bridge](../platforms/webgpu-bridge) with a vision projector.

```dart
if (await engine.supportsVideo) {
  final message = LlamaChatMessage.withContent(
    role: LlamaChatRole.user,
    content: [
      LlamaVideoContent(path: 'clip.mp4', fps: 2, maxFrames: 24),
      const LlamaTextContent('What happens in this clip?'),
    ],
  );
  print(await engine.create([message]).text());
}
```

The [desktop video example](https://github.com/leehack/llamadart/blob/main/example/desktop_video.dart)
accepts the model, projector and clip paths and prints the model's reply.

On desktop llama.cpp, `supportsVideo` checks the vision projector, runtime and
both executable locations. Missing tools throw `LlamaUnsupportedException` and
name the missing executable. A sandboxed macOS app can report
`supportsVideo == true` because the probe finds the tools on PATH. App Sandbox
blocks launching those external tools, so video decoding throws
`LlamaUnsupportedException` with launch guidance. The installed media decoders
run with the app's OS permissions.

Gemma 4 video file and byte input passed with published `v1.2.0-3` on
macOS arm64, Linux arm64 and Windows x64 (Windows Server 2022, CPU). The
Windows run also covered Unicode paths, paths with spaces, missing tools and
process and temporary-file cleanup after cancellation, disposal and native
exit teardown.

The defaults are 4 fps, 256 sampled frames and 256 MiB of retained RGB and
soundtrack data per clip. A model can override the sampling rate and resize
frames. At 1920×1080 RGB and 4 fps the byte cap allows 43 frames, about
10.75 seconds without a soundtrack. A cap violation throws
`LlamaInferenceException`. When the decoder knows the frame count and
resolution, it suggests a shorter duration and lower `fps`. For example, a
30-second 1080p clip at 4 fps can usually fit at 10.5 seconds or with
`fps: 1.4` when the model honors the rate. The estimates allow for RGB
frames. A soundtrack also uses the decoded-data budget.
The native helper inserts model-specific timestamps and reads the soundtrack
for video templates that consume it, such as LFM3-Omni. A truncated file can
yield an answer from the portion FFmpeg decoded successfully.

Generation decodes the clip once per turn. A `ChatSession` context-budget check
decodes it separately to count actual multimodal tokens. Cancelling the session
subscription stops that turn's count or generation. To stop a standalone
`engine.chatTemplate(..., includeTokenCount: true)` count, call
`engine.cancelGeneration()` or await disposal. Unloading the model or
projector also stops active decoding. The native decoder checks cancellation
during subprocess reads and cleans up its children. `dart:io`'s `exit()`
skips native teardown and can leave FFmpeg running until it finishes. Await
engine disposal before calling it. Video tool-result parts are unsupported.

### Custom backend video

Import `package:llamadart/backend.dart` and implement
`BackendVideoRuntimeSupport` alongside `BackendMultimodalSupport`. Return
`true` for a loaded projector and runtime that can accept video. Return
`false` for unsupported video or `null` when support is unknown. Throw
`LlamaUnsupportedException` to surface a missing prerequisite on generation.
`engine.supportsVideo` reports `false` in all three cases.

The original `LlamaVideoContent` keeps its `fps` and `maxFrames`. It arrives
in `parts` for `generate` and `generateChatPrompt`, or inside `messages` for
`BackendNativeChatGeneration.generateChat`. Stop decoding when the backend's
generation stream subscription is cancelled or `LlamaBackend.cancelGeneration()`
is called.
As with images and audio, custom backend prompt counts and `ChatSession`
budgets count the rendered prompt with media placeholders. Enforce the actual
context limit in the backend using the projected media tokens.

## Web notes

- Web uses bridge runtime paths.
- Projector loading on web is URL-based; the accepted sources and rejected
  download options are listed under [GGUF projector flow](#gguf-projector-flow).
- Local file path media inputs are native-first; web flows use browser file
  bytes/URLs. `LlamaImageContent.url` is read only by the web bridge: native
  `llama.cpp` throws `LlamaUnsupportedException` for it, so download the image
  and pass its bytes. On the web, a relative URL resolves against the document
  in both bridge runtimes.
- LiteRT-LM WebGPU uses encoded user [images](#litert-lm-webgpu-images) and
  [audio](#litert-lm-webgpu-audio).

### LFM3-Audio on Web

Load [LFM3-Audio-2B Q4_K_M and its matching Q8_0 audio projector](https://huggingface.co/LiquidAI/LFM3-Audio-2B-GGUF/tree/02355c1a141e464a064f2ab2c276638dbcb7f38a)
from URLs after setting up the [Web bridge](../platforms/webgpu-bridge).
The model GGUF contains the tokenizer and chat template. Send encoded WAV bytes
as a user message and read the generated text.

```dart
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

Future<String> readWav(Uint8List wav, Uri modelUrl, Uri projectorUrl) async {
  final engine = await LlamaEngine.load(
    LlamaModel(
      ModelSource.path(modelUrl.toString()),
      projector: ModelSource.path(projectorUrl.toString()),
    ),
    params: const ModelParams(
      contextSize: 2048,
      preferMemory64: true,
      modelBytesHint: 1403437856,
    ),
  );
  try {
    if (!(await engine.capabilities).supportsAudio) {
      throw LlamaUnsupportedException('Load an audio-capable projector.');
    }
    final reply = await engine.complete([
      const LlamaChatMessage.fromText(
        role: LlamaChatRole.system,
        text: 'Perform ASR in English.',
      ),
      LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: [LlamaAudioContent(bytes: wav)],
      ),
    ], params: const GenerationParams(temp: 0, maxTokens: 48));
    return reply.text;
  } finally {
    await engine.dispose();
  }
}
```

`modelBytesHint` gives Chromium the combined model and projector size so it
can use JS-backed staging for this memory64 load.

Qualified in headless desktop Chrome 159 on an Apple M4 Max with the bridge
assets identified in the receipt. Direct and worker runtimes matched native
CPU output on wasm32 and memory64, with CPU Wasm and hardware WebGPU. The
fixture was short, mono 16 kHz PCM WAV. Other browsers, audio formats and model
variants are unqualified by this run. See [model hashes and test setup](../maintainers/feature-validation#lfm3-audio-web-chat).

An audio request without a loaded projector throws
`LlamaUnsupportedException`. A projector URL that returns 404 throws
`LlamaModelException`. Malformed audio bytes throw `LlamaInferenceException`,
and Web audio in tool results throws `LlamaUnsupportedException`.
This path returns chat output. For typed transcription, live input and their
runtime requirements, see [Speech to text](./speech-to-text).

## Tuning notes

- The Wuffs decoder in native llama.cpp `v1.3.0` and the
  [pinned Web bridge](../platforms/webgpu-bridge#pinned-bridge-assets) accepts
  BMP, GIF, JPEG, Netpbm (PNM), PNG, and TGA. Convert PSD, Radiance HDR, and
  Softimage PIC before sending them to the engine. On desktop llama.cpp
  `v1.2.0-3+`, WebP images require `ffmpeg` and `ffprobe` on PATH and
  permission to launch them. A WebP decode failure, including unavailable
  tools, throws `LlamaInferenceException` for the image part.
- Start with smaller images or audio inputs before changing backend settings.
- Native llama.cpp reports a `LlamaInferenceException` for a missing,
  unreadable, empty, or undecodable image or audio file. The error identifies
  the failed part without exposing its local path. Check the file and its
  encoding, then retry the request.
  From `llamadart-native v1.2.0-1` onward, video data sent as image or audio content
  also fails with a decode error. Extract image frames before submitting video.
- The example chat app caps picked image inputs to a `384px` max edge before
  staging them, but direct `LlamaImageContent(...)` usage does not resize media
  for you.
- Projector load success does not imply every modality is available. Re-check
  `capabilities.supportsVision` / `supportsAudio` after loading `mmproj`.
- Keep context and generation budgets tighter than your text-only defaults.
- With a projector whose images llama.cpp decodes with non-causal attention
  (Gemma 3 and Gemma 4 other than E2B and E4B, among others), an image
  should fit `ModelParams.microBatchSize` (512 tokens by default). A larger
  one throws `LlamaInferenceException` naming the size to load the model
  with, or, when `batchSize` equals `microBatchSize`, is decoded in several
  batches with a logged warning and possibly lower accuracy
  ([Image input exceeds `n_ubatch`](../troubleshooting/common-issues#image-input-exceeds-n_ubatch)).
- Follow-up turns after an image can still overflow the active context window if
  conversation history grows too large.
- If multimodal is unstable on GPU, establish a working CPU baseline first.
- For broader tuning workflow and diagnostics guidance, see
  [Performance Tuning](./performance-tuning).
