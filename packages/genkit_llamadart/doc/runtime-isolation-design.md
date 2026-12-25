# Isolated state and LoRA: implementation contract

This contract guides [#36](https://github.com/leehack/genkit-llamadart/issues/36)
and [#46](https://github.com/leehack/genkit-llamadart/issues/46).
[Dedicated native owners](runtime-owners.md) now provide bounded raw generation,
scoring, cancellation and cleanup. Live ordinary LoRA updates also use these owners, with
[a pinned native pair qualification](live-lora-qualification.md). The bounded
first slice for #36 is the opt-in [raw-prompt cache](prompt-caches.md) with
bounded, same-pool handles. A second opt-in for
[llamadart #1211](https://github.com/leehack/llamadart/issues/1211) exports
versioned bytes and imports them into compatible owners in other processes. General chat checkpoints and
sampler/RNG continuation remain deferred.
Applications can already configure load-time adapters through
`ModelParams.loras`; shared plugin runtimes expose no live adapter mutation.

## Why a separate owner is required

The [registry](../lib/src/core/runtime/engine_registry.dart) creates one runtime
per registered model name and serializes all its operations. A queue prevents
simultaneous use; it does not prevent persistent mutations from affecting the
next user's request. A Genkit session stores application state and messages,
not ownership of a native context. A different session ID therefore cannot
isolate either KV state or LoRA on the existing model action.

Use a dedicated runtime per application-authorized session. It must never be
an entry in the shared model registry, appear as an ordinary reusable model
name, or be returned to a pool with its context still loaded. Different owners
may use the same immutable weight files, but must have distinct engines and
backend contexts. Do not expose the mutable engine to callers. Start with native
llama.cpp; memory costs and admission limits must be explicit. Do not promise
shared loaded weights or inexpensive sessions.

Genkit can host a typed provider action/flow for this owner without changing
standard `generate` parameters. The application authenticates and authorizes
session access; a caller-supplied session ID is never authorization. Names and
public owner handles remain within trusted application code.

## Ordering and lifecycle

Each owner has one queue for initialization, inference, scoring, checkpointing,
restore and adapter changes. Capability checks happen inside it before file
access or adapter downloads. Cancellation of an active generation bypasses the
queue, targets only that owner's engine, and unregisters when the operation
settles. Queued cancellation must skip initialization and side effects.

| State | Contract |
| --- | --- |
| Opening | Allocate a fresh engine, verify identity and capabilities; dispose failed initialization. |
| Ready / running | Execute one accepted operation at a time. Only settled, validated operations may become checkpoints. |
| Faulted | Reject queued inference and mutations; dispose the uncertain engine. Recovery constructs a new engine and restores only a verified checkpoint, or re-evaluates committed history. |
| Closing / closed | Reject new operations, drain accepted work, then dispose exactly once. Closing is terminal and idempotent. |

Explicit close drains work; applications cancel active inference separately
before close when needed. Bound active sessions, queued work and idle lifetime;
expiration follows the same close contract. Do not kill a worker and report
successful cleanup while native work may still be running.

Cancellation is not rollback. If generation aborts, preserve the last committed
conversation, mark its live KV state unusable for checkpoints and re-evaluate
that conversation before reuse. A save cancelled after writing its temporary
file must not publish a manifest. Restore or adapter failure after a native call
may have changed the context: fault and rebuild instead of returning it to use.
Report cancellation or the sanitized operation error only after resources settle.

## Checkpoints and conversation consistency

A checkpoint binds one opaque state blob to an application-owned manifest:

- a format version and immutable checkpoint ID;
- SHA-256 identities for weights and any projector/adapters, adapter order and
  scales, and the template/tokenizer identity;
- exact llamadart version, native artifact/build identity, backend/platform and
  effective context configuration, including measured capacity;
- committed message-history revision, exact rendered prompt/token sequence and
  token count, plus the state blob's size and checksum.

Unknown build identity disables restore; a backend display name or a local
filename is insufficient. Reject incompatible manifests before loading state.
Loading restores KV only: restore messages separately, validate their revision
and template-derived tokens, then compare the returned token sequence with the
manifest. Never infer messages from token IDs. Save with tokens that actually
produced the KV state, not a guessed re-tokenization of displayed text. The
same adapter identity is required before restore; changing its scale creates
a different checkpoint identity.

The adapter currently exposes text/completion chunks and usage counts, not an
authoritative ledger of evaluated tokens, hidden template tokens, truncation,
context shifts and the final sampled token's decode status. Consequently,
**post-generation chat checkpoints cannot be implemented by concatenating
history and tokenizing it**. Multimodal, speculative and shifted contexts need
separate proof. A message store remains the recovery source of truth.

## Cross-process raw-prompt cache export/import contract

This section specifies planned APIs. The [cache guide](prompt-caches.md)
describes the shipped same-process API. Cross-process state belongs to
dedicated owners, outside the shared registry. The cache represents a
text-only prompt evaluated before sampling or context shifts. Applications
own authentication, per-user authorization, message history, durable storage,
retention, deletion and encryption. Treat KV bytes and token IDs as sensitive.
Accept envelope bytes and the original prompt through trusted application code,
without accepting client-supplied filesystem paths.

### Opt-in and compatibility

The pool adds a second opt-in, `enablePromptCacheExport: false` by default.
Enabling it without `enablePromptCache: true` throws `ArgumentError`. Existing
same-process handles remain non-exportable by default and can work without a
native build identity. Export-enabled pools probe `LlamaEngine.stateIdentity()`
during owner initialization and dispose the context if the probe fails.

Every llamadart version supported by the adapter includes the state identity
API shipped in core 0.17.0. Cross-process
compatibility requires an exact `LlamaStateIdentity.matches` result across
native build, session format, measured context capacity and context
configuration digest. Native build identity requires a non-empty
`llama_dart_build_identity` from `llamadart-native v0.7.0-3` or later. It
identifies the build and its backend set. The selected device is excluded.
The `llamadart-state-context/2` digest covers KV types, flash attention mode,
sequence capacity, unified KV, full sliding-window attention and RoPE frequency
base and scale. Version 3 also covers the RoPE scaling type and YaRN settings. The envelope separately binds the immutable GGUF by SHA-256.

| Target or configuration | Cross-process support |
| --- | --- |
| Default native llama.cpp, local GGUF, both opt-ins, build identity available | Supported for text-only evaluation without projector or LoRA. |
| Split GGUF or unreadable loaded model metadata | `LlamaUnsupportedException` during initialization. Single-file GGUF accepts an absent `split.count`, 0 or 1. Import rechecks loaded metadata. Loading failures keep their ordinary runtime errors. Same-process caches with export disabled can use split GGUF. |
| Older native runtime or non-git build with missing or empty identity | `LlamaUnsupportedException` during the initialization probe. |
| Projector, load-time LoRA or live LoRA mutation | `LlamaUnsupportedException` before prompt-cache model or state-file access. |
| Native or Web LiteRT-LM | `LlamaUnsupportedException` before allocation or file access. |
| WebGPU | `LlamaUnsupportedException` before allocation or file access. Core 0.37.0 with bridge v0.1.103 or later exposes state identity and bytes. Model content identity and independent WebGPU owners remain unqualified. |
| Custom runtime factory | `LlamaUnsupportedException` before initialization or file access. |
| Export disabled | `LlamaUnsupportedException` from export or import. |

### Export and import

```text
LlamaDartPromptCache:
  Uint8List exportBytes()

LlamaDartRuntimeOwner (via LlamaDartRuntimePromptCache):
  Future<LlamaDartPromptCache> importPromptCache(
    Uint8List bytes, {
    required String prompt,
    genkit.CancellationToken? cancellation,
  })
```

When export is enabled, `cachePrompt()` records the state identity on the
handle. Synchronous `exportBytes()` returns a fresh envelope buffer.
A disposed handle raises `LlamaStateException`.

Import requires a loaded owner so it can verify runtime identity and re-tokenize
the supplied prompt. Empty bytes or an empty prompt raise `ArgumentError`
before queueing, leaving the owner usable. Accepted work runs in the owner's
serialized, cancellable queue.

1. Before queueing, check the opt-ins, owner and queue admission, then bound
   the input by `maxPromptCacheBytes` plus 1 MiB. Reserve a slot against
   `maxPromptCaches` before copying the caller's bytes. Release the snapshot and
   reservation on exit, or immediately if cancellation arrives while still queued.
2. In the queue, check the runtime configuration. Decode and validate the
   envelope, including the native session header and embedded token IDs, and
   check the state size against the remaining pool byte budget.
3. Match the current state identity and verify that the owner's configured
   model still matches the immutable GGUF SHA-256 in the envelope.
4. Re-tokenize the prompt with `addSpecial: true`, the same policy as
   `cachePrompt()`. Require a non-empty sequence shorter than the context
   capacity and an exact match to the envelope's token IDs.
5. Check cancellation and the remaining pool byte budget immediately before
   registering a same-pool handle with an immutable copy of the state bytes.

Import leaves live KV state untouched. `generateFromCache()` performs the
native load and checks the returned tokens before inference. A difference in
automatic flash attention selection across devices can still surface there as
a load failure. Corruption, incompatibility, quota failure or active
cancellation inside the operation publishes no handle and faults and closes
that owner. Other owners and valid handles remain usable. Report neutral
`LlamaStateException` errors for invalid state and budgets, and preserve
`LlamaUnsupportedException` for unsupported operations. Keep paths, prompts,
tokens and state bytes out of errors and telemetry.

### LDPC version 1 envelope

Integers are big-endian. The decoder enforces exact lengths, the metadata
schema, and EOF.

| Field | Encoding |
| --- | --- |
| Magic | Four ASCII bytes `LDPC`. |
| Envelope version | Unsigned 16-bit integer, value 1. |
| Reserved flags | Unsigned 16-bit integer, value 0. |
| Body digest | 32-byte SHA-256 of all bytes from offset 40 through EOF. |
| Metadata length | Unsigned 32-bit integer, 1 to 16,384 bytes inclusive. |
| Metadata | UTF-8 JSON object with exactly the keys below. |
| Tokens | `tokenCount` signed 32-bit token IDs. |
| State length | Unsigned 32-bit integer, 1 through the configured state-byte limit. |
| State | Raw llama.cpp state file bytes. |

Metadata contains `version` (integer 1), `modelSha256` (64 lowercase hex
digits), `runtimeBuild` and `contextConfigDigest` (non-empty strings),
`sessionFormatVersion` and `contextSize` (positive integers), and
`tokenCount` (a positive integer smaller than `contextSize`). The 1 MiB
allowance bounds envelope overhead beyond the pool's state-byte limit. The
envelope contains unencrypted prompt token IDs and model state that can reveal
the prompt. Its digest detects accidental corruption. Import only bytes your
own app stored and protected. Native state loading is not hardened against
hostile data; applications own provenance, access and authenticated storage.

### Native lifecycle and qualification

Reuse existing core calls. Native synchronization, state save and state load
use the [exit-teardown wrappers](../../../doc/llama_cpp_exit_teardown.md).
The build identity is a library constant that touches no llama.cpp object.
Save and load use unique native temporary directories removed in `finally`
before returning or generating. Export has no filesystem I/O. Import reads
the configured GGUF for identity verification and creates no state file.
Closing owners and pools drains accepted work and awaits disposal. Hosts
must stop and join workers and shut down Dart isolates before calling C
`exit()`.

The macOS arm64 CPU [cross-process proof](prompt-caches.md#qualified-behavior)
restored 11 of 12 prompt tokens and matched fresh greedy output at batch 1.
It checks corrupt, incompatible and over-budget envelopes and interleaves an
independent owner.

## Live adapter changes

Use `setLoraSource`, `removeLoraSource` and `clearLoras`, preserving source-specific
download/checksum/progress/cancellation behavior. Do not use deprecated path
setters or forward the base model's credentials/checksum to another source.
Validate finite scales, compatible base identities and immutable adapter bytes.

Adapters are session-scoped for this first slice. A model-wide update to the
shared plugin would change every user's behavior and is outside scope. Apply,
scale change, removal and clear all run between inference operations. Keep a
committed adapter configuration; advance it only after the native mutation and
cache invalidation succeed. No best-effort reset in a `finally` block can prove
that a shared runtime has been restored.

Published native code clears its prompt-prefix token cache on successful LoRA
changes. Still invalidate the owner's checkpoints and re-evaluate committed
history with the new adapter configuration. Never restore an old-adapter KV
blob into a new-adapter context. On uncertain failure, rebuild with the previous
committed adapters and replay history; if recovery fails, remain faulted.

## Backend and privacy boundaries

| Target | First implementation contract |
| --- | --- |
| Native llama.cpp | Require ready runtime and state support; qualify the exact model/build and compatible ordinary LoRA pair. Unsupported aLoRA/ABI paths remain explicit errors. |
| WebGPU | Deferred. State methods require a live bridge probe (`v0.1.15+`); LoRA requires all methods and a supported API-version-1 probe (`v0.1.54+`). Tags alone do not prove availability, independent contexts or durable browser storage. |
| LiteRT-LM | Reject state and live LoRA before file access/download. The published APIs do not provide these operations. |
| Custom/unknown runtime | Reject without an explicit isolation and capability contract; implementing method names alone is insufficient. |

Future Web support must qualify direct/worker calls, independent bridge instances,
version skew, cache invalidation and application-owned durable export/import.
Virtual filesystem paths do not establish survival across reloads.

Telemetry may report operation, outcome, queue duration and neutral backend
labels. Keep paths, source URLs, authentication, token IDs, state bytes, messages
and adapter manifests out of spans, discovery, raw responses and errors. Genkit
telemetry can capture action inputs: keep those inputs to opaque handles and
follow the application's [telemetry policy](observability.md).

## Acceptance before implementation is called ready

1. Real native sessions A/B use distinct engines/contexts. Interleave scoring,
   inference, save/restore and cancellation; A's state and cancellation never
   affect B. Include close/reopen and failed initialization/restore.
2. Save/load/resume on an exact model/build matches fresh evaluation with the
   same prompt/settings. Demonstrate cache reuse as well as output parity;
   output equality alone could hide full re-evaluation.
3. Deterministic negative tests cover identity/adapter/history mismatches,
   corrupt/truncated files, capacity limits, unknown build, expired ownership,
   queued cancellation, partial native mutation, save commit failure and cleanup.
4. A compatible real base/LoRA pair qualifies apply, scale change, remove and
   clear, restored baseline and interleaved B. Verify prefix caches cannot reuse
   tokens evaluated with the old adapters. Record exact model/adapter checksums,
   artifact/build, device/backend and sanitized logs. A fake is not this proof.
5. Negative runtime tests cover LiteRT, old/custom Web bridges and capability
   probe/version failures before downloads. Verify redaction through Genkit.
6. Independent QA checks the exact implementation head, production queue wiring,
   positive/negative isolation tests and model evidence. Update public Dartdoc,
   support docs and changelog only for behavior actually delivered.

## Current upstream restore contract

[llamadart #1003](https://github.com/leehack/llamadart/issues/1003) establishes
the numerical-tolerance contract. Restore recovers KV and re-evaluates the
last prompt token for logits. Automatic batching can change greedy
continuation. Fixed single-token batching below is a qualification control.
General chat recovery still requires an authoritative evaluated-token ledger
and separate application message history.

## Bounded native checkpoint proof

The opt-in [native proof](../test/integration/genkit/runtime/real_model_isolation_test.dart)
uses application-owned `LlamaEngine` instances, outside the shared plugin registry.
It qualifies the prerequisite on macOS arm64 CPU with published llamadart 0.11.1
and native artifact `v0.5.0-2` (llama.cpp `7fe450e19305b828c199d602c23a8337aaa1f03b`).
It verifies the pinned tiny SmolLM2 model's size and SHA-256 before loading.

Run the narrow configuration:

```bash
LLAMADART_RUN_ISOLATION_PROOF=1 LLAMADART_AUTO_DOWNLOAD_TEST_MODELS=1 \
dart test -t isolation-model -j 1
```

| Check | Qualified result |
| --- | --- |
| Separate A/B contexts | Interleaved A scoring/save/restore leaves B's counters and cached-prefix continuation intact. |
| Raw-prompt state | A saves immediately after scoring; restore returns the same special-token-aware 12-token prompt sequence. |
| Reuse and parity | Restore reuses 11 tokens, re-evaluates the final token for logits, and matches fresh scoring and eight-token greedy continuation. |
| Lifecycle and cancellation | Close/reopen preserves restore/reuse; cancelling A after both streams emit leaves B's output and cancellation outcome unchanged. |
| Failed restore | Insufficient token capacity and corrupt files reject; uncertain engines are disposed rather than reused. |

**This result requires `batchSize: 1` and `microBatchSize: 1`**, a 512-token
context and one CPU thread for generation and batching. It is a qualification
control, not a performance recommendation or a general session implementation.
Default CI skips the proof before fixture/cache access unless explicitly enabled.

Automatic batching fails the score/continuation parity assertions on this exact
model/runtime. To reproduce that qualification failure, use the same command
with `LLAMADART_ISOLATION_BATCH_SIZE=0`. Direct llama.cpp C calls on the published
library reproduce the score changes exactly; see
[llamadart #1003](https://github.com/leehack/llamadart/issues/1003) for the native
control and provenance. Single-token batches eliminate the observed difference.
This does not identify a specific kernel or prove a corrupt state file.

The [cache guide](prompt-caches.md) records separate qualification of the
shipped same-process owner path. The [native pair guide](live-lora-qualification.md)
records live-LoRA qualification. Cross-process export/import awaits its own
qualification.

## Historical source evidence

Inspected adapter main `270be2071e307bc67c76c95c5bccd927947345c3` and the published
llamadart 0.11.1 sources:

- [Registry queue and lifetime](../lib/src/core/runtime/engine_registry.dart),
  [runtime contract](../lib/src/core/runtime/llama_runtime.dart) and
  [engine wrapper](../lib/src/core/runtime/llama_engine_runtime.dart).
- [State and source-based LoRA engine APIs](https://github.com/leehack/llamadart/blob/v0.11.1/lib/src/core/engine/engine.dart): state files are model/build-tied; LiteRT LoRA rejects before download.
- [Native save/load and LoRA implementation](https://github.com/leehack/llamadart/blob/v0.11.1/lib/src/backends/llama_cpp/llama_cpp_service.dart): load rebuilds cached prompt tokens; LoRA clears them on success. Active adapter maps change before native application succeeds, so failures are not transactional.
- [Web LoRA probes](https://github.com/leehack/llamadart/blob/v0.11.1/lib/src/backends/webgpu/webgpu_lora.dart) and [Web state probes](https://github.com/leehack/llamadart/blob/v0.11.1/lib/src/backends/webgpu/webgpu_backend.dart).
