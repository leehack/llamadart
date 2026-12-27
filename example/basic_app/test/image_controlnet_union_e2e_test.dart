// ignore_for_file: implementation_imports
@TestOn('mac-os')
@Tags(['local-only'])
@Timeout(Duration(minutes: 60))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_calls.dart';
import 'package:test/test.dart';

import 'fixtures/image_controlnet_inputs.dart';

void main() {
  final env = Platform.environment;
  final model = env['LLAMADART_SDXL_MODEL'];
  final controlNet = env['LLAMADART_SDXL_CONTROLNET_UNION'];
  final cli = env['LLAMADART_CONTROLNET_UNION_CLI'];
  final output =
      env['LLAMADART_CONTROLNET_UNION_OUTPUT'] ??
      '../../build/image-controlnet-sdxl-union';
  final selection = env['LLAMADART_CONTROLNET_UNION_BACKEND'] ?? 'auto';
  final cannyOnly = env['LLAMADART_CONTROLNET_UNION_CANNY_ONLY'] == '1';
  final skip = model == null || controlNet == null || cli == null
      ? 'Set LLAMADART_SDXL_MODEL, LLAMADART_SDXL_CONTROLNET_UNION and LLAMADART_CONTROLNET_UNION_CLI'
      : false;

  for (final backend in selection == 'auto' ? ['metal', 'cpu'] : [selection]) {
    test(
      cannyOnly
          ? '$backend SDXL Union Canny CLI parity'
          : '$backend SDXL Union control, CLI parity, cancellation and reload',
      () async {
        final metal = backend == 'metal';
        final size = metal ? 1024 : 512;
        final steps = metal ? 15 : 4;
        final dir = Directory('$output/$backend')..createSync(recursive: true);
        final libraryPath = _loadedRuntime();
        final libraryHash = await _hash(File(libraryPath).openRead());
        final cliLibrary = File(
          '${File(cli!).absolute.parent.path}/libstable-diffusion.dylib',
        );
        expect(
          await _hash(cliLibrary.openRead()),
          libraryHash,
          reason: 'The built CLI and Dart must use identical runtime bytes.',
        );

        final house = controlNetEdges(size, stroke: metal ? 6 : 3);
        final cross = controlNetEdges(size, cross: true, stroke: metal ? 6 : 3);
        for (final (name, rgb) in [('house', house), ('cross', cross)]) {
          File('${dir.path}/control-$name.png').writeAsBytesSync(
            GeneratedImage(
              width: size,
              height: size,
              channels: 3,
              pixels: rgb,
            ).toPng(),
          );
        }
        final houseImage = ImageEditingPixels.rgb(
          width: size,
          height: size,
          pixels: house,
        );
        final crossImage = ImageEditingPixels.rgb(
          width: size,
          height: size,
          pixels: cross,
        );
        final ordinary = ImageGenerationRequest(
          prompt: unionPrompt,
          width: size,
          height: size,
          steps: steps,
          guidanceScale: unionCfg,
          seed: unionSeed,
          sampler: ImageGenerationSampler.euler,
          scheduler: ImageGenerationScheduler.discrete,
        );
        final canny = unionControlRequest(
          houseImage,
          steps,
          ImageControlNetType.canny,
        );
        final crossRequest = unionControlRequest(
          crossImage,
          steps,
          ImageControlNetType.canny,
        );
        final requests = {
          'ordinary': ordinary,
          'canny': canny,
          'cross': crossRequest,
          'openpose': unionControlRequest(
            houseImage,
            steps,
            ImageControlNetType.openpose,
          ),
          'zero': unionControlRequest(
            houseImage,
            steps,
            ImageControlNetType.canny,
            strength: 0,
          ),
          'reset': ordinary,
        };
        final images = <String, GeneratedImage>{};
        final cliParity = <String, Map<String, num>>{};
        final runs = <String, Map<String, Object>>{};
        final clock = Stopwatch()..start();
        Future<ImageGenerationEngine> load() async {
          final engine = await loadControlNetUnion(
            model!,
            controlNet!,
            metal: metal,
          );
          addTearDown(engine.dispose);
          return engine;
        }

        Future<void> generate(
          ImageGenerationEngine engine,
          String name,
          ImageGenerationRequest request,
        ) async {
          final clock = Stopwatch()..start();
          final image = (await engine.generateImage(request)).images.single;
          expect((image.width, image.height, image.channels), (size, size, 3));
          images[name] = image;
          runs[name] = {
            'milliseconds': clock.elapsedMilliseconds,
            'rgbSha256': sha256.convert(image.pixels).toString(),
          };
          File('${dir.path}/dart-$name.png').writeAsBytesSync(image.toPng());
          print('UNION_DART $backend $name ${jsonEncode(runs[name])}');
        }

        final engine = await load();
        final loadMs = clock.elapsedMilliseconds;
        final capabilities = await engine.capabilities;
        expect(capabilities.backendName, metal ? startsWith('MTL') : 'CPU');
        expect(capabilities.modelVersion, 'SDXL');
        expect(capabilities.supportsControlNet, isTrue);
        expect(
          capabilities.supportedControlNetTypes,
          unorderedEquals(ImageControlNetType.values),
        );
        for (final MapEntry(key: name, value: request) in requests.entries) {
          if (!cannyOnly || name == 'canny') {
            await generate(engine, name, request);
          }
        }
        var cancelledDuringSampling = false;
        ImageGenerationCompletionState? cancellation;
        if (cannyOnly) {
          await engine.dispose();
        } else {
          for (final strength in [0.0, 1.0]) {
            await expectLater(
              engine.generate(
                unionControlRequest(
                  houseImage,
                  steps,
                  null,
                  strength: strength,
                ),
              ),
              throwsA(isA<LlamaUnsupportedException>()),
            );
          }

          final task = await engine.generate(
            unionControlRequest(houseImage, 20, ImageControlNetType.canny),
          );
          await for (final event in task.events) {
            if (!cancelledDuringSampling &&
                event is ImageGenerationProgressEvent &&
                event.phase == ImageGenerationPhase.sampling &&
                event.step > 0) {
              cancelledDuringSampling = true;
              task.cancel();
            }
          }
          cancellation = (await task.done).state;
          await generate(engine, 'ordinary-after-cancel', ordinary);
          await generate(engine, 'canny-after-cancel', canny);
          await engine.dispose();
          final disposed = await engine.capabilities;
          expect(disposed.supportsControlNet, isFalse);
          expect(disposed.supportedControlNetTypes, isEmpty);

          final reloaded = await load();
          final restored = await reloaded.capabilities;
          expect(restored.supportsControlNet, isTrue);
          expect(
            restored.supportedControlNetTypes,
            unorderedEquals(ImageControlNetType.values),
          );
          await generate(reloaded, 'cross-after-reload', crossRequest);
          await reloaded.dispose();
        }

        for (final (name, selector) in [
          if (!cannyOnly) ('ordinary', null),
          ('canny', 'canny'),
          if (!cannyOnly) ('openpose', 'openpose'),
        ]) {
          final out = '${dir.absolute.path}/cli-$name.png';
          final result = await _run(
            cli,
            [
              '--model',
              model!,
              '--control-net',
              controlNet!,
              '--prompt',
              unionPrompt,
              '-W',
              '$size',
              '-H',
              '$size',
              '--steps',
              '$steps',
              '--cfg-scale',
              '$unionCfg',
              '--seed',
              '$unionSeed',
              '--sampling-method',
              'euler',
              '--scheduler',
              'discrete',
              '--backend',
              metal ? 'gpu' : 'cpu',
              if (!metal) ...['--threads', '$unionCpuThreads'],
              '--eager-load',
              '--auto-fit',
              'on',
              '--batched-cfg',
              'off',
              '--flash-attn',
              'off,diffusion=on',
              '--conv-direct',
              metal ? 'off' : 'off,vae=on',
              if (selector != null) ...[
                '--control-image',
                '${dir.absolute.path}/control-house.png',
                '--control-type',
                selector,
                '--control-strength',
                '1.0',
              ],
              '-o',
              out,
            ],
            environment: {'DYLD_PRINT_LIBRARIES': '1'},
          );
          File(
            '${dir.path}/cli-$name.log',
          ).writeAsStringSync('${result.stdout}\n${result.stderr}');
          expect(
            result.exitCode,
            0,
            reason: '${result.stdout}\n${result.stderr}',
          );
          expect(
            result.stderr,
            contains(cliLibrary.resolveSymbolicLinksSync()),
            reason: 'The CLI must load the published runtime copied beside it.',
          );
          final decoded = img.decodePng(File(out).readAsBytesSync())!;
          expect((decoded.width, decoded.height), (size, size));
          final rgb = decoded.getBytes(order: img.ChannelOrder.rgb);
          cliParity[name] = _difference(images[name]!.pixels, rgb);
          print('UNION_CLI $backend $name ${jsonEncode(cliParity[name])}');
        }

        final identity = {
          'backend': capabilities.backendName,
          'family': capabilities.modelVersion,
          'runtimeVersion': capabilities.runtimeVersion,
          'runtimeSha256': libraryHash,
          'modelSha256': await _hash(File(model!).openRead()),
          'controlNetSha256': await _hash(File(controlNet!).openRead()),
          'loadMs': loadMs,
          'width': size,
          'steps': steps,
        };
        void recordMetrics(Map<String, Object?> metrics) {
          File('${dir.path}/results.json').writeAsStringSync(
            const JsonEncoder.withIndent('  ').convert(metrics),
          );
          print('UNION_METRICS ${jsonEncode(metrics)}');
        }

        void checkCliParity() {
          for (final MapEntry(key: name, value: diff) in cliParity.entries) {
            expect(
              diff['mae'],
              lessThanOrEqualTo(metal ? 1.0 : 0),
              reason: 'CLI $name MAE',
            );
            expect(
              diff['max'],
              lessThanOrEqualTo(metal ? 2 : 0),
              reason: 'CLI $name max channel delta',
            );
          }
        }

        if (cannyOnly) {
          recordMetrics({
            ...identity,
            'cliParity': cliParity,
            'dart': runs,
            'wallMs': clock.elapsedMilliseconds,
          });
          checkCliParity();
          return;
        }

        final strengthMae = controlNetMae(
          images['canny']!,
          images['ordinary']!,
        );
        final mapMae = controlNetMae(images['canny']!, images['cross']!);
        final typeMae = controlNetMae(images['canny']!, images['openpose']!);
        final houseContrast = controlNetEdgeContrast(images['canny']!, house);
        final crossContrast = controlNetEdgeContrast(images['cross']!, house);
        final exact = {
          for (final (a, b) in [
            ('zero', 'ordinary'),
            ('reset', 'ordinary'),
            ('ordinary-after-cancel', 'ordinary'),
            ('canny-after-cancel', 'canny'),
            ('cross-after-reload', 'cross'),
          ])
            a: _difference(images[a]!.pixels, images[b]!.pixels),
        };
        final ordinaryValues = images['ordinary']!.pixels.toSet().length;
        final metrics = {
          ...identity,
          'ordinaryUniqueChannelValues': ordinaryValues,
          'cannyVsOrdinaryMae': strengthMae,
          'houseVsCrossMae': mapMae,
          'cannyVsOpenposeMae': typeMae,
          'houseEdgeContrastWithHouse': houseContrast,
          'houseEdgeContrastWithCross': crossContrast,
          'cliParity': cliParity,
          'exactRgbChecks': exact,
          'omittedTypeRefusedAtStrength': [0, 1],
          'cancelledDuringSampling': cancelledDuringSampling,
          'cancellationState': cancellation!.name,
          'capabilityClearedAndRestored': true,
          'dart': runs,
          'wallMs': clock.elapsedMilliseconds,
        };
        recordMetrics(metrics);

        expect(ordinaryValues, greaterThan(64));
        expect(
          strengthMae,
          greaterThan(1),
          reason: 'strength reaches sampling',
        );
        expect(mapMae, greaterThan(1), reason: 'different maps steer sampling');
        expect(
          typeMae,
          greaterThan(1),
          reason: 'type conditions the same map differently',
        );
        expect(
          houseContrast,
          greaterThan(crossContrast),
          reason: 'output follows house edges',
        );
        expect(cancelledDuringSampling, isTrue);
        expect(cancellation, ImageGenerationCompletionState.cancelled);
        for (final MapEntry(key: name, value: diff) in exact.entries) {
          expect(diff['max'], 0, reason: '$name needs exact RGB');
        }
        checkCliParity();
      },
      skip: skip,
    );
  }

  if (!cannyOnly && selection != 'cpu') {
    for (final mode in ['idle', 'sampling']) {
      test('Metal Union C exit while $mode', () async {
        final result = await _run(Platform.resolvedExecutable, [
          'run',
          'test/fixtures/image_controlnet_union_exit_probe.dart',
          model!,
          controlNet!,
          mode,
        ]);
        final outputText = '${result.stdout}\n${result.stderr}';
        final dir = Directory('$output/metal')..createSync(recursive: true);
        File(
          '${dir.path}/exit-$mode.log',
        ).writeAsStringSync('code=${result.exitCode}\n$outputText');
        expect(result.exitCode, 0, reason: outputText);
        expect(outputText, contains('UNION_EXIT_REACHED $mode MTL'));
        expect(outputText, isNot(contains('GGML_ASSERT')));
      }, skip: skip);
    }
  }
}

