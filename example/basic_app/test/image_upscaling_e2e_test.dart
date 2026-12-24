// ignore_for_file: implementation_imports
@TestOn('mac-os')
@Tags(['local-only'])
@Timeout(Duration(minutes: 8))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as image;
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_bindings.dart'
    as sd;
import 'package:test/test.dart';

import 'fixtures/image_upscaling_input.dart';

void main() {
  final env = Platform.environment;
  final model = env['LLAMADART_UPSCALE_MODEL'];
  final cli = env['LLAMADART_UPSCALE_CLI'];
  final mosr = env['LLAMADART_UPSCALE_MOSR'];
  final truncated = env['LLAMADART_UPSCALE_TRUNCATED'];
  final crcError = env['LLAMADART_UPSCALE_CRC_ERROR'];
  final output = Directory(
    env['LLAMADART_UPSCALE_OUTPUT'] ?? '../../build/image-upscaling',
  );
  final selection = env['LLAMADART_UPSCALE_BACKEND'] ?? 'auto';

  final backends = selection == 'auto' ? ['cpu', 'metal'] : [selection];
  for (final backend in backends) {
    test(
      '$backend ESRGAN parity, tiles, cancellation, reuse, reload and replacement',
      () async {
        if (model == null) {
          markTestSkipped(
            'Set LLAMADART_UPSCALE_MODEL to qualify this runtime.',
          );
          return;
        }
        expect(
          cli,
          isNotNull,
          reason: 'Set LLAMADART_UPSCALE_CLI to the matching sd-cli.',
        );
        expect(
          mosr,
          isNotNull,
          reason: 'Set LLAMADART_UPSCALE_MOSR to the synthetic MoSR fixture.',
        );
        expect(
          truncated,
          isNotNull,
          reason:
              'Set LLAMADART_UPSCALE_TRUNCATED to the corrupt-payload fixture.',
        );
        expect(
          crcError,
          isNotNull,
          reason: 'Set LLAMADART_UPSCALE_CRC_ERROR to the CRC-error fixture.',
        );
        final dir = Directory('${output.path}/$backend')
          ..createSync(recursive: true);
        final device = backend == 'cpu' ? ComputeDevice.cpu : ComputeDevice.gpu;
        final initialTracked = sd.sd_dart_exit_tracked_count();
        Future<ImageUpscalerEngine> load(
          String path,
          int tile, {
          int threads = 2,
        }) async {
          final engine = await ImageUpscalerEngine.load(
            ImageUpscalerModel(ModelSource.path(path)),
            params: ImageUpscalerParams(
              device: device,
              threads: threads,
              tileSize: tile,
            ),
          );
          addTearDown(engine.dispose);
          return engine;
        }

        final runtime = await ImageUpscalerEngine.checkRuntime(device: device);
        expect(runtime.isSupported, isTrue, reason: runtime.unsupportedReason);
        final nativeBackend = runtime.backendName!;
        if (backend == 'metal') {
          expect(nativeBackend.toLowerCase(), startsWith('mtl'));
        }

        final untiled = await load(model, 128, threads: 1);
        final largeSquare = ImageUpscaleRequest(image: upscaleInput(128, 128));
        final timings = [
          for (var run = 0; run < 2; run++)
            (await untiled.upscale(largeSquare)).elapsed.inMilliseconds,
        ];
        expect(
          timings,
          everyElement(lessThan(10000)),
          reason:
              'A 128px untiled pass must leave margin within the 15s exit bound.',
        );
        await untiled.dispose();

        final small = await load(model, 128);
        final untiledResult = await _compare(
          cli!,
          dir,
          model,
          nativeBackend,
          small,
          upscaleInput(64, 64),
          tile: 128,
          label: 'untiled',
        );
        await small.dispose();
        final tiledEngine = await load(model, 64);
        final checker = upscaleInput(160, 120);
        final progress = <(int, int)>[];
        final tiled = await _compare(
          cli,
          dir,
          model,
          nativeBackend,
          tiledEngine,
          checker,
          tile: 64,
          label: 'tiled',
          progress: progress,
        );
        expect(progress, [for (var tile = 0; tile <= 6; tile++) (tile, 6)]);

        final whole = await _reference(
          cli,
          dir,
          model,
          nativeBackend,
          checker,
          tile: 256,
          label: 'untiled-160x120',
        );
        final seamRatios = [
          for (final x in [192, 256, 384, 448])
            _seamRatio(tiled, x, vertical: true),
          for (final y in [224, 256]) _seamRatio(tiled, y, vertical: false),
        ];
        expect(seamRatios, everyElement(lessThanOrEqualTo(1.5)));

        final cancelling = tiledEngine.startUpscale(
          ImageUpscaleRequest(image: upscaleInput(640, 480)),
        );
        await cancelling.events.firstWhere(
          (event) =>
              event is ImageUpscaleProgressEvent && event.completedTiles >= 1,
        );
        cancelling.cancel();
        expect(
          (await cancelling.done).state,
          ImageUpscaleCompletionState.cancelled,
        );
        final repeated = await tiledEngine.upscale(
          ImageUpscaleRequest(image: checker),
        );
        expect(repeated.image.pixels, orderedEquals(tiled.pixels));
        await tiledEngine.dispose();
        expect((await tiledEngine.capabilities).isSupported, isFalse);
        expect(sd.sd_dart_exit_tracked_count(), initialTracked);

        final mutable = File('${dir.path}/mutable.safetensors');
        // Replace the source atomically after a successful call so the next
        // run selects the replacement model through its header.
        final mutablePth = File('${dir.path}/mutable.pth');
        await File(model).copy(mutablePth.path);
        final reload = await load(mutablePth.path, 64);
        final request = ImageUpscaleRequest(image: checker);
        expect(
          (await reload.upscale(request)).image.pixels,
          orderedEquals(tiled.pixels),
        );
        await File(mosr!).copy(mutable.path);
        await mutable.rename(mutablePth.path);
        await expectLater(
          reload.upscale(request),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'family',
              contains('mosr'),
            ),
          ),
        );
        await reload.dispose();
        final broken = await load(crcError!, 64);
        await expectLater(
          broken.upscale(ImageUpscaleRequest(image: upscaleInput(16, 16))),
          throwsA(isA<LlamaInferenceException>()),
        );
        await broken.dispose();

        final fixtureDir = File(mosr).parent.path;
        Future<void> tryTruncated(String path) async {
          final engine = await load(path, 64);
          try {
            await engine.upscale(
              ImageUpscaleRequest(image: upscaleInput(16, 16)),
            );
          } finally {
            await engine.dispose();
          }
        }

        for (final fixture in [
          truncated!,
          '$fixtureDir/truncated.safetensors',
        ]) {
          await expectLater(
            tryTruncated(fixture),
            throwsA(
              anyOf(isA<LlamaModelException>(), isA<LlamaInferenceException>()),
            ),
          );
        }

        final junk = File('${dir.path}/invalid.pth')
          ..writeAsStringSync('invalid weights');
        for (final (path, type) in [
          (junk.path, isA<LlamaModelException>()),
          ('$fixtureDir/diffusion.safetensors', isA<LlamaModelException>()),
          ('$fixtureDir/mosr-gps.safetensors', isA<LlamaModelException>()),
          (mosr, isA<LlamaUnsupportedException>()),
        ]) {
          await expectLater(
            ImageUpscalerEngine.load(
              ImageUpscalerModel(ModelSource.path(path)),
              params: ImageUpscalerParams(device: device, tileSize: 64),
            ),
            throwsA(type),
          );
        }
        expect(sd.sd_dart_exit_tracked_count(), initialTracked);

        final stats = {
          'backend': nativeBackend,
          'tile128SingleThreadMs': timings,
          'sameBackendCliMae': 0,
          'tiledVsUntiled': _difference(tiled.pixels, whole.pixels),
          'seamRatios': seamRatios,
          'progress': progress.map((p) => [p.$1, p.$2]).toList(),
          'cancelled': true,
          'reused': true,
          'reloaded': true,
          'swappedFamilyRefused': true,
          'lazyPayloadFailure': true,
          'outputs': [
            untiledResult.width,
            untiledResult.height,
            tiled.width,
            tiled.height,
          ],
        };
        if (backend == 'metal' && backends.contains('cpu')) {
          final comparisons = <String, Object?>{};
          for (final (label, pixels) in [
            ('untiled', untiledResult.pixels),
            ('tiled', tiled.pixels),
          ]) {
            final cpu = _readPng(File('${output.path}/cpu/$label-dart.png'));
            final delta = _difference(pixels, cpu.pixels);
            expect(delta['mae'], lessThanOrEqualTo(1.0));
            comparisons[label] = delta;
          }
          stats['metalVsCpu'] = comparisons;
        }
        File('${dir.path}/results.json').writeAsStringSync(jsonEncode(stats));
        stdout.writeln('UPSCALE_QUALIFICATION ${jsonEncode(stats)}');
      },
    );

    test('$backend process exits during active tiles', () async {
      if (model == null) {
        markTestSkipped('Set LLAMADART_UPSCALE_MODEL to qualify this runtime.');
        return;
      }
      final watch = Stopwatch()..start();
      final process = await Process.start(Platform.resolvedExecutable, [
        'run',
        'test/fixtures/image_upscaling_exit_probe.dart',
        model,
        backend,
      ]);
      final errors = process.stderr.transform(utf8.decoder).join();
      final stdoutText = StringBuffer();
      Duration? reached;
      final lines = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            stdoutText.writeln(line);
            if (line.startsWith('UPSCALE_EXIT_REACHED')) {
              reached = watch.elapsed;
            }
          });
      final drained = lines.asFuture<void>();
      try {
        final code = await process.exitCode.timeout(const Duration(minutes: 2));
        await drained;
        final error = await errors;
        expect(reached, isNotNull, reason: error);
        expect(code, 0, reason: '$stdoutText\n$error');
        expect(error, isNot(contains('GGML_ASSERT')));
        final after = (watch.elapsed - reached!).inMilliseconds;
        expect(after, lessThan(15000));
        stdout.writeln('UPSCALE_EXIT $backend afterMs=$after exit=$code');
      } on TimeoutException {
        process.kill();
        rethrow;
      } finally {
        await lines.cancel();
      }
    });
  }
}

