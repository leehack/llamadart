@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_params.dart';
import 'package:llamadart/src/core/image/image_control_net_request.dart';
import 'package:llamadart/src/core/image/image_editing_request.dart';
import 'package:llamadart/src/core/image/image_generation_driver.dart';
import 'package:llamadart/src/core/image/image_generation_model.dart';
import 'package:llamadart/src/core/image/image_generation_request.dart';
import 'package:llamadart/src/core/image/image_hires_fix_request.dart';
import 'package:test/test.dart';

import '../../../support/fake_stable_diffusion_runtime.dart';

void main() {
  test('IP-Adapter selectors mirror plain SD 1.x defaults', () {
    const defaults = {
      null: ('euler_a', 'discrete', 1.0),
      ImageGenerationSampler.euler: ('euler', 'discrete', 0.0),
      ImageGenerationSampler.eulerAncestral: ('euler_a', 'discrete', 1.0),
      ImageGenerationSampler.dpmpp2m: ('dpm++2m', 'discrete', 0.0),
      ImageGenerationSampler.lcm: ('lcm', 'lcm', 0.0),
      ImageGenerationSampler.dpmpp2mSde: ('dpm++2m_sde', 'discrete', 1.0),
      ImageGenerationSampler.heun: ('heun', 'discrete', 0.0),
      ImageGenerationSampler.resMultistep: ('res_multistep', 'discrete', 0.0),
    };
    expect(
      defaults.keys,
      unorderedEquals([null, ...ImageGenerationSampler.values]),
    );
    for (final MapEntry(key: sampler, value: (method, scheduler, eta))
        in defaults.entries) {
      expect(stableDiffusionIpAdapterSampling(sampler, null), (
        method,
        scheduler,
        eta,
      ));
      expect(
        stableDiffusionIpAdapterSampling(
          sampler,
          ImageGenerationScheduler.karras,
        ),
        (method, 'karras', eta),
      );
    }
  });

  test('writes context paths, explicit kernel modes, and placement', () {
    final options = RecordingStableDiffusionOptions();
    applyStableDiffusionContextParams(
      options,
      const ImageGenerationSessionConfig(
        files: {
          'model': '/m/checkpoint',
          'diffusionModel': '/m/diffusion',
          'vae': '/m/vae',
          'taesd': '/m/taesd',
          'clipL': '/m/clip_l',
          'clipG': '/m/clip_g',
          't5xxl': '/m/t5',
          'llm': '/m/llm',
          'controlNet': '/m/control',
        },
        backend: 'gpu,te=cpu,vae=cpu',
        maxGpuMemoryGiB: 12,
        threads: 4,
        conditioningCacheSize: 0,
        flashAttention: true,
        vaeDirectConvolution: true,
      ),
    );
    expect(options.values, {
      'model_path': '/m/checkpoint',
      'diffusion_model_path': '/m/diffusion',
      'vae_path': '/m/vae',
      'taesd_path': '/m/taesd',
      'clip_l_path': '/m/clip_l',
      'clip_g_path': '/m/clip_g',
      't5xxl_path': '/m/t5',
      'llm_path': '/m/llm',
      'control_net_path': '/m/control',
      'backend': 'gpu,te=cpu,vae=cpu',
      'max_vram': '12',
      'n_threads': 4,
      'conditioning_cache_size': 0,
      'diffusion_flash_attn': true,
      'vae_conv_direct': true,
      'flash_attn_mode': 'off,diffusion=on',
      'conv_direct_mode': 'off,vae=on',
      'auto_fit': true,
      'eager_load': true,
      'batched_cfg': false,
    });
  });

  for (final prediction in ['eps', 'v']) {
    test('writes $prediction prediction to context options', () {
      final options = RecordingStableDiffusionOptions();
      applyStableDiffusionContextParams(
        options,
        ImageGenerationSessionConfig(
          files: const {},
          backend: null,
          threads: 0,
          prediction: prediction,
        ),
      );
      expect(options.values['prediction'], prediction);
    });
  }

  test('leaves the unconfigured context options at native defaults', () {
    final options = RecordingStableDiffusionOptions();
    applyStableDiffusionContextParams(
      options,
      const ImageGenerationSessionConfig(
        files: {},
        backend: null,
        threads: 0,
        autoFit: false,
      ),
    );
    expect(options.values, {
      'diffusion_flash_attn': false,
      'vae_conv_direct': false,
      'eager_load': true,
      'batched_cfg': false,
      'flash_attn_mode': 'off',
      'conv_direct_mode': 'off',
      'auto_fit': false,
    });
  });

  test('leaves the default sampler, scheduler and flow shift unset', () {
    final options = RecordingStableDiffusionOptions();
    applyStableDiffusionGenerationParams(
      options,
      const ImageGenerationSessionRequest(
        prompt: r'a <image:1> and \<image:2> and \\<image:',
        negativePrompt: 'no <image:',
        width: 128,
        height: 192,
        steps: 3,
        guidanceScale: 1.25,
        seed: -1,
        count: 2,
      ),
    );
    expect(options.values, {
      'prompt': r'a \<image:1> and \<image:2> and \\\<image:',
      'negative_prompt': r'no \<image:',
      'width': 128,
      'height': 192,
      'sample.steps': 3,
      'sample.guidance.txt_cfg': 1.25,
      'seed': -1,
      'batch_count': 2,
      'circular_x': false,
      'circular_y': false,
    });
  });

  test('writes custom sigmas instead of native step and scheduler options', () {
    final options = RecordingStableDiffusionOptions();
    applyStableDiffusionGenerationParams(
      options,
      const ImageGenerationSessionRequest(
        prompt: 'prompt',
        negativePrompt: '',
        width: 128,
        height: 192,
        steps: 2,
        guidanceScale: 1,
        seed: 4,
        count: 1,
        sigmas: [2, 0.75, 0],
        sampler: ImageGenerationSampler.euler,
        scheduler: ImageGenerationScheduler.discrete,
        flowShift: 2,
      ),
    );
    expect(options.values, {
      'prompt': 'prompt',
      'negative_prompt': '',
      'width': 128,
      'height': 192,
      'sample.sigmas': [2.0, 0.75, 0.0],
      'sample.guidance.txt_cfg': 1.0,
      'seed': 4,
      'batch_count': 1,
      'circular_x': false,
      'circular_y': false,
      'sample.method': 'euler',
    });
  });

  test(
    'writes the exact native Union selector and leaves an unset type out',
    () {
      final rgb = ImageEditingPixels.rgb(
        width: 64,
        height: 64,
        pixels: Uint8List(64 * 64 * 3),
      );
      const wireNames = {
        ImageControlNetType.openpose: 'openpose',
        ImageControlNetType.depth: 'depth',
        ImageControlNetType.scribble: 'scribble',
        ImageControlNetType.canny: 'canny',
        ImageControlNetType.normal: 'normal',
        ImageControlNetType.segment: 'segment',
        null: null,
      };
      expect(
        ImageControlNetType.values,
        unorderedEquals(wireNames.keys.nonNulls),
      );
      for (final MapEntry(key: type, value: wire) in wireNames.entries) {
        final options = RecordingStableDiffusionOptions();
        applyStableDiffusionGenerationParams(
          options,
          ImageGenerationSessionRequest(
            prompt: '',
            negativePrompt: '',
            width: 64,
            height: 64,
            steps: 1,
            guidanceScale: 1,
            seed: 0,
            count: 1,
            controlImage: rgb,
            controlStrength: 1,
            controlType: type,
          ),
        );
        expect(options.values['control_type'], wire);
        expect(options.values.containsKey('control_type'), wire != null);
      }
    },
  );

  test('writes the typed image options and uses explicit hires dimensions', () {
    final options = RecordingStableDiffusionOptions();
    final rgb = ImageEditingPixels.rgb(
      width: 64,
      height: 64,
      pixels: Uint8List(64 * 64 * 3),
    );
    final mask = ImageEditingPixels.mask(
      width: 64,
      height: 64,
      pixels: Uint8List(64 * 64),
    );
    const lora = ImageGenerationSessionLora(
      id: 'style',
      path: '/m/style',
      scale: 0.5,
    );
    applyStableDiffusionGenerationParams(
      options,
      ImageGenerationSessionRequest(
        prompt: 'prompt',
        negativePrompt: '',
        width: 128,
        height: 192,
        steps: 3,
        guidanceScale: 1.25,
        seed: 4,
        count: 1,
        initialImage: rgb,
        mask: mask,
        strength: 0.75,
        controlImage: rgb,
        controlStrength: 0.9,
        references: [rgb],
        sampler: ImageGenerationSampler.eulerAncestral,
        scheduler: ImageGenerationScheduler.sgmUniform,
        flowShift: 3,
        hiresFix: const ImageGenerationSessionHiresFix(
          width: 256,
          height: 384,
          steps: 2,
          denoisingStrength: 0.55,
          upscaler: ImageHiresUpscaler.latent,
        ),
        loras: const [lora],
        vaeTiling: const ImageVaeTiling(
          tileWidth: 32,
          tileHeight: 64,
          overlap: 0.25,
        ),
        circularX: true,
      ),
    );
    expect(options.values, {
      'prompt': 'prompt',
      'negative_prompt': '',
      'width': 128,
      'height': 192,
      'sample.steps': 3,
      'sample.guidance.txt_cfg': 1.25,
      'seed': 4,
      'batch_count': 1,
      'circular_x': true,
      'circular_y': false,
      'init_image': rgb,
      'mask_image': mask,
      'strength': 0.75,
      'control_image': rgb,
      'control_strength': 0.9,
      'ref_images': [rgb],
      'sample.method': 'euler_a',
      'sample.scheduler': 'sgm_uniform',
      'sample.flow_shift': 3.0,
      'hires.enabled': true,
      'hires.upscaler': 'latent',
      'hires.target_width': 256,
      'hires.target_height': 384,
      'hires.steps': 2,
      'hires.denoising_strength': 0.55,
      'loras': [lora],
      'vae_tiling.enabled': true,
      'vae_tiling.tile_size_w': 32,
      'vae_tiling.tile_size_h': 64,
      'vae_tiling.target_overlap': 0.25,
      'vae_tiling.rel_size_w': 0.0,
      'vae_tiling.rel_size_h': 0.0,
    });
  });

  test('uses the native names for the public samplers and schedulers', () {
    expect(ImageGenerationSampler.values.map(stableDiffusionSampleMethod), [
      'euler',
      'euler_a',
      'dpm++2m',
      'lcm',
      'dpm++2m_sde',
      'heun',
      'res_multistep',
    ]);
    expect(ImageGenerationScheduler.values.map(stableDiffusionScheduler), [
      'discrete',
      'karras',
      'sgm_uniform',
      'simple',
      'ays',
      'beta',
    ]);
    expect(
      stableDiffusionFlashAttentionMode(all: true, diffusion: false),
      'off,te=on,clip_vision=on,vae=on,diffusion=on',
    );
    expect(
      stableDiffusionConvDirectMode(diffusion: true, vae: true),
      'off,diffusion=on,control_net=on,vae=on',
    );
  });
}
