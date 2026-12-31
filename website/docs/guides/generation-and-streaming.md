---
title: Text generation and streaming
sidebar_label: Generation and streaming
description: Stream tokens with generate, create and ChatSession; use structured JSON output, thinking budgets, operation observers, cancellation and tokenization helpers.
---

`llamadart` exposes five generation entry points:

- `engine.generate(prompt)` for raw prompt strings.
- `engine.generateFromTokens(ids)` for exact token ID prompts.
- `engine.generateInfill(prefix: ..., suffix: ...)` for fill-in-the-middle (FIM) completion on native FIM GGUFs.
- `engine.create(messages)` for stateless, chat-template aware completions.
- `ChatSession.create(parts)` for stateful, multi-turn chat with automatic
  history management.

## Choosing the right API

| API | Template-aware? | Keeps history? | Use when |
| --- | --- | --- | --- |
| `engine.generate(prompt)` | No | No | You already rendered the final raw prompt, or you are benchmarking, testing prefix-cache/state flows, or doing other low-level runtime work. |
| `engine.generateFromTokens(ids)` | No | No | You already have model vocabulary IDs or need to prefill an exact number of tokens. |
| `engine.generateInfill(prefix: ..., suffix: ...)` | No | No | You need fill-in-the-middle code completion on a native llama.cpp FIM GGUF with literal tokenization and optional repository context. |
| `engine.generateDiffusion(prompt)` | No | No | You need to denoise text with a native llama.cpp diffusion GGUF. |
| `engine.create(messages)` | Yes | No | You have the complete `List<LlamaChatMessage>` for each request, such as an OpenAI-compatible server, a one-shot completion, or an app that owns its transcript. |
| `ChatSession.create(parts)` | Yes | Yes | You are building a multi-turn chat UI/CLI and want the SDK to append user/assistant turns, apply the system prompt, and trim history as the context grows. |

