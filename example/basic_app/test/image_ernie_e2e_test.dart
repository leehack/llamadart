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
    "a lovely cat holding a sign that says 'ernie.cpp', bright studio photo";
const _seed = 42;
const _steps = 8;
const _guidance = 1.0;

const _transformerSha =
    'ed3e035b631da47b0469b314dcce0afc3618fc9386f1af3d3e28710181e21d93';
const _ministralSha =
    'fd46fc371ff0509bfa8657ac956b7de8534d7d9baaa4947975c0648c3aa397f4';
const _vaeSha =
    '868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3';
const _smolLmSha =
    'c53fe6626c7165ebfd8de5db22edc3f719b813da001e662bc5cb453f2540a076';
const _qwenSha =
    'f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a';
const _wrongVaeSha =
    'afc8e28272cd15db3919bacdb6918ce9c1ed22e96cb12c4d5ed0fba823529e38';
const _wrongTaesdSha =
    'db169d69145ec4ff064e49d99c95fa05d3eb04ee453de35824a6d0f325513549';
const _runtimePayloadSha =
    '4b26d88984e970a24ba03d3a2e1f340aa9a9172dde6ed2533b65997e01488270';
const _foxRgbSha =
    '3d65c0ab2584583148cbe93e716ea664854264b244643456e873f4ed0abbbc1e';
const _catRgbSha =
    '8c8c90893b5e7e002c739307dca612752a732cd73e27aab8192758a0026749bf';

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
  print('ERNIE $event ${jsonEncode(fields)}');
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
      params: const ImageModelParams(device: ComputeDevice.gpu, threads: 2),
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

