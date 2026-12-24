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
// ignore: implementation_imports
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_io.dart';
import 'package:test/test.dart';

const _commit = 'da52b0f2ccd6310d0466acc3add1402bdde4d3ed';
const _prompt = 'a colorful painting of a small wooden house in a green meadow';
const _seed = 42;
const _threads = 4;
const _models = {
  'd50be7655f0a554cf8041c145d88b210bd5f3c545423119dee62ae08cae51580': (
    'sd-turbo',
    'SD 2.x',
    4,
    1.0,
  ),
  '6ce0161689b3853acaa03779ec93eafe75a02f4ced659bee03f50797806fa2fa': (
    'sd15',
    'SD 1.x',
    8,
    7.0,
  ),
};

enum _Edit {
  plain,
  unmasked,
  fullStrength,
  white,
  black,
  half,
  selectors;

  bool get masked =>
      this == white || this == black || this == half || this == selectors;

  double get strength => this == fullStrength ? 1 : 0.5;
}

enum _Load {
  defaults,
  explicitOff,
  directVae,
  vaeOnCpu,
  textEncoderOnCpu;

  ImageModelPlacement get placement => ImageModelPlacement(
    vaeOnCpu: this == vaeOnCpu,
    textEncoderOnCpu: this == textEncoderOnCpu,
  );

  String cliBackend(String backend) => [
    backend,
    if (this == vaeOnCpu) 'vae=cpu',
    if (this == textEncoderOnCpu) 'te=cpu',
  ].join(',');
}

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

