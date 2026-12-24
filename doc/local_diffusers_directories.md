# Local Diffusers directories

`ImageGenerationModel.localDiffusersDirectory` loads SD 1.x and SDXS 512-DS
text-to-image models on macOS arm64 CPU and Metal with the qualified
`stable-diffusion-native v0.5.0-2` runtime. See the
[consumer guide](../website/docs/guides/image-generation-advanced.md#local-diffusers-directories)
for the public API. Keep the source directory immutable until disposal.
The loader checks file type, canonical location, header, and component
compatibility, and immediately before passing the directory to the runtime it
rechecks its layout and the size and timestamps of each required file. Supply
trusted per-file SHA-256 digests to detect substitutions with the same layout.
The preflight totals the three weight files and excludes the index and ignored
siblings. It applies the same FP8 expansion accounting as individual files.

The JSON index is checked by Dart. The native loader ignores the index
contents, scheduler, tokenizer, safety checker, and component config files.
Synthetic fixtures against the published binary showed that a variant-only or
sharded VAE is silently skipped during metadata probing, a second encoder
changes family detection to SDXL, and a 1024-wide SDXS-09 layout is reported as
SD 2.x Tiny UNet. This route refuses all three cases. A rank-five Safetensors
tensor passed the native header reader; rank six was refused. Layout checks
require contiguous tensor data, including the end of the payload, and allow
at most 256 directory entries per required component.

## Model and runtime provenance

- [SDXS 512-DS DreamShaper](https://huggingface.co/IDKiro/sdxs-512-dreamshaper/tree/76f720262bb051da75666b22c902a78c8e16c763), CreativeML OpenRAIL++-M. The three weight files and index total 1,765,077,631 bytes.
- [Stable Diffusion v1.5](https://huggingface.co/stable-diffusion-v1-5/stable-diffusion-v1-5/tree/451f4fe16113bff5a5d2269ed5ad43b0592e9a14), CreativeML OpenRAIL-M. Its three weight files and index total 4,265,077,231 bytes. The EMA-only single-file checkpoint is 4,265,146,304 bytes.
- [SDXS Q8_0 GGUF control](https://huggingface.co/concedo/sdxs-512-tinySDdistilled-GGUF/tree/3144d898d61492f8382ffcabec055733fc5b2a0e), CreativeML OpenRAIL++-M, 682,847,200 bytes. The qualification test pins all model SHA-256 digests.
- [Published macOS arm64 runtime](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-2), upstream `da52b0f2ccd6310d0466acc3add1402bdde4d3ed`, archive SHA-256 `e331bd5ad89beeb27fdcb19aa3313120f06b835967bdc503854185de8df7f156`.

## RGB comparison

Both paths use 512×512 RGB, seed 42, Euler, the discrete scheduler, two CPU
threads, flash attention and direct VAE convolution off, and the prompt
`A red fox in autumn leaves, natural light`. SDXS uses one step and CFG 1.
SD 1.5 uses eight steps and CFG 7.

The following comparisons use the published native binary. The public Dart
scenario requires exact RGB agreement with direct C for each device and each
input. Directory-versus-checkpoint values are measured separately in 8-bit
channel units.

| Model | Device | Directory RGB SHA-256 | Directory vs checkpoint MAE | Max absolute channel difference |
| --- | --- | --- | ---: | ---: |
| SDXS 512-DS | CPU | `cd6f2ffc38e9c1e5a5287a169d345a0399cea29c243a3ce46326ced0bdc1460b` | 6.90230 | 224 |
| SDXS 512-DS | Metal | `e7963eaa0b3e69f7e7b1b9e985106e847d7cdece8b4121bb81df141a5c6e99ed` | 5.80427 | 218 |
| SD 1.5 | CPU | `afad8d26281e7e4863f8bc25fbd197b78bf53ae1cc0477ea76b88eeb5ea48ce2` | 0.09671 | 20 |
| SD 1.5 | Metal | `dca332d14ee0c57e945f4e1efa71e675c1a60812c11543c6c1da73e1b72c7565` | 0.09935 | 11 |

The Q8_0 SDXS control produces the same recognizable fox composition with
local detail differences. SDXS directory CPU vs Metal MAE is 0.28860.
For SD 1.5, the EMA checkpoint carries a 1,000-element `alphas_cumprod`
tensor and the directory uses the runtime's computed schedule. Renaming only
that tensor in a Metal checkpoint control made all 786,432 channels match the
directory exactly. Explicitly supplying the same sigmas alone still gave
different RGB, consistent with the stored alphas also affecting the
sigma-to-timestep mapping. The scenario uses exact comparisons with each
direct-C output and checks the exact Metal schedule control.

## Reproduce

Prepare the two pinned directories with only the index and canonical weight
files, and place the EMA checkpoint beside the SD 1.5 index. Use the digest
map in `example/basic_app/test/local_diffusers_e2e_test.dart` to verify inputs.
Unpack the verified native archive into a scratch directory. Point
`runtime` to the extracted root, `references` to a writable scratch directory,
`models` to the two-model parent, and `gguf` to the SDXS Q8_0 control.

```bash
clang -I"$runtime/include" example/basic_app/test/fixtures/local_diffusers_reference.c \
  -L"$runtime/lib" -lstable-diffusion -Wl,-rpath,"$runtime/lib" \
  -o "$references/diff1219-reference"
prompt='A red fox in autumn leaves, natural light'
for backend in cpu gpu; do
  for case_name in sdxs sdxs-gguf sd15-dir sd15-file; do
    case "$case_name" in
      sdxs) input="$models/sdxs-512-dreamshaper"; steps=1; cfg=1 ;;
      sdxs-gguf) input="$gguf"; steps=1; cfg=1 ;;
      sd15-dir) input="$models/stable-diffusion-v1-5"; steps=8; cfg=7 ;;
      sd15-file) input="$models/stable-diffusion-v1-5/v1-5-pruned-emaonly.safetensors"; steps=8; cfg=7 ;;
    esac
    "$references/diff1219-reference" "$input" "$backend" "$steps" "$cfg" \
      "$prompt" "$references/diff1219-$case_name-native-$backend.rgb"
  done
done
```

Create a separate copy for the Metal schedule control. The equal-length
header edit changes the key and preserves every tensor byte.

```bash
cp -c "$models/stable-diffusion-v1-5/v1-5-pruned-emaonly.safetensors" \
  "$references/diff1219-emaonly-no-alphas.safetensors"
python3 - "$references/diff1219-emaonly-no-alphas.safetensors" <<'PY'
import struct
import sys

with open(sys.argv[1], "r+b") as checkpoint:
    header_size = struct.unpack("<Q", checkpoint.read(8))[0]
    header = checkpoint.read(header_size)
    source = b'"alphas_cumprod":'
    target = b'"alphas_ignored":'
    assert header.count(source) == 1 and target not in header
    assert len(source) == len(target)
    checkpoint.seek(8 + header.index(source))
    checkpoint.write(target)
PY
"$references/diff1219-reference" "$references/diff1219-emaonly-no-alphas.safetensors" \
  gpu 8 7 "$prompt" "$references/diff1219-sd15-no-alphas-native-gpu.rgb"

export LLAMADART_DIFFUSERS_SDXS_GGUF="$gguf"
export LLAMADART_DIFFUSERS_REFERENCE_DIR="$references"
export TMPDIR="$(mktemp -d /private/tmp/diff1219-qualification.XXXXXX)"
dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers \
  --model-path "$models" --dry-run
dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers \
  --model-path "$models"
```

The scenario writes RGB, PNG, load and generation timings, and comparison
receipts under `build/image-local-diffusers`. The receipts include the machine
load average. Use `--backend cpu` or `--backend metal` to run a single backend.
