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

## 0.33.0

- Adopt `llamadart-native v1.2.0` and require native runtime overrides built from llama.cpp `v1.2.0`. Earlier builds throw `LlamaUnsupportedException`.
- Aligned default WebGPU bridge assets to `v0.1.111` for llama.cpp.
- The Wuffs decoder in native and Web llama.cpp no longer decodes PSD, Radiance HDR or Softimage PIC. BMP, GIF, JPEG, PNM, PNG and TGA remain supported.
- Update native LiteRT-LM to v0.21.0-1 with C API 1.2 support and the Apple10 fp16 GPU initialization fix.
- Preserve the requested Web LiteRT-LM context size when a preloaded engine exposes both `close()` and `delete()`. Document typed cancellation and clarify the MTP configuration error for preloaded runtimes.
- Remove the deprecated `llama_batch_init`, `llama_batch_free` and `llama_batch_get_one` raw FFI bindings ahead of their upstream removal.

Runtime baseline: native llama.cpp `v1.2.0` and Web use upstream `v1.2.0@7b923e60af99239b876f33c192b736623ab573cf`; native LiteRT-LM uses `v0.21.0-1` and stable-diffusion uses `v0.5.0`. Web LiteRT-LM uses `@litert-lm/core@0.21.0`. Manifest SHA-256: `96d1eefb649894eebe3612987fcfdf6461c5a313418f367bca03dc2bff757d6f`.

## 0.32.0

- Fix WebGPU generation on Chromium 134–143 by enabling subgroup shaders only when the browser reports the WGSL `subgroup_id` language feature.
- Enable typical-p, top-n-sigma, XTC, dynamic temperature, Mirostat, DRY and logit bias on Web llama.cpp when reported by the loaded core with bridge assets v0.1.104+.
- Document Inkling 2 Mini AD-IQ1_S effort-zero OCR token limits and the tested CPU settings for a complete reply.
- Load llama.cpp GGUF models, ordered shards, multimodal projectors and speculative drafts on Web from a caller-held Blob, File or filesystem handle.
- Keep stable-diffusion.cpp image generation on WebGPU when Chromium 141 reports a 4 GiB buffer limit, and use compatible shaders when WGSL subgroup IDs are unavailable.
- Clamp oversized WebGPU buffer limits in llama.cpp, report when browser storage runs out during model downloads, and reuse a bounded download buffer in Chromium.
- `ModelSourceKind` now includes `webFile` for caller-held browser files. Add a `webFile` branch to exhaustive switches on `ModelSource.kind`.
- Honor abort signals during staged native Web model loads where the core yields. [Bridge #353](https://github.com/leehack/llama-web-bridge/issues/353)
- Start CDN-hosted WebGPU workers in Firefox when the worker can preserve the core asset URLs. [Bridge #275](https://github.com/leehack/llama-web-bridge/issues/275)
- Add ModelParams.maxParallelGenerations for concurrent generations on one llama.cpp context.
- Report an undersized parallel-generation context as a `LlamaArgumentException` naming `contextSize` and `maxParallelGenerations`.
- Add configurable concurrent chat requests to the llamadart server example.
- Prevent 32-bit WebGPU buffer size and binding limit wraparound in the GGUF and image cores. [Bridge #452](https://github.com/leehack/llama-web-bridge/issues/452), [Bridge #463](https://github.com/leehack/llama-web-bridge/issues/463)
- Retry transient browser storage write failures during image model downloads when quota can fit the pending write. [Bridge #456](https://github.com/leehack/llama-web-bridge/issues/456)
- Qualify LiteRT-LM Web on @litert-lm/core 0.21.0 with compatible older preloads and typed MTP refusal. Qwen3-0.6B can spend more of the output budget thinking, so small `maxTokens` values may end with `length` before visible text (#3233).
- Recognize LiteRT-LM v0.21.0 in maintainer pin-sync and library-smoke tooling. The shipped native runtime stays on v0.20.2.
- Aligned default WebGPU bridge assets to `v0.1.110`.

Runtime baseline: native llama.cpp `v1.1.1-6` and Web use upstream `v1.1.1@1579b02545274244eb159d204218d8dfab37baf0`; native LiteRT-LM uses `v0.20.2` and stable-diffusion uses `v0.5.0`. Web LiteRT-LM uses `@litert-lm/core@0.21.0`. Manifest SHA-256: `2470dd65eeff2db3c3b36ba16acd870ce0bc9ca95ad115dcc2e57301a60b5e08`.

