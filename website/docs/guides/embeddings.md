---
title: On-device text, image and audio embeddings
sidebar_label: Embeddings
description: Generate local text, image and audio embeddings with llamadart, probe modality support per backend, and build retrieval-style workflows.
---

`llamadart` supports local embedding generation through `LlamaEngine` on
native and web runtimes. `LlamaEngine.embed` and `embedContent` return vectors
from a loaded embedding model, `LlamaTextEmbedder` adds EmbeddingGemma-2 task
prefixes and Matryoshka dimensions to text, and the LiteRT-LM embedding engine
(`embeddingEngine: true`) embeds text, images and audio on native CPU.
`LlamaReranker` re-scores retrieved candidates with a cross-encoder; see
[Reranking](./reranking).

With a llama.cpp runtime older than ggml `0.28.0` (llamadart-native
`v0.8.0`), native Qwen3.5 loaded with Vulkan GPU layers on Android is limited
to ordinary text on some GPUs; check loaded-model capabilities and see
[Android Vulkan](../platforms/known-platform-issues#android). The bundled
runtime has no such limit.

## Basic usage

```dart
import 'package:llamadart/llamadart.dart';

Future<void> main() async {
  final engine = await LlamaEngine.load(
    LlamaModel(ModelSource.path('path/to/embedding-model.gguf')),
  );

  try {
    if (!(await engine.capabilities).supportsEmbeddings) {
      print('This backend cannot embed.');
      return;
    }

    final List<double> vector = await engine.embed('hello world');
    final List<List<double>> batch = await engine.embedBatch([
      'semantic search',
      'document retrieval',
    ]);

    print('single dims=${vector.length}');
    print('batch count=${batch.length}');
  } finally {
    await engine.dispose();
  }
}
```

## Ordered content inputs

`embed(String)` and `embedBatch(List<String>)` are unchanged. The additive
`LlamaEmbeddingInput` accepts a nonempty ordered list of `LlamaTextContent`,
`LlamaImageContent` and `LlamaAudioContent` parts. Use `embedContent(input)`
or `embedContentBatch(inputs)` for one vector per input. Adjacent text parts
form one verbatim-concatenated text segment on every backend, including within
mixed inputs; no separator or task prefix is added. An empty batch returns no
vectors; an empty parts list throws `LlamaArgumentException`.

```dart
Future<List<double>> embedContentExample(LlamaEngine engine) async {
  final capabilities = await engine.embeddingCapabilities;
  if (!capabilities.text) {
After loading a model and any projector, `await engine.embeddingCapabilities`
reports `text`, `image` and `audio`. Native llama.cpp probes the loaded
pooling/attention mode, mixed-batch ABI and projector encoders.
EmbeddingGemma-2 with its projector supports images/audio on native v0.7.0-1
(BF16 qualified on CPU on macOS arm64, Linux x64, Windows x64, Android and iOS,
and on macOS Metal; other GPU backends unqualified); without a projector it
reports text only. Web llama.cpp probes image/audio embeddings through the
bridge's embedding API and a compatible model/projector; the pinned assets
include it. EmbeddingGemma-2 vectors are qualified on Chrome CPU wasm memory64
and on WebGPU (Apple GPU, Chrome, Metal) against native CPU/Metal; other GPUs
are unqualified. Repeated media batches are also qualified on wasm32 from assets
v0.1.76 (measured on the pinned assets); memory64 stays recommended for headroom. Image
bytes are encoded
data; embedding calls ignore width/height. LiteRT-LM embedding engines probe
text/image/audio processors on native CPU. Native and Web text-only content
follows `embed`, including causal unpooled models; media gates do not restrict
text. `mediaUnsupportedReason` on the capability report explains native media
requirements, including the v0.7.0-1 ABI when an older override lacks the
mixed-batch or input-width symbols. Chat vision/audio support does not imply
embedding support. Custom backends may implement the optional
`BackendMultimodalEmbeddings` SPI from `package:llamadart/backend.dart` and
positively probe each loaded model/runtime modality.

The modality enum may gain values such as video; include a default case in
switches. Video and chat-only parts throw `LlamaUnsupportedException`; a
portable video frame/timestamp sampling contract has not been defined. No media
is silently flattened into text. Source/codec support is runtime-specific;
embedding PCM uses mono 16 kHz Float32 samples. Keep media buffers unchanged
until the future settles. `normalize` and cancellation through
`cancelGeneration()` use the existing `LlamaInferenceException` cancellation
error. Content calls cancelled during capability checks fail before inference;
native LiteRT-LM also checks again after worker startup. Web content calls
discard late successful bridge results after cancellation; synchronous WASM
compute may still finish before the future throws. Await the future before
reuse; a later call starts independently. Native llama.cpp and Web legacy
string embedding cancellation contracts are unchanged. Content-call observers
receive only ordered part kinds/counts, with no text, paths, URLs or media
payloads; old string calls retain their existing text observations.

GGUF embeddings reuse the existing model and its `LlamaModel.projector` or
`loadMultimodalProjector` loading path. Task-prefix and Matryoshka helpers are
explicit opt-in text operations described below. LiteRT-LM uses a separate
engine, described in [LiteRT-LM embedding engine](#litert-lm-embedding-engine).

A GPU is not automatically faster for small embedding models; measure on the
target device. On a Pixel 8a, EmbeddingGemma 2 Q8_0 was slower on Vulkan than
on the CPU ([measurements](../platforms/known-platform-issues#android)).

## LiteRT-LM embedding engine

`LiteRtLmModelParams(embeddingEngine: true)` selects the separate LiteRT-LM
embedding engine. Use `ComputeDevice.cpu` on macOS arm64, iOS arm64, Android
arm64 (verified on a Galaxy S24 without SME and on arm64 emulators), Linux x64
and arm64, or Windows x64. Native GPU, Android x86_64 and all LiteRT-LM Web
paths throw `LlamaUnsupportedException` at load, before native engine creation,
whatever runtime library is loaded. On Linux and Windows, a custom runtime
older than litert-lm-native `v0.19.1-2` throws `LlamaUnsupportedException`
before native engine creation, because older desktop runtimes crash creating
the embedding engine
([#1367](https://github.com/leehack/llamadart/issues/1367)). This flag is
LiteRT-LM-only: llama.cpp GGUF loaders reject true; the default false preserves
existing loading. EmbeddingGemma-2 740M is the qualified general-purpose
LiteRT-LM embedding bundle. Probe the loaded bundle with
`embeddingCapabilities` before offering media inputs.

```dart
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

Future<List<double>> embedLiteRtImage(LlamaEngine engine, Uint8List png) async {
  await engine.setModel(
    LlamaModel(ModelSource.path('embeddinggemma-2-740m.litertlm')),
    params: const LiteRtLmModelParams(
      embeddingEngine: true,
      device: ComputeDevice.cpu,
      contextSize: 1024,
    ),
  );
  return engine.embedContent(LlamaEmbeddingInput([LlamaImageContent(bytes: png)]));
}
```

LiteRT-LM Web embedding loads are refused on the unqualified
`@litert-lm/core@0.21.0`. Both Web CPU and WebGPU missed the native CPU parity
gate on 0.20.0.
Media inputs accept encoded PNG/JPEG bytes, mono 16 kHz PCM16/Float32 WAV
bytes, or mono 16 kHz Float32 samples. Paths, image URLs, video and multiple
sources per part are unsupported. All parts are decoded before inference. No
task prefix is inserted. Embedding mode rejects generation and tokenizer APIs.

LiteRT-LM selects overflow-error behavior. It has no expanded-token count API,
so overflow may be discovered after earlier batch items consumed compute; the
whole call throws `LlamaInferenceException` and returns no vectors. It never
truncates or returns partial results. llama.cpp still validates actual expanded
context/batch/micro-batch capacity before inference.

### Lifecycle and options

Concurrent embedding calls queue. Whole-batch media decoding runs off the caller
isolate; native inference checks cancellation between items. Cancel, unload and
dispose discard all vectors after the current item settles and cancel queued
requests too. A timeout throws `LlamaInferenceException` and cancels only its own
request; other callers stay queued with their own deadlines. A timed-out queued
request never enters native inference. Reuse waits for any active native item to
settle.

`contextSize` selects the model's encoder signature without truncating inputs.
Embedding mode applies `numberOfThreads`, `cacheDir` and CPU selection;
LoRA, chat templates, activation type, prefill, parallel loading, dispatch paths,
program cache limits, MTP/rollback and Web memory hints throw
`LlamaUnsupportedException` before model I/O. GPU/NPU and Web embeddings
remain unavailable.

### EmbeddingGemma for Biomedicine

The three LiteRT-LM bundles are gated by the
[Health AI Developer Foundations Terms of Use](https://developers.google.com/health-ai-developer-foundations/terms).
Load a bundle you have obtained locally. The following input contracts were
checked on macOS arm64 CPU with litert-lm-native `v0.21.0-3`, a 1,024-token
context, and short synthetic inputs.

| Bundle | Inputs exercised through the public Dart API |
| --- | --- |
| Text 270M | Text |
| Text Vision 440M | Text, PNG image bytes, and interleaved text and images |
| 740M | Text, PNG image bytes, interleaved text and images, and general audio |

Apply the [model card's task instructions](https://huggingface.co/google/embeddinggemma-biomed#best-practices)
to clinical text where applicable. Pass standalone images as
`LlamaImageContent(bytes: ...)` without a task prefix. For an interleaved or
multi-view input, supply image and text parts in the intended order. The runtime
inserts image tokens for the image parts.

Single-cell profiles use the model card's text serialization without a task
prefix. Pass the caller-serialized string to `engine.embed` or
`LlamaTextContent`. The model card allows about 6,400 tokens per serialized
profile. Raw count matrices and AnnData files require preprocessing outside
llamadart. The 740M bundle's inherited audio encoder is for general audio.
The biomedical model card excludes medical audio and video.

The engine returns 768 components. To reduce width, keep the leading 512 or
256 components and L2-normalize the retained values. The model card also
describes 128 components as mechanically supported outside Matryoshka training.
For prepared text, `LlamaTextEmbedder` can apply the compatible
`embeddingGemma2` dimension profile with `LlamaEmbeddingText.prepared`.
Use the same vector width and LiteRT-LM build throughout a retrieval index.

Qualification covers runtime input and vector behavior with synthetic data.
WebGPU and other device backends remain unverified for these bundles.

## Native overflow errors

Native llama.cpp throws `LlamaEmbeddingInputTooLongException` when a complete
input exceeds its context or single-pass capacity. It remains an inference
exception for existing callers. The effective limit can be lower than the model
context because of batch, micro-batch or parallel-sequence settings. For mixed
inputs the counts are expanded rows; no prefix or media content appears in the
structured fields. Web bridge assets throw it too when an input
exceeds the single-pass capacity. Other runtimes retain their existing
inference errors.

```dart
try {
  await engine.embed(text);
} on LlamaEmbeddingInputTooLongException catch (error) {
  print('Input needs ${error.actualTokens} tokens; limit ${error.maxInputTokens}.');
}
```

## Backend support and compatibility

- Embeddings are an optional backend capability. After loading a model,
  `(await engine.capabilities).supportsEmbeddings`, like the synchronous
  `engine.supportsEmbeddings`, reports whether the active backend supports
  them; when it is false, `LlamaEngine.embed(...)` and
  `embedBatch(...)` throw `LlamaUnsupportedException`. It does not inspect the
  model, so the model limits below still apply.
- Native llama.cpp/GGUF backends support embeddings, including batched
  embeddings, when the loaded model was built for embedding output.
  Set `LlamaCppModelParams.poolingType` to `mean`, `cls`, `last`, or
  `none` to override the model's pooling. With `none`, `embed` returns the
  last token's unpooled vector, matching `last` for a single-pass input.
  When an override selects a mode other than `mean`, `embeddingCapabilities`
  reports why media embeddings are unavailable. Reranking contexts reject
  explicit pooling with `LlamaArgumentException`. Web llama.cpp and
  LiteRT-LM reject it with `LlamaUnsupportedException`.
- Clef and Clef-Omni decision-only GGUFs require at least two tokens per
  input, counted with the runtime's embedding tokenizer. Text batches containing
  a shorter input throw `LlamaUnsupportedException` before embedding any item.
  Native content embeddings check the count after media expansion. Web
  media embeddings are unavailable on Clef because the bridge cannot report
  the expanded count before inference.
- On native and on Web, rank-pooled reranker
  GGUFs (such as Qwen3-Reranker) return classifier scores rather than
  embeddings, so `embed(...)` and `embedBatch(...)` throw
  `LlamaUnsupportedException` for them. Use [`LlamaReranker`](./reranking)
  on native llama.cpp or on CPU Wasm with bridge assets v0.1.115+.
- On native, encoder-decoder GGUFs (such as T5) throw
  `LlamaUnsupportedException`; use an encoder-only or decoder-only embedding
  model.
- On native, an input with more tokens than the context holds per sequence
  throws `LlamaEmbeddingInputTooLongException` (a `LlamaInferenceException`);
  shorten it or raise `contextSize`. The typed error reports `maxInputTokens`
  and `actualTokens`, including special tokens. With
  `kvUnified: false`, the context is split across `maxParallelSequences`.
- On native, encoder-only models, models without a KV cache, non-causal
  models and MEAN/CLS-pooled models embed each input in one pass, even when
  the model has a KV cache. An input longer than the context's actual
  micro-batch capacity throws `LlamaEmbeddingInputTooLongException` before
  decoding;
  shorten the input or raise `microBatchSize` and `batchSize` together.
  Causal models with a KV cache retain chunked LAST or unpooled embedding
  support. Batched one-pass inputs are grouped only within the micro-batch
  capacity, and every input is validated before any group is decoded.
- Native causal-attention detection uses the loaded `llamadart-native`
  wrapper's runtime probe and model metadata contract (see the
  [pinned native runtime](../platforms/support-matrix#pinned-runtimes)): the
  runtime's diffusion-model probe (`llama_model_is_diffusion`) and
  EmbeddingGemma's forced non-causal attention take precedence over metadata.
  Other loaded models use their boolean `<architecture>.attention.causal`
  value, defaulting to causal attention when that optional key is absent.
  Missing architecture, invalid attention metadata or an unavailable required
  runtime probe throws `LlamaUnsupportedException` before decoding. Use the
  pinned native runtime or a compatible runtime that exposes the required model
  information.
- Web backend supports embeddings when bridge assets expose embedding APIs;
  the pinned assets do. With older assets, embedding calls can fail with an
  unsupported/runtime error ([Older bridge assets](../platforms/webgpu-bridge#older-bridge-assets)).
- `LlamaEngine.embedBatch(...)` uses true backend batching when available and
  otherwise falls back to repeated `embed(...)` calls.

## EmbeddingGemma-2 on native

Windows uses the complete native DLL bundle for media embeddings. Missing media
symbols disable media with a typed unsupported error and leave text embeddings
available. The BF16 model/projector pair is qualified on CPU on macOS arm64,
Linux x64, Windows x64, Android and iOS, and on macOS Metal; other GPU backends
are unqualified.

Native v0.7.0-1 loads the official EmbeddingGemma-2 BF16 GGUF through the existing
`embed` and `embedBatch` APIs. Its projected text output has 768 components;
its 512-wide hidden representation is not the returned vector size. The
local model-backed test covers normalization, distinct inputs, sequential/batch
parity and reuse on macOS CPU and Metal. Load the matching projector through
`LlamaModel.projector` to use `embedContent` with ordered images/audio/text.
Media-only inputs receive no implicit task prefix. Each input is decoded as
one complete mixed micro-batch; its expanded text/media rows must fit the
actual context, batch and micro-batch capacities. Oversized input throws
`LlamaInferenceException` before any input in the batch is encoded.
M-RoPE projectors and image URLs throw `LlamaUnsupportedException`. Use exactly
one source per media part: encoded bytes/local file, or mono 16 kHz audio PCM.
Cancellation settles the worker before releasing its media buffers; await the
embedding future before reuse or unload.

For example, after downloading the matching model/projector and local media:

```dart
import 'package:llamadart/llamadart.dart';

Future<void> embedNativeMedia() async {
  final engine = await LlamaEngine.load(
    LlamaModel(
      ModelSource.path('embeddinggemma-2-BF16.gguf'),
      projector: ModelSource.path('mmproj-embeddinggemma-2-BF16.gguf'),
    ),
    params: const ModelParams(
      contextSize: 2048,
      batchSize: 2048,
      microBatchSize: 2048,
    ),
  );
  try {
    final capabilities = await engine.embeddingCapabilities;
    if (!capabilities.image || !capabilities.audio) {
      throw LlamaUnsupportedException('This model/runtime cannot embed media.');
    }
    final vector = await engine.embedContent(LlamaEmbeddingInput([
      const LlamaTextContent('A document with an image and audio.'),
      const LlamaImageContent(path: 'image.png'),
      const LlamaAudioContent(path: 'audio.wav'),
    ]));
    print(vector.length); // 768 for EmbeddingGemma-2.
  } finally {
    await engine.dispose();
  }
}
```

For document embeddings, pass the model's task prefix as part of the text:

```dart
final vector = await engine.embed(
  'title: none | text: Paris is the capital of France.',
);
```

Like other non-causal encoders, every input must fit in one micro-batch. Raise
`microBatchSize` and `batchSize` together for longer inputs. The runtime does
not automatically prepend task instructions.

## Text tasks, titles and Matryoshka dimensions

Use `LlamaTextEmbedder` with an explicit `embeddingGemma2` profile after loading
a compatible EG2 model. This is your assertion of model compatibility: the
helper checks output width and values, but does not authenticate the loaded
model or establish quantized-artifact quality. It does not change `LlamaEngine`
or automatically insert text into image/audio inputs.

```dart
Future<List<List<double>>> prepareRetrieval(LlamaEngine engine) async {
  final embedder = LlamaTextEmbedder(
    engine,
    profile: LlamaEmbeddingProfile.embeddingGemma2,
    dimensions: 256,
  );
  return embedder.embedBatch([
    const LlamaEmbeddingText.query('What is the capital of France?'),
    const LlamaEmbeddingText.document(
      'Paris is the capital of France.',
      title: 'France',
    ),
  ]);
}
```

Queries use `task: search result | query: ...`; documents use
`title: {title or none} | text: ...`. Select question answering, fact checking,
code retrieval, classification, clustering or sentence similarity through
`LlamaEmbeddingText.query(text, task: LlamaEmbeddingTask.questionAnswering)`.
Symmetric tasks use the same task on both sides. Text and supplied titles keep
their original whitespace. `LlamaEmbeddingText.prepared(text)` passes already
formatted text verbatim; prefix detection is deliberately absent.

The EG2 profile accepts 768 (default), 512, 256 or 128 components. It requests
the full raw 768-component vector, keeps its leading dimensions, and then
L2-normalizes by default. Query and corpus must use the same model/profile and
dimensions; changing any of them requires rebuilding the index. Invalid
dimensions or source width throw `LlamaUnsupportedException`. Nonfinite output
throws `LlamaInferenceException`; a zero retained vector also throws when
normalization is on. With `normalize: false`, finite zeros and unnormalized
leading components are preserved. Whole batches fail without partial output.

The default raw profile accepts only prepared text and delegates existing
normalization unchanged. It forbids model-specific formatting or dimension
reduction. Existing `engine.embed`, `embedBatch` and content methods keep their
defaults. The helper retains the underlying engine's cancellation/unsupported
contract and does not own or dispose it.

The text retrieval comparison uses the pinned official EG2 float32 reference
and BF16 GGUF CPU output at each dimension.
That evidence does not qualify quantized models, LiteRT bundles, media, GPU or
Web retrieval. Google recommends [renormalization after truncation](https://huggingface.co/google/embeddinggemma-2#best-practices)
and warns that 128 dimensions has a larger cost for multimodal quality.

## Retrieval-style flow (query + candidate ranking)

```dart
import 'package:llamadart/llamadart.dart';

Future<void> main() async {
  final engine = await LlamaEngine.load(
    LlamaModel(ModelSource.path('path/to/embedding-model.gguf')),
  );

  try {
    const query = 'How do I improve embedding throughput?';
    final candidates = <String>[
      'Increase maxParallelSequences for wider embedding batches.',
      'Tune batchSize and microBatchSize together.',
      'Use CPU fallback on constrained devices.',
    ];

    final queryVector = await engine.embed(query, normalize: true);
    final candidateVectors = await engine.embedBatch(
      candidates,
      normalize: true,
    );

    final scored = <MapEntry<String, double>>[];
    for (var i = 0; i < candidates.length; i++) {
      final score = dotProduct(queryVector, candidateVectors[i]);
      scored.add(MapEntry(candidates[i], score));
    }

    scored.sort((a, b) => b.value.compareTo(a.value));
    for (final result in scored.take(3)) {
      print('${result.value.toStringAsFixed(4)}  ${result.key}');
    }
  } finally {
    await engine.dispose();
  }
}

double dotProduct(List<double> a, List<double> b) {
  var sum = 0.0;
  for (var i = 0; i < a.length; i++) {
    sum += a[i] * b[i];
  }
  return sum;
}
```

With `normalize: true`, dot-product scores correspond to cosine similarity,
which is usually the simplest ranking baseline for local retrieval. To refine the top candidates
with a cross-encoder, see [Reranking](./reranking).

## Throughput tuning for `embedBatch(...)`

`ModelParams` controls batching behavior at context creation time:

```dart
const params = ModelParams(
  contextSize: 4096,
  batchSize: 2048,
  microBatchSize: 2048,
  maxParallelSequences: 8,
);
```

These `2048` / `2048` values are explicit encoder-throughput settings, not the
decoder/generative defaults. Start with a smaller `microBatchSize` such as
`512` on memory-constrained devices and increase it only after measuring.
Web retains full-context automatic batching on CPU and WebGPU because model
architecture is not available before bridge context creation. Known decoder
presets can use smaller batches; see [Performance tuning](./performance-tuning).
An embedding input must fit its model's context and, for encoder-only,
no-memory, non-causal or MEAN/CLS-pooled models, one micro-batch. Set both
batch values explicitly only when tuning a known workload; selecting memory64
does not remove this micro-batch requirement.

- `batchSize` (`n_batch`): max logical tokens per forward pass.
- `microBatchSize` (`n_ubatch`): scheduler micro-batch size.
- `maxParallelSequences` (`n_seq_max`): parallel sequence slots for true
  multi-sequence embedding batches.

Start with `maxParallelSequences` matching expected concurrent batch width (for
example `4` or `8`), then tune based on memory and latency/throughput tradeoffs.
Measure sequential and batch throughput on the target device.
