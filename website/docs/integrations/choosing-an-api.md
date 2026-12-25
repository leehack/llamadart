---
title: Choose an integration
sidebar_label: Choose an API
description: Choose direct llamadart, Genkit flows, or Flutter Edge AI orchestration without changing runtime ownership.
---

Choose the application API first, then choose a model and runtime. All three
routes use llamadart for GGUF inference; direct and Genkit APIs also support
compatible LiteRT-LM bundles; adding an orchestration layer does not
make a model support tools, strict JSON, images or embeddings.

The routes differ in who owns chat, history and model lifetime; all three run
on llamadart:

```mermaid
flowchart TD
    App["Your app"] --> Owner{"What owns chat, history and model lifetime?"}
    Owner -->|"Your code: engine control, small dependency graph"| Direct["llamadart<br/>LlamaEngine, optional ChatSession"]
    Owner -->|"Genkit: flows, tools, retrieval, telemetry"| Genkit["genkit_llamadart"]
    Owner -->|"Flutter Edge AI: model installation, selection, app chat"| Edge["flutter_edge_ai with flutter_edge_ai_llama"]
    Direct --> Runtime["llamadart runtimes"]
    Genkit --> Runtime
    Edge --> Runtime
    Runtime --> Gguf["GGUF on llama.cpp"]
    Runtime --> Lite["LiteRT-LM bundles<br/>direct and Genkit only"]
```

| Start with | When it fits | First request |
| --- | --- | --- |
| Direct `llamadart` | You want engine control, a small dependency graph, or your own chat/history policy. `ChatSession` adds managed history. | [Core quickstart](../getting-started/quickstart) |
| `genkit_llamadart` | You already use Genkit, or want its flows, tools, retrieval and telemetry around local inference. | [Genkit setup](./genkit) |
| `flutter_edge_ai` with `flutter_edge_ai_llama` | You want Flutter Edge AI to own model installation, selection and app chat lifecycle, with GGUF as an additional engine. | [Flutter Edge AI](./flutter-edge-ai) |

## Versions and availability

| Route | Available combination | Qualification boundary |
| --- | --- | --- |
| Direct | Published `llamadart 0.37.0` with compatible `0.37.x` Apple companions for each selected runtime | See the [runtime support matrix](../platforms/support-matrix). Devices, models and backends have separate limits. |
| Genkit | Published `genkit_llamadart 3.21.0` with Genkit 1.x, `llamadart >=0.21.0 <0.37.0` and Dart 3.12+. Use core `0.36.x` with this adapter. | Adapter tests cover browser capability guards and selected native model paths. |
| Flutter Edge AI | Published `flutter_edge_ai_llama 0.1.0` with `flutter_edge_ai ^2.6.0`. This connector version requires `llamadart >=0.17.5 <0.17.6`. | See the [Flutter Edge AI page](./flutter-edge-ai). |

The Genkit package now lives under `packages/genkit_llamadart` in this repository.
Its package name, `package:genkit_llamadart/...` imports, version and changelog
remain independent. The adapter in the repository supports
`llamadart >=0.21.0 <0.38.0`, including core 0.37.x. Detailed adapter guides remain in the
[package documentation](https://github.com/leehack/llamadart/blob/main/packages/genkit_llamadart/README.md).
Flutter Edge AI and its connector remain owned by their upstream repository.

## Ownership and feature boundaries

Use one owner for chat history and runtime lifetime. A direct `ChatSession`
can own history in a direct app; Genkit and Flutter Edge AI integrations already
manage their own history. Avoid putting a second session/history manager around
them. Cancel through the active adapter and dispose its model/plugin owner
when your app finishes using it.

| Feature | Direct | Genkit | Flutter Edge AI GGUF connector |
| --- | --- | --- | --- |
| Generation and streaming | `LlamaEngine.create`, optional `ChatSession` | `generate`, `generateStream`; inspect the final result | Installed model, chat session, typed streamed responses |
| Tools | Model/template/runtime dependent | Genkit tool loop, runtime capability checks; [tool guide](https://github.com/leehack/llamadart/blob/main/packages/genkit_llamadart/doc/usage.md#tool-calling) | Model dependent typed tools; [advanced guide](https://github.com/DenisovAV/flutter_edge_ai/blob/main/packages/flutter_edge_ai_llama/doc/advanced_usage.md) |
| Strict structured output | Grammar-capable runtime; see [structured output](../guides/generation-and-streaming#structured-json-output) | Grammar required; strict JSON with tools has additional native/template limits | Check the connector's response/schema API; a tool schema is not a promise of a Genkit-style strict JSON API |
| RAG and embeddings | [Embeddings](../guides/embeddings), [RAG tutorial](../tutorials/rag) | Text and capability-probed image/audio embeddings; [local retrieval](https://github.com/leehack/llamadart/blob/main/packages/genkit_llamadart/doc/local-retrieval.md) | Check the connector's own documentation |
| Image/audio chat and media tasks | Compatible model and runtime required | [Media guide](https://github.com/leehack/llamadart/blob/main/packages/genkit_llamadart/doc/media-models.md); batch transcription, synthesis and image generation have distinct native owners | Compatible projector and model; connector capabilities differ from other Edge AI engines |

## Runtime setup still applies

Native build hooks download and bundle the selected runtime. Apple Flutter apps
need the matching direct runtime companion and deployment targets; Web apps need
bridge assets, workers, CORS and the required cross-origin headers. Follow
[installation](../getting-started/installation),
[native build hooks](../platforms/native-build-hooks) and
[Web bridge setup](../platforms/webgpu-bridge).

When combining Edge AI's LiteRT-LM engine with llamadart, keep llama.cpp as the
only llamadart native runtime. Selecting both LiteRT-LM distributions can cause
native symbol/library collisions. The [Edge AI guide](./flutter-edge-ai) links
the application-level hook configuration. Runtime owners and published artifacts
remain separate from these adapters; source support is not artifact qualification.
