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
      test(
        '$family Diffusers and native reference on $name',
        () async {
          final cDevice = name == 'cpu' ? 'cpu' : 'gpu';
          final loadAverage = Platform.isWindows
              ? null
              : ((await Process.run('uptime', [])).stdout as String).trim();
          final root = '$models/$dirName';
          final file = family == 'sdxs' ? sdxsGguf! : '$root/$_sd15File';
          if (!Platform.isMacOS) {
            await Directory(references!).create(recursive: true);
            for (final (source, id) in [
              (root, dirReference),
              (file, fileReference),
            ]) {
              final prefix = '$references/diff1219-$id-native-$cDevice';
              final result = await runLocalDiffusersReference(
                executable,
                runtime!,
                [source, cDevice, '$steps', '$cfg', _prompt, '$prefix.rgb'],
              );
              final log = localDiffusersReferenceLog(result);
              await File('$prefix.log').writeAsString(log);
              expect(result.exitCode, 0, reason: log);
            }
          }
          final fileSha = family == 'sdxs' ? _sdxsSha : _sd15Sha;
          final fileModel = ImageGenerationModel(ModelSource.path(file));
          final dirRaw = await File(
            '$references/diff1219-$dirReference-native-$cDevice.rgb',
          ).readAsBytes();
          final fileRaw = await File(
            '$references/diff1219-$fileReference-native-$cDevice.rgb',
          ).readAsBytes();
          final destination = Directory(output!);
          await destination.create(recursive: true);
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
          final receipts = <String, Object?>{};

          Future<Uint8List> generate(
            ImageGenerationModel model,
            String layout,
            Uint8List reference,
          ) async {
            final progress = <ModelDownloadProgress>[];
            final timer = Stopwatch()..start();
            final engine = await ImageGenerationEngine.load(
              model,
              params: params,
              onProgress: progress.add,
              download: layout == 'file'
                  ? ModelLoadOptions(sha256: fileSha)
                  : ModelLoadOptions.defaults,
            );
            final loadMillis = timer.elapsedMilliseconds;
            try {
              final capabilities = await engine.capabilities;
              expect(capabilities.modelVersion, expected);
              expect(capabilities.backendName, localDiffusersDeviceName(name));
              expect(
                capabilities.supportsLocalDiffusersDirectories,
                layout == 'directory',
              );
              if (layout == 'directory') {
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
              expect(
                (image.width, image.height, image.channels),
                (512, 512, 3),
              );
              expect(image.pixels.toSet().length, greaterThan(32));
              final rgbSha = sha256.convert(image.pixels).toString();
              final referenceSha = sha256.convert(reference).toString();
              final parity = _difference(image.pixels, reference);
              receipts[layout] = {
                'backend': capabilities.backendName,
                'runtimeVersion': capabilities.runtimeVersion,
                'family': capabilities.modelVersion,
                'loadMillis': loadMillis,
                'generateMillis': generateMillis,
                'rgbSha256': rgbSha,
                'directCRgbSha256': referenceSha,
                ...parity,
              };
              await File(
                '${destination.path}/$family-$name-$layout.png',
              ).writeAsBytes(image.toPng());
              await File(
                '${destination.path}/$family-$name-$layout.rgb',
              ).writeAsBytes(image.pixels);
              return image.pixels;
            } finally {
              await engine.dispose();
            }
          }

          final directory = await generate(
            ImageGenerationModel.localDiffusersDirectory(root, sha256: hashes),
            'directory',
            dirRaw,
          );
          final checkpoint = await generate(fileModel, 'file', fileRaw);
          final comparison = _difference(directory, checkpoint);
          Map<String, num>? scheduleControl;
          if (family == 'sd15' && device == ComputeDevice.gpu) {
            final scratch = await Directory.systemTemp.createTemp(
              'diff1219-schedule-',
            );
            addTearDown(() => scratch.delete(recursive: true));
            final control = '${scratch.path}/sd15-no-alphas.safetensors';
            final python =
                environment['LLAMADART_DIFFUSERS_PYTHON'] ?? 'python3';
            final prepared = await Process.run(python, [
              'test/fixtures/prepare_sd15_schedule_control.py',
              file,
              control,
            ]);
            expect(
              prepared.exitCode,
              0,
              reason: localDiffusersReferenceLog(prepared),
            );
            final prefix =
                '${destination.path}/$family-$name-without-stored-alphas-native';
            final result = await runLocalDiffusersReference(
              executable,
              runtime!,
              [control, cDevice, '$steps', '$cfg', _prompt, '$prefix.rgb'],
            );
            final log = localDiffusersReferenceLog(result);
            await File('$prefix.log').writeAsString(log);
            expect(result.exitCode, 0, reason: log);
            final withoutStoredAlphas = await File('$prefix.rgb').readAsBytes();
            scheduleControl = _difference(directory, withoutStoredAlphas);
          }
          final metadata = await localDiffusersWeightEvidence(
            LocalDiffusersModel(root),
            await File(
              '$references/diff1219-$dirReference-native-$cDevice.log',
            ).readAsString(),
            expectedMarginMiB: family == 'sdxs' ? 0.07 : 0.13,
          );
          if (family == 'sd15') {
            final cached = await File(file).length();
            final singleEstimate =
                cached -
                await imageModelF32ConvolutionSavedBytes(
                  (offset, length) =>
                      readStableDiffusionFileRange(file, offset, length),
                  fileBytes: cached,
                );
            final singleNative = localDiffusersNativeWeightBytes(
              await File(
                '$references/diff1219-$fileReference-native-$cDevice.log',
              ).readAsString(),
            );
            final singleMargin = singleEstimate - singleNative;
            expect(singleMargin, greaterThanOrEqualTo(0));
            expect(
              metadata['weightMarginBytes'],
              lessThanOrEqualTo(singleMargin + (1 << 15)),
            );
            metadata['singleFileWeightMarginBytes'] = singleMargin;
          }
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
            ...receipts,
            'checkpointComparison': comparison,
            'weightEstimate': metadata,
            'checkpointWithoutStoredAlphas': ?scheduleControl,
          };
          await File(
            '${destination.path}/$family-$name.json',
          ).writeAsString(const JsonEncoder.withIndent('  ').convert(receipt));
          print('$family $name ${jsonEncode(receipt)}');
          if (family == 'sd15') {
            expect(comparison['meanAbsoluteError'], lessThanOrEqualTo(1.0));
            if (name != 'vulkan') {
              expect(comparison['maxAbsoluteError'], lessThanOrEqualTo(25));
            }
            if (scheduleControl != null) {
              expect(
                scheduleControl['differentChannels'],
                0,
                reason:
                    'Removing the stored alphas from the native checkpoint must recover directory RGB exactly.',
              );
            }
          } else if (!Platform.isMacOS) {
            expect(comparison['meanAbsoluteError'], lessThan(8.0));
          }
          expect(
            _difference(directory, dirRaw)['differentChannels'],
            0,
            reason:
                'Public directory load must match the independent native output',
          );
          expect(
            _difference(checkpoint, fileRaw)['differentChannels'],
            0,
            reason:
                'Public checkpoint load must match the independent native control',
          );
        },
        timeout: family == 'sd15' && name == 'cpu'
            ? const Timeout(Duration(minutes: 55))
            : null,
        skip: missing
            ? 'Run the image-local-diffusers scenario with both model pairs and direct-C references.'
            : null,
      );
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
