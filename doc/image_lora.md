# Bounded LoRA qualification

`ImageGenerationModel.loras` loads LoRA adapters with an image model, each
under an id, and a `LoraImageGenerationRequest` applies the ones it names with
a scale. The admitted recipe is the pinned stable-diffusion-native `v0.4.0-5`
runtime (upstream `5dcfa79`) on Linux x64 with `ComputeDevice.cpu` or a Vulkan
GPU, exactly one SD 1.x checkpoint with a header-detected embedded full VAE and
no other component, and at most eight plain LoRA adapters. Everything else is
refused when the model loads.

**Status: SD 1.5 with LCM-LoRA is measured on Linux x64 CPU and Vulkan**
(below). The admission rules, mapping and refusals are also covered by unit
tests. Only this recipe is qualified.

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
- Runtime: `sd_dart_generate_image_required_loras_v1` and the log functions
  must be exported (`StableDiffusionRuntimeStatus.supportsRequiredLorasV1`).
  The plain `sd_dart_generate_image` warns and generates without an adapter
  that applies no tensor; the required call fails the generation, returns no
  image and names the adapter's path in `sd_dart_last_error`. The worker
  matches that path to the adapter's id for `LlamaImageLoraException.loraId`
  (null when the runtime names none, as for "N of M resolved").
- Generation: the request's adapters are written as `sd_lora_t` entries
  (`multiplier` = scale, `is_high_noise` false) in the model's order, in the
  request arena that outlives the guarded call, including cancellation.
  Requests without adapters go through the plain call with no LoRA fields
  set, so nothing carries over. Upstream's apply mode stays `auto`.

## Reproduce

Supply local weights: an SD 1.x checkpoint with its full VAE and a LoRA for
it, then:

```bash
dart run tool/testing/run_local_e2e.dart --list
LLAMADART_SD15_LORA="$lora" LLAMADART_LORA_DEVICE=cpu \
  dart run tool/testing/run_local_e2e.dart --scenario image-lora \
  --model-path "$sd15"
LLAMADART_SD15_LORA="$lora" LLAMADART_LORA_DEVICE=gpu \
  dart run tool/testing/run_local_e2e.dart --scenario image-lora \
  --model-path "$sd15"
```

The suite generates 256 square, LCM sampler, discrete schedule, 4 steps,
CFG 1, seed 42, threads 4: no adapter; LCM-LoRA at 1, 0.5 and 0; 1 again; no
adapter after; an empty adapter list; the adapter and a copy of it at 0.5
each; then a synthetic adapter whose one tensor pair names no SD 1.x layer,
which must be refused by id; a 12-step generation cancelled during sampling;
and a reload with and without adapters.

Measured inputs (runtime `stable-diffusion-native-runtime-linux-x64-vulkan-v0.4.0-2.tar.gz`,
SHA-256 `2f7034c3bcdd6b2512da41b7d98355a4df79bf0e5835e15a6b3dac3234c517cb`,
the archive the hook bundled by default on Linux x64 for this measurement):

| File | Source (Hugging Face revision) | SHA-256 |
| --- | --- | --- |
| `v1-5-pruned-emaonly.safetensors` (4.0 GB) | `stable-diffusion-v1-5/stable-diffusion-v1-5` @ `451f4fe16113bff5a5d2269ed5ad43b0592e9a14` | `6ce0161689b3853acaa03779ec93eafe75a02f4ced659bee03f50797806fa2fa` |
| `lcm-lora-sdv1-5.safetensors` (128 MB) | `latent-consistency/lcm-lora-sdv1-5` @ `cf2fced511dbe7e26c8d1d397e728fbab875db4b` | `8f90d840e075ff588a58e22c6586e2ae9a6f7922996ee6649a7f01072333afe4` |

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

Results (12th Gen Intel Core i5-12450H, Linux 7.0, 2026-12-07):

| Backend | Gates | LCM 1 vs none (MAE) | LCM 0.5 vs none (MAE) | LCM 0 | Two at 0.5 vs one at 1 (MAE) | Image time |
| --- | --- | --- | --- | --- | --- | --- |
| CPU | all passed | 52.51 | 24.86 | byte-identical to none | 1.76 | 10.4-21.0 s |
| Vulkan, Intel Graphics (ADL GT2), `ComputeDevice.gpu`'s first device | all passed | 52.38 | 25.23 | byte-identical to none | 6.04 | 0.9-7.1 s |
| Vulkan, NVIDIA RTX 3050 Laptop (driver 595.99.02), `GGML_VK_VISIBLE_DEVICES=1` | all passed | 52.38 | 25.23 | byte-identical to none | 6.04 | 1.0-2.5 s |

The two GPUs gave byte-identical images, all 13; the RTX 3050 was confirmed
in use (2.5 GiB allocated, 61% utilization during sampling). CPU and GPU
images differ in rounding, as for text-to-image. The first image of a load
includes the adapters' merge.
