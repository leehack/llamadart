@TestOn('vm')
library;

import 'dart:isolate';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_bindings.dart'
    as sd;
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_upscaler_worker.dart';
import 'package:test/test.dart';

import '../../../support/fake_stable_diffusion_runtime.dart';

final _deviceLost = isA<LlamaGpuDeviceLostException>().having(
  (error) => error.message,
  'message',
  allOf(contains('Restart the app process'), contains('ComputeDevice.cpu')),
);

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
      const ImageUpscalerParams(tileSize: 128),
      resolveCalls: runtime.resolver,
    );
    addTearDown(worker.dispose);
  });

  group('Vulkan device loss', () {
    Future<StableDiffusionUpscalerWorker> start() async {
      final gpu = await StableDiffusionUpscalerWorker.start(
        'weights',
        'Vulkan0',
        const ImageUpscalerParams(tileSize: 128),
        resolveCalls: runtime.resolver,
      );
      addTearDown(gpu.dispose);
      return gpu;
    }

    test('maps raw create refusal to the restart error', () async {
      runtime.loadStatusCode = 15;
      await expectLater(start(), throwsA(_deviceLost));
    });

    test('maps raw upscale refusal and still disposes the handle', () async {
      final gpu = await start();
      runtime.requestStatusCode = 15;
      await expectLater(gpu.upscale(request, (_) {}), throwsA(_deviceLost));
      await gpu.dispose();
      await runtime.flush();
      expect(runtime.calls('worker'), contains('sd_dart_exit_free'));
    });

    test(
      'maps the first failure and refuses requests on a sibling GPU',
      () async {
        final first = await start();
        final sibling = await start();
        runtime
          ..requestStatus = sd.sd_status_t.SD_STATUS_GENERATION_FAILED
          ..loseDeviceOnRequest = true;
        await expectLater(first.upscale(request, (_) {}), throwsA(_deviceLost));
        await expectLater(
          sibling.upscale(request, (_) {}),
          throwsA(_deviceLost),
        );
        await expectLater(start(), throwsA(_deviceLost));
        await runtime.flush();
        expect(
          runtime
              .calls('worker')
              .where((name) => name.startsWith('sd_dart_upscale_v1')),
          hasLength(1),
        );
      },
    );

    test('CPU work and errors remain independent of the GPU flag', () async {
      runtime.deviceLost = true;
      expect(await worker.upscale(request, (_) {}), isNotNull);
      runtime.requestStatus = sd.sd_status_t.SD_STATUS_GENERATION_FAILED;
      await expectLater(
        worker.upscale(request, (_) {}),
        throwsA(isA<LlamaInferenceException>()),
      );
      runtime.rejectLoad = true;
      await expectLater(
        StableDiffusionUpscalerWorker.start(
          'weights',
          'cpu',
          const ImageUpscalerParams(tileSize: 128),
          resolveCalls: runtime.resolver,
        ),
        throwsA(isA<LlamaModelException>()),
      );
    });

    test('uses the loss diagnostic on an older runtime', () async {
      runtime.hideGpuDeviceLost = true;
      final gpu = await start();
      expect(await gpu.upscale(request, (_) {}), isNotNull);
      runtime.generationErrors = 'ggml_vulkan: device lost on Vulkan0';
      await expectLater(gpu.upscale(request, (_) {}), throwsA(_deviceLost));
    });

    test('keeps a native cancellation when the device is lost', () async {
      final gpu = await start();
      runtime.pauseAfter = 0;
      final pending = gpu.upscale(request, (_) {});
      await runtime.waitForUpscale();
      runtime.deviceLost = true;
      gpu.cancel();
      expect(await pending, isNull);
      await expectLater(gpu.upscale(request, (_) {}), throwsA(_deviceLost));
    });

    test(
      'returns a completed upscale even when the GPU flag changes',
      () async {
        final gpu = await start();
        runtime.loseDeviceOnRequest = true;
        expect(await gpu.upscale(request, (_) {}), isNotNull);
      },
    );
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
      expect(worker.info.scale, 2);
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

  test(
    'a MoSR worker accepts matching weights and refuses an ESRGAN swap',
    () async {
      await worker.dispose();
      runtime.upscaleModel(scale: 4, mosr: true);
      worker = await StableDiffusionUpscalerWorker.start(
        'weights',
        'cpu',
        const ImageUpscalerParams(tileSize: 128),
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);

      expect(worker.info.architecture, 'mosr');
      expect((await worker.upscale(request, (_) {}))?.image.width, 12);
      runtime.upscaleModel(scale: 2);
      await expectLater(
        worker.upscale(request, (_) {}),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'families',
            allOf(contains('mosr'), contains('esrgan')),
          ),
        ),
      );
      expect(worker.info, (architecture: 'mosr', scale: 4));
      await runtime.flush();
      expect(runtime.calls('worker'), contains('sd_result_free+held'));
    },
  );

  test('refuses a refreshed result with an unknown scale', () async {
    runtime.upscaleModel(scale: 0);
    await expectLater(
      worker.upscale(request, (_) {}),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    expect(worker.info.scale, 4);
  });

  test('discards a native result arriving after cancellation', () async {
    runtime
      ..upscaleIgnoresCancel = true
      ..pauseAfter = 0;
    final pending = worker.upscale(request, (_) {});
    await runtime.waitForUpscale();
    worker.cancel();
    expect(await pending, isNull);
    await runtime.flush();
    expect(runtime.calls('worker'), contains('sd_result_free+held'));
  });

  final inconsistentResult = throwsA(
    isA<LlamaInferenceException>().having(
      (error) => error.message,
      'message',
      contains('dimensions'),
    ),
  );
  for (final (axis, dimension) in [
    (0, 'channel count'),
    (1, 'width'),
    (2, 'height'),
  ]) {
    test(
      'refuses wrong result $dimension when the byte count matches',
      () async {
        runtime.upscaleWrongResultAxis = axis;
        await expectLater(worker.upscale(request, (_) {}), inconsistentResult);
      },
    );
  }

  test('refuses wrong result byte size when dimensions match', () async {
    runtime.badResultSize = true;
    await expectLater(worker.upscale(request, (_) {}), inconsistentResult);
  });

  for (final outcome in ['success', 'error', 'cancel']) {
    test('releases the input tensor and options on $outcome', () async {
      if (outcome == 'error') runtime.generationErrors = 'upscaler failed';
      if (outcome == 'cancel') runtime.pauseAfter = 0;
      runtime.clearCalls();
      final pending = worker.upscale(request, (_) {});
      switch (outcome) {
        case 'success':
          expect(await pending, isNotNull);
        case 'error':
          await expectLater(pending, throwsA(isA<LlamaInferenceException>()));
        case 'cancel':
          await runtime.waitForUpscale();
          worker.cancel();
          expect(await pending, isNull);
      }
      await runtime.flush();
      expect(runtime.liveInputTensors, 0);
      expect(
        runtime.calls('worker'),
        containsAllInOrder([
          'sd_upscale_opt_create+held',
          'sd_dart_upscale_v1+held',
          'sd_opt_free+held',
        ]),
      );
    });
  }

  test(
    'redacts failed-load details and logs, then reaps the worker and closes its port',
    () async {
      final log = <String>[];
      final lifecycle = <String>[];
      await LlamaLogging.configure(
        level: LlamaLogLevel.info,
        handler: (record) => log.add(record.message),
      );
      addTearDown(() => LlamaLogging.configure());
      runtime.resolver()!.log!.enable();
      runtime.rejectLoad = true;
      const path = 'private-relative-checkpoint.pth';
      await expectLater(
        StableDiffusionUpscalerWorker.start(
          path,
          'cpu',
          const ImageUpscalerParams(tileSize: 128),
          logLevel: LlamaLogLevel.info,
          resolveCalls: runtime.resolver,
          createReplyPort: (handler, name) =>
              _TrackingPort(handler, name, lifecycle),
        ),
        throwsA(
          isA<LlamaModelException>().having(
            (error) => error.details,
            'details',
            allOf(
              contains('<upscaler file>'),
              contains('INT8 tensorwise/convrot is not supported'),
              isNot(contains(path)),
            ),
          ),
        ),
      );
      await runtime.flush();
      expect(
        log,
        containsAll([
          "stable_diffusion: loading '<upscaler file>'",
          'stable_diffusion: MTL0: available weight/compute budget',
        ]),
      );
      expect(log.join('\n'), isNot(contains(path)));
      expect(lifecycle, ['exit', 'close']);
      expect(runtime.calls('worker'), contains('sd_opt_free'));
    },
  );

  test('upscale exposes native out-of-memory status and can retry', () async {
    runtime.requestStatus = sd.sd_status_t.SD_STATUS_OUT_OF_MEMORY;
    await expectLater(
      worker.upscale(request, (_) {}),
      throwsA(
        isA<LlamaImageOutOfMemoryException>().having(
          (error) => error.message,
          'message',
          allOf(contains('smaller'), contains('tile size'), contains('reload')),
        ),
      ),
    );
    runtime.requestStatus = sd.sd_status_t.SD_STATUS_OK;
    expect(await worker.upscale(request, (_) {}), isNotNull);
  });

  test(
    'cancellation wins over a native upscale out-of-memory status',
    () async {
      runtime
        ..upscaleIgnoresCancel = true
        ..pauseAfter = 0
        ..requestStatus = sd.sd_status_t.SD_STATUS_OUT_OF_MEMORY;
      final pending = worker.upscale(request, (_) {});
      await runtime.waitForUpscale();
      worker.cancel();
      expect(await pending, isNull);
    },
  );

  test('hides absolute paths the caller did not pass', () async {
    runtime.generationErrors = "cannot open '/Users/someone/other.gguf'";
    await expectLater(
      worker.upscale(request, (_) {}),
      throwsA(
        isA<LlamaInferenceException>().having(
          (error) => '$error ${error.details}',
          'text',
          allOf(contains('unrecognized path'), isNot(contains('someone'))),
        ),
      ),
    );
  });

  test('backend failure takes precedence over out-of-memory status and '
      'prevents later native requests', () async {
    runtime
      ..generationErrors = 'Metal backend failed; discard the image result'
      ..requestStatus = sd.sd_status_t.SD_STATUS_OUT_OF_MEMORY;
    await expectLater(
      worker.upscale(request, (_) {}),
      throwsA(
        isA<LlamaInferenceException>().having(
          (error) => error.message,
          'message',
          contains('Metal backend'),
        ),
      ),
    );
    runtime
      ..generationErrors = null
      ..requestStatus = sd.sd_status_t.SD_STATUS_OK;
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

final class _TrackingPort implements RawReceivePort {
  _TrackingPort(void Function(Object?) receive, String name, this.events)
    : delegate = RawReceivePort((Object? message) {
        if (message == null) events.add('exit');
        receive(message);
      }, name);

  final RawReceivePort delegate;
  final List<String> events;

  @override
  SendPort get sendPort => delegate.sendPort;

  @override
  set handler(Function? value) => delegate.handler = value;

  @override
  bool get keepIsolateAlive => delegate.keepIsolateAlive;

  @override
  set keepIsolateAlive(bool value) => delegate.keepIsolateAlive = value;

  @override
  void close() {
    events.add('close');
    delegate.close();
  }
}
