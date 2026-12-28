# Local Diffusers directories

`ImageGenerationModel.localDiffusersDirectory` loads SD 1.x, SD 2.x,
SDXS 512-DS and SDXL Base text-to-image models. The platform gate admits
macOS arm64 (CPU, Metal), Linux x64 and Windows x64 (CPU, Vulkan).
SD 1.x, SD 2.x and SDXS use the qualified stable-diffusion-native v0.5.0-2 runtime or later.
SDXL Base requires v0.5.0-3 or later. See the
[consumer guide](../website/docs/guides/image-generation-advanced.md#local-diffusers-directories)
for the public API. Keep the source directory immutable until disposal.
The loader checks file type, canonical location, header, and component
compatibility, and immediately before passing the directory to the runtime it
rechecks its layout and the size and timestamps of each required file. A small
window remains between this check and native load. Supply
trusted per-file SHA-256 digests to detect substitutions with the same layout.
On Windows, plain drive paths and UNC shares are accepted when Dart can resolve
their canonical names. A mapped or substituted drive can resolve to its
underlying location. Use standard paths without Win32 device or extended-length
prefixes. Keep the resolved root and its required file paths within 259 UTF-16
code units because the native loader uses ordinary Win32 paths. An SMB share
must permit the canonical name lookup along its path. Use a subdirectory
of the share for the model. NTFS junctions at the
root or a required component are refused like symbolic links.
Dart reports the creation time as `FileStat.changed` on Windows. A same-size
rewrite with a restored modification time can evade the metadata recheck.
Keep the source immutable and use trusted digests to verify its initial contents.

| Host | Backends | Real-model qualification |
| --- | --- | --- |
| macOS arm64 | CPU, Metal | See the measured cases below. |
| Linux x64 | CPU, Vulkan | All listed families on an NVIDIA L4 host, with exact Dart/direct-C RGB. |
| Windows x64 | CPU, Vulkan | All listed families on an NVIDIA L4 host, with exact Dart/direct-C RGB. |

Linux arm64, Windows arm64, macOS x64, Android, iOS and Web are refused
before filesystem inspection.

The preflight totals the active weight files and excludes the index and ignored
siblings. It accounts for F32 convolution weights loaded as F16 and for FP8
expansion using the same rules as individual files. For the pinned SD 2.x F16 exports, a harmless 49.61 MiB accounting difference comes from the native runtime allocating the unused, missing 24th OpenCLIP layer in F32 (48.05 MiB) and widening some norms and biases to F32.

The qualification scenarios compare the Dart estimate minus the native
component totals against the measured margin for each fixture, within 1 MiB.

| Fixture | Signed margin (MiB) |
| --- | ---: |
| SDXS 512-DS DreamShaper | +0.07 |
| SD 1.5 | +0.13 |
| SD-Turbo F16 | -49.61 |
| SD 2.1 F16 | -49.61 |
| Animagine XL 3.1 F16 | -7.50 |
| SDXL Base 1.0 F32 | +0.32 |


Dart checks the JSON index and the required scheduler config. The latter must
describe a supported prediction type and the native scaled-linear beta schedule
(1,000 training timesteps, endpoints 0.00085 and 0.012, no trained beta array
or zero-terminal-SNR rescaling). Missing fields take the Diffusers defaults
for the declared scheduler class. The scheduler reader accepts the Python
JSON tokens `NaN`, `Infinity`, and `-Infinity` as values. Training fields
still have to match the native schedule. The accepted scheduler class only
controls admission. The request supplies the sampler. The runtime ignores
component configs, tokenizer and safety checker files, including
`num_hidden_layers` in `text_encoder/config.json`. An export that relies on a
different layer count can produce different images in Diffusers. For example,
the runtime runs all 12 layers of an SD 1.x encoder configured for 11.
The CLIP token embedding table must have 49,408 rows. Textual-inversion
exports with added tokens fail native metadata validation and are refused
before native load.
Synthetic fixtures against v0.5.0-3 showed that a variant-only or
sharded VAE is silently skipped during metadata probing, a second encoder
changes family detection, and a 1024-wide SDXS-09 layout is reported as
SD 2.x Tiny UNet. The validator refuses layouts that would trigger those outcomes. A rank-five Safetensors
tensor passed the native header reader; rank six was refused. Layout checks
require contiguous tensor data, including the end of the payload, and allow
at most 256 directory entries per required component.

Directory UNets with `class_embedding.*` or `encoder_hid_proj.*` are refused
because the native directory route does not use those conditioning weights.

## Unsharded fp16 variants

Stable-diffusion-native v0.5.0-4 or later is required when a component
uses a `.fp16.safetensors` filename. Older runtimes report the minimum
release before inspecting weight headers or hashing any files.

Each component selects its canonical `.safetensors` file first. Only an
absent canonical directory entry enables the `.fp16.safetensors` fallback.
Broken canonical files, directories and symlinks, including dangling links,
are refused. NTFS junctions also prevent fallback. A variant can be mixed with canonical files from other
components. The validator allows a component's unused canonical shard index
beside its selected unsharded fp16 weights. It refuses a shard index beside
selected canonical weights, a root index or an fp16 shard index. The loader
never reads the unused shards.

Use the exact active relative filenames in the optional SHA-256 map.
Memory preflight uses those same files, and a canonical file appearing
after fp16 validation invalidates the selection. SD 1.x, SD 2.x and SDXS
directories with a second text encoder are refused on all runtime versions,
including when the directory contains only `text_encoder_2/model.fp16.safetensors`
for that component.

Run the qualification scenario with a trusted
JSON digest map for all active files and the extracted version-matched
native runtime. Use recipe `sd15`, `sdxs`, `sd2` (SD 2.1 v-prediction)
or `sdxl`. An isolated `TMPDIR` keeps the run separate from other tests.

```bash
dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers-fp16 \
  --model-path "$model" --dry-run
LLAMADART_DIFFUSERS_NATIVE_RUNTIME="$runtime" \
  LLAMADART_DIFFUSERS_FP16_MANIFEST="$manifest" \
  LLAMADART_DIFFUSERS_FP16_RECIPE="$recipe" \
  dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers-fp16 \
    --model-path "$model"
```

The scenario checks exact public Dart and direct-C RGB parity and the signed
weight margin on macOS arm64 CPU/Metal and Linux/Windows x64 CPU/Vulkan.
SD 2.1 also exercises the default flash attention mode on CPU and Metal.
The fp16 Vulkan comparison keeps flash attention explicitly off.
The default margins use the fixtures listed above (Animagine XL for `sdxl`).
For other pinned exports, set `LLAMADART_DIFFUSERS_FP16_EXPECTED_MARGIN_MIB`
to the independently measured signed margin. Use separate digest manifests
for every weight combination.

Set `LLAMADART_DIFFUSERS_FP16_CANONICAL` to a directory with identical
weights at canonical filenames to check exact Dart RGB parity against it.
The test derives its digest keys from the supplied manifest. For SD 2.1 CPU,
the canonical and direct-C oracles and the mixed-layout comparison each have
a 20-minute limit. The comparison requires both oracles from the same run.

## SD 2.x layout

SD 2.x uses the five-file layout and digest map. It requires a four-channel
UNet with four full residual stages and linear attention projections, a full
`AutoencoderKL`, and the 23-layer, 1,024-wide OpenCLIP ViT-H/14 export.
The encoder requires no text projection. The native conditioner stops
after layer 22 even if the export includes more layers.

Dart sends the scheduler's declared `epsilon` or `v_prediction` to the native
context as `prediction=eps` or `prediction=v` to avoid the runtime's heuristic.
An omitted prediction defaults to epsilon. A mislabeled export can pass
preflight and produce an incorrect image. SD 1.x, SDXS 512-DS and SDXL Base
continue to require epsilon.

Use the export's native size, such as 512×512 for SD-Turbo or 768×768 for
Stable Diffusion 2.1 768. The request selects inference sampling settings.

## Reproduce SD 2.x

Use the pinned revisions of [SD-Turbo](https://huggingface.co/stabilityai/sd-turbo/tree/b261bac6fd2cf515557d5d0707481eafa0485ec2)
and [Stable Diffusion 2.1](https://huggingface.co/sd2-community/stable-diffusion-2-1/tree/bb2154823665391b4fb29b0b9cf82a198964ee05).
Place the three F16 weights at the canonical filenames and use each revision's
index and scheduler config. The test contains the five digests for each model.
Set `LLAMADART_DIFFUSERS_NATIVE_RUNTIME` to the extracted published runtime,
`LLAMADART_DIFFUSERS_SD2_VPRED_DIR` to the Stable Diffusion 2.1 directory, and
`LLAMADART_DIFFUSERS_SD_TURBO_GGUF` to the F16/Q8_0 single-file control.
Use an isolated `TMPDIR` on macOS.

```bash
dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers-sd2 \
  --model-path "$sd_turbo" --dry-run
dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers-sd2 \
  --model-path "$sd_turbo"
```

On Vulkan the scenario also compares a four-step SD-Turbo image using the
app's default flash attention and direct VAE convolution settings with
direct C. With a single visible NVIDIA Vulkan GPU, add `--backend vulkan` and set
`LLAMADART_DIFFUSERS_VULKAN_DEVICE=NVIDIA` to require the NVIDIA device
and use flash attention in the direct-C default comparison. The scenario
also checks that explicitly disabling flash attention in direct C changes
the pixels at the same seed and that Dart with `flashAttention: false`
matches that comparison.
The new NVIDIA Vulkan default changes fixed-seed images. Pass
`flashAttention: false` to reproduce earlier output. Automatic
GPU selection on a mixed-vendor Vulkan host leaves it off unless the
caller explicitly passes `flashAttention: true`.
The scenario compares Dart RGB with direct C on CPU and the host
GPU backend and writes
image and numeric evidence under `build/image-local-diffusers-sd2`. The
Linux and Windows SD-Turbo CPU tests give the direct C directory oracle,
Dart RGB parity, and GGUF comparison separate 20-minute limits. The GGUF
comparison regenerates the Dart directory image and checks its RGB digest
against the parity case. The two-step SD 2.1 CPU case checks RGB parity.
The 20-step Metal case also checks image quality by visual inspection.

## SDXL Base layout

SDXL Base adds `text_encoder_2/model.safetensors` to the five required files
and the optional per-file digest map. It uses `StableDiffusionXLPipeline`,
a four-channel base UNet, a full `AutoencoderKL`, CLIP-L, and CLIP-G with a
projection. Both vocabularies have 49,408 entries.

The validator refuses the Refiner, Inpaint, Instruct-Pix2Pix, SSD-1B and
Segmind-Vega layouts. It also refuses incompatible scheduler settings and
UNet v-prediction or EDM markers. An exporter can mislabel prediction weights
as epsilon while omitting the marker. Use a trusted export with the correct
scheduler configuration.

Request 1024×1024 for the family's native resolution. The native loader
applies its SDXL convolution scaling to the embedded VAE to prevent FP16
overflow. Dart's explicit tiling request remains outside this recipe.
For F16 Animagine XL 3.1 the preflight is about 8.58 GiB with its working
memory allowance. The canonical F32 SDXL Base 1.0 files estimate about
15.69 GiB. Metal's working-set limit is typically smaller than host memory.
Runtime v0.5.0-1 or later can stream weights from disk on Metal with
`autoFit: true` and the VAE and text encoders left on Metal.

## Model and runtime provenance

- [SDXS 512-DS DreamShaper](https://huggingface.co/IDKiro/sdxs-512-dreamshaper/tree/76f720262bb051da75666b22c902a78c8e16c763), CreativeML OpenRAIL++-M. The three weight files and index total 1,765,077,631 bytes.
- [Stable Diffusion v1.5](https://huggingface.co/stable-diffusion-v1-5/stable-diffusion-v1-5/tree/451f4fe16113bff5a5d2269ed5ad43b0592e9a14), CreativeML OpenRAIL-M. Its three weight files and index total 4,265,077,231 bytes. The EMA-only single-file checkpoint is 4,265,146,304 bytes.
- [SDXS Q8_0 GGUF control](https://huggingface.co/concedo/sdxs-512-tinySDdistilled-GGUF/tree/3144d898d61492f8382ffcabec055733fc5b2a0e), CreativeML OpenRAIL++-M, 682,847,200 bytes. The qualification test pins all model SHA-256 digests.
- [Published macOS arm64 runtime used for the SD 1.5 and SDXS measurements below](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-2), upstream `da52b0f2ccd6310d0466acc3add1402bdde4d3ed`, archive SHA-256 `e331bd5ad89beeb27fdcb19aa3313120f06b835967bdc503854185de8df7f156`.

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
The SD 1.5 checkpoint stores `alphas_cumprod` and uses four-dimensional VAE
attention weights. The directory uses the computed schedule and two-dimensional
attention weights. The control matches both in the checkpoint header.
On Linux Vulkan, the unmodified checkpoint comparison measured MAE 0.900 and a maximum channel difference of 108.
The scenario checks exact Dart/direct-C RGB for each layout and exact
directory RGB against the layout-matched checkpoint on Metal and Vulkan.
SD 1.5 directory/checkpoint MAE must be at most 1 on each backend. The maximum
channel difference must be at most 25 on CPU and Metal. Vulkan records it.
The SD 1.5 CPU scenario gives its directory comparison, direct-C checkpoint
reference, and checkpoint comparison 55 minutes each. The checkpoint comparison
regenerates the directory image for the tolerance check. The combined receipt
requires both exact direct-C comparisons and the same directory RGB from both
comparisons.

The directory estimates were 2,788.58 MiB for SD 1.5 and 1,324.90 MiB for
SDXS. The runtime reported 2,788.45 MiB and 1,324.83 MiB, respectively. The
single-file SD 1.5 control estimated 2,784.65 MiB against 2,784.45 MiB in
the runtime log. These values count resident weights, with the engine's
working-memory allowance added separately.

In separate F16 directory controls, the resident-weight estimates were
1.17 MiB below the native measurement for SD 1.5 and 0.64 MiB below it for
SDXS.

## Reproduce SDXL Base

Use the canonical files from
[Animagine XL 3.1 revision 483f0c32](https://huggingface.co/cagliostrolab/animagine-xl-3.1/tree/483f0c322568ed13697ed01dd0be07204746d12b).
The scenario verifies all six SHA-256 digests and compares public Dart RGB
with direct C at 512×512 and two steps on CPU and at 1024×1024 and 20 steps on
the host GPU backend. On CPU, the direct-C oracle and Dart comparison each
have a 20-minute limit and must complete in the same run.
Set `LLAMADART_DIFFUSERS_SDXL_F32_DIR` to the
[pinned canonical SDXL Base 1.0 F32 files](https://huggingface.co/stabilityai/stable-diffusion-xl-base-1.0/tree/462165984030d82259a11f4367a4eed129e94a7b)
to also check F32 weight accounting in a one-step, 64×64 native run.
It writes evidence
under `build/image-local-diffusers-sdxl`.

Set `LLAMADART_DIFFUSERS_NATIVE_RUNTIME` to the extracted native runtime
root containing `lib` and `include`. To qualify a local pre-release library,
use the pinned VM package:test launcher with
a prepared native-assets map. Point `package:llamadart/stable_diffusion` to
the local binary, and set `LLAMADART_DIFFUSERS_LOCAL_RELEASE=v0.5.0-4` for
the test-only release probe. The direct-C reference links against the
runtime root.

```bash
dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers-sdxl \
  --model-path "$animagine" --dry-run
dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers-sdxl \
  --model-path "$animagine"
```

## Reproduce SD 1.5 and SDXS

Prepare the two pinned directories with their index, scheduler config and
canonical weights. Place the EMA checkpoint beside the SD 1.5 index. Use
`hf download --local-dir` to get regular files. Symlinked cache snapshots
are refused. Use the digest
map in `example/basic_app/test/local_diffusers_e2e_test.dart` to verify inputs.
Unpack the verified native archive into a scratch directory. On Linux and
Windows the scenario builds its direct-C references into the supplied references
directory. On macOS generate them with the commands below. Point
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
      "$prompt" "$references/diff1219-$case_name-native-$backend.rgb" \
      > "$references/diff1219-$case_name-native-$backend.log" 2>&1
  done
done
```

For GPU runs, the scenario copies the checkpoint, renames `alphas_cumprod` to
`alphas_ignored`, and reshapes eight VAE attention weights from
`[512,512,1,1]` to `[512,512]` in the header. It keeps the header length and
tensor data intact, then saves the direct-C RGB and log alongside the other
results. Set `LLAMADART_DIFFUSERS_PYTHON` if `python3` is unavailable on PATH.

```bash
export LLAMADART_DIFFUSERS_SDXS_GGUF="$gguf"
export LLAMADART_DIFFUSERS_REFERENCE_DIR="$references"
export LLAMADART_DIFFUSERS_NATIVE_RUNTIME="$runtime"
export LLAMADART_DIFFUSERS_VPRED_DIR="$easyfluff"
export TMPDIR="$(mktemp -d /private/tmp/diff1219-qualification.XXXXXX)"
dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers \
  --model-path "$models" --dry-run
dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers \
  --model-path "$models"
```

Set `easyfluff` to the local
[zatochu/EasyFluff revision 44fc3bd8](https://huggingface.co/zatochu/EasyFluff/tree/44fc3bd8c631119ea6f731e624009c62a7f1f99e)
fixture with the exact public index and scheduler config. In that private
directory, hardlink the regular UNet, VAE and text-encoder files from the
verified SD 1.5 directory at the same relative paths. The resolver uses
their headers to distinguish SD 1.5 from SD 2.x, then refuses EasyFluff's
v-prediction before native load. The `lambda_min_clipped: -Infinity`
inference setting is accepted.

The scenario writes RGB, PNG, load and generation timings, and comparison
receipts under `build/image-local-diffusers`. The receipts include the machine
load average. Use `--backend cpu`, `--backend metal` on macOS, or `--backend vulkan` on
Linux and Windows to run a single backend.
