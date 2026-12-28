@Tags(['local-only'])
@Timeout(Duration(minutes: 20))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_memory.dart';
import 'package:llamadart/src/core/image/local_diffusers_model.dart';
import 'package:test/test.dart';

import 'support/local_diffusers_reference.dart';

const _prompt = 'A red fox in autumn leaves, natural light';
const _epsilonHashes = {
  'model_index.json':
      '679fe7c2a03a419a046f4330bb2e32570d96e7a6da51b7df147d4a87bc7f775c',
  'scheduler/scheduler_config.json':
      '5599066c725fc2747a201fa3165ad7c8c3de3be629ce325451752e8f94c0d1ae',
  'unet/diffusion_pytorch_model.safetensors':
      '40ec400881e27d1376c7c95c5bd495f407b33756e80eb6365e301c33a07af6e5',
  'vae/diffusion_pytorch_model.safetensors':
      '3e4c08995484ee61270175e9e7a072b66a6e4eeb5f0c266667fe1f45b90daf9a',
  'text_encoder/model.safetensors':
      'bc1827c465450322616f06dea41596eac7d493f4e95904dcb51f0fc745c4e13f',
};
const _velocityHashes = {
  'model_index.json':
      '14d34c52a8afbe01d22767226074ebb4367b59fe817cd7428e1d099125b7e34b',
  'scheduler/scheduler_config.json':
      '4cd9b9597ca64549df35016ca02bd3450ecbac70ccd8b0465b018be4ba54fe4b',
  'unet/diffusion_pytorch_model.safetensors':
      '8a3a4d7978884c5e4ef00b62641b1b544b257be2f6715d984188610ad6475ad2',
  'vae/diffusion_pytorch_model.safetensors':
      '3e4c08995484ee61270175e9e7a072b66a6e4eeb5f0c266667fe1f45b90daf9a',
  'text_encoder/model.safetensors':
      '681c555376658c81dc273f2d737a2aeb23ddb6d1d8e5b3a7064636d359a22668',
};