void main() {
  final env = Platform.environment;
  final model =
      env['LLAMADART_IMAGE_EDITING_MODEL'] ?? env['LLAMADART_SD_TURBO_MODEL'];
  final cli = env['LLAMADART_IMAGE_EDITING_CLI'];
  final output = env['LLAMADART_IMAGE_OUTPUT_DIR'];
  late String modelHash;
  late (String, String, int, double) recipe;
  late String runtimeCommit;
  String? cliHash;
  setUpAll(() async {
    modelHash = await _digest(model!);
    expect(
      _models,
      contains(modelHash),
      reason: 'Use the pinned SD 1.5 or SD-Turbo checkpoint.',
    );
    recipe = _models[modelHash]!;
    final runtime = probeStableDiffusionRuntime();
    runtime.throwIfUnavailable();
    runtimeCommit = runtime.commit!;
    expect(runtimeCommit, anyOf(_commit, _commit.substring(0, 7)));
    if (cli != null) {
      final version = await Process.run(cli, ['--version']);
      expect(version.exitCode, 0, reason: version.stderr.toString());
      expect(
        '${version.stdout}${version.stderr}',
        contains(_commit.substring(0, 7)),
      );
      cliHash = await _digest(cli);
    }
  });

  for (final device in [ComputeDevice.cpu, ComputeDevice.gpu]) {
    final metal = device == ComputeDevice.gpu;
    for (final options in [
      _Load.defaults,
      _Load.explicitOff,
      if (metal) ...[_Load.directVae, _Load.vaeOnCpu, _Load.textEncoderOnCpu],
    ]) {
      test(
        '${device.name} ${options.name} RGB editing and mask parity',
        () async {
          final (name, family, steps, cfg) = recipe;
          if (family == 'SD 1.x' &&
              (options == _Load.vaeOnCpu ||
                  options == _Load.textEncoderOnCpu)) {
            markTestSkipped('CPU placement diagnostics use SD-Turbo.');
            return;
          }
          final size = metal ? 512 : 256;
          final flash = options != _Load.explicitOff;
          final direct =
              options == _Load.directVae ||
              (!metal && options != _Load.explicitOff);
          final placement = options.placement;
          final rgb = Uint8List(size * size * 3);
          for (var y = 0; y < size; y++) {
            for (var x = 0; x < size; x++) {
              final i = (y * size + x) * 3;
              rgb[i] = x ~/ 32 % 2 == 1 ? 220 : 40;
              rgb[i + 1] = y ~/ 32 % 2 == 1 ? 200 : 60;
              rgb[i + 2] = (x + y) % 256;
            }
          }
          final initial = ImageEditingPixels.rgb(
            width: size,
            height: size,
            pixels: rgb,
          );
          final scratch = await Directory.systemTemp.createTemp(
            'llamadart-1221w-',
          );
          addTearDown(() => scratch.delete(recursive: true));
          final inputPath = '${scratch.path}/input.png';
          File(inputPath).writeAsBytesSync(
            GeneratedImage(
              width: size,
              height: size,
              channels: 3,
              pixels: rgb,
            ).toPng(),
          );
          final destination = output == null
              ? null
              : Directory('$output/$name/${device.name}/${options.name}');
          destination?.createSync(recursive: true);

          ImageGenerationRequest request(_Edit edit, {int? stepCount}) {
            if (edit == _Edit.plain) {
              return ImageGenerationRequest(
                prompt: _prompt,
                width: size,
                height: size,
                steps: stepCount ?? steps,
                guidanceScale: cfg,
                seed: _seed,
                sampler: ImageGenerationSampler.euler,
                scheduler: ImageGenerationScheduler.discrete,
              );
            }
            ImageEditingPixels? mask;
            if (edit.masked) {
              final pixels = Uint8List.fromList(
                List.generate(
                  size * size,
                  (i) =>
                      edit == _Edit.white ||
                          (edit != _Edit.black && i % size < size ~/ 2)
                      ? 255
                      : 0,
                ),
              );
              mask = ImageEditingPixels.mask(
                width: size,
                height: size,
                pixels: pixels,
              );
            }
            return ImageEditingRequest(
              prompt: _prompt,
              initialImage: initial,
              strength: edit.strength,
              mask: mask,
              steps: stepCount ?? steps,
              guidanceScale: cfg,
              seed: _seed,
              sampler: edit == _Edit.selectors
                  ? ImageGenerationSampler.dpmpp2mSde
                  : ImageGenerationSampler.euler,
              scheduler: edit != _Edit.selectors
                  ? ImageGenerationScheduler.discrete
                  : family == 'SD 1.x'
                  ? ImageGenerationScheduler.ays
                  : ImageGenerationScheduler.beta,
            );
          }

          Future<ImageGenerationEngine> load() => ImageGenerationEngine.load(
            ImageGenerationModel(ModelSource.path(model!)),
            placement: placement,
            params: ImageModelParams(
              device: device,
              threads: _threads,
              flashAttention: options == _Load.explicitOff ? false : null,
              vaeDirectConvolution: switch (options) {
                _Load.explicitOff => false,
                _Load.directVae => true,
                _ => null,
              },
            ),
          );
          final engine = await load();
          addTearDown(engine.dispose);
          final caps = await engine.capabilities;
          final backend = caps.backendName!;
          expect(backend.toLowerCase(), metal ? startsWith('mtl') : 'cpu');
          expect(caps.modelVersion, family);
          expect(caps.supportsImageEditing, isTrue);
          final runtimeHash = await _digest(_loadedRuntimePath());
          final images = <_Edit, GeneratedImage>{};
          final records = <Map<String, Object?>>[];
          final fullSuite =
              options == _Load.defaults || options == _Load.explicitOff;
          for (final edit in [
            if (fullSuite) ...[
              _Edit.plain,
              _Edit.unmasked,
              _Edit.fullStrength,
              _Edit.white,
              _Edit.black,
            ],
            _Edit.half,
            if (metal && options == _Load.defaults) _Edit.selectors,
          ]) {
            final editRequest = request(edit);
            var peakRss = ProcessInfo.currentRss;
            final timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
              peakRss = max(peakRss, ProcessInfo.currentRss);
            });
            final watch = Stopwatch()..start();
            final GeneratedImage generated;
            try {
              generated = (await engine.generateImage(
                editRequest,
              )).images.single;
            } finally {
              watch.stop();
              timer.cancel();
              peakRss = max(peakRss, ProcessInfo.currentRss);
            }
            images[edit] = generated;
            expect(
              (generated.width, generated.height, generated.channels),
              (size, size, 3),
            );
            expect(generated.pixels.toSet().length, greaterThan(64));
            if (metal) {
              final replay = (await engine.generateImage(
                editRequest,
              )).images.single;
              expect(
                replay.pixels,
                generated.pixels,
                reason: '${edit.name} Metal replay',
              );
            }
            final method = edit == _Edit.selectors ? 'dpm++2m_sde' : 'euler';
            final scheduler = edit != _Edit.selectors
                ? 'discrete'
                : family == 'SD 1.x'
                ? 'ays'
                : 'beta';
            final record = <String, Object?>{
              'case': edit.name,
              'size': size,
              'steps': steps,
              'cfg': cfg,
              'sampler': method,
              'scheduler': scheduler,
              'sha256': sha256.convert(generated.pixels).toString(),
              'latencyMs': watch.elapsedMilliseconds,
              'sampledProcessPeakRssBytes': peakRss,
            };
            if (cli != null) {
              final referencePath =
                  '${scratch.path}/${edit.name}-reference.png';
              final maskPath = '${scratch.path}/mask.png';
              final editing = editRequest is ImageEditingRequest
                  ? editRequest
                  : null;
              if (editing?.mask case final mask?) {
                File(maskPath).writeAsBytesSync(
                  GeneratedImage(
                    width: size,
                    height: size,
                    channels: 1,
                    pixels: mask.pixels,
                  ).toPng(),
                );
              }
              final cliWatch = Stopwatch()..start();
              final reference = await Process.run('/usr/bin/time', [
                '-l',
                cli,
                '-m',
                model!,
                '-p',
                _prompt,
                '-o',
                referencePath,
                '-W',
                '$size',
                '-H',
                '$size',
                '-s',
                '$_seed',
                '-t',
                '$_threads',
                '--steps',
                '$steps',
                '--cfg-scale',
                '$cfg',
                '--backend',
                options.cliBackend(backend),
                '--attn-type',
                flash ? 'off,diffusion=flash' : 'off',
                '--conv-direct',
                direct ? 'off,vae=on' : 'off',
                '--batched-cfg',
                'off',
                '--eager-load',
                '--sampling-method',
                method,
                '--scheduler',
                scheduler,
                if (editing != null) ...[
                  '--init-img',
                  inputPath,
                  '--strength',
                  '${editing.strength}',
                ],
                if (editing?.mask != null) ...['--mask', maskPath],
              ]);
              cliWatch.stop();
              expect(
                reference.exitCode,
                0,
                reason: '${reference.stdout}\n${reference.stderr}',
              );
              final decoded = image.decodePng(
                File(referencePath).readAsBytesSync(),
              )!;
              expect((decoded.width, decoded.height), (size, size));
              final referencePixels = decoded.getBytes(
                order: image.ChannelOrder.rgb,
              );
              final (mae, maxDiff) = _difference(generated, referencePixels);
              final rss = RegExp(
                r'(\d+)\s+maximum resident set size',
              ).firstMatch(reference.stderr.toString());
              expect(rss, isNotNull);
              record.addAll({
                'referenceSha256': sha256.convert(referencePixels).toString(),
                'mae': mae,
                'maxDiff': maxDiff,
                'cliWallTimeMs': cliWatch.elapsedMilliseconds,
                'cliPeakRssBytes': int.parse(rss!.group(1)!),
              });
              print(
                'EDITING_PARITY ${jsonEncode({'model': name, 'backend': backend, 'options': options.name, ...record})}',
              );
              expect(
                mae,
                lessThanOrEqualTo(metal ? 1 : 0),
                reason: '${edit.name} CLI MAE',
              );
              expect(
                maxDiff,
                lessThanOrEqualTo(metal ? 2 : 0),
                reason: '${edit.name} CLI max difference',
              );
            }
            records.add(record);
            if (destination != null) {
              File(
                '${destination.path}/${edit.name}.png',
              ).writeAsBytesSync(generated.toPng());
            }
          }

          final metrics = <String, Object?>{
            'checkpointSha256': modelHash,
            'family': family,
            'backend': backend,
            'options': options.name,
            'runtime': caps.runtimeVersion,
            'runtimeCommit': runtimeCommit,
            'nativeLibrarySha256': runtimeHash,
            'cliCommit': cli == null ? null : _commit,
            'cliSha256': cliHash,
            'images': records,
          };
          if (fullSuite) {
            final half = images[_Edit.half]!;
            final black = images[_Edit.black]!.pixels;
            final (editMae, _) = _difference(half, black, left: true);
            final (preserveMae, _) = _difference(half, black, left: false);
            final (strengthMae, _) = _difference(
              images[_Edit.unmasked]!,
              images[_Edit.fullStrength]!.pixels,
            );
            expect(images[_Edit.white]!.pixels, images[_Edit.unmasked]!.pixels);
            expect(
              strengthMae,
              greaterThan(1),
              reason: 'strength reaches sampling',
            );
            expect(
              editMae,
              greaterThan(max(1, preserveMae * 2)),
              reason: 'white edits, black preserves latent',
            );
            metrics.addAll({
              'strengthMae': strengthMae,
              'whiteRegionMae': editMae,
              'blackRegionMae': preserveMae,
            });
          }
          if (options == _Load.defaults) {
            final (step, steps, partialSteps) = await _checkLifecycle(
              engine,
              load,
              request,
              images,
            );
            metrics.addAll({
              'lifecycle': 'PASS',
              'cancelledAtStep': step,
              'cancellationSteps': steps,
              'partialEditSamplingSteps': partialSteps,
            });
          }
          print('EDITING_METRICS ${jsonEncode(metrics)}');
          if (destination != null) {
            File('${destination.path}/results.json').writeAsStringSync(
              const JsonEncoder.withIndent('  ').convert(metrics),
            );
          }
        },
        timeout: const Timeout(Duration(minutes: 20)),
        skip: Abi.current() != Abi.macosArm64
            ? 'Measured recipe uses macOS arm64'
            : model == null
            ? 'Set LLAMADART_IMAGE_EDITING_MODEL'
            : false,
      );
    }
  }
}

