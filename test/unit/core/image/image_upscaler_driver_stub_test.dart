@TestOn('browser')
library;

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import 'package:llamadart/src/core/image/image_upscaler_driver.dart';
import 'package:test/test.dart';

void main() {
  final model = ImageUpscalerModel(
    ModelSource.url(Uri.https('example.test', 'weights')),
  );
  final webRefusal = isA<LlamaUnsupportedException>().having(
    (error) => error.message,
    'message',
    contains('Web'),
  );

  test('public browser probe and load refuse without native assets', () async {
    final status = await ImageUpscalerEngine.checkRuntime();
    expect(status.isSupported, isFalse);
    expect(status.unsupportedReason, contains('Web'));
    await expectLater(ImageUpscalerEngine.load(model), throwsA(webRefusal));
  });

  test('refuses before calling the browser file resolver', () async {
    debugImageUpscalerDriverOverride = _FailingWebDriver();
    addTearDown(() => debugImageUpscalerDriverOverride = null);
    await expectLater(ImageUpscalerEngine.load(model), throwsA(webRefusal));
  });
}

final class _FailingWebDriver implements ImageUpscalerDriver {
  @override
  String get target => 'Web';

  @override
  Future<StableDiffusionRuntimeStatus> probe() async =>
      const StableDiffusionRuntimeStatus.available(
        version: 'test',
        commit: 'test',
        devices: [],
        supportsUpscalerV1: true,
      );

  @override
  Future<String> resolveFile(
    ModelSource source,
    ModelFileStore store,
    ModelLoadOptions download,
    ModelDownloadProgressCallback? onProgress,
  ) async => throw StateError('Browser file resolver was called.');

  @override
  int? fileSize(String path) => throw UnimplementedError();

  @override
  ImageUpscalerMemoryBudget? budget({required bool metal}) =>
      throw UnimplementedError();

  @override
  Future<ImageUpscalerSession> start(
    String path,
    String backend,
    ImageUpscalerParams params,
  ) => throw UnimplementedError();
}
