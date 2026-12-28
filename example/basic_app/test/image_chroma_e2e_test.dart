@TestOn('vm')
@Tags(['local-only'])
@Timeout(Duration(minutes: 20))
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

const _fox =
    'a red fox sitting in autumn leaves, sunlit forest, sharp photograph';
const _cat =
    "a lovely cat holding a sign that says 'chroma.cpp', bright studio photo";
const _negative = 'low quality, blurry, deformed, watermark, text artifacts';
const _seed = 42;
const _size = 512;

const _diffusionSha =
    '086f561e371d442b82b2c3689149da75046754c62a35293932cda397fc2bf9d2';
const _encoderSha =
    '6be2b0b7e2de7cf2919340c88cb802a103a997ce46c53131cec91958c1db1af4';
const _vaeSha =
    'afc8e28272cd15db3919bacdb6918ce9c1ed22e96cb12c4d5ed0fba823529e38';
const _wrongT5Sha =
    '495fa51e204676f1a857a9fc13c4c89f3f5ba9f480b898cebca02add25e6d749';
const _nonT5Sha =
    'f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a';
const _wrongVaeSha =
    '868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3';
const _referenceRgbSha =
    '9a5bfbd482502537614b8e8505b7b8d2b01693e4de3b113b3afa429a70b72b3f';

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

Future<String> _verifiedFile(String variable, String sha) async {
  final path = Platform.environment[variable];
  expect(path, isNotNull, reason: 'Set $variable to the pinned local file.');
  expect(
    await _digest(path!),
    sha,
    reason: 'Use the pinned bytes for $variable.',
  );
  return path;
}

void _record(String event, Map<String, Object?> fields) {
  print('CHROMA $event ${jsonEncode(fields)}');
}

Future<ImageGenerationEngine> _load(String main, List<String> components) =>
    ImageGenerationEngine.load(
      ImageGenerationModel(
        ModelSource.path(main),
        components: [
          for (final path in components)
            ImageModelComponent.auto(ModelSource.path(path)),
        ],
      ),
      params: const ImageModelParams(device: ComputeDevice.gpu, threads: 2),
    );

Matcher _message<T extends LlamaException>(String fragment) =>
    isA<T>().having((error) => error.message, 'message', contains(fragment));

Future<void> _refuseLoad(
  String transformer,
  String label,
  List<String> components,
  String message,
) async {
  final watch = Stopwatch()..start();
  await expectLater(
    () async {
      try {
        final engine = await _load(transformer, components);
        await engine.dispose();
      } on LlamaModelException catch (error) {
        _record('load-refused', {
          'case': label,
          'type': error.runtimeType.toString(),
          'elapsedMs': watch.elapsedMilliseconds,
        });
        rethrow;
      }
    },
    throwsA(_message<LlamaModelException>(message)),
    reason: label,
  );
}

Future<void> _checkUnsupportedRequests(
  ImageGenerationEngine engine,
  ImageEditingPixels input,
) async {
  for (final (request, message) in <(ImageGenerationRequest, String)>[
    (ImageEditingRequest(prompt: _fox, initialImage: input), 'Image editing'),
    (
      ReferenceImageEditingRequest(
        prompt: _fox,
        recipe: ImageReferenceEditingRecipe.fluxKontext,
        references: [input],
      ),
      'not qualified for reference editing',
    ),
    (
      const HiresFixImageGenerationRequest(
        prompt: _fox,
        hiresFix: ImageHiresFix.scale(1.5),
      ),
      'not qualified for a hires fix',
    ),
    (
      const TiledImageGenerationRequest(
        prompt: _fox,
        vaeTiling: ImageVaeTiling(),
      ),
      'not qualified for VAE tiling',
    ),
    (
      const PreviewImageGenerationRequest(prompt: _fox),
      'Sampling previews are unavailable',
    ),
    (
      const SeamlessImageGenerationRequest(prompt: _fox, circularX: true),
      'not qualified for circular padding',
    ),
    (
      ControlNetImageGenerationRequest(
        prompt: _fox,
        control: ImageControlNetCondition(image: input),
      ),
      'ControlNet conditioning requires a loaded, qualified',
    ),
  ]) {
    await expectLater(
      engine.generate(request),
      throwsA(_message<LlamaUnsupportedException>(message)),
      reason: request.runtimeType.toString(),
    );
  }
  await expectLater(
    engine.generate(
      const LoraImageGenerationRequest(
        prompt: _fox,
        loras: [ImageLoraWeight('unloaded', 1)],
      ),
    ),
    throwsA(
      _message<LlamaImageGenerationException>("names the LoRA 'unloaded'"),
    ),
  );
}