Future<(int, int, int)> _checkLifecycle(
  ImageGenerationEngine engine,
  Future<ImageGenerationEngine> Function() load,
  ImageGenerationRequest Function(_Edit, {int? stepCount}) request,
  Map<_Edit, GeneratedImage> images,
) async {
  final plain = request(_Edit.plain);
  final edit = request(_Edit.half);
  expect(
    (await engine.generateImage(plain)).images.single.pixels,
    images[_Edit.plain]!.pixels,
  );
  final task = await engine.generate(request(_Edit.half, stepCount: 20));
  (int, int)? cancellation;
  await for (final event in task.events) {
    if (event case ImageGenerationProgressEvent(
      phase: ImageGenerationPhase.sampling,
      :final step,
      :final steps,
    ) when cancellation == null && step > 0 && step < steps) {
      cancellation = (step, steps);
      task.cancel();
    }
  }
  expect(cancellation, isNotNull, reason: 'cancelled before sampling finished');
  expect(cancellation!.$2, 11);
  expect((await task.done).state, ImageGenerationCompletionState.cancelled);
  expect(
    (await engine.generateImage(plain)).images.single.pixels,
    images[_Edit.plain]!.pixels,
  );
  final partialTask = await engine.generate(edit);
  final events = await partialTask.events.toList();
  final progress = events.whereType<ImageGenerationProgressEvent>().toList();
  final retainedSteps = edit.steps! ~/ 2 + 1;
  expect(
    progress
        .where((event) => event.phase == ImageGenerationPhase.sampling)
        .map((event) => (event.step, event.steps)),
    [for (var step = 0; step <= retainedSteps; step++) (step, retainedSteps)],
  );
  expect(progress.last.phase, ImageGenerationPhase.decoding);
  expect(events.last, isA<ImageGenerationFinalEvent>());
  expect(
    (await partialTask.result).images.single.pixels,
    images[_Edit.half]!.pixels,
  );
  await engine.dispose();
  expect((await engine.capabilities).supportsImageEditing, isFalse);
  final reloaded = await load();
  try {
    expect((await reloaded.capabilities).supportsImageEditing, isTrue);
    expect(
      (await reloaded.generateImage(edit)).images.single.pixels,
      images[_Edit.half]!.pixels,
    );
  } finally {
    await reloaded.dispose();
  }
  return (cancellation.$1, cancellation.$2, retainedSteps);
}

(double, int) _difference(
  GeneratedImage image,
  Uint8List reference, {
  bool? left,
}) {
  final pixels = image.pixels;
  expect(reference.length, pixels.length);
  var sum = 0;
  var count = 0;
  var peak = 0;
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      if (left == true && x >= image.width ~/ 2 - 32 ||
          left == false && x < image.width ~/ 2 + 32) {
        continue;
      }
      for (var c = 0; c < 3; c++) {
        final i = (y * image.width + x) * 3 + c;
        final difference = (pixels[i] - reference[i]).abs();
        sum += difference;
        peak = max(peak, difference);
        count++;
      }
    }
  }
  return (sum / count, peak);
}
