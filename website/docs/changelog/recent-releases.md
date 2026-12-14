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

## 0.28.0

- Identify the shard when a split GGUF load fails and report its file size.
- Report zero native GPU offload layers when a negative `mainGpu` selects the CPU in single-device mode.
- Clarify Apple llama.cpp companion compatibility for text-to-speech.
- Correct the Apple image runtime size and clarify when precompiled Metal shaders speed up startup.
- Cache the native diffusion-model probe once per loaded llama.cpp model.
- Count F32 convolution weights in UNet checkpoints at their F16 runtime size during image memory checks.
- Harmony chat formats now allow optional analysis and apply `responseFormat` schemas in the final channel.
- Add GigaChat V3 chat template detection, single tool-call parsing and streaming, and automatic and required tool-choice grammars.
- Add RoPE scaling type and YaRN overrides for native llama.cpp loads (`ModelParams.ropeScalingType`, `yarnExtFactor`, `yarnAttnFactor`, `yarnBetaFast`, `yarnBetaSlow`, `yarnOrigCtx`); `validate()` rejects the combinations llama.cpp ignores.
- A YaRN frequency-scale override that would overflow the model's training context now throws `LlamaArgumentException`.
- State identity digests now cover the RoPE scaling type and YaRN overrides, so a `contextConfigDigest` stored by an earlier version no longer matches.
- Add `ModelParams.poolingType` (`EmbeddingPoolingType`) to override the embedding pooling of a native llama.cpp load.
- Add the Muse Spark chat format with commentary content, ATEM tool calls, and response-schema grammar.
- Add the adaptive-p sampler on native llama.cpp (`GenerationParams.adaptiveTarget`, `adaptiveDecay`, `SamplerControl.adaptiveP`). WebGPU and LiteRT-LM reject non-default values.
- Add opt-in context shift on native llama.cpp (`GenerationParams.contextShift`, `ContextShift`, `LlamaEngineCapabilities.supportsContextShift`). Generation can continue past the context limit by dropping the oldest unkept tokens. Saving after a shift or after loading a state without tokens requires an empty token list.
- Add the Olala chat format (`<|channel_start|>` / `<toolcalls>`) with channel reasoning, tool calls that keep their ids, and response-schema grammar.
- Aligned default WebGPU bridge assets to `v0.1.103` (llama.cpp `v1.1.1`).
- Add the K2 Horizon chat format (`<|ifm|im_start|>` / `<ifm|tool_calls>`) with `reasoning_effort` think tags, XML, typed-XML and JSON tool calls, and response-schema grammar.
- Report `LlamaEngine.stateIdentity()` on Web with bridge assets `v0.1.103+`. A Web identity names the loaded Wasm core and compares only with other Web identities.
- Pin llamadart-native to `v1.1.1-4` for control-vector and projector budget GGUF validation through regular-file handles. This release also adopts the rebuilt Linux arm64 CPU bundle and raises the default exit-teardown wait from two to five seconds.
- Add `imageMinTokens`, `imageMaxTokens`, `LlamaModel.projectorImageMinTokens`, `LlamaModel.projectorImageMaxTokens`, and the `BackendMultimodalImageTokenBudgetSupport` SPI for dynamic GGUF vision projectors with llamadart-native v1.1.1-4 or later.
- Subclasses overriding `LlamaEngine.loadMultimodalProjector` or `loadMultimodalProjectorSource` must accept the new optional named `imageMinTokens` and `imageMaxTokens` parameters.
- Add control vectors on native llama.cpp (`LlamaEngine.setControlVectors`, `clearControlVectors`, `ControlVectorConfig`, backend SPI `BackendControlVectorSupport`); needs llamadart-native `v1.1.1-4`, other runtimes throw `LlamaUnsupportedException`.
- Report a LlamaArgumentException when a control-vector strength is non-finite after conversion to float32.
- Repin LiteRT-LM Web to 0.20.1 and preserve token-limit reporting for thinking turns.
- Teach the native pin sync tool to validate source-only LiteRT-LM v0.20.2 releases.
- Update the pinned native LiteRT-LM runtime to `v0.20.2` (upstream `5a1cfa11`), picking up upstream's ML Drift Metal 31-buffer limit patch for the native Metal delegate and retiring the Windows file-descriptor carry.
- Exclude globally registered NPU backends (Hexagon `HTP0` and OpenVINO) from unlisted native llama.cpp model and speculative draft loads, and keep projectors and decision heads on the model's selected GPU including multi-GPU `mainGpu` placement.
- Pass `n_gpu_layers = 0` when loading a native llama.cpp speculative draft model with no GPU device selected (`ModelSplitMode.none` and negative `mainGpu`), matching the main-model log output.
- Report the backends of the devices a native llama.cpp automatic load selects in getBackendName() and getLoadReport().
- Keep GigaChat V3 calls with undeclared names or invalid arguments as reply text.

Runtime baseline: native llama.cpp `v1.1.1-4` and Web use upstream `v1.1.1@1579b02545274244eb159d204218d8dfab37baf0`; native LiteRT-LM uses `v0.20.2` and stable-diffusion uses `v0.4.0-5`. Web LiteRT-LM uses `@litert-lm/core@0.20.1`. Manifest SHA-256: `9101e202ba22f31019a32a643e7f714bb6b87b5176401d3b1aba0df6ebe28a70`.

