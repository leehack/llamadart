# Native reranking qualification

`LlamaReranker(engine)` borrows a loaded native llama.cpp RANK context.
`LlamaReranker.load(model, params: ...)` owns an engine and explicitly creates
RANK only after a bounded GGUF classifier-directory check confirms a real
head with width matching n_cls_out. This enables BERT/Jina models that omit
rank metadata. Ordinary engine loads retain their pooling. Owning load rejects
LoRA/projector input; dispose frees owned engines and leaves borrowed ones alive. The public
wrapper and optional `BackendReranking` SPI are additive: `LlamaEngine`, its
exported extensions and existing backend interfaces gain no members.

Pair framing follows llama.cpp v1.3.0
(`f1abd29bce8675f9c57a8d970e8a520b37f87b2a`). For named templates,
`tools/server/server-common.cpp:format_rerank_template` substitutes placeholders
in one pass over the original template. Placeholder text inside either input
stays literal. Output zero matches `/rerank`.
All `n_cls_out` values and optional labels are copied before another pass.
Native Qwen3 softmax is retained, and other scores are not normalized.
Qwen3 inputs that contain the literal text ` </s>` can score differently after
the v1.3.0 tokenizer update. Recompute cached scores for affected inputs.

## Contract and validation boundaries

The first implementation requires complete pairs to fit the minimum of actual
context, per-sequence context, logical batch and micro-batch limits. It
preflights every pair before inference, packs independent sequence IDs within
that budget and uses sequential passes with one allocated sequence slot. No
long-prompt chunking, truncation, partial result, model instruction override
or media input is provided. For CPU Wasm, see
[Web reranking](testing_matrix.md#web-reranking). LiteRT-LM does not support
reranking. Raw `embed` continues to reject RANK. Query/document text, duplicate indices and exact-score tie order
are preserved. `topN` limits returned rows, not scoring compute.

The worker waits for active generation before probes/scoring. Inference uses
`LlamaCppObjectCalls`' guarded tokenize/encode/decode/synchronize/memory clear;
metadata and output copies use its object-access facade. The existing short
metadata-access direct-C-exit limitation in `llama_cpp_exit_teardown.md` remains.
Cancellation is checked before inference, between passes and after a pass. The
caller retains its shared cancellation flag until reply or worker exit.

Default-CI tests use synthetic GGUFs and fake backends to cover token framing,
sequence IDs, classifier width, preflight, unsupported paths, cancellation,
reuse, immutable results and RPC buffer lifetime. They do not qualify a real
reranker. The local-only scenario compares full class vectors at matching single/grouped
geometries and the primary upstream server's output zero. The portable owner
uses GGML_NATIVE=OFF and Apple Accelerate vector math; host-native kernels or
disabling Accelerate gives different classifier scores. Batch geometry can
also change scores, so no cross-geometry identity is assumed. Other platforms
require separate receipts; do not infer their qualification from the native API
or a macOS run.

## Prepare exact upstream oracles

Use an existing llama.cpp checkout that contains the pinned commit. Build in
an ignored task-local folder; no source patches or installed runtime overrides
are needed. On macOS, the example below makes a portable CPU/Metal oracle without BLAS, matching the owner build policy.

```bash
mkdir -p .dart_tool/rerank_oracle/source
# LLAMA_CPP_CHECKOUT names the existing upstream source checkout.
git -C "$LLAMA_CPP_CHECKOUT" archive f1abd29bce8675f9c57a8d970e8a520b37f87b2a \
  | tar -x -C .dart_tool/rerank_oracle/source
cmake -S .dart_tool/rerank_oracle/source -B .dart_tool/rerank_oracle/build \
  -DCMAKE_BUILD_TYPE=Release -DGGML_NATIVE=OFF -DGGML_METAL=ON -DGGML_BLAS=OFF -DGGML_ACCELERATE=ON \
  -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_METAL_USE_BF16=OFF \
  -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_SERVER=ON \
  -DLLAMA_BUILD_COMMIT=f1abd29bce8675f9c57a8d970e8a520b37f87b2a \
  -DLLAMA_BUILD_NUMBER=0
cmake --build .dart_tool/rerank_oracle/build --target llama-server -j 4
clang++ -std=c++17 test/fixtures/reranking/upstream_oracle.cpp \
  -I .dart_tool/rerank_oracle/source/include \
  -I .dart_tool/rerank_oracle/source/ggml/include \
  -I .dart_tool/rerank_oracle/source/common \
  -I .dart_tool/rerank_oracle/source/vendor \
  .dart_tool/rerank_oracle/build/common/libllama-common-base.a \
  -L .dart_tool/rerank_oracle/build/bin -lllama \
  -Wl,-rpath,"$PWD/.dart_tool/rerank_oracle/build/bin" \
  -o .dart_tool/rerank_oracle/rerank-oracle
.dart_tool/rerank_oracle/build/bin/llama-server --version
```

The source fixture consumes the upstream API directly and emits full class
vectors and token IDs. Its commit field comes from the linked upstream build
metadata, not the test. The separate server comparison guards its output-zero
semantics. Keep the archive commit and configure/build logs with receipts.

## Exact model inventory

| Role | Model | SHA-256 |
| --- | --- | --- |
| Named template, two native classes (`yes`, `no`) | Qwen3-Reranker-0.6B Q8_0; cached GGUF with `qwen3.pooling_type=4` and `cls.output.weight [1024,2]` | `22c9979ce4fbcdc5acdc310c6641c32797eff1aa980b8f7a2db8a8ea23429a48` |
| Vocabulary fallback, one classifier output | `ggml-org/models`, revision `499bc8821c6b12b4e53c5bffcb21ec206f212d81`, `jina-reranker-v1-tiny-en/ggml-model-f16.gguf` (upstream's test preset) | `ad9f450c1053a431e2e3746d1f9f7768fb9183cf0796e046983a3449dca093c2` |

| Vocabulary fallback, one classifier output | `gpustack/bge-reranker-v2-m3-GGUF`, revision `3093af03b1a635e67b084b1d8c03c5f5e020fd05`, `bge-reranker-v2-m3-Q8_0.gguf` | `a43c7c9b11a4c1517e5bf95151960e1621d1b72f7a493364b01e386cf1aaa1d3` |

Use local files with these exact hashes. The scenario downloads nothing. The
cached Qwen file's original download revision is not asserted here; its hash,
metadata and native emissions identify the qualified artifact. It cannot
substitute for the single-output fallback model. Each artifact has its own receipt; no other quantization is qualified by it.

## Run at the frozen source head

Set `LLAMADART_RERANK_QWEN_MODEL`, `LLAMADART_RERANK_JINA_MODEL` and
`LLAMADART_RERANK_BGE_MODEL` to those
local GGUF files, `LLAMADART_RERANK_ORACLE` to the full-class executable and
`LLAMADART_RERANK_SERVER` to the exact built llama-server. Optional
`LLAMADART_RERANK_EVIDENCE_DIR` saves JSON receipts. Set
`LLAMADART_RERANK_BACKEND=metal` for a second macOS Metal run; default is CPU.

```bash
dart run tool/testing/run_local_e2e.dart --list
dart run tool/testing/run_local_e2e.dart --scenario native-reranking --dry-run
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario native-reranking
```

The corpus covers relevant/irrelevant candidates, duplicates, Unicode,
special-token-looking user text and literal placeholders. Tests compare all
classes against direct upstream emissions, output zero against `/rerank`, and
native single and grouped scoring against their matching upstream geometry
with absolute tolerance `2e-4`. The full-class oracle receives `cpu` or
`metal` and a fourth argument, `on` or `off`, for CPU flash attention. The
CPU test enables it for Qwen3 and disables it for BGE and Jina in Dart, the
oracle and the server. Metal uses automatic flash attention. This aligns the
Qwen3 attention kernels across builds. With flash attention off, a
[llamadart-native ARM FP16 patch][arm-fp16-patch] changes F16 KV-cache math.

On macOS arm64, Qwen3 Q8_0 scores from `llamadart-native v1.2.0-2` differed by
up to 0.27 logit from stock llama.cpp with `-fa off` on this corpus. Stock build
variants differed by up to 0.46 logit. Quantized CPU scores can also vary with
batch position, so duplicate documents can receive different scores in a batch.
The test records cross-geometry drift separately and applies the tolerance
within each tested geometry.

The scenario also exercises overflow without partial results, early
cancellation, reuse, raw embedding rejection and disposal. Synthetic tests
cover deterministic exact score ties and cancellation after a pass.

[arm-fp16-patch]: https://github.com/leehack/llamadart-native/blob/v1.2.0-2/patches/llama.cpp/README.md#exception-for-native-192
