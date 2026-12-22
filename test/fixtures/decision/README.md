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
