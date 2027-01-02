---
name: llamadart-image-generation
description: >-
  Use for Preview ImageGenerationEngine text-to-image with SDXS, SD-Turbo (TAESD),
  SDXL-Lightning, FLUX.1-schnell, SD 3.5 Large Turbo, Z-Image-Turbo, Nucleus-Image,
  FLUX.2 klein, Chroma, PixArt-Σ or ERNIE-Image-Turbo. Covers stable_diffusion setup, pinned files or local paths,
  progress, cancellation, saving PNGs, and platform, memory and concurrency errors.
---

# Image generation with llamadart

## Guidelines

- Image generation is a Preview: the `ImageGenerationEngine` API is
  experimental and may change. It is separate from `LlamaEngine`. It runs
  stable-diffusion.cpp through the opt-in `stable_diffusion` native runtime.
  Bounded image-to-image and binary-mask editing use `ImageEditingRequest`
  with full-VAE SD 1.x or SD 2.x on macOS CPU or Metal, or Windows and Linux x64 CPU or Vulkan.
  A bounded two-pass hires fix uses `HiresFixImageGenerationRequest` on
  macOS CPU or Metal with an SD 1.x or SD 2.x full-VAE checkpoint.
- The app must bundle the runtime (about 40 to 70 MB per target); it is never
  included by default. In the app's `pubspec.yaml`:

  ```yaml
  hooks:
    user_defines:
      llamadart:
        llamadart_native_runtimes: all
  ```

  Unset, the key bundles `llama_cpp` and `litert_lm`. A list replaces those
  defaults, so it names everything the app loads: `all` is every runtime
  published for the target, `[llama_cpp, stable_diffusion]` is GGUF chat and
  images without LiteRT-LM, and `[stable_diffusion]` is images only. Run
  `flutter clean` once after changing it. Linux and Windows bundle the Vulkan
  build when `llamadart_native_backends` selects Vulkan (the default);
  `llamadart_stable_diffusion_backends: [cpu]` picks the CPU build.
- Flutter iOS and macOS apps should add the
  `llamadart_stable_diffusion_flutter` companion package. It links the
  runtime's XCFramework through Swift Package Manager and selects the runtime
  on iOS and macOS without the entry above. Without it, `all` leaves the image
  runtime out of a Flutter iOS/macOS app and `checkRuntime()` reports it as not
  bundled; a list naming `stable_diffusion` bundles it through the hook, and
  App Store Connect rejects that iOS framework's `MinimumOSVersion`.
  `flutter build ios` output shows neither build warning; Xcode and
  `xcodebuild` show both. Use the companion with the core's `MAJOR.MINOR`. Adding it
  opts the app into the runtime (about 64 MB per Apple architecture).
- Both prompts treat `<image:...>` as text. The engine escapes native image markers.
- Upgrade core and the Apple companion together. The core requires the
  matching `v0.5.0-9` checksum. Apple builds have shipped precompiled Metal
  shaders for macOS 14+ and iOS 17+ since stable-diffusion-native `v0.4.0-4`.
