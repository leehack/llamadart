@Tags(['local-only'])
@Timeout(Duration(minutes: 20))
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_calls.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_io.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import 'package:llamadart/src/core/image/image_generation_driver.dart';
import 'package:llamadart/src/core/image/image_generation_driver_io.dart';
import 'package:test/test.dart';

const _hashes = {
  'model_index.json':
      'bb70b28c1499214cfccdab155a6ca9ca099d50c3237d38f36baf5a118d5ca856',
  'scheduler/scheduler_config.json':
      '10c2e4a45a28e046383ff6273e574ebd09dcb20937d8a2edb0038adf7e7cdfb5',
  'unet/diffusion_pytorch_model.safetensors':
      'c1e43f5fa892e1c54c99fc7caebf9c3426910ea5a730861ff89dead23b9f260e',
  'vae/diffusion_pytorch_model.safetensors':
      '6353737672c94b96174cb590f711eac6edf2fcce5b6e91aa9d73c5adc589ee48',
  'text_encoder/model.safetensors':
      '4d869e7dd2f03c80673e595f128046ae0063451ddf041821b537c44cedd712f7',
  'text_encoder_2/model.safetensors':
      'b2f6541a64af35bb59231e19c8efa840bdb076554ee17d4b418c4197ff07fc87',
};

// The locally built library and the pinned build share the same source ID.
// Only the probe receives its release label. The normal worker loads and
// calls the library selected by the prepared native-assets map.
StableDiffusionRuntimeStatus _probeLocalRelease({
  LlamaLogLevel logLevel = LlamaLogLevel.none,
}) => probeStableDiffusionRuntime(
  logLevel: logLevel,
  api: BundledStableDiffusionApi(
    resolveCalls: () => StableDiffusionCalls.tryResolve(
      releaseTag: Platform.environment['LLAMADART_DIFFUSERS_LOCAL_RELEASE']!,
    ),
  ),
);

void main() {
  final env = Platform.environment;
  final root = env['LLAMADART_DIFFUSERS_MODELS'];
  final runtime = env['LLAMADART_DIFFUSERS_NATIVE_RUNTIME'];
  final output = env['LLAMADART_IMAGE_OUTPUT_DIR'];
  final requested = env['LLAMADART_DIFFUSERS_BACKEND'];
  final missing = [root, runtime, output].any((v) => v == null || v.isEmpty);

  for (final (backend, device, size) in [
    ('cpu', ComputeDevice.cpu, 512),
    ('metal', ComputeDevice.gpu, 1024),
  ]) {
    if (requested != null && requested != 'auto' && requested != backend) {
      continue;
    }
    test(
      'SDXL Base Diffusers matches direct C on $backend',
      () async {
        expect(stableDiffusionHostTarget(), 'macos-arm64');
        if (env.containsKey('LLAMADART_DIFFUSERS_LOCAL_RELEASE')) {
          debugImageGenerationDriverOverride = createImageGenerationDriver(
            probe: _probeLocalRelease,
          );
          addTearDown(() => debugImageGenerationDriverOverride = null);
        }
        final destination = await Directory(output!).create(recursive: true);
        final executable = '${destination.path}/local-diffusers-reference';
        final compiled = await Process.run('clang', [
          '-I$runtime/include',
          'test/fixtures/local_diffusers_reference.c',
          '-L$runtime/lib',
          '-lstable-diffusion',
          '-Wl,-rpath,$runtime/lib',
          '-o',
          executable,
        ]);
        expect(
          compiled.exitCode,
          0,
          reason: '${compiled.stdout}${compiled.stderr}',
        );
        const prompt = 'A red fox in autumn leaves, natural light';
        final steps = backend == 'metal' ? 20 : 2;
        const cfg = 7.0;
        final rawPath = '${destination.path}/sdxl-$backend-native.rgb';
        final reference = await Process.run(executable, [
          root!,
          backend == 'metal' ? 'gpu' : backend,
          '$steps',
          '$cfg',
          prompt,
          rawPath,
          '$size',
          '$size',
        ]);
        await File(
          '${destination.path}/sdxl-$backend-native.log',
        ).writeAsString('${reference.stdout}${reference.stderr}');
        expect(
          reference.exitCode,
          0,
          reason: '${reference.stdout}${reference.stderr}',
        );
        expect(reference.stdout, contains('family=SDXL'));

        final load = Stopwatch()..start();
        final engine = await ImageGenerationEngine.load(
          ImageGenerationModel.localDiffusersDirectory(root, sha256: _hashes),
          params: ImageModelParams(
            device: device,
            threads: 2,
            flashAttention: false,
            vaeDirectConvolution: false,
          ),
        );
        load.stop();
        try {
          final capabilities = await engine.capabilities;
          expect(capabilities.modelVersion, 'SDXL');
          expect(capabilities.supportsLocalDiffusersDirectories, isTrue);
          expect(
            capabilities.backendName,
            backend == 'cpu' ? 'CPU' : startsWith('MTL'),
          );
          final generate = Stopwatch()..start();
          final image = (await engine.generateImage(
            ImageGenerationRequest(
              prompt: prompt,
              width: size,
              height: size,
              steps: steps,
              guidanceScale: cfg,
              seed: 42,
              sampler: ImageGenerationSampler.euler,
              scheduler: ImageGenerationScheduler.discrete,
            ),
          )).images.single;
          generate.stop();
          expect((image.width, image.height, image.channels), (size, size, 3));
          expect(image.pixels.toSet().length, greaterThan(32));
          final native = await File(rawPath).readAsBytes();
          final dartHash = sha256.convert(image.pixels).toString();
          final nativeHash = sha256.convert(native).toString();
          final receipt = jsonEncode({
            'backend': capabilities.backendName,
            'runtimeVersion': capabilities.runtimeVersion,
            'family': capabilities.modelVersion,
            'size': size,
            'steps': steps,
            'loadMillis': load.elapsedMilliseconds,
            'generateMillis': generate.elapsedMilliseconds,
            'rgbSha256': dartHash,
            'directCRgbSha256': nativeHash,
          });
          print(receipt);
          await File(
            '${destination.path}/sdxl-$backend.json',
          ).writeAsString(receipt);
          await File(
            '${destination.path}/sdxl-$backend.png',
          ).writeAsBytes(image.toPng());
          expect(dartHash, nativeHash);
        } finally {
          await engine.dispose();
        }
      },
      skip: missing
          ? 'Run image-local-diffusers-sdxl with the pinned Animagine directory.'
          : false,
    );
  }
}
