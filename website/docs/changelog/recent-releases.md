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

## 0.25.1

- Document how to choose a fixed GPT-OSS MXFP4 converter and retain GGUF provenance.
- Verify the Android Hexagon host library before loading it. Report `missingHostModule` if the app extracts `libllamadart.so` without the Hexagon sidecar.
- Clear the Google Tensor NPU attempt marker when LiteRT-LM rejects invalid engine settings before native creation so retries report the original settings error.
- Count Gemma 4 LiteRT-LM tool results as the runtime renders them, so ChatSession keeps completed tool rounds.
- Use the model-type declaration to recognize renamed Gemma 4 bundles in native LiteRT-LM so thinking is parsed and JSON Schema chat is admitted. A declaration for another family takes precedence over a Gemma 4 filename.
- Keep default WebGPU bridge assets at `v0.1.96` (unchanged from 0.25.0).

Runtime baseline: native llama.cpp `v1.1.0-6` and Web use upstream `v1.1.0@171527522610996f5f0acf12334e185156ca8f44`; native LiteRT-LM uses `v0.20.0-2` and stable-diffusion uses `v0.4.0-1`. Web LiteRT-LM uses `@litert-lm/core@0.20.0`. Manifest SHA-256: `0cafdc729d985d61407f66b07c99c53ac935bef4572c9d596c2a3704c21b68c0`.

## 0.25.0

- Add native llama.cpp fill-in-the-middle (infill) completion API with extra-context framing and the infill sampler.
- Add experimental opt-in Android arm64 Qualcomm Hexagon HTP (`HTP0`) support for llama.cpp via `ComputeDevice.npu`, `ModelParams.hexagonAssetsDir` and `probeLlamaCppHexagon()`. The build hook packages the digest-verified sidecar only when explicitly selected.
- Add experimental opt-in llama.cpp OpenVINO NPU on Linux x64 with `ComputeDevice.npu`, a model-free probe, an optional compiled-graph cache and typed diagnostics (#2554).
- Fix Linux x64 OpenVINO hook opt-in to bundle the verified sidecar, preserve `plugins.xml` and report redistribution notices.
- Reject `ComputeDevice.npu` combined with any non-`GpuBackend.auto` `preferredBackend` in `ModelParams.validate()` across all runtimes, including LiteRT-LM.
- Discover the installed LiteRT-LM NPU dispatcher on Android arm64 for explicit NPU loads and add a model-free probe for dispatch availability and packaging failures.
- Stream explicit Android LiteRT-LM NPU replies after observed participation, preserve final placement checks, and pin litert-lm-native v0.20.0-2.
- Refuse unsupported Android firmware for the LiteRT-LM Google Tensor NPU and remember unfinished native engine creation across app restarts, with an explicit retry option.
- Throw LlamaUnsupportedException for unavailable LiteRT-LM NPU requests in native and Web contextCreate and for deprecated explicit-NPU engine creation failures, clearing the Google Tensor attempt marker consistently.
- Expose typed image model memory refusals with byte counts and a public memory estimator.
- Update the default llama.cpp native runtime to `llamadart-native` `v1.1.0-6` (same upstream llama.cpp commit), which adds the grammar top-k/top-p wrapper, the OpenVINO owner API with its `linux-x64-openvino` sidecar and the Android arm64 Hexagon sidecar.
- Route eligible strict grammars on large native llama.cpp vocabularies through the v1.1.0-5 progressive top-k/top-p/min-p wrapper with legacy fallback and bit-exact seeded parity.
- The Android Hexagon probe reports when host-library SHA-256 verification requires JNI extraction.
- Document tested Android NPU devices, firmware, dispatchers and models, LiteRT-LM NPU packaging for install-time and on-demand feature modules, Hexagon release APK packaging and its forced-exit limitations, and CPU-first llama.cpp guidance for Tensor phones.
- Studio (the unpublished app in this repository) adds opt-in Android NPU kits for Tensor G6, MediaTek MT6989 and Qualcomm Hexagon, Model Hub fit filters and sorting (including system RAM fit for Hexagon GGUF chat models), and automatic tool calling and opt-in reasoning for Gemma 4 E2B on Tensor G6. Built-in presets and older saved settings keep Think off unless the user has explicitly opted in.
- Keep default WebGPU bridge assets at `v0.1.96` (unchanged from 0.24.0).

Runtime baseline: native llama.cpp `v1.1.0-6` and Web use upstream `v1.1.0@171527522610996f5f0acf12334e185156ca8f44`; native LiteRT-LM uses `v0.20.0-2` and stable-diffusion uses `v0.4.0-1`. Web LiteRT-LM uses `@litert-lm/core@0.20.0`. Manifest SHA-256: `0cafdc729d985d61407f66b07c99c53ac935bef4572c9d596c2a3704c21b68c0`.

