---
title: Feature validation evidence
description: Where feature qualification evidence lives for maintainers - qualification procedures, local-only scenarios, device calibration data and owner-repository trackers that user pages cite only as "Qualified on" lines.
---

User guides state what a feature was qualified on and link here once. The
procedures, receipts and calibration data below back those statements. Re-run
the relevant scenario when you change the behavior a line describes, and keep
the user page's "Qualified on" line in step with what you can reproduce.

## Qualification procedures

| Feature | Procedure |
| --- | --- |
| Native multimodal embeddings | [`doc/multimodal_embeddings_native.md`](https://github.com/leehack/llamadart/blob/main/doc/multimodal_embeddings_native.md) |
| Text embedding helpers (EmbeddingGemma-2 retrieval comparison) | [`doc/embedding_text_helpers.md`](https://github.com/leehack/llamadart/blob/main/doc/embedding_text_helpers.md) |
| Native reranking | [`doc/native_reranking.md`](https://github.com/leehack/llamadart/blob/main/doc/native_reranking.md) |
| Decision models (timings, parity, web check) | [`doc/decision_engine.md`](https://github.com/leehack/llamadart/blob/main/doc/decision_engine.md) |
| LiteRT-LM chat templates | [`doc/litert_lm_templates.md`](https://github.com/leehack/llamadart/blob/main/doc/litert_lm_templates.md) |
| Chat app native device qualification | [Firebase Test Lab runbook](https://github.com/leehack/llamadart/blob/main/doc/chat_app_native_qualification.md) |
| Studio Android model downloads | [Screen-off and background download checks](#studio-android-model-downloads) |
| Image seamless textures | [`doc/image_seamless_textures.md`](https://github.com/leehack/llamadart/blob/main/doc/image_seamless_textures.md) |
| Local image sets | [`doc/local_image_sets.md`](https://github.com/leehack/llamadart/blob/main/doc/local_image_sets.md) |
| Image editing | [`doc/image_editing.md`](https://github.com/leehack/llamadart/blob/main/doc/image_editing.md) |
| ControlNet | [`doc/image_controlnet.md`](https://github.com/leehack/llamadart/blob/main/doc/image_controlnet.md) |
| Diffusion LoRA adapters | [`doc/image_lora.md`](https://github.com/leehack/llamadart/blob/main/doc/image_lora.md) |
| Hires fix | [`doc/image_hires_fix.md`](https://github.com/leehack/llamadart/blob/main/doc/image_hires_fix.md) |
| Reference image editing | [`doc/image_reference_editing.md`](https://github.com/leehack/llamadart/blob/main/doc/image_reference_editing.md) |

Run a scenario with `dart run tool/testing/run_local_e2e.dart --list`, then
`--scenario <name> --dry-run`, as in the repository's `AGENTS.md`.

## LFM3-Audio Web chat

The LFM3-Audio-2B Q4_K_M model and Q8_0 projector matched native CPU output
for a short encoded WAV through the Dart chat API. The
[qualification receipt](https://github.com/leehack/llamadart/blob/main/doc/web_lfm3_audio_qualification.md)
records Chrome, bridge assets, Wasm memory mode and actual placement. See the
[test matrix](https://github.com/leehack/llamadart/blob/main/doc/testing_matrix.md#web-lfm3-audio-chat)
for model hashes and the repetition procedure.

## Local-only scenarios and receipts

- **Reranking.** The local-only `native-reranking` scenario compares against
  the pinned upstream oracle. Its receipts identify the model hashes, runtime
  revision and tested device and backend. The local-only `web-reranking`
  scenario compares CPU Wasm against single-document F32 CPU scores using the
  pinned upstream oracle. It checks wasm32 and memory64 in direct and worker
  Chromium runtimes, and verifies active WebGPU and legacy-asset refusal.
  See [the test matrix](https://github.com/leehack/llamadart/blob/main/doc/testing_matrix.md#web-reranking)
  for model hashes, gates and setup.
- **Chat app on Web.** `chat-app-web-mock-smoke` runs the chat app against a
  mock bridge with no model download:
  `dart run tool/testing/run_local_e2e.dart --scenario chat-app-web-mock-smoke`.
  `dart tool/testing/serve_static_with_headers.dart` serves a built app with the
  cross-origin isolation headers.
- **Command-line example.** The real-model parity gates in
  `example/llamadart_cli` are tagged `local-only` and need local llama.cpp
  builds and model files. The parity harness setup and environment overrides
  are in the example README.
- **Observability example.** Dart VM tests cover the adapter and OTLP/HTTP
  export; Flutter mobile and browser export are not qualified.
- **Image generation.** The `image-generation-smoke` checks cover the
  conditioning cache (disabled, default and one-entry caches with SDXS and
  SD-Turbo, repeated and changed prompts, eviction, cancellation and reload,
  on macOS arm64 CPU and Metal) and module placement (they read where the
  runtime put each module's weights, from `total params memory size` in its
  debug log, and compare pixels with the default placement). The
  `image-local-checkpoint-sets` scenario builds two unchanged shards from the
  fixed complete checkpoint, compares the public directory and index output
  with the pinned C settings, and checks source-removal lifetime, cache reuse,
  cancellation cleanup and recovery. `example/basic_app/bin/local_image_set.dart`
  is its runnable consumer. Approximation-cache modes are tracked in
  [#1233](https://github.com/leehack/llamadart/issues/1233).
- **Tool results with media.** `Qwen3-VL-2B-Instruct Q8_0` with its Q8_0
  projector passed `tool-result-image-smoke` on macOS CPU and the `tools` pack
  case `M01.tool_result_image` on `qwen3vl-gguf-cpu` and `qwen3vl-gguf-metal`.
  The initial Hermes parity work also smoke-tested Qwen3.5-0.8B with a
  `qwen3vl_merger` projector and the Qwen3-VL template on macOS CPU and Metal
  ([#1462](https://github.com/leehack/llamadart/pull/1462)).
  The `tool-result-image-smoke` history cases also passed on macOS arm64 CPU
  and Metal with `Qwen3.5-0.8B Q4_K_M`, its F16 projector and its embedded
  Qwen3.5 XML template. Both thinking modes identified the red and blue
  images from tool-result history.
  `Qwen3.5-2B Q4_K_M` with its F16 projector and embedded XML template
  completed the `sendWithTools` loop for both colors in all three runs per
  backend and thinking mode.
  In Chrome 158 on macOS arm64 (Apple M4 Max), the Qwen3-VL Q8_0 model and
  its Q8_0 projector passed `web-tool-result-image` in direct and worker
  runtimes, on CPU Wasm and WebGPU, with memory64 and with wasm32 using
  JavaScript-backed staging. All eight routes read red and blue from existing
  history and through the tool handler. The two-thread CPU cap was 160 tokens,
  and WebGPU used the bridge's 256-token cap. The v0.1.74 control loaded the
  vision projector and refused the request before completion. The exact bridge
  build and model hashes are in [#2546](https://github.com/leehack/llamadart/pull/2546).
  `Gemma 4 E2B IT Q4_K_S` with its Q8_0 projector and embedded template
  identified both colors in tool-result history and `sendWithTools`
  on macOS arm64 CPU and Metal with thinking on and off. The pinned
  llama-server reference preserved markers in the E2B and older interleaved
  Gemma 4 templates. Evidence for the older interleaved 31B template is
  limited to prompt parity. Gemma 4 and Qwen XML are unqualified on Web.
  `tool-result-audio-smoke` used the same Gemma 4 E2B weights and projector on
  macOS arm64 CPU and Metal with thinking on and off. It transcribed two
  different clips through seeded history and handler output, covering local
  paths, WAV bytes and PCM samples. The pinned llama.cpp v1.1.0 server also
  transcribed both clips. Its `/apply-template` fixture covers audio marker
  parity for E2B, Gemma 4 31B interleaved, Qwen3-VL Hermes and Qwen3.5 XML.

## Native LFM3 chat

The [local-only LFM3 suite](https://github.com/leehack/llamadart/blob/main/test/e2e/backends/lfm3_native_chat_e2e_test.dart)
runs on macOS arm64 CPU and Metal with
[llamadart-native v1.3.0](https://github.com/leehack/llamadart-native/releases/tag/v1.3.0)
(llama.cpp `f1abd29b`). The test host was an Apple M4 Max on macOS 27.2.1.
The suite uses two decode and batch threads, a 4096-token context, greedy
decoding and a 256-token output budget.

| Input | Published revision | SHA-256 |
| --- | --- | --- |
| `LFM3-1.7B-Q4_K_M.gguf` | [LiquidAI/LFM3-1.7B-GGUF at bad5729b](https://huggingface.co/LiquidAI/LFM3-1.7B-GGUF/tree/bad5729bba61d076fff20d2548e62526665af215) | `3793e1e6e2266919d6e015287221b41100175a98eddaba92e111aed3b05c93c4` |
| `LFM3-VL-2B-Q4_K_M.gguf` | [LiquidAI/LFM3-VL-2B-GGUF at b36554cf](https://huggingface.co/LiquidAI/LFM3-VL-2B-GGUF/tree/b36554cfd35854b06429900131730cd80f092cdb) | `56dac2e192ff0d9ab8507f4f1aeb4aed0463449bbbefaac79497f041c95f21eb` |
| `mmproj-LFM3-VL-2B-Q8_0.gguf` | [Same VL-2B revision](https://huggingface.co/LiquidAI/LFM3-VL-2B-GGUF/blob/b36554cfd35854b06429900131730cd80f092cdb/mmproj-LFM3-VL-2B-Q8_0.gguf) | `c5c5b58d544a18da919172d2d0368090ea1a4a351b6feb7f8a326a264a5918ab` |
| `LFM3-Omni-2B-Q4_K_M.gguf` | [LiquidAI/LFM3-Omni-2B-GGUF at d508b88f08a5](https://huggingface.co/LiquidAI/LFM3-Omni-2B-GGUF/tree/d508b88f08a5) | `9f8d30e9d4fd7a9349d586e077988229b3ca0a0e4ad730897563d1eccc9893e2` |
| `mmproj-LFM3-Omni-2B-Q8_0.gguf` | Same Omni-2B revision | `8a25f9d1931244429de404fccacfb7fb933970a36aa5688d2f5069f29c6b27b1` |
| `test-1.jpeg` | [llama.cpp newspaper fixture at f1abd29b](https://github.com/ggml-org/llama.cpp/blob/f1abd29bce8675f9c57a8d970e8a520b37f87b2a/tools/mtmd/test-1.jpeg) | `2dff664c0c8aaea18aff8cbe7e868845b775e90cdd7a0bac98df709b131deaa3` |
| `jfk.wav` | `packages/llamadart_validation/assets/speech/jfk.wav` | `59dfb9a4acb36fe2a2affc14bacbee2920ff435cb13cc314a08c13f66ba7860e` |

All three models generated a `get_weather` XML call parsed by the streaming
and full-output parsers, and produced a schema-constrained JSON answer.
LFM3-1.7B returned separate reasoning with its arithmetic answer.
LFM3-VL-2B read the newspaper headline with thinking off. With default
thinking it hit the 256-token limit before the headline. CPU output
included the start of the visible answer after reasoning.

LFM3-Omni-2B closed the default thought with empty reasoning. It read the
headline and transcribed the English WAV with thinking on and off. The ASR
check allows a sentence break or a comma between the two clauses.
Unloading the projector cleared the vision capability on VL-2B and both
vision and audio on Omni-2B. Subsequent requests for those media threw
`LlamaUnsupportedException`. These models were qualified on macOS arm64 only.

From the repository root with the pinned SDK and local copies of the GGUFs:

```bash
for backend in cpu metal; do
  LLAMADART_LFM3_BACKEND="$backend" \
  LLAMADART_LFM3_MODEL=/models/LFM3-1.7B-Q4_K_M.gguf \
  LLAMADART_LFM3_VL_MODEL=/models/LFM3-VL-2B-Q4_K_M.gguf \
  LLAMADART_LFM3_VL_MMPROJ=/models/mmproj-LFM3-VL-2B-Q8_0.gguf \
  LLAMADART_LFM3_VL_IMAGE=/fixtures/test-1.jpeg \
  LLAMADART_LFM3_OMNI_MODEL=/models/LFM3-Omni-2B-Q4_K_M.gguf \
  LLAMADART_LFM3_OMNI_MMPROJ=/models/mmproj-LFM3-Omni-2B-Q8_0.gguf \
  LLAMADART_LFM3_OMNI_AUDIO=packages/llamadart_validation/assets/speech/jfk.wav \
  TMPDIR="$(mktemp -d)" dart test -p vm -j 1 --run-skipped -t local-only \
    test/e2e/backends/lfm3_native_chat_e2e_test.dart
done
```

## Native BitNet b1.58 2B4T text chat

The local-only `bitnet_native_chat_e2e_test.dart` suite uses llamadart-native
v1.3.0 ([llama.cpp `f1abd29b`](https://github.com/ggml-org/llama.cpp/tree/f1abd29bce8675f9c57a8d970e8a520b37f87b2a))
on macOS arm64 CPU (two threads) and Metal. The tested conversion uses
[Microsoft's MIT-licensed 2B4T checkpoint at `04c3b9ad`](https://huggingface.co/microsoft/bitnet-b1.58-2B-4T/tree/04c3b9ad9361b824064a1f25ea60a8be9599b127).

| Artifact | SHA-256 |
| --- | --- |
| `model.safetensors` | `8143ae115ed6babe5e5ada8fb8c5b769d8f417802b2db042ad98b4f7ed73975b` |
| `bitnet-2b4t-v130-tq2_0.gguf` | `60cd134710c92d0ef9de4beb3b7a0c45e1ffa424c720ebb5ce0d495bd00c1760` |
| `bitnet-2b4t-stripped-tq2_0.gguf` | `fae1250760c564fa6a2bf0905ac20fd18a9a29f160ba9d88f9d406cecbf587c1` |

For these hashes, download `model.safetensors`, `config.json`,
`tokenizer.json`, `tokenizer_config.json`, `generation_config.json` and
`special_tokens_map.json` from the pinned checkpoint into an empty
`/models/bitnet-hf` directory. Including the model card changes the GGUF
metadata and hashes. The tensors stay identical.

From the pinned llama.cpp checkout with the converter's Python dependencies
installed:

```bash
python convert_hf_to_gguf.py /models/bitnet-hf --outtype tq2_0 \
  --outfile /models/bitnet-2b4t-v130-tq2_0.gguf
PYTHONPATH=gguf-py python gguf-py/gguf/scripts/gguf_new_metadata.py --force \
  --remove-metadata bitnet.hidden_activation \
  /models/bitnet-2b4t-v130-tq2_0.gguf /models/bitnet-2b4t-stripped-tq2_0.gguf
```

Both backends rendered the expected prompts and finished naturally on
geography, arithmetic, prime numbers and a short prose answer. The three
short answers matched token for token. Removing `bitnet.hidden_activation`
from the same weights produced an incorrect prime list and hit the token
limit on the geography and prose prompts.

From the llamadart checkout:

```bash
for backend in cpu metal; do
  LLAMADART_BITNET_BACKEND="$backend" \
  LLAMADART_BITNET_MODEL=/models/bitnet-2b4t-v130-tq2_0.gguf \
  LLAMADART_BITNET_STALE_MODEL=/models/bitnet-2b4t-stripped-tq2_0.gguf \
  TMPDIR="$(mktemp -d)" dart test -p vm -j 1 --run-skipped -t local-only \
    test/e2e/backends/bitnet_native_chat_e2e_test.dart
done
```

## Native Apertus v1.5 text chat

The [local-only Apertus suite](https://github.com/leehack/llamadart/blob/main/test/e2e/backends/apertus15_native_chat_e2e_test.dart)
uses the published
[Apertus v1.5 8B Q4_K_M language GGUF at `8ed96d0d`](https://huggingface.co/faruk-zahiragic/Apertus-v1.5-8B-GGUF/blob/8ed96d0d225a8b706229692687b52bd519c4a8e8/apertus-v1.5-8b-Q4_K_M.gguf).
The file is 5,656,804,512 bytes with SHA-256
`e8ddf308abe64441725dcdbfc32e7c89f2b52b94e90f24c30236694f0a90eb8c`.
The publisher identifies
[Swiss AI source revision `0be762a6`](https://huggingface.co/swiss-ai/Apertus-v1.5-8B/tree/0be762a6a58dad2a3b3f71b2e0f46d34339fa836)
and llama.cpp fork commit `442b0444168a0f72788b40a16c8289bd1eb217f5`.
Its [conversion script](https://github.com/FarukZahiragic/apertus-local/blob/9d54095b76da80122e011f68040457b1f390f020/scripts/convert_quantize.sh)
uses the following commands. The qualification used the published bytes.

```bash
python convert_hf_to_gguf.py "$source" --outtype f16 --outfile "$f16"
llama-quantize --output-tensor-type q6_k --token-embedding-type q6_k \
  "$f16" apertus-v1.5-8b-Q4_K_M.gguf Q4_K_M
```

The GGUF records `apertus`, 266,752 input tokens, a 131,072-token output
head, and EOT/EOM IDs 68 and 72 for `<|assistant_end|>` and
`<|tools_suffix|>`. Its embedded template has SHA-256
`d23af2850029e9df88bb017e06e0c14a0462604588f1dbe4f519cdfac3e260e0`,
matching the upstream template and the existing Dart fixture.

The original test compared the production Dart stream on
[llamadart-native v1.2.0-2](https://github.com/leehack/llamadart-native/releases/tag/v1.2.0-2)
with stock [llama-server b13368](https://github.com/ggml-org/llama.cpp/releases/tag/b13368).
Both use llama.cpp `7b923e60af99239b876f33c192b736623ab573cf`. The macOS
arm64 native archive SHA-256 is
`f1f186bd64b13979c78c4148be6e9d74af2d84e500de8e1dacacf2ce4cd63d9b`.
The paired runs use two decode and batch threads, a 2,048-token context,
temperature 0, and seed 1. Dart emits the BOS in the rendered prompt.
The server adds it at tokenization, yielding the same token IDs.

All five v1.2.0 cases passed on an M4 Max Mac (64 GiB, macOS 27.2.1 arm64),
with CPU execution and again with Metal offload.
The suite checks visible text and separate reasoning with thinking on and off,
a streamed legacy tool envelope, both stop tokens, and output-vocabulary
masking. In the masking case the image sentinel is accepted in the raw token
prompt, has zero output probability, and remains unsampled under positive bias.
Qualification covers this 8B text GGUF. The 70B checkpoint, other
quantizations, canonical tool schemas, and browser execution remain
unqualified. Apertus image and audio input are outside the pinned llama.cpp
support. The [pinned bridge assets](../platforms/webgpu-bridge) at the time
of this check contained the same upstream revision.

Run from the repository root with the pinned SDK, the pinned GGUF and the
matching `llama-server` at `f1abd29bce8675f9c57a8d970e8a520b37f87b2a` for
v1.3.0. Repeat with `LLAMADART_APERTUS15_BACKEND=metal` on an Apple Silicon
Mac.

```bash
LLAMADART_APERTUS15_MODEL=/models/apertus-v1.5-8b-Q4_K_M.gguf \
  LLAMA_SERVER=/path/to/llama-server LLAMADART_APERTUS15_BACKEND=cpu \
  TMPDIR="$(mktemp -d)" dart test -p vm -j 1 --run-skipped -t local-only \
  test/e2e/backends/apertus15_native_chat_e2e_test.dart
```

## Native Inkling 2 Mini chat

The [local-only Inkling 2 Mini suite](https://github.com/leehack/llamadart/blob/main/test/e2e/backends/inkling2_native_chat_e2e_test.dart)
passed on an M4 Max Mac (64 GiB, macOS 27.2.1 arm64) using the model's
embedded chat template. The published
[llamadart-native v1.1.1-5](https://github.com/leehack/llamadart-native/releases/tag/v1.1.1-5)
macOS arm64 bundle has SHA-256
`27d72199eecbf336a65c4e2270f1103f2dddcae60c446e12bb06678e76ac77b3` and
contains llama.cpp `1579b02545274244eb159d204218d8dfab37baf0`. The engine
reported CPU and zero resolved GPU layers. Decode and batch used two threads
each, context was 4096, and sampling used temperature 0, repeat penalty
1.0, and seed 1. The original qualification used a 256-token generation limit.

| Input | Published revision | Bytes | SHA-256 |
| --- | --- | ---: | --- |
| `Inkling-2-Mini-AD-IQ1_S.gguf` (`inkling2_loop`) | [AtomicChat/Inkling-2-Mini-GGUF at 412917a4](https://huggingface.co/AtomicChat/Inkling-2-Mini-GGUF/blob/412917a4dbf42232b5366e00e5913926e63f2973/Inkling-2-Mini-AD-IQ1_S.gguf) | 6,881,463,904 | `4d3cab7e88016548136e13f7ec465db7fc49ab8cf9559a60f3daad1f3f15c9d5` |
| `mmproj-Inkling-2-Mini-Q8_0.gguf` (`inkling2v`) | [Same model revision](https://huggingface.co/AtomicChat/Inkling-2-Mini-GGUF/blob/412917a4dbf42232b5366e00e5913926e63f2973/mmproj-Inkling-2-Mini-Q8_0.gguf) | 345,911,008 | `f0c269cdbffdeb2d8bdabd9d859d1ea0874f58e7783913d7ce75028eb9425d97` |
| `test-1.jpeg` | [llama.cpp newspaper fixture at 1579b025](https://github.com/ggml-org/llama.cpp/blob/1579b02545274244eb159d204218d8dfab37baf0/tools/mtmd/test-1.jpeg) | 124,071 | `2dff664c0c8aaea18aff8cbe7e868845b775e90cdd7a0bac98df709b131deaa3` |

Both llamadart and llama-server returned `42` with separate reasoning for
the arithmetic prompt and read `MEN WALK ON MOON` from an image-first user
message with the default reasoning effort, ending with `stop`. Llamadart
also answered the arithmetic prompt after cancelling a streamed completion.
Unloading the projector cleared vision capability and the same image request
threw `LlamaUnsupportedException`.

The CPU reference was llama-server at `1579b025`, with `--device none`,
`--gpu-layers 0`, `--no-mmproj-offload`, `-t 2`, `-tb 2`, `-c 4096`,
`--parallel 1`, and the same model, projector and sampling settings.
The effort-zero comparison used the macOS arm64 bundle of llamadart-native
v1.1.1-6, SHA-256
`58c37745fc9a167a56301436a9378775449e18eb9ced534fcbd3c96bdba3b877`,
with the same upstream commit.

At reasoning effort zero, `Inkling-2-Mini-AD-IQ1_S.gguf` still opens a
`<|content_thinking|>` block in both runtimes. Llamadart renders the same
239-token OCR prompt and uses the same stop sequence as llama-server.
`enableThinking: false` and `chatTemplateKwargs: {'reasoning_effort': 'none'}`
request the same effort. At generation token 13, the top two candidates
are nearly tied. Small numerical differences between CPU kernels can select
a different continuation and change the length of the reasoning.

| CPU configuration | Effort-zero OCR completion tokens |
| --- | ---: |
| llamadart with default CPU settings (flash attention disabled) | 291 |
| llamadart with `ModelParams(flashAttention: FlashAttention.enabled)` | 197 |
| llama-server built with `GGML_NATIVE=ON` and `GGML_BLAS=OFF` | 337 |

At the 256-token limit, the longer continuations can finish with `length`
inside reasoning and leave the visible reply empty. The local suite checks
effort-zero text at `maxTokens: 256` and effort-zero OCR at `maxTokens: 512`
with both request forms. [Investigation in #3183](https://github.com/leehack/llamadart/issues/3183).

Inkling 2 Metal and Web remain tracked in
[#2021](https://github.com/leehack/llamadart/issues/2021).

From the repository root, with the pinned SDK and local copies of the files:

```bash
LLAMADART_INKLING2_MODEL=/models/Inkling-2-Mini-AD-IQ1_S.gguf \
  LLAMADART_INKLING2_MMPROJ=/models/mmproj-Inkling-2-Mini-Q8_0.gguf \
  LLAMADART_INKLING2_IMAGE=/fixtures/test-1.jpeg \
  TMPDIR="$(mktemp -d)" dart test -p vm -j 1 --run-skipped -t local-only \
  test/e2e/backends/inkling2_native_chat_e2e_test.dart
```

## Studio Android model downloads

Use an Android 16 Pixel 9 Pro emulator and a model with a SHA-256-pinned
primary file and companion, such as Gemma 4 E2B. A paced two-file fixture with
pinned hashes also covers the transfer lifecycle. Build Studio with the
package's pinned Flutter SDK. Record the APK revision, Android build, and
Studio UID. Start with an uncached model or a known partial file.

1. Open Studio and tap **Download & Load** for the model. On Android 13+,
   grant notifications when model bytes start arriving. Confirm the
   **Model downloads** notification shows progress and a **Cancel** action.
2. While the `.part` file is growing, turn the screen off for 60 seconds.
   In a separate run, press Home for 60 seconds. Sample the partial file size
   with `run-as dev.llamadart.studio` on the debug APK. Check logcat's
   `InetDiagMessage` lines for the recorded UID. Require growing bytes and
   zero socket-destruction entries during each interval. Repeat with a build
   without the service and record the socket and byte evidence.
   During a primary-to-companion transition, confirm the same foreground
   service and locks survive hash verification and the companion advances
   in the background.
3. Use the notification's **Cancel** action. Repeat for a successful
   download and for a terminal transfer failure. Check
   `dumpsys activity services dev.llamadart.studio` for service removal and
   `dumpsys power` and `dumpsys wifi` for lock release. With notifications
   denied, check that the transfer still runs and Android lists the service
   under active apps.

Studio starts the service only after a user-started transfer receives bytes
while the app is visible. Backgrounding during a cache check or before the
first response bytes can still interrupt the transfer. Hash verification keeps
an existing service alive and never starts one on its own.

Android 15 and later can time out the service. Studio releases the locks and
lets the existing transfer continue if the connection survives. A recognized
transport failure can use Studio's bounded foreground retry. Swiping Studio
out of Recents ends the transfer with its Flutter engine. The separate
[background executor tracker](https://github.com/leehack/llamadart/issues/1499)
covers native execution. If Studio ships on Play, review the
[user-initiated data transfer API](https://developer.android.com/develop/background-work/background-tasks/uidt)
for API 34 and later.

## Image and audio embeddings

### Native llama.cpp media embeddings

EmbeddingGemma-2 needs a compatible projector, native `v0.7.0-1` or later,
and one complete physical micro-batch per input. The
[BF16 validation pack](https://github.com/leehack/llamadart/blob/main/doc/cross_platform_validation.md#multimodal-embedding-pack)
has CPU qualification on macOS arm64, Linux x64, Windows x64, Android and
iOS, plus macOS Metal.

The November 14, 2026 media-vector receipts used EmbeddingGemma-2 BF16 with
the gemma4v/gemma4a projector:

| Platform | Device and driver | Package | Result |
| --- | --- | --- | --- |
| Linux x64 | NVIDIA L4, driver 580.178 | 0.19.9 | CPU, CUDA and Vulkan ([Linux receipt](https://github.com/leehack/llamadart/issues/1189#issuecomment-6877631575)) |
| Windows Server 2022 x64 | NVIDIA L4, GRID driver 596.86 | 0.19.10 | CPU, CUDA and Vulkan ([Windows receipt](https://github.com/leehack/llamadart/issues/1189#issuecomment-6881250817)) |
| Android arm64 | Galaxy S24, Adreno 750, API 36 | 0.19.10 | OpenCL passed. Vulkan driver 2150604839 gave a typed refusal ([Android receipt](https://github.com/leehack/llamadart/issues/1189#issuecomment-6883121575)) |
| Android arm64 | Pixel 9 Pro, Mali-G715, API 35 | 0.19.10 | Vulkan passed. OpenCL gave a typed refusal ([Android receipt](https://github.com/leehack/llamadart/issues/1189#issuecomment-6883121575)) |

These receipts cover the recorded native artifacts, models, backends and
devices. Native 1.0, core 0.20 and other GPU combinations require their own
qualification.

### WebGPU media embeddings

The loaded bridge must report API-version-1 modality support, and the model
needs a compatible projector. The
[Web receipts](https://github.com/leehack/llamadart/blob/main/doc/multimodal_embeddings_web.md#current-evidence-and-limits)
cover EmbeddingGemma-2 on Chrome CPU wasm memory64 and Chrome WebGPU on an
Apple GPU with Metal, compared with native CPU and Metal. The wasm32 repeat
batch check passed on the then-pinned assets with the fix available from
`v0.1.76`. Use memory64 for more heap headroom.

The [NVIDIA L4 receipt](https://github.com/leehack/llamadart/blob/main/doc/multimodal_embeddings_web.md#nvidia-l4-qualification-on-the-recorded-source)
covers Ubuntu 24.04.5, Chrome 157.0.8103.78, driver 615.71.09 and bridge
`v0.1.85` on wasm64. Direct and worker runs at source `eb18767e` had the
GPU active and passed against the native `v0.7.0-1` CPU pack reference.
Fresh native `v0.9.0` parity, GPU device-loss recovery and other GPU
combinations remain unqualified.

### LiteRT-LM media embeddings

Native bundle processors are qualified on CPU on macOS arm64, iOS arm64,
Android arm64 (Galaxy S24 and arm64 emulators), Linux x64 and arm64, and
Windows x64. This uses the separate embedding engine with a compatible
bundle.

LiteRT-LM Web embedding loads are refused on the unqualified
`@litert-lm/core@0.21.0`. Both Web routes created embedding engines on 0.20.0
and missed the native CPU parity gate with EmbeddingGemma-2. See the
[per-input comparison](https://github.com/leehack/llamadart/blob/main/doc/multimodal_embeddings_litert.md).
See the [basic app](../examples/basic-app#run) for the native CPU recipe and
its platform and bundle requirements.

## LiteRT-LM Qwen3 bundles

The updated Qwen3-0.6B bundle is verified on macOS CPU, and Linux and Windows
CPU qualification runs in the maintained smoke workflow. GPU, iOS, Android and
Web adoption still need separate validation
([#554](https://github.com/leehack/llamadart/issues/554)). The registry
coverage, smoke commands and contribution notes for LiteRT-LM chat templates
are in `doc/litert_lm_templates.md`.

Native strict JSON Schema output is qualified on Android arm64 CPU and GPU by
the `chat-app-litert-json-schema` scenario on a Galaxy S24 and a Pixel 9 Pro;
the run record is in
[`doc/cross_platform_validation.md`](https://github.com/leehack/llamadart/blob/main/doc/cross_platform_validation.md#android-arm64-strict-json-schema-on-cpu-and-gpu-2026-11-13).
It is qualified on Linux x64 CPU and GPU by the `litert-lm-json-schema`
scenario on an NVIDIA L4 (Vulkan, driver 615.71)
([record](https://github.com/leehack/llamadart/blob/main/doc/cross_platform_validation.md#linux-x64-strict-json-schema-on-cpu-and-gpu-2026-11-14)),
and on Windows x64 CPU and GPU by the same scenario on an NVIDIA L4 (Direct3D 12,
GRID 596.86)
([record](https://github.com/leehack/llamadart/blob/main/doc/cross_platform_validation.md#windows-x64-strict-json-schema-on-cpu-and-gpu-2026-11-14)).
The Linux arm64 GPU stays unqualified.

## Speech to text

Whole-file Qwen3-ASR 0.6B Q8_0 returned the expected transcript for a 33 s
WAV made from three copies of `jfk.wav`. Validation on native macOS and in
headless Chromium also covered MP3 and FLAC copies of the 11 s clip.
Language-marker behavior has no dedicated validation contract yet. See
[#327](https://github.com/leehack/llamadart/issues/327) for remaining windowing
work on long encoded files.

### Nemotron Omni with Parakeet

The `nemotron-omni-stt` pack locks the Nemotron 3 Nano Omni 30B-A3B Q4_K_M
model, its Q8_0 Parakeet projector and the 11-second English `jfk.wav`
reference. The test host was an Apple M4 Max with 64 GiB of unified memory
running macOS arm64 and `llamadart-native v1.2.0-6`. The custom adapter used
`Transcribe this audio.`, with a 4096-token context and two threads.
Metal passed all 23 checks. File and byte inputs each returned zero errors
over 22 reference words. Native logs recorded 53 of 53 layers offloaded and
the projector on MTL0. CPU returned the exact transcript in every run.
Cancellation timing after reload varied enough to fail two CPU runs, so the
pack admits Metal only.

See the [speech pack runbook](https://github.com/leehack/llamadart/blob/main/doc/cross_platform_validation.md#speech-and-image-capability-packs)
for the commands and [#2995](https://github.com/leehack/llamadart/issues/2995)
for tracking.

## Image generation

### SDXS and SD-Turbo timings

The [SDXS and SD-Turbo receipt](https://github.com/leehack/llamadart/issues/779)
records earlier runtimes on macOS (M4 Max), iOS (iPhone 16 Pro and iPhone SE 3),
Android (Pixel 9 Pro, Galaxy S24 and Galaxy A53), Linux x64 and Windows x64.

Warm measurements used the same runtime, 512x512 and one step:

| Device | SDXS Q8 (651 MB) | SD-Turbo Q8 + TAESD (1.9 GB) |
| --- | --- | --- |
| M4 Max, Metal | 1.5 s | 1.2 s |
| iPhone 16 Pro, Metal | 1.7 s | 4.1 s |
| Galaxy S24, CPU | 5.9 s | 11.8 s |
| Galaxy A53, CPU | 26 to 29 s | Refused by the [memory check](../guides/image-generation-memory-and-limits#memory-check) |

### Desktop model timings

The October 2026 [Metal receipt](https://github.com/leehack/llamadart/pull/810#real-model-runs-m4-max-64-gb-metal-macos-this-branch)
and [Vulkan CLI receipt](https://github.com/leehack/llamadart/issues/802#issuecomment-5925069431)
cover 1024x1024 images from the [desktop model families](../examples/basic-app#image-generation-presets).
The Metal column measures the first image in a new process with automatic
attention and VAE settings.

| Model | M4 Max, Metal: time, peak process memory | Memory check asks for | NVIDIA L4, Vulkan (native CLI, warm) |
| --- | --- | --- | --- |
| SDXL-Lightning + TAESDXL | 6.1 s, 7.8 GiB (12.1 s with the checkpoint's VAE) | 8.6 GiB | 4.4 s |
| FLUX.1-schnell Q4_0 + TAEF1 | 61 s, 12.9 GiB | 14.5 GiB | 25.3 s with `ae` |
| SD 3.5 Large Turbo Q4_0 + TAESD3 | 16.1 s, 12.3 GiB | 13.1 GiB | 19.4 s with the SD 3.5 VAE |
| Z-Image-Turbo Q4_K | 91 s, 7.8 GiB | 8.3 GiB | 35.0 s (Q8_0) |

The Vulkan figures come from stable-diffusion.cpp's own CLI on the same
runtime commit with `vae_conv_direct`. The Dart desktop runs covered macOS
Metal. The engine now sets `vae_conv_direct` on Vulkan. The tiny autoencoders
(TAESDXL, TAEF1, TAESD3) cut 6 to 9 s from each 1024x1024 decode on the M4 Max
with no visible quality loss in these samples. The SD 3.5 VAE repository is
gated, so TAESD3 is the ungated choice.

### Other image family timings

The [initial Metal receipt](https://github.com/leehack/llamadart/issues/802#issuecomment-5923960986)
reports about 3 minutes for SD 3.5 Medium and about 11 minutes for Qwen-Image
per 1024x1024 image on an M4 Max. Qwen-Image used the native CLI. See the
[files and settings](../examples/basic-app#other-image-model-families).

### FLUX.2 klein text-to-image

The distilled and Base 4B Q4_0 transformers, Qwen3-4B Q4_K_M encoder and
32-channel FLUX.2 VAE ran on an Apple M4 Max with 64 GiB RAM and macOS 27.2.1
using Metal `MTL0` and stable-diffusion-native `v0.5.0-6`
(stable-diffusion.cpp `da52b0f2ccd6`). Both generated at 512×512 with native
Euler and the FLUX.2 schedule, seed 42, and two threads. Exact files, hashes
and the local-only scenario are in the
[qualification recipe](https://github.com/leehack/llamadart/blob/main/doc/image_flux2_klein.md).

| Variant | Steps / guidance | Load | First image | Peak test-process RSS through reload |
| --- | --- | --- | --- | --- |
| Distilled 4B | 4 / 1.0 | 11.227 s | 4.528 s | 5.10 GiB |
| Base 4B | 20 / 4.0 | 5.376 s | 37.225 s | 5.14 GiB |

The PNGs showed the prompted red fox sitting among sunlit autumn leaves.
Each variant reproduced its initial PNG on repeat, after cancellation and
after reloading. Cancellation after the first sampling step took 0.784 s
for distilled and 1.674 s for Base. Wrong-width encoders and a 520×520
request raised typed errors. The run exited normally. The gated 9B variants
and all other platforms and backends remain unqualified for this recipe.

### Chroma1-HD text-to-image

Chroma1-HD Q4_K_M, T5 v1.1 XXL Q4_K_M and the 16-channel FLUX.1 VAE passed
text-to-image on Apple M4 Max with 64 GiB and macOS 27.2.1, using the bundled
stable-diffusion-native `v0.5.0-6` runtime. Load took 13.478 s and the first
512×512 image at 20 steps took 97.611 s. Test-process peak RSS was 8.25 GiB.
The seed-42 output matched upstream `sd-cli` RGB and
produced identical PNGs on repeat, after cancellation, and after reload.
The scenario also verified exact 520×512 output and typed refusals for
missing components and a verified single-encoder width mismatch.
See [the weights, procedure and measurements](https://github.com/leehack/llamadart/blob/main/doc/image_chroma.md).

Base, Flash, Radiance, other quantizations, other decoders, CPU, non-macOS
platforms, and Web are unqualified.

### PixArt-Sigma text-to-image

PixArt-Σ XL-2 1024-MS (F32), T5 v1.1 XXL Q4_K_M and the repository VAE passed
text-to-image on Apple M4 Max with 64 GiB and macOS 27.2.1, using the bundled
stable-diffusion-native `v0.5.0-6` runtime. Load took 6.625 s and the first
1024×1024 image at 20 steps took 39.949 s. Test-process peak RSS was 5.42 GiB.
The seed-42 output matched a direct C API run and produced identical PNGs on
repeat, after cancellation, and after reload. The scenario also verified exact
1040×1024 output, refusal of 1032×1024 and typed refusals for missing
components and a verified single-encoder width mismatch.
See [the weights, procedure and measurements](https://github.com/leehack/llamadart/blob/main/doc/image_pixart.md).

Other PixArt checkpoints, quantizations, decoders, CPU, non-macOS platforms,
and Web are unqualified.

### ERNIE-Image-Turbo text-to-image

ERNIE-Image-Turbo Q4_K_M, Ministral-3-3B-Instruct-2512 Q4_K_M and the
32-channel FLUX.2 VAE passed on an Apple M4 Max with macOS 27.2.1 and
stable-diffusion-native `v0.5.0-7`. Dart matched the direct C++ RGB at
512×512 and 1024×1024. The 512×512 PNG matched on repeat, after
cancellation at step 1, and after reload. An incompatible text encoder
was refused before loading, and a 520×512 request was refused before
sampling. Both sizes also matched C++ RGB exactly on Linux x64 NVIDIA L4
and Windows x64 RTX 2080 Vulkan with v0.5.0-8. The 8 GB RTX 2080 needed
nearly all available VRAM and peaked at 7,633 MiB total. Its 1024×1024
render fit, so the OOM recovery path was untested. Both Vulkan runs
skipped the optional wrong-VAE and wrong-TAESD probes because those files
were unavailable. Base, CPU and Web remain unqualified.
See [the weights and run procedure](https://github.com/leehack/llamadart/blob/main/doc/image_ernie.md).

### Nucleus-Image text-to-image

The split Q5_1 transformer, Qwen3-VL Q4_K_M text encoder, and Qwen-Image full
VAE passed on an M4 Max with 64 GiB RAM and macOS 27.2.1, using the bundled
stable-diffusion-native `v0.5.0` archive (stable-diffusion.cpp `da52b0f2ccd6`).
The exact filenames, revisions, and hashes are in the
[qualification recipe](https://github.com/leehack/llamadart/blob/main/doc/image_nucleus.md).
These observations come from one run per device on a shared host.

| Backend | Image | Load | First image | Peak test-process RSS |
| --- | --- | --- | --- | --- |
| Metal (`MTL0`) | 768x768, 24 steps | 38.823 s | 140.629 s | 16.78 GiB |
| CPU | 512x512, 8 steps | 32.078 s | 464.374 s | 16.51 GiB |

Both runs passed cancellation, same-engine reuse, reload, two editing refusals,
and all five input-load refusals, and exited normally. Each Metal PNG showed a
tabby holding a legible `nucleus.cpp` sign. Each CPU PNG showed an orange tabby
holding a blank sign at the reduced step count. Linux, Windows, Vulkan, CUDA,
Q8_0, FP8 safetensors, tiny autoencoders and direct-C pixel parity remain
unqualified for this recipe.

### Android memory-check calibration

The memory check's Android allowance comes from Firebase Test Lab runs of the
chat app's settings comparison. An app that kept touching all of its memory
was killed only after allocating 0.9 to 3.6 GiB more than `MemAvailable`:

| Phone (RAM) | `MemTotal` | `MemAvailable` at idle | Allocated when killed | Half of `MemTotal` less the app |
| --- | --- | --- | --- | --- |
| Moto G Play 2024 (4 GB) | 3.57 GiB | 1.38 GiB | 2.31 GiB | 1.45 GiB |
| Galaxy A53 (6 GB) | 5.26 GiB | 1.81 GiB | 2.81 GiB | 2.31 GiB |
| Pixel 6a (6 GB) | 5.45 GiB | 1.87 GiB | 3.63 GiB | 2.37 GiB |
| Galaxy S24 (8 GB) | 6.95 GiB | 2.38 GiB | 3.88 GiB | 3.10 GiB |
| Pixel 8a (8 GB) | 7.38 GiB | 2.56 GiB | 4.81 GiB | 3.29 GiB |
| Pixel 9 Pro (16 GB) | 15.19 GiB | 9.13 GiB | 12.75 GiB | 7.18 GiB |

With the check off, no SD-Turbo variant was killed on these phones, but the
Galaxy A53 swapped most of the app out: a one-step image took 65 s with TAESD
and 282 s with the full VAE, against 18 s and 67 s on the Pixel 6a. The
Android memory figure varied by up to a gigabyte between idle readings.

The GPU memory rules are tested on reported figures. The call that reads them
is checked on macOS Metal, where its total equals the working set. On an
NVIDIA L4 under Vulkan, one GPU each on Linux and Windows, the figures, the
device facts and the device selection were checked. The warning, the refusal
and the two-GPU paths have not been checked on a physical GPU yet
([#1024](https://github.com/leehack/llamadart/issues/1024)).

### Attention and VAE measurements

The phone figures in the user guide's attention and VAE table are Firebase
Test Lab runs of the chat app's settings comparison. Peak memory is the
`phys_footprint` interval peak on the iPhone and a 20 ms sampled `VmRSS` peak
on Android, where Test Lab refused the `VmHWM` reset on all three phones. The
Galaxy A53's memory check refused SD-Turbo (about 2.9 GiB needed, 2.5 GiB
available), so it has no SD-Turbo figures, and its SDXS figures come from a run
that does not verify because of that refusal: they are an observation, not
verified evidence. The iPhone full-VAE arm was not measured in those runs because the
`v0.3.0-3` decode trips the GPU watchdog; the `v0.3.0-4` graph split is
qualified separately below
([#1047](https://github.com/leehack/llamadart/issues/1047)).

### iOS full-VAE graph split

The `v0.3.0-4` XCFramework splits Metal graphs through upstream's eval callback
at 2^26 elements. On 2026-11-13, DDP ran these exact bytes on an iPhone 16 Pro
(iOS 18.3) and an iPhone 17 Pro. Every split arm passed 3 of 3 decodes, the
unsplit control failed its third decode with the GPU command-buffer error (the
watchdog), and a 30-decode soak passed 30 of 30 with one image hash and a flat
footprint. The iPhone 17 Pro (iOS 26.5) showed the dispose retention that
runtime `v0.3.0-5` improved. Before the fix, the second dispose could leave
about 2 GB resident and trigger a memory-check refusal on a later load. Four
load/dispose cycles completed on both phones, with residual memory above
baseline on the iPhone 16 Pro. The `v0.3.0-6`
Apple scratch-buffer fix passed four full-VAE load/dispose cycles and eight
decodes per device at `6b191b28` on iOS 18.3.2 and 26.5.1. Small nonzero
residuals remain; this single session is not proof of zero leaks
([#2004](https://github.com/leehack/llamadart/issues/2004)). The dated record is in
[cross-platform validation](https://github.com/leehack/llamadart/blob/main/doc/cross_platform_validation.md#ios-full-vae-graph-split-1047-2026-11-13).

### Full-checkpoint container checks

With `stable-diffusion-native v0.3.0-1` (`be48649` plus the owner
pickle-reader repair), complete byte-equivalent SD-Turbo F16 checkpoints pass
through `ImageGenerationEngine` on macOS arm64 CPU:

| Complete checkpoint | Role selection | Result |
| --- | --- | --- |
| F16 GGUF | Automatic and explicit checkpoint | Exact native-reference RGB |
| Safetensors, same 1,323 tensors | Automatic and explicit checkpoint | Exact native-reference RGB |
| Tensor-only PyTorch legacy `.pth` | Explicit checkpoint | Exact native-reference RGB, including the >2-GiB input |
| PyTorch ZIP `.pt` and nested `state_dict` ZIP `.ckpt` | Explicit checkpoint | Exact native-reference RGB |

These checks use the [pinned SD-Turbo F16 source](https://huggingface.co/Green-Sky/SD-Turbo-GGUF/blob/19a31586d02d64a73b4419bc193b3ecfaf38e1f0/sd_turbo-f16.gguf)
and its embedded full VAE. Local Safetensors and PyTorch 2.11/protocol-2
variants preserve every tensor byte. All seven public loads generate the same
128-square, one-step Euler/discrete image at seed 42, CFG 1 and four CPU
threads, matching separate guarded direct-C controls. This is container and
transport evidence, not an image-quality or speed benchmark.

Other architectures, dtypes, producer layouts, arbitrary serialized objects,
accelerators, Windows/Linux and mobile full-checkpoint paths are unqualified
by this check. No model weights ship with the tests. The
[basic example's container checks](https://github.com/leehack/llamadart/tree/main/example/basic_app#8-image-generation-example-experimental)
and maintained `image-container-formats` scenario repeat the selected controls
from local files and independent native references.

Earlier `v0.2.0-4` checks rejected the 2.6-GB legacy file and timed out on full
ZIP inputs. The current legacy result verifies the published reader repair;
ZIP's earlier timeout cause remains unresolved
([stable-diffusion-native#24](https://github.com/leehack/stable-diffusion-native/issues/24)).
Passing the selected ZIP inputs is a later non-reproduction, not proof of a
causal ZIP fix.

### Owner-repository trackers

- Newer upstream and FP8 CPU qualification:
  [stable-diffusion-native#20](https://github.com/leehack/stable-diffusion-native/issues/20).
- Process abort in `new_sd_ctx` when the GPU budget is below the weights:
  [stable-diffusion-native#34](https://github.com/leehack/stable-diffusion-native/issues/34).
- Android GPU backends (ggml Vulkan and OpenCL crashed or ran slower on the
  phones tried):
  [stable-diffusion-native#2](https://github.com/leehack/stable-diffusion-native/issues/2).

## Chat templates

Flint's `\x` escape repair does not qualify the architecture for the pinned
native runtime; see
[llamadart-native#112](https://github.com/leehack/llamadart-native/issues/112).

## LFM2.5 DSpark

On macOS 27.2.1 arm64 (Apple M4 Max, 64 GiB), the default
`llamadart-native@v1.1.1-5` archive ran LFM2.5 1.2B Instruct target-only on
CPU and Metal. DSpark failed during target rollback on both backends
([#344](https://github.com/leehack/llamadart/issues/344)). The archive
SHA-256 was
`27d72199eecbf336a65c4e2270f1103f2dddcae60c446e12bb06678e76ac77b3`.
It embeds llama.cpp `1579b02545274244eb159d204218d8dfab37baf0`. The Dart
checkout was `54536978e60c77911117f8742768fb791ad0f6a0` (Dart 3.13.1).

| Model revision | GGUF | Bytes | Verified SHA-256 |
| --- | --- | ---: | --- |
| [LiquidAI/LFM2.5-1.2B-Instruct-GGUF at `6767265`](https://huggingface.co/LiquidAI/LFM2.5-1.2B-Instruct-GGUF/tree/6767265158422fb8a19c62ceb45f16f05363615b) | `LFM2.5-1.2B-Instruct-Q4_K_M.gguf` | 730895168 | `b1b3de114215d9507409a662a501a631095a479a419584e8a2ded6304b19b4f5` |
| [LiquidAI/LFM2.5-1.2B-Instruct-DSpark-GGUF at `9235d67`](https://huggingface.co/LiquidAI/LFM2.5-1.2B-Instruct-DSpark-GGUF/tree/9235d674d3bbda8a775ca42a4275d11a8c0ab008) | `LFM2.5-1.2B-Instruct-DSpark-Q8_0.gguf` (5 layers) | 316669472 | `9f2fd36f4ea26e66b2732cefead2586d90220d829d70e63de8030e3878d49ef5` |

Run with an isolated `TMPDIR` and `TARGET` and `DRAFT` pointing to the files
above. Use `BACKEND=cpu LAYERS=0` or `BACKEND=metal LAYERS=99`. First run
with `CASES=baseline`, then with `CASES=baseline,draft-dspark`.

```sh
dart run tool/testing/llama_cpp_speculative_benchmark.dart \
  --model "$TARGET" --draft-model "$DRAFT" --cases "$CASES" \
  --backend "$BACKEND" --gpu-layers "$LAYERS" --context-size 2048 \
  --threads 2 --threads-batch 2 --flash-attention enabled \
  --max-tokens 128 --draft-token-max 2,9 --repeat-penalty 1 \
  --warmups 1 --runs 3
```

The target-only runs used the benchmark's default essay prompt through the
GGUF chat template, temperature 0, seed 7, top-k 40, top-p 0.95 and min-p
0.05. Each run used a fresh context. Latencies and throughput are medians
of three warmed runs. First output measures the first nonempty stream chunk
with the runner's default batching.

| Backend | Output hash (3/3) | First output | Total | Wall tok/s | Target-only process peak RSS |
| --- | --- | ---: | ---: | ---: | ---: |
| CPU | `430c6fe0` | 259 ms | 1538 ms | 83.2 | 2.13 GiB |
| Metal | `2147d7ad` | 17 ms | 347 ms | 367.9 | 1.46 GiB |

The mixed run requests nine rollback snapshots. `LlamaUnsupportedException`
rejects that reservation at context creation on both backends. A separate
`LlamaEngine.generate` probe used the default zero reservation and compared
target-only and DSpark with the same ChatML-wrapped user message, “Write a
continuous technical essay of at least 400 words about why fast local
inference matters for private, offline, user-facing applications.” The probe
used the benchmark's context, threads, backends, token limit, temperature,
seed, top-k and repeat penalty, with top-p 0.9, min-p 0 and one-token stream
batching for both cases. At depths 1, 2 and 9, the first batch proposed
1, 2 and 9 tokens respectively and accepted zero. Each stream emitted one
text chunk before `LlamaUnsupportedException` reported that target rollback
failed. These failed requests provide no completed-output parity,
acceptance rate or throughput measurement.

In those public API probe processes, initial target load and first plain
request took 893 ms and 1558 ms on CPU, and 158 ms and 391 ms on Metal.
Process peak RSS across both success and failure cases was 4.23 GiB on CPU
and 2.63 GiB on Metal. This includes the incompatible-draft control and
cannot isolate the draft's memory cost.

A missing draft path raised `LlamaModelException`. Using the target file as
the draft raised `LlamaInferenceException` with a draft architecture error.
On both backends the same engine reproduced its plain output after each
failure, after cancelling a DSpark task on its first text chunk, and after
unloading and reloading the model. The recovery requests used the default
`reusePromptPrefix: true`. Cancellation after an accepted draft and memory
behavior across successful DSpark turns remain unverified.
