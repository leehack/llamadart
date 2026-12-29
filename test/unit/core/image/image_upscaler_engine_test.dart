import 'dart:async';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import 'package:llamadart/src/core/image/image_upscaler_driver.dart';
import 'package:test/test.dart';

void main() {
  late _Driver driver;
  final model = ImageUpscalerModel(ModelSource.path('upscaler.weights'));
  final unsupported = isA<LlamaUnsupportedException>();
  setUp(() {
    driver = _Driver();
    debugImageUpscalerDriverOverride = driver;
  });
  tearDown(() => debugImageUpscalerDriverOverride = null);

  test('device loss refuses GPU loads before resolving weights', () async {
    driver.gpuDeviceLost = true;
    for (final device in [ComputeDevice.gpu, ComputeDevice.auto]) {
      await expectLater(
        ImageUpscalerEngine.load(
          model,
          params: ImageUpscalerParams(device: device),
        ),
        throwsA(isA<LlamaGpuDeviceLostException>()),
      );
    }
    expect(driver.resolves, 0);
    expect(driver.starts, 0);
    final cpu = await ImageUpscalerEngine.load(
      model,
      params: const ImageUpscalerParams(device: ComputeDevice.cpu),
    );
    addTearDown(cpu.dispose);
    expect(driver.startedBackend, 'cpu');
  });

  test('preserves device loss in upscale task completion and result', () async {
    final engine = await ImageUpscalerEngine.load(model);
    addTearDown(engine.dispose);
    final task = engine.startUpscale(_request(4, 4));
    final error = LlamaGpuDeviceLostException('Restart the app process.');
    driver.session.fail(error);
    expect((await task.done).error, same(error));
    await expectLater(task.result, throwsA(same(error)));
  });

  for (final target in ['macos-arm64', 'linux-x64', 'windows-x64']) {
    test('$target refuses an older or incomplete native runtime', () async {
      driver.target = target;
      driver.supportsV1 = false;
      final caps = await ImageUpscalerEngine.checkRuntime();
      expect(caps.isSupported, isFalse);
      expect(caps.unsupportedReason, contains('v0.5.0-2'));
      expect(caps.supportsCancellation, isFalse);
      await expectLater(ImageUpscalerEngine.load(model), throwsA(unsupported));
      expect(driver.resolves, 0);
    });
  }

  test(
    'preserves an unavailable runtime reason before resolving weights',
    () async {
      driver.target = 'linux-x64';
      const reason = 'The installed runtime requires the Vulkan loader.';
      driver.unavailable = LlamaUnsupportedException(reason);
      final caps = await ImageUpscalerEngine.checkRuntime();
      expect(caps.isSupported, isFalse);
      expect(caps.unsupportedReason, reason);
      await expectLater(
        ImageUpscalerEngine.load(model),
        throwsA(
          unsupported.having((error) => error.message, 'message', reason),
        ),
      );
      expect(driver.resolves, 0);
      expect(driver.starts, 0);
    },
  );

  test('macOS arm64 auto prefers Metal and falls back to CPU', () async {
    expect((await ImageUpscalerEngine.checkRuntime()).backendName, 'MTL0');
    expect(
      (await ImageUpscalerEngine.checkRuntime(
        device: ComputeDevice.gpu,
      )).backendName,
      'MTL0',
    );
    expect(
      (await ImageUpscalerEngine.checkRuntime(
        device: ComputeDevice.cpu,
      )).backendName,
      'cpu',
    );
    driver.devices = ['CPU', 'Vulkan0'];
    expect((await ImageUpscalerEngine.checkRuntime()).backendName, 'cpu');
    for (final device in [ComputeDevice.gpu, ComputeDevice.npu]) {
      await expectLater(
        ImageUpscalerEngine.load(
          model,
          params: ImageUpscalerParams(device: device),
        ),
        throwsA(unsupported),
      );
    }
    expect(driver.resolves, 0);
  });

  for (final (target, tile) in [('linux-x64', 96), ('windows-x64', 80)]) {
    test(
      '$target runs ESRGAN on CPU by default and Vulkan on request',
      () async {
        driver
          ..target = target
          ..devices = ['MTL0', 'CPU', 'Vulkan0', 'Vulkan1']
          ..metalBytes = 1;
        for (final (device, backend) in [
          (ComputeDevice.auto, 'cpu'),
          (ComputeDevice.cpu, 'cpu'),
          (ComputeDevice.gpu, 'Vulkan0'),
        ]) {
          final engine = await ImageUpscalerEngine.load(
            model,
            params: ImageUpscalerParams(device: device),
          );
          addTearDown(engine.dispose);
          expect(
            (await ImageUpscalerEngine.checkRuntime(
              device: device,
            )).maxTileSize,
            tile,
          );
          final caps = await engine.capabilities;
          expect(caps.backendName, backend);
          expect(caps.architecture, 'esrgan');
          expect(caps.maxTileSize, tile);
          expect(driver.startedBackend, backend);
          expect(driver.startedTileSize, tile);
          // Only Metal backends read the Metal budget, which is too small here.
          final task = engine.startUpscale(_request(4, 4));
          driver.session.complete();
          await task.result;
        }
      },
    );

    test('$target refuses a missing Vulkan GPU and NPUs', () async {
      driver
        ..target = target
        ..devices = ['CPU', 'MTL0', 'CUDA0'];
      for (final (device, reason) in [
        (ComputeDevice.gpu, 'Vulkan'),
        (ComputeDevice.npu, 'npu'),
      ]) {
        final caps = await ImageUpscalerEngine.checkRuntime(device: device);
        expect(caps.isSupported, isFalse);
        expect(
          caps.unsupportedReason,
          allOf(contains(target), contains(reason)),
        );
        await expectLater(
          ImageUpscalerEngine.load(
            model,
            params: ImageUpscalerParams(device: device),
          ),
          throwsA(unsupported),
        );
      }
      expect(driver.resolves, 0);
    });
  }

  test(
    'desktop x64 rejects a tile larger than its limit before resolution',
    () async {
      for (final (target, limit, tile) in [
        ('linux-x64', 96, 97),
        ('linux-x64', 96, 128),
        ('windows-x64', 80, 81),
        ('windows-x64', 80, 128),
      ]) {
        driver.target = target;
        await expectLater(
          ImageUpscalerEngine.load(
            model,
            params: ImageUpscalerParams(tileSize: tile),
          ),
          throwsA(
            unsupported.having(
              (error) => error.message,
              'message',
              allOf(contains(target), contains('up to $limit ')),
            ),
          ),
        );
      }
      expect(driver.resolves, 0);
      expect(driver.starts, 0);
    },
  );

  test('resolves the Linux tile before both memory checks', () async {
    driver
      ..target = 'linux-x64'
      ..devices = ['CPU', 'Vulkan0'];
    final resident =
        256 * 1024 * 1024 + driver.weightBytes * 3 + 96 * 96 * 32768;
    driver.bytes = resident - 1;
    for (final device in [ComputeDevice.cpu, ComputeDevice.gpu]) {
      await expectLater(
        ImageUpscalerEngine.load(
          model,
          params: ImageUpscalerParams(device: device),
        ),
        throwsA(
          isA<LlamaImageMemoryException>().having(
            (error) => error.requiredBytes,
            'requiredBytes',
            resident,
          ),
        ),
      );
    }
    driver.bytes = resident;
    final engine = await ImageUpscalerEngine.load(model);
    addTearDown(engine.dispose);
    expect(driver.startedTileSize, 96);
    expect(
      () => engine.startUpscale(_request(1, 1)),
      throwsA(
        isA<LlamaImageMemoryException>().having(
          (error) => error.requiredBytes,
          'requiredBytes',
          resident + 4 * 4 * 24,
        ),
      ),
    );
  });

  test('macOS uses 128 by default and passes through explicit tiles', () async {
    for (final (params, expected) in [
      (const ImageUpscalerParams(), 128),
      (const ImageUpscalerParams(tileSize: 16), 16),
      (const ImageUpscalerParams(tileSize: 128), 128),
    ]) {
      final engine = await ImageUpscalerEngine.load(model, params: params);
      addTearDown(engine.dispose);
      expect((await engine.capabilities).maxTileSize, 128);
      expect(driver.startedTileSize, expected);
    }
  });

  for (final target in [
    'linux-arm64',
    'macos-x64',
    'android-arm64',
    'ios-arm64',
    'ios-arm64-sim',
    'ios-x64-sim',
    'windows-arm64',
    'web',
  ]) {
    test('$target refuses all upscaler devices before resolution', () async {
      driver.target = target;
      for (final device in ComputeDevice.values) {
        await expectLater(
          ImageUpscalerEngine.load(
            model,
            params: ImageUpscalerParams(device: device),
          ),
          throwsA(
            unsupported.having(
              (e) => e.message,
              'message',
              allOf(contains('MoSR'), contains(target)),
            ),
          ),
        );
      }
      expect(driver.resolves, 0);
    });
  }

  test(
    'refuses invalid params, explicit format and direct convolution',
    () async {
      for (final params in [
        const ImageUpscalerParams(threads: -1),
        const ImageUpscalerParams(threads: 4097),
        const ImageUpscalerParams(tileSize: 15),
        const ImageUpscalerParams(tileSize: 129),
      ]) {
        await expectLater(
          ImageUpscalerEngine.load(model, params: params),
          throwsA(isA<LlamaImageGenerationException>()),
        );
      }
      await expectLater(
        ImageUpscalerEngine.load(
          model,
          params: const ImageUpscalerParams(directConvolution: true),
        ),
        throwsA(unsupported),
      );
      await expectLater(
        ImageUpscalerEngine.load(
          ImageUpscalerModel(
            ModelSource.path('model.gguf', format: ModelFormat.gguf),
          ),
        ),
        throwsA(unsupported),
      );
      expect(driver.resolves, 0);
    },
  );

  test('accepts explicit thread bounds and the native default', () async {
    for (final threads in [0, 1, 4096]) {
      final engine = await ImageUpscalerEngine.load(
        model,
        params: ImageUpscalerParams(threads: threads),
      );
      expect(driver.startedThreads, threads);
      await engine.dispose();
    }
    expect(driver.resolves, 3);
  });

  test('refuses JSON tensor indexes before resolving or downloading', () async {
    for (final source in [
      ModelSource.path('weights.JSON'),
      ModelSource.url(
        Uri.parse('https://example.test/index.json?signature=private'),
      ),
      ModelSource.url(
        Uri.parse('https://example.test/index%2EJSON'),
        fileName: 'alias.pth',
      ),
      ModelSource.url(
        Uri.parse('https://example.test/opaque'),
        fileName: 'index.json',
      ),
      ModelSource.huggingFace(
        repoId: 'example/weights',
        filePath: 'index.json',
        fileName: 'alias.pth',
      ),
    ]) {
      await expectLater(
        ImageUpscalerEngine.load(ImageUpscalerModel(source)),
        throwsA(unsupported),
      );
      expect(driver.resolves, 0);
    }
  });

  test('also refuses a resolved JSON tensor index', () async {
    driver.resolvedPath = 'resolved.JSON';
    await expectLater(ImageUpscalerEngine.load(model), throwsA(unsupported));
    expect(driver.resolves, 1);
    expect(driver.starts, 0);
  });

  test(
    'dispose waits for an active task that cannot stop immediately',
    () async {
      final engine = await ImageUpscalerEngine.load(model);
      driver.session.finishOnCancel = false;
      final task = engine.startUpscale(_request(4, 4));
      final disposal = engine.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(driver.session.cancels, 1);
      expect(driver.session.disposals, 0);
      final events = task.events.toList();
      driver.session.complete();
      await disposal;
      expect((await task.done).state, ImageUpscaleCompletionState.cancelled);
      expect(await events, isEmpty);
      expect(driver.session.disposals, 1);
    },
  );

  test(
    'refreshes capabilities and rechecks output bounds with the new scale',
    () async {
      driver.session.info = (architecture: 'esrgan', scale: 2);
      final engine = await ImageUpscalerEngine.load(model);
      addTearDown(engine.dispose);
      expect((await engine.capabilities).scale, 2);
      final task = engine.startUpscale(_request(4, 4));
      driver.session.info = (architecture: 'esrgan', scale: 4);
      driver.session.complete();
      expect((await task.result).scale, 4);
      expect((await engine.capabilities).scale, 4);
      expect((await engine.capabilities).maxTileSize, 128);
      expect(
        () => engine.startUpscale(_request(65, 1, repeats: 4)),
        throwsA(isA<LlamaImageGenerationException>()),
      );
      driver.bytes = 830 * 1024 * 1024;
      expect(
        () => engine.startUpscale(_request(128, 128, repeats: 2)),
        throwsA(isA<LlamaImageMemoryException>()),
      );
      expect(driver.session.runs, 1);
    },
  );

  for (final (target, devices, device, backend, tileLimit) in [
    ('macos-arm64', ['CPU', 'MTL0'], ComputeDevice.cpu, 'cpu', 128),
    ('macos-arm64', ['CPU', 'MTL0'], ComputeDevice.gpu, 'MTL0', 128),
    ('linux-x64', ['CPU', 'Vulkan0'], ComputeDevice.cpu, 'cpu', 96),
    ('linux-x64', ['CPU', 'Vulkan0'], ComputeDevice.gpu, 'Vulkan0', 96),
    ('linux-x64', ['CPU', 'Vulkan0'], ComputeDevice.auto, 'cpu', 96),
    ('windows-x64', ['CPU', 'Vulkan1'], ComputeDevice.cpu, 'cpu', 80),
    ('windows-x64', ['CPU', 'Vulkan1'], ComputeDevice.gpu, 'Vulkan1', 80),
    ('windows-x64', ['CPU', 'Vulkan1'], ComputeDevice.auto, 'cpu', 80),
  ]) {
    test('$target runs PixelShuffle MoSR with ${device.name}', () async {
      driver
        ..target = target
        ..devices = devices;
      driver.session.info = (architecture: 'mosr', scale: 4);
      final engine = await ImageUpscalerEngine.load(
        model,
        params: ImageUpscalerParams(device: device),
      );
      addTearDown(engine.dispose);
      final caps = await engine.capabilities;
      expect(caps.architecture, 'mosr');
      expect(caps.scale, 4);
      expect(caps.backendName, backend);
      expect(caps.maxTileSize, tileLimit);
      expect(driver.startedTileSize, tileLimit);
      final task = engine.startUpscale(_request(4, 4));
      driver.session.complete();
      expect((await task.result).scale, 4);
    });
  }

  for (final target in ['linux-x64', 'windows-x64']) {
    test('$target refuses MoSR on an unreported Vulkan device', () async {
      driver
        ..target = target
        ..devices = ['CPU', 'CUDA0'];
      driver.session.info = (architecture: 'mosr', scale: 4);
      await expectLater(
        ImageUpscalerEngine.load(
          model,
          params: const ImageUpscalerParams(device: ComputeDevice.gpu),
        ),
        throwsA(
          unsupported.having((e) => e.message, 'message', contains('Vulkan')),
        ),
      );
      expect(driver.starts, 0);
    });

    for (final family in ['mosr-gps', 'mosr-dys']) {
      test('$target refuses $family at load', () async {
        driver.target = target;
        driver.session.info = (architecture: family, scale: 4);
        await expectLater(
          ImageUpscalerEngine.load(
            model,
            params: const ImageUpscalerParams(device: ComputeDevice.cpu),
          ),
          throwsA(
            unsupported.having(
              (e) => e.message,
              'message',
              allOf(contains(family), contains(target)),
            ),
          ),
        );
        expect(driver.session.runs, 0);
        expect(driver.session.disposals, 1);
      });
    }
  }

  for (final (family, scale) in [
    ('mosr', 0),
    ('mosr-gps', 4),
    ('mosr-dys', 4),
  ]) {
    test('macOS arm64 refuses $family with scale $scale at load', () async {
      driver.session.info = (architecture: family, scale: scale);
      await expectLater(ImageUpscalerEngine.load(model), throwsA(unsupported));
      expect(driver.session.runs, 0);
      expect(driver.session.disposals, 1);
    });
  }

  test(
    'accounts for a larger replacement weight file before dispatch',
    () async {
      driver.bytes = 830 * 1024 * 1024;
      final engine = await ImageUpscalerEngine.load(model);
      addTearDown(engine.dispose);
      driver.weightBytes = 64 * 1024 * 1024;
      expect(
        () => engine.startUpscale(_request(4, 4)),
        throwsA(
          isA<LlamaImageMemoryException>().having(
            (error) => error.weightBytes,
            'weightBytes',
            driver.weightBytes,
          ),
        ),
      );
      expect(driver.session.runs, 0);
    },
  );

  test('checks the output limits before dispatching to the driver', () async {
    final engine = await ImageUpscalerEngine.load(model);
    addTearDown(engine.dispose);
    for (final (width, height) in [(65, 1), (33, 32)]) {
      expect(
        () => engine.startUpscale(_request(width, height, repeats: 4)),
        throwsA(isA<LlamaImageGenerationException>()),
      );
    }
    expect(driver.session.runs, 0);
  });

  test('memory checks account for tile size and output pixels', () async {
    driver.bytes = 512 * 1024 * 1024;
    await expectLater(
      ImageUpscalerEngine.load(model),
      throwsA(
        isA<LlamaImageMemoryException>().having(
          (e) => e.requiredBytes,
          'requiredBytes',
          greaterThan(driver.bytes),
        ),
      ),
    );
    final engine = await ImageUpscalerEngine.load(
      model,
      params: const ImageUpscalerParams(tileSize: 16),
    );
    addTearDown(engine.dispose);
    final resident =
        256 * 1024 * 1024 + driver.weightBytes * 3 + 16 * 16 * 32768;
    expect(
      () => engine.startUpscale(_request(256, 256, repeats: 2)),
      throwsA(
        isA<LlamaImageMemoryException>().having(
          (error) => error.requiredBytes,
          'requiredBytes',
          resident + 4096 * 4096 * 24,
        ),
      ),
    );
    expect(driver.session.runs, 0);
  });

  test('memory checks use the budget of the loaded backend', () async {
    for (final (device, limitMetal) in [
      (ComputeDevice.gpu, true),
      (ComputeDevice.cpu, false),
    ]) {
      driver
        ..bytes = 1 << 30
        ..metalBytes = 1 << 30;
      final engine = await ImageUpscalerEngine.load(
        model,
        params: ImageUpscalerParams(device: device),
      );
      addTearDown(engine.dispose);
      limitMetal ? driver.metalBytes = 1 : driver.bytes = 1;
      expect(
        () => engine.startUpscale(_request(4, 4)),
        throwsA(
          isA<LlamaImageMemoryException>().having(
            (e) => e.source,
            'source',
            limitMetal ? 'test Metal' : 'test host',
          ),
        ),
      );
    }
  });

  test('single flight, cancellation, reuse and idempotent disposal', () async {
    final engine = await ImageUpscalerEngine.load(model);
    expect((await engine.capabilities).architecture, 'esrgan');
    expect((await engine.capabilities).scale, 4);
    final request = _request(4, 4);
    final cancelled = engine.startUpscale(request);
    expect(
      () => engine.startUpscale(request),
      throwsA(isA<LlamaStateException>()),
    );
    cancelled.cancel();
    expect((await cancelled.done).state, ImageUpscaleCompletionState.cancelled);
    expect(await cancelled.events.toList(), isEmpty);
    final task = engine.startUpscale(request);
    final events = task.events.toList();
    driver.session.complete();
    expect((await task.result).scale, 4);
    expect(await events, [
      isA<ImageUpscaleProgressEvent>(),
      isA<ImageUpscaleFinalEvent>(),
    ]);
    final pending = engine.startUpscale(request);
    final disposal = engine.dispose();
    expect(engine.dispose(), same(disposal));
    await disposal;
    expect(engine.isDisposed, isTrue);
    expect((await engine.capabilities).isSupported, isFalse);
    expect((await pending.done).state, ImageUpscaleCompletionState.cancelled);
    expect(driver.session.disposals, 1);
  });
}

