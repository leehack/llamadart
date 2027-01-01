---
title: Load, switch and unload models
sidebar_label: Model lifecycle
description: Load, switch and unload models safely, load from Hugging Face or a URL, save and restore prompt state, and recover from interrupted LiteRT-LM cleanup.
---

This guide covers loading, switching and releasing a model on one
`LlamaEngine`.

## Load, use and dispose

```dart
final engine = await LlamaEngine.load(
  LlamaModel(ModelSource.path('/path/to/model.gguf')),
  params: const ModelParams(contextSize: 4096),
);
try {
  // ...run inference...
} finally {
  await engine.dispose();
}
```

`LlamaEngine.load` creates the engine and loads the model. The load is atomic:
when it throws, the engine and its backend are already disposed and nothing
stays loaded, so start the `try` after it returns. It takes:

- `LlamaModel(source, projector: ...)`: the model file and, for a GGUF model,
  its [multimodal projector](./multimodal).
- `params`: the `ModelParams` of the load
  ([Runtime parameters](../configuration/runtime-parameters)).
- `download`: the `ModelLoadOptions` for remote files, and `onProgress` for
  their progress ([Download and cache models](./model-downloads)).
- `store`: a `ModelFileStore` holding the resolver and download manager, to
  replace the defaults.

When the engine must exist before the load, such as a field or an engine that
is reused, create it with `LlamaEngine(LlamaBackend())` and call
`engine.setModel(...)`, which takes the same model, `params`, `download` and
`onProgress`.

Before any download or file access, the load throws for what its arguments
already show: invalid `ModelParams`, a projector for a `.litertlm` model or
`ComputeDevice.npu` for a GGUF model (when `ModelSource.format` or the file
name gives the format), `ModelLoadOptions.sha256` for a model with a
projector, and on web a `download` option other than the defaults.

`dispose()` cancels running generations, unloads the model and releases the
backend. It is final, on every engine: later calls return the same future,
`isDisposed` is true, `capabilities` reports the engine as disposed, and a
load, a request or a backend query such as `getBackendName()` or
`getVramInfo()` throws `LlamaStateException`. A load still running when
`dispose()` is called stops its downloads at once and throws
`LlamaStateException` too, and nothing stays loaded. This includes model and
LoRA downloads started by deprecated `loadModelSource`; disposal does not
cancel caller-owned tokens or wait for a custom resolver/manager that ignores
cancellation. Package-managed transfers stop at their next cancellation
checkpoint. To free the model's memory and keep the engine, call
`unloadModel()`; to load another model, call `setModel`.

An engine moves through these states; `LlamaEngine.load` returns one
already `Ready`, `dispose()` is final from any state, and a replacement that
fails before the old model unloads leaves the old model `Ready`:

```mermaid
stateDiagram-v2
    [*] --> Unloaded: LlamaEngine(backend)
    Unloaded --> Loading: setModel
    Loading --> Ready: loaded
    Loading --> Unloaded: load failed or cancelled
    Ready --> Loading: setModel replaces
    Ready --> Generating: create, generate
    Generating --> Ready: done or cancelled
    Ready --> Unloaded: unloadModel
    Generating --> Unloaded: unloadModel
    Ready --> Disposed: dispose
    Disposed --> [*]
```

## Shared engine ownership

`LlamaEngine`, `DecisionEngine`, `ImageGenerationEngine`, `SpeechToTextEngine`
and `TextToSpeechEngine` implement
`LlamadartEngine<C extends EngineCapabilities>`. An app can own different engine
types through one lifecycle interface:

```dart
Future<void> closeEngines(
  List<LlamadartEngine<EngineCapabilities>> engines,
) async {
  for (final engine in engines.reversed) {
    await engine.dispose();
  }
}
```

Register an underlying engine before the engines attached to it so the reverse
order closes dependants first. Attached engines retain their documented
ownership rules; disposing an attached speech engine does not dispose the
borrowed text engine. An engine created by a typed `load` factory owns the
resources documented by that factory.

The interface exposes `Future<C> capabilities`, `isDisposed` and `dispose()`.
`isDisposed` becomes true when cleanup starts; repeated `dispose()` calls
return the same future, including synchronous calls from cleanup hooks and
when cleanup fails. A failed disposal stays terminal and is not retried. Await
it before releasing dependencies. Keep a concrete
capability type, such as `LlamadartEngine<LlamaEngineCapabilities>`, when a
consumer needs its specific fields. Loading, inference and task APIs stay on
the concrete engines.

