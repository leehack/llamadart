---
title: High-level vs backend API
sidebar_label: API levels
description: Choose between the high-level LlamaEngine and ChatSession API and the LlamaBackend API for advanced runtime control.
---

`llamadart` exposes two API layers:

- **High-level API** (`LlamaEngine` + `ChatSession`) for most application code.
- **Backend API** (`LlamaBackend`) for advanced runtime control.

## Entrypoints

| Import | Contents | Stability |
| --- | --- | --- |
| `package:llamadart/llamadart.dart` | The app API: engines, sessions, models, `LlamaBackend()` and errors. | Semantic versioning |
| `package:llamadart/backend.dart` | The backend SPI: the optional `Backend*` interfaces, `LiteRtLmBackend`, `LiteRtLmRuntimeClient` and its ASR session types, and the `LlamaEngineBackendHooks` extension. | Semantic versioning |
| `package:llamadart/llama_cpp_bindings.dart` | Raw llama.cpp, ggml and mtmd FFI bindings. Native only. | None: any llama.cpp update can change them |

For raw token batches, use `llama_batch_ext_init`, `llama_batch_ext_add_token`,
`llama_process` and `llama_batch_ext_free`. The bindings have dropped
`llama_batch_init`, `llama_batch_get_one` and `llama_batch_free`.

Apps need only the first. Import `backend.dart` next to it to implement a
custom backend or a test fake (`implements LlamaBackend, BackendTextToSpeech`),
or to drive LiteRT-LM directly.

A custom backend that runs one runtime reports it with
`BackendRuntimeIdentity`, which `LlamaEngine.runtime` returns, and then loads
only that runtime's `ModelSource.format`. To load any explicit format,
implement `BackendModelFormatRouting`.

