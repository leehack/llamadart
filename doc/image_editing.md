# Bounded image editing qualification

`ImageEditingRequest` accepts decoded RGB pixels, strength in `(0, 1]` and an
optional binary mask. White edits and black preserves the latent. The full
VAE round trip can change output pixels even in black regions. Dart copies
the inputs and keeps them alive through cancellation. The output matches the
input dimensions, which must be multiples of 64 from 64 through 2048.

The recipe is a single SD 1.x or SD 2.x checkpoint with an embedded full VAE
on macOS CPU or Metal, and Windows x64 or Linux x64 CPU or Vulkan. The
measured checkpoints are SD 1.5 and SD-Turbo. SDXL, SD 3.x, FLUX, Z-Image, Qwen-Image, inpaint/Pix2Pix checkpoints,
tiny decoders, split components, Linux and Windows arm64, other operating
systems and Web are outside the recipe. The macOS x64 runtime and resolutions other
than the measured square inputs were unmeasured.

## Reproduce

Prepare the workspace with the pinned SDK. Build `sd-cli` from upstream
`da52b0f2ccd6310d0466acc3add1402bdde4d3ed` and link it to the published
library that Dart loads. The historical macOS run used stable-diffusion-native
`v0.5.0-1` and the
[image sampler and scheduler reference build](image_sampling_selectors.md).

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
512 square on Metal, seed 42, four threads and Euler/discrete.
SD-Turbo uses four steps and CFG 1, and SD 1.5 uses eight steps and CFG 7.
It checks default attention/convolution settings and explicit-off settings. The Metal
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

On Linux x64 pass `--backend cpu` or `--backend vulkan`; `auto` runs the CPU.
Use the published v0.5.0-7 Linux x64 Vulkan archive with the Vulkan loader
installed. Find the CLI's loaded `libstable-diffusion.so` with `ldd` and compare
that library's SHA-256 with `nativeLibrarySha256` in the new test JSON. The
field identifies the library Dart loaded for that run.
For a CPU-only build, set `llamadart_stable_diffusion_backends: [cpu]` under
`hooks.user_defines.llamadart` in the example app and use the matching CPU
archive for the CLI. The Linux default rows also call C `exit()` while a
masked edit is sampling and require exit code 0 within 15 seconds, without
a ggml assertion.

On Windows x64 pass `--backend cpu` or `--backend vulkan`. Put `sd-cli.exe`
next to the published `stable-diffusion.dll` so that both load the same
library, and set `LLAMADART_WINDOWS_QUALIFICATION_EXPECTED_DLL` to its SHA-256
to make the test check it. The Windows rows run the same C `exit()` check. The
probe is built with `dart build cli`, because `dart run` cannot replace DLLs
that the test has loaded.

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

With the v0.5.0-4 runtime, the same macOS fixture repeated all 54 exact RGB
pairs and the four default mask measurements to the precision shown above.
Dart rewrote the install name and ad hoc signature of its copy of the
published dylib. All 24 file-backed Mach-O sections had identical SHA-256
digests in Dart's copy and the CLI's copy.

## Linux x64 CPU results

Measured on an 8-vCPU Google Compute Engine `g2-standard-8` with an Intel
Xeon at 2.20 GHz, Ubuntu 24.04 and Dart 3.13.1. The v0.5.0-4 default Vulkan
archive's shared library SHA-256 was
`fd1378659cd7fc057723c08fc7a3ee67e863ccf7c00042a540a02b6350fc1471`.
The CPU-only archive's shared library SHA-256 was
`a5eb3adc89e1c4c54cdc31e0913f2f69478a51d81a391fd47affe3dd9f4c2b33`.
[Published runtime archives](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-4)

| Checkpoint | Archive | Exact RGB pairs | Default mask MAE, edit / preserve | Active C exit |
| --- | --- | --- | --- | --- |
| SD-Turbo | Vulkan, CPU selected | 12 | 41.33 / 12.83 | Code 0 in 196 ms |
| SD 1.5 | Vulkan, CPU selected | 12 | 35.35 / 3.79 | Code 0 in 243 ms |
| SD-Turbo | CPU only | 12 | 41.33 / 12.83 | Code 0 in 161 ms |

