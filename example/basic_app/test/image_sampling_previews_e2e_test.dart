@TestOn('vm')
@Tags(['local-only'])
library;

import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

const _ordinary = ImageGenerationRequest(
  prompt: 'a red fox in a snowy forest, photograph',
  width: 512,
  height: 512,
  steps: 4,
  guidanceScale: 1,
  seed: 42,
);

PreviewImageGenerationRequest _preview(int interval) =>
    PreviewImageGenerationRequest(
      prompt: _ordinary.prompt,
      width: _ordinary.width,
      height: _ordinary.height,
      steps: _ordinary.steps,
      guidanceScale: _ordinary.guidanceScale,
      seed: _ordinary.seed,
      preview: ImagePreviewOptions(interval: interval),
    );

void main() {
  final env = Platform.environment;
  final pairs = int.parse(env['LLAMADART_IMAGE_PREVIEW_PAIRS'] ?? '1');
  final turboPairs = int.parse(
    env['LLAMADART_IMAGE_PREVIEW_TURBO_PAIRS'] ?? '$pairs',
  );
  final expectAbsent = env['LLAMADART_IMAGE_PREVIEWS_EXPECT_ABSENT'] == '1';
  for (final (name, path, decoder) in [
    ('SDXS', env['LLAMADART_SDXS_MODEL'], null),
    ('SD Turbo', env['LLAMADART_SD_TURBO_MODEL'], null),
    if (Platform.isMacOS && env['LLAMADART_TAESD'] != null)
      (
        'SD Turbo + TAESD',
        env['LLAMADART_SD_TURBO_MODEL'],
        env['LLAMADART_TAESD'],
      ),
  ]) {
    for (final device in [ComputeDevice.cpu, ComputeDevice.gpu]) {
      test(
        '$name ${device.name} previews preserve final RGB bytes',
        () async {
          expect(
            (await ImageGenerationEngine.checkRuntime())
                .supportsSamplingPreviews,
            isFalse,
          );
          final engine = await ImageGenerationEngine.load(
            ImageGenerationModel(
              ModelSource.path(path!),
              components: [
                if (decoder != null)
                  ImageModelComponent.auto(ModelSource.path(decoder)),
              ],
            ),
            params: ImageModelParams(device: device, threads: 2),
          );
          try {
            final capability = await engine.capabilities;
            expect(capability.supportsSamplingPreviews, !expectAbsent);
            if (expectAbsent) {
              await expectLater(
                engine.generate(_preview(1)),
                throwsA(isA<LlamaUnsupportedException>()),
              );
              final task = await engine.generate(_ordinary);
              expect(await task.previews.toList(), isEmpty);
              expect((await task.result).images.single.pixels, isNotEmpty);
              return;
            }

            final warm = await engine.generateImage(_ordinary);
            final frames = <ImageGenerationPreview>[];
            for (final interval in [1, 2]) {
              final task = await engine.generate(_preview(interval));
              final seen = await task.previews.toList();
              expect(seen, isNotEmpty);
              for (final frame in seen) {
                expect(
                  (frame.width, frame.height, frame.channels),
                  (64, 64, 3),
                );
                expect(frame.step % interval, 0);
                expect(frame.pixels.toSet().length, greaterThan(1));
                expect(frame.toPng().take(4), [137, 80, 78, 71]);
              }
              if (interval == 1) frames.addAll(seen);
              expect(
                (await task.result).images.single.pixels,
                orderedEquals(warm.images.single.pixels),
              );
            }
            expect(frames.length, greaterThan(1));
            expect(
              frames.first.pixels,
              isNot(orderedEquals(frames.last.pixels)),
            );

            final deltas = <int>[];
            final pairCount = name.startsWith('SD Turbo') ? turboPairs : pairs;
            for (var pair = 0; pair < pairCount; pair++) {
              final (ordinary, preview) = pair.isEven
                  ? (
                      await engine.generateImage(_ordinary),
                      await _timed(engine),
                    )
                  : await _previewThenOrdinary(engine);
              expect(
                preview.images.single.pixels,
                orderedEquals(ordinary.images.single.pixels),
              );
              deltas.add(
                preview.elapsed.inMicroseconds -
                    ordinary.elapsed.inMicroseconds,
              );
            }
            if (deltas.length >= 2) {
              deltas.sort();
              final middle = deltas.length ~/ 2;
              final median = deltas.length.isOdd
                  ? deltas[middle].toDouble()
                  : (deltas[middle - 1] + deltas[middle]) / 2;
              print(
                '$name ${capability.backendName}: ${deltas.length} parity pairs, '
                'on − off median ${median / 1000} ms, '
                'range ${deltas.first / 1000} to ${deltas.last / 1000} ms',
              );
            }

            final task = await engine.generate(_preview(1));
            var afterCancel = 0;
            var cancelled = false;
            final sub = task.previews.listen((_) {
              if (cancelled) {
                afterCancel++;
              } else {
                cancelled = true;
                task.cancel();
              }
            });
            expect(
              (await task.done).state,
              ImageGenerationCompletionState.cancelled,
            );
            expect(afterCancel, 0);
            await sub.cancel();
            expect(
              (await engine.generateImage(_ordinary)).images.single.pixels,
              orderedEquals(warm.images.single.pixels),
            );
          } finally {
            await engine.dispose();
            expect(
              (await engine.capabilities).supportsSamplingPreviews,
              isFalse,
            );
          }
        },
        skip:
            path == null ||
            (env['LLAMADART_IMAGE_PREVIEW_DEVICE'] != null &&
                env['LLAMADART_IMAGE_PREVIEW_DEVICE'] != device.name),
        timeout: const Timeout(Duration(minutes: 30)),
      );
    }
  }

  final sdxs = env['LLAMADART_SDXS_MODEL'];
  test(
    'SDXS Metal or Vulkan preview frames track the batch image',
    () async {
      final engine = await ImageGenerationEngine.load(
        ImageGenerationModel(ModelSource.path(sdxs!)),
        params: const ImageModelParams(device: ComputeDevice.gpu, threads: 2),
      );
      addTearDown(engine.dispose);
      const ordinary = ImageGenerationRequest(
        prompt: 'a red fox in a snowy forest, photograph',
        width: 512,
        height: 512,
        steps: 4,
        guidanceScale: 1,
        seed: 42,
        count: 2,
      );
      const preview = PreviewImageGenerationRequest(
        prompt: 'a red fox in a snowy forest, photograph',
        width: 512,
        height: 512,
        steps: 4,
        guidanceScale: 1,
        seed: 42,
        count: 2,
      );
      final baseline = await engine.generateImage(ordinary);
      final task = await engine.generate(preview);
      final frames = await task.previews.toList();
      expect(frames.map((frame) => frame.imageIndex).toSet(), {0, 1});
      expect(frames.map((frame) => frame.imageCount), everyElement(2));
      final sampled = await task.result;
      final noListener = await engine.generateImage(preview);
      for (var i = 0; i < ordinary.count; i++) {
        expect(
          sampled.images[i].pixels,
          orderedEquals(baseline.images[i].pixels),
        );
        expect(
          noListener.images[i].pixels,
          orderedEquals(baseline.images[i].pixels),
        );
      }
    },
    skip:
        sdxs == null ||
        expectAbsent ||
        (env['LLAMADART_IMAGE_PREVIEW_DEVICE'] ?? 'gpu') != 'gpu',
  );
}

Future<ImageGenerationResult> _timed(ImageGenerationEngine engine) async {
  final task = await engine.generate(_preview(1));
  final drain = task.previews.drain<void>();
  final result = await task.result;
  await drain;
  return result;
}

Future<(ImageGenerationResult, ImageGenerationResult)> _previewThenOrdinary(
  ImageGenerationEngine engine,
) async {
  final preview = await _timed(engine);
  return (await engine.generateImage(_ordinary), preview);
}