void main() {
  final env = Platform.environment;
  test('Chroma1-HD Q4_K_M qualifies on macOS arm64 Metal', () async {
    expect(Abi.current(), Abi.macosArm64);
    expect(env['LLAMADART_CHROMA_DEVICE'], 'gpu');
    final transformer = await _verifiedFile(
      'LLAMADART_CHROMA_DIFFUSION',
      _diffusionSha,
    );
    final encoder = await _verifiedFile('LLAMADART_CHROMA_T5XXL', _encoderSha);
    final vae = await _verifiedFile('LLAMADART_CHROMA_VAE', _vaeSha);
    final output = env['LLAMADART_IMAGE_OUTPUT_DIR'];
    expect(output, isNotNull);
    final directory = Directory(output!)..createSync(recursive: true);

    const request = ImageGenerationRequest(
      prompt: _fox,
      negativePrompt: _negative,
      width: _size,
      height: _size,
      steps: 20,
      guidanceScale: 4,
      seed: _seed,
    );
    await _refuseLoad(transformer, 'missing encoder', [
      vae,
    ], 't5xxl for Chroma');
    await _refuseLoad(transformer, 'missing VAE', [
      encoder,
    ], 'need a vae or taesd file');
    const wrongT5 = 'LLAMADART_CHROMA_WRONG_T5';
    if (env.containsKey(wrongT5)) {
      await _refuseLoad(transformer, 'wrong T5 width', [
        await _verifiedFile(wrongT5, _wrongT5Sha),
        vae,
      ], 'has width 512, but this Chroma model requires width 4096');
    }
    const wrongVae = 'LLAMADART_CHROMA_MISMATCHED_DECODER';
    if (env.containsKey(wrongVae)) {
      await _refuseLoad(transformer, 'wrong decoder latent channels', [
        encoder,
        await _verifiedFile(wrongVae, _wrongVaeSha),
      ], 'decodes 32-channel latents');
    }
    const nonT5 = 'LLAMADART_CHROMA_NON_T5_ENCODER';
    if (env.containsKey(nonT5)) {
      final other = await _load(transformer, [
        await _verifiedFile(nonT5, _nonT5Sha),
        vae,
      ]);
      try {
        await expectLater(
          other.generateImage(request),
          throwsA(
            _message<LlamaInferenceException>(
              'stable-diffusion.cpp could not generate the image',
            ),
          ),
        );
        _record('generation-refused', {
          'case': 'non-T5-only encoder',
          'type': 'LlamaInferenceException',
        });
      } finally {
        await other.dispose();
      }
    }

    final watch = Stopwatch()..start();
    final engine = await _load(encoder, [vae, transformer]);
    final loadMs = watch.elapsedMilliseconds;
    addTearDown(engine.dispose);
    final caps = await engine.capabilities;
    expect(engine.roles.map((role, source) => MapEntry(role, source.path)), {
      ImageModelRole.diffusionModel: transformer,
      ImageModelRole.t5xxl: encoder,
      ImageModelRole.vae: vae,
    });
    expect(caps.modelVersion, 'Chroma');
    expect(caps.backendName, startsWith('MTL'));
    expect(caps.isSupported, isTrue);
    expect(caps.supportsCancellation, isTrue);
    expect(caps.supportsImageEditing, isFalse);
    expect(caps.supportsReferenceImageEditing, isFalse);
    expect(caps.supportsHiresFix, isFalse);
    expect(caps.supportsControlNet, isFalse);
    expect(caps.supportsLoras, isFalse);
    expect(caps.supportsSamplingPreviews, isFalse);
    _record('load', {
      'family': caps.modelVersion,
      'backend': caps.backendName,
      'devices': caps.deviceNames,
      'loadMs': loadMs,
      'stagedRuntimeSha256': await _digest(_runtimePath()),
      'maxRssBytes': ProcessInfo.maxRss,
    });

    Future<(GeneratedImage, Uint8List)> render(
      ImageGenerationEngine current,
      String label,
      ImageGenerationRequest input,
    ) async {
      final result = await current.generateImage(input);
      final image = result.images.single;
      expect(result.seed, _seed);
      expect(
        (image.width, image.height, image.channels),
        (input.width, input.height, 3),
      );
      expect(image.pixels, hasLength(image.width * image.height * 3));
      expect(image.pixels.toSet(), hasLength(greaterThan(64)));
      expect(
        Iterable<int>.generate(
          image.pixels.length - 3,
          (i) => i + 3,
        ).any((i) => image.pixels[i] != image.pixels[i % 3]),
        isTrue,
        reason: 'At least one channel must vary across pixels.',
      );
      final png = image.toPng();
      File('${directory.path}/$label.png').writeAsBytesSync(png);
      _record('image', {
        'image': label,
        'width': image.width,
        'height': image.height,
        'steps': input.steps,
        'imageMs': result.elapsed.inMilliseconds,
        'rgbSha256': sha256.convert(image.pixels).toString(),
        'pngSha256': sha256.convert(png).toString(),
        'maxRssBytes': ProcessInfo.maxRss,
      });
      return (image, png);
    }

    final (first, firstPng) = await render(engine, 'fox', request);
    expect(sha256.convert(first.pixels).toString(), _referenceRgbSha);
    final (_, repeatPng) = await render(engine, 'fox-repeat', request);
    expect(repeatPng, firstPng);
    await render(
      engine,
      'cat-sign',
      const ImageGenerationRequest(
        prompt: _cat,
        negativePrompt: _negative,
        width: _size,
        height: _size,
        steps: 20,
        guidanceScale: 4,
        seed: _seed,
      ),
    );
    await render(
      engine,
      'fox-520x512',
      const ImageGenerationRequest(
        prompt: _fox,
        negativePrompt: _negative,
        width: 520,
        height: _size,
        steps: 10,
        guidanceScale: 4,
        seed: _seed,
      ),
    );

    final cancel = Stopwatch()..start();
    final task = await engine.generate(request);
    int? cancelledAtStep;
    await for (final event in task.events) {
      if (event case ImageGenerationProgressEvent(
        phase: ImageGenerationPhase.sampling,
        :final step,
      ) when step >= 2 && cancelledAtStep == null) {
        cancelledAtStep = step;
        task.cancel();
      }
    }
    expect(cancelledAtStep, isNotNull);
    expect((await task.done).state, ImageGenerationCompletionState.cancelled);
    _record('cancel', {
      'step': cancelledAtStep,
      'elapsedMs': cancel.elapsedMilliseconds,
    });
    final (_, reusedPng) = await render(engine, 'fox-after-cancel', request);
    expect(reusedPng, firstPng);

    await _checkUnsupportedRequests(
      engine,
      ImageEditingPixels.rgb(width: _size, height: _size, pixels: first.pixels),
    );
    await engine.dispose();

    watch.reset();
    final reloaded = await _load(transformer, [encoder, vae]);
    _record('reload', {'loadMs': watch.elapsedMilliseconds});
    try {
      final (_, reloadedPng) = await render(reloaded, 'fox-reloaded', request);
      expect(reloadedPng, firstPng);
    } finally {
      await reloaded.dispose();
    }
    _record('completed', {'maxRssBytes': ProcessInfo.maxRss});
  });
}