- SD `v0.3.0-6` passed four full-VAE load/dispose cycles and eight decodes per device on iPhone 16 Pro (iOS 18.3.2) and iPhone 17 Pro (iOS 26.5.1), tested at `6b191b28`. Small nonzero residual memory remains; this single session is not proof of zero leaks (#2004).
- Android arm64 needs Armv8.2 dot-product and fp16 (CPU only). Metal runs on
  iOS 16.4+ and macOS 13.3+. Linux arm64/x64 and Windows x64 use CPU or Vulkan
  (x64 needs AVX2, FMA, F16C and BMI2; Windows bundles Visual C++ runtime DLLs).
  Android x64 and Windows arm64 are unsupported. The WebGPU worker needs
  `web_setup --image` assets and cross-origin isolation for one checkpoint and
  optional TAESD. No local paths or memory check. `flowShift` throws
  `LlamaUnsupportedException` before generation starts. Full VAE requires
  `v0.1.100+` with `supportsFullVaeDecode` and `capabilities.fullVaeDecode`
  both true. Older assets throw `LlamaUnsupportedException` naming `web_setup --image`.
- For repeating textures use `SeamlessImageGenerationRequest`, with independent
  `circularX` and `circularY` flags (both default off). Its initial supported
  recipe is native-detected SDXS (512-DS) with header-detected embedded tiny
  decoder, no components, 512×512, CPU or Metal, loaded with
  `flashAttention: false` and `vaeDirectConvolution: false`. Other families,
  decoder overrides, sizes and options throw `LlamaUnsupportedException`.
  This changes convolution padding in diffusion and VAE, not VAE tiling.
  Keep seed, sampler, scheduler and guidance explicit for comparisons; inspect
  a 2×2 repeat because arbitrary prompts/seeds are not quality guarantees.
  Measured qualification is macOS arm64 CPU and Metal. See the image guide's
  seamless-textures recipe and `doc/image_seamless_textures.md` for evidence.
- For image editing, check `(await engine.capabilities).supportsImageEditing`.
  Load a single SD 1.x or SD 2.x checkpoint with an embedded full VAE on
  macOS CPU or Metal, or Windows x64 or Linux x64 CPU or Vulkan. SD 1.5 and
  SD-Turbo are measured. Other families, tiny decoders, component overrides, tiling and
  circular axes throw `LlamaUnsupportedException`.
  Construct `ImageEditingPixels.rgb` from decoded row-major RGB bytes (no
  alpha) and pass it to `ImageEditingRequest(initialImage: ..., strength: 0.75,
  prompt: ...)`. Dimensions are aligned multiples of 64 in 64..2048. Optional
  `ImageEditingPixels.mask` uses one channel: 255 edits, 0 preserves the latent.
  Only those binary values are accepted. Inputs are copied; there is no
  decoding, resizing, orientation correction or alpha compositing. Black
  output pixels can differ after VAE encode/decode. Strength is finite in
  (0,1]; 1 still encodes the input and step rounding can collapse nearby
  strengths. Do not promise exact pixel preservation or arbitrary prompt quality.
- Load one ControlNet as `ImageModelComponent.auto(...)` next to its
  full-VAE checkpoint and check `(await engine.capabilities).supportsControlNet`.
  SD 1.x requires its original-layout ControlNet on macOS CPU, with
  `flashAttention: false` and `vaeDirectConvolution: false`. Omit `type`.
  SDXL Base requires six-type ControlNet Union on macOS arm64 Metal or CPU.
  Union was measured with default kernel and placement options. Explicit
  flash attention, VAE convolution, encoder or VAE offload and `autoFit: false`
  remain unmeasured.
  Set `ImageControlNetCondition.type` to a member of
  `capabilities.supportedControlNetTypes`, such as `ImageControlNetType.canny`.
  ProMax, ordinary SDXL ControlNets, `.pth` files and other devices are refused.
  Supply the preprocessed RGB map in `ControlNetImageGenerationRequest`.
  Its size sets the output size. Strength is finite in [0, 2], default 0.9.
  At 0 a Union request still needs a type. Ordinary requests leave out control.
  A ControlNet compute failure throws `LlamaInferenceException`. From v0.5.0-8, unsupported active ControlNet weights fail generation and leave the engine usable. ControlNet I8 weights still work.
- SD 1.5 IP-Adapter needs a full-VAE checkpoint, a classic or Plus adapter, and CLIP ViT-H/14. The engine selects the program from the adapter header. Classic requires stable-diffusion-native v0.5.0-7+ and Plus requires v0.5.0-9+. Both use the same component and request APIs. Classic accepts Safetensors and GGUF adapters. Use the Safetensors file for Plus.
  Classic passed on macOS arm64 CPU/Metal, Linux x64 CPU/NVIDIA L4 Vulkan, and Windows x64 CPU/NVIDIA RTX 2080 (8 GB) Vulkan. On `fa0a8c069`, Plus passed on Apple M4 Max CPU/Metal, Linux x64 CPU/NVIDIA L4 Vulkan (580.196.11), and Windows x64 CPU/NVIDIA RTX 2080 (8 GB) Vulkan (621.47). Active exit during Plus was checked on Mac only. AMD, Intel and integrated Vulkan GPUs are admitted and untested. CPU generation is slow. Check `supportsIpAdapter` and pass decoded RGB via `ImageIpAdapterPixels.rgb` and `ImageIpAdapterCondition` in `IpAdapterImageGenerationRequest`.
  Reference sides are 1–4096 pixels. Output sides must be multiples of 64. Strength 0–2 defaults to 1. See the [recipe](https://github.com/leehack/llamadart/blob/main/doc/image_ip_adapter.md).
- For LoRA adapters (`LoraImageGenerationRequest`), see the llamadart-lora skill.
- For a hires fix, check `(await engine.capabilities).supportsHiresFix` and
  pass `HiresFixImageGenerationRequest(prompt: ..., width: 512, height: 512,
  hiresFix: ImageHiresFix.scale(1.5, steps: 10, denoisingStrength: 0.55))`.
  The request's size is the first pass; give the final size as
  `ImageHiresFix.scale` (above 1, at most 2) or `ImageHiresFix.size`, never
  both. Every side is a multiple of 64 (nothing is rounded), each final side
  is at most twice the first pass, the final image at most 1024x1024 and the
  count at most 4; violations throw `LlamaImageGenerationException`. Only an
  SD 1.x or SD 2.x single checkpoint with embedded full VAE on macOS CPU or
  Metal qualifies; others throw `LlamaUnsupportedException`. The upscaler is
  `ImageHiresUpscaler.latent` (no model upscaler). Progress events carry
  `pass` 0 then 1; the second pass runs the requested `steps` on v0.5.0.
  A cancelled or failed second pass returns no images.
- On macOS arm64 Metal or Linux/Windows x64 Vulkan (v0.5.0-8+, tested on L4/RTX 2080), use `ReferenceImageEditingRequest` and `ImageReferenceEditingRecipe.flux2Klein` for 1–4 ordered RGB references. Check `(await engine.capabilities).supportedReferenceEditingRecipes`.
  Load the distilled 4B transformer, Qwen3-4B and standard FLUX.2 Safetensors VAE. Pass `steps: 4` and `guidanceScale: 1` (omitted guidance is 7).
  Base 4B has the same header as distilled 4B. Only distilled was measured for editing. GGUF and small-decoder VAEs keep their text-to-image loading behavior.
  Changing order or using three or more references can drop or duplicate subjects. The Vulkan runs produced two red circles when reversed and dropped the blue square with three references.
  Output and all references share one size with sides in multiples of 64 and area ≤1024×1024 pixels. Crop and resize first. Use decoded `ImageEditingPixels.rgb`.
  On the historical v0.3.0-1 macOS Metal runtime, `fluxKontext` used one RGB image at guidance 1 with FLUX.1 Kontext [dev], `ae`, CLIP-L and T5-XXL.
  Headers cannot tell Kontext from FLUX.1 [dev]. The current runtime still refuses Kontext (#1222). Unqualified recipes, devices and platforms throw `LlamaUnsupportedException`.
- Use `collectLlamaRuntimeSetupReport()` for mobile image-library setup. Physical iOS Metal visibility requires `probeDevices: true` and can start its driver. Gate image UI on `await ImageGenerationEngine.checkRuntime()` and show `unsupportedReason` when unsupported.
  `ImageGenerationEngine.load` throws `LlamaUnsupportedException` in the same cases; there is no synchronous image probe.
- Native Linux Vulkan hosts can opt into backend SPI `probeLinuxVulkanUnavailableReason()` before runtime initialization; run it off the UI isolate.
  A reason indicates an unavailable loader or instance, or an empty device list; software devices are accepted.
  It does not qualify GPU suitability, inference or driver stability, and `ImageGenerationEngine` does not call it automatically.
  It does nothing off Linux; CPU-only builds need no preflight.
- `await engine.capabilities` (an `EngineCapabilities`) reports the loaded
  model's family and device, and unsupported once disposed; it never throws.
  It changes only on `dispose()`, so read it once after `load` and keep it in
  the widget state instead of awaiting it in `build`.
- Compatible GGUF and Safetensors load directly, including mixed components.
  Headers determine roles. PyTorch `.ckpt`/`.pth`/`.pt` tensor-only state
  dictionaries need explicit roles. Complete byte-equivalent SD-Turbo F16
  GGUF/Safetensors and PyTorch ZIP, nested ZIP and legacy inputs have exact
  direct-C/public controls on macOS arm64 CPU. Other layouts and platforms
  remain unqualified. An explicit role forwards the file and establishes
  neither conversion nor architecture or dtype support. Leave
  `ModelSource.format` unset. See the guide's **Weight formats and layouts**.
- `checkMemory` counts FP8 lookup-table elements as F32 on native backends and
  other FP8 elements as F16 on Metal with a supporting runtime. FP8
  Safetensors (`F8_E4M3`/`F8_E5M2`) and GGUF types 43/44 load on Metal with
  runtime v0.3.0-1 or later. Older runtimes reject FP8, uninspectable GGUF or
  Safetensors headers, and ordinary JSON shard indexes with
  `LlamaUnsupportedException` before native context creation, including
  automatic Metal selection. Choose `ComputeDevice.cpu` there
  ([#1446](https://github.com/leehack/llamadart/issues/1446)).
  Arbitrary FP8 models remain unqualified.
- Complete local checkpoint sets opt in with
  `ImageGenerationModel.localSafetensorsSet(path, sha256: trustedPerFileHashes,
  cacheDirectory: appPrivateSetCache)`. Supply all shards locally. Pass the
  regular `model.safetensors.index.json` file or its directory. The map must
  include the index and contiguous `model-00001-of-000NN.safetensors` basenames
  (N in 1..16). Arbitrary filename aliases refuse. The bounded SD-Turbo F16/F32
  fingerprint needs macOS CPU, the pinned runtime and explicit flash attention
  and direct VAE convolution off. Diffusers, symlinks, extra shards or indexes,
  other families, layouts, dtypes, devices and editing, tiling or seamless
  requests refuse. The engine verifies the owned
  cache on copy and reuse. Only `cancelToken` applies, and cancellation
  removes partial staging. Credentials, redirects, downloader options and
  automatic shard fetching are unsupported. Keep the cache untouched until
  every engine using it is disposed. Read `supportsLocalSafetensorsSets` on
  the loaded engine and see `doc/local_image_sets.md` for stability rules.
- `ImageGenerationModel.localDiffusersDirectory(path, sha256: hashes)` loads
  SD 1.x, SD 2.x, SDXS 512-DS or SDXL Base on macOS arm64 (CPU, Metal) and Linux/Windows x64 (CPU, Vulkan).
  SD 2.x needs v0.5.0-2+ and 23-layer OpenCLIP with epsilon or v-prediction. Use 768×768 for 768-pixel exports.
  SDXL Base needs v0.5.0-3+ and targets 1024×1024. CLIP tables need 49,408 rows.
  Missing canonical components can use unsharded `.fp16.safetensors` on v0.5.0-4+.
  Older runtimes refuse that fallback. Use exact active paths in `hashes`.
  Keep the directory immutable through disposal. See [native upgrade notes](https://github.com/leehack/llamadart/blob/main/website/docs/guides/image-generation.md#fixed-seed-output-changes) and [the Diffusers guide](https://github.com/leehack/llamadart/blob/main/website/docs/guides/image-generation-advanced.md#local-diffusers-directories).
- `ImageGenerationModel(mainSource, components: [...])` accepts local paths
  (`ModelSource.path`), HTTP(S) or pinned `hf://owner/repo@sha/file` URLs. Apps supply files and settings.
  `load` reads GGUF and Safetensors headers and exposes `engine.roles` (`checkpoint`,
  `diffusionModel`, `vae`, `taesd`, `clipL`, `clipG`, `t5xxl`, `llm`, `controlNet`, `ipAdapter`, `clipVision`).
  Pass `ImageModelComponent.auto(source)` in any order. Set `role:` on the model or component
  for unclassified files (e.g. `.ckpt`) or shared layouts (TAESD vs TAESDXL, TAESD3 vs TAEF1).
  `load` refuses LoRA, upscaler, vision-projector and `taesd_decoder.safetensors` files,
  duplicate roles, missing or duplicate diffusion weights, and proven decoder or text-encoder width mismatches. Errors name file positions.
  - SDXS-512 (`concedo/sdxs-512-tinySDdistilled-GGUF`,
    `sdxs-512-tinySDdistilled_Q8_0.gguf`, 683 MB): keep `steps: 1, guidanceScale: 1`.
  - SD-Turbo (`Green-Sky/SD-Turbo-GGUF` `sd_turbo-f16-q8_0.gguf`, 2.0 GB):
    `steps: 1, guidanceScale: 1`, up to 4 steps for detail. On phones add
    `madebyollin/taesd` `diffusion_pytorch_model.safetensors` as a component.
  - Desktop models (desktop GPUs and Macs, not phones; 7 to 12 GB), all at
    `width: 1024, height: 1024, guidanceScale: 1`: SDXL-Lightning
    (`ByteDance/SDXL-Lightning` `sdxl_lightning_4step.safetensors`, optional
    `madebyollin/taesdxl`; `steps: 4, sampler: ImageGenerationSampler.euler,
    scheduler: ImageGenerationScheduler.sgmUniform`); FLUX.1-schnell
    (`second-state/FLUX.1-schnell-GGUF` Q4_0 and `ae.safetensors`, `clip_l`
    and `t5xxl` Q8_0 from `second-state/stable-diffusion-3.5-medium-GGUF`;
    `madebyollin/taef1` can replace `ae`; `steps: 4`); SD 3.5 Large Turbo
    (`city96/stable-diffusion-3.5-large-turbo-gguf` Q4_0, the same encoders
    plus `clip_g`, and `madebyollin/taesd3` since the SD 3.5 VAE is gated;
    `steps: 4`); Z-Image-Turbo (`leejet/Z-Image-Turbo-GGUF` Q4_K, `unsloth/Qwen3-4B-Instruct-2507-GGUF`
    Q4_K_M and the FLUX `ae`; `steps: 8`). The memory check asks for about 8.6 GiB for SDXL-Lightning,
    8.3 GiB for Z-Image-Turbo, and 14.5 and 13.1 GiB for FLUX.1-schnell and SD 3.5 Large Turbo
    (`load` refuses those two on a 16 GB Mac under Metal's working-set cap).
  - FLUX.2 klein 4B distilled and Base (Apache 2.0) use Qwen3-4B and FLUX.2 VAE on macOS arm64 Metal
    at 512x512 (distilled 4 steps at guidance 1, Base 20 at 4). Gated non-commercial 9B is unqualified.
    See the [pinned recipe](https://github.com/leehack/llamadart/blob/main/doc/image_flux2_klein.md).
  - Chroma1-HD Q4_K_M (`diffusionModel`), T5-XXL Q4_K_M (`t5xxl`) and FLUX.1 VAE (`vae`) qualify on macOS arm64 Metal.
    Use 512×512 (multiples of 8), 20 steps, guidance 4.0, default Euler and Flux. A proven single-encoder width mismatch
    fails at load, as for PixArt. A 16 GB Mac can warn when the resident estimate exceeds its Metal budget. Base, Flash,
    Radiance, other quantizations, CPU, other platforms and Web are unqualified. See [pinned Apache 2.0 files](https://github.com/leehack/llamadart/blob/main/doc/image_chroma.md).
  - PixArt-Σ XL-2 1024-MS (`diffusionModel`), T5-XXL Q4_K_M (`t5xxl`) and its VAE (Open RAIL++-M)
    qualify on macOS arm64 Metal: 1024×1024 (multiples of 16), 20 steps, guidance 4.5. PixArt-α 512
    does not work. See [pinned files](https://github.com/leehack/llamadart/blob/main/doc/image_pixart.md).
  - ERNIE-Image-Turbo Q4_K_M, Ministral-3-3B Q4_K_M (`llm`) and 32-channel FLUX.2 VAE qualify on macOS arm64 Metal.
    Use 8 steps and guidance 1 with native defaults. Proven encoder-width (3072) or decoder mismatches fail before load.
    512×512 and 1024×1024 passed on Linux x64 L4 and Windows x64 RTX 2080 Vulkan. The 8 GB card needed nearly all available VRAM. Base, CPU and Web are unqualified. See [pinned files](https://github.com/leehack/llamadart/blob/main/doc/image_ernie.md).
  - Nucleus-Image (macOS, text-to-image only) uses `stduhpf/Nucleus-Image-sdcpp`'s `Nucleus-Image-Q5_1.gguf`,
    `Qwen/Qwen3-VL-8B-Instruct-GGUF`'s `Qwen3VL-8B-Instruct-Q4_K_M.gguf`, and
    `Comfy-Org/Qwen-Image`'s `qwen_image_vae.safetensors` ([pinned weights](https://github.com/leehack/llamadart/blob/main/doc/image_nucleus.md#weights)).
    Use guidance 4.5, Euler, discrete and shift 1.0. Metal used 768x768 at 24 steps and 16.78 GiB peak RSS.
    CPU used 512x512 at 8 steps and 16.51 GiB peak RSS. Its 21.4 GiB memory check refuses a 16 GB Mac.
- `ImageGenerationEngine.load(model, params:, download:, onProgress:,
  store:)`: `params` (`ImageModelParams`) holds runtime settings; `download`
  (`ModelLoadOptions`, the same type as `LlamaEngine`) sets the cache policy
  and directory, `bearerToken` or headers, retries and a `cancelToken` for
  every remote file; local files take only the cancel token. `bearerToken`
  and headers never cross hosts: remote files on more than one origin with
  them set throw `LlamaArgumentException`. `sha256` verifies a
  single-file model and is rejected (`LlamaUnsupportedException`) once
  there are components.
  `onProgress` reports `ModelDownloadProgress` across all files; cached and
  local files count as received, and `totalBytes` is `null` until every
  file size is known. A cancelled load throws `LlamaStateException`
  (during the native load, once it returns, freeing the model); a
  failed download propagates the manager's error (usually `LlamaModelException`).
  Runtime, parameter and local-file checks precede downloads, so unsupported
  devices and Web requests download nothing. Failed loads leave nothing loaded.
  The default download manager caches where `LlamaEngine`'s does (on Android and
  iOS, `llamadart/models` in the app's cache directory, or
  `DefaultModelDownloadManager.globalCacheDirectory`); pass `store:
  ModelFileStore(downloadManager: DefaultModelDownloadManager.appPrivate(
  cacheDirectory: ...))` for another directory.
- Model licenses differ by model, including on commercial use (Stability AI
  Community License for SD-Turbo and SD 3.5 Large Turbo, CreativeML Open
  RAIL++-M for SDXS and SDXL-Lightning, Apache 2.0 for FLUX.1-schnell and
  Z-Image-Turbo). Tell users to check the model card's license before
  shipping a model; the guide's Model licenses table links each one.
- Set the model's size, steps and guidance on `ImageGenerationRequest`. The defaults are 512x512, 20 steps and CFG 7.
  Leave `sampler`, `scheduler` or `flowShift` unset to use the runtime defaults. `flowShift` is for flow models and takes values in (0, 100].
  SDXL-Lightning uses `euler` and `sgmUniform`. Check the loaded engine's `supportedSamplers` and `supportedSchedulers` for
  `dpmpp2mSde`, `heun`, `resMultistep`, `ays` and `beta`. DPM++ 2M SDE requires a native SD 1.x, SD 2.x, SDXS or SDXL UNet.
  AYS requires SD 1.x (including SDXS 512-DS) or SDXL and native v0.5.0-1 or later. Web refuses all five with `LlamaUnsupportedException`.
- Check `supportsCustomSigmas` before using `CustomSigmaImageGenerationRequest` for native text-to-image. Supply 2–151 finite levels in [0, 100000] strictly decreasing to 0 at float32 precision for `length - 1` steps.
  Custom sigmas exclude scheduler, flow shift, editing, hires fix, tiling, seamless axes, previews, ControlNet, LoRA and references. Web, SeFi-Image, PiD, MiniT2I, SenseNova U1.5, MiniMax-H3-Image and unrecognized families throw `LlamaUnsupportedException`.
  Qwen Image 2.1 Turbo uses Euler, guidance 1 and eight custom steps. [macOS arm64 Metal and Linux Vulkan recipe](https://github.com/leehack/llamadart/blob/main/doc/image_qwen_turbo.md).
- `TiledImageGenerationRequest(vaeTiling: ImageVaeTiling(), prompt: ...)` decodes in overlapping tiles (output
  pixels, multiples of 64 from 64 to 2048, default 256; `overlap` 0 to 0.5,
  default 0.5) to cut the decoder's peak memory for large images or full
  VAEs, at the cost of decode time and slight seam blending. Ordinary requests
  and `warmUp` keep their original interface and defaults. Tiling accepts
  header-verified SD 2.x checkpoints with embedded full VAE or TAESD on CPU/Metal;
  SD-Turbo is measured, other accepted SD 2.x artifacts and phones are unmeasured.
  Unknown proof, other families/backends, external full VAE/component overrides
  and tiling combined with either circular axis throw `LlamaUnsupportedException`.
- `load` checks that files exist. With `checkMemory: true` (default), it throws
  `LlamaImageMemoryException` (a `LlamaModelException`) when the estimate
  exceeds the budget. Read `requiredBytes`, `availableBytes`, `weightBytes`
  and the display label `source`. Before downloading, use
  `estimateImageGenerationMemoryBytes` with combined file sizes. UNet F32
  convolutions count at F16 runtime size during load. With the pinned v0.5.0-9
  runtime, auto-fit and all modules on Metal, iOS and macOS check working
  memory for refusal and warn when the resident estimate exceeds the budget.
  The native planner decides which weights can stream from disk. See [Memory check](https://llamadart.leehack.com/docs/next/guides/image-generation-memory-and-limits#memory-check)
  for platform budgets and Vulkan rules. SD-Turbo usually loads on 8 GB Android
  phones without a loaded chat model. Offer SDXS on 6 GB phones.
- Native generation or upscaling throws `LlamaImageOutOfMemoryException` (a `LlamaInferenceException`) when the runtime reports OOM. Try smaller dimensions. If you set `maxGpuMemoryGiB`, dispose and reload with a higher limit or omit it. Reload if OOM persists. For `LlamaGpuDeviceLostException` on load, generation or upscale, restart the app process for GPU work or load with `ComputeDevice.cpu`.
- `ImageModelParams(device: ComputeDevice.auto | cpu | gpu, threads: 0)`.
  `gpu` without a GPU (Android, CPU builds) and `npu` throw
  `LlamaUnsupportedException`. `auto` uses the CPU on macOS x86_64.
  Flash attention defaults on for CPU and Metal, and on Vulkan when every
  candidate diffusion GPU's name starts with NVIDIA, Tesla, Quadro, GeForce,
  GRID or TITAN. Set `flashAttention: true` to opt in elsewhere. It changes
  fixed-seed images, so set `false` for earlier output. v0.5.0-8 bounds large Vulkan submissions with flash attention on or off. A single large VAE matrix product can time out on a slow GPU. [Measurements](https://llamadart.leehack.com/docs/next/guides/image-generation-settings#vulkan-flash-attention)
  Direct VAE convolutions default on except on Metal (about 7 times slower)
  or with a tiny autoencoder, whether supplied as `taesd` or embedded as in SDXS.
  Direct VAE convolutions preserve pixels on CPU and round on Metal. `vaeDirectConvolution:
  true` on iOS Metal throws `LlamaUnsupportedException` at load: every decode
  tripped the GPU watchdog and returned a corrupt image
  ([#1044](https://github.com/leehack/llamadart/issues/1044)). Full-VAE Metal
  decoding on iOS is refused only without the graph split (pinned `v0.5.0-9`
  has it, #1047); only SD-Turbo's embedded VAE at 512x512 is qualified, and a
  Metal command-buffer failure is an error. An older runtime needs an SDXS
  intrinsic decoder, `vaeOnCpu: true` or CPU. iOS 26: fixed in runtime `v0.3.0-5` (measured on iPhone 17 Pro; iPhone 16 Pro retained memory above baseline, #2004).
- `ImageConditioningCacheParams(capacity: ...)`: ordinary `ImageModelParams`
  preserve the native default of 4 prompt-conditioning entries. `0` disables
  reuse; positive values set an LRU entry limit up to `2147483647` (the signed 32-bit ABI
  limit). Other values throw `LlamaImageGenerationException` before resolving
  files. The capacity counts entries, not bytes; it belongs to the loaded
  context and is freed on disposal. Load another engine to change it.
  It does not enable approximate sampling caches or promise a speed/memory
  improvement. The control is qualified with SDXS and SD-Turbo on macOS arm64
  CPU/Metal; other platforms and families remain unmeasured for this option.
- `load(placement: ImageModelPlacement(...))` on Metal or Vulkan sets
  `textEncoderOnCpu`, `vaeOnCpu`, `maxGpuMemoryGiB` (whole GiB) and `autoFit`
  (off: fail instead of spilling); moved modules and a tiled decode change
  pixels slightly. CPU engines, the Web (any non-default placement), and a budget with the fit off or on
  Vulkan without a discrete GPU throw `LlamaUnsupportedException`.
- The precompiled Metal library speeds up the first image-model load in
  each app launch on macOS 14+ and iOS 17+. The first runtime probe
  (`checkRuntime()` or `load()`, both off the calling isolate) compiles
  shaders from source on older supported OS versions or if Metal rejects
  the library. The first GPU image still compiles its pipelines (12 s on
  Linux Vulkan, 45 s on Windows Vulkan, under 0.6 s warm). The OS or driver
  caches them for later launches. Show progress.
- `await engine.warmUp(width:, height:, guidanceScale:)` right after
  `load`, while the user writes the prompt, moves the pipeline compile off
  the first real image. Pass the size and guidance the app generates with,
  since another size can compile more. At a desktop model's
  1024x1024 it costs one step and a decode (about 2 to 4 s for SDXL-Lightning
  with TAESDXL on an M4 Max). It runs one discarded single-step image,
  returns at once on the CPU, holds the one-operation slot (await it before
  `generate`), and completes normally when `dispose()` cancels it.
- `await engine.generate(request)` returns the running `ImageGenerationTask`;
  invalid requests throw `LlamaImageGenerationException` first. Width and
  height are 64 to 2048 in multiples of 8 (16 for FLUX.2 klein, PixArt and ERNIE-Image, 32 for Qwen Image 2.1). Use the
  model's native size (512x512 for SDXS and SD-Turbo, 1024x1024 for desktop models). 256 is
  fine for SDXS and SD-Turbo; the runtime rounds up to 64, so read the size
  from `GeneratedImage`. Steps are 1 to 150, guidance 0 to 30, count 1 to 16.
  `seed: null` is random; `result.seed` reports it, image `i` used `seed + i`,
  and the same seed reproduces the same pixels.
- `task.events` (single subscription): `ImageGenerationProgressEvent`
  (`phase`: `encodingPrompt`, `sampling`, `decoding`, rarely `loading`;
  `step`, `steps`, `imageIndex`, `imageCount`), then one
  `ImageGenerationFinalEvent(result)`. The stream never emits an error.
  `await task.result` returns the `ImageGenerationResult` (`images`, `seed`,
  `elapsed`), or throws the failure, or `LlamaStateException` when
  cancelled; `task.done` reports the same outcome as an
  `ImageGenerationCompletion` and never throws.
- `engine.generateImage(request)` awaits `(await engine.generate(request)).result`.
- `GeneratedImage` has `width`, `height`, `channels` (3) and row-major RGB
  `pixels`; `toPng()` returns PNG bytes (for `Image.memory` or a file).
- One generation or model load at a time per process (stable-diffusion.cpp
  reports progress per process). Overlap throws `LlamaStateException` across
  engines. Await `task.done` before enabling Generate or making another
  request. Do not generate from several isolates.
- `task.cancel()` stops before the next sampling step. `done` reports
  `cancelled`, `result` throws `LlamaStateException`, and the stream closes
  without a final event. `dispose()` cancels, waits, then frees the model.
- Progress arrives in order before the final event, up to 50 ms after each runtime report.
- Previews are off by default. Check `(await engine.capabilities).supportsSamplingPreviews` after load.
  `PreviewImageGenerationRequest` offers best-effort RGB on `task.previews`; `ImagePreviewOptions(interval: 2)` samples every second step.
  Use SD Turbo or SDXS (512-DS) with native v0.5.0-1 or later on macOS arm64 CPU or Metal, or Linux x64 CPU or Vulkan.
  SD Turbo with four-channel TAESD works on macOS arm64 CPU or Metal. Unsupported previews throw `LlamaUnsupportedException`.
  See the [sampling preview recipe](https://github.com/leehack/llamadart/blob/main/website/docs/guides/image-generation-advanced.md#sampling-previews).
- Dispose before a Flutter app quits. A process that ends with an image
  model loaded no longer aborts on macOS Metal, but nothing cancels a running
  generation when a Dart program ends or a Flutter app quits, so the process
  stays until generation finishes. Flutter desktop apps skip `State.dispose`
  on quit. Await `dispose()` in `AppLifecycleListener.onExitRequested`. If
  `ImageGenerationEngine.load` is still running, await it there and dispose
  the engine it returns. When the engine's owner can be disposed before quit
  (a pushed route), its listener goes with it: make one app-level exit
  listener await every engine's disposal, including one its owner already
  started.
  Image-worker disposal waits for actual worker exit, and concurrent callers
  await the same cleanup. A kill request alone cannot interrupt native generation. Stop native workers and shut down Dart isolates or Flutter before C `exit()`.
  On Linux Vulkan, v0.5.0-5 or later waits for guarded GPU work after driver discovery; exit during initial discovery can still crash or hang (about 80 ms on an NVIDIA L4).
  Use native v0.5.0-5 or newer for one-step Karras sampling.
- A runtime failure fails the task with `LlamaInferenceException` and the
  engine stays usable. A failed Metal command buffer or crashed Web worker
  leaves the engine unusable until `dispose()` and a new `load()`.
- A load the runtime rejects (`LlamaModelException`) quotes the errors
  stable-diffusion.cpp logged, with files named by role, such as
  `<checkpoint file>`. For a split checkpoint it also names the missing roles
  (no `vae`/`taesd`, no text encoder); a file in the wrong role only gets
  `get sd version from file failed`, so check that each file is in its role.
- Runtime messages reach the `LlamaLogging.configure` handler when both
  `level` and `nativeLevel` admit them (default `none`: nothing is logged,
  to stderr either). Configure before `load`; messages arrive after each
  load and generation, not during one. At `debug` they include each prompt
  verbatim.

## Examples

Load SDXS from a local file, stream progress and save a PNG:

```dart
import 'dart:io';

import 'package:llamadart/llamadart.dart';

Future<void> generateFox(String sdxsPath, String outputPath) async {
  final ImageGenerationCapabilities runtime =
      await ImageGenerationEngine.checkRuntime();
  if (!runtime.isSupported) {
    throw LlamaUnsupportedException(runtime.unsupportedReason!);
  }

  final ImageGenerationEngine engine = await ImageGenerationEngine.load(
    ImageGenerationModel(ModelSource.path(sdxsPath)),
  );
  try {
    final ImageGenerationTask task = await engine.generate(
      const ImageGenerationRequest(
        prompt: 'a red fox in autumn leaves',
        steps: 1,
        guidanceScale: 1,
        seed: 42,
      ),
    );
    task.events.listen((ImageGenerationEvent event) {
      if (event
          case ImageGenerationProgressEvent(
            :final ImageGenerationPhase phase,
            :final int step,
            :final int steps,
          )) {
        print('${phase.name} $step/$steps');
      }
    });
    final ImageGenerationResult result = await task.result;
    await File(outputPath).writeAsBytes(result.images.first.toPng());
    print('Seed ${result.seed} in ${result.elapsed.inMilliseconds} ms');
  } on LlamaInferenceException catch (error) {
    print('Generation failed: ${error.message}');
  } finally {
    await engine.dispose();
  }
}
```

SD-Turbo with TAESD from pinned Hugging Face files, with download progress,
cancellable while downloading or generating:

```dart
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';

Future<Uint8List?> generateWithCancel(Future<void> userCancelled) async {
  final ModelDownloadCancelToken cancelDownload = ModelDownloadCancelToken();
  ImageGenerationTask? task;
  userCancelled.then((_) {
    cancelDownload.cancel();
    task?.cancel();
  });

  final ImageGenerationEngine engine;
  try {
    engine = await ImageGenerationEngine.load(
      ImageGenerationModel(
        ModelSource.parse(
          'hf://Green-Sky/SD-Turbo-GGUF@'
          '19a31586d02d64a73b4419bc193b3ecfaf38e1f0/sd_turbo-f16-q8_0.gguf',
        ),
        components: <ImageModelComponent>[
          ImageModelComponent.auto(
            ModelSource.parse(
              'hf://madebyollin/taesd@614f76814bbe30edbe2e627ace1c2234c81a2c0e/'
              'diffusion_pytorch_model.safetensors',
            ),
          ),
        ],
      ),
      download: ModelLoadOptions(cancelToken: cancelDownload),
      onProgress: (ModelDownloadProgress progress) {
        final double? fraction = progress.fraction;
        if (fraction != null) {
          print('Files ${(fraction * 100).toStringAsFixed(0)}%');
        }
      },
    );
  } on LlamaStateException {
    return null; // Cancelled while downloading.
  } on LlamaModelException catch (error) {
    print('Download failed, or the model was refused: ${error.message}');
    return null;
  }

  try {
    final ImageGenerationTask running = task = await engine.generate(
      const ImageGenerationRequest(
        prompt: 'a lighthouse at dusk',
        steps: 4,
        guidanceScale: 1,
      ),
    );
    if (cancelDownload.isCancelled) {
      running.cancel(); // Cancelled while the task was starting.
    }
    final ImageGenerationCompletion completion = await running.done;
    return switch (completion.state) {
      ImageGenerationCompletionState.completed =>
        completion.result!.images.first.toPng(),
      ImageGenerationCompletionState.cancelled => null,
      ImageGenerationCompletionState.failed => throw completion.error!,
    };
  } finally {
    await engine.dispose();
  }
}
```
