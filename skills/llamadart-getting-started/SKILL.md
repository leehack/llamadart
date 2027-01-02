---
name: llamadart-getting-started
description: >-
  Use when adding llamadart to a Dart or Flutter app, choosing between GGUF
  (llama.cpp) and .litertlm (LiteRT-LM) models, loading or switching a model,
  or owning a LlamaEngine's lifecycle.
---

# Getting started with llamadart

llamadart runs local LLMs in Dart and Flutter: GGUF models through llama.cpp
and `.litertlm` bundles through LiteRT-LM, on Android, iOS, macOS, Windows,
Linux and web. Full docs: https://llamadart.leehack.com

## Shared lifecycle

All five engine types implement `LlamadartEngine<C extends EngineCapabilities>`.
Use `List<LlamadartEngine<EngineCapabilities>>` for mixed engine ownership, or
retain a concrete capability type for its fields. Await `dispose()` in reverse
dependency order: attached speech/decision engines before the text engine they
borrow. `isDisposed` becomes true at the first disposal call; repeated calls
share its future. Loading and inference use each concrete engine's API. The
interface does not establish backend/model support; read `await engine.capabilities`.

## Guidelines

- Use the pinned native LiteRT-LM v0.21.0-5 runtime. Direct calls, service
  probes and speech share ABI-aware discovery. Public selection admits legacy
  runtimes and C API 1.0.x, 1.1.x and 1.2.x. Unknown versions are refused before
  engine calls. The pin is published native v0.21.0-5
  (owner `18c61be7` / upstream `a38b9962`) and reports C API 1.2.0. The selected
  loader requires macOS 14+ even for legacy libraries and custom paths. Web uses
  `@litert-lm/core@0.21.0`. On Pixel 9 Pro (Mali-G715), the exact Qwen3.5
  0.8B int8 artifact throws `LlamaUnsupportedException` on first use with
  `ComputeDevice.gpu`. `ComputeDevice.auto` retries on the CPU.
  Text-only iOS GPU engines without speculative decoding use the smallest
  prefill step for bundles with `decode` and at least
  three numbered prefill signatures to reduce peak memory. The setter
  requires `v0.20.0+` (C API 1.1). A missing setter throws
  `LlamaUnsupportedException` with `ComputeDevice.gpu` and triggers a CPU
  retry when the GPU was selected automatically.

- For model-free setup, call `collectLlamaRuntimeSetupReport()`. On desktop,
  `dart run llamadart:doctor [--json]` reports the same publication metadata.
  Exit 0 means the report was produced. The CLI build hook may download assets.
  On Android and iOS call the API inside the affected app to check core library
  loading, ABI, packaging and default CPU or GPU policy. Use `probeDevices: true`
  only for mobile GPU diagnostics that may start a driver. Use `toJson()` for support
  exports or `toText()` for a readable summary. Both omit native paths and raw
  loader text. See the llamadart-flutter-app skill for mobile setup.
  On Web, use `collectLlamaWebSetupReport()` for the browser and WebGPU bridge,
  and keep `web_setup --check` for offline asset advice.

- On Linux x64, a consumer can add `openvino` to the
  `llamadart_native_backends.platforms.linux-x64` list under
  `hooks.user_defines.llamadart` to bundle the experimental sidecar.
  Redistribute the notices in `.dart_tool/llamadart/licenses/openvino/`.
  Dart NPU selection and hardware qualification are pending #2554.

- Run `dart run llamadart:doctor --check [--runtime llama_cpp] [--json]`
  to inspect declared files, symbols and identities in separate processes.
  The other runtime names are `litert_lm` and `stable_diffusion`. On macOS the
  check can use the hook cache even if the installed app lacks LiteRT-LM.
  Desktop load errors include a code for a matching failure. `--devices`
  checks GPU visibility (which can be unknown), default selection and CPU fallback.
  Startup can take 90 seconds, followed by 15 seconds (20 with `--devices`,
  30 for `doctor_native`). The default doctor and public collector are metadata-only.
  Text statuses are OK, FAILED with a fix, NOT INCLUDED and IN APP.
  JSON groups tips by code, with raw driver output omitted.
  Exit codes are 0 (pass), 2 (failed check), 1 (no report), 64 (invalid arguments).
  Undeclared image assets are informational in the all-runtime check.
  On macOS/Linux, Ctrl-C and SIGTERM stop the check. `doctor_native` exits 0 for a report.

