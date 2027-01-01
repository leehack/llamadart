---
title: Image generation advanced requests (Preview)
sidebar_label: Advanced requests (Preview)
description: Seamless textures, local checkpoint sets, Diffusers directories, image editing, ControlNet, LoRA adapters, hires fix and reference image editing with ImageGenerationEngine.
---

Part of the [on-device image generation guide](./image-generation) (Preview). Each recipe is bounded to the models and platforms named in its section.

## Sampling previews

Sampling previews are off by default. Use `PreviewImageGenerationRequest`
and subscribe to `task.previews` for low-resolution RGB projections during
sampling. Delivery is best effort. A short run can finish before the listener
sees a frame. Use `sequence` and `droppedCount` to detect skipped frames while
the listener is active and unpaused. Read `task.events` for progress and
`task.result` for the final image.

```dart
final task = await engine.generate(
  const PreviewImageGenerationRequest(
    prompt: 'a red fox in a snowy forest',
    steps: 4,
    guidanceScale: 1,
    preview: ImagePreviewOptions(interval: 2),
  ),
);
await for (final frame in task.previews) {
  print('Step ${frame.step}/${frame.steps}: ${frame.width}x${frame.height}');
}
final image = (await task.result).images.single;
```

The recipe uses an SD 2.x (SD Turbo) or SDXS (512-DS) checkpoint on macOS
arm64 CPU or Metal, or Linux x64 CPU or Vulkan. A separate four-channel TAESD
decoder is supported with SD Turbo on macOS arm64 CPU or Metal. Loaded LoRA
adapters and other added components are outside the preview recipe. It
requires `stable-diffusion-native` v0.5.0-1 or later. Check
`(await engine.capabilities).supportsSamplingPreviews` after load. Web,
older runtimes and other recipes throw `LlamaUnsupportedException` before
the task starts. Ordinary requests have an empty preview stream.
`ImagePreviewOptions.interval` counts completed sampling steps and must
be between 1 and `ImageGenerationRequest.maxSteps`.

