@Tags(['local-only'])
@Timeout(Duration(minutes: 20))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_memory.dart';
import 'package:llamadart/src/core/image/image_model_metal_preflight.dart';
import 'package:llamadart/src/core/image/local_diffusers_model.dart';
import 'package:test/test.dart';

import 'support/local_diffusers_reference.dart';

const _prompt = 'A red fox in autumn leaves, natural light';
const _sdxsIndex = {
  'scheduler/scheduler_config.json':
      '91d57030b1a965f4878c952acaaa84d6956b640697b69fc642a13d3bf83e5e9c',
  'model_index.json':
      '4d18feafb537f185598af080e8894d99a00425e9ab7861d31c832043c68c840c',
  'unet/diffusion_pytorch_model.safetensors':
      'a9cb7932239b22d318f20d80c0062be5f06c9e96b620d3719db49b31f23927cf',
  'vae/diffusion_pytorch_model.safetensors':
      'd7956d561b1efbd861ad9b03fd8f01510f9e87eddc07bdfd20837009433f6ee5',
  'text_encoder/model.safetensors':
      '5cd76eb3ed326974cfd66795384e890742dfdb5a80f5f4e4cb1547d51ec75d86',
};
const _sd15Index = {
  'scheduler/scheduler_config.json':
      '699cce92eb7c122e2eb7dfdea78e6187fda76a5ed4a8e42319b85610e620e091',
  'model_index.json':
      'e2f6f22e274374010aec30c79eb2d6e53fff4a36ac0225523a92cb2d41a83347',
  'unet/diffusion_pytorch_model.safetensors':
      '19da7aaa4b880e59d56843f1fcb4dd9b599c28a1d9d9af7c1143057c8ffae9f1',
  'vae/diffusion_pytorch_model.safetensors':
      'a2b5134f4dbc140d9c11f11cba3233099e00af40f262f136c691fb7d38d2194c',
  'text_encoder/model.safetensors':
      'd008943c017f0092921106440254dbbe00b6a285f7883ec8ba160c3faad88334',
};
const _sd15File = 'v1-5-pruned-emaonly.safetensors';
const _sd15Sha =
    '6ce0161689b3853acaa03779ec93eafe75a02f4ced659bee03f50797806fa2fa';
const _sdxsSha =
    '409ab23582ee074c6b9d5395784fc0741b0599fb9d138686c69087c71678eb6a';