- In custom backends and fakes, declare URL-load callbacks as
  `void Function(double progress)? onProgress` (0.14+), including
  `BackendModelFormatRouting.modelLoadFromUrlAs`. Forward progress fractions
  unchanged; return values do not control or cancel loading. Native FFI `bool`
  callbacks keep their separate contract.

- Create one engine per loaded model with
  `LlamaEngine.load(LlamaModel(source))`, or with `LlamaEngine(LlamaBackend())`
  and `setModel` when the engine must exist before the load, and always
  `await engine.dispose()` when its owner goes away, in a `finally` block for
  scripts. A `LlamaEngine.load` that throws has already disposed its engine,
  so start the `try` after it returns. In Flutter, create the engine in a
  long-lived owner (service, provider or `State`), never in `build()`.
  `dispose()` is final: a later load or request throws `LlamaStateException`,
  so use `setModel` to switch models and a new engine after `dispose()`.
  Disposal promptly rejects a running `setModel` or deprecated
  `loadModelSource` and cancels its package-managed model/LoRA downloads.
  Caller-owned cancel tokens remain unchanged; transfers stop cooperatively
  at their next checkpoint. Custom resolvers/managers must poll the linked
  token they receive, even though disposal no longer waits for their work.
- Await `dispose()` before shutdown. Worker kills bypass cooperative cancellation.
  Owner API v1 (included in `v1.1.1-5`) reclaims models and contexts on a forced
  kill. Other raw allocations have separate limits.
