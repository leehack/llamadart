# Native raw-prompt caches

`LlamaDartRuntimeOwner.cachePrompt` evaluates a raw prompt afresh and returns an
opaque `LlamaDartPromptCache`. `generateFromCache` restores it and generates from
that original prompt in one serialized operation. Enable the feature explicitly
on the [dedicated runtime pool](runtime-owners.md):

```dart
import 'package:genkit_llamadart/genkit_llamadart.dart';

Future<String> cachedCompletion(String modelPath, String prompt) async {
  final pool = LlamaDartRuntimePool(
    model: LlamaModelDefinition(name: 'raw', modelPath: modelPath),
    enablePromptCache: true,
    maxOwners: 1,
    maxPromptCaches: 1,
    maxPromptCacheBytes: 64 * 1024 * 1024,
  );
  try {
    final first = await pool.open();
    final cache = await first.cachePrompt(prompt);
    await first.close();
    final replacement = await pool.open();
    return await replacement.generateFromCache(cache,
      params: const GenerationParams(maxTokens: 32, temp: 0));
  } finally {
    await pool.close();
  }
}
```

## Identity and ownership

Handles belong to one pool. Exported bytes can transfer a cache between
compatible owners in different pools or processes. Each owner verifies the
GGUF SHA-256 before and after
loading and before save/restore. Keep model files immutable for the whole loaded
lifetime. Context parameters are fixed by the pool. No user-supplied compatibility
label substitutes for those checks.

Only default native llama.cpp runtimes with state persistence and scoring are
supported. Web, LiteRT-LM, custom factories, projectors and load-time adapters
reject. Any live adapter mutation permanently disables cache operations on that
owner, including after clearing the adapters. A fresh base-model owner in the
same pool can still use a base cache. Other owners' state is independent.

The cache contains only a freshly evaluated, special-token-aware **raw prompt**.
No sampled generation, context shift, speculative tokens or multimodal inputs
are included. Returned restore tokens must exactly match the evaluated prompt
tokens before generation. `generateFromCache` requires prefix reuse and rejects
speculation. This does not provide general chat checkpoints, a message store or
sampler/RNG continuation. The plugin's `LlamaPreparedModel.warmUp()` uses its
shared registry and does not populate or consume owner caches.

## Export and import across processes

Set both `enablePromptCache: true` and `enablePromptCacheExport: true` on the
pools that write and read the cache. Export can run after the creating owner
closes, as long as the handle and its pool are still live. Export-enabled
owners require a single-file GGUF with readable loaded metadata. An absent
`split.count`, 0 or 1 identifies a single file. Split models or unreadable
metadata raise `LlamaUnsupportedException` during open. Model load failures
keep their ordinary runtime errors. Same-process caches can use split GGUF
models with export disabled.

```dart
import 'dart:typed_data';

import 'package:genkit_llamadart/genkit_llamadart.dart';

Uint8List exportForProtectedStorage(LlamaDartPromptCache cache) =>
    cache.exportBytes();

Future<String> resumeCompletion(
  LlamaDartRuntimeOwner owner,
  Uint8List bytes,
  String originalPrompt,
) async {
  final restored = await owner.importPromptCache(bytes, prompt: originalPrompt);
  try {
    return await owner.generateFromCache(restored);
  } finally {
    restored.dispose();
  }
}
```

The `LDPC` v1 envelope binds the cache to an immutable GGUF SHA-256, the
native runtime build, session format, context capacity and context layout.
Import checks the outer checksum and lengths, compares the native header and
token IDs with the envelope, and re-tokenizes the original prompt. Import
leaves live KV state untouched until `generateFromCache`. Export and import
copy and hash the whole state on the calling isolate, so large caches can
pause that isolate.

Use a serial context (`ModelParams.maxParallelGenerations == 1` on core
versions with parallel generation) and a native build that reports its
identity (llamadart-native `v0.7.0-3` or later). A different selected device
can resolve automatic flash attention differently even when the build and
context identity match. If restore fails, open a fresh owner and evaluate the
prompt again.