The full-VAE partial-strength edit reported three sampling steps for
SD-Turbo and five for SD 1.5. The 20-step cancellation control stopped at
step 1 of 11 on both checkpoints. Text-to-image reset, edit reuse and edit
after reload matched their earlier RGB output byte for byte. All 12
SD-Turbo RGB outputs also matched between the two archives.

## Windows x64 results

Measured on Google Compute Engine with Windows Server 2022, Dart 3.13.1 and
the published v0.5.0-4 archives. The CPU-only rows used an `n2-standard-8` with
an Intel Xeon at 2.80 GHz and the CPU-only archive, whose
`stable-diffusion.dll` SHA-256 was
`8eb938adfe9b7e82546caf9f28b41a59278b597e7ef3a0c2d2c01b8ba84f250a`.
The Vulkan archive rows used a `g2-standard-8` with an Intel Xeon at 2.20 GHz,
an NVIDIA L4 and driver 621.40. Its `stable-diffusion.dll` SHA-256 was
`ee4157609d2346305dcdfc0e44e9acfd686a6bfa93d1c88ed1fc89eb06a0fb3b`.
Model and output paths contained Korean and accented characters.

| Checkpoint | Archive, device | Exact RGB pairs | Default mask MAE, edit / preserve | Active C exit |
| --- | --- | --- | --- | --- |
| SD-Turbo | CPU only, CPU | 12 | 41.31 / 12.84 | Code 0 in 63 ms |
| SD 1.5 | CPU only, CPU | 12 | 35.39 / 3.76 | Code 0 in 101 ms |
| SD-Turbo | Vulkan, CPU | 12 | 41.31 / 12.84 | Code 0 in 97 ms |
| SD-Turbo | Vulkan, NVIDIA L4 | 12 | 21.47 / 1.14 | Code 0 in 229 ms |
| SD 1.5 | Vulkan, NVIDIA L4 | 12 | 9.16 / 0.82 | Code 0 in 357 ms |

CPU edits were 256×256 and Vulkan edits 512×512. On the 2.80 GHz CPU with four
threads an SD-Turbo edit took 28–34 s and an SD 1.5 edit 46–70 s. On the L4
they took 1.4–2.5 s and 2.8–4.7 s, after a first text-to-image
request on the new machine that took 66 s. Placing the VAE or text encoder on
the CPU beside Vulkan was not measured. Cancellation, reset, reuse and reload
passed. Both sides of the Vulkan comparison used regular attention. The editing
parity harness sets `flashAttention: false` on Vulkan to reproduce those
measurements. The current NVIDIA Vulkan default uses flash attention when all
candidate diffusion GPUs are NVIDIA, which changes fixed-seed images.

## Linux x64 Vulkan results

Measured on an NVIDIA L4 with driver 580.196.07, a 16-vCPU Intel Xeon at
2.20 GHz, Ubuntu 24.04, Dart 3.13.1 and the published v0.5.0-5 Vulkan
archive. The headless host used the
[NVIDIA EGL ICD](https://download.nvidia.com/XFree86/Linux-x86_64/580.196.07/README/installedcomponents.html).
Dart and `sd-cli` loaded the same `libstable-diffusion.so`, SHA-256
`2bf0bef69367f57f648a4c60a4725b2ce7acfff94f596015061c9e04adedd405`.

| Checkpoint | Size | Exact RGB pairs | Default mask MAE, edit / preserve | Active C exit |
| --- | --- | --- | --- | --- |
| SD-Turbo | 512×512 | 12 | 21.45 / 1.14 | Code 0 in 389 ms |
| SD 1.5 | 512×512 | 12 | 9.12 / 0.83 | Code 0 in 499 ms |

An SD-Turbo edit took 0.8–2.4 s and an SD 1.5 edit 2.1–3.3 s, after a first
text-to-image request that took 15.9 s. Cancellation, reset, reuse and reload
passed. Placing the VAE or text encoder on the CPU beside Vulkan was not
measured, nor were AMD and Intel GPUs.

With v0.5.0-4 the same edits matched `sd-cli`, but C `exit()` during sampling
crashed inside the NVIDIA driver, so editing needs v0.5.0-5 or later here.
An exit during the first driver discovery can still crash or hang. See
[image exit teardown](llama_cpp_exit_teardown.md#which-exits-are-covered-for-image-models).
