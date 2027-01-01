@TestOn('vm')
@Tags(['local-only'])
@Timeout(Duration(minutes: 35))
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import 'fixtures/image_flux2_klein_reference_inputs.dart';
import 'fixtures/image_recipe_parity.dart';

const _side = 512;
const _seed = 42;
const _recipe = ImageReferenceEditingRecipe.flux2Klein;
const _plain = ImageGenerationRequest(
  prompt: kleinEditPrompt,
  width: _side,
  height: _side,
  seed: _seed,
  steps: 4,
  guidanceScale: 1,
);

String _required(String name) {
  final value = Platform.environment[name];
  if (value == null || value.isEmpty) {
    throw StateError('Set $name before running this qualification.');
  }
  return value;
}

void _record(String name, Map<String, Object?> fields) {
  print('FLUX2_KLEIN_REFERENCE $name ${jsonEncode(fields)}');
}

ReferenceImageEditingRequest _edit(
  String prompt,
  List<ImageEditingPixels> refs, {
  ImageReferenceEditingRecipe recipe = _recipe,
}) => ReferenceImageEditingRequest(
  prompt: prompt,
  recipe: recipe,
  references: refs,
  steps: 4,
  guidanceScale: 1,
  seed: _seed,
);

double _mad(
  Uint8List a,
  Uint8List b, {
  int x0 = 0,
  int x1 = _side,
  int y0 = 0,
  int y1 = _side,
}) {
  expect(a.length, b.length);
  var difference = 0;
  for (var y = y0; y < y1; y++) {
    for (var i = (y * _side + x0) * 3; i < (y * _side + x1) * 3; i++) {
      difference += (a[i] - b[i]).abs();
    }
  }
  return difference / ((x1 - x0) * (y1 - y0) * 3);
}

double _redMinusBlue(Uint8List pixels, int x0, int x1, int y0, int y1) {
  var difference = 0;
  for (var y = y0; y < y1; y++) {
    for (var x = x0; x < x1; x++) {
      final i = (y * _side + x) * 3;
      difference += pixels[i] - pixels[i + 2];
    }
  }
  return difference / ((x1 - x0) * (y1 - y0));
}

Future<Uint8List> _render(
  ImageGenerationEngine engine,
  String label,
  ImageGenerationRequest request, {
  int side = _side,
  Directory? output,
}) async {
  final result = await engine.generateImage(request);
  final image = result.images.single;
  expect((image.width, image.height, image.channels), (side, side, 3));
  expect(result.seed, _seed);
  if (output != null) {
    final name = label.replaceAll(' ', '-');
    await File('${output.path}/$name.png').writeAsBytes(image.toPng());
  }
  _record(label, {
    'milliseconds': result.elapsed.inMilliseconds,
    'peakRssBytes': ProcessInfo.maxRss,
    'rgbSha256': sha256.convert(image.pixels).toString(),
  });
  return image.pixels;
}

Future<void> _refuse(
  ImageGenerationEngine engine,
  ReferenceImageEditingRequest request,
  String message,
) => expectLater(
  engine.generate(request),
  throwsA(
    isA<LlamaUnsupportedException>().having(
      (error) => error.message,
      'message',
      contains(message),
    ),
  ),
);

// Keep the real decoder weights and their canonical names while removing
// every encoder tensor, so the refusal exercises the missing encoder alone.
Future<String> _withoutEncoder(String vae, Directory scratch) async {
  final source = File(vae);
  final input = await source.open();
  final int payloadStart;
  final Map<String, dynamic> header;
  try {
    final size = ByteData.sublistView(
      await input.read(8),
    ).getUint64(0, Endian.little);
    header =
        jsonDecode(utf8.decode(await input.read(size))) as Map<String, dynamic>;
    payloadStart = size + 8;
  } finally {
    await input.close();
  }
  final ranges = <(int, int)>[];
  final decoder = <String, Object?>{};
  var end = 0;
  for (final MapEntry(:key, :value) in header.entries) {
    if (key.startsWith('encoder.')) continue;
    if (key == '__metadata__') {
      decoder[key] = value;
      continue;
    }
    final descriptor = value as Map<String, dynamic>;
    final offsets = (descriptor['data_offsets'] as List).cast<int>();
    ranges.add((payloadStart + offsets[0], payloadStart + offsets[1]));
    final start = end;
    end += offsets[1] - offsets[0];
    decoder[key] = {
      ...descriptor,
      'data_offsets': [start, end],
    };
  }
  final json = utf8.encode(jsonEncode(decoder));
  final padding = (8 - json.length % 8) % 8;
  final file = File('${scratch.path}/decoder-only.safetensors');
  final out = file.openWrite();
  try {
    final size = ByteData(8)
      ..setUint64(0, json.length + padding, Endian.little);
    out.add(size.buffer.asUint8List());
    out.add(json);
    out.add(List.filled(padding, 0x20));
    for (final (start, end) in ranges) {
      await out.addStream(source.openRead(start, end));
    }
  } finally {
    await out.close();
  }
  return file.path;
}

