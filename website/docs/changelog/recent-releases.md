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

## 0.36.0

- Accept video files and encoded bytes on desktop llama.cpp with a vision projector and FFmpeg on PATH, with configurable frame sampling and limits and cancellable decoding. Custom backends can declare video support through `BackendVideoRuntimeSupport`. LiteRT-LM refuses video input on native and Web.
- Update native llama.cpp and its Apple SwiftPM companion to `v1.2.0-3`.
- **Breaking:** Add `GpuBackend.rpc` to exhaustive switches on `GpuBackend`. Experimental native llama.cpp RPC offload supports caller-registered workers, indexed device selection and layer splits. Registered RPC devices now report `GpuBackend.rpc`. Split bundles list `RPC` when workers are registered, and consolidated bundles retain per-device labels.
- Default GPU listing returns zero for registered RPC device memory and local VRAM reporting excludes RPC devices. Pass `probeBackends: [GpuBackend.rpc]` to query live memory, which contacts every registered worker.
- Preserve existing DSP library search paths when registering the Android llama.cpp Hexagon backend and require an app restart if llamadart cannot verify an existing registration.
- **Breaking:** `DecisionAnswer.actProbability` and `ChoiceOf.actProbability` are now `double?`, and `DecisionModel.head` is `ModelSource?`. Single-GGUF decision models leave these fields null and omit `action` from JSON. LFM3 d1 yes/no JSON also omits `confidence`. Laya answers and JSON are unchanged. See `MIGRATION.md`.
- Load LiquidAI LFM3 d1 decision GGUFs with `DecisionEngine.load(DecisionModel.gguf(...))` on native llama.cpp for yes/no, choice and score answers that match llama.cpp v1.2.0 with one question per pass.
- Added Web CPU Wasm reranking for compatible GGUF classifiers through LlamaReranker with bridge assets v0.1.115+.
- Fixed Web GGUF loading for byte-BPE vocabularies with unmapped characters, including Jina rerankers.
- Aligned default WebGPU bridge assets to `v0.1.115`.
- Fixed native reranking of queries containing literal `{document}` text by matching llama.cpp v1.2.0's single-pass template substitution.
- Constrain `ToolChoice.required` on native LiteRT-LM `v0.21.0-3` when the model and tools pass the native probe. Check `LlamaEngineCapabilities.supportsConstrainedToolCalling` and handle `LlamaUnsupportedException` for unsupported requests, including parallel calls and turns ending in a system message. Diagnostics identify rejected declarations, including quoted or multiline names and nested parameter paths. Legacy LiteRT-LM Web now rejects required turns with tools. Text-history Web continues to reject `ToolChoice.required`. Use `ToolChoice.auto` for best-effort Web tool calling.
- Reuse native LiteRT-LM engines across required-tool probes and transient admission failures. Preserve speculative decoding, vision and audio settings, tie cancellation to the owning turn, and keep stale probe diagnostics out of later failures.
- Turn thinking off in LiteRT-LM Web text-history chat and the chat app when the loaded runtime and model template support it. Legacy Web chat rejects explicit `enableThinking: false` and points callers to the text-history factories.
- Refuse llama.cpp OpenCL on Adreno 750 with `LlamaUnsupportedException` because the upstream kernels can produce incorrect output.
- Fix immediate Google Tensor NPU retries after a failed LiteRT-LM settings setup when a concurrent process launch inherits the attempt lock.
- Verified LiteRT-LM per-request usage on Android arm64 CPU and OpenCL with Gemma 4 E2B.
- Document and test the EmbeddingGemma for Biomedicine LiteRT-LM input contracts on macOS arm64 CPU.
- Qualify Apertus v1.5 8B Q4_K_M text chat, thinking and legacy tool streaming on macOS arm64 CPU and Metal.
- Qualify Nucleus-Image text-to-image on macOS CPU and Metal with stable-diffusion-native `v0.5.0`. Reject mismatched VAE latent channels, identify Nucleus-Image loads that need a text encoder, and read Wan-layout VAE channels for Wan 2.x and Qwen-Image in safetensors and GGUF.
- Preserve full decimal precision in tool-call arguments and tool schemas rendered by llama.cpp chat templates using `tojson`, and print very large or small floats in templates as llama.cpp does (`1e+20`, `1e-05`).
- Document CPU flash attention defaults, tuning tradeoffs, and saved-state compatibility.

Runtime baseline: native llama.cpp `v1.2.0-3` and Web use upstream `v1.2.0@7b923e60af99239b876f33c192b736623ab573cf`; native LiteRT-LM uses `v0.21.0-3` and stable-diffusion uses `v0.5.0`. Web LiteRT-LM uses `@litert-lm/core@0.21.0`. Manifest SHA-256: `b2724a4a62801dca54d15e463d9c50220b50aa017e05d73cb49fd525df6f6fe8`.

