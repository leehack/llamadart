import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/image/image_generation_driver.dart';
import 'package:llamadart/src/core/image/image_ip_adapter_request.dart';
import 'package:test/test.dart';

void main() {
  test(
    'owns immutable RGB and accepts reference dimensions independent of output',
    () {
      for (final (width, height) in [(224, 224), (300, 200), (1, 4096)]) {
        final input = Uint8List(width * height * 3)..[0] = 42;
        final image = ImageIpAdapterPixels.rgb(
          width: width,
          height: height,
          pixels: input,
        );
        input[0] = 1;
        expect(image.pixels[0], 42);
        expect(() => image.pixels[0] = 2, throwsUnsupportedError);
      }
    },
  );

  test('refuses invalid reference dimensions and byte counts', () {
    for (final (width, height, bytes) in [
      (0, 1, 0),
      (-1, 1, 0),
      (1, 4097, 0),
      (2, 2, 11),
    ]) {
      expect(
        () => ImageIpAdapterPixels.rgb(
          width: width,
          height: height,
          pixels: Uint8List(bytes),
        ),
        throwsA(isA<LlamaImageGenerationException>()),
      );
    }
  });

  final image = ImageIpAdapterPixels.rgb(
    width: 1,
    height: 1,
    pixels: Uint8List(3),
  );
  test(
    'accepts the inclusive strength range and rejects non-finite inputs',
    () {
      for (final value in [0.0, 0.8, 2.0]) {
        expect(
          ImageIpAdapterCondition(image: image, strength: value).strength,
          value,
        );
      }
      for (final value in [-0.1, 2.1, double.nan, double.infinity]) {
        expect(
          () => ImageIpAdapterCondition(image: image, strength: value),
          throwsA(isA<LlamaImageGenerationException>()),
        );
      }
    },
  );

  test('refuses each unsupported option on a resolved IP-Adapter request', () {
    const config = ImageGenerationSessionConfig(
      files: {},
      backend: 'cpu',
      threads: 2,
      ipAdapterFiles: (adapter: 'adapter', vision: 'vision'),
    );
    for (final option in [
      'request LoRA',
      'loaded LoRA',
      'sigmas',
      'preview',
      'flow shift',
    ]) {
      final request = ImageGenerationSessionRequest(
        prompt: 'a lighthouse',
        negativePrompt: '',
        width: 64,
        height: 64,
        steps: 2,
        guidanceScale: 7,
        seed: 42,
        count: 1,
        ipAdapter: ImageIpAdapterCondition(image: image),
        loras: option == 'request LoRA'
            ? const [
                ImageGenerationSessionLora(
                  id: 'style',
                  path: 'style',
                  scale: 1,
                ),
              ]
            : const [],
        sigmas: option == 'sigmas' ? const [1, 0.5, 0] : null,
        preview: option == 'preview' ? const ImagePreviewOptions() : null,
        flowShift: option == 'flow shift' ? 1 : null,
      );
      expect(
        () => validateImageIpAdapterRecipe(
          request,
          option == 'loaded LoRA'
              ? const ImageGenerationSessionConfig(
                  files: {},
                  backend: 'cpu',
                  threads: 2,
                  ipAdapterFiles: (adapter: 'adapter', vision: 'vision'),
                  loras: {'style': 'style'},
                )
              : config,
          'SD 1.x',
        ),
        throwsA(isA<LlamaUnsupportedException>()),
        reason: option,
      );
    }
  });

  for (final (plus, variant) in [(false, 'classic'), (true, 'Plus')]) {
    test('names the $variant adapter in the request recipe refusal', () {
      final config = ImageGenerationSessionConfig(
        files: const {},
        backend: 'cpu',
        threads: 2,
        ipAdapterFiles: (adapter: 'adapter', vision: 'vision'),
        ipAdapterPlus: plus,
      );
      final request = ImageGenerationSessionRequest(
        prompt: 'a lighthouse',
        negativePrompt: '',
        width: 64,
        height: 64,
        steps: 2,
        guidanceScale: 7,
        seed: 42,
        count: 1,
        ipAdapter: ImageIpAdapterCondition(image: image),
      );
      expect(
        () => validateImageIpAdapterRecipe(request, config, 'SD 2.x'),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            equals(
              'IP-Adapter requires a loaded SD 1.5 checkpoint with its '
              'full VAE, a $variant adapter and a CLIP ViT-H/14 vision encoder.',
            ),
          ),
        ),
      );
    });
  }

  test('requires an aligned output on a verified SD 1.x session', () {
    const config = ImageGenerationSessionConfig(
      files: {},
      backend: 'cpu',
      threads: 2,
      ipAdapterFiles: (adapter: 'adapter', vision: 'vision'),
    );
    ImageGenerationSessionRequest request(int width, {bool circular = false}) =>
        ImageGenerationSessionRequest(
          prompt: 'a lighthouse',
          negativePrompt: '',
          width: width,
          height: 512,
          steps: 2,
          guidanceScale: 7,
          seed: 42,
          count: 1,
          ipAdapter: ImageIpAdapterCondition(image: image),
          circularX: circular,
        );
    validateImageIpAdapterRecipe(request(512), config, 'SD 1.x');
    expect(
      () => validateImageIpAdapterRecipe(request(520), config, 'SD 1.x'),
      throwsA(isA<LlamaImageGenerationException>()),
    );
    expect(
      () => validateImageIpAdapterRecipe(
        request(512, circular: true),
        config,
        'SD 1.x',
      ),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });
}