ImageUpscaleRequest _request(int width, int height, {int repeats = 1}) =>
    ImageUpscaleRequest(
      image: ImageUpscalePixels.rgb(
        width: width,
        height: height,
        pixels: Uint8List(width * height * 3),
      ),
      repeats: repeats,
    );

final class _Driver implements ImageUpscalerDriver {
  bool supportsV1 = true;
  bool gpuDeviceLost = false;
  List<String> devices = ['CPU', 'MTL0'];
  int resolves = 0;
  int starts = 0;
  String resolvedPath = 'weights';
  int bytes = 1 << 30;
  int? metalBytes;
  int weightBytes = 1024;
  final session = _Session();

  @override
  String target = 'macos-arm64';
  String? startedBackend;
  int? startedTileSize;
  int? startedThreads;
  LlamaUnsupportedException? unavailable;

  @override
  Future<StableDiffusionRuntimeStatus> probe() async {
    final reason = unavailable;
    if (reason != null) return StableDiffusionRuntimeStatus.unavailable(reason);
    return StableDiffusionRuntimeStatus.available(
      version: 'test',
      commit: 'test',
      supportsUpscalerV1: supportsV1,
      gpuDeviceLost: gpuDeviceLost,
      devices: [
        for (final name in devices)
          StableDiffusionDevice(name: name, description: name),
      ],
    );
  }

