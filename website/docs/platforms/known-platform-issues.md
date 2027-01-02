---
title: Known platform issues
description: Device, OS and driver limits of the llama.cpp and LiteRT-LM runtimes on iOS, macOS, Android, Linux, Windows and the web, with their workarounds.
---

Limits that depend on the device, OS version or driver rather than on the
feature. For which runtime supports which feature, see the
[support matrix](./support-matrix#features-by-runtime).

## Apple platforms

- Native LiteRT-LM v0.21.0 removes the Gemma FST constraint provider. On iOS,
  Dart keeps native constrained conversation decoding disabled for Gemma 3/4
  and FunctionGemma. Ordinary generation, thinking and best-effort
  tool formatting remain available. Automatic tool loops and strict structured
  output remain unsupported.
- Native LiteRT-LM on iOS: the companion Swift package declares an iOS 16.4
  app target. Verification of that floor is pending: no device on iOS 16.4 or
  an iPad has run it, and the lab has none
  ([#2882](https://github.com/leehack/llamadart/issues/2882)). At LiteRT-LM
  `0.20.1-5`, Qwen3.5 0.8B int8 on CPU qualified (17 of 17 cases) on iPhone SE 3
  with iOS 26.3.1. At `0.20.1-3`, the same model qualified on the CPU on iPhone
  16 Pro (iOS patch unrecorded), iPhone 17 Pro (iOS 26.5.2) and iPhone SE 3
  (iOS 18.4), and Gemma 4 E2B qualified on the CPU on the two Pro phones
  ([#2871](https://github.com/leehack/llamadart/issues/2871)). The iOS 26.4
  simulator run covered CPU. Gemma 4 E2B failed GPU engine creation on iPhone
  16 Pro and 17 Pro at `0.20.1-3`. The `0.20.1-5` rotation did not rerun it.
  Gemma 4 E2B was not run on iPhone SE 3 because its 2,098 MB app limit was
  below the model's 2.59 GB size. LiteRT-LM `v0.20.2` includes the upstream
  Metal 31-buffer limit patch. The owner reproduced the fix in a macOS source
  build using the native Metal delegate. Packaged macOS builds use WebGPU on
  Metal. At `v0.21.0-2`, Gemma 4 E2B GPU on physical iOS devices was `NOT_RUN`.
  [Owner qualification](https://github.com/leehack/litert-lm-native/blob/8e479bcf/docs/v0202_qualification.md).
- The LiteRT-LM `v0.20.2` ML Drift patch changes kernel-argument budgeting
  across GPU backends. OpenCL's budget dropped from 128 to 124 arguments.
  Android and packaged desktop GPU observations for the original v0.21.0 release are recorded
  in the [owner hardware receipts](https://github.com/leehack/litert-lm-native/blob/main/docs/v0210_device_evidence.md).
- iOS LiteRT-LM GPU: compiling all 12 signatures of Qwen3.5 0.8B int8
  exceeded the 3,376 MB per-app limit on iPhone 16 Pro and 17 Pro. With
  speculative decoding off in a text-only engine, llamadart keeps the smallest
  numbered `prefill_<N>` step, `decode`, and any other signatures in bundles
  with at least three numbered prefill steps and `decode`. Long prompts prefill at
  that smaller step (`prefill_1` for this model). On macOS arm64, peak memory
  for this configuration fell from 5,372 MiB to 1,861 MiB uncached, and was
  1,134 MiB with a warm cache. Text-only GPU runs at `65a8d19` passed
  all 17 functional cases on iPhone 16 Pro, 17 Pro, and SE (3rd generation)
  without a Runner Jetsam kill (iPhone 16 Pro iOS patch unrecorded, iOS 26.5.1
  on iPhone 17 Pro and iOS 18.4 on iPhone SE), and iPhone SE 3
  with iOS 26.3.1 passed them again at `0.20.1-5`. These are functional passes
  with the GPU requested; none is qualified, because the runtime has no
  placement evidence yet (`accelerator_evidence_missing`,
  [#1019](https://github.com/leehack/llamadart/issues/1019)).
  The selection uses `litert_lm_engine_settings_set_selected_signatures` in
  litert-lm-native `v0.20.0+` (C API 1.1). When that export is missing,
  `ComputeDevice.gpu` throws `LlamaUnsupportedException` and automatic GPU
  selection retries on the CPU.
  ([#3015](https://github.com/leehack/llamadart/issues/3015))
- Flutter macOS LiteRT-LM needs `llamadart_litert_lm_flutter` to put the runtime
  in the app bundle. Without it, an unsandboxed app run on the build machine
  from the project loads the runtime from the hook cache, and a sandboxed (the
  `flutter create` default), copied or distributed app throws
  `Failed to load dynamic library 'libCLiteRTLM_mac.dylib'` on the first CPU or
  GPU generation. Add the companion, or the
  [LiteRT-LM build phase](./apple-setup#flutter-macos-litert-lm-build-phase).
- macOS x86_64: no LiteRT-LM runtime is published
  ([litert-lm-native#72](https://github.com/leehack/litert-lm-native/issues/72)).
  Universal apps launch on an Intel Mac and under Rosetta, and LiteRT-LM
  throws `LlamaUnsupportedException` there; llama.cpp still runs. See
  [Intel Macs](./apple-setup#intel-macs).
- iOS x86_64 simulator: no LiteRT-LM runtime is published. Apps that include
  LiteRT-LM must exclude the x86_64 simulator architecture; llama.cpp still
  builds for it. LiteRT-LM throws `LlamaUnsupportedException` there.
- iOS simulator: llama.cpp cannot run on the simulator's GPU. It reports
  `MTLGPUFamilyApple2`, and llama.cpp's Metal kernels need
  `MTLGPUFamilyApple7`, so core kernels are unsupported and the output is
  incorrect. On an arm64 simulator (iPhone 17 Pro, iOS 26.5, Apple silicon
  host) Qwen3.5 0.8B (`Q4_K_M`) generates garbage text on Metal and answers
  correctly on the CPU, and Qwen2.5 0.5B fails on Metal the same way
  ([#950](https://github.com/leehack/llamadart/issues/950)). llama.cpp
  therefore runs on the CPU with 0 GPU layers there under `auto`. Local
  `ComputeDevice.gpu` loads throw `LlamaUnsupportedException`. Experimental
  [RPC offload](../guides/backend-selection#experimental-remote-rpc-offload)
  is untested on the iOS simulator. `GpuBackend.metal`, or another explicit local
  GPU backend such as `GpuBackend.vulkan`, under `ComputeDevice.auto` loads on
  the CPU and logs a warning, since Metal is the Apple runtime's only GPU
  backend. Test GPU inference on a physical device. The x86_64 (Rosetta)
  simulator behaves the same. iOS devices and
  Apple silicon macOS are unchanged: `auto` uses Metal, and on an iPhone 16
  Pro its output matches the CPU's. Intel macOS differs: see the next entry.
- macOS x86_64: upstream llama.cpp Metal returns garbled output on Intel Macs
  with AMD GPUs
  ([llama.cpp#30702](https://github.com/ggml-org/llama.cpp/issues/30702)),
  and upstream's own macOS x64 builds turn Metal off. In an x86_64 process,
  `auto` therefore runs llama.cpp on the CPU with 0 GPU layers ([#1597](https://github.com/leehack/llamadart/issues/1597)).
  An x86_64 process cannot tell an Intel Mac from Rosetta on Apple silicon,
  so a Rosetta process also uses the CPU. `GpuBackend.metal` and
  `ComputeDevice.gpu` still load on Metal, and the load logs a warning. Under
  `ComputeDevice.auto`, another explicit GPU backend, such as
  `GpuBackend.vulkan`, also loads its GPU layers on Metal and warns, since the
  Apple runtime has no other GPU backend. `gpuDevices` and `tensorSplit` need one of them there, since `auto` would
  load on the CPU. arm64 macOS is unchanged.
- macOS x86_64 image generation: stable-diffusion.cpp also runs on ggml-metal,
  so in an x86_64 process, Rosetta included, `ComputeDevice.auto` loads image
  models on the CPU ([#1600](https://github.com/leehack/llamadart/issues/1600)).
  `ComputeDevice.gpu` still loads on Metal and logs a warning. Placement
  options (`textEncoderOnCpu`, `vaeOnCpu`, `maxGpuMemoryGiB`,
  `autoFit: false`) need an explicit `ComputeDevice.gpu` there, and reference
  images for editing run on the CPU under `auto`. Whether Metal
  output is correct for stable-diffusion.cpp on Intel Macs with AMD GPUs is
  unchecked for lack of hardware.

## Linux and Windows

- A custom LiteRT-LM runtime (`LLAMADART_LITERT_LM_LIB_DIR`) on Linux or
  Windows must be litert-lm-native `v0.19.1-1` or later, and `v0.19.1-2` or
  later for embeddings. Earlier desktop runtimes link a prebuilt LiteRT built
  with a different C++ runtime: CPU embedding engine creation fails on Linux
  and crashes on Windows x64
  ([#1367](https://github.com/leehack/llamadart/issues/1367)), and `v0.19.0`
  and `v0.19.1` explicit GPU generation crashes at the first decode on Linux
  x64 and Windows x64 ([#1795](https://github.com/leehack/llamadart/issues/1795)).
  Embeddings need a runtime whose
  `litert_lm_native_in_process_litert_abi_version` export reports 1, first
  shipped in `v0.19.1-2`; any other runtime, including `v0.18.x`, `v0.19.0`,
  `v0.19.1` and `v0.19.1-1`, is refused before any native embedding call,
  though `checkLoad`, which opens no runtime, reports it as supported. GPU
  generation does not use that marker. GPU support depends on the runtime,
  device and driver.
- Linux x64 LiteRT-LM GPU needs a hardware Vulkan driver. When every Vulkan
  device is a software rasterizer (Mesa llvmpipe/lavapipe, SwiftShader), an
  explicit GPU load throws `LlamaUnsupportedException` and a GPU hint under
  `auto` runs on the CPU with a warning, because small models can run there
  and return wrong text. `checkLoad`, which opens no driver, still reports
  such a GPU load as supported, and if the system Vulkan loader cannot be
  queried the load proceeds ([#572](https://github.com/leehack/llamadart/issues/572)).
- Strict `responseFormat` on the Linux x64 GPU passed on an NVIDIA L4 over
  Vulkan with driver 615.71 (Qwen3-0.6B and Gemma 4 E2B). Only that driver was
  tested; Dawn hides `shader-f16` on NVIDIA Vulkan drivers older than 615.71,
  so with an older driver `ComputeDevice.gpu` may fail to create the engine and
  the load throws. `auto` on Linux runs on the CPU. The Linux arm64 GPU is not qualified for it.
- Strict `responseFormat` on the Windows x64 GPU passed on an NVIDIA L4 over
  Direct3D 12 with NVIDIA GRID driver 596.86 (Qwen3-0.6B and Gemma 4 E2B). Only
  that driver was tested, and an explicit `ComputeDevice.gpu` that fails to
  create the engine throws; `auto` on Windows runs on the CPU.
- Windows x64 LiteRT-LM GPU needs `dxil.dll` and `dxcompiler.dll`, which the
  pinned runtime bundles. Its GPU accelerator and sampler load
  `webgpu_dawn.dll`, which the hook bundles. History: the retained Windows
  Server 2022 / NVIDIA L4-vWS run on `v0.17.0-7` emitted 24 Dawn validation
  errors for Qwen3 0.6B despite passing all 15 functional checks (conflicting
  storage usages and invalid command submissions;
  [litert-lm-native#64](https://github.com/leehack/litert-lm-native/issues/64)).
  On `v0.19.1-5` Qwen3-0.6B and Gemma 4 E2B generate on the Windows L4 GPU
  (Direct3D 12, GRID 596.86) and pass the strict JSON Schema scenario
  ([#174](https://github.com/leehack/llamadart/issues/174#issuecomment-6881250581)).
  The retained logs of that run show no Dawn validation errors, but they were
  not collected to check for them, so the older problem is untested rather than
  confirmed resolved. Use `ComputeDevice.cpu` to avoid the GPU path. A Flutter
  Windows app has not been run with it.
- Image generation returns noise, with no error or warning, on Mesa lavapipe
  Vulkan with a subgroup size below 8
  ([#992](https://github.com/leehack/llamadart/issues/992)). ggml's IM2COL
  shader gives wrong results there: lavapipe silently ignores conditional
  pushes past 80 nesting levels, and the shader unrolls `512 / subgroup size`
  early-exit iterations. Reproduced on stable-diffusion-native `v0.4.0-1` with
  lavapipe forced to subgroup size 2 and 4 (noise) and 8 (correct); CPU is
  correct. The `v0.4.0-2` wrapper rebuild keeps the same upstream ggml shader.
  ggml-vulkan never selects lavapipe automatically, so only forcing a
  CPU-type device with `GGML_VK_VISIBLE_DEVICES` reaches it. No physical GPU is
  known to be affected. Set `ImageModelParams(device: ComputeDevice.cpu)` to
  avoid the Vulkan path.
- Windows llama.cpp contexts count against the Windows system commit limit (RAM
  plus pagefile), and `gpuMemoryFit` budgets only device memory. With a small
  fixed-size pagefile, very large contexts (such as 172k+ tokens) can fail at
  context creation with an allocation error rather than crashing. Keep Windows's
  system-managed pagefile enabled with enough free disk space, or reduce
  `contextSize`
  ([llamadart-native#211](https://github.com/leehack/llamadart-native/issues/211)).

## Android

- Android LiteRT-LM needs the app's optional vendor OpenCL manifest request
  when targeting API 31+ on Android 12+; see [Android setup](../getting-started/installation#android-litert-lm-setup).
  Without accessible OpenCL, the runtime can try WebGPU. In 0.18.0 through
  0.19.9 it creates the GPU engine and then fails the first generation with
  "Can not find OpenCL library on this device" because the Android runtime
  lacks the WebGPU sampler; 0.19.10 fixes this
  ([#1998](https://github.com/leehack/llamadart/issues/1998)). On those
  versions, declare `libOpenCL.so` (this helps only on devices with a
  loadable OpenCL) or use `ComputeDevice.cpu`. On the Galaxy S24 (Adreno 750)
  with native v0.21.0-3, the corrected Qwen3-0.6B bundle runs on OpenCL.
  WebGPU refuses engine creation because the bundle needs a storage buffer
  larger than the GPU's 128 MiB limit. In this case `ComputeDevice.gpu`
  fails and `auto` retries on the CPU with a warning
  ([#1034](https://github.com/leehack/llamadart/issues/1034)). The Android
  GPU guard refuses the legacy Qwen3 FP32 bundle before engine creation
  ([litert-lm-native#186](https://github.com/leehack/litert-lm-native/pull/186)).
  Published native v0.19.0 has accepted corrected-model default-service OpenCL
  evidence only for SC-51E / API36 / DEBUG: all 20 cases, six closed lifetimes,
  final completion and eight full-graph placement proofs, including corrected
  C04, cancellation and reload. Fifteen exact sidecars were forensically
  extracted from the retained generation-bound journal; they were not
  independently downloaded, and the original collector FAIL is unchanged.
  This qualifies that scoped public route, not every Qwen artifact, device or
  release profile. Final source-adoption consumers remain
  [#1677](https://github.com/leehack/llamadart/issues/1677).
  `ModelParams(device: ComputeDevice.cpu)` skips the GPU attempt. Gemma 4
  E2B has separate GPU evidence; it does not qualify Qwen3.
- The LiteRT-LM native `v0.21.0-5` pin retains the refusal of GPU engine creation for the exact
  `Qwen3.5-0.8B_int8.litertlm` artifact on Pixel 9 Pro (Mali-G715). With
  `ComputeDevice.gpu`, first use throws `LlamaUnsupportedException` with
  `Android GPU safety restriction` and a CPU recommendation.
  `ComputeDevice.auto` retries on the CPU with a `gpuEngineFallback` load
  adjustment. Select `ComputeDevice.cpu` to skip the initial GPU attempt.
  The previous runtime aborted during OpenCL engine creation.
  [#2946](https://github.com/leehack/llamadart/issues/2946), [upstream report](https://github.com/google-ai-edge/LiteRT-LM/issues/4178#issuecomment-7498182879).
- Native LiteRT-LM `v0.21.0-5` reports `RESOURCE_EXHAUSTED` when a model
  exceeds a GPU allocation, buffer, or texture limit. Load with
  `ComputeDevice.cpu` to skip the GPU. If `ComputeDevice.auto` already tried
  the CPU and both engines failed, the error reports the failed retry and
  retains cache-directory advice when a cache is in use.
  [#3508](https://github.com/leehack/llamadart/issues/3508).
- Strict `responseFormat` on the Android arm64 GPU passed on a Galaxy S24
  (Adreno 750) and a Pixel 9 Pro (Mali-G715) with Gemma 4 E2B and Qwen3-0.6B
  through the OpenCL route the manifest request above enables, and on the S24
  with Gemma 4 through WebGPU. It inherits the limits above: a device whose
  GPU engine cannot start fails under `ComputeDevice.gpu` and runs on the CPU
  under `auto`.
- Android arm64 NPU requires a bundle compiled for the device SoC and a single
  matching vendor dispatcher. The pinned runtime provides placement ABI 1.
  `probeLiteRtLmNpuDispatch()` detects missing, conflicting and APK-backed
  dispatch configurations. Set `packaging.jniLibs.useLegacyPackaging = true`
  to enable extraction. Engine admission and turn participation are checked
  separately. See [Android NPU setup](../guides/android-npu).
- The bundled llama.cpp OpenCL backend is opt-in. Its device filter accepts
  Adreno and Intel GPU families, so Mali and PowerVR cannot use it even if
  the vendor exposes `libOpenCL.so`. A Pixel 9 Pro (Tensor G4, Mali-G715,
  Android 15) logged `drop unsupported device 'Mali-G715 r0p0'` and ran on
  the CPU in the OpenCL qualification run.
  [OpenCL device filter](https://github.com/ggml-org/llama.cpp/blob/171527522610996f5f0acf12334e185156ca8f44/ggml/src/ggml-opencl/ggml-opencl.cpp#L9665-L9702).
  Selecting llama.cpp OpenCL on Adreno 750 throws `LlamaUnsupportedException`
  because upstream Adreno kernels can produce incorrect output. This applies
  to an explicit OpenCL request under either `ComputeDevice.auto` or
  `ComputeDevice.gpu`. Use `ComputeDevice.cpu` or keep the default Android
  CPU route. Other Adreno devices, including the Tab S9's Adreno 740, can
  still use OpenCL.
  [llamadart-native#367](https://github.com/leehack/llamadart-native/issues/367).
  On the Galaxy Tab S9 (Adreno 740), opt-in OpenCL with automatic flash
  attention decoded 5–10% slower with llamadart-native `v1.3.0` than with
  `v1.2.0-8`. [Native v1.3.0 qualification (#397)](https://github.com/leehack/llamadart-native/blob/65ee2ebc5406642dae91040aa8156aef4185d850/docs/v130_qualification.md).
- Android llama.cpp Vulkan is experimental and device-dependent. The default
  `ComputeDevice.auto` without a backend preference runs on the CPU. Use
  `ComputeDevice.gpu` or prefer `GpuBackend.vulkan` to request Vulkan.

  On a Pixel 9 Pro (Mali-G715 r51p0), with Qwen3 0.6B Q4_K_M, upgrading from
  llamadart-native `v1.2.0-8` to `v1.3.0` increased first-token latency from
  1.4 to 2.4 seconds, second-token latency from 0.14 to 0.60 seconds, and
  later-token latency from 57 to 63 ms. Runtime shader compilation recurs at
  each app start and can recur for new prompt shapes. Set
  `GGML_VK_DISABLE_CODEGEN=1` in the process before the backend loads to avoid
  the compilation pause, at a cost of about 2 ms per token. In the Android
  host, call `android.system.Os.setenv("GGML_VK_DISABLE_CODEGEN", "1", true)`
  before Dart starts. From Dart, call libc `setenv` via FFI before the first
  model load or device probe. `Platform.environment` is read-only. The presence
  of the variable, including with value `0`, disables code generation for all
  Vulkan devices in the process. The default CPU route avoids shader
  compilation and was faster in the same short test.
  Other Mali phones were not measured in this comparison.
  [Native v1.3.0 qualification (#397)](https://github.com/leehack/llamadart-native/blob/65ee2ebc5406642dae91040aa8156aef4185d850/docs/v130_qualification.md#known-slowdown-mali-g715-vulkan).

  Previously observed runtime
  failures: a Galaxy A35 (Mali-G68) is reported to time out in `llama_decode`
  ([#1092](https://github.com/leehack/llamadart/issues/1092)); a Galaxy S24
  (Adreno 750) crashes on the first generation
  ([llamadart-native#79](https://github.com/leehack/llamadart-native/issues/79)).
  With `ComputeDevice.auto`, a bundled backend such as OpenCL that offers no
  device can fall back to already registered Vulkan devices. The active
  backend reports `Vulkan` and uses the same context settings and prompt
  limits even when the load filters out devices below Vulkan 1.2.

  Before ggml `0.28.0` (llamadart-native `v0.8.0`), llama.cpp's Vulkan
  small-matmul tile gave wrong results for micro-batches above 32 tokens on
  GPUs with a subgroup size below 32 other than 8
  ([llama.cpp#28637](https://github.com/ggml-org/llama.cpp/issues/28637),
  fixed by [#30106](https://github.com/ggml-org/llama.cpp/pull/30106)). On a
  Pixel 9 Pro (Mali-G715), Qwen3.5-0.8B Q4_0 answered long prompts with
  repeated `8`, and a grammar or tool request could abort the process
  ([#948](https://github.com/leehack/llamadart/issues/948)). With the bundled
  runtime, Qwen3.5-0.8B Q4_0 on Vulkan returned exactly the CPU's text on a Pixel
  9 Pro, a Pixel 9 (Mali-G715) and a Pixel 7 (Mali-G710): prompts at
  micro-batch 32 and 512, grammar and tool calls, image prompts, speculative
  verify batches above 32 tokens, and cancel, reuse and reload. Embeddings
  matched the CPU to a cosine similarity of at least 0.9997.
  That exact agreement is specific to the tested model and quantization.
  On a Pixel 9 Pro (Mali-G715; DDP measurements recorded in
  [#2416](https://github.com/leehack/llamadart/issues/2416)), Qwen3.5-0.8B Q4_K_M and
  Gemma 4 E2B Q4_K_S could diverge from the CPU near token-selection ties; the
  mean absolute logprob differences over the shared prefix were 0.048 and
  0.024. Other GPUs and other Qwen3.5 sizes or quantizations were not
  measured in that comparison. On those GPUs (subgroup size below 32 other
  than 8, or unknown facts), a Qwen3.5 projector, or one
  whose model architecture is unreadable, runs its image encoder on the CPU
  while the model stays on Vulkan: the encoder on Vulkan is not validated.
  Qwen3.5-0.8B files keep their projector on the CPU on every Android GPU.

  With `microBatchSize` unset, Android Vulkan evaluates text prompts eight
  tokens per call when the GPU reports a subgroup size below 32 other than 8,
  or its facts are unavailable, empty or inconsistent with the registry. This
  is a speed default: on the Pixel 9 Pro, prompt evaluation ran at about 44
  tokens/s capped and 27-29 tokens/s at 32 or 512. Set `microBatchSize` to
  lift it.

  A llama.cpp runtime older than ggml `0.28.0`, from a native release
  override or a custom build, keeps the earlier restriction. llamadart reads
  the version from `ggml_version()`; a runtime that does not export it counts
  as older. For a model actually loaded with Vulkan GPU layers on such a GPU
  whose native architecture is `qwen35`, `microBatchSize` above `8` throws
  `LlamaUnsupportedException` before context creation, and media, speculation
  and embeddings throw before evaluation. Vision, audio and embedding probes
  report them unavailable, generation capabilities report no speculative
  strategies, and missing architecture metadata also throws. Other models
  keep only the prompt cap there, which does not protect media, speculative
  verification, embeddings, decision models or TTS. Use the bundled runtime
  or `ComputeDevice.cpu`.
  llama.cpp's Vulkan backend also needs Vulkan 1.2 from the Vulkan loader and
  the GPU driver. When the Vulkan GPU a load would run on reports an older
  version, `ComputeDevice.gpu` throws `LlamaUnsupportedException` naming the
  GPU and both versions, and `ComputeDevice.auto` loads the model on the CPU
  and logs a warning. A device with a Vulkan 1.1 driver takes that path. When other GPUs of the load are usable, such as a
  discrete GPU beside an old one, the load leaves the old one out and logs a
  warning; a GPU llama.cpp would not select, like an integrated GPU beside a
  discrete one, changes nothing.
  On Android, llama.cpp refuses GPU loads if a registered Vulkan device
  reports Qualcomm vendor `0x5143` and a device name starting with
  `Adreno (TM) `. The refusal applies across driver versions. Adreno 740
  and 750 can abort during prompt evaluation, and Adreno 830 and 840 can
  produce incorrect output with quantized models. Projectors and decision
  heads can independently select a registered Vulkan device. An explicit
  backend such as `GpuBackend.opencl` can load when the model selects one of
  its non-Vulkan GPUs. The guard still applies to GPU attempts with automatic
  backend selection, explicit Vulkan, or no selected non-Vulkan GPU. This
  includes single-device placement with a `mainGpu` index outside the
  backend's device list. When the guard refuses a GPU attempt,
  `ComputeDevice.auto` falls back to CPU with a warning and
  `ComputeDevice.gpu` throws `LlamaUnsupportedException`. Loads configured
  for zero GPU layers skip the probe. Mesa Turnip device names start with
  `Turnip` and follow the normal Vulkan checks.
  See [issue #2348](https://github.com/leehack/llamadart/issues/2348).

  The same refusal covers the Imagination proprietary driver, matched by
  vendor `0x1010` and a device name starting with `PowerVR`. This includes
  Tensor G5 and G6. On a Pixel 11
  (Tensor G6, PowerVR C-Series CXTP-48-1536 MC1, Android 17) Qwen3.5 Q4_K_M,
  Q8_0 and Q4_0 produced unrelated or blank output, and Gemma 4 E2B aborted
  at `mul_mat_vec_bf16_f32_f32` pipeline creation. Disabling cooperative
  matrix and integer dot product restored Qwen3.5 output. Mali devices such
  as the Pixel 9 Pro are unaffected. These results are from a Pixel 11 device
  run with native `v1.0.0-3`. A different PowerVR part, the DXT-48-1536 in
  Tensor G5, also produces garbled Vulkan output
  ([llama.cpp#28502](https://github.com/ggml-org/llama.cpp/issues/28502),
  [llamadart#2384](https://github.com/leehack/llamadart/pull/2384)).
  After an automatic load falls back to CPU for this driver,
  [`getLoadReport()`](../configuration/runtime-parameters#inspect-the-selected-configuration)
  reports `gpuDeviceRefused` with the driver details.

  Vulkan ran on these Tensor phones but was slower than CPU for the workloads
  below:

  | Device | Model and workload | CPU | Vulkan |
  | --- | --- | --- | --- |
  | Pixel 7 (Tensor G2, Mali-G710, Android 13) | Qwen3.5-0.8B Q4_0, native `v0.9.0` | Faster | Slower; the [qualification report](https://github.com/leehack/llamadart/issues/948#issuecomment-6721219524) gives no Pixel 7 timings |
  | Pixel 8a (Tensor G3, Mali-G715, Android 14) | EmbeddingGemma 2 Q8_0, warm median for 9 / 46 tokens, native `v0.9.0` | 50.8 / 145.7 ms | 1251 / 1571 ms with llamadart's settings; 903 / 1119 ms with [llama.cpp defaults](https://github.com/leehack/llamadart/issues/1304#issuecomment-6842357070) |
  | Pixel 9 Pro (Tensor G4, Mali-G715, Android 15) | Qwen3.5-0.8B Q4_0, 32-token decode, native `v1.0.0-1` | 18.87 tokens/s | 2.42 tokens/s |

  Pixel 8a Vulkan embeddings matched the CPU vectors in that run. This
  comparison has no Tensor G1 Vulkan measurements. Keep `auto` or `cpu` on
  Tensor phones unless your own Vulkan measurements on the target device and
  model justify using the GPU.

- Android llama.cpp CPU generation on Tensor G6 (Pixel 11 and 11 Pro, Linux
  6.12) fell to about 4 tokens per second with a native runtime older than
  `v1.1.0-2`: ggml started and joined a worker pool for every graph compute,
  and the fresh workers of each compute stacked onto one core. From
  `v1.1.0-2` llamadart gives each context a persistent pool, and the same
  devices generate at about 55 tokens per second (Pixel 9 Pro: about 24 to
  37). A custom `v1.1.0` or `v1.1.0-1` runtime override keeps the slow path.
  See [llamadart-native#251](https://github.com/leehack/llamadart-native/pull/251).

- On Android arm64 Tensor G6, `llamadart-native v1.2.0-2` defaults KleidiAI
  SME off to avoid contention in Q4_K CPU decode and reduce repacking
  memory. Set `GGML_KLEIDIAI_SME=1` in the app process before the first
  KleidiAI initialization to opt in with a one-thread cap.
  [Native issue #333](https://github.com/leehack/llamadart-native/issues/333).

## Experimental remote RPC offload

The llama.cpp RPC module is caller-supplied and must match both the installed
native core and the worker version. A dropped worker aborts the whole app
during RPC. A stalled worker can block cancellation, disposal and exit
indefinitely. Android `auto` keeps its existing CPU default. Our tests covered
only macOS arm64 and Linux arm64 with same-machine CPU workers; a user ran it
on Android with one Metal worker
([Pixel 6 report](https://github.com/leehack/llamadart/issues/3310#issuecomment-8006369316)).
Windows, iOS and other GPU workers are untested. See
[remote RPC setup and diagnostics](../guides/backend-selection#experimental-remote-rpc-offload).

## Vulkan and the web

- Some Vulkan drivers crash in the cooperative-matrix path; see
  [GPU crash or device loss](../troubleshooting/common-issues#gpu-crash-or-device-loss).
- With `llamadart-native` `v1.1.1`, llama.cpp Vulkan prompt processing on an
  AMD Radeon 780M (RDNA3 integrated GPU, Mesa RADV) is 10 to 19% slower than
  with `v1.1.0`; token generation is unchanged. llama.cpp `v1.1.1` changed the
  cooperative-matrix int8 matrix multiplication shader
  ([llama.cpp#33625](https://github.com/ggml-org/llama.cpp/issues/33625)).
  llama.cpp `v1.2.0` includes the
  [fix](https://github.com/ggml-org/llama.cpp/pull/33651). llamadart has yet to
  remeasure the Radeon 780M or test other RDNA3 GPUs.
- WebGPU readiness depends on the browser, device, bridge assets and model
  size; see [WebGPU bridge](./webgpu-bridge).
- Safari terminates a hidden or background tab that exceeds its inactive
  memory limit. Loading Gemma 4 E2B through LiteRT-LM Web peaks near 7 GB, so
  keep the tab visible until the model finishes loading
  ([#1025](https://github.com/leehack/llamadart/issues/1025)).
- Measured on the pinned bridge assets (`v0.1.85+`):
  - Safari 27: CPU and WebGPU chat work. It needs
    `Cross-Origin-Embedder-Policy: require-corp` and runs the 32-bit core only
    (no memory64; Safari caps 64-bit memory at 4 GiB). It keeps one GPU layer
    by default ([llama-web-bridge#217](https://github.com/leehack/llama-web-bridge/issues/217)),
    and media embeddings run on the CPU.
  - Firefox 160 with bridge assets `v0.1.85`: Qwen3.5-0.8B Q4_K_M passed the
    chat smoke on WebAssembly CPU
    ([#1025](https://github.com/leehack/llamadart/issues/1025#issuecomment-6878095487)).
    On an isolated page with zero GPU layers, CPU generation reached 640 to
    762 tok/s (stories15M, 32 tokens, up from 10 tok/s). WebGPU ran at about
    0.7 tok/s with Firefox syncing the GPU on a 100 ms tick. Prefer CPU on
    this configuration.
  - Firefox 162.0.1 on macOS 27.2.1 (Apple M4 Max): Qwen3.5-0.8B Q4_K_M
    passed one chat turn with WebGPU active, the two-layer model cap, and the
    threaded Wasm32 worker on bridge release 0.1.111. The page used
    `Cross-Origin-Embedder-Policy: require-corp`. Throughput on Firefox
    162.0.1 remains unmeasured
    ([#2010](https://github.com/leehack/llamadart/issues/2010)).
  - Chrome 157 on Linux with an NVIDIA L4: WebGPU is active, text matches the
    CPU and embedding cosine similarity is at least 0.9999, but only with
    NVIDIA driver 615.71 or newer. Older drivers make Chrome hide `shader-f16`,
    so the load runs on the CPU (`gpu_unavailable:adapter_missing_shader_f16`).
- Browsers without WebAssembly relaxed SIMD, including Safari 27, run
  LiteRT-LM Web on CPU through the runtime's compat build, which can generate
  different tokens from Chrome's. With Qwen3 0.6B and default thinking, a
  multi-turn reply can spend the whole `maxTokens` budget thinking and return
  no text where Chrome answers
  ([#1802](https://github.com/leehack/llamadart/issues/1802)).
