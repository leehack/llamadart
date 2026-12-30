@TestOn('vm')
@Tags(['local-only'])
@Timeout(Duration(minutes: 15))
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
// ignore: implementation_imports
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_calls.dart';
import 'package:test/test.dart';

const _side = 512;
const _seed = 42;
const _runtimeSha =
    '4350a653e6677a0f0a077aa817a2f9624b4bab0e853ff05df99a662aaea341dc';
const _editPrompt =
    'Change the red circle to blue. Keep the gray background and the dark bar.';
const _orderPrompt =
    'Place the shape from the first image on the left side and the shape from '
    'the second image on the right side, side by side on a white background.';
const _recipe = ImageReferenceEditingRecipe.flux2Klein;
const _plain = ImageGenerationRequest(
  prompt: _editPrompt,
  width: _side,
  height: _side,
  seed: _seed,
  steps: 4,
  guidanceScale: 1,
);

final class _DlInfo extends Struct {
  external Pointer<Utf8> filename;
  external Pointer<Void> base;
  external Pointer<Utf8> symbol;
  external Pointer<Void> address;
}

String _loadedRuntime() {
  final dladdr = DynamicLibrary.process()
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<_DlInfo>),
        int Function(Pointer<Void>, Pointer<_DlInfo>)
      >('dladdr');
  return using((arena) {
    final info = arena<_DlInfo>();
    final address = StableDiffusionCalls.symbolAddress(
      'sd_dart_generate_image_v2',
    );
    if (dladdr(address.cast(), info) == 0 || info.ref.filename == nullptr) {
      throw StateError('Cannot identify the loaded stable_diffusion library.');
    }
    return info.ref.filename.toDartString();
  });
}

Future<String> _digest(String path) async =>
    (await sha256.bind(File(path).openRead()).single).toString();

// The SDK rewrites LC_ID_DYLIB and re-signs its copy. These offsets in the
// pinned Mach-O bracket the sections and link data after the load commands
// and before LC_CODE_SIGNATURE.
Future<Digest> _runtimePayload(String path) =>
    sha256.bind(File(path).openRead(4096, 76564800)).single;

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

ImageEditingPixels _fixture((int, int, int) Function(int, int) color) {
  final pixels = Uint8List(_side * _side * 3);
  for (var y = 0; y < _side; y++) {
    for (var x = 0; x < _side; x++) {
      final (r, g, b) = color(x, y);
      final i = (y * _side + x) * 3;
      pixels[i] = r;
      pixels[i + 1] = g;
      pixels[i + 2] = b;
    }
  }
  return ImageEditingPixels.rgb(width: _side, height: _side, pixels: pixels);
}

