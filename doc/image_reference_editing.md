# Bounded reference-image editing qualification

## FLUX.2 klein 4B on macOS arm64 Metal

On the pinned stable-diffusion-native runtime, use
`ReferenceImageEditingRequest(recipe: ImageReferenceEditingRecipe.flux2Klein, ...)`
when `supportedReferenceEditingRecipes` contains `flux2Klein`. Load the
[distilled 4B transformer, Qwen3-4B and standard FLUX.2 VAE](image_flux2_klein.md#weights)
on `ComputeDevice.gpu`. Supply 1–4 ordered RGB references with identical
dimensions, sides in multiples of 64 and area at most 1024×1024 pixels.
The first reference sets the output size. Pass four steps and guidance 1
with the native Euler sampler and FLUX.2 schedule defaults.

Linux and Windows x64 Vulkan admit the same component set on
stable-diffusion-native v0.5.0-8 or later with Vulkan attention submission
cuts and device-loss containment. The release floor assumes the runtime
archive verified by the hook. v0.5.0-7 and v0.5.0-8 share these exports.

The runtime encodes all references with the VAE and assigns increasing
RoPE indices in steps of 10. No vision encoder is needed. Admission uses
the existing header reads to verify the 4B diffusion projection, matching
text encoder width and standard Safetensors VAE with a 32-to-512-channel
decoder input convolution and encoder tensors. The runtime gate checks
the upstream commit `da52b0f`. GGUF and small-decoder VAEs keep their
text-to-image loading behavior and are refused for editing.
Base 4B has the same header layout as distilled 4B. The reference-editing
measurements cover only distilled 4B.

The request throws `LlamaUnsupportedException` for unqualified recipes,
more than four references, CPU or a backend outside the Metal and desktop
Vulkan paths below, placement of the text encoder or VAE on CPU, and combinations with image-to-image, ControlNet,
hires fix, tiling, circular axes, IP-Adapter, sampling previews, custom
sigmas or LoRA. Size errors throw `LlamaImageGenerationException`.

### Reproduce the FLUX.2 qualification

Use the SHA-256-pinned distilled model, encoder and standard VAE from
[the weights table](image_flux2_klein.md#weights). Extract the published
v0.5.0-9 macOS arm64 bundle with its `include/` and `lib/` directories.
The scenario builds a standalone C++ oracle with that library and runs it
before loading the Dart model. Both use synthetic 512×512 RGB references,
seed 42 and two threads.

```sh
export LLAMADART_FLUX2_KLEIN_LLM="$llm" LLAMADART_FLUX2_KLEIN_VAE="$vae"
export LLAMADART_FLUX2_KLEIN_REFERENCE_BUNDLE="$bundle"
dart run tool/testing/run_local_e2e.dart \
  --scenario image-flux2-klein-reference-editing --backend metal --model-path "$klein" --dry-run
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-flux2-klein-reference-editing --backend metal --model-path "$klein"
```

### FLUX.2 qualification on v0.5.0-7

Apple M4 Max, 64 GiB, macOS 27.2.1 (26B131), Flutter 3.47.1, Metal
`MTL0`. The build used stable-diffusion.cpp `da52b0f2ccd6310d0466acc3add1402bdde4d3ed`.

| Input | SHA-256 |
| --- | --- |
| Published v0.5.0-7 macOS arm64 archive | `7a635ac76c881082fe3ac876a2c3ac435b680cb6c649bcb08a7f3018498bee45` |
| Published and oracle dylib | `4350a653e6677a0f0a077aa817a2f9624b4bab0e853ff05df99a662aaea341dc` |
| Dart-staged dylib | `f35d0de31305910685eef4e58cc248dfa298fdaebf7bc1bc12bcdcd71a160c93` |
| Matching Mach-O payload | `4b26d88984e970a24ba03d3a2e1f340aa9a9172dde6ed2533b65997e01488270` |
| Distilled 4B Q4_0 | `d1023499ef3f2f82ff7c50e6778495195c1b6cc34835741778868428111f9ff4` |
| Qwen3-4B Q4_K_M | `f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a` |
| Standard FLUX.2 VAE | `868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3` |

Dart rewrote the staged dylib's install name and signature. The sections
and link data between its load commands and signature matched the
published dylib. Peak process RSS was 5,531,533,312 bytes (5.15 GiB) for
Dart and 5,387,010,048 bytes (5.02 GiB) for the C++ oracle.

| Case | Dart | C++ oracle | Dart RGB SHA-256 |
| --- | ---: | ---: | --- |
| Plain text-to-image | 4.704 s | | `bfc7a2d9c535172dc66c17f350f9b8b45e854f30a43550aa57d08d3277c09cae` |
| One reference | 7.754 s | 7.305 s | `95de5b957d935ad5c3eea4966ece9de45a4df0d744c61b981de5995f117d38dd` |
| Two references | 11.774 s | 10.651 s | `e339861447902660964f30893cb1b59a11710bd8e9d411cc2ce7566f13250bb2` |
| Two references reversed | 11.469 s | | `d71dd0a8bbb6eb1cfbd7401c1427b6406b38771ae3c3779d6407346aaf8d854d` |
| Four references | 19.591 s | | `5c865d424d78f27ca8d2ac096e611955ca1451478b24246c47163733f9bb55c4` |

At 512×512, the one- and two-reference results matched all oracle RGB bytes. The
one-reference edit turned the circle blue (blue − red 255.0), preserved the
bar and background (RGB mean absolute differences 2.00 and 1.10) and
differed from the plain image by 90.98. The two-reference result placed the
red circle left (red − blue 83.39) and blue square right (blue − red 118.72).
Reversing the inputs changed the output by 22.73 and produced two red circles
side by side on a white background. The blue square was absent. The two
single-input controls differed by 22.04 and 20.64. The model can drop or
duplicate a subject. The four-reference collage showed two red circles,
blue rectangular areas, green stripes and a yellow diamond on light gray.

Same-seed repeat, reuse after cancelling at sampling step 1, and reload
matched the one-reference output exactly. Plain generation after editing
matched the initial plain output. Five references and the Kontext recipe
were refused before starting, CPU loaded with reference editing disabled,
and Metal native load refused the decoder-only control with missing encoder
tensors. That control retained the standard VAE's decoder weights and
removed its encoder tensors.

On the same M4 Max, the published v0.5.0-9 dylib reproduced all five RGB
hashes in the table. The one- and two-reference edits also matched a new
direct C++ run with that dylib.

In the independent review's separate 1024×1024 run on an M4 Max, one
reference took 36.6 s and four references took 127 s, with 5.6 GB peak
process RSS. That run measured performance only and had no reference-program
comparison.

### Linux and Windows x64 Vulkan

Use the v0.5.0-9 Vulkan archive and build
`image_flux2_klein_reference_native_reference.cpp` with the
[ERNIE reference build flags](image_ernie.md#linux-and-windows-x64-vulkan).
From `example/basic_app`, run
`dart run test/fixtures/image_flux2_klein_reference_inputs.dart "$out"`
to write the three oracle inputs. Then run the C++ binary with the distilled
transformer, Qwen3-4B, VAE, `"$out"`, the two prompts from that Dart fixture,
and `Vulkan0 on on` for NVIDIA. Choose the Vulkan slot for your GPU.
From the root, set `LLAMADART_FLUX2_KLEIN_REFERENCE_NATIVE_DIR` to `"$out"`
and replace the Metal runner argument with `--backend vulkan`.

The gate compares 512×512 one- and two-reference defaults and the
one-reference flash-attention-off render against the corresponding C++
output. The RGB MAE must be below 12 overall and below 48 in every 32×32
tile. An edit must also be closer than half the distance from the
oracle to the plain generation and unedited inputs. The Metal one-reference
flash-off control measured 0.006 overall and 0.021 in the worst tile.
The run checks composition and reference order, renders three and four references,
and checks deterministic repeat, cancellation, reuse, reload and typed
refusals. Keep default memory placement on both hosts. Auto-fit can stream
weights through host RAM.

Both hosts passed the 512×512 gate with one to four references on
stable-diffusion-native v0.5.0-8 at
`2a858e82272ec3594d9c69d379366632c34a5a5e` ([PR #3512](https://github.com/leehack/llamadart/pull/3512)).
Default Dart and C++ RGB matched byte for byte for the one- and two-reference
cases. The flash-off MAE is measured with one reference.

The Vulkan image results carry forward to v0.5.0-9 without a Vulkan rerun.
The Metal replay verified that the new backend-independent header check
accepts the same hash-pinned VAE, the mapping change copies the same
tensor bytes, and this recipe does not use the IP-Adapter program.

| Host and driver | C++ / Dart wall time | Flash-off MAE, overall / worst tile | Peak VRAM |
| --- | ---: | ---: | ---: |
| Linux x64 NVIDIA L4, 23,034 MiB, 580.196.11 | 23 / 187 s | 0.092148 / 0.196940 | 6,221 MiB |
| Windows x64 NVIDIA RTX 2080, 8 GB, 621.47 | 81 / 240 s | 0.1001 / 0.2620 | 7,558 MiB total |

| Host | One-reference RGB SHA-256 | Two-reference RGB SHA-256 |
| --- | --- | --- |
| Linux L4 | `5f0c6d541b5d2c511d766cebb46cd875e1a526418e2e8224b8cdab96fa72dd9e` | `c1ad4ac50e5692e1ceabcda8ce5a52c1757bfe02d7d5d86cdf13eef0eae7dfab` |
| Windows RTX 2080 | `9b8aa45b7155f4bf0e72f3c9b63aef8bdb9b800b1967411bfd3fa61ef0bf956b` | `66f2d1b71778d47be8d72281dca68eb9b98c28eed909744f8df551c4f54879e6` |

On both hosts, reversing the two references produced two red circles.
The three-reference output dropped the blue square. Windows peak VRAM
includes about 840 MiB used by other programs. Windows recorded no Event
4101 or `nvlddmkm` events, and MSVC 19.44.35223 built the reference
without warnings.

The optional L4 run, `--scenario image-flux2-klein-reference-1024-timing
--backend vulkan`, rendered one 1024×1024 one-reference edit in 16.209 s
and peaked at 7,699 MiB VRAM. It measured performance only.
AMD, Intel and integrated Vulkan GPUs are admitted and untested.

## FLUX.1 Kontext on the current runtime

A FLUX.1 Kontext reference-editing request throws
`LlamaUnsupportedException` before generation starts. The
owner's upstream refresh validation measured a 23-row bar for the fixed
seed-42 recipe, below the existing 24-row minimum. Requalification remains
open. [Owner evidence](https://github.com/leehack/stable-diffusion-native/issues/20)
[#1222](https://github.com/leehack/llamadart/issues/1222)

## Check the current runtime

Use the local weights listed below. The maintained scenario loads the
FLUX.1 Kontext component set on macOS Metal and checks the typed refusal.

```bash
export LLAMADART_REFERENCE_EDIT_VAE="$ae" \
  LLAMADART_REFERENCE_EDIT_CLIP_L="$clip_l" \
  LLAMADART_REFERENCE_EDIT_T5XXL="$t5xxl"
dart run tool/testing/run_local_e2e.dart \
  --scenario image-reference-editing --model-path "$kontext" --dry-run
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-reference-editing --model-path "$kontext"
```

## Historical v0.3.0-1 qualification

`ReferenceImageEditingRequest` with `ImageReferenceEditingRecipe.fluxKontext`
edited one reference image as the prompt described. stable-diffusion.cpp
encoded the reference with the FLUX autoencoder and passed its latent tokens
to the transformer at one fixed RoPE index (`preset=flux_kontext`) at every
sampling step. The qualified combination used macOS Metal, the
FLUX.1 Kontext [dev] transformer, `ae`, CLIP-L and T5-XXL.

On macOS Metal with `flux1-kontext-dev` Q4_0, the Dart output matched the
direct C reference byte for byte for `edit` and `plain` and passed every gate
below. [Run record](https://github.com/leehack/llamadart/pull/1515#issuecomment-6465651561)

## Family choice

FLUX.1 Kontext [dev] is the first family: its reference path needs no vision
encoder, so it loads with the roles llamadart already admits for FLUX.1
(`diffusionModel`, `vae`, `clipL`, `t5xxl`), and its Q4_0 set (about 12 GB)
fits a 64 GB Apple Silicon Mac. Qwen Image Edit needs a Qwen2.5-VL vision
projector (`llm_vision_path`) and about 17 GB of weights; FLUX.2, Fibo 2.0
and the other upstream presets have separate acceptance gates (#1222).

## Contract

| Rule | Value |
| --- | --- |
| References | `references`, decoded RGB in model order; the recipe takes exactly one (`LlamaUnsupportedException` otherwise). Masks are rejected |
| Size | The output takes the first reference's size; every reference has it. Sides are multiples of 64 from 64 to 2048 (`ImageEditingPixels`) and the area is at most 1024x1024 (`ReferenceImageEditingRequest.maxPixels`) |
| Resizing | None. Upstream resizes a reference to `min(1024x1024, output area)` at its aspect ratio, rounded to 16; at the output size with at most 1024x1024 pixels that is its own size, and `sd::ops::interpolate` returns the input unchanged. The default `ref` input transform keeps source dimensions |
| Ownership | Copied on creation; the worker copies them into the generation's native arena, freed after `sd_dart_generate_image` returns, including after a cancel |
| Preset | `ref_image_args = "preset=flux_kontext"`, never the runtime's family guess |
| Combinations | Image editing, ControlNet, hires fix, VAE tiling and circular axes are refused (`LlamaUnsupportedException`) |
| Guidance | `guidanceScale` maps to `txt_cfg`; 1 is upstream's recommendation, so always pass it: omitted, the generic default (7) applies, and the library has no model-specific defaults. The distilled guidance keeps the runtime default (3.5) |

Size errors (`LlamaImageGenerationException`) and recipe refusals
(`LlamaUnsupportedException`) are thrown before the task starts.

## Admission and runtime path

- Headers: `assignImageModelRoles` sets `fluxKontextRecipeVerified` for
  exactly four files: a diffusion model with FLUX double blocks,
  `guidance_in.in_layer.weight` and an `img_in.weight` 64 wide, 16 latent
  channels; a 16-channel VAE; CLIP-L; T5-XXL. FLUX.1-schnell has no guidance
  embedder and FLUX.1 Fill/Control take 384/128-wide patches, so they are
  refused. FLUX.1 [dev] has the same layout as Kontext: the headers cannot
  tell them apart, and the runtime detects both as `Flux`
  (`VERSION_FLUX`, whose default reference preset is also `flux_kontext`).
  The pinned runtime keys `Flux` on the double/single block tensor names and
  the `img_in` patch width and the `txt_in` width alone, so the tensor set has
  no discriminator either, and a model-name check would be a guess. With FLUX.1 [dev], references do not
  steer the output as an edit.
- Load: `verifiedReferenceEditingRecipe` also needs macOS, a Metal backend
  and the pinned runtime commit (`be48649`).
  `ImageGenerationCapabilities.supportsReferenceImageEditing` also needs the
  runtime to detect `Flux` and the session to report
  `ImageReferenceEditingSession.supportsReferenceImageEditing`; a session
  without the interface is refused. The direct worker repeats the request
  check.
- Kernels: the defaults on Metal (diffusion flash attention on, direct VAE
  convolution off) are the qualified settings; the C reference sets the
  same modes.
- Native call: the reference is encoded and sampled inside the guarded
  `sd_dart_generate_image` on the loaded context. Upstream
  `src/pipeline/image.cpp` checks the cancel flag before each sampling step
  and fails the generation (no images) when a reference cannot be encoded.
  No new `sd_ctx_t` call, native object or callback is added; see
  `doc/llama_cpp_exit_teardown.md`, "Rule for new code".

## Reproduce the historical qualification

Weights (the [upstream guide](https://github.com/leejet/stable-diffusion.cpp/blob/be486498eadc29dc3cd234d944c2180ed42b1415/docs/kontext.md)
names the same set):

| File | Source |
| --- | --- |
| `flux1-kontext-dev-Q4_0.gguf` (about 6.8 GB) | `QuantStack/FLUX.1-Kontext-dev-GGUF` |
| `ae.safetensors` (335 MB) | `second-state/FLUX.1-schnell-GGUF` @ `8c45a2b`, as for FLUX.1-schnell |
| `clip_l-Q8_0.gguf` | `second-state/stable-diffusion-3.5-medium-GGUF` @ `58b78c3`, as for FLUX.1-schnell |
| `t5xxl-Q8_0.gguf` (about 5 GB) | `second-state/stable-diffusion-3.5-medium-GGUF` @ `58b78c3` |

FLUX.1 Kontext [dev] is released under the FLUX.1 [dev] Non-Commercial
License. Record each file's revision and SHA-256 with the results.

Use a separate checkout of [7096056b1](https://github.com/leehack/llamadart/tree/7096056b1b0ede3fc3b150d3694cb12d8ebfb059).
That revision contains the positive Dart fixture and pins v0.3.0-1. Prepare
the checkout with its pinned SDK and extract its checksum-verified runtime
bundle into `$bundle`.

```bash
mkdir -p build/image-reference-editing-native-reference
clang++ -std=c++17 -O2 \
  example/basic_app/test/fixtures/image_reference_editing_native_reference.cpp \
  -I"$bundle/include" -L"$bundle/lib" -lstable-diffusion \
  -Wl,-rpath,"$bundle/lib" \
  -o build/image-reference-editing-native-reference/reference
for mode in edit plain; do
  /usr/bin/time -l build/image-reference-editing-native-reference/reference \
    "$kontext" "$ae" "$clip_l" "$t5xxl" "$mode" \
    "$PWD/build/image-reference-editing-native-reference/$mode.ppm"
done
export LLAMADART_REFERENCE_EDIT_VAE="$ae" \
  LLAMADART_REFERENCE_EDIT_CLIP_L="$clip_l" \
  LLAMADART_REFERENCE_EDIT_T5XXL="$t5xxl"
dart run tool/testing/run_local_e2e.dart --list
dart run tool/testing/run_local_e2e.dart \
  --scenario image-reference-editing --model-path "$kontext" --dry-run
LLAMADART_REFERENCE_EDIT_NATIVE_REFERENCES="$PWD/build/image-reference-editing-native-reference" \
  TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-reference-editing --model-path "$kontext"
```

The fixture is a 512x512 light gray (225) image with a red (200, 30, 30)
disk of radius 120 centred at (256, 224) and a dark (40) bar at rows
432–463, columns 64–447. Both sides use the prompt "Change the red circle to
blue. Keep the gray background and the dark bar.", seed 42, 20 Euler steps,
`guidanceScale` 1 and the runtime's default scheduler and flow shift. `edit`
passes the fixture as the one reference; `plain` is ordinary text-to-image
with the same prompt and settings.

Acceptance gates, fixed before the first real-model run except the bar row (see below):

| Check | Required |
| --- | --- |
| Public Dart vs independent C, `edit` and `plain` | Exact RGB |
| Disk core (radius ≤ 90): mean blue − mean red | > 40 (the fixture's is −170) |
| Background (radius ≥ 150, outside rows 416–479 and the top 16 rows) vs the fixture | MAE < 25 |
| Darkest 16-row band over columns 96–415 in rows 307–511 | Mean < 90, top row within 48 of row 440; grown over adjacent rows with a mean below 132 it is 24–40 rows tall, and its longest run below 132 across its middle row is 320–448 columns (the fixture's is 32 by 384, the qualified run's 33 by 388) |
| `edit` vs `plain` | MAE > 10 (the reference is used) |
| Cancel during sampling | Cancelled completion, no images, then exact `edit` reuse |
| Ordinary request after an edit | Exact `plain` RGB |
| Dispose/reload | Capability cleared then restored; exact `edit` RGB |

The bar is searched rather than read at a fixed window because Kontext redraws
the fixture a few pixels shifted and enlarged (on the recorded run the disk
centre moved 13 px up and the bar top 20 px, rows 432 to 412); an absent bar
still fails. The bar row was revised after the first real-model run, with the
threshold unchanged: the original fixed window failed (mean 164.69). See the
[run record](https://github.com/leehack/llamadart/pull/1515#issuecomment-6465651561).

Record the backend, latency per image (`ImageGenerationResult.elapsed`), the
direct-C peak memory footprint per mode and the Dart process's peak RSS.

Other FLUX.1 variants, Qwen Image Edit, multiple Kontext references,
TAEF1, LoRA, CPU, Vulkan, iOS/Android/Linux/Windows/Web and in-generation
resizing or cropping remain unqualified for the historical recipe.
