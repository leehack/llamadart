@TestOn('vm')
@Tags(['local-only'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as image;
import 'package:llamadart/llamadart.dart';
// ignore: implementation_imports
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_calls.dart';
import 'package:test/test.dart';

const _commit = 'da52b0f2ccd6310d0466acc3add1402bdde4d3ed';
const _prompt = 'a red fox in a snowy forest, photograph';
const _size = 512;
const _seed = 42;
const _threads = 4;
const _models = {
  '409ab23582ee074c6b9d5395784fc0741b0599fb9d138686c69087c71678eb6a': (
    'SDXS (512-DS)',
    [8.0, 0.0],
    1.0,
  ),
  'd50be7655f0a554cf8041c145d88b210bd5f3c545423119dee62ae08cae51580': (
    'SD 2.x',
    [12.0, 5.0, 1.0, 0.0],
    1.0,
  ),
  '6ce0161689b3853acaa03779ec93eafe75a02f4ced659bee03f50797806fa2fa': (
    'SD 1.x',
    [12.0, 4.0, 0.0],
    7.0,
  ),
};

final class _DlInfo extends Struct {
  external Pointer<Utf8> filename;
  external Pointer<Void> base;
  external Pointer<Utf8> symbol;
  external Pointer<Void> address;
}

String _runtimePath() {
  final dladdr = DynamicLibrary.process()
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<_DlInfo>),
        int Function(Pointer<Void>, Pointer<_DlInfo>)
      >('dladdr');
  return using((arena) {
    final info = arena<_DlInfo>();
    final symbol = StableDiffusionCalls.symbolAddress(
      'sd_dart_generate_image_v2',
    );
    if (dladdr(symbol.cast(), info) == 0 || info.ref.filename == nullptr) {
      throw StateError(
        'Could not identify the loaded stable_diffusion library.',
      );
    }
    return info.ref.filename.toDartString();
  });
}

Future<String> _digest(String path) async =>
    (await sha256.bind(File(path).openRead()).single).toString();

({double mae, int maxDiff}) _compare(Uint8List left, Uint8List right) {
  expect(left.length, right.length);
  var total = 0;
  var peak = 0;
  for (var index = 0; index < left.length; index++) {
    final delta = (left[index] - right[index]).abs();
    total += delta;
    peak = max(peak, delta);
  }
  return (mae: total / left.length, maxDiff: peak);
}

void main() {
  final model = Platform.environment['LLAMADART_IMAGE_CUSTOM_SIGMAS_MODEL'];
  final cli = Platform.environment['LLAMADART_IMAGE_CUSTOM_SIGMAS_CLI'];
  for (final device in [ComputeDevice.cpu, ComputeDevice.gpu]) {
    test('custom schedule matches pinned sd-cli on ${device.name}', () async {
      expect(Abi.current(), Abi.macosArm64);
      if (model == null || cli == null) {
        fail(
          'Set LLAMADART_IMAGE_CUSTOM_SIGMAS_MODEL and LLAMADART_IMAGE_CUSTOM_SIGMAS_CLI.',
        );
      }
      final modelHash = await _digest(model);
      final recipe = _models[modelHash];
      expect(
        recipe,
        isNotNull,
        reason: 'Use one of the three pinned checkpoints.',
      );
      final (family, sigmas, cfg) = recipe!;
      final steps = sigmas.length - 1;
      final version = await Process.run(cli, ['--version']);
      expect(version.exitCode, 0, reason: version.stderr.toString());
      expect(
        '${version.stdout}${version.stderr}',
        contains(_commit.substring(0, 7)),
      );
      final cliHash = await _digest(cli);
      final engine = await ImageGenerationEngine.load(
        ImageGenerationModel(ModelSource.path(model)),
        params: ImageModelParams(
          device: device,
          threads: _threads,
          flashAttention: false,
          vaeDirectConvolution: false,
        ),
      );
      addTearDown(engine.dispose);
      final caps = await engine.capabilities;
      expect(caps.modelVersion, family);
      expect(caps.supportsCustomSigmas, isTrue);
      final backend = caps.backendName!;
      final metal = device == ComputeDevice.gpu;
      expect(
        backend.toLowerCase(),
        metal ? anyOf(startsWith('mtl'), startsWith('metal')) : 'cpu',
      );
      final runtimeHash = await _digest(_runtimePath());
      final scratch = await Directory.systemTemp.createTemp(
        'llamadart-custom-sigmas-',
      );
      addTearDown(() => scratch.delete(recursive: true));

      CustomSigmaImageGenerationRequest custom({int count = 1}) =>
          CustomSigmaImageGenerationRequest(
            prompt: _prompt,
            sigmas: sigmas,
            width: _size,
            height: _size,
            guidanceScale: cfg,
            seed: _seed,
            sampler: ImageGenerationSampler.euler,
            count: count,
          );

      final cancelled = await engine.generate(custom(count: 4));
      var cancelledWhileSampling = false;
      await for (final event in cancelled.events) {
        if (!cancelledWhileSampling &&
            event is ImageGenerationProgressEvent &&
            event.phase == ImageGenerationPhase.sampling &&
            event.step == 0) {
          cancelledWhileSampling = true;
          cancelled.cancel();
        }
      }
      expect(cancelledWhileSampling, isTrue);
      expect(
        (await cancelled.done).state,
        ImageGenerationCompletionState.cancelled,
      );

      var peakRss = ProcessInfo.currentRss;
      final timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
        peakRss = max(peakRss, ProcessInfo.currentRss);
      });
      final watch = Stopwatch()..start();
      final GeneratedImage generated;
      final progress = <(ImageGenerationPhase, int, int)>[];
      try {
        final task = await engine.generate(custom());
        await for (final event in task.events) {
          if (event is ImageGenerationProgressEvent) {
            progress.add((event.phase, event.step, event.steps));
          }
        }
        generated = (await task.result).images.single;
      } finally {
        watch.stop();
        timer.cancel();
        peakRss = max(peakRss, ProcessInfo.currentRss);
      }
      expect(
        progress.where((event) => event.$1 == ImageGenerationPhase.sampling),
        [
          for (var step = 0; step <= steps; step++)
            (ImageGenerationPhase.sampling, step, steps),
        ],
      );
      expect(
        progress,
        containsAllInOrder([
          (ImageGenerationPhase.sampling, steps, steps),
          (ImageGenerationPhase.decoding, 0, 1),
        ]),
      );
      expect(
        (generated.width, generated.height, generated.channels),
        (_size, _size, 3),
      );
      final pixels = generated.pixels;
      if (metal) {
        final repeated = (await engine.generateImage(custom())).images.single;
        expect(sha256.convert(repeated.pixels), sha256.convert(pixels));
      }
      final baseline = (await engine.generateImage(
        ImageGenerationRequest(
          prompt: _prompt,
          width: _size,
          height: _size,
          steps: steps,
          guidanceScale: cfg,
          seed: _seed,
          sampler: ImageGenerationSampler.euler,
        ),
      )).images.single;
      final baselineDifference = _compare(pixels, baseline.pixels);

      final output = '${scratch.path}/reference.png';
      final referenceWatch = Stopwatch()..start();
      final reference = await Process.run('/usr/bin/time', [
        '-l',
        cli,
        '-m',
        model,
        '-p',
        _prompt,
        '-o',
        output,
        '-W',
        '$_size',
        '-H',
        '$_size',
        '-s',
        '$_seed',
        '-t',
        '$_threads',
        '--backend',
        backend,
        '--cfg-scale',
        '$cfg',
        '--attn-type',
        'off',
        '--conv-direct',
        'off',
        '--batched-cfg',
        'off',
        '--eager-load',
        '--sampling-method',
        'euler',
        '--sigmas',
        sigmas.join(','),
      ]);
      referenceWatch.stop();
      expect(
        reference.exitCode,
        0,
        reason: '${reference.stdout}\n${reference.stderr}',
      );
      final decoded = image.decodePng(await File(output).readAsBytes())!;
      expect((decoded.width, decoded.height), (_size, _size));
      final referencePixels = decoded.getBytes(order: image.ChannelOrder.rgb);
      final parity = _compare(pixels, referencePixels);
      final rssMatch = RegExp(
        r'(\d+)\s+maximum resident set size',
      ).firstMatch(reference.stderr.toString());
      expect(rssMatch, isNotNull, reason: 'macOS time -l omitted peak RSS');
      print(
        jsonEncode({
          'model': modelHash,
          'modelFamily': family,
          'backend': backend,
          'nativeVersion': caps.runtimeVersion,
          'nativeLibrarySha256': runtimeHash,
          'cliCommit': _commit,
          'cliSha256': cliHash,
          'sigmas': sigmas,
          'cfg': cfg,
          'rgb': sha256.convert(pixels).toString(),
          'referenceRgb': sha256.convert(referencePixels).toString(),
          'mae': parity.mae,
          'maxDiff': parity.maxDiff,
          'baselineMae': baselineDifference.mae,
          'latencyMs': watch.elapsedMilliseconds,
          'sampledProcessPeakRssBytes': peakRss,
          'cliWallTimeMs': referenceWatch.elapsedMilliseconds,
          'cliPeakRssBytes': int.parse(rssMatch!.group(1)!),
        }),
      );
      expect(parity.mae, lessThanOrEqualTo(metal ? 1 : 0));
      expect(parity.maxDiff, lessThanOrEqualTo(metal ? 2 : 0));
      expect(baselineDifference.mae, greaterThan(0));
    }, timeout: const Timeout(Duration(minutes: 10)));
  }
}