  @override
  Future<String> resolveFile(
    ModelSource source,
    ModelFileStore store,
    ModelLoadOptions download,
    ModelDownloadProgressCallback? onProgress,
  ) async {
    resolves++;
    return resolvedPath;
  }

  @override
  int? fileSize(String path) => weightBytes;

  @override
  ImageUpscalerMemoryBudget? budget({required bool metal}) => metal
      ? (bytes: metalBytes ?? bytes, source: 'test Metal')
      : (bytes: bytes, source: 'test host');

  @override
  Future<ImageUpscalerSession> start(
    String path,
    String backend,
    ImageUpscalerParams params,
  ) async {
    starts++;
    startedBackend = backend;
    startedTileSize = params.tileSize;
    startedThreads = params.threads;
    return session;
  }
}

final class _Session implements ImageUpscalerSession {
  int disposals = 0;
  int runs = 0;
  int cancels = 0;
  bool finishOnCancel = true;
  late Completer<ImageUpscaleResult?> _pending;
  late void Function(ImageUpscaleProgressEvent) _report;

  @override
  ImageUpscalerInfo info = (architecture: 'esrgan', scale: 4);

  @override
  Future<ImageUpscaleResult?> upscale(
    ImageUpscaleRequest request,
    void Function(ImageUpscaleProgressEvent) onProgress,
  ) {
    runs++;
    _report = onProgress;
    _pending = Completer<ImageUpscaleResult?>();
    return _pending.future;
  }

  @override
  void cancel() {
    cancels++;
    if (finishOnCancel) _pending.complete();
  }

  @override
  Future<void> dispose() async => disposals++;

  void fail(LlamaException error) => _pending.completeError(error);

  void complete() {
    _report(const ImageUpscaleProgressEvent(0, 6));
    _pending.complete(
      ImageUpscaleResult(
        image: GeneratedImage(
          width: 16,
          height: 16,
          channels: 3,
          pixels: Uint8List(768),
        ),
        scale: 4,
        elapsed: Duration.zero,
      ),
    );
  }
}
