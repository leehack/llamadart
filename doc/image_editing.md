# Bounded image editing qualification

`ImageEditingRequest` accepts decoded RGB pixels, strength in `(0, 1]` and an
optional binary mask. White edits and black preserves the latent. The full
VAE round trip can change output pixels even in black regions. Dart copies
the inputs and keeps them alive through cancellation. The output matches the
input dimensions, which must be multiples of 64 from 64 through 2048.

The recipe is a single SD 1.x or SD 2.x checkpoint with an embedded full VAE
on macOS CPU or Metal. It accepts the default model parameters. The measured
checkpoints are SD 1.5 and SD-Turbo. SDXL, SD 3.x, FLUX, Z-Image, Qwen-Image,
inpaint/Pix2Pix checkpoints, tiny decoders, split components, other operating
systems and Web are outside the recipe. The macOS x64 runtime and resolutions
other than the measured square inputs were unmeasured.

## Reproduce

Prepare the workspace with the pinned SDK. Use the `sd-cli` build in
[Image sampler and scheduler qualification](image_sampling_selectors.md)
from stable-diffusion-native `v0.5.0-1`, upstream
`da52b0f2ccd6310d0466acc3add1402bdde4d3ed`.

| Checkpoint | SHA-256 |
| --- | --- |
| SD-Turbo, `sd_turbo-f16-q8_0.gguf` | `d50be7655f0a554cf8041c145d88b210bd5f3c545423119dee62ae08cae51580` |
| SD 1.5, `v1-5-pruned-emaonly.safetensors` | `6ce0161689b3853acaa03779ec93eafe75a02f4ced659bee03f50797806fa2fa` |

Run once per checkpoint. Add `--dry-run` to inspect the command.

```bash
LLAMADART_IMAGE_EDITING_CLI=/path/to/sd-cli \
dart run tool/testing/run_local_e2e.dart --scenario image-editing \
  --model-path /path/to/checkpoint
```

The scenario uses deterministic checker/gradient RGB, 256 square on CPU and
512 square on Metal, seed 42, four threads and Euler/discrete. SD-Turbo uses
four steps and CFG 1, and SD 1.5 uses eight steps and CFG 7. It checks
default attention/convolution settings and explicit-off settings. The Metal
diagnostics exercise direct VAE convolution on both checkpoints, CPU
placement for the VAE or text encoder on SD-Turbo, and samplers/schedulers
beyond Euler/discrete. Diagnostic rows use the half mask.

CPU comparisons require exact RGB. Metal requires deterministic replay and
`sd-cli` differences of at most 1 MAE and 2 per byte. White and omitted masks
must match. The edit region must differ from an all-black mask more than
twice as much as the preserve region, excluding 32 pixels on either side of
the transition. Default rows check ordinary request reset, cancellation while
sampling at partial strength, reuse after cancellation, and disposal/reload.

JSON and output PNGs are written under `build/image-editing`, or the location
set by `LLAMADART_IMAGE_OUTPUT_DIR`. JSON records input and runtime identities,
output RGB hashes, parity differences, wall times and peak RSS. Dart RSS is
sampled during generation on the loaded model. CLI RSS includes model load.
The CLI is optional for local diagnostics and required to claim parity.

## macOS arm64 results

Measured on Apple M4 Max, macOS 27.2.1 (26B131), with Flutter 3.47.1 and
Dart 3.13.1. The mapped runtime dylib SHA-256 was
`9efe0410768a4e0f26f96c0a7a251b08eca5c481e24c8348f2c38c05b59096a2`.
The independently built reference CLI SHA-256 was
`bcc6c3d387892498eb221e3ec19de7640353a319331f4c1a4ce2444c9ea3c538`.

Every pair matched byte for byte (MAE 0, maximum difference 0). Mask MAE
compares the default half-mask output against the all-black-mask output.
Peak RSS is the maximum observed across the cases in each row.

| Checkpoint | Backend | Size | Exact RGB pairs | Mask MAE, edit / preserve | Peak RSS, Dart / CLI (GiB) |
| --- | --- | --- | --- | --- | --- |
| SD-Turbo | CPU | 256×256 | 12 | 41.25 / 12.57 | 2.78 / 2.20 |
| SD-Turbo | Metal | 512×512 | 16 | 21.45 / 1.14 | 4.01 / 2.83 |
| SD 1.5 | CPU | 256×256 | 12 | 35.39 / 3.78 | 3.61 / 3.03 |
| SD 1.5 | Metal | 512×512 | 14 | 9.12 / 0.78 | 3.36 / 2.87 |

Metal also matched with direct VAE convolution on both models, and with
either the VAE or text encoder on CPU for SD-Turbo. Half-mask editing matched
with DPM++ 2M SDE and Beta for SD-Turbo, and with DPM++ 2M SDE and AYS for
SD 1.5. Default runs verified cancellation, exact text-to-image and edit
reuse, and exact edit output after reload.

`maxGpuMemoryGiB` and `autoFit: false` also apply to editing, with identical
pixels observed for `autoFit: false` and changes under a 1 GiB budget for
both editing and ordinary generation (MAE 9.0 and 9.8, respectively, with
the budgeted edit matching `sd-cli` at the same limit).

A follow-up SD-Turbo Metal run at strength 0.5 reported sampling steps 0
through 3 of a four-step request, then decoding. A 20-step request at the
same strength cancelled at step 1 of 11, and reuse and reload matched.

With 10 steps requested, the pinned CLI reported 2, 4, 7 and 9 sampling steps
at strengths 0.1, 0.3, 0.7 and 0.9. Beta reported 97 steps for 139 at
strength 0.7 and 70 steps for 140 at strength 0.5.
