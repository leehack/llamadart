# Bounded ControlNet qualification

`ControlNetImageGenerationRequest` adds a copied, decoded RGB control map and
a strength to text-to-image generation with a ControlNet loaded as an
`ImageModelRole.controlNet` component. The two recipes use an SD 1.x
checkpoint and original-layout SD 1.x ControlNet on macOS CPU, or an SDXL
Base checkpoint and six-type SDXL ControlNet Union on macOS arm64.

## SD 1.x recipe

The SD 1.x recipe requires `flashAttention: false`,
`vaeDirectConvolution: false`, a checkpoint with an embedded full VAE, and
one original-layout (lllyasviel) ControlNet. The real-model measurement below
used macOS arm64 CPU and stable-diffusion-native `v0.3.0-1` on 2026-10-27.

## Admission and runtime path

Requalified on stable-diffusion-native `v0.3.0-1` (2026-10-27): every result below is byte-identical to the `v0.3.0` measurement ([#922](https://github.com/leehack/llamadart/issues/922)).

- Load: the header classifier gives a ControlNet file
  `ImageModelRole.controlNet`. Admission needs header proof of a four-channel
  SD 1.x checkpoint with `first_stage_model.decoder.conv_in.weight`, a 768-wide
  cross-attention key at
  `input_blocks.1.1.transformer_blocks.0.attn2.to_k.weight` in both files, and
  a ControlNet with `input_hint_block.0.weight` (three input channels),
  `zero_convs.0.0.weight` and `middle_block_out.0.weight`, with or without the
  `control_model.` prefix, in Safetensors or GGUF. At the pinned revision
  `src/name_conversion.cpp` strips `control_model.` and converts Diffusers
  ControlNet names only for SDXL, so SD 1.x Diffusers ControlNets are refused.
  An explicit role on a file whose header cannot be read (such as `.pth`) has
  no proof and is refused.
- Native load uses `sd_dart_ctx_create_v2`. The engine refuses and frees the
  context unless `sd_dart_ctx_has_control_net_v2` reports a loaded ControlNet
  and the model reports the SD 1.x family.
- Generation sets the `control_image` tensor and `control_strength` on fresh
  options. v0.5.0 fails a generation whose ControlNet pass cannot return
  residuals. The worker uses the failure status and runtime error to surface
  a ControlNet `LlamaInferenceException`.
- Callers supply the finished RGB control map at the output size. Native
  v0.5.0 fits the input canvas to the output size before conditioning.

## Pipeline evidence on the pinned runtime (synthetic ControlNet)

Direct C against `stable-diffusion-native-runtime-macos-arm64-v0.3.0-1.tar.gz`
(SHA-256 `79c3517b363e6509df17af4d20056ed6e47bbbd134681fb9321520702534cb40`,
upstream `be486498eadc29dc3cd234d944c2180ed42b1415`), macOS arm64 CPU,
`sd_turbo-f16-q8_0.gguf` (SD 2.x), 256 square, Euler/discrete, 2 steps, CFG 1,
seed 42. The ControlNet was synthetic: SD-Turbo's F16 UNet encoder copied
under `control_model.` (ControlNet's training initialization), a random hint
block, and zero convolutions either zero or small deterministic noise.

| Check | Result |
| --- | --- |
| Control image with no ControlNet loaded | Success, byte-identical to no control, no error: upstream ignores it, so Dart refuses this request |
| ControlNet load through `sd_dart_new_sd_ctx`; `sd_ctx_has_control_net` | Loaded; 1 (0 without a ControlNet) |
| Zero-convolution ControlNet, strength 1 | Byte-identical to no control |
| Active ControlNet: strength 1 vs no control | MAE 38.61 |
| Strength 0 vs no control | Byte-identical |
| House vs cross control map at strength 1 | MAE 14.61 |
| Strength 2 vs 1 | MAE 43.52 |
| Ordinary request after control requests | Byte-identical to the first ordinary request |

The SD 2.x pair proves the native wiring and strength semantics only; Dart
refuses SD 2.x ControlNet loads.

## Reproduce the SD 1.x qualification

Prepare the clean checkout with the pinned SDK. Supply local weights: an
SD 1.x checkpoint with its full VAE (for example SD 1.5 `v1-5-pruned-emaonly`)
and an original-layout SD 1.x ControlNet Safetensors or GGUF (for example a
`control_v11p_sd15_canny` conversion). Extract the checksum-verified pinned
runtime bundle into `$bundle`, then:

```bash
mkdir -p build/image-controlnet-native-reference
clang++ -std=c++17 \
  example/basic_app/test/fixtures/image_controlnet_native_reference.cpp \
  -I"$bundle/include" -L"$bundle/lib" -lstable-diffusion \
  -Wl,-rpath,"$bundle/lib" \
  -o build/image-controlnet-native-reference/reference
build/image-controlnet-native-reference/reference "$sd15" "$controlnet" \
  "$PWD/build/image-controlnet-native-reference/control"
dart run tool/testing/run_local_e2e.dart --list
LLAMADART_SD15_CONTROLNET="$controlnet" dart run tool/testing/run_local_e2e.dart \
  --scenario image-controlnet --model-path "$sd15" --dry-run
LLAMADART_SD15_CONTROLNET="$controlnet" \
  LLAMADART_CONTROLNET_NATIVE_REFERENCES="$PWD/build/image-controlnet-native-reference" \
  TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-controlnet --model-path "$sd15"
```

Both fixtures draw the same synthetic edge maps (a house outline and a
diagonal cross, white three-pixel lines on black), the same prompt, 256
square, CPU 4 threads, Euler/discrete 8 steps, CFG 7, seed 42. Modes are
ordinary text, house at 1, house at 0, cross at 1, house at 2, ordinary text
reset. Record the checkpoint, ControlNet and runtime SHA-256 with the result.

Measured inputs (pinned runtime `stable-diffusion-native-runtime-macos-arm64-v0.3.0-1.tar.gz`,
SHA-256 `79c3517b363e6509df17af4d20056ed6e47bbbd134681fb9321520702534cb40`):

| File | Source (Hugging Face revision) | SHA-256 |
| --- | --- | --- |
| `v1-5-pruned-emaonly.safetensors` (4.0 GB) | `stable-diffusion-v1-5/stable-diffusion-v1-5` @ `451f4fe16113bff5a5d2269ed5ad43b0592e9a14` | `6ce0161689b3853acaa03779ec93eafe75a02f4ced659bee03f50797806fa2fa` |
| `control_v11p_sd15_canny_fp16.safetensors` (689 MB, fp16, `control_model.` prefix) | `comfyanonymous/ControlNet-v1-1_fp16_safetensors` @ `ab830a51c5c573a5b85bfdbaa3ae0ab7e1baf5f7` | `8932b66e15aae835b3490dbf989f56c253104cee08a88bf21283762f557c9f10` |

Fixed acceptance gates, recorded before any SD 1.x output was observed:

| Check | Required |
| --- | --- |
| Public Dart vs independent C | Exact RGB, all six modes |
| Ordinary request after ControlNet requests | Exact first ordinary RGB |
| Strength 0 vs ordinary | Exact RGB |
| Strength 1 vs 0 | MAE > 1 |
| House vs cross map at strength 1 | MAE > 1 |
| Output edge contrast on house-map pixels | House-controlled > cross-controlled |
| Mid-sampling cancellation | Cancelled completion; exact ordinary and control reuse after it |
| Dispose/reload | Capability cleared then restored; exact cross-map RGB |

Measured result (macOS arm64 CPU, `image-controlnet` scenario, all gates
passed; the direct-C reference also reported `FAMILY=SD 1.x CONTROLNET=1`):

| Check | Measured |
| --- | --- |
| Public Dart vs independent C, six modes | Exact RGB |
| Ordinary request after ControlNet requests | Exact first ordinary RGB |
| Strength 0 vs ordinary | Exact RGB |
| Strength 1 vs 0 | MAE 80.10 |
| House vs cross map at strength 1 | MAE 78.63 |
| Edge contrast on house-map pixels | House-controlled 34.10 > cross-controlled 1.92 |
| Mid-sampling cancellation, then ordinary and control reuse | Cancelled; exact reuse |
| Dispose/reload | Capability cleared then restored; exact cross-map RGB |
| Strength 2 vs 1 (informational) | MAE 67.82 |

Wall time was about 6 minutes for the Dart scenario and 3.6 minutes for the C
reference.

SD 1.x GPU, mobile and Web runs and Diffusers-layout SD 1.x ControlNets
are outside this recipe.

## SDXL ControlNet Union

Load a single-file SDXL Base checkpoint with its embedded full VAE and one
six-type Union. Dart checks the SDXL Base layout, RGB hint input, 2,048-wide
text context and Union embeddings and fusion layer. The native context must
report `SDXL` and a loaded ControlNet. The recipe uses the pinned
stable-diffusion-native `v0.5.0-5` on macOS arm64. Safetensors and
GGUF headers can identify the original or Diffusers tensor layouts. A Base
GGUF exported with `sd-cli --convert-name` can identify CLIP-L and CLIP-G
through their canonical 768- and 1,280-wide token tables. The real-model
measurement below uses Diffusers-layout Union Safetensors and the default
kernel and placement options on both backends. Explicit `flashAttention`
or `vaeDirectConvolution` overrides, `textEncoderOnCpu`, `vaeOnCpu`, and
`autoFit: false` remain unmeasured.

The caller supplies a preprocessed RGB control map and sets
`ImageControlNetCondition.type` to one of the engine's
`supportedControlNetTypes`: `openpose`, `depth`, `scribble`, `canny`,
`normal` or `segment`. Dart writes `control_type` only for a control request
with a selector. The native runtime uses it in both Union embeddings. A
missing type fails before sampling even at zero strength. An ordinary SD 1.x
ControlNet also refuses a supplied type because the native runtime ignores it.

Eight-type ProMax, ordinary SDXL ControlNets, SDXL variants, installed
Diffusers directories, `.pth` files, macOS Intel, Linux, Windows, mobile and
Web are outside the Union recipe. Built-in preprocessors, multiple ControlNets
and hot-swap are outside both recipes. Keep the weights fixed while an
engine is loaded. Dispose before replacing weights, then load a new engine.

### Fixed inputs and acceptance gates

| Input | Revision and license | SHA-256 |
| --- | --- | --- |
| [Animagine XL 3.1](https://huggingface.co/cagliostrolab/animagine-xl-3.1/tree/483f0c322568ed13697ed01dd0be07204746d12b), `animagine-xl-3.1.safetensors`, 6,938,325,776 bytes | `483f0c322568ed13697ed01dd0be07204746d12b`, Fair AI Public License 1.0-SD | `e3c47aedb06418c6c331443cd89f2b3b3b34b7ed2102a3d4c4408a8d35aad6b0` |
| [xinsir SDXL ControlNet Union](https://huggingface.co/xinsir/controlnet-union-sdxl-1.0/tree/801a4a3fa3d4c936f4feea95b98607bc6726f80c), `diffusion_pytorch_model.safetensors`, 2,512,030,408 bytes | `801a4a3fa3d4c936f4feea95b98607bc6726f80c`, Apache-2.0 | `a9e13fd61f3193887791c8a0dd07a07202174dc47d5ddaea94ea1344f07c7467` |
| [macOS arm64 v0.5.0-4 archive](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-4) | owner `7f086b6c40699969bc8cd1e6d90c97962ab65ef1`, upstream `da52b0f2ccd6310d0466acc3add1402bdde4d3ed` | `426505aec1d7d1d1800004ede56a26e0a265ebad5462a962c422e41c9c4e8e83` |
| [macOS arm64 v0.5.0-5 archive](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-5) | owner `9b5490b6a18555e8f07e10c616ccbb30b886b26a`, upstream `da52b0f2ccd6310d0466acc3add1402bdde4d3ed` | `baf86b7507f2a364a9b6232c96bbc375b9340f9fe7bd4381a1759313d1947053` |

Metal uses 1024×1024 at 15 steps. CPU uses 512×512 at 4 steps and eight
threads. Both use Euler/discrete, CFG 6 and seed 42, a deterministic house and
diagonal cross, and the same prompt across requests. Canny is the positive
mode. OpenPose on the same Canny pixels is a selector control.

| Check | Required |
| --- | --- |
| Ordinary, house Canny, and OpenPose vs independent `sd-cli` | Exact RGB on CPU. MAE ≤ 1 and max channel delta ≤ 2 on Metal |
| Ordinary output | More than 64 distinct channel values |
| Canny vs ordinary, house vs cross, and Canny vs OpenPose | MAE > 1 in each comparison, with higher contrast on house edges for the house-controlled output |
| Strength 0 and ordinary reset | Exact ordinary RGB |
| Omitted Union type | Typed refusal at strength 0 and 1 before task creation |
| Cancel after a sampling step | Cancelled, then exact ordinary and Canny RGB on reuse |
| Dispose and reload | Capability cleared and restored, exact cross RGB |
| Metal exit | C `exit(0)` at idle and during Canny sampling returns code 0 without a Metal residency abort |

### Reproduce the SDXL qualification

Build `sd-cli` from the owner's `v0.5.0-5` tag as in
[the upscaling recipe](image_upscaling.md#reproduce). Prepare the Dart
workspace with the pinned SDK. Stage the published runtime through the
example's normal Dart native-assets hook without loading models:

```bash
(
  cd example/basic_app
  env -u LLAMADART_CONTROLNET_UNION_CLI TMPDIR="$(mktemp -d)" \
    dart test --configuration test/image_generation_smoke.yaml -t local-only \
    test/image_controlnet_union_e2e_test.dart
)
```

Copy the built `sd-cli` and
`example/basic_app/.dart_tool/lib/libstable-diffusion.dylib` into the same
directory. Dart updates the Mach-O install name and signature when staging the
checksum-verified runtime. The test compares the bytes mapped by Dart with
the adjacent CLI library and checks the CLI's loader trace.

```bash
export LLAMADART_CONTROLNET_UNION_CLI="$reference/sd-cli"
export LLAMADART_SDXL_CONTROLNET_UNION="$union"
dart run tool/testing/run_local_e2e.dart --list
dart run tool/testing/run_local_e2e.dart --scenario image-controlnet-sdxl-union \
  --model-path "$sdxl" --dry-run
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-controlnet-sdxl-union --model-path "$sdxl"
```

Add `--backend metal` or `--backend cpu` to run a single lane. Set
`LLAMADART_CONTROLNET_UNION_CANNY_ONLY=1` to run only Canny parity. This is
the Metal Canny reference command using the generated house input:

```bash
"$LLAMADART_CONTROLNET_UNION_CLI" --model "$sdxl" --control-net "$union" \
  --control-image "$out/metal/control-house.png" --control-type canny \
  --control-strength 1.0 \
  --prompt 'a small wooden house in a green meadow, detailed illustration' \
  -W 1024 -H 1024 --steps 15 --cfg-scale 6 --seed 42 \
  --sampling-method euler --scheduler discrete --backend gpu \
  --eager-load --auto-fit on --batched-cfg off \
  --flash-attn off,diffusion=on --conv-direct off -o "$out/metal/cli-canny.png"
```

Use `--control-type openpose` on the same map for the wrong-type control.
The ordinary reference omits the three control request flags. For CPU use
the CPU house input, `-W 512 -H 512 --steps 4 --threads 8 --backend cpu`
and `--conv-direct off,vae=on`. The scenario saves Dart and CLI PNGs, logs
and metrics under `build/image-controlnet-sdxl-union`, or
`LLAMADART_CONTROLNET_UNION_OUTPUT` when set.

### Full qualification on v0.5.0-4

2026-12-27 on an Apple M4 Max with 64 GiB RAM, macOS 27.2.1. Both CPU and
`MTL0` passed. The archive dylib SHA-256 was
`2b9b0449203bf7807af449697649bcb1b58328a874d792d0afd8afbdcc15d8b7`.
Dart and the CLI both mapped the staged copy with SHA-256
`bfb6b6baa33a67262e5313dbb9ff5d074dcf819c62b726408c36df0fa9abfc5b`.

| Gate | Metal | CPU |
| --- | --- | --- |
| Ordinary, Canny and OpenPose vs `sd-cli` | Exact RGB for all three | Exact RGB for all three |
| Distinct ordinary channel values | 256 | 256 |
| Canny vs ordinary MAE | 48.77 | 57.35 |
| House vs cross MAE | 42.38 | 23.71 |
| Canny vs OpenPose on the house map MAE | 23.48 | 11.87 |
| House edge contrast, house vs cross conditioning | 30.37 > −2.17 | 57.98 > 0.56 |
| Strength 0 and ordinary reset | Exact RGB | Exact RGB |
| Omitted type, strengths 0 and 1 | Refused before task | Refused before task |
| Cancel during sampling and reuse | Cancelled, exact ordinary and Canny RGB | Cancelled, exact ordinary and Canny RGB |
| Dispose and reload | Capability cleared and restored, exact cross RGB | Capability cleared and restored, exact cross RGB |
| C exit while idle and sampling | Code 0 in both probes | Outside the Metal exit gate |

The parity and lifecycle lanes took about 8.6 minutes on Metal and 16.9
minutes on CPU. Canny steering was the measured application. OpenPose was
tested as a wrong-type selector on the same edge map. Tests cover GGUF header
admission and all six wire values.

### Canny parity on v0.5.0-5

One Canny case per backend was repeated on the same Mac and weights with
the same sampling settings. Both matched `sd-cli` exactly and reproduced
the corresponding v0.5.0-4 Canny RGB hash.

| Backend | Size and steps | Dart vs `sd-cli` RGB MAE | Max channel delta |
| --- | --- | ---: | ---: |
| Metal (`MTL0`) | 1024×1024, 15 steps | 0 | 0 |
| CPU, 8 threads | 512×512, 4 steps | 0 | 0 |

Dart and `sd-cli` both mapped the staged v0.5.0-5 dylib with SHA-256
`71f089b8ed213c5873fd930b724130ac43ca165e91a10355d56ae21adc4041c9`.
The full steering and lifecycle measurements above were made on v0.5.0-4.
