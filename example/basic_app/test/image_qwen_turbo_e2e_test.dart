@TestOn('vm')
@Tags(['local-only'])
@Timeout(Duration(minutes: 25))
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as png;
import 'package:llamadart/llamadart.dart';
// ignore: implementation_imports
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_calls.dart';
import 'package:test/test.dart';

const _prompt =
    'A wildlife photograph of a black-and-white magpie perched '
    'on a thin branch amid dense sunlit green leaves and deep black '
    'shadows, sharply detailed high-contrast summer foliage.';
const _seed = 1070;
const _steps = 8;
const _guidance = 1.0;
const _sigmas = [
  1.0,
  0.978453,
  0.95418,
  0.926626,
  0.89508,
  0.845148,
  0.704534,
  0.414568,
  0.0,
];
final _primary = CustomSigmaImageGenerationRequest(
  prompt: _prompt,
  width: 1024,
  height: 1024,
  seed: _seed,
  sampler: ImageGenerationSampler.euler,
  guidanceScale: _guidance,
  sigmas: _sigmas,
);

const _transformerSha =
    '756c2ff1d7646eb93969cdc19e2b7e4484b9b339b06cc63e43c50a437c353455';
const _encoderSha =
    '67d1659bfe71b89d50b45a4ad1a9e5b997e5bb16ce5da66a6a6167abd569e9e2';
const _vaeSha =
    'bb21f7473051e1ac368515dd3f2e15cd44d7a11748ee8823e1ddca3e4876b7c9';
const _smolLmSha =
    'c53fe6626c7165ebfd8de5db22edc3f719b813da001e662bc5cb453f2540a076';
const _wrongQwenSha =
    'f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a';
const _wrongVaeSha =
    '868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3';
const _wrongTaesdSha =
    'db169d69145ec4ff064e49d99c95fa05d3eb04ee453de35824a6d0f325513549';
const _runtimePayloadSha =
    '4b26d88984e970a24ba03d3a2e1f340aa9a9172dde6ed2533b65997e01488270';
const _primaryRgbaSha =
    '1e2f4fb375cbdda2bc8bd556c4568ff046b758b9ce71fde356154cd61668b6b3';
const _ordinaryRgbaSha =
    '8da4cd078d4a662414ff24c3ba0e8be53aa6b658bcc9163429539e9afd12e48a';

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
    final symbol = StableDiffusionCalls.symbolAddress(
      'sd_dart_generate_image_v2',
    );
    if (dladdr(symbol.cast(), info) == 0 || info.ref.filename == nullptr) {
      throw StateError('Cannot identify the loaded stable_diffusion library.');
    }
    return info.ref.filename.toDartString();
  });
}

Future<String> _digest(String path, [int start = 0, int? end]) async =>
    (await sha256.bind(File(path).openRead(start, end)).single).toString();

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
  print('QWEN_TURBO $event ${jsonEncode(fields)}');
}

TypeMatcher<T> _message<T extends LlamaException>(String fragment) =>
    isA<T>().having((error) => error.message, 'message', contains(fragment));

Future<ImageGenerationEngine> _load(String main, List<String> companions) =>
    ImageGenerationEngine.load(
      ImageGenerationModel(
        ModelSource.path(main),
        components: [
          for (final path in companions)
            ImageModelComponent.auto(ModelSource.path(path)),
        ],
      ),
      params: const ImageModelParams(
        device: ComputeDevice.gpu,
        threads: 2,
        flashAttention: true,
        vaeDirectConvolution: false,
      ),
    );

