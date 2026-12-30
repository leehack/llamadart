import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../core/exceptions.dart';
import '../../core/image/image_editing_request.dart';
import '../../core/image/image_generation_driver.dart';
import '../../core/image/image_generation_model.dart';
import '../../core/image/image_hires_fix_request.dart';
import 'stable_diffusion_bindings.dart' as sd;
import 'stable_diffusion_calls.dart';

/// Typed writes shared by the native options and recording tests.
abstract interface class StableDiffusionOptionSink {
  /// Applies a boolean option.
  void setBool(String key, bool value);

  /// Applies a 64-bit integer option.
  void setInt(String key, int value);

  /// Applies a floating-point option.
  void setFloat(String key, double value);

  /// Applies an array of floating-point values.
  void setFloats(String key, List<double> values);

  /// Applies a string option.
  void setString(String key, String value);

  /// Applies a decoded image or mask.
  void setImage(String key, ImageEditingPixels image);

  /// Applies reference images in recipe order.
  void setImages(String key, List<ImageEditingPixels> images);

  /// Applies LoRA adapters in request order.
  void setLoras(String key, List<ImageGenerationSessionLora> loras);
}

/// Applies the Dart config to fresh context options.
void applyStableDiffusionContextParams(
  StableDiffusionOptionSink options,
  ImageGenerationSessionConfig config,
) {
  const fileKeys = {
    'model': 'model_path',
    'diffusionModel': 'diffusion_model_path',
    'vae': 'vae_path',
    'taesd': 'taesd_path',
    'clipL': 'clip_l_path',
    'clipG': 'clip_g_path',
    't5xxl': 't5xxl_path',
    'llm': 'llm_path',
    'controlNet': 'control_net_path',
  };
  for (final MapEntry(key: role, value: key) in fileKeys.entries) {
    if (config.files[role] case final path?) {
      options.setString(key, path);
    }
  }
  if (config.prediction case final prediction?) {
    options.setString('prediction', prediction);
  }
  if (config.backend case final backend?) {
    options.setString('backend', backend);
  }
  options
    ..setBool('diffusion_flash_attn', config.flashAttention)
    ..setBool('vae_conv_direct', config.vaeDirectConvolution)
    // Auto-fit can keep weights in system memory, on another GPU, or on
    // Apple platforms on disk. Eager load still reads all resident weights.
    ..setBool('eager_load', true)
    // Batched CFG returns incorrect images on Metal (#2149).
    ..setBool('batched_cfg', false)
    ..setString(
      'flash_attn_mode',
      stableDiffusionFlashAttentionMode(
        all: false,
        diffusion: config.flashAttention,
      ),
    )
    ..setString(
      'conv_direct_mode',
      stableDiffusionConvDirectMode(
        diffusion: false,
        vae: config.vaeDirectConvolution,
      ),
    )
    ..setBool('auto_fit', config.autoFit);
  if (config.maxGpuMemoryGiB case final gib?) {
    options.setString('max_vram', '$gib');
  }
  if (config.conditioningCacheSize case final capacity?) {
    options.setInt('conditioning_cache_size', capacity);
  }
  if (config.threads > 0) {
    options.setInt('n_threads', config.threads);
  }
}

/// The `flash_attn_mode` the legacy `flash_attn` ([all]) and
/// `diffusion_flash_attn` ([diffusion]) flags selected before the runtime
/// added modes. ControlNet stays off, as it was with [all].
String stableDiffusionFlashAttentionMode({
  required bool all,
  required bool diffusion,
}) {
  if (all) return 'off,te=on,clip_vision=on,vae=on,diffusion=on';
  if (diffusion) return 'off,diffusion=on';
  return 'off';
}

/// The `conv_direct_mode` the legacy `diffusion_conv_direct` ([diffusion])
/// and `vae_conv_direct` ([vae]) flags selected before the runtime added
/// modes.
String stableDiffusionConvDirectMode({
  required bool diffusion,
  required bool vae,
}) => [
  'off',
  if (diffusion) 'diffusion=on,control_net=on',
  if (vae) 'vae=on',
].join(',');

