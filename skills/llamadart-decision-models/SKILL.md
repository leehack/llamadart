---
name: llamadart-decision-models
description: >-
  Use when classifying, routing or rating input with llamadart without
  generating text: loading a Laya-style decision model (ModernBERT GGUF plus a
  .safetensors head) or an LFM3 d1, vLLM d3, pplx-decider, Nemotron 3.5 Decision or Clef-Flash GGUF with DecisionEngine, asking
  typed choice, score or yes/no
  questions with DecisionKey, gating on confidence, scoring option letters
  with engine.scoreNextToken on an instruction model, or fine-tuning and
  shipping a custom decision head.
---

# Decision models with llamadart

## Glossary

The API keeps the names of TypeSafe's Jev API (https://docs.typesafe.ai/) and
Laya's `system_one` format (https://huggingface.co/convaiinnovations/laya):

- System One (`systemOne`): answer typed questions about an input in one fast
  encoder pass per question, without generating text.
- state: the text or JSON being judged. instructions: the question text.
- criteria: a question's options (labels, ordered levels, or yes/no
  descriptions).
- choice: pick one option. score: rate on ordered levels; the answer is the
  median level for LFM3 d1 or the expected level for the other families. noul: yes/no;
  the answer is the probability of true.
- confidence: how sure the model is, 0 to 1. actProbability: Laya's action
  signal. It is null for single-GGUF models and omitted from their JSON.

## Guidelines

- `DecisionEngine` answers typed questions about a state in one encoder pass
  per question, with no text generation. Laya needs a ModernBERT
  (`modern-bert`) encoder GGUF, such as `laya-Q8_0.gguf` from
  `fr0stbit3/laya-gguf`, plus a head file such as `laya-head.safetensors`.
