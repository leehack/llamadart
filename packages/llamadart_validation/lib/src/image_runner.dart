import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';

import 'image_capability_evidence.dart';
import 'image_catalog.dart';
import 'runner.dart' show redactDiagnostic;

/// Image-generation public API used by [runImageValidation].
abstract interface class ImageValidationAdapter {
  /// `ImageGenerationEngine.checkRuntime`, before any model is loaded.
  Future<ImageGenerationCapabilities> checkRuntime();

  /// Loads the verified checkpoint on the profile's device.
  Future<void> load();

  /// `ImageGenerationEngine.capabilities` of the loaded or disposed engine.
  Future<ImageGenerationCapabilities> capabilities();

  /// Generates [request] on the loaded engine.
  Future<ImageGenerationResult> generate(ImageGenerationRequest request);

  /// Disposes the loaded engine; its [capabilities] stay readable.
  Future<void> dispose();
}

/// [ImageGenerationEngine] on the CPU (`cpu`) or the default GPU (`metal`).
class PublicImageValidationAdapter implements ImageValidationAdapter {
  PublicImageValidationAdapter({required this.modelPath, required this.backend})
    : _device = switch (backend) {
        'cpu' => ComputeDevice.cpu,
        'metal' => ComputeDevice.gpu,
        _ => throw ArgumentError('Image backend must be cpu or metal'),
      };

  final String modelPath;
  final String backend;
  final ComputeDevice _device;
  ImageGenerationEngine? _engine;

  ImageGenerationEngine get _loaded =>
      _engine ?? (throw StateError('Image engine is not loaded'));

  @override
  Future<ImageGenerationCapabilities> checkRuntime() =>
      ImageGenerationEngine.checkRuntime();

  @override
  Future<void> load() async {
    _engine = await ImageGenerationEngine.load(
      ImageGenerationModel(ModelSource.path(modelPath)),
      params: ImageModelParams(device: _device),
    );
  }

  @override
  Future<ImageGenerationCapabilities> capabilities() => _loaded.capabilities;

  @override
  Future<ImageGenerationResult> generate(ImageGenerationRequest request) =>
      _loaded.generateImage(request);

  @override
  Future<void> dispose() async => _engine?.dispose();
}

/// Runs `I01.capabilities` and `I02.generate` for a locked SDXS image
/// [profile] on [host] (`Abi.current()`), and returns an
/// `image_capability_validation` report. [savePng] receives each generated
/// PNG with its run index.
///
/// `I01.capabilities` records the runtime snapshot before load, the loaded
/// engine's and the disposed engine's; [imageCapabilityProblems] must find
/// none. `I02.generate` runs the [imageGenerationFixture] seeds and
/// [imageGenerationProblems] must find none in its records and PNGs. The
/// result is diagnostic and never qualified.
Future<Map<String, Object?>> runImageValidation(
  ImageValidationAdapter adapter, {
  required Map<String, dynamic> profile,
  required String host,
  Future<void> Function(int index, Uint8List png)? savePng,
}) async {
  final backend = profile['backend'] as String;
  if (imageProfileCaseIds(profile).isEmpty) {
    throw ArgumentError('Profile selects no image capability case');
  }
  final checks = <Map<String, Object?>>[];
  final pngs = <Uint8List>[];
  final snapshots = <String, Object?>{};
  Future<bool> check(
    String id,
    Future<Map<String, Object?>> Function() action,
  ) async {
    try {
      final result = await action();
      checks.add({
        'id': id,
        'status': result['predicate_passed'] == false ? 'FAIL' : 'PASS',
        ...result,
      });
      return result['predicate_passed'] != false;
    } catch (error) {
      checks.add({
        'id': id,
        'status': 'FAIL',
        'error_type': '${error.runtimeType}',
        'message': redactDiagnostic('$error'),
      });
      return false;
    }
  }

  await check('runtime', () async {
    snapshots['runtime'] = imageCapabilitySnapshot(
      await adapter.checkRuntime(),
    );
    return {};
  });
  final loaded = await check('load', () async {
    await adapter.load();
    snapshots['loaded'] = imageCapabilitySnapshot(await adapter.capabilities());
    return {};
  });
  if (loaded) {
    await check('I02.generate', () async {
      final fixture = imageGenerationFixture;
      final engineBackendName = (await adapter.capabilities()).backendName;
      Map<String, Object?>? requestRecord;
      final runs = <Map<String, Object?>>[];
      for (final (index, seed) in (fixture['seeds']! as List<int>).indexed) {
        final request = ImageGenerationRequest(
          prompt: fixture['prompt']! as String,
          width: fixture['width']! as int,
          height: fixture['height']! as int,
          steps: fixture['steps']! as int,
          guidanceScale: fixture['guidance_scale']! as double,
          seed: seed,
          sampler: ImageGenerationSampler.values.byName(
            fixture['sampler']! as String,
          ),
          scheduler: ImageGenerationScheduler.values.byName(
            fixture['scheduler']! as String,
          ),
        );
        requestRecord ??= {
          'prompt': request.prompt,
          'width': request.width,
          'height': request.height,
          'steps': request.steps,
          'guidance_scale': request.guidanceScale,
          'sampler': request.sampler?.name,
          'scheduler': request.scheduler?.name,
        };
        final watch = Stopwatch()..start();
        final result = await adapter.generate(request);
        final elapsed = watch.elapsedMicroseconds / 1000;
        final image = result.images.first;
        final png = image.toPng();
        pngs.add(png);
        await savePng?.call(index, png);
        runs.add({
          // The seed the engine reports it generated with, not the request's.
          'seed': result.seed,
          'images': result.images.length,
          'width': image.width,
          'height': image.height,
          'channels': image.channels,
          'pixel_sha256': sha256.convert(image.pixels).toString(),
          'distinct_colors': image.channels == 3
              ? distinctRgbColors(image.pixels)
              : 0,
          'png_sha256': sha256.convert(png).toString(),
          'png_bytes': png.length,
          'elapsed_ms': elapsed,
        });
      }
      final evidence = <String, Object?>{
        'request': requestRecord,
        'engine_backend_name': engineBackendName,
        'runs': runs,
      };
      final problems = imageGenerationProblems(
        evidence,
        backend: backend,
        pngs: pngs,
      );
      return {
        ...evidence,
        'problems': problems,
        'predicate_passed': problems.isEmpty,
      };
    });
  }
  await check('dispose', () async {
    await adapter.dispose();
    if (loaded) {
      snapshots['disposed'] = imageCapabilitySnapshot(
        await adapter.capabilities(),
      );
    }
    return {};
  });
  await check('I01.capabilities', () async {
    final evidence = <String, Object?>{
      'catalog_version': imageCapabilityCatalogVersion,
      'fields': imageCapabilityFields,
      'snapshots': snapshots,
    };
    final problems = imageCapabilityProblems(
      evidence,
      backend: backend,
      host: host,
    );
    return {
      ...evidence,
      'problems': problems,
      'predicate_passed': problems.isEmpty,
    };
  });
  final report = <String, Object?>{
    'schema_version': 1,
    'kind': 'image_capability_validation',
    'catalog_version': imageCapabilityCatalogVersion,
    'profile': profile,
    'backend': backend,
    'host': host,
    'qualified': false,
    'qualification_reason':
        'Diagnostic local run; requires sealed runtime provenance and target '
        'hardware evidence.',
    'checks': checks,
  };
  report['functional_pass'] =
      checks.every((entry) => entry['status'] == 'PASS') &&
      verifyImageCapabilityJournal(report, pngs: pngs).isEmpty;
  return report;
}