Future<void> _refuseLoad(
  String transformer,
  String label,
  List<String> companions,
  Matcher error,
) async {
  final watch = Stopwatch()..start();
  await expectLater(
    () async {
      try {
        final engine = await _load(transformer, companions);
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
    throwsA(error),
    reason: label,
  );
}

TypeMatcher<LlamaModelException> _beforeLoad(String reason) =>
    _message<LlamaModelException>(
      reason,
    ).having((error) => error.details, 'native load details', isNull);

Future<void> _checkUnsupportedRequests(ImageGenerationEngine engine) async {
  final pixels = ImageEditingPixels.rgb(
    width: 64,
    height: 64,
    pixels: Uint8List(64 * 64 * 3),
  );
  for (final request in [
    ImageEditingRequest(prompt: _prompt, initialImage: pixels),
    ReferenceImageEditingRequest(
      prompt: _prompt,
      recipe: ImageReferenceEditingRecipe.flux2Klein,
      references: [pixels],
    ),
    const HiresFixImageGenerationRequest(
      prompt: _prompt,
      hiresFix: ImageHiresFix.scale(1.5),
    ),
    const TiledImageGenerationRequest(
      prompt: _prompt,
      vaeTiling: ImageVaeTiling(),
    ),
    const SeamlessImageGenerationRequest(prompt: _prompt, circularX: true),
    const PreviewImageGenerationRequest(prompt: _prompt),
    const ImageGenerationRequest(
      prompt: _prompt,
      steps: _steps,
      scheduler: ImageGenerationScheduler.ays,
    ),
  ]) {
    await expectLater(
      engine.generate(request),
      throwsA(isA<LlamaUnsupportedException>()),
      reason: request.runtimeType.toString(),
    );
  }
}

Future<(Uint8List pixels, Uint8List png)> _render(
  ImageGenerationEngine engine,
  Directory directory,
  String label,
  ImageGenerationRequest request, {
  String? reference,
}) async {
  final result = await engine.generateImage(request);
  final image = result.images.single;
  expect(result.seed, _seed);
  expect(
    (image.width, image.height, image.channels),
    (request.width, request.height, 4),
  );
  final pixelCount = image.width * image.height;
  final pixels = image.pixels;
  expect(pixels, hasLength(pixelCount * 4));

  var alphaMin = 255;
  var opaque = 0;
  var transparent = 0;
  for (var index = 3; index < pixels.length; index += 4) {
    final alpha = pixels[index];
    if (alpha < alphaMin) alphaMin = alpha;
    if (alpha == 255) opaque++;
    if (alpha == 0) transparent++;
  }
  final digest = sha256.convert(pixels).toString();
  final encoded = image.toPng();
  final file = File('${directory.path}/$label.png');
  await file.writeAsBytes(encoded);
  final decoded = png.decodePng(await file.readAsBytes())!;
  expect(
    (decoded.width, decoded.height, decoded.numChannels),
    (image.width, image.height, 4),
  );
  expect(
    sha256.convert(decoded.getBytes(order: png.ChannelOrder.rgba)).toString(),
    digest,
  );
  _record('image', {
    'case': label,
    'width': image.width,
    'height': image.height,
    'channels': image.channels,
    'elapsedMs': result.elapsed.inMilliseconds,
    'rgbaSha256': digest,
    'alphaMin': alphaMin,
    'opaquePixels': opaque,
    'transparentPixels': transparent,
    'maxRssBytes': ProcessInfo.maxRss,
  });
  expect(opaque, greaterThan(pixelCount ~/ 2));
  expect(transparent, lessThan(pixelCount ~/ 100));
  if (reference != null) {
    expect(digest, reference, reason: 'Direct C++ RGBA for $label');
  }
  return (pixels, encoded);
}

void main() {
  final env = Platform.environment;
  test('Qwen Image 2.1 Turbo Q8_0 qualifies on macOS arm64 Metal', () async {
    expect(Abi.current(), Abi.macosArm64);
    expect(env['LLAMADART_QWEN_TURBO_DEVICE'], 'gpu');
    final transformer = await _verifiedFile(
      'LLAMADART_QWEN_TURBO_DIFFUSION',
      _transformerSha,
    );
    final encoder = await _verifiedFile(
      'LLAMADART_QWEN_TURBO_LLM',
      _encoderSha,
    );
    final vae = await _verifiedFile('LLAMADART_QWEN_TURBO_VAE', _vaeSha);
    final smolLm = await _verifiedFile(
      'LLAMADART_QWEN_TURBO_WRONG_LLM',
      _smolLmSha,
    );
    final output = env['LLAMADART_IMAGE_OUTPUT_DIR'];
    expect(output, isNotNull);
    final directory = Directory(output!)..createSync(recursive: true);

    // The SDK rewrites the install name and re-signs the staged Mach-O.
    final runtime = _loadedRuntime();
    expect(
      await _digest(runtime, 4096, 76564800),
      _runtimePayloadSha,
      reason:
          'Reproduce the v0.5.0-7 qualification in doc/image_qwen_turbo.md.',
    );
    final runtimeSha = await _digest(runtime);

    await _refuseLoad(
      transformer,
      'wrong LLM width',
      [smolLm, vae],
      _beforeLoad(
        'has width 576, but this Qwen Image 2.1 model requires width 4096',
      ),
    );
    const qwen = 'LLAMADART_QWEN_TURBO_QWEN_LLM';
    if (env.containsKey(qwen)) {
      await _refuseLoad(
        transformer,
        'Qwen LLM width',
        [await _verifiedFile(qwen, _wrongQwenSha), vae],
        _beforeLoad(
          'has width 2560, but this Qwen Image 2.1 model requires width 4096',
        ),
      );
    }
    for (final (name, sha, role, channels) in [
      ('LLAMADART_QWEN_TURBO_WRONG_VAE', _wrongVaeSha, 'vae', 32),
      ('LLAMADART_QWEN_TURBO_WRONG_TAESD', _wrongTaesdSha, 'taesd', 4),
    ]) {
      if (!env.containsKey(name)) continue;
      await _refuseLoad(
        transformer,
        'wrong $role width',
        [encoder, await _verifiedFile(name, sha), if (role == 'taesd') vae],
        _beforeLoad('decodes $channels-channel latents').having(
          (error) => error.message,
          'required latent width',
          contains('produce 64-channel latents'),
        ),
      );
    }
    final nativeFailure = _message<LlamaModelException>(
      'stable-diffusion.cpp could not load',
    ).having((error) => error.details, 'native load details', isNotNull);
    await _refuseLoad(transformer, 'missing LLM', [vae], nativeFailure);
    await _refuseLoad(transformer, 'missing VAE', [encoder], nativeFailure);

    final watch = Stopwatch()..start();
    final engine = await _load(encoder, [vae, transformer]);
    addTearDown(engine.dispose);
    final loadMs = watch.elapsedMilliseconds;
    final caps = await engine.capabilities;
    expect(engine.roles.map((role, source) => MapEntry(role, source.path)), {
      ImageModelRole.checkpoint: transformer,
      ImageModelRole.llm: encoder,
      ImageModelRole.vae: vae,
    });
    expect(caps.modelVersion, 'Qwen Image 2.1');
    expect(caps.backendName, 'MTL0');
    expect(caps.isSupported, isTrue);
    expect(caps.supportsCancellation, isTrue);
    expect(caps.supportsCustomSigmas, isTrue);
    expect(caps.supportsImageEditing, isFalse);
    expect(caps.supportedReferenceEditingRecipes, isEmpty);
    expect(caps.supportsHiresFix, isFalse);
    expect(caps.supportsControlNet, isFalse);
    expect(caps.supportsIpAdapter, isFalse);
    expect(caps.supportsSamplingPreviews, isFalse);
    expect(caps.supportsLoras, isFalse);
    expect(
      caps.supportedSchedulers,
      isNot(contains(ImageGenerationScheduler.ays)),
    );
    _record('load', {
      'family': caps.modelVersion,
      'backend': caps.backendName,
      'loadMs': loadMs,
      'stagedRuntimeSha256': runtimeSha,
      'maxRssBytes': ProcessInfo.maxRss,
    });

    for (final (width, height) in [(528, 512), (512, 520)]) {
      await expectLater(
        engine.generate(
          CustomSigmaImageGenerationRequest(
            prompt: _prompt,
            width: width,
            height: height,
            sampler: ImageGenerationSampler.euler,
            sigmas: _sigmas,
          ),
        ),
        throwsA(
          _message<LlamaImageGenerationException>(
            'Qwen Image 2.1 requires width and height to be multiples of 32.',
          ),
        ),
      );
    }
    await _checkUnsupportedRequests(engine);

    final (pixels, firstPng) = await _render(
      engine,
      directory,
      'foliage',
      _primary,
      reference: _primaryRgbaSha,
    );
    final (_, repeatPng) = await _render(
      engine,
      directory,
      'repeat',
      _primary,
      reference: _primaryRgbaSha,
    );
    expect(repeatPng, firstPng);

    final cancel = Stopwatch()..start();
    final task = await engine.generate(_primary);
    int? cancelledAtStep;
    await for (final event in task.events) {
      if (event case ImageGenerationProgressEvent(
        phase: ImageGenerationPhase.sampling,
        :final step,
      ) when step > 0 && cancelledAtStep == null) {
        cancelledAtStep = step;
        task.cancel();
      }
    }
    expect(cancelledAtStep, 1);
    expect((await task.done).state, ImageGenerationCompletionState.cancelled);
    _record('cancel', {
      'step': cancelledAtStep,
      'elapsedMs': cancel.elapsedMilliseconds,
    });
    final (_, reusedPng) = await _render(
      engine,
      directory,
      'reuse',
      _primary,
      reference: _primaryRgbaSha,
    );
    expect(reusedPng, firstPng);

    final (ordinary, _) = await _render(
      engine,
      directory,
      'ordinary',
      const ImageGenerationRequest(
        prompt: _prompt,
        width: 1024,
        height: 1024,
        steps: _steps,
        guidanceScale: _guidance,
        seed: _seed,
        sampler: ImageGenerationSampler.euler,
      ),
      reference: _ordinaryRgbaSha,
    );
    var rgbDifference = 0;
    for (var i = 0; i < pixels.length; i++) {
      if (i % 4 != 3) rgbDifference += (pixels[i] - ordinary[i]).abs();
    }
    final meanDifference = rgbDifference / (pixels.length ~/ 4 * 3);
    expect(meanDifference, greaterThan(1));
    _record('schedule-difference', {
      'rgbMeanAbsoluteDifference': meanDifference,
    });
    await engine.dispose();

    watch.reset();
    final reloaded = await _load(transformer, [encoder, vae]);
    _record('reload', {'loadMs': watch.elapsedMilliseconds});
    try {
      final (_, reloadedPng) = await _render(
        reloaded,
        directory,
        'reload',
        _primary,
        reference: _primaryRgbaSha,
      );
      expect(reloadedPng, firstPng);
      if (env['LLAMADART_QWEN_TURBO_LARGE'] == '1') {
        await _render(
          reloaded,
          directory,
          'foliage-2048',
          CustomSigmaImageGenerationRequest(
            prompt: _prompt,
            width: 2048,
            height: 2048,
            seed: _seed,
            sampler: ImageGenerationSampler.euler,
            guidanceScale: _guidance,
            sigmas: _sigmas,
          ),
        );
      }
    } finally {
      await reloaded.dispose();
    }
    _record('completed', {'maxRssBytes': ProcessInfo.maxRss});
  });
}