void main() {
  final env = Platform.environment;
  final epsilon = env['LLAMADART_DIFFUSERS_MODELS'];
  final velocity = env['LLAMADART_DIFFUSERS_SD2_VPRED_DIR'];
  final gguf = env['LLAMADART_DIFFUSERS_SD_TURBO_GGUF'];
  final runtime = env['LLAMADART_DIFFUSERS_NATIVE_RUNTIME'];
  final output = env['LLAMADART_IMAGE_OUTPUT_DIR'];
  final requested = env['LLAMADART_DIFFUSERS_BACKEND'] ?? 'auto';
  final missing = [
    epsilon,
    velocity,
    gguf,
    runtime,
    output,
  ].any((value) => value == null || value.isEmpty);
  final skip = missing
      ? 'Run image-local-diffusers-sd2 with pinned files.'
      : null;
  late String executable;
  var vulkanFlash = false;

  setUpAll(() async {
    if (missing) return;
    expectLocalDiffusersHost();
    if (!Platform.isMacOS && requested != 'cpu') {
      final gpus = readStableDiffusionGpuMemory();
      final gpu =
          gpus?.where((gpu) => !gpu.integrated).firstOrNull ??
          gpus?.firstOrNull;
      vulkanFlash =
          gpu != null &&
          RegExp(
            r'^Vulkan[0-9]+ \(NVIDIA\b',
            caseSensitive: false,
          ).hasMatch(gpu.name);
      if (env['LLAMADART_DIFFUSERS_VULKAN_DEVICE'] == 'NVIDIA') {
        expect(
          vulkanFlash,
          isTrue,
          reason: 'Expected an NVIDIA Vulkan device.',
        );
      }
    }
    await Directory(output!).create(recursive: true);
    final scratch = await Directory.systemTemp.createTemp('sd2-reference-');
    addTearDown(() => scratch.delete(recursive: true));
    executable = await compileLocalDiffusersReference(
      runtime!,
      '${scratch.path}/local-diffusers-reference',
    );
  });

  Future<Uint8List> reference({
    required String name,
    required String source,
    required String backend,
    required int size,
    required int steps,
    required int cfg,
    required String prediction,
    bool directVae = false,
    bool flash = false,
  }) async {
    final raw = '$output/$name.rgb';
    final result = await runLocalDiffusersReference(executable, runtime!, [
      source,
      backend == 'cpu' ? 'cpu' : 'gpu',
      '$steps',
      '$cfg',
      _prompt,
      raw,
      '$size',
      '$size',
      prediction,
      flash ? 'diffusion' : 'off',
    ], directVae: directVae);
    final log = localDiffusersReferenceLog(result);
    await File('$output/$name.log').writeAsString(log);
    expect(result.exitCode, 0, reason: log);
    expect(result.stdout, contains('family=SD 2.x'));
    final pixels = await File(raw).readAsBytes();
    expect(pixels, hasLength(size * size * 3));
    expect(pixels.toSet().length, greaterThan(32), reason: '$name RGB range');
    return pixels;
  }

  Future<void> receipt(String name, Map<String, Object?> values) async {
    final json = jsonEncode(values);
    print(json);
    await File('$output/$name.json').writeAsString('$json\n');
  }

  for (final backend in ['cpu', localDiffusersGpu]) {
    if (requested != 'auto' && requested != backend) continue;
    final gpu = backend != 'cpu';
    for (final (prediction, source, hashes, size, steps, cfg, defaults) in [
      ('eps', epsilon, _epsilonHashes, 512, gpu ? 4 : 1, 1, false),
      ('v', velocity, _velocityHashes, gpu ? 768 : 512, gpu ? 20 : 2, 7, false),
      if (gpu && !Platform.isMacOS)
        ('eps', epsilon, _epsilonHashes, 512, 4, 1, true),
    ]) {
      final name = 'sd2-$prediction-$backend${defaults ? '-defaults' : ''}';

      Future<Uint8List> generateDirectory({
        Uint8List? native,
        Map<String, num>? weightEvidence,
        bool? flashAttention,
      }) async {
        final load = Stopwatch()..start();
        final engine = await ImageGenerationEngine.load(
          ImageGenerationModel.localDiffusersDirectory(source!, sha256: hashes),
          params: ImageModelParams(
            device: gpu ? ComputeDevice.gpu : ComputeDevice.cpu,
            threads: 2,
            flashAttention: flashAttention ?? (defaults ? null : false),
            vaeDirectConvolution: defaults ? null : false,
          ),
        );
        load.stop();
        try {
          final capabilities = await engine.capabilities;
          expect(capabilities.modelVersion, 'SD 2.x');
          expect(capabilities.supportsLocalDiffusersDirectories, isTrue);
          expect(capabilities.backendName, localDiffusersDeviceName(backend));
          final generation = Stopwatch()..start();
          final image = (await engine.generateImage(
            ImageGenerationRequest(
              prompt: _prompt,
              width: size,
              height: size,
              steps: steps,
              guidanceScale: cfg.toDouble(),
              seed: 42,
              sampler: ImageGenerationSampler.euler,
              scheduler: ImageGenerationScheduler.discrete,
            ),
          )).images.single;
          generation.stop();
          expect((image.width, image.height, image.channels), (size, size, 3));

          if (native != null) {
            final (mae, maxDiff) = _difference(image.pixels, native);
            final rgb = sha256.convert(image.pixels).toString();
            final directC = sha256.convert(native).toString();
            await File('$output/$name.png').writeAsBytes(image.toPng());
            await receipt(name, {
              'prediction': prediction,
              'backend': capabilities.backendName,
              'runtimeVersion': capabilities.runtimeVersion,
              'family': capabilities.modelVersion,
              'size': size,
              'steps': steps,
              'appDefaultOptions': defaults,
              'referenceFlashAttention': defaults && vulkanFlash,
              'weightEstimate': weightEvidence!,
              'loadMillis': load.elapsedMilliseconds,
              'generateMillis': generation.elapsedMilliseconds,
              'rgbSha256': rgb,
              'directCRgbSha256': directC,
              'mae': mae,
              'maxDiff': maxDiff,
            });
            expect(rgb, directC);
            expect((mae, maxDiff), (0.0, 0));
          }
          return image.pixels;
        } finally {
          await engine.dispose();
        }
      }

      Future<Uint8List> directoryReference() => reference(
        name: '$name-native',
        source: source!,
        backend: backend,
        size: size,
        steps: steps,
        cfg: cfg,
        prediction: prediction,
        directVae: defaults,
        flash: defaults && vulkanFlash,
      );

      Future<Uint8List> compareDirectoryWithNative([
        Uint8List? reference,
      ]) async {
        final native = reference ?? await directoryReference();
        final weightEvidence = await localDiffusersWeightEvidence(
          LocalDiffusersModel(source!),
          await File('$output/$name-native.log').readAsString(),
          expectedMarginMiB: -49.61,
        );
        return generateDirectory(
          native: native,
          weightEvidence: weightEvidence,
        );
      }

      Future<(double, int)> compareGguf(Uint8List pixels) async {
        final control = File(gguf!);
        expect(
          (await sha256.bind(control.openRead()).single).toString(),
          'd50be7655f0a554cf8041c145d88b210bd5f3c545423119dee62ae08cae51580',
        );
        final checkpoint = await reference(
          name: '$name-gguf',
          source: control.path,
          backend: backend,
          size: size,
          steps: steps,
          cfg: cfg,
          prediction: prediction,
        );
        return _difference(pixels, checkpoint);
      }

      if (!Platform.isMacOS && !gpu && prediction == 'eps') {
        group(name, () {
          Uint8List? nativeDirectory;
          String? directoryRgbSha256;
          ({double mae, int maxDiff, String directoryRgbSha256})? ggufEvidence;

          test('prepares the direct-C directory oracle', () async {
            nativeDirectory = await directoryReference();
          }, skip: skip);

          test('directory matches direct C', () async {
            final native = nativeDirectory;
            expect(
              native,
              isNotNull,
              reason: '$name requires its direct-C directory oracle',
            );
            final pixels = await compareDirectoryWithNative(native!);
            directoryRgbSha256 = sha256.convert(pixels).toString();
          }, skip: skip);

          test('GGUF control', () async {
            final directory = await generateDirectory();
            final (mae, maxDiff) = await compareGguf(directory);
            expect(mae, lessThan(8.0));
            ggufEvidence = (
              mae: mae,
              maxDiff: maxDiff,
              directoryRgbSha256: sha256.convert(directory).toString(),
            );
          }, skip: skip);

          if (!missing) {
            tearDownAll(() async {
              final directory = directoryRgbSha256;
              final control = ggufEvidence;
              expect(
                directory,
                isNotNull,
                reason: '$name requires the exact directory case',
              );
              expect(
                control,
                isNotNull,
                reason: '$name requires the GGUF case',
              );
              expect(
                control!.directoryRgbSha256,
                directory,
                reason: 'The two $name cases must use the same directory RGB',
              );
              await receipt('$name-gguf', {
                'mae': control.mae,
                'maxDiff': control.maxDiff,
                'directoryRgbSha256': control.directoryRgbSha256,
              });
            });
          }
        });
        continue;
      }

      test('$name matches direct C', () async {
        final pixels = await compareDirectoryWithNative();
        if (defaults && vulkanFlash) {
          final regularAttention = await reference(
            name: '$name-regular-attention',
            source: source!,
            backend: backend,
            size: size,
            steps: steps,
            cfg: cfg,
            prediction: prediction,
            directVae: true,
          );
          final (mae, maxDiff) = _difference(pixels, regularAttention);
          expect(maxDiff, greaterThan(0));
          final explicitOff = await generateDirectory(flashAttention: false);
          final explicitOffRgb = sha256.convert(explicitOff);
          expect(explicitOffRgb, sha256.convert(regularAttention));
          await receipt('$name-regular-attention', {
            'mae': mae,
            'maxDiff': maxDiff,
            'explicitOffRgbSha256': explicitOffRgb.toString(),
          });
        }
        if (!defaults && gpu && prediction == 'eps') {
          final (mae, maxDiff) = await compareGguf(pixels);
          await receipt('$name-gguf', {'mae': mae, 'maxDiff': maxDiff});
          expect(mae, lessThan(8.0));
        }
        if (gpu && prediction == 'v') {
          final wrong = await reference(
            name: '$name-wrong-prediction',
            source: source!,
            backend: backend,
            size: size,
            steps: steps,
            cfg: cfg,
            prediction: 'eps',
          );
          final (mae, maxDiff) = _difference(pixels, wrong);
          await receipt('$name-wrong-prediction', {
            'mae': mae,
            'maxDiff': maxDiff,
          });
          expect(mae, greaterThan(20));
        }
      }, skip: skip);
    }
  }

  if (requested == 'auto') {
    test('one-step SD 2.x epsilon CPU and $localDiffusersGpu agree', () async {
      final pixels = <Uint8List>[];
      for (final backend in ['cpu', localDiffusersGpu]) {
        pixels.add(
          await reference(
            name: 'sd2-eps-$backend-one-step',
            source: epsilon!,
            backend: backend,
            size: 512,
            steps: 1,
            cfg: 1,
            prediction: 'eps',
          ),
        );
      }
      final (mae, maxDiff) = _difference(pixels.first, pixels.last);
      await receipt('sd2-eps-one-step', {'mae': mae, 'maxDiff': maxDiff});
      expect(mae, lessThan(Platform.isMacOS ? 1.0 : 2.0));
    }, skip: skip);
  }
}

(double, int) _difference(Uint8List first, Uint8List second) {
  expect(first, hasLength(second.length));
  var sum = 0;
  var max = 0;
  for (var i = 0; i < first.length; i++) {
    final difference = (first[i] - second[i]).abs();
    sum += difference;
    if (difference > max) max = difference;
  }
  return (sum / first.length, max);
}
