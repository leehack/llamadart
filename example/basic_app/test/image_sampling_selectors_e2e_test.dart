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
const _seed = 42;
const _threads = 4;
const _baseline = (
  ImageGenerationSampler.euler,
  ImageGenerationScheduler.discrete,
  'euler',
  'discrete',
);
const _selectors = [
  (
    ImageGenerationSampler.dpmpp2mSde,
    ImageGenerationScheduler.discrete,
    'dpm++2m_sde',
    'discrete',
  ),
  (
    ImageGenerationSampler.heun,
    ImageGenerationScheduler.discrete,
    'heun',
    'discrete',
  ),
  (
    ImageGenerationSampler.resMultistep,
    ImageGenerationScheduler.discrete,
    'res_multistep',
    'discrete',
  ),
  (ImageGenerationSampler.euler, ImageGenerationScheduler.ays, 'euler', 'ays'),
  (
    ImageGenerationSampler.euler,
    ImageGenerationScheduler.beta,
    'euler',
    'beta',
  ),
];
const _models = {
  '409ab23582ee074c6b9d5395784fc0741b0599fb9d138686c69087c71678eb6a': (
    'SDXS (512-DS)',
    1,
    1.0,
  ),
  'd50be7655f0a554cf8041c145d88b210bd5f3c545423119dee62ae08cae51580': (
    'SD 2.x',
    4,
    1.0,
  ),
  '6ce0161689b3853acaa03779ec93eafe75a02f4ced659bee03f50797806fa2fa': (
    'SD 1.x',
    10,
    7.0,
  ),
};

final class _DlInfo extends Struct {
  external Pointer<Utf8> filename;
  external Pointer<Void> base;
  external Pointer<Utf8> symbol;
  external Pointer<Void> address;
}

String _loadedRuntimePath() {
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
  final env = Platform.environment;
  final model = env['LLAMADART_IMAGE_SELECTOR_MODEL'];
  final cli = env['LLAMADART_IMAGE_SELECTOR_CLI'];
  final host = Platform.isMacOS && Platform.version.contains('macos_arm64');
  for (final device in [ComputeDevice.cpu, ComputeDevice.gpu]) {
    test('pinned checkpoint matches upstream sd-cli on ${device.name}', () async {
      expect(
        host,
        isTrue,
        reason: 'This parity scenario requires macOS arm64.',
      );
      if (model == null || cli == null) {
        fail(
          'Set LLAMADART_IMAGE_SELECTOR_MODEL and LLAMADART_IMAGE_SELECTOR_CLI.',
        );
      }
      final modelHash = await _digest(model);
      final recipe = _models[modelHash];
      expect(
        recipe,
        isNotNull,
        reason: 'Use one of the three pinned checkpoints.',
      );
      final (family, steps, cfg) = recipe!;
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
      final runtimeHash = await _digest(_loadedRuntimePath());
      final scratch = await Directory.systemTemp.createTemp('llamadart-1232-');
      addTearDown(() => scratch.delete(recursive: true));
      final caps = await engine.capabilities;
      expect(caps.modelVersion, family);
      final backend = caps.backendName!;
      expect(
        backend.toLowerCase(),
        device == ComputeDevice.cpu
            ? 'cpu'
            : anyOf(startsWith('mtl'), startsWith('metal')),
      );
      Uint8List? baseline;
      for (final (sampler, scheduler, methodName, scheduleName) in [
        _baseline,
        ..._selectors,
      ]) {
        final request = ImageGenerationRequest(
          prompt: _prompt,
          width: 512,
          height: 512,
          steps: steps,
          guidanceScale: cfg,
          seed: _seed,
          sampler: sampler,
          scheduler: scheduler,
        );
        if (family == 'SD 2.x' && scheduler == ImageGenerationScheduler.ays) {
          expect(caps.supportedSchedulers, isNot(contains(scheduler)));
          await expectLater(
            engine.generate(request),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                contains('SD 2.x'),
              ),
            ),
          );
          print(
            jsonEncode({
              'model': modelHash,
              'backend': backend,
              'selector': 'ays',
              'result': 'PASS_TYPED_REFUSAL',
            }),
          );
          continue;
        }
        expect(caps.supportedSamplers, contains(sampler));
        expect(caps.supportedSchedulers, contains(scheduler));
        var peakRss = ProcessInfo.currentRss;
        final timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
          peakRss = max(peakRss, ProcessInfo.currentRss);
        });
        final watch = Stopwatch()..start();
        final GeneratedImage generated;
        try {
          generated = (await engine.generateImage(request)).images.single;
        } finally {
          watch.stop();
          timer.cancel();
          peakRss = max(peakRss, ProcessInfo.currentRss);
        }
        final pixels = generated.pixels;
        expect(generated.channels, 3);
        expect((generated.width, generated.height), (512, 512));
        if (device == ComputeDevice.gpu) {
          final repeated = (await engine.generateImage(request)).images.single;
          expect(sha256.convert(repeated.pixels), sha256.convert(pixels));
        }
        final output =
            '${scratch.path}/reference-$methodName-$scheduleName.png';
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
          '512',
          '-H',
          '512',
          '-s',
          '$_seed',
          '-t',
          '$_threads',
          '--backend',
          backend,
          '--steps',
          '$steps',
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
          methodName,
          '--scheduler',
          scheduleName,
        ]);
        referenceWatch.stop();
        expect(
          reference.exitCode,
          0,
          reason: '${reference.stdout}\n${reference.stderr}',
        );
        final decoded = image.decodePng(await File(output).readAsBytes())!;
        expect((decoded.width, decoded.height), (512, 512));
        final referencePixels = decoded.getBytes(order: image.ChannelOrder.rgb);
        final parity = _compare(pixels, referencePixels);
        final difference = baseline == null ? null : _compare(pixels, baseline);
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
            'sampler': methodName,
            'scheduler': scheduleName,
            'steps': steps,
            'cfg': cfg,
            'rgb': sha256.convert(pixels).toString(),
            'referenceRgb': sha256.convert(referencePixels).toString(),
            'mae': parity.mae,
            'maxDiff': parity.maxDiff,
            'baselineMae': difference?.mae,
            'latencyMs': watch.elapsedMilliseconds,
            'sampledProcessPeakRssBytes': peakRss,
            'cliWallTimeMs': referenceWatch.elapsedMilliseconds,
            'cliPeakRssBytes': int.parse(rssMatch!.group(1)!),
          }),
        );
        expect(
          parity.mae,
          lessThanOrEqualTo(device == ComputeDevice.cpu ? 0 : 1),
        );
        expect(
          parity.maxDiff,
          lessThanOrEqualTo(device == ComputeDevice.cpu ? 0 : 2),
        );
        if (steps >= 4 && difference != null) {
          expect(
            difference.mae,
            greaterThan(device == ComputeDevice.cpu ? 0 : 1),
          );
        }
        baseline ??= pixels;
      }
    }, timeout: const Timeout(Duration(minutes: 90)));
  }
}