**Treat the bytes as sensitive, unencrypted prompt data.** They contain token
IDs and model state that can reveal the prompt. The checksum detects accidental
damage and provides no authentication. Native state loading is not hardened
against hostile data. Import only bytes your own app stored and protected.
Keep exports scoped to the authorized user or tenant and use access controls
and authenticated encryption at rest. The app owns retention and deletion.
Keep prompts, tokens, paths and cache bytes out of Genkit flow inputs, traces
and logs. Catch typed errors at the flow boundary.

## Storage, budgets and cancellation

Sensitive KV bytes and the raw prompt are retained in memory behind the handle.
Native file APIs use a unique temporary directory, deleted before an operation
returns or publishes a handle. File paths are never public API inputs or outputs.
Export returns a fresh byte buffer without writing a file. OS-level
termination can leave temporary files; the application controls its
process/temp-storage policy and encryption requirements.

`maxPromptCaches` counts retained handles, in-progress saves and pending
imports. Saves reserve a slot at submission if available and retry when they
run if the limit was full. Imports reserve a slot and check the input size
before copying at submission. Each snapshot is bounded by
`maxPromptCacheBytes` plus 1 MiB. The byte budget also bounds retained native
state across the pool. It excludes native context allocations, temporary files
and references held by an active operation after a
handle is disposed. The state-file size is checked before reading it into memory;
the pool quota is checked again immediately before publishing a handle. Dispose
unused handles; pool close disposes all of them after owner cleanup settles,
even if cleanup reports a failure. Disposing a handle does not cancel a restore
already in progress.

Submission-time import refusals leave the owner usable. Queued cancellation
releases the reservation and any import snapshot without waiting for earlier
work. Active cancellation waits for evaluation or file
cleanup to settle, publishes no new handle and closes the uncertain owner.
Native, identity, quota and restore failures also close that owner; valid handles
and other owners are unchanged. Native state errors are sanitized. Keep raw
prompts, cache bytes, model paths and token IDs out of application telemetry.

## Qualified behavior

The cross-process proof passed on macOS arm64 CPU with llamadart 0.37.0,
llamadart-native v1.2.0-3, Qwen2.5-0.5B-Instruct Q4_K_M, a 512-token context,
two threads and batch/microbatch 1. The second process reused 11 of 12 prompt
tokens (zero on a cold run) and returned the same greedy completion. Its
148,973-byte envelope contained 148,269 bytes of native state. The proof also
checks model, context and prompt mismatches, corruption, the byte limit and
an independent owner. Published core 0.21.0 with native v1.0.0-4 passed
the same proof with the same byte and token counts.

The native proof uses published llamadart 0.13.0/native `v0.6.0-3`, macOS arm64 CPU,
the checksum-pinned SmolLM2-135M Q2_K fixture, a 512-token context, one CPU thread
and batch/microbatch 1. It verifies actual cached-token reuse after owner close
and replacement, fresh-output parity under that control, independent owners,
cancelled work, quotas, foreign/disposed handles and terminal cleanup.

The same bounded proof passed again on 2026-10-18 with published llamadart
0.15.0/native `v0.7.0-1` on macOS arm64 CPU. This retains the original fixture
and scope; it does not extend qualification to other devices or backends.

Native restore re-evaluates the final token for logits. Automatic batching is a
numerical-tolerance contract and can change greedy output. Batch 1 is a test
control, not a performance recommendation. Cache reuse is demonstrated; no
end-to-end speedup is claimed, especially given model hashing and state-copy
costs. GPU, other platforms and other model families are unqualified.

```bash
LLAMADART_RUN_PROMPT_CACHE_PROOF=1 LLAMADART_AUTO_DOWNLOAD_TEST_MODELS=1 \
dart test test/integration/genkit/runtime/real_model_prompt_cache_test.dart \
  test/integration/genkit/runtime/real_model_prompt_cache_cross_process_test.dart -j 1
dart run example/genkit_llamadart_prompt_cache_example.dart
```

Set `LLAMADART_GGUF_SPLIT` to the path of `llama-gguf-split` when running
the cross-process suite to also check real split files.