Future<GeneratedImage> _compare(
  String cli,
  Directory dir,
  String model,
  String backend,
  ImageUpscalerEngine engine,
  ImageUpscalePixels pixels, {
  required int tile,
  required String label,
  List<(int, int)>? progress,
}) async {
  final task = engine.startUpscale(ImageUpscaleRequest(image: pixels));
  final events = task.events.listen((event) {
    if (event is ImageUpscaleProgressEvent) {
      progress?.add((event.completedTiles, event.totalTiles));
    }
  });
  final drained = events.asFuture<void>();
  final result = await task.result;
  await drained;
  expect(result.scale, 4);
  expect(
    (result.image.width, result.image.height),
    (pixels.width * 4, pixels.height * 4),
  );
  File('${dir.path}/$label-dart.png').writeAsBytesSync(result.image.toPng());
  final native = await _reference(
    cli,
    dir,
    model,
    backend,
    pixels,
    tile: tile,
    label: label,
  );
  expect(
    (native.width, native.height),
    (result.image.width, result.image.height),
  );
  expect(_difference(result.image.pixels, native.pixels)['mae'], 0);
  return result.image;
}

Future<GeneratedImage> _reference(
  String cli,
  Directory dir,
  String model,
  String backend,
  ImageUpscalePixels pixels, {
  required int tile,
  required String label,
}) async {
  final input = File('${dir.path}/$label-input.png')
    ..writeAsBytesSync(
      GeneratedImage(
        width: pixels.width,
        height: pixels.height,
        channels: 3,
        pixels: pixels.pixels,
      ).toPng(),
    );
  final reference = File('${dir.path}/$label-cli.png');
  final process = await Process.run(cli, [
    '-M',
    'upscale',
    '--upscale-model',
    model,
    '--init-img',
    input.path,
    '--upscale-tile-size',
    '$tile',
    '--upscale-repeats',
    '1',
    '--conv-direct',
    'off',
    '--threads',
    '2',
    '--backend',
    backend,
    '-o',
    reference.path,
  ]);
  expect(process.exitCode, 0, reason: '${process.stdout}\n${process.stderr}');
  return _readPng(reference);
}