- Native `v1.1.1-6` [logs](https://llamadart.leehack.com/docs/configuration/logging)
  hide directories of model, session and n-gram cache paths; others can leak.
- `LlamaBackend()` routes by model format: LiteRT-LM bundles run on LiteRT-LM
  and GGUF on llama.cpp. Native targets read the file header, so extensionless
  files load; a header contradicting the extension throws
  `LlamaModelFormatException`. Web routes by URL extension: for a URL without
  one, pass `ModelSource.url(uri, format: ModelFormat.liteRtLm)`. The formats
  are not interchangeable.
- To learn before any download whether a model and `ModelParams` can load
  here, call `await engine.checkLoad(model, params: params)`. It runs the
  checks `setModel` runs before resolving files, starts no runtime, and
  reports `unsupported` exactly when the load would throw (with `error` and
  `reason`), `deferred` when only the file header gives the format, `unknown`
  for a backend that cannot tell, such as `LlamaEngine(LiteRtLmBackend())`, or
  `supported` with the `runtime` and `device` it would use. `supported` is
  policy, not proof the load succeeds: LoRA limits, download options
  (`ModelLoadOptions`) and the file are checked by the load, and
  `engine.capabilities` still describes only a loaded model.
- Experimental `GpuBackend.rpc` requires native llama.cpp, caller-built `libggml-rpc`
  and version-matched workers. Register workers before any load or enumeration.
  A missing device throws `LlamaUnsupportedException`. Pass `GpuBackend.rpc` in
  `listGpuDevices(probeBackends: ...)` to query remote memory. RPC is unencrypted
  and unauthenticated. A dropped worker aborts the app. A stalled worker can block
  cancellation, disposal and exit indefinitely. Dispose before stopping workers.
- On Linux, native llama.cpp skips an unavailable Vulkan module under `auto`
  and opt-in listing. Explicit Vulkan throws `LlamaUnsupportedException`.
  Install a Vulkan driver and ICD or choose `auto` or `cpu`. The probe covers discovery only.
- BitNet b1.58 2B4T TQ2_0 passed on macOS arm64 CPU and Metal. Use llamadart-native v1.3.0+.
  Convert with llama.cpp v1.3.0+. Reconvert GGUFs missing `bitnet.hidden_activation=relu2`.
- Prefer GGUF / llama.cpp unless the model only ships as `.litertlm`. Only
  llama.cpp supports embeddings, grammar-constrained and structured JSON output,
  runtime LoRA, KV-cache state persistence, next-token scores and external
  multimodal projectors. LiteRT-LM throws `LlamaUnsupportedException` for
  llama.cpp-only options; do not catch and ignore it. After a load,
  `engine.runtime` names the runtime and `await engine.capabilities` reports
  every option it applies; gate features on these, never on the file
  extension or `getBackendName()` text. Native thinking-budget support requires
  the runtime's reasoning-budget export. `supportsThinkingBudget` describes
  basic support. Multiple end sequences for Qwen3-Coder XML, K2 Horizon and
  Ling 3 need llamadart-native `v1.0.0-4` or WebGPU assets `v0.1.87+` with
  `thinkingBudgetMultiEnd`. Native `mtp` stays advertised for
  external drafts; in-file MTP needs an MTP head and `loadMtp: true`. Other
  draft strategies need `draftModel` or throw `LlamaArgumentException` at start.
  Catch `LlamaSpeculativeDecodingUnsupportedException` when native llama.cpp
  cannot initialize the speculative session. Its `strategies` identify the
  attempted strategies. Validation failures for unsupported options or a
  missing native speculative API throw `LlamaUnsupportedException`.
- After `LlamaGpuDeviceLostException`, restart the process for Vulkan or load with `ComputeDevice.cpu`. Safe disposal of affected models requires llamadart-native v1.2.0-7+.
- KV-state restore omits live logits and sampler/RNG state. Native llama.cpp
  re-evaluates the last token of an exact reused prompt. Batch shape can
  change scores and greedy output within numerical tolerance.
  Use `reusePromptPrefix: false` for full prompt evaluation.
  Capacity outside 1..context size throws `LlamaArgumentException` on an idle
  native context. Byte loads default to the live context size.
- Gate app-owned storage on `supportsStateBytesPersistence`. Call when idle.
  `stateSaveBytes` waits for text generation and captures its resulting state.
  `stateLoadBytes` waits and replaces it. Pass exactly the evaluated tokens.
  A mismatch can produce wrong output without an error. Bytes are unencrypted.
- Before restoring, verify model, adapter and projector digests and call
  `saved.matches(await engine.stateIdentity())` (native `v0.7.0-3+`, Web `v0.1.103+`).
  A compatible old raw session still loads without an error on native or Web.
  Recreate earlier state on native or Web llama.cpp `v1.3.0`. Native `v1.2.0-2`,
  `v1.2.0-3` and `v1.2.0-5` through `v1.2.0-8` also changed build identity.
  `v1.2.0-1` changed the V layout for auto fallback. Restore with the saved flash attention mode.
  On CPU, `FlashAttention.auto` is off with F16 KV and on with quantized K or V.
  Auto layouts can differ even when identities match. Recreate state if either check fails.
- Name the model with `ModelSource.parse(...)` (`hf://owner/repo/file.gguf`,
  an HTTP(S) URL, or a local path) and pass `params:` (`ModelParams`),
  `download:` (`ModelLoadOptions`) and `onProgress:` to `LlamaEngine.load` or
  `setModel`. Native targets download once into a cache and reuse it: a
  per-user cache on desktop, the app's cache directory on Android and iOS (no
  `path_provider` needed). On web the runtime fetches the file itself and a
  local path is a URL relative to the document.
- A single-file GGUF the app can open but not name by path (an Android
  `ContentResolver.openFileDescriptor` grant, a user-picked iOS or macOS file)
  loads without a copy: `engine.setModelFromFileDescriptor(fd, size: length)`.
  The app keeps `fd` and closes it after the call; the file must not be
  truncated while the model is loaded. It throws `LlamaUnsupportedException` on
  Windows, the Web, LiteRT-LM and a native runtime without the descriptor
  loader. Catch `LlamaException`, copy the file into the app cache and pass
  that path to `setModel`.
  A pipe from a streaming provider throws `LlamaArgumentException`, a split
  GGUF or a GGUF at an offset `LlamaModelException`; projectors, LoRA adapters
  and `gpuMemoryFit` stay path-based. The Android Qwen3.5-0.8B CPU-projector
  workaround matches the GGUF's `general.name`, `general.basename` and
  `general.size_label` instead of a file name.