`engine.generate(prompt)` sends the prompt without a chat template, on
native LiteRT-LM too. Where the model uses a BOS (start) token, the backend
adds one, and only one: a prompt that already starts with it, such as a
`chatTemplate()` prompt beginning with Gemma's `<bos>`, does not get a second.
Native LiteRT-LM throws `LlamaArgumentException` for an empty prompt.
LiteRT-LM Web is the exception: it sends the prompt as one user turn through
the bundle's chat template, because `@litert-lm/core` cannot replace that
template. Its `Session` API skips the template, but it decodes a whole reply
per call, with no streaming or stop cause, so `generate()` does not use it
([#1863](https://github.com/leehack/llamadart/issues/1863)). `create()` and
`ChatSession` are unaffected. Do not pass a prompt you rendered with
`chatTemplate()` to Web LiteRT-LM `generate()`: the bundle would template it
again.

On LiteRT-LM WebGPU, load a bundle with an MTP drafter using `loadMtp: true`,
then set `GenerationParams(speculativeDecoding: true)` or use
`SpeculativeDecodingConfig.mtp()` for the turn. Plain turns on the same engine
keep speculation off. The load probe must pass before the model reports
speculative decoding capabilities. Speculative output can differ from plain
output. See [LiteRT-LM Web MTP](./performance-tuning#litert-lm-web-mtp).

For one-shot instructions, prefer `engine.create(...)`: it applies the chat
template without session state, and a follow-up turn sees only the messages you
pass again. For chat apps, prefer `ChatSession` unless your app already stores
the transcript. `session.addMessage(...)` restores history or inserts tool
results, and `session.reset()` starts over. See
[First Chat Session](../getting-started/first-chat-session) for a multi-turn
example.

`create` and `chatTemplate` reject tool-role image/audio content with
`LlamaUnsupportedException` before rendering or backend dispatch, including
media alongside `LlamaToolResultContent` under another role. Session context
budgeting applies the same check to history. Tool images go in
`LlamaToolResultContent.content` instead, where the engine reports them; see
[tool-result media](./tool-calling#tool-result-media).

## Decode failures during native generation

On native llama.cpp, a decode failure during a reply delivers the available
text, including pending chat text, and ends the stream with
`LlamaInferenceException` and the native status. Status `-2` can indicate a
memory allocation problem on the CPU or accelerator. Detected Vulkan device
loss raises `LlamaGpuDeviceLostException`. A failed chat stream has no final
chunk or finish reason. Handle the error from `await for`, `collect()` or
`text()`, and mark any text you already displayed as incomplete.

Running out of KV cache slots (status `1`) normally closes the stream cleanly.

Each affected parallel request receives an error on its own stream. The backend
discards the affected prompt cache and rebuilds it on the next request if the
context is usable. `ChatSession` keeps any reply content it already delivered
in history. Tool loops roll back the failed turn, and structured JSON helpers
propagate the error before parsing.

## Exact token prompts

Check `(await engine.capabilities).supportsTokenPromptGeneration` after load.
The built-in path requires a native llama.cpp decoder-only GGUF. Web, LiteRT-LM
and requests with speculative decoding throw `LlamaUnsupportedException` on
the stream. The API accepts a list of vocabulary IDs. Supply BOS, EOS and
other special IDs explicitly when needed. The engine snapshots the IDs at
call time, preserves repeats and order, and skips templates and tokenization.

An empty list or an out-of-vocabulary ID throws `LlamaArgumentException`.
A prompt beyond the allocated context throws `LlamaContextException` before
any prefill. At the exact context limit, prefill succeeds and there is no
room for generated tokens. Cancellation works through
`engine.cancelGeneration()` or the stream subscription.

For an exact 256-token CPU prefill, load a GGUF with
`ModelParams(preferredBackend: GpuBackend.cpu, gpuLayers: 0, contextSize: 256,
numberOfThreads: 2, numberOfThreadsBatch: 2)` and run:

```dart
final id = (await engine.tokenize(' hello', addSpecial: false)).last;
await engine.generateFromTokens(
  List<int>.filled(256, id),
  params: const GenerationParams(maxTokens: 0, reusePromptPrefix: false),
).drain<void>();
final perf = (await engine.getPerformanceContext())!;
print('${perf.promptEvalTokens} tokens in ${perf.promptEvalMs} ms');
```

`maxTokens: 0` performs prefill and ends without sampling, text or a generation
limit. With prefix reuse enabled, a shared leading prefix or restored KV state
can avoid work. Observer usage reports the total prompt and cached token counts.
`getPerformanceContext().promptEvalTokens` counts the IDs actually evaluated,
including a final ID recomputed after an exact state load. Keep warmups,
repeats and result aggregation in your app.

## Diffusion language models

Use `generateDiffusion` for native llama.cpp diffusion GGUFs such as LLaDA,
LLaDA-MoE and Dream. The default native bundle includes diffusion ABI 1,
introduced in llamadart-native `v1.2.0-6`. Check
`(await engine.capabilities).supportsDiffusionGeneration` after loading the
model. Native runtimes without diffusion ABI 1, Web and LiteRT-LM throw
`LlamaUnsupportedException` with the runtime requirement.

```dart
final chat = await engine.chatTemplate([
  LlamaChatMessage.fromText(
    role: LlamaChatRole.user,
    text: 'What is the capital of France?',
  ),
]);

await for (final update in engine.generateDiffusion(
  chat.prompt,
  params: const DiffusionGenerationParams(maxTokens: 64, steps: 32, seed: 42),
)) {
  if (update.isFinal) print(update.text);
}
```

Each update is a replacement text snapshot. The model fills mask positions
out of order, so use `update.text` to replace displayed text and
`step`/`totalSteps` to show progress. Cancel the stream subscription or call
`engine.cancelGeneration()` to stop. Metal can finish a native decode already
in progress before cancellation takes effect. A replacement diffusion request
waits for the cancelled run to release its session.

The whole canvas, including the prompt, must fit `ModelParams.contextSize`,
`batchSize` and `microBatchSize`. LLaDA defaults to blocks of 32 positions.
Block schedules round the canvas and step count up, and trim output to
`maxTokens`. Dream defaults to the timestep schedule with epsilon 0.001.
`DiffusionGenerationParams` controls the denoising schedule and sampling.
Use a single generation slot and pass formatted text as the prompt.

`generate` and `create` refuse diffusion models and direct callers to
`generateDiffusion`.

## Fill-in-the-middle (infill)

Check `(await engine.capabilities).supportsInfill` after load. The built-in
path requires a native llama.cpp decoder-only GGUF whose vocabulary defines
`fim_pre`, `fim_suf`, and `fim_mid` tokens as well as at least one
end-of-generation (`eot` or `eos`) token.

```dart
if ((await engine.capabilities).supportsInfill) {
  final middle = await engine.generateInfill(
    prefix: 'int add(int a, int b) {\n  ',
    suffix: '\n}\n',
    extraContext: const [
      LlamaInfillContextChunk(
        filename: 'math_docs.dart',
        text: '/// Returns the sum of two integers.\n',
      ),
    ],
    filename: 'math.dart',
    pattern: LlamaInfillPattern.prefixSuffixMiddle,
    params: const GenerationParams(maxTokens: 32, temp: 0),
  ).join();
}
```

The engine tokenizes `prefix`, `suffix`, `repositoryName`, `filename`, and
`extraContext` chunks literally (`parseSpecial: false`) so source code
containing strings like `<|fim_prefix|>` or `</s>` cannot inject control
tokens, and snapshots `extraContext` at call time.

- **Framing:** `LlamaInfillPattern.prefixSuffixMiddle` (default) orders
  `prefix`, `suffix`, then middle; `LlamaInfillPattern.suffixPrefixMiddle`
  orders `suffix`, `prefix`, then middle. When `fim_rep` / `fim_sep` tokens are
  defined, `repositoryName`, `filename`, and `extraContext` use them; otherwise
  chunks fall back to `\n\n--- snippet ---\n\n` separators (omitted when
  neither `extraContext` nor `repositoryName`/`filename` is set).
- **Sampler & performance:** `llama_sampler_init_infill` runs after candidate
  filtering (`topK`, `topP`, `minP`, `temp`) and before final selection
  (`greedy`/`dist`). Keeping candidate filtering enabled (such as the default
  `topK: 40`) is recommended on large vocabularies because disabling all
  candidate filters (`topK: 0`, `topP: 1.0`, `minP: 0.0`) can make infill
  prefix-merging slow. At `temp <= 0`, `llama_sampler_init_temp(0)` leaves a
  single finite candidate so infill prefix-merging has no effect; when
  `temp > 0`, the sampler's forced-EOT fallback can emit `eot`/`eos` even when
  `logitBias` or `ignoreEos` suppresses end-of-generation tokens.
- **Refusals & limits:** WebGPU, LiteRT-LM, non-FIM, encoder-only or diffusion models,
  models without `eot`/`eos`, older runtimes without infill symbols, speculative
  decoding, Mirostat, and grammar-constrained decoding
  (`GenerationParams.grammar` — strict, lazy, or combined with
  `thinkingBudget`, because `llama_sampler_init_infill` can force EOT/EOS that
  a grammar rejects; use `engine.generate` with explicit FIM tokens if
  grammar-constrained FIM is needed without the infill sampler) throw
  `LlamaUnsupportedException` on the stream before mutating KV state.
  Invalid parameters (such as `maxTokens < 0`) throw `LlamaArgumentException`,
  prompt overflow throws `LlamaContextException` before resetting KV state, and
  `maxTokens: 0` runs prefill without sampling.

## Eager task handles

`engine.createTask(messages)` returns a `ChatGenerationTask` and
`engine.generateTask(prompt)` returns a `TextGenerationTask`. Options match
`create` and `generate`; use `chatTemplateKwargs` for language settings. These
methods start eagerly, so you can await an outcome without subscribing to events:

```dart
final task = engine.createTask(
  [LlamaChatMessage.fromText(role: LlamaChatRole.user, text: 'Hello!')],
  params: const GenerationParams(maxTokens: 64),
);
final outcome = await task.done;
if (outcome.state == GenerationTaskState.completed) {
  print(outcome.result!.text);
} else if (outcome.state == GenerationTaskState.failed) {
  print(outcome.error);
} else {
  print(outcome.partialResult.text);
}
```

`events` is a single-subscription observation stream, containing the original
completion chunks or raw text deltas. It never emits errors. No listener,
a paused listener, or cancellation of the events subscription stops the task;
events buffer until observed, so consume or cancel observation when retaining
large replies. Call `task.cancel()` explicitly and await `task.done` before
reusing the engine. A task cancels its own source subscription and never calls
`engine.cancelGeneration()` or disposes the borrowed engine. Runtime admission
still limits overlapping inference as before.

`done` is stable, never throws, and completes after source cleanup. Its outcome
reports completed, cancelled or failed and retains `partialResult`. A successful
outcome also has `result`; cancellation has no successful result. Cleanup errors
remain failures even after cancellation. `task.result` is a lazily created future
that throws on cancellation or failure: attach a handler immediately when reading
it. An engine-wide cancel or model unload is reflected as cancellation when the
source ends normally; backend errors remain failures. A finished task is terminal,
and a later `cancel()` does nothing. Message, tool and media lists are snapshotted
at task creation; contained option/model objects keep their existing semantics.

The original stream APIs keep their lazy start and subscription cancellation
behavior. Task handles add no Decision task or automatic chat-session tool loop.
The [CLI example](https://github.com/leehack/llamadart/blob/main/example/basic_app/bin/llamadart_task_example.dart)
streams a task and reports its terminal outcome.

## Generation pipeline (visual)

```mermaid
sequenceDiagram
    autonumber
    participant App as App/ChatSession
    participant Engine as LlamaEngine
    participant Template as Template engine
    participant Backend as Native/Web backend
    participant Parser as Stream parser

    App->>Engine: generate(prompt), create(messages), or ChatSession.create(parts)
    alt ChatSession.create(parts)
        App->>App: append turn to session history
        App->>Engine: create(full session messages)
    end
    alt create(messages)
        Engine->>Template: detect format + render template
        Template-->>Engine: prompt + stops + grammar
    end

    Engine->>Backend: start generation
    loop token stream
        Backend-->>Engine: token bytes
        Engine->>Parser: UTF-8 decode + partial parse
        Parser-->>App: streaming chunk delta
    end

    Backend-->>Engine: generation finished
    Engine->>Parser: finalize parse
    Parser-->>App: final chunk (finish reason/tool calls)
```

## Low-level generation API

```dart
await for (final token in engine.generate(
  'List two advantages of local LLM inference.',
  params: const GenerationParams(maxTokens: 64, temp: 0.4),
)) {
  print(token);
}
```

## Chat completion API

```dart
final messages = [
  LlamaChatMessage.fromText(
    role: LlamaChatRole.user,
    text: 'Explain top-p in plain language.',
  ),
];

await for (final chunk in engine.create(
  messages,
  params: const GenerationParams(maxTokens: 128, topP: 0.95),
)) {
  if (chunk.thinking.isNotEmpty) stdout.write('[thinking] ${chunk.thinking}');
  stdout.write(chunk.text);
}
```

`chunk.text` and `chunk.thinking` are the first choice's answer and reasoning
deltas, or empty strings. Chat template parsing can combine multiple worker
pieces into one delta. Use the terminal chunk's `usage.completionTokens` for
completion-token counts when usage is available.

`chunk.toolCalls` lists its tool-call deltas, and
`chunk.finishReason` is a `LlamaFinishReason` (`stop`, `length` or
`toolCalls`) on the final chunk and null on every other one. The raw
OpenAI-style fields stay available under `chunk.choices`.

### Collect a whole reply

When you do not need to render tokens as they arrive, collect the stream:

```dart
// Just the answer text.
final answer = await engine.create(messages).text();

// Only the non-empty text deltas, for a sink that takes strings.
await engine.create(messages).textDeltas().forEach(stdout.write);

// Text, reasoning, assembled tool calls, finish reason and usage.
final completion = await engine.create(messages).collect();
if (completion.finishReason == LlamaFinishReason.length) {
  print('Reply was cut off at maxTokens.');
}
messages.add(completion.message); // Assistant turn for the next request.
```

For LFM replies cut off at a backend-reported length limit,
`chunk.partialToolCalls` and collected `completion.partialToolCalls` contain
raw unfinished-envelope diagnostics. They never become executable tool calls,
typed arguments or assistant message parts. Natural EOF and cancellation expose
no diagnostics and do not imply a length limit; see [tool calling](./tool-calling).

`engine.complete(messages, ...)` is `engine.create(messages, ...).collect()`,
and `session.send('...')` sends one text turn through a `ChatSession` and
collects the reply. `completion.message` keeps the whitespace the model ended
the reply with; `ChatSession` stores the turn without it, so `trimRight()` the
text of a turn you keep yourself if the next prompt should not carry it.

`finishReason` does not tell you that a generation was cancelled. On every
backend, native and Web, a stream stopped by `engine.cancelGeneration()`,
before or during generation, usually still ends with `LlamaFinishReason.stop`
and whatever text it produced. `ChatSession` instead throws
`LlamaStateException` and rolls back its turn when cancelled before any reply
content, including through `createStructuredJson`. Track cancels in the code
that issues them, or read `LlamaOperationResult.cancelled` from an
[operation observer](#observing-operations).

`chunk.model` is the last path segment of the source the model was loaded
from, such as `qwen.gguf`: a local path's file name, or the last segment of a
URL path without its query or fragment. A local file name is reported as
written, `%` included. It is `llama_model` when that segment could carry more
than a file name, and for `data:` and `blob:` URLs. It leaves
out directories and hosts, but not the segment itself: a URL whose last
segment is a token reports that token, unless it repeats the URL's userinfo
credential, which reports `llama_model`. An OpenAI-compatible server that
exposes its own model id should set that id on its responses instead.

With Gemma 4 tools enabled, confirmed prose can stream while a possible loose
JSON or function-call-syntax payload is still arriving. Fenced and closed
inline-backtick JSON stream as text, non-matching tool names release once the
name is known, and function-like prose releases once it can no longer form a
standalone call. A closed argument list followed by explanatory prose stays
text. The parser keeps text around recovered loose JSON calls, strips adjacent
`;` and `</tool_call>` residue, and collapses horizontal junction whitespace to
one space. A recovered loose JSON call can delay following prose until the stream
ends or a valid native call appears. If the native call wins, the literal
fallback text streams in order. Executable calls arrive on the final chunk.

## Token usage and timings

The final `create` chunk carries usage when native llama.cpp, native LiteRT-LM
or the WebGPU bridge reports it. Earlier chunks and requests cancelled while
queued have null usage.

Native LiteRT-LM `v0.20.1` counts the prompt that the runtime prefilled, including
rendered chat history and media tokens. Completion tokens exclude the native end
sequence and any tokens rolled back during speculative decoding. Time to first
token measures the first text passed to the worker stream, before batching, and
is null for a turn that emits no text. The runtime leaves cached prompt tokens
unavailable. Older runtimes without usage ABI 1 and
[LiteRT-LM Web](https://github.com/leehack/llamadart/issues/725) return null usage.
On WebGPU, `completionTokens` can include tokens generated while a stop signal
was in flight. Native LiteRT-LM takes the count from the runtime, so a Dart-side
stop sequence truncates the returned text but not tokens the runtime had already
produced; `completionTokens` can exceed the tokens in that text.

```dart
final usage = (await engine.complete(messages)).usage;
if (usage != null) {
  print('prompt ${usage.promptTokens} '
      '(cached ${usage.cachedPromptTokens}), '
      'completion ${usage.completionTokens}, '
      'first token ${usage.timeToFirstToken}, total ${usage.duration}');
}
```

For `generate`, `generateFromTokens`, and `generateInfill`, read
`rawGenerationUsage` on the original stream after it ends. Eager
`generateTask` callers can read `TextGenerationCompletion.usage` from `task.done`.

```dart
final stream = engine.generate(prompt);
await for (final text in stream) {
  print(text);
}
final streamUsage = rawGenerationUsage(stream);

final task = engine.generateTask(anotherPrompt);
final taskUsage = (await task.done).usage;
```

Raw usage is available when the backend ends its stream cleanly and reports
usage, even without observers. `engine.cancelGeneration()` can preserve partial
usage if the backend ends cleanly. Cancelling a stream subscription before
backend EOF, a failed request, and a backend without usage reporting all yield
null usage.

Custom backends can implement `BackendGenerationUsageReporting` and
`BackendGenerationLimitReporting` from `package:llamadart/backend.dart`.
Report metadata for each original backend stream. A reported token limit makes
the final chat chunk carry the `length` finish reason.

The backend times `timeToFirstToken` and `duration` from when it starts the
request. They exclude template rendering and time spent queued behind another
request, and `timeToFirstToken` excludes stream batching.

### Performance counters

On native llama.cpp and LiteRT-LM, cancelling a queued generation before it
starts makes `getPerformanceContext()` return `null` for that context. This
includes LiteRT-LM requests already sent to the worker that are cancelled
before they run. Previous request counters are unavailable for the cancelled
request, LiteRT-LM validation failures, llama.cpp option-validation failures
before its counter reset, and failed dispatches. Native llama.cpp resets native
counters, saved timings and sampler counters before generation, embedding,
next-token scoring or text-to-speech executes. Exact-token prefill-only
requests leave samplers untouched. An embedding batch accumulates
all its inputs. Request validation failures in the native worker leave
diagnostics unavailable, while argument checks that fail before dispatch leave
them unchanged. Rejections during active text-to-speech preserve that request's
counters. Token-ID generation reports exact counts for prompt evaluation and
generated tokens. Other requests retain llama.cpp's native minimum of one for
`evalTokens` and `promptEvalTokens`, even with no work in that category.
Embedding and scoring report `0` ms timings because llama.cpp contexts disable
native perf timing by default. LiteRT-LM still restores diagnostics on
generation. After an early cancellation, pending or failed embedding, scoring
and speech calls keep diagnostics unavailable, including calls started before
cancellation. Generation dispatch restores availability immediately; embedding,
scoring and speech restore it only on success, using the backend's counter
semantics. Web backends always return `null` diagnostics. Requests finishing
after unload do not change a reloaded context's counter availability, including
when the native handle is reused.

## Observing operations

Pass observers to `LlamaEngine` to trace, measure or log its work. An observer
sees chat completions (`create`, `createStructuredJson` and
`ChatSession.create`), `generate`, `generateFromTokens`, `generateInfill`,
`embed`, `embedBatch`, `embedContent`, `embedContentBatch` and model loads. Token prompts report
`LlamaTokenCompletionOperation`, which exposes `promptTokenCount` and delivers
text through `onText`. Infill requests report `LlamaInfillOperation`, which
exposes `extraContextCount`, `pattern`, and `params` (without raw code or
filenames) and delivers text through `onText`.

```dart
final class TimingObserver extends LlamaEngineObserver {
  @override
  LlamaOperationObserver? onStart(LlamaOperation operation) {
    final name = switch (operation) {
      LlamaChatOperation() => 'chat',
      LlamaTextCompletionOperation() ||
      LlamaTokenCompletionOperation() ||
      LlamaInfillOperation() => 'text_completion',
      LlamaEmbeddingsOperation() => 'embeddings',
      LlamaModelLoadOperation() => 'model_load',
      _ => 'other',
    };
    return _Timing('$name ${operation.model}', Stopwatch()..start());
  }
}

final class _Timing extends LlamaOperationObserver {
  _Timing(this.name, this.watch);

  final String name;
  final Stopwatch watch;

  @override
  void onEnd(LlamaOperationResult result) {
    print('$name: ${watch.elapsed}, finish ${result.finishReason}, '
        'tokens ${result.usage?.totalTokens}');
  }
}

final engine = LlamaEngine(LlamaBackend(), observers: [TimingObserver()]);
```

- A `create` or `generate` operation starts when its stream is listened to;
  the others start when their method is called. Every callback runs in the
  zone that called the engine method, so a tracer can read its parent context
  there.
- `onChunk` receives each `create` chunk and `onText` each `generate` piece.
- `onEnd` runs once, with the error, the cancel, or the finish reason and
  usage. Chat usage comes from the final `create` chunk. Raw observers receive
  usage when the backend ends cleanly and reports it, including partial usage
  on engine cancellation. A chat subscription cancelled after the final chunk
  ends completed, unless `cancelGeneration` stopped it first.
- `LlamaOperation.model` is the model's `general.name` metadata, or else the
  last segment of the path or URL it was loaded from. It is null when that
  segment is empty or contains one of `/ \ ? # @ ; & =`, so the segment is
  never a directory path, URL query, fragment or userinfo, and for `data:`
  and `blob:` URLs. On the built-in
  backends, `runtime` is `LlamaRuntime.llamaCpp` or `LlamaRuntime.liteRtLm`
  for operations after a model load, and null for the load itself.
- Operations carry copies of the prompts and messages. Record them only when
  your users opt in.
- Extend the observer classes rather than implementing them, and give a
  `switch` over operations a default case: later versions may add callbacks
  and operation types.
- An exception an observer throws is reported to the library logger as a
  warning and never reaches the caller. Without observers the engine does no
  observation work.

For a runnable observer-to-OpenTelemetry adapter and Langfuse/Grafana recipes,
see [Observability](./observability).

## Thinking budget (native llama.cpp)

For GGUF models with a thinking channel, `ThinkingBudget` maps to llama.cpp's
reasoning-budget sampler. It counts generated tokens inside each reasoning
block independently of `maxTokens`, which remains the cap for the entire
completion.

```dart
await for (final chunk in engine.create(
  messages,
  enableThinking: true,
  params: const GenerationParams(
    maxTokens: 512,
    thinkingBudget: ThinkingBudget(maxTokens: 128),
  ),
)) {
  // Render chunk.thinking and chunk.text independently.
}
```

`engine.create(...)` fills the start and end delimiters from recognized chat
templates. Raw `engine.generate(...)` calls supply both delimiters or first
resolve them with `ChatTemplateEngine.resolveThinkingBudget`. A budget of
`0` immediately forces the close of an open thought.

With no explicit end tag, thinking-capable Qwen3-Coder XML templates
(Qwen3.5, StepFun 3.5 Flash) count until `\n</think>`, `</think>` or
`<tool_call>`. When the budget runs out, the sampler still forces a line break
followed by `</think>`. A template whose generation prompt, with thinking off, ends in the
closed thought `<think></think>` (Qwen4, LFM3, Nemotron 3 Nano) counts until
`</think>` or `<tool_call>` and forces `</think>` with no line break, as
llama.cpp does. The chat path uses a single end when the XML template has no
thought (plain Qwen3-Coder) or renders it closed. The format-only helper
selects the XML family defaults.

K2 Horizon and Ling 3 can stop counting at an opening even when the request
has no tools. A generated `<ifm|tool_calls>` (K2 Horizon) or `<tool_call>`
(Ling 3 and Qwen3-Coder XML) ends counting and generation continues inside
the call. A stop sequence ends the completion. An explicit `endTag` selects
a single end and leaves `forcedMessage` as supplied.

When a generated opener ends counting, a paused lazy grammar receives it once
if a `word`, `pattern`, or `patternFull` trigger equals that opener. This
also applies to raw generation with a format-resolved budget. Eager replay
is available with declared tools in `engine.create` for Qwen3-Coder XML
`ToolChoice.auto` or `required` and Ling 3 `ToolChoice.required`. Replay
stays bound to the selected tool grammar and its `root` start rule when the
generation parameters are forwarded.

Multiple ends require llamadart-native `v1.0.0-4` or WebGPU assets
`v0.1.87+` with a core reporting `thinkingBudgetMultiEnd`.
`supportsThinkingBudget` reports basic support. An older runtime can
report it and still throw `LlamaUnsupportedException` for multiple ends.

On native llama.cpp and WebGPU, an eager grammar stays applied while the
model reasons only with a `think-body` or `seed-thought` root. This includes
Granite's required-call grammar when the prompt forces a thought open. It
keeps the reply constrained after the budget runs out. Every lazy grammar and
every other root waits until the thought ends. That includes a typical caller
`grammar` and required-call grammars for Qwen3-Coder XML, Ling 3
(`ling3-thought`), DeepSeek R1/V3.2/V4, Laguna, Kimi K3 and MiniMax M3.

K2 Horizon budgets take the tags of the prompt-opened thought. The tag pairs
use `ifm|think` at `high`, `ifm|think_fast` at `medium`, and
`ifm|think_faster` at `low`.
All three accept `</ifm|think>`; at the lower efforts, exhaustion forces the
matching effort-specific closer. `ChatTemplateEngine.resolveThinkingBudget`
takes only a format and selects the high-effort tags.

K2 Horizon's required-call and response-schema grammars stay applied through
the thought. The budget leaves the section opener out of its natural ends
in these cases. At `high` this leaves one end, and at `medium` or `low`
it leaves the two closers. Ling 3 keeps a single end with a response schema.
Both formats use a single end when thinking is off.

Native llama.cpp, WebGPU bridges that report `thinkingBudget` and native
LiteRT-LM chat generation on bundles with a thinking channel support a budget
(see [Runtime parameters](../configuration/runtime-parameters)); other
backends reject it explicitly, and it cannot be combined with speculative
decoding.

When a MiniMax M3 reply starts outside a thought, a thinking delimiter can
open or close a thought only at the very start. Once the response body begins,
full and split thinking tags in that body stay visible.

## Turn off thinking on LiteRT-LM Web

With `LlamaBackend.withTextHistory()`, pass `enableThinking: false` to
`LlamaEngine.create` or a `ChatSession` chat method. The bundle's chat
template has to honor `enable_thinking`. Omitting the option or passing
`true` uses the bundle default. Legacy LiteRT-LM Web chat throws
`LlamaUnsupportedException` for `false` and directs callers to the
text-history factories.
The chat app offers the switch when the loaded runtime reads the option.
Thinking budgets remain unavailable in the app on LiteRT-LM Web.

```dart
final session = ChatSession(engine);
final reply = await session.send('What is 17 + 25?', enableThinking: false);
```

Use `@litert-lm/core@0.21.0` or later. If a preloaded runtime ignores the
thinking config, the request throws `LlamaUnsupportedException` before
streaming. Web also rejects `ThinkingBudget` because the runtime exposes no
way to verify the loaded bundle's thinking channel markers. A budget of zero
is refused because LiteRT-LM treats it as an unbounded budget.

## Context shift (native llama.cpp)

Set `contextShift` to continue generation beyond a full context window. The
prompt still has to fit. When the context fills, llama.cpp drops the oldest
tokens after the kept prefix. The model loses access to the discarded text.
Generation can continue until `maxTokens` (4096 by default), a stop
sequence, the model's end token or cancellation.

By default a shift keeps a leading BOS token and drops half the remaining
tokens. `keepTokens` counts prompt tokens after BOS. Set it to -1 to keep
the whole prompt, capped at four tokens below the context capacity.
`discardTokens` controls the number dropped, leaving at least one unkept token.

```dart
const params = GenerationParams(
  maxTokens: 4096,
  contextShift: ContextShift(keepTokens: -1),
);
```

Check `LlamaEngineCapabilities.supportsContextShift` before offering the
option. Requests with images, audio, video, speculative decoding, infill or
memory that llama.cpp cannot shift throw `LlamaUnsupportedException`. WebGPU
and LiteRT-LM reject the option with the same exception.

After a shift, the next request evaluates its full prompt again. Context
shift acts within one request. `ChatSession` trims history before a request.
`stateSaveFile` requires an empty token list while the context holds shifted KV.

## Structured JSON output

Use `LlamaStructuredOutput` when you want strict JSON plus final validation and
typed decoding. The helper builds the `responseFormat` map for grammar-capable
backends and validates the completed model output before returning your value.

```dart
class TicketClassification {
  TicketClassification({required this.priority, required this.category});

  final String priority;
  final String category;

  static TicketClassification fromJson(Map<String, dynamic> json) {
    return TicketClassification(
      priority: json['priority'] as String,
      category: json['category'] as String,
    );
  }
}

final output = LlamaStructuredOutput<TicketClassification>.jsonSchema(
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
  decoder: TicketClassification.fromJson,
);

final classification = await engine.createStructuredJson(
  [
    LlamaChatMessage.fromText(
      role: LlamaChatRole.user,
      text: 'Classify this ticket: checkout fails with card declined.',
    ),
  ],
  output: output,
  params: const GenerationParams(maxTokens: 96, temp: 0),
);
```

Without the helper, pass `responseFormat: {'type': 'json_object'}` or
`{'type': 'json_schema', 'json_schema': {'schema': <JSON schema>}}` to
`engine.create(...)`; `json_schema` may also carry `name`, `description` and
`strict`, and `{'type': 'text'}` requests unconstrained text. A key whose
value is `null` counts as absent. Any other type or key, such as a misspelled
`json_shema` or `schma`, throws `LlamaUnsupportedException` before generation
on every backend.

Raw `json_schema` and typed helpers use the same validation before generation.
Unsupported assertions throw `LlamaUnsupportedException` with a schema path.
The unsupported keywords are `multipleOf`, `uniqueItems`, `contains`,
`minContains`, `maxContains`, `minProperties`, `maxProperties`,
`patternProperties`, `propertyNames`, `dependentRequired`, `dependentSchemas`,
`dependencies`, `not`, `if`, `then`, `else`, `unevaluatedItems`,
`unevaluatedProperties`, `additionalItems`, `$dynamicRef` and `$recursiveRef`.
The trivial assertions `uniqueItems: false`, `minProperties: 0` and integer
`multipleOf: 1` are accepted. Numeric bounds require explicit `type: integer`;
supported formats are `uuid`, `uuid1`–`uuid5`, `date`, `time`, and `date-time`.
UUID aliases enforce the same lexical shape as `uuid`, including uppercase hex,
without checking the version nibble. Other formats fail explicitly.

Validation also rejects assertion siblings shadowed by `$ref`, `anyOf`/`oneOf`,
or `const`/`enum` (except compatible literal `type`); pattern or format plus
length bounds; pattern plus format; and `prefixItems` plus `items`.
`required` names declared properties only. Length/item bounds must be integers
from 0 to 2000, inclusive. Both `prefixItems` and draft-07 `items: [...]` generate
fixed tuples: compatible bounds are accepted (`minItems` ≤ tuple length,
`maxItems` ≥ tuple length), while the grammar and typed parser require every item.
Integer bounds round fractional endpoints as in llama.cpp v0.7.0, must fit the
exact VM/Web range (absolute value at most 9007199254740991), and cannot have a
weaker inclusive bound shadow a stronger exclusive bound. One-sided positive
minima and negative maxima containing a nonfinal zero digit are rejected because
upstream loses suffix padding (`minimum: 100` admits `10`). At 16 digits, only
absolute endpoints matching `111111111111111[0-9]` are supported; others emit inverted
repetition bounds. Two-sided bounds are unaffected. One-sided negative maxima,
including Pydantic `NegativeInt`, reject leading-zero JSON integers; this corrects
an upstream v0.7.0 grammar defect.

`allOf` supports additive object-property merges and nonempty enum intersections,
including local references. Object merges make all merged properties required
in the grammar and emit a closed object, matching upstream. They ignore
annotation-only components such as `{"description": "..."}`, as upstream does;
such a component is rejected beside an enum intersection, where upstream would
drop the enum. An explicit outer
`type` must be `object`, or `string` for string enum intersections. Primitive
intersections, nested/union components, duplicate merged property names,
constrained additional properties (except a single closed object) and assertion
siblings are rejected because
upstream's merge does not enforce them.

Schema JSON nesting is limited to 128 containers, including annotation values.
Cycles and non-JSON values throw `LlamaArgumentException`; deep or malformed
schemas, constraints in the wrong context, conflicting bounds and unresolved or
external references throw `LlamaUnsupportedException`. References must target
schema positions, never annotation/extension payloads. On runtimes that
support grammar constraints, a grammar llama.cpp would refuse to load also fails before generation.

For live rendering, keep the stream returned by
`engine.create(..., responseFormat: output.responseFormat)` and finalize it with
`await stream.parseStructuredJson(output)`. Validation is a final-output step
because partial stream chunks are often not valid JSON yet.

Supported schema features match the built-in JSON-schema-to-GBNF subset:
primitive types, objects with `properties`, `required`, and
`additionalProperties`, arrays with `items` or fixed tuples,
`enum`/`const`, local `$ref`, `anyOf`, `oneOf`, supported `allOf`, compiled
`pattern`, integer bounds, the string formats above, `minLength`,
`maxLength`, `minItems`, and `maxItems`. The grammar and final-output validation
count Unicode scalar values for `minLength` and `maxLength`. A literal astral
character or its escaped surrogate pair counts as one. The GBNF grammar rejects
unpaired UTF-16 surrogates wherever it uses the `char` rule, including free-form
object keys. The parser rejects them in string-schema values except exact
matches to an `enum` or `const` literal on that schema or one it requires
through `allOf` or `$ref`. Arrays with bounds but no
`items` accept any JSON element. Unsupported schemas fail before
generation. Annotations (`discriminator`, content metadata, `example`/`examples`, `$anchor`,
`$id`, `$schema`, `$comment`, `deprecated`, `readOnly`, `writeOnly`, `title`,
`description`, `default`) and unknown vocabulary, including `x-*` extensions,
are preserved and ignored as constraints. Only schema positions are traversed;
unused `$defs`/`definitions` entries are ignored and validated only when referenced.
Formats use the upstream lexical rules, including month/day ranges and a
required timezone with optional three-digit fractional seconds; they do not
check calendar validity. Nonempty untyped
annotation-only schemas accept any JSON value; `{}` retains its object grammar.
Patterns must be anchored `^...$` sequences of safe literals, positive character
classes/ranges and groups, with group alternation and repetition counts up to
1024; unsupported regex constructs are rejected. Backends without
grammar constraints still fail early for strict output unless they expose a
separate admitted JSON Schema provider. Native LiteRT-LM has that path for
Qwen3 (canonical text template) and Gemma 4 (bundle template) models on the
hosts below; every other host or accelerator, including NPU, Android x64,
macOS x64 and LiteRT-LM Web, refuses it before loading an engine.

| Host | Admitted | Real-model runs that passed |
| --- | --- | --- |
| macOS arm64 | CPU, GPU | Qwen3 and Gemma 4, CPU and GPU |
| iOS arm64 | CPU, GPU | Simulator only: Qwen3 CPU and GPU, Gemma 4 CPU; Gemma 4 cannot create a GPU engine there |
| Android arm64 | CPU, GPU | Galaxy S24 and Pixel 9 Pro: Qwen3 and Gemma 4, CPU and GPU (OpenCL); Gemma 4 GPU also on the S24's WebGPU route |
| Linux x64 | CPU, GPU | NVIDIA L4 over Vulkan, driver 615.71: Qwen3 and Gemma 4, CPU and GPU |
| Windows x64 | CPU, GPU | NVIDIA L4 over Direct3D 12, GRID driver 596.86: Qwen3 and Gemma 4, CPU and GPU |
| Linux arm64 | CPU | Qwen3 and Gemma 4, CPU; its GPU is not qualified |

On Android, `ComputeDevice.auto` resolves to the GPU, which strict output
now admits. An engine that fails to start on the GPU retries on the CPU, which
it also admits.

Native LiteRT-LM accepts only schemas that both the GBNF converter above and
LiteRT-LM's LLGuidance provider enforce alike, so every schema it accepts is
also accepted by llama.cpp. On top of the GBNF subset it refuses,
before generation and naming the schema path: `oneOf` (use `anyOf`),
`uniqueItems`, formats other than `uuid` and `date`, open tuples (`prefixItems`
needs `minItems` and `maxItems` equal to its length), pattern classes with
nested classes or set operations (`&&`, `--`, `~~`), counted repetitions that
multiply past 100000, integer `const`/`enum` values beyond 2^53, `allOf` enum
intersections past 20000 combinations, more than 400 optional properties at
one value, `$ref` pointers with `~` escapes or a reference cycle with no value
between its steps, a `$schema` other than draft 2020-12, a nested `$schema` or
`$id`, `$dynamicAnchor`, `$recursiveAnchor` and `x-guidance`. Where the schema
omits `additionalProperties`, LiteRT-LM may emit undeclared keys, which the
schema allows; llama.cpp closes the object.

Gemma 4 may think before its reply: the constraint applies after the
reasoning channel closes. Other families need `enableThinking: false`, and a
thinking budget is refused with a schema. Tools, media, custom templates,
speculation and caller stop sequences are refused before generation.
`await engine.capabilities` admits the actual provider and may initialize the
loaded model; it reports structured output independently of GBNF support.
Model-backed qualification covers Qwen3-0.6B (SHA-256
`c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108`) and
Gemma 4 E2B (SHA-256
`181938105e0eefd105961417e8da75903eacda102c4fce9ce90f50b97139a63c`) on CPU and
GPU; other models in those families still need their own qualification.
A reply cut off by `maxTokens` reports `LlamaFinishReason.length` and can hold
partial JSON; final helper validation remains necessary.

`ChatSession` takes the same `responseFormat` on `session.create(...)` and has
`session.createStructuredJson(parts, output: output)` for multi-turn structured
output; the JSON reply is kept in the session history like any other turn.
An unrecognised format, or a strict one on a runtime without grammar
constraints, throws before the user message joins the history. A request that
fails or is cancelled before any reply content takes back its own user message
(and any turns its context trimming dropped, if the history is otherwise
unchanged), so a retry does not repeat the user turn. Empty terminal chunks do
not count as reply content. Generation cancellation before content throws
`LlamaStateException`; structured JSON helpers preserve that error instead of
trying to parse an empty reply. After content, the partial reply is kept as
an assistant turn, unless the session was reset or its initiating message
was removed. A model change during draft-model resolution throws
`LlamaStateException` and rolls back the turn. A history edit while the
context is being prepared also throws `LlamaStateException`, preserving the
changed conversation instead of trimming it with stale offsets.

## `create(...)` flow at a glance

1. Build your `List<LlamaChatMessage>`.
2. `engine.create(...)` runs template rendering/parity logic.
3. Effective stop sequences and grammar are applied to generation params.
4. Backend token bytes are decoded and emitted as streaming chunks.
5. Final parse resolves tool calls and stop reason.

## Cancellation

```dart
engine.cancelGeneration();
```

This cancels every `create`, `generate` and `ChatSession.create` stream that has
been listened to, including one still rendering its template or checking its
input: that stream ends without generating. On native llama.cpp and
LiteRT-LM the stream ends normally, and its final chunk's `finishReason` is
usually `stop`, so it does not mark the cancel. `ChatSession` throws
`LlamaStateException` if cancelled before reply content and rolls back the
turn; it keeps a partial reply only while its original turn remains in
history. On WebGPU, the cancel can
instead surface as a generation error on the stream. A stream listened to
after the call is not affected. How quickly a running generation stops
depends on the backend.

Cancelling a stream's subscription also sends the cancel to its backend at
once, even before the first token.

After native LiteRT-LM image chat is cancelled, its next request reinitializes
the native engine once pending work settles. The public engine and model remain
loaded. This also covers a late subscription cancellation after an image turn
has finished; allow for initialization latency on the next request.

On native llama.cpp, a cancel during text prompt evaluation takes effect at the
next prompt micro-batch (`ModelParams.microBatchSize` tokens), or at the next
batch (`ModelParams.batchSize` tokens) with speculative decoding.

On native llama.cpp and on LiteRT-LM, native and Web, a generation started
while a cancelled one is still stopping waits for it to stop, then runs.
`cancelGeneration()` or disposing the engine ends a waiting generation without
running it. Starting one while another is running and not cancelled, or while
one is already waiting, throws `LlamaStateException`, unless the load set
`maxParallelGenerations` ([Parallel generations](#parallel-generations)).

## Parallel generations

An engine runs one generation at a time by default. On native llama.cpp,
`ModelParams.maxParallelGenerations` lets up to that many generations share
one context and one batched decode loop, so several chats are served from a
single loaded model:

```dart
final engine = await LlamaEngine.load(
  LlamaModel(ModelSource.path('model.gguf')),
  params: const LlamaCppModelParams(
    contextSize: 3 * 4096, // 4096 tokens per generation
    maxParallelGenerations: 3,
  ),
);
print((await engine.capabilities).supportsParallelGeneration); // true

final alice = ChatSession(engine);
final bob = ChatSession(engine);
final replies = await Future.wait([
  alice.send('Write a haiku about rain.'),
  bob.send('Write a haiku about snow.'),
]);
```

Web llama.cpp queues another generation on the same engine until the current
stream ends, while native llama.cpp rejects it when every generation slot is
occupied.

There is no new engine method: start concurrent `generate`, `create` or
`ChatSession` calls. Each result carries its own `usage`, and cancelling one
stream's subscription stops only that generation and frees its slot at once.
`engine.cancelGeneration()` ends all of them.

- `contextSize` is split across the slots, as `llama-server --parallel` does,
  so KV memory stays about what one context of that size needs. Each
  generation gets `contextSize / N` tokens, rounded up to a multiple of 256 by
  llama.cpp; `getContextSize()` and `LlamaLoadReport.contextSize` report that
  per-generation value.
- When all `N` slots hold uncancelled generations, another request
  immediately throws `LlamaStateException` naming the limit. Wait for a stream
  to end, cancel a stream, or gate requests in your app. If you share a
  backend across multiple contexts, an uncancelled generation on another
  context also causes rejection. One request can queue while a cancelled
  generation on another context drains.
- Text requests join the shared decode batches. A request with image, audio or
  video parts, or with speculative decoding, runs alone once the running
  generations finish, and drops the reusable prompt prefix of every slot.
- State save and load, text-to-speech and live speech recognition throw
  `LlamaUnsupportedException` on such a context; use a second engine with the
  default for them. `LlamaReranker`, `ComputeDevice.npu`, Web llama.cpp and
  LiteRT-LM also throw it when the option is above `1`.
- Co-batched decode steps run with `numberOfThreadsBatch`
  ([Performance tuning](./performance-tuning)). Output of a co-batched
  generation equals a solo run on CPU; on a GPU it can differ in the last
  bits, so do not compare it byte for byte.

## Tokenization helpers

```dart
final tokens = await engine.tokenize('hello world');
final text = await engine.detokenize(tokens);
final count = await engine.getTokenCount('hello world');
```

These helpers are useful for context budgeting and prompt diagnostics.

By default, text that spells a special token becomes that token. For untrusted
or quoted text inside a prompt, pass `parseSpecial: false` so a control token
such as `<|im_end|>` is tokenized as its characters. Tokens the model declares
as user-defined rather than control are still matched.

```dart
final ids = [
  ...await engine.tokenize('<|im_start|>user\n', addSpecial: false),
  ...await engine.tokenize(
    userText,
    addSpecial: false,
    parseSpecial: false,
  ),
  ...await engine.tokenize(
    '<|im_end|>\n<|im_start|>assistant\n',
    addSpecial: false,
  ),
];
```

`addSpecial: false` also leaves out BOS; add it to the first part if the model
needs one. `parseSpecial: false` needs native llama.cpp; check
`engine.supportsLiteralTokenization`. WebGPU and LiteRT-LM throw
`LlamaUnsupportedException`.

## Next-token scores

`engine.scoreNextToken(...)` evaluates a prompt and returns the
log-probabilities of the token that would follow it, without generating. Ask
for specific token ids with `candidates`, the most probable tokens with `topK`,
or both. Reading the probabilities of answer letters turns an
instruction-tuned model into a classifier:

```dart
final prompt = (await engine.chatTemplate([
  const LlamaChatMessage.fromText(
    role: LlamaChatRole.user,
    text: 'Is "remind me to call mom at 5" a (A) reminder or (B) search? '
        'Answer with the letter only.',
  ),
], enableThinking: false)).prompt;
final letters = [
  for (final letter in ['A', 'B'])
    (await engine.tokenize(letter, addSpecial: false)).single,
];

final scores = await engine.scoreNextToken(prompt, candidates: letters);
final probabilities = [for (final t in scores.candidates) t.probability];
```

The values are a softmax over the raw logits at the last prompt position, the
same as llama-server's `n_probs`; sampling settings do not apply. The prompt is
tokenized like a `generate` prompt, and a prefix shared with the previous
prompt is reused unless `reusePromptPrefix` is false. Check
`engine.supportsNextTokenScoring` first: native llama.cpp and WebGPU bridge
assets that support it; LiteRT-LM and other bridge assets report false
and throw `LlamaUnsupportedException`.

`engine.scoreNextTokenFromTokens(...)` takes the prompt as token IDs, with the
same `candidates`, `topK` and `reusePromptPrefix`. As with
`generateFromTokens`, the IDs are used as given: no BOS is added and nothing is
tokenized.

```dart
final scores = await engine.scoreNextTokenFromTokens(ids, topK: 5);
```

It needs native llama.cpp with a decoder-only model; check
`engine.supportsTokenPromptScoring`. WebGPU and LiteRT-LM throw
`LlamaUnsupportedException`.

Native llama.cpp diffusion language models support embeddings and
[diffusion generation](#diffusion-language-models). Next-token scoring throws
`LlamaUnsupportedException`. Exact token prompts and infill are unavailable.
WebGPU bridge assets v0.1.117+ refuse autoregressive generation, next-token
scoring, exact token prompts and infill on these models.

To read the probability of each token a generation produces instead, set
`GenerationParams.topLogprobs` on native llama.cpp or WebGPU with bridge
assets v0.1.112+ and `supportsTokenLogprobs`; see
[Token log-probabilities](../configuration/runtime-parameters#token-log-probabilities).
