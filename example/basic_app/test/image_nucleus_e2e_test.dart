@Tags(['local-only'])
@Timeout(Duration(minutes: 90))
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

const _prompt = "a lovely cat holding a sign says 'nucleus.cpp'";

void main() {
  final env = Platform.environment;
  final diffusion = env['LLAMADART_NUCLEUS_DIFFUSION'];
  final llm = env['LLAMADART_NUCLEUS_LLM'];
  final vae = env['LLAMADART_NUCLEUS_VAE'];
  final deviceName = env['LLAMADART_NUCLEUS_DEVICE'];
  final output = env['LLAMADART_IMAGE_OUTPUT_DIR'];
  final mismatchedDecoder = env['LLAMADART_NUCLEUS_MISMATCHED_DECODER'];
  final wrongVae = env['LLAMADART_NUCLEUS_WRONG_VAE'];

  test(
    'Nucleus-Image on $deviceName generates RGB images and refuses incomplete or incompatible recipes',
    () async {
      final metal = deviceName == 'gpu';
      final params = ImageModelParams(
        device: metal ? ComputeDevice.gpu : ComputeDevice.cpu,
        threads: 4,
      );
      final size = metal ? 768 : 512;
      final request = ImageGenerationRequest(
        prompt: _prompt,
        width: size,
        height: size,
        steps: metal ? 24 : 8,
        guidanceScale: 4.5,
        seed: 42,
      );
      final destination = Directory(output!)..createSync(recursive: true);
      Future<ImageGenerationEngine> load(
        String primary,
        List<String> components,
      ) => ImageGenerationEngine.load(
        ImageGenerationModel(
          ModelSource.path(primary),
          components: [
            for (final path in components)
              ImageModelComponent.auto(ModelSource.path(path)),
          ],
        ),
        params: params,
      );
      Future<GeneratedImage> generate(
        ImageGenerationEngine engine,
        String label,
      ) async {
        final result = await engine.generateImage(request);
        final image = result.images.single;
        expect(result.seed, 42);
        expect(image.width, size);
        expect(image.height, size);
        expect(image.channels, 3);
        expect(image.pixels, hasLength(size * size * 3));
        File(
          '${destination.path}/$deviceName-$label.png',
        ).writeAsBytesSync(image.toPng());
        expect(image.pixels.toSet(), hasLength(greaterThan(64)));
        expect(
          Iterable<int>.generate(
            image.pixels.length - 3,
            (index) => index + 3,
          ).any((index) => image.pixels[index] != image.pixels[index % 3]),
          isTrue,
          reason: 'at least one channel must vary across pixels',
        );
        print(
          'NUCLEUS_IMAGE ${jsonEncode({'device': deviceName, 'image': label, 'width': image.width, 'height': image.height, 'steps': request.steps, 'imageMs': result.elapsed.inMilliseconds, 'maxRssBytes': ProcessInfo.maxRss})}',
        );
        return image;
      }

      final loadWatch = Stopwatch()..start();
      final engine = await load(llm!, [vae!, diffusion!]);
      loadWatch.stop();
      addTearDown(engine.dispose);
      final caps = await engine.capabilities;
      print(
        'NUCLEUS_LOAD ${jsonEncode({'device': deviceName, 'backend': caps.backendName, 'runtime': caps.runtimeVersion, 'devices': caps.deviceNames, 'family': caps.modelVersion, 'loadMs': loadWatch.elapsedMilliseconds, 'maxRssBytes': ProcessInfo.maxRss})}',
      );
      expect(engine.roles.map((role, source) => MapEntry(role, source.path)), {
        ImageModelRole.diffusionModel: diffusion,
        ImageModelRole.llm: llm,
        ImageModelRole.vae: vae,
      });
      expect(caps.modelVersion, 'Nucleus-Image');
      expect(caps.backendName, metal ? startsWith('MTL') : 'CPU');
      expect(caps.isSupported, isTrue);
      expect(caps.supportsCancellation, isTrue);
      expect(caps.supportsLocalSafetensorsSets, isFalse);
      expect(caps.supportsImageEditing, isFalse);
      expect(caps.supportsReferenceImageEditing, isFalse);
      expect(caps.supportsControlNet, isFalse);
      expect(caps.supportsHiresFix, isFalse);
      expect(caps.supportsLoras, isFalse);

      final first = await generate(engine, 'initial');
      final task = await engine.generate(request);
      var cancelledDuringSampling = false;
      await for (final event in task.events) {
        if (event case ImageGenerationProgressEvent(
          phase: ImageGenerationPhase.sampling,
          :final step,
        ) when step > 0 && !cancelledDuringSampling) {
          cancelledDuringSampling = true;
          task.cancel();
        }
      }
      expect(cancelledDuringSampling, isTrue);
      expect((await task.done).state, ImageGenerationCompletionState.cancelled);
      await generate(engine, 'after-cancel');

      final input = ImageEditingPixels.rgb(
        width: size,
        height: size,
        pixels: first.pixels,
      );
      await expectLater(
        engine.generate(
          ImageEditingRequest(prompt: _prompt, initialImage: input),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      await expectLater(
        engine.generate(
          ReferenceImageEditingRequest(
            prompt: _prompt,
            recipe: ImageReferenceEditingRecipe.fluxKontext,
            references: [input],
          ),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );

      await engine.dispose();
      final reloaded = await load(llm, [vae, diffusion]);
      try {
        await generate(reloaded, 'reloaded');
      } finally {
        await reloaded.dispose();
      }

      const nativeFailure =
          'stable-diffusion.cpp could not load the image model files.';
      for (final (label, components, expected)
          in <(String, List<String>, List<String>)>[
            (
              'transformer only',
              [],
              [nativeFailure, 'need a vae or taesd file', 'Nucleus-Image'],
            ),
            ('missing VAE', [llm], [nativeFailure, 'need a vae or taesd file']),
            ('missing encoder', [vae], [nativeFailure, 'Nucleus-Image']),
            if (mismatchedDecoder != null)
              (
                'wrong latent width',
                [llm, mismatchedDecoder],
                ['decodes 4-channel latents'],
              ),
            if (wrongVae != null)
              ('wrong VAE architecture', [llm, wrongVae], [nativeFailure]),
          ]) {
        await expectLater(
          () async {
            try {
              final unexpected = await load(diffusion, components);
              await unexpected.dispose();
            } on LlamaModelException catch (error) {
              print('NUCLEUS_REFUSAL $label: $error');
              rethrow;
            }
          },
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              allOf([for (final fragment in expected) contains(fragment)]),
            ),
          ),
          reason: label,
        );
      }
      expect((await ImageGenerationEngine.checkRuntime()).isSupported, isTrue);
      print('NUCLEUS_MAX_RSS_BYTES ${ProcessInfo.maxRss}');
    },
    skip: !Platform.isMacOS
        ? 'This qualification requires macOS CPU or Metal'
        : [diffusion, llm, vae, output].contains(null) ||
              !const {'cpu', 'gpu'}.contains(deviceName)
        ? 'Run the image-nucleus scenario with the required weights and device'
        : false,
  );
}