- `setModel` replaces the loaded model; do not call `unloadModel()` first.
  `unloadModel()` only frees the model without loading another. Neither
  queues: while a `setModel` runs, another `setModel` or an `unloadModel`
  throws `LlamaStateException`. Serialize model switches in app code, or stop
  the running load with `ModelLoadOptions.cancelToken` for package-managed
  downloads and streamed Web GGUF loads. Await `LlamaStateException` from
  the cancelled load before trying again.
- Check `engine.isReady` before inference. Log `engine.getBackendName()` in
  diagnostics so reports name the runtime actually used.
  Native llama.cpp with `device: ComputeDevice.auto`,
  `splitMode: ModelSplitMode.none` and a negative `mainGpu` reports `CPU`
  in backend name/capabilities and `0` resolved GPU layers. Layer and row
  splits do not disable GPUs this way; explicit `gpu` / `npu` rejects the
  single-device negative-index combination with `LlamaArgumentException`.
- `ModelParams(device: ComputeDevice.cpu)` forces CPU. Native llama.cpp `auto`
  uses CPU on Android, iOS simulators and macOS x86_64. Explicit `gpu` or `npu`
  throws `LlamaUnsupportedException` when unavailable. On iOS simulators, `gpu`
  requires RPC. Explicit Metal under `ComputeDevice.auto` warns and uses CPU.
  Native LiteRT-LM reports initialization failures at first generation or `tokenize`.
  On Android arm64, for LiteRT-LM check the extracted vendor dispatcher and
  placement ABI 1 with `probeLiteRtLmNpuDispatch()` before downloading a
  compatible bundle. Set `LiteRtLmModelParams(device: ComputeDevice.npu)` to
  discover the extracted directory on first use. A custom runtime needs
  litert-lm-native `v0.20.0-1` or newer with placement ABI 1. Inspect
  `generationLiteRtLmNpuPlacement(stream)` after the original stream ends for
  that request's `turnId` and placement. A settled NPU request with no native
  send can report `turn: none` and `turnId: null`. Use
  `(await engine.getLoadReport())?.liteRtLmNpuPlacement` for the context report.
  The probe reports `hasResolvedSettingsAbi: true` when the runtime supports both
  placement ABI 1 and optional resolved-settings ABI 1 (litert-lm-native
  `v0.20.1-1`+). Read `resolvedSettings` on the placement report for executor
  options. A `npuMetadataMissing` load adjustment
  can identify older cached bundles that should be refreshed.
  For opt-in llama.cpp Qualcomm Hexagon HTP on Android arm64, bundle the experimental
  `hexagon` sidecar for the exact native bundle, call
  `probeLlamaCppHexagon(hexagonAssetsDir: ...)`, pass
  `LlamaCppModelParams(device: ComputeDevice.npu, hexagonAssetsDir: ...)`,
  and inspect `backendName` (`Hexagon (HTP0)`). Qwen3-0.6B Q4_0 matched CPU
  on Galaxy S24 (SM8650/v75) with `v1.2.0`. Await
  `engine.dispose()` before shutdown. Forced C process exit can produce
  fatal signals. Under `auto` LiteRT-LM
  retries a GPU engine that fails to start on the CPU with a warning
  (`getBackendName()` then reports `LiteRT-LM cpu`) and throws the GPU error if
  the CPU fails too. If `auto` already selects CPU, an engine-create failure
  has no second attempt.
  For experimental GGUF OpenVINO NPU on Linux x64, opt into `openvino`,
  call `probeLlamaCppOpenVino(cacheDir: ...)` and load with
  `LlamaCppModelParams(device: ComputeDevice.npu, openVinoCacheDir: ...)`. Intel hardware is unqualified.
  On Linux, when every Vulkan device is software (llvmpipe, SwiftShader),
  LiteRT-LM GPU throws at load and a GPU hint under `auto` loads on the CPU.
  Backend-SPI context recreation preserves a successful CPU fallback when
  reusing the load's automatic GPU hints. Leave `device` at `auto` for each
  runtime's default.
  `ModelParams.liteRtLmBackend` and `LiteRtLmBackendPreference` are
  deprecated. Keep `contextSize` no larger than the app needs: memory grows
  with it.
