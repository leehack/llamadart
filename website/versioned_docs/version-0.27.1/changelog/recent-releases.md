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

## 0.26.2

- LiteRT-LM engine creation now also waits when another engine is creating the same model under a file name that differs only in letter case, which a case-insensitive file system stores in the same cache files (#2961).
- Keep default WebGPU bridge assets at `v0.1.98` (unchanged from 0.26.1).

Runtime baseline: native llama.cpp `v1.1.1-1` and Web use upstream `v1.1.1@1579b02545274244eb159d204218d8dfab37baf0`; native LiteRT-LM uses `v0.20.1-2` and stable-diffusion uses `v0.4.0-2`. Web LiteRT-LM uses `@litert-lm/core@0.20.0`. Manifest SHA-256: `01ba44adc53bd2ab6abd36755a13f986fdb353885810dd5d9ff56d62a7f57e0b`.

## 0.26.1

- Engines creating LiteRT-LM caches for the same model in one cache directory now wait for each other, fixing garbled output on macOS and "Access is denied" engine failures on Windows when two processes cold-start together (#2940).
- Keep default WebGPU bridge assets at `v0.1.98` (unchanged from 0.26.0).

Runtime baseline: native llama.cpp `v1.1.1-1` and Web use upstream `v1.1.1@1579b02545274244eb159d204218d8dfab37baf0`; native LiteRT-LM uses `v0.20.1-2` and stable-diffusion uses `v0.4.0-2`. Web LiteRT-LM uses `@litert-lm/core@0.20.0`. Manifest SHA-256: `01ba44adc53bd2ab6abd36755a13f986fdb353885810dd5d9ff56d62a7f57e0b`.

## 0.26.0

- Document how to choose a fixed GPT-OSS MXFP4 converter and retain GGUF provenance.
- Clear the Google Tensor NPU attempt marker when LiteRT-LM rejects invalid engine settings before native creation so retries report the original settings error.
- Verify the Android Hexagon host library before loading it and report when the extracted sidecar cannot be located.
- [Studio] Keep Think off unless explicitly enabled when applying a built-in preset during a Tensor G6 model switch.
- Report `missingHostModule` when an Android app extracts `libllamadart.so` without the Hexagon sidecar.
- Count Gemma 4 LiteRT-LM tool results as the runtime renders them, so ChatSession keeps completed tool rounds.
- Recognize renamed Gemma 4 bundles in native LiteRT-LM from their model-type declaration, so thinking is parsed and JSON Schema chat is admitted.
- Stop treating a LiteRT-LM bundle as Gemma 4 from its filename when its metadata declares another model family.
- Clear the Google Tensor NPU attempt marker when native LiteRT-LM engine settings creation or setters fail before engine creation so retries report the original error.
- Route eligible large-vocabulary strict grammars through the progressive top-k/top-p wrapper when thinkingBudget or topLogprobs is set.
- Support audio tool results with an audio projector and compatible chat templates on native llama.cpp, qualified on Gemma 4 E2B on macOS CPU and Metal.
- Add `collectLlamaWebSetupReport()` for model-free browser WebGPU, cross-origin isolation, bridge capability, and fallback diagnostics in JSON and text formats.
- Export `BackendGenerationUsageReporting`, `BackendGenerationLimitReporting`, and `BackendGenerationLimit` from `package:llamadart/backend.dart` so custom backends can report per-request usage and truncation.
- Add `rawGenerationUsage` and `TextGenerationCompletion.usage` for raw generation and preserve backend-reported partial usage after a clean engine cancellation.
- Skip content-embedding observation work when no observers are configured.
- Fix native LiteRT-LM chat template routing when a Gemma 4 bundle has a filename matching Gemma 2, 3, or 3n.
- Bound the browser setup report’s WebGPU adapter request to two seconds and report a timeout as an adapter error.
- Clarify the missing WebGPU bridge hint for deferred bootstrap and lazy loading through `bridgeScriptUrl`.
- Count projected audio and image tokens in native llama.cpp ChatSession context budgets, including media in tool results.
- Pin stable-diffusion-native v0.4.0-2 (adds sd_dart_generate_image_required_loras_v1 for #1223).
- Drop undeclared Gemma 4 tool arguments from explicitly closed objects when explicit property names determine which keys are declared, while preserving patterned values and decoding transport wrappers.
- Studio conversation JSON now retains the requested and selected compute devices and any reported LiteRT-LM NPU placement for completed turns.
- Correct the Android LiteRT-LM Auto policy tracking link in the performance tuning guide.
- Keep Web model loading responsive when a bridge cache query resolves to a non-boolean value.
- Allow Web chat model scans to find OPFS-cached files when Cache Storage is unavailable.
- Add template support for Apertus v1.5 text chat, reasoning, tool calls, and JSON responses.
- Add Inkling 1 and 2 chat template parsing, reasoning effort, tool calling and still-image prompt rendering.
- Parse LFM3 XML tool calls and use the matching grammar for automatic and required tool calls.
- Name apertus-thought in the WebGPU thinking-budget grammar error and GenerationParams.thinkingBudget docs.
- Fix Tensor G6 NPU validation imports so a completed retry after early cancellation counts toward qualification.
- Fix llama.cpp generation stopping early without a length finish reason, and getContextSize overstating capacity, with kvUnified: false and maxParallelSequences above 1.
- Use the strict-grammar fast path for every vocabulary size.
- Report per-request native LiteRT-LM generation usage with v0.20.1, including prompt and completion counts and time to first streamed text.
- Adopt llamadart-native v1.1.1 (llama.cpp v1.1.1). Native runtime overrides must be built from llama.cpp v1.1.1; v1.1.0 builds throw LlamaUnsupportedException.
- Expect OpenVINO 2026.5 (`libopenvino.so.2650`) in the opt-in Linux x64 OpenVINO sidecar.
- Document slower Vulkan prompt processing on AMD Radeon 780M (RDNA3) with llama.cpp v1.1.1.
- Pin llamadart-native v1.1.1-1, a wrapper rebuild of llama.cpp v1.1.1 that uses extended batches for live ASR.
- Pass `logitBias`, `ignoreEos`, and model-suppressed tokens to native llama.cpp speculative drafting.
- Read end-of-generation tokens for `ignoreEos` in an exit-teardown-guarded native call.
- Count Unicode scalar values for structured-output string minLength/maxLength in both GBNF grammars and LlamaStructuredOutput.parse, and reject unpaired UTF-16 surrogates in GBNF strings and object keys and in parsed string values other than exact enum/const matches.
- Clarify the OpenTelemetry companion decision and why Inkling keeps thinking separate from visible text.
- Document the Apertus v1.5 single-envelope tool-call parser and leading thought block.
- Correct the documented WebGPU bridge and native runtime pin provenance.
- `collectLlamaWebSetupReport()` reports the loaded WebGPU bridge release from `LlamaWebGpuBridge.version` as `loadedVersion` / `bridge.loaded_version` (bridge `v0.1.97+`), keeping it separate from the expected release tag and reporting `unknown` for older or malformed values.
- llama.cpp `getContextSize()` returns the context size again after a llama.cpp exception makes the context unusable, and `LlamaLoadReport.contextSize` is documented as the per-sequence capacity for partitioned contexts.
- Keep Web chat model scans responsive when Cache Storage is unavailable and the WebGPU bridge is still loading.
- Throw a LlamaException when a PEG chat format is parsed without a parser.
- Gemma 4 tool-call filtering now drops undeclared keys from a closed object inside a single-object `anyOf`/`oneOf` branch (such as a nullable object), keeps an `arguments`/`input` wrapper the selected branch declares, decodes a stringified wrapper on a closed root or branch, and matches `patternProperties` with Unicode semantics.
- Studio retains completed turn transcripts and placement when Stop is pressed during final diagnostics.
- Add `LiteRtLmNpuPlacementReport.turnId` and clear stale NPU turn placement when a turn ends before native send.
- llama.cpp live speech recognition: a cancel that reaches the worker while it is disposing now completes normally instead of failing with a "disposing" error.
- Report actionable native image and audio load failures without exposing local media paths.
- Inkling parsing follows llama.cpp for output the call grammar cannot produce: only the first tool call is returned without `parallelToolCalls`, non-object `args` become `{}`, and prose outside message blocks is dropped. Text blocks after a call stay content. The chat app's recovered-call fallback also keeps one Inkling call unless parallel calls are on; other formats are unchanged.
- Clarify that rejecting an overlapping LiteRT-LM NPU request preserves the active turn and its ID in the load report.
- Close a budgeted thought with `</think>` and no line break for templates that render a closed thought as `<think></think>`, such as LFM3 and Nemotron 3 Nano.
- Apply the Qwen XML tool grammar (Qwen3-Coder, Qwen3.5, StepFun3.5-Flash, Nemotron 3 Nano, LFM3) from the first token for `ToolChoice.auto`, as llama.cpp does, instead of lazily on `<tool_call>`.
- Document that LiteRT-LM completion token counts include text a Dart-side stop sequence truncates.
- The llama.cpp text-to-speech capability probe now asks the native runtime to check the loaded context when it can, keeping the same refusal explanations.
- A refused Chatterbox context on one sequence no longer claims the model is Chatterbox Multilingual, and the backend text-to-speech capability probe documents that it can throw `LlamaStateException`.
- DRY (`dryMultiplier`) now works with grammars, tools, `responseFormat` and thinking budgets on native llama.cpp; settings whose penalty can overflow the one token a grammar may leave throw `LlamaArgumentException` before decoding.
- Add deferred tools for chat templates that support them, such as LFM3: `ToolDefinition.deferLoading` keeps a tool out of the prompt until a tool result names it in `LlamaToolResultContent.toolReferences`.
- Document that strict-grammar sampling with `topK: 0` and `topP` below 1 can be up to about 8% slower per token on small models, an accepted exception tracked in llamadart-native#297.
- Render the request's tools in Qwen XML chat templates (LFM3, Qwen3-Coder, Qwen3.5) under `ToolChoice.none`, as llama-server does; no grammar is built and no call is parsed.
- README is a shorter pub.dev landing page with feature and platform tables; reference detail stays on the docs site.
- The pub.dev description names the supported tasks and the package page links the documentation site.
- Chat template capability detection reports typed content for LFM3, LFM2.5, Ministral 3 Reasoning and Inkling templates, as llama.cpp v1.1.1 does; their prompts do not change.
- Inkling chat templates render each text part of a message as its own block, as llama.cpp does, instead of joining the parts.
- Pin LiteRT-LM native `v0.20.1-1`, which logs the OpenCL device name, vendor and type that Android GPU runs create.
- Aligned default WebGPU bridge assets to `v0.1.98`, built from llama.cpp v1.1.1.
- Add `dart run llamadart:web_setup --image` to vendor and verify the opt-in WebGPU image generation bridge files from the npm package; the default setup is unchanged.
- The pub.dev page shows screenshots of the example apps.
- `ImageGenerationEngine` runs on the web through the WebGPU image bridge (opt-in `web_setup --image` assets, cross-origin isolation, one checkpoint and an optional tiny autoencoder); unsupported requests throw `LlamaUnsupportedException` before any download.
- `dart run llamadart:web_setup --check` detects an image setup without `--image`, and its repair hint keeps `--image`.
- On the web, `ImageGenerationEngine.generate` throws `LlamaUnsupportedException` for `flowShift` before the task starts.
- A plain `dart run llamadart:web_setup` keeps the image generation files of a page already set up with `--image`.
- LiteRT-LM: an engine whose creation outlives a timed-out dispose is now freed when the program ends, instead of being left alive at exit, where it crashed NVIDIA Linux drivers.
- Pin LiteRT-LM native `v0.20.1-2`, which adds the engine owner slot.

Runtime baseline: native llama.cpp `v1.1.1-1` and Web use upstream `v1.1.1@1579b02545274244eb159d204218d8dfab37baf0`; native LiteRT-LM uses `v0.20.1-2` and stable-diffusion uses `v0.4.0-2`. Web LiteRT-LM uses `@litert-lm/core@0.20.0`. Manifest SHA-256: `01ba44adc53bd2ab6abd36755a13f986fdb353885810dd5d9ff56d62a7f57e0b`.

