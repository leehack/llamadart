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

## 0.35.0

- Document native llama.cpp parallel generation and its Linux x64 NVIDIA L4 qualification on Vulkan and CUDA.
- Avoid repeated KV transposes and speed up native llama.cpp decode when automatic flash attention resolves to disabled, such as on Adreno OpenCL. Regenerate older auto-fallback state files.
- Video data sent as image or audio content now fails with a decode error instead of producing an unusable lazy bitmap. [llamadart-native#360](https://github.com/leehack/llamadart-native/issues/360)
- [Studio](https://github.com/leehack/llamadart/tree/main/packages/llamadart_studio) avoids duplicate Chat prefill during Send after MTP fallback and prewarms the next fresh chat.
- Aligned default WebGPU bridge assets to `v0.1.114` for faster decode when automatic flash attention falls back to disabled on WebGPU without subgroups. Regenerate older Web state files saved under that fallback.
- Update native llama.cpp to v1.2.0-2 to disable KleidiAI SME by default on Android arm64 Tensor G6 for faster Q4_K CPU decode and lower memory use.

Runtime baseline: native llama.cpp `v1.2.0-2` and Web use upstream `v1.2.0@7b923e60af99239b876f33c192b736623ab573cf`; native LiteRT-LM uses `v0.21.0-2` and stable-diffusion uses `v0.5.0`. Web LiteRT-LM uses `@litert-lm/core@0.21.0`. Manifest SHA-256: `77dfdd45c2a784f1c3aa95728d4f4fa4131d90c0b655332fc4cd253f91aad72a`.

## 0.34.0

- Enable GGUF CPU and Vulkan and LiteRT-LM profiles in GCE validation, add a Linux arm64 CPU target, and fix desktop bundle dry runs.
- Document verified v1.2.0 Android Hexagon HTP inference on Galaxy S24 and add a repeatable device qualification scenario.
- Document a Firefox WebGPU GGUF chat smoke on Apple silicon.
- Enable `GenerationParams(ignoreEos: true)` on Web with bridge assets v0.1.97+ whose loaded core reports support.
- Stream sampled-token logprobs and up to 20 alternatives on WebGPU with compatible bridge assets, including stop-sequence filtering.
- Report image model storage quota failures on WebGPU, prevent output replay after worker failures, and allow cancellation during runs of empty-byte tokens.
- Update native LiteRT-LM to v0.21.0-2 so the runtime loads on Android 10 (API 29).
- Aligned default WebGPU bridge assets to `v0.1.113` so the same engine can serve the next request after a worker fails after delivering output. Failed recovery that unloads the model surfaces `LlamaModelUnloadedException`.

Runtime baseline: native llama.cpp `v1.2.0` and Web use upstream `v1.2.0@7b923e60af99239b876f33c192b736623ab573cf`; native LiteRT-LM uses `v0.21.0-2` and stable-diffusion uses `v0.5.0`. Web LiteRT-LM uses `@litert-lm/core@0.21.0`. Manifest SHA-256: `13a7f4b708ff4aa89e88e252cfe1ad3c15c13cc30adfe196f06d29f2d0fa0b30`.