int _square(int x) => x * x;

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
  ImageGenerationRequest request,
) async {
  final result = await engine.generateImage(request);
  final image = result.images.single;
  expect((image.width, image.height, image.channels), (_side, _side, 3));
  expect(result.seed, _seed);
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

void main() {
  test(
    'FLUX.2 klein 4B reference editing qualifies on macOS arm64 Metal',
    () async {
      expect(Abi.current(), Abi.macosArm64);
      final model = _required('LLAMADART_FLUX2_KLEIN_MODEL');
      final llm = _required('LLAMADART_FLUX2_KLEIN_LLM');
      final vae = _required('LLAMADART_FLUX2_KLEIN_VAE');
      final bundle = _required('LLAMADART_FLUX2_KLEIN_REFERENCE_BUNDLE');
      for (final (path, digest) in [
        (
          model,
          'd1023499ef3f2f82ff7c50e6778495195c1b6cc34835741778868428111f9ff4',
        ),
        (
          llm,
          'f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a',
        ),
        (
          vae,
          '868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3',
        ),
        ('$bundle/lib/libstable-diffusion.dylib', _runtimeSha),
      ]) {
        expect(
          await _digest(path),
          digest,
          reason: 'Use the pinned model and runtime bytes.',
        );
      }
      final loadedRuntime = _loadedRuntime();
      expect(
        await _runtimePayload(loadedRuntime),
        await _runtimePayload('$bundle/lib/libstable-diffusion.dylib'),
        reason: 'Dart and the C oracle must load the same Mach-O payload.',
      );
      final loadedRuntimeSha = await _digest(loadedRuntime);

      final scratch = await Directory.systemTemp.createTemp(
        'flux2-klein-reference-',
      );
      addTearDown(() => scratch.delete(recursive: true));
      final circle = _fixture((x, y) {
        if (_square(x - 256) + _square(y - 224) <= _square(120)) {
          return (200, 30, 30);
        }
        if (x >= 64 && x < 448 && y >= 432 && y < 464) return (40, 40, 40);
        return (225, 225, 225);
      });
      final red = _fixture(
        (x, y) => _square(x - 256) + _square(y - 256) <= _square(128)
            ? (215, 30, 30)
            : (240, 240, 240),
      );
      final blue = _fixture(
        (x, y) => x >= 128 && x < 384 && y >= 128 && y < 384
            ? (25, 65, 220)
            : (240, 240, 240),
      );
      final stripes = _fixture(
        (x, _) => x ~/ 32 % 2 == 0 ? (30, 175, 45) : (240, 240, 240),
      );
      final diamond = _fixture(
        (x, y) => (x - 256).abs() + (y - 256).abs() <= 512 ~/ 3
            ? (235, 210, 30)
            : (30, 30, 40),
      );
      for (final (name, pixels) in [
        ('circle-bar', circle),
        ('red', red),
        ('blue', blue),
      ]) {
        await File('${scratch.path}/$name.rgb').writeAsBytes(pixels.pixels);
      }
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
        _editPrompt,
        _orderPrompt,
      ]);
      expect(native.exitCode, 0, reason: '${native.stdout}\n${native.stderr}');
      print(native.stdout);

      Future<ImageGenerationEngine> load(
        String decoder,
        ComputeDevice device,
      ) => ImageGenerationEngine.load(
        ImageGenerationModel(
          ModelSource.path(model),
          components: [
            ImageModelComponent.auto(ModelSource.path(llm)),
            ImageModelComponent.auto(ModelSource.path(decoder)),
          ],
        ),
        params: ImageModelParams(device: device, threads: 2),
      );

      final one = _edit(_editPrompt, [circle]);
      final engine = await load(vae, ComputeDevice.gpu);
      late Uint8List edit;
      try {
        final caps = await engine.capabilities;
        expect(caps.backendName, 'MTL0');
        expect(caps.modelVersion, 'Flux.2 klein');
        expect(caps.supportsReferenceImageEditing, isTrue);
        expect(caps.supportedReferenceEditingRecipes, {_recipe});
        _record('runtime', {
          'dylibSha256': _runtimeSha,
          'dartStagedDylibSha256': loadedRuntimeSha,
          'backend': caps.backendName,
          'devices': caps.deviceNames,
          'model': caps.modelVersion,
        });

        final plain = await _render(engine, 'plain', _plain);
        edit = await _render(engine, 'one', one);
        final oracleOne = await File(
          '${scratch.path}/oracle-one.rgb',
        ).readAsBytes();
        expect(
          _mad(edit, oracleOne),
          0,
          reason: 'Single-reference C RGB parity',
        );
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
        expect(_mad(edit, await _render(engine, 'repeat', one)), 0);

        final ab = await _render(
          engine,
          'two',
          _edit(_orderPrompt, [red, blue]),
        );
        final oracleTwo = await File(
          '${scratch.path}/oracle-two.rgb',
        ).readAsBytes();
        expect(_mad(ab, oracleTwo), 0, reason: 'Two-reference C RGB parity');
        final ba = await _render(
          engine,
          'two reversed',
          _edit(_orderPrompt, [blue, red]),
        );
        final a = await _render(
          engine,
          'first only',
          _edit(_orderPrompt, [red]),
        );
        final b = await _render(
          engine,
          'second only',
          _edit(_orderPrompt, [blue]),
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

        const collage =
            'Combine the red circle, blue square, green stripes, and yellow diamond into one collage.';
        await _render(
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
          _edit(_editPrompt, [
            circle,
          ], recipe: ImageReferenceEditingRecipe.fluxKontext),
          'FLUX.1 Kontext',
        );
        expect(
          _mad(plain, await _render(engine, 'plain after edits', _plain)),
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
        expect(_mad(edit, await _render(engine, 'reuse after cancel', one)), 0);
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
        expect(_mad(edit, await _render(reloaded, 'reload', one)), 0);
      } finally {
        await reloaded.dispose();
      }

      final cpu = await load(vae, ComputeDevice.cpu);
      try {
        final caps = await cpu.capabilities;
        expect(caps.backendName, 'CPU');
        expect(caps.supportsReferenceImageEditing, isFalse);
        expect(caps.supportedReferenceEditingRecipes, isEmpty);
        await _refuse(cpu, one, 'requires macOS arm64 Metal');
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
        'decoderOnly': await _digest(decoder),
        'kontext': true,
        'five': true,
      });
    },
  );
}
