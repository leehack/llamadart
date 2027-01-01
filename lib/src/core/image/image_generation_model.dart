import '../models/model_source.dart';
import 'image_lora.dart';
import 'local_diffusers_model.dart';
import 'local_image_set_model.dart';

/// Runtime role of an image-model file.
///
/// `ImageGenerationEngine.load` detects each file's role from its header;
/// set one with [ImageModelComponent.new] only for a file it cannot
/// classify. Load errors also name files by role. Roles may be added; include
/// a default case in switches.
enum ImageModelRole {
  /// A full checkpoint: diffusion weights, usually with their VAE and text
  /// encoders, such as SD 1.x, 2.x, SDXL or SD 3.5 Medium single files.
  checkpoint,

  /// Standalone diffusion weights (UNet or transformer) of a split model.
  diffusionModel,

  /// A VAE.
  vae,

  /// A tiny autoencoder (TAESD), which replaces the VAE decoder for faster,
  /// lower-memory decoding at a small quality cost.
  taesd,

  /// A CLIP-L text encoder (or SD 2.x's OpenCLIP-H).
  clipL,

  /// A CLIP-G text encoder.
  clipG,

  /// A T5-XXL text encoder.
  t5xxl,

  /// A language-model text encoder, such as Qwen3-4B for Z-Image.
  llm,

  /// A ControlNet, which steers sampling toward the control image of a
  /// `ControlNetImageGenerationRequest`. It loads with the model and stays
  /// loaded until disposal; requests cannot swap it. Only the bounded recipe
  /// that `ControlNetImageGenerationRequest` describes loads one.
  controlNet,

  /// A CLIP ViT-H/14 vision encoder paired with [ipAdapter].
  clipVision,

  /// Classic or Plus SD 1.5 IP-Adapter weights paired with [clipVision].
  ipAdapter,
}

/// A file of an image model besides its main file.
class ImageModelComponent {
  /// Where the file comes from.
  final ModelSource source;

  /// The role the caller set, or `null` to detect it from the file.
  final ImageModelRole? role;

  /// A file whose role is detected from its header.
  const ImageModelComponent.auto(this.source) : role = null;

  /// A file in [role], for a file the header check cannot classify, such as
  /// a `.ckpt` file, or to choose between layouts it cannot tell apart.
  const ImageModelComponent(this.source, {required ImageModelRole this.role});
}

/// An image-generation model: a main file and the other files it needs.
///
/// Compatible GGUF and Safetensors files load directly and can be mixed;
/// Safetensors does not need conversion to GGUF. Detection reads contents,
/// not filename extensions. A compatible PyTorch `.ckpt`, `.pth` or `.pt`
/// state-dict file needs an explicit [role] (or a component's role); this
/// forwards it to the native loader, not a conversion or compatibility check.
/// Real PyTorch checkpoint qualification remains incomplete. Individual local sources
/// must be regular files. [ImageGenerationModel.localSafetensorsSet] opts into
/// the bounded complete-checkpoint set contract. Use
/// [ImageGenerationModel.localDiffusersDirectory] for supported Diffusers
/// layouts.
/// Leave [ModelSource.format] unset for image files. A recognized container
/// and role do not establish architecture, dtype or device compatibility.
///
/// Each file is a `ModelSource` (local path, HTTP(S) URL or Hugging Face
/// file) that `ImageGenerationEngine.load` downloads if needed and then
/// assigns to its runtime role from its header, so files can be listed in
/// any order. The set needs one file with diffusion weights: a checkpoint or
/// a split model's diffusion model, plus its VAE, tiny autoencoder and text
/// encoders.
///
/// ```dart
/// final flux = ImageGenerationModel(
///   ModelSource.path('flux1-schnell-Q4_0.gguf'),
///   components: [
///     ImageModelComponent.auto(ModelSource.path('ae.safetensors')),
///     ImageModelComponent.auto(ModelSource.path('clip_l-Q8_0.gguf')),
///     ImageModelComponent.auto(ModelSource.path('t5xxl-Q8_0.gguf')),
///   ],
/// );
/// ```
///
/// Building a model does no network or file access.
class ImageGenerationModel {
  /// A verified local complete-checkpoint Safetensors index and its shards.
  ///
  /// [path] is a directory containing `model.safetensors.index.json`, or
  /// that index itself. [sha256] must identify the index and every adjacent
  /// shard by canonical numbered basename. Shards must be the complete
  /// contiguous `model-00001-of-000NN.safetensors` set, with N from 1..16. Remote sources, Diffusers component layouts,
  /// symlinks, extra shards/indexes and ambiguous mappings are rejected.
  /// The bounded recipe is the qualified SD-Turbo F16/F32 tensor layout on
  /// macOS CPU with the pinned stable_diffusion runtime and both flash
  /// attention and direct VAE convolution off. Other layouts/dtypes/devices are unsupported.
  ///
  /// [cacheDirectory] must be app-private and dedicated to owned sets. Files
  /// are copied and hash-verified before atomic cache publication; original
  /// contents may change after copying. Source topology must remain stable
  /// during resolution. Published cache files must not be modified or removed
  /// while any engine uses them; remove this cache only after disposal.
  /// Cache reuse re-verifies every file. Failed/cancelled staging is removed;
  /// a complete published set remains cached. This does no network access.
  /// Only cancellation from `ModelLoadOptions` applies; per-file identities
  /// replace its single checksum and this factory owns its cache location.
  /// Building the model performs no IO and adds no legacy interface member.
  factory ImageGenerationModel.localSafetensorsSet(
    String path, {
    required Map<String, String> sha256,
    required String cacheDirectory,
  }) = LocalImageSetModel;