Future<(String, String, String)> _weights() async {
  final model = _required('LLAMADART_FLUX2_KLEIN_MODEL');
  final llm = _required('LLAMADART_FLUX2_KLEIN_LLM');
  final vae = _required('LLAMADART_FLUX2_KLEIN_VAE');
  for (final (path, digest) in [
    (model, 'd1023499ef3f2f82ff7c50e6778495195c1b6cc34835741778868428111f9ff4'),
    (llm, 'f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a'),
    (vae, '868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3'),
  ]) {
    expect(
      await fileSha256(path),
      digest,
      reason: 'Use the pinned model bytes.',
    );
  }
  return (model, llm, vae);
}

Future<ImageGenerationEngine> _load(
  String model,
  String llm,
  String vae,
  ComputeDevice device, {
  bool? flashAttention,
}) => ImageGenerationEngine.load(
  ImageGenerationModel(
    ModelSource.path(model),
    components: [
      ImageModelComponent.auto(ModelSource.path(llm)),
      ImageModelComponent.auto(ModelSource.path(vae)),
    ],
  ),
  params: ImageModelParams(
    device: device,
    threads: 2,
    flashAttention: flashAttention,
  ),
);

void main() {
  test(
    'FLUX.2 klein 4B reference editing matches the native reference',
    () async {
      final env = Platform.environment;
      final device = env['LLAMADART_FLUX2_KLEIN_REFERENCE_DEVICE'] ?? 'metal';
      final vulkan = device == 'vulkan';
      expect(device, isIn(['metal', 'vulkan']));
      expect(
        Abi.current(),
        isIn(vulkan ? [Abi.linuxX64, Abi.windowsX64] : [Abi.macosArm64]),
      );
      final (model, llm, vae) = await _weights();
      final bundle = vulkan
          ? null
          : _required('LLAMADART_FLUX2_KLEIN_REFERENCE_BUNDLE');
      final loadedRuntimeSha = await verifyImageRecipeRuntime(
        vulkan: vulkan,
        bundle: bundle,
      );
      final outputPath = env['LLAMADART_IMAGE_OUTPUT_DIR'];
      final output = outputPath == null
          ? null
          : await Directory(outputPath).create(recursive: true);

      final scratch = await Directory.systemTemp.createTemp(
        'flux2-klein-reference-',
      );
      addTearDown(() => scratch.delete(recursive: true));
      final inputs = kleinOracleInputs();
      final circle = inputs['circle-bar']!;
      final red = inputs['red']!;
      final blue = inputs['blue']!;
      final stripes = kleinFixture(
        (x, _) => x ~/ 32 % 2 == 0 ? (30, 175, 45) : (240, 240, 240),
      );
      final diamond = kleinFixture(
        (x, y) => (x - 256).abs() + (y - 256).abs() <= 512 ~/ 3
            ? (235, 210, 30)
            : (30, 30, 40),
      );
      final nativeDirectory = vulkan
          ? Directory(_required('LLAMADART_FLUX2_KLEIN_REFERENCE_NATIVE_DIR'))
          : scratch;
      for (final MapEntry(:key, :value) in inputs.entries) {
        if (vulkan) {
          expect(
            await readRecipeRgb(nativeDirectory, key, _side),
            value.pixels,
            reason: key,
          );
        } else {
          await File('${scratch.path}/$key.rgb').writeAsBytes(value.pixels);
        }
      }
      if (!vulkan) {
        final oracle = '${scratch.path}/reference';
        final compile = await Process.run('clang++', [
          '-std=c++17',
          '-O2',
          '-Wall',
          '-Wextra',
          '-Werror',
          'test/fixtures/image_flux2_klein_reference_native_reference.cpp',
          '-I$bundle/include',
          '$bundle/lib/libstable-diffusion.dylib',
          '-Wl,-rpath,$bundle/lib',
          '-o',
          oracle,
        ]);
        expect(
          compile.exitCode,
          0,
          reason: '${compile.stdout}\n${compile.stderr}',
        );
        final native = await Process.run(oracle, [
          model,
          llm,
          vae,
          scratch.path,
          kleinEditPrompt,
          kleinOrderPrompt,
        ]);
        expect(
          native.exitCode,
          0,
          reason: '${native.stdout}\n${native.stderr}',
        );
        print(native.stdout);
      }

      final oracleOne = await readRecipeRgb(
        nativeDirectory,
        'oracle-one',
        _side,
      );
      final oracleTwo = await readRecipeRgb(
        nativeDirectory,
        'oracle-two',
        _side,
      );

      Future<ImageGenerationEngine> load(
        String decoder,
        ComputeDevice device, {
        bool? flashAttention,
      }) => _load(model, llm, decoder, device, flashAttention: flashAttention);

      Future<Uint8List> render(
        ImageGenerationEngine engine,
        String label,
        ImageGenerationRequest request,
      ) => _render(engine, label, request, output: output);

      void compare(
        Uint8List actual,
        Uint8List oracle,
        String label, {
        List<Uint8List> unedited = const [],
      }) {
        if (!vulkan) {
          expect(_mad(actual, oracle), 0, reason: label);
          return;
        }
        final parity = expectVulkanRecipeParity(
          actual: actual,
          oracle: oracle,
          side: _side,
          label: label,
          unedited: unedited,
        );
        _record('C RGB parity', {
          'case': label,
          'mae': parity.mae,
          'worstTileMae': parity.worstTileMae,
          'oracleSha256': sha256.convert(oracle).toString(),
        });
      }

      final one = _edit(kleinEditPrompt, [circle]);
      final engine = await load(vae, ComputeDevice.gpu);
      late Uint8List edit;
      late Uint8List plain;
      late String? backendName;
      try {
        final caps = await engine.capabilities;
        backendName = caps.backendName;
        expect(caps.backendName, vulkan ? startsWith('Vulkan') : 'MTL0');
        expect(caps.modelVersion, 'Flux.2 klein');
        expect(caps.supportsReferenceImageEditing, isTrue);
        expect(caps.supportedReferenceEditingRecipes, {_recipe});
        _record('runtime', {
          'stagedRuntimeSha256': loadedRuntimeSha,
          'backend': caps.backendName,
          'devices': caps.deviceNames,
          'model': caps.modelVersion,
        });

        plain = await render(engine, 'plain', _plain);
        edit = await render(engine, 'one', one);
        compare(edit, oracleOne, 'one', unedited: [plain, circle.pixels]);
        final circleBlue = -_redMinusBlue(edit, 200, 312, 168, 280);
        final barMad = _mad(
          edit,
          circle.pixels,
          x0: 128,
          x1: 384,
          y0: 438,
          y1: 458,
        );
        final grayMad = _mad(
          edit,
          circle.pixels,
          x0: 32,
          x1: 128,
          y0: 32,
          y1: 128,
        );
        final plainMad = _mad(edit, plain);
        _record('edit metrics', {
          'blueMinusRed': circleBlue,
          'barMad': barMad,
          'grayMad': grayMad,
          'plainMad': plainMad,
        });
        expect(circleBlue, greaterThan(100));
        expect(barMad, lessThan(10));
        expect(grayMad, lessThan(10));
        expect(plainMad, greaterThan(40));
        expect(_mad(edit, await render(engine, 'repeat', one)), 0);

        final ab = await render(
          engine,
          'two',
          _edit(kleinOrderPrompt, [red, blue]),
        );
        compare(
          ab,
          oracleTwo,
          'two',
          unedited: [plain, red.pixels, blue.pixels],
        );
        final ba = await render(
          engine,
          'two reversed',
          _edit(kleinOrderPrompt, [blue, red]),
        );
        final a = await render(
          engine,
          'first only',
          _edit(kleinOrderPrompt, [red]),
        );
        final b = await render(
          engine,
          'second only',
          _edit(kleinOrderPrompt, [blue]),
        );
        final left = _redMinusBlue(ab, 0, 256, 128, 384);
        final right = -_redMinusBlue(ab, 256, 512, 128, 384);
        final reversed = _mad(ab, ba);
        final aMad = _mad(ab, a);
        final bMad = _mad(ab, b);
        _record('order metrics', {
          'leftRedMinusBlue': left,
          'rightBlueMinusRed': right,
          'reversedMad': reversed,
          'firstOnlyMad': aMad,
          'secondOnlyMad': bMad,
        });
        expect(left, greaterThan(40));
        expect(right, greaterThan(40));
        expect(
          reversed,
          greaterThan(10),
          reason: 'Reversing references must change RGB output.',
        );
        expect(aMad, greaterThan(0));
        expect(bMad, greaterThan(0));

        if (vulkan) {
          await render(
            engine,
            'three',
            _edit(kleinOrderPrompt, [red, blue, stripes]),
          );
        }
        const collage =
            'Combine the red circle, blue square, green stripes, and yellow diamond into one collage.';
        await render(
          engine,
          'four',
          _edit(collage, [circle, blue, stripes, diamond]),
        );
        await _refuse(
          engine,
          _edit(collage, [circle, blue, stripes, diamond, red]),
          'at most 4',
        );
        await _refuse(
          engine,
          _edit(kleinEditPrompt, [
            circle,
          ], recipe: ImageReferenceEditingRecipe.fluxKontext),
          'FLUX.1 Kontext',
        );
        expect(
          _mad(plain, await render(engine, 'plain after edits', _plain)),
          0,
        );

        final active = await engine.generate(one);
        var cancelledDuringSampling = false;
        await for (final event in active.events) {
          if (!cancelledDuringSampling &&
              event is ImageGenerationProgressEvent &&
              event.phase == ImageGenerationPhase.sampling &&
              event.step == 1) {
            cancelledDuringSampling = true;
            active.cancel();
          }
          expect(event, isNot(isA<ImageGenerationFinalEvent>()));
        }
        final completion = await active.done;
        expect(cancelledDuringSampling, isTrue);
        expect(completion.state, ImageGenerationCompletionState.cancelled);
        expect(completion.result, isNull);
        expect(_mad(edit, await render(engine, 'reuse after cancel', one)), 0);
      } finally {
        await engine.dispose();
      }
      expect(
        (await engine.capabilities).supportedReferenceEditingRecipes,
        isEmpty,
      );

      final reloaded = await load(vae, ComputeDevice.gpu);
      try {
        expect((await reloaded.capabilities).supportedReferenceEditingRecipes, {
          _recipe,
        });
        expect(_mad(edit, await render(reloaded, 'reload', one)), 0);
      } finally {
        await reloaded.dispose();
      }

      if (vulkan) {
        final control = await load(
          vae,
          ComputeDevice.gpu,
          flashAttention: false,
        );
        try {
          expect((await control.capabilities).backendName, backendName);
          final regular = await render(control, 'one-flash-off', one);
          compare(
            regular,
            oracleOne,
            'one-flash-off',
            unedited: [plain, circle.pixels],
          );
        } finally {
          await control.dispose();
        }
      }

      final cpu = await load(vae, ComputeDevice.cpu);
      try {
        final caps = await cpu.capabilities;
        expect(caps.backendName, 'CPU');
        expect(caps.supportsReferenceImageEditing, isFalse);
        expect(caps.supportedReferenceEditingRecipes, isEmpty);
        await _refuse(cpu, one, 'FLUX.2 klein 4B reference editing requires');
      } finally {
        await cpu.dispose();
      }

      final decoder = await _withoutEncoder(vae, scratch);
      await expectLater(
        load(decoder, ComputeDevice.gpu),
        throwsA(
          isA<LlamaModelException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('first_stage_model.encoder.'),
              contains('not in model metadata'),
            ),
          ),
        ),
      );
      _record('refusals', {
        'cpu': true,
        'decoderOnly': await fileSha256(decoder),
        'kontext': true,
        'five': true,
      });
    },
  );

  test('FLUX.2 klein 1024 Vulkan timing', () async {
    expect(Abi.current(), Abi.linuxX64);
    expect(
      Platform.environment['LLAMADART_FLUX2_KLEIN_REFERENCE_DEVICE'],
      'vulkan',
    );
    final runtime = await verifyImageRecipeRuntime(vulkan: true);
    final (model, llm, vae) = await _weights();
    final engine = await _load(model, llm, vae, ComputeDevice.gpu);
    addTearDown(engine.dispose);
    final caps = await engine.capabilities;
    expect(caps.backendName, startsWith('Vulkan'));
    _record('1024 runtime', {
      'backend': caps.backendName,
      'stagedRuntimeSha256': runtime,
    });
    final output = await Directory(
      _required('LLAMADART_IMAGE_OUTPUT_DIR'),
    ).create(recursive: true);
    await _render(
      engine,
      '1024 one reference',
      _edit(kleinEditPrompt, [kleinLargeCircleBar()]),
      side: 1024,
      output: output,
    );
  }, skip: Platform.environment['LLAMADART_FLUX2_KLEIN_TIMING_1024'] != '1');
}
