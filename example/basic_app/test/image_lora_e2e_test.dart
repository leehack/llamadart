@Tags(['local-only'])
@Timeout(Duration(minutes: 30))
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

const _size = 256;
const _prompt = 'a red apple on a wooden table, photograph';

void main() {
  final model = Platform.environment['LLAMADART_SD15_MODEL'];
  final lora = Platform.environment['LLAMADART_SD15_LORA'];
  final device = Platform.environment['LLAMADART_LORA_DEVICE'] ?? 'cpu';
  final output = Platform.environment['LLAMADART_IMAGE_OUTPUT_DIR'];
  test(
    'SD 1.x LoRA: effect, scale, no leak into later requests, two adapters, '
    'refusal, cancellation and reload',
    () async {
      final work = Directory.systemTemp.createTempSync('llamadart_lora_e2e');
      addTearDown(() => work.deleteSync(recursive: true));
      // The same adapter under a second path, for two adapters at once.
      final copy = File(lora!).copySync('${work.path}/copy.safetensors').path;
      final unmatched = '${work.path}/unmatched.safetensors';
      File(unmatched).writeAsBytesSync(_unmatchedLora());

      ImageGenerationRequest request(List<ImageLoraWeight>? loras) {
        if (loras == null) {
          return const ImageGenerationRequest(
            prompt: _prompt,
            width: _size,
            height: _size,
            steps: 4,
            guidanceScale: 1,
            seed: 42,
            sampler: ImageGenerationSampler.lcm,
            scheduler: ImageGenerationScheduler.discrete,
          );
        }
        return LoraImageGenerationRequest(
          prompt: _prompt,
          loras: loras,
          width: _size,
          height: _size,
          steps: 4,
          guidanceScale: 1,
          seed: 42,
          sampler: ImageGenerationSampler.lcm,
          scheduler: ImageGenerationScheduler.discrete,
        );
      }

      final params = ImageModelParams(
        device: device == 'gpu' ? ComputeDevice.gpu : ComputeDevice.cpu,
        threads: 4,
      );
      Future<ImageGenerationEngine> load({bool withLoras = true}) =>
          ImageGenerationEngine.load(
            ImageGenerationModel(
              ModelSource.path(model!),
              loras: withLoras
                  ? [
                      ImageLoraAdapter(ModelSource.path(lora), id: 'lcm'),
                      ImageLoraAdapter(ModelSource.path(copy), id: 'copy'),
                      ImageLoraAdapter(
                        ModelSource.path(unmatched),
                        id: 'unmatched',
                      ),
                    ]
                  : const [],
            ),
            params: params,
          );

      final engine = await load();
      addTearDown(engine.dispose);
      final capabilities = await engine.capabilities;
      expect(capabilities.modelVersion, 'SD 1.x');
      expect(capabilities.supportsLoras, isTrue);
      if (device == 'gpu') {
        expect(capabilities.backendName, startsWith('Vulkan'));
      } else {
        expect(capabilities.backendName, 'CPU');
      }

      final records = <Map<String, Object>>[];
      final stopwatch = Stopwatch();
      Future<GeneratedImage> generate(
        String name,
        List<ImageLoraWeight>? loras, [
        ImageGenerationEngine? on,
      ]) async {
        stopwatch
          ..reset()
          ..start();
        final image = (await (on ?? engine).generateImage(
          request(loras),
        )).images.single;
        stopwatch.stop();
        expect((image.width, image.height, image.channels), (_size, _size, 3));
        records.add({
          'name': name,
          'ms': stopwatch.elapsedMilliseconds,
          'sha256': sha256.convert(image.pixels).toString(),
        });
        if (output != null) {
          Directory(output).createSync(recursive: true);
          File('$output/$name.png').writeAsBytesSync(image.toPng());
        }
        return image;
      }

      const full = [ImageLoraWeight('lcm', 1)];
      final free = await generate('free', null);
      final applied = await generate('lcm-1', full);
      final half = await generate('lcm-0.5', const [
        ImageLoraWeight('lcm', .5),
      ]);
      final zero = await generate('lcm-0', const [ImageLoraWeight('lcm', 0)]);
      final again = await generate('lcm-1-again', full);
      final freeAfter = await generate('free-after', null);
      final emptyList = await generate('empty-list', const []);
      final both = await generate('lcm-0.5-copy-0.5', const [
        ImageLoraWeight('copy', .5),
        ImageLoraWeight('lcm', .5),
      ]);

      // Fixed before qualification, not tuned to observed outputs.
      expect(
        _mae(applied, free),
        greaterThan(1),
        reason: 'the adapter applies',
      );
      expect(_mae(half, applied), greaterThan(0), reason: 'the scale applies');
      expect(again.pixels, applied.pixels, reason: 'repeatable');
      expect(freeAfter.pixels, free.pixels, reason: 'no adapter leaks');
      expect(emptyList.pixels, free.pixels, reason: 'an empty list is free');

      await expectLater(
        engine.generateImage(
          request(const [
            ImageLoraWeight('lcm', 1),
            ImageLoraWeight('unmatched', 1),
          ]),
        ),
        throwsA(
          isA<LlamaImageLoraException>().having(
            (error) => error.loraId,
            'loraId',
            'unmatched',
          ),
        ),
      );
      expect(
        (await generate('free-after-refusal', null)).pixels,
        free.pixels,
        reason: 'a refusal leaves the engine usable and adds nothing',
      );

      final task = await engine.generate(
        LoraImageGenerationRequest(
          prompt: _prompt,
          loras: full,
          width: _size,
          height: _size,
          steps: 12,
          guidanceScale: 1,
          seed: 42,
          sampler: ImageGenerationSampler.lcm,
          scheduler: ImageGenerationScheduler.discrete,
        ),
      );
      var cancelledDuringSampling = false;
      await for (final event in task.events) {
        if (event case ImageGenerationProgressEvent(
          phase: ImageGenerationPhase.sampling,
          :final step,
        ) when step > 0) {
          cancelledDuringSampling = true;
          task.cancel();
        }
      }
      expect(cancelledDuringSampling, isTrue);
      expect((await task.done).state, ImageGenerationCompletionState.cancelled);
      expect((await generate('free-after-cancel', null)).pixels, free.pixels);
      expect(
        (await generate('lcm-1-after-cancel', full)).pixels,
        applied.pixels,
      );

      await engine.dispose();
      expect((await engine.capabilities).supportsLoras, isFalse);
      final reloaded = await load();
      try {
        expect(
          (await generate('lcm-1-reloaded', full, reloaded)).pixels,
          applied.pixels,
        );
      } finally {
        await reloaded.dispose();
      }
      final plain = await load(withLoras: false);
      try {
        expect((await plain.capabilities).supportsLoras, isFalse);
        expect(
          (await generate('free-no-adapters', null, plain)).pixels,
          free.pixels,
          reason: 'adapter-free matches a model loaded without adapters',
        );
      } finally {
        await plain.dispose();
      }

      final metrics = {
        'device': device,
        'backend': capabilities.backendName,
        'runtime': capabilities.runtimeVersion,
        'lcm1VsFreeMae': _mae(applied, free),
        'lcmHalfVsFreeMae': _mae(half, free),
        'lcmZeroVsFreeMae': _mae(zero, free),
        'zeroEqualsFree': _same(zero, free),
        'bothHalfVsLcm1Mae': _mae(both, applied),
        'images': records,
      };
      print('LORA_METRICS ${jsonEncode(metrics)}');
      if (output != null) {
        File('$output/results.json').writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert(metrics),
        );
      }
    },
    skip: !(Platform.isLinux)
        ? 'The qualified recipe is Linux x64'
        : model == null || lora == null
        ? 'Set LLAMADART_SD15_MODEL and LLAMADART_SD15_LORA'
        : false,
  );
}

