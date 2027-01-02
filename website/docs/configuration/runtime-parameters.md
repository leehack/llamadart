---
title: Model and generation parameters
sidebar_label: Runtime parameters
description: The ModelParams and GenerationParams settings that matter most, native LiteRT-LM runtime and cache controls, and practical defaults for chat and embedding workloads.
---

`ModelParams` apply at model load; `GenerationParams` apply per generation
call. `LlamaCppModelParams` (GGUF) and `LiteRtLmModelParams` (`.litertlm`) are
`ModelParams` that take only the fields their runtime applies; prefer them
when you know the model's runtime. A load throws `LlamaUnsupportedException`
when one is used for the other runtime. To decide which knob to change and what to measure, see
[Performance tuning](../guides/performance-tuning).

## ModelParams essentials

```dart
await engine.setModel(
  LlamaModel(ModelSource.path('/path/to/model.gguf')),
  params: const LlamaCppModelParams(
    contextSize: 4096,
    gpuLayers: ModelParams.maxGpuLayers,
    preferredBackend: GpuBackend.vulkan,
    splitMode: ModelSplitMode.layer,
    mainGpu: 0,
    numberOfThreads: 0,
    numberOfThreadsBatch: 0,
    batchSize: 0,
    microBatchSize: 0,
    maxParallelSequences: 1,
    maxParallelGenerations: 1,
  ),
);
```

Important fields:

- `contextSize`: total context window.
- `ropeScalingType` and the YaRN overrides apply on native llama.cpp.
  Leave a field unset to select the model or runtime default. Web llama.cpp
  and LiteRT-LM reject explicit overrides with `LlamaUnsupportedException`.

  | Field | When it applies |
  | --- | --- |
  | `ropeScalingType` | `none`, `linear`, or `yarn`. `none` fixes the frequency scale at 1 and rejects an explicit `ropeFrequencyScale` or positive `yarnExtFactor`. |
  | `yarnExtFactor` | Controls extrapolation mixing. Set it to 0 to disable mixing. A scale of 1 makes the mix ineffective. |
  | `yarnAttnFactor` | Requires explicit `yarnExtFactor: 0`. With a nonzero mix, llama.cpp computes the factor itself. The model's attention multiplier still applies. |
  | `yarnBetaFast`, `yarnBetaSlow`, `yarnOrigCtx` | Require a positive `yarnExtFactor`. llama.cpp uses them during extrapolation. `yarnOrigCtx` accepts 1 to 2,147,483,647 tokens. |

  Speculative draft contexts inherit these settings. Creating a YaRN context
  at a different frequency scale can change the loaded model's reported
  training context length to its original YaRN length divided by the new
  scale. When unset, the original length comes from the GGUF and the
  frequency scale stays at its trained value. An override that would
  produce a training length outside 1 to 2,147,483,647 tokens after
  llama.cpp's float32 calculation throws `LlamaArgumentException`.
  Architectures with their own RoPE implementation, such as DeepSeek V4,
  may skip some overrides.

  ```dart
  const params = LlamaCppModelParams(
    contextSize: 16384,
    ropeScalingType: RopeScalingType.yarn,
    ropeFrequencyScale: 0.25,
    yarnExtFactor: 1,
    yarnOrigCtx: 4096,
  );
  ```
