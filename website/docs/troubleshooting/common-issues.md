---
title: Troubleshooting common issues
sidebar_label: Common issues
description: Find a symptom or error message and its fix, from model and native library load failures to GPU, web, performance and API usage errors.
---

Find the symptom, then apply the fix. Both log levels default to `none`, so
turn logging on first to see the native reason behind a failure:

```dart
await LlamaLogging.configure(level: LlamaLogLevel.info);
```

To quiet logs again, see [Logging](../configuration/logging).

## Model won't load

### `Failed to load model from <path>`

The load throws `LlamaModelException` whose details name the cause:

- `Model file not found: <path>` or `Model file is empty: <path>`: the path is
  wrong, unreadable or points at an incomplete download.
- `Model file does not appear to be GGUF: <path>`: the file is not GGUF, or
  the download is truncated. `.litertlm` bundles route to LiteRT-LM by
  extension; `LiteRT-LM model does not exist: <path>` means the bundle path is
  wrong.
- `Failed to load model (size=<bytes> bytes, diagnostics=...)`: llama.cpp
  rejected the file. The native log gives the reason, for example
  `unknown model architecture` when the pinned runtime does not support the
  model.

Fix: check the path and file size, re-download the model, or pick a model the
runtime supports ([Support matrix](../platforms/support-matrix)).

### `loadModelFromUrl requires a backend that supports URL loading.`

Only the deprecated `loadModelFromUrl` throws this: native backends do not
load from URLs. Use `LlamaEngine.load` or `setModel` with a `ModelSource`,
which downloads and caches the model before loading the local file
([Download and cache models](../guides/model-downloads)).

### Speculative draft model fails to load

