# Bounded LoRA qualification

`ImageGenerationModel.loras` loads LoRA adapters with an image model, each
under an id, and a `LoraImageGenerationRequest` applies the ones it names with
a scale. An adapter containing only VAE or TAESD tensors or marked for a
high-noise pass fails with `LlamaImageLoraException`. The recipe was qualified
with stable-diffusion-native `v0.5.0-6` (upstream `da52b0f`) on macOS arm64 CPU
or Metal and Linux or Windows x64 CPU or Vulkan, with exactly one SD 1.x checkpoint
with an embedded full VAE and at most eight plain LoRA adapters. `ComputeDevice.auto`
uses the first reported GPU or falls back to CPU. The platform and selected
backend are checked before resolving weights. The native family check runs
after the header checks and context creation. A session that reports a
different family is disposed and the load fails with `LlamaUnsupportedException`.

## Admission and runtime path

- Load: every adapter id is non-empty and unique, at most
  `ImageGenerationModel.maxLoras` (8). Each adapter resolves like the model's
  own files (downloads included) and counts toward the memory check. Its
  header must classify as a LoRA (`lora_up`/`lora_down`, `lora_A`/`lora_B`,
  `lora_unet_`/`lora_te`); LoHa (`hada_`), LoKr (`lokr_`), DoRA
  (`dora_scale`, which the pinned runtime ignores), Tucker LoCon (`lora_mid`) and
  full-difference (`.diff`, `.diff_b`) tensors, and one path listed under two ids, are
  refused. Duplicates are found by path, not by file identity. The checkpoint must be the only
  role, with its full VAE and no tiny decoder; after the native load the
  runtime must report `SD 1.x`, or the context is freed and the load refused.
- Runtime: `sd_dart_generate_image_required_loras_v2` fails a generation when
  an adapter applies no tensor. The worker uses the runtime error to match
  the path to `LlamaImageLoraException.loraId`. From v0.5.0-8, an active
  weight with an unsupported tensor type fails the generation with the same
  exception. The engine stays usable.
- Generation options copy the adapters in model order and set
  `is_high_noise` to false. Requests without adapters use the plain call
  with fresh options. The upstream apply mode stays `auto`.

## Memory use across requests

After a successful request, the runtime keeps only the merged weights for
its adapter and scale combination. Repeating that combination reuses the
merge, and a request without LoRA releases it. A cancelled or failed request
can leave merged weights until the next request or engine disposal. A retry
may rebuild the merge. Apps that override the runtime with a library older
than `v0.5.0-6` can still retain each combination until disposal.

With a `maxGpuMemoryGiB` limit, base weights that were moved to RAM to make room
for a merge can stay there after a request without LoRA (about 1 GiB for SD 1.5
with a 4 GiB limit). This does not grow with more requests, and disposing the
engine frees it.

