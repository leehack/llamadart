# llamadart CLI Chat Example

For EG2 text retrieval with task/title formatting and a shared 256-component
query/corpus space, run `dart run bin/llamadart_embedding_retrieval_example.dart
<path/to/embeddinggemma-2-BF16.gguf>`. This CPU example downloads no model.
The EG2 profile is an explicit compatibility assertion; quantized models need
independent retrieval qualification. The existing embedding CLI remains raw.

A clean, organized CLI application demonstrating the capabilities of the `llamadart` package. It supports both interactive conversation mode and single-response mode.

For native diffusion language models, run `dart run
bin/llamadart_diffusion_example.dart <model.gguf> <instruction>` with a local
diffusion GGUF. The default llamadart-native v1.2.0-8 bundle includes diffusion
ABI 1. The example prints denoising progress and the final reply.

For native cross-encoder reranking, run `dart run bin/llamadart_reranking_example.dart
<path/to/reranker.gguf>`. This CPU example loads local weights, probes RANK
pooling and prints candidate documents by the native classifier score.

For model-free lifecycle ownership across text and attached speech engines, run
`dart run bin/llamadart_engine_lifecycle_example.dart`. It inspects unloaded
capabilities and closes dependants before their underlying engine. No weights
are loaded; normal Dart build hooks can still prepare native assets.

To synthesize a WAV file with Qwen3-TTS, LFM3-Audio, Soprano, Chatterbox,
Pocket TTS, Kokoro or VoxCPM2, run `dart run bin/llamadart_text_to_speech_example.dart -m
<model.gguf> -p <mmproj.gguf> -a pocket-tts --voice vera`. It prints the
listed voices; `--speaker` clones a WAV, and Chatterbox Multilingual needs
`--sequences 2`. Ctrl-C cancels the synthesis.

For native live PCM speech recognition on llama.cpp (Voxtral Realtime or
LFM3-Audio), run `dart run bin/llamadart_live_asr_example.dart <model.gguf>
<mmproj.gguf> <audio.f32le>` (pass `--qwen-windowed` to opt into bounded 8 s
windowed live input on Qwen3-ASR). It streams mono 16 kHz little-endian float32
PCM incrementally and renders confirmed deltas plus replaceable pending text.
Pass `-` in place of `<audio.f32le>` to read PCM from stdin. Ctrl-C cancels the
session.