A DFlash draft fails and native logs report
`unknown model architecture: 'dflash-draft'` or missing DFlash target-layer
metadata. The draft GGUF has incompatible metadata; see
[DFlash draft models](../guides/performance-tuning#dflash-draft-models).

## Native library won't load

On Android or iOS, run [`collectLlamaRuntimeSetupReport()`](../platforms/diagnose-setup#mobile-setup-report)
inside the affected app. Check the runtime's load code and packaging, then use
the listed fix. The report also shows CPU policy, including the llama.cpp
default on Android and on the iOS simulator.

On Android, `NOT_INSTALLED` means the runtime was absent from the loaded libraries
and the complete app inventory. Stable Diffusion is opt-in. If you need it, add
`stable_diffusion` to `llamadart_native_runtimes` and rebuild. When the app
inventory cannot establish whether a library is present, the report can
return `NOT_CHECKED` with unknown packaging.

For GPU troubleshooting, use the [opt-in mobile device probe](../platforms/diagnose-setup#opt-in-mobile-device-probe)
to check Android llama.cpp Vulkan or physical iOS llama.cpp and Stable Diffusion Metal.

On desktop, run `dart run llamadart:doctor --check` for a model-free native load check.
Use `--runtime llama_cpp`, `--runtime litert_lm` or `--runtime stable_diffusion`
to check just one runtime. The isolated check reports fixed loader, symbol and
ABI outcomes without exposing native output or local paths.
It does not validate the production loader, GPU or inference. A failed direct
file open can differ from an app's dependency resolution; follow the fixed hint
and check the [scope](../platforms/diagnose-setup#isolated-native-check)
before treating it as a backend failure. For unexpected CPU selection, run
`dart run llamadart:doctor --check --devices` to see device visibility and
default backend selection.

### Build fails to fetch native runtimes

The build hook downloads precompiled runtime binaries from GitHub Releases.
Give the build machine access to GitHub release downloads. If backend
configuration changed recently, run `flutter clean` once. How the hook
resolves binaries: [Native runtime configuration](../platforms/native-build-hooks).

### `llama.cpp runtime could not be loaded on …`

`LlamaBackendInitializationException`, which the load wraps in
`LlamaModelException`. macOS, Linux and Windows name their own platform here.
The message usually gives one of these codes in parentheses and a fix, followed
by the loader's full message:

| Code | Cause |
| --- | --- |
| `ARTIFACT_MISSING` | The library file the loader was given is not there. |
| `BINARY_INCOMPATIBLE` | A library does not match the process architecture or format. |
| `DEPENDENCY_UNAVAILABLE` | A library that llama.cpp needs did not load. |
| `GLIBC_VERSION_MISMATCH` | The Linux C or C++ library is too old for the build. |
| `VULKAN_LOADER_MISSING`, `CUDA_RUNTIME_MISSING` | The Vulkan loader or a CUDA library is absent. |
| `MACOS_CODESIGN_OR_QUARANTINE` | macOS refused the library's signature or origin. |
| `PATH_BLOCKED_OR_PERMISSION_DENIED` | Permissions or policy blocked the file. |
| `SYMBOL_MISSING` | The library lacks a function, as with a mismatched override. |
| `LOADER_FAILED` | Unrecognised; read the loader message. |

`dart run llamadart:doctor --check` checks the same libraries. A message saying
the runtime is not bundled means the build has no llama.cpp asset: set
`llamadart_native_runtimes` to `all`, or add `llama_cpp` to its list, and
rebuild. A list replaces the default `llama_cpp` and `litert_lm`.

A message saying llama.cpp symbols are not linked into the process comes from a
macOS app or host test that expects them from `llamadart_llama_cpp_flutter`;
see [Apple setup](../platforms/apple-setup).

On Windows, a message naming Visual C++ runtime DLLs such as `msvcp140.dll` or
`vcruntime140.dll` has no code. The llama.cpp bundle ships those DLLs next to
`llamadart.dll`, so this means the app's copies were removed or not packaged.
Restore them, or install the latest Microsoft Visual C++ v14 Redistributable for
the app's architecture
([`vc_redist.x64.exe`](https://aka.ms/vc14/vc_redist.x64.exe), or
[`vc_redist.arm64.exe`](https://aka.ms/vc14/vc_redist.arm64.exe) on Windows
arm64) on that machine; an installed copy must be at least as new as the build
tools of the bundled DLLs.

### LiteRT-LM runtime fails to load on desktop

Default discovery can throw `LlamaBackendInitializationException` on macOS,
Linux or Windows. The message keeps the full loader error after `Loader:` and
uses a `llamadart:doctor` code when the loader identifies a matching failure.
Automatic tool loops surface this error if the runtime fails to load while
checking finish-reason support. After restoring the runtime, retry on the
same engine. Direct `LiteRtLmRuntimeClient.supports*` probes that document
load-failure fallback still return `false` in that case.

- **`LiteRT-LM runtime is not bundled`** means discovery found no loadable
  runtime. If `hooks.user_defines.llamadart.llamadart_native_runtimes` omits
  `litert_lm`, add it to the list or set the value to `all`, then rebuild.
  For a Flutter macOS app, add `llamadart_litert_lm_flutter` or use the
  [LiteRT-LM build phase](../platforms/apple-setup#flutter-macos-litert-lm-build-phase).
  A standalone macOS executable can use a complete matching runtime directory
  via `LLAMADART_LITERT_LM_LIB_DIR`. On Linux and Windows, restore the libraries
  from a complete build for the target platform.
- Doctor can report **`ASSET_NOT_DECLARED`** when the build project has no
  runtime declaration. **`ARTIFACT_MISSING`** identifies a concrete library
  file that is missing.
  Some loader errors leave both causes possible, so the app message omits
  the code and gives both fixes.
- **`VCRUNTIME_MISSING`** means a bundled Visual C++ runtime DLL could not load
  on Windows.

Run `dart run llamadart:doctor --check --runtime litert_lm` from the build
project to inspect its local declaration or macOS hook cache. Doctor can
report OK while a sandboxed or distributed app lacks the libraries.
Failures to load an explicit `libraryPath` or `LLAMADART_LITERT_LM_LIB_DIR`
override still throw `LlamaUnsupportedException`.

### Image generation fails to load on Windows

The opt-in `stable_diffusion` bundle ships its Visual C++ runtime DLLs.
If the load error names one of these DLLs, rebuild the app and restore its
bundled copies. For an older build without those DLLs, install the latest
Microsoft Visual C++ v14 Redistributable (x64)
([`vc_redist.x64.exe`](https://aka.ms/vc14/vc_redist.x64.exe)).

### `Failed to load dynamic library 'libCLiteRTLM_mac.dylib'`

This loader text can occur when a sandboxed, copied or distributed Flutter
macOS app lacks its LiteRT-LM runtime. Add `llamadart_litert_lm_flutter` or the
[LiteRT-LM build phase](../platforms/apple-setup#flutter-macos-litert-lm-build-phase)
to embed the libraries. See [#1029](https://github.com/leehack/llamadart/issues/1029).

### `libgomp.so.1: cannot open shared object file`

Linux only. Every llama.cpp load needs the OpenMP runtime. Install `libgomp1`
(Ubuntu/Debian) or `libgomp` (Fedora, Arch); see
[Linux prerequisites](../platforms/linux-prerequisites).

### `Timed out after 30000 ms waiting for the llama.cpp worker to initialize its backend.`

`LlamaBackendInitializationException`, which the load wraps in
`LlamaModelException`: the native llama.cpp worker did not finish starting
within 30 seconds. The native runtime may be missing, fail to
load, or hang during backend initialization. Check the native log for a
library load error and confirm the platform prerequisites.

### `The llama.cpp worker exited unexpectedly.`

Requests, generation streams, and speech synthesis fail with
`LlamaStateException` if the backend's worker isolate exits after startup.
Dispose the affected engine/backend and create a fresh one before loading the
model again; handles from the old worker are invalid. Disposal does not wait
for a reply from that dead worker. Native allocations abandoned by the worker
cannot be reclaimed through its old handles.

A native crash can terminate the entire application process; isolate exit
handling does not make that crash recoverable.

## GPU crash or device loss

Confirm the model runs on CPU first: load it with
`device: ComputeDevice.cpu`, which loads no GPU layers on either runtime. If
CPU works, the failure is in the GPU backend or driver.

### `ComputeDevice.gpu needs ...` or `ComputeDevice.npu is not available ...`

`LlamaUnsupportedException`: `ModelParams.device` asked for a device this
runtime and platform cannot provide, so the load stopped instead of running
on the CPU. The message names the device, runtime and platform, and on
llama.cpp the missing backend module or the devices found. Bundle the GPU
module, use a browser with WebGPU, or load with `ComputeDevice.auto` to accept
the runtime's default device. Native LiteRT-LM reports GPU initialization
errors from the first generation or `tokenize`. The message also carries the
runtime's own reason, such as `LiteRT-LM reported NOT_FOUND (5): ...`. The
deprecated `liteRtLmBackend` still throws `LlamaModelException` for an unavailable
GPU backend; catch `LlamaException` to handle both.

For LiteRT-LM on Android NPU, call
`probeLiteRtLmNpuDispatch()` to check that the placement ABI and a single
extracted vendor dispatcher are available. An APK-backed path requires
`packaging.jniLibs.useLegacyPackaging = true`. An explicit NPU turn also
requires a compatible model and confirmed participation. See
[Android NPU diagnostics](../guides/android-npu#diagnose-a-refusal).
For opt-in llama.cpp Qualcomm Hexagon HTP on Android arm64, call
`probeLlamaCppHexagon(hexagonAssetsDir: ...)` to check `libggml-hexagon.so`,
FastRPC (`libcdsprpc.so`), extracted DSP skeletons + `hexagon-assets.json`,
and `HTP0` session initialization. If the probe reports
`reinitializationRequired`, restart the app process. Hexagon is already
registered with a different skeleton directory or llamadart cannot verify the
registered directory. See
[Qualcomm Hexagon HTP](../guides/android-npu#qualcomm-hexagon-htp-for-gguf-android-arm64).

### `ComputeDevice.gpu is not available ...: llama.cpp's Vulkan backend needs Vulkan 1.2`

`LlamaUnsupportedException`: every Vulkan GPU the load would run on has a
driver, or a Vulkan loader, that reports a version below 1.2, which llama.cpp
needs. The message names the GPU and both versions. Under
`ComputeDevice.auto` the same condition loads the model on the CPU and logs a
warning. Update the GPU driver. A GPU the load would not use does not cause
this, and when another GPU of the load is usable the old one is only left
out.

### Vulkan driver crashes in the cooperative-matrix path

Some Vulkan drivers advertise cooperative matrix support but crash inside the
property queries upstream `ggml-vulkan` makes. This is a driver failure, not a
llamadart loader failure. Set upstream's opt-out variables before starting the
Dart or Flutter process:

```bash
GGML_VK_DISABLE_COOPMAT=1
GGML_VK_DISABLE_COOPMAT2=1
```

On Windows PowerShell:

```powershell
$env:GGML_VK_DISABLE_COOPMAT = "1"
$env:GGML_VK_DISABLE_COOPMAT2 = "1"
flutter run -d windows
```

They disable the cooperative-matrix Vulkan paths for that process and can
reduce Vulkan performance; use them only when the driver crashes or reports
device loss there.

### LiteRT-LM GPU is refused on Linux without a hardware Vulkan driver

When the only Vulkan devices are software rasterizers such as Mesa llvmpipe
(the runtime would log `Selected adapter: llvmpipe ... adapterType=CPU /
Software`), `ComputeDevice.gpu` throws `LlamaUnsupportedException` at load
and a GPU `preferredBackend` under `auto` runs on the CPU with a warning.
On such an adapter LiteRT-LM fails for larger models and can return wrong
text for small ones. Install the GPU vendor's Vulkan driver to use the GPU,
or load with `device: ComputeDevice.cpu`
([#572](https://github.com/leehack/llamadart/issues/572)).

## Wrong or garbled GPU output

Compare the GPU output with a CPU run (`device: ComputeDevice.cpu`) using the same prompt,
`seed` and `temp: 0`. If only the GPU output is wrong, the failure is in the
GPU backend or driver.

### LiteRT-LM GPU fails or is incoherent for Qwen3 0.6B on Adreno 750

The Adreno 750 in a Galaxy S24 (WebGPU over Vulkan) cannot run Qwen3 0.6B on
the LiteRT-LM GPU backend: one of the model's weight buffers is 155582464
bytes and the adapter's storage buffer binding limit is 134217728 (128 MiB).
Any adapter with that limit and any model with a larger weight buffer should
fail the same way. The CPU on the same device answers correctly.
`ComputeDevice.auto`, the default, selects the GPU for LiteRT-LM on Android,
so a default load of that model on that GPU is affected. `auto` retries a
GPU engine that fails to start on the CPU and logs a warning. Load with
`ModelParams(device: ComputeDevice.cpu)` to skip the GPU attempt.

GPU engine creation fails with `Binding size (155582464) ... is larger than the
maximum storage buffer binding size (134217728)` in the native log. Observed
with llamadart on a Galaxy S24: `loadModel` returns, because the engine is
created at first use, and the first use throws `LlamaUnsupportedException` when
`ComputeDevice.gpu` was requested. Under `auto` the load runs on the CPU
instead and `getBackendName()` reports `LiteRT-LM cpu`. Gemma 4 E2B runs on the
same GPU. Upstream:
[LiteRT-LM#3866](https://github.com/google-ai-edge/LiteRT-LM/issues/3866).

## Web

### `Web bridge is unavailable`

The WebGPU backend throws
`Web bridge is unavailable. Ensure LlamaWebGpuBridge assets are loaded and reachable.`
or `Web bridge is unavailable: <load error>` when the bridge script did not
load. Run `dart run llamadart:web_setup` (or `--check` to list what is
missing without changing anything) and check that `web/webgpu_bridge/` is
served; see
[Add the bridge to your app](../platforms/webgpu-bridge#add-the-bridge-to-your-app).
In the browser console, `window.LlamaWebGpuBridge` should exist and
`window.__llamadartBridgeLoadError` should be empty.

### Load fails only on web, or WebGPU falls back to CPU

1. Run [`collectLlamaWebSetupReport()`](../platforms/diagnose-setup#browser--webgpu-setup-report)
   in the affected page to check browser prerequisites and the llama.cpp
   setup status. Follow any problem and fix shown for that runtime. For a missing bridge global,
   collect again after bootstrap settles or after the app's lazy
   `bridgeScriptUrl` loader runs. Check current GPU drivers if the browser
   cannot grant a usable adapter.
2. For large single-file GGUF loads, check `window.crossOriginIsolated === true`
   and that the origin sends COOP/COEP headers (`require-corp`; `credentialless`
   does not isolate Safari). Bridge assets `v0.1.85+` fail at once with
   a `LlamaUnsupportedException` naming cross-origin isolation.
   When `ComputeDevice.gpu` fails with "without GPU layers", the message names
   the bridge's `gpu_unavailable:*` reason; `adapter_missing_shader_f16` means
   Chrome hid `shader-f16` (on Linux with NVIDIA, update to driver 615.71 or
   newer).
3. `bad_alloc`, `memory access out of bounds` or aborts usually mean the model,
   context size, thread count or GPU-layer count is too large for the browser.
   Reduce them before treating the failure as a bridge problem.
4. If a hosted build differs from `localhost`, check model URLs, CORS/CORP
   policy, base href, service-worker cache state, and whether the runtime came
   from the CDN or local assets.

The readiness probe and fallback rules are in
[WebGPU bridge](../platforms/webgpu-bridge).

## Slow generation

1. Compare `cpu` with the GPU backend; small models can be faster on CPU.
2. Reduce `contextSize` and `maxTokens`.
3. Use a smaller model or quantization.
4. Tune GPU offload (`gpuLayers`) and batch sizes one at a time.

See [Performance tuning](../guides/performance-tuning).

### LiteRT-LM first generation waits while another process creates the same model

llamadart serializes LiteRT-LM engine creation per model file and cache
directory, because the runtime corrupts its caches when two engines write them
at once. A first generation, tokenization or embedding therefore waits while
another engine, in this app or another process, is creating the same model
there; it logs one `info` record naming the model and directory, and
`cancelGeneration()` ends the wait. A cold GPU create can take minutes, so the
wait is as long as that create. Give concurrent processes different `cacheDir`s
to avoid it.

Before this lock, two processes cold-starting the same model together
failed on Windows with `Could not map file ... Access is denied` (engine
creation `UNKNOWN (2)`) and produced garbled text without an error on macOS.
Update llamadart on every process sharing the directory; older builds do not
take the lock. See
[LiteRT-LM cache directory](../configuration/runtime-parameters#litert-lm-cache-directory).

## Disk usage keeps growing

### LiteRT-LM GPU program cache grows with every load

With some models on the LiteRT-LM GPU backend, each engine create appends to
`*_mldrift_program_cache.bin`. Before each create,
llamadart prunes the program cache files of the cache directory to
`LiteRtLmModelParams.maxProgramCacheBytes`, 1 GiB by default. Without a cache
directory, as on Linux, Windows and iOS when `cacheDir` is unset, the
runtime writes them next to the model file and nothing is pruned; set
`cacheDir` there. An engine protects its model's caches from other
engines' pruning only from its first generation, tokenization or
detokenization, not from `loadModel`, so a prune before then can cost one
recompile. See
[LiteRT-LM cache directory](../configuration/runtime-parameters#litert-lm-cache-directory).

If one model's program cache still exceeds the cap, check its cache directory
for a `.llamadart_litert_lm_lease_<pid>_*` file whose process ID is that of
the app itself, left by an earlier run that crashed with the same process ID,
as in a container. Such a lease keeps that model's caches unpruned; delete it
and its `.lock` file while no engine of that model is running.

## llama.cpp errors

### `llama.cpp raised an exception in <function>.`

A typed `LlamaException` of the failed operation, such as
`LlamaInferenceException` for a decode or `LlamaStateException` for a state
file, whose `details` hold llama.cpp's own message. llama.cpp threw a C++
exception inside that function: for example `detokenize` was given a token
outside the vocabulary, or a lazy-grammar trigger pattern is not a regular
expression. Fix the input the message points at.

### `This context is unusable after a llama.cpp exception in <function>.`

`LlamaStateException`: an earlier call on that context, model or projector
threw inside llama.cpp and left it in an undefined state, so llamadart
refuses to use it again. Call `unloadModel()` and load the model again. On
Windows this follows any llama.cpp exception on the model.

## API usage errors

### `Engine not ready: no model is loaded. Call LlamaEngine.load or setModel first.`

`LlamaContextException`: generation, tokenization or another model call ran
before `LlamaEngine.load` or `setModel` finished, or after `unloadModel`.
Await the load before using the engine.

### `Local model file does not exist: <path>`

`LlamaModelException`: `LlamaEngine.load`, `setModel` and the other engines'
`load` check a local `ModelSource.path` through the download manager before
the backend loads it. In a test that loads a made-up path into a fake
backend, use a real temporary file, or pass a fake `ModelDownloadManager` in
`store:` or `LlamaEngine(backend, modelDownloadManager: ...)`.

### `Model is already loaded. Call unloadModel() first.`

`LlamaStateException`: only the deprecated `loadModel`, `loadModelSource` and
`loadModelFromUrl` throw this, when a model is already loaded. Use `setModel`,
which replaces the loaded model.

### `Cannot <operation> while another model lifecycle operation is in progress.`

`LlamaStateException`: a load or unload started before the previous load or
unload finished, for example
`Cannot set a model while another model lifecycle operation is in progress.`
Await each lifecycle call before starting the next.

### `The LlamaEngine is disposed. Create a new LlamaEngine.`

`LlamaStateException`: the engine's `dispose()` was called, and disposal is
permanent. Loads, requests and backend queries throw this. A load still
running when `dispose()` was called throws
`The LlamaEngine was disposed while loading, so the load was undone.`, and a
`SpeechToTextEngine` or `TextToSpeechEngine` attached to the engine throws
`The attached LlamaEngine is disposed. ...`. To switch models, keep the
engine and call `setModel`. After `dispose()`, create a new `LlamaEngine` and
attach new speech engines to it; in Flutter, check that the owner that
disposed the engine is not still sending it requests.

### Embedding input exceeds `n_ubatch`

`LlamaInferenceException`:
`The embedding input has <n> tokens, but this model embeds its input in one pass of at most <m> tokens (n_ubatch).`
Encoder-only models, models without a KV cache, non-causal attention models,
and MEAN/CLS pooling embed each input in one micro-batch. Shorten the input, or
raise `ModelParams.microBatchSize` and `ModelParams.batchSize`. Batched embedding
calls reject an oversized input before evaluating any of the batch.

### Image input exceeds `n_ubatch`

`LlamaInferenceException`:
`The image input has <n> tokens, more than the context's micro-batch of <m> tokens (n_ubatch), and this projector decodes it with non-causal attention, which llama.cpp cannot split across micro-batches.`
llama.cpp decodes the images of some projectors with non-causal attention:
Gemma 3 and Gemma 4 other than E2B and E4B, among others. It decodes such an
image in pieces of the context's batch (`n_batch`), and each piece has to fit
one micro-batch (`n_ubatch`). The error is thrown when the image has more
tokens than the micro-batch and the batch is larger than the micro-batch,
which the default sizes of 2048 and 512 are. The prompt is rejected before
anything is decoded, and the engine stays usable.

- Load the model with `ModelParams.microBatchSize` of at least `<n>` and a
  `ModelParams.batchSize` no smaller. The image is then decoded in one pass.
  Gemma 4 gives an image up to 1120 tokens: a 2016 x 2016 image is 1089
  tokens with Gemma 4 12B.
- Or downscale the image, when the projector sizes its output by the image.
- With `batchSize` equal to `microBatchSize` there is no error: the image is
  decoded in several non-causal batches, whose tokens do not all attend to
  each other, and llamadart logs one warning per request (at
  `LlamaLogLevel.warn`). Answers can be less accurate than with the whole
  image in one pass.

A runtime without llama.cpp's chunk-level multimodal functions, which the
pinned one has, is not checked: the failing configuration still aborts the
process there.

### Recurrent speculative rollback is unsupported

Native llama.cpp rejects a nonzero `speculativeRollbackTokenMax` on recurrent or
hybrid models with `LlamaUnsupportedException`. Leave it at `0` and use a
non-recurrent target for strategies that need rollback snapshots; see
[Runtime parameters](../configuration/runtime-parameters.md).

### Prompt does not fit the context

Native llama.cpp generation fails with
`Prompt evaluation produced no logits for sampling. The active context window may be too small for this prompt or multimodal decode failed.`
`ChatSession` logs a `warn` record when compaction cannot fit the turn:
`ChatSession: the active turn still exceeds the context budget (<n> tokens) after compacting completed protocol exchanges.`
Raise `contextSize`, or shorten the message, tool results or media input.

### Tool calls are missing or malformed

1. Use `ToolChoice.auto` before forcing `required`.
2. Lower the temperature for tool-calling requests.
3. Validate the tool schema and required parameters.
4. Make sure your loop appends tool result messages, or use
   `session.sendWithTools`, which does.

See [Tool calling](../guides/tool-calling).
