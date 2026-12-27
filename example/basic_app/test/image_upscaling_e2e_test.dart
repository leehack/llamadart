// ignore_for_file: implementation_imports
@TestOn('mac-os || linux || windows')
@Tags(['local-only'])
@Timeout(Duration(minutes: 85))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as image;
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_bindings.dart'
    as sd;
import 'package:test/test.dart';

import 'fixtures/image_runtime_qualification_windows.dart';
import 'fixtures/image_upscaling_input.dart';

void main() {
  final env = Platform.environment;
  final model = env['LLAMADART_UPSCALE_MODEL'];
  final cli = env['LLAMADART_UPSCALE_CLI'];
  final mosr = env['LLAMADART_UPSCALE_MOSR'];
  final family = env['LLAMADART_UPSCALE_FAMILY'] ?? 'esrgan';
  final isMoSR = family == 'mosr';
  final replacement = isMoSR ? env['LLAMADART_UPSCALE_ESRGAN'] : mosr;
  final truncated = env['LLAMADART_UPSCALE_TRUNCATED'];
  final crcError = env['LLAMADART_UPSCALE_CRC_ERROR'];
  final output = Directory(
    env['LLAMADART_UPSCALE_OUTPUT'] ?? '../../build/image-upscaling',
  );
  final selection = env['LLAMADART_UPSCALE_BACKEND'] ?? 'auto';
  final largeModel = env['LLAMADART_UPSCALE_LARGE_MODEL'] == '1';

  final backends = selection == 'auto'
      ? ['cpu', if (Platform.isMacOS) 'metal']
      : [selection];
  for (final backend in backends) {
    test(
      '$backend $family parity, tiles, cancellation, reuse, reload and replacement',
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
          replacement,
          isNotNull,
          reason:
              'Set LLAMADART_UPSCALE_ESRGAN for the MoSR replacement check.',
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
        Future<ImageUpscalerEngine> load(
          String path,
          int? tile, {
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
        if (Platform.isWindows) await loadedWindowsImageRuntimeSha256();
        final initialTracked = sd.sd_dart_exit_tracked_count();
        final limit = runtime.maxTileSize!;
        final tileSize = Platform.isMacOS ? 64 : limit;
        final (columns, rows, tileCount) = switch (tileSize) {
          96 => ([256, 384], [96, 384], 4),
          80 => ([160, 320, 480], [160, 320], 6),
          64 => ([192, 256, 384, 448], [224, 256], 6),
          _ => throw StateError(
            'A tile below 64 cannot run the 64-pixel untiled check.',
          ),
        };
        final nativeBackend = runtime.backendName!;
        if (backend == 'vulkan') {
          expect(nativeBackend.toLowerCase(), startsWith('vulkan'));
        } else if (backend == 'metal') {
          expect(nativeBackend.toLowerCase(), startsWith('mtl'));
        } else {
          expect(nativeBackend, 'cpu');
        }
        if (!Platform.isMacOS) {
          final auto = await ImageUpscalerEngine.checkRuntime();
          expect(auto.backendName, 'cpu', reason: auto.unsupportedReason);
        }

        final untiled = await load(model, null, threads: 1);
        expect((await untiled.capabilities).architecture, family);
        final largeSquare = ImageUpscaleRequest(
          image: upscaleInput(limit, limit),
        );
        final timings = [
          for (var run = 0; run < 2; run++)
            (await untiled.upscale(largeSquare)).elapsed.inMilliseconds,
        ];
        stdout.writeln('UPSCALE_TILE_MS $backend tile=$limit timings=$timings');
        await untiled.dispose();

        final small = await load(model, null);
        final untiledResult = await _compare(
          cli!,
          dir,
          model,
          nativeBackend,
          small,
          upscaleInput(64, 64),
          tile: limit,
          label: 'untiled',
        );
        await small.dispose();
        final tiledEngine = await load(model, tileSize);
        final checker = upscaleInput(160, 120);
        final progress = <(int, int)>[];
        final tiled = await _compare(
          cli,
          dir,
          model,
          nativeBackend,
          tiledEngine,
          checker,
          tile: tileSize,
          label: 'tiled',
          progress: progress,
        );
        final expectedProgress = [
          for (var tile = 0; tile <= tileCount; tile++) (tile, tileCount),
        ];
        expect(progress, expectedProgress);

        if (!Platform.isMacOS && !largeModel && backend == 'cpu') {
          final defaults = await ImageUpscalerEngine.load(
            ImageUpscalerModel(ModelSource.path(model)),
          );
          addTearDown(defaults.dispose);
          expect((await defaults.capabilities).backendName, 'cpu');
          final task = defaults.startUpscale(
            ImageUpscaleRequest(image: checker),
          );
          final events = await task.events.toList();
          expect([
            for (final event in events.whereType<ImageUpscaleProgressEvent>())
              (event.completedTiles, event.totalTiles),
          ], expectedProgress);
          expect((await task.result).image.pixels, orderedEquals(tiled.pixels));
          await defaults.dispose();
          stdout.writeln('UPSCALE_DEFAULTS cpu tile=$limit exactRgb=true');
        }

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
          for (final x in columns) _seamRatio(tiled, x, vertical: true),
          for (final y in rows) _seamRatio(tiled, y, vertical: false),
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
        final reload = await load(mutablePth.path, tileSize);
        final request = ImageUpscaleRequest(image: checker);
        expect(
          (await reload.upscale(request)).image.pixels,
          orderedEquals(tiled.pixels),
        );
        await File(replacement!).copy(mutable.path);
        await mutable.rename(mutablePth.path);
        await expectLater(
          reload.upscale(request),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'family',
              allOf(contains('esrgan'), contains('mosr')),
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

        final fixtureDir = File(mosr!).parent.path;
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
          if (isMoSR)
            ('$fixtureDir/mosr-dys.safetensors', isA<LlamaModelException>()),
          if (!Platform.isMacOS) (mosr, isA<LlamaUnsupportedException>()),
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
          'family': family,
          'backend': nativeBackend,
          if (Platform.isWindows)
            'deviceDescription': qualificationWindowsDevice(nativeBackend),
          'devices': runtime.deviceNames,
          if (Platform.isWindows)
            'nativeLibrarySha256': await loadedWindowsImageRuntimeSha256(),
          'tileLimit': limit,
          'tiledTileSize': tileSize,
          'maxTileSingleThreadMs': timings,
          'sameBackendCliMae': 0,
          'untiledRgbSha256': sha256.convert(untiledResult.pixels).toString(),
          'tiledRgbSha256': sha256.convert(tiled.pixels).toString(),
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
        if (!largeModel) {
          expect(timings, everyElement(lessThan(10000)));
        }
      },
    );

    test('$backend $family process exits during active tiles', () async {
      if (model == null) {
        markTestSkipped('Set LLAMADART_UPSCALE_MODEL to qualify this runtime.');
        return;
      }
      final watch = Stopwatch()..start();
      final probe = await imageExitProbe('image_upscaling_exit_probe');
      watch.reset();
      final process = await Process.start(probe.executable, [
        ...probe.arguments,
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
        final code = await process.exitCode.timeout(
          const Duration(minutes: 40),
        );
        await drained;
        final error = await errors;
        expect(reached, isNotNull, reason: error);
        final after = (watch.elapsed - reached!).inMilliseconds;
        stdout.write(stdoutText);
        stdout.writeln('UPSCALE_EXIT $backend afterMs=$after exit=$code');
        expect(code, 0, reason: '$stdoutText\n$error');
        expect('$stdoutText\n$error', isNot(contains('GGML_ASSERT')));
        if (!largeModel) expect(after, lessThan(15000));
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
