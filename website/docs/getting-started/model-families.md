---
title: Model compatibility
sidebar_label: Model compatibility
description: How llamadart recognizes model families from chat templates, what CI template tests vs runtime qualification prove, and format-specific exceptions.
---

`llamadart` has no model allowlist. Text generation requires a GGUF that the
pinned `llama.cpp` runtime can load and decode autoregressively. The model's
chat template determines how chat messages, tool calls and reasoning are
formatted and parsed.

## How a family is recognized

- **GGUF:** `llamadart` reads the chat template embedded in the file
  (`tokenizer.chat_template`, or `tokenizer.chat_template.tool_use` when tools
  are passed) and detects its format from marker strings, in `llama.cpp`'s
  priority order. It does not look at the model name or architecture.
- **`.litertlm`:** Native LiteRT-LM picks a template from the file name
  (`gemma-4`, `functiongemma`, `gemma-3n`, `gemma-3`/`gemma-2`, `qwen3` or
  `qwen2.5`) for format detection and output parsing. It discards a Gemma 4
  filename match when the bundle declares another named family. A conflicting
  Qwen 3 bundle uses Qwen 3 parsing and reasoning markers. Other conflicts fall back to
  plain content. Bundle metadata can also identify FunctionGemma, Gemma 4
  and Qwen 3 under unrecognized names. A `function_gemma` declaration also
  overrides a Gemma 2/3/3n filename match. Set `ModelParams.chatTemplate` to
  override parsing.
  On native LiteRT-LM, `getMetadata()` reports the template the runtime renders
  as `tokenizer.chat_template`, and the parsing template, when it differs, as
  `llamadart.chat_template.parsing`. A bundle with no matching family and no
  override reports no template.
- **No match:** the template renders as-is, with no tool-call or reasoning
  parsing. If you pass tools, `llamadart` adds a generic JSON tool-call
  instruction instead.

To inspect what a loaded model will receive and which format was detected, call
`engine.chatTemplate(...)` and check `await engine.capabilities`; see
[Chat templates and output parsing](../guides/chat-template-and-parsing) and
[Checking the loaded runtime](../guides/backend-selection#checking-the-loaded-runtime).
For native `.litertlm`, the prompt comes from the template the runtime renders
for text-only requests: the registry template or override for Qwen 3, and the
bundle's embedded template for the others, such as Qwen3.5 and Gemma. Dart
renders it, so it shows what that template produces, not the runtime's exact
bytes; requests with media always use the embedded template. The other result
fields, such as `format`, still come from the parsing template.

## Evidence levels

`llamadart` separates template checks from executed runtime qualification:

- **Template-tested (CI):** CI detects and renders published chat templates from
  `llama.cpp`'s template set and real GGUF fixtures, and parses recorded sample
  outputs. This verifies template detection, rendering and parsing in Dart, not
  model execution on a device.
- **Runtime-qualified (run receipt):** Verified by an executed run recorded in
  the [Support matrix](../platforms/support-matrix) and
  [Feature validation evidence](../maintainers/feature-validation) (including
  local/device runs of `packages/llamadart_validation` and platform scenarios).
  Having a validation profile mapping alone is not a qualifying run.

## Chat families

Rather than maintaining an allowlist, the Dart template engine implements
`llama.cpp`'s published chat and tool-call formats (including Gemma 4,
Qwen3-Coder XML, Hermes, FunctionGemma, Llama 3, Ministral, DeepSeek, GLM,
Granite, LFM2, GPT-OSS, and others; see
[Template engine internals](../guides/template-engine-internals)).

For a compact onboarding example, `Qwen3.5-0.8B` GGUF
(`hf://unsloth/Qwen3.5-0.8B-GGUF/Qwen3.5-0.8B-Q4_K_M.gguf`) uses the
Qwen3-Coder XML format and is used in the
[Basic app example](../examples/basic-app). For runnable chat presets across
GGUF and `.litertlm`, see the [Chat app example](../examples/chat-app).

Key format-specific behavior and exceptions:

- **LFM3:** LFM3-1.7B, VL-2B and Omni-2B Q4_K_M passed XML tool calls
  declared with `ToolParam` and JSON-schema responses on macOS arm64 CPU and
  Metal with llamadart-native v1.3.0. Thinking is enabled by default.
  `enableThinking: false` closes the thought in the prompt. LFM3-1.7B can
  still emit a stray `</think>` in the visible reply with thinking off.
  With matching Q8_0 projectors, [VL-2B](../guides/multimodal#lfm3-vl) reads
  still images and [Omni-2B](../guides/multimodal#lfm3-omni) reads images
  and transcribes English audio.
- **Harmony XML (Reflection Beam):** Templates with `<|constrain|>xml` and
  `rfl:parameter` are detected before GPT-OSS, as in `llama.cpp`. Chat and
  reasoning work; tool calling throws `LlamaUnsupportedException` until
  [#1165](https://github.com/leehack/llamadart/issues/1165) lands, and
  `ToolChoice.none` still renders. This is detection, not a supported-model
  claim.
- **LLM-jp-4.1 (Harmony v1):** Templates with `chat_format=llm-jp-harmony-v1`
  are detected before the other Harmony formats, as in `llama.cpp`. Reasoning,
  content, tool calls and parallel calls parse and stream; tool calls are
  grammar-constrained. Qualified on `llm-jp-4.1-8b-thinking` Q4_K_M.
- **GigaChat V3:** Templates with `<|role_sep|>` and `<|message_sep|>`
  support one tool call per reply. The template and parser are tested against
  fixtures from llama.cpp v1.1.1 (`1579b025`). Runtime qualification is pending.
  Templates that also include `<|function_call|>` (GigaChat V3.1) route to
  `contentOnly`.
- **Muse Spark:** `to=commentary` and `<|eom|>` identify Spark before
  Muse Glimmer. Commentary is visible content, `to=self` carries reasoning,
  and tool calls use ATEM markup. Template and parser fixtures come from
  llama.cpp v1.1.1 (`1579b025`). Runtime qualification is pending.
- **Olala:** Templates with `<|channel_start|>` and `<toolcalls>` support
  reasoning, tool calls with IDs, and JSON-schema responses. The template and
  parser are tested against llama.cpp v1.1.1 (`1579b025`) fixtures. Runtime
  qualification is pending because model weights were unavailable.
- **K2 Horizon:** Templates with `<|ifm|im_start|>` and `<ifm|tool_calls>`
  support effort-specific reasoning, XML and JSON tool calls, and
  response-schema grammars. Tests use llama.cpp v1.1.1 (`1579b025`)
  fixtures. Real-model qualification is pending because weights were unavailable.
- **Diffusion language models:** LLaDA, LLaDA-MoE, Dream and RND1 use
  [`generateDiffusion`](../guides/generation-and-streaming#diffusion-language-models)
  with a mask token and diffusion ABI 1, included in the default
  llamadart-native `v1.2.0-6` bundle. They also support
  embeddings. Autoregressive generation and next-token scoring throw
  `LlamaUnsupportedException` on native llama.cpp and on WebGPU with bridge
  assets v0.1.117+.
- **Clef decision-only models:** Clef-Flash, Clef-2 and Clef-Omni reject autoregressive
  generation and next-token scoring with `LlamaUnsupportedException`.
  [Embedding inputs](../guides/embeddings) require at least two tokens.
- **Generic JSON fallback:** When a selected template has no recognized native
  tool-call format (for example, Gemma 2/3/3n, Phi-3.5, or SmolLM3),
  `llamadart` asks the model to answer with a `tool_call` or `response` JSON
  object and parses that. This is an intentional extension to `llama.cpp`, not
  evidence of native tool support or reliable tool selection; templates can
  omit tool definitions even when a grammar constrains the output. See
  [Generic JSON fallback](../guides/tool-calling#generic-json-fallback).
- **Reasoning markers:** Where a format defines reasoning markers, such as
  `<think>`, Gemma 4's thought channel, or Mistral's `[THINK]`, the parser
  returns reasoning separately from the reply. See
  [Text generation and streaming](../guides/generation-and-streaming).
- **Microsoft BitNet b1.58 2B4T:** Text chat was qualified only for TQ2_0
  on macOS arm64 CPU and Metal with llamadart-native v1.3.0. Convert the
  Microsoft checkpoint with llama.cpp v1.3.0 or newer and make sure the GGUF includes
  `bitnet.hidden_activation=relu2`. Reconvert older 2B4T GGUFs that lack this
  metadata. Microsoft's `ggml-model-i2_s.gguf` requires its own fork and does
  not load in llamadart. [Conversion and test cases](../maintainers/feature-validation#native-bitnet-b158-2b4t-text-chat).
- **Apertus v1.5:** The 8B Q4_K_M text GGUF passed chat with thinking on and
  off, streamed legacy tool calls, and stop-token and output-vocabulary
  checks on macOS arm64 CPU and Metal. The 70B checkpoint and browser
  execution remain unqualified. Image and audio input are outside the pinned
  runtime's Apertus support.
  [Tested artifact and cases](../maintainers/feature-validation#native-apertus-v15-text-chat).
- **Qwen3.5 `.litertlm` bundles:** These bundles render their own embedded chat
  template ([#1134](https://github.com/leehack/llamadart/issues/1134)), so
  `ModelParams.chatTemplate` is ignored for them. The `Qwen3.5-0.8B_int8`,
  `Qwen3.5-0.8B-VL_int8` and `Qwen3.5-0.8B_int8_gpu_composite_v0190` bundles
  (LiteRT-LM 0.19 and earlier) close an empty `<think>` block in the generation
  prompt and never read `enable_thinking`, so `enableThinking: true` produces
  no reasoning there. The `Qwen3.5-0.8B_dynamic_wi8_afp32` bundle reads
  `enable_thinking` but needs LiteRT-LM 0.20.0 or later, so it fails on the
  pinned 0.19.1 runtime. Use GGUF for Qwen3.5 thinking; Qwen3 and Gemma 4
  `.litertlm` bundles support thinking.

Inkling 1 and 2 have template fixtures for text, thinking and tool calling.
Inkling 2 Mini AD-IQ1_S passed text with separate reasoning on macOS arm64
CPU with llamadart-native v1.1.1-5. The same model passed still-image OCR
with its [matching Q8_0 projector](../guides/multimodal#inkling-2).
Inkling 2 Metal and Web qualification is pending.

## Vision and audio

GGUF vision and audio models require a matching projector (`mmproj`) file loaded
alongside the text GGUF. `.litertlm` multimodal bundles package and process
media inputs internally. See [Multimodal input](../guides/multimodal) and the
[Chat app example](../examples/chat-app).

## Speech, embeddings and decision models

Specialized engines and task formats live in their own guides, with runnable
demos in [Basic app](../examples/basic-app) and [Chat app](../examples/chat-app),
and scoped platform receipts in the
[Support matrix](../platforms/support-matrix) and
[Feature validation evidence](../maintainers/feature-validation):

- **Speech to text:** [Speech to text](../guides/speech-to-text) (GGUF
  `Qwen3-ASR`, `llama.cpp` multimodal PCM streaming, and `.litertlm` ASR
  adapters).
- **Text to speech:** [Text to speech](../guides/text-to-speech) (GGUF and
  companion/ONNX setups per TTS adapter).
- **Embeddings:** [Embeddings](../guides/embeddings) (`LlamaEngine` text
  embeddings with GGUF, and LiteRT-LM CPU multimodal embeddings with `.litertlm`).
- **Decision models:** [Decision models](../guides/decision-models)
  (`DecisionEngine` loads Laya with a GGUF backbone and a `.safetensors` head, or an LFM3 d1, vLLM d3, pplx-decider, Nemotron 3.5 Decision, or Clef-Flash GGUF).
- **Image generation (Preview):** [Image generation](../guides/image-generation)
  (`ImageGenerationEngine` loading compatible GGUF, `.safetensors`, and
  explicit-role `.ckpt`/`.pth`/`.pt` weights — separate from `LlamaEngine`).

## If a family behaves oddly

1. Render the prompt with `engine.chatTemplate(...)` and compare it with the
   model card.
2. Check which format was detected: `ChatTemplateEngine.detectFormat(template)`.
   Before offering tools, use `ChatTemplateEngine.toolCallsUnsupportedReason(format)`
   to check for a format-level refusal such as Harmony XML.
3. Inspect `await engine.capabilities`, and check the
   [Support matrix](../platforms/support-matrix) and
   [Feature validation evidence](../maintainers/feature-validation) for
   runtime-qualified combinations before debugging your own prompts.
4. Report the model repo and file in a
   [GitHub issue](https://github.com/leehack/llamadart/issues).