/// Applies the request to fresh image options.
void applyStableDiffusionGenerationParams(
  StableDiffusionOptionSink options,
  ImageGenerationSessionRequest request,
) {
  options
    ..setString(
      'prompt',
      escapeStableDiffusionPromptImageMarkers(request.prompt),
    )
    ..setString(
      'negative_prompt',
      escapeStableDiffusionPromptImageMarkers(request.negativePrompt),
    )
    ..setInt('width', request.width)
    ..setInt('height', request.height)
    ..setInt('seed', request.seed)
    ..setInt('batch_count', request.count)
    ..setBool('circular_x', request.circularX)
    ..setBool('circular_y', request.circularY);
  final sigmas = request.sigmas;
  if (sigmas == null) {
    options.setInt('sample.steps', request.steps);
  } else {
    options.setFloats('sample.sigmas', sigmas);
  }
  options.setFloat('sample.guidance.txt_cfg', request.guidanceScale);
  if (request.initialImage case final image?) {
    options
      ..setImage('init_image', image)
      ..setFloat('strength', request.strength!);
    if (request.mask case final mask?) {
      options.setImage('mask_image', mask);
    }
  }
  if (request.controlImage case final control?) {
    options
      ..setImage('control_image', control)
      ..setFloat('control_strength', request.controlStrength!);
    if (request.controlType case final type?) {
      options.setString('control_type', type.name);
    }
  }
  if (request.references case final references?) {
    options.setImages('ref_images', references);
  }
  if (stableDiffusionSampleMethod(request.sampler) case final method?) {
    options.setString('sample.method', method);
  }
  if (sigmas == null) {
    if (stableDiffusionScheduler(request.scheduler) case final scheduler?) {
      options.setString('sample.scheduler', scheduler);
    }
    if (request.flowShift case final shift?) {
      options.setFloat('sample.flow_shift', shift);
    }
  }
  if (request.hiresFix case final hires?) {
    options
      ..setBool('hires.enabled', true)
      ..setString('hires.upscaler', switch (hires.upscaler) {
        ImageHiresUpscaler.latent => 'latent',
      })
      ..setInt('hires.target_width', hires.width)
      ..setInt('hires.target_height', hires.height)
      ..setInt('hires.steps', hires.steps)
      ..setFloat('hires.denoising_strength', hires.denoisingStrength);
  }
  if (request.loras.isNotEmpty) {
    options.setLoras('loras', request.loras);
  }
  if (request.vaeTiling case final tiling?) {
    options
      ..setBool('vae_tiling.enabled', true)
      ..setInt('vae_tiling.tile_size_w', tiling.tileWidth)
      ..setInt('vae_tiling.tile_size_h', tiling.tileHeight)
      ..setFloat('vae_tiling.target_overlap', tiling.overlap)
      ..setFloat('vae_tiling.rel_size_w', 0)
      ..setFloat('vae_tiling.rel_size_h', 0);
  }
}

/// Keeps every `<image:` prefix literal in the native prompt parser.
/// An odd number of backslashes keeps it as text, and the runtime removes
/// one backslash. Preserve existing escapes.
String escapeStableDiffusionPromptImageMarkers(String prompt) {
  const backslash = 0x5c;
  return prompt.replaceAllMapped('<image:', (match) {
    var start = match.start;
    while (start > 0 && prompt.codeUnitAt(start - 1) == backslash) {
      start--;
    }
    return (match.start - start).isEven ? r'\<image:' : '<image:';
  });
}

/// Native sampler name. Null leaves the model default in effect.
String? stableDiffusionSampleMethod(ImageGenerationSampler? sampler) =>
    switch (sampler) {
      null => null,
      ImageGenerationSampler.euler => 'euler',
      ImageGenerationSampler.eulerAncestral => 'euler_a',
      ImageGenerationSampler.dpmpp2m => 'dpm++2m',
      ImageGenerationSampler.lcm => 'lcm',
      ImageGenerationSampler.dpmpp2mSde => 'dpm++2m_sde',
      ImageGenerationSampler.heun => 'heun',
      ImageGenerationSampler.resMultistep => 'res_multistep',
    };

/// Native scheduler name. Null leaves the model default in effect.
String? stableDiffusionScheduler(ImageGenerationScheduler? scheduler) =>
    switch (scheduler) {
      null => null,
      ImageGenerationScheduler.discrete => 'discrete',
      ImageGenerationScheduler.karras => 'karras',
      ImageGenerationScheduler.sgmUniform => 'sgm_uniform',
      ImageGenerationScheduler.simple => 'simple',
      ImageGenerationScheduler.ays => 'ays',
      ImageGenerationScheduler.beta => 'beta',
    };

/// Sampling inputs the program needs explicitly for plain SD 1.x parity.
(String, String, double) stableDiffusionIpAdapterSampling(
  ImageGenerationSampler? sampler,
  ImageGenerationScheduler? scheduler,
) {
  // Mirrors the native SD 1.x generation defaults. Recheck on runtime repins.
  final method = stableDiffusionSampleMethod(sampler) ?? 'euler_a';
  final schedule =
      stableDiffusionScheduler(scheduler) ??
      (sampler == ImageGenerationSampler.lcm ? 'lcm' : 'discrete');
  final eta = switch (sampler) {
    null ||
    ImageGenerationSampler.eulerAncestral ||
    ImageGenerationSampler.dpmpp2mSde => 1.0,
    _ => 0.0,
  };
  return (method, schedule, eta);
}