With `v0.5.0-5`, SD 1.5 and LCM-LoRA on Metal, the process footprint rose from
3.6 GB before any adapter to 18 GB after seven distinct scales, about 2.1 GB
per new scale. In the separate Linux Vulkan qualification run, the NVIDIA L4
peaked at 11,741 MiB (11.47 GiB) of GPU memory in the `nvidia-smi` samples.
[LoRA memory retention measurements](https://github.com/leehack/llamadart/issues/3427)

## Reproduce

Prepare the workspace with the pinned SDK and verify the checkpoint and
adapter hashes below. For parity, build `sd-cli` from upstream
`da52b0f2ccd6310d0466acc3add1402bdde4d3ed` against the same published library
as Dart. Follow the [editing qualification](image_editing.md#reproduce) for
the Linux Vulkan loader and `ldd`, or check `otool -L` and the mapped dylib
with `DYLD_PRINT_LIBRARIES=1` on macOS. On Windows, use the published Windows
archive's import library and put the same DLL next to `sd-cli.exe`. Set
`LLAMADART_WINDOWS_QUALIFICATION_EXPECTED_DLL` to its SHA-256 to verify the
DLL Dart loads.

```bash
dart run tool/testing/run_local_e2e.dart --list
LLAMADART_SD15_LORA="$lora" LLAMADART_LORA_DEVICE=cpu LLAMADART_LORA_CLI="$cli" \
  dart run tool/testing/run_local_e2e.dart --scenario image-lora \
  --model-path "$sd15"
```

Run again with `LLAMADART_LORA_DEVICE=gpu` for Metal or Vulkan. Use
`LLAMADART_LORA_DEVICE=auto` to exercise automatic device selection.
On Linux Vulkan and on Windows CPU and Vulkan the harness calls C `exit()`
during active LoRA sampling and requires code 0 within 15 seconds without a
ggml assertion. The exit probe
tests active generation after driver discovery. See
[image exit teardown](llama_cpp_exit_teardown.md#which-exits-are-covered-for-image-models).

The suite generates 256 square, LCM sampler, discrete schedule, 4 steps,
CFG 1, seed 42, threads 4: no adapter; LCM-LoRA at 1, 0.5 and 0; 1 again; no
adapter after; an empty adapter list; the adapter and a copy of it at 0.5
each; then a synthetic adapter whose one tensor pair names no SD 1.x layer,
which must be refused by id; a 12-step generation cancelled during sampling;
and a reload with and without adapters. With `LLAMADART_LORA_CLI` set, the
first free image, each of the three scales and the two-adapter image are
compared to `sd-cli`. The Vulkan comparisons set flash attention off to
reproduce the published results. CPU and Vulkan require exact RGB. Metal
requires CLI MAE at most 1 and a maximum byte difference at most 2. PNGs and
JSON go under `build/image-lora` or `LLAMADART_IMAGE_OUTPUT_DIR`.

Measured inputs:

| File | Source (Hugging Face revision) | SHA-256 |
| --- | --- | --- |
| `v1-5-pruned-emaonly.safetensors` (4.0 GB) | `stable-diffusion-v1-5/stable-diffusion-v1-5` @ `451f4fe16113bff5a5d2269ed5ad43b0592e9a14` | `6ce0161689b3853acaa03779ec93eafe75a02f4ced659bee03f50797806fa2fa` |
| `pytorch_lora_weights.safetensors` (128 MB) | `latent-consistency/lcm-lora-sdv1-5` @ `cf2fced511dbe7e26c8d1d397e728fbab875db4b` | `8f90d840e075ff588a58e22c6586e2ae9a6f7922996ee6649a7f01072333afe4` |

Fixed acceptance gates, recorded before any output was observed:

| Check | Required |
| --- | --- |
| LCM-LoRA at 1 vs no adapter | MAE > 1 |
| Scale 0.5 vs 1 | Different |
| The same request twice | Byte-identical |
| No adapter after adapter requests, and an empty list | Byte-identical to the first no-adapter image |
| An adapter that matches no layer | `LlamaImageLoraException` with its id; the next image byte-identical |
| Cancellation during sampling, then both kinds of request | Cancelled; byte-identical images after |
| Reload with adapters; a model loaded without them | Byte-identical; `supportsLoras` false without them |

## macOS arm64 results

Apple M4 Max, macOS 27.2.1 (26B131), Dart 3.13.1. The v0.5.0-5 archive
SHA-256 was `baf86b7507f2a364a9b6232c96bbc375b9340f9fe7bd4381a1759313d1947053`.
Dart and the reference CLI loaded the same hook-prepared dylib, SHA-256
`fdccedba5d321432765c1a8d5c93f041d9c5f0f950adc53dbb68293dffd4e233`.
All 24 file-backed Mach-O sections matched the published dylib, whose SHA-256
was `3016142bc4bd598a78db488e8d89a6c8f2ddb5cd57b10079768ca5f34a5d705a`.
The CLI SHA-256 was `31392b98b926f4d705158f872f0824358acdc2c7d7446d269a168d8dc29b6c0a`.

| Backend | Fixed gates | Full / half vs free (MAE) | Scale 0 | Two half vs one full (MAE) | Exact CLI RGB pairs | Dart image time |
| --- | --- | --- | --- | --- | --- | --- |
| CPU | all passed | 52.56 / 24.84 | exact | 1.72 | 5/5 | 8.93–13.70 s |
| Metal, MTL0 | all passed | 52.59 / 24.93 | exact | 1.60 | 5/5 | 0.37–2.96 s |

Explicit GPU and `auto` selected MTL0 and gave identical RGB for all 13
images, including the replay and reload cases.

## Linux x64 Vulkan results

NVIDIA L4 with driver 580.196.07, 16-vCPU Intel Xeon at 2.20 GHz, Ubuntu
24.04.5 and Dart 3.13.1. The v0.5.0-5 archive SHA-256 was
`6eeda7f4b8733bde41f1b28aeb6a25a554d89156d99825e5a0849b7748dcdfb9`.
Dart and the reference CLI loaded identical `libstable-diffusion.so` bytes,
SHA-256 `2bf0bef69367f57f648a4c60a4725b2ce7acfff94f596015061c9e04adedd405`.
The CLI SHA-256 was `5ef8cf709082ba5e5e9258f80af653c1df1728d1954969d13fc7afc2eeb2081d`.

| Backend | Fixed gates | Full / half vs free (MAE) | Scale 0 | Two half vs one full (MAE) | Exact CLI RGB pairs | Dart image time |
| --- | --- | --- | --- | --- | --- | --- |
| Vulkan0 | all passed | 52.84 / 24.99 | exact | 1.63 | 5/5 | 0.30–9.33 s |

Cancellation and the C `exit()` probe both reached sampling step 1. The
exit probe returned code 0 in 377 ms. GPU utilization reached 100% during
the scenario. AMD and Intel GPUs were not measured on this pin.

## Windows x64 results

Windows Server 2022 Datacenter (build 20348), Dart 3.13.1, a 16-vCPU Xeon
at 2.20 GHz and an NVIDIA L4 with driver 621.40 in WDDM mode. Dart and the
reference `sd-cli` loaded identical DLL bytes from the published v0.5.0-6
archives. The CPU archive's `stable-diffusion.dll` SHA-256 was
`2276bc6342f87b97a33e72d2f426705db3f9afbd71b2feec3181c240333f4ae4`
and the Vulkan archive's DLL SHA-256 was
`4c2213b8725ce317cf9d41572ca36f8cb0be514f11e073bcfcafffdca9a753bc`.

| Backend and archive | Full / half vs free (MAE) | Two half vs one full (MAE) | Exact CLI RGB pairs | Active C exit | Dart image time |
| --- | --- | ---: | ---: | --- | --- |
| CPU, CPU archive | 52.58 / 24.83 | 1.17 | 10/10 | 209, 210 ms | 22.83–44.62 s |
| CPU, Vulkan archive | 52.58 / 24.83 | 1.17 | 10/10 | 243, 216 ms | 23.04–46.40 s |
| Vulkan, Vulkan archive | 52.71 / 25.20 | 2.59 | 10/10 | 484, 415 ms | 0.42–24.54 s |

Each row ran twice. Scale zero matched generation without an adapter. The
same-device RGB hashes matched across repetitions and across both archives
in CPU mode, including reuse after cancellation and reload. Cancellation
and C exit reached sampling step 1 on both backends. All exit probes
returned code 0. AMD and Intel GPUs were untested on Windows.

## Earlier Linux results

Linux x64 CPU passed on v0.5.0. The measurements below used
`stable-diffusion-native-runtime-linux-x64-vulkan-v0.4.0-2.tar.gz`,
SHA-256 `2f7034c3bcdd6b2512da41b7d98355a4df79bf0e5835e15a6b3dac3234c517cb`,
on a 12th Gen Intel Core i5-12450H (Linux 7.0, 2026-12-07).

| Backend | Gates | LCM 1 vs none (MAE) | LCM 0.5 vs none (MAE) | LCM 0 | Two at 0.5 vs one at 1 (MAE) | Image time |
| --- | --- | --- | --- | --- | --- | --- |
| CPU | all passed | 52.51 | 24.86 | byte-identical to none | 1.76 | 10.4-21.0 s |
| Vulkan, Intel Graphics (ADL GT2), `ComputeDevice.gpu`'s first device | all passed | 52.38 | 25.23 | byte-identical to none | 6.04 | 0.9-7.1 s |
| Vulkan, NVIDIA RTX 3050 Laptop (driver 595.99.02), `GGML_VK_VISIBLE_DEVICES=1` | all passed | 52.38 | 25.23 | byte-identical to none | 6.04 | 1.0-2.5 s |

The two GPUs gave byte-identical images, all 13; the RTX 3050 was confirmed
in use (2.5 GiB allocated, 61% utilization during sampling). CPU and GPU
images differ in rounding, as for text-to-image. The first image of a load
includes the adapters' merge.
