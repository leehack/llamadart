import 'package:test/test.dart';

import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/image/image_generation_model.dart';
import 'package:llamadart/src/core/image/image_generation_request.dart';
import 'package:llamadart/src/core/image/image_generation_driver.dart';

void main() {
  test('pins the native model allowlists for every new selector', () {
    const ays = {
      'SD 1.x',
      'SD 1.x Inpaint',
      'Instruct-Pix2Pix',
      'SD 1.x Tiny UNet',
      'SDXS (512-DS)',
      'SDXL',
      'SDXL Inpaint',
      'SDXL Instruct-Pix2Pix',
      'SDXL (Vega)',
      'SDXL (SSD1B)',
    };
    const sde = {
      ...ays,
      'SD 2.x',
      'SD 2.x Inpaint',
      'SD 2.x Tiny UNet',
      'SDXS (09)',
    };
    const beta = {
      ...sde,
      'Anima',
      'Boogu Image',
      'Chroma',
      'Chroma Radiance',
      'Ernie Image',
      'Fibo-2.0',
      'Flex.2',
      'Flux',
      'Flux Control',
      'Flux Fill',
      'Flux.2',
      'Flux.2 klein',
      'Flux.3 Image Klein',
      'HiDream O1',
      'Ideogram 4',
      'Ideogram 4.6',
      'Iris-3B',
      'Krea2',
      'Lens',
      'LLaDA-Image',
      'Longcat-Image',
      'Mage Flow',
      'Ming-Image',
      'MOSS-Image',
      'Nucleus-Image',
      'Ovis Image',
      'P-H3-Image',
      'PixArt',
      'Qwen Image',
      'Qwen Image 2.1',
      'Qwen Image Layered',
      'SD3.x',
      'Z-Image',
      'Z-Image L2P',
    };
    const genericSamplers = {
      ...beta,
      'MiniMax-H3-Image',
      'MiniT2I',
      'SenseNova U1.5',
    };
    const families = {
      ...genericSamplers,
      'SeFi-Image',
      'PiD',
      'Future family',
      '',
    };
    const partialSigmaSupport = {
      'MiniMax-H3-Image',
      'MiniT2I',
      'SenseNova U1.5',
    };
    expect(
      {...families, 'SVD', 'ESRGAN'}.where(supportsImageCustomSigmasForModel),
      unorderedEquals(genericSamplers.difference(partialSigmaSupport)),
    );
    for (final family in partialSigmaSupport) {
      expect(
        supportedImageSamplersForModel(family),
        contains(ImageGenerationSampler.heun),
      );
      expect(
        supportsImageCustomSigmasForModel(family),
        isFalse,
        reason: family,
      );
    }
    for (final (sampler, expected) in [
      (ImageGenerationSampler.dpmpp2mSde, sde),
      (ImageGenerationSampler.heun, genericSamplers),
      (ImageGenerationSampler.resMultistep, genericSamplers),
    ]) {
      expect(
        families
            .where(
              (family) =>
                  supportedImageSamplersForModel(family).contains(sampler),
            )
            .toSet(),
        expected,
        reason: sampler.name,
      );
    }
    for (final (scheduler, expected) in [
      (ImageGenerationScheduler.ays, ays),
      (ImageGenerationScheduler.beta, beta),
    ]) {
      expect(
        families
            .where(
              (family) => supportedImageSchedulersForModel(
                family,
                guardsAys: true,
              ).contains(scheduler),
            )
            .toSet(),
        expected,
        reason: scheduler.name,
      );
    }
  });

  test(
    'circular recipe requires native family, decoder and runtime evidence',
    () {
      ImageGenerationSessionRequest request({
        bool x = true,
        bool y = false,
        int width = 512,
        int height = 512,
      }) => ImageGenerationSessionRequest(
        prompt: 'stone',
        negativePrompt: '',
        width: width,
        height: height,
        steps: 4,
        guidanceScale: 1,
        seed: 42,
        count: 1,
        circularX: x,
        circularY: y,
      );
      ImageGenerationSessionConfig config({
        bool verified = true,
        bool flash = false,
        bool direct = false,
        Map<String, String> files = const {'model': '/a/renamed.gguf'},
      }) => ImageGenerationSessionConfig(
        files: files,
        backend: 'cpu',
        threads: 4,
        seamlessRecipeVerified: verified,
        flashAttention: flash,
        vaeDirectConvolution: direct,
      );
      for (final (r, c, family) in [
        (request(), config(verified: false), 'SDXS (512-DS)'),
        (request(), config(), 'SD 1.x'),
        (request(), config(), 'SD 2.x'),
        (request(), config(), 'SDXL'),
        (request(), config(), 'FLUX.1'),
        (request(), config(), ''),
        (request(width: 256), config(), 'SDXS (512-DS)'),
        (request(height: 520), config(), 'SDXS (512-DS)'),
        (request(), config(flash: true), 'SDXS (512-DS)'),
        (request(), config(direct: true), 'SDXS (512-DS)'),
        (
          request(),
          config(files: {'model': '/m/sdxs.gguf', 'vae': '/m/full'}),
          'SDXS (512-DS)',
        ),
        (
          request(),
          config(files: {'model': '/m/sdxs.gguf', 'taesd': '/m/tiny'}),
          'SDXS (512-DS)',
        ),
      ]) {
        expect(
          () => validateSeamlessImageGenerationRecipe(r, c, family),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        validateSeamlessImageGenerationRecipe(request(x: false), c, family);
      }
      for (final (x, y) in [(true, false), (false, true), (true, true)]) {
        validateSeamlessImageGenerationRecipe(
          request(x: x, y: y),
          config(),
          'SDXS (512-DS)',
        );
      }
    },
  );

  test('custom sigmas are immutable and leave other schedules unset', () {
    final supplied = [2.0, 0.75, 0.0];
    final request = CustomSigmaImageGenerationRequest(
      prompt: 'a fox',
      sigmas: supplied,
    );
    supplied[0] = 3;
    expect(request.sigmas, [2.0, 0.75, 0.0]);
    expect(() => request.sigmas[0] = 3, throwsUnsupportedError);
    expect(
      (request.steps, request.scheduler, request.flowShift),
      (null, null, null),
    );
    validateImageGenerationRequest(request);
  });

  test('custom sigma limits apply before and after rounding to float32', () {
    for (final invalid in [
      <double>[],
      [0.0],
      List<double>.generate(152, (index) => 151.0 - index),
      [1.0, 0.1],
      [1.0, -1e-46, 0.0],
      [double.nan, 0.0],
      [double.infinity, 0.0],
      [100000.00001, 0.0],
      [1.0, 1.0, 0.0],
      [0.5, 1.0, 0.0],
      [1.0, 0.99999999, 0.0],
      [1.0, 1e-46, 0.0],
    ]) {
      expect(
        () => validateImageGenerationRequest(
          CustomSigmaImageGenerationRequest(prompt: 'a fox', sigmas: invalid),
        ),
        throwsA(isA<LlamaImageGenerationException>()),
        reason: '$invalid',
      );
    }
    for (final valid in [
      [100000.0, 0.0],
      List<double>.generate(151, (index) => 150.0 - index),
    ]) {
      validateImageGenerationRequest(
        CustomSigmaImageGenerationRequest(prompt: 'a fox', sigmas: valid),
      );
    }
  });

  test('dedicated circular request preserves ordinary defaults', () {
    const request = SeamlessImageGenerationRequest(prompt: 'stone');
    expect(request.circularX, isFalse);
    expect(request.circularY, isFalse);
    validateImageGenerationRequest(request);
  });

  test('defaults to one image with the model defaults', () {
    const request = ImageGenerationRequest(prompt: 'a fox');

    expect(request.width, isNull);
    expect(request.height, isNull);
    expect(request.count, 1);
    expect(request.negativePrompt, '');
    expect(request.steps, isNull);
    expect(request.guidanceScale, isNull);
    expect(request.seed, isNull);
    expect(request.sampler, isNull);
    expect(request.scheduler, isNull);
    expect(request.flowShift, isNull);
    expect(imageRequestVaeTiling(request), isNull);
    validateImageGenerationRequest(request);
  });

  test('VAE tiling defaults to the runtime\'s 256-pixel tiles and half '
      'overlap', () {
    const tiling = ImageVaeTiling();

    expect((tiling.tileWidth, tiling.tileHeight), (256, 256));
    expect(tiling.overlap, 0.5);
    validateImageGenerationRequest(
      const TiledImageGenerationRequest(prompt: 'a', vaeTiling: tiling),
    );
  });

  test('accepts the bounds', () {
    for (final request in const [
      TiledImageGenerationRequest(
        prompt: 'a',
        width: 64,
        height: 2048,
        steps: 1,
        guidanceScale: 0,
        seed: 0,
        count: 1,
        flowShift: 0.01,
        vaeTiling: ImageVaeTiling(tileWidth: 64, tileHeight: 2048, overlap: 0),
      ),
      TiledImageGenerationRequest(
        prompt: 'a',
        width: 2048,
        height: 64,
        steps: 150,
        guidanceScale: 30,
        seed: 0x7FFFFFFF,
        count: 16,
        flowShift: 100,
        vaeTiling: ImageVaeTiling(
          tileWidth: 2048,
          tileHeight: 64,
          overlap: 0.5,
        ),
      ),
    ]) {
      validateImageGenerationRequest(request);
    }
  });

  test('names the first invalid field', () {
    for (final (request, field, value) in const [
      (ImageGenerationRequest(prompt: ''), 'prompt', null),
      (ImageGenerationRequest(prompt: 'a', width: 524), 'width', 524),
      (ImageGenerationRequest(prompt: 'a', width: 56), 'width', 56),
      (ImageGenerationRequest(prompt: 'a', height: 2056), 'height', 2056),
      (ImageGenerationRequest(prompt: 'a', steps: 0), 'steps', 0),
      (ImageGenerationRequest(prompt: 'a', steps: 151), 'steps', 151),
      (
        ImageGenerationRequest(prompt: 'a', guidanceScale: 30.5),
        'guidanceScale',
        30.5,
      ),
      (
        ImageGenerationRequest(prompt: 'a', guidanceScale: double.infinity),
        'guidanceScale',
        double.infinity,
      ),
      (ImageGenerationRequest(prompt: 'a', seed: -1), 'seed', -1),
      (ImageGenerationRequest(prompt: 'a', count: 17), 'count', 17),
      (ImageGenerationRequest(prompt: 'a', flowShift: 0), 'flowShift', 0.0),
      (
        ImageGenerationRequest(prompt: 'a', flowShift: 100.5),
        'flowShift',
        100.5,
      ),
      (
        ImageGenerationRequest(prompt: 'a', flowShift: double.nan),
        'flowShift',
        isNaN,
      ),
      (
        TiledImageGenerationRequest(
          prompt: 'a',
          vaeTiling: ImageVaeTiling(tileWidth: 0),
        ),
        'vaeTiling.tileWidth',
        0,
      ),
      (
        TiledImageGenerationRequest(
          prompt: 'a',
          vaeTiling: ImageVaeTiling(tileWidth: 96),
        ),
        'vaeTiling.tileWidth',
        96,
      ),
      (
        TiledImageGenerationRequest(
          prompt: 'a',
          vaeTiling: ImageVaeTiling(tileHeight: 32),
        ),
        'vaeTiling.tileHeight',
        32,
      ),
      (
        TiledImageGenerationRequest(
          prompt: 'a',
          vaeTiling: ImageVaeTiling(tileHeight: 2112),
        ),
        'vaeTiling.tileHeight',
        2112,
      ),
      (
        TiledImageGenerationRequest(
          prompt: 'a',
          vaeTiling: ImageVaeTiling(overlap: -0.1),
        ),
        'vaeTiling.overlap',
        -0.1,
      ),
      (
        TiledImageGenerationRequest(
          prompt: 'a',
          vaeTiling: ImageVaeTiling(overlap: 0.6),
        ),
        'vaeTiling.overlap',
        0.6,
      ),
      (
        TiledImageGenerationRequest(
          prompt: 'a',
          vaeTiling: ImageVaeTiling(overlap: double.nan),
        ),
        'vaeTiling.overlap',
        isNaN,
      ),
    ]) {
      expect(
        () => validateImageGenerationRequest(request),
        throwsA(
          isA<LlamaImageGenerationException>()
              .having((error) => error.message, 'message', contains(field))
              .having((error) => error.details, 'details', value),
        ),
        reason: field,
      );
    }
  });
}