[Run the Dart example](https://github.com/leehack/llamadart/blob/main/example/basic_app/bin/image_sampling_previews.dart)
with a local checkpoint to save the latest projection and the decoded PNG.

## Seamless textures

`SeamlessImageGenerationRequest` opts into circular padding independently on
X (left/right) and Y (top/bottom). Both default to `false`; ordinary
`ImageGenerationRequest` calls keep their existing behavior. The first
qualified profile is **SDXS (512-DS), its embedded tiny decoder, 512×512,
CPU or Metal**, loaded with both `flashAttention: false` and
`vaeDirectConvolution: false`. The engine checks the native family and file
headers, so renaming weights or forcing a checkpoint role does not grant
support. Other families, component/decoder overrides, sizes, other GPUs and
enabled attention/direct-convolution options throw `LlamaUnsupportedException`
before a task starts. Defaults that enable flash attention must be overridden.

```dart
final engine = await ImageGenerationEngine.load(
  ImageGenerationModel(ModelSource.path('sdxs-512-tinySDdistilled_Q8_0.gguf')),
  params: const ImageModelParams(
    flashAttention: false,
    vaeDirectConvolution: false,
  ),
);
try {
  final result = await engine.generateImage(
    const SeamlessImageGenerationRequest(
      prompt: 'seamless texture of weathered gray stone, uniform rough stone '
          'surface, flat lighting, top down',
      width: 512,
      height: 512,
      steps: 4,
      guidanceScale: 1,
      seed: 42,
      sampler: ImageGenerationSampler.euler,
      scheduler: ImageGenerationScheduler.discrete,
      circularX: true,
      circularY: true,
    ),
  );
  await File('stone.png').writeAsBytes(result.images.single.toPng());
} finally {
  await engine.dispose();
}
```

This uses the pinned runtime's ordinary diffusion and VAE decoder circular
convolutions. It does not enable VAE tiling or alter sampling defaults.
Padding improves boundary continuity; prompt content and seeds can still
produce an unsuitable texture. Inspect a 2×2 repeat before using the output.
The fixed qualification prompt/seed must pass, on each requested axis:
edge mean absolute RGB difference below 8/255, below 1.5 times the average
interior adjacent-pixel difference, and below 40% of the same-seed off result.
These criteria measure continuity, not artistic quality.

The maintained `image-seamless-textures` scenario saves individual and repeated
PNGs, numerical JSON, checks native-reference pixels when provided, and checks
ordinary output after circular generation and cancellation/reuse. Measured
qualification is macOS arm64 CPU and actual Metal; other platforms are
unmeasured. SD-Turbo's full VAE missed the fixed profile's absolute seam gate
and is refused. Other families and external TAESD decoders are not qualified.

## Local checkpoint sets

`ImageGenerationModel.localSafetensorsSet` accepts a local directory containing
`model.safetensors.index.json`, or that standard index itself, with 1..16
adjacent Safetensors shard files. This is a complete-checkpoint container
recipe, not Diffusers Python pipeline/config discovery. Component overrides,
Diffusers markers, extra model files, symlinks, unsafe shard paths, duplicate
JSON keys/tensors, missing/misassigned tensors, malformed shapes/offsets and
non-F16/F32 dtypes are rejected before native load.

The first recipe is the documented complete SD-Turbo F16/F32 tensor layout,
identified by all 1,323 tensor names, dtypes and shapes. The fingerprint is a
versioned recipe boundary, not a generic architecture-completeness detector or
weight authenticity check. Its measured source is the complete local checkpoint
derived for the format qualification; other matching weights are unmeasured.
Only macOS CPU with the pinned runtime (upstream `da52b0f`), explicit
`flashAttention: false` and `vaeDirectConvolution: false` is admitted. A loaded
engine reports `supportsLocalSafetensorsSets`; it is false before load/after
disposal. Editing, VAE tiling and seamless opt-ins remain refused for this path.

```dart
final model = ImageGenerationModel.localSafetensorsSet(
  localDirectoryOrStandardIndex,
  sha256: trustedPerFileHashes,
  cacheDirectory: appPrivateSetCache,
);
final engine = await ImageGenerationEngine.load(
  model,
  params: const ImageModelParams(
    device: ComputeDevice.cpu,
    flashAttention: false,
    vaeDirectConvolution: false,
  ),
);
```

The expected map includes the index and every shard's safe basename and SHA-256.
Pin it from a trusted source independently of mutable input files. Every local
file resolves through `ModelFileStore`; remote or outside-root redirects fail
before a downloader acts. There is no remote index/repository/shard fetch and
no credential forwarding. This route takes only the cancel token from
`ModelLoadOptions`; its factory owns the checksum map and cache directory.
Individual-file sources and custom legacy resolver/manager interfaces retain
their existing behavior.

Reserve an app-private cache directory for owned sets. The loader copies and
hashes into a unique partial stage, validates every header/index relationship,
then atomically publishes by content identity. It re-verifies every cached file
on reuse, including when the original files are no longer available. Never
modify or remove published cache files while any engine uses them; clear this
cache manually only after all engines are disposed. Source directory topology
must remain stable during resolution/copy; concurrent malicious rename/symlink
replacement is outside this app-owned-source contract. Original file contents
may change after the verified copy. A precheck alone is not treated as a file
lease or immutable snapshot.

Progress and memory accounting include the index, every shard header and all
tensor bytes in deterministic basename order. Cancellation checks each stream
chunk; failed/cancelled staging is removed. A complete published set remains
cached if cancellation arrives afterward, and a corrupt cache is rejected
instead of repaired under an active engine. Cleanup failures surface as errors.
The recipe caps source files at 3 GiB including metadata; headers/index and
nesting also have explicit bounds.

`example/basic_app/bin/local_image_set.dart` is a runnable local-only consumer.

The loader requires complete contiguous numbered shard basenames,
`model-00001-of-000NN.safetensors` through `model-000NN-of-000NN.safetensors`,
for N in 1..16. Arbitrary names, gaps and count aliases fail before manager or
native work. The strict index
mapping and tensor-layout fingerprint bind all native-visible tensor names;
unsupported metadata/extra aliases use fixed error categories without
quoting caller text.

Managed integrity, confinement and aggregate accounting apply only to
`localSafetensorsSet`. Legacy ordinary explicit-role JSON forwarding remains
unqualified and is refused on Metal because shard dtypes cannot be inspected;
CPU forwarding does not acquire these guarantees. Unexpected
process termination may leave uncommitted partial directories; these are never
reused, and may be removed only after all processes using this private cache
have stopped.

The fixed 128-square, one-step diagnostic output is an abstract green/white
pattern rather than a recognizable fox. Native single-file, index, directory
and public paths are byte-identical, so this qualifies container/cache-path
equivalence only. It is not evidence of prompt fidelity or a recommended
image-generation preset; no cause for that baseline output is asserted here.

## Local Diffusers directories

Use `ImageGenerationModel.localDiffusersDirectory` for SD 1.x, SD 2.x,
SDXS 512-DS or SDXL Base text-to-image pipelines. The platform gate admits
macOS arm64 CPU and Metal, and Linux x64 and Windows x64 CPU and Vulkan.
Linux and Windows were measured on NVIDIA L4 hosts.
SD 1.x, SD 2.x and SDXS require stable-diffusion-native v0.5.0-2 or later.
SDXL Base requires v0.5.0-3 or later. The runtime opens unsharded
Safetensors components in place.

See [fixed-seed output changes](./image-generation#fixed-seed-output-changes)
when upgrading the native runtime.

- `model_index.json` declares a `StableDiffusionPipeline` with its UNet,
  CLIP text encoder, and compatible VAE. SDXL Base declares
  `StableDiffusionXLPipeline` with a full VAE and two CLIP text encoders.
- `scheduler/scheduler_config.json` declares a supported scheduler class and
  a supported prediction type and the native scaled-linear beta schedule.
- `unet/diffusion_pytorch_model.safetensors`
- `vae/diffusion_pytorch_model.safetensors`
- `text_encoder/model.safetensors`
- `text_encoder_2/model.safetensors` (SDXL Base)

For each component, stable-diffusion-native v0.5.0-4 or later can use
the corresponding `.fp16.safetensors` filename when the canonical
directory entry is absent. For example, `unet/diffusion_pytorch_model.fp16.safetensors`
can be used with a canonical VAE and text encoder. A broken canonical
file or symlink is refused. Older runtimes refuse directories that require the fp16 fallback.

An unused canonical shard index may sit beside a selected unsharded
fp16 component. A shard index beside a selected canonical weight file is
refused. Sharded-only components, fp16 shard indexes and root checkpoint
shard indexes are also refused. SD 1.x, SD 2.x and SDXS directories with
an unexpected second text encoder are refused on all runtime versions.

Hugging Face cache snapshots normally contain symlinks and are refused. Use
`hf download <repo> --local-dir <directory>` to place regular files in a
local directory.

```dart
final engine = await ImageGenerationEngine.load(
  ImageGenerationModel.localDiffusersDirectory('/models/my-diffusers-export'),
  params: const ImageModelParams(device: ComputeDevice.cpu, threads: 2),
);
try {
  final size = (await engine.capabilities).modelVersion == 'SDXL' ? 1024 : 512;
  final result = await engine.generateImage(
    ImageGenerationRequest(
      prompt: 'A red fox in autumn leaves',
      width: size,
      height: size,
    ),
  );
  print(result.seed);
} finally {
  await engine.dispose();
}
```

Use the export's native dimensions. For example, request 768×768 for a
768-pixel SD 2.x export.

Keep the directory and its contents unchanged from load through disposal.
On Windows, use a standard drive path or UNC share. Mapped drives can resolve
to the underlying share, which must allow the canonical name lookup. Place
the model in a subdirectory of the share. Use a shorter location if the resolved directory or a required file exceeds 259
UTF-16 code units. Device and extended-length path prefixes and NTFS
junctions are refused. Dart reports file creation time as `FileStat.changed`
on Windows, so a same-size rewrite with a restored modification time can
evade the metadata recheck.

A small window remains between the final file recheck and native load.
Supply the optional `sha256` map with all five active relative paths (six for SDXL
Base) as keys and trusted per-file digests as values. Header checks detect incompatible
component layouts. With digests, the loader can also detect unintended files
that share those layouts. `onProgress` reports verified bytes during hashing
or reports one completion after header checks. Only `cancelToken` applies
from `ModelLoadOptions`. The engine totals the active weight files for memory
preflight and checks the loaded model family.

Root or required component symlinks, `.bin`-only or `.bf16.safetensors`-only
layouts, LCM, inpainting, SDXS-09, BK-SDM,
SDXL Refiner, Instruct-Pix2Pix, SSD-1B, Segmind-Vega, transformer pipelines,
and EDM configurations are refused before native model load. The same
applies to UNets with `class_embedding.*` or `encoder_hid_proj.*` conditioning.
Each CLIP token table must have 49,408 rows. Textual-inversion exports with
added tokens are unsupported. Some v-prediction exports, such as
`noobai-XL-Vpred-1.0`, can be labelled `epsilon` with no tensor marker. The
loader cannot detect those exports from the available metadata. They can pass
preflight and produce incorrect images.
Remote directories, Web, Linux arm64, Windows arm64, macOS x64, Android, iOS,
external components and
LoRA adapters are unavailable. Editing, tiling, seamless textures, hires fix,
and sampling previews are outside this text-to-image recipe.

The following scheduler classes are accepted when their training fields
match the native schedule:

- `DDIMScheduler`, `DDPMScheduler`, `DEISMultistepScheduler`
- `DPMSolverMultistepScheduler`, `DPMSolverSDEScheduler`, `DPMSolverSinglestepScheduler`
- `EulerAncestralDiscreteScheduler`, `EulerDiscreteScheduler`, `HeunDiscreteScheduler`
- `KDPM2AncestralDiscreteScheduler`, `KDPM2DiscreteScheduler`, `LMSDiscreteScheduler`
- `PNDMScheduler`, `UniPCMultistepScheduler`

The class controls admission. `ImageGenerationRequest.sampler` selects the
sampler. Dart checks the training schedule
from `scheduler_config.json` against the native 1,000-step scaled-linear
beta schedule (0.00085 to 0.012, without a custom
beta array or zero-terminal-SNR rescaling). An omitted field takes the
default for the declared class. The scheduler config accepts Python's bare `NaN`,
`Infinity`, and `-Infinity` values in ignored inference settings. Training
fields still have to match the native schedule.

SD 2.x requires linear UNet attention projections, a full VAE and a
1,024-wide, 23-layer OpenCLIP ViT-H/14 export. The encoder requires no
text projection. The native conditioner stops after layer 22. Dart forwards `epsilon` or `v_prediction` to the runtime
as `prediction=eps` or `prediction=v`. Use a trusted export because a
mislabeled scheduler config can produce incorrect images. The SD 1.x,
SDXS 512-DS and SDXL Base recipes require epsilon.

The runtime uses its built-in tokenizer and ignores the directory's tokenizer,
safety checker and `text_encoder/config.json`, including `num_hidden_layers`.
An export that relies on a different layer count can produce different images
in Diffusers. For example, the runtime runs all 12 layers of an SD 1.x
encoder configured for 11.

Read `supportsLocalDiffusersDirectories` on the loaded engine. A runnable
consumer is `example/basic_app/bin/local_diffusers.dart`.

## Image editing

`ImageEditingRequest` accepts an owned copy of decoded row-major RGB bytes
and an optional one-channel binary mask. It leaves `ImageGenerationRequest`
and text-to-image defaults unchanged. The output matches input dimensions:
both axes must be multiples of 64 from 64 through 2048. The caller decodes
PNG/JPEG, applies orientation, resizes and composites alpha before submission.
No such transformations happen implicitly.

Check `(await engine.capabilities).supportsImageEditing` after loading. The
bounded recipe uses the pinned runtime (upstream `da52b0f`)
with a single SD 1.x or SD 2.x checkpoint that has an embedded full VAE.
The recipe supports macOS CPU and Metal, and Windows x64 and Linux x64 CPU
and Vulkan. The default Linux runtime bundle uses the Vulkan loader even on the
CPU. SD 1.5 and SD-Turbo are the measured checkpoints.

SDXL, SD 3.x, FLUX, Z-Image, Qwen-Image, other families, inpaint and Pix2Pix
checkpoints, tiny decoders, component overrides, mobile, Linux and Windows arm64, and
Web throw `LlamaUnsupportedException`. Editing
also refuses LoRA, VAE tiling, circular axes, hires fix, ControlNet, references
and previews.

```dart
final input = ImageEditingPixels.rgb(width: width, height: height, pixels: rgb);
final request = ImageEditingRequest(
  prompt: 'a colorful painting of a house',
  initialImage: input,
  strength: 0.75,
  mask: ImageEditingPixels.mask(width: width, height: height, pixels: binaryMask),
  steps: 4,
  guidanceScale: 1,
  seed: 42,
);
final result = await engine.generateImage(request);
```

A mask value of **255 edits** and **0 preserves the encoded latent**. Other
values are rejected; no implicit threshold is applied. Black output regions
need not equal the input bytes because full-VAE encode/decode is lossy and
convolutions cross mask boundaries. An omitted mask edits the whole image.
`strength` must be finite and in `(0, 1]`; higher values allow larger changes,
but step rounding can map nearby strengths to the same schedule. Sampling
progress reports the number of steps retained for the edit. At 1 the
runtime still encodes the input. This API does not load an inpainting-specific
model or guarantee exact pixel compositing.

Inputs copy their supplied bytes and return copies from `pixels`. They remain
owned through cancellation until the native call ends. Cancellation, concurrent
generation and disposal use the same rules as text-to-image. Reusing a session
for ordinary generation resets input/mask fields to native defaults. Load
a new engine when changing the checkpoint file, since editing uses the
embedded VAE evidence recorded at load.
Run `example/basic_app/bin/image_editing.dart` with a local full checkpoint;
it creates a decoded RGB fixture without a codec dependency.

## ControlNet

A ControlNet steers sampling toward a control map, such as Canny edges, a
depth map or a pose skeleton. Pass it as a component next to its base
checkpoint; its header gives it `ImageModelRole.controlNet`. It loads with
the model and stays loaded until `dispose`: requests cannot swap it, and
ordinary requests generate without it.

```dart
final engine = await ImageGenerationEngine.load(
  ImageGenerationModel(
    ModelSource.path('v1-5-pruned-emaonly.safetensors'),
    components: [
      ImageModelComponent.auto(
        ModelSource.path('control_v11p_sd15_canny.safetensors'),
      ),
    ],
  ),
  params: const ImageModelParams(
    device: ComputeDevice.cpu,
    flashAttention: false,
    vaeDirectConvolution: false,
  ),
);
if ((await engine.capabilities).supportsControlNet) {
  final result = await engine.generateImage(
    ControlNetImageGenerationRequest(
      prompt: 'a small wooden house in a green meadow',
      control: ImageControlNetCondition(
        image: ImageEditingPixels.rgb(width: 512, height: 512, pixels: edges),
        strength: 1,
      ),
      steps: 20,
      seed: 42,
    ),
  );
}
```

Both recipes use one checkpoint with its embedded full VAE and one ControlNet
in Safetensors or GGUF, with the pinned stable-diffusion-native runtime.
From v0.5.0-8, a generation that reads a ControlNet weight the runtime cannot
multiply or convert fails without ending the process. ControlNet I8 weights
remain supported.

| Recipe | Platform | Type |
| --- | --- | --- |
| SD 1.x with original-layout (lllyasviel) SD 1.x ControlNet | macOS CPU with flash attention and direct VAE convolution off | Omit `type` |
| SDXL Base with six-type SDXL ControlNet Union, including the xinsir Diffusers tensor layout | macOS arm64 CPU or Metal | Pass an explicit `ImageControlNetType` |

For Union, check `(await engine.capabilities).supportedControlNetTypes` and
set `type: ImageControlNetType.canny` on `ImageControlNetCondition` for a
Canny map. The six selectors are `openpose`, `depth`, `scribble`, `canny`,
`normal` and `segment`. The real-model measurement uses Canny steering
and an OpenPose selector control on the same pixels.
Omitting the type with Union or supplying one to ordinary SD 1.x throws
`LlamaUnsupportedException` before a task starts, even at strength zero.

Union measurements used the default kernel and placement options.
Explicit `flashAttention` or `vaeDirectConvolution` overrides,
`textEncoderOnCpu`, `vaeOnCpu` and `autoFit: false` remain unmeasured.
Keep the weight files fixed until the engine is disposed.

Incompatible checkpoints, ordinary SDXL ControlNets, eight-type ProMax,
extra components and other devices throw `LlamaUnsupportedException` at load.
An explicit ControlNet role on a `.pth` file also fails because Dart cannot
verify its header. The runtime must confirm the loaded family and ControlNet.

The control image is the finished map: llamadart runs no edge, depth or pose
detector and does not resize it. Supply decoded RGB with the output's
dimensions, multiples of 64 from 64 through 2048; the request takes its size
from the image. `strength` scales the ControlNet's residuals from 0 (none) to
2, default 0.9. The image is copied and stays owned through cancellation.
When the runtime reports that the ControlNet pass failed, the task fails with
`LlamaInferenceException` instead of returning an image that ignored the
control. Run `example/basic_app/bin/image_controlnet.dart` with local files and append
`canny` for the six-type SDXL Union recipe.

## IP-Adapter image prompts

Use a full-VAE SD 1.5 checkpoint, a classic or Plus SD 1.5 IP-Adapter, and
a CLIP ViT-H/14 vision encoder. Pass either adapter in the same component
slot. The engine selects the guarded program from its header. Classic
requires stable-diffusion-native v0.5.0-7 or later. Plus requires
v0.5.0-9 or later and throws `LlamaUnsupportedException` on older runtimes.
Use Safetensors for the Plus adapter. Classic accepts Safetensors and GGUF.

Both variants admit macOS arm64 CPU and Metal and Linux and Windows x64
CPU and Vulkan. Classic passed on macOS arm64 CPU and Metal, Linux x64 CPU
and NVIDIA L4 Vulkan, and Windows x64 CPU and NVIDIA RTX 2080 (8 GB) Vulkan.
Plus passed on Apple M4 Max CPU and Metal, Linux x64 CPU and NVIDIA L4
Vulkan (driver 580.196.11), and Windows x64 CPU and NVIDIA RTX 2080 (8 GB)
Vulkan (driver 621.47) on `fa0a8c069`. Active exit during Plus was checked
on Mac only. CPU generation is slow.
Check `supportsIpAdapter` on the loaded engine for the adapter you supplied.

```dart
final engine = await ImageGenerationEngine.load(
  ImageGenerationModel(
    ModelSource.path(checkpointPath),
    components: [
      ImageModelComponent.auto(ModelSource.path(adapterPath)),
      ImageModelComponent.auto(ModelSource.path(visionEncoderPath)),
    ],
  ),
);
try {
  if ((await engine.capabilities).supportsIpAdapter) {
    final result = await engine.generateImage(
      IpAdapterImageGenerationRequest(
        prompt: 'a lighthouse',
        ipAdapter: ImageIpAdapterCondition(
          image: ImageIpAdapterPixels.rgb(
            width: referenceWidth,
            height: referenceHeight,
            pixels: referenceRgb,
          ),
          strength: 0.8,
        ),
        seed: 42,
      ),
    );
    await savePng(result.images.single.toPng());
  }
} finally {
  await engine.dispose();
}
```

Supply decoded, alpha-composited RGB. Each reference side can be 1–4096
pixels. Native preprocessing center-crops aspect ratios beyond 4:1. Output
sides must be multiples of 64 from 64 to 2048. Strength ranges from 0 to 2.
Zero still validates the adapter and encoder and produces the same bytes as
the equivalent plain request. The runtime reads the two weights on first
conditioned generation and may keep them until disposal.

FaceID, other model families or vision encoders, extra weight
components, and nonqualified hosts throw `LlamaUnsupportedException`.
Editing, ControlNet, LoRA, hires fix, VAE tiling, circular axes, custom
sigmas, previews and flow shift cannot be combined with a conditioned
request.

See the [runnable example](https://github.com/leehack/llamadart/blob/main/example/basic_app/bin/image_ip_adapter.dart)
and [qualification recipe](https://github.com/leehack/llamadart/blob/main/doc/image_ip_adapter.md).

## LoRA adapters

A LoRA adapter changes the model's weights for the requests that apply it,
such as LCM-LoRA, which samples in four steps. Adapters load with the model,
each under an id; a `LoraImageGenerationRequest` names the ones to apply and
their scales. Other requests generate without them.

```dart
final engine = await ImageGenerationEngine.load(
  ImageGenerationModel(
    ModelSource.path('v1-5-pruned-emaonly.safetensors'),
    loras: [
      ImageLoraAdapter(
        ModelSource.path('lcm-lora-sdv1-5.safetensors'),
        id: 'lcm',
      ),
    ],
  ),
  params: const ImageModelParams(device: ComputeDevice.cpu),
);
if ((await engine.capabilities).supportsLoras) {
  final result = await engine.generateImage(
    const LoraImageGenerationRequest(
      prompt: 'a red apple on a wooden table',
      loras: [ImageLoraWeight('lcm', 1)],
      steps: 4,
      guidanceScale: 1,
      sampler: ImageGenerationSampler.lcm,
    ),
  );
}
```

The pinned stable-diffusion-native runtime (`v0.5.0-9`) supports this recipe
on macOS arm64 (CPU or Metal) and Linux or Windows x64 (CPU or Vulkan).
Windows Vulkan qualification used v0.5.0-6 on an NVIDIA L4. LoRA on Windows
with v0.5.0-8 and on AMD or Intel GPUs remains unverified.
`ComputeDevice.auto` selects the runtime's first GPU when available, otherwise
CPU. Pass `ComputeDevice.cpu` to select CPU explicitly.
Use a single SD 1.x checkpoint with its embedded full VAE and at most eight
plain LoRA adapters (`lora_up`/`lora_down` or `lora_A`/`lora_B` tensors) in
Safetensors or GGUF, including plain convolutional LoCon. Loading
LoHa, LoKr, DoRA, Tucker LoCon (`lora_mid`), or full-difference adapters throws
`LlamaUnsupportedException`, as do unsupported families, components,
platforms and devices. Qualification used SD 1.5 `v1-5-pruned-emaonly` with
`latent-consistency/lcm-lora-sdv1-5`.

Adapters apply in the order of `ImageGenerationModel.loras`, whatever the
request's order. A scale is any finite number; 0 applies an adapter with no
effect. A request that names an id the model did not load, or an id twice,
throws `LlamaImageGenerationException` before a task starts. An adapter that
applies no tensor to the model fails the task with `LlamaImageLoraException`,
whose `loraId` names it when the runtime does; the model stays loaded. One
that matches only some weights, as an adapter for another SD family can,
applies the supported weights it matches. With adapters,
`ModelLoadOptions.sha256` cannot be set.

From v0.5.0-8, the same exception reports an active LoRA weight the runtime
cannot multiply or convert, including integer weights, GGUF F64, `q8_1`
and `q8_K`. The engine stays usable. The native diagnostic identifies the
tensor and its type. Unused integer tensors and integer `alpha` or `scale`
values remain valid.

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

Run `example/basic_app/bin/image_lora.dart` with local files. Append `gpu` to
use Metal or Vulkan, or `auto` to use the runtime's default backend.

## Hires fix

A hires fix generates at the model's native size, enlarges the result and
samples it again at the larger size, which adds detail an enlarged image
lacks while keeping the first pass's composition. Both passes run in one
native generation.

```dart
final engine = await ImageGenerationEngine.load(
  ImageGenerationModel(ModelSource.path('sd_turbo-f16-q8_0.gguf')),
  params: const ImageModelParams(
    device: ComputeDevice.gpu,
    flashAttention: false,
    vaeDirectConvolution: false,
  ),
);
if ((await engine.capabilities).supportsHiresFix) {
  final result = await engine.generateImage(
    const HiresFixImageGenerationRequest(
      prompt: 'a red fox sitting in a snowy forest, photograph',
      negativePrompt: 'blurry',
      width: 512,
      height: 512,
      steps: 2,
      guidanceScale: 1,
      seed: 42,
      hiresFix: ImageHiresFix.scale(1.5, steps: 2, denoisingStrength: 0.5),
    ),
  );
  // result.images.single is 768x768.
}
```

The request's `width` and `height` are the first pass. Give the final size
as a `scale` (`ImageHiresFix.scale`, above 1 and at most 2) or as a `width`
and `height` (`ImageHiresFix.size`), never both:

- Every first-pass and final side is a multiple of 64; nothing is rounded,
  so a scale whose result is not a multiple of 64 is rejected.
- Each final side is at least the first-pass side and at most twice it, and
  the final image is larger than the first pass and at most 1024x1024.
- A request makes at most 4 images. Image `i` uses seed `seed + i` in both
  passes.
- `steps` (1 to 150) defaults to the first pass's steps. The second pass runs
  exactly this many steps from the end of a schedule of
  `steps / denoisingStrength` steps.
- `denoisingStrength` (0.05 to 1, default 0.7) is how much noise the second
  pass adds; lower values keep more of the first pass.
- `upscaler` is `ImageHiresUpscaler.latent`: bilinear interpolation of the
  latent before it is decoded, with no extra model. Model-based upscalers
  are not offered.

Out-of-range values throw `LlamaImageGenerationException` before the task
starts. The bounded recipe requires stable-diffusion-native `v0.5.0`
(upstream `da52b0f`) on macOS with `ComputeDevice.cpu` or Metal, and a
native-detected SD 1.x or SD 2.x checkpoint with its embedded full VAE and no
component overrides. Other families, decoders, hosts and devices report
`supportsHiresFix: false`, and a hires-fix request throws
`LlamaUnsupportedException`. The request type cannot carry image editing,
ControlNet, VAE tiling or circular axes. The v0.5.0 qualification used SD-Turbo.

Progress reports both passes: `ImageGenerationProgressEvent.pass` is 0 for
the first pass and 1 for the second, with `passCount` 2 and the second
pass's own step total, then decoding follows. Cancelling stops the
generation before the next step of either pass, or between them, and returns
no images: a cancelled or failed second pass never returns first-pass images.
The second pass needs the memory and time of an ordinary generation at the
final size. An explicit native out-of-memory status fails the task with
`LlamaImageOutOfMemoryException`. Reduce the final dimensions or turn off
hires fix before retrying. When the runtime returns images that do not have
the final size, the task fails with `LlamaInferenceException`. Run
`example/basic_app/bin/image_hires_fix.dart` with a local checkpoint.

## Reference image editing

FLUX.2 [klein] 4B takes one to four ordered RGB references on macOS arm64
Metal. One- and two-reference edits matched the native oracle at 512×512
with stable-diffusion-native v0.5.0-7. Load the distilled 4B transformer,
Qwen3-4B text encoder and standard 32-channel FLUX.2 Safetensors VAE.
The VAE encodes each reference, and the transformer attends to them in
order at each sampling step. This recipe needs no vision encoder.

Linux and Windows x64 Vulkan admit the same GPU recipe with
stable-diffusion-native v0.5.0-8 or later. The 512×512 suite passed on the
NVIDIA L4 on Linux and RTX 2080 on Windows. AMD, Intel and integrated
Vulkan GPUs are admitted and untested.

```dart
final engine = await ImageGenerationEngine.load(
  ImageGenerationModel(
    ModelSource.path('flux-2-klein-4b-Q4_0.gguf'),
    components: [
      ImageModelComponent.auto(ModelSource.path('Qwen3-4B-Q4_K_M.gguf')),
      ImageModelComponent.auto(ModelSource.path('flux2-vae.safetensors')),
    ],
  ),
  params: const ImageModelParams(device: ComputeDevice.gpu, threads: 2),
);
try {
  const recipe = ImageReferenceEditingRecipe.flux2Klein;
  final caps = await engine.capabilities;
  if (caps.supportedReferenceEditingRecipes.contains(recipe)) {
    final result = await engine.generateImage(
      ReferenceImageEditingRequest(
        prompt: 'Change the red circle to blue.',
        recipe: recipe,
        references: [
          ImageEditingPixels.rgb(width: 512, height: 512, pixels: rgb),
        ],
        steps: 4,
        guidanceScale: 1,
        seed: 42,
      ),
    );
    // result.images.single is 512x512.
  }
} finally {
  await engine.dispose();
}
```

- The output and all references share one size. Each side is a multiple
  of 64 and the area is at most 1024×1024 pixels. Decode, crop and resize
  before creating the request. Masks are refused.
- The request copies references in order and owns them until the native
  call ends, including after cancellation.
- Changing reference order or using three or more references can duplicate
  or drop subjects. In the Vulkan runs, reversing two inputs produced two
  red circles, and the three-reference edit dropped the blue square.
- Pass `steps: 4` and `guidanceScale: 1` for distilled 4B. Omitting guidance
  uses the generic default of 7. Leave sampler and scheduler unset for
  native Euler and the FLUX.2 schedule.
- Headers for Base 4B look the same as distilled 4B. Only distilled 4B was
  measured for editing. GGUF and small-decoder VAEs keep their text-to-image
  loading behavior. Reference editing requires the standard Safetensors
  VAE with its encoder.

Bad reference dimensions throw `LlamaImageGenerationException`. Unqualified
recipes and requests that combine references with image editing, ControlNet,
a hires fix, VAE tiling, circular axes, IP-Adapter, previews, custom sigmas
or LoRA throw `LlamaUnsupportedException` before generation starts.

FLUX.1 Kontext [dev] took one reference on the historical v0.3.0-1 Metal
runtime with its guidance embedder, 64-wide patch input, 16-channel VAE,
CLIP-L and T5-XXL. Its header looks like FLUX.1 [dev], where a reference
does not steer the output as an edit. Kontext remains disabled on the
current runtime pending requalification. The original fixture, the FLUX.1
[dev] Non-Commercial License and the FLUX.2 measurements are documented in
the [reference editing qualification](https://github.com/leehack/llamadart/blob/main/doc/image_reference_editing.md).
Run `example/basic_app/bin/image_reference_editing.dart` with the local
FLUX.2 klein components.