Future<void> _checkUnsupportedRequests(
  ImageGenerationEngine engine,
  GeneratedImage image,
) async {
  final pixels = ImageEditingPixels.rgb(
    width: image.width,
    height: image.height,
    pixels: image.pixels,
  );
  for (final request in [
    ImageEditingRequest(prompt: _fox, initialImage: pixels),
    ReferenceImageEditingRequest(
      prompt: _fox,
      recipe: ImageReferenceEditingRecipe.flux2Klein,
      references: [pixels],
    ),
    const HiresFixImageGenerationRequest(
      prompt: _fox,
      hiresFix: ImageHiresFix.scale(1.5),
    ),
    const TiledImageGenerationRequest(
      prompt: _fox,
      vaeTiling: ImageVaeTiling(),
    ),
    const SeamlessImageGenerationRequest(prompt: _fox, circularX: true),
    const PreviewImageGenerationRequest(prompt: _fox),
    const ImageGenerationRequest(
      prompt: _fox,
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

void main() {
  final env = Platform.environment;
  test('ERNIE-Image-Turbo Q4_K_M qualifies on macOS arm64 Metal', () async {
    expect(Abi.current(), Abi.macosArm64);
    expect(env['LLAMADART_ERNIE_DEVICE'], 'gpu');
    final transformer = await _verifiedFile(
      'LLAMADART_ERNIE_DIFFUSION',
      _transformerSha,
    );
    final ministral = await _verifiedFile('LLAMADART_ERNIE_LLM', _ministralSha);
    final vae = await _verifiedFile('LLAMADART_ERNIE_VAE', _vaeSha);
    final smolLm = await _verifiedFile('LLAMADART_ERNIE_WRONG_LLM', _smolLmSha);
    final output = env['LLAMADART_IMAGE_OUTPUT_DIR'];
    expect(output, isNotNull);
    final directory = Directory(output!)..createSync(recursive: true);

    // The SDK rewrites the Mach-O install name and signs its copy. The
    // pinned sections and link data lie between the load commands and signature.
    final runtime = _loadedRuntime();
    expect(await _digest(runtime, 4096, 76564800), _runtimePayloadSha);
    final runtimeSha = await _digest(runtime);

    await _refuseLoad(
      transformer,
      'wrong LLM width',
      [smolLm, vae],
      _beforeLoad(
        'has width 576, but this ERNIE-Image model requires width 3072',
      ),
    );
    const qwen = 'LLAMADART_ERNIE_QWEN_LLM';
    if (env.containsKey(qwen)) {
      await _refuseLoad(
        transformer,
        'Qwen LLM width',
        [await _verifiedFile(qwen, _qwenSha), vae],
        _beforeLoad(
          'has width 2560, but this ERNIE-Image model requires width 3072',
        ),
      );
    }
    for (final (name, sha, role, channels) in [
      ('LLAMADART_ERNIE_WRONG_VAE', _wrongVaeSha, 'vae', 16),
      ('LLAMADART_ERNIE_WRONG_TAESD', _wrongTaesdSha, 'taesd', 4),
    ]) {
      if (!env.containsKey(name)) continue;
      await _refuseLoad(
        transformer,
        'wrong $role width',
        [ministral, await _verifiedFile(name, sha), if (role == 'taesd') vae],
        _beforeLoad('decodes $channels-channel latents').having(
          (error) => error.message,
          'required latent width',
          contains('32-channel latents'),
        ),
      );
    }
    await _refuseLoad(transformer, 'missing LLM', [
      vae,
    ], _message<LlamaModelException>('FLUX.2 klein and ERNIE-Image'));
    await _refuseLoad(transformer, 'missing VAE', [
      ministral,
    ], _message<LlamaModelException>('need a vae or taesd file'));

    final watch = Stopwatch()..start();
    final engine = await _load(ministral, [vae, transformer]);
    addTearDown(engine.dispose);
    final loadMs = watch.elapsedMilliseconds;
    final caps = await engine.capabilities;
    expect(engine.roles.map((role, source) => MapEntry(role, source.path)), {
      ImageModelRole.diffusionModel: transformer,
      ImageModelRole.llm: ministral,
      ImageModelRole.vae: vae,
    });
    expect(caps.modelVersion, 'Ernie Image');
    expect(caps.backendName, 'MTL0');
    expect(caps.isSupported, isTrue);
    expect(caps.supportsCancellation, isTrue);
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

    const primary = ImageGenerationRequest(
      prompt: _fox,
      width: 512,
      height: 512,
      steps: _steps,
      guidanceScale: _guidance,
      seed: _seed,
    );
    const large = ImageGenerationRequest(
      prompt: _cat,
      width: 1024,
      height: 1024,
      steps: _steps,
      guidanceScale: _guidance,
      seed: _seed,
    );
    Future<(GeneratedImage, Uint8List)> render(
      ImageGenerationEngine current,
      String label,
      ImageGenerationRequest request,
      String reference,
    ) async {
      final result = await current.generateImage(request);
      final image = result.images.single;
      expect(result.seed, _seed);
      expect(
        (image.width, image.height, image.channels),
        (request.width, request.height, 3),
      );
      expect(image.pixels, hasLength(image.width * image.height * 3));
      expect(image.pixels.toSet(), hasLength(greaterThan(64)));
      final rgbSha = sha256.convert(image.pixels).toString();
      final png = image.toPng();
      await File('${directory.path}/$label.png').writeAsBytes(png);
      _record('image', {
        'case': label,
        'width': image.width,
        'height': image.height,
        'elapsedMs': result.elapsed.inMilliseconds,
        'rgbSha256': rgbSha,
        'maxRssBytes': ProcessInfo.maxRss,
      });
      expect(rgbSha, reference, reason: 'Direct C++ RGB for $label');
      return (image, png);
    }

    final (image, firstPng) = await render(engine, 'fox', primary, _foxRgbSha);
    await render(engine, 'cat-sign', large, _catRgbSha);
    final (_, repeatPng) = await render(
      engine,
      'fox-repeat',
      primary,
      _foxRgbSha,
    );
    expect(repeatPng, firstPng);

    await expectLater(
      engine.generate(
        const ImageGenerationRequest(prompt: _fox, width: 520, height: 512),
      ),
      throwsA(
        _message<LlamaImageGenerationException>(
          'ERNIE-Image requires width and height to be multiples of 16.',
        ),
      ),
    );
    await _checkUnsupportedRequests(engine, image);

    final cancel = Stopwatch()..start();
    final task = await engine.generate(primary);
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
    final (_, reusedPng) = await render(
      engine,
      'fox-after-cancel',
      primary,
      _foxRgbSha,
    );
    expect(reusedPng, firstPng);
    await engine.dispose();

    watch.reset();
    final reloaded = await _load(transformer, [ministral, vae]);
    _record('reload', {'loadMs': watch.elapsedMilliseconds});
    try {
      final (_, reloadedPng) = await render(
        reloaded,
        'fox-reloaded',
        primary,
        _foxRgbSha,
      );
      expect(reloadedPng, firstPng);
    } finally {
      await reloaded.dispose();
    }
    _record('completed', {'maxRssBytes': ProcessInfo.maxRss});
  });
}