/// Writes opaque native options that retain their inputs independently.
final class StableDiffusionNativeOptions implements StableDiffusionOptionSink {
  /// Borrows the option handle. The caller frees it after the native call.
  StableDiffusionNativeOptions(
    this._calls,
    this._options,
    this._arena, {
    required bool context,
  }) : _context = context;

  final StableDiffusionCalls _calls;
  final Pointer<sd.sd_opt_t> _options;
  final Allocator _arena;
  final bool _context;

  Pointer<Char> _text(String text) =>
      text.toNativeUtf8(allocator: _arena).cast();

  void _check(String key, int status) {
    if (status == sd.sd_status_t.SD_STATUS_OK.value) return;
    final name =
        sd.sd_status_t.values
            .where((value) => value.value == status)
            .firstOrNull
            ?.name ??
        'status $status';
    final message = 'stable_diffusion could not set $key ($name).';
    if (status == sd.sd_status_t.SD_STATUS_UNKNOWN_KEY.value ||
        status == sd.sd_status_t.SD_STATUS_UNSUPPORTED.value ||
        (status == sd.sd_status_t.SD_STATUS_INVALID_ARGUMENT.value &&
            (key == 'sample.method' ||
                key == 'sample.scheduler' ||
                key == 'control_type'))) {
      throw LlamaUnsupportedException(message);
    }
    if (_context) throw LlamaModelException(message);
    throw LlamaInferenceException(message);
  }

  @override
  void setBool(String key, bool value) =>
      _check(key, _calls.setBool(_options, _text(key), value));

  @override
  void setInt(String key, int value) =>
      _check(key, _calls.setInt(_options, _text(key), value));

  @override
  void setFloat(String key, double value) =>
      _check(key, _calls.setFloat(_options, _text(key), value));

  @override
  void setFloats(String key, List<double> values) {
    final set = _calls.setFloats;
    if (set == null) {
      throw LlamaUnsupportedException(
        'The stable_diffusion runtime cannot set $key without sd_opt_set_floats.',
      );
    }
    final buffer = _arena<Float>(values.length);
    buffer.asTypedList(values.length).setAll(0, values);
    _check(key, set(_options, _text(key), buffer, values.length));
  }

  @override
  void setString(String key, String value) =>
      _check(key, _calls.setString(_options, _text(key), _text(value)));

  @override
  void setImage(String key, ImageEditingPixels image) {
    final tensor = _tensor(key, image);
    try {
      _check(key, _calls.setTensor(_options, _text(key), tensor));
    } finally {
      _calls.tensorFree(tensor);
    }
  }

  @override
  void setImages(String key, List<ImageEditingPixels> images) {
    final tensors = _arena<Pointer<sd.sd_tensor_t>>(images.length);
    var created = 0;
    try {
      for (final image in images) {
        tensors[created] = _tensor(key, image);
        created++;
      }
      _check(key, _calls.setTensors(_options, _text(key), tensors, created));
    } finally {
      for (var i = 0; i < created; i++) {
        _calls.tensorFree(tensors[i]);
      }
    }
  }

  @override
  void setLoras(String key, List<ImageGenerationSessionLora> loras) {
    final values = _arena<sd.sd_lora_t>(loras.length);
    for (final (i, lora) in loras.indexed) {
      values[i]
        ..is_high_noise = false
        ..multiplier = lora.scale
        ..path = _text(lora.path);
    }
    _check(key, _calls.setLoras(_options, _text(key), values, loras.length));
  }

  Pointer<sd.sd_tensor_t> _tensor(String key, ImageEditingPixels image) =>
      createStableDiffusionImageTensor(
        _calls,
        _arena,
        key,
        width: image.width,
        height: image.height,
        channels: image.channels,
        pixels: image.pixels,
      );
}

/// Copies interleaved image bytes to a native tensor owned by the caller.
Pointer<sd.sd_tensor_t> createStableDiffusionImageTensor(
  StableDiffusionCalls calls,
  Allocator arena,
  String key, {
  required int width,
  required int height,
  required int channels,
  required Uint8List pixels,
}) {
  final shape = arena<Int64>(3)
    ..[0] = channels
    ..[1] = width
    ..[2] = height;
  final data = arena<Uint8>(pixels.length);
  data.asTypedList(pixels.length).setAll(0, pixels);
  final tensor = calls.tensorCreate(
    sd.SD_TENSOR_U8,
    3,
    shape,
    data.cast(),
    pixels.length,
  );
  if (tensor == nullptr) {
    throw LlamaInferenceException('stable_diffusion could not create $key.');
  }
  return tensor;
}
