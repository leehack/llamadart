@Tags(['local-only'])
@Timeout(Duration(minutes: 30))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as image;
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import 'fixtures/image_runtime_qualification_windows.dart';

const _size = 256;
const _prompt = 'a red apple on a wooden table, photograph';

void main() {
  final model = Platform.environment['LLAMADART_SD15_MODEL'];
  final lora = Platform.environment['LLAMADART_SD15_LORA'];
  final device = Platform.environment['LLAMADART_LORA_DEVICE'] ?? 'cpu';
  final cli = Platform.environment['LLAMADART_LORA_CLI'];
  final output = Platform.environment['LLAMADART_IMAGE_OUTPUT_DIR'];
  test(
    'SD 1.x rejects an active integer LoRA and keeps the engine usable',
    () async {
      final work = Directory.systemTemp.createTempSync('llamadart_lora_e2e');
      addTearDown(() => work.deleteSync(recursive: true));
      const target =
          'lora_unet_input_blocks_1_1_transformer_blocks_0_attn1_to_q';
      final adapter = File('${work.path}/integer.safetensors')
        ..writeAsBytesSync(
          _syntheticLora(
            target,
            input: 320,
            output: 320,
            rank: 2,
            downType: 'I32',
          ),
        );
      final engine = await ImageGenerationEngine.load(
        ImageGenerationModel(
          ModelSource.path(model!),
          loras: [
            ImageLoraAdapter(ModelSource.path(adapter.path), id: 'integer'),
          ],
        ),
        params: ImageModelParams(
          device: ComputeDevice.values.byName(device),
          threads: 2,
        ),
      );
      addTearDown(engine.dispose);

      await expectLater(
        engine.generateImage(
          const LoraImageGenerationRequest(
            prompt: _prompt,
            loras: [ImageLoraWeight('integer', 1)],
            width: _size,
            height: _size,
            steps: 2,
            guidanceScale: 1,
            seed: 42,
          ),
        ),
        throwsA(
          isA<LlamaImageLoraException>()
              .having((error) => error.loraId, 'loraId', 'integer')
              .having(
                (error) => error.message,
                'message',
                contains('unsupported'),
              ),
        ),
      );
      final result = await engine.generateImage(
        const ImageGenerationRequest(
          prompt: _prompt,
          width: _size,
          height: _size,
          steps: 2,
          guidanceScale: 1,
          seed: 42,
        ),
      );
      final generated = result.images.single;
      expect(
        (generated.width, generated.height, generated.channels),
        (_size, _size, 3),
      );
    },
    skip: model == null ? 'Set LLAMADART_SD15_MODEL' : false,
  );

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

      final requestedDevice = ComputeDevice.values.byName(device);
      final vulkan =
          requestedDevice != ComputeDevice.cpu &&
          (await ImageGenerationEngine.checkRuntime()).backendName?.startsWith(
                'Vulkan',
              ) ==
              true;
      final params = ImageModelParams(
        device: requestedDevice,
        threads: 4,
        // The Vulkan CLI oracle and published comparisons use regular attention.
        flashAttention: vulkan ? false : null,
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
      final backend = capabilities.backendName!;
      expect(backend, switch (requestedDevice) {
        ComputeDevice.gpu => startsWith(Platform.isMacOS ? 'MTL' : 'Vulkan'),
        ComputeDevice.auto =>
          (await ImageGenerationEngine.checkRuntime()).backendName,
        _ => 'CPU',
      });
      final windowsRuntimeSha256 = Platform.isWindows
          ? await loadedWindowsImageRuntimeSha256()
          : null;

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
      int? cancelStep;
      await for (final event in task.events) {
        if (event case ImageGenerationProgressEvent(
          phase: ImageGenerationPhase.sampling,
          :final step,
        ) when step > 0) {
          cancelStep ??= step;
          task.cancel();
        }
      }
      expect(cancelStep, isNotNull);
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

      final parity = cli == null
          ? null
          : await _checkCliParity(cli, backend, model!, lora, work, output, {
              'free': ('', free),
              'lcm-1': ('<lora:a-lcm:1>', applied),
              'lcm-0.5': ('<lora:a-lcm:0.5>', half),
              'lcm-0': ('<lora:a-lcm:0>', zero),
              'lcm-0.5-copy-0.5': ('<lora:a-lcm:0.5><lora:copy:0.5>', both),
            });
      final activeExitMs = (Platform.isWindows || backend.startsWith('Vulkan'))
          ? await _checkActiveExit(model!, lora, requestedDevice, backend)
          : null;
      final metrics = {
        'device': device,
        'backend': backend,
        'runtime': capabilities.runtimeVersion,
        'loadedWindowsRuntimeSha256': ?windowsRuntimeSha256,
        'lcm1VsFreeMae': _mae(applied, free),
        'lcmHalfVsFreeMae': _mae(half, free),
        'lcmZeroVsFreeMae': _mae(zero, free),
        'zeroEqualsFree': _same(zero, free),
        'bothHalfVsLcm1Mae': _mae(both, applied),
        'cancelStep': cancelStep,
        'images': records,
        'parity': ?parity,
        'activeExitMs': ?activeExitMs,
      };
      print('LORA_METRICS ${jsonEncode(metrics)}');
      if (output != null) {
        File('$output/results.json').writeAsStringSync(
          const JsonEncoder.withIndent('  ').convert(metrics),
        );
      }
    },
    skip:
        !const {
          Abi.linuxX64,
          Abi.macosArm64,
          Abi.windowsX64,
        }.contains(Abi.current())
        ? 'The qualified recipe is Linux x64, macOS arm64 or Windows x64'
        : model == null || lora == null
        ? 'Set LLAMADART_SD15_MODEL and LLAMADART_SD15_LORA'
        : false,
  );
}

