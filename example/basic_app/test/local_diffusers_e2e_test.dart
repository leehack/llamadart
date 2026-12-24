@Tags(['local-only'])
@Timeout(Duration(minutes: 20))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

const _prompt = 'A red fox in autumn leaves, natural light';
const _sdxsIndex = {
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
  final backend = environment['LLAMADART_DIFFUSERS_BACKEND'];
  final missing = [
    models,
    sdxsGguf,
    references,
    output,
  ].any((s) => s == null || s.isEmpty);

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
      ('metal', ComputeDevice.gpu),
    ]) {
      if (backend != null && backend != 'auto' && backend != name) continue;
      test(
        '$family Diffusers and native reference on $name',
        () async {
          expect(Platform.isMacOS, isTrue);
          final architecture = await Process.run('uname', ['-m']);
          expect((architecture.stdout as String).trim(), 'arm64');
          final cDevice = name == 'metal' ? 'gpu' : name;
          final load = await Process.run('uptime', []);
          print('$family $name ${(load.stdout as String).trim()}');
          final root = '$models/$dirName';
          final file = family == 'sdxs' ? sdxsGguf! : '$root/$_sd15File';
          final fileSha = family == 'sdxs' ? _sdxsSha : _sd15Sha;
          final dirModel = ImageGenerationModel.localDiffusersDirectory(
            root,
            sha256: hashes,
          );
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
              expect(
                capabilities.backendName,
                name == 'cpu' ? 'CPU' : startsWith('MTL'),
              );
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

          final directory = await generate(dirModel, 'directory', dirRaw);
          final checkpoint = await generate(fileModel, 'file', fileRaw);
          final comparison = _difference(directory, checkpoint);
          Map<String, num>? scheduleControl;
          if (family == 'sd15' && name == 'metal') {
            final withoutStoredAlphas = await File(
              '$references/diff1219-sd15-no-alphas-native-gpu.rgb',
            ).readAsBytes();
            scheduleControl = _difference(directory, withoutStoredAlphas);
            expect(
              scheduleControl['differentChannels'],
              0,
              reason:
                  'Removing the stored alphas from the native checkpoint must recover directory RGB exactly.',
            );
          }
          final receipt = {
            'loadAverage': (load.stdout as String).trim(),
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
            'checkpointWithoutStoredAlphas': ?scheduleControl,
          };
          await File(
            '${destination.path}/$family-$name.json',
          ).writeAsString(const JsonEncoder.withIndent('  ').convert(receipt));
          print('$family $name ${jsonEncode(receipt)}');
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