void main() {
  final environment = Platform.environment;
  final models = environment['LLAMADART_DIFFUSERS_MODELS'];
  final sdxsGguf = environment['LLAMADART_DIFFUSERS_SDXS_GGUF'];
  final references = environment['LLAMADART_DIFFUSERS_REFERENCE_DIR'];
  final output = environment['LLAMADART_IMAGE_OUTPUT_DIR'];
  final runtime = environment['LLAMADART_DIFFUSERS_NATIVE_RUNTIME'];
  final vPrediction = environment['LLAMADART_DIFFUSERS_VPRED_DIR'];
  final backend = environment['LLAMADART_DIFFUSERS_BACKEND'];
  final missing = [
    models,
    sdxsGguf,
    references,
    output,
    runtime,
    vPrediction,
  ].any((s) => s == null || s.isEmpty);

  late String executable;
  setUpAll(() async {
    if (missing) return;
    expectLocalDiffusersHost();
    final scratch = await Directory.systemTemp.createTemp('diff1219-build-');
    addTearDown(() => scratch.delete(recursive: true));
    executable = await compileLocalDiffusersReference(
      runtime!,
      '${scratch.path}/diff1219-reference',
    );
  });

  test(
    'rejects the pinned EasyFluff directory for v-prediction',
    () async {
      for (final MapEntry(key: name, value: digest) in {
        ..._sd15Index,
        'model_index.json':
            '933e45eacc1db2ee0cc405a7f8b83962e7b9314237ecaba5d09501aa8ed52efa',
        'scheduler/scheduler_config.json':
            '55b042ded5af46e246ea8e28709d2cec50fff449d09798a606dbf08da5ab746f',
      }.entries) {
        final actual = await sha256
            .bind(File('$vPrediction/$name').openRead())
            .single;
        expect(actual.toString(), digest, reason: name);
      }
      await expectLater(
        ImageGenerationEngine.load(
          ImageGenerationModel.localDiffusersDirectory(vPrediction!),
          params: const ImageModelParams(device: ComputeDevice.cpu),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('scheduler prediction_type'),
              isNot(contains(vPrediction)),
            ),
          ),
        ),
      );
    },
    skip: missing
        ? 'Run image-local-diffusers with the pinned EasyFluff fixture.'
        : null,
  );

  for (final (
        family,
        dirName,
        dirReference,
        fileReference,
        expected,
        hashes,
        steps,
        cfg,
      )
      in [
        (
          'sdxs',
          'sdxs-512-dreamshaper',
          'sdxs',
          'sdxs-gguf',
          'SDXS (512-DS)',
          _sdxsIndex,
          1,
          1.0,
        ),
        (
          'sd15',
          'stable-diffusion-v1-5',
          'sd15-dir',
          'sd15-file',
          'SD 1.x',
          _sd15Index,
          8,
          7.0,
        ),
      ]) {
    for (final (name, device) in [
      ('cpu', ComputeDevice.cpu),
      (localDiffusersGpu, ComputeDevice.gpu),
    ]) {
      if (backend != null && backend != 'auto' && backend != name) continue;
      final root = '$models/$dirName';
      final file = family == 'sdxs' ? sdxsGguf : '$root/$_sd15File';
      final fileSha = family == 'sdxs' ? _sdxsSha : _sd15Sha;
      final caseName = '$family-$name';
      final cDevice = name == 'cpu' ? 'cpu' : 'gpu';
      final directoryPrefix =
          '$references/diff1219-$dirReference-native-$cDevice';
      final checkpointPrefix =
          '$references/diff1219-$fileReference-native-$cDevice';
      final request = ImageGenerationRequest(
        prompt: _prompt,
        width: 512,
        height: 512,
        steps: steps,
        guidanceScale: cfg,
        seed: 42,
        sampler: ImageGenerationSampler.euler,
        scheduler: ImageGenerationScheduler.discrete,
      );
      final params = ImageModelParams(
        device: device,
        threads: 2,
        flashAttention: false,
        vaeDirectConvolution: false,
      );
      final skip = missing
          ? 'Run image-local-diffusers with both model pairs and direct-C references.'
          : null;

      Future<String?> readLoadAverage() async => Platform.isWindows
          ? null
          : ((await Process.run('uptime', [])).stdout as String).trim();

      Future<Uint8List> nativeReference(String source, String prefix) async {
        if (!Platform.isMacOS) {
          await Directory(references!).create(recursive: true);
          final result = await runLocalDiffusersReference(
            executable,
            runtime!,
            [source, cDevice, '$steps', '$cfg', _prompt, '$prefix.rgb'],
          );
          final log = localDiffusersReferenceLog(result);
          await File('$prefix.log').writeAsString(log);
          expect(result.exitCode, 0, reason: log);
        }
        return File('$prefix.rgb').readAsBytes();
      }

      Future<({Uint8List pixels, Map<String, Object?> receipt})> generate(
        String layout,
        Uint8List? reference,
      ) async {
        final isDirectory = layout == 'directory';
        final model = isDirectory
            ? ImageGenerationModel.localDiffusersDirectory(root, sha256: hashes)
            : ImageGenerationModel(ModelSource.path(file!));
        final progress = <ModelDownloadProgress>[];
        final timer = Stopwatch()..start();
        final engine = await ImageGenerationEngine.load(
          model,
          params: params,
          onProgress: progress.add,
          download: isDirectory
              ? ModelLoadOptions.defaults
              : ModelLoadOptions(sha256: fileSha),
        );
        final loadMillis = timer.elapsedMilliseconds;
        try {
          final capabilities = await engine.capabilities;
          expect(capabilities.modelVersion, expected);
          expect(capabilities.backendName, localDiffusersDeviceName(name));
          expect(capabilities.supportsLocalDiffusersDirectories, isDirectory);
          if (isDirectory) {
            final byteCounts = [
              for (final path in hashes.keys)
                await File('$root/$path').length(),
            ];
            expect(
              progress.last.receivedBytes,
              byteCounts.reduce((a, b) => a + b),
            );
            expect(progress.last.receivedBytes, progress.last.totalBytes);
          }
          final generation = Stopwatch()..start();
          final image = (await engine.generateImage(request)).images.single;
          final generateMillis = generation.elapsedMilliseconds;
          expect((image.width, image.height, image.channels), (512, 512, 3));
          expect(image.pixels.toSet().length, greaterThan(32));
          final receipt = <String, Object?>{
            'backend': capabilities.backendName,
            'runtimeVersion': capabilities.runtimeVersion,
            'family': capabilities.modelVersion,
            'loadMillis': loadMillis,
            'generateMillis': generateMillis,
            'rgbSha256': sha256.convert(image.pixels).toString(),
          };
          if (reference != null) {
            receipt['directCRgbSha256'] = sha256.convert(reference).toString();
            receipt.addAll(_difference(image.pixels, reference));
            await Directory(output!).create(recursive: true);
            await File(
              '$output/$caseName-$layout.png',
            ).writeAsBytes(image.toPng());
            await File(
              '$output/$caseName-$layout.rgb',
            ).writeAsBytes(image.pixels);
          }
          return (pixels: image.pixels, receipt: receipt);
        } finally {
          await engine.dispose();
        }
      }

      Future<Map<String, num>> directoryWeights() async =>
          localDiffusersWeightEvidence(
            LocalDiffusersModel(root),
            await File('$directoryPrefix.log').readAsString(),
            expectedMarginMiB: family == 'sdxs' ? 0.07 : 0.13,
          );

      Future<num> checkpointWeightMargin() async {
        final cached = await File(file!).length();
        final singleEstimate =
            cached -
            await imageModelF32ConvolutionSavedBytes(
              (offset, length) =>
                  readStableDiffusionFileRange(file, offset, length),
              fileBytes: cached,
            );
        final singleNative = localDiffusersNativeWeightBytes(
          await File('$checkpointPrefix.log').readAsString(),
        );
        final margin = singleEstimate - singleNative;
        expect(margin, greaterThanOrEqualTo(0));
        return margin;
      }

      void checkDirectoryWeightMargin(
        Map<String, num> weights,
        num fileMargin,
      ) {
        expect(
          weights['weightMarginBytes'],
          lessThanOrEqualTo(fileMargin + (1 << 15)),
        );
        weights['singleFileWeightMarginBytes'] = fileMargin;
      }

      Future<void> writeReceipt({
        required Map<String, Object?> directoryReceipt,
        required Map<String, Object?> fileReceipt,
        required Map<String, num> comparison,
        required Map<String, num> weights,
        String? loadAverage,
        Map<String, num>? layoutControl,
        String? regeneratedDirectorySha256,
      }) async {
        final receipt = {
          'loadAverage': ?loadAverage,
          'settings': {
            'width': 512,
            'height': 512,
            'seed': 42,
            'steps': steps,
            'cfg': cfg,
            'sampler': 'euler',
            'scheduler': 'discrete',
            'threads': 2,
            'prompt': _prompt,
          },
          'directoryIdentities': hashes,
          'checkpointIdentity': fileSha,
          'directory': directoryReceipt,
          'file': fileReceipt,
          'checkpointComparison': comparison,
          'weightEstimate': weights,
          'checkpointWithMatchedLayout': ?layoutControl,
          'regeneratedDirectoryRgbSha256': ?regeneratedDirectorySha256,
        };
        await File(
          '$output/$caseName.json',
        ).writeAsString(const JsonEncoder.withIndent('  ').convert(receipt));
        print('$family $name ${jsonEncode(receipt)}');
      }

      void expectDirectoryParity(Map<String, Object?> receipt) {
        expect(
          receipt['differentChannels'],
          0,
          reason:
              'Public directory load must match the independent native output',
        );
      }

      void expectFileParity(Map<String, Object?> receipt) {
        expect(
          receipt['differentChannels'],
          0,
          reason:
              'Public checkpoint load must match the independent native control',
        );
      }

      void expectLayoutTolerance(Map<String, num> comparison) {
        if (family == 'sd15') {
          expect(comparison['meanAbsoluteError'], lessThanOrEqualTo(1.0));
          if (name != 'vulkan') {
            expect(comparison['maxAbsoluteError'], lessThanOrEqualTo(25));
          }
        } else if (!Platform.isMacOS) {
          expect(comparison['meanAbsoluteError'], lessThan(8.0));
        }
      }

      if (family == 'sd15' && name == 'cpu') {
        group('sd15 CPU', () {
          const timeout = Timeout(Duration(minutes: 55));
          Uint8List? nativeCheckpoint;
          ({
            Map<String, Object?> receipt,
            Map<String, num> weights,
            String? loadAverage,
          })?
          directoryEvidence;
          ({
            Map<String, Object?> receipt,
            Map<String, num> comparison,
            num weightMargin,
            String regeneratedDirectorySha256,
          })?
          fileEvidence;

          test(
            'directory matches direct C',
            () async {
              final loadAverage = await readLoadAverage();
              final directory = await generate(
                'directory',
                await nativeReference(root, directoryPrefix),
              );
              expectDirectoryParity(directory.receipt);
              directoryEvidence = (
                receipt: directory.receipt,
                weights: await directoryWeights(),
                loadAverage: loadAverage,
              );
            },
            timeout: timeout,
            skip: skip,
          );

          test(
            'prepares the direct-C checkpoint oracle',
            () async {
              nativeCheckpoint = await nativeReference(file!, checkpointPrefix);
            },
            timeout: timeout,
            skip: skip,
          );

          test(
            'checkpoint matches direct C and directory',
            () async {
              final native = nativeCheckpoint;
              expect(
                native,
                isNotNull,
                reason:
                    'SD 1.5 CPU qualification requires its direct-C checkpoint oracle',
              );
              final checkpoint = await generate('file', native!);
              expectFileParity(checkpoint.receipt);
              // Regenerate the directory RGB so this case needs no prior image.
              final directory = await generate('directory', null);
              final comparison = _difference(
                directory.pixels,
                checkpoint.pixels,
              );
              expectLayoutTolerance(comparison);
              fileEvidence = (
                receipt: checkpoint.receipt,
                comparison: comparison,
                weightMargin: await checkpointWeightMargin(),
                regeneratedDirectorySha256:
                    directory.receipt['rgbSha256']! as String,
              );
            },
            timeout: timeout,
            skip: skip,
          );

          if (!missing) {
            tearDownAll(() async {
              final directory = directoryEvidence;
              final checkpoint = fileEvidence;
              expect(
                directory,
                isNotNull,
                reason: 'SD 1.5 CPU qualification requires the directory case',
              );
              expect(
                checkpoint,
                isNotNull,
                reason: 'SD 1.5 CPU qualification requires the checkpoint case',
              );
              expect(
                checkpoint!.regeneratedDirectorySha256,
                directory!.receipt['rgbSha256'],
                reason:
                    'The two SD 1.5 CPU cases must use the same directory RGB',
              );
              checkDirectoryWeightMargin(
                directory.weights,
                checkpoint.weightMargin,
              );
              await writeReceipt(
                directoryReceipt: directory.receipt,
                fileReceipt: checkpoint.receipt,
                comparison: checkpoint.comparison,
                weights: directory.weights,
                loadAverage: directory.loadAverage,
                regeneratedDirectorySha256:
                    checkpoint.regeneratedDirectorySha256,
              );
            });
          }
        });
        continue;
      }

      test('$family Diffusers and native reference on $name', () async {
        final loadAverage = await readLoadAverage();
        final dirRaw = await nativeReference(root, directoryPrefix);
        final fileRaw = await nativeReference(file!, checkpointPrefix);
        final directory = await generate('directory', dirRaw);
        final checkpoint = await generate('file', fileRaw);
        final comparison = _difference(directory.pixels, checkpoint.pixels);
        Map<String, num>? layoutControl;
        if (family == 'sd15' && device == ComputeDevice.gpu) {
          final scratch = await Directory.systemTemp.createTemp(
            'diff1219-layout-',
          );
          addTearDown(() => scratch.delete(recursive: true));
          final control = '${scratch.path}/sd15-matched-layout.safetensors';
          final python = environment['LLAMADART_DIFFUSERS_PYTHON'] ?? 'python3';
          final prepared = await Process.run(python, [
            'test/fixtures/prepare_sd15_layout_control.py',
            file,
            control,
          ]);
          expect(
            prepared.exitCode,
            0,
            reason: localDiffusersReferenceLog(prepared),
          );
          final prefix = '$output/$caseName-matched-layout-native';
          final result = await runLocalDiffusersReference(
            executable,
            runtime!,
            [control, cDevice, '$steps', '$cfg', _prompt, '$prefix.rgb'],
          );
          final log = localDiffusersReferenceLog(result);
          await File('$prefix.log').writeAsString(log);
          expect(result.exitCode, 0, reason: log);
          final matchedLayout = await File('$prefix.rgb').readAsBytes();
          layoutControl = _difference(directory.pixels, matchedLayout);
        }
        final metadata = await directoryWeights();
        if (family == 'sd15') {
          checkDirectoryWeightMargin(metadata, await checkpointWeightMargin());
        }
        await writeReceipt(
          directoryReceipt: directory.receipt,
          fileReceipt: checkpoint.receipt,
          comparison: comparison,
          weights: metadata,
          loadAverage: loadAverage,
          layoutControl: layoutControl,
        );
        expectLayoutTolerance(comparison);
        if (layoutControl != null) {
          expect(
            layoutControl['differentChannels'],
            0,
            reason:
                'The layout-matched SD 1.5 checkpoint must recover directory RGB exactly.',
          );
        }
        expectDirectoryParity(directory.receipt);
        expectFileParity(checkpoint.receipt);
      }, skip: skip);
    }
  }
}

Map<String, num> _difference(Uint8List a, Uint8List b) {
  expect(a.length, b.length);
  var sum = 0;
  var maximum = 0;
  var different = 0;
  for (var i = 0; i < a.length; i++) {
    final delta = (a[i] - b[i]).abs();
    sum += delta;
    if (delta > maximum) maximum = delta;
    if (delta != 0) different++;
  }
  return {
    'differentChannels': different,
    'meanAbsoluteError': sum / a.length,
    'maxAbsoluteError': maximum,
  };
}
