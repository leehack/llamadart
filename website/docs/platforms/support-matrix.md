---
title: Platform and backend support matrix
sidebar_label: Support matrix
description: Check which runtimes, backends and features llamadart supports on each platform, the known limitations, and the pinned runtime versions.
---

Use this page to check whether a runtime or feature works on a platform.
`LlamaBackend()` picks the runtime from the model format: LiteRT-LM bundles run
on LiteRT-LM, and GGUF files run on llama.cpp natively or on the WebGPU bridge
in a browser. Native targets read the file header; web targets use the URL's
extension or `ModelSource.format`
([How routing works](../guides/backend-selection#how-routing-works)). To choose backend modules or leave a
runtime out of the app, see [Native runtime configuration](./native-build-hooks).

All five public engine types share `LlamadartEngine<C extends EngineCapabilities>`
for capability inspection and final disposal. This lifecycle interface does not
change the runtime support below; see [engine ownership](../guides/model-lifecycle#shared-engine-ownership).

Eager `createTask` / `generateTask` handles wrap the same native and Web text
paths, with request-scoped subscription cancellation and observable terminal
outcomes. They add no model/backend capability; see [task ownership](../guides/generation-and-streaming#eager-task-handles).

## At a glance

Run `dart run llamadart:doctor --check` on desktop to check local native
assets, selected symbols and build identity in an isolated process per runtime.
Add `--devices` to inspect local backend and GPU visibility. Model loading,
inference, and production app loading require separate validation. See the
[desktop device check](./diagnose-setup#desktop-backend-and-gpu-check).

| Platform | GGUF backends | LiteRT-LM backends | Minimum OS | Speech to text | Text to speech | Decision models | Image generation (Preview) | Status |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Android (arm64, x64) | CPU by default; Vulkan experimental, [Qualcomm and Imagination proprietary drivers excluded](./known-platform-issues#android); OpenCL opt-in on supported Adreno GPUs ([Adreno 750 excluded](./known-platform-issues#android)); [Qualcomm Hexagon HTP opt-in on arm64](../guides/android-npu#qualcomm-hexagon-htp-for-gguf-android-arm64) (experimental, device and teardown evidence in the guide) | CPU, GPU ([Qwen3.5 0.8B int8 refused on Pixel 9 Pro](./known-platform-issues#android)), [NPU on arm64 with placement ABI 1](../guides/android-npu) | Not set by llamadart | Qwen3-ASR (GGUF); LiteRT-LM ASR | Qwen3-TTS; LFM3-Audio, Soprano, Chatterbox, Pocket TTS, Kokoro, VoxCPM2 | Untested | arm64 CPU; validated on Pixel 9 Pro, Galaxy S24 and A53 | Supported |
| iOS (arm64, arm64 simulator, x86_64 simulator) | CPU, Metal; on a simulator the GPU cannot run llama.cpp's Metal kernels, so it uses the CPU and `ComputeDevice.gpu` throws ([#950](https://github.com/leehack/llamadart/issues/950)) | CPU, GPU; none on the x86_64 simulator | iOS 16.4 deployment target; LiteRT-LM tested on physical devices on iOS 18.3.2, 26.5.2 and 27.2 | Qwen3-ASR (GGUF); LiteRT-LM ASR | Qwen3-TTS; LFM3-Audio, Soprano, Chatterbox, Pocket TTS | Untested | Metal, iOS 16.4; validated on iPhone 16 Pro and SE 3; `vaeDirectConvolution: true` throws on Metal ([#1044](https://github.com/leehack/llamadart/issues/1044)) | Supported |
| macOS (arm64, x86_64) | CPU, Metal; on x86_64, Rosetta included, `auto` uses the CPU because Metal returns garbled output on Intel Macs with AMD GPUs ([#1597](https://github.com/leehack/llamadart/issues/1597)) | arm64: CPU, GPU; x86_64: none ([litert-lm-native#72](https://github.com/leehack/litert-lm-native/issues/72)) | macOS 14.0 (Flutter) | Qwen3-ASR (GGUF); LiteRT-LM ASR | Qwen3-TTS; LFM3-Audio, Soprano, Chatterbox, Pocket TTS, Kokoro, VoxCPM2 | Validated on Metal and CPU | Metal, macOS 13.3; validated on arm64 | Supported |
| Linux (arm64, x64) | CPU, Vulkan; BLAS opt-in; x64: CUDA, HIP opt-in; [experimental OpenVINO NPU opt-in](../guides/backend-selection#openvino-npu-on-linux-x64), Intel hardware qualification pending [#2554](https://github.com/leehack/llamadart/issues/2554) | arm64: CPU; x64: CPU, explicit GPU | Not set by llamadart | Qwen3-ASR (GGUF); LiteRT-LM ASR | Qwen3-TTS; LFM3-Audio, Soprano, Chatterbox, Pocket TTS, Kokoro, VoxCPM2 | Untested | CPU or Vulkan; x64 needs AVX2; validated on x64 (CPU, NVIDIA L4) | Supported |
| Windows (arm64, x64) | CPU, Vulkan; BLAS opt-in; x64: CUDA opt-in, bundled or [downloaded after install](./native-build-hooks#download-cuda-after-install-windows-x64) | x64: CPU, explicit GPU (Qwen3-0.6B and Gemma 4 E2B run on an NVIDIA L4 over Direct3D 12, GRID 596.86, runtime `v0.19.1-5`; [details](./known-platform-issues#linux-and-windows)); arm64: none | Not set by llamadart | Qwen3-ASR (GGUF); LiteRT-LM ASR on x64 | Qwen3-TTS; LFM3-Audio, Soprano, Chatterbox, Pocket TTS, Kokoro, VoxCPM2 | Untested | x64 CPU or Vulkan, needs AVX2; validated on Windows Server 2022 (CPU, NVIDIA L4) | Supported |
| Web | WebGPU, WebAssembly CPU | CPU, GPU through `@litert-lm/core` | Chrome 128, Firefox 129, Safari 17.4 (llama.cpp measured on Safari 27, Firefox 160 (CPU), Firefox 162.0.1 (partial WebGPU offload, Apple M4 Max) and Linux NVIDIA Chrome 157: [known issues](./known-platform-issues#vulkan-and-the-web); threaded GGUF uses `require-corp` isolation; LiteRT-LM GPU text, history and chat app checked in Safari 27 on Apple silicon with `@litert-lm/core@0.19.0`; CPU [differs](./known-platform-issues#vulkan-and-the-web), [#1802](https://github.com/leehack/llamadart/issues/1802)) | Qwen3-ASR, WAV, MP3 or FLAC bytes | Qwen3-TTS, memory64 | Checked in headless Chromium on macOS | WebGPU worker with `--image` assets and cross-origin isolation; SDXS and SD-Turbo (TAESD and full VAE) in Apple-silicon Chromium; [limits](../guides/image-generation#web) ([#969](https://github.com/leehack/llamadart/issues/969)) | Experimental |

Studio on Android arm64 recommends the pinned Gemma 4 E2B Model Hub bundle
after verifying the Tensor G6 vendor kit and LiteRT-LM placement ABI 1.
MT6989 uses a checksum-verified local import with the appropriate runtime
feature. The Qualcomm Hexagon probe verifies both extracted host libraries before
loading `libggml-hexagon.so` from beside `libllamadart.so`.
After a successful probe, Studio enables GGUF NPU selection and
recommends Qwen3 0.6B (Q4_0).
See the [Studio NPU guide](../guides/android-npu#studio-internals)
and [tested devices](#android-npu-tested-devices) for runtime and firmware
details.

On Windows, the llama.cpp, LiteRT-LM and opt-in `stable_diffusion` bundles
include the Visual C++ runtime DLLs they need. The build hook packages one
copy of each shared DLL, using the newest file version.

Streamed text-to-speech PCM (`TextToSpeechRequest.streamAudio`) is native only
and needs llamadart-native `v1.0.0-1`: Qwen3-TTS, LFM3-Audio and Pocket TTS
stream, VoxCPM2 streams from `v1.1.1-6`, Soprano, Chatterbox and Kokoro do not,
and Web refuses
([details](../guides/text-to-speech#streaming-audio)).

With the pinned bridge assets, Web speech-to-text and text-to-speech
cancellation is request-scoped, including queued STT generation and TTS startup
awaiting a capability probe.

Speech to text, text to speech and decision models are experimental. Image
generation is a Preview: its API is experimental and may change, and it needs
the opt-in `stable_diffusion` runtime. Native hosts can opt into the Linux
Vulkan loader preflight from `backend.dart` before runtime initialization. It
checks instance creation and a nonempty device list, including software devices;
it does not qualify GPU suitability or Linux image inference and is not run
automatically by `ImageGenerationEngine`. CPU-only builds need no preflight.
Studio runs this preflight before probing and loading its default Linux Vulkan
image runtime and disables Image Studio with the returned reason.
The table’s phone, Linux and Windows image-generation measurements predate v0.4.0.
[FLUX.2 klein 4B and Base 4B text-to-image](../maintainers/feature-validation#flux2-klein-text-to-image)
are qualified on macOS arm64 Metal with the Q4_0 transformers, Qwen3-4B Q4_K_M
encoder and 32-channel FLUX.2 VAE. The runs used 512×512 and the native
Euler and FLUX.2 schedule defaults. CPU, other GPU backends, mobile and 9B
remain unqualified for this recipe.
[FLUX.2 klein reference editing](../guides/image-generation-advanced#reference-image-editing)
is qualified with one to four references on the distilled 4B model and the
standard Safetensors VAE with v0.5.0-7 on macOS arm64 Metal. Native RGB
parity was measured at 512×512 with one and two references. Base 4B has
the same header layout. Only the distilled variant was measured for editing.
Linux and Windows x64 Vulkan admit the GPU recipe on v0.5.0-8 or later.
The 512×512 suite passed on NVIDIA L4 and RTX 2080, respectively.
[Chroma1-HD text-to-image](../maintainers/feature-validation#chroma1-hd-text-to-image)
is qualified on macOS arm64 Metal with the Q4_K_M transformer, T5-XXL
Q4_K_M encoder and FLUX.1 VAE. Other Chroma variants and quantizations,
CPU, other platforms and Web are unqualified.
[PixArt-Σ text-to-image](../maintainers/feature-validation#pixart-sigma-text-to-image)
is qualified on macOS arm64 Metal with the XL-2 1024-MS transformer, T5-XXL
Q4_K_M encoder and repository VAE. Other PixArt checkpoints, CPU, other
platforms and Web are unqualified.
[ERNIE-Image-Turbo text-to-image](../maintainers/feature-validation#ernie-image-turbo-text-to-image)
is qualified on macOS arm64 Metal with Turbo Q4_K_M, Ministral-3-3B Q4_K_M
and the FLUX.2 VAE. Both sizes also passed on Linux x64 NVIDIA L4 Vulkan
and Windows x64 RTX 2080 Vulkan. The 8 GB RTX 2080 needed nearly all
available VRAM. Base, CPU and Web are unqualified.
[Nucleus-Image text-to-image](../maintainers/feature-validation#nucleus-image-text-to-image)
is qualified on macOS arm64 CPU and Metal with the Q5_1 transformer, Qwen3-VL
text encoder and Qwen-Image full VAE. The CPU run used 512x512 at 8 steps.
The Metal run used 768x768 at 24 steps.
Qwen Image 2.1 Turbo Q8_0 text-to-image was measured with custom sigmas on
macOS arm64 Metal at 1024×1024, Linux x64 NVIDIA L4 (Vulkan) at 2048×2048,
and once on CPU at 512×512. Width and height must be multiples of 32.
[Pinned recipe and platform limits](https://github.com/leehack/llamadart/blob/main/doc/image_qwen_turbo.md).
[ControlNet](../guides/image-generation-advanced#controlnet) supports SD 1.x
on macOS CPU, and SDXL Base with one six-type Union and an explicit control
type on macOS arm64 Metal or CPU.
[IP-Adapter](../guides/image-generation-advanced#ip-adapter-image-prompts)
supports classic SD 1.5 and CLIP ViT-H/14 on macOS arm64 CPU or Metal with
stable-diffusion-native v0.5.0-7 or later. Linux x64 CPU and NVIDIA L4 Vulkan
and Windows x64 CPU and NVIDIA RTX 2080 (8 GB) Vulkan passed with v0.5.0-8.
AMD, Intel and integrated Vulkan GPUs are admitted and untested. CPU
generation is slow. SD 1.5 Plus requires stable-diffusion-native v0.5.0-9
or later. Plus passed on Apple M4 Max CPU and Metal, Linux x64 CPU and
NVIDIA L4 Vulkan (driver 580.196.11), and Windows x64 CPU and NVIDIA RTX
2080 (8 GB) Vulkan (driver 621.47) on `fa0a8c069`. Active exit during Plus
was checked on Mac only. Other hosts, backends and Web are refused.
[LoRA adapters](../guides/image-generation-advanced#lora-adapters) support
SD 1.x full-VAE checkpoints on macOS arm64 CPU or Metal and Linux and Windows
x64 CPU or Vulkan with the pinned stable-diffusion-native runtime. Windows
Vulkan qualification used NVIDIA L4. AMD and Intel GPUs are untested there.
Per-platform requirements, validated models, memory figures and the bounded
recipes for tiling, editing, hires fix, reference editing, seamless textures,
module placement, the conditioning cache, FP8 weights and local checkpoint sets are in
[Image generation](../guides/image-generation#support).
[Diffusion flash attention](../guides/image-generation-settings#vulkan-flash-attention)
defaults to on for Vulkan only when every candidate diffusion GPU is
identified as NVIDIA.
[Local Diffusers directories](../guides/image-generation-advanced#local-diffusers-directories)
admit SD 1.x, SD 2.x, SDXS 512-DS and SDXL Base text-to-image with
unsharded Safetensors weights, the native beta schedule and 49,408 rows per
CLIP token table. SD 2.x accepts epsilon or v-prediction. SDXL Base requires
stable-diffusion-native v0.5.0-3 or later. On v0.5.0-4 or later, each absent
canonical component can use its unsharded `.fp16.safetensors` file.

| Host | Backends | Real-model qualification |
| --- | --- | --- |
| macOS arm64 | CPU, Metal | Canonical layouts verified for the listed model families. |
| Linux x64 | CPU, Vulkan | Listed model families verified on an NVIDIA L4 host. |
| Windows x64 | CPU, Vulkan | Listed model families verified on an NVIDIA L4 host. |

[Image editing](../guides/image-generation-advanced#image-editing) supports
single SD 1.x and SD 2.x checkpoints with embedded full VAEs on macOS CPU and
Metal, and Windows x64 and Linux x64 CPU and Vulkan. SD 1.5 and SD-Turbo
were measured on macOS arm64, Windows x64 and Linux x64.
[Image sampling selectors](../guides/image-generation-settings#samplers-and-schedulers)
are admitted by the detected model family on native runtimes. AYS requires
stable-diffusion-native v0.5.0-1 or later. Web refuses the five new selectors
with `LlamaUnsupportedException`. SDXS, SD Turbo, and SD 1.5 matched the pinned
`sd-cli` on macOS arm64 CPU and Metal. SD Turbo refused AYS. Further model
and platform qualification is tracked in [#1232](https://github.com/leehack/llamadart/issues/1232).

[Custom sigma schedules](../guides/image-generation-settings#custom-sigma-schedules)
are available for native text-to-image on eligible model families. Check
`supportsCustomSigmas` after load. Web, SeFi-Image, PiD, MiniT2I, SenseNova
U1.5, MiniMax-H3-Image, and unknown families throw
`LlamaUnsupportedException`. SDXS, SD Turbo, and SD 1.5 matched the
pinned `sd-cli` on macOS arm64 CPU and Metal.

[Sampling previews](../guides/image-generation-advanced#sampling-previews)
require SD Turbo or SDXS on macOS arm64 CPU or Metal, or Linux x64 CPU or
Vulkan, and stable-diffusion-native v0.5.0-1 or later. SD Turbo can use a
separate four-channel TAESD decoder on macOS arm64 CPU or Metal. Loaded LoRA
adapters and other added components are outside the preview recipe. Previews
are best effort and off by default. Unsupported preview requests throw
`LlamaUnsupportedException`. On iOS, full-VAE Metal decoding requires graph
splitting, which stable-diffusion-native introduced in v0.3.0-4 and the pinned
runtime includes. The available device measurements used earlier runtimes to
decode SD-Turbo with its embedded full VAE at 512×512 on iPhone 16 Pro and
iPhone 17 Pro ([#1047](https://github.com/leehack/llamadart/issues/1047)).
External VAE/TAESD components, SDXL-size VAEs, larger resolutions and SDXS
through `sd_dart_new_sd_ctx` are not device-qualified, and a Metal
command-buffer failure surfaces as an error. A runtime without
the split refuses full-VAE Metal decoding; it then needs an intrinsic SDXS tiny
decoder and the intrinsic tiny-decoder v1 context policy, or
`ImageModelPlacement(vaeOnCpu: true)` or `ComputeDevice.cpu`. On iOS 26,
disposing an image model returns its memory at once with `v0.3.0-5`; earlier
runtimes could keep about 2 GB resident, so a later load failed the memory check
(fixed in runtime `v0.3.0-5`, measured on iPhone 17 Pro; iPhone 16 Pro retained memory above baseline,
[#2004](https://github.com/leehack/llamadart/issues/2004)).

GGUF Qwen3-ASR accepts WAV, MP3 and FLAC; real-model checks cover all three on
native macOS and in headless Chromium. Voxtral Mini and Granite Speech accept
complete encoded audio through their native llama.cpp adapters. Voxtral
Mini 3B 2507 Q4_K_M and Granite Speech 4.1 2B Q4_K_M transcribed the reference
WAV from both a file and bytes on macOS arm64 Metal. See the
[speech-to-text guide](../guides/speech-to-text#transcribe-a-file-with-voxtral-or-granite-speech)
for matching projectors and model files. The [Nemotron Omni custom adapter](../guides/speech-to-text#nemotron-3-nano-omni-with-parakeet)
passed its Metal pack on macOS arm64 with one 11-second English WAV from
file and bytes. CPU transcribed the same clip exactly, with inconsistent
pack cancellation checks. Opt-in windowed live PCM for Qwen3-ASR
(`Qwen3WindowedAsrAdapter`) is native-only, requires a verified `qwen3a`
projector via `SpeechToTextEngine.load`, and re-decodes 2/4/6 s uncommitted
prefixes in a bounded 8 s ring. The first window commits after 8 s of audio
plus inference, and later full windows need 6.05–8 s of new audio plus inference.
Quiet intervals with a nonempty decode may take a second inference pass,
including when `finish()` flushes remaining audio. Windows join with `\n`, and
`maxOutputTokens` applies per decode (`1024` in `startStream`). Continuous
speech or background noise can force an 8 s hard cut and split words.
Evidence so far covers only English on macOS arm64 CPU. Native llama.cpp
live PCM streaming
(`LlamaCppLiveAsrAdapter` on Voxtral Realtime and LFM3-Audio) is native-only
and requires `llamadart-native@v1.0.0-1`+; Web throws `LlamaUnsupportedException`
before model download. LiteRT-LM ASR is CPU-only streaming recognition. Decision models run on llama.cpp and WebGPU only; on LiteRT-LM
`DecisionEngine.load` and `attach` throw `LlamaUnsupportedException`. See
[Speech to text](../guides/speech-to-text#choose-an-approach),
[Text to speech](../guides/text-to-speech) and
[Decision models](../guides/decision-models). Decision tasks stop preflight or
discard an already-dispatched answer after the backend finishes; they do not
add native interruption or support on LiteRT-LM.

In the 2026-12-28 DDP fixture runs, Moonshine Tiny CPU ASR passed on a Pixel 9
Pro with Android 15 and an iPhone 16 Pro with iOS 18.3. Locked Qwen3-ASR GGUF
passed on Android CPU and iOS Metal. Qwen3-TTS passed on iOS Metal. The Android
CPU TTS run failed its 500 ms in-flight cancellation check at 2.27 s on
llamadart-native `v1.2.0-3`. Two reruns on `v1.2.0-5` passed, with
worst cancellations of 1.09 s and 0.57 s, against a CPU TTS bound since raised
to 1.5 s. All reports record `qualified: false`.
[Device results and limits](https://github.com/leehack/llamadart/blob/main/doc/cross_platform_validation.md#mobile-speech-validation-on-ddp-2026-12-28)

Native Android Vulkan Qwen3.5 supports the same features as other models with
the bundled runtime; on GPUs with a subgroup size below 32 other than 8 its
image encoder runs on the CPU. A llama.cpp runtime older than ggml `0.28.0`
(llamadart-native `v0.8.0`) restricts it to ordinary text on GPUs with a
subgroup size below 32 other than 8. See
[the exact predicate and evidence](./known-platform-issues#android).

## Compute device

`ModelParams.device` (`ComputeDevice`) applies to every runtime. `auto` keeps
each runtime's default; `cpu`, `gpu` and `npu` run there or throw
`LlamaUnsupportedException`, never on another device. See
[Choosing the device](../guides/backend-selection#choosing-the-device).

| Runtime | `auto` | `gpu` | `npu` |
| --- | --- | --- | --- |
| Native llama.cpp | Best GPU backend that loads, all layers; CPU without a GPU module or device, on Android and on an iOS simulator | Needs a GPU module and device; Vulkan for `auto` on Android (experimental); local GPU loads throw on an iOS simulator, whose GPU cannot run llama.cpp's Metal kernels. Explicit RPC offload on the simulator is untested. | Experimental opt-in Qualcomm Hexagon HTP (`HTP0`) on Android arm64 when bundled (`hexagon`), verified with `probeLlamaCppHexagon()` and `ModelParams.hexagonAssetsDir` (`hexagon-assets.json` + DSP skeletons). Linux x64 has experimental opt-in OpenVINO NPU with `probeLlamaCppOpenVino()` and optional `ModelParams.openVinoCacheDir`. Other platforms, including Windows, throw `LlamaUnsupportedException`. ([#2553](https://github.com/leehack/llamadart/issues/2553), [#2554](https://github.com/leehack/llamadart/issues/2554)) |
| WebGPU (llama.cpp) | WebGPU when available, else the WebAssembly CPU runtime | Needs a WebGPU adapter and GPU layers after load; no CPU retry | Throws |
| Native LiteRT-LM | GPU on Android, iOS and macOS; CPU on Linux and Windows; a GPU engine that fails to start retries on the CPU with a warning | GPU backend on Android, iOS, macOS arm64, Linux x64 (Vulkan) and Windows x64 (Direct3D 12); a delegate that fails to start throws on first use | Android arm64 with a compatible compiled bundle, one discoverable vendor dispatch library and placement ABI 1 from litert-lm-native `v0.20.0-1` or newer. Use `probeLiteRtLmNpuDispatch()` to check the installed runtime and dispatcher. [Tensor G6 with the compiled Gemma 4 E2B bundle](../guides/android-npu#device-evidence) is the qualified path. Read `generationLiteRtLmNpuPlacement(stream)` after generation for the turn snapshot. Custom runtimes without placement ABI 1 throw `LlamaUnsupportedException`. Optional resolved-settings ABI 1 from `v0.20.1-1` adds `hasResolvedSettingsAbi`, `resolvedSettings` and a `npuMetadataMissing` warning for bundles without NPU metadata. Placement-only runtimes leave `resolvedSettings` null. |
| LiteRT-LM Web | WebGPU, without a probe | Needs a WebGPU adapter | Throws |
| Image generation | First GPU reported, else CPU; CPU on macOS x86_64. On the web, WebGPU | Needs a GPU; Android and the CPU builds have none. On the web, WebGPU | Throws; on the web `ComputeDevice.cpu` throws too |
| LiteRT-LM ASR | CPU | Not selectable | Not selectable |

Native llama.cpp on Linux checks Vulkan loader/device availability before
initialization. `GpuBackend.auto` skips unavailable Vulkan and keeps the other
bundled backends eligible; an explicit `GpuBackend.vulkan` load throws
`LlamaUnsupportedException`. Opt-in Vulkan device enumeration skips its module
when unavailable. Passing this check does not qualify driver stability or
inference.

The WebGPU bridge ignores negative `mainGpu` values, including with
`splitMode: ModelSplitMode.none`; they do not select the CPU as they do in
native llama.cpp. Explicit `gpu` still requires WebGPU after load.

Android LiteRT-LM apps targeting API 31+ need an optional `libOpenCL.so`
manifest request on Android 12+; see [Android setup](../getting-started/installation#android-litert-lm-setup).
An accessible OpenCL library does not guarantee GPU initialization or correct
model output. WebGPU buffer limits remain device-dependent; an automatic CPU
retry is CPU execution and does not qualify a GPU path.
See [Pixel Tensor LiteRT-LM measurements](../guides/performance-tuning#litert-lm-on-pixel-tensor-devices)
for the CPU/GPU benchmark provenance and guidance on when to override Android
`auto` with `ComputeDevice.cpu`.

Under `auto`, `gpuLayers: 0` or a CPU or BLAS `preferredBackend` selects the
CPU on both llama.cpp and LiteRT-LM, and a GPU `preferredBackend` (Vulkan,
Metal, CUDA, OpenCL or HIP) selects the LiteRT-LM GPU backend. On Linux x64
and Windows x64, the LiteRT-LM GPU backend is not CUDA. On Linux x64 it needs
a hardware Vulkan driver: with only software Vulkan devices (llvmpipe,
lavapipe, SwiftShader) explicit `gpu` throws `LlamaUnsupportedException` and
a GPU hint under `auto` runs on the CPU. Windows arm64 has no LiteRT-LM
runtime. The deprecated `liteRtLmBackend` selector works until 1.0; an
unavailable choice there throws `LlamaModelException`.

`LlamaBackend()` rejects a LiteRT-LM model with `LlamaUnsupportedException`
before any download on macOS x86_64, Windows arm64 and the x86_64 iOS
simulator, which have no LiteRT-LM runtime, and for an explicit `device` the
platform's LiteRT-LM lacks, such as `gpu` on Linux arm64. The message names
the ABI. This applies when `ModelSource.format` or the file name says
`.litertlm`; a model known only from its file header is rejected when it
loads.

`await engine.checkLoad(model, params: params)` returns the same verdict as a
`LlamaLoadCheckReport` without downloading, reading a file or starting a
runtime: `unsupported` with the exception the load would throw, `deferred`
when only the file header can tell the format, `unknown` when the backend
cannot tell, as with `LlamaEngine(LiteRtLmBackend())`, and otherwise
`supported`, with the format, runtime and device the load would use. Like the
setup report, it is policy: native libraries, browser assets, `auto` device
selection, LoRA limits, download options and the file are checked by the load
([backend selection](../guides/backend-selection#check-a-load-before-it-runs)).

Dart-side chat-template rendering accepts Jinja `\xHH` string escapes on
native and web. Model architecture support depends on the pinned runtime; see
[chat templates](../guides/chat-template-and-parsing).

Experimental `GpuBackend.rpc` offloads to caller-registered ggml RPC devices
on native llama.cpp. Our tests covered only macOS arm64 and Linux arm64, with
CPU workers on the same machine as the client. A user ran it on Android with
one Metal worker ([Pixel 6 report](https://github.com/leehack/llamadart/issues/3310#issuecomment-8006369316)).
Windows, iOS (including the simulator) and other GPU workers are untested.
Android's default remains CPU. Web and LiteRT-LM refuse RPC.

### Android NPU: tested devices

See the [Android NPU guide](../guides/android-npu) for dispatcher setup and
placement evidence. **Observed** records what happened in our tests with the
exact model and firmware, carries no support guarantee, and may change with
firmware or model updates.

| Device / SoC | NPU generation or vendor | Dispatcher | Model bundle | Result | Evidence status |
| --- | --- | --- | --- | --- | --- |
| Pixel 11 Pro (Android 17; `CD1A.260714.001.A9`, `CD1A.261005.003`) | Google Tensor G6 (SouthBound 0.20.0 on `CD1A.261005.003`) | Google Maven Tensor 2.4.1 | `gemma-4-E2B-it_Google_Tensor_G6.litertlm` | Participated in DDP Studio and direct probe runs | Qualified on DDP |
| Pixel 10 and Pixel 10 Pro XL (Android 16; `CP1A.260505.005`) | Google Tensor G5 (SouthBound 0.14.0) | Google Maven Tensor 2.4.1 | `Gemma3-1B-IT_int8_aot_ekv4096_G5.litertlm` | Participated with the community build | Observed |
| Pixel 10 family (Android 16; `BD1A.250702.001`, `BD3A.251005.003`, `CP1A.260505.005`) | Google Tensor G5 (SouthBound 0.8.0, 0.9.0, 0.14.0, respectively) | Google Maven Tensor 2.4.1 | `Gemma3-1B-IT_q8_ekv1280_Google_Tensor_G5.litertlm` | App crashed in the firmware library, also reproduced with Google's LiteRT-LM SDK 0.20.0 | Observed |
| Pixel 10 Pro XL (Android 16; `CP1A.260505.005`) | Google Tensor G5 (SouthBound 0.14.0) | Google Maven Tensor 2.4.1 | `gemma-4-E2B-it_Google_Tensor_G5.litertlm` | Refused: model graph version 7 exceeds firmware limit 6 | Observed |
| Pixel 9 and Pixel 9 Pro Fold (Android 16; `CP1A.260505.005` and `CP1A.260305.018`, respectively) | Google Tensor G4 (SouthBound 0.14.0) | Google Maven Tensor 2.4.1 | `Gemma3-1B-IT_int4hadamard_aot_ekv4096_G4.litertlm` | Participated with the community build | Observed |
| Pixel 8 (Android 16; `BP4A.260205.001`) | Google Tensor G3 (SouthBound 0.11.0) | Google Maven Tensor 2.4.1 | `Gemma3-1B-IT_int4hadamard_aot_ekv4096_G3.litertlm` | Participated with the community build | Observed |
| Galaxy S24 / SM8650 (Android 14; `UP1A.231005.007/S921USQS3AXFC`) | Qualcomm Hexagon v75 | Google Maven Qualcomm 2.4.1 + QAIRT 2.52.0.261104 | `Gemma3-1B-IT_q4_ekv1280_sm8650.litertlm` | Participated | Observed |
| Galaxy Tab S9 / SM8550 (Android 14; `UP1A.231005.007/X710XXU5BYA1`) | Qualcomm Hexagon v73 | Google Maven Qualcomm 2.4.1 + QAIRT 2.52.0.261104 | `Gemma3-1B-IT_q4_ekv1280_sm8650.litertlm` | Refused the v75 model. Studio’s base-only APK set also refused explicit NPU and reported a missing dispatcher. | Observed |
| Galaxy Tab S10+ / MT6989 (Android 16; `BP2A.250605.031.A3/X820XXS7CZB5`) | MediaTek | Google Maven MediaTek 2.4.1 + firmware adapters | `Gemma3-1B-IT_q4_ekv1280_mt6989.litertlm` | Studio verified participation with the local MediaTek split. Two fresh-process prompts returned empty code fences. | Observed |

A CPU-compatible Gemma 3 1B bundle also answered a simple arithmetic prompt incorrectly, so wrong replies from these small bundles are not evidence of an NPU defect; reply quality was not qualified in these runs.

[MT6991 hardware qualification](https://github.com/leehack/llamadart/issues/2589)
remains open. The MediaTek Studio path targets MT6989.

Install-time Android NPU split delivery was tested with local `bundletool`.
Google Play delivery, Play device-group assignment and on-demand installs
remain unverified. See the [Android NPU guide](../guides/android-npu#deliver-the-vendor-runtime).

Tensor G3 and G4 are outside [Google's documented Tensor SDK support](https://developers.google.com/edge/litert/next/tensor-sdk#supported_socs).
The same community bundles were refused on Pixel 9 Pro (`BP1A.250505.005`)
and Pixel 8 Pro (`BP1A.250505.005.B1`) on Android 15. Those builds lacked
`libedgetpu_litert.so`. A guard against known-bad pairings is tracked in
[#2555](https://github.com/leehack/llamadart/issues/2555).

Inkling 1 and 2 have llama.cpp v1.1.1 template fixtures. See the
[model families guide](../getting-started/model-families).

[Image upscaling (Preview)](../guides/image-upscaling) supports ESRGAN and
PixelShuffle MoSR on macOS arm64 CPU and Metal (128-pixel maximum tile) and on
Windows x64 (80) and Linux x64 (96) CPU and Vulkan. ESRGAN requires the five
upscaler exports in stable-diffusion-native v0.5.0-2 or later. PixelShuffle
MoSR requires v0.5.0-5 or later. Vulkan qualification used NVIDIA L4. AMD and
Intel GPUs are untested for MoSR. Web, mobile, Linux arm64, macOS x64 and other
accelerators are unavailable.

## Features by runtime

| Feature | Native llama.cpp | WebGPU | Native LiteRT-LM | LiteRT-LM Web |
| --- | --- | --- | --- | --- |
| LFM3 d1, vLLM d3 and pplx-decider decision GGUFs | Experimental text decisions validated only on macOS arm64 CPU and Metal. Other native platforms are untested. [LFM3 d1 loading and limits](../guides/decision-models#load-an-lfm3-d1-gguf) and [vLLM d3 and pplx-decider loading and limits](../guides/decision-models#load-vllm-d3-and-pplx-decider-ggufs) | `LlamaUnsupportedException` | `LlamaUnsupportedException` | `LlamaUnsupportedException` |
| Clef-Flash decision GGUFs | Experimental joint text decisions validated on macOS arm64 Metal with llamadart-native v1.2.0-8 or later. [Loading and limits](../guides/decision-models#load-a-clef-flash-gguf) | `LlamaUnsupportedException` | `LlamaUnsupportedException` | `LlamaUnsupportedException` |
| Nemotron 3.5 Decision GGUFs | Experimental text decisions validated on macOS arm64 Metal with llamadart-native v1.2.0-8 or later. [Loading and limits](../guides/decision-models#load-a-nemotron-35-decision-gguf) | `LlamaUnsupportedException` | `LlamaUnsupportedException` | `LlamaUnsupportedException` |
| Decision tasks (cooperative) | Preflight stop or post-dispatch answer discard; no native interruption | Same, with decision-capable bridge assets | No | No |
| LFM2 Python tool argument types | Declared legacy ToolParam types; copied string backslashes preserved | Same Dart parser; inference requires LFM-capable assets | N/A: LFM GGUF format | N/A: LFM GGUF format |
| LFM2 auto Python-call grammar | Lazy schema enforcement with prompt penalties preserved; legacy ToolParam declarations | Text-only; requires v0.1.82+ loaded-core `lazyGrammar` and `penaltyPromptTokensWithGrammar` probes; otherwise typed unsupported | N/A: LFM GGUF format | N/A: LFM GGUF format |
| LFM2 reasoning tool markers | Stay in reasoning; no executable calls | Same Dart parser; inference requires LFM-capable assets | N/A: LFM GGUF format | N/A: LFM GGUF format |
| LFM3 text, vision and Omni chat | macOS arm64 CPU and Metal with llamadart-native v1.3.0. LFM3-1.7B, VL-2B and Omni-2B Q4_K_M passed XML tool calls and JSON-schema output. Matching Q8_0 projectors enabled VL-2B and Omni-2B OCR and Omni-2B English ASR. Linux, Windows, Android and iOS are unqualified. [Tested artifacts and cases](../maintainers/feature-validation#native-lfm3-chat). | Unqualified | N/A: GGUF | N/A: GGUF |
| Microsoft BitNet b1.58 2B4T text chat | TQ2_0 passed on macOS arm64 CPU and Metal with llamadart-native v1.3.0. Reconvert older 2B4T GGUFs with llama.cpp v1.3.0 or newer. [Conversion and test cases](../maintainers/feature-validation#native-bitnet-b158-2b4t-text-chat). | Unqualified | N/A: GGUF | N/A: GGUF |
| Apertus v1.5 text chat | 8B Q4_K_M passed on macOS arm64 CPU and Metal with native v1.2.0-2. Covers thinking, legacy tools and reduced output vocabulary. 70B is unqualified. [Tested artifact and cases](../maintainers/feature-validation#native-apertus-v15-text-chat). | Unqualified | N/A: GGUF | N/A: GGUF |
| Inkling 2 Mini text and still-image chat | AD-IQ1_S passed text and still-image OCR with the Q8_0 `inkling2v` projector on macOS arm64 CPU. This quant still reasons at effort zero. The tested OCR prompt can exceed 256 tokens on default CPU settings. It completed with `maxTokens: 512` or within 256 tokens with `FlashAttention.enabled`. Metal qualification is pending. [Tested artifacts and cases](../maintainers/feature-validation#native-inkling-2-mini-chat). | Unqualified | N/A: GGUF | N/A: GGUF |
| Explicit parallel tool flags | Supported Dart tool grammars honor the request independently of history probes | Same Dart routing; enforcement depends on the active grammar capability | Runtime-managed; no new constraint capability | Rejected: no parallel tool-call switch |
| Model-free setup report | Desktop publication policy; [Android and iOS in-app runtime setup](./diagnose-setup#mobile-setup-report) | [`collectLlamaWebSetupReport()`](./diagnose-setup#browser--webgpu-setup-report) reports browser prerequisites and llama.cpp bridge setup | Mobile core loading, ABI and policy with optional Android llama.cpp Vulkan and physical iOS llama.cpp and Stable Diffusion Metal device checks | Desktop device checks use `doctor --check --devices`. Web checks include static LiteRT-LM and image bridge setup. |
| Single-thread GGUF without cross-origin isolation | N/A | [Automatic](./webgpu-bridge#single-threaded-gguf-without-isolation) when shared memory is unavailable, with v0.1.93+ assets. An explicit opt-out requires the threaded core. One CPU thread, WebGPU offload where available, streamed model staging | N/A | N/A |
| JS-backed GGUF and projector staging | N/A | [Automatic](./webgpu-bridge#js-backed-model-and-projector-staging) on confirmed Chromium memory64 cores with v0.1.93+ assets and a positive `modelBytesHint` up to 4 GiB. On confirmed wasm32 single-thread cores, automatic above 960 MiB through 3.75 GiB with capable assets. Larger hints on that core fail before download. Supported WebKit cores also have a bridge default. Explicit `true` requires matching v0.1.92+ assets and explicit `false` disables staging. | N/A | N/A |
| Streamed GGUF load cancellation | N/A | [Cancellation token](./webgpu-bridge#cancel-a-streamed-gguf-load) or disposal aborts the transfer and staging. An opt-in WasmFS fetch stops at once with matching bridge and threaded core assets v0.1.99+. Bridge assets v0.1.101+ detect an older core at cancellation. | N/A | Unsupported |
| Pre-load check | `npu` outside Android arm64 or Linux x64, incompatible NPU options, and options llama.cpp ignores are rejected; native device and library checks run separately | Options the Web runtime ignores rejected; WebGPU and bridge assets unchecked | No runtime on macOS x86_64, Windows arm64 or the x86_64 iOS simulator, and explicit devices the ABI lacks (`gpu` on Linux arm64), and embeddings on Android x86_64, rejected; `LlamaEngine(LiteRtLmBackend())` reports `unknown` | Options the Web runtime ignores, `npu` and the embedding engine rejected; browser runtime unchecked |
| LoRA | `ModelParams.loras` at load and `setLoraSource` at runtime, stacked and scaled; aLoRA rejected | Same, with bridge assets whose `getLoraAdapterCapabilities()` reports support ([llama-web-bridge#142](https://github.com/leehack/llama-web-bridge/pull/142)); otherwise rejected | v0.18.1 through v0.20.1-1 reject text LoRA at load with `LlamaUnsupportedException`. [Native runtime issue #99](https://github.com/leehack/litert-lm-native/issues/99) | No |
| Control vectors | Yes, with `LlamaEngine.setControlVectors` at runtime from llamadart-native `v1.1.1-4`; each call replaces the active set | No: throws `LlamaUnsupportedException` | No: throws `LlamaUnsupportedException` | No: throws `LlamaUnsupportedException` |
| GPU device list and split (`gpuDevices`, `tensorSplit`) | Devices of one backend by `listGpuDevices` index, with proportions; validated on one Metal GPU and a Vulkan Tesla T4 (two-device paths with Mesa lavapipe as the second device); two-GPU hardware has no evidence ([#1528](https://github.com/leehack/llamadart/issues/1528)) and CUDA is not hardware-qualified | No | No | No |
| Row split (`ModelSplitMode.row`) | Needs llama.cpp split buffer types, which no bundled backend provides; a load on a bundled GPU backend whose module loads (Metal, CUDA, HIP, Vulkan, OpenCL), with `GpuBackend.blas` or `GpuBackend.cpu`, with `auto` on Android, the iOS simulator and macOS x86_64 or an explicit GPU backend on the iOS simulator (which run on the CPU), or that falls back to the CPU because the requested backend is missing or Vulkan is refused, throws `LlamaUnsupportedException` before the model loads, so use `ModelSplitMode.layer`; a bundled module that fails to load or finds no device loads row on the CPU instead ([#1576](https://github.com/leehack/llamadart/issues/1576)) | No | No | No |
| Renamed legacy Qwen3 thinking switch | N/A: GGUF metadata | N/A: GGUF metadata | `chatTemplate: liteRtLmQwen3ChatTemplate`; requires native template setter | Canonical override throws at load: no template setter in `@litert-lm/core@0.21.0` |
| LiteRT-LM Web thinking switch | N/A | N/A | N/A | `enableThinking: false` through the text-history factories with `@litert-lm/core@0.21.0` or later and a bundle template that honors the switch. Legacy chat and runtimes that ignore the option throw `LlamaUnsupportedException`. Omitted or true uses the bundle default. |
| LiteRT-LM bundle model-type routing | N/A: GGUF metadata | N/A: GGUF metadata | Reads `LlmMetadata.llm_model_type` (Qwen3 field 5, Gemma 4 field 8) to identify renamed bundles for thinking parsing and strict `responseFormat` admission. A declared Gemma 4 type overrides a Gemma 2, 3, or 3n filename match. A Gemma 4 filename match yields to another declared named family. | Filename matching only |
| Thinking budget | Text-only, without speculative decoding, when the native reasoning-budget export resolves | Text-only, with bridge assets whose `getCompletionCapabilities()` reports `thinkingBudget` ([llama-web-bridge#144](https://github.com/leehack/llama-web-bridge/pull/144)); otherwise rejected | Native chat, without speculative decoding, on bundles whose first response channel is a thinking channel (Gemma 4); bounds that channel only; `0` and `forcedMessage` rejected | Rejected because the runtime exposes no bundle thinking channel markers |
| Web model/projector browser cache and post-abort reload | N/A | Format-independent model and projector cache with assets `v0.1.89+`; reload after `LlamaModelUnloadedException` in direct mode; worker restores the model on demand | N/A | N/A |
| Caller-held browser GGUF files (`WebModelSource`) | Throws `LlamaUnsupportedException` | Blob, File and file handle with matching bridge assets v0.1.106+ and a positive core/worker probe. Ordered shards, projectors and drafts use a separate probe. Verified on Chromium CPU Wasm in direct and worker modes. | Throws `LlamaUnsupportedException` | Throws `LlamaUnsupportedException` |
| Template-derived thinking-budget end sequences | Thinking-capable Qwen3-Coder XML, K2 Horizon and Ling 3, text-only, with llamadart-native `v1.0.0-4` or newer | Same templates with assets `v0.1.87+` whose core reports `thinkingBudgetMultiEnd` | Bundle-owned single end | No |
| Strict `responseFormat` | Yes | Yes, without tools | macOS arm64 CPU/GPU, iOS arm64 CPU/GPU (simulator runs; Gemma 4 GPU fails engine creation), Android arm64 CPU/GPU (Galaxy S24 and Pixel 9 Pro runs with Qwen3 and Gemma 4; the GPU through OpenCL), Linux x64 CPU/GPU (NVIDIA L4 over Vulkan, driver 615.71; Qwen3 and Gemma 4), Windows x64 CPU/GPU (NVIDIA L4 over Direct3D 12, GRID driver 596.86; Qwen3 and Gemma 4), Linux arm64 CPU (its GPU is not qualified); every other host, GPU or NPU refused, admitted Qwen3 (canonical text template) or Gemma 4 (bundle template, including renamed bundles identified by model-type metadata) model; the schema subset both GBNF and LLGuidance enforce (nested objects, arrays, `$ref`, `anyOf`, anchored patterns, `uuid`/`date` formats, bounds); thinking with Gemma 4 only; no tools/media/speculation/caller stops | No |
| Large-vocabulary strict grammar shortlist | Native strict grammars can certify top-k, top-p and min-p candidates across vocabulary sizes (`top_k_p` in v1.1.0-5, legacy `top_k` in v1.1.0-3). The guarded exports enable the shortlist for triggered tool grammars and extend strict eligibility to min-p alone, top-k through 1023 and adaptive-p after eligible filters. Unavailable exports retain older routes. Greedy and seeded tokens are preserved. Physical Pixel A/B qualification remains open ([#2444](https://github.com/leehack/llamadart/issues/2444)). | No (full-vocabulary grammar) | N/A | N/A |
| Lazy grammar | Yes | Yes when the loaded bridge reports `lazyGrammar`; otherwise first-token `root` only | No GBNF grammar | No GBNF grammar |
| Presence penalty | Yes, finite from -100 to 100 | With bridge assets whose `getCompletionCapabilities()` reports `presencePenalty` ([llama-web-bridge#140](https://github.com/leehack/llama-web-bridge/pull/140)); otherwise rejects a non-zero value | Yes, without speculative decoding; counts only tokens of the current send | No: rejects a non-zero value |
| `frequencyPenalty`, `penaltyLastN`, `logitBias` | Yes. Draft-model samplers apply `logitBias` from llamadart-native `v1.1.1-1`, and every draft strategy stops before a banned token. Token bans with a grammar (including tools and `responseFormat`) or thinking budget throw `LlamaUnsupportedException`. | `logitBias` with bridge assets v0.1.104+ and a positive loaded-core probe. Token bans with a grammar or thinking budget and non-default `frequencyPenalty` or `penaltyLastN` throw `LlamaUnsupportedException`. | Non-default values throw `LlamaUnsupportedException`. | Non-default values throw `LlamaUnsupportedException`. |
| `typicalP`, `topNSigma`, `xtcProbability`/`xtcThreshold`, `dynatempRange`/`dynatempExponent`, `mirostat`/`mirostatTau`/`mirostatEta` | Yes. Mirostat replaces top-K, top-P, min-P and the final sampler and rejects `typicalP`, `topNSigma`, XTC and dynamic temperature. Dynamic temperature needs `temp` minus the range of at least 0.01 as a 32-bit float and throws `LlamaUnsupportedException` with a grammar, thinking budget, `ignoreEos`, model-suppressed tokens or a banned token. | Bridge assets v0.1.104+ with the matching loaded-core flags. Mirostat excludes the same sampling shapes. Dynamic temperature rejects grammar, thinking budget, `ignoreEos` and token bans. | Non-default values throw `LlamaUnsupportedException`. | Non-default values throw `LlamaUnsupportedException`. |
| `adaptiveTarget`, `adaptiveDecay` | Yes. Replaces the final seeded draw, requires positive `temp`, and is rejected with Mirostat. | Non-default values throw `LlamaUnsupportedException`. | Non-default values throw `LlamaUnsupportedException`. | Non-default values throw `LlamaUnsupportedException`. |
| Context shift | Opt in with `GenerationParams.contextShift`. Media, speculative decoding, infill and memory that llama.cpp cannot shift throw `LlamaUnsupportedException`. | A non-null value throws `LlamaUnsupportedException`. | A non-null value throws `LlamaUnsupportedException`. | A non-null value throws `LlamaUnsupportedException`. |
| Parallel generations (`maxParallelGenerations`) | Up to N generations share one context and decode batch, with `contextSize` split across the slots. Qualified on CPU, macOS Metal and Linux x64 Vulkan and CUDA (NVIDIA L4). A load with `ComputeDevice.npu` (OpenVINO or Hexagon) throws `LlamaUnsupportedException`, and state save/load, text-to-speech, live speech recognition and reranking throw it on a parallel context. | A load that sets it above 1 throws `LlamaUnsupportedException`. | A load that sets it above 1 throws `LlamaUnsupportedException`. | A load that sets it above 1 throws `LlamaUnsupportedException`. |
| `dryMultiplier`, `dryBase`, `dryAllowedLength`, `dryPenaltyLastN`, `drySequenceBreakers` | Yes. Runs after the penalties and before a grammar (including tools and `responseFormat`) or thinking budget, also with Mirostat. Settings whose penalty can overflow the candidates left by token bans, runtime suppression, a grammar or a thinking budget throw `LlamaArgumentException`. | Bridge assets v0.1.104+ whose loaded core reports `dry`. Settings that can overflow the remaining candidates with token bans, grammar or thinking budget throw `LlamaArgumentException`. | Non-default values throw `LlamaUnsupportedException`. | Non-default values throw `LlamaUnsupportedException`. |
| `topLogprobs` | Yes, from the raw distribution; speculative decoding throws `LlamaUnsupportedException` | Raw-distribution scores in direct and worker mode with bridge assets v0.1.112+ whose runtime reports support. Missing support and speculative decoding throw `LlamaUnsupportedException`. | Non-default values throw `LlamaUnsupportedException`. | Non-default values throw `LlamaUnsupportedException`. |
| Min-P | Yes | With bridge assets whose `getCompletionCapabilities()` reports `minP` ([llama-web-bridge#140](https://github.com/leehack/llama-web-bridge/pull/140)); otherwise rejects a non-zero value | No: rejects a non-zero value | No: rejects a non-zero value |
| `ignoreEos` | Yes. From llamadart-native `v1.1.1-1`, drafts stop before end-of-generation tokens. A non-empty grammar, including tool-call and `responseFormat` grammars, throws `LlamaUnsupportedException` | Bridge assets v0.1.97+ with the `ignoreEos` loaded-core flag, in direct and worker mode. A missing flag or non-empty grammar throws `LlamaUnsupportedException`. | No: rejects `true` | No: rejects `true` |
| Repetition `penalty` | Yes, finite from 0.001 to 100 | Yes | A value other than the default, at least `1.0`, without speculative decoding; counts only tokens of the current send | No: rejects a value other than the default |
| Speculative decoding | Draft model, MTP, n-gram and DSpark strategies; external drafts require `draftModel`, in-file MTP requires an MTP head and `loadMtp`; `draftMicroBatchSize` sizes the draft context; recurrent/hybrid models reject nonzero rollback capacity | Same, with bridge assets whose `getCompletionCapabilities()` reports the strategy ([llama-web-bridge#153](https://github.com/leehack/llama-web-bridge/pull/153)); DFlash2 drafts need assets v0.1.117+ and LiliCorr drafts are rejected; drafts can use URLs or a caller-held GGUF, n-gram cache paths are URLs, MTP uses the model's own layers, and `draftMicroBatchSize` is rejected; otherwise rejected | Runtime default or MTP, for bundles with a speculative drafter; `capabilities` reports the bundle's declaration | Runtime default or MTP on WebGPU with `@litert-lm/core` 0.20.0+, `loadMtp` and a passing drafter probe |
| MoE expert placement and cache | `cpuMoeLayers` keeps experts in host memory. `moeCacheBytes` was tested on Metal with OLMoE and on one CUDA GPU (RTX 2080 8 GiB on Windows). Multi-GPU is untested. On that CUDA host, a sufficiently large cache helped with roughly 600 MiB or more of VRAM free at peak. Small budgets slowed generation, and spilling into Windows shared GPU memory more than halved throughput. The cache throws `LlamaUnsupportedException` on Vulkan, other backends and tensor split. `cpuMoeLayers` alone runs there. [Runtime parameters](../configuration/runtime-parameters#modelparams-essentials) | No | No | No |
| GPU memory fit | Opt-in; Linux and Windows GPU loads, with `llamadart-native` v1.0.0 or later (`llama_dart_fit_params`); when no layer fits, `ComputeDevice.auto` loads on the CPU with no GPU devices; macOS, iOS and Android report it skipped (shared memory); a fit that fails, or `ComputeDevice.gpu` with no layer that fits, throws `LlamaGpuMemoryFitException`. Validated on an NVIDIA L4 on Linux over Vulkan and CUDA (Ministral 8B Q5_K_M, 32k context, about 5.4 GiB free: 14 of 34 layers fit, then load and decode; without the fit the same load fails with an error) and on Windows over Vulkan (`llamadart-native` v1.0.0-1 or later) and CUDA (`llamadart-native` v1.0.0-2 or later; counts other processes' VRAM, and refuses TCC or `GGML_CUDA_DEVICES` virtual devices where system-wide free memory cannot be read with `LlamaGpuMemoryFitException`); multi-GPU has no hardware evidence | No: `LlamaUnsupportedException` | No: `LlamaUnsupportedException` | No: `LlamaUnsupportedException` |
| Downloaded CUDA runtime (`cudaRuntimeDir`) | Windows x64 only: CUDA 12, installed by `LlamaCppCudaRuntimeStore` ([setup](./native-build-hooks#download-cuda-after-install-windows-x64) or [chat app controls](../examples/chat-app#cuda-runtime-on-windows-x64)); tried on one RTX 2080 (driver 621.47); other GPUs and older drivers untested ([#339](https://github.com/leehack/llamadart/issues/339)) | No: `LlamaUnsupportedException` | N/A: llama.cpp only | N/A: llama.cpp only |
| Remote RPC offload (`GpuBackend.rpc`, experimental) | Caller-built, version-matched ggml module and pre-registered worker devices. Tested on macOS arm64 and Linux arm64 with same-machine CPU workers, and by a user on Android with one Metal worker ([Pixel 6 report](https://github.com/leehack/llamadart/issues/3310#issuecomment-8006369316)). Windows, iOS and other GPU workers are untested. See [setup and failure modes](../guides/backend-selection#experimental-remote-rpc-offload). | No, `LlamaUnsupportedException` | No, `LlamaUnsupportedException` | No, `LlamaUnsupportedException` |
| Model load from a caller-owned file descriptor (`setModelFromFileDescriptor`) | Single-file GGUF on macOS, iOS, Android and Linux with `llamadart-native` v1.1.0-1 or later (`llama_dart_model_load_from_fd`); covered by tests with a generated model, not yet run against a Storage Access Framework provider or an iOS security scope. Windows, a runtime without the descriptor loader and `gpuMemoryFit` throw `LlamaUnsupportedException`; split GGUFs and a GGUF at an offset throw `LlamaModelException`; the Qwen3.5-0.8B Android CPU-projector workaround reads the GGUF `general.name`, `general.basename` and `general.size_label` | No: `LlamaUnsupportedException` | No: `LlamaUnsupportedException` | No: `LlamaUnsupportedException` |
| State persistence | Files and bytes | Files on volatile WASMFS, or bytes in app-owned storage (assets v0.1.15+) | No | No |
| State identity (`stateIdentity`) | `llamadart-native` `v0.7.0-3+` | `llama-web-bridge-assets` `v0.1.103+`. Names the Wasm core variant. A Web identity cannot match a native identity. | No | No |
| Embeddings | Yes; one-pass attention and MEAN/CLS inputs must fit the physical micro-batch | Yes; rejects rerankers and over-long one-pass input as native does | CPU, explicit embedding engine; macOS arm64, iOS arm64, Linux x64 and arm64, and Windows x64 qualified (Linux and Windows need litert-lm-native `v0.19.1-2` or later, older custom runtimes are refused); Android arm64 verified on a Galaxy S24 without SME and on arm64 emulators; Android x86_64 throws `LlamaUnsupportedException` at load | Unsupported on the unqualified `@litert-lm/core@0.21.0` (Web CPU and WebGPU missed native CPU parity on 0.20.0) |
| Reranking | Rank-pooled GGUF only, with a loaded-context probe, complete-pair limits and independent sequence batching | CPU Wasm with bridge assets v0.1.115+ and `gpuLayers: 0`. Qualified on Chromium with wasm32 and memory64, direct and worker. WebGPU execution is unsupported. | No | No |
| Text task helpers and Matryoshka | Opt-in EG2 text profile; CPU BF16 retrieval reference | Same Dart helpers on an available embedding engine; no new Web qualification | Same Dart helpers on an available CPU embedding engine; bundle requires independent retrieval qualification | Unsupported with the underlying embedding engine |
| Embedding pooling override | `mean`, `cls`, `last` or `none`. Reranking contexts reject it | No: rejects a non-null value | No: rejects a non-null value | No: rejects a non-null value |
| Image/audio embeddings (`embedContent`) | EmbeddingGemma-2 + compatible projector, native v0.7.0-1 floor; one complete micro-batch. Recorded S24 Vulkan and Pixel OpenCL refusals ([artifact-specific receipts](../maintainers/feature-validation#native-llamacpp-media-embeddings)) | API-version-1 modality probe + compatible projector; memory64 recommended ([Web evidence and limits](../maintainers/feature-validation#webgpu-media-embeddings)) | CPU only with compatible bundle processors ([native LiteRT-LM qualification](../maintainers/feature-validation#litert-lm-media-embeddings)); [EmbeddingGemma for Biomedicine](../guides/embeddings#embeddinggemma-for-biomedicine) verified on macOS arm64 CPU only | Unsupported (parity gate) ([LiteRT-LM Web limits](../maintainers/feature-validation#litert-lm-media-embeddings)) |
| RoPE scaling type and YaRN overrides | Yes, with the [YaRN extrapolation requirements](../configuration/runtime-parameters#modelparams-essentials) | No: rejects a non-null value | No: rejects a non-null value | No: rejects a non-null value |
| Exact token prompts | `generateFromTokens` on decoder-only GGUFs, including prefill-only with `maxTokens: 0`; speculative decoding throws `LlamaUnsupportedException` | `LlamaUnsupportedException` | `LlamaUnsupportedException` | `LlamaUnsupportedException` |
| FIM / infill completion | `generateInfill` on decoder-only FIM GGUFs (`fim_pre`/`fim_suf`/`fim_mid` and `eot`/`eos`), with optional `extraContext`, `LlamaInfillPattern` and `llama_sampler_init_infill`; speculative decoding, Mirostat, and `GenerationParams.grammar` throw `LlamaUnsupportedException` | `LlamaUnsupportedException` | `LlamaUnsupportedException` | `LlamaUnsupportedException` |
| Diffusion language model generation | `generateDiffusion` on a diffusion GGUF with a mask token and diffusion ABI 1 | `LlamaUnsupportedException` | `LlamaUnsupportedException` | `LlamaUnsupportedException` |
| Next-token scores | Yes | Yes | No | No |
| Token prompt scores | `scoreNextTokenFromTokens` on decoder-only GGUFs | `LlamaUnsupportedException` | `LlamaUnsupportedException` | `LlamaUnsupportedException` |
| Literal tokenization | `tokenize(parseSpecial: false)` | `LlamaUnsupportedException` | `LlamaUnsupportedException` | `LlamaUnsupportedException` |
| Generation-limit reporting | `length` for output or context limits | `length` with the bridge usage probe; cap cause unspecified | `length` for output or context limits | `withTextHistory()`: `length` for output or context limits, inferred from the runtime's token counts after a load probe; a reply ending exactly at `maxTokens` also reports `length`. Default constructors: no |
| Per-request usage | Final `create` chunk, `rawGenerationUsage(stream)`, and `TextGenerationCompletion.usage` | Same accessors for supported generation methods with the `supportsCompletionUsage` bridge probe | Same accessors with the usage ABI in `litert-lm-native` `v0.20.1`. Cached prompt count is unavailable. [Android arm64 CPU and OpenCL verified with `v0.21.0-3`](#litert-lm-android-per-request-usage). | No ([#725](https://github.com/leehack/llamadart/issues/725)) |
| Applied load configuration (`getLoadReport`) | Selected device, context, threads, and typed adjustments | Returns `null` | Provisional until initialization; CPU threads when applied, no batch threads, and NPU admission plus latest-turn placement | Returns `null` |
| LiteRT-LM NPU placement evidence | N/A | N/A | Android arm64 with placement ABI 1 and one extracted vendor dispatcher. The model-free dispatch probe checks those prerequisites and requires Android API 36 or later without `BP2A` builds for Google's Tensor dispatcher. Forced NPU streams after observed participation with turn-progress ABI 1 (`v0.20.0-2`). Older runtimes hold output until successful terminal verification. All completed turns require terminal placement evidence. | N/A |
| Operation observers | Yes; after a load, `runtime` is `llamaCpp` | Yes; after a load, `runtime` is `llamaCpp` | Yes; after a load, `runtime` is `liteRtLm` | Yes; after a load, `runtime` is `liteRtLm` |
| Multi-turn `ChatSession` | Yes | Yes | Yes | `LlamaBackend.withTextHistory()` or `LiteRtLmBackend.withTextHistory()` (existing defaults retain single-user-text): system/user/assistant text when the loaded runtime consumes `preface` and exposes `getHistory()` (`@litert-lm/core@0.21.0`), plus assistant tool calls and tool results when it also reads `preface.tools` (`supportsToolCalling`); final user or tool result message required; model/browser qualification is separate |
| Deterministic session template time | `TemplateTimeChatSession`, Dart-rendered templates | Same Dart template path | Dart-side rendering only; runtime-owned template clock unchanged | No: runtime-owned clock; explicit template time rejected |
| Tool calling | Yes | Yes | Yes, through the `LlamaEngine` parser. `v0.21.0-3`+ constrains `ToolChoice.required` after a successful model/tool probe (for example Gemma 4 E2B on CPU). `auto` stays unconstrained. Required turns with tools throw `LlamaUnsupportedException` when native constraints are unavailable. Parallel calls and turns ending in a system message are refused for `required` with tools | Manual only, with `withTextHistory()` when the loaded runtime reads `preface.tools`: calls come from the runtime's `tool_calls`, checked in Chrome with Qwen3 0.6B on WebAssembly CPU and Gemma 4 E2B on WebGPU; `ToolChoice.required` and tool-result `content` throw; default constructors report no tool calling |
| Incomplete tool diagnostics | LFM raw `partialToolCalls` at reported length limits | Same parser when the runtime reports a length limit | Same Dart parser at reported length limits | Unqualified: calls come from the runtime's `tool_calls` |
| Canonical JSON Schema tools | Supported subset and selected formats | Selected formats; lazy grammars require the `lazyGrammar` runtime probe | No | No |
| Deferred tools (`deferLoading`, `toolReferences`) | Chat templates that render them, such as LFM3; see [deferred tools](../guides/tool-calling#deferred-tools) | Same Dart template check | No: throws `LlamaUnsupportedException` | No: throws `LlamaUnsupportedException` |
| Automatic `sendWithTools` / `completeWithTools` loop | Yes | Requires reliable runtime finish reporting | Yes | `withTextHistory()` when the load's token-count probe passes (`@litert-lm/core@0.21.0`), checked in Chrome with Qwen3 0.6B on WebAssembly CPU and Gemma 4 E2B on WebGPU; otherwise throws before generation |
| Multimodal | Image and audio with a projector | Image and audio with a projector URL. On CPU, a projector load that overflows the Web worker stack (seen on iOS 18.3.2 WebKit) throws `LlamaUnsupportedException` with assets v0.1.102+. Use a compatible browser or a native build. | Image and audio files or bytes, when the bundle supports them | Opt-in encoded user [images](../guides/multimodal#litert-lm-webgpu-images) and [audio](../guides/multimodal#litert-lm-webgpu-audio) on WebGPU, checked in headed Chrome 159 on macOS arm64 with GPU Gemma 4 E2B |
| LFM3-Audio encoded WAV chat | macOS arm64 CPU reference | [LFM3-Audio-2B Q4_K_M and Q8_0 projector](../guides/multimodal#lfm3-audio-on-web) checked on Apple M4 Max in headless desktop Chrome 159. Direct and worker on wasm32 and memory64, CPU Wasm and WebGPU. | GGUF model | GGUF model |
| LiteRT-LM WebGPU image input | N/A | N/A | Native bundles select their encoders | `LiteRtLmModelParams.enableVision` with either text-history factory and `@litert-lm/core@0.21.0` or later. `maxNumImages` and `maxVisionTokensPerImage` tune the loaded encoder. |
| LiteRT-LM WebGPU audio input | N/A | N/A | Native bundles select their encoders | `LiteRtLmModelParams.enableAudio` with either text-history factory, `@litert-lm/core@0.21.0` or later, and a WebGPU audio encoder. WAV, MP3 and FLAC are supported, including mixed turns when vision is enabled. |
| Projector image-token budget | `imageMinTokens` and `imageMaxTokens` on projector loads, or budget fields on `LlamaModel`, for [dynamic GGUF vision projectors](../guides/multimodal#image-token-budgets) with llamadart-native v1.1.1-4+ | No: throws `LlamaUnsupportedException` | No: throws `LlamaUnsupportedException` | No: throws `LlamaUnsupportedException` |
| Video | [macOS, Linux and Windows](../guides/multimodal#desktop-video) with a vision projector, llamadart-native v1.2.0-3+ and FFmpeg on PATH | No. Send extracted frames with a vision projector | No. Send extracted frames in chat with a vision-capable bundle | No. Use the WebGPU bridge with a vision projector for extracted frames |
| Tool-result media | Images with a vision projector and a Hermes-style, Qwen3.5/Qwen3-Coder XML or Gemma 4 template. On macOS CPU and Metal, `Qwen3-VL-2B-Instruct Q8_0` with its Q8_0 projector passed `M01.tool_result_image`. With F16 projectors and embedded XML templates, `Qwen3.5-0.8B Q4_K_M` passed seeded history and `Qwen3.5-2B Q4_K_M` passed the handler loop, both with thinking on and off. Qwen3-Coder rendering is covered by upstream prompt fixtures. `Gemma 4 E2B IT Q4_K_S` with its Q8_0 projector passed history and handler loops on macOS CPU and Metal in both thinking modes. Audio with an audio projector passed seeded history and handler loops on `Gemma 4 E2B IT Q4_K_S` with its Q8_0 projector on macOS CPU and Metal, thinking on and off. Audio in Hermes, Qwen XML and the older interleaved Gemma 4 31B template has prompt-parity evidence. | Images as bytes only, with a vision projector and bridge assets v0.1.75+ reporting `lazyGrammar`. Uses the standard Web media limits. The bridge accepts Hermes-style, Qwen XML and Gemma 4 templates when these checks pass. Only Qwen3-VL Q8_0 with a Hermes-style template has real-model Web qualification. It passed in Chrome 158 on CPU Wasm and WebGPU in direct and worker runtimes, with memory64 and with JS-backed staging on wasm32. Qwen XML and Gemma 4 are unqualified on Web. Audio is unsupported. | No | No |
| llama.cpp Hexagon NPU (Android arm64, opt-in) | Experimental `HTP0` sidecar from `llamadart-native v1.3.0`. Probe with `probeLlamaCppHexagon()` before requesting `ComputeDevice.npu`. Qwen3-0.6B Q4_0 matched CPU output on Galaxy S24 (SM8650/v75, API 34) with `v1.2.0`. The S25 Ultra (SM8750/v79, API 35) ran with `v1.1.0-6`. [Forced process exit can produce fatal signals](../guides/android-npu#qualcomm-hexagon-htp-for-gguf-android-arm64). | No | N/A | N/A |
| llama.cpp OpenVINO NPU (Linux x64, opt-in) | Experimental Intel NPU with `openvino` bundled and `ComputeDevice.npu`. The model-free `probeLlamaCppOpenVino()` reports typed prerequisites. Intel hardware and Windows qualification are pending ([#2554](https://github.com/leehack/llamadart/issues/2554)). | No | N/A | N/A |

A custom backend with a loaded projector can report video through
[`BackendVideoRuntimeSupport`](../guides/multimodal#custom-backend-video).

When XTC, dynamic temperature or Mirostat is disabled, unsupported runtimes
name any non-default tuning fields to reset in the exception.

Native llama.cpp supports embeddings on diffusion language models (LLaDA,
LLaDA-MoE, Dream and RND1). Check `supportsDiffusionGeneration` for
[`generateDiffusion`](../guides/generation-and-streaming#diffusion-language-models)
on the loaded model. Autoregressive generation, next-token scoring, exact
token prompts and infill are unavailable on these models. WebGPU bridge assets
v0.1.117+ refuse these autoregressive requests. Older bridge assets cannot
identify diffusion models.

On macOS arm64 with the bundled v1.2.0-6 runtime, LLaDA-MoE Q2_K matched the
upstream diffusion CLI on CPU and Metal and passed cancellation and process
exit checks. Dream Q4_K_M matched upstream in one short Metal run.

Tool-result media are `LlamaToolResultContent.content` parts;
`LlamaEngineCapabilities.toolResultMedia` reports the supported modalities.
Video, URL-only images, Web audio and unsupported formats throw
`LlamaUnsupportedException`, as do tool-role image/audio parts and media
alongside `LlamaToolResultContent` under any role
([tool-result media](../guides/tool-calling#tool-result-media)).

LiteRT-LM Web `generate(prompt)` wraps the prompt in one user turn of the bundle's chat template (native LiteRT-LM and the other backends send it unchanged). `@litert-lm/core@0.21.0` cannot replace that template, and its `Session` API decodes a whole reply per call, with no streaming or stop cause. `create()` and `ChatSession` are unaffected ([#1863](https://github.com/leehack/llamadart/issues/1863)).

LiteRT-LM Web MTP needs a drafter-bearing bundle. The standard Gemma 4 E2B
bundle includes one. Its Artisan `-gpu.litertlm` and `-web.litertlm` variants
do not. A positive speculative round during load admits both strategies;
each generation opts in separately. Speculative output can differ from plain
output. See [LiteRT-LM Web MTP](../guides/performance-tuning#litert-lm-web-mtp).

Web state paths point
into the bridge's WASMFS virtual filesystem; to keep state across reloads,
export and import it in app code. The pinned bridge assets report the WebGPU LoRA, thinking-budget,
presence-penalty, Min-P and speculative decoding capabilities; older assets
report none of them ([Older bridge assets](./webgpu-bridge#older-bridge-assets)).
After a load, `LlamaEngine.runtime` names the runtime and
`LlamaEngine.capabilities` reports the rows of this table for the loaded model:
media input, embeddings, next-token scores, multi-turn chat, tools, structured
output and grammars, sampling controls and speculative decoding. Guides:
[LoRA adapters](../guides/lora-adapters),
[Tool calling](../guides/tool-calling#tool-choice-semantics),
[Performance tuning](../guides/performance-tuning),
[Multimodal](../guides/multimodal),
[Embeddings](../guides/embeddings),
[Observing operations](../guides/generation-and-streaming#observing-operations).

## LiteRT-LM Android per-request usage

Gemma 4 E2B `.litertlm` passed with the published `litert-lm-native`
`v0.21.0-3` Android arm64 runtime on CPU and hardware OpenCL. Each backend
reported 23, 43 and 60 prompt tokens with zero, one and two history pairs, one
visible completion token on natural stop, and 128 visible completion tokens
at `maxTokens: 128`. Cancellation before dispatch emitted one empty terminal
chunk with no usage or native performance counters. Cancellation after first
text reported 25 prompt tokens, 4 sampled completion tokens, 1 visible token
and positive time to first text. Both resets returned to 23 prompt tokens
and one completion token.
[Google Device Run receipt](https://console.cloud.google.com/storage/browser/llamadart-cuda-qa-20260916-devicerun/automation/sessions/session-89faade6-d425-43f4-877f-7d70af3b67cc/).

| Device | CPU | OpenCL accelerator in native log |
| --- | --- | --- |
| Pixel 9 Pro (`caiman-35`) | Pass | Mali-G715 r0p0 |
| Galaxy S24 (`e1q-36`) | Pass | Adreno 750 |
| Pixel 11 Pro (`grizzly-37`) | Pass | PowerVR C-Series CXTP-48-1536 |

## Known limitations

Device, OS and driver limits on iOS, macOS, Android, Linux, Windows and the
web are on [Known platform issues](./known-platform-issues).

On macOS arm64 with `llamadart-native@v1.1.1-5`, LFM2.5 1.2B Instruct
Q4_K_M runs target-only on CPU and Metal. DSpark with the 5-layer Q8_0 draft
fails when the target must roll back a rejected draft.
[LFM2.5 DSpark validation](../maintainers/feature-validation#lfm25-dspark).

LiteRT-LM `v0.19.1-7` passed Qwen3-0.6B hello and arithmetic on CPU and
OpenCL on Galaxy S24 (SC-51E, API 36). The corrected model stayed on GPU
across both automatic-selection lifetimes.
[Device qualification record](https://github.com/leehack/llamadart/blob/main/doc/cross_platform_validation.md#galaxy-s24-litert-lm-cpu-and-opencl-requalification).

## Pinned runtimes

| Runtime | Pinned release |
| --- | --- |
| llama.cpp native | `leehack/llamadart-native@v1.3.0` |
| LiteRT-LM native | `leehack/litert-lm-native@v0.21.0-5` |
| stable-diffusion.cpp native (opt-in, Preview) | `leehack/stable-diffusion-native@v0.5.0-9`, for [image generation](../guides/image-generation) and [upscaling](../guides/image-upscaling); see [Opt-in stable_diffusion runtime](./native-build-hooks#opt-in-stable_diffusion-runtime-experimental). Flutter iOS/macOS apps link its XCFramework through `llamadart_stable_diffusion_flutter`. Precompiled Metal shaders speed up the first image-model load in each app launch on macOS 14+ and iOS 17+. |
| WebGPU bridge assets | `leehack/llama-web-bridge-assets`; see [Pinned bridge assets](./webgpu-bridge#pinned-bridge-assets) |

The native llama.cpp bindings require the exact v1.3.0 upstream commit.
Recreate state saved by any earlier release when upgrading to native v1.3.0
or Web bridge assets v0.1.118. A compatible old raw session still loads
without an error on either runtime. Compare the saved identity with
`stateIdentity()` before restoring it. See [model lifecycle](../guides/model-lifecycle).

Web bridge assets `v0.1.90+` support repeated fetch-backed GGUF loads on a
threaded Wasm core. Fetch-backed loading is opt-in and requires a model origin
that serves valid HTTP byte ranges. The single-thread core cannot use this path.

SD `v0.3.0-6` passed four full-VAE load/dispose cycles and eight decodes per device on iPhone 16 Pro (iOS 18.3.2) and iPhone 17 Pro (iOS 26.5.1), tested at `6b191b28`. Small nonzero residual memory remains; this single session is not proof of zero leaks (#2004).

The native-assets hook currently pins `llamadart-native` tag
`v1.3.0` and
`litert-lm-native` tag `v0.21.0-5` (`lib/src/hook/native_release_pins.dart`).
The Windows llama.cpp bundles select the newest Visual C++ runtime per
architecture. Use the matching Apple llama.cpp companion to link the `v1.3.0`
XCFramework.

The direct native client, service probes and speech worker share ABI-aware
discovery. Public selection admits legacy runtimes and C API 1.0.x, 1.1.x
and 1.2.x. Unknown versions are refused before engine calls. The pin is
published native v0.21.0-5 (owner `18c61be7` / upstream `a38b9962`) with C API 1.2.0.
The v0.21.0-5 bundles omit the removed Gemma FST provider and export tool-call
constraint probe ABI 1. Android arm64 and x64 are built for API 28.
The v0.21.0-2 rebuild passed the full Qwen3-0.6B CPU chat profile on an
Android 10 (API 29) arm64 emulator.
[Android 10 verification](https://github.com/leehack/llamadart/issues/2874#issuecomment-7881490477).
On Pixel 9 Pro (Mali-G715), the exact Qwen3.5 0.8B int8 LiteRT-LM artifact
throws `LlamaUnsupportedException` on first use with `ComputeDevice.gpu`.
`ComputeDevice.auto` retries on the CPU. [#2946](https://github.com/leehack/llamadart/issues/2946),
[upstream report](https://github.com/google-ai-edge/LiteRT-LM/issues/4178#issuecomment-7498182879).
The selected loader requires macOS 14+
before loading any core or companion library, including legacy libraries and
custom paths. The Web default is `@litert-lm/core@0.21.0`. Backend IDs
are read from the loaded module so apps can also preload 0.19.0.
[Manual preload setup](../guides/model-lifecycle) explains
how to expose the enum for CPU loads.
The Flutter companion's iOS 16.4 floor remains separate.
Apps can override the llama.cpp release with `llamadart_native_tag`; accepted
tag forms, keys, backend modules and local bundles:
[Native runtime configuration](./native-build-hooks#override-the-llamacpp-release).

Apps load the bridge assets themselves; see
[Add the bridge to your app](./webgpu-bridge#add-the-bridge-to-your-app).
Linux system libraries: [Linux prerequisites](./linux-prerequisites).

## Experimental Studio Coding storage

Studio on iOS/Android offers **Create local workspace** in persistent app storage,
with nested browse/read/write/edit tools and per-file Copy. **Open local workspace**
in Coding setup reopens earlier folders. The last selected workspace is restored
on restart, including after app storage moves during an update; app data
removal removes local files. Physical
mobile workflow qualification remains open. External provider URI/security-scoped
grants are unsupported. Local shell and process MCP remain desktop-only; Web has
no local workspace filesystem. See the
[Studio README](https://github.com/leehack/llamadart/tree/main/packages/llamadart_studio)
for setup and qualification limits.
