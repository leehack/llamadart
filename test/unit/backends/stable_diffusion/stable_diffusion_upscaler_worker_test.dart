@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_upscaler_worker.dart';
import 'package:test/test.dart';

import '../../../support/fake_stable_diffusion_runtime.dart';

void main() {
  late FakeStableDiffusionRuntime runtime;
  late StableDiffusionUpscalerWorker worker;
  final request = ImageUpscaleRequest(
    image: ImageUpscalePixels.rgb(width: 3, height: 2, pixels: Uint8List(18)),
  );

  setUp(() async {
    runtime = FakeStableDiffusionRuntime()..upscaleModel(scale: 4);
    addTearDown(runtime.close);
    worker = await StableDiffusionUpscalerWorker.start(
      'weights',
      'cpu',
      const ImageUpscalerParams(),
      resolveCalls: runtime.resolver,
    );
    addTearDown(worker.dispose);
  });

  test(
    'filters another handle, copies the result, and frees a held handle',
    () async {
      final progress = <(int, int)>[];
      final result = (await worker.upscale(request, (event) {
        progress.add((event.completedTiles, event.totalTiles));
      }))!;
      expect(progress, [(0, 6)]);
      expect(
        (result.image.width, result.image.height, result.scale),
        (12, 8, 4),
      );
      expect(result.image.pixels.length, 288);
      runtime.freeDelay = const Duration(milliseconds: 60);
      final watch = Stopwatch()..start();
      final disposal = worker.dispose();
      expect(worker.dispose(), same(disposal));
      await disposal;
      expect(watch.elapsedMilliseconds, greaterThanOrEqualTo(60));
      await runtime.flush();
      expect(
        runtime.calls('worker'),
        containsAllInOrder([
          'sd_dart_upscaler_create_v1',
          startsWith('sd_dart_upscale_v1+held'),
          startsWith('sd_result_free+held'),
          'sd_dart_exit_free',
        ]),
      );
    },
  );

  test('repeats a pre-start cancel and reuses the same worker', () async {
    runtime
      ..holdStart = true
      ..pauseAfter = 0;
    final pending = worker.upscale(request, (_) {});
    await runtime.waitForUpscale();
    worker.cancel();
    expect(runtime.cancelPending, isTrue);
    runtime.holdStart = false;
    expect(await pending, isNull);
    await runtime.flush();
    final cancels = runtime
        .calls('caller')
        .where((name) => name == 'sd_dart_upscaler_cancel_v1');
    expect(cancels.length, greaterThanOrEqualTo(2));
    runtime.pauseAfter = -1;
    final reused = await worker.upscale(request, (_) {});
    expect(reused?.image.width, 12);
  });

  test(
    'reads fresh metadata and refuses a changed family after success',
    () async {
      runtime.upscaleModel(scale: 2);
      final result = await worker.upscale(request, (_) {});
      expect(result?.scale, 2);
      expect(result?.image.width, 6);
      expect(worker.info.scale, 4);
      runtime.upscaleModel(scale: 4, mosr: true);
      await expectLater(
        worker.upscale(request, (_) {}),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'family',
            contains('mosr'),
          ),
        ),
      );
    },
  );

  test('backend failure is typed and prevents later native requests', () async {
    runtime.generationErrors = 'Metal backend failed; discard the image result';
    await expectLater(
      worker.upscale(request, (_) {}),
      throwsA(isA<LlamaInferenceException>()),
    );
    runtime.generationErrors = null;
    await expectLater(
      worker.upscale(request, (_) {}),
      throwsA(isA<LlamaInferenceException>()),
    );
    await runtime.flush();
    expect(
      runtime
          .calls('worker')
          .where((name) => name.startsWith('sd_dart_upscale_v1')),
      hasLength(1),
    );
  });
}
