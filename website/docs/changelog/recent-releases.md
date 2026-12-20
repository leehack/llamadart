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

## 0.33.0

- Adopt `llamadart-native v1.2.0` and require native runtime overrides built from llama.cpp `v1.2.0`. Earlier builds throw `LlamaUnsupportedException`.
- Aligned default WebGPU bridge assets to `v0.1.111` for llama.cpp.
- The Wuffs decoder in native and Web llama.cpp no longer decodes PSD, Radiance HDR or Softimage PIC. BMP, GIF, JPEG, PNM, PNG and TGA remain supported.
- Update native LiteRT-LM to v0.21.0-1 with C API 1.2 support and the Apple10 fp16 GPU initialization fix.
- Preserve the requested Web LiteRT-LM context size when a preloaded engine exposes both `close()` and `delete()`. Document typed cancellation and clarify the MTP configuration error for preloaded runtimes.
- Remove the deprecated `llama_batch_init`, `llama_batch_free` and `llama_batch_get_one` raw FFI bindings ahead of their upstream removal.

Runtime baseline: native llama.cpp `v1.2.0` and Web use upstream `v1.2.0@7b923e60af99239b876f33c192b736623ab573cf`; native LiteRT-LM uses `v0.21.0-1` and stable-diffusion uses `v0.5.0`. Web LiteRT-LM uses `@litert-lm/core@0.21.0`. Manifest SHA-256: `96d1eefb649894eebe3612987fcfdf6461c5a313418f367bca03dc2bff757d6f`.