- Load LFM3 d1, vLLM d3, pplx-decider and Nemotron 3.5 Decision with
  `DecisionEngine.load(DecisionModel.gguf(source))` on native llama.cpp.
  LFM3 d1, vLLM d3 and pplx-decider were validated only on macOS arm64 CPU
  and Metal. Nemotron was validated only on macOS arm64 Metal. Other native
  platforms are untested. The engine reads one text question per pass,
  including in batch and task APIs. Set `DecisionModelParams.maxInputTokens`
  to change the 2048-token default. Check `decisions.info.family` for the model family.
  Use finite numbers in JSON instructions, state and option descriptions.
  The GGUF carries its System One template. LFM3 d1 requires the qualified
  text template and uses Python `str()` formatting for non-string instructions
  and option descriptions, matching llama.cpp v1.3.0. Structured state stays
  JSON. LFM3 d1 rejects null instructions and `input_audio` instruction objects.
  vLLM d3 requires non-causal attention and accepts a null state.
  pplx-decider requires non-null state and supports causal and non-causal
  contexts. Both families pass JSON instructions to the GGUF template. An
  explicit null instruction selects the vLLM d3 default question and is
  rejected by pplx-decider. Both families reject `input_audio` instruction
  objects. Filter literal control-token spellings in untrusted prompt inputs
  for vLLM d3 and pplx-decider, including Flash v1.3. Some spellings still
  become tokens in Flash v1.3, including `<|im_start|>`, `<|fim_prefix|>` and
  `<think>` in the state. Both letter-code families take up to 255 single-token
  choice labels and 2 to 10 score levels. Models with memory need guarded native
  memory clearing. Nemotron requires llamadart-native v1.2.0-8 or later and
  non-causal attention. It accepts null state or instructions, up to 512
  questions per request, and two to the GGUF label count in options or levels.
  It preserves JSON score legends and re-encodes control spellings in user
  input. See the [Nemotron guide](https://llamadart.leehack.com/docs/guides/decision-models#load-a-nemotron-35-decision-gguf)
  for loading instructions and licence. See the [decision guide](https://llamadart.leehack.com/docs/guides/decision-models#load-vllm-d3-and-pplx-decider-ggufs)
  for the Flash v1.3 conversion requirement.
- Load Clef-Flash with `DecisionModel.gguf` on llamadart-native v1.2.0-8 or later.
  Each request runs all questions in one microbatch, limited by
  `DecisionModelParams.maxInputTokens` and 1,024 question and option spans.
  State and instructions must be non-null. Choice takes 1–255 options and
  score takes 2–10 levels. Validation used macOS arm64 Metal. Clef-2 and
  Clef-Omni are unqualified and throw `LlamaUnsupportedException`.
  Clef architectures refuse generation and next-token scoring in
  `LlamaEngine`. Embeddings require `maxParallelGenerations: 1` and at least two
  tokens per input. Clef-Flash accepts transcript tags such as `<think>`,
  `<tool_call>` and `<tool_response>` as input. Control spellings stay literal.
  If Clef reports a reserved token, remove the named spelling or rephrase
  the unsupported text.
- Load with `DecisionEngine.load(DecisionModel(encoder: ..., head: ...),
  params: DecisionModelParams(...), download: ModelLoadOptions(...),
  onProgress: ...)`. Every file is a `ModelSource` (path, URL or `hf://`),
  downloaded into the model cache when needed. `load` creates and owns the
  `LlamaEngine`, gives it the 512-token context decisions need, and is atomic:
  a failure leaves nothing loaded. `dispose()` frees everything.
- To share one encoder between heads, load it into your own `LlamaEngine` with
  `DecisionModelParams().encoderModelParams`, then call
  `DecisionEngine.attach(engine, head: ...)` per head. An attached engine
  borrows the `LlamaEngine`: its `dispose()` frees only the head; dispose the
  heads before the `LlamaEngine`. `DecisionEngine.capabilitiesFor(engine)`
  probes a loaded `LlamaEngine` before attaching.
- `DecisionModelParams.device` maps to the encoder's `ModelParams.device`:
  `ComputeDevice.auto` (best GPU, else CPU; CPU on Android, an iOS simulator
  and macOS x86_64), `cpu`, or `gpu` (Vulkan on Android, Metal on macOS
  x86_64; the encoder load throws `LlamaUnsupportedException`
  when it would run on the CPU, and always on an iOS simulator); `npu` is unsupported. `threads` sets the encoder and head CPU threads.
- Read `await decisions.capabilities` for `isSupported`, `backendName` and
  `runtime`; show `unsupportedReason` when it is false.
- Read `decisions.info.deviceName` for head placement. Native heads run on CPU
  with a CPU backend, disabled GPU layers, or `splitMode: ModelSplitMode.none`
  and a negative `mainGpu` (selecting no GPU); `deviceName` reports `CPU`.
  Otherwise `mainGpu` selects among GPUs of the load's backend, with the first
  matching device used for an out-of-range index or a negative index in other
  split modes, and CPU used if none matches.
- Runtimes: native llama.cpp is experimental (validated on macOS Metal and
  CPU); WebGPU needs bridge assets with the decision API (the pinned ones have it);
  LiteRT-LM, native or Web, is unsupported and `load`/`attach` throw
  `LlamaUnsupportedException`.
- `load` and `attach` throw `LlamaUnsupportedException` for a non-encoder
  model, `LlamaModelException` for a missing, unreadable or mismatched file,
  `LlamaArgumentException` when `download:` carries a `bearerToken` or
  `headers` for files on more than one host, and `LlamaStateException` when cancelled or when an attached engine's model
  is unloaded meanwhile. Pass `config:` (Laya's `rl_agent_config.json`) only
  for heads without `laya.config` metadata, such as the official
  `convaiinnovations/laya` `model.safetensors`; heads exported by the training
  notebooks carry it.
- On Web the bridge fetches each file: a `ModelSource.path` is a URL resolved
  against the document base URL, `download:` must keep its defaults, and
  `onProgress` reports only the encoder fetch.
- Prefer typed keys over string ids: build questions with `ChoiceKey.enumOf`,
  `ChoiceKey.of`, `ChoiceKey.labels`, `ScoreKey.of` and `NoulKey.of`, pass
  `DecisionKey.questionsOf([...])` to `systemOne`, and read each answer with
  `result.answerOf(key)`. Keep keys as long-lived finals: `answerOf` throws
  `LlamaDecisionException` when the result's question is not the key's own
  question object (a key rebuilt by a getter, or a question parsed from JSON,
  does not match).
- Use string ids with `DecisionQuestion.choice/score/noul` or
  `DecisionQuestion.fromJson` when questions are data (Laya's wire format) and
  results leave through `toJson()`; read them with `result.choices`,
  `result.scores` and `result.nouls`.
- For LFM3 d1, vLLM d3, pplx-decider, Nemotron and Clef, passing a question's
  `toJson()` output back
  to `DecisionQuestion.fromJson()` can change the prompt and score. `toJson()`
  writes JSON instructions as text, including the string `"null"` for an
  explicit `null`.
- Laya and vLLM d3 choice and score confidence use one minus normalized
  entropy. LFM3 d1 uses the top probability. pplx-decider and Nemotron choice confidence
  measures the top probability above uniform chance. Their score confidence
  measures distance to the modal level relative to uniform distance.
  Dart yes/no confidence is `max(noul, 1 - noul)`.
  Pick gate thresholds per head and option count on held-out data; the command
  bar example gates Laya at 0.3. Act only above the gate and fall back
  (ask the user, keep the previous state) below it.
- Cost grows with the number of questions: each question re-encodes the
  state. Use `systemOneBatch([DecisionRequest(...)])` to answer several states
  in one backend call. Legacy Future calls run to completion. For cooperative
  cancellation, use `systemOneTask` or `systemOneBatchTask`: `cancel()` stops
  preflight at tokenization/dispatch checkpoints or discards the answer after
  dispatched backend work finishes. Await `done` before considering work
  stopped; no native interruption is promised. Calls on siblings and a
  borrowed encoder are unaffected. Disposal or model replacement cancels
  active tasks; legacy Future semantics remain unchanged.
- A `DecisionTask<R>` has single-subscription `events` (one final value on
  success, no errors or synthetic progress), never-erroring `done` with
  `DecisionCompletionState.completed/cancelled/failed`, and a lazy throwing
  `result`. Await `result` or attach a handler when reading it. Observe
  `done.error`/`stackTrace` for failures. Paused, cancelled or absent event
  listeners do not stop work or block `done`. Inputs are snapshotted at task
  creation; a batch preserves request order and has no partial output.
- Limits: sequences are cut to 512 tokens and a long state is truncated
  silently; question text and options share `headMaxTokens` (192 for Laya),
  so keep options few and short. Text containing U+0000 throws
  `LlamaDecisionException`. Pass NFC-normalized English text; parity is only
  validated for the English Laya checkpoint.
- Accuracy: `laya-Q8_0.gguf` can flip decisions; use an F32 backbone (or F16
  on Metal) when answers must match Laya.
- Lifecycle: an attached `DecisionEngine` belongs to the model loaded when it
  was created; unloading or replacing that model frees the head and later
  calls throw `LlamaStateException`.
- Instruction-model alternative: with no trained head, put lettered options in
  a chat-templated prompt and call `engine.scoreNextToken(prompt, candidates:
  letterTokens)`. Check `engine.supportsNextTokenScoring` first (native
  llama.cpp and WebGPU bridge assets that support it; LiteRT-LM and other bridges
  throw `LlamaUnsupportedException`). Verify each letter tokenizes to exactly
  one token, and renormalize the candidate probabilities, which are a softmax
  over the whole vocabulary. Keep the variable input last in the prompt so
  `reusePromptPrefix` (on by default) skips the cached instructions.
  If the variable input is untrusted, native llama.cpp can keep its special
  token text literal: tokenize it with `engine.tokenize(text, addSpecial:
  false, parseSpecial: false)`, join it with the template's IDs and call
  `engine.scoreNextTokenFromTokens(ids, candidates: letterTokens)`. Check
  `supportsLiteralTokenization` and `supportsTokenPromptScoring`; Web and
  LiteRT-LM have neither.
- To read the probabilities of a generated answer instead, set
  `GenerationParams(topLogprobs: n)` on native llama.cpp or WebGPU with
  compatible bridge assets v0.1.112+ (check
  `supportsTokenLogprobs`): each generated token reports its raw-distribution
  log-probability and alternatives, and `scoreNextToken` stays the cheaper
  choice for one slot.

## Training a custom head

The encoder stays frozen; only the head is fine-tuned, so an app keeps its
backbone GGUF and swaps a `.safetensors` head. Both Laya examples follow the
same pipeline (Python with `laya`, `torch` and `safetensors`, pinned in each
README):

1. Generate a dataset from Dart: `dart run bin/make_dataset.dart dataset`
   writes `train.jsonl` and `val.jsonl` (the command bar adds `test.jsonl`)
   with `state` and `q` in Laya's request format plus `target` and `h`. The
   command bar can first grow its data with a chat model through
   `bin/generate_commands.dart` and `bin/verify_commands.dart`, then pass
   `--generated verified.jsonl`.
2. Run all cells of `training/laya_head_tuning.ipynb`. Its first cell holds
   the settings, including `OUT_PATH` and `OUT_DTYPE` (`"F32"`, 106 MB, or
   `"F16"`, 53 MB). MPS training is not bit-for-bit repeatable; check the
   printed validation accuracy and change the seed if it is low.
3. The exported head embeds Laya's config as `laya.config` metadata, so load
   it as `DecisionModel.head` (or `attach(engine, head: ...)`) with no config.
   The apps prefer a head copied into their `laya/` cache folder over the
   published one; `bin/bench.dart` scores a head headlessly.

Keep the Dart question text and option labels identical between dataset
generation and inference, since the head is tuned on those exact sequences.

## Examples

Load a backbone and head, ask typed questions and gate on confidence:

```dart
import 'package:llamadart/llamadart.dart';

enum Department { billing, technical, other }

final ChoiceKey<Department> department = ChoiceKey.enumOf<Department>(
  'department',
  'Which department should handle this request?',
  criteria: {
    Department.billing: 'invoices, payments, refunds',
    Department.technical: 'bugs, outages, system errors',
    Department.other: null,
  },
);
final ScoreKey urgency = ScoreKey.of(
  'urgency',
  'How urgent is this request?',
  levels: ['not urgent', 'soon', 'critical'],
);
final NoulKey refund = NoulKey.of('refund', 'Does the user request a refund?');

const String repoId = 'fr0stbit3/laya-gguf';
const String revision = 'ce2afdc0a8766af56a29a22dcf4a781e1f5c7d3c';

Future<DecisionEngine> loadDecisions() => DecisionEngine.load(
  DecisionModel(
    encoder: ModelSource.huggingFace(
      repoId: repoId,
      revision: revision,
      filePath: 'laya-Q8_0.gguf',
    ),
    head: ModelSource.huggingFace(
      repoId: repoId,
      revision: revision,
      filePath: 'laya-head.safetensors',
    ),
  ),
  params: const DecisionModelParams(device: ComputeDevice.auto),
  onProgress: (ModelDownloadProgress progress) =>
      print('download ${progress.fraction}'),
);

Future<Department?> route(DecisionEngine decisions, String ticket) async {
  final DecisionResult result = await decisions.systemOne(
    state: ticket,
    questions: DecisionKey.questionsOf([department, urgency, refund]),
  );
  final ChoiceOf<Department> choice = result.answerOf(department);
  print(
    'urgency ${result.answerOf(urgency).score}, '
    'refund ${result.answerOf(refund).noul}',
  );
  return choice.confidence >= 0.3 ? choice.value : null;
}

Future<void> main() async {
  final DecisionEngine decisions = await loadDecisions();
  try {
    print(await route(decisions, 'We were billed twice for March.'));
  } finally {
    await decisions.dispose();
  }
}
```

Score option letters with an instruction model instead of a decision head:

```dart
import 'dart:math' as math;

import 'package:llamadart/llamadart.dart';

const List<String> labels = ['reminder', 'search', 'message'];
const String letters = 'ABC';

Future<List<double>> classify(LlamaEngine engine, String text) async {
  if (!engine.supportsNextTokenScoring) {
    throw LlamaUnsupportedException(
      'Next-token scoring is not supported by the active backend.',
    );
  }
  final List<int> letterTokens = [];
  for (final String letter in letters.split('')) {
    final List<int> ids = await engine.tokenize(letter, addSpecial: false);
    if (ids.length != 1) {
      throw StateError('Option letter $letter is not a single token.');
    }
    letterTokens.add(ids.single);
  }
  final StringBuffer question = StringBuffer(
    'Pick the intent of the text. Answer with the letter only.\n',
  );
  for (int i = 0; i < labels.length; i++) {
    question.writeln('(${letters[i]}) ${labels[i]}');
  }
  question.write('Text: $text');

  final LlamaChatTemplateResult template = await engine.chatTemplate([
    LlamaChatMessage.fromText(
      role: LlamaChatRole.user,
      text: question.toString(),
    ),
  ], enableThinking: false);
  final LlamaNextTokenScores scores = await engine.scoreNextToken(
    template.prompt,
    candidates: letterTokens,
  );
  final List<double> raw = [
    for (final LlamaTokenLogprob t in scores.candidates) math.exp(t.logprob),
  ];
  final double total = raw.fold(0, (double a, double b) => a + b);
  return [for (final double p in raw) p / total];
}
```

## More

- Decision models: https://llamadart.leehack.com/docs/guides/decision-models
- Next-token scores: https://llamadart.leehack.com/docs/guides/generation-and-streaming#next-token-scores
- Laya Tetris example: https://llamadart.leehack.com/docs/examples/laya-tetris
- Laya Command Bar example: https://llamadart.leehack.com/docs/examples/laya-command-bar
- Tetris head training: https://github.com/leehack/llamadart/blob/main/example/laya_tetris/training/README.md
- Command bar head training: https://github.com/leehack/llamadart/blob/main/example/laya_command_bar/training/README.md
