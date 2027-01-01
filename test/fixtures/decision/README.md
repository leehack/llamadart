# Laya decision-model reference

[`laya_0_3_5_reference.json`](../../../packages/llamadart_validation/assets/decision/laya_0_3_5_reference.json)
is the parity fixture for the decision core in `lib/src/core/decision/`, the
decision E2E test and the validation harness's decision cases, which bundle it
as a Flutter asset. Each of its 24 rows holds a state and one question,
the exact sequence token ids and option marker positions, the raw marker and
act-head logits, and the answer the reference returned. `pieces` maps every
tokenizer input text to its token ids, so sequence assembly is tested without a
model or tokenizer. `temperature` and `temperatureByOptions` are the values
Laya applied, already clamped.

Provenance: Python package `laya` 0.3.5 running the official checkpoint
[`convaiinnovations/laya`](https://huggingface.co/convaiinnovations/laya) at
revision `1c5edc17a7acd8701df6fc341c0d179f1c62c982`, FP32 on CPU (Python 3.12,
torch 2.14.0, transformers 5.17.0, numpy 2.5.3, tokenizers 0.23.2). Token ids
come from the checkpoint's Hugging Face tokenizer (`tokenizer/`), not from
llama.cpp. Answers are Laya's JSON, rounded to 4 decimals.

To regenerate with Python 3.12, install the pinned packages, download the
checkpoint, then run the two scripts:

```sh
pip install laya==0.3.5 torch==2.14.0 transformers==5.17.0 numpy==2.5.3 \
  tokenizers==0.23.2 huggingface_hub==1.32.0
hf download convaiinnovations/laya \
  --revision 1c5edc17a7acd8701df6fc341c0d179f1c62c982 --local-dir checkpoint \
  --include rl_agent_config.json --include model.safetensors \
  --include 'tokenizer/*' --include 'encoder/*'
python laya_ref_dump.py rows.json checkpoint
python gen_decision_fixture.py rows.json checkpoint/tokenizer \
  ../../../packages/llamadart_validation/assets/decision/laya_0_3_5_reference.json
```

A regenerated file needs its new SHA256 in the harness's `decision` fixture
(`packages/llamadart_validation/lib/src/decision_catalog.dart`).

The Laya checkpoint and the `laya` package are by Convai Innovations, licensed
under Apache-2.0. The fixture contains their outputs, not model weights.

## LFM3 d1 decision GGUF reference

`lfm3_d1_llama_cpp_7b923e60_reference.json` records 21 single-question
requests per model and backend, with full responses from unmodified
llama.cpp `7b923e60`. Each model entry includes the source revision, GGUF
filename and SHA-256. CPU uses no offload and disables flash attention,
matching the native Dart CPU context. Metal uses `MTL0`. Both use two CPU
threads, a 4096-token context, and batch and micro-batch limits of 4096.

`cross_backend_near_ties` lists cases where upstream selects different
answers, or a choice's top-two probability gap or a score's distance to the
median threshold is at most 0.01. On `e968f657`, the ten-level score is 3 on
CPU and 4 on Metal. The service-outage score selects level 3 on both backends
for both production GGUFs, with over 0.40 cumulative-mass margin. Dart's
selected answers, scores and usage must match its own backend reference.
Probabilities are compared at `1e-5`.

To regenerate, build `llama-server` at the recorded commit using the fixture's
`cmake_flags`, and place the three files at `<8-char revision>.gguf` under the
model directory. Run:

```sh
python3 test/fixtures/decision/lfm3_d1_ref_dump.py \
  /path/to/llama-server /path/to/models \
  test/fixtures/decision/lfm3_d1_llama_cpp_7b923e60_reference.json
```

`lfm3_d1_systemone.jinja` is the identical `tokenizer.chat_template.systemone`
metadata from all three tested checkpoints. Its SHA-256 is
`ee5fc62461a9bbbcb8389c57f4cd2cd694ccb0dec19521576bd1419049490d8b`.
The model-free prompt tests use these bytes. The runtime checks this digest
because the JSON formatting and choice-description fallback depend on this
template.

The local-only differential test compares exact token counts and the same
answer fields and tolerance on 256 seeded requests with nested JSON keys and
values, Unicode, control-token spellings and finite numbers. Capture and run
it from the repository root using the tiny GGUF on CPU:

```sh
python3 test/fixtures/decision/lfm3_d1_ref_dump.py \
  /path/to/llama-server /path/to/models /tmp/d1-differential.json --differential
TMPDIR="$(mktemp -d)" LLAMADART_D1_BACKEND=cpu \
  LLAMADART_D1_MODEL_PATH=/path/to/models/2d87a92a.gguf \
  LLAMADART_D1_DIFFERENTIAL_REFERENCE=/tmp/d1-differential.json \
  dart test -p vm --run-skipped test/e2e/backends/lfm3_d1_decision_e2e_test.dart \
    --plain-name 'matches 256 seeded JSON requests from llama-server'
```

## vLLM d3 and pplx-decider decision GGUF reference

`letter_code_decision_llama_cpp_7b923e60_reference.json` captures
`/v1/systemone` requests and responses from llama.cpp
`7b923e60af99239b876f33c192b736623ab573cf`. Each of the four GGUFs has a
CPU and a Metal reference. The fixture records the model source, revision,
full file name, SHA-256, backend flags and label token IDs. The scenarios
cover the production vLLM d3 Edge and pplx-decider Flash v1.3 weights, with
tiny models for additional vocabulary and causal pplx-decider v1 coverage.

The macOS arm64 CPU reference applies the
[llamadart-native v1.2.0-7 ARM64 patches](https://github.com/leehack/llamadart-native/tree/v1.2.0-7/patches/llama.cpp)
`0005`, `0006`, `0008` and `0009` for FP16 accumulation. Compared with
that reference, unmodified upstream CPU differs by up to 0.03081 on
vLLM d3 Edge and 0.05121 on pplx-decider Flash v1.3 across scores,
probabilities and confidence. The original production Metal runs matched
unmodified upstream exactly. All eight public API comparisons matched the
backend-specific reference within `4.45e-16`. The suite allows `1e-5`
absolute error for floating-point comparisons and requires exact usage,
chosen labels and legends. The 104 accepted requests include instructions
with a Unicode object, an empty list and an explicit null. Four more cases
record an HTTP 400 for a null instruction on pplx-decider.

Rebuild one server from the unmodified commit for Metal and one at the
same commit with the four patches applied for CPU. Keep both Metal and
CPU backends in the builds. The script uses two threads, one slot, 4096
tokens for context, batch and micro-batch, and disables KV offload,
op offload and flash attention on CPU. Reproduce with Python 3.11 or later:

```sh
python3 test/fixtures/decision/letter_code_decision_ref_dump.py \
  --cpu-server /path/to/patched/llama-server \
  --metal-server /path/to/unmodified/llama-server \
  --models /path/to/verified-ggufs \
  --output /path/to/reference.json
```

The `.jinja` fixtures are unmodified GGUF
`tokenizer.chat_template.systemone` bytes under the Apache License 2.0.
The pinned model cards declare that license. The license and source notices
are provided in [letter_code_decision.LICENSE](letter_code_decision.LICENSE)
and [letter_code_decision.NOTICE](letter_code_decision.NOTICE).

| Template | Origin and pinned revision | Bytes | Template SHA-256 |
| --- | --- | --- | --- |
| `vllm_d3_systemone.jinja` | [ggml-org/vllm-d3-edge-GGUF at `e59a4bd7`](https://huggingface.co/ggml-org/vllm-d3-edge-GGUF/tree/e59a4bd76e00c243e08f01182f55fd1893142d95) | 1140 | `2645b3dbffb2075c0270fd9416e3d6e75a4eb31f292e4ee33dd1a080ecee856e` |
| `pplx_decider_v1_systemone.jinja` | [ggml-org-dev/tiny-pplx-decider-v1-27b-for-testing-GGUF at `cf35f15e`](https://huggingface.co/ggml-org-dev/tiny-pplx-decider-v1-27b-for-testing-GGUF/tree/cf35f15e75d05862129ed5320cb0c6fc1d61ca27) | 1096 | `a1832184638193381c6b6e3b9ad4fec861b2dc8a02430930e55e46b3f9031b04` |
| `pplx_decider_v13_systemone.jinja` | [fxoz/pplx-decider-flash-v1.3-GGUF at `6ff75cda`](https://huggingface.co/fxoz/pplx-decider-flash-v1.3-GGUF/tree/6ff75cda62a1cbbceda5d0a24b81dab874a28b85) | 1767 | `d16ff08704d4dc2bec2d93913857e4f90e5b265cb185de07db5d382cb9f597d2` |

## Clef joint decision GGUF reference

`joint_span_decision_llama_cpp_7b923e60_reference.json` captures the full
`/v1/systemone` responses from unmodified llama.cpp
`7b923e60af99239b876f33c192b736623ab573cf` built with Metal. Run
`joint_span_decision_ref_dump.py --metal-server <llama-server> --tiny <tiny.gguf> --flash <flash.gguf> --output <fixture.json>`
to regenerate. The script checks both model digests before running.

| Model | Source | Bytes |
| --- | --- | ---: |
| Tiny | `ggml-org-dev/tiny-clef-for-testing-GGUF@38bc353b306368e150959a0a2e6da8b027c93a21`, `tiny-clef-for-testing-Q4_0.gguf` | 733,088 |
| Clef-Flash | `ggml-org/Clef-Flash-GGUF@c3d925454595`, `Clef-Flash-Q4_K_M.gguf` | 6,732,781,824 |

Both sources are Apache-2.0. `clef_systemone.jinja` contains the tiny
fixture's exact 1,309-byte `tokenizer.chat_template.systemone` metadata.
The Dart tests separately check that nested JSON keys cannot inject
markers and that input control-token spellings stay literal.