Map<String, num> _difference(Uint8List a, Uint8List b) {
  expect(a.length, b.length);
  var sum = 0;
  var max = 0;
  for (var i = 0; i < a.length; i++) {
    final delta = (a[i] - b[i]).abs();
    sum += delta;
    if (delta > max) max = delta;
  }
  return {'mae': sum / a.length, 'max': max};
}

Future<String> _hash(Stream<List<int>> bytes) async =>
    (await sha256.bind(bytes).single).toString();

Future<ProcessResult> _run(
  String executable,
  List<String> args, {
  Map<String, String>? environment,
}) async {
  final process = await Process.start(
    executable,
    args,
    environment: environment,
  );
  final stdout = process.stdout.transform(utf8.decoder).join();
  final stderr = process.stderr.transform(utf8.decoder).join();
  try {
    final code = await process.exitCode.timeout(const Duration(minutes: 10));
    return ProcessResult(process.pid, code, await stdout, await stderr);
  } on TimeoutException {
    process.kill();
    await process.exitCode;
    rethrow;
  }
}

final class _DlInfo extends Struct {
  external Pointer<Utf8> filename;
  external Pointer<Void> base;
  external Pointer<Utf8> symbol;
  external Pointer<Void> address;
}

String _loadedRuntime() => using((arena) {
  final dladdr = DynamicLibrary.process()
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<_DlInfo>),
        int Function(Pointer<Void>, Pointer<_DlInfo>)
      >('dladdr');
  final info = arena<_DlInfo>();
  final symbol = StableDiffusionCalls.symbolAddress('sd_dart_ctx_create_v2');
  if (dladdr(symbol.cast(), info) == 0 || info.ref.filename == nullptr) {
    throw StateError('Could not identify the bound stable_diffusion runtime.');
  }
  return info.ref.filename.toDartString();
});
