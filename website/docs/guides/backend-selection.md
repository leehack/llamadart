---
title: Choosing llama.cpp or LiteRT-LM
sidebar_label: llama.cpp or LiteRT-LM
description: Decide when to use GGUF with llama.cpp or .litertlm bundles with LiteRT-LM in llamadart.
---

For pre-load desktop setup information, run `dart run llamadart:doctor --json`
or call `collectLlamaRuntimeSetupReport()`; see the
[setup report contract](../platforms/diagnose-setup#desktop-setup-report).
It reports pinned publication policy and override presence. It does not choose
or initialize a runtime, validate GPU usability or replace loaded-model
capabilities. Web/mobile require separate app/device/browser validation.

With a llama.cpp runtime older than ggml `0.28.0` (llamadart-native
`v0.8.0`), native Qwen3.5 loaded with Vulkan GPU layers on Android is limited
to ordinary text on some GPUs; check loaded-model capabilities and see
[Android Vulkan](../platforms/known-platform-issues#android). The bundled
runtime has no such limit.

## Quick answer

Terms such as runtime and backend module are defined in the
[glossary](./glossary).

| Choose this | Best fit | Tradeoffs |
| --- | --- | --- |
| `llama.cpp` / GGUF | Broad model catalog, many quantizations, embeddings, LoRA, state persistence, grammar constraints, multimodal, experimental opt-in Android arm64 Hexagon HTP and Linux x64 Intel OpenVINO (`npu`), and low-level runtime tuning. | GPU/NPU support depends on the device, driver, model and bundled module. See [Hexagon device evidence](./android-npu#hexagon-device-evidence). OpenVINO hardware qualification is pending. |
| LiteRT-LM / `.litertlm` | LiteRT-LM bundles, Gemma 4 LiteRT-LM variants, Android GPU/NPU delegate experiments, and app flows that only need text generation/chat. | Smaller model catalog and fewer exposed runtime features today. Unsupported llama.cpp-only options are rejected. |

- Start with GGUF / llama.cpp if you need the broadest model support or
  embeddings, dynamic LoRA adapters, grammar constraints, state persistence, or
  multimodal projectors.
- Start with LiteRT-LM if your model already ships as a `.litertlm` bundle and
  your app mainly needs text generation or chat on mobile or web.
- On desktop, GGUF / llama.cpp is usually the more complete production runtime
  unless your product specifically ships LiteRT-LM bundles.
- On Android, benchmark LiteRT-LM `cpu`, `gpu`, and `npu` separately when the
  model and device support them. See
  [Pixel Tensor LiteRT-LM measurements](./performance-tuning#litert-lm-on-pixel-tensor-devices)
  for the latency and throughput trade-off when choosing `ComputeDevice.cpu`
  or `auto`. See [Android NPU setup](./android-npu) for LiteRT-LM NPU bundles and opt-in llama.cpp Hexagon HTP.
- If both formats exist for your model, [measure](#measure-before-choosing)
  before choosing.
- Log `engine.getBackendName()` so support reports name the actual runtime.

## Checking the loaded runtime

After a load, `engine.runtime` is `LlamaRuntime.llamaCpp` for GGUF, native or
WebGPU, and `LlamaRuntime.liteRtLm` for a bundle. `await engine.capabilities`
reports what that runtime supports for the loaded model, so an app can offer
only what works instead of checking the file extension:

```dart
final caps = await engine.capabilities;
final params = GenerationParams(
  minP: caps.supportsMinP ? 0.05 : 0.0,
  penalty: caps.supportsPenalty ? 1.1 : const GenerationParams().penalty,
);
final offerTools = caps.supportsToolCalling;
final offerImages = caps.supportsVision;
```

The [support matrix](../platforms/support-matrix#features-by-runtime) lists
what each runtime reports.

## How routing works

`LlamaBackend()` picks the runtime from the model format: LiteRT-LM bundles run
on LiteRT-LM, and GGUF files run on llama.cpp. The `LlamaEngine` API is the
same for both, including `ChatSession` on native.

Native targets read the model file's header to pick the runtime, and web
targets pick it from `format:` or the URL's extension:

```mermaid
flowchart TD
    Source["Model source"] --> Target{"Target"}
    Target -->|"Native"| Header{"File header"}
    Target -->|"Web"| UrlHint{"format: or URL path extension"}
    Header -->|"Recognized, and format: or extension agrees"| ByHeader["Runtime of that header:<br/>GGUF to llama.cpp,<br/>LITERTLM to LiteRT-LM"]
    Header -->|"Recognized, but format: or extension contradicts it"| Mismatch["LlamaModelFormatException"]
    Header -->|"Not recognized"| Hint{"format: or extension"}
    Hint -->|"LiteRT-LM or .litertlm"| LiteRtNative["LiteRT-LM"]
    Hint -->|"Anything else"| LlamaCpp["llama.cpp"]
    UrlHint -->|"LiteRT-LM or .litertlm"| LiteRtWeb["LiteRT-LM"]
    UrlHint -->|"Anything else"| WebGpu["llama.cpp WebGPU bridge"]
```

On LiteRT-LM Web, a cancel request lets generation end normally when the runtime
returns a `LiteRtLmError` with code `CANCELLED` or an error with the exact
message `Task cancelled` from an older runtime. Keep handling
`LlamaInferenceException` after `cancelGeneration()` because other errors,
including abort errors, still surface. Both cancellation errors also surface
when there was no cancel request.

Native targets read the file header (`GGUF` or `LITERTLM`), so a file named
without a model extension, such as a download cached as `download`, still
loads in the right runtime. Only when the header is unrecognized do they fall
back to the extension: `.litertlm` runs on LiteRT-LM and anything else on
llama.cpp. A header that contradicts the extension, such as a GGUF file named
`model.litertlm`, throws `LlamaModelFormatException` instead of loading in
either runtime.

Web targets hand the URL to the runtime, which fetches it, so nothing reads the
content first: a `.litertlm` URL path runs on LiteRT-LM and anything else on
the llama.cpp WebGPU bridge. For a URL without a model extension, name the
format:

```dart
await engine.setModel(
  LlamaModel(
    ModelSource.url(
      Uri.parse('https://example.com/download?id=42'),
      format: ModelFormat.liteRtLm,
    ),
  ),
);
```

On native targets, `format:` names the format of a file whose header is
unrecognized; a recognized header that contradicts it throws
`LlamaModelFormatException`. LiteRT-LM still picks its Gemma 4 and Qwen
chat-template defaults from the file name, so pass a `fileName:` such as
`gemma-4-E2B-it.litertlm` when the URL does not name the model.

```dart
final engine = LlamaEngine(LlamaBackend());

// GGUF routes to llama.cpp.
await engine.setModel(
  LlamaModel(ModelSource.path('models/model-Q4_K_M.gguf')),
);

// .litertlm routes to LiteRT-LM. setModel replaces the GGUF model.
await engine.setModel(
  LlamaModel(ModelSource.path('models/gemma-4-E2B-it.litertlm')),
  params: const ModelParams(device: ComputeDevice.gpu),
);
```

## Choosing the device

`ModelParams.device` picks the device for either runtime. `ComputeDevice.auto`,
the default, keeps each runtime's own default:

| Runtime | `ComputeDevice.auto` |
| --- | --- |
| llama.cpp native | Every layer on the best GPU backend that loads; the CPU when no GPU module or device is present, on Android, on an iOS simulator and on macOS x86_64, Rosetta included ([#1597](https://github.com/leehack/llamadart/issues/1597)). |
| llama.cpp Web | The bridge's default: WebGPU when the browser has it, otherwise the WebAssembly CPU runtime. |
| LiteRT-LM native | GPU on Android, iOS and macOS; CPU on Linux and Windows. |
| LiteRT-LM Web | WebGPU, without a probe. |
| Image generation | The first GPU the stable-diffusion runtime reports, otherwise the CPU; the CPU on macOS x86_64, Rosetta included ([#1600](https://github.com/leehack/llamadart/issues/1600)). |
| Decision models | As llama.cpp, through the encoder's `ModelParams`. |

Under `auto`, `preferredBackend` and `gpuLayers` still narrow the choice, as
before: `gpuLayers: 0` or a CPU or BLAS `preferredBackend` selects the CPU on
both runtimes, and a GPU `preferredBackend` (Vulkan, Metal, CUDA, OpenCL or
HIP) selects the LiteRT-LM GPU backend.

On Linux, native llama.cpp preflights the Vulkan loader and device list before
automatic backend initialization. If Vulkan is unavailable, `GpuBackend.auto`
loads the other bundled modules (CPU, BLAS, CUDA, HIP and OpenCL as applicable)
without changing your device preference or GPU layer count. An explicit
`GpuBackend.vulkan` load throws `LlamaUnsupportedException`; install a compatible
Vulkan driver and ICD, choose `GpuBackend.auto`, or choose `GpuBackend.cpu`.
A passing loader probe does not establish full driver compatibility.

On Windows x64 an app can also
[download CUDA after install](../platforms/native-build-hooks#download-cuda-after-install-windows-x64)
and pass its directory as `ModelParams.cudaRuntimeDir`, instead of bundling the
`cuda` module.

The device you pick decides whether a load runs, falls back to the CPU or
throws:

```mermaid
flowchart TD
    Device{"ModelParams.device"}
    Device -->|"auto"| Auto["Runtime default:<br/>best GPU that loads, otherwise the CPU"]
    Device -->|"cpu"| Cpu["CPU, no GPU layers"]
    Device -->|"gpu"| GpuCheck{"GPU module<br/>and device present?"}
    Device -->|"npu"| NpuCheck{"NPU path available on this platform and model?"}
    GpuCheck -->|"Yes"| Gpu["GPU"]
    NpuCheck -->|"Yes"| Npu["NPU"]
    GpuCheck -->|"No"| Throw["LlamaUnsupportedException,<br/>never another device"]
    NpuCheck -->|"No"| Throw
```

`cpu`, `gpu` and `npu` are requirements. The model runs there, or the load
throws `LlamaUnsupportedException` naming the device, runtime and platform; it
never falls back to another device:

- `cpu` loads no GPU layers and, on llama.cpp, only the CPU module.
- `gpu` on llama.cpp needs a GPU module and device for `preferredBackend`, and
  uses Vulkan on Android when `preferredBackend` is `auto`. Android Vulkan
  is experimental and fails on some
  devices; keep `auto` or `cpu` there unless you have validated your target
  devices
  ([known limitations](../platforms/known-platform-issues)). On
  an iOS simulator a local GPU load throws, since the simulator GPU reports
  `MTLGPUFamilyApple2` and llama.cpp's Metal kernels need
  `MTLGPUFamilyApple7`
  ([#950](https://github.com/leehack/llamadart/issues/950)); use `auto` or
  `cpu` there, or a physical device. Under `ComputeDevice.auto`, an explicit
  GPU `preferredBackend` such as `GpuBackend.metal` loads on the CPU and logs a
  warning on a simulator. On macOS x86_64 it uses Metal, which returns
  garbled output on Intel Macs with AMD GPUs ([#1597](https://github.com/leehack/llamadart/issues/1597));
  there an explicit local GPU `preferredBackend` other than Metal, such as
  `GpuBackend.vulkan`, under `ComputeDevice.auto` also loads its GPU layers on
  Metal and logs a warning. On
  the Web it needs a WebGPU adapter and a bridge that loads GPU layers. On
  LiteRT-LM it needs the GPU backend: Linux arm64 has none, and macOS x64 has
  no LiteRT-LM runtime.
- `npu` targets NPU execution on Android arm64: LiteRT-LM vendor NPU dispatch
  (`.litertlm` bundles) or opt-in llama.cpp Qualcomm Hexagon HTP (`HTP0`, GGUF
  with `hexagon` bundled and extracted `ModelParams.hexagonAssetsDir`).
  On Linux x64 it selects experimental OpenVINO for GGUF. Unavailable
  platforms, devices and bundles throw `LlamaUnsupportedException`.

### Experimental remote RPC offload

`GpuBackend.rpc` selects registered ggml RPC devices for native llama.cpp.
Web and LiteRT-LM reject the selection with `LlamaUnsupportedException`.
Android's default `GpuBackend.auto` still selects the CPU.

1. Build `libggml-rpc` and `ggml-rpc-server` from the exact llama.cpp
   revision used by your installed llamadart-native runtime. The module,
   workers, and llama.cpp core must match versions. Load the module against
   the same ggml library image used by llamadart. The native bundle does not
   ship this module. For a consolidated macOS build, the module must link
   to the bundle's `libllamadart.dylib`. On Android, build the module with
   `-DANDROID_STL=c++_static`, because the bundled ggml libraries do not
   export the C++ runtime.
2. Start the workers. For a worker on the app host, bind it to loopback
   (`ggml-rpc-server -H 127.0.0.1 -p 50052`). Traffic is unencrypted and
   unauthenticated. Use a trusted private network for a remote worker.
3. In the host application, call `ggml_backend_load` for the module, find
   the `RPC` registry with `ggml_backend_reg_by_name`, and resolve
   `ggml_backend_rpc_add_server` with `ggml_backend_reg_get_proc_address`.
   Call the function for each worker endpoint and register each returned
   registry with `ggml_backend_register`. Finish registration before any
   model load or device enumeration. The native registry is process-wide
   and concurrent registration is unsafe.
4. Load with `ModelParams(preferredBackend: GpuBackend.rpc)`. A missing
   registered worker device throws `LlamaUnsupportedException` before
   the model loads. For example, with two registered RPC devices, use
   `gpuDevices: [0, 1], tensorSplit: [0.5, 0.5]` for an equal layer split.
   Indices follow device registration order and refer only to RPC devices.

`listGpuDevices()` includes registered RPC devices and reports their memory
fields as zero. Use `listGpuDevices(probeBackends: [GpuBackend.rpc])` to
query live memory. This contacts every registered RPC worker. `getVramInfo()`
reports local device memory. A model load can still contact registered
workers under `auto`, including during native selection, device property
queries and Linux or Windows `gpuMemoryFit`.

If a worker drops during an RPC, the native runtime aborts the whole app.
A stalled worker can block cancellation, disposal and exit indefinitely
because RPC has no timeout. Finish or cancel requests and await engine
disposal before stopping workers.

Our tests covered only macOS arm64 and Linux arm64, with CPU workers on the
same machine as the client. A user also ran llamadart 0.36.0 on a Pixel 6 with
one Metal worker on a Mac: layers loaded on the worker, at about 11.7 tokens
per second against 24.3 on the phone alone ([Pixel 6 report](https://github.com/leehack/llamadart/issues/3310#issuecomment-8006369316)).
RPC is meant for models too large for one device; expect it to be slower for a
model that already fits. Windows, iOS (including the simulator) and other GPU
workers are untested, as are several workers on Android.

### OpenVINO NPU on Linux x64

[Bundle the OpenVINO sidecar](../platforms/native-build-hooks#package-the-openvino-sidecar-on-linux-x64)
with `linux-x64: [cpu, openvino]`. Install the Intel NPU kernel driver,
firmware, user-mode driver and Level Zero loader. Call
`probeLlamaCppOpenVino(cacheDir: ...)` before loading models. The probe
reports a typed status, for example `missingDriver`, `deviceAccessDenied`,
`versionMismatch`, or `foreignRuntime`. The latter means the owner found a
different OpenVINO, oneTBB, OpenCL-loader or ggml binding, or a conflicting
plugin layout. A future LiteRT-LM OpenVINO runtime would need to share the
same runtime files in the same directory to coexist
([#2456](https://github.com/leehack/llamadart/issues/2456)).

When the probe is available, load GGUF with
`LlamaCppModelParams(device: ComputeDevice.npu, openVinoCacheDir: ...)`.
A failed open throws `LlamaOpenVinoUnsupportedException` with the owner
status and safe detail. `auto` leaves OpenVINO out of device selection.
Windows x64 has no published sidecar. Lunar Lake and Panther Lake hardware
qualification is pending ([#2554](https://github.com/leehack/llamadart/issues/2554)).

OpenVINO NPU uses one sequence and refuses speculative decoding, MTP,
embeddings, reranking, GPU placement and memory fitting, row/tensor split and
a GPU MoE cache. Keep the Intel distribution license and oneTBB notices with
the sidecar when distributing an app. See [runtime parameters](../configuration/runtime-parameters)
for cache and environment settings.

Android llama.cpp refuses GPU loads when a Qualcomm or Imagination (PowerVR)
proprietary Vulkan device is registered, unless an explicit preference such as
`GpuBackend.opencl` selects a registered non-Vulkan GPU. When the guard
refuses a load, `ComputeDevice.gpu` throws `LlamaUnsupportedException` and
`ComputeDevice.auto` falls back to CPU with a warning.
See the [Android Vulkan driver check](../platforms/known-platform-issues#android).

Selecting llama.cpp OpenCL on Adreno 750 throws `LlamaUnsupportedException`
under both `ComputeDevice.auto` and `ComputeDevice.gpu`. The Adreno kernels
can produce incorrect output on this GPU. Use the Android CPU default or
set `ComputeDevice.cpu` explicitly.
[llamadart-native#367](https://github.com/leehack/llamadart-native/issues/367).

For llama.cpp on Google Tensor phones, start with `auto` (the Android CPU
default) or `cpu`. Try Vulkan only if your own measurements on the target
device and model justify it. The bundled llama.cpp OpenCL backend cannot use
Mali or PowerVR. See the [Android measurements](../platforms/known-platform-issues#android).
For the Tensor G6 NPU, use [LiteRT-LM's Android NPU setup](./android-npu).

After a native load, `getLoadReport()` shows what automatic selection chose
and records adjustments such as `platformDefaultCpu` for the Android llama.cpp
CPU default or `gpuDeviceRefused` when the Vulkan driver guard forced CPU.
The [load report](../configuration/runtime-parameters#inspect-the-selected-configuration)
also reports a completed LiteRT-LM GPU-to-CPU retry.

Native LiteRT-LM starts its runtime on the first call that needs it, such as
the first generation or `tokenize`. An explicit GPU that fails to start
throws `LlamaUnsupportedException` at that point. An explicit NPU requires
NPU placement ABI 1 from litert-lm-native `v0.20.0-1` or newer to confirm
admission during initialization. The pinned runtime provides this ABI. After
upgrading llamadart, an explicit NPU request on an older custom runtime now
throws `LlamaUnsupportedException` and prevents silent CPU fallback. With
turn-progress ABI 1, explicit NPU streams after observed participation. Older
runtimes hold output until completed-turn verification. A CPU-only or unverified
completed turn throws `LlamaUnsupportedException`, including after early output.
Cancel or failure preserves text already delivered. After an early NPU reply
matches a Dart stop sequence, visible output stops and native generation drains
to EOS or a generation limit for final verification.
Under `auto`, a GPU engine that fails to start is
retried on the CPU with a `LlamaLogLevel.warn` record, and
`getBackendName()` then reports `LiteRT-LM cpu`; if the CPU engine fails too,
the GPU error is thrown, as `LlamaModelException` when the runtime reports no
engine. Neither failure is remembered: the next call that needs an engine tries
the GPU and then the CPU again, with another warning, so a cause such as an
unwritable cache directory can be fixed without reloading the model. The
retry applies only when neither `device` nor the deprecated `liteRtLmBackend`
or `LiteRtLmBackend(preferredBackend:)` names a device.
After a successful CPU fallback, backend-SPI callers can free and recreate the
context with the same automatic backend hints; the new context stays on the
CPU. Explicit GPU or NPU context requests still require reloading the model.
When `auto` already resolves to CPU (the Linux/Windows default, `gpuLayers: 0`,
or a CPU preference), an engine-create failure throws `LlamaModelException`
without a second attempt. Under `cpu`, an engine the runtime cannot create
throws `LlamaModelException` at that first call. Windows arm64 has no LiteRT-LM runtime.

For native LiteRT-LM, `numberOfThreads` applies only to the CPU, including a
CPU retry under `auto`. `LiteRtLmModelParams.prefillChunkSize` applies only to
CPU. For an explicit Android arm64 NPU request, llamadart discovers the
dispatcher in the app's extracted native library directory unless you set
`dispatchLibDir`. Use `probeLiteRtLmNpuDispatch()` to check delivery before
downloading the model. An explicit `device` that conflicts with a LiteRT-LM
option throws `LlamaUnsupportedException` at load. Automatic selection
applies each option only on the corresponding backend.

`ModelParams.validate()`, which every `LlamaEngine` load calls before any
download, throws `LlamaArgumentException` when `device` contradicts another
field: `cpu` with a GPU `preferredBackend`, `gpu` or `npu` with a CPU or BLAS
`preferredBackend` or `gpuLayers: 0` (`npu` also rejects any non-`auto`
`preferredBackend` on `LlamaCppModelParams` / `ModelParams`), or any explicit
device with the deprecated `liteRtLmBackend`. Native platforms also reject
`gpu` or `npu` with
`splitMode: ModelSplitMode.none` and a negative `mainGpu`, which native
llama.cpp runs on the CPU. The WebGPU bridge ignores negative `mainGpu`
values; explicit `gpu` still requires an adapter and active GPU layers after
load.

## Check a load before it runs

`LlamaEngine.checkLoad` runs the checks `setModel` runs before any file
resolves, and only those: it downloads nothing, reads no file, starts no
runtime and leaves a loaded model in place. Use it to grey out a model or a
device in a picker before the user waits for a download.

```dart
final engine = LlamaEngine(LlamaBackend());
final model = LlamaModel(ModelSource.parse('hf://owner/repo/model.litertlm'));
const params = ModelParams(device: ComputeDevice.gpu);

final check = await engine.checkLoad(model, params: params);
if (check.status == LlamaLoadCheckStatus.unsupported) {
  print('Cannot load here: ${check.reason}');
} else {
  // supported, deferred or unknown: the load checks the rest.
  await engine.setModel(model, params: params);
}
```

| Status | Meaning |
| --- | --- |
| `supported` | Every pre-load check passed. `format`, `runtime` and `device` say what the load would use; `ComputeDevice.auto` is resolved by the runtime at load. |
| `unsupported` | `setModel` would throw `error`, a `LlamaUnsupportedException` naming the missing capability and the platform or runtime condition, before any download. |
| `deferred` | Neither `ModelSource.format` nor the file name names the format, so the load checks the runtime once it reads the file. Set `ModelSource.format` to check earlier. |
| `unknown` | The backend cannot tell before loading: a backend without `BackendLoadCheck`, such as `LlamaEngine(LiteRtLmBackend())` or a custom `LlamaBackend`, or a single-runtime backend given a file name of another format, which it loads anyway. |

`setModel` and `checkLoad` share one check, so a report is `unsupported`
exactly when the load would fail before downloading. A `supported` report is
not proof the load succeeds: like `dart run llamadart:doctor`, it reports
policy, and the native library or browser assets, LoRA adapter limits, the
file and its memory are checked by the load. For LiteRT-LM it opens no runtime
library, so a legacy (`v0.18.x`) `LLAMADART_LITERT_LM_LIB_DIR` runtime on Linux
or Windows reports embeddings as `supported`, then throws
`LlamaUnsupportedException` when it creates the embedding engine. `checkLoad` takes no
`ModelLoadOptions`, so `setModel`'s download-option rejections (a `sha256`
with a projector, credentials across hosts, options a URL-loading backend does
not take) are not reported. `engine.capabilities` keeps describing the loaded model
only. A custom backend joins the check by implementing `BackendLoadCheck` from
`package:llamadart/backend.dart`.

`ModelParams.liteRtLmBackend` and `LiteRtLmBackendPreference` are deprecated
and keep working until 1.0. Under `device: auto` they still choose the
LiteRT-LM backend alone, for example to run llama.cpp on the CPU and LiteRT-LM
on the GPU from one `ModelParams`, and an unavailable choice still throws
`LlamaModelException`.

Formats are not interchangeable: a GGUF file cannot run through LiteRT-LM, and
a `.litertlm` bundle cannot run through llama.cpp. Load and generation
parameters are validated against the selected runtime. `llamadart` rejects
unsupported options for `.litertlm` loads instead of ignoring them, so a GGUF
tuning profile cannot appear to work while doing something different under
LiteRT-LM.

Pass a remote `ModelSource` to `LlamaEngine.load` or `setModel` for download
and cache flows. Native
targets cache remote GGUF and `.litertlm` sources before loading a local file.
Web targets pass simple unauthenticated `.litertlm` URLs to the LiteRT-LM
JavaScript runtime.

## What each runtime supports

The per-feature comparison (platforms, embeddings, LoRA, grammar, tool calling,
multimodal, tokenization and more) is in
[Features by runtime](../platforms/support-matrix#features-by-runtime). Rules
of thumb:

- Pick the runtime by model format first: GGUF runs on llama.cpp, `.litertlm`
  bundles on LiteRT-LM. Only llama.cpp offers GBNF grammars, LoRA adapters, and
  state persistence. LiteRT-LM WebGPU supports opt-in user
  [images](./multimodal#litert-lm-webgpu-images) and [audio](./multimodal#litert-lm-webgpu-audio).
- Tokenization APIs work on llama.cpp and native LiteRT-LM, not on LiteRT-LM
  web.
- On the web, GGUF URLs use the llama.cpp WebGPU/CPU bridge and web-compatible
  `.litertlm` URLs use `@litert-lm/core`.

| Feature | Native llama.cpp | Web llama.cpp | Native LiteRT-LM | LiteRT-LM Web |
| --- | --- | --- | --- | --- |
| [Parallel generations](./generation-and-streaming#parallel-generations) (`maxParallelGenerations`) | Supported for decoder-only models on CPU and supported GPUs. | Values above 1 throw `LlamaUnsupportedException`. | Values above 1 throw `LlamaUnsupportedException`. | Values above 1 throw `LlamaUnsupportedException`. |

Load-time controls differ by runtime:

- Both: `device`.
- GGUF / llama.cpp: `preferredBackend`, `gpuLayers`, `contextSize`,
  `chatTemplate`, `numberOfThreads` / `numberOfThreadsBatch`, `batchSize` /
  `microBatchSize`, `splitMode` / `mainGpu`, and the LoRA and
  state-persistence APIs.
- `.litertlm` / LiteRT-LM: the deprecated `liteRtLmBackend`, `contextSize`,
  `chatTemplate`, `numberOfThreads`, and the native `liteRtLm*` fields in
  [LiteRT-LM runtime controls](../configuration/runtime-parameters#litert-lm-runtime-controls).
  Initial text LoRA through `ModelParams.loras` is refused on native LiteRT-LM
  ([owner #99](https://github.com/leehack/litert-lm-native/issues/99)) and on
  web; use a compatible llama.cpp/GGUF model and adapter pair instead (see
  [LoRA platform notes](./lora-adapters#platform-notes)).
  Generation honors `maxTokens`, `temp`, `topK`, `topP`, `seed`, and
  `stopSequences` (enforced by `llamadart`); `speculativeDecoding` is native
  only.

Bundle keys, module availability and selector names are in
[Native runtime configuration](../platforms/native-build-hooks).

## LiteRT-LM on web

`LlamaBackend.withTextHistory()` and the direct Web factory
`LiteRtLmBackend.withTextHistory()` forward ordered system/user/assistant text
through `ConversationConfig.preface.messages` and send the final user text once.
`engine.create(messages)` supplies the full transcript; `ChatSession` manages
it for you. A new runtime conversation is created and deleted for every request,
so reset/cancelled requests retain no hidden runtime history. `session.reset()`
keeps the system prompt by default; use `reset(keepSystemPrompt: false)` to clear it.

Existing `LlamaBackend()` and direct LiteRT constructors retain their prior
single-user-text routing for LiteRT Web models,
reporting multi-turn support false. Custom/GGUF delegate capabilities remain
unchanged. The portable opt-in preserves native selection and behavior. Existing
clients, including the Genkit adapter, do not adopt Web history automatically.

`@litert-lm/core@0.20.0` can drop message errors before prompt prefill. When
the runtime reports zero processed tokens for an empty turn, llamadart throws
`LlamaInferenceException`. Use `@litert-lm/core@0.21.0` or later to see the
underlying runtime error.

Check `supportsMultiTurnChat` after loading. The adapter probes that
`createConversation` consumes its `preface` option and that `getHistory()` runs
and returns an array. An older/missing API reports false and rejects history or
system prompts with `LlamaUnsupportedException`; one user text still works.
The probe runs no inference and does not qualify a model's semantic behavior.
Session trimming estimates the complete transcript, system prompt and previous
turns included, from UTF-8 JSON bytes (about one token per three bytes), so
`session.lastRequestFitContext` describes that estimate, not an exact count;
exact JS tokenizer/template accounting is unavailable, and the JS runtime still
applies its own template and context limits. `engine.chatTemplate`
returns this accounting serialization on the opted-in path. It does not replace
the model's JS template or the original structured messages sent for generation.
Stored assistant reasoning is omitted from replay/accounting, except as
`reasoning_content` of an assistant tool call, as native LiteRT-LM sends it;
visible text, including an empty assistant reply, is preserved.

The same factories run manual tool calling. Tools are sent as
`preface.tools`, the runtime renders them with its own template and parses
the model's calls into `tool_calls`, and `create` returns them as `toolCalls`.
Assistant calls and `LlamaToolResultContent` results are replayed in the
`@litert-lm/core@0.21.0` message shape, and a final tool result message is
sent as the request's message. Check `supportsToolCalling`: the adapter probes
that `createConversation` reads `preface.tools`, and a runtime that does not
rejects tools and tool messages with `LlamaUnsupportedException`. A reply cut
off at `maxTokens` or the context size ends with `length`, inferred from the
runtime's token counts, and automatic tool loops run when the load probe for
those counts passes ([#919](https://github.com/leehack/llamadart/issues/919));
see [Tool calling](./tool-calling#runtime-notes).
Use a browser-compatible bundle; the JS package documents its
[Web LLM Models](https://huggingface.co/collections/litert-community/web-llm-models)
collection, such as Gemma 4 E2B/E4B `-web.litertlm` files. A WebGPU load keeps
the runtime's default backend: `@litert-lm/core@0.21.0` runs `-web.litertlm`
bundles on its GPU_ARTISAN path and can also load standard bundles on GPU
(Qwen3 0.6B matched direct JS but is otherwise unqualified there). WASM CPU
runs Qwen3 0.6B; the Gemma 4 bundles do not load on CPU.

With either text-history factory, set `LiteRtLmModelParams(enableVision: true)`
to send encoded user images on WebGPU. This needs `@litert-lm/core@0.21.0`
or later and a bundle with a WebGPU vision encoder. See
[LiteRT-LM WebGPU images](./multimodal#litert-lm-webgpu-images).
Set `LiteRtLmModelParams(enableAudio: true)` to opt into
[WebGPU audio](./multimodal#litert-lm-webgpu-audio) with an audio-capable bundle.

LiteRT-LM Web rejects `ToolChoice.required`, `parallelToolCalls`, tool-result
`content`, video and user/system thinking parts, a final
assistant/system message, custom templates (including an empty override),
template kwargs, explicit template clocks and native-only `liteRtLm*` controls.
The text-history factories support [turning off thinking](./generation-and-streaming#turn-off-thinking-on-litert-lm-web)
on runtimes that read the thinking config. Thinking budgets are unavailable.
Raw `generate` wraps the
prompt in one user turn of the bundle's template
([#1863](https://github.com/leehack/llamadart/issues/1863)). Low-level `backend.applyChatTemplate` accepts one user message only; use
`engine.create` for structured history. The default constructors report no
token-limit truncation and refuse automatic tool loops.

## Measure before choosing

If both formats exist for your model, treat the choice as a deployment
benchmark: measure the exact model artifact, device, prompt shape, and output
length your app will ship. The files may not be identical quantizations or
runtime graphs, so this compares deployments, not kernels.

- Keep the device awake, unlocked, foregrounded, and out of battery saver.
- Record thermal status and cooling state before and after the run.
- Use the same prompt, output-token cap, context size, stop rules, and sampling
  settings where both backends expose them.
- Separate cold-start numbers from warm steady-state numbers.
- Run enough repetitions to report median and outliers, not only the last run.
- Record early EOS separately from requested output length.
- Compare wall-clock latency and backend timing counters; they answer different
  questions.
- Treat `GenerationParams.speculativeDecoding` as a per-model, per-device
  tuning knob, not a guaranteed speedup; the `LlamaEngine` default is off.

[Performance tuning](./performance-tuning#compare-fairly) summarizes a
historical Gemma 4 E2B comparison on Pixel 9 Pro, macOS and web.

## Reduce app size

Native apps include the llama.cpp and LiteRT-LM runtime families by default, so
one build can load both GGUF and `.litertlm` models. To ship only one, set
`llamadart_native_runtimes` as described in
[Native Build Hooks](../platforms/native-build-hooks). The experimental
`stable_diffusion` runtime, which [image generation](./image-generation)
needs, is never included unless named there or selected with `all`. A list
there replaces the defaults: `all` bundles every runtime published for the
target.
