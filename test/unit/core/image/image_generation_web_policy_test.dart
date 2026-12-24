import 'package:test/test.dart';

import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/image/image_generation_model.dart';
import 'package:llamadart/src/core/image/image_generation_web_policy.dart';
import 'package:llamadart/src/core/image/image_model_classifier.dart';
import 'package:llamadart/src/core/image/image_model_params.dart';
import 'package:llamadart/src/core/image/image_model_placement.dart';
import 'package:llamadart/src/core/image/local_image_set_model.dart';
import 'package:llamadart/src/core/models/config/compute_device.dart';
import 'package:llamadart/src/core/models/model_load_options.dart';
import 'package:llamadart/src/core/models/model_source.dart';

ImageGenerationModel _remote() => ImageGenerationModel(
  ModelSource.url(Uri.parse('https://example.com/a.gguf')),
);

Matcher _refusal(Pattern text) => throwsA(
  isA<LlamaUnsupportedException>().having(
    (error) => error.message,
    'message',
    contains(text),
  ),
);

void main() {
  group('checkWebImageLoad', () {
    void check({
      ImageGenerationModel? model,
      ImageModelParams params = const ImageModelParams(),
      ImageModelPlacement placement = const ImageModelPlacement(),
      ModelLoadOptions download = ModelLoadOptions.defaults,
    }) => checkWebImageLoad(
      model ?? _remote(),
      params: params,
      placement: placement,
      download: download,
    );

    test('accepts a remote model with the defaults', () {
      check();
      check(params: const ImageModelParams(device: ComputeDevice.gpu));
      check(
        download: ModelLoadOptions(cancelToken: ModelDownloadCancelToken()),
      );
    });

    test('refuses the CPU, which the core has no path for', () {
      expect(
        () => check(params: const ImageModelParams(device: ComputeDevice.cpu)),
        _refusal('ComputeDevice.cpu'),
      );
    });

    test('names each fixed setting it refuses', () {
      expect(
        () => check(
          params: const ImageModelParams(
            flashAttention: true,
            vaeDirectConvolution: true,
            threads: 4,
          ),
        ),
        _refusal('flashAttention: true, vaeDirectConvolution: true, threads'),
      );
      expect(
        () => check(params: const ImageConditioningCacheParams(capacity: 1)),
        _refusal('ImageConditioningCacheParams'),
      );
      check(
        params: const ImageModelParams(
          flashAttention: false,
          vaeDirectConvolution: false,
        ),
      );
    });

    test('refuses every placement other than the default', () {
      for (final (placement, name) in [
        (const ImageModelPlacement(textEncoderOnCpu: true), 'textEncoderOnCpu'),
        (const ImageModelPlacement(vaeOnCpu: true), 'vaeOnCpu'),
        (const ImageModelPlacement(maxGpuMemoryGiB: 2), 'maxGpuMemoryGiB'),
        (const ImageModelPlacement(autoFit: false), 'autoFit: false'),
      ]) {
        expect(() => check(placement: placement), _refusal(name));
      }
    });

    test('refuses local paths, components and checkpoint sets', () {
      expect(
        () => check(model: ImageGenerationModel(ModelSource.path('/a.gguf'))),
        _refusal('Local image model paths'),
      );
      expect(
        () => check(
          model: ImageGenerationModel(
            ModelSource.url(Uri.parse('https://example.com/a.gguf')),
            components: [ImageModelComponent.auto(ModelSource.path('b.gguf'))],
          ),
        ),
        _refusal('Local image model paths'),
      );
      expect(
        () => check(
          model: LocalImageSetModel(
            '/set/index.json',
            sha256: {
              'model.safetensors.index.json': 'a' * 64,
              'model-00001-of-00001.safetensors': 'b' * 64,
            },
            cacheDirectory: '/cache',
          ),
        ),
        _refusal('Local checkpoint sets'),
      );
    });

    test('refuses Diffusers directories with a dedicated diagnostic', () {
      expect(
        () => check(
          model: ImageGenerationModel.localDiffusersDirectory('/private'),
        ),
        _refusal('Diffusers directories'),
      );
    });

    test('refuses download options the bridge cannot honour', () {
      for (final (options, text) in [
        (ModelLoadOptions(bearerToken: 'secret'), 'Authenticated'),
        (ModelLoadOptions(headers: {'x': 'y'}), 'Authenticated'),
        (ModelLoadOptions(sha256: 'a' * 64), 'Checksum'),
        (ModelLoadOptions(cacheDirectory: '/cache'), 'cacheDirectory'),
        (ModelLoadOptions(cachePolicy: ModelCachePolicy.refresh), 'refresh'),
        (ModelLoadOptions(resume: false), 'resume'),
        (ModelLoadOptions(maxRetries: 5), 'maxRetries'),
      ]) {
        expect(() => check(download: options), _refusal(text));
      }
    });
  });

  group('checkWebImageAssignment', () {
    test('accepts a checkpoint with a tiny autoencoder', () {
      checkWebImageAssignment(
        const ImageModelAssignment({
          ImageModelRole.checkpoint: 0,
        }, decodesWithTinyAutoencoder: true),
      );
      checkWebImageAssignment(
        const ImageModelAssignment({
          ImageModelRole.checkpoint: 0,
          ImageModelRole.taesd: 1,
        }, decodesWithTinyAutoencoder: true),
      );
    });

    const fullVae = ImageModelAssignment({
      ImageModelRole.checkpoint: 0,
    }, decodesWithTinyAutoencoder: false);

    test('accepts a full VAE with bridge capability support', () {
      checkWebImageAssignment(fullVae, supportsFullVaeDecode: true);
    });

    test('refuses a full VAE by default and names the required capability', () {
      expect(
        () => checkWebImageAssignment(fullVae),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('v0.1.100+'),
              contains('LlamaWebGpuImageBridge.supportsFullVaeDecode'),
              contains('capabilities.fullVaeDecode'),
              contains('web_setup --image'),
            ),
          ),
        ),
      );
    });

    test('names the roles the core cannot load', () {
      expect(
        () => checkWebImageAssignment(
          const ImageModelAssignment({
            ImageModelRole.diffusionModel: 0,
            ImageModelRole.vae: 1,
            ImageModelRole.clipL: 2,
          }, decodesWithTinyAutoencoder: false),
          supportsFullVaeDecode: true,
        ),
        _refusal('diffusionModel, vae, clipL'),
      );
    });
  });
}
