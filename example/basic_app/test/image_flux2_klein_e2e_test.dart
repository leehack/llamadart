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

const _prompt =
    'a red fox sitting in autumn leaves, sunlit forest, sharp photograph';
const _size = 512;
const _seed = 42;
const _recipes = {
  'distilled': (
    'd1023499ef3f2f82ff7c50e6778495195c1b6cc34835741778868428111f9ff4',
    4,
    1.0,
  ),
  'base': (
    'c3a2854510677b7aa37dd7547d908c54889a76c6d6aa3ffe902fcaa092d1328b',
    20,
    4.0,
  ),
};
const _encoderSha =
    'f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a';
const _vaeSha =
    '868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3';
const _wrongEncoderSha =
    'b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897';
const _decoderOnlySha =
    'ad783347747561d974f347f1b7377ebca15330621ace6a2e3f8dfaa83f5c211f';
const _optionalWeights = {
  'OTHER_LLM':
      'c53fe6626c7165ebfd8de5db22edc3f719b813da001e662bc5cb453f2540a076',
  'WRONG_VAE':
      'afc8e28272cd15db3919bacdb6918ce9c1ed22e96cb12c4d5ed0fba823529e38',
  'WRONG_TAESD':
      'db169d69145ec4ff064e49d99c95fa05d3eb04ee453de35824a6d0f325513549',
  'SMALL_DECODER':
      'ea4273f02d1fafbf8e1d1c2cf6018ed8748652eb0bf34f2dd91171f16f15ab62',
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

Future<String> _verifiedFile(String? path, String sha, String role) async {
  expect(path, isNotNull, reason: 'Set the local $role path.');
  expect(await _digest(path!), sha, reason: 'Use the pinned bytes for $role.');
  return path;
}

void _record(String event, Map<String, Object?> fields) {
  print('FLUX2_KLEIN $event ${jsonEncode(fields)}');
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

Future<void> _refuseLoad(
  String variant,
  String transformer,
  String label,
  List<String> components,
  List<String> fragments,
) async {
  await expectLater(
    () async {
      try {
        final engine = await _load(transformer, components);
        await engine.dispose();
      } on LlamaModelException catch (error) {
        _record('load-refused', {
          'variant': variant,
          'case': label,
          'type': error.runtimeType.toString(),
        });
        rethrow;
      }
    },
    throwsA(
      isA<LlamaModelException>().having(
        (error) => error.message,
        'message',
        allOf([for (final fragment in fragments) contains(fragment)]),
      ),
    ),
    reason: label,
  );
}

Future<void> _checkUnsupportedRequests(
  ImageGenerationEngine engine,
  ImageEditingPixels input,
) async {
  for (final request in <ImageGenerationRequest>[
    ImageEditingRequest(prompt: _prompt, initialImage: input),
    ReferenceImageEditingRequest(
      prompt: _prompt,
      recipe: ImageReferenceEditingRecipe.fluxKontext,
      references: [input],
    ),
    const HiresFixImageGenerationRequest(
      prompt: _prompt,
      hiresFix: ImageHiresFix.scale(1.5),
    ),
    const TiledImageGenerationRequest(
      prompt: _prompt,
      vaeTiling: ImageVaeTiling(),
    ),
    const PreviewImageGenerationRequest(prompt: _prompt),
    const SeamlessImageGenerationRequest(prompt: _prompt, circularX: true),
    ControlNetImageGenerationRequest(
      prompt: _prompt,
      control: ImageControlNetCondition(image: input),
    ),
  ]) {
    await expectLater(
      engine.generate(request),
      throwsA(isA<LlamaUnsupportedException>()),
      reason: request.runtimeType.toString(),
    );
  }
  await expectLater(
    engine.generate(
      const LoraImageGenerationRequest(
        prompt: _prompt,
        loras: [ImageLoraWeight('unloaded', 1)],
      ),
    ),
    throwsA(isA<LlamaImageGenerationException>()),
  );
  await expectLater(
    engine.generate(
      const ImageGenerationRequest(prompt: _prompt, width: 520, height: 520),
    ),
    throwsA(
      isA<LlamaImageGenerationException>().having(
        (error) => error.message,
        'message',
        contains('multiples of 16'),
      ),
    ),
  );
}

void main() {
  final env = Platform.environment;
  final variant = env['LLAMADART_FLUX2_KLEIN_VARIANT'];
  final recipe = _recipes[variant];
  late final String transformer;
  late final String encoder;
  setUpAll(() async {
    expect(Abi.current(), Abi.macosArm64);
    expect(recipe, isNotNull, reason: 'Run the image-flux2-klein scenario.');
    transformer = await _verifiedFile(
      env['LLAMADART_FLUX2_KLEIN_MODEL'],
      recipe!.$1,
      'transformer',
    );
    encoder = await _verifiedFile(
      env['LLAMADART_FLUX2_KLEIN_LLM'],
      _encoderSha,
      'text encoder',
    );
  });

  final decoderOnly = env['LLAMADART_FLUX2_KLEIN_DECODER_ONLY'];
  if (variant == 'distilled' && decoderOnly != null) {
    test('FLUX.2 klein refuses the decoder-only VAE export', () async {
      final decoder = await _verifiedFile(
        decoderOnly,
        _decoderOnlySha,
        'decoder-only VAE',
      );
      await _refuseLoad(
        variant!,
        transformer,
        'decoder-only export',
        [encoder, decoder],
        ['not a known image-model file (no known image-model tensor names)'],
      );
    });
  }

  test('FLUX.2 klein 4B $variant qualifies on macOS arm64 Metal', () async {
    final (modelSha, steps, guidance) = recipe!;
    final vae = await _verifiedFile(
      env['LLAMADART_FLUX2_KLEIN_VAE'],
      _vaeSha,
      'VAE',
    );
    final wrongEncoder = await _verifiedFile(
      env['LLAMADART_FLUX2_KLEIN_WRONG_LLM'],
      _wrongEncoderSha,
      'wrong-width text encoder',
    );
    final optional = <String, String>{};
    if (variant == 'distilled') {
      for (final MapEntry(key: key, value: sha) in _optionalWeights.entries) {
        if (env['LLAMADART_FLUX2_KLEIN_$key'] case final path?) {
          optional[key] = await _verifiedFile(path, sha, key);
        }
      }
    }
    final output = env['LLAMADART_IMAGE_OUTPUT_DIR'];
    expect(output, isNotNull);
    final directory = Directory(output!)..createSync(recursive: true);
    final request = ImageGenerationRequest(
      prompt: _prompt,
      width: _size,
      height: _size,
      steps: steps,
      guidanceScale: guidance,
      seed: _seed,
    );

    await _refuseLoad(
      variant!,
      transformer,
      'wrong width',
      [wrongEncoder, vae],
      ['2048', '2560', 'FLUX.2 klein'],
    );
    final watch = Stopwatch()..start();
    final engine = await _load(encoder, [vae, transformer]);
    watch.stop();
    addTearDown(engine.dispose);
    final caps = await engine.capabilities;
    _record('load', {
      'variant': variant,
      'family': caps.modelVersion,
      'backend': caps.backendName,
      'devices': caps.deviceNames,
      'loadMs': watch.elapsedMilliseconds,
      'stagedRuntimeSha256': await _digest(_runtimePath()),
      'transformerSha256': modelSha,
      'encoderSha256': _encoderSha,
      'vaeSha256': _vaeSha,
    });
    expect(engine.roles.map((role, source) => MapEntry(role, source.path)), {
      ImageModelRole.diffusionModel: transformer,
      ImageModelRole.llm: encoder,
      ImageModelRole.vae: vae,
    });
    expect(caps.modelVersion, 'Flux.2 klein');
    expect(caps.backendName, 'MTL0');
    expect(caps.isSupported, isTrue);
    expect(caps.supportsCancellation, isTrue);
    expect(caps.supportsImageEditing, isFalse);
    // The Base and distilled headers have the same layout.
    expect(caps.supportsReferenceImageEditing, isTrue);
    expect(caps.supportedReferenceEditingRecipes, {
      ImageReferenceEditingRecipe.flux2Klein,
    });
    expect(caps.supportsHiresFix, isFalse);
    expect(caps.supportsControlNet, isFalse);
    expect(caps.supportsLoras, isFalse);
    expect(caps.supportsSamplingPreviews, isFalse);

    Future<(GeneratedImage, Uint8List)> render(
      ImageGenerationEngine current,
      String label,
    ) async {
      final result = await current.generateImage(request);
      final image = result.images.single;
      expect(result.seed, _seed);
      expect((image.width, image.height, image.channels), (_size, _size, 3));
      expect(image.pixels, hasLength(_size * _size * 3));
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
      File('${directory.path}/$variant-$label.png').writeAsBytesSync(png);
      _record('image', {
        'variant': variant,
        'image': label,
        'width': image.width,
        'height': image.height,
        'steps': steps,
        'guidance': guidance,
        'seed': result.seed,
        'imageMs': result.elapsed.inMilliseconds,
        'pngSha256': sha256.convert(png).toString(),
        'maxRssBytes': ProcessInfo.maxRss,
      });
      return (image, png);
    }

    final (first, firstPng) = await render(engine, 'initial');
    final (_, repeatedPng) = await render(engine, 'same-seed');
    expect(repeatedPng, firstPng);

    final task = await engine.generate(request);
    final cancel = Stopwatch();
    int? cancelledAtStep;
    await for (final event in task.events) {
      if (event case ImageGenerationProgressEvent(
        phase: ImageGenerationPhase.sampling,
        :final step,
      ) when step > 0 && cancelledAtStep == null) {
        cancelledAtStep = step;
        cancel.start();
        task.cancel();
      }
    }
    expect(cancelledAtStep, isNotNull);
    expect((await task.done).state, ImageGenerationCompletionState.cancelled);
    cancel.stop();
    _record('cancel', {
      'variant': variant,
      'step': cancelledAtStep,
      'stopMs': cancel.elapsedMilliseconds,
    });
    final (_, reusedPng) = await render(engine, 'after-cancel');
    expect(reusedPng, firstPng);

    await _checkUnsupportedRequests(
      engine,
      ImageEditingPixels.rgb(width: _size, height: _size, pixels: first.pixels),
    );
    await engine.dispose();

    final reloaded = await _load(encoder, [vae, transformer]);
    try {
      final (_, reloadedPng) = await render(reloaded, 'reloaded');
      expect(reloadedPng, firstPng);
    } finally {
      await reloaded.dispose();
    }

    if (variant == 'distilled') {
      const nativeFailure =
          'stable-diffusion.cpp could not load the image model files.';
      for (final (label, components, expected)
          in <(String, List<String>, List<String>)>[
            (
              'transformer only',
              [],
              [nativeFailure, 'need a vae or taesd file', 'FLUX.2 klein'],
            ),
            (
              'missing VAE',
              [encoder],
              [nativeFailure, 'need a vae or taesd file'],
            ),
            ('missing encoder', [vae], [nativeFailure, 'FLUX.2 klein']),
            if (optional['OTHER_LLM'] case final other?)
              ('alternate wrong-width encoder', [other, vae], ['576', '2560']),
            if (optional['WRONG_VAE'] case final other?)
              (
                '16-channel VAE',
                [encoder, other],
                ['decodes 16-channel latents'],
              ),
            if (optional['WRONG_TAESD'] case final other?)
              (
                '4-channel TAESD',
                [encoder, other],
                ['decodes 4-channel latents'],
              ),
          ]) {
        await _refuseLoad(variant, transformer, label, components, expected);
      }
      if (optional['SMALL_DECODER'] case final small?) {
        final alternative = await _load(encoder, [small, transformer]);
        try {
          expect(
            (await alternative.capabilities).supportedReferenceEditingRecipes,
            isEmpty,
          );
          await render(alternative, 'small-decoder');
        } finally {
          await alternative.dispose();
        }
      }
    }
    _record('completed', {
      'variant': variant,
      'maxRssBytes': ProcessInfo.maxRss,
    });
  });
}
