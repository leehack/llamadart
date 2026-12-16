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

## 0.31.0

- Let Stable Diffusion auto-fit try disk-backed weights on Apple Metal when the load fits the working-memory estimate.
- Add native whole-file speech-to-text adapters for Voxtral Mini and Granite Speech.
- Document the LFM2.5 1.2B DSpark rollback limitation on macOS CPU and Metal.
- Document macOS arm64 CPU qualification for LFM3-1.7B text, reasoning, XML tools and JSON-schema output, and for LFM3-VL-2B still-image OCR with its Q8_0 projector and thinking off.
- Document macOS arm64 CPU qualification for Inkling 2 Mini AD-IQ1_S text and still-image OCR with the matching Q8_0 projector and default thinking.
- Pin llamadart-native to `v1.1.1-6` to remove session-file and speculative n-gram cache directories from native logs and stream VoxCPM2 speech with PCM identical to plain synthesis.
- Aligned default WebGPU bridge assets to `v0.1.104`, making the llama.cpp Wasm cores about 13% smaller.
- With the default bridge assets, a Web load that finds no WebGPU device now counts no effective GPU layers, so eligible single-file JS-backed loads stage into one Wasm heap block.

Runtime baseline: native llama.cpp `v1.1.1-6` and Web use upstream `v1.1.1@1579b02545274244eb159d204218d8dfab37baf0`; native LiteRT-LM uses `v0.20.2` and stable-diffusion uses `v0.5.0`. Web LiteRT-LM uses `@litert-lm/core@0.20.1`. Manifest SHA-256: `4b47c2e6c8688f509aff626675cdb72e5615c9cf9bf19916702a41269387e6b6`.

## 0.30.0

- Tool-call grammars now limit string `enum` and `const` arguments to their values for K2 Horizon, Muse Glimmer/Spark, DeepSeek DSML, MiniMax M3, Kimi K3, Qwen3-Coder XML, Ling 3, Hunyuan V3, Hermes and Command R7B templates.
- K2 Horizon no longer returns a tool call whose string argument fails its schema; the call stays in `content`.
- Add `LlamaEngine.scoreNextTokenFromTokens` to score the next token after a prompt given as token IDs (native llama.cpp).
- Add `parseSpecial` to `LlamaEngine.tokenize`; `false` keeps special-token text literal (native llama.cpp).
- Breaking for classes that `implements LlamaEngine`: they must add the `parseSpecial` parameter and the new members.
- Tool-call grammars for MiniMax M2, MiniCPM5, Seed-OSS, Apriel, Xiaomi MiMo, Kimi K2 and Inkling templates now hold each tool's arguments to their types and string enums; Kimi K2 and Inkling also require the required arguments, in any order, in objects with at most six required ones.
- Tool-call and response grammars no longer accept numbers that decode to infinity; exponents are limited to two digits and integer parts to 200 (16 in converted schemas).
- Pin llamadart-native to `v1.1.1-5` to remove directories from native model, LoRA, projector and bitmap load logs and fix unsupported KleidiAI F16 4-D matmul dispatch.
- Keep default WebGPU bridge assets at `v0.1.103` (unchanged from 0.29.0).

Runtime baseline: native llama.cpp `v1.1.1-5` and Web use upstream `v1.1.1@1579b02545274244eb159d204218d8dfab37baf0`; native LiteRT-LM uses `v0.20.2` and stable-diffusion uses `v0.5.0`. Web LiteRT-LM uses `@litert-lm/core@0.20.1`. Manifest SHA-256: `9101e202ba22f31019a32a643e7f714bb6b87b5176401d3b1aba0df6ebe28a70`.

