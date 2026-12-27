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

## 0.37.0

- **Breaking:** Handle `dpmpp2mSde`, `heun` and `resMultistep` in exhaustive `ImageGenerationSampler` switches, and `ays` and `beta` in `ImageGenerationScheduler` switches.
- **Breaking for interface implementations:** Add `supportsSamplingPreviews`, `supportsCustomSigmas`, `supportsLocalDiffusersDirectories`, `supportedSamplers` and `supportedSchedulers` to `ImageGenerationCapabilities` fakes, and `previews` to `ImageGenerationTask` fakes.
- **Breaking for interface implementations:** Update `LlamaEngine` and `LlamaEngineCapabilities` fakes for the state byte API. Update `LiteRtLmModelParams` fakes and `copyWith` overrides for the WebGPU media options. See `MIGRATION.md`.
- **Behavior change:** LiteRT-LM Web throws `LlamaInferenceException` when a turn ends without output and reports zero processed tokens. Upgrade `@litert-lm/core@0.20.0` to `0.21.0` or later to surface the runtime error.
- Ship `stable-diffusion-native v0.5.0-2` with matching Apple SwiftPM frameworks. Upscale existing RGB images with caller-supplied ESRGAN weights (Preview) on macOS arm64 CPU or Metal. Tiled passes report progress and cancellation takes effect between tiles or passes.
- Load local SD 1.x and SDXS 512-DS Diffusers directories for text-to-image on macOS arm64 CPU or Metal. The loader requires three canonical unsharded Safetensors components, a compatible epsilon training schedule and a 49,408-row CLIP token table.
- Edit images with RGB input and an optional binary mask on macOS CPU or Metal using SD 1.x or SD 2.x checkpoints with an embedded full VAE. Partial-strength edits report sampling and decoding progress.
- Populate sampler and scheduler pickers from the loaded model’s capabilities. The five new selectors are native only and unsupported combinations throw `LlamaUnsupportedException`. AYS requires stable-diffusion-native v0.5.0-1 or later and an eligible SD 1.x or SDXL model.
- Use `CustomSigmaImageGenerationRequest` for native text-to-image on models that report `supportsCustomSigmas`. Supply 2–151 noise levels strictly decreasing to zero at float32 precision. Each transition is one sampling step.
- Opt in to best-effort RGB sampling previews for SDXS 512-DS or SD Turbo on macOS arm64 CPU or Metal and Linux x64 CPU or Vulkan. Check `supportsSamplingPreviews` after load and subscribe to `task.previews`.
- Opt in to encoded image or audio input in LiteRT-LM WebGPU user turns and history with a text-history backend, `@litert-lm/core@0.21.0` or later, and a compatible bundle. Set `enableVision` or `enableAudio`, or both for mixed turns. On the llama.cpp Web bridge, WAV chat with LFM3-Audio GGUF is experimental and verified in headless desktop Chrome.
- Persist GGUF prompt state across browser reloads by storing `stateSaveBytes` output in app-owned storage and restoring with `stateLoadBytes`. Check `supportsStateBytesPersistence` and restore with the same model and runtime configuration. Custom backends can implement `BackendStateBytesPersistence`.
- Run `dart run llamadart:doctor --check` in a desktop Dart consumer to check native library loading and ABI in isolated processes. Select a runtime with `--runtime` or emit structured JSON with `--json`. Startup has a separate 90-second limit, so slow computers have time to compile the check.
- Aligned default WebGPU bridge assets to `v0.1.116`.
- Large Web GGUF requests use the Wasm heap and preserve the loaded model when input marshalling fails. Errors identify oversized input and missing worker methods. Current Wasm cores accept reranking inputs beyond the old 512 KiB per-input cap, subject to heap and token limits.
- Document the first Android result for `GpuBackend.rpc` and the `c++_static` flag its Android module needs.

Runtime baseline: native llama.cpp `v1.2.0-3` and Web use upstream `v1.2.0@7b923e60af99239b876f33c192b736623ab573cf`; native LiteRT-LM uses `v0.21.0-3` and stable-diffusion uses `v0.5.0-2`. Web LiteRT-LM uses `@litert-lm/core@0.21.0`. Manifest SHA-256: `e36d7dcb60ca17fb6c2916342a1e932ea8bab5af85349ce656a0cc283dcb5c35`.

