@Tags(['local-only'])
@Timeout(Duration(minutes: 20))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_calls.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_io.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import 'package:llamadart/src/core/image/image_generation_driver.dart';
import 'package:llamadart/src/core/image/image_generation_driver_io.dart';
import 'package:llamadart/src/core/image/local_diffusers_model.dart';
import 'package:test/test.dart';

import 'support/local_diffusers_reference.dart';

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

const _f32Hashes = {
  'model_index.json':
      '6d7b93508390ab91ac5bfbe4aeb4dc2d83f7bb1b05fb069d714b5b0c75f70d44',
  'scheduler/scheduler_config.json':
      'af3e45a949aff8b8341ab8b811429ec03fee857a700a1d9477363e4fff9666e2',
  'unet/diffusion_pytorch_model.safetensors':
      '357650fbfb3c7b4d94c1f5fd7664da819ad1ff5a839430484b4ec422d03f710a',
  'vae/diffusion_pytorch_model.safetensors':
      '1598f3d24932bcfe6634e8b618ea1e30ab1d57f5aad13a6d2de446d2199f2341',
  'text_encoder/model.safetensors':
      '5c3d6454dd2d23414b56aa1b5858a72487a656937847b6fea8d0606d7a42cdbc',
  'text_encoder_2/model.safetensors':
      '3a6032f63d37ae02bbc74ccd6a27440578cd71701f96532229d0154f55a8d3ff',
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
  final f32Root = env['LLAMADART_DIFFUSERS_SDXL_F32_DIR'];
  final runtime = env['LLAMADART_DIFFUSERS_NATIVE_RUNTIME'];
  final output = env['LLAMADART_IMAGE_OUTPUT_DIR'];
  final requested = env['LLAMADART_DIFFUSERS_BACKEND'];
  final missing = [root, runtime, output].any((v) => v == null || v.isEmpty);

  for (final (backend, device, size) in [
    ('cpu', ComputeDevice.cpu, 512),
    (localDiffusersGpu, ComputeDevice.gpu, 1024),
  ]) {
    if (requested != null && requested != 'auto' && requested != backend) {
      continue;
    }
    const prompt = 'A red fox in autumn leaves, natural light';
    final steps = backend == 'cpu' ? 2 : 20;
    const cfg = 7.0;
    final skip = missing
        ? 'Run image-local-diffusers-sdxl with the pinned Animagine directory.'
        : null;

    Future<(Uint8List, Map<String, num>)> prepareOracle() async {
      expectLocalDiffusersHost();
      final destination = await Directory(output!).create(recursive: true);
      final executable = await compileLocalDiffusersReference(
        runtime!,
        '${destination.path}/local-diffusers-reference',
      );
      final rawPath = '${destination.path}/sdxl-$backend-native.rgb';
      final reference = await runLocalDiffusersReference(executable, runtime, [
        root!,
        backend == 'cpu' ? 'cpu' : 'gpu',
        '$steps',
        '$cfg',
        prompt,
        rawPath,
        '$size',
        '$size',
      ]);
      final log = localDiffusersReferenceLog(reference);
      await File(
        '${destination.path}/sdxl-$backend-native.log',
      ).writeAsString(log);
      expect(reference.exitCode, 0, reason: log);
      expect(reference.stdout, contains('family=SDXL'));
      final weightEvidence = await localDiffusersWeightEvidence(
        LocalDiffusersModel(root),
        log,
        expectedMarginMiB: -7.50,
      );

      return (await File(rawPath).readAsBytes(), weightEvidence);
    }

    Future<void> compare((Uint8List, Map<String, num>) oracle) async {
      final (native, weightEvidence) = oracle;
      expectLocalDiffusersHost();
      if (env.containsKey('LLAMADART_DIFFUSERS_LOCAL_RELEASE')) {
        debugImageGenerationDriverOverride = createImageGenerationDriver(
          probe: _probeLocalRelease,
        );
        addTearDown(() => debugImageGenerationDriverOverride = null);
      }
      final destination = await Directory(output!).create(recursive: true);
      final load = Stopwatch()..start();
      final engine = await ImageGenerationEngine.load(
        ImageGenerationModel.localDiffusersDirectory(root!, sha256: _hashes),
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
        expect(capabilities.backendName, localDiffusersDeviceName(backend));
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
        final dartHash = sha256.convert(image.pixels).toString();
        final nativeHash = sha256.convert(native).toString();
        final receipt = jsonEncode({
          'backend': capabilities.backendName,
          'runtimeVersion': capabilities.runtimeVersion,
          'family': capabilities.modelVersion,
          'size': size,
          'steps': steps,
          'weightEstimate': weightEvidence,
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
    }

    if (backend == 'cpu') {
      group('SDXL Base Diffusers on CPU', () {
        (Uint8List, Map<String, num>)? oracle;
        var compared = false;
        test('prepares the direct-C oracle', () async {
          oracle = await prepareOracle();
        }, skip: skip);
        test('matches direct C', () async {
          final prepared = oracle;
          expect(prepared, isNotNull, reason: 'Requires the direct-C oracle');
          await compare(prepared!);
          compared = true;
        }, skip: skip);
        if (!missing) {
          tearDownAll(() {
            expect(
              compared,
              isTrue,
              reason: 'Requires the Dart/direct-C comparison',
            );
          });
        }
      });
    } else {
      test('SDXL Base Diffusers matches direct C on $backend', () async {
        await compare(await prepareOracle());
      }, skip: skip);
    }
    if (f32Root != null && f32Root.isNotEmpty) {
      final prefix = '$output/sdxl-f32-$backend';
      final f32Skip = runtime == null || output == null;

      Future<String> loadF32() async {
        expectLocalDiffusersHost();
        final destination = await Directory(output!).create(recursive: true);
        final executable = await compileLocalDiffusersReference(
          runtime!,
          '${destination.path}/local-diffusers-reference',
        );
        final reference =
            await runLocalDiffusersReference(executable, runtime, [
              f32Root,
              backend == 'cpu' ? 'cpu' : 'gpu',
              '1',
              '1',
              'A red fox',
              '$prefix-native.rgb',
              '64',
              '64',
            ]);
        final log = localDiffusersReferenceLog(reference);
        await File('$prefix-native.log').writeAsString(log);
        expect(reference.exitCode, 0, reason: log);
        expect(reference.stdout, contains('family=SDXL'));
        return log;
      }

      Future<void> accountF32(String log) async {
        final weights = await localDiffusersWeightEvidence(
          LocalDiffusersModel(f32Root, sha256: _f32Hashes),
          log,
          expectedMarginMiB: 0.32,
        );
        final receipt = jsonEncode({'backend': backend, ...weights});
        await File('$prefix.json').writeAsString(receipt);
        print(receipt);
      }

      if (backend == 'cpu') {
        group('SDXL Base F32 on CPU', () {
          String? nativeLog;
          var accounted = false;
          test('loads the canonical weights in direct C', () async {
            nativeLog = await loadF32();
          }, skip: f32Skip);
          test('matches the canonical weight estimate', () async {
            final log = nativeLog;
            expect(log, isNotNull, reason: 'Requires the direct-C load');
            await accountF32(log!);
            accounted = true;
          }, skip: f32Skip);
          if (!f32Skip) {
            tearDownAll(() {
              expect(accounted, isTrue, reason: 'Requires the weight estimate');
            });
          }
        });
      } else {
        test('SDXL Base F32 canonical weight accounting on $backend', () async {
          await accountF32(await loadF32());
        }, skip: f32Skip);
      }
    }
  }
}
