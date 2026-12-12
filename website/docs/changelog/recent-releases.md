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

## 0.27.1

- Allow explicit non-Vulkan GPU loads such as GpuBackend.opencl on Android when a refused Qualcomm or Imagination Vulkan device is also registered.
- Route Qwen4 chat templates to the Qwen3-Coder XML handler for XML tool calling, compact thinking budgets, and streaming parsing.
- Native llama.cpp multimodal projectors and decision heads stay on the CPU whenever the model load selects no GPU device, including single-device placement with a negative mainGpu, CPU-only registries, and accelerator-only backends.
- Keep default WebGPU bridge assets at `v0.1.102` (unchanged from 0.27.0).

Runtime baseline: native llama.cpp `v1.1.1-2` and Web use upstream `v1.1.1@1579b02545274244eb159d204218d8dfab37baf0`; native LiteRT-LM uses `v0.20.1-5` and stable-diffusion uses `v0.4.0-5`. Web LiteRT-LM uses `@litert-lm/core@0.20.0`. Manifest SHA-256: `44a534548a970a2f99db5d855a27319ff925efa7667b4406e585ebbb7b420c17`.

## 0.27.0

- Enable WebGPU image generation in the hosted Flutter chat app and Hugging Face PR previews.
- Bounded diffusion LoRA adapters (`ImageGenerationModel.loras`, `LoraImageGenerationRequest`, `supportsLoras`) for SD 1.x on Linux x64 CPU and Vulkan.
- Windows validation bundles now record and return a numeric failure status for unqualified profiles and missing engine exit codes. Bundle verification works without `Get-FileHash`.
- Engines creating LiteRT-LM caches for the same model in one cache directory now wait for each other, fixing garbled output on macOS and "Access is denied" engine failures on Windows when two processes cold-start together (#2940).
- Clarify diffusion LoRA support for plain convolutional LoCon, the Tucker LoCon refusal, and adapter load errors.
- LiteRT-LM engine creation now also waits when another engine is creating the same model under a file name that differs only in letter case, which a case-insensitive file system stores in the same cache files (#2961).
- LiteRT-LM GPU program cache pruning now respects leases acquired under a differently cased spelling of the model file name (#2970).
- LiteRT-LM v0.20.1-3 refuses GPU engine creation for Qwen3.5 0.8B int8 on Pixel 9 Pro (Mali-G715) with CPU guidance, preventing the native abort. ComputeDevice.auto retries on CPU (#2946).
- Keep LiteRT-LM program caches leased while an embedding engine uses a model file that needs a `.litertlm` link.
- Text generation and next-token scoring on diffusion language models (LLaDA, Dream, RND1, LLaDA-MoE) now throw `LlamaUnsupportedException`. Loaded-model capabilities report exact token prompts and infill as unavailable.
- LiteRT-LM FunctionGemma bundles now report the FunctionGemma chat template instead of the Gemma 3 one; tool calls returned by the runtime keep parsing.
- Harmony XML chat templates (Reflection Beam) are detected before GPT-OSS, as in llama.cpp; chat and reasoning parse as before, and tool calling throws `LlamaUnsupportedException` instead of returning unparsed calls.
- LLM-jp-4.1 chat templates (`chat_format=llm-jp-harmony-v1`) get their own format, as in llama.cpp: reasoning no longer leaks into content, and tool calls, including parallel calls, are parsed and grammar-constrained.
- GPT-OSS-style templates render a replayed tool-call message that has both reasoning and text, dropping the text as llama.cpp does, instead of failing.
- Cache LiteRT-LM CPU weights in the temp directory when the model's directory is read-only, instead of running uncached (#3014).
- Add Kokoro and VoxCPM2 text-to-speech on native llama.cpp (`KokoroTtsAdapter`, `VoxCpm2TtsAdapter`); needs llamadart-native `v1.1.1-2`.
- Web multimodal tokenizer and encoder errors leave the runtime available. Rejected GGUF headers release their file handles, and WebKit prefetch repairs incomplete model caches.
- Web: a cancel token, cancelGeneration() or dispose() now stops an opt-in WasmFS (fetch-backed) GGUF load while its requests are in flight with bridge assets v0.1.99+; older assets log a warning and finish the transfer first.
- LiteRT-LM uses Windows anonymous ML Drift cache mappings and reuses prepared source roots safely.
- Stable Diffusion on Linux Vulkan no longer embeds a miscompiled F16 `diag` shader that wrote NaN off the diagonal.
- Avoid reporting that a WebGPU transfer must finish when cancellation arrives before the bridge worker handshake.
- Clarify WasmFS cancellation in application-owned workers and projector replacement failure behavior.
- Support single-line Flutter `index.html` files in `dart run llamadart:web_setup`.
- Speed up the first image-model load on Apple GPUs with a prebuilt Metal library.
- The WebGPU image bridge exposes full-VAE decode and rejects mismatched image workers and cores.
- Web image generation supports full-VAE checkpoints when the bridge reports the capability on both surfaces. Older assets throw `LlamaUnsupportedException` with the `web_setup --image` upgrade command.
- Report resolved LiteRT-LM NPU executor settings and warn when a specialized model bundle lacks NPU executor metadata.
- Restore local safetensors shard and cache guidance in the published image generation skill.
- Report LiteRT-LM NPU resolved settings as unavailable when the runtime refuses placement ABI 1.
- Add `generationLiteRtLmNpuPlacement` and `BackendLiteRtLmNpuPlacementReporting` so settled LiteRT-LM NPU turns keep their placement snapshot across queued cancel-and-restart requests.
- Keep detecting manual bridge loaders and insertion anchors after self-closing inline SVG tags in `dart run llamadart:web_setup`.
- Explain why LiteRT-LM skipped its temporary CPU weight cache and how to restore caching safely.
- Add a public probe for chat formats that refuse tool calls, and show the refusal reason when the chat app disables Function calling.
- Read LiteRT-LM temporary CPU cache entry type and mode in a single no-follow `lstat` call on POSIX.
- Warn when a WebGPU core cannot interrupt a cancelled opt-in WasmFS model transfer, including an older core paired with v0.1.101 bridge assets.
- Reduce text-only iOS LiteRT-LM GPU startup memory for multi-prefill bundles such as Qwen3.5 0.8B int8 by compiling the smallest prefill step (#3015).
- Stable Diffusion reserves F32 memory for FP8 lookup tables on every backend. On Metal, the auto-fit plan also accounts for renamed token-embedding, relative-attention-bias, and positional-embedding tables.
- Fix the Windows x64 LiteRT-LM ML Drift memory-mapped file handle leak by updating the native runtime to v0.20.1-5.
- Count FP8 image-model lookup tables at their F32 size during CPU and Vulkan memory checks.
- Aligned default WebGPU bridge assets to `v0.1.102` (llama.cpp `v1.1.1`), reducing the text facade and worker downloads by about 7.8 KiB each.
- Report Web worker stack overflows during CPU multimodal projector loading as `LlamaUnsupportedException` and give workarounds for affected browsers.
- A native multimodal projector stays on the model's GPU backend instead of following mtmd's default to another one, which could segfault with Android OpenCL and Vulkan both loaded.

Runtime baseline: native llama.cpp `v1.1.1-2` and Web use upstream `v1.1.1@1579b02545274244eb159d204218d8dfab37baf0`; native LiteRT-LM uses `v0.20.1-5` and stable-diffusion uses `v0.4.0-5`. Web LiteRT-LM uses `@litert-lm/core@0.20.0`. Manifest SHA-256: `44a534548a970a2f99db5d855a27319ff925efa7667b4406e585ebbb7b420c17`.