double _mae(GeneratedImage a, GeneratedImage b) {
  var sum = 0;
  for (var i = 0; i < a.pixels.length; i++) {
    sum += (a.pixels[i] - b.pixels[i]).abs();
  }
  return sum / a.pixels.length;
}

bool _same(GeneratedImage a, GeneratedImage b) {
  for (var i = 0; i < a.pixels.length; i++) {
    if (a.pixels[i] != b.pixels[i]) return false;
  }
  return true;
}

/// A LoRA whose one up/down pair names a UNet layer SD 1.x does not have.
List<int> _unmatchedLora() {
  const name = 'lora_unet_no_such_block_proj';
  final tensors = {
    '$name.lora_up.weight': [4, 2],
    '$name.lora_down.weight': [2, 4],
  };
  final header = <String, Object>{};
  var offset = 0;
  for (final MapEntry(key: tensor, value: shape) in tensors.entries) {
    final bytes = shape[0] * shape[1] * 4;
    header[tensor] = {
      'dtype': 'F32',
      'shape': shape,
      'data_offsets': [offset, offset + bytes],
    };
    offset += bytes;
  }
  final text = utf8.encode(jsonEncode(header));
  final padded = [...text, ...List.filled((8 - text.length % 8) % 8, 0x20)];
  final length = padded.length;
  return [
    for (var i = 0; i < 8; i++) (length >> (8 * i)) & 0xff,
    ...padded,
    ...List.filled(offset, 0),
  ];
}