- `device`: `ComputeDevice.auto` (default), `cpu`, `gpu` or `npu`, for every
  runtime. `auto` keeps each runtime's default; an explicit device runs there
  or throws `LlamaUnsupportedException`. On llama.cpp, `cpu` ignores
  `gpuLayers`; LiteRT-LM rejects a positive `gpuLayers` other than
  `ModelParams.maxGpuLayers` with any device. See
  [Choosing the device](../guides/backend-selection#choosing-the-device).
- `gpuLayers`: number of layers offloaded to GPU. `0` keeps the model on
  CPU; a negative value means all layers, as in llama.cpp, and every runtime
  treats it like `ModelParams.maxGpuLayers`.
- `preferredBackend`: backend preference (`auto`, `vulkan`, `metal`, etc).
  Experimental `GpuBackend.rpc` needs caller-registered RPC devices on
  native llama.cpp. Its device indices follow RPC registration order.
  `gpuMemoryFit` retains its Linux and Windows gate. See
  [remote RPC setup and failure modes](../guides/backend-selection#experimental-remote-rpc-offload).
  On native llama.cpp, `auto` loads on the CPU with 0 GPU layers on Android,
  an iOS simulator and macOS x86_64, Rosetta included ([#1597](https://github.com/leehack/llamadart/issues/1597)); an
  explicit local GPU backend or `device: ComputeDevice.gpu` still loads on the
  GPU, except on an iOS simulator, whose GPU cannot run llama.cpp's Metal kernels
  ([#950](https://github.com/leehack/llamadart/issues/950)): an explicit GPU
  backend loads on the CPU with a warning, and `ComputeDevice.gpu` throws
  unless it explicitly selects RPC. On Linux and Windows, an explicit local
  GPU backend whose module is missing loads
  the model on CPU with 0 GPU layers and logs a Dart warning;
  `getBackendName()` then reports `CPU`. With `device: ComputeDevice.gpu` the
  load throws `LlamaUnsupportedException` instead. See
  [When a requested backend is not bundled](../platforms/native-build-hooks#when-a-requested-backend-is-not-bundled).
- `splitMode`: model tensor distribution mode passed through to llama.cpp
  `split_mode`. Defaults to upstream `layer` behavior.
  `ModelSplitMode.row` needs llama.cpp split buffer types on every model
  device, which bundled GPU backends omit (and `ComputeDevice.npu` rejects
  because Qualcomm Hexagon HTP targets single-device `HTP0`). On native llama.cpp a row split load whose
  devices lack them, as on every bundled GPU backend whose module loads, with `GpuBackend.blas`
  or `GpuBackend.cpu`, with `auto` on Android, the iOS simulator and macOS
  x86_64 or an explicit GPU backend on the iOS simulator (which run on the CPU), and when the load falls back to the CPU because the requested
  backend is missing or Vulkan is refused, throws `LlamaUnsupportedException`
  naming the device before the model loads; use `ModelSplitMode.layer`. A bundled
  module that fails to load or finds no device loads row on the CPU instead.
- `gpuDevices`: the GPUs to load on, as the `GpuDeviceInfo.mainGpu` indices
  `LlamaEngine.listGpuDevices` reports for `preferredBackend`
  (llama.cpp `--device`). The list order is the split order. Under
  `GpuBackend.auto` it needs a host with one GPU backend; otherwise set
  `preferredBackend`. Where `auto` loads on the CPU, such as macOS x86_64,
  set a GPU `preferredBackend` or `device: ComputeDevice.gpu`. `ModelSplitMode.none` uses `mainGpu` instead.
- `tensorSplit`: one proportion per device, in `gpuDevices` order or the
  backend's listing order (llama.cpp `--tensor-split`); llama.cpp
  normalizes them and stores them as float32. `validate()` rejects empty
  lists, negative, NaN or infinite values, values above float32 range or
  nonzero values float32 rounds to 0, a zero sum or one above float32 range,
  and a length other than that of `gpuDevices`. Direct llama.cpp backend
  loads also reject a non-finite sum with `LlamaArgumentException` before loading.
  Native llama.cpp throws `LlamaUnsupportedException` before the model loads
  for a device index the host lacks, a split for another number of devices,
  several GPU backends under `auto`, and a load that would fall back to the
  CPU; the Web and LiteRT-LM reject both fields. After a load with either
  field, `getBackendName()` names the devices, such as `CUDA (CUDA0, CUDA1)`.
  A speculative draft model loads on the same devices and split, and
  decision heads and multimodal projectors run on the listed GPU `mainGpu`
  counts within the list, or the first one when it is out of range. Only GPUs
  and integrated GPUs with usable native device handles count for these
  auxiliary models; if the list has none (for example, it contains only
  accelerators), decision heads and projectors run on the CPU. Validated
  on one Metal GPU and on a Vulkan Tesla T4, with Mesa lavapipe as the second
  device for two-device lists and splits; two-GPU hardware has no evidence
  yet ([#1528](https://github.com/leehack/llamadart/issues/1528)), and CUDA is not
  hardware-qualified.

```dart
final engine = LlamaEngine(LlamaBackend());
try {
  // mainGpu counts the devices of one backend, so keep only CUDA devices.
  final gpus = [
    for (final gpu in await engine.listGpuDevices(
      probeBackends: [GpuBackend.cuda],
    ))
      if (gpu.backend == GpuBackend.cuda) gpu,
  ];
  if (gpus.length < 2) {
    throw LlamaUnsupportedException(
      'Expected at least 2 CUDA devices, found ${gpus.length}.',
    );
  }
  await engine.setModel(
    LlamaModel(ModelSource.path('/path/to/model.gguf')),
    params: LlamaCppModelParams(
      preferredBackend: GpuBackend.cuda,
      gpuDevices: [gpus[0].mainGpu, gpus[1].mainGpu],
      tensorSplit: const [3, 1], // three quarters of the layers on the first
    ),
  );
} catch (_) {
  await engine.dispose();
  rethrow;
}
```
- `mainGpu`: primary GPU device index passed through to llama.cpp `main_gpu`.
  To select one GPU for the full model, use
  `splitMode: ModelSplitMode.none` with the desired `mainGpu` index.
  On native llama.cpp with `device: ComputeDevice.auto`, a negative index
  in that mode selects no GPU: `getBackendName()` and `capabilities.backendName`
  report `CPU`, and `getResolvedGpuLayers()` reports `0`. Decision heads
  follow this CPU placement and report `CPU` in `DecisionModelInfo.deviceName`.
  Model context and draft-model settings are unchanged. Other split modes do
  not use a negative `mainGpu` to disable GPUs. Explicit `gpu` and
  `npu` requests still reject the single-device negative-index combination
  with `LlamaArgumentException`.
- `cpuMoeLayers`: keeps the Mixture-of-Experts expert weights of the first N
  layers in host memory, as llama.cpp's `--n-cpu-moe` does; a negative value
  keeps every layer's experts there, as `--cpu-moe` does. Other weights still
  follow `gpuLayers`. A model without experts throws
  `LlamaUnsupportedException` after it loads.
- `moeCacheBytes`: device memory budget in bytes for llama.cpp's
  experimental GPU cache of those host experts (`--moe-cache-mib`, which
  takes MiB). The budget caps the cache allocation, and `0` disables it. A
  positive budget requires a nonzero `cpuMoeLayers` and disables CPU weight
  repacking so the experts stay cacheable. It runs on Metal and CUDA. With a
  positive budget, a load that offloads nothing,
  `ModelSplitMode.tensor`, Vulkan (llama.cpp aborts:
  [ggml-org/llama.cpp#30697](https://github.com/ggml-org/llama.cpp/issues/30697))
  and other backends throw `LlamaUnsupportedException` before the model
  loads; `cpuMoeLayers` alone runs on any backend. A budget the GPU cannot
  allocate, or too small for one token's experts, fails the load with
  `LlamaModelException` naming `moeCacheBytes`. Tested on Metal and on CUDA
  with a Linux NVIDIA L4 and a Windows RTX 2080 (8 GiB). On Metal with unified
  memory, caching adds copies within system memory. Enabling the cache can
  change greedy output. Multi-GPU is untested.

  With a positive budget, llama.cpp v1.3.0 warms the cache during context
  creation on Metal and CUDA. Set `LLAMA_MOE_CACHE_WARMUP=0` before creating
  the context to skip warmup. For a local file, `setModel` progress can reach
  100% before warmup starts. Cancelling the load or disposing the engine
  during warmup waits for context creation to finish.

  On CUDA, use a budget large enough to avoid excessive copies and aim to
  keep roughly 600 MiB or more of dedicated VRAM free at peak. Compare
  end-to-end throughput with the cache off. A small cache can slow generation,
  and a budget that exceeds available VRAM can spill into Windows shared GPU
  memory without an error and more than halve throughput.

  With Qwen4-35B-A3B UD-Q4_K_XL (16,384-token context, q8_0 KV), a 3 GiB cache
  at `cpuMoeLayers: 40` improved decode throughput by 31% and end-to-end
  throughput by 12.5% versus cache off at the same split. A 2 GiB cache at 38
  layers improved them by 14% and 8.6%. Both left about 650–700 MiB free at
  peak. A 1 GiB cache slowed both splits. The fastest end-to-end result was
  17.80 tokens/s at 34 layers with the cache off. In an earlier run at 34
  layers, a 2 GiB cache used 1.80 GiB of shared GPU memory and fell from
  18.45 to 6.75 tokens/s. [CUDA measurements](https://github.com/leehack/llamadart/issues/3415#issuecomment-8131469526).

```dart
const params = LlamaCppModelParams(
  cpuMoeLayers: -1, // every layer's experts stay in host memory
  moeCacheBytes: 4 << 30, // keep up to 4 GiB of recently used experts on the GPU
);
```
- `gpuMemoryFit`: opt-in fit of a native llama.cpp GPU load to the free device
  memory. `null`, the default, loads as before: every requested layer is
  offloaded whatever the GPU has free, and a driver that fails to allocate can
  crash the process. With a `GpuMemoryFit`, a Linux or Windows GPU load first
  asks llama.cpp (`common_fit_params`) how many layers fit, offloads only
  those, and leaves `marginBytes` (default 1 GiB, llama.cpp's own) free on each
  GPU. With `contextSize: 0`, `minContextSize` lets the fit shrink the context
  down to that size. When no layer fits, `ComputeDevice.auto` loads on the CPU
  and `ComputeDevice.gpu` throws `LlamaGpuMemoryFitException` before the model
  loads; a fit that fails throws too, and never falls back to a full load.
  With several `gpuDevices` the fit cannot change the placement's tensor
  split, so it succeeds only when the whole model fits as placed and throws
  otherwise.
  `LlamaEngine.getGpuMemoryFitReport()` returns what the fit measured and
  chose, and a warning is logged when it changed the load. macOS, iOS and
  Android share memory between CPU and GPU, so a load there is not fitted and
  the report says it was skipped. The Web and LiteRT-LM throw
  `LlamaUnsupportedException`, as does a llama.cpp runtime that does not export
  `llama_dart_fit_params` (`llamadart-native` v1.0.0 or later). `validate()` rejects `gpuLayers` other than
  `maxGpuLayers`, `tensorSplit`, `ModelSplitMode.row`, `ModelSplitMode.tensor`
  and `cpuMoeLayers`, which the fit owns. The fit counts the model and its main
  context, not a projector, LoRA adapters or a draft model, so raise
  `marginBytes` for them; free memory can also change between the fit and the
  load. Validated on an NVIDIA L4 on Linux (Vulkan and CUDA) and Windows
  (Vulkan with `llamadart-native` v1.0.0-1 or later, and CUDA with
  `llamadart-native` v1.0.0-2 or later, both counting other processes' VRAM in
  the free figure). On Windows, CUDA TCC or `GGML_CUDA_DEVICES` virtual devices
  cannot read system-wide free memory and are refused with
  `LlamaGpuMemoryFitException`. For the Windows system commit limit on very large
  contexts, see
  [Known platform issues](../platforms/known-platform-issues#linux-and-windows).

```dart
const params = LlamaCppModelParams(
  gpuMemoryFit: GpuMemoryFit(marginBytes: 1 << 30),
);
// After loading: engine.getGpuMemoryFitReport()
```

- `hexagonAssetsDir`: extracted app-private directory containing Qualcomm
  Hexagon HTP DSP skeletons (`libggml-htp-v*.so`) and `hexagon-assets.json` for
  `LlamaCppModelParams(device: ComputeDevice.npu)` on Android arm64. Rejects
  blank strings, non-`ComputeDevice.npu` loads, LiteRT-LM, Web, and APK-backed
  `!/` or symlink paths. Call `probeLlamaCppHexagon()` before loading; see
  [Qualcomm Hexagon HTP](../guides/android-npu#qualcomm-hexagon-htp-for-gguf-android-arm64).
- `cudaRuntimeDir`: absolute directory that
  `LlamaCppCudaRuntimeStore.install()` returned, to load CUDA after install
  with native llama.cpp on Windows x64. Requires `preferredBackend` `auto` or
  `cuda` and `device` `auto` or `gpu`; see
  [Download CUDA after install](../platforms/native-build-hooks#download-cuda-after-install-windows-x64).
- `openVinoCacheDir`: optional existing absolute directory for compiled
  OpenVINO graphs with llama.cpp `ComputeDevice.npu` on Linux x64. Pass the
  same directory to `probeLlamaCppOpenVino(cacheDir: ...)` and model params.
  The first successful open fixes the OpenVINO device and settings for the
  process. Set required environment variables before starting threads if the
  host cannot change its environment in a multithreaded process. Keep the
  settings stable and use a path without private data.
  The native owner rejects nonempty `GGML_OPENVINO_*` variables outside this
  policy. `GGML_OPENVINO_DEVICE` must match `NPU` and
  `GGML_OPENVINO_CACHE_DIR` must exactly match the requested directory.
  Accepted tuning values are `STATEFUL_EXECUTION=0`, `PROFILING=0|1|2`,
  `LOG_UNSUPPORTED_OPS=0|1`, `LOG_SUPPORTS_OP=0|1|2` and
  `NPU_COMPILER_TYPE=DRIVER|PLUGIN|PREFER_PLUGIN`, each with the
  `GGML_OPENVINO_` prefix. See
  [OpenVINO NPU on Linux x64](../guides/backend-selection#openvino-npu-on-linux-x64).
- `batchSize`: context logical batch size (`n_batch`). On native,
  decoder/generative models use the llama.cpp-aligned `min(n_ctx, 2048)`
  default when this is `0`. Native encoder-only models retain a full-context
  logical batch so embedding inputs are not split incorrectly. WebGPU keeps
  full-context automatic batching because model architecture is not available
  before bridge context creation, though model-specific safety presets may be
  smaller; the presets are in
  [Performance tuning](../guides/performance-tuning).
- `microBatchSize`: context physical micro-batch size (`n_ubatch`). On native,
  decoder/generative models use `min(n_batch, 512)` when this is `0`, while
  encoder-only models retain the resolved logical batch. WebGPU follows its
  resolved logical batch unless a safety preset applies. Android Vulkan can
  keep `n_ubatch` while decoding text in smaller calls, a speed default that
  an explicit value lifts. With a llama.cpp runtime older than ggml `0.28.0`,
  native Qwen3.5 there accepts only unset or `1..8` and throws
  `LlamaUnsupportedException` for larger values, media, speculation and
  embeddings ([Android llama.cpp Vulkan](../platforms/known-platform-issues#android)).
  Other paths preserve explicit positive values within
  `n_ubatch <= n_batch <= n_ctx`. Native
  encoder-only models, models without a KV cache (such as BERT and ModernBERT),
  non-causal attention models, and MEAN/CLS pooling embed each input in one
  micro-batch. `embed()` and `embedBatch()` throw `LlamaInferenceException`
  for longer input; raise `microBatchSize` and `batchSize` or shorten the input.
  llama.cpp also decodes the images of some projectors with non-causal
  attention (Gemma 3 and Gemma 4 other than E2B and E4B, among others), and
  cannot split such an image across micro-batches: when the image has more
  tokens than `n_ubatch` and `n_batch` is larger than `n_ubatch`, as with the
  defaults, the prompt throws `LlamaInferenceException` before anything is
  decoded. With `n_batch` equal to `n_ubatch` the image is decoded in several
  batches instead, with a logged warning, which can reduce accuracy. The
  default of `512` does not hold the largest Gemma 4 images
  ([Image input exceeds `n_ubatch`](../troubleshooting/common-issues#image-input-exceeds-n_ubatch)).
- `maxParallelSequences`: max sequence slots (`n_seq_max`) for parallel
  sequence workloads (for example, batched embeddings).
- `maxParallelGenerations` (native llama.cpp): how many generations run at the
  same time on one context; default `1`. `contextSize` is split across the
  slots, so each generation gets `contextSize / N` tokens (rounded up to a
  multiple of 256 by llama.cpp) and `getContextSize()` and
  `LlamaLoadReport.contextSize` report that value; raise `contextSize` by `N`
  to keep each generation's room. A positive `contextSize` below `N` throws
  `LlamaArgumentException`. `batchSize` must be at least `N` and
  `kvUnified` must not be `true`. A request beyond `N` throws
  `LlamaStateException`. Web llama.cpp, LiteRT-LM, `ComputeDevice.npu` and
  `LlamaReranker` throw `LlamaUnsupportedException` for a value above `1`
  ([Parallel generations](../guides/generation-and-streaming#parallel-generations)).
- `loadMtp` (llama.cpp, native and WebGPU): load MTP tensors embedded in the
  target GGUF. Defaults to `false` because the tensors cost memory; set it to
  `true` when `SpeculativeDecodingConfig.mtp(...)` runs without a
  `draftModel`. WebGPU passes it, and `speculativeRollbackTokenMax`, to
  the bridge only when set; bridge assets without speculative decoding ignore
  both.
- `loadMtp` (LiteRT-LM WebGPU): load the bundle's embedded MTP drafter.
  Defaults to `false`. Requires `@litert-lm/core` 0.20.0+ and a positive
  drafter probe. Set it through `ModelParams` or `LiteRtLmModelParams`,
  then opt in separately on each generation. LiteRT-LM Web CPU and native
  LiteRT-LM reject this load option.
- `enableVision` (LiteRT-LM WebGPU): enable the bundle's image encoder
  with a text-history backend and `@litert-lm/core@0.21.0` or later.
  Defaults to `false`. Set it on
  `LiteRtLmModelParams`. The optional `maxNumImages` and
  `maxVisionTokensPerImage` require `enableVision: true` and must be
  positive signed 32-bit integers. Web CPU and a simultaneous `loadMtp`
  request throw `LlamaUnsupportedException`. See
  [LiteRT-LM WebGPU images](../guides/multimodal#litert-lm-webgpu-images).
- `enableAudio` (LiteRT-LM WebGPU): opt into the bundle's WebGPU audio encoder
  with a text-history backend and `@litert-lm/core@0.21.0` or later. Defaults
  to `false` and lives on `LiteRtLmModelParams`. CPU-only audio bundles and a
  simultaneous `loadMtp` request throw `LlamaUnsupportedException`. See
  [LiteRT-LM WebGPU audio](../guides/multimodal#litert-lm-webgpu-audio).
- `speculativeRollbackTokenMax` (llama.cpp): native recurrent or hybrid models
  reject a nonzero value with `LlamaUnsupportedException` before context
  creation. The pinned runtime cannot establish a safe rollback graph budget.
  Leave it at `0` for ordinary generation; strategies requiring rollback
  snapshots on those models remain unsupported. Non-recurrent native models
  and WebGPU retain their runtime behavior.
- `chatTemplate`: Jinja chat template that replaces the model's own. On GGUF
  models, like llama.cpp's `--chat-template-file`, `engine.create` and
  `engine.chatTemplate` render the prompt and parse tool calls and reasoning
  with it instead of the embedded template and its `tool_use` variant; null
  or empty keeps the embedded template. On `.litertlm` models it replaces the
  built-in template (an empty string included); see
  [Chat templates](../guides/chat-template-and-parsing#litert-lm-template-registry)
  for when native LiteRT-LM uses it and for the list-of-parts `content` it
  passes. A per-call `customTemplate` wins. The value is Jinja
  source: names such as `chatml` are not mapped to llama.cpp's built-in
  templates. `engine.getMetadata()` still reports the GGUF template.
- `preferMemory64` / `modelBytesHint` (web/WebGPU only): select the 64-bit
  (mem64) bridge core. Give `modelBytesHint` the total GGUF size in bytes
  across all shards. See
  [Model size and memory64](../platforms/webgpu-bridge#model-size-and-memory64).
  Native loads reject them.
- `jsBackedModelStaging` (Web llama.cpp only) defaults to JavaScript-backed
  staging on Chromium with a confirmed memory64 core, a positive
  `modelBytesHint` up to 4 GiB, v0.1.93+ assets, and no fetch-backed loading
  opt-in. On confirmed wasm32 single-thread cores, hints above 960 MiB
  through 3.75 GiB enable staging with capable assets. Larger hints on that
  core fail before download. Sharding can reduce per-file or tensor allocations,
  and the 3.75 GiB check still applies to the total hint. Other loads follow
  the bridge's browser policy.
  `true` requires staging on v0.1.92+ assets.
  `false` disables it, including on WebKit. Native llama.cpp and LiteRT-LM
  reject explicit values. See
  [JS-backed model and projector staging](../platforms/webgpu-bridge#js-backed-model-and-projector-staging).
- LiteRT-LM options: set them with `LiteRtLmModelParams`; see
  [LiteRT-LM runtime controls](#litert-lm-runtime-controls). The matching
  `liteRtLm*` arguments of `ModelParams` are deprecated, and llama.cpp loads
  reject them.
- `useMmap` / `useMlock` (native llama.cpp only): the WebGPU bridge rejects
  `useMmap: false` and `useMlock: true`.

Apart from `gpuLayers` under `device: ComputeDevice.cpu` on llama.cpp, and
`loadMtp` and `speculativeRollbackTokenMax` on bridge assets without
speculative decoding, no runtime ignores a field you set. A load throws `LlamaUnsupportedException`
naming each field set away from its default that the model's runtime does
not apply. When `ModelSource.format` or the model's file name names the
format, `LlamaBackend()` rejects them before any file resolves or downloads;
otherwise the load rejects them before the runtime starts.

- `loras` (llama.cpp, native and WebGPU): LoRA adapters applied at their
  scales once the model loads; an adapter that cannot be applied fails the
  load. WebGPU needs assets whose LoRA probe reports support.

For runtime LoRA control (`setLoraSource`, `removeLoraSource`, `clearLoras`), see
[LoRA Adapters](../guides/lora-adapters).

### Inspect the selected configuration

After a native model load, `await engine.getLoadReport()` returns the requested
and selected devices, backend name, resolved GPU layer setting, context size,
thread counts, and typed adjustments. Use the adjustment kind for application
logic and the message for display. An engine with no loaded model, or a Web or
custom backend without load reporting, returns `null`.

Native LiteRT-LM reports a provisional selection through deferred
initialization, including an automatic GPU-to-CPU retry. Read the report again
after a successful generation or tokenizer call to see the final selection.
LiteRT-LM reports a thread count only when a nonzero count was applied to a CPU
engine. It has no batch thread count. For explicit NPU, read
`LlamaLoadReport.liteRtLmNpuPlacement` for engine admission and the latest turn.
Read `generationLiteRtLmNpuPlacement(stream)` after the original stream ends
for that request's placement, even if a queued restart has begun. An
`admitted` engine compiled at least one NPU partition for the primary text
model. A `participated` turn observed NPU execution in a successful send.
`turnId` increases with each native send attempt within the loaded context.
A settled NPU request that made no native send can report `turn: none` and
`turnId: null`. The stream lookup returns null when no snapshot is available,
including on Web or when the request never reached the backend.
A rejected overlapping request leaves the active turn and its ID visible.
A turn can use other devices for some work, including vision or audio. Until
admission is established, the load report includes `devicePlacementUnverified`.
Call `probeLiteRtLmNpuDispatch()` before downloading an NPU model to check the
installed dispatcher, placement ABI and Android firmware requirements for
Google Tensor. See
[Enable the Android NPU in your app](../guides/android-npu) for delivery and a
complete Dart example.

On runtimes with optional resolved-settings ABI 1, use
`LiteRtLmNpuPlacementReport.resolvedSettings` to inspect the NPU executor
configuration. `LlamaLoadAdjustmentKind.npuMetadataMissing` identifies a
specialized bundle that resolved settings without NPU executor metadata.
Admission and turn observations separately describe placement.

## Projector image-token budget

Set `LlamaModel.projectorImageMinTokens` and `projectorImageMaxTokens` when
loading a model with a GGUF projector. For `loadMultimodalProjectorSource`,
use `imageMinTokens` and `imageMaxTokens`. Each supplied bound is in
1..2147483647, and the minimum must be no larger than the maximum. Omitting
a bound keeps the projector default. The budget guides image resizing and
allows the resulting image chunk to exceed the bound.

Native llama.cpp requires llamadart-native `v1.1.1-4` or later. The runtime
checks the [GGUF projector type and metadata](../guides/multimodal#image-token-budgets)
at projector creation, which may follow download. Web, LiteRT-LM and custom
backends without budget support refuse before download.

An unsupported runtime or projector throws `LlamaUnsupportedException`.
Invalid bounds or bounds outside the projector's range throw
`LlamaArgumentException`. A projector that cannot be read or checked throws
`LlamaModelException`.

## LiteRT-LM runtime controls

Native `.litertlm` loads accept `contextSize`, `chatTemplate` and the
`LiteRtLmModelParams` arguments below. The LiteRT-LM tuning options default to
`null`, which keeps the pinned runtime default. Each one sets the
`ModelParams` field with a `liteRtLm` prefix (`cacheDir` sets
`liteRtLmCacheDir`); the prefixed `ModelParams` and `copyWith` arguments are
deprecated until 1.0.

| Argument | Effect |
| --- | --- |
| `device` | `ComputeDevice.auto` (default), `cpu`, `gpu`, or `npu` (Android). `auto` uses `cpu` when `gpuLayers` is `0`, otherwise it maps `preferredBackend`. |
| `ModelParams.liteRtLmBackend` | Deprecated until 1.0: use `device`. Under `device: auto` it still selects the LiteRT-LM backend alone. |
| `activationDataType` | Activation type override: `float32`, `float16`, `int16`, or `int8`. Forwarded to `litert_lm_engine_settings_set_activation_data_type`. |
| `prefillChunkSize` | Positive prefill chunk size for dynamic models. Used on CPU only, including an automatic CPU retry. An explicit `gpu` or `npu` device rejects it at load. |
| `parallelFileSectionLoading` | `false` disables parallel `.litertlm` file-section loading, for diagnostics. `null` keeps parallel loading. |
| `dispatchLibDir` | Optional override for the extracted native library directory discovered on Android NPU. The directory must contain one readable vendor dispatcher. An explicit `cpu` or `gpu` device rejects this option at load. |
| `cacheDir`, `maxProgramCacheBytes` | Runtime cache directory and GPU program cache size cap. See [LiteRT-LM cache directory](#litert-lm-cache-directory). |
| `retryUnfinishedNpuAttempt` | Defaults to `false`. Enables a deliberate retry after unfinished Google Tensor NPU engine creation. An underlying native fault can recur. This option applies only to Google Tensor NPU on Android. |
| `numberOfThreads` | CPU generation thread count, including on an automatic CPU retry. `0` keeps the runtime default. GPU and NPU ignore it. |
| `embeddingEngine` | `true` selects the separate LiteRT-LM embedding engine, qualified on CPU on macOS, iOS and Android arm64, Linux x64 and arm64, and Windows x64; defaults to `false`, not `null`. See [Embeddings](../guides/embeddings). |
| `loras` | Native LiteRT-LM text LoRA is unsupported by the current advanced engine, including initial adapters. Use a compatible llama.cpp model/adapter pair; see [LoRA platform support](../guides/lora-adapters#platform-notes). |

`gpuLayers` must be `0` (CPU), `ModelParams.maxGpuLayers` or a negative
value, which means all layers like `maxGpuLayers`. Native
LiteRT-LM rejects llama.cpp-specific fields such as `batchSize`,
`numberOfThreadsBatch`, `splitMode`, `mainGpu`, `gpuDevices`, `tensorSplit`
or KV-cache types: the load
throws `LlamaUnsupportedException` naming each rejected field, so a GGUF
tuning profile never appears to apply silently. That includes `loadMtp`,
`speculativeRollbackTokenMax`, `cpuMoeLayers`, `moeCacheBytes`,
`cpuMoeLayers`, `moeCacheBytes`, `gpuMemoryFit`, `hexagonAssetsDir`, `preferMemory64`, `modelBytesHint` and `jsBackedModelStaging`.
LiteRT-LM Web accepts `device` or `liteRtLmBackend` for CPU or GPU selection
and `loadMtp` on a compatible WebGPU bundle. Web ignores the Tensor retry
option and rejects native runtime settings.

Benchmark load time, prefill and decode throughput, and output quality on the
deployment device after changing the activation type or prefill chunk size.

## LiteRT-LM cache directory

The native LiteRT-LM runtime writes cache files such as
`*_mldrift_program_cache.bin` (GPU programs), `*_mldrift_weight_cache.bin`
(GPU weights) and `*.xnnpack_cache`. llamadart only chooses the directory:

| `cacheDir` | macOS, Android | Other native platforms |
| --- | --- | --- |
| `null` (default) | `llamadart_litert_lm` under `Directory.systemTemp` | No directory is passed; the runtime caches next to the model file |
| A path | That directory, created when missing | That directory, created when missing |

For Google's Tensor NPU dispatcher, a supplied `cacheDir` must be
persistent and app-private. When unset, attempt markers use the app's
`no_backup` directory. See [Tensor NPU](../guides/android-npu#google-tensor-g3-g4-and-g5).

On Linux and iOS, when the model file is in a directory the process cannot
write, such as an iOS app bundle or a directory a device-farm provider pushed
it to, a CPU engine caches in a private per-user directory
(`llamadart_litert_lm_<uid>`, mode 0700) under `Directory.systemTemp`. A process running as root (uid 0, as in many containers) skips this directory and runs the CPU engine uncached. A `.litertlm` bundle keeps the
runtime default when its XNNPACK weight cache is already next to the file. On
the GPU backend, one named without `.litertlm` loads with the runtime caches
turned off, so each engine create rebuilds what they would hold. One named
`.litertlm` reads the text model's weight and program caches already there for
that exact file, and runs uncached when they are missing, when the runtime
rejects them, or when the engine also runs vision, audio or speculative
decoding. Set `cacheDir` to a writable directory to keep every cache. Windows
has no such check: set `cacheDir` there when the model's directory is
read-only.

Without an XNNPACK weight cache, a CPU engine packs one copy of the weights
per signature of the bundle. `Qwen3.5-0.8B_int8.litertlm` (0.96 GB, 12
signatures) peaks at 7.5 GB uncached on macOS arm64 and 1.4 GB with a cold
cache, enough to exhaust the memory of an iPhone. A CPU engine runs uncached
only when `cacheDir` is `:nocache` or the fallback directory cannot be used.
The warning explains the memory cost and, if llamadart skipped the fallback,
identifies the directory and the reason. If you own the rejected entry and
can safely remove it, llamadart can recreate a private directory on the next
load. You can also set `cacheDir` to a writable directory you trust.

Text-only iOS GPU engines with speculative decoding off use the smallest
prefill step, `decode`, and all other signatures when the bundle declares
`decode` and at least three numbered `prefill_<N>` signatures. This lowers
peak GPU memory and makes long prompts prefill at the smallest unrolled step.
For Qwen3.5 0.8B int8 on macOS arm64,
the same settings reduced uncached peak memory from 5,372 MiB to 1,861 MiB.
The setter requires litert-lm-native `v0.20.0+` (C API 1.1). Without the export,
explicit GPU selection throws `LlamaUnsupportedException` and automatic GPU
selection retries on CPU. See [Known platform issues](../platforms/known-platform-issues#apple-platforms).

`maxProgramCacheBytes` caps the GPU program cache files of one cache
directory. `null` (default) applies
`ModelParams.defaultLiteRtLmMaxProgramCacheBytes`, 1 GiB. Before each engine
create, llamadart deletes regular files directly inside the effective cache
directory whose name ends with `_mldrift_program_cache.bin` until their total
size is at most the cap: files larger than the cap on their own first, then
the least recently modified ones. `0` deletes every non-empty program cache
file. Weight and XNNPACK caches, subdirectories and symbolic links are left
alone. When no directory is passed to the runtime, nothing is pruned; set
`cacheDir` to enable pruning there. A directory named `:nocache` is
never pruned either. Each deletion, and each prune failure, logs a Dart `warn`
record and never fails the load (see [Logging](./logging)).

| `maxProgramCacheBytes` | Before each engine create |
| --- | --- |
| `null` (default) | Prune to 1 GiB |
| `0` or more | Prune to that many bytes |
| `ModelParams.unlimitedLiteRtLmProgramCacheBytes` (`-1`) | Delete nothing |

```dart
const params = LiteRtLmModelParams(
  cacheDir: '/data/app/litert-cache',
  // Raise the cap, or pass ModelParams.unlimitedLiteRtLmProgramCacheBytes.
  maxProgramCacheBytes: 4 * 1024 * 1024 * 1024,
);
```

Engines that share a cache directory, in one process or several, do not
delete each other's program caches. While a native engine is alive, llamadart
keeps two `.llamadart_litert_lm_lease_*` files in its cache directory naming
the model file, and holds a file lock on one of them. Pruning keeps, and does
not count toward the cap, the program caches named after a model with a lease,
including the vision encoder's. Pruning compares lowercased names, using the
same rule as the creation lock. On a case-sensitive filesystem, this can also
protect caches of distinct models whose names differ only in letter case.
A lease of another process counts while that process holds its lock. When the
process ends, a later prune deletes its lease files. A lease of the same process
counts until its engine is disposed, or until the process exits when the
engine's worker was stopped without disposing it. An engine prunes the caches
of its own model, since it disposes its previous native engine first, but while
two engines use the same model file with one directory neither deletes that
model's program caches.
The native engine, and so its lease, starts at the first generation or
tokenization after `loadModel`, not at `loadModel` itself. Until then another
engine pruning the same directory may delete that model's program caches,
which costs a one-time recompile on the first generation.

The runtime writes its cache files without coordinating writers, so two
engines creating the same model's caches at once can fail or, on macOS, run
with corrupted weights and produce garbage text without an error.
llamadart therefore takes an exclusive file lock around every native engine
create (conversation and embedding engines), keyed on the cache directory and
the lowercased model file name. On a case-insensitive file system (the default
on macOS and Windows), names that differ only in letter case use the same cache
files. Engines in one or several processes that share a lock key wait for each
other on both warm and cold starts. A waiting engine logs one `info` record
and stops waiting when `cancelGeneration()` or dispose is called. There is no
timeout: the operating system drops the lock when its holder exits or
crashes. An engine whose native create is left unsettled keeps the lock until
the process exits, as it keeps its lease. A `:nocache` directory takes no
lock, and neither does an engine whose cache directory cannot be locked, such
as an unwritable directory or a file system without locks.

The lock is `.llamadart_litert_lm_create_<hash>.lock` in the cache directory,
or next to the model file when `cacheDir` is unset and the runtime caches
there. llamadart never deletes it; delete it only while no engine is loading.
Only llamadart builds with this lock coordinate: an older llamadart or another
LiteRT-LM application using the same directory still races. llamadart 0.26.1
keyed the name as spelled, so it coordinates with later versions only for
file names without uppercase letters.

A lease left by a process that crashed is taken for one of the pruning
process when the two share a process ID, as can happen when a container
restarts with the same PID. That lease never expires, so its model's program
caches stay unpruned until its two lease files are deleted while no engine of
that model is running.

The cap guards against runtime cache growth: with some models the GPU
backend appends to `*_mldrift_program_cache.bin` on every engine create
([LiteRT-LM#2503](https://github.com/google-ai-edge/LiteRT-LM/issues/2503)).
llamadart can create an engine more than once per loaded model: on the
first generation, tokenization or detokenization after each context create,
and again when speculative decoding, vision, audio or image-count settings
change.

The cache file names carry the model file's name, modification time and size,
so replacing a model file leaves its old caches in place. In a directory
llamadart prunes, the default cap deletes them once their total exceeds 1 GiB;
to reclaim the bytes sooner, delete the `*_mldrift_program_cache.bin` files or
run once with `maxProgramCacheBytes: 0`.

The runtime fails engine creation when it cannot write the cache directory,
on the CPU backend too. A missing `cacheDir` is created, so this affects a
directory that exists and is read-only. The first generation then throws
`LlamaModelException`, or `LlamaUnsupportedException` when
`ComputeDevice.gpu` or `ComputeDevice.npu` was requested.

## Embedding-oriented model params

On native llama.cpp, `LlamaCppModelParams(poolingType: EmbeddingPoolingType.mean)`
overrides the embedding pooling declared by the model. Choices are
`mean`, `cls`, `last` and `none`. With `none`, `embed` returns the last
token's unpooled vector, equivalent to `last` for an input decoded in one
pass. Reranking contexts reject any explicit override. Media embeddings
require `mean`. Web llama.cpp and LiteRT-LM reject explicit overrides with
`LlamaUnsupportedException`.

For `embedBatch(...)`, set `batchSize` and `microBatchSize` explicitly for the
workload and raise `maxParallelSequences` above `1` for true multi-sequence
batching. The decoder defaults do not replace embedding tuning. See
[Embeddings](../guides/embeddings#throughput-tuning-for-embedbatch).

## GenerationParams essentials

For native LiteRT-LM CPU/GPU and LiteRT-LM Web generation, `temp: 0` selects
greedy decoding: llamadart uses `topK: 1` regardless of the requested top-k
value. Positive temperatures retain the requested sampling settings.

```dart
const params = GenerationParams(
  maxTokens: 512,
  temp: 0.7,
  topK: 40,
  topP: 0.9,
  minP: 0.0,
  penalty: 1.1,
  presencePenalty: 0.0,
  frequencyPenalty: 0.0,
  penaltyLastN: 64,
  logitBias: {},
  typicalP: 1.0,
  topNSigma: -1.0,
  xtcProbability: 0.0,
  xtcThreshold: 0.1,
  dynatempRange: 0.0,
  dynatempExponent: 1.0,
  mirostat: 0,
  mirostatTau: 5.0,
  mirostatEta: 0.1,
  dryMultiplier: 0.0,
  dryBase: 1.75,
  dryAllowedLength: 2,
  dryPenaltyLastN: 64,
  drySequenceBreakers: GenerationParams.defaultDrySequenceBreakers,
  topLogprobs: null,
  stopSequences: ['</s>'],
  thinkingBudget: null,
  speculativeDecoding: false,
  speculativeDecodingConfig: null,
);
```

### Sampler controls

On Web, bridge assets v0.1.104+ report typical-p, top-n-sigma, XTC, dynamic
temperature, Mirostat, DRY and logit bias through the loaded core's
`getCompletionCapabilities()`. Check `(await engine.capabilities).samplerControls`
after loading. An unreported option throws `LlamaUnsupportedException`.
`frequencyPenalty`, `penaltyLastN` and adaptive-p remain native llama.cpp
controls.

```dart
final controls = (await engine.capabilities).samplerControls;
final params = GenerationParams(
  maxTokens: 128,
  typicalP: controls.contains(SamplerControl.typicalP) ? 0.95 : 1.0,
  dryMultiplier: controls.contains(SamplerControl.dry) ? 0.8 : 0.0,
);
final reply = engine.generate('Once upon a time', params: params);
```

Important fields:

- `maxTokens`: generation length cap.
- `contextShift`: [continue past a full context window](../guides/generation-and-streaming#context-shift-native-llamacpp)
  on native llama.cpp. Defaults to `null`.
- `temp`: randomness. Native llama.cpp requires a finite value: at most 0
  selects greedy decoding, otherwise 0.000001 to 1000000.
- `topK`, `topP`, `minP`: token filtering controls. WebGPU applies a
  non-zero `minP` only with bridge assets whose `getCompletionCapabilities()`
  reports `minP` and otherwise rejects it; LiteRT-LM rejects it. Native
  llama.cpp requires finite `topP` and `minP`.
- `penalty`: repeat penalty. Native llama.cpp requires a finite value from
  0.001 to 100.
- `frequencyPenalty`: additive penalty per recent occurrence of a token.
  Native llama.cpp accepts finite values from -100 to 100. The default is 0.
- `penaltyLastN`: recent-token window for repeat, frequency and presence
  penalties on native llama.cpp. The default is 64. Use 0 to disable them
  or -1 to use the full context. Larger windows are capped at the context size.
- `logitBias`: map of token IDs in the loaded model's vocabulary to
  additive biases. Finite biases range from -10000 to
  10000. Negative infinity bans a token. Bans with a non-empty grammar,
  including one from tools or `responseFormat`, or with a thinking budget
  throw `LlamaUnsupportedException`. If the bans and runtime suppression
  leave no token to sample, generation throws `LlamaArgumentException`.
  On native llama.cpp, model suppression and `ignoreEos` take precedence over
  a positive bias. DRY can also exhaust the remaining candidates when the
  penalty overflows, including after temperature scaling.
- `topLogprobs`: native llama.cpp and supported WebGPU bridges report the log-probability of each
  generated token. `null` (the default) reports none, 0 reports the sampled
  token, and N up to 20 adds the N most probable alternatives. See
  [Token log-probabilities](#token-log-probabilities).
- `typicalP`: locally typical sampling, in (0, 1]. The
  default, 1.0, disables it.
- `topNSigma`: keeps tokens whose logit is within this many standard
  deviations of the highest one. The default, -1,
  disables it; other values must be positive and finite.
- To disable these samplers when copying existing parameters, reset the
  enabling field and any tuning fields together. For example, use
  `params.copyWith(xtcProbability: 0, xtcThreshold: 0.1)` to disable XTC.
  For dynamic temperature, set `dynatempRange: 0, dynatempExponent: 1`.
  For Mirostat, set `mirostat: 0, mirostatTau: 5, mirostatEta: 0.1`.
  Unsupported runtimes name any leftover tuning fields in the exception.
- `xtcProbability` and `xtcThreshold`: exclude-top-choices sampling. With the
  given probability it removes every candidate at or above
  `xtcThreshold` (greater than 0, at most 0.5; default 0.1) except the least
  likely one. The default probability, 0, disables it, and a threshold needs a
  positive probability.
- `dynatempRange` and `dynatempExponent`: dynamic temperature. A positive
  range varies `temp` by up to that amount with the
  entropy of the candidates, shaped by the exponent (default 1). `temp` minus
  the range must be at least 0.01 as a 32-bit float (`temp: 1` with a range of
  0.99 throws), so the lowest temperature cannot overflow the logits, and an exponent needs a positive range. A non-empty grammar
  (including one from tools or `responseFormat`), a thinking budget,
  `ignoreEos` or a negative-infinity `logitBias`
  throw `LlamaUnsupportedException`, because llama.cpp can then select a
  masked token ([llamadart-native#235](https://github.com/leehack/llamadart-native/issues/235)).
  Native llama.cpp also rejects this sampler when the model suppresses tokens.
- `mirostat`, `mirostatTau` and `mirostatEta`: Mirostat 1 or 2 (0 disables it).
  `mirostatTau` (default 5) and `mirostatEta`
  (default 0.1) must be positive and need a non-zero mode. Mirostat replaces
  the top-K, top-P, min-P and `dist` stages with temperature followed by
  Mirostat; penalties, `logitBias` and the grammar still apply. A positive
  `temp` is required, and `typicalP`, `topNSigma`, XTC and dynamic
  temperature throw `LlamaArgumentException` with it instead of being ignored.
  llama.cpp's own sampler setup also drops the penalties in Mirostat mode;
  llamadart keeps them, so set `penalty: 1` and no presence or frequency
  penalty to match it.
  Without Mirostat the samplers run in the order top-n-sigma, top-K, typical,
  top-P, min-P, XTC, then temperature. Invalid values throw
  `LlamaArgumentException` before decoding. Every value is checked as the
  32-bit float llama.cpp receives, so one that rounds to 0 or infinity throws.
- `adaptiveTarget` and `adaptiveDecay` enable adaptive-p on native llama.cpp.
  A target from 0 to 1 replaces the final seeded draw and steers the average
  probability of selected tokens. Keep a truncation sampler such as `minP`
  to avoid near-random output at low targets. `adaptiveDecay` sets how long
  the average remembers, from 0 to 0.99, with a default of 0.9. To disable
  adaptive-p, set `adaptiveTarget` to -1 and reset `adaptiveDecay` to 0.9.
  Adaptive-p requires positive `temp` and throws `LlamaArgumentException`
  when combined with Mirostat. Speculative decoding can change seeded output.
- `dryMultiplier`, `dryBase`, `dryAllowedLength`, `dryPenaltyLastN` and
  `drySequenceBreakers`: the "Don't Repeat Yourself" (DRY) repetition penalty.
  A `dryMultiplier` above 0 (at most 100; `llama-server`
  suggests 0.8) turns it on. A token that would extend a sequence already
  seen in the last `dryPenaltyLastN` tokens (1 or more, default 64, capped at
  the context size reported by llama.cpp, including the prompt) beyond
  `dryAllowedLength` tokens (0 or more, default 2, below the capped window)
  loses `dryMultiplier * dryBase ^
  (length - dryAllowedLength)` from its logit, with `dryBase` from 1 to 100
  (default 1.75). llama.cpp limits the exponent for long repeats. The
  resulting penalty can still overflow and set the logit to negative
  infinity. A sequence breaker restarts the count: text on either side
  of one is not a repeat, and a token that is a breaker by itself is never
  penalized. `drySequenceBreakers` defaults to newline, `:`, `"` and `*`
  (`GenerationParams.defaultDrySequenceBreakers`); an empty list uses none,
  and a list holds at most 64 distinct non-empty strings of at most 40 UTF-8
  bytes without NUL characters. DRY runs right after the penalties and
  runtime suppression, before a grammar, its strict-grammar fast path or a
  thinking budget and before top-n-sigma and the other samplers, and also
  with Mirostat. While
  `dryMultiplier` is 0 the other DRY fields are ignored and not validated, so
  `copyWith(dryMultiplier: 0)` turns DRY off. Invalid values throw
  `LlamaArgumentException` before decoding. With token bans or runtime
  suppression, llamadart rejects the settings with `LlamaArgumentException`
  before decoding when the remaining candidate count, DRY window and
  temperature cannot guarantee a finite candidate. A sparse mask can allow a
  longer window because DRY needs distinct repeat continuations to exhaust
  the remaining candidates. A non-empty grammar (including one from tools or
  `responseFormat`) or a thinking budget can leave a single valid token, so
  llamadart applies the same check with one remaining candidate: it accepts
  settings only when `2 * dryMultiplier * dryBase ^ (window - 1 -
  dryAllowedLength)`, divided by `temp` when `temp` is below 1, stays a finite
  32-bit float. The defaults (0.8, 1.75, 2, 64) pass at any valid `temp`. If
  validation rejects the settings, it names `dryMultiplier`; lower
  `dryMultiplier`, `dryBase` or `dryPenaltyLastN`, raise `temp`, or allow
  more tokens. A grammar or thinking budget seeds DRY with the prompt
  wherever it seeds the repeat penalties. Sampler setup scans the vocabulary
  for the breakers on each request that enables DRY.
- `presencePenalty`: llama.cpp presence penalty (finite, -100 to 100 on native
  llama.cpp); `0.0` preserves the
  existing behavior. WebGPU applies it only with bridge assets whose
  `getCompletionCapabilities()` reports `presencePenalty`. Other WebGPU assets
  and LiteRT-LM web reject non-zero values rather than silently ignoring them.
- Native LiteRT-LM applies `penalty` and `presencePenalty` through its
  per-send repetition penalty API. They
  count only the tokens the current send generates, not the prompt or
  earlier turns, so outputs differ from llama.cpp. The default `penalty` of
  `1.1` stays unapplied so default requests keep their output; a `penalty`
  below `1.0` or combined with speculative decoding throws
  `LlamaUnsupportedException`.
- `thinkingBudget`: llama.cpp reasoning-token cap, native with the
  reasoning-budget API exported, or WebGPU with bridge assets whose `getCompletionCapabilities()` reports `thinkingBudget`.
  Use `ThinkingBudget(maxTokens: ...)` with `engine.create(...)` to use
  template delimiters automatically, or specify `startTag` and `endTag` for
  raw generation. `0` forces the end delimiter immediately; on Qwen3-Coder XML
  templates the forced text is a line break before it, appended to any
  `forcedMessage`, as llama.cpp does. Any `thinkingBudget`
  is incompatible with speculative decoding, and unsupported backends reject
  it explicitly. Native LiteRT-LM applies it to native chat generation on
  bundles whose first response channel is a thinking channel, such as Gemma
  4: it caps the tokens in that channel, then closes it with the bundle's own
  end marker, so `startTag` and `endTag` do not apply. It rejects `0`
  (LiteRT-LM reads a zero budget as none), `forcedMessage` and raw prompt
  generation. `maxTokens` still counts thinking tokens.
- `speculativeDecoding` / `speculativeDecodingConfig`: opt-in speculative
  decoding. Native LiteRT-LM uses the boolean, or a
  `SpeculativeDecodingConfig.backendDefault()` or `.mtp()` config without
  draft tuning, on bundles that carry a speculative drafter; native llama.cpp takes any `SpeculativeDecodingConfig`
  strategy permitted by its active capabilities (the restricted Android Vulkan
  Qwen3.5 path reports none), and `draftMicroBatchSize` sizes its draft context's micro-batch.
  `draftModel` is a `ModelSource` that native backends download
  and cache when a generation starts, with `draftModelDownload`. WebGPU takes
  the strategies its bridge assets report, with a remote `draftModel` whose
  URL the runtime fetches, and URLs for the n-gram cache paths, and rejects
  `draftMicroBatchSize`. LiteRT-LM WebGPU accepts the boolean or one of the
  two LiteRT-LM configs above after a successful `loadMtp` load. It rejects
  all draft tuning fields and external draft models.
  See [Speculative decoding](../guides/performance-tuning#speculative-decoding).
- `seed`: deterministic replay when set.
- `grammar`: constrained decoding with GBNF.
- `ignoreEos`: supported llama.cpp runtimes suppress all end-of-generation
  tokens in target sampling, as the `--ignore-eos` CLI option does, so generation
  runs until `maxTokens`, the context limit, a stop sequence (including the
  chat template's own stop strings) or cancellation, for benchmarks that need
  a fixed token count. From llamadart-native `v1.1.1-1`, speculative drafts
  receive `logitBias`, model-suppressed tokens and `ignoreEos`. Draft-model
  strategies with a backend sampler apply these controls during sampling.
  N-gram, DFlash2 and LiliCorr drafts stop before a banned token. Older
  runtimes draft without these controls and the target rejects banned tokens. Some
  vocabularies count tool-call and fill-in-the-middle markers as
  end-of-generation, so a model cannot close a tool call with it set. A
  non-empty grammar, including tool-call grammars (any `ToolChoice` but
  `none`) and `responseFormat` grammars, throws `LlamaUnsupportedException`.
  On Web, bridge assets v0.1.97+ must report `ignoreEos` on the loaded core.
  Check `(await engine.capabilities).supportsIgnoreEos` after loading. LiteRT-LM
  rejects it.

Native llama.cpp checks these values before decoding and throws
`LlamaArgumentException` for a non-finite or out-of-range value. Overflowing
float32 logits (for example `penalty: 1e35` with a `logitBias` of -10000, or a
denormal `temp`) otherwise abort the process or silently violate a grammar.

After a model loads, `engine.capabilities` reports which of these options the
runtime applies. `LlamaEngine` rejects requested controls absent from
`samplerControls`, including for custom backends. Custom backends handle
admission for the remaining options they implement. Built-in runtimes
reject unsupported non-default options as described below.

| Option | `LlamaEngineCapabilities` field | llama.cpp native | WebGPU | LiteRT-LM native | LiteRT-LM web |
| --- | --- | --- | --- | --- | --- |
| `penalty` | `supportsPenalty` | Yes | Yes | Runtime export resolves | No |
| `presencePenalty` | `supportsPresencePenalty` | Yes | Bridge reports | Runtime export resolves | No |
| `frequencyPenalty`, `penaltyLastN`, `logitBias`, `typicalP`, `topNSigma`, XTC, dynamic temperature, `mirostat`, adaptive-p, DRY | `samplerControls` | Yes | No | No | No |
| `topLogprobs` | `supportsTokenLogprobs` | Yes, without speculative decoding | Bridge assets v0.1.112+ with runtime support, without speculative decoding | No | No |
| `contextShift` | `supportsContextShift` | Yes, for text generation with shiftable memory and without speculation or infill | No | No | No |
| `minP` | `supportsMinP` | Yes | Bridge reports | No | No |
| `thinkingBudget` | `supportsThinkingBudget` | Runtime export resolves | Bridge reports | Runtime export resolves and the bundle declares a thinking channel | No |
| `grammar`, `grammarTriggers`, `preservedTokens` | `supportsGrammar` | Yes | Yes | No | No |
| `grammarLazy` | `supportsLazyGrammar` | Yes | With the `lazyGrammar` runtime probe | No | No |
| `ignoreEos` | `supportsIgnoreEos` | Yes, without a grammar | Bridge assets v0.1.97+ with the loaded-core flag, without a grammar | No | No |
| Stream batching thresholds | `supportsStreamBatching` | Yes | Ignored | Yes | No |
| Speculative strategies | `speculativeDecodingStrategies` | All, subject to draft/model requirements | Bridge reports | `backendDefault`, `mtp` unless the bundle declares no drafter | None |

Native llama.cpp keeps `mtp` in the set because it accepts an external MTP
`draftModel`. In-file MTP instead needs a target model with an MTP head and
`loadMtp: true`. The `draftSimple`, `draftEagle3`, `draftDflash` and `draftDspark`
strategies require `draftModel`; a missing draft throws `LlamaArgumentException`
at generation start. Advertising a strategy does not waive these requirements.

### Token log-probabilities

With `GenerationParams(topLogprobs: N)`, native llama.cpp and WebGPU with
compatible bridge assets v0.1.112+ report one
`LlamaGeneratedTokenLogprobs` per generated token: the sampled token and the N
most probable alternatives, each with its token ID, UTF-8 bytes and natural-log
probability. Check `(await engine.capabilities).supportsTokenLogprobs` first;
older WebGPU assets, LiteRT-LM and custom backends that do not report them throw
`LlamaUnsupportedException`, as does speculative decoding, and a value outside
0 to 20 throws `LlamaArgumentException`.

```dart
final completion = await engine
    .create(messages, params: const GenerationParams(topLogprobs: 3))
    .collect();
for (final token in completion.logprobs!) {
  print('${token.sampled.text}: ${token.sampled.probability}');
}

final stream = engine.generate(
  prompt,
  params: const GenerationParams(topLogprobs: 0),
);
await for (final text in stream) {
  // Entries for the text so far, growing as tokens arrive.
  final entries = rawTokenLogprobs(stream)!;
}
```

- **Raw distribution.** Values are a softmax over the model's logits at each
  position, before logit bias, repetition, frequency and presence penalties,
  grammar and temperature, as `llama-server` reports by default
  (`n_probs`, without `post_sampling_probs`). A grammar or sampler can pick a
  token that is not among the alternatives, and the sampled token can have a
  low probability. Post-sampling probabilities are not available: they need a
  new `llamadart-native` export.
- **Where they arrive.** `create` puts the tokens whose bytes arrived since
  the previous chunk on `chunk.choices.first.logprobs` and all of them on
  `LlamaCompletion.logprobs`; a chunk's text can lag its tokens (a token
  holding part of a multi-byte character, reasoning, tool-call markup the
  parser holds back), and tokens the parser never shows as text arrive with
  the final chunk. `rawTokenLogprobs(stream)` returns the list for a
  `generate` stream, which grows as bytes arrive. The chunk JSON follows
  OpenAI's `logprobs.content` shape and adds the token `id`.
- **Bytes.** A token can hold part of a multi-byte character. Entry `bytes`
  are the bytes the token added to the stream (alternatives render special
  tokens as text), so the bytes of consecutive entries concatenate to the
  streamed bytes even when a character spans two tokens. `text` replaces a
  partial character with U+FFFD.
- **Stop sequences.** A token a stop sequence removes entirely is not
  reported; a token it cuts into is, with all its bytes. On WebGPU, opt-in
  logprobs use the raw sampled bytes for the stream and match stop sequences
  before decoding UTF-8, as native does.
- **Cost.** Each recorded token costs one pass over the vocabulary logits plus
  the top-N selection. On native llama.cpp this runs in Dart and costs about
  0.5 ms at a 152,000-token vocabulary. On WebGPU it runs in the Wasm core.

The capability flags are `false` and the sampler and strategy sets are empty
before a load. Native
LiteRT-LM reads speculative, image and audio support from the bundle's
declaration, which only a custom runtime older than LiteRT-LM v0.18.0 can under-report
([litert-lm-native#60](https://github.com/leehack/litert-lm-native/issues/60)); a `false` does not
reject the request, and a runtime failure it explains throws
`LlamaUnsupportedException`. Use it to
send a control only where it applies:

```dart
final capabilities = await engine.capabilities;
final params = GenerationParams(
  minP: capabilities.supportsMinP ? 0.05 : 0.0,
  penalty: capabilities.supportsPenalty ? 1.1 : const GenerationParams().penalty,
);
```

`engine.backendGenerationCapabilities` is deprecated; `capabilities` reports
the same controls and the rest.

Native GGUF `stopSequences` suppress the first completed marker and any text
following it, including markers split across tokens or embedded inside a token.
Text before the marker is returned in full, and chat content keeps whitespace
that ends there. Empty stops are ignored. Unfinished marker prefixes are emitted when generation
ends without a match. Template tokens listed in `preservedTokens` remain
available to the chat parser; identical stop entries are excluded from native
text matching. This applies to ordinary and speculative generation, and
WebGPU excludes the same stop entries.

## Practical tuning defaults

- Deterministic extraction: lower `temp` (`0.1-0.3`) + explicit stops.
- General chat: `temp` around `0.6-0.9`, `topP` around `0.9-0.95`.
- Tool calling: stable `temp` and sufficient `maxTokens` for call payload.
