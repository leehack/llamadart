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

  test(
    'older or incomplete native runtime refuses before file resolution',
    () async {
      driver.supportsV1 = false;
      final caps = await ImageUpscalerEngine.checkRuntime();
      expect(caps.isSupported, isFalse);
      expect(caps.unsupportedReason, contains('v0.5.0-2'));
      expect(caps.supportsCancellation, isFalse);
      await expectLater(ImageUpscalerEngine.load(model), throwsA(unsupported));
      expect(driver.resolves, 0);
    },
  );

  test(
    'admits only macOS arm64 CPU or Metal and enforces explicit GPU',
    () async {
      expect((await ImageUpscalerEngine.checkRuntime()).backendName, 'MTL0');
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
      for (final target in [
        'linux-x64',
        'macos-x64',
        'android-arm64',
        'ios-arm64',
        'windows-x64',
      ]) {
        driver.target = target;
        await expectLater(
          ImageUpscalerEngine.load(model),
          throwsA(unsupported),
        );
      }
      expect(driver.resolves, 0);
    },
  );

  test(
    'refuses invalid params, explicit format and direct convolution',
    () async {
      for (final params in [
        const ImageUpscalerParams(threads: -1),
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

  test(
    'closes the native session when the loaded family is unqualified',
    () async {
      driver.session.info = (architecture: 'mosr', scale: 4);
      await expectLater(
        ImageUpscalerEngine.load(model),
        throwsA(
          unsupported.having((e) => e.message, 'message', contains('mosr')),
        ),
      );
      expect(driver.session.disposals, 1);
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
    driver.bytes = 3 * 1024 * 1024;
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
    expect(
      () => engine.startUpscale(_request(64, 64, repeats: 2)),
      throwsA(isA<LlamaImageMemoryException>()),
    );
    expect(driver.session.runs, 0);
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
  List<String> devices = ['CPU', 'MTL0'];
  int resolves = 0;
  int bytes = 1 << 30;
  final session = _Session();

  @override
  String target = 'macos-arm64';

  @override
  Future<StableDiffusionRuntimeStatus> probe() async =>
      StableDiffusionRuntimeStatus.available(
        version: 'test',
        commit: 'test',
        supportsUpscalerV1: supportsV1,
        devices: [
          for (final name in devices)
            StableDiffusionDevice(name: name, description: name),
        ],
      );

  @override
  Future<String> resolveFile(
    ModelSource source,
    ModelFileStore store,
    ModelLoadOptions download,
    ModelDownloadProgressCallback? onProgress,
  ) async {
    resolves++;
    return 'weights';
  }

  @override
  int? fileSize(String path) => 1024;

  @override
  ImageUpscalerMemoryBudget? budget({required bool metal}) =>
      (bytes: bytes, source: metal ? 'test Metal' : 'test host');

  @override
  Future<ImageUpscalerSession> start(
    String path,
    String backend,
    ImageUpscalerParams params,
  ) async => session;
}

final class _Session implements ImageUpscalerSession {
  int disposals = 0;
  int runs = 0;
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
  void cancel() => _pending.complete();

  @override
  Future<void> dispose() async => disposals++;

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
