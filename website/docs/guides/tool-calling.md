---
title: Tool calling with local models
sidebar_label: Tool calling
description: Define tools with ToolDefinition, control them with ToolChoice, and run a template-aware tool-calling loop with a local model.
---

Pass `ToolDefinition`s to `engine.create` or `ChatSession.create`. The model's
chat template renders them, and the parser returns the model's calls as
`chunk.toolCalls`. `session.sendWithTools` runs the calls with each tool's
`handler` until the model answers; `create` and `engine.create` only return
the calls, and your code runs them. Runtime-specific limits are under
[Runtime notes](#runtime-notes).

## Define a tool

`handler` is optional: leave it out for a tool your app runs itself.

```dart
final weatherTool = ToolDefinition(
  name: 'get_weather',
  description: 'Get current weather for a city',
  parameters: [
    ToolParam.string('city', description: 'City name', required: true),
    ToolParam.enumType('unit', values: ['celsius', 'fahrenheit']),
  ],
  handler: (params) async {
    final city = params.getRequiredString('city');
    final unit = params.getString('unit') ?? 'celsius';
    return {'city': city, 'temperature': 22, 'unit': unit};
  },
);
```

## Run the tool-call loop

```dart
final engine = await LlamaEngine.load(
  LlamaModel(ModelSource.path('model.gguf')),
);
final session = ChatSession(engine);

final result = await session.sendWithTools(
  'What is the weather in Seoul?',
  tools: [weatherTool],
  maxRounds: 5,
);
switch (result.stopReason) {
  case LlamaToolLoopStopReason.completed:
    print(result.text);
  case LlamaToolLoopStopReason.unhandledToolCalls:
  case LlamaToolLoopStopReason.maxRounds:
  case LlamaToolLoopStopReason.contextExceeded:
  case LlamaToolLoopStopReason.truncated:
  case LlamaToolLoopStopReason.cancelled:
    print('Stopped (${result.stopReason.name}): ${result.pendingToolCalls}');
}
await engine.dispose();
```

Each round collects a reply. When it calls tools, `sendWithTools` runs the
calls concurrently and adds one tool message per call, in call order, with a
`LlamaToolResultContent` carrying the call's `id` and `name`; the next round
continues the turn without a new user message. `completeWithTools(parts)`
does the same for multimodal parts, and `completeWithTools(const [])`
continues the current turn.

One round of the loop, as `sendWithTools` runs it:

```mermaid
sequenceDiagram
    participant App
    participant Session as ChatSession
    participant Model as Engine and model
    participant Handler as Tool handlers

    App->>Session: sendWithTools(prompt, tools)
    loop Each round, up to maxRounds tool rounds
        Session->>Model: create(history, tool definitions)
        Model-->>Session: Reply with text or tool calls
        alt No tool calls
            Session-->>App: stopReason completed, with the answer
        else Tool calls
            Session->>Handler: Run the calls concurrently
            Handler-->>Session: Results, or an error map
            Session->>Session: Add one tool message per call
        end
    end
    Note over Session,App: Any other stop returns stopReason and pendingToolCalls
```

- **No handler:** a call to a tool without a `handler` runs `onToolCall`.
  Without `onToolCall`, the loop stops before running any call of that reply,
  with `unhandledToolCalls`; `result.pendingToolCalls` lists them. Add a tool
  message per call with `session.addMessage(...)`, then call
  `completeWithTools(const [], tools: ...)` to continue. Answer every call,
  even to decline it: until then the history ends with the calls, and
  templates such as Ministral 3's reject a new user turn.
- **Errors:** an exception from a tool, a call to an unknown tool name, or
  arguments that are not a JSON object become the tool result
  `{'error': message}`, so the model can recover. That puts the exception's
  text into the prompt and the session history; pass `onToolError` to choose
  the result, for example to redact secrets, or rethrow from it to fail the
  loop.
- **Bounds:** after `maxRounds` tool rounds, further calls are returned
  unrun with `maxRounds`. Calls proposed from a prompt that did not fit the
  context budget (`session.lastRequestFitContext == false`) are not run
  (`contextExceeded`). A reply cut off at `GenerationParams.maxTokens` or the
  end of the context (`finishReason` `length`) stops the loop with
  `truncated`, without running its calls: its text may be an unfinished
  tool call or thinking, not an answer. A reported limit takes precedence over
  any parsed calls: even complete calls before a partial second parallel call
  are withheld, so `result.pendingToolCalls` is empty for that reply.
  `result.completion` keeps its text and thinking; raise `maxTokens` and send
  the turn again. The whole turn is rolled back, including earlier tool
  rounds; effects of tools that already ran cannot be undone.
- **Cancel:** `engine.cancelGeneration()`, model unload or replacement, and
  engine disposal stop the loop with `cancelled`.
  Running tools finish first. A partial answer stays as the turn's reply.
  If a reply also reports a generation limit, `cancelled` takes precedence
  and the incomplete turn is rolled back.
- `toolChoice` applies to the first request only, so `ToolChoice.required`
  forces one call and later rounds can answer.

### History after a stop

Every stop leaves the session ready for a new user turn, except
`unhandledToolCalls`, which waits for your tool messages:

| Stop | `session.history` |
| --- | --- |
| `completed` | Keeps the turn, ending with the answer. |
| `cancelled` during the answer | Keeps the turn, ending with the partial answer. A cancel before the answer's first token may keep an empty answer or roll back, depending on timing, backend, template and parser; check `result.rolledBack`. |
| `unhandledToolCalls` | Keeps the turn, ending with the calls to answer. |
| `maxRounds`, `contextExceeded`, `truncated`, other `cancelled` stops, or an error | Rolls the whole turn back, from its user message on. |

A rolled-back turn would otherwise end with unanswered calls or tool results,
which some templates, such as Ministral 3's and Mistral Small 3.2's, cannot
render before a new user turn. `completeWithTools(const [], ...)` continues
the open turn, so its rollback also removes that turn's earlier messages,
including the tool results you added. Messages that other code added during the loop stay, while messages an
`addMessage` override stores for the turn go with it. A rollback edits the
history without calling `addMessage` or `reset`, so a `ChatSession` subclass
that mirrors the history should check `result.rolledBack`; a class that only
`implements ChatSession` is rolled back through `reset` and `addMessage`.
The matching rules are in the
[`completeWithTools` API docs](https://pub.dev/documentation/llamadart/latest/llamadart/ChatSessionToolLoopExtension/completeWithTools.html).

`result.rolledBack` tells whether the turn was removed. Tools that ran keep
their side effects: `result.messages` holds every message of the turn,
including their results, and `onMessageAdded` has already reported the ones
the call added. To resume a rolled-back turn, add `result.messages` back,
answer `result.pendingToolCalls`, and call
`completeWithTools(const [], tools: ...)`. After `truncated`, raise
`maxTokens` and send the turn again instead: `result.messages` ends with the
partial reply, and templates such as Ministral 3's can reject the next user
turn after it.

On WebGPU a cancel ends generation with a stream error; the loop still
reports it as `cancelled`.

To start a new chat while the loop runs, call `engine.cancelGeneration()`,
await the loop, then call `session.reset()`: a late reply from the
cancelled turn is not added to the new chat.

### Run the calls yourself

To stream each reply or control every call, collect the reply and add the
results yourself:

```dart
final tools = [weatherTool];
final reply = await session.create(
  [const LlamaTextContent('What is the weather in Seoul?')],
  tools: tools,
).collect();
for (final call in reply.toolCalls) {
  session.addMessage(
    LlamaChatMessage.withContent(
      role: LlamaChatRole.tool,
      content: [
        LlamaToolResultContent(
          id: call.id,
          name: call.name,
          result: await weatherTool.invoke(call.arguments),
        ),
      ],
    ),
  );
}
if (reply.toolCalls.isNotEmpty) {
  print(await session.create(const [], tools: tools).text());
} else {
  print(reply.text);
}
```

- Tool calls arrive complete, with JSON `arguments`, in the final chunk, whose
  `chunk.finishReason` is `LlamaFinishReason.toolCalls`. `collect()` returns
  them as `LlamaToolCallContent`s with decoded `arguments` (empty when they
  are not a JSON object; `rawJson` keeps the generated text).
- `ChatSession` stores the assistant's tool calls in its history.
  `session.create(const [])` continues from the tool results without a new
  user turn.
- With `engine.create`, append the collected `completion.message` (a
  `LlamaToolCallContent` per call) and the tool messages to your own list
  before the next call.
- Check `call.name` and its arguments before invoking a tool. Validation of
  generated calls against legacy `ToolParam` definitions depends on the
  template format.
- Cap the rounds: a model can keep calling tools.

When a llama.cpp chat template uses `tojson`, decimal tool arguments and schema
values keep their full precision. Dart compiled to JavaScript treats an integral
double in the integer range as an integer. For example, `1.0` renders as `1`
and `1e+16` as `10000000000000000`.

For LFM2/LFM2.5, a quoted `<|tool_call_end|>` inside an argument is literal
argument data. Parsed tool calls preserve it until the actual envelope closes,
including when the response streams in small chunks.

Python-style LFM2 calls such as `[set_flag(enabled=True)]` use each declared
`ToolParam` type: booleans and null become JSON values, object/array parameters
retain their named position, and a declared zero-argument call yields `{}`.
For a string parameter, `value=False` remains the string `"False"`; copied
backslashes in Python-style string arguments remain literal. Ambiguous copied
text and escaped text are not globally unescaped. The existing JSON call form
keeps JSON string decoding. For a tool with one required plain string argument, auto grammar also preserves
parser-supported bare text and balanced object/list spellings as strings
(excluding `<` and `>` from unquoted copied spellings). Copied
path-like values may retain a trailing backslash or an unmatched opening quote,
in a singleton list without a terminal comma. Ambiguous copied spellings remain
non-executable; the grammar does not reinterpret them as a different value.
Other declarations and list forms retain their declared types and strict quotes.
An auto reply closed with a foreign XML tag such as `</function_call>` can remain
raw diagnostic text instead of being forced into an executable tool envelope.
This diagnostic form requires a schema-valid call prefix without a trailing
list comma, excludes `<` from its argument bytes, and excludes `<|` marker
prefixes from its tail. It never yields an executable call. Required/force-JSON and `none` behavior is unchanged.
For that one-string form, a direct string cannot continue a completed copied-path
call as argument data. Such values use the existing Python wrapper
`save_note(arguments={"text":"..."})`, whose JSON string encoding preserves the
value. The generation grammar requires exactly the declared inner property and
its type. If the declared property is named `arguments`, the envelope uses
`parameters` instead; parsed calls contain the declared argument.

Declare every argument with the correct type. This parser change does not add
canonical `ToolDefinition.fromJsonSchema` generation support for LFM2: the
existing capability gate still rejects it. Required calls retain the existing
JSON-list grammar. Tool markers inside recognized reasoning remain `thinking`
text and never become executable calls. Calls after the thought closes still
work, and literal `<think>`/`</think>` inside complete tool arguments stay data.

An explicit `parallelToolCalls: true` reaches the supported format's tool
grammar even when template probes do not recognize parallel assistant history.
The capability report still describes that history support; the flag does not
add an unsupported format or backend protocol. This corrects
[#1713](https://github.com/leehack/llamadart/issues/1713), while the reasoning
boundary is tracked by [#1714](https://github.com/leehack/llamadart/issues/1714).
LFM2/LFM2.5 `ToolChoice.auto` uses a schema-directed Python-call grammar on
native llama.cpp and supported Web bridge runtimes. It waits for a tool-start marker outside reasoning, allowing
ordinary text before a call, then enforces declared names, required and unique
arguments, value types, and the explicit parallel flag. Prompt tokens seed only
the penalty sampler, preserving sampling before activation without feeding the
prompt to the grammar. Required and force-JSON requests keep their JSON-list
grammar; `none` adds no tool grammar. The auto grammar permits a trailing list
comma and bounds formatting whitespace outside quoted strings, preventing
separator loops: eight characters per separator, or up to sixteen in an empty
call or container where two separators meet. Whitespace inside quoted argument
values, enum literals and quoted object keys is unchanged.

Use legacy `ToolParam` declarations for this path. Grammar expansion is bounded
to 4096 argument states; oversized declarations, arrays without a declared item
type, and string enum values containing both quote styles or ending in an odd
number of backslashes throw
`LlamaUnsupportedException`. Copied-string backslashes retain the parser policy
above. Grammar constrains structure and types, not the accuracy of copied text.

The new auto path requires both lazy grammar and prompt penalties with grammar.
Web requires assets v0.1.82+ whose loaded core reports both `lazyGrammar` and
`penaltyPromptTokensWithGrammar`. Missing, false or non-boolean reports reject
before inference. This scoped Web route is text-only; ordinary grammar requests
keep their previous prompt-penalty behavior. A custom backend must implement
`BackendPromptPenaltyGeneration` from `package:llamadart/backend.dart`, report
its loaded runtime's truthful capability, and implement the scoped generation
route; interface presence alone is insufficient. Optional native chat cannot
bypass this route; a backend requiring structured chat input rejects the
combination before generation. Nested object keys support quoted and
backslashed names through parser-compatible literals. Existing generic auto fallback
is separate. See [#1715](https://github.com/leehack/llamadart/issues/1715);
length-truncated diagnostics are described below.

In LFM2/LFM2.5 JSON tool calls (`ToolChoice.required`, or a prompt carrying
LFM2's `Force JSON schema.` marker), string arguments keep a double quote the
model left unescaped when no closing quote could stand there, so
`print(f"hi {name}")` arrives whole. A quote followed by `,`, `}` or `]`
(except `}"`) still ends the string. When the model never writes the closing
quote of the last string argument, the call still ends at exactly
`}}]<|tool_call_end|>`. The closers take no intervening whitespace, and the
unfinished string cannot end in a raw `"` or `"}`
([#1609](https://github.com/leehack/llamadart/issues/1609)). Plain strings may
hold `<|` (`text <| f x`), including when the last string has no closing
quote. The grammar reserves the literal `<|tool_call_end|>`
([#1987](https://github.com/leehack/llamadart/issues/1987)).

When a backend reports a length cutoff inside an LFM tool envelope,
`chunk.partialToolCalls` and the collected `reply.partialToolCalls` preserve
recognized named calls as raw diagnostic records. Their `function.arguments`
is the exact generated argument text: Python keyword arguments or JSON value
text, including unfinished containers, quotes and escapes. Complete prefixes
inside that unfinished list keep their order too; this does not make them
executable. A recognized argument opener with zero emitted argument bytes
preserves the empty raw string; it never fabricates `{}` or a closing token.
A name without an argument opening produces no diagnostic call. Unknown names
may remain in diagnostics; this does not declare or validate a tool.
The unfinished envelope stays out of answer text, while preceding answer and
reasoning content remain available. All executable calls are still withheld at
length, including complete calls from an earlier closed envelope.

Never execute diagnostic records, decode them as typed tool arguments or append
them as tool calls to history. `completion.message`, `ChatSession` history and
automatic tool loops exclude them. Natural EOF and cancellation retain their
existing parsing behavior and expose no `partialToolCalls`; diagnostics never
establish why generation ended. `ToolChoice.none` and parsing-disabled output
stay literal.

```dart
final reply = await engine.complete(messages, tools: tools);
for (final diagnostic in reply.partialToolCalls) {
  print('${diagnostic.function?.name}: ${diagnostic.function?.arguments}');
}
// Run only reply.toolCalls through the normal tool workflow.
```

Solar Open replies may contain several content-channel segments. Parsed and
streamed completions preserve each accepted segment and the whitespace between
them, while removing the channel framing.

`LlamaToolResultContent.result` may be any JSON-compatible value. Non-string
results are JSON-encoded into the prompt; strings pass through unchanged. A
message with several results is rendered as one tool message per result.

### Tool-result media

A tool can return images or audio with its result. Return a `LlamaToolOutput` from a
handler or `onToolCall`, or put the parts in `LlamaToolResultContent.content`
yourself:

```dart
final camera = ToolDefinition(
  name: 'take_photo',
  description: 'Takes a photo and returns it.',
  parameters: const [],
  handler: (params) async => LlamaToolOutput(
    output: {'ok': true},
    content: [LlamaImageContent(bytes: await takePhoto())],
  ),
);

if ((await engine.capabilities).toolResultMedia
    .contains(LlamaToolResultMedia.image)) {
  await session.sendWithTools('What is in front of the camera?', tools: [camera]);
}
```

For a recording handler, check for `LlamaToolResultMedia.audio` and return a
`LlamaToolOutput` with `LlamaAudioContent` in its `content`.

The tool turn holds the result as text (JSON for a non-string result, nothing
for `null`), then each `content` part in order. Text parts are joined by a
newline, and each attachment becomes a media marker, as llama-server renders
`image_url` and `input_audio` parts. Without media, templates that read typed
content receive typed text parts. Attachments reach the model in prompt order.

In a manual loop, `ToolDefinition.invoke` returns the handler's
`LlamaToolOutput` as is: pass its `output` as `result` and its `content` as
`content`. A `LlamaToolOutput` `result` throws `LlamaArgumentException`.

Support is a chat-format property:

| Requirement | Supported |
| --- | --- |
| Runtime | Native llama.cpp supports images and audio with the corresponding projector. WebGPU supports images with a vision projector and bridge assets v0.1.75+ with the `supportsVision()` and `getCompletionCapabilities().lazyGrammar` probes. |
| Chat formats | Hermes-style `<tool_call>` templates, Qwen3.5/Qwen3-Coder XML (`ChatFormat.qwen3CoderXml`) and Gemma 4 (`ChatFormat.gemma4`) on native and on Web when the bridge checks pass. Only Qwen3-VL with a Hermes-style template has real-model qualification on Web. Qwen XML and Gemma 4 are unqualified on Web. See the [support matrix](../platforms/support-matrix) for model and backend results. |
| Media | Native images take a local `path` or encoded `bytes`. Native audio takes a local `path`, encoded `bytes` such as WAV, or PCM `samples` as a `Float32List`. Web images require non-empty `bytes` and use the bridge's image and generation limits. |

`LlamaEngineCapabilities.toolResultMedia` reports each modality for which the
runtime, projector and loaded model's template pass the capability checks.
Native audio was qualified on Gemma 4 E2B on macOS CPU and Metal. The following
throw `LlamaUnsupportedException` before rendering or dispatch, including
session history budgeting:

- other formats, such as Llama 3.2 Instruct, even for text
  `content`, and a request that routes to the generic format (a response
  schema with tools);
- LiteRT-LM and other runtimes, a projector missing the requested modality,
  Web audio, or older Web bridge assets;
- video, URL-only images, or Web images without non-empty bytes. Resolve
  images in the app before returning them on Web;
- a template that renders a tool result's marker other than once.

Core sets no global byte or pixel limit for native images. The Web bridge uses
the same limits for images in tool results and user messages. WebGPU supplies
an image limit of 1,048,576 pixels and a maximum edge of 1,280 pixels. Its bridge
defaults to 256 generated tokens per media completion. The CPU Wasm route uses
thread-dependent image limits and a generation cap of up to 256 tokens. Apply
size and dimension limits in the app and resolve remote URLs before returning
`LlamaToolOutput`. Genkit apps can use
[`LlamaDartMediaResolver`](../integrations/genkit) for media resolution.
Use `ImageGenerationEngine` for batch image generation.

Nested tool calls, tool results, thinking parts and audio without a source throw
`LlamaArgumentException`. Image/audio parts beside `LlamaToolResultContent`,
or on a tool-role message, throw; put them in `content` instead.

For an OpenAI-compatible reference, see
[OpenAI-compatible server](../examples/llamadart-server).

## Import a JSON Schema

Use `ToolDefinition.fromJsonSchema` when another library already provides the
input schema. The factory owns a deep copy; `toJsonSchema()` returns a fresh
copy. Its `parameters` list is empty, so integrations must read `toJsonSchema()`.

```dart
final ToolDefinition searchTool = ToolDefinition.fromJsonSchema(
  name: 'search',
  description: 'Search selected collections',
  schema: {
    'type': 'object',
    'properties': {
      'query': {'type': 'string', 'minLength': 1, 'maxLength': 2000},
      'collections': {
        'type': 'array',
        'items': {'type': 'string'},
        'minItems': 1,
      },
    },
    'required': ['query', 'collections'],
    'additionalProperties': false,
  },
  handler: (params) async => {
    'query': params.getRequiredString('query'),
    'collections': params.getList('collections'),
  },
);
```

The initial subset supports scalar types, nested objects and arrays, scalar
`enum`/`const`, nullable type lists, `anyOf`, string length and array item
bounds, and boolean or schema-valued `additionalProperties`. The root must be
an object. Missing `additionalProperties` means `true`; the existing
`ToolParam` constructor keeps its closed-property behavior.

References (local and remote), patterns, numeric bounds, `oneOf`/`allOf`, tuple
arrays, container literals and unsupported constraint combinations throw
`LlamaUnsupportedException`. Malformed schemas throw `LlamaArgumentException`.
This API supports a bounded subset of JSON Schema.
Nonempty annotation-only untyped property schemas accept any JSON value;
annotations and unknown `x-*` metadata are preserved. For empty tool-property schemas, use an explicit `type`; response schemas
keep their existing `{}` object grammar. Response schemas share the rejection of unsupported constraints
and bounds above 2000, but support a wider subset (for example local references
and compiled patterns). Decoded model tool arguments are limited to 128 container
levels in final and partial parsing; deeper values throw `LlamaInferenceException`.

`toJsonSchema()` and `toJson()` return the validated schema with object
defaults made explicit: every object schema includes `properties` (empty when
absent) and `additionalProperties` (`true` when absent).

### Limits

Imported schemas may come from untrusted sources, so the factory bounds them
and throws `LlamaUnsupportedException`, naming the keyword or path and the
limit, when a schema exceeds one:

| Limit | Value |
| --- | --- |
| JSON nesting of the schema document, including `default`/`examples` values | 128 levels |
| Subschema nesting | 32 levels |
| Subschemas plus undeclared `required` names per tool | 1024 |
| `anyOf` alternatives | 64 |
| `enum` values | 1024 |
| Property name length | 128 characters |
| `minLength`, `maxLength`, `minItems`, `maxItems` | 2000 (inclusive) |
| Generated grammar per tool | 262,144 characters |

The bound limit is llama.cpp's grammar repetition limit
(`MAX_REPETITION_THRESHOLD`, 2000): the grammar parser of the llama.cpp release
the native runtime ships (upstream `v0.9.0`) rejects a repetition count above
2000 and silently drops a larger upper bound. The schema factory rejects bounds
above 2000 so those constraints cannot be lost.

Numbers in tool-call and response grammars are limited so that each decodes to
a finite value: at most two exponent digits, and at most 200 integer digits (16
in rules converted from a schema).

The grammar for all tools in a request is checked again before generation on
runtimes that support grammar constraints. It throws `LlamaUnsupportedException` when llama.cpp
would refuse to load it: a repeated group whose symbols times its repetition
count exceed 2000. Hermes, for example, puts every schema tool inside one
repeated group, so about 2000 schema tools exceed it.

Since `v0.8.0`, the llama.cpp grammar parser also refuses a grammar nested or chained
more than 256 levels deep. Generated schema grammars keep a list of up to 1023
optional properties under that, but a `$ref` alias chain of 255 or more
levels, or an object with more than about 7000 optional properties, still
exceeds it and fails to load. A grammar above it makes generation throw
`LlamaInferenceException`, on Web as on native. On Web, a schema of about 7000
or more properties or a grammar of 1 MB or more instead traps the runtime, and
later generations can fail until the page reloads; keep tool schemas well below
that.

| Selected tool format | Canonical schema support |
| --- | --- |
| Generic JSON fallback, Hermes, Mistral Nemo JSON | The subset above |
| GLM-4.5, Laguna, Hunyuan V3 | Closed root objects with scalar properties; GLM/Laguna also support string enums |
| Other formats | Rejected before generation |

Active schema tools require grammar-constrained decoding. Native llama.cpp
supports it. LiteRT-LM is rejected, and WebGPU is limited as described under
[WebGPU](#webgpu). `ToolChoice.none` can retain declarations for replay
without enabling calls. Final parsed calls and direct `invoke` arguments are
validated before handlers run; the final parse checks names and arguments only
when a schema tool is in the request, and only schema tools' arguments. A schema constrains the input shape; the app still controls
tool permissions and side effects.

Active schema tools cannot be combined with `responseFormat`, which would
replace the tool grammar. Use separate requests. Undeclared calls and malformed
tool envelopes fail the turn before handlers run. In an open object, an extra
property cannot reuse a declared or required property name, so those
properties keep their own schema. Escaped spellings of a declared name (such as `\u0063ity`)
are rejected too: where a declared name continues with a character, an extra
name cannot spell that character as a `\u` escape. Where a declared name needs
a JSON escape (such as `a"b`), the grammar also rejects extra names with a
different escape at that position (such as `a\nb`). Open objects whose
declared names would add more than 65,536 characters of exclusion rules to one
grammar accept any extra name instead; for tools, final validation still checks
declared properties.

In Hermes `auto` mode, a JSON object with a `name` key outside a
`<tool_call>`, `<tool>` or `<function…>` envelope stays answer text unless it
is a complete call to a declared tool, which is then validated like any other
call. A reply cut off by `maxTokens` or the context size finishes with
`length` (tool loops stop with `truncated`) rather than failing as a malformed
call.

When a Hermes template forces reasoning open (such as QwQ), the
`ToolChoice.required` grammar accepts reasoning closed by `</think>` before the
calls, for schema and `ToolParam` tools.

With Qwen3-Coder XML templates (Qwen3-Coder, Qwen3.5, Qwen4, StepFun3.5-Flash,
Nemotron 3 Nano, LFM3), a call counts, as in llama-server, only with a line break
after each tag and around each value, and with its required arguments before
its optional ones; a string value is kept as generated, up to the first
`\n</parameter>\n`. The tool-call grammar enforces the same shape and, unlike
llama-server's, limits a string enum to its values. As in llama-server, the grammar applies from the first token, with no lazy trigger,
for `ToolChoice.auto` and `required`: it accepts a thought and any text
without `<tool_call>` before the calls, and `auto` also accepts a reply with
no call. `ToolChoice.required` needs a call, so leave room in `maxTokens`: a
reply that spends it first ends with `length` and no call. On WebGPU, `auto`
applies the grammar without lazy-grammar support. The
Qwen3-Coder template has no thinking, so its first required call may also leave
out `<tool_call>` and start at `<function=name>` for a declared tool. Only a
required call does: with `ToolChoice.auto`, a declared `<function=name>` is
text, and the reply keeps it and everything after it, and the grammar takes it
as text. llama-server instead scans for that tag, ends the content there and
constrains the call.

LFM3 replays ordinary tool results inside `<tool_response>`.
Qwen4 replays them in `<|im_start|>tool` turns.

### Deferred tools

LFM3's template can keep a tool out of the prompt until a tool result
reveals it, as llama-server does with `defer_loading` and `tool_reference`.
Set `deferLoading: true` on the `ToolDefinition`, and name the tools a result
reveals in `LlamaToolResultContent.toolReferences`, or return them from a
handler as `LlamaToolOutput.toolReferences`:

```dart
final tools = [
  ToolDefinition(
    name: 'tool_search',
    description: 'Search for tools',
    parameters: [ToolParam.string('query', required: true)],
    handler: (params) async =>
        const LlamaToolOutput(toolReferences: ['buy']),
  ),
  ToolDefinition(
    name: 'buy',
    description: 'Buy an item',
    parameters: [ToolParam.string('id', required: true)],
    deferLoading: true,
    handler: (params) async => 'ok',
  ),
];
```

The template writes each referenced tool's definition in an
`<additional_tools>` block of that tool turn, after the result text and its
`content`; references cannot sit between text parts. A result whose
`content` holds an image or audio part renders as one text with media markers,
and its references are ignored with a logged warning, as llama.cpp does. Send
every deferred tool
with every request: the template throws `LlamaInferenceException` for a
reference to a tool the request does not declare. The model can call a
deferred tool before it is revealed, because the grammar and parser take
every request tool, as in llama-server. Under `ToolChoice.none`, the
template still gets every tool, so the listed tools and the references
render, with no grammar. A request with deferred tools selects a
GGUF's `tokenizer.chat_template.tool_use` under every `ToolChoice`, as
llama.cpp does.

Only chat templates that render both take them. The engine checks by
rendering one fixed probe history, without a generation prompt: without
references the template must write the ordinary tool's name, description and
parameters once and leave every deferred tool out; with references it must
write the name, description and parameters of each referenced tool once,
after the result text and in reference order, with no end of a turn or start
of another between the tool turn and the definition, leave the unreferenced
deferred tool out, and write neither `tool_reference` nor `defer_loading`.
The probe reads where turns start and end from the template's own user and
tool turns. It checks that one history, not every request: for any other
request the template decides what the prompt holds, as in llama.cpp. LFM3's
template passes. Other templates (the LFM3-Audio GGUF template included) and
requests without a template throw `LlamaUnsupportedException`.

LiteRT-LM, native or Web, applies its own chat template and throws
`LlamaUnsupportedException` for deferred tools under every `ToolChoice`: in
`create` and `chatTemplate`, in chat sessions and tool loops before any
request to the runtime, for a reference among the `parts` of
`LlamaEngine.generate` before any request to the runtime, and in
`LiteRtLmRuntimeClient`, for a `defer_loading` key in a tool declaration or a
`tool_reference` content part, read from the decoded JSON. The backends copy
each `ToolDefinition.toJson()` when the call is made and send that copy.
llama.cpp's `generate` applies no template and ignores references among its
`parts`.

On every Qwen XML template, LFM3 included, a `ToolDefinition.fromJsonSchema`
tool throws `LlamaUnsupportedException` at render under `ToolChoice.auto` and
`required`. Under `ToolChoice.none` it renders with no grammar, and the
template gets every request tool, as in llama-server: it lists the tool, or,
when it is deferred and referenced, writes its definition in that tool turn.
The factory already rejects schemas using `$defs`,
`pattern`, numeric bounds, `oneOf` or `allOf`. llama-server built a grammar for
all 15 schema shapes tested in `auto` and `required`, but not for every valid
schema: it returned HTTP 500 for a tuple using `prefixItems` with `items:
false`. Declare LFM3 tools with `ToolParam`, which the grammar and parser handle
as llama-server does.

`required` may name a property that `properties` does not declare: the
grammar requires that key, with a value matching `additionalProperties` (any
JSON value when it is `true`). In a closed object (`additionalProperties:
false`) such a name throws `LlamaArgumentException`, because no object can
satisfy it. Response schemas still require `required` to name declared
properties.

## Generic JSON fallback

For templates without a recognized tool-call format, and for Gemma 2/3/3n,
llamadart keeps its generic JSON fallback when tools are passed with
`ToolChoice.auto` or `ToolChoice.required`. It adds a JSON instruction
after your system message (it becomes the system message when you give none,
and goes before the first message for templates without a system role),
builds a grammar from the supplied tools for runtimes that support it, and
parses output such as:

```json
{"tool_call":{"name":"get_weather","arguments":{"city":"Paris"}}}
```

An ordinary answer uses `{"response":"Hello!"}`. The parser returns the
answer or tool call through the same API as a model-specific format. Your
application still decides whether to invoke the tool.

This fallback is an intentional extension to the tested llama.cpp versions
(`b10549` and `v0.5.0`, commit `7fe450e19`). For the tested ChatML Hermes-3,
SmolLM2 and SmolVLM templates, those versions render without tool definitions
or a tool grammar and return JSON tool envelopes as ordinary text. Matching
that behavior would remove llamadart's existing fallback. The template in the
actual model file determines routing; a model family name alone does not.

### What the fallback does not guarantee

A valid JSON shape does not establish that a model chose the correct tool or
arguments. Generic calling depends on instruction following and should be
validated with the exact model and task.

The generic grammar keeps JSON strings strict: a raw `"` ends the string, and
a string left open is not read as a call. The LFM2 readings above do not apply
to it.

Tool definitions are passed to the template, but a template that ignores its
`tools` variable can omit names, descriptions and parameter documentation
from the prompt. The generic instruction only explains the JSON envelope;
it does not insert a tool catalog. The grammar can constrain names and
argument shapes without explaining their meaning to the model. Inspect
`engine.chatTemplate(...)`; if the definitions are missing, provide them in
your system instruction or use a template with native tool support.

`ToolChoice.none` disables the fallback tool instruction and tool grammar for
these templates. On native LiteRT-LM `v0.21.0-3`+, `ToolChoice.required`
uses native constraints when the loaded model's processor compiles them for
the requested tools, as Gemma 4 E2B can. `ToolChoice.auto` uses
unconstrained decoding. `(await engine.capabilities).supportsConstrainedToolCalling`
reports whether a canonical single-tool `required` probe succeeds. If native
LiteRT-LM cannot enforce the request, `ToolChoice.required` throws
`LlamaUnsupportedException`. The error names the rejected tool declarations.
When the request contains a quote or line break in a tool or parameter name,
the error identifies the affected name and parameter path. For a required turn
with tools, set `parallelToolCalls: false` and end the turn with a user or tool
result message. A request with no tools can generate a text reply.
`ToolDefinition.fromJsonSchema` remains unsupported on LiteRT-LM because
LLGuidance compiles only a parameter subset. See
[Chat templates and output parsing](./chat-template-and-parsing) for runtime
routing and [model families](../getting-started/model-families) for formats.

Gemma 4 can recover loose JSON and standalone function calls alongside its
native tool envelopes when the name matches a declared tool. A function call
must have a well-formed, closed argument list followed only by whitespace or
`;` and `</tool_call>` residue. A function spelling followed by explanatory prose
stays text. JSON inside Markdown code fences or inline backticks stays text.
The parser keeps prose around recovered JSON calls, strips adjacent residue,
and collapses horizontal whitespace at the junction to a single space. A
semicolon inside a `<tool_call>` wrapper does not start another fallback call.
During streaming, rejected syntax releases promptly. The parser holds prose
after a recovered loose JSON call until the stream ends or a native call
takes precedence. A native winner restores the literal fallback text.

For Gemma 4, the parser drops undeclared keys from argument objects that
explicitly set `additionalProperties: false` in `ToolDefinition.toJsonSchema()`.
This applies to directly declared nested objects and to calls recovered by the
fallbacks. Objects with `patternProperties`, `unevaluatedProperties`, or
`propertyNames` keep their keys. When `patternProperties` is present, values
without an explicit property declaration keep their original shape. Inside
`anyOf` or `oneOf`, the filter applies the one branch that can describe an
object, such as a nullable closed object, and keeps every key when more than one
branch could apply. A wrapper name such as `arguments` or `input` stays as an
argument only when every closed level, the root or that branch, declares the
name with a property or pattern; otherwise a closed level decodes an undeclared
wrapper whose value is a JSON string. Patterns match with Unicode semantics, so
`\p{L}+` works. Open objects and legacy `ToolParam` objects retain extra keys
during parsing.

### Tool results on templates without a tool role

Gemma 2/3/3n and older Mistral templates reject the `tool` role. When such a
template fails to render a request with tool results, and accepts a tool
result as a user message, llamadart renders the request again with each run
of consecutive results as one user turn, such as:

```json
{
  "tool_response": {
    "tool": "get_weather",
    "content": "{\"temperature_c\":21}",
    "tool_call_id": "call_1"
  }
}
```

The earlier tool calls appear as JSON in the model turn, with or without
tools on the follow-up request. This restores the tool-result polyfill of
llama.cpp's former minja engine (for example `b6000`); the tested `b10549`
fails the same request with the template's role-alternation error. A request
that the template renders as given, and any template that renders the `tool`
role itself, is unchanged. On the retry, a user message immediately after the
results is appended to their user turn with a newline, so the template still
receives alternating roles. For example, `user → assistant(tool call) →
tool(result) → user("And Rome?")` becomes `user → assistant →
user(result JSON + "\nAnd Rome?")`. Only the render input changes; the app's
history stays intact. This follow-up case also fails in llama.cpp's `b10549`
template set ([#1118](https://github.com/leehack/llamadart/issues/1118)).
With Ling 3.0 (Bailing V3) templates, a call is `<tool_call>name` followed by
`<arg_key>`/`<arg_value>` pairs, as in llama-server: a string argument is kept
as generated, up to the first `</arg_value>`, any other must be JSON, and a
Hermes JSON call stays content. Unlike llama-server's, the grammar limits a
string enum to its values. A `<tool_call>` ends the thought, and the
`ToolChoice.required` grammar accepts a thought and any text before the calls,
so leave room in `maxTokens`. Canonical JSON Schema tools are not qualified for
this format.

A later assistant turn still separates tool rounds, and unrelated consecutive
user messages retain the template's usual validation.

### Inkling tool calls

Inkling 1 and 2 use JSON blocks with `name` and `args` after
`<|content_invoke_tool_json|>`. Use legacy `ToolParam` definitions.
`ToolChoice.auto` allows a plain answer and validates the call body when the
tool token appears. `ToolChoice.required` requires a declared function name.
Enable `parallelToolCalls` to permit multiple call blocks; without it the
parser returns only the first call. A call whose `args` is not a JSON object
gets `{}` as arguments, as in llama.cpp. Text blocks after a call stay as
content, which llama.cpp drops. Use a separate
request for `responseFormat` when you also need Inkling tool calls.

Return text or JSON as `LlamaToolResultContent.result`. Structured
`LlamaToolResultContent.content`, including images, is unavailable for
Inkling and throws `LlamaUnsupportedException`.

### Argument types in tool grammars

For MiniMax M2, MiniCPM5, Seed-OSS, Apriel, MiMo, Kimi K2 and Inkling, the
tool-call grammar holds each tool's arguments to their types and string enums.
An argument that may be any string stays free text in the XML formats.
Kimi K2 and Inkling take each tool's arguments as one JSON object, so their
grammar also requires the required ones. It takes arguments and nested object
properties in any order; it may accept a repeated key, and in an object with
more than six required properties it does not require them.
Unlike llama.cpp's, the Inkling grammar checks arguments too; with
`ToolChoice.auto` it still takes any arguments for an undeclared name. A schema
whose rule llama.cpp could not load is left unconstrained. The grammar does not
replace validating the call before you run it.

## Tool choice semantics

- `ToolChoice.none`: disable tool calls for that request. Qwen XML templates
  (Qwen3-Coder, Qwen3.5/3.6, Qwen4, LFM3) still list the request's tools in the
  prompt, with no grammar, as llama-server does; most other formats leave them
  out.
- `ToolChoice.auto`: model decides whether to call tools.
- `ToolChoice.required`: model must emit tool calls. Where the format lets a
  thought or text precede them (Qwen3-Coder XML, Ling 3.0, Hermes after a
  forced-open thought), a reply that uses up `maxTokens` first ends with `length` and no
  call, as in llama-server.

### GigaChat V3

Use legacy `ToolParam` definitions with GigaChat V3. A reply can contain
one JSON tool call after optional text, including when
`parallelToolCalls` is enabled. The call object must put `name` before
`arguments`. The parser checks the name and arguments against the declared
tools. A call that violates the field order or the declared tool schema stays
in the reply's `content`.

### Muse Spark

Use legacy `ToolParam` definitions with Muse Spark. `to=commentary` streams
visible content before a tool call. Both `to=tool` and a named recipient can
carry an ATEM call. Set `parallelToolCalls` to allow several call frames.

### Olala

Use legacy `ToolParam` definitions. Olala keeps call IDs and returns calls
from the `tools` channel when every name is declared and its arguments
match the declaration. A malformed tools channel stays in `content`.
`<toolcalls>` quoted in the `final` channel also stays in `content`.
Tool names containing `</name>` throw `LlamaUnsupportedException`.

### K2 Horizon

Use legacy `ToolParam` definitions. Set `reasoning_effort` in
`chatTemplateKwargs` to `high` (default), `medium`, or `low`. Set
`tool_call_format` to `xml` (default), `xml_typed`, or `json`. XML
string values are returned as written. The grammar limits a string enum to its
values, and a call with any other value stays in `content`.

XML and typed XML refuse tool names containing a line break or starting
with `{` after leading whitespace, and parameter names containing
`</ifm|arg_key>`. Set `tool_call_format: "json"` to use those names.

### Apertus v1.5

Apertus v1.5 uses arrays of single-key JSON objects, where the key is the tool
name. `ToolChoice.auto` triggers its lazy grammar on `<|tools_prefix|>`.
`ToolChoice.required` applies grammar from the first token and permits an
optional thought and text before the call. Both modes enforce
`parallelToolCalls` in the grammar and accept the complete array when
generation ends before `<|tools_suffix|>`.

The parser extracts only the first `<|tools_prefix|>` envelope and the leading
thought block in each assistant turn. Additional envelopes and thought blocks
remain literal text in `content`. With `parallelToolCalls` enabled, the first
envelope can contain multiple calls. This matches the single-envelope and
leading-thought behavior in [llama.cpp at `1579b025`](https://github.com/ggml-org/llama.cpp/blob/1579b02545274244eb159d204218d8dfab37baf0/common/parsers/apertus.cpp#L100-L140).

### WebGPU

On Web with WebGPU (llama.cpp), lazy tool-call grammars require the loaded
bridge core to report `lazyGrammar` (`v0.1.75+` assets). Check
`(await engine.capabilities).supportsLazyGrammar`. Supported runtimes retain
the grammar and triggers for `ToolChoice.auto`, including schema-backed tool
loops, and keep the prompt outside repetition/presence penalties as native does.

On older or incompatible cores, `ToolChoice.auto` keeps best-effort parsing
without the lazy template grammar. Explicit `grammarLazy`, custom grammar roots,
and schema-tool requests needing a lazy grammar throw
`LlamaUnsupportedException`. Non-lazy required-tool grammars remain supported.
This capability does not establish LFM2 auto Python-call grammar enforcement;
that separate template contract is tracked in
[#1715](https://github.com/leehack/llamadart/issues/1715).

Parser details, such as call validation against the supplied tools, are in
[Template engine internals](./template-engine-internals#tool-call-parsing).

## Runtime notes

Automatic loops (`sendWithTools` and `completeWithTools`) require reliable
runtime termination reporting, so that a reply cut off at `maxTokens` or the
context stops the loop as `truncated` without running its calls. Native
LiteRT-LM reports why a reply ended on runtimes whose
`stream_proxy_finish_reason_abi_version` export returns 1: litert-lm-native
`v0.18.0-3` and later, including the default pin.

LiteRT-LM Web `@litert-lm/core@0.21.0` reports `finish_reason: 'max_tokens'`
when the context fills. The runtime reports `'stop'` for both an end-of-turn
token and `maxOutputTokens`, so
`LlamaBackend.withTextHistory()` (or `LiteRtLmBackend.withTextHistory()`)
also reads the runtime's token counts
([#919](https://github.com/leehack/llamadart/issues/919)). The load enables
the runtime's benchmark record, probes it with a one-token turn, and reads
the context size the runtime enforces from its rejection of an over-long
prompt: a model with a fixed KV cache can hold fewer tokens than
`contextSize`, which the runtime does not report otherwise. The runtime ends
a turn at an end-of-turn token, when its decode steps reach `maxTokens`, or
when the conversation fills that context. A reported context fill or a count
at either limit produces `length`. The end-of-turn token counts as a
decode step, so a reply whose last token lands exactly on `maxTokens` is also
reported as `length` and stops an automatic loop as `truncated`: give replies
headroom.

Older native runtimes, Web runtimes that fail the probe and the default Web
constructors throw `LlamaUnsupportedException` before starting the loop or
modifying its history, including when resuming a turn or passing an empty
tools list. Plain `ChatSession.create` and `LlamaEngine.create` remain
available there for manually managed completion; their LiteRT-LM `stop`
finish reason does not prove the model reached EOS. Do not execute calls
automatically based on that value or infer truncation from output length.

LiteRT-LM Web runs manual tool calling through `LlamaBackend.withTextHistory()`
(or `LiteRtLmBackend.withTextHistory()`) on `@litert-lm/core@0.21.0`, when the
loaded runtime reads `preface.tools`; `supportsToolCalling` reports it, and the
default constructors report `false`. Tools go to the runtime's own template, the
runtime parses the model's calls into `tool_calls`, and `create` returns them as
`toolCalls`; text the model writes before or after a call stays the reply's
content. Add one `LlamaToolResultContent` message per call, as in the
manual loop above; assistant calls and results reach the runtime in the shape
native LiteRT-LM sends. `ToolChoice.none` declares no tools, while
`ToolChoice.required`, `parallelToolCalls`, tool-result `content` and media
throw `LlamaUnsupportedException`. Automatic loops run there when the load's
token-count probe passes, as described above.

GPT-OSS channel and assistant frames wait for final parsing, including headers
continued from the model's prompt, with or without tools. Ordinary prose streams
normally, and `ToolChoice.auto` allows text without a call.
Its reasoning comes from channel frames; literal `<think>`/`</think>`
text stays literal, including in tool arguments. Gemma 4 preserves visible text
after a tool envelope, including its whitespace, across split token delivery.
Final parsing also recovers text and later calls after a malformed envelope
with an unclosed string delimiter.
Calls still arrive complete in the final chunk.

Harmony XML templates (Reflection Beam: `<|constrain|>xml` with
`rfl:parameter`) stream channel frames like GPT-OSS, but tool calling is not
implemented: a request with tools throws `LlamaUnsupportedException` unless
`ToolChoice.none` is set ([#1165](https://github.com/leehack/llamadart/issues/1165)).

LLM-jp-4.1 templates (`chat_format=llm-jp-harmony-v1`) call tools through
GPT-OSS-style frames; set `parallelToolCalls` to allow several calls in one
reply.

MiniMax M3 recognizes its namespaced tool-call opener. Quoted markup such as
`<tool_call>` stays visible before a namespaced call, including when it arrives
in several chunks.