- Native LiteRT-LM uses `numberOfThreads` and `prefillChunkSize` only on CPU,
  including an automatic CPU retry. `dispatchLibDir` applies only on NPU.
  An explicit `device` that conflicts with `prefillChunkSize` or
  `dispatchLibDir` throws `LlamaUnsupportedException` at load.
- A load throws `LlamaUnsupportedException` naming unsupported runtime
  settings such as `liteRtLm*` fields on a GGUF model,
  llama.cpp tuning such as `batchSize` on a `.litertlm` model,
  `preferMemory64`, `modelBytesHint` or `jsBackedModelStaging` off the Web.
  LiteRT-LM accepts `loadMtp: true` only on WebGPU with a drafter-bearing
  bundle that passes the load probe. Use `@litert-lm/core` 0.20.0 or later
  and opt in to speculative decoding on each request.
  Web llama.cpp with `null` uses automatic staging on confirmed Chromium
  memory64 cores (v0.1.93+ assets and a positive `modelBytesHint` up to
  4 GiB) and supported WebKit cores. On confirmed wasm32 single-thread cores
  with capable assets, automatic staging covers hints above 960 MiB through
  3.75 GiB. Larger hints on that core fail before download. Require staging
  with `true` on v0.1.92+ assets or disable it with `false`.
  Staging can reduce Wasm heap use while increasing
  JavaScript heap use during load. LiteRT-LM rejects explicit staging settings.
  Build one per runtime with
  `LlamaCppModelParams(...)` for GGUF or `LiteRtLmModelParams(...)` for
  `.litertlm` (LiteRT-LM options without the prefix: `cacheDir`,
  `dispatchLibDir`, `embeddingEngine`, ...); either one used for the other
  runtime throws. The `liteRtLm*` arguments of `ModelParams` are deprecated.
  For native GGUFs, `ropeScalingType` selects the scaling method.
  `yarnAttnFactor` requires `yarnExtFactor: 0`. `yarnBetaFast`,
  `yarnBetaSlow` and `yarnOrigCtx` require a positive `yarnExtFactor`.
- Import only `package:llamadart/llamadart.dart` in app code. Custom
  backends and backend test fakes (`implements LlamaBackend,
  BackendTextToSpeech`, ...) and direct LiteRT-LM runtime access also import
  `package:llamadart/backend.dart`; its `LlamaEngineBackendHooks` are
  extension members, so call them on a `LlamaEngine`-typed value, never
  through `dynamic`. Runtime LoRA and multimodal projectors are the optional
  `BackendLoraSupport` and `BackendMultimodalSupport`; `LlamaEngine` throws
  `LlamaUnsupportedException` when absent. LFM2 automatic Python tool grammar
  needs `BackendPromptPenaltyGeneration` with a truthful loaded-runtime getter.
  Missing or false support rejects before generation. Explicit grammar keeps its
  defaults. Avoid the unstable, native-only `package:llamadart/llama_cpp_bindings.dart`.
  Raw token batches use `llama_batch_ext_init`, `llama_batch_ext_add_token`,
  `llama_process` and `llama_batch_ext_free`.
- Catch the `LlamaException` hierarchy (`LlamaModelException`,
  `LlamaStateException`, `LlamaUnsupportedException`, ...) rather than
  `Exception`.
