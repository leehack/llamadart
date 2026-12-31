---
title: Recent releases
description: Release notes for the current and previous llamadart minor, with a link to the full changelog for older releases.
---

This page keeps the current and previous minor
releases. Notes for every older release are in
[`CHANGELOG.md`](https://github.com/leehack/llamadart/blob/main/CHANGELOG.md).

For upgrade planning, combine this page with the
[Upgrade Checklist](../migration/upgrade-checklist). For breaking changes,
validate against the exact release tag notes.

## 0.39.0

- **Migration:** Re-evaluate prompts and recreate saved native llama.cpp state when upgrading the bundled runtime to `v1.2.0-7`. The saved build identity no longer matches.
- **Breaking for image capability implementations:** Add `supportsIpAdapter` and `supportedReferenceEditingRecipes`. Update exhaustive switches for `ImageModelRole.ipAdapter`, `ImageModelRole.clipVision` and `ImageReferenceEditingRecipe.flux2Klein`.
- **Breaking for download manager implementations:** Add `prepareDownloadedFile` and `commitDownloadedFile` to implementations of `DefaultModelDownloadManager`.
- **Breaking for engine implementations:** Add `generateDiffusion` to implementations of `LlamaEngine` and `supportsDiffusionGeneration` to implementations of `LlamaEngineCapabilities`. Return false when diffusion generation is unavailable.
- **Breaking for model parameter implementations and overrides:** Implement the `cudaRuntimeDir` getter and accept `String? cudaRuntimeDir` and `bool clearCudaRuntimeDir = false` in `copyWith` on `ModelParams`, `LlamaCppModelParams` and `LiteRtLmModelParams`.
- **Breaking:** Remove assignments to `LlamaWebSetupReport.runtimes`. It now exposes a read-only getter. Copy the list before editing it.
- Default desktop LiteRT-LM load failures now raise `LlamaBackendInitializationException` with the cause and a fix, including from media and generation capability queries and automatic tool loops. The deprecated speech capability query reports the advice in its unsupported result.
- With v0.1.117 assets, Web lazy-grammar triggers over 4096 UTF-8 bytes throw `LlamaArgumentException`, although some worked before (direct mode, and worker mode just above the limit); built-in chat handlers are unaffected.
- LiliCorr draft refusals on Web now throw `LlamaUnsupportedException` instead of `LlamaModelException`, on older assets too.
- With v0.1.117 assets, Web refuses DFlash and DSpark drafts without a usable mask token when they load; before, completions with them aborted, except DSpark at `draftTokenMax: 1`.
- Stream diffusion text generation on native llama.cpp with models including LLaDA, LLaDA-MoE and Dream. Custom backends can opt in with `BackendDiffusionGeneration`. Web rejects diffusion-model generation and next-token scoring with `LlamaUnsupportedException`.
- Added DFlash2 draft speculative decoding on Web under `SpeculativeDecodingStrategy.draftDflash`; it was slower than no drafting on CPU and WebGPU in our tests.
- Speed up eligible native llama.cpp structured output and lazy tool calls with v1.2.0-6 grammar sampling, preserving seeded tokens and older-runtime fallback.
- Native llama.cpp speech synthesis can cancel sooner during CPU prompt decoding, audio decoding and Qwen3-TTS reference encoding on runtimes that support cancellation.
- Ship llama.cpp native `v1.2.0-7` with matching Apple SwiftPM and Windows CUDA 12 artifacts. It includes the Linux NVIDIA Vulkan shutdown crash fix. An embedding host must shut the Dart VM down before calling C `exit()`.
- Report Vulkan GPU loss as `LlamaGpuDeviceLostException` in native llama.cpp and Stable Diffusion. CPU recovery remains available. Stable Diffusion `v0.5.0-8` bounds Vulkan attention submissions to reduce Windows watchdog resets and validates upscaler headers more safely.
- Fail generation with an error for unsupported active LoRA or ControlNet weight types instead of terminating the process.
- Default diffusion flash attention to on when Vulkan can select only NVIDIA GPUs, including devices named Tesla, Quadro, GeForce, GRID or TITAN. Fixed-seed images can change. See the [NVIDIA Vulkan measurements](https://llamadart.leehack.com/docs/next/guides/image-generation-settings#vulkan-flash-attention) for speed and VRAM. Set `ImageModelParams(flashAttention: false)` to use the previous attention path.
- Enable Preview PixelShuffle MoSR image upscaling on Linux and Windows x64 with CPU or Vulkan.
- Enable SD 1.x image LoRA on Windows x64 with CPU or Vulkan.
- Guide SD 1.5 generation with an IP-Adapter reference image on macOS arm64 CPU and Metal. Edit FLUX.2 klein 4B images with one to four references on macOS arm64 Metal.
- Qualify text-to-image on macOS arm64 Metal for FLUX.2 klein 4B Base and distilled, Chroma1-HD Q4_K_M, PixArt-Σ XL-2 1024-MS, ERNIE-Image-Turbo Q4_K_M and Qwen Image 2.1 Turbo Q8_0 with custom sigmas.
- Reject image dimensions that are not multiples of 16 for FLUX.2 klein, PixArt and ERNIE-Image, or multiples of 32 for Qwen Image 2.1.
- Refuse header-proven incompatible image text encoders before native load in FLUX.2 dev and klein, Chroma, PixArt, SeFi-Image, Z-Image, Qwen-Image, Qwen Image 2.1, Nucleus-Image and ERNIE-Image. Refuse verified decoder mismatches for FLUX.2, ERNIE-Image and Qwen Image 2.1.
- On Windows x64, install CUDA after app installation with `LlamaCppCudaRuntimeStore` and select it with `ModelParams.cudaRuntimeDir`. The installer checks eligibility, cache path length and free space before downloading. The chat example can install and remove it.
- On Windows, choosing Vulkan or CPU now works when the app folder has non-ASCII characters.
- Prevent concurrent builds sharing a package cache from corrupting native runtime downloads or extractions.
- Show a cause, a fix and usually a doctor code for desktop llama.cpp load failures. The opt-in setup probe also reports Metal devices on physical iOS hardware.
- Validate whole-file speech-to-text with Nemotron 3 Nano Omni's Parakeet audio encoder on macOS arm64 Metal and document the Parakeet and MiMo-Audio projectors.
- Verify and stage completed model downloads outside cache locks. Verify pinned cache hits under a read lease when available, report unreadable leases as model errors, and handle concurrent removal during import.
- Aligned default WebGPU bridge assets to `v0.1.117`.

Runtime baseline: native llama.cpp `v1.2.0-7` and Web use upstream `v1.2.0@7b923e60af99239b876f33c192b736623ab573cf`; native LiteRT-LM uses `v0.21.0-4` and stable-diffusion uses `v0.5.0-8`. Web LiteRT-LM uses `@litert-lm/core@0.21.0`. Manifest SHA-256: `4f69c03b333993f2c990ae40d7b2760f6dc079156b26e1db5b4b2c8b64d2a81a`.

## 0.38.0

- **Breaking:** Handle a nullable `ImageUpscalerParams.tileSize`. Null selects the host limit reported in `ImageUpscalerCapabilities.maxTileSize` after load.
- **Breaking for interface implementations:** Add `supportedControlNetTypes` to implementations of `ImageGenerationCapabilities`. Return an empty set when SDXL ControlNet Union is unavailable.
- **Breaking for interface implementations:** Add `removePartialDownload` to implementations of `DefaultModelDownloadManager`. The built-in manager can remove owned partial files and keeps resumable partials during stale-metadata pruning.
- **Behavior change:** Correct discrete schedule indexing and single-file SDXL OpenCLIP projection. Fixed-seed images can change. Reconvert affected older SDXL GGUFs from the original checkpoint.
- Catch `LlamaImageOutOfMemoryException` when native image generation or upscaling reports an explicit allocation failure. It extends `LlamaInferenceException` and the model stays loaded.
- Use one six-type SDXL ControlNet Union with an SDXL Base full-VAE checkpoint on macOS arm64 CPU or Metal. Select a control type from the loaded model’s capabilities and supply a preprocessed RGB control map.
- Edit RGB images with an optional binary mask on Windows x64 and Linux x64 CPU or Vulkan using an SD 1.x or SD 2.x checkpoint with an embedded full VAE.
- Upscale images with ESRGAN (Preview) on Windows x64 and Linux x64 CPU or Vulkan. The maximum tile edge is 80 pixels on Windows and 96 on Linux. Select `ComputeDevice.gpu` for Vulkan.
- Use PixelShuffle MoSR upscaling (Preview) on macOS arm64 CPU or Metal.
- Apply LoRA adapters to SD 1.x full-VAE checkpoints on macOS arm64 CPU or Metal and Linux x64 Vulkan. After a successful request, the runtime keeps only the current merged adapter and scale combination. A successful plain request releases it.
- Load local Diffusers directories for SD 1.x, SD 2.x, SDXS 512-DS and SDXL Base on macOS arm64 CPU or Metal and on Linux or Windows x64 CPU or Vulkan. Missing canonical components can use unsharded `.fp16.safetensors` files. UNets containing `class_embedding.*` or `encoder_hid_proj.*` tensors now throw `LlamaUnsupportedException` during load.
- Ship stable-diffusion-native `v0.5.0-6` with matching Apple frameworks, one-step Karras sampling and a fix for a Linux Vulkan crash at process exit after driver discovery.
- Reject GGUF tensor tables whose declared sizes exceed the file before allocating buffers.
- Ship LiteRT-LM native `v0.21.0-4` with matching Apple frameworks. Fix a crash when Android apps load OpenSSL after LiteRT-LM and hide bundled zlib and Oniguruma symbols on Linux.
- Use `doctor --check --devices` to see desktop GPU visibility, default device selection and CPU fallback reasons. Doctor also reports Linux kernel and Windows build versions.
- Collect native runtime setup reports inside Android and iOS apps. Opt in to device probes for Android llama.cpp Vulkan or physical iOS Stable Diffusion Metal.
- Browser setup reports show per-runtime status, Wasm and worker checks, WebGPU adapter limits and read-only storage observations. Dart-to-Wasm apps reuse the Web image bridge.
- Document a Qwen Image 2.1 Turbo custom-sigma recipe measured on Linux x64 Vulkan with an NVIDIA L4.
- Set KV cache types, CPU MoE layer count and MoE GPU cache budget in the native llama.cpp benchmark tools.
- Document measured `ModelParams.moeCacheBytes` sizing on an 8 GiB RTX 2080 with Windows CUDA. A sufficiently large cache helped with roughly 600 MiB or more of VRAM free at peak. Small budgets and spills into shared GPU memory slowed generation.
- Keep default WebGPU bridge assets at `v0.1.116` (unchanged from 0.37.0).

Runtime baseline: native llama.cpp `v1.2.0-3` and Web use upstream `v1.2.0@7b923e60af99239b876f33c192b736623ab573cf`; native LiteRT-LM uses `v0.21.0-4` and stable-diffusion uses `v0.5.0-6`. Web LiteRT-LM uses `@litert-lm/core@0.21.0`. Manifest SHA-256: `e36d7dcb60ca17fb6c2916342a1e932ea8bab5af85349ce656a0cc283dcb5c35`.