GeneratedImage _readPng(File file) {
  final png = image.decodePng(file.readAsBytesSync())!;
  return GeneratedImage(
    width: png.width,
    height: png.height,
    channels: 3,
    pixels: png.getBytes(order: image.ChannelOrder.rgb),
  );
}

Map<String, num> _difference(Uint8List a, Uint8List b) {
  expect(a.length, b.length);
  var sum = 0;
  var worst = 0;
  for (var i = 0; i < a.length; i++) {
    final d = (a[i] - b[i]).abs();
    sum += d;
    worst = max(worst, d);
  }
  return {'mae': sum / a.length, 'max': worst};
}

double _seamRatio(GeneratedImage result, int line, {required bool vertical}) {
  double gradient(int offset) {
    var sum = 0;
    final count = vertical ? result.height : result.width;
    final step = vertical ? 3 : result.width * 3;
    for (var i = 0; i < count; i++) {
      final x = vertical ? offset : i;
      final y = vertical ? i : offset;
      final base = (y * result.width + x) * 3;
      for (var c = 0; c < 3; c++) {
        sum += (result.pixels[base + c] - result.pixels[base + c - step]).abs();
      }
    }
    return sum / (count * 3);
  }

  final baseline =
      (gradient(line - 3) +
          gradient(line - 2) +
          gradient(line + 2) +
          gradient(line + 3)) /
      4;
  return gradient(line) / max(baseline, 1e-6);
}