- If a fresh Flutter 3.47.1 macOS SwiftPM build reports generated macOS 12.0
  beside a companion requiring 14.0, use the
  [consumer bootstrap](https://llamadart.leehack.com/docs/platforms/apple-setup#fresh-macos-swiftpm-bootstrap):
  `flutter pub get`, raise only the generated package floor, then build with
  `--no-pub`. Repeat after regeneration; preserve Runner's 14.0+ target and
  companion manifests, native URLs and checksums.
- llama.cpp automatic bundles and runtime fallbacks use
  `.dart_tool/llamadart/native_bundles_v2`; older `native_bundles` caches are
  left untouched and are not reused. Compatible explicit tag/repository and
  local-archive overrides use the new namespace too. Keep manual overrides
  ABI- and symbol-compatible with the pinned runtime; remove a mismatched
  override or upgrade the consumer/runtime together. Apple companions must
  match an admitted tag and its exact XCFramework checksum.
- Platform setup the code cannot do for you:
  - Flutter iOS needs deployment target 16.4+, macOS 14.0+.
  - Windows llama.cpp: replace the complete runtime through the build-hook
    `llamadart_native_path`. `LLAMADART_NATIVE_LIB_DIR` and
    `LLAMADART_BACKEND_MODULE_DIR` select backend modules only; ggml registry
    bindings stay with the hook assets used by model loading. Do not rely on
    `PATH` to replace those assets. An unavailable ggml code asset or missing
    `ggml_backend_reg_count` export throws `LlamaUnsupportedException`.
  - Windows: llama.cpp, LiteRT-LM and the opt-in `stable_diffusion` runtime
    bundle their required Visual C++ runtime DLLs. The build hook keeps the
    newest file version of each shared DLL.
  - Web apps must add the WebGPU bridge script to `web/index.html`; the package
    does not inject it. `dart run llamadart:web_setup` vendors the pinned,
    checksum-verified assets and adds it.
  - To ship one runtime family only, set
    `hooks.user_defines.llamadart.llamadart_native_runtimes` in `pubspec.yaml`.
- Native runtimes are fetched by the build hook on first build; no C++
  toolchain is needed. Do not vendor llama.cpp or LiteRT-LM into the app.

On Web, with bridge assets `v0.1.89+`, catch
`LlamaModelUnloadedException` to prompt a fresh model load after a direct
WebAssembly core abort. Load any required projector, draft model or LoRA
adapters again before retrying. The worker runtime normally restores its
model automatically. For browser cache prefetch, use HTTP(S) endpoints
that always return non-empty model bytes and contain no credentials.
Use the pinned assets `v0.1.90+` when opting into fetch-backed loads from an
origin that serves HTTP byte ranges.

## Examples

Load a model from Hugging Face and run one stateless completion:

```dart
import 'package:llamadart/llamadart.dart';

Future<void> main() async {
  final LlamaEngine engine = await LlamaEngine.load(
    LlamaModel(
      ModelSource.parse(
        'hf://unsloth/SmolLM2-135M-Instruct-GGUF/'
        'SmolLM2-135M-Instruct-Q2_K.gguf',
      ),
    ),
    params: const ModelParams(contextSize: 1024, gpuLayers: 0),
    onProgress: (progress) {
      final double? fraction = progress.fraction;
      if (fraction != null) {
        print('download ${(fraction * 100).toStringAsFixed(1)}%');
      }
    },
  );
  try {
    print('runtime: ${await engine.getBackendName()}');

    final String output = await engine.create(const [
      LlamaChatMessage.fromText(
        role: LlamaChatRole.user,
        text: 'Say hello in five words.',
      ),
    ], params: const GenerationParams(maxTokens: 32)).text();
    print(output);
  } finally {
    await engine.dispose();
  }
}
```

Load a GGUF model on two of a host's GPUs, three quarters on the first
(native llama.cpp only; the Web and LiteRT-LM throw
`LlamaUnsupportedException`, as do indices the host lacks):
Keep `tensorSplit` proportions within `ModelParams`' documented float32 limits;
direct native llama.cpp calls also reject a non-finite sum before loading.

```dart
import 'package:llamadart/llamadart.dart';

Future<LlamaEngine> loadOnTwoGpus(String path) async {
  final LlamaEngine engine = LlamaEngine(LlamaBackend());
  try {
    // mainGpu counts the devices of one backend, so keep only CUDA devices.
    final List<GpuDeviceInfo> gpus = [
      for (final GpuDeviceInfo gpu in await engine.listGpuDevices(
        probeBackends: const [GpuBackend.cuda],
      ))
        if (gpu.backend == GpuBackend.cuda) gpu,
    ];
    if (gpus.length < 2) {
      throw LlamaUnsupportedException(
        'Expected at least 2 CUDA devices, found ${gpus.length}.',
      );
    }
    await engine.setModel(
      LlamaModel(ModelSource.path(path)),
      params: LlamaCppModelParams(
        preferredBackend: GpuBackend.cuda,
        gpuDevices: [gpus[0].mainGpu, gpus[1].mainGpu],
        tensorSplit: const [3, 1],
      ),
    );
    return engine;
  } catch (_) {
    await engine.dispose();
    rethrow;
  }
}
```

Check a model and device before downloading, then load it:

```dart
import 'package:llamadart/llamadart.dart';

Future<void> loadIfSupported(LlamaEngine engine, LlamaModel model) async {
  const ModelParams params = ModelParams(device: ComputeDevice.gpu);
  final LlamaLoadCheckReport check = await engine.checkLoad(
    model,
    params: params,
  );
  if (check.status == LlamaLoadCheckStatus.unsupported) {
    print('Cannot load here: ${check.reason}');
    return;
  }
  await engine.setModel(model, params: params);
}
```

Switch models on one engine, and load a LiteRT-LM bundle on GPU:

```dart
import 'package:llamadart/llamadart.dart';

Future<void> switchToLiteRtLm(LlamaEngine engine, String bundlePath) async {
  final LlamaModel model = LlamaModel(ModelSource.path(bundlePath));
  try {
    // setModel replaces the model the engine holds.
    await engine.setModel(
      model,
      params: const ModelParams(device: ComputeDevice.gpu),
    );
    // Native LiteRT-LM starts the GPU delegate on its first use.
    await engine.tokenize('warm up');
  } on LlamaUnsupportedException catch (error) {
    print('No LiteRT-LM GPU here, loading on the CPU: $error');
    await engine.setModel(
      model,
      params: const ModelParams(device: ComputeDevice.cpu),
    );
  }
}
```

Keep a Mixture-of-Experts GGUF's experts in host memory and cache the recently
used ones on a CUDA or Metal GPU (native llama.cpp only). A budget on Vulkan,
other backends or tensor split throws `LlamaUnsupportedException`, as do both
fields on the Web and LiteRT-LM; `cpuMoeLayers` alone runs on any backend.
Tested on Metal and one CUDA GPU (8 GiB RTX 2080 on Windows). On Metal with
unified memory, caching adds copies within system memory. Multi-GPU is untested.
On that CUDA host, the cache helped when large enough to avoid excessive
copies and with roughly 600 MiB or more of VRAM free at peak. Small budgets
slowed generation. An oversized budget spilled into Windows shared GPU memory
and more than halved throughput. Compare throughput with the cache off.

```dart
import 'package:llamadart/llamadart.dart';

Future<LlamaEngine> loadMoeWithExpertCache(String path) {
  return LlamaEngine.load(
    LlamaModel(ModelSource.path(path)),
    params: const LlamaCppModelParams(
      cpuMoeLayers: -1, // every layer's experts stay in host memory
      moeCacheBytes: 4 << 30, // up to 4 GiB of experts on the GPU
    ),
  );
}
```

Fit a native llama.cpp GPU load to the free device memory on Linux and Windows
(opt-in; macOS, iOS and Android report it skipped). Only the layers that fit
are offloaded; with no fit, `ComputeDevice.auto` loads on the CPU and
`ComputeDevice.gpu` throws `LlamaGpuMemoryFitException`. It needs a runtime
from `llamadart-native` v1.0.0 or later (v1.0.0-1 or later for Windows Vulkan,
v1.0.0-2 or later for Windows CUDA so other processes' VRAM counts); validated
on an NVIDIA L4 on Linux and Windows (Vulkan and CUDA). On Windows, CUDA TCC or
`GGML_CUDA_DEVICES` virtual devices cannot read system-wide free memory and
throw `LlamaGpuMemoryFitException`:

```dart
import 'package:llamadart/llamadart.dart';

Future<LlamaEngine> loadFittedToGpuMemory(String path) async {
  final engine = await LlamaEngine.load(
    LlamaModel(ModelSource.path(path)),
    params: const LlamaCppModelParams(gpuMemoryFit: GpuMemoryFit()),
  );
  final report = await engine.getGpuMemoryFitReport();
  print(report); // outcome, offloaded layers, free and projected bytes
  print(await engine.getLoadReport()); // device, context, threads, adjustments
  return engine;
}
```

## More

- Installation and platform setup: https://llamadart.leehack.com/docs/getting-started/installation
- llama.cpp or LiteRT-LM: https://llamadart.leehack.com/docs/guides/backend-selection
- Model lifecycle and downloads: https://llamadart.leehack.com/docs/guides/model-lifecycle