  /// A text-to-image Diffusers directory for SD 1.x, SD 2.x, SDXS 512-DS
  /// or SDXL Base.
  ///
  /// Requires the qualified native runtime on macOS arm64 (CPU or Metal),
  /// Linux x64 (CPU or Vulkan), or Windows x64 (CPU or Vulkan).
  /// SDXL Base uses `StableDiffusionXLPipeline` and requires
  /// stable-diffusion-native v0.5.0-3 or later. For SDXL Base, request
  /// `width: 1024, height: 1024` for the model's native resolution.
  /// Supply a regular directory with `model_index.json`,
  /// `scheduler/scheduler_config.json` and unsharded
  /// Safetensors weights at `unet/diffusion_pytorch_model.safetensors`,
  /// `vae/diffusion_pytorch_model.safetensors` and
  /// `text_encoder/model.safetensors`. SDXL Base also requires
  /// `text_encoder_2/model.safetensors`. A component with no canonical
  /// directory entry can use the corresponding `.fp16.safetensors` file,
  /// including alongside canonical files in other components. This requires
  /// stable-diffusion-native v0.5.0-4 or later. Older runtimes refuse directories
  /// that need the fallback. When the fallback is selected, an
  /// unused canonical shard index in that component is allowed. Sharded
  /// weights, other variant-only layouts and remote sources are refused.
  /// The root, component directories and active files must be symlink-free.
  ///
  /// When supplied, [sha256] identifies all five files (six for SDXL Base)
  /// by their exact active relative paths, using 64 hexadecimal digits per
  /// SHA-256 digest. Without it, headers are checked but a mix of same-layout
  /// weights may be undetectable.
  /// The scheduler config must match the native scaled-linear training
  /// schedule. SD 2.x accepts epsilon or v-prediction as declared by the
  /// export. Other families require epsilon. Use the export's native image
  /// size, such as 768×768 for 768-pixel SD 2.x exports. The request selects
  /// the sampler. The built-in tokenizer requires 49,408 rows per CLIP table.
  ///
  /// The directory is used in place. Keep its contents and layout immutable
  /// from the start of loading until the engine is disposed. Construction
  /// performs no I/O. Only cancellation from `ModelLoadOptions` applies.
  factory ImageGenerationModel.localDiffusersDirectory(
    String path, {
    Map<String, String>? sha256,
  }) = LocalDiffusersModel;

  /// The main file, usually the checkpoint or diffusion model.
  final ModelSource source;

  /// The role the caller set for [source], or `null` to detect it.
  final ImageModelRole? role;

  /// The other files.
  final List<ImageModelComponent> components;

  /// Largest accepted number of [loras].
  static const int maxLoras = 8;