Future<List<Map<String, Object>>> _checkCliParity(
  String cli,
  String backend,
  String model,
  String lora,
  Directory work,
  String? output,
  Map<String, (String, GeneratedImage)> cases,
) async {
  Link('${work.path}/a-lcm.safetensors').createSync(File(lora).absolute.path);
  final reference = output == null ? work : Directory('$output/reference')
    ..createSync(recursive: true);
  final metal = backend.startsWith('MTL');
  final vulkan = backend.startsWith('Vulkan');
  final rows = <Map<String, Object>>[];
  for (final MapEntry(key: name, value: (weights, actual)) in cases.entries) {
    final path = '${reference.path}/$name.png';
    final cliResult = await Process.run(cli, [
      '-m',
      model,
      '-o',
      path,
      '-p',
      '$_prompt$weights',
      '--lora-model-dir',
      work.path,
      '-W',
      '$_size',
      '-H',
      '$_size',
      '-s',
      '42',
      '-t',
      '4',
      '--steps',
      '4',
      '--cfg-scale',
      '1',
      '--sampling-method',
      'lcm',
      '--scheduler',
      'discrete',
      '--backend',
      backend.toLowerCase(),
      '--attn-type',
      vulkan ? 'off' : 'off,diffusion=flash',
      '--conv-direct',
      metal ? 'off' : 'off,vae=on',
      '--batched-cfg',
      'off',
      '--eager-load',
    ]);
    expect(
      cliResult.exitCode,
      0,
      reason: '${cliResult.stdout}\n${cliResult.stderr}',
    );
    final decoded = image.decodePng(File(path).readAsBytesSync())!;
    expect((decoded.width, decoded.height), (_size, _size));
    final pixels = decoded.getBytes(order: image.ChannelOrder.rgb);
    var sum = 0;
    var maxDiff = 0;
    for (var i = 0; i < pixels.length; i++) {
      final delta = (actual.pixels[i] - pixels[i]).abs();
      sum += delta;
      maxDiff = max(maxDiff, delta);
    }
    final mae = sum / pixels.length;
    final row = {
      'name': name,
      'mae': mae,
      'maxDiff': maxDiff,
      'cliRgbSha256': sha256.convert(pixels).toString(),
    };
    print('LORA_PARITY $backend ${jsonEncode(row)}');
    expect(mae, lessThanOrEqualTo(metal ? 1 : 0), reason: '$name RGB MAE');
    expect(maxDiff, lessThanOrEqualTo(metal ? 2 : 0), reason: '$name RGB max');
    rows.add(row);
  }
  return rows;
}

Future<int> _checkActiveExit(
  String model,
  String lora,
  ComputeDevice device,
  String backend,
) async {
  final probe = await imageExitProbe('image_lora_exit_probe');
  final child = await Process.start(probe.executable, [
    ...probe.arguments,
    model,
    lora,
    device.name,
  ]);
  final active = Stopwatch();
  final marker = 'LORA_EXIT_REACHED $backend ';
  final lines = child.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .map((line) {
        if (line.startsWith(marker)) active.start();
        return line;
      })
      .toList();
  final stderr = child.stderr.transform(utf8.decoder).join();
  final int code;
  try {
    code = await child.exitCode.timeout(const Duration(minutes: 3));
  } on TimeoutException {
    child.kill();
    fail('LoRA process did not exit: ${await stderr}');
  }
  active.stop();
  final reached = (await lines).where((line) => line.startsWith(marker));
  final errors = await stderr;
  print('LORA_EXIT $reached code=$code ms=${active.elapsedMilliseconds}');
  expect(reached, hasLength(1), reason: errors);
  expect(code, 0, reason: errors);
  expect(errors, isNot(contains('GGML_ASSERT')));
  expect(active.elapsed, lessThan(const Duration(seconds: 15)));
  return active.elapsedMilliseconds;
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
List<int> _unmatchedLora() => _syntheticLora(
  'lora_unet_no_such_block_proj',
  input: 4,
  output: 4,
  rank: 2,
);

List<int> _syntheticLora(
  String name, {
  required int input,
  required int output,
  required int rank,
  String downType = 'F32',
}) {
  final tensors = {
    '$name.lora_up.weight': ('F32', [output, rank]),
    '$name.lora_down.weight': (downType, [rank, input]),
  };
  final header = <String, Object>{};
  var offset = 0;
  for (final MapEntry(key: tensor, value: (dtype, shape)) in tensors.entries) {
    final bytes = shape[0] * shape[1] * 4;
    header[tensor] = {
      'dtype': dtype,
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