For whole-file transcription on native llama.cpp, run
`dart run bin/llamadart_whole_file_asr_example.dart voxtral <model.gguf>
<mmproj.gguf> <audio.wav>` or select `granite-speech` with the corresponding
model and projector. See the
[speech-to-text guide](https://llamadart.leehack.com/docs/guides/speech-to-text#transcribe-a-file-with-voxtral-or-granite-speech)
for the model pairs.

## Features

- **Interactive Mode**: Have a back-and-forth conversation with an LLM in your terminal.
- **Single Response Mode**: Pass a prompt as an argument for quick tasks.
- **Automatic Model Management**: Accepts local paths, HTTP(S) URLs, and `hf://` Hugging Face model sources, then resolves remote sources through the package-managed cache.
- **Platform Cache Defaults**: Remote model URLs use `DefaultModelDownloadManager`, so desktop/server runs share the per-user `llamadart` model cache while explicit local paths are loaded directly.
- **Backend Optimization**: Defaults to GPU acceleration (Metal/Vulkan) when available on desktop and CPU for Android llama.cpp. An explicit backend such as OpenCL can use a supported registered GPU even when Android also registers a Qualcomm or Imagination (PowerVR) proprietary Vulkan device. OpenCL throws `LlamaUnsupportedException` on Adreno 750, where the upstream kernels can produce incorrect output. Use the default CPU route on that GPU. When the Vulkan guard refuses a load, explicit GPU requests throw and automatic GPU attempts fall back to CPU with a warning.
- **LoRA Adapters**: Load one or more compatible llama.cpp adapters with repeated `--lora` flags. Current native LiteRT-LM advanced engines reject initial text adapters.
- **Structured Output**: Pass `--grammar` for GBNF-constrained generation.
- **Tool Calling Test Mode**: Enable `--tool-test` to exercise function-calling flow. LFM2 Python-style calls use declared `ToolParam` types; declare strings as strings to preserve values such as `False` and copied backslashes. Tool markers inside LFM2 reasoning stay in reasoning rather than becoming tool requests.
- **Sampling Controls**: Tune `--temp`, `--top-k`, `--top-p`, and `--penalty`.
- **Embedding Demo**: Includes a dedicated embedding CLI example.
- **SQLite Vector Demo**: Stores embeddings in SQLite and runs nearest-neighbor search with `sqlite_vector`.
- **Decision Model Demo**: Triages a support ticket with a Laya decision model through `DecisionEngine`. Run `dart run bin/llamadart_decision_task_example.dart /path/to/laya.gguf /path/to/laya-head.safetensors` for typed task completion and cooperative Ctrl-C cancellation. Once dispatched, cancellation waits for backend work to finish.
- **Image Generation Demo (experimental)**: Writes a PNG with SDXS, SD-Turbo or a desktop model (SDXL-Lightning, FLUX.1-schnell, SD 3.5 Large Turbo, Z-Image-Turbo) through `ImageGenerationEngine`, with progress and Ctrl-C cancellation.

For a native `.litertlm` chat bundle, a Gemma 4 model-type declaration selects
Gemma 4 chat parsing even if the filename matches Gemma 2, 3, or 3n.

After loading a model, check `await engine.capabilities` before enabling
optional controls. Native `supportsThinkingBudget` requires the runtime's
reasoning-budget export. Native `mtp` can use an external `draftModel`;
in-file MTP requires an MTP head and `ModelParams(loadMtp: true)`.
Other external-draft strategies throw `LlamaArgumentException` at generation
start if `draftModel` is missing.

For an RGB upscaling example, see the
[image upscaling guide](https://llamadart.leehack.com/docs/guides/image-upscaling).
Pass an ESRGAN or PixelShuffle MoSR weights file. On Linux and Windows x64,
select Vulkan with `ComputeDevice.gpu`.

## Inspect Android LiteRT-LM NPU placement

When a native Android app loads a `.litertlm` model with
`ModelParams(device: ComputeDevice.npu)`, inspect the report after consuming
the response stream:

```dart
final placement = (await engine.getLoadReport())?.liteRtLmNpuPlacement;
if (placement?.turn == LiteRtLmNpuTurnPlacement.participated) {
  print('Turn ${placement?.turnId} used the NPU for some primary-model work.');
}
```

A request that ends before native send reports `turn: none` and `turnId: null`.
A rejected overlapping request leaves the active turn and its ID visible.

This requires NPU placement ABI 1 from litert-lm-native `v0.20.0-1` or newer,
a compatible Android arm64 device and model, and one vendor dispatcher in the
app's extracted native library directory. The pinned runtime provides this
ABI. Call `probeLiteRtLmNpuDispatch()` before downloading the model. An older custom runtime, initialization without admission, or a
completed turn without confirmed participation throws
`LlamaUnsupportedException`. With turn-progress ABI 1 (`v0.20.0-2`), the chat
stream yields text after observed NPU participation. Await the stream to
completion to receive the terminal placement result or error.

## Package the OpenVINO sidecar on Linux x64

Add this build-time opt-in to the example's `pubspec.yaml` to inspect the
packaged sidecar in a `dart build cli` output. In your app, call
`probeLlamaCppOpenVino()` before loading with
`LlamaCppModelParams(device: ComputeDevice.npu, openVinoCacheDir: ...)`.
The example's default model load uses CPU or Vulkan. Intel NPU hardware
qualification is pending in [#2554](https://github.com/leehack/llamadart/issues/2554).

```yaml
hooks:
  user_defines:
    llamadart:
      llamadart_native_backends:
        platforms:
          linux-x64: [cpu, vulkan, openvino]
```

Native LiteRT-LM `v0.20.1` exposes `usage` on the final chat chunk and
`rawGenerationUsage(stream)` after raw generation completes.

## Usage

Custom Jinja chat templates accept `\xHH` string escapes. Use
`engine.chatTemplate(...)` to inspect the rendered prompt before generation;
see [chat templates](https://llamadart.leehack.com/docs/guides/chat-template-and-parsing).

For a reproducible date in a ChatML prompt, run
`dart run bin/llamadart_template_time_example.dart /path/to/chatml-model.gguf`.
It uses `TemplateTimeChatSession` with January 2, 2026 and an explicit ChatML
template containing `strftime_now`. Use a ChatML-compatible model. Each
request snapshots the session clock for context budgeting and generation;
set `templateNow` to `null` to return to the normal clock.

To try an imported JSON Schema with nested array arguments, run:

```bash
dart run bin/llamadart_schema_tool_example.dart /path/to/model.gguf
```

It runs a bounded tool loop and prints the tool result and answer. Use a GGUF
whose template selects a supported JSON tool format (generic JSON fallback,
Hermes or Mistral Nemo JSON). Unsupported formats and runtimes fail explicitly;
see the [schema subset](https://llamadart.leehack.com/docs/guides/tool-calling#import-a-json-schema).

For fill-in-the-middle code completion on a native CPU FIM GGUF, run
`dart run bin/llamadart_infill_example.dart /path/to/fim-model.gguf`; see
[infill](https://llamadart.leehack.com/docs/guides/generation-and-streaming#fill-in-the-middle-infill).

For native LiteRT-LM JSON Schema output with an existing Qwen3 or Gemma 4
`.litertlm` bundle on macOS arm64, run
`dart run bin/llamadart_litert_json_example.dart /path/to/model.litertlm`; see
[structured output](https://llamadart.leehack.com/docs/guides/generation-and-streaming#structured-json-output).

Tool results are text or JSON here. A tool's images and audio go in
`LlamaToolResultContent.content` or a handler's `LlamaToolOutput` when
`LlamaEngineCapabilities.toolResultMedia` reports the modality. Native llama.cpp
needs a projector for that modality and a Hermes-style, Qwen XML or Gemma 4
template. For audio, pass a local path, encoded bytes or raw PCM samples.
Image/audio parts in tool-role messages or alongside `LlamaToolResultContent` throw
`LlamaUnsupportedException`.

Await engine disposal before ending a session. A native host calling C
`exit()` must also join other native workers and shut down its Dart isolates
or Flutter engine first; a worker kill request can leave native work running.

First, ensure you have the Dart SDK installed.

### 1. Install Dependencies

```bash
dart pub get
```

### 2. Run Interactive Mode (Default)

This uses a default Hugging Face source, downloads it on first run, and reuses
the package-managed cache on later runs.

```bash
dart run
```

Default model source:

```text
hf://unsloth/Qwen3.5-0.8B-GGUF/Qwen3.5-0.8B-Q4_K_M.gguf
```

### 3. Run with a Specific Model

You can provide a local path, an HTTP(S) URL, or an `hf://` Hugging Face source.

```bash
dart run bin/llamadart_basic_example.dart \
  -m "hf://unsloth/SmolLM2-135M-Instruct-GGUF/SmolLM2-135M-Instruct-Q2_K.gguf"
dart run bin/llamadart_basic_example.dart -m "path/to/model.gguf"
```

### 4. Single Response Mode

Useful for scripting or quick queries.

```bash
dart run bin/llamadart_basic_example.dart \
  -p "What is the capital of France?"
```

Reasoning is off by default so small reasoning models answer within the token
budget. Add `--thinking` to let the model reason first; the reasoning prints
ahead of the answer.

For Liquid AI's LFM3-1.7B Q4_K_M GGUF, try a reasoning prompt with the
embedded template:

```bash
dart run bin/llamadart_basic_example.dart \
  -m /models/LFM3-1.7B-Q4_K_M.gguf --thinking --temp 0 \
  -p 'What is 17 + 25? Give only the number.'
```

For Inkling 2 Mini text and still-image examples on macOS arm64 CPU, see
the [pinned GGUF pair and runnable checks](https://llamadart.leehack.com/docs/maintainers/feature-validation#native-inkling-2-mini-chat).

### 5. Embedding Example

Generate one or more embedding vectors from text input.

The CLI keeps the string embedding API. Code can also use ordered content:

```dart
Future<List<double>> embedOrderedText(LlamaEngine engine) async {
  final capabilities = await engine.embeddingCapabilities;
  if (!capabilities.text) {
    throw LlamaUnsupportedException('The loaded runtime cannot embed text.');
  }
  return engine.embedContent(
    LlamaEmbeddingInput([const LlamaTextContent('hello world')]),
  );
}
```

Image/audio embeddings are available only when `embeddingCapabilities` reports
them: native llama.cpp with EmbeddingGemma-2 and its projector, Web llama.cpp with
bridge assets v0.1.64+, or a LiteRT-LM embedding bundle loaded with
`LiteRtLmModelParams(embeddingEngine: true)` on native CPU (see
[LiteRT-LM image embeddings](#litert-lm-image-embeddings)). Chat media support does
not enable them. `LiteRtLmModelParams.embeddingEngine` is LiteRT-LM-only; GGUF
loaders reject true.

By default, embedding CLIs use
`ggml-org/embeddinggemma-300M-GGUF` (`embeddinggemma-300M-Q8_0.gguf`). Use
`--model` to point to a different embedding GGUF.

```bash
dart run bin/llamadart_embedding_example.dart -i "hello world" -i "rag"
```

For quick retrieval-style experiments, pass a query first and candidate strings
after it:

```bash
dart run bin/llamadart_embedding_example.dart \
  -i "how do I improve embedding throughput?" \
  -i "Increase maxParallelSequences for wider embedding batches." \
  -i "Tune batchSize and ubatchSize together."
```

For closer `llama.cpp` parity, force CPU and align runtime knobs:

```bash
dart run bin/llamadart_embedding_example.dart \
  --cpu --ctx-size 2048 --threads 12 --threads-batch 12 \
  --batch-size 2048 --ubatch-size 2048 --max-seq 2 \
  -i "hello world" -i "semantic search"
```

The embedding CLI prints runtime backend, dimensions, and a value preview for
each input vector.

Embedding CLI flags (`bin/llamadart_embedding_example.dart`):

- `-m, --model`: Path or URL to GGUF model.
- `-i, --input`: Input text (repeat for batch embedding).
- `--[no-]normalize`: Toggle L2 normalization.
- `--cpu`: Force CPU backend.
- `--ctx-size`: Context size.
- `--threads`: Decode threads.
- `--threads-batch`: Batch threads.
- `--batch-size`: `n_batch` override.
- `--ubatch-size`: `n_ubatch` override.
- `--max-seq`: `n_seq_max` override for parallel embedding slots.

### 6. SQLite Vector Search Example

Run a complete local retrieval flow: generate embeddings with `llamadart`,
store them in SQLite as vectors, and query nearest matches with
`sqlite_vector`.

```bash
dart run bin/llamadart_sqlite_vector_example.dart \
  -q "How do I improve embedding throughput?" \
  -d "Increase maxParallelSequences for wider embedding batches." \
  -d "Tune batchSize and ubatchSize together." \
  -d "Use benchmark sweeps to compare sequential and batch throughput."
```

SQLite vector CLI highlights (`bin/llamadart_sqlite_vector_example.dart`):

- Auto-loads SQLite vector extension (`sqlite_vector`).
- Creates a `documents` table with an `embedding` BLOB column.
- Initializes vector search with `vector_init(...)`.
- Supports exact `vector_full_scan(...)` and optional quantized ANN mode via
  `--quantized` (`vector_quantize_scan(...)`).
- Prints both raw distance and translated similarity/relevance labels.
- Supports `--db <path>` to persist the database instead of using memory.

Quantized mode example:

```bash
dart run bin/llamadart_sqlite_vector_example.dart \
  --quantized --top-k 5 \
  -q "How do I improve embedding throughput?" \
  -d "Increase maxParallelSequences for wider embedding batches." \
  -d "Tune batchSize and ubatchSize together."
```

Quantized quality-check example (compare ANN vs exact recall):

```bash
dart run bin/llamadart_sqlite_vector_example.dart \
  --quantized --compare-exact --quantized-qtype INT8 \
  --quantized-max-memory 64MB --top-k 5 --min-similarity 0.45 \
  -q "How do I improve embedding throughput?" \
  -d "Increase maxParallelSequences for wider embedding batches." \
  -d "Tune batchSize and ubatchSize together."
```

How to translate result values:

- Lower `distance` is always better.
- With default `--normalize` (COSINE metric), similarity is approximately
  `1 - distance` (clamped to `[-1, 1]`).
- Without normalization (`L2` metric), similarity is shown as
  `1 / (1 + distance)` for quick intuition.
- `relevance` buckets (`very-high`, `high`, `medium`, `low`, `very-low`) are
  convenience labels derived from similarity.
- `--min-similarity` filters low-confidence rows from printed output.
- `--compare-exact` prints `recall@k` and distance deltas for quantized vs exact
  search quality.
- `--quantized-qtype` (`UINT8`, `INT8`, `1BIT`) and
  `--quantized-max-memory` tune quantization behavior.

### 7. Decision Model Example

Triage a support ticket with a Laya decision model: a `department` choice, an
`urgency` score and a `refund` yes/no question, answered by `DecisionEngine`
without generating text. The questions are typed keys (`ChoiceKey.enumOf` over
a `Department` enum, `ScoreKey.of` and `NoulKey.of`), and each answer is read
with `result.answerOf(key)`. See the
[Decision Models guide](https://llamadart.leehack.com/docs/guides/decision-models)
for the API. Its
[single-GGUF example](https://llamadart.leehack.com/docs/guides/decision-models#load-vllm-d3-and-pplx-decider-ggufs)
uses the same question types with vLLM d3 or pplx-decider on native llama.cpp.
See the [Nemotron example](https://llamadart.leehack.com/docs/guides/decision-models#load-a-nemotron-35-decision-gguf)
for Nemotron 3.5 Decision on the same API.

```bash
dart run bin/llamadart_decision_example.dart
```

On first run it downloads `laya-Q8_0.gguf` (421 MB) and
`laya-head.safetensors` (106 MB) from `fr0stbit3/laya-gguf` at revision
`ce2afdc0a8766af56a29a22dcf4a781e1f5c7d3c` into the package-managed cache, and
reuses them on later runs.
The example prints `confidence` and, when supplied by the model,
`actProbability`. The `--json` flag adds the `{model, answers, usage}` response.

```bash
dart run bin/llamadart_decision_example.dart --json \
  --state "The app crashes on login since the last update."
dart run bin/llamadart_decision_example.dart \
  --state '{"from": "ops@globex.io", "body": "Checkout returns 503."}'
```

`laya-Q8_0.gguf` can change decisions compared with Laya; see the guide's
[accuracy section](https://llamadart.leehack.com/docs/guides/decision-models#accuracy-and-speed).
To use the official
[`convaiinnovations/laya`](https://huggingface.co/convaiinnovations/laya)
checkpoint as the head, pass its config too:

```bash
dart run bin/llamadart_decision_example.dart \
  --head path/to/model.safetensors \
  --config path/to/rl_agent_config.json
```

Decision CLI flags (`bin/llamadart_decision_example.dart`):

- `-m, --model`: Backbone GGUF as a local path, HTTP(S) URL, or `hf://` source.
- `--head`: Decision head safetensors, in the same forms.
- `--config`: `rl_agent_config.json` for a head without `laya.config` metadata.
- `-s, --state`: Ticket to triage: text, or a JSON object or array.
- `--cpu`: Run the backbone and head on the CPU.
- `--threads`: CPU threads for the encoder and head
  (`ModelParams.numberOfThreadsBatch`; `0` keeps the default).
- `--json`: Also print the Laya response JSON.

### 8. Image Generation Example (experimental)

Generate a PNG with `ImageGenerationEngine` and the opt-in `stable_diffusion`
runtime. This example's `pubspec.yaml` opts in:

```yaml
hooks:
  user_defines:
    llamadart:
      llamadart_native_runtimes: [llama_cpp, stable_diffusion]
```

Unset, the key bundles `llama_cpp` and `litert_lm`; a list replaces those
defaults. This package keeps LiteRT-LM out of its checked-in list so GGUF chat
and image runs skip that download (add `litert_lm` back for
[LiteRT-LM image embeddings](#litert-lm-image-embeddings)); `all` ships every
runtime published for the target, and `[stable_diffusion]` images only.

The first run downloads the runtime (40 to 70 MB) through the build hook.
`ImageGenerationEngine.load` then downloads the files this example pins for
the preset in `lib/services/image_cli_options.dart`, unless a flag names a
local file: for SDXS the 683 MB checkpoint from
`concedo/sdxs-512-tinySDdistilled-GGUF`, into the package-managed cache,
which later runs reuse. The engine assigns each file its role from its
header; the preset sets the request's size, steps and guidance.

In an app, use `estimateImageGenerationMemoryBytes` with the preset's total
file size before downloading. Catch `LlamaImageMemoryException` around
`ImageGenerationEngine.load` to offer a smaller preset and show
`requiredBytes` and `availableBytes`.

```bash
dart run bin/llamadart_image_example.dart \
  -p "a red fox in autumn leaves" --seed 42 -o fox.png
```

SD-Turbo (2.0 GB) with the TAESD decoder, four steps:

```bash
dart run bin/llamadart_image_example.dart --preset sd-turbo --taesd default \
  --steps 4 -p "a lighthouse at dusk" -o lighthouse.png
```

The desktop presets generate 1024x1024 images and download 7 to 12 GB of
pinned files; they need a desktop GPU or a Mac with 16 GB or more (FLUX.1 and
SD 3.5 want 24 GB). SDXL-Lightning with the TAESDXL decoder:

```bash
dart run bin/llamadart_image_example.dart --preset sdxl-lightning \
  --taesd default -p "a red fox in autumn leaves" -o fox.png
```

Progress prints the files together while they download or load from the
cache, then per phase (`encodingPrompt`, `sampling 1/4`, `decoding`). Ctrl-C
cancels the download, or the generation before its next sampling step, and
exits with code 130. It runs on macOS, Linux and Windows x64 hosts (x64 CPUs need AVX2,
FMA, F16C and BMI2); elsewhere, or when the runtime is not bundled, it exits
with code 2 and the reason.

For Flutter iOS consumers, SDXS on Metal requires the runtime's intrinsic
tiny-decoder context policy. The pinned runtime supplies it through the v2
wrapper. Full-VAE Metal paths use the runtime's graph split. CPU generation
and `ImageModelPlacement(vaeOnCpu: true)` remain available.

The local-only `test/image_ios_decoder_policy_e2e_test.dart` uses existing
`LLAMADART_SDXS_MODEL` and `LLAMADART_SD_TURBO_MODEL` GGUF paths. On a Metal
host it exercises the production engine and worker, overriding only the OS
label to select iOS admission: old-runtime refusal and CPU VAE placement,
plus unchanged/refreshed SDXS and full-VAE replacement refusal when the
runtime provides the policy. It does not qualify a physical iPhone.

Image CLI flags (`bin/llamadart_image_example.dart`):

- `--preset`: `sdxs` (default), `sd-turbo`, `sdxl-lightning`,
  `flux1-schnell`, `sd35-large-turbo` or `z-image-turbo`.
- `-m, --model`: Checkpoint, or the diffusion model of a split preset, as a
  local path, HTTP(S) URL, or `hf://` source; defaults to the pinned file for
  the preset.
- `--taesd`: Tiny autoencoder decoder, in the same forms, or `default` for
  the preset's pinned one (`taesd`, `taesdxl`, `taef1` or `taesd3`). Not for
  `sdxs` or `z-image-turbo`. SD 3.5 Large Turbo uses TAESD3 unless `--vae`
  names a VAE, since the SD 3.5 VAE repository is gated.
- `--vae`, `--clip-l`, `--clip-g`, `--t5xxl`, `--llm`: Override a pinned file
  of a desktop preset; a preset rejects a role it does not take.
- `-p, --prompt`: Prompt (required). `--negative`: negative prompt.
- `--width`, `--height`: Multiples of 8 from 64 to 2048 (default `512`, or
  `1024` for the desktop presets).
- `--steps`, `--guidance`: Override the preset (SDXS and SD-Turbo default to
  1 step at guidance 1; the desktop presets to 4 steps, or 8 for
  Z-Image-Turbo, at guidance 1).
- `--seed`: Seed; random when omitted, and printed either way.
- `--count`: Images to generate; later files get `-1`, `-2` suffixes.
- `-o, --out`: PNG path (default `image.png`).
- `--device`: `auto`, `cpu` or `gpu`. `--threads`: CPU threads (`0`: all
  physical cores).
- `--vae-tile`: Decode in square tiles of this many pixels, a multiple of 64,
  to lower the decoder's peak memory (`ImageVaeTiling`); off by default.
  `--vae-tile-overlap`: their overlap, from 0 to 0.5 (default 0.5).
  Requires the pinned runtime, an SD 2.x checkpoint with embedded full VAE or
  TAESD, and CPU/Metal. SD-Turbo is measured; other accepted SD 2.x checkpoints
  and phones are unmeasured. Other model/decoder/backend recipes are refused.

- `--conditioning-cache-size`: Retained prompt-conditioning entries, from 0
  to `2147483647`; `0` disables reuse, and omission preserves the native
  default of 4. This is an entry limit, not a byte limit or approximation
  cache. For example, add `--conditioning-cache-size 0` to any image command.

With model files on disk, the local-only test runs real generation, including
determinism, cancellation and the one-generation-at-a-time guard:

```bash
LLAMADART_SDXS_MODEL=/models/sdxs-512-tinySDdistilled_Q8_0.gguf \
LLAMADART_SD_TURBO_MODEL=/models/sd_turbo-f16-q8_0.gguf \
LLAMADART_TAESD=/models/taesd.safetensors \
  dart test --run-skipped -t local-only test/image_generation_e2e_test.dart
```

The same suite compares disabled/default/one-entry conditioning caches on
CPU and the automatic device using SDXS and SD-Turbo's full VAE. It requires
exact pixels for repeated and changed prompts, eviction, cancellation/reuse,
and disposal/reload, and verifies native cache-hit messages. Select just
these cases with `--name 'conditioning cache'`.

Set `LLAMADART_IMAGE_SPLIT_MODEL` to a split model's local files, comma
separated in any order (such as FLUX.1-schnell's transformer, `ae`, CLIP-L
and T5-XXL), to check that the engine assigns their roles and generates.
Set `LLAMADART_IMAGE_HF_CACHE` to a cache directory to also load SDXS
from its pinned Hugging Face file through `ImageGenerationEngine.load` (683 MB on the first run) and
check that the next load reuses the cache.

To compare containers without downloading models, supply comma-separated local
files with **identical tensor values**, baseline first:

- FP8 image weights load as F16 on Metal with the pinned
  stable-diffusion-native v0.5.0 runtime. The engine checks the runtime ABI
  before creating a context for any device. CPU selection preserves
  native dtype admission and does not qualify every FP8 model
  ([#1446](https://github.com/leehack/llamadart/issues/1446)). To check Metal
  with an existing FP8 SD-Turbo model, set `LLAMADART_IMAGE_FP8_MODEL` and run
  `dart test --run-skipped -t local-only test/image_fp8_metal_e2e_test.dart`.
- For a bounded FP8 CPU generation check with an existing model, set
  `LLAMADART_IMAGE_FP8_MODEL` and run
  `dart test --run-skipped -t local-only test/image_fp8_cpu_e2e_test.dart`.
  It verifies the pinned runtime, FP8 header, CPU generation and disposal,
  and records model/output hashes; `LLAMADART_IMAGE_OUTPUT_DIR` saves artifacts.
- `LLAMADART_IMAGE_CHECKPOINT_FORMATS`: a GGUF/Safetensors baseline followed
  by compatible checkpoint variants. Candidates use an explicit checkpoint role.
- `LLAMADART_TAESD_FORMATS`: a full TAESD baseline followed by compatible
  Safetensors/PyTorch variants; every decoder uses the explicit `taesd` role.

Set `LLAMADART_SD_TURBO_MODEL` and `LLAMADART_TAESD` as above, then run:

```bash
dart test --configuration test/image_generation_smoke.yaml -t local-only \
  test/image_generation_e2e_test.dart --name 'containers preserve CPU pixels'
```

The checks compare exact 128x128 one-step CPU output and dispose between loads.

For complete-checkpoint qualification with fixed per-file SHA-256 identities,
automatic/explicit GGUF/Safetensors roles, explicit tensor-only PyTorch roles,
and mandatory independent C references, use the maintained root scenario:

```bash
LLAMADART_IMAGE_CONTAINER_REFERENCES=/local/native-reference-outputs \
  dart run tool/testing/run_local_e2e.dart --scenario image-container-formats \
  --model-path /local/complete-checkpoints.json --dry-run
```

Run that command from the repository root, then remove `--dry-run`. The manifest
is a JSON array of `{ "id": "short-id", "path": "/local/file", "sha256": "..." }`;
add `"auto": false` for PyTorch inputs that require explicit roles. Each
reference is `<id>.ppm`. The [maintainer recipe](https://github.com/leehack/llamadart/blob/main/doc/image_weight_formats.md)
provides pinned inputs, tensor-only fixture producers and direct-C commands.
No model bytes are included or fetched. The current complete-checkpoint result
covers SD-Turbo F16/macOS arm64 CPU; other models and hardware need qualification.
Use trusted files; these tests never execute Python checkpoint code. Component
success does not qualify a full checkpoint or other architectures/platforms.

Another local-only test checks that a program ending with a llama.cpp or
image model still loaded, by returning from `main` or by throwing, exits
normally instead of aborting on macOS Metal:

```bash
LLAMADART_EXIT_GGUF=/models/stories15M.gguf \
LLAMADART_SDXS_MODEL=/models/sdxs-512-tinySDdistilled_Q8_0.gguf \
  dart test --run-skipped -t local-only test/end_with_model_loaded_e2e_test.dart
```

## Options

- `-m, --model`: Local path, HTTP(S) URL, or `hf://` Hugging Face source for a GGUF model.
- `-l, --lora`: Local path, HTTP(S) URL, or `hf://` source for a LoRA adapter. Can be set multiple times.
- `-p, --prompt`: Prompt for single response mode.
- `-i, --interactive`: Start in interactive mode (default if no prompt provided).
- `-g, --log`: Enable native engine logging output (defaults to off).
- `-G, --grammar`: GBNF grammar string for constrained output.
- `-t, --tool-test`: Enables sample `get_weather` tool-calling flow.
- `--temp`: Temperature (default `0.7`).
- `--top-k`: Top-k sampling (default `20`).
- `--top-p`: Top-p sampling (default `0.8`).
- `--penalty`: Repeat penalty (default `1.0`).
- `-h, --help`: Show help message.

## Tests

Run the basic app test suite with:

```bash
dart test
```

## Project Structure

- **`bin/llamadart_basic_example.dart`**: The CLI entry point and user interface logic.
- **`bin/llamadart_embedding_example.dart`**: Embedding-only CLI entry point.
- **`bin/llamadart_sqlite_vector_example.dart`**: SQLite vector retrieval CLI example.
- **`bin/llamadart_decision_example.dart`**: Decision model CLI example.
- **`lib/services/decision_cli_options.dart`**: Decision CLI flags and pinned model sources.
- **`bin/llamadart_image_example.dart`**: Image generation CLI example.
- **`lib/services/image_cli_options.dart`**: Image CLI flags, and each preset's pinned files and settings.
- **`lib/services/decision_ticket_triage.dart`**: Typed ticket question keys and answer formatting.
- **`lib/services/llama_service.dart`**: High-level wrapper for the `llamadart` engine.
- **`lib/services/model_service.dart`**: Handles model downloading and path verification.
- **`lib/models.dart`**: Data structures for the application.

### LiteRT-LM image embeddings

`example/basic_app/pubspec.yaml` omits `litert_lm` from its checked-in
`llamadart_native_runtimes` list so GGUF and image runs skip that download.
Before running this example, add `litert_lm` in `pubspec.yaml` (or set `all`)
and run `dart pub get`:

```yaml
hooks:
  user_defines:
    llamadart:
      llamadart_native_runtimes: [llama_cpp, litert_lm, stable_diffusion]
```

Then supply an existing embedding bundle with vision encoder/adapter sections
and a local PNG/JPEG. This example selects the separate native CPU embedding
engine, which runs on macOS arm64, iOS arm64, Android arm64 (verified on a
Galaxy S24 without SME and on arm64 emulators), Linux x64 and arm64, and Windows
x64; native GPU, Android x86_64 and LiteRT-LM Web embeddings are unavailable.

```bash
dart run bin/llamadart_litert_embedding_example.dart /path/model.litertlm /path/image.png
```

### Seamless SDXS texture recipe

Use `SeamlessImageGenerationRequest(circularX: true, circularY: true, ...)`
with SDXS's embedded tiny decoder at 512×512. Load with
`flashAttention: false` and `vaeDirectConvolution: false`. Both axes default
to off; decoder overrides and unqualified families/options throw. The
[guide](https://llamadart.leehack.com/docs/next/guides/image-generation-advanced#seamless-textures)
includes a complete example. The maintained real-model suite saves 2×2
repeat PNGs and checks both numerical seams and cancellation/reuse:

```bash
dart run tool/testing/run_local_e2e.dart --scenario image-seamless-textures \
  --model-path /path/to/sdxs-512-tinySDdistilled_Q8_0.gguf
```

Run this command from the repository root. On a CPU-only host set
`LLAMADART_TEXTURE_DEVICES=cpu`; the default requires CPU and actual Metal.
See `doc/image_seamless_textures.md` for the independent native comparison.

Run `dart run bin/llamadart_task_example.dart /path/to/model.gguf` to stream an eager chat task. Ctrl+C requests cancellation; the example waits for task cleanup before disposing its engine.
