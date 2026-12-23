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

## 0.35.0

- Document native llama.cpp parallel generation and its Linux x64 NVIDIA L4 qualification on Vulkan and CUDA.
- Avoid repeated KV transposes and speed up native llama.cpp decode when automatic flash attention resolves to disabled, such as on Adreno OpenCL. Regenerate older auto-fallback state files.
- Video data sent as image or audio content now fails with a decode error instead of producing an unusable lazy bitmap. [llamadart-native#360](https://github.com/leehack/llamadart-native/issues/360)
- [Studio](https://github.com/leehack/llamadart/tree/main/packages/llamadart_studio) avoids duplicate Chat prefill during Send after MTP fallback and prewarms the next fresh chat.
- Aligned default WebGPU bridge assets to `v0.1.114` for faster decode when automatic flash attention falls back to disabled on WebGPU without subgroups. Regenerate older Web state files saved under that fallback.
- Update native llama.cpp to v1.2.0-2 to disable KleidiAI SME by default on Android arm64 Tensor G6 for faster Q4_K CPU decode and lower memory use.

Runtime baseline: native llama.cpp `v1.2.0-2` and Web use upstream `v1.2.0@7b923e60af99239b876f33c192b736623ab573cf`; native LiteRT-LM uses `v0.21.0-2` and stable-diffusion uses `v0.5.0`. Web LiteRT-LM uses `@litert-lm/core@0.21.0`. Manifest SHA-256: `77dfdd45c2a784f1c3aa95728d4f4fa4131d90c0b655332fc4cd253f91aad72a`.

