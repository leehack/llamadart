@Tags(['local-only'])
@Timeout(Duration(minutes: 20))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import 'package:llamadart/src/core/image/local_diffusers_model.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:test/test.dart';

import 'support/local_diffusers_reference.dart';

void main() {
  final env = Platform.environment;
  final root = env['LLAMADART_DIFFUSERS_MODELS'];
  final canonical = env['LLAMADART_DIFFUSERS_FP16_CANONICAL'];
  final runtime = env['LLAMADART_DIFFUSERS_NATIVE_RUNTIME'];
  final output = env['LLAMADART_IMAGE_OUTPUT_DIR'];
  final recipe = env['LLAMADART_DIFFUSERS_FP16_RECIPE'];
  final recipeLabel = recipe ?? 'Diffusers';
  final manifest = env['LLAMADART_DIFFUSERS_FP16_MANIFEST'];
  final requested = env['LLAMADART_DIFFUSERS_BACKEND'] ?? 'auto';
  final configured = [
    root,
    runtime,
    output,
    recipe,
    manifest,
  ].every((value) => value != null && value.isNotEmpty);

  const families = {
    'sd15': 'SD 1.x',
    'sdxs': 'SDXS (512-DS)',
    'sd2': 'SD 2.x',
    'sdxl': 'SDXL',
  };
  late String executable;
  late Map<String, String> hashes;
  late String identity;
  late String referenceLibrarySha256;
  late double expectedMarginMiB;

  setUpAll(() async {
    if (!configured) return;
    expectLocalDiffusersHost();
    expect(
      stableDiffusionReleaseAtLeast(
        stableDiffusionReleaseTag,
        stableDiffusionDiffusersFp16Release,
      ),
      isTrue,
      reason: 'Repin the bundled runtime before qualifying fp16.',
    );
    expect(families, contains(recipe));
    final expectedMargin = env['LLAMADART_DIFFUSERS_FP16_EXPECTED_MARGIN_MIB'];
    expectedMarginMiB = expectedMargin == null
        ? switch (recipe) {
            'sd15' => 0.13,
            'sdxs' => 0.07,
            'sd2' => -49.61,
            'sdxl' => -7.50,
            _ => throw ArgumentError('Unknown Diffusers recipe.'),
          }
        : double.parse(expectedMargin);
    expect(expectedMarginMiB.isFinite, isTrue);
    final libraryName = Platform.isWindows
        ? 'stable-diffusion.dll'
        : Platform.isMacOS
        ? 'libstable-diffusion.dylib'
        : 'libstable-diffusion.so';
    final library = File('$runtime/lib/$libraryName');
    expect(await library.exists(), isTrue);
    referenceLibrarySha256 = (await sha256.bind(library.openRead()).single)
        .toString();
    hashes = Map<String, String>.from(
      jsonDecode(await File(manifest!).readAsString()) as Map,
    );
    expect(
      hashes.keys.any((name) => name.endsWith('.fp16.safetensors')),
      isTrue,
      reason: 'The manifest must pin at least one active fp16 filename.',
    );
    final names = hashes.keys.toList()..sort();
    identity = sha256
        .convert(
          utf8.encode(
            jsonEncode({for (final name in names) name: hashes[name]}),
          ),
        )
        .toString();
    await Directory(output!).create(recursive: true);
    final scratch = await Directory.systemTemp.createTemp('fp16-reference-');
    addTearDown(() => scratch.delete(recursive: true));
    executable = await compileLocalDiffusersReference(
      runtime!,
      '${scratch.path}/local-diffusers-reference',
    );
  });

  for (final (backend, device) in [
    ('cpu', ComputeDevice.cpu),
    (localDiffusersGpu, ComputeDevice.gpu),
  ]) {
    if (requested != 'auto' && requested != backend) continue;
    final metal = backend == 'metal';
    final gpu = backend != 'cpu';
    final sd2 = recipe == 'sd2';
    final sdxl = recipe == 'sdxl';
    for (final defaultFlash in [false, if (sd2 && backend != 'vulkan') true]) {
      final caseName =
          '$recipeLabel fp16 RGB parity on $backend (default flash: $defaultFlash)';
      final skip = configured
          ? null
          : 'Run image-local-diffusers-fp16 with pinned files.';
      final size = metal && sdxl
          ? 1024
          : metal && sd2
          ? 768
          : 512;
      final steps = switch (recipe) {
        'sd15' => 8,
        'sdxs' => 1,
        _ => metal ? 20 : 2,
      };
      final cfg = recipe == 'sdxs' ? 1.0 : 7.0;
      const prompt = 'A red fox in autumn leaves, natural light';
      String outputPrefix() =>
          '$output/$recipe-$backend-fa${defaultFlash ? 1 : 0}-$identity';
      final params = ImageModelParams(
        device: device,
        threads: 2,
        flashAttention: defaultFlash ? null : false,
        vaeDirectConvolution: false,
      );
      final request = ImageGenerationRequest(
        prompt: prompt,
        width: size,
        height: size,
        steps: steps,
        guidanceScale: cfg,
        seed: 42,
        sampler: ImageGenerationSampler.euler,
        scheduler: ImageGenerationScheduler.discrete,
      );

      Future<(GeneratedImage, ImageGenerationCapabilities)> generate(
        String directory,
        Map<String, String> digests,
      ) async {
        final engine = await ImageGenerationEngine.load(
          ImageGenerationModel.localDiffusersDirectory(
            directory,
            sha256: digests,
          ),
          params: params,
        );
        try {
          final capabilities = await engine.capabilities;
          expect(capabilities.modelVersion, families[recipe]);
          expect(capabilities.supportsLocalDiffusersDirectories, isTrue);
          expect(capabilities.backendName, localDiffusersDeviceName(backend));
          final image = (await engine.generateImage(request)).images.single;
          expect((image.width, image.height, image.channels), (size, size, 3));
          return (image, capabilities);
        } finally {
          await engine.dispose();
        }
      }

      Future<String> canonicalOracle() async {
        final (control, _) = await generate(canonical!, {
          for (final MapEntry(key: name, value: digest) in hashes.entries)
            name.replaceFirst(RegExp(r'\.fp16\.safetensors$'), '.safetensors'):
                digest,
        });
        return sha256.convert(control.pixels).toString();
      }

      Future<(Uint8List, String, String)> nativeOracle() async {
        final relative = outputPrefix();
        final raw = '$relative-native.rgb';
        final reference =
            await runLocalDiffusersReference(executable, runtime!, [
              root!,
              gpu ? 'gpu' : 'cpu',
              '$steps',
              '$cfg',
              prompt,
              raw,
              '$size',
              '$size',
              sd2 ? 'v' : 'auto',
              defaultFlash ? 'diffusion' : 'off',
            ]);
        final log = localDiffusersReferenceLog(
          reference,
        ).replaceAll(root, '<model>').replaceAll(runtime, '<runtime>');
        await File('$relative-native.log').writeAsString(log);
        expect(reference.exitCode, 0, reason: log);
        expect(
          LineSplitter.split(reference.stdout.toString()),
          anyElement(endsWith(' family=${families[recipe]}')),
        );
        return (
          await File(raw).readAsBytes(),
          log,
          reference.stdout.toString(),
        );
      }

      Future<void> compare({
        (Uint8List, String, String)? native,
        String? canonicalRgb,
      }) async {
        final relative = outputPrefix();
        final (image, capabilities) = await generate(root!, hashes);
        final pixels = image.pixels;
        await File('$relative.png').writeAsBytes(image.toPng());
        if (canonical != null) canonicalRgb ??= await canonicalOracle();
        final (referencePixels, log, nativeOutput) =
            native ?? await nativeOracle();
        expect(referencePixels, hasLength(pixels.length));

        var sum = 0;
        var squares = 0;
        var zero = 0;
        var saturated = 0;
        var delta = 0;
        var maxDiff = 0;
        for (var i = 0; i < pixels.length; i++) {
          final pixel = pixels[i];
          sum += pixel;
          squares += pixel * pixel;
          if (pixel == 0) zero++;
          if (pixel == 255) saturated++;
          final difference = (pixel - referencePixels[i]).abs();
          delta += difference;
          maxDiff = max(maxDiff, difference);
        }
        final mean = sum / pixels.length;
        final std = sqrt(squares / pixels.length - mean * mean);
        final zeroFraction = zero / pixels.length;
        final saturatedFraction = saturated / pixels.length;
        final mae = delta / pixels.length;
        final rgb = sha256.convert(pixels).toString();
        final cRgb = sha256.convert(referencePixels).toString();
        final weightEvidence = await localDiffusersWeightEvidence(
          LocalDiffusersModel(root, sha256: hashes),
          log,
          expectedMarginMiB: expectedMarginMiB,
          supportsFp16Variant: true,
        );
        final receipt = jsonEncode({
          ...weightEvidence,
          'release': stableDiffusionReleaseTag,
          'runtimeVersion': capabilities.runtimeVersion,
          'reference': nativeOutput.trim(),
          'referenceLibrarySha256': referenceLibrarySha256,
          'family': capabilities.modelVersion,
          'backend': capabilities.backendName,
          'size': size,
          'steps': steps,
          'defaultFlashAttention': defaultFlash,
          'modelSha256': hashes,
          'rgbSha256': rgb,
          'directCRgbSha256': cRgb,
          'canonicalRgbSha256': ?canonicalRgb,
          'mae': mae,
          'maxDiff': maxDiff,
          'std': std,
          'zeroFraction': zeroFraction,
          'saturatedFraction': saturatedFraction,
        });
        await File('$relative.json').writeAsString('$receipt\n');
        expect(rgb, cRgb);
        if (canonicalRgb != null) expect(rgb, canonicalRgb);
        expect((mae, maxDiff), (0.0, 0));
        expect(pixels.toSet().length, greaterThan(32));
        if (metal && (sd2 || sdxl)) {
          expect(std, greaterThan(20));
          expect(saturatedFraction, lessThan(sd2 ? 0.05 : 0.5));
          if (sd2) expect(zeroFraction, lessThan(0.05));
        }
      }

      if (sd2 && backend == 'cpu' && canonical != null) {
        group(caseName, () {
          (Uint8List, String, String)? native;
          String? canonicalRgb;
          var compared = false;
          test('prepares the direct-C oracle', () async {
            native = await nativeOracle();
          }, skip: skip);
          test('prepares the canonical RGB oracle', () async {
            canonicalRgb = await canonicalOracle();
          }, skip: skip);
          test('compares both layouts and direct C', () async {
            expect(native, isNotNull, reason: 'Requires the direct-C oracle');
            expect(
              canonicalRgb,
              isNotNull,
              reason: 'Requires the canonical oracle',
            );
            await compare(native: native, canonicalRgb: canonicalRgb);
            compared = true;
          }, skip: skip);
          if (configured) {
            tearDownAll(() {
              expect(
                compared,
                isTrue,
                reason: 'Requires both layout comparisons',
              );
            });
          }
        });
      } else {
        test(caseName, () => compare(), skip: skip);
      }
    }
  }
}
