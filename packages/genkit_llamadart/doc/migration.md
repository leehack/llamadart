# Migration guide

## Using llamadart 0.38

The adapter and DartPad example in this checkout accept llamadart 0.38.x.
Published genkit_llamadart 3.22.0 still requires core below 0.38.0.
Upgrade installed Apple runtime companions to the same minor as core.

- Code reading `ImageUpscalerParams.tileSize` must handle null. Null uses the
  host limit, exposed through `ImageUpscalerCapabilities.maxTileSize` after load.
- Image capability fakes need `supportedControlNetTypes`. Return an empty set
  when SDXL ControlNet Union is unavailable.
- Custom implementations of `DefaultModelDownloadManager` need
  `removePartialDownload(String cacheKey, {Duration? maxAge, String? cacheDirectory})`.
- When loading an image engine before registration, handle
  `LlamaUnsupportedException` for local Diffusers directories with unsupported
  UNet conditioning. Handle `LlamaImageOutOfMemoryException` through
  `LlamaInferenceException` or catch the subtype for allocation failures.
  See the [core migration guide](https://github.com/leehack/llamadart/blob/main/MIGRATION.md#037x---0380-apple-companions-and-image-apis)
  for affected tensors and fixed-seed output changes.

## Using llamadart 0.37

The adapter and DartPad example accept llamadart 0.37.x. Upgrade installed
Apple runtime companions to the same minor.

- Genkit's image model accepts native samplers `dpmpp2mSde`, `heun`, and
  `resMultistep`, and schedulers `ays` and `beta` on compatible models.
  Handle the new values in exhaustive switches.
- Image fakes implementing `ImageGenerationTask` need `previews`. Fakes
  implementing `ImageGenerationCapabilities` need `supportsSamplingPreviews`,
  `supportsCustomSigmas`, `supportsLocalDiffusersDirectories`,
  `supportedSamplers`, and `supportedSchedulers`. See the
  [core migration guide](https://github.com/leehack/llamadart/blob/main/MIGRATION.md#036x---0370-image-apis-gguf-state-and-litert-lm-web).
- Fakes implementing the re-exported `LlamaEngineCapabilities` need
  `supportsStateBytesPersistence`. Return `false` if unsupported. Fakes
  implementing core's `LlamaEngine` also need `stateSaveBytes` and
  `stateLoadBytes`.
- Implementations of the re-exported `LiteRtLmModelParams` need
  `enableVision`, `enableAudio`, `maxNumImages` and
  `maxVisionTokensPerImage`. Their `copyWith` overrides also need
  `clearMaxNumImages` and `clearMaxVisionTokensPerImage`. For WebGPU chat
  with encoded image or audio input, provide a custom
  `LlamaDartPlugin(runtimeFactory: ...)` runtime that reports its media
  capabilities and uses `LlamaBackend.withTextHistory()`. Opt in with
  `enableVision` or `enableAudio` and use a compatible bundle and
  `@litert-lm/core@0.21.0` or later. The default adapter runtime uses legacy
  Web chat, which has no direct media input.
- LiteRT-LM Web turns with no output and zero processed tokens now fail.
  Genkit generation reports `FinishReason.failed` with status `UNKNOWN`.
  The original `LlamaInferenceException` is available locally through
  `LlamaDartErrorCause.exception`. Warm-up throws the original exception.
  Set custom module pins to `@litert-lm/core@0.21.0` or later to surface
  runtime errors that older modules could drop.

## Using llamadart 0.36

This checkout supports llamadart 0.36.x. Upgrade installed Apple runtime
companions to the same minor.

- The adapter re-exports `GpuBackend`. Add an arm for `GpuBackend.rpc` in any
  exhaustive switches in your app.
- The Laya triage recipe expects Laya's complete JSON response. For LFM3 d1,
  use a schema that allows omitted `action` fields and omitted `confidence`
  on yes/no answers. Read yes/no confidence from `NoulAnswer.confidence`
  in Dart. `DecisionAnswer.actProbability`, `ChoiceOf.actProbability`, and
  `DecisionModel.head` can be null.
- Native LiteRT-LM in core 0.36 enforces `ToolChoice.required` when the
  runtime supports the turn. Core refuses requests it cannot constrain.
  Genkit keeps `required` on every turn of its tool loop. The same tool can
  run repeatedly, repeating side effects and exhausting `maxTurns` with
  `FinishReason.aborted` and no final answer. This occurred with Gemma 4 E2B.
  Use `ToolChoice.auto` throughout, or require a tool on the initial turn and
  switch to `auto` after the first result to allow further tool calls. Use
  `none` after that result only when the task forbids further tool calls. See
  the [tool-calling skill](../skills/genkit-llamadart-tool-calling/SKILL.md#require-a-tool-on-the-first-turn).
- The adapter's default LiteRT-LM Web route rejects active tools at the
  capability check even with `ToolChoice.auto`. LiteRT-LM Web paths with
  tool support in core accept `auto` for best-effort calls and refuse
  `ToolChoice.required`.
- Legacy LiteRT-LM Web chat refuses explicit `enableThinking: false`.
  Omit it to use the model's default.

## Using llamadart 0.35

This checkout supports llamadart 0.35.x. Upgrade any installed Apple runtime
companions to the same minor. Regenerate saved llama.cpp state from the
original prompt if it was written when automatic flash attention fell back to
disabled. Direct native loads of incompatible KV layouts report a
`LlamaStateException` with a KV layout mismatch.

## Using llamadart 0.32 through 0.34

The adapter in this checkout supports llamadart 0.32.x through 0.34.x. Upgrade
any installed Apple runtime companions to the same minor version as core.

## Using llamadart 0.28 through 0.31

Use genkit_llamadart 3.18.0 with llamadart 0.28.x through 0.31.x.
Upgrade any installed Apple runtime companions to the same minor version as
core.

## Using llamadart 0.27

The adapter in this repository supports llamadart 0.27.x. Upgrade any installed
Apple runtime companions to 0.27.x alongside core. See
[llamadart's migration guide](https://github.com/leehack/llamadart/blob/main/MIGRATION.md)
for the Apple companion and diffusion language model changes.

## Using llamadart 0.26

The adapter in this checkout supports llamadart 0.26.x. Upgrade any installed
Apple runtime companions to 0.26.x alongside core. See
[llamadart's migration guide](https://github.com/leehack/llamadart/blob/main/MIGRATION.md#025x---0260-llamacpp-v111-runtime-and-apple-companions)
for the native runtime and Apple companion requirements.

## Using llamadart 0.24 or 0.25

Use genkit_llamadart 3.15.0 when moving to llamadart 0.24 or 0.25.
Upgrade any installed Apple runtime companions to the same minor version as
llamadart. If you request an NPU explicitly, review the request validation,
placement and streaming changes in
[llamadart's migration guide](https://github.com/leehack/llamadart/blob/main/MIGRATION.md).

## Upgrading to llamadart 0.21

The adapter requires llamadart 0.21.0 or newer within its declared dependency
range. Flutter iOS and macOS apps must use runtime companions at the same minor
version as llamadart. See
[llamadart's migration guide](https://github.com/leehack/llamadart/blob/main/MIGRATION.md).

## Upgrading to llamadart 0.20

The adapter requires llamadart `^0.20.6`. Flutter iOS and macOS apps must use
matching `^0.20.0` runtime companions. Genkit 1.0, Schemantic 1.0, the Dart
3.12 minimum and the adapter API are unchanged. See
[llamadart's migration guide](https://github.com/leehack/llamadart/blob/main/MIGRATION.md).

## Upgrading to llamadart 0.19

This adapter release requires llamadart `^0.19.7`. Genkit 1.0, Schemantic 1.0,
the Dart 3.12 minimum and the plugin API are unchanged. Flutter iOS and macOS
apps must use matching `^0.19.0` runtime companions. See
[llamadart's migration guide](https://github.com/leehack/llamadart/blob/main/MIGRATION.md).

## Upgrading to llamadart 0.18

The current plugin requires llamadart `^0.18.0`. Genkit 1.0, Schemantic 1.0,
the Dart 3.12 minimum and the plugin API are unchanged. Flutter iOS and macOS
apps must use matching `^0.18.0` runtime companions.

Native LiteRT-LM now uses runtime v0.19.0 and refuses macOS older than 14 (or
a version it cannot verify) on Apple silicon; initial text LoRA adapters remain
unsupported there. See
[llamadart's 0.18 migration notes](https://github.com/leehack/llamadart/blob/main/MIGRATION.md).

## Upgrading to llamadart 0.17

The current plugin requires llamadart `^0.17.0`. Genkit 1.0, Schemantic 1.0
and the Dart 3.12 minimum are unchanged. Flutter iOS and macOS apps must use
matching `^0.17.0` runtime companions.

Structured output parses as llamadart's engine parses its final message, through
`ChatTemplateEngine.parseRendered`. After a template that opens no thought,
such as the stock Seed-OSS one, a reply has a thought only when it starts with
`<seed:think>`, as in llama-server; a stray `</seed:think>` stays in the
content, which then fails JSON validation. With thinking off, Qwen3.5 closes
the thought in the prompt, so a reply of `<think>…</think>{...}` is content and
fails JSON validation too, instead of returning reasoning and the JSON.

## Upgrading to llamadart 0.16

The current plugin requires llamadart `^0.16.0`. Genkit 1.0, Schemantic 1.0
and the Dart 3.12 minimum are unchanged. Flutter iOS and macOS apps must use
matching `^0.16.0` runtime companions.

Core 0.16 rejects `ModelParams` fields the model's runtime would ignore, such
as `liteRtLm*` fields on a GGUF model, instead of dropping them. The
`liteRtLm*` arguments are deprecated: use `LiteRtLmModelParams` for LiteRT-LM
and `LlamaCppModelParams` for GGUF-only settings such as batch sizes. Both are
exported from `package:genkit_llamadart/genkit_llamadart.dart`.

Generation controls decoded from JSON now carry
`SpeculativeDecodingConfig.draftMicroBatchSize` as `draftMicroBatchSize`.

## Upgrading to llamadart 0.15

The current plugin requires llamadart `^0.15.0`. Genkit 1.0, Schemantic 1.0
and the Dart 3.12 minimum are unchanged.

Flutter iOS and macOS apps must use matching `^0.15.0` runtime companions:
`llamadart_llama_cpp_flutter`, `llamadart_litert_lm_flutter`, and, for image
generation, `llamadart_stable_diffusion_flutter`. Core and companions now share
the same minor version; pub rejects mismatched minors. The 0.15 upgrade
crosses 0.14's native ABI
break: native v0.6.0 and older overrides are incompatible. Use the matching
v0.7.0-1 llama.cpp runtime and upgrade every Apple companion to 0.15.x.
LiteRT-LM native is v0.18.0-2; Web llama.cpp defaults to bridge v0.1.65.
See the [0.15 release notes](https://pub.dev/packages/llamadart/versions/0.15.0/changelog).

Raw response schemas now reject unsupported or shadowed assertions before
inference. Handle typed unsupported/argument errors when supplying custom
schemas or WebGPU options. Requalify application-specific tool/JSON requests
and native prompt caches against the new runtime; previous 0.13 measurements
in this documentation remain historical evidence.

## Upgrading to 3.0 (Genkit 1.0)

Version 3.0.0 requires Dart 3.12, Genkit 1.0, llamadart 0.11.1, and
Schemantic 1.0. For applications using the previous dependency versions:

- Put the output type first in explicit generation type arguments:
  `ai.generate<T, LlamaDartGenerationConfig>(...)` and
  `ai.generateStream<T, LlamaDartGenerationConfig>(...)`.
- Replace `GenerateResponseHelper<T>` with `GenerateResult<T>`, including
  explicit types for results returned by `prepared.warmUp<T>(ai)`.
- Use `ToolChoice.auto`, `ToolChoice.required`, or `ToolChoice.none` for
  Genkit's `toolChoice`; use `StatusCode.invalidArgument` and other
  lowerCamelCase status values when checking errors.
- Replace `ai.embedMany(...)` with `ai.embed(...)` for multiple documents.
- Define custom Schemantic JSON schemas with plain maps instead of `$Schema`.
- Use `ModelParams(device: ComputeDevice.cpu)` (or `auto`, `gpu`, or `npu`)
  for device selection. The deprecated `LiteRtLmBackendPreference` export
  has been removed; replace it with `ComputeDevice`.
- Use `genkit_otel` 0.2.0 or newer with Genkit 1.0.
- Flutter Apple apps using runtime companions must upgrade them alongside
  llamadart: core 0.11.1 pairs with `llamadart_llama_cpp_flutter` 0.0.21
  and `llamadart_litert_lm_flutter` 0.0.13. See the
  [llamadart 0.11.1 installation notes](https://pub.dev/packages/llamadart/versions/0.11.1#install)
  for the matching runtime packaging.

## Upgrading to 2.0

Version 2.0 requires Dart 3.12, Genkit 0.17, llamadart 0.9, and Schemantic
0.2.3. When upgrading from 1.x (Genkit 0.13–0.15):

- Return `ToolResult.response(value)` from tool callbacks; see
  [Tool calling](usage.md#tool-calling).
- Check generation results for `failed` or `aborted` finish reasons, and
  optionally pass Genkit cancellation tokens; see
  [Lifecycle and cancellation](usage.md#lifecycle-and-cancellation).

See the [changelog](../CHANGELOG.md) for the full list of changes.