To accept video, implement `BackendVideoRuntimeSupport` alongside the
projector-loading interface `BackendMultimodalSupport`. The engine forwards
video and its sampling options in `parts` for prompt generation, or inside
`messages` for `BackendNativeChatGeneration.generateChat`. See
[custom backend video](./multimodal#custom-backend-video) for probe,
cancellation and context-budget behavior.

Custom backends and test fakes declare URL-load progress as
`void Function(double progress)? onProgress` in 0.14. Forward the callback's
fractions without using its return value: it is a notification, not a load
cancellation signal. Apply the same signature to
`BackendModelFormatRouting.modelLoadFromUrlAs` and callback fields. See the
[migration guide](https://github.com/leehack/llamadart/blob/main/MIGRATION.md).

The `LlamaEngineBackendHooks` members, such as `modelHandle`, are extension
members: call them on an expression typed `LlamaEngine`. A call through
`dynamic` throws `NoSuchMethodError`.

## High-Level API

Use this by default. It handles model lifecycle, template routing, streaming,
tool calling and chat history management.

**Key Components:**
- **`LlamaEngine`**: Loads/unloads models, runs generation, and can produce
  embeddings.
- **`ChatSession`**: Keeps message history for multi-turn conversation flows.

The engine also provides:

- **Embedding APIs**: `embed(...)` and `embedBatch(...)` on the same engine.
- **Next-token scores**: `scoreNextToken(...)` and, for token ID prompts on
  native llama.cpp, `scoreNextTokenFromTokens(...)` return next-token
  log-probabilities; see
  [Next-token scores](./generation-and-streaming#next-token-scores).
- **State persistence**: `stateSaveFile(...)` / `stateLoadFile(...)`, and
  `stateIdentity()` to check a file another process saved; see
  [State persistence](./model-lifecycle#save-and-restore-prompt-state).

```dart
import 'package:llamadart/llamadart.dart';

Future<void> main() async {
  final LlamaEngine engine = await LlamaEngine.load(
    LlamaModel(ModelSource.path('model.gguf')),
  );

  try {
    final ChatSession session = ChatSession(engine)
      ..systemPrompt = 'You are a concise assistant.';

    final LlamaCompletion reply = await session.send(
      'Hello! Give me one sentence about local inference.',
    );
    print(reply.text);
  } finally {
    await engine.dispose();
  }
}
```

## Low-Level API

`LlamaBackend` gives direct access to model/context handles and raw generation
streams.

**Key Components:**
- **`LlamaBackend`**: Exposes explicit model/context creation and byte-stream
  generation.

**Advantages:**
- **Granular control**: Manage handles and pipeline steps directly.
- **Integration flexibility**: Useful for specialized runtime integrations.
- **Optional capabilities**: Backends can expose extra interfaces from
  `package:llamadart/backend.dart`, such as `BackendStatePersistence` when a
  runtime supports native KV-cache snapshots, or `BackendLoraSupport` and
  `BackendMultimodalSupport` for runtime LoRA adapters and multimodal
  projectors. Implement `BackendGenerationUsageReporting` for per-request
  token counts and timings and `BackendGenerationLimitReporting` to report
  truncation. See [Token usage and timings](./generation-and-streaming#token-usage-and-timings).

```dart
import 'dart:convert';
import 'package:llamadart/llamadart.dart';

Future<void> main() async {
  final LlamaBackend backend = LlamaBackend();
  final ModelParams modelParams = const ModelParams();

  try {
    final int modelHandle = await backend.modelLoad('model.gguf', modelParams);
    try {
      final int contextHandle = await backend.contextCreate(
        modelHandle,
        modelParams,
      );
      try {
        final Stream<String> textStream = backend
            .generate(
              contextHandle,
              'Hello from low-level API',
              const GenerationParams(),
            )
            .transform(const Utf8Decoder());

        await for (final String text in textStream) {
          print(text);
        }
      } finally {
        await backend.contextFree(contextHandle);
      }
    } finally {
      await backend.modelFree(modelHandle);
    }
  } finally {
    await backend.dispose();
  }
}
```

Always await `backend.dispose()` before shutting down its host. A forced
worker kill cannot interrupt synchronous native creation. Creation-time
reclamation uses owner API v1 when the loaded `llamadart-native` wrapper exports
it (included in the
[pinned native runtime](../platforms/support-matrix#pinned-runtimes)). See the
maintainer
[shutdown contract](https://github.com/leehack/llamadart/blob/main/doc/llama_cpp_exit_teardown.md#creation-time-owner-preparation)
for the bounded guarantee and remaining raw-allocation limits.

## Which should you choose?

Native hosts bundling a Linux Vulkan runtime can call
`probeLinuxVulkanUnavailableReason()` from `package:llamadart/backend.dart`
before initializing that runtime. Run the synchronous probe off the UI isolate;
it loads system drivers. A non-null reason reports an unavailable loader,
instance or device list. `null` means the loader enumerated a device, or the
host is not Linux (including Web, where the probe does nothing). It does not
qualify GPU suitability, Vulkan versions, extensions, inference or driver
stability; software devices are accepted. `ImageGenerationEngine` does not run
this opt-in helper automatically. CPU-only builds need no preflight.
Native llama.cpp runs the Linux preflight before automatic backend preparation
and explicit Vulkan loads. An unavailable loader or device list skips only
Vulkan under `GpuBackend.auto`; other bundled backends remain eligible. Explicit
Vulkan loads throw `LlamaUnsupportedException` before module initialization,
while `listGpuDevices(probeBackends: [GpuBackend.vulkan])` skips that module.

Studio's default Linux image runtime is a Vulkan build. Studio runs this
preflight before image probing and loading, and disables Image Studio with the
reported reason on an unavailable host. Other Studio workspaces can still
start. Native C++ failures after a successful preflight require a fix in the
runtime owner; an isolate cannot contain a native process abort.

Start with the high-level API. Move down to `LlamaBackend` only when you need
explicit handle-level control that `LlamaEngine`/`ChatSession` do not provide.