  /// LoRA adapters that requests can apply by id, in the order they apply.
  ///
  /// They load with the model, so a generation never downloads one. A
  /// `LoraImageGenerationRequest` applies the ones it names, in this order
  /// whatever the request's order; any other request generates without
  /// adapters, as a model without [loras] does. Every
  /// adapter a request names must apply at least one tensor to the model:
  /// one that applies none (it cannot be read, has no LoRA tensors, or
  /// matches no weight of the model) fails the generation with a
  /// `LlamaImageLoraException` naming its id, where stable-diffusion.cpp
  /// would warn and generate without it. An adapter can match only some
  /// weights. From stable-diffusion-native v0.5.0-8, an active adapter weight
  /// with an unsupported tensor type also fails with `LlamaImageLoraException`.
  ///
  /// With adapters the load reads several files, so `ModelLoadOptions.sha256`
  /// (one file only) cannot be set; duplicate adapter files are found by
  /// their path.
  ///
  /// The supported recipe is an SD 1.x checkpoint with its embedded full VAE
  /// and no other component, on macOS arm64 (CPU or Metal), Linux x64 or
  /// Windows x64 (CPU or Vulkan). `ComputeDevice.auto` selects the runtime's
  /// first GPU when available and CPU otherwise.
  /// Use at most [maxLoras] plain LoRA adapters with unique ids and
  /// files. Plain adapters use `lora_up`/`lora_down` or `lora_A`/`lora_B`
  /// tensors, including plain convolutional LoCon.
  ///
  /// `ImageGenerationEngine.load` throws `LlamaUnsupportedException` for
  /// unsupported recipes or adapter kinds such as LoHa, LoKr, DoRA, Tucker
  /// LoCon (`lora_mid`), and full-difference adapters. It throws
  /// `LlamaImageGenerationException` for an invalid adapter count or id, or
  /// a file listed more than once, and `LlamaModelException` for missing,
  /// unreadable, or non-LoRA adapter files.
  final List<ImageLoraAdapter> loras;

  /// Creates a model from its main [source] and other [components]. Set
  /// [role] only when the header check cannot classify [source].
  const ImageGenerationModel(
    this.source, {
    this.role,
    this.components = const <ImageModelComponent>[],
    this.loras = const <ImageLoraAdapter>[],
  });
}

/// Sampling method of a generation.
///
/// A subset of stable-diffusion.cpp's samplers. When the request leaves it
/// unset, the runtime picks the model's default: Euler for
/// transformer models such as SD 3.5, FLUX and Z-Image, and Euler ancestral
/// for UNet models such as SD 1.x, 2.x and SDXL.
enum ImageGenerationSampler {
  /// Euler.
  euler,

  /// Euler ancestral, which adds fresh noise every step.
  eulerAncestral,

  /// DPM++ 2M.
  dpmpp2m,

  /// Latent consistency model sampling, for LCM-distilled checkpoints.
  lcm,

  /// Stochastic DPM++ 2M SDE for native SD 1.x, SD 2.x, SDXS and SDXL UNets.
  /// Load a new engine when changing model families.
  dpmpp2mSde,

  /// Heun's second-order solver, with up to two denoising evaluations per step.
  /// Available on compatible native models only.
  heun,

  /// RES multistep, a second-order solver for compatible native models.
  resMultistep,
}

/// Noise schedule of a generation.
///
/// A subset of stable-diffusion.cpp's schedulers. When the request leaves it
/// unset, the runtime picks the default for the model and sampler.
enum ImageGenerationScheduler {
  /// The model's discrete training schedule.
  discrete,

  /// Karras et al. (2022) noise levels. One-step native sampling requires
  /// stable-diffusion-native v0.5.0-5 or later.
  karras,

  /// Uniform in sigma, as SDXL-Lightning's model card recommends.
  sgmUniform,

  /// Evenly spaced training timesteps.
  simple,

  /// NVIDIA Align Your Steps, tuned for multi-step SD 1.x and SDXL inference.
  /// Requires stable-diffusion-native v0.5.0-1 or later and an SD 1.x
  /// (including SDXS 512-DS) or SDXL model.
  ays,

  /// Beta noise schedule (alpha and beta both 0.6) for compatible native models.
  beta,
}
