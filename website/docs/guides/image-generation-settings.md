---
title: Image generation settings (Preview)
sidebar_label: Generate and settings (Preview)
description: Generate images with ImageGenerationEngine, tune attention, VAE, caching and module placement, and control warm-up, progress and cancellation.
---

Part of the [on-device image generation guide](./image-generation) (Preview). Load a model first; see [Get a model](./image-generation#get-a-model).

## Generate

```dart
final engine = await ImageGenerationEngine.load(model);
final capabilities = await engine.capabilities;
print('${capabilities.modelVersion} on ${capabilities.backendName}');

final task = await engine.generate(
  const ImageGenerationRequest(
    prompt: 'a red fox in autumn leaves',
    steps: 1,
    guidanceScale: 1,
    seed: 42,
  ),
);
task.events.listen((event) {
  if (event
      case ImageGenerationProgressEvent(:final phase, :final step, :final steps)) {
    print('$phase $step/$steps');
  }
});
final result = await task.result;
final png = result.images.first.toPng();
print('${png.length} PNG bytes, seed ${result.seed}');
await engine.dispose();
```

`generate` returns the running `ImageGenerationTask` once the request passes
its checks. `task.events` carries progress and never an error. `task.result`
returns the images, or throws the failure, or `LlamaStateException` when the
task is cancelled; `task.done` reports the same outcome as an
`ImageGenerationCompletion` and never throws.
`engine.generateImage(request)` is the one-call form of
`(await engine.generate(request)).result`. A native out-of-memory status
fails the task with `LlamaImageOutOfMemoryException`, which
`task.result` throws.

- Width and height are multiples of 8 from 64 to 2048, and default to 512.
  FLUX.2 klein, PixArt and ERNIE-Image require multiples of 16, and Qwen
  Image 2.1 multiples of 32. They reject sizes that would be rounded. Use the model's native size: 512x512 for SDXS and SD-Turbo,
  1024x1024 for the desktop models in the recipes. SDXS and SD-Turbo also work
  at 256.
  The runtime rounds the size up to a multiple of 64 for these models, so a
  200x136 request produces
  256x192; `GeneratedImage.width` and `height` report the real size.
- `steps` defaults to 20 and `guidanceScale` to 7, which suit undistilled
  SD 1.x and 2.x models; set the model's own, as in the recipes. A guidance
  of 1 skips the negative prompt and halves the work per step. `sampler`,
  `scheduler` and `flowShift` default to the runtime's choice for the
  model.
- FLUX.2 klein defaults to Euler and the FLUX.2 schedule when `sampler` and
  `scheduler` are unset. The 512×512 Metal recipe uses 4 steps and guidance
  1.0 for distilled 4B, or 20 steps and guidance 4.0 for Base 4B.
- [Chroma1-HD Q4_K_M](https://github.com/leehack/llamadart/blob/main/doc/image_chroma.md)
  uses an 8-pixel multiple. The Metal recipe starts at 512×512, 20 steps and
  guidance 4.0 with the native Euler sampler and Flux schedule.
- [PixArt-Σ XL-2 1024-MS](https://github.com/leehack/llamadart/blob/main/doc/image_pixart.md)
  starts at 1024×1024, 20 steps and guidance 4.5 with the native Euler sampler
  and discrete schedule.
- [ERNIE-Image-Turbo Q4_K_M](https://github.com/leehack/llamadart/blob/main/doc/image_ernie.md)
  uses 8 steps and guidance 1.0. Leave sampler, scheduler and flow shift
  unset for Euler, the discrete schedule and flow shift 4.0.
- A `null` seed picks one at random. `result.seed` reports the seed used, and
  image `i` of `count` used `seed + i`. The same seed, size, steps and model
  reproduce the same pixels.
- `GeneratedImage.pixels` holds row-major RGB bytes; `toPng()` encodes them.
- Invalid requests make `generate` throw `LlamaImageGenerationException`
  before a task starts.

`load` loads every weight up front. The first image in a process can still be
slow while the GPU compiles shaders; see
[First-image latency and warm-up](#first-image-latency-and-warm-up).

## Samplers and schedulers

Check `(await engine.capabilities).supportedSamplers` and `supportedSchedulers`
after loading a model. The sets list selectors the model and runtime honor.
Leaving a selector unset keeps the runtime default.

| Dart selector | Native name | Compatibility |
| --- | --- | --- |
| `ImageGenerationSampler.dpmpp2mSde` | `dpm++2m_sde` | SD 1.x, SD 2.x, SDXS and SDXL UNets |
| `ImageGenerationSampler.heun` | `heun` | Native models that use the generic sampler |
| `ImageGenerationSampler.resMultistep` | `res_multistep` | Native models that use the generic sampler |
| `ImageGenerationScheduler.ays` | `ays` | SD 1.x (including SDXS 512-DS) and SDXL with stable-diffusion-native v0.5.0-1 or later |
| `ImageGenerationScheduler.beta` | `beta` | Native models with a compatible timestep conversion |

AYS is tuned for multiple steps on SD 1.x and SDXL. SD Turbo is SD 2.x,
so requests for AYS throw `LlamaUnsupportedException`. The same exception
applies to all five additions on Web, SeFi-Image and unknown model families.
PiD requires a reference-image recipe outside this API's supported models.
MiniT2I, MiniMax-H3-Image and SenseNova U1.5 also refuse Beta. Load a new
engine when changing checkpoint families. The selectors use the existing
`guidanceScale` setting. Model-specific guidance is tracked in
[#1232](https://github.com/leehack/llamadart/issues/1232).

For example, run the basic image CLI with
`dart run bin/llamadart_image_example.dart -p "a fox" --sampler heun --scheduler beta`
from `example/basic_app`.

For one-step native Karras sampling, use stable-diffusion-native v0.5.0-5 or
later. This release fixes the native one-step Karras, Exponential and GITS
schedules. Karras is the only one of those three exposed by
`ImageGenerationScheduler`. [Native scheduler fix](https://github.com/leehack/stable-diffusion-native/pull/95).

## Custom sigma schedules

After loading a native model, check
`(await engine.capabilities).supportsCustomSigmas`. Use
`CustomSigmaImageGenerationRequest` to supply the exact sequence of noise
levels. The list has 2 to 151 finite values in `[0, 100000]` and must decrease
strictly to zero at float32 precision. Sampling takes one step per transition.
Choose levels appropriate to the checkpoint's noise parameterization.
Values far above the model's own range are accepted and can yield a blank or
unusable image, as with `sd-cli`.

```dart
final request = CustomSigmaImageGenerationRequest(
  prompt: 'a fox in winter',
  sampler: ImageGenerationSampler.euler,
  guidanceScale: 1,
  sigmas: [12.0, 5.0, 1.0, 0.0],
);
final result = await engine.generateImage(request);
```

The example runs three steps. The basic image CLI accepts the same list as
`--sigmas 12,5,1,0`. The eight-step schedule measured for Qwen Image 2.1 Turbo is
`[1.0, 0.978453, 0.95418, 0.926626, 0.89508, 0.845148, 0.704534, 0.414568, 0.0]`.
Use Euler, guidance 1 and dimensions in multiples of 32 with Qwen Image
2.1. [macOS arm64 Metal and Linux Vulkan measurements](https://github.com/leehack/llamadart/blob/main/doc/image_qwen_turbo.md).

Custom schedules are for text-to-image generation with one sampling pass.
The request takes no `steps`, `scheduler`, `flowShift`, editing, hires fix,
tiling, seamless textures, previews, ControlNet, LoRA, or reference options.
Web, SeFi-Image, PiD, MiniT2I, SenseNova U1.5, MiniMax-H3-Image and other
families outside the native allowlist throw `LlamaUnsupportedException`.
If a checkpoint refresh switches to an excluded
family during generation, the task fails with the same exception and the
worker discards the images. Load a new engine when changing families.

## Attention and VAE settings

Two runtime settings in `ImageModelParams` change speed and memory.
Direct VAE convolutions leave the image identical on the CPU and change it
by rounding on Metal. Flash attention can change image details at a fixed seed.
Left `null`, the engine picks them for the device it loads on:

| Setting | Automatic choice | Measured |
| --- | --- | --- |
| `flashAttention` (diffusion model) | On for CPU and Metal, and on Vulkan when every candidate diffusion GPU is NVIDIA | M4 Max Metal: SD 3.5 Medium sampling 1.6 times as fast, compute buffer 1.8 GiB to 0.3 GiB; SDXL-Lightning about 10% and FLUX about 5% faster; SD 1.x/2.x sampling time unchanged. M4 Max CPU: SD-Turbo sampling about a fifth faster. 512x512 on phones: SD-Turbo with TAESD 12% faster on a Galaxy S24 (CPU) and 11% on an iPhone 16 Pro (Metal), same peak memory; its 3.7% gap on a Pixel 9 Pro is within run-to-run noise there (the same `auto` arm took 11.3 s, then 17.4 s a round later); SDXS unchanged on those and a Galaxy A53. See [Vulkan flash attention](#vulkan-flash-attention) for the L4 and T4 results |
| `vaeDirectConvolution` (VAE decode) | On, except on Metal and when a tiny autoencoder decodes: a `taesd` file, or a checkpoint whose header shows an embedded one, as SDXS's does | NVIDIA L4 Vulkan, 1024x1024, stable-diffusion.cpp's native CLI: decode 23 to 56 s to about 1 s, 4 to 5 GiB less device memory. M4 Max CPU, SD-Turbo 512x512: about 5% slower end to end, peak 3.6 GiB to 2.7 GiB. Galaxy S24 and Pixel 9 Pro CPU, SD-Turbo 512x512: peak 3.7 to 4.0 GiB to 2.8 to 3.1 GiB, time unchanged within thermal noise (about 56 s per image on the S24). Metal: about 7 times slower. Identical output on the CPU; on M4 Max Metal, SD-Turbo at 256x256 and 512x512 differed by at most 2 of 255 per channel. `true` on iOS Metal throws `LlamaUnsupportedException`: on an iPhone 16 Pro every decode tripped the GPU watchdog and returned a corrupt image ([#1044](https://github.com/leehack/llamadart/issues/1044)) |

The phone figures are from the chat app's settings comparison on real devices.
Peak memory is the `phys_footprint` interval peak on the iPhone and a sampled
`VmRSS` peak on Android. The Galaxy A53's memory check refused SD-Turbo, so it
has no SD-Turbo figures, and its SDXS figures are an observation, not verified
evidence. The iPhone full-VAE arm has not been measured, because its decode
trips the GPU watchdog ([#1047](https://github.com/leehack/llamadart/issues/1047)).
On iOS, a full-VAE Metal decode can outlast the GPU watchdog. The earlier
stable-diffusion-native `v0.3.0-4` splits the graph into several command
buffers (`sd_dart_graph_split_threshold`, 2^26 elements). Device-qualified on v0.3.0-4:
SD-Turbo with its embedded full VAE at 512x512 on an iPhone 16 Pro and an
iPhone 17 Pro. External VAE/TAESD components, SDXL-size VAEs, larger
resolutions and SDXS through `sd_dart_new_sd_ctx` are admitted but not
device-qualified. A Metal command-buffer failure surfaces as an error.

A runtime without the split refuses them. Its Metal decoding requires the
intrinsic tiny-decoder v1 native context policy, which preserves an intrinsic
`SDXS (512-DS)` or `SDXS (09)` decoder across automatic source refresh and
rejects a replacement before runner construction, backend probes and decoding.
For other models, use `ImageModelPlacement(vaeOnCpu: true)` to keep diffusion on
Metal, or `ComputeDevice.cpu`. `vaeDirectConvolution: true` stays refused on iOS
Metal with either runtime
([#1044](https://github.com/leehack/llamadart/issues/1044)), and VAE tiling does
not bypass the refusal.

With a tiny autoencoder, direct convolutions cost time for little memory:
on an M4 Max CPU they took 1.4 to 1.7 s per 512x512 SDXS image against 1.2
to 1.3 s, for 0.24 GiB less peak process memory. Set `vaeDirectConvolution:
true` where that memory matters more.

### Vulkan flash attention

Vulkan enables diffusion flash attention by default when the first word of
every candidate diffusion GPU's device name is NVIDIA, Tesla, Quadro, GeForce,
GRID or TITAN. Under automatic GPU selection, a
mixed-vendor system leaves it off, including when an Intel integrated GPU can
be selected because the discrete GPU has too little usable memory.
Set `ImageModelParams(flashAttention: true)` to enable it explicitly.
The default is also off when the runtime cannot identify the Vulkan device.

Enabling flash attention on these GPUs changes fixed-seed images. Set
`ImageModelParams(flashAttention: false)` to reproduce the earlier output
with the same model and generation settings.

Stable Diffusion native v0.5.0-8 cuts large Vulkan submissions for regular
and flash attention, including masked flash attention. Regular attention keeps
the runtime's existing query pieces and mask handling. Large masked score
matrices can still exceed a Vulkan device's buffer limit and run on the CPU.
Flash attention avoids allocating that matrix. A large VAE matrix product
still runs as a single operation and can exceed the Windows watchdog on a
slower GPU. AMD and Intel GPUs and slower-GPU VAE decodes remain untested on
v0.5.0-8.
[Native implementation and limits](https://github.com/leehack/stable-diffusion-native/pull/113)

After Vulkan device loss, GPU work throws `LlamaGpuDeviceLostException`.
Restart the app process to use the GPU again, or load an engine with
`ComputeDevice.cpu`.

On an 8 GB Windows RTX 2080 with driver 621.47 and v0.5.0-8, SD 1.5 at 1536×1536
rendered in about 54 s in all six runs with flash attention, without a driver
reset. At 1024×1024 it took 18 s. Without flash attention both sizes ran out of
memory, and the engine stayed usable.
[RTX 2080 measurements](https://github.com/leehack/llamadart/issues/3457)

On a Windows Tesla T4 with stable-diffusion-native v0.5.0-7, SD 1.5 at 1024×1024
took 34 s with flash attention and 109 s without it. At 1536×1536, all six
runs with it enabled rendered at a 9,936 MiB peak, and all six runs with the
earlier default reset the driver. [T4 measurements](https://github.com/leehack/llamadart/issues/3457)

On the Windows Tesla T4 with driver 596.86 and v0.5.0-8, SD 1.5 ran 20 steps
with flash attention off at 1536×1536 in 669 s without a driver reset. At
1024×1024, the 20-step run took 139 s including first-use shader compilation.
In separate instrumented runs at 1536×1536 with flash attention off, the
longest submission fell from about 2,040 ms on v0.5.0-7 to 402 ms on v0.5.0-8.
[Windows watchdog investigation](https://github.com/leehack/stable-diffusion-native/issues/112)

On an NVIDIA L4 with Linux x64, driver 580.196.07 and stable-diffusion-native
v0.5.0-6, enabling flash attention reduced sampling time by 30.8–61.2% across
six recipes. SDXL-Lightning used 11 MiB more peak VRAM with flash attention
enabled. The 512×512 models
had mean absolute RGB channel differences of 0.54 and 1.70 out of 255, above
the 0.07–0.16 reported in the earlier M4 Max Metal comparison.
[NVIDIA L4 comparison](https://github.com/leehack/llamadart/pull/3442),
[Metal comparison](https://github.com/leehack/llamadart/pull/807)

Each setting ran in its own process with one warm-up and three measured
generations at seed 42 and guidance 1. The setting that ran first alternated
by model. Sampling time sums the native step timings. The table gives the
median sampling and wall times of the three measured images. Wall time
excludes model load and PNG encoding. Peak VRAM includes load, warm-up and
generation, sampled every 50 ms by `nvidia-smi`. Separate Vulkan traces
checked for execution of `FLASH_ATTN_EXT` with the option enabled and its
absence with the option disabled. The weights follow the basic app presets,
including TAESD3 for SD 3.5 Large Turbo.
[Basic app presets](../examples/basic-app#image-generation-presets)

| Model | Size, steps | Sampling time (s), off → on | Wall time (s), off → on | Peak VRAM (MiB), off → on | Mean / max RGB difference out of 255 |
| --- | --- | ---: | ---: | ---: | ---: |
| SDXS Q8_0 | 512×512, 1 | 0.066 → 0.046 | 0.151 → 0.124 | 1,208 → 1,208 | 1.70 / 193 |
| SD-Turbo Q8_0 | 512×512, 4 | 0.546 → 0.352 | 0.812 → 0.612 | 2,653 → 2,653 | 0.54 / 78 |
| SDXL-Lightning | 1024×1024, 4 | 3.023 → 1.882 | 4.434 → 3.296 | 10,018 → 10,029 | 0.86 / 110 |
| FLUX.1-schnell Q4_0 | 1024×1024, 4 | 21.059 → 12.192 | 22.220 → 13.310 | 14,386 → 14,231 | 2.19 / 254 |
| SD 3.5 Large Turbo Q4_0 | 1024×1024, 4 | 15.950 → 6.186 | 16.367 → 6.553 | 13,598 → 12,488 | 0.61 / 52 |
| Z-Image-Turbo Q4_K | 1024×1024, 8 | 29.784 → 18.940 | 31.149 → 20.070 | 9,096 → 8,914 | 0.75 / 137 |

The Vulkan runtime can use regular attention for unsupported kernels.
It can also run flash attention without cooperative matrices. The L4
reported cooperative-matrix support. AMD and Intel Vulkan GPUs remain
unmeasured and may be slower with flash attention enabled.

### VAE tiling

`TiledImageGenerationRequest(vaeTiling: ImageVaeTiling())` decodes the image in overlapping tiles
instead of all at once. The decoder's compute buffer then scales with the
tile instead of the image, so peak memory drops most for large images and
full VAEs; decoding takes longer, and pixels change slightly where tiles
blend. It requires `stable_diffusion` v0.3.0-1 or later (upstream `be48649`)
and accepts header-verified SD 2.x checkpoints with their embedded full VAE
or a valid TAESD override on CPU or Metal. SD-Turbo is the measured artifact;
other accepted SD 2.x checkpoints and phones remain unmeasured. Unknown
headers, external full VAEs, other component overrides, model families and
backends throw `LlamaUnsupportedException` before a task starts. Tiling with
either seamless circular axis is also refused until separately qualified.
Custom image backends are unavailable for tiling in this slice; no public
backend extension contract is added. Sampling and weights are unchanged. Requests without
it decode the whole image, as before.

```dart
final result = await engine.generateImage(
  const TiledImageGenerationRequest(
    prompt: 'a lighthouse at dusk',
    width: 1024,
    height: 1024,
    steps: 1,
    guidanceScale: 1,
    vaeTiling: ImageVaeTiling(), // 256x256 tiles, overlap 0.5
  ),
);
```

Tile sizes are output pixels, multiples of 64 from 64 to 2048, and default to
256; a tile larger than the image covers it on that axis. `overlap` is the
target fraction a tile shares with its neighbour, from 0 to 0.5 (default
0.5); the runtime spaces tiles evenly, so neighbours always overlap a little.
Other values throw `LlamaImageGenerationException` before the task starts.
The existing `warmUp` signature stays unchanged; use a single-step tiled
generation and discard its image when tiled GPU pipelines need warming. Without tiling, the runtime already retries a decode that fails
to allocate with tiles; tiling from the start keeps the decode under limits
that end the app before an allocation fails. Cancelling does not interrupt a
decode that has started.

SD-Turbo Q8_0 with its full VAE, one step, 256-pixel tiles at overlap 0.5,
on an M4 Max:

| Device, size | VAE compute buffer | Decode time | Peak footprint of the `dart run` process |
| --- | --- | --- | --- |
| Metal, 512x512 | 1664 MB to 416 MB | 1.7 s to 3.7 s | Not visible: Metal buffers are outside `phys_footprint` |
| CPU, 512x512 | 704 MB to 176 MB | 5.9 s to 12.5 s | 3.02 GiB to 2.59 GiB |
| CPU, 1024x1024 | Not logged | Image 31 s to 71 s | 5.10 GiB to 2.83 GiB |

At 512x512 the tiled image differed from the untiled one by 2.5 of 255 per
channel on average and at most 88 near tile seams, with no visible seams.
Vulkan GPUs and phones, including the iPhone GPU watchdog of
[#1047](https://github.com/leehack/llamadart/issues/1047), are unmeasured.

## Conditioning cache

`ImageConditioningCacheParams(capacity: ...)` controls how many prompt-conditioning
entries a loaded model retains. Ordinary `ImageModelParams` preserve the pinned
native runtime's default of four entries; capacity `0` disables reuse. A positive
integer sets the least-recently-used entry limit, up to the signed 32-bit C ABI limit
(`2147483647`). Invalid values throw `LlamaImageGenerationException` before
model files are resolved or downloaded.

```dart
final engine = await ImageGenerationEngine.load(
  model,
  params: const ImageConditioningCacheParams(capacity: 0),
);
```

The limit counts entries, not bytes: conditioning size depends on the text
encoder and request. Reuse requires matching conditioning inputs, including
the prompt and dimensions; another prompt is encoded separately. Entries
belong to the loaded native context, remain available after a cancelled
generation when valid, and are freed when it is disposed. Load a new engine
to change capacity. This cache already operates when the option is unset;
this control does not enable approximate diffusion-step caching, change
sampling, or promise a speed or memory improvement.

Qualification for this control covers macOS arm64 CPU and Metal. Android,
iOS, Linux CPU/Vulkan, Windows CPU/Vulkan and macOS x64 have not been measured
for this option; SDXL, SD 3.5, FLUX, Z-Image and Qwen-Image were not run.
Web image generation remains unavailable. Approximation-cache modes remain
separate work.

## Module placement and GPU memory

`ImageModelPlacement`, the `placement:` of `ImageGenerationEngine.load`, sets
where the modules of a model compute and how stable-diffusion.cpp fits their
weights into GPU memory. It applies only to an engine on a GPU (Metal, or
Vulkan on Linux and Windows); any setting but the default throws
`LlamaUnsupportedException` before any file is resolved when the engine runs
on the CPU (`ComputeDevice.cpu`, Android, the CPU builds, or a runtime that
reports no GPU), and the Web has no image runtime.

```dart
final engine = await ImageGenerationEngine.load(
  model,
  placement: const ImageModelPlacement(
    textEncoderOnCpu: true, // T5-XXL, CLIP or the Qwen3 encoder in RAM
    maxGpuMemoryGiB: 10,
  ),
);
```

| Setting | Effect | Measured with SD-Turbo Q8_0 and native v0.4.0, 512x512, one step, M4 Max Metal |
| --- | --- | --- |
| `textEncoderOnCpu` | Text encoders compute on the CPU, weights in system memory | 359 MB of weights moved to system memory. Pixels changed by at most 37, with a mean of 0.229 out of 255. |
| `vaeOnCpu` | VAE or tiny autoencoder computes on the CPU, weights and decode memory in system memory | 160 MB of weights and the decode buffer moved to system memory. Generation took 7.17 s with the CPU VAE and 2.02 s with the Metal VAE. Pixels differed by at most 1 out of 255. |
| `maxGpuMemoryGiB` | Per-GPU budget, in whole GiB, for weights and compute buffers. Weights can move to system memory or another GPU. Apple platforms can also leave weights on disk and skip model read-ahead for that plan. | At 1 GiB, all 1.9 GB of weights were in system memory and the runtime retried the decode in tiles. Pixels differed by at most 86, with a mean of 2.474 out of 255. At 8 GiB, pixels matched the default. |
| `autoFit: false` | No automatic fit: weights are allocated on the device their module computes on, and `ComputeDevice.auto` uses the first GPU (the CPU on macOS x86_64); a load the device cannot allocate fails with `LlamaModelException` instead of spilling | Identical pixels |

`maxGpuMemoryGiB` must be 1 to `ImageModelPlacement.largestGpuMemoryGiB`;
other values throw `LlamaImageGenerationException`. It takes whole GiB
because the runtime reads a fraction in the process's locale. Together with
`autoFit: false` it throws `LlamaUnsupportedException`: the pinned runtime
then keeps every weight on the GPU and aborts the process in `new_sd_ctx`
when the budget is below them (SD-Turbo with 1 GiB).
Outside Metal it also needs a discrete GPU: when the runtime reports only
integrated Vulkan GPUs, or no GPU type (`SD_VK_DEVICE` set), it throws
`LlamaUnsupportedException`. Older runtimes can abort under a budget on
integrated Vulkan, and the newer planner has yet to be qualified there.
Moving the text encoders or the VAE with an integrated GPU is allowed.

With automatic fit and `ComputeDevice.auto`, the runtime prefers the discrete
GPU with the largest usable budget. It can use an integrated GPU when no
discrete GPU has a usable budget. The CPU overrides still apply to their
assigned modules.

Moving the text encoder or VAE to CPU disables reference editing on Metal and desktop Vulkan.
`supportedReferenceEditingRecipes` is empty for that placement. The [memory check](./image-generation-memory-and-limits#memory-check) counts every weight against the
device whatever the placement. The previous runtime was also tested with
SD-Turbo on a Linux x64 Vulkan Tesla T4. The v0.4.0 measurements above cover
Metal on one GPU.

## First-image latency and warm-up

ggml compiles GPU shaders the first time a process needs them, in two places:

- The first runtime probe in a process (`checkRuntime()` or `load()`)
  initializes the GPU backend. On Apple GPUs this compiles ggml's Metal
  library. Both run the probe on a separate isolate.
- The first generation on the GPU compiles the pipelines it runs.

The operating system or GPU driver caches the compiled shaders on disk, so
later launches are faster. ggml in the bundled runtime keeps no cache of its
own (no Metal binary archive or Vulkan pipeline cache); whether iOS and
Android keep the driver cache across launches is not measured yet.

| Device and step | Empty shader cache | Cached shaders |
| --- | --- | --- |
| M4 Max, Metal: first runtime probe | 15.5 to 18.7 s | 0.4 to 0.5 s |
| M4 Max, Metal: SDXS 512x512, first image, then next | 1.0 s, then 0.46 s | 0.41 to 0.48 s, then 0.38 to 0.45 s |
| M4 Max, Metal: SD-Turbo + TAESD 512x512, first image, then next | 0.79 to 0.90 s, then 0.54 to 0.66 s | 0.68 to 0.73 s, then 0.67 to 0.68 s |
| NVIDIA L4, Linux Vulkan: first image, then SDXS warm | About 12 s, then 176 ms | Later processes reuse the driver cache |
| NVIDIA L4, Windows Vulkan: first image, then SDXS warm | About 45 s, then 571 ms | Later processes reuse the driver cache |
| iPhone 16 Pro, Metal | About 19 s before the first image on first launch, not split between the probe and the image | Not measured |

The empty-cache M4 Max figures ran with `MTL_SHADER_CACHE_SIZE=0`, which
turns the Metal shader cache off. The Vulkan figures are from
[#779](https://github.com/leehack/llamadart/issues/779). The CPU compiles
nothing; its first image is as fast as the next.

`warmUp` moves the pipeline compile off the first real image. It runs one
single-step generation at the size and guidance it is given, with the
request fallbacks otherwise, and discards it:

```dart
final engine = await ImageGenerationEngine.load(model);
// While the user writes the prompt:
await engine.warmUp(width: 1024, height: 1024, guidanceScale: 1);
```

- Warm up at the size and guidance the app will generate. ggml picks some pipelines by tensor size: on the
  M4 Max a 64x64 warm-up left about 0.1 s of the 512x512 compile, while a
  512x512 warm-up left none.
- For the desktop models a warm-up is one sampling step and a decode at
  1024x1024: about 2 to 4 s for SDXL-Lightning with TAESDXL on the
  M4 Max, and the same peak memory as an image, which the
  [memory check](./image-generation-memory-and-limits#memory-check) covers where it runs.
- It moves the cost, it does not remove it. Call it while the user is not
  waiting, such as right after `load` while they type; `load`, `warmUp` and
  `generate` back to back take no less time than `load` and `generate`.
- It holds the one-operation slot: await it before the next `generate` or
  `load`, which otherwise throw `LlamaStateException`. `dispose()` cancels a
  running warm-up, which then completes normally.
- On the CPU it returns at once.

`warmUp` cannot move the Metal library compile, which happens before an
engine exists. To keep a Flutter UI responsive on a first launch, check the
runtime with `checkRuntime()` and show a progress indicator until it
completes:

```dart
final capabilities = await ImageGenerationEngine.checkRuntime();
```

With an empty shader cache on the M4 Max, probing on the calling isolate
stalled a 10 ms timer for the whole 16 s probe. During `checkRuntime()` the
timer kept firing, with gaps of 13 to 31 ms in most
runs. One pause remains: a garbage collection on the calling isolate waits
while the probe isolate loads the runtime library, so an allocating UI can
pause once for that long. On macOS that is usually about 0.5 s for a newly
installed library, 3.5 s at worst on the M4 Max, and about 15 ms once macOS
has loaded it before. Run the first check where a short freeze is acceptable,
such as behind a splash screen. Calls that overlap share one probe. The
compiled library belongs to the process, so later probes return at once.
`load()` probes the same way.

## Progress phases

The native v0.5.0 runtime reports sampling as `(step, steps)` pairs.
The engine adds the prompt and decoding transitions:

1. `encodingPrompt` when the generation starts.
2. `sampling` with `0/steps` when each image's first step starts, then one
   event per step. `imageIndex` says which image.
3. `decoding` with `0/count` after the last image's last step, then the final
   event. The runtime emits no tiled-decode counts.

A [hires fix](./image-generation-advanced#hires-fix) samples every image twice: the second pass's
events have `pass` 1 and its own step total, and decoding follows it.

The native runtime emits no weight-loading progress.

The runtime records its reports and the engine reads them every 50 ms, so
progress events arrive in groups, up to about 50 ms after the runtime made
the report. Every report still becomes its events, in order, and the last
ones arrive before the final event. A calling isolate that is busy delays
them further.

## Cancellation, concurrency and disposal

- `task.cancel()` stops before the next sampling step or before decoding;
  `task.done` then reports `cancelled` and `task.result` throws
  `LlamaStateException`. A cancel issued before the runtime starts is honored
  too, up to 50 ms after it starts.
- stable-diffusion.cpp reports progress for the whole process, not per
  model, so one generation or model load runs at a time. Another `generate`
  or `load` meanwhile throws `LlamaStateException`, even on a different
  engine. The guard covers engines in one isolate; do not generate from
  several isolates at once, or each sees the other's progress.
- `dispose()` cancels a running generation, waits for it, and frees the model.
  The task reports `cancelled`, and its `result` and `generateImage` throw
  `LlamaStateException`, as does `generate` after `dispose()`.
- `dispose()` is idempotent: later calls return the first call's future.
  `isDisposed` turns true at the first call, and `await engine.capabilities`
  then reports the engine as unsupported. `capabilities` never throws and
  changes only on `dispose()`, so a Flutter app can read it once after
  `load` and keep it in its state for `build`.
- A process that ends with an image model loaded, loading or generating no
  longer aborts on macOS Metal in the cases llamadart has run: a Dart program
  that returns from `main` or dies of an error, a Flutter macOS quit, and a
  native host's C `exit()` (see [Model lifecycle](./model-lifecycle) for what
  each one waits for). Nothing cancels a running generation when a Dart
  program ends or dies of an error, or a Flutter app quits or hot restarts,
  so the process stays, and a hot restart waits, until the generation
  finishes. The wait is the rest of the generation, with no upper bound: for
  example 4.8 s for the rest of a 40-step SDXS generation and 11.2 s for
  SD-Turbo in a Flutter macOS quit on an M4 Max. A native host's C `exit()`
  cancels the generation and waits up to 15 seconds for it.
- Still dispose the engine before a Flutter app quits: the quit otherwise
  waits for a running generation, and the cleanup at exit has been measured
  on macOS only. Flutter desktop apps do not run
  `State.dispose` on quit, so await `dispose()` in
  `AppLifecycleListener.onExitRequested`. If `ImageGenerationEngine.load` is
  still running, await it there and dispose the engine it returns. If the
  engine's owner can be disposed before quit, such as a pushed route, use one
  app-level exit listener that also awaits a disposal the owner already
  started; see [Model lifecycle](./model-lifecycle).
- Generation runs in a worker isolate; the calling isolate stays responsive.
