---
name: llamadart-chat-streaming
description: >-
  Use when generating text with llamadart: choosing between engine.generate,
  engine.create and ChatSession, streaming content and thinking deltas,
  managing chat history and context, cancelling generation, or producing
  structured JSON output.
---

# Chat and streaming with llamadart

With a llama.cpp runtime older than ggml `0.28.0` (llamadart-native
`v0.8.0`), native Android Vulkan Qwen3.5 (`general.architecture=qwen35`) on a
GPU with a subgroup size below 32 other than 8 permits only ordinary text with
`microBatchSize` unset or `1..8`; media, speculation and embeddings are typed
unsupported (#948). The bundled runtime lifts this. Probe loaded-model
modalities and speculative strategies before offering them.

## Guidelines

- For native llama.cpp diffusion GGUFs (LLaDA, LLaDA-MoE, Dream, RND1), check `supportsDiffusionGeneration` and call `generateDiffusion(prompt, params: DiffusionGenerationParams(...))` with llamadart-native v1.2.0-6+ and diffusion ABI 1. Render a chat prompt with `chatTemplate` first if needed. Replace displayed text with each update, and use `isFinal` to identify the final text. Autoregressive generation and next-token scoring throw `LlamaUnsupportedException`. WebGPU bridge assets v0.1.117+ refuse autoregressive generation, next-token scoring, token prompts and infill on these models.
- Android LiteRT-LM NPU streams after observed participation with turn-progress ABI 1 (`v0.20.0-2`). Older runtimes hold until completion.
  Failed admission or missing terminal participation raises `LlamaUnsupportedException`. Cancel or failure preserves emitted text.
  A Dart stop match truncates early NPU text while native generation drains to EOS or a limit for final verification.
  Read `generationLiteRtLmNpuPlacement(stream)` after the original stream ends. A settled NPU request with no native send can report `turn: none` and `turnId: null`. Use `(await engine.getLoadReport())?.liteRtLmNpuPlacement` for admission and the latest context turn.
  A rejected overlap retains the active turn and ID. Before downloading a Tensor G6 bundle, call `probeLiteRtLmNpuDispatch()` to check placement ABI, dispatcher delivery, API 36+, and non-`BP2A` firmware.
  The probe reports `hasResolvedSettingsAbi: true` when the runtime supports placement ABI 1 and optional resolved-settings ABI 1 (`v0.20.1-1`+). Read `resolvedSettings` for executor configuration and `npuMetadataMissing` in load adjustments for cached bundles lacking metadata.
  Load the compiled Gemma 4 E2B bundle with `LiteRtLmModelParams(device: ComputeDevice.npu)`.
  For a dispatcher in a separate readable SplitCompat directory, set the same `dispatchLibDir` on the probe and model params.
  An unfinished app-private Tensor attempt marker refuses subsequent loads for the same model and firmware. Use a persistent app-private `cacheDir` if supplied, and set `retryUnfinishedNpuAttempt: true` on
  `LiteRtLmModelParams` only for a deliberate retry that can fault again. For opt-in Android arm64 GGUF Hexagon HTP (`hexagon` sidecar),
  follow the [Android NPU setup guide](https://llamadart.leehack.com/docs/next/guides/android-npu), call `probeLlamaCppHexagon()` and pass `LlamaCppModelParams(device: ComputeDevice.npu, hexagonAssetsDir: ...)`.
- For experimental Linux x64 GGUF OpenVINO NPU, bundle `openvino`, call `probeLlamaCppOpenVino(cacheDir: ...)` and use `LlamaCppModelParams(device: ComputeDevice.npu, openVinoCacheDir: ...)`. Intel hardware qualification is pending.
- With Gemma 4 tools enabled, ordinary prose before a loose JSON call can
  stream immediately. A potential JSON tool suffix is held while it is ambiguous.
- At a backend-reported length cutoff, LFM `chunk.partialToolCalls` and collected
  `reply.partialToolCalls` hold raw named-call diagnostics from an unfinished
  envelope, in order. `function.arguments` preserves exact Python/JSON text,
  including unfinished syntax; never decode it as typed arguments, execute it
  or append it to history. `completion.message`, sessions and automatic loops
  exclude diagnostics. All executable calls remain withheld at length.
  Natural EOF/cancellation expose no diagnostics and retain existing policy;
  none/parsing-disabled output stays literal.
- Check `supportsContextShift` on native llama.cpp before passing `GenerationParams(maxTokens: 4096, contextShift: ContextShift(keepTokens: -1))`.
  Prompts must fit. A shift drops old unkept tokens and forces full prompt evaluation next time.
  Media, speculation, infill, unshiftable memory, WebGPU and LiteRT-LM throw `LlamaUnsupportedException`.
- Pick the entry point by who owns history:
  - `ChatSession.create(parts)` applies the system prompt, appends both turns
    and trims history to `maxContextTokens` (default: `engine.getContextSize()`).
    Partitioned llama.cpp KV makes it and `LlamaLoadReport.contextSize` per-sequence.
  - `engine.create(messages)` when the app owns the transcript (servers,
    one-shot tasks, edited or persisted histories). Pass the full message list
    every call and append the assistant reply yourself.
  - `engine.generate(prompt)` only for an already-rendered raw prompt; it skips
    the chat template, except on LiteRT-LM Web, which sends the prompt as one
    user turn through the bundle's template (`@litert-lm/core@0.21.0` has no
    raw streaming route), so never pass it a `chatTemplate()`-rendered prompt.
  - `engine.generateFromTokens(ids)` for exact vocabulary IDs on native
    llama.cpp decoder-only GGUFs (`supportsTokenPromptGeneration`); add any BOS
    yourself and tokenize untrusted text with `parseSpecial: false`. To measure
    prefill, set `GenerationParams(maxTokens: 0, reusePromptPrefix: false)` and
    read `getPerformanceContext().promptEvalTokens` after draining. Speculation,
    Web and LiteRT-LM throw `LlamaUnsupportedException` for both.
  - `engine.generateInfill(prefix:, suffix:)` for FIM completion on native
    llama.cpp decoder-only FIM GGUFs (`supportsInfill`). Speculation, Mirostat,
    `GenerationParams.grammar`, Web and LiteRT-LM throw
    `LlamaUnsupportedException`.
- Opt in with the portable `LlamaBackend.withTextHistory()` factory, or the
  direct Web `LiteRtLmBackend.withTextHistory()` factory, for ordered
  system/user/assistant text through
  `engine.create` and `ChatSession` when the loaded runtime's preface/history
  API probe passes; check `supportsMultiTurnChat` after loading. Each request
  opens a fresh conversation and supplies its transcript once. Assistant reasoning
  replays only with an assistant tool call. Use a Web-compatible `.litertlm` bundle.
  Default/direct constructors retain legacy single-user-text routing and subclass
  hooks. On this Web path, `ToolChoice.required`, `parallelToolCalls`,
  tool-result `content`, media and user/system thinking parts, a final assistant/system
  message, custom templates, `enableThinking: false`, template kwargs and explicit
  template clocks throw `LlamaUnsupportedException`. Model-default thinking stays
  unchanged. Old runtimes reject history/system input and retain one-user-text
  completion. Budget trimming uses a full-transcript UTF-8 estimate because
  the JS tokenizer/template count is unavailable; accounting JSON is not sent
  as a replacement model prompt. Manual tool calling uses the same path when
  `supportsToolCalling` is true (see the `llamadart-tool-calling` skill);
  media and template controls stay unavailable.
- For reproducible Dart-rendered template dates, use
  `TemplateTimeChatSession(engine, templateNow: DateTime.utc(2026, 1, 2))`.
  Each listened request snapshots the value before budget rendering and
  generation. A change affects the next request (including a tool-loop round);
  `reset()` keeps the setting and `null` restores the normal clock.
  Runtime-owned LiteRT-LM templates retain their runtime clock.
- Embedded and custom Jinja templates accept `\xHH` string escapes;
  `\x00` matches NUL, and `\\x41` preserves literal `\x41`. A malformed
  escape raises `LlamaException` naming the template source. A valid template
  also needs a runtime that supports the model architecture.
- `engine.createTask(messages)` and `engine.generateTask(prompt)` start eagerly
  and expose `events`, `done`, `result` and `cancel()`. They borrow the engine.
  Events buffer for late or paused listeners. Call `task.cancel()` and await
  `task.done` to stop generation and finish cleanup. Cancelling the events
  subscription only stops observation. `done` always returns a state and
  `partialResult`. Attach an error handler when reading `result`, which throws
  on cancellation, generation failure or cleanup failure.
- The original generation APIs return a `Stream`. Read `chunk.text` for answer text and
  `chunk.thinking` for reasoning (empty strings when a chunk has none), and
  render the channels separately. `chunk.finishReason` is a typed
  `LlamaFinishReason` (`stop`, `length`, `toolCalls`) on the final chunk only.
  On native llama.cpp and LiteRT-LM a cancelled generation usually still ends
  with `stop`; on WebGPU `cancelGeneration()` can surface as a generation
  error. `ChatSession` cancellation before any reply content instead throws
  `LlamaStateException` and rolls back the turn, including structured JSON.
  Track cancels in the code that issues them.
  On LiteRT-LM Web, after a cancel request, a `CANCELLED` code or the exact
  message `Task cancelled` ends the stream normally. Keep its error handler
  for other failures reported as `LlamaInferenceException`.
- Ministral-format replies stopped inside a leading `[THINK]` block without
  `[TOOL_CALLS]` keep the unfinished thought in `thinking`, including after
  cancellation or a token limit. A normal end under `ToolChoice.required` still
  throws `LlamaInferenceException` when the required call is missing.
- To wait for the whole reply, use `await stream.text()`, or
  `await stream.collect()` for a `LlamaCompletion` with `text`, `thinking`,
  assembled `toolCalls`, `finishReason`, `usage` and an assistant `message`.
  `engine.complete(messages)` and `session.send('...')` are one-shot
  shorthands; `stream.textDeltas()` yields only non-empty text deltas.
- Native llama.cpp `maxParallelGenerations: N` splits `contextSize` across `N`
  slots (default `1`). A positive size below `N` throws `LlamaArgumentException`.
  When uncancelled runs fill the slots, new requests throw `LlamaStateException`; queue them in app code.
- On native llama.cpp, await text-to-speech (including cancellation) before
  using the same context for generation, embeddings, scoring, state save/load
  or LoRA changes. Overlap throws `LlamaStateException` from speaker-reference
  loading through synthesis cleanup and preserves the active request's counters.
- Stop generation with `engine.cancelGeneration()`, or by cancelling the stream
  subscription (including `break` out of `await for`), which also stops the
  backend. Keep a `StreamSubscription` in UI code so a Stop button can cancel
  it.
- After a native LiteRT-LM image-chat cancellation, the next request
  reinitializes the native engine after pending work settles. This also applies
  to a late cancellation after an image turn has finished, so expect the next
  request to pay initialization cost. The public engine and model stay loaded.
- Native llama.cpp and LiteRT-LM report `getPerformanceContext() == null`
  after a queued generation is cancelled before it runs, including a request
  already sent to the LiteRT-LM worker. LiteRT-LM validation failures,
  llama.cpp option-validation failures before its counter reset, and failed
  dispatches also invalidate counters. On native llama.cpp, generation,
  embedding (the whole batch), scoring and text-to-speech reset counters
  before execution and restore diagnostics for only that request. Request
  validation failures in the native worker leave diagnostics unavailable;
  rejections during active text-to-speech preserve its counters. Argument
  checks that fail before dispatch leave them unchanged. Native token counts retain llama.cpp's
  minimum of one; embedding and scoring report `0` ms timings. LiteRT-LM recovers counters on generation.
  After an early cancellation, pending or failed embedding, scoring and speech
  calls keep diagnostics unavailable, including calls started before cancellation.
  Generation dispatch restores availability immediately; embedding, scoring and
  speech restore it only on success, using the backend's counter semantics.
  Web backends always
  return `null` diagnostics. Reloaded contexts keep their own counter availability. Treat null as
  unavailable diagnostics for the cancelled or unsent request.
- For native Qwen3-0.6B, use the corrected litert-community artifact at revision
  `e6687177e00897731e7716267eebd4eba0dde7c2` (613,722,264 bytes), SHA-256
  `c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108`.
  The legacy tokenizer can render emoji as `ĠðŁĺĬ`. Both files are named
  `Qwen3-0.6B.litertlm`. Download and verify the corrected revision, unload the
  old model, and replace the cached file or update the load path before
  reloading. Preserve literal user text. Native CPU and Apple Metal GPU
  have exact Unicode checks. Qualify physical mobile and browser routes separately.
- Always set `GenerationParams.maxTokens`. Pass `enableThinking: false` to
  `engine.create` when reasoning output is not wanted; a `<think>` block a
  DeepSeek V3.1, Qwen3, QwQ or Qwen3.5 model still writes then stays in
  `chunk.text`, as in llama-server. Templates that open the thought even with
  thinking off (StepFun3.5-Flash, DeepSeek R1 distills, MiniMax M2, Nemotron
  Nano v2) stream no `chunk.text` until `</think>` or `<think>` arrives or the
  reply ends, so a thought the model still writes never reaches it; StepFun
  also stops waiting at `<tool_call>`, and Cohere2 MoE waits likewise for a
  thinking tag, `<|START_TEXT|>` or `<|START_ACTION|>`. The thought is the
  text before the first `</think>` as written, a repeated `<think>` included.
  When the prompt opens no thought, most formats stream
  only a thought that starts the reply as `chunk.thinking`; a `</think>`
  before any `<think>` and thinking tags later in the reply stay in
  `chunk.text`, as in llama-server. MiniMax M3 requires the tag at the exact
  reply start and preserves tag fragments in the visible body across chunks.
  A boolean `enable_thinking` or `thinking` in
  `chatTemplateKwargs` overrides it, as in llama-server, and every chat
  template receives the result as `enable_thinking`. A template's own
  setting in `chatTemplateKwargs`, such as `reasoning_effort` (Hy3, Cohere2
  MoE) or `thinking_mode` (MiniMax M3), wins
  over the value derived from `enableThinking`, but with `enableThinking:
  false` llamadart still closes a thought that setting opens. Native LiteRT-LM
  identifies Gemma 4 and Qwen 3 from metadata if no filename matches. Declared
  Gemma 4 overrides Gemma 2, 3, and 3n names. A Gemma 4 name yields to another
  declared family, using Qwen 3 reasoning markers for Qwen 3 or plain content.
  Gemma 4 streams reasoning in `chunk.thinking` with its native template.
  The canonical bundle template or override also identifies Qwen 3. For
  legacy bundles, keep `Qwen3` in the filename or set
  `ModelParams(chatTemplate: liteRtLmQwen3ChatTemplate)`. The accessor in
  `package:llamadart/llamadart.dart` tracks the installed version. Renaming
  can yield empty content with thinking disabled. Generic thinking markers
  cannot identify a family. Web `@litert-lm/core@0.21.0` rejects the
  override at load with `LlamaUnsupportedException`.
  Other families keep native templates and adapters, including for media.
  Their overrides drive Dart-side metadata and parsing.
- Gate `penalty`, `presencePenalty` and `thinkingBudget` on
  `await engine.capabilities` (`supportsPenalty`, `supportsPresencePenalty`,
  `supportsThinkingBudget`); an unsupported value throws
  `LlamaUnsupportedException`. Native LiteRT-LM penalties count only the
  tokens of the current send, leave the default `penalty` unapplied and
  reject values below `1.0`. Its thinking budget applies to `engine.create`
  on bundles with a thinking channel (Gemma 4), closes that channel with the
  bundle's own marker, and rejects `0`, `forcedMessage` and speculative
  decoding. Min-P stays unsupported there. With no `endTag`, K2 Horizon can
  stop counting at `<ifm|tool_calls>` and Qwen3-Coder XML or Ling 3 at
  `<tool_call>`. `engine.create` uses K2 Horizon's rendered effort tags.
  It drops the opener as a budget end for K2 Horizon and Ling 3 when an eager
  grammar stays applied through the thought. A paused lazy grammar receives the
  opener once on an exact `word`, `pattern`, or `patternFull` trigger match,
  including in raw `engine.generate` with a format-resolved budget.
  Eager replay is bound to the Qwen3-Coder XML or Ling 3 tool grammar at
  `root` selected by `engine.create`. Multiple ends require llamadart-native
  `v1.0.0-4` or WebGPU assets `v0.1.87+` with `thinkingBudgetMultiEnd`.
  `supportsThinkingBudget` reports basic support. An explicit `endTag` uses one end.
- Check `samplerControls` for `SamplerControl.adaptiveP`. Use `adaptiveTarget` from 0 to 1 with
  positive `temp` and a truncation sampler such as `minP`. `adaptiveDecay` ranges from 0 to 0.99.
  Disable with `adaptiveTarget: -1` and `adaptiveDecay: 0.9` (both defaults). Adaptive-p excludes Mirostat.
- Check `(await engine.capabilities).samplerControls`. Native llama.cpp adds
  `frequencyPenalty` and `penaltyLastN` (64 by default, -1 for full context, 0 to disable).
  Web assets v0.1.104+ can report logit bias, DRY, `typicalP`, `topNSigma`, XTC
  (`xtcProbability`, `xtcThreshold`), dynamic temperature (`dynatempRange`,
  `dynatempExponent`) and Mirostat (`mirostat` 1 or 2, `mirostatTau`, `mirostatEta`).
  To disable XTC, dynamic temperature or Mirostat,
  set `xtcProbability`, `dynatempRange` or `mirostat` to 0 and restore its tuning
  defaults (`xtcThreshold: 0.1`, `dynatempExponent: 1`, or `mirostatTau: 5, mirostatEta: 0.1`).
  Mirostat replaces top-K, top-P and min-P and throws `LlamaArgumentException` without positive `temp`.
  Dynamic temperature needs `temp - dynatempRange` of at least 0.01 as a 32-bit float. It throws
  `LlamaUnsupportedException` with a grammar, thinking budget, `ignoreEos` or
  a banned token (`-infinity` `logitBias`). Native also refuses it with model-suppressed tokens.
  DRY (`dryMultiplier` above 0, up to 100) penalizes tokens extending a repeat of at least
  `dryAllowedLength` tokens (default 2) in the last `dryPenaltyLastN` tokens (default 64), including
  the prompt. The window is capped at the actual context size and must exceed `dryAllowedLength`.
  DRY subtracts `dryMultiplier * dryBase ^ (length - dryAllowedLength)` from the logit. Text after a
  `drySequenceBreakers` entry (default newline, `:`, `"` and `*`) starts a new repeat.
  DRY runs after penalties and before grammar (including tools or `responseFormat`) or thinking budget.
  It works with Mirostat. For token bans or runtime suppression, validation uses candidate count,
  DRY window and temperature. With grammar or thinking budget it assumes one candidate. If no finite
  candidate is guaranteed, it throws `LlamaArgumentException` naming `dryMultiplier` before decoding.
  The defaults pass. `dryMultiplier: 0` ignores the other DRY fields.
- Native llama.cpp checks candidates progressively for eligible strict grammars
  across vocabulary sizes (`v1.1.0-5` `top_k_p` -> `v1.1.0-3` `top_k` -> raw grammar). With `temp <= 0` and typical sampling, XTC and dynatemp disabled,
  it checks the highest-logit candidate at any `topK` before progressive
  fallback. Stochastic requests with `topK` `1..128` and/or `topP` in `(0, 1)`
  (plus `minP` with `topK`; `typicalP < 1` limits to `topK` `1..128`) certify
  progressively on `v1.1.0-5` (`topK` `1..64` on `v1.1.0-3`), keeping bit-exact
  seeded parity, including eligible requests with DRY, thinking budgets or `topLogprobs`.
  Adaptive-p and stochastic requests with `topK > 128` or no truncation use the full scan.
- Check `supportsTokenLogprobs` before setting `GenerationParams(topLogprobs: n)`
  (0 to 20) on native llama.cpp or WebGPU with compatible v0.1.112+ assets.
  Logprobs describe the raw distribution before logit bias, penalties, grammar and
  temperature, so the sampled token can be outside `top`. Read them from
  `chunk.choices.first.logprobs` (the tokens that arrived since the previous
  chunk, which can lead the chunk's text), `LlamaCompletion.logprobs`, or
  `rawTokenLogprobs(stream)` for `generate`. Use the stream for stop-trimmed text.
  Speculative decoding and LiteRT-LM throw `LlamaUnsupportedException`. Opt-in WebGPU
  logprobs use raw bytes for stop matching.
- Native llama.cpp throws `LlamaArgumentException` before decoding for a
  non-finite `temp`, `topP`, `minP`, `penalty` or `presencePenalty`, a `penalty`
  outside 0.001-100, a `presencePenalty` outside -100-100, or a positive `temp`
  outside 0.000001-1000000.
- Check `supportsIgnoreEos` after loading. `GenerationParams(ignoreEos: true)`
  suppresses end-of-generation tokens. Token/context limits, stop sequences
  and cancellation still apply. Web bridge v0.1.97+ supports target suppression
  when the core reports `ignoreEos`. Pinned native drafts honor it and `logitBias`.
  A nonempty grammar, including tool-call grammars (`ToolChoice` other than
  `none`) and `responseFormat` grammars, throws `LlamaUnsupportedException`.
- Read optional `usage` on the final chat chunk, `rawGenerationUsage(stream)` after raw text, token prompt or infill EOF,
  or `(await task.done).usage` for `generateTask`. Engine cancellation can preserve partial usage after backend EOF.
  Early subscription cancellation, failure and missing backend counters yield null.
- Native LiteRT-LM `v0.20.1` counts rendered history and excludes native end sequences. TTFT measures the first streamed
  text, without cached prompt counts. Completion counts include text a Dart stop sequence truncates. Web returns null usage.
- `chunk.model` is the last path segment of the model source (`qwen.gguf`),
  without directories or hosts, or `llama_model`. Compare it with the file
  name, and set your own model id on OpenAI-compatible responses: a URL whose
  last segment is a token reports that token (unless it repeats the URL's
  userinfo credential). LiteRT-LM Web omits a URL-derived name when its decoded
  basename contains URL delimiters, preventing encoded query text from becoming
  model metadata.
- For strict JSON, use `LlamaStructuredOutput` with
  `engine.createStructuredJson`; it constrains decoding and validates the
  final output. Native LiteRT-LM supports Qwen3 (canonical text template) and
  Gemma 4 (bundle template) on macOS/iOS arm64 CPU and GPU (Gemma 4 cannot
  create an iOS GPU engine) the Android arm64 CPU and GPU, the Linux x64
  and Windows x64 CPU and GPU, and the Linux arm64 CPU after provider admission (other
  hosts, accelerators and NPU throw; per-host model evidence is in the
  structured-output guide), for schemas that both the GBNF converter and LiteRT-LM's
  LLGuidance enforce (nested objects, arrays, `$ref`, `anyOf`, anchored
  patterns, `uuid`/`date` formats, bounds); `oneOf`, other formats, open tuples
  and the other differences listed in the structured-output guide throw
  `LlamaUnsupportedException` naming the schema path. Gemma 4 may think first;
  other families need `enableThinking: false`. Qwen3-0.6B and Gemma 4 E2B have
  model-backed qualification. It rejects tools/media/custom templates/speculation/caller stops; GBNF remains unsupported. Web LiteRT-LM
  rejects strict schemas. `session.createStructuredJson(parts, output:)`
  does the same within a `ChatSession`. Runtimes without either enforcement path throw `LlamaUnsupportedException` before generating. A raw
  `responseFormat` map must be `{'type': 'json_object'}`,
  `{'type': 'json_schema', 'json_schema': {'schema': ...}}`, where
  `json_schema` may also hold `name`, `description` and `strict`, or
  `{'type': 'text'}`; a `null`-valued key counts as absent, and any other type
  or key throws. Harmony applies the schema in `final` after optional `analysis`.
  Raw and typed schemas reject unsupported assertions (number bounds, formats other
  than uuid/uuid1–uuid5/date/time/date-time, multipleOf, uniqueness/contains, property/dependency
  constraints, conditionals, unevaluated keywords, additionalItems and dynamic/recursive
  references), shadowed siblings and length/item bounds above 2000 with a schema path.
  Exceptions: `uniqueItems: false`, `minProperties: 0` and integer `multipleOf: 1`
  are trivial and accepted. UUID aliases use the same lexical rule as uuid, with
  uppercase hex allowed. Bounded arrays do not require items; their elements can
  be any JSON value. Negative integer maxima reject leading-zero JSON.
  GBNF and parse count Unicode scalar values for `minLength` and `maxLength`. GBNF `char` rejects unpaired surrogates, as does parse for string-schema values except exact matches to an `enum` or `const` literal on that schema or required through `allOf` or `$ref`.
  Integer bounds, compatible fixed tuples (`items: [...]` or `prefixItems`),
  additive allOf object merges and enum intersections are supported. Object
  merges ignore annotation-only components. AllOf primitive/nested/union
  components, annotation-only components outside an object merge, duplicate
  properties and constrained additional properties are rejected. Annotations and unknown vocabulary are
  ignored as constraints; refs must target schema positions. Unused $defs and
  definitions are ignored; referenced entries are validated. See MIGRATION.md
  for combination, integer-range and upstream suffix limits. Nonempty annotation-only
  untyped schemas accept any value; `{}` keeps its object grammar. JSON nesting,
  including annotation payloads, is limited to 128 containers. A `ChatSession` turn that throws this way, or fails or has
  its subscription cancelled before any reply content, removes its user
  message from `session.history`; empty terminal chunks are not content.
  Generation cancellation before content throws `LlamaStateException`.
  One stopped later keeps the partial reply as the assistant turn only if
  the session has not reset and its initiating message remains. A history
  edit during context preparation throws `LlamaStateException`. Do not parse partial stream chunks as JSON.
- `session.reset()` clears history (`keepSystemPrompt: false` also clears the
  system prompt). `session.addMessage(...)` restores saved history.
- Reply text keeps whitespace the model ended it with (`reply.text` can end
  in `\n`, also before a stop sequence); `trimRight()` it before an exact
  comparison. `session.history` stores the assistant turn without it.
- Use `engine.getTokenCount(text)` for text. Native llama.cpp `ChatSession`
  counts projected image/audio tokens, including tool results. It throws
  `LlamaUnsupportedException` before dispatch if those counts are unavailable.

On Web, with bridge assets `v0.1.89+`, catch
`LlamaModelUnloadedException` to prompt a fresh model load after a direct
WebAssembly core abort. Load any required projector, draft model or LoRA
adapters again before retrying. The worker runtime normally restores its
model automatically. For browser cache prefetch, use HTTP(S) endpoints
that always return non-empty model bytes and contain no credentials.

## Examples

Multi-turn chat with cancellation:

```dart
import 'dart:async';

import 'package:llamadart/llamadart.dart';

Future<String> ask(ChatSession session, String question) async {
  final LlamaCompletion reply = await session.send(
    question,
    params: const GenerationParams(maxTokens: 256, temp: 0.7),
  );
  return reply.text;
}

Future<void> chat(LlamaEngine engine) async {
  final ChatSession session = ChatSession(
    engine,
    systemPrompt: 'You are concise.',
  );
  print(await ask(session, 'What is quantization?'));
  print(await ask(session, 'Give one downside of it.'));

  final Timer timeout = Timer(
    const Duration(seconds: 10),
    engine.cancelGeneration,
  );
  try {
    print(await ask(session, 'Write a long story.'));
  } finally {
    timeout.cancel();
  }
}
```

Stateless completion that separates reasoning from the answer:

```dart
import 'package:llamadart/llamadart.dart';

Future<void> explain(LlamaEngine engine) async {
  final List<LlamaChatMessage> messages = [
    const LlamaChatMessage.fromText(role: LlamaChatRole.system,
        text: 'Answer in one paragraph.'),
    const LlamaChatMessage.fromText(role: LlamaChatRole.user,
        text: 'Explain top-p sampling.'),
  ];

  LlamaCompletionChunk? last;
  await for (final chunk in engine.create(
    messages,
    params: const GenerationParams(maxTokens: 512, topP: 0.95),
  )) {
    if (chunk.thinking.isNotEmpty) print('[thinking] ${chunk.thinking}');
    if (chunk.text.isNotEmpty) print(chunk.text);
    last = chunk;
  }

  print(last?.usage?.totalTokens);
}

Future<void> measureRaw(LlamaEngine engine, String prompt) async {
  final stream = engine.generate(prompt);
  await stream.drain<void>();
  print(rawGenerationUsage(stream)?.totalTokens);
  print((await engine.generateTask(prompt).done).usage?.totalTokens);
}
```

Structured JSON with typed decoding:

```dart
import 'package:llamadart/llamadart.dart';

class Ticket {
  Ticket(this.priority, this.category);

  final String priority;
  final String category;

  static Ticket fromJson(Map<String, dynamic> json) =>
      Ticket(json['priority'] as String, json['category'] as String);
}

Future<Ticket> classify(LlamaEngine engine, String text) {
  final LlamaStructuredOutput<Ticket> output =
      LlamaStructuredOutput<Ticket>.jsonSchema(
        schema: const {
          'type': 'object',
          'properties': {
            'priority': {
              'type': 'string',
              'enum': ['low', 'medium', 'high'],
            },
            'category': {'type': 'string'},
          },
          'required': ['priority', 'category'],
          'additionalProperties': false,
        },
        decoder: Ticket.fromJson,
      );

  return engine.createStructuredJson(
    [
      LlamaChatMessage.fromText(
        role: LlamaChatRole.user,
        text: 'Classify this ticket: $text',
      ),
    ],
    output: output,
    params: const GenerationParams(maxTokens: 96, temp: 0),
  );
}
```

Fill-in-the-middle infill completion:
```dart
import 'package:llamadart/llamadart.dart';
Future<String> infill(LlamaEngine e) => e.generateInfill(
  prefix: 'int add(int a, int b) {\n  ',
  suffix: '\n}\n',
  extraContext: const [LlamaInfillContextChunk(filename: 'a.dart', text: '// sum\n')],
  pattern: LlamaInfillPattern.prefixSuffixMiddle,
  params: const GenerationParams(maxTokens: 32, temp: 0),
).join();
```
## More

- Generation and streaming: https://llamadart.leehack.com/docs/guides/generation-and-streaming
- First chat session: https://llamadart.leehack.com/docs/getting-started/first-chat-session

## Inspect length-cutoff diagnostics

```dart
import 'package:llamadart/llamadart.dart';

void inspectPartialCalls(LlamaCompletion reply) {
  for (final diagnostic in reply.partialToolCalls) {
    print('${diagnostic.function?.name}: ${diagnostic.function?.arguments}');
  }
  // Dispatch only reply.toolCalls, never partialToolCalls.
}
```

Native LiteRT-LM cleanup failures can leave native callbacks or handles unsettled.
When the backend requests a process restart, keep its worker, model links and
cache leases alive; do not kill the isolate or retry on that backend. A closed
Dart stream or failed request is not proof that native callbacks have drained.
Custom native integrations can inspect `LiteRtLmRuntimeClient.nativeSettlement`
from `package:llamadart/backend.dart`; only `LiteRtLmNativeSettlement.settled`
permits teardown. Native LiteRT-LM selection admits C API 1.0.x, 1.1.x and
1.2.x. Unknown versions are refused before engine calls. The
native runtime SPI rejects invalid engine counts/backends, send controls and
benchmark counts before discovering or loading a library.