This is an additive interface: existing constructors, subclasses and custom
backends keep their existing methods. A custom engine implementing the new
interface must meet its lifecycle contract. The interface adds no model,
backend or platform support. The
[model-free CLI example](https://github.com/leehack/llamadart/blob/main/example/basic_app/bin/llamadart_engine_lifecycle_example.dart)
inspects unloaded text/speech engines and disposes them together.

### Recovering from Vulkan device loss

A Vulkan device loss during llama.cpp model loading, context creation,
inference, state transfer or LoRA loading can throw
`LlamaGpuDeviceLostException`. When an operation returns a failure without a
diagnostic, some calls consult a process-wide flag. A call on a healthy GPU can
therefore report device loss after another Vulkan GPU in the same process was
lost. Once a zero-layer model has a context, the flag alone does not change its
errors, unless its projector or draft model uses Vulkan or it creates another
context, for example for MTP speculation or a decision head.

Restart the app process to use the GPU again. To keep running on the CPU, load
a model with `ModelParams(device: ComputeDevice.cpu)`.

With llamadart-native `v1.2.0-7` or later, dispose existing models normally.
An older runtime override can end the process when disposing an affected
model after device loss. Update the runtime before relying on in-process
recovery.

### Exiting with a model loaded

On macOS Metal, ggml aborts a process that exits with a model, context,
decision head or image model still loaded
(`GGML_ASSERT([rsets->data count] == 0)` in `ggml_metal_rsets_free`).

On Apple platforms the llama.cpp runtime (`llamadart-native` `v0.5.0-2` and
later) frees the llama.cpp models, contexts, projectors and decision heads
that are still allocated when the process exits. That covers the exits where
llamadart's own cleanup could not reach an object:

- a Flutter macOS quit while a model is loading, and a quit after a hot
  restart that interrupted a load;
- a Dart program that returns from `main`, dies of an unhandled error or
  kills an isolate while a model or context is being created.

It does not cover a native host that calls C `exit()` while a llamadart
isolate is still working: an exit during a call the runtime does not guard
(tokenizing, detokenizing, reading metadata, building a sampler, decoding an
image or audio file) can crash, and an exit during a guarded call that runs
longer than the default five-second wait (an image or audio evaluation, a
long batch) aborts as before.

From stable-diffusion-native v0.5.0-7, the image engine reports a lost Vulkan device as
`LlamaGpuDeviceLostException`. Dispose existing image engines as usual.
Restart the app process to use the GPU again, or load an explicit CPU engine.

The stable_diffusion runtime (`stable-diffusion-native` `v0.2.0-1` and later)
does the same for image models, and no longer calls back into Dart to report
progress. That covers:

- a Dart program that dies of an unhandled error while an image model loads
  or generates, which used to abort the VM with
  `GetFfiCallbackMetadata called after shutdown`;
- a Flutter macOS quit while an image model loads or generates, and a hot
  restart during a load, which also used to abort in the progress callback;
- a native host's C `exit()` while an image model is loaded, loading or
  generating. The runtime then cancels the generation and waits for the load
  or the generation up to 15 seconds: stable-diffusion.cpp stops only before
  a sampling step or before decoding an image, and cannot interrupt a load.
  A phase that takes longer than that is not freed, and ggml-metal aborts as
  before. With a llama.cpp call running too, the exit can take about 20.5
  seconds.

- A Dart program that returns from `main` or dies of an unhandled error does
  not need to dispose first: llamadart frees what its engines still hold as
  the program ends, after any native call still running finishes. Nothing
  cancels a running image generation on that path, so the process ends only
  when the generation does: about 5 s for the rest of a 40-step SDXS
  generation and 11.5 s for SD-Turbo on an M4 Max. Cancel the task or
  dispose the engine first to end sooner.

  `exit()` from `dart:io` skips C++ static destructors and never aborts.
- A Flutter macOS app that quits through AppKit (the Quit menu item, a Quit
  Apple event, closing its last window, or
  `ServicesBinding.exitApplication`) does not need to dispose first to exit
  cleanly either. Flutter shuts the isolates down before the process exits,
  so llamadart frees what its engines still hold, and the runtimes above
  free a model the quit caught mid-load. Still dispose every engine,
  including `DecisionEngine` and `ImageGenerationEngine`, before the app
  quits:

  - The quit waits for a native call that is still running, so a quit
    during an image generation takes the rest of the generation.
  - Linux hosts must dispose the Flutter engine before C exit. The chat
    example's Linux Runner destroys its owned windows and explicitly
    disposes its engines; quitting `GApplication` alone can leave engines
    and their models alive. Active llama.cpp load/generation checks cover
    Linux arm64 CPU with that Runner. Image workers, other GPU devices and
    Windows host shutdown require their own qualification.

  Desktop Flutter apps do not run `State.dispose` on quit, so dispose from
  an exit request instead (`AppExitResponse` comes from `dart:ui`):

```dart
final listener = AppLifecycleListener(
  onExitRequested: () async {
    await engine.dispose();
    return AppExitResponse.exit;
  },
);
// Call listener.dispose() when its owner is disposed.
```

Before a native host calls C `exit()`, await all engine disposals, stop and
join other native workers, then shut down its Dart isolates or Flutter engine
and await native finalizers. llama.cpp and image-worker disposal await actual
worker exit, including concurrent disposal calls. An isolate kill request
cannot interrupt synchronous native work. A raw C `exit()` while Dart isolates
are live is outside the supported contract on every platform. Stop Linux GPU
and BLAS driver workers before exit too.

For Linux llama.cpp GPU work, llamadart-native `v1.2.0-4` or later waits up
to 5.25 seconds by default for guarded work before driver teardown. The
published `v1.2.0-5` bundle passed the raw Vulkan exit checks on an NVIDIA L4
with driver 580 ([numbers](https://github.com/leehack/llamadart/pull/3456)).
CUDA development builds exited cleanly before and after the fix. CUDA, AMD,
Intel, arm64 GPUs and musl were outside the published bundle check. Driver
discovery, unguarded calls and work past the deadline can still crash.
Dart 3.13.1 can abort in JIT or AOT when an isolate calls C `exit()` via FFI
while another isolate runs Dart code.
Dispose engines and await worker shutdown before C `exit()`, or use
`dart:io`'s `exit()` from Dart.
[#977](https://github.com/leehack/llamadart/issues/977)
[llamadart-native #384](https://github.com/leehack/llamadart-native/issues/384).
[Native exit fix](https://github.com/leehack/llamadart-native/pull/377).

For Linux Vulkan image work, stable-diffusion-native v0.5.0-5 or later requests
cancellation and waits up to 15 seconds by default for guarded GPU calls
before the driver shuts down at C `exit()`. An exit during the first GPU
driver discovery can still crash or hang (about 80 ms on the measured NVIDIA
L4). Await engine disposal before exiting.
[Native exit fix](https://github.com/leehack/stable-diffusion-native/pull/99).

If the engine's owner can go away before the app quits, such as a pushed
route, its listener goes with it, and the `dispose()` it started in
`State.dispose` may still be running at quit. Register disposal with one
app-level exit listener instead, and have that listener also await disposals
already in progress. The example chat app does this with
[`AppExitCoordinator`](https://github.com/leehack/llamadart/blob/main/example/chat_app/lib/services/app_exit_coordinator.dart).

A Flutter hot restart (debug builds only) shuts the old isolates down, which
frees the models they hold once a native call that is still running has
returned. A llama.cpp or image model one of them was still loading is freed
by the runtime when the app quits. Both are measured on macOS.

`LlamaBackend()` routes GGUF to llama.cpp and `.litertlm` bundles to
LiteRT-LM, by file header on native targets and by URL extension on web
([How routing works](./backend-selection#how-routing-works)), with the same
lifecycle:

```dart
await engine.setModel(
  LlamaModel(ModelSource.path('/path/to/gemma-4-E2B-it.litertlm')),
  params: const ModelParams(device: ComputeDevice.gpu),
);
```

`ComputeDevice.gpu` requires a GPU: when the platform has no LiteRT-LM GPU
backend, or its delegate fails to start, the load or the first generation
throws `LlamaUnsupportedException`. Leave `device` at `ComputeDevice.auto` to
use each runtime's default; [Choosing the device](./backend-selection#choosing-the-device)
lists them.

Native `.litertlm` loads use the LiteRT-LM runtime bundled by the build hook.
Web `.litertlm` URLs use the `@litert-lm/core` JavaScript runtime: before
loading, set `window.__llamadartLiteRtLmModuleUrl` to an `@litert-lm/core`
ESM URL, or preload the module and set `window.LiteRtLmEngine = module.Engine`
and `window.LiteRtLmBackendEnum = module.Backend` from the same import. CPU loads
throw `LlamaUnsupportedException` when the runtime's CPU backend ID is missing.
`LiteRtLmModelParams(enableVision: true)` requires a compatible WebGPU vision
bundle and a text-history backend. An explicit opt-in throws
`LlamaUnsupportedException` if the load cannot verify the WebGPU vision encoder.
`LiteRtLmModelParams(enableAudio: true)` similarly requires a verified WebGPU
audio encoder. See the [image](./multimodal#litert-lm-webgpu-images) and
[audio](./multimodal#litert-lm-webgpu-audio) setup examples.

## Load from Hugging Face or a URL

`ModelSource.parse` accepts a local path, an HTTP(S) URL or an `hf://`
reference.

```dart
final cancelToken = ModelDownloadCancelToken();
final engine = await LlamaEngine.load(
  LlamaModel(ModelSource.parse('hf://owner/repo/path/to/model.gguf')),
  download: ModelLoadOptions(cancelToken: cancelToken),
  onProgress: (progress) {
    final fraction = progress.fraction;
    if (fraction != null) {
      print('download progress: ${(fraction * 100).toStringAsFixed(1)}%');
    }
  },
);
```

Native targets download each remote file into a cache and load the local copy,
resuming an interrupted download and reusing a cached file. `download` applies
to every remote file, and `onProgress` reports the model and its projector
together: with a projector, `totalBytes` and `fraction` are null until the
model has downloaded and the projector reports its size, so show
`receivedBytes` until then. `cancelToken.cancel()` stops the load, which
throws `LlamaStateException`.

On web the runtime fetches each file itself: `.gguf` URLs load through the
llama.cpp WebGPU bridge and `.litertlm` URLs through LiteRT-LM JS. A
`ModelSource.path` is a URL relative to the document, or a `blob:` URL.
The cancel token stops a streamed GGUF download or staging operation.
The load throws `LlamaStateException`, and you can load again on the same
engine once it settles. Use `dispose()` to stop an active transfer when
closing the engine. Other `download` options must stay at their defaults,
and LiteRT-LM Web rejects cancel tokens. `onProgress` reports a fraction from
0 to 1. With a projector, the model fetch fills the first half and progress
reaches 1 once the projector has loaded. The token can discard the result
after projector loading but does not interrupt its fetch.

Revisions, private repositories, progress UI, checksums and cache location:
[Download and cache models](./model-downloads).

## Switch models

`setModel` replaces the model the engine holds; no `unloadModel()` is needed
first:

```dart
await engine.setModel(
  LlamaModel(ModelSource.path('/path/to/another_model.gguf')),
);
```

On native targets the old model keeps serving until every file of the new one
has resolved or downloaded. Only then is it unloaded, which cancels its
generations, and the new model and its projector load. A failure or a cancel
before that point leaves the old model loaded; one after it leaves nothing
loaded. On web the runtime fetches the files during the load, after the old
model is unloaded.

Unload, replacement, and disposal stop active chat-session requests with the
same cancellation behavior as `cancelGeneration()`. A partial reply stays in
history; a request stopped before any reply rolls back and throws
`LlamaStateException`. Tool loops report `LlamaToolLoopStopReason.cancelled`;
running tool handlers finish, and unfinished tool turns roll back before
another model request.

Replacing or unloading a model also releases its multimodal projector and
active LoRA adapters. Pass the new model's projector as
`LlamaModel(source, projector: ...)`; adapters listed in `ModelParams.loras`
are applied again by each load, and adapters added with `setLoraSource` must
be set again. `unloadModel()` frees the model without loading another.

## Load from browser files

On Web, pass a `package:web` `Blob`, `File` or `FileSystemFileHandle` that your app already holds.

```dart
import 'package:llamadart/llamadart.dart';
import 'package:web/web.dart';

Future<LlamaEngine> loadBrowserModel(
  FileSystemFileHandle model,
  File? projector,
) => LlamaEngine.load(
  LlamaModel(
    WebModelSource.file(model),
    projector: projector == null ? null : WebModelSource.file(projector),
  ),
);
```

For a split model, use `WebModelSource.shards(files)` with every GGUF shard
in zero-based `split.no` order. A projector or speculative draft takes one
file. Pass it to `LlamaModel.projector`,
`loadMultimodalProjectorSource`, or `SpeculativeDecodingConfig.draftModel`.
A model loaded by URL can also use caller-held companions.

These sources have kind `ModelSourceKind.webFile`. Add a `webFile` branch
to exhaustive switches on `ModelSource.kind` when upgrading.

Install matching [bridge assets](../platforms/webgpu-bridge) v0.1.106+. The selected runtime must report `callerModelSource` for one GGUF
and `callerModelSourceListsAndCompanions` for shards, projectors and drafts.
A missing capability, a native backend or LiteRT-LM causes
`LlamaUnsupportedException`. Browser files bypass the download cache and
resolver. Leave download options at their defaults. A target-model load
accepts a cancel token. Leave `ModelParams.jsBackedModelStaging` unset.

Keep the browser objects readable and their contents unchanged until
the model unloads. The bridge reads them in bounded chunks and can reopen
them during recovery. For a file in the origin private file system (OPFS),
pass its handle and close your writers and sync access handles before
loading. A bridge worker can hold its own exclusive lock until unload.
On the main thread a live file is unlocked, so the app must prevent edits.

## Load from a file descriptor

A model file the app can open but cannot name by a stable path loads without a
copy through its open descriptor: an Android Storage Access Framework
document (`ContentResolver.openFileDescriptor`) or a file the user picked on
iOS or macOS. Platform code opens the file and passes the integer descriptor:

```dart
try {
  await engine.setModelFromFileDescriptor(fd, size: length);
} on LlamaException {
  // Unsupported here, a pipe, a split GGUF or a GGUF at an offset: copy the
  // document into the app cache and load that path.
  await engine.setModel(LlamaModel(ModelSource.path(copiedPath)));
}
```

- `fd` is an open, readable, seekable regular file whose GGUF starts at offset
  0. The runtime duplicates it, reads from offset 0, restores the offset and
  closes only its duplicate. You keep `fd`: close it, or the Android
  `ParcelFileDescriptor`, once the call completes, and do not use it from
  another thread meanwhile.
- `size` is the length you expect, such as `AssetFileDescriptor.getLength()`.
  A different size throws `LlamaArgumentException`; leave it `null` to skip
  the check.
- The model stays memory-mapped from the file after `fd` is closed: do not
  truncate or rewrite the file while the model is loaded. Deleting or renaming
  it is safe. For a descriptor that cannot be mapped, set
  `ModelParams.useMmap: false`; the runtime then reads the weights into memory
  it owns, still without a copy on disk.
- `fd` must be between 0 and 2147483647 (the runtime takes a 32-bit
  descriptor), or `LlamaArgumentException` is thrown.
- A provider that streams the document gives a pipe, not a regular file, and
  throws `LlamaArgumentException`: copy those into the app cache. A split GGUF
  or a GGUF at an offset is refused by llama.cpp with `LlamaModelException`.
- Single-file GGUF on native llama.cpp only, with `llamadart-native` v1.1.0-1
  or later. Windows, the Web, LiteRT-LM and `ModelParams.gpuMemoryFit` throw
  `LlamaUnsupportedException`. A native runtime that lacks the loader also
  throws `LlamaUnsupportedException`.
- The model has no file name, so the Android workaround that keeps the
  projector of a Qwen3.5-0.8B file on the CPU reads the GGUF's `general.name`,
  `general.basename` and `general.size_label` instead.
- A projector, LoRA adapters and a draft model stay path-based: add the
  projector with `loadMultimodalProjector(path)` after the load and give
  `ModelParams.loras` as paths.

Tests cover the descriptor loader with a generated model on POSIX hosts. No Storage Access Framework provider or iOS security scope has
run it yet, so test your provider and keep the copy fallback.

## Readiness and serialized loads

- Check `engine.isReady` before inference.
- A standalone projector load throws `LlamaStateException` if the model is
  unloaded, replaced, or disposed while its context is being created. Model
  teardown waits for that context to be released. Prefer
  `setModel(LlamaModel(source, projector: ...))` to load both together.
- `setModel` and `unloadModel` do not queue. While a `setModel` runs, another
  `setModel` or an `unloadModel` throws `LlamaStateException`. Stop the
  running load with its `download` cancel token, or serialize model switches
  in app code (for example, disable the model picker until the switch
  completes).

## Save and restore prompt state

Native backends and the WebGPU bridge can save and restore
llama.cpp KV-cache state to avoid re-evaluating a long raw prompt on resume or
when forking a prompt prefix. Gate the flow with `supportsStatePersistence` so
backends that do not implement state persistence can fall back to prompt
re-evaluation. LiteRT-LM currently reports state persistence as unsupported. If
a web app overrides the bridge to older/custom assets that do not expose state
APIs, `stateSaveFile(...)` / `stateLoadFile(...)` throw a clear unsupported
error and callers should use the same fallback path.

```dart
if (!engine.supportsStatePersistence) {
  throw LlamaUnsupportedException('State persistence is not supported by this backend.');
}

final prompt = 'You are a concise assistant. Summarize llamadart.';
final tokens = await engine.tokenize(prompt);

// Populate the KV cache, then persist it with the token sequence that produced
// state. This sample uses a WebGPU bridge WASMFS virtual path. Native apps
// should replace it with an app-writable filesystem path.
const statePath = '/prompt-prefix.state';

await engine.generate(
  prompt,
  params: const GenerationParams(maxTokens: 1, reusePromptPrefix: true),
).drain<void>();
await engine.stateSaveFile(statePath, tokens: tokens);

// Later, after loading the same model with a compatible runtime/bridge build:
final restored = await engine.stateLoadFile(
  statePath,
  tokenCapacity: await engine.getContextSize(),
);

await for (final token in engine.generate(
  '$prompt Continue from the saved prefix.',
  params: const GenerationParams(reusePromptPrefix: true),
)) {
  print(token);
}

print('Restored ${restored.tokens.length} prompt tokens');
```

Important caveats:

- State files are opaque llama.cpp artifacts. Treat them as tied to the same
  model file and compatible runtime/build that created them. A llama.cpp
  release can change the format: the pinned llama.cpp reads session version
  11 and refuses the version 10 files that llamadart 0.11 and earlier wrote. On native, `stateLoadFile(...)` then throws
  `LlamaStateException` naming both versions; catch it, evaluate the prompt
  again and save a new file. Web paths refer to
  the bridge WASMFS virtual filesystem and are not durable across page reloads.
  Use the byte API for [browser storage](#persist-state-across-browser-reloads).
- `stateLoadFile(...)` restores native KV-cache state only. It does not rebuild
  `ChatSession` message history; persist and reconstruct chat messages
  separately when using the high-level chat API.
- State persistence is not an exact generation checkpoint. Native llama.cpp
  state files do not save live logits or sampler/RNG state. When prefix reuse
  resumes the exact saved prompt, the final token is evaluated again to obtain
  logits. That one-token evaluation can produce different scores and
  continuation from evaluating the full prompt
  ([#1003](https://github.com/leehack/llamadart/issues/1003)).
- The restore contract is numerical tolerance, not bit-exactness. With
  automatic prompt batching, next-token probabilities may differ slightly and
  greedy continuations can change, matching llama.cpp's own sensitivity to
  batch shape ([#761](https://github.com/leehack/llamadart/issues/761)).
- To explicitly evaluate the full prompt on native llama.cpp, pass
  `reusePromptPrefix: false` to the next `scoreNextToken(...)` call or to its
  `GenerationParams`. This pays the prompt-evaluation cost again; it does not
  restore a sampler's random state. Setting batch sizes to one matched one
  tested CPU/model configuration, but is not a general fidelity guarantee.
- `stateLoadFile(...)` checks the file's llama.cpp magic, session version and
  KV cache layout, not the runtime build or RoPE settings that wrote it. See [Check a state file from another process](#check-a-state-file-from-another-process).
- Pass a `tokenCapacity` large enough for the saved prompt token sequence. The
  current context size is usually a safe default. On a ready, idle native
  llama.cpp context, capacity outside 1..context size throws
  `LlamaArgumentException` without invalidating the context; retry within those
  bounds.

### Persist state across browser reloads

Use `supportsStateBytesPersistence`, `stateSaveBytes` and `stateLoadBytes`
with app-owned storage such as OPFS or IndexedDB. The bytes contain the
conversation, including prompt token IDs and KV activations, and are not
encrypted. Make storage opt-in, offer a clear control for both the snapshot
and its chat record, and avoid saving shared or private sessions without
consent. Use application encryption for sensitive conversations. Keep
credentials and signed model URLs out of the record.

Call the byte methods when the engine is idle. During text generation, a save
waits and captures the resulting state. A load waits and replaces that state.
Pass exactly the tokens evaluated into the cache. Incorrect token metadata
can produce wrong output on resume without an error.

llama.cpp does not detect corruption inside the snapshot payload. The recipe
uses SHA-256 to detect accidental corruption. For untrusted storage, use
authenticated encryption and verify its tag before restoring. The model
digest should cover the exact model, adapters and projector in use.

This Web example needs `package:web` and `package:crypto`. It stores one
conversation in the origin private file system (OPFS) with a single commit.
Pass the already evaluated prompt's tokens and your JSON chat history to
`savePromptState`. When it returns false, inference can continue and the UI
can say that the current snapshot was skipped. Pass your normal model setup
as `reloadModel` so the fallback can also recover from a retired Wasm core.

```dart
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:web/web.dart' as web;

const snapshotName = 'prompt-state.bin';

bool storageError(Object error, String name) {
  try {
    final value = error as JSAny;
    return value.isA<web.DOMException>() &&
        (value as web.DOMException).name == name;
  } on TypeError {
    return false;
  }
}

Future<bool> savePromptState(
  LlamaEngine engine, {
  required bool optIn,
  required List<int> tokens,
  required String modelDigest,
  required List<Map<String, dynamic>> chatMessages,
}) async {
  if (!optIn || !engine.supportsStateBytesPersistence) return false;

  try {
    final identity = await engine.stateIdentity();
    final bytes = await engine.stateSaveBytes(tokens: tokens);
    final metadata = utf8.encode(jsonEncode({
      'runtimeBuild': identity.runtimeBuild,
      'sessionFormatVersion': identity.sessionFormatVersion,
      'contextSize': identity.contextSize,
      'contextConfigDigest': identity.contextConfigDigest,
      'modelDigest': modelDigest,
      'chatMessages': chatMessages,
      'snapshotDigest': sha256.convert(bytes).toString(),
    }));
    final header = ByteData(4)..setUint32(0, metadata.length);
    final root = await web.window.navigator.storage.getDirectory().toDart;
    final file = await root.getFileHandle(
      snapshotName,
      web.FileSystemGetFileOptions(create: true),
    ).toDart;
    final writer = await file.createWritable().toDart;
    try {
      await writer.write(web.Blob([
        header.buffer.asUint8List().toJS,
        Uint8List.fromList(metadata).toJS,
        bytes.toJS,
      ].toJS)).toDart;
      await writer.close().toDart;
    } catch (_) {
      try {
        await writer.abort().toDart;
      } catch (_) {
        // A failed write can already have closed the stream.
      }
      rethrow;
    }
    return true;
  } on LlamaException {
    return false;
  } catch (error) {
    if (storageError(error, 'QuotaExceededError')) return false;
    rethrow;
  }
}

Future<void> clearPromptState() async {
  final root = await web.window.navigator.storage.getDirectory().toDart;
  try {
    await root.removeEntry(snapshotName).toDart;
  } catch (error) {
    if (!storageError(error, 'NotFoundError')) rethrow;
  }
}

Future<List<Map<String, dynamic>>?> tryRestorePromptState(
  LlamaEngine engine,
  String modelDigest,
) async {
  if (!engine.supportsStateBytesPersistence) return null;
  final root = await web.window.navigator.storage.getDirectory().toDart;
  final handle = await root.getFileHandle(snapshotName).toDart;
  final file = await handle.getFile().toDart;
  final data = (await file.arrayBuffer().toDart).toDart.asUint8List();
  if (data.length < 4) return null;
  final end = 4 + ByteData.sublistView(data).getUint32(0);
  if (end >= data.length) return null;
  final metadata = jsonDecode(utf8.decode(
    Uint8List.sublistView(data, 4, end),
  )) as Map<String, dynamic>;
  final identity = LlamaStateIdentity(
    runtimeBuild: metadata['runtimeBuild'] as String,
    sessionFormatVersion: metadata['sessionFormatVersion'] as int,
    contextSize: metadata['contextSize'] as int,
    contextConfigDigest: metadata['contextConfigDigest'] as String,
  );
  final bytes = Uint8List.sublistView(data, end);
  if (metadata['modelDigest'] != modelDigest ||
      !identity.matches(await engine.stateIdentity()) ||
      sha256.convert(bytes).toString() != metadata['snapshotDigest']) {
    return null;
  }
  final messages = (metadata['chatMessages'] as List)
      .cast<Map<String, dynamic>>().toList();
  await engine.stateLoadBytes(bytes);
  return messages;
}

Future<({String text, List<Map<String, dynamic>>? chatMessages})> resumePrompt(
  LlamaEngine engine, {
  required String modelDigest,
  required String fullPrompt,
  required bool optIn,
  required Future<void> Function() reloadModel,
}) async {
  List<Map<String, dynamic>>? messages;
  if (optIn) {
    try {
      messages = await tryRestorePromptState(engine, modelDigest);
    } on LlamaModelUnloadedException {
      await reloadModel();
    } catch (_) {
      // Missing, incompatible or unreadable cache: evaluate the prompt again.
    }
  }

  final text = await engine.generate(
    fullPrompt,
    params: GenerationParams(reusePromptPrefix: messages != null),
  ).join();
  return (text: text, chatMessages: messages);
}
```

Keep authoritative chat history separately if you need it after an eviction.
Use it to rebuild `fullPrompt`. When resuming a `ChatSession`, rebuild its
message objects from your chat record. Call `clearPromptState` when the user
clears the conversation or discards stale snapshots.

A nine-token Stories15M prompt produced a 69,465-byte snapshot on the
pinned bridge in Chromium, in both direct and worker CPU Wasm.

Snapshot size grows with populated KV cells. These are computed KV tensor
sizes in MiB, excluding token and cell metadata, assuming the model can
hold the given token count. For F16, multiply the layer count, key/value
head count, head width and token count by four bytes. Q8_0 uses 34 bytes
per block of 32 values for each tensor.

| Model | F16 at 2,048 / 8,192 tokens | Q8_0 at 2,048 / 8,192 tokens |
| --- | --- | --- |
| Stories15M | 13.5 / 54 | 7.2 / 28.7 |
| Qwen2.5-0.5B | 24 / 96 | 12.75 / 51 |
| Llama 3.2 1B | 64 / 256 | 34 / 136 |
| Qwen3-0.6B | 224 / 896 | 119 / 476 |

The bridge's computed copy cost on save is about twice the snapshot size
for WasmFS and the JS byte array. A worker restore can hold four copies of
the snapshot, including the caller's buffer, plus a rollback copy of the
previous state if the heap has room. These estimates exclude the live model,
context and Dart interop copies. The [Web bridge memory limits](../platforms/webgpu-bridge#state-across-reloads)
also apply. Consider `preferMemory64: true` and `KvCacheType.q8_0` for both
cache types where supported. Release the snapshot buffer after writing it and
use `navigator.storage.estimate()` to inform storage limits.

Native byte calls stage a file in a private system temporary directory.
A process exit during staging can leave the file behind. If removal fails
during normal cleanup, the runtime tries to truncate the file and logs a
warning. Use `stateSaveFile` to control the file location.

### Check a state file from another process

llama.cpp rejects a state file whose KV cache layout (layer count, cache
types and sizes, V transposition, cell capacity) does not fit the loading
context, but it does not check the runtime build that wrote the file or the
RoPE settings its keys were computed with: a file from another build or RoPE
base can load and then score wrongly. On native llama.cpp with
`llamadart-native` `v0.7.0-3` or newer, `stateIdentity()` reports the runtime
build identity (sources, patches, compiler, target and built ggml backends,
with no paths), the session format version, the context size, and a digest of
the K/V cache types, requested flash-attention mode, sequence count, unified
KV, full-size SWA, RoPE frequency base and scale, scaling type, and YaRN
overrides. Adding the RoPE and YaRN fields changed the digest version, so
older stored digests fail this comparison. The digest excludes batch sizes,
threads, GPU offload and device selection.

On Web with `llama-web-bridge-assets` `v0.1.103+`, `stateIdentity()`
reads the loaded Wasm core build (including its memory width and threading
mode), session version, context size and context digest. The Web digest covers
the K/V cache types, requested flash attention, sequence count, unified KV,
full-size SWA and the RoPE frequency base and scale. A Web identity compares
only with another Web identity. WASMFS state files are still lost on page
reload.

Store the identity with the file and your own digest of the model file, its
adapters and projector. Compare both before loading:

```dart
final identity = await engine.stateIdentity();
await engine.stateSaveFile(statePath, tokens: tokens);
// Store identity's fields and a model digest next to the file.

// In a later process, after loading the same model and settings:
final saved = LlamaStateIdentity(
  runtimeBuild: stored.runtimeBuild,
  sessionFormatVersion: stored.sessionFormatVersion,
  contextSize: stored.contextSize,
  contextConfigDigest: stored.contextConfigDigest,
);
if (!saved.matches(await engine.stateIdentity())) {
  // Evaluate the prompt again and save a new file.
}
```

Native `v1.2.0-2`, `v1.2.0-3` and `v1.2.0-5` through `v1.2.0-8` each change the
runtime build identity. After any of these upgrades, identities saved with the
preceding build fail `matches()`. Evaluate the prompt again and save a new
state file.

Recreate saved state from earlier releases when upgrading to native
`v1.3.0` or Web bridge assets `v0.1.118`. Both upgrades change the build
identity and retain session version 11. A compatible old raw session still
loads without an error. Compare identities before loading a file or bytes.

The earlier `v1.2.0-1` fix changed the V layout when `FlashAttention.auto`
resolves to disabled. Loading a `v1.2.0` auto-fallback state file directly
into a newer auto-fallback context throws `LlamaStateException`.

When moving between devices on the same build, the identity can match even
when the actual KV layout differs. It records the requested flash-attention
mode, and `auto` resolves per device. Catch `LlamaStateException` on load,
evaluate the prompt again and save a new file, as described by
[`LlamaStateIdentity`](https://pub.dev/documentation/llamadart/latest/llamadart/LlamaStateIdentity-class.html).
LiteRT-LM, custom backends without `BackendStateIdentity`, native runtimes older
than `v0.7.0-3`, and Web bridge assets without the state identity API throw
`LlamaUnsupportedException`. A runtime that reports no build identity also
throws it.

## LiteRT-LM interrupted cleanup

Native LiteRT-LM worker termination fails outstanding requests with
`LlamaStateException` and closes their Dart response ports. If native cleanup
cannot be confirmed, unload/dispose also throws and the backend refuses further
work. Restart the process before retrying that runtime; creating another backend
in the same process does not establish that the old native operation stopped.

A Dart timeout or killed isolate does not interrupt a blocking native call.
An engine whose creation was still running at an unsettled unload or dispose is
freed when the creation returns, if the program has ended in the meantime
(return from `main`, Flutter shutdown). The process still waits for the
creation, which cannot be interrupted. This needs litert-lm-native `v0.20.1-2`
or later; older runtimes leave that engine alive at exit. `exit()` from
`dart:io` frees nothing and runs no native exit handlers.
