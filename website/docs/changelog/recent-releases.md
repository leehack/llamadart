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

## 0.29.0

- Reject zero- and one-token embedding inputs and unsupported autoregressive generation and scoring on Clef decision-only GGUF models with LlamaUnsupportedException.
- Keep GigaChat V3 tool calls with arguments before the name as reply text.
- K2 Horizon and Ling 3 thinking budgets follow the prompt's reasoning effort and stop counting at a tool-call opening, which a paused tool grammar then receives.
- Reject doubled Ling 3 tool-call openers when a tool call is required.
- Native image generation now requires the stable-diffusion-native v0.5.0 v2 wrapper (stable-diffusion.cpp master-1236). Older runtimes throw `LlamaUnsupportedException`.
- A failed ControlNet pass now fails image generation.
- The runtime reports sampling steps only and no longer reports loading or tiled-decode progress.
- LoRAs containing only VAE or TAESD tensors, and high-noise LoRAs, are refused with LlamaImageLoraException.
- Native diffusion LoRA on Linux x64 requires `ComputeDevice.cpu`. Vulkan LoRA throws `LlamaUnsupportedException` during load pending qualification.
- Document Apple-only disk placement for ImageModelPlacement.autoFit (#3157).
- Keep default WebGPU bridge assets at `v0.1.103` (unchanged from 0.28.0).

Runtime baseline: native llama.cpp `v1.1.1-4` and Web use upstream `v1.1.1@1579b02545274244eb159d204218d8dfab37baf0`; native LiteRT-LM uses `v0.20.2` and stable-diffusion uses `v0.5.0`. Web LiteRT-LM uses `@litert-lm/core@0.20.1`. Manifest SHA-256: `9101e202ba22f31019a32a643e7f714bb6b87b5176401d3b1aba0df6ebe28a70`.

