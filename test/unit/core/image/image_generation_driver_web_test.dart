@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:llamadart/src/backends/webgpu/webgpu_image_bridge.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/image/generated_image.dart';
import 'package:llamadart/src/core/image/image_generation_driver.dart';
import 'package:llamadart/src/core/image/image_generation_driver_web.dart';
import 'package:llamadart/src/core/image/image_generation_model.dart';
import 'package:llamadart/src/core/image/image_preview_request.dart';
import 'package:llamadart/src/core/models/download/model_download_manager.dart';
import 'package:llamadart/src/core/models/model_file_store.dart';
import 'package:llamadart/src/core/models/model_load_options.dart';
import 'package:llamadart/src/core/models/model_source.dart';
import 'package:test/test.dart';

import '../../../support/fake_webgpu_image_bridge.dart';

const _model = 'https://models.example.com/sdxs.gguf';
const _taesd = 'https://models.example.com/taesd.safetensors';

ModelSource _source(String url) => ModelSource.url(Uri.parse(url));

void main() {
  late FakeWebGpuImageBridge bridge;
  late void Function() restore;
  late ImageGenerationDriver driver;

  setUp(() {
    bridge = FakeWebGpuImageBridge(
      files: {
        _model: Uint8List.fromList(List.generate(300, (i) => i % 251)),
        _taesd: Uint8List(200),
      },
    );
    restore = bridge.install();
    driver = createImageGenerationDriver();
  });

  tearDown(() async {
    await (await WebGpuImageBridge.obtain()).dispose();
    restore();
  });

  test('is the web driver of a host that is not a Mac', () {
    expect(driver.operatingSystem, 'web');
    expect(driver.isMacosX64, isFalse);
  });

  group('probeInBackground', () {
    test('reports the build and one WebGPU device', () async {
      final status = await driver.probeInBackground();

      expect(status.isAvailable, isTrue);
      expect(status.version, 'master-1104-5dcfa79');
      expect(status.commit, startsWith('5dcfa79'));
      expect(status.devices.single.name, 'WebGPU');
      expect(status.devices.single.description, 'apple metal-3');
      expect(status.supportsFullVaeDecodeOnWeb, isTrue);
      expect(bridge.calls, ['getImageGenerationCapabilities']);
    });

    for (final (name, fake) in [
      (
        'missing static flag',
        FakeWebGpuImageBridge(omitStaticFullVaeDecode: true),
      ),
      (
        'missing probe flag',
        FakeWebGpuImageBridge(omitCapabilitiesFullVaeDecode: true),
      ),
      (
        'string static flag',
        FakeWebGpuImageBridge(staticFullVaeDecodeValue: 'true'.toJS),
      ),
      (
        'numeric probe flag',
        FakeWebGpuImageBridge(capabilitiesFullVaeDecodeValue: 1.toJS),
      ),
    ]) {
      test('keeps the runtime available with a $name', () async {
        restore();
        restore = fake.install();

        final status = await driver.probeInBackground();

        expect(status.isAvailable, isTrue);
        expect(status.supportsFullVaeDecodeOnWeb, isFalse);
      });
    }

    test('reports an unsupported page as unavailable', () async {
      restore();
      bridge = FakeWebGpuImageBridge(
        supported: false,
        reasons: ['OPFS_UNAVAILABLE'],
      );
      restore = bridge.install();

      final status = await driver.probeInBackground();

      expect(status.isAvailable, isFalse);
      expect(status.unavailableReason?.message, contains('OPFS'));
    });
  });

  group('resolveFiles', () {
    Future<List<String>> resolve(
      List<ModelSource> sources, {
      ModelLoadOptions download = ModelLoadOptions.defaults,
      ModelDownloadProgressCallback? onProgress,
    }) => driver.resolveFiles(
      sources,
      store: ModelFileStore(),
      download: download,
      onProgress: onProgress,
    );

    test('prefetches each file in order and remembers its size', () async {
      final progress = <(int, int?)>[];

      final files = await resolve([
        _source(_model),
        _source(_taesd),
      ], onProgress: (p) => progress.add((p.receivedBytes, p.totalBytes)));

      expect(files, [_model, _taesd]);
      expect(bridge.calls.where((c) => c.startsWith('prefetch')), [
        'prefetchImageModel $_model',
        'prefetchImageModel $_taesd',
      ]);
      expect(driver.fileSize(_model), 300);
      expect(driver.fileSize(_taesd), 200);
      expect(driver.fileSize('https://models.example.com/other'), isNull);
      expect(progress.last, (500, 500));
      expect(progress.first.$2, isNull);
    });

    test('refuses local files and options the bridge cannot honour', () async {
      await expectLater(
        resolve([ModelSource.path('/models/a.gguf')]),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      await expectLater(
        resolve([
          _source(_model),
        ], download: ModelLoadOptions(bearerToken: 'x')),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(bridge.calls.where((c) => c.startsWith('prefetch')), isEmpty);
    });

    test('a cancelled token stops the prefetch', () async {
      final token = ModelDownloadCancelToken();
      bridge.abortWith('prefetchImageModel');

      await expectLater(
        resolve([
          _source(_model),
        ], download: ModelLoadOptions(cancelToken: token)),
        throwsA(
          isA<LlamaStateException>().having(
            (error) => error.message,
            'message',
            contains('cancelled'),
          ),
        ),
      );
    });

    test('cancelling the token aborts the prefetch in flight', () async {
      final token = ModelDownloadCancelToken();
      bridge.holdPrefetch = Completer<void>();

      final loading = resolve([
        _source(_model),
      ], download: ModelLoadOptions(cancelToken: token));
      final outcome = expectLater(
        loading.timeout(const Duration(seconds: 2)),
        throwsA(
          isA<LlamaStateException>().having(
            (error) => error.message,
            'message',
            contains('cancelled'),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        bridge.lastPrefetchSignal
            ?.getProperty<JSBoolean>('aborted'.toJS)
            .toDart,
        isFalse,
      );

      token.cancel();
      await outcome;

      expect(
        bridge.lastPrefetchSignal
            ?.getProperty<JSBoolean>('aborted'.toJS)
            .toDart,
        isTrue,
      );
    });

    test('a token cancelled after a file resolves stops the load', () async {
      final token = ModelDownloadCancelToken();

      await expectLater(
        resolve(
          [_source(_model), _source(_taesd)],
          download: ModelLoadOptions(cancelToken: token),
          onProgress: (p) {
            if (p.receivedBytes >= 300) token.cancel();
          },
        ),
        throwsA(isA<LlamaStateException>()),
      );
      expect(bridge.calls.where((c) => c.startsWith('prefetch')), hasLength(1));
    });
  });

  group('readFileRange', () {
    test('reads the stored bytes and stops at the end of the file', () async {
      await driver.resolveFiles(
        [_source(_model)],
        store: ModelFileStore(),
        download: ModelLoadOptions.defaults,
      );

      expect(await driver.readFileRange(_model, 5, 3), [5, 6, 7]);
      expect(await driver.readFileRange(_model, 295, 100), hasLength(5));
      expect(await driver.readFileRange(_model, 300, 8), isEmpty);
    });

    test('splits a read above the bridge limit', () async {
      const size = 40 * 1024 * 1024;
      bridge.files[_model] = Uint8List(size);
      await driver.resolveFiles(
        [_source(_model)],
        store: ModelFileStore(),
        download: ModelLoadOptions.defaults,
      );

      final bytes = await driver.readFileRange(_model, 0, size);

      expect(bytes, hasLength(size));
      expect(bridge.calls.where((c) => c.startsWith('readImageModelRange')), [
        'readImageModelRange $_model 0 16777216',
        'readImageModelRange $_model 16777216 16777216',
        'readImageModelRange $_model 33554432 8388608',
      ]);
    });
  });

  test('has no memory budget to check against', () async {
    for (final device in ImageGenerationComputeDevice.values) {
      expect(await driver.memoryLimits(device, runtimePicksGpu: true), (
        refuse: null,
        slower: null,
      ));
    }
    expect(await driver.readGpuMemory(), isNull);
  });

  group('start', () {
    const config = ImageGenerationSessionConfig(
      files: {'model': _model, 'taesd': _taesd},
      backend: null,
      threads: 0,
    );

    test('loads the checkpoint and the tiny autoencoder', () async {
      final session = await driver.start(config);

      expect(session.modelVersion, isEmpty);
      expect(bridge.loadedFiles?.dartify(), {'model': _model, 'taesd': _taesd});
    });

    test('refuses a role the core cannot load', () async {
      for (final files in [
        {'model': _model, 'vae': _taesd},
        {'diffusionModel': _model},
        <String, String>{},
      ]) {
        await expectLater(
          driver.start(
            ImageGenerationSessionConfig(
              files: files,
              backend: null,
              threads: 0,
            ),
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
      }
      expect(bridge.calls, isNot(contains('loadImageModel')));
    });

    test('a rejected load reaches the caller', () async {
      bridge.failWith('loadImageModel', 'MODEL_LOAD_FAILED', 'out of memory');

      await expectLater(
        driver.start(config),
        throwsA(
          isA<LlamaModelException>().having(
            (error) => error.message,
            'message',
            contains('out of memory'),
          ),
        ),
      );
    });
  });

  group('session', () {
    late ImageGenerationSession session;
    const request = ImageGenerationSessionRequest(
      prompt: 'p',
      negativePrompt: 'n',
      width: 8,
      height: 8,
      steps: 2,
      guidanceScale: 1,
      seed: 3,
      count: 1,
    );

    setUp(() async {
      session = await driver.start(
        const ImageGenerationSessionConfig(
          files: {'model': _model},
          backend: null,
          threads: 0,
        ),
      );
    });

    test('reports only the sampling steps', () async {
      bridge.extraStages = [
        'conditioning',
        'preparing',
        'vae_encode',
        'upscaling',
      ];
      final steps = <(int, int)>[];

      final images = await session.generate(
        request,
        (step, total) => steps.add((step, total)),
      );

      expect(steps, [(0, 2), (1, 2), (2, 2)]);
      expect(images?.single, isA<GeneratedImage>());
      expect(images!.single.pixels, hasLength(8 * 8 * 3));
    });

    test('generates count images with consecutive seeds', () async {
      await session.generate(
        const ImageGenerationSessionRequest(
          prompt: 'p',
          negativePrompt: '',
          width: 8,
          height: 8,
          steps: 1,
          guidanceScale: 1,
          seed: 40,
          count: 3,
          sampler: ImageGenerationSampler.lcm,
          scheduler: ImageGenerationScheduler.karras,
        ),
        (_, _) {},
      );

      expect(bridge.requests.map((r) => r['seed']), [40, 41, 42]);
      expect(bridge.requests.last['sampleMethod'], 'lcm');
      expect(bridge.requests.last['scheduler'], 'karras');
    });

    test('names each sampler and scheduler the core knows', () async {
      for (final (sampler, name) in [
        (ImageGenerationSampler.euler, 'euler'),
        (ImageGenerationSampler.eulerAncestral, 'euler_a'),
        (ImageGenerationSampler.dpmpp2m, 'dpm++2m'),
        (ImageGenerationSampler.lcm, 'lcm'),
      ]) {
        bridge.requests.clear();
        await session.generate(
          ImageGenerationSessionRequest(
            prompt: 'p',
            negativePrompt: '',
            width: 8,
            height: 8,
            steps: 1,
            guidanceScale: 1,
            seed: 1,
            count: 1,
            sampler: sampler,
          ),
          (_, _) {},
        );
        expect(bridge.requests.single['sampleMethod'], name);
      }
      for (final (scheduler, name) in [
        (ImageGenerationScheduler.discrete, 'discrete'),
        (ImageGenerationScheduler.karras, 'karras'),
        (ImageGenerationScheduler.sgmUniform, 'sgm_uniform'),
        (ImageGenerationScheduler.simple, 'simple'),
      ]) {
        bridge.requests.clear();
        await session.generate(
          ImageGenerationSessionRequest(
            prompt: 'p',
            negativePrompt: '',
            width: 8,
            height: 8,
            steps: 1,
            guidanceScale: 1,
            seed: 1,
            count: 1,
            scheduler: scheduler,
          ),
          (_, _) {},
        );
        expect(bridge.requests.single['scheduler'], name);
      }
      expect(bridge.requests.single.containsKey('sampleMethod'), isFalse);
    });

    test(
      'refuses all new sampling selectors before calling the bridge',
      () async {
        for (final (sampler, scheduler) in [
          (ImageGenerationSampler.dpmpp2mSde, null),
          (ImageGenerationSampler.heun, null),
          (ImageGenerationSampler.resMultistep, null),
          (null, ImageGenerationScheduler.ays),
          (null, ImageGenerationScheduler.beta),
        ]) {
          final request = ImageGenerationSessionRequest(
            prompt: 'p',
            negativePrompt: '',
            width: 8,
            height: 8,
            steps: 1,
            guidanceScale: 1,
            seed: 1,
            count: 1,
            sampler: sampler,
            scheduler: scheduler,
          );
          final unsupported = throwsA(isA<LlamaUnsupportedException>());
          expect(
            () => (session as ImageRequestCheckSession).checkRequest(request),
            unsupported,
          );
          await expectLater(session.generate(request, (_, _) {}), unsupported);
        }
        expect(bridge.calls, isNot(contains('generateImage')));
      },
    );

    test('refuses custom sigmas before calling the bridge', () async {
      const request = ImageGenerationSessionRequest(
        prompt: 'p',
        negativePrompt: '',
        width: 8,
        height: 8,
        steps: 1,
        guidanceScale: 1,
        seed: 1,
        count: 1,
        sigmas: [1, 0],
      );
      final unsupported = throwsA(isA<LlamaUnsupportedException>());
      expect(
        () => (session as ImageRequestCheckSession).checkRequest(request),
        unsupported,
      );
      await expectLater(session.generate(request, (_, _) {}), unsupported);
      expect(bridge.calls, isNot(contains('generateImage')));
    });

    test('refuses a preview request before calling the bridge', () {
      expect(
        () => (session as ImageRequestCheckSession).checkRequest(
          const ImageGenerationSessionRequest(
            prompt: 'p',
            negativePrompt: '',
            width: 8,
            height: 8,
            steps: 1,
            guidanceScale: 1,
            seed: 1,
            count: 1,
            preview: ImagePreviewOptions(),
          ),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'bridge limitation',
            contains('WebGPU image bridge'),
          ),
        ),
      );
      expect(bridge.calls, isNot(contains('generateImage')));
    });

    test('refuses a flow shift the bridge cannot take', () {
      expect(
        () => (session as ImageRequestCheckSession).checkRequest(
          const ImageGenerationSessionRequest(
            prompt: 'p',
            negativePrompt: '',
            width: 8,
            height: 8,
            steps: 1,
            guidanceScale: 1,
            seed: 1,
            count: 1,
            flowShift: 3,
          ),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(bridge.calls, isNot(contains('generateImage')));
    });

    test('a cancel returns no images and leaves the session usable', () async {
      bridge.holdGeneration = Completer<void>();
      final running = session.generate(request, (_, _) {});
      await Future<void>.delayed(const Duration(milliseconds: 20));

      session.cancel();
      bridge.holdGeneration!.complete();

      expect(await running, isNull);
      expect(
        bridge.lastSignal?.getProperty<JSBoolean>('aborted'.toJS).toDart,
        isTrue,
      );
      bridge.holdGeneration = null;
      expect(await session.generate(request, (_, _) {}), hasLength(1));
    });

    test('a cancel with nothing running does nothing', () async {
      session.cancel();

      expect(await session.generate(request, (_, _) {}), hasLength(1));
    });

    test('a core failure reaches the caller', () async {
      bridge.failWith('generateImage', 'GENERATION_FAILED', 'device lost');

      await expectLater(
        session.generate(request, (_, _) {}),
        throwsA(isA<LlamaInferenceException>()),
      );
    });

    test('dispose ends the bridge worker once', () async {
      await session.dispose();
      await session.dispose();

      expect(bridge.disposeCount, 1);
    });
  });
}
