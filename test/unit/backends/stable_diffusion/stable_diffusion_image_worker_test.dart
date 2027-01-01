@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:test/test.dart';

import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_bindings.dart'
    as sd;
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_calls.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_image_worker.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_io.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/image/generated_image.dart';
import 'package:llamadart/src/core/image/image_control_net_request.dart';
import 'package:llamadart/src/core/image/image_editing_request.dart';
import 'package:llamadart/src/core/image/image_generation_driver.dart';
import 'package:llamadart/src/core/image/image_generation_events.dart';
import 'package:llamadart/src/core/image/image_generation_model.dart';
import 'package:llamadart/src/core/image/image_generation_progress.dart';
import 'package:llamadart/src/core/image/image_generation_request.dart';
import 'package:llamadart/src/core/image/image_hires_fix_request.dart';
import 'package:llamadart/src/core/image/image_ip_adapter_request.dart';
import 'package:llamadart/src/core/image/image_preview_request.dart';
import 'package:llamadart/src/core/image/image_reference_editing_request.dart';
import 'package:llamadart/src/core/llama_logger.dart';
import 'package:llamadart/src/core/models/config/log_level.dart';

import '../../../support/fake_stable_diffusion_runtime.dart';
import '../../../support/image_model_headers.dart';

const _config = ImageGenerationSessionConfig(
  files: {'model': '/models/sdxs.gguf'},
  backend: null,
  threads: 0,
);

ImageGenerationSessionRequest _request({
  int width = 8,
  int height = 8,
  int steps = 2,
  int count = 1,
  ImageGenerationSampler? sampler,
  ImageGenerationScheduler? scheduler,
  double? flowShift,
  List<double>? sigmas,
  ImagePreviewOptions? preview,
  ImageVaeTiling? vaeTiling,
  bool circularX = false,
  bool circularY = false,
  ImageEditingPixels? initialImage,
  ImageEditingPixels? controlImage,
  ImageGenerationSessionHiresFix? hiresFix,
  List<ImageEditingPixels>? references,
  List<ImageGenerationSessionLora> loras = const [],
}) => ImageGenerationSessionRequest(
  prompt: 'a red fox',
  negativePrompt: '',
  width: width,
  height: height,
  steps: steps,
  guidanceScale: 1,
  seed: 7,
  count: count,
  sampler: sampler,
  scheduler: scheduler,
  flowShift: flowShift,
  sigmas: sigmas,
  preview: preview,
  vaeTiling: vaeTiling,
  circularX: circularX,
  circularY: circularY,
  initialImage: initialImage,
  controlImage: controlImage,
  hiresFix: hiresFix,
  references: references,
  loras: loras,
);

/// The reports stable-diffusion.cpp makes for [count] images of [steps]
/// steps, then [tiles] tiles of a tiled decode.
List<(int, int)> _upstreamReports({
  required int steps,
  required int count,
  int tiles = 0,
}) => [
  for (var image = 0; image < count; image++)
    for (var step = 0; step <= steps; step++) (step, steps),
  for (var tile = 1; tile <= tiles; tile++) (tile, tiles),
];

// What a start calls in the calling isolate with no log level: the log
// recorder is registered, recording nothing, before the progress recorder.
const _startCalls = [
  'sd_dart_log_enable',
  'sd_dart_log_set_level:5',
  'sd_dart_progress_enable',
];

// A drain of the log that finds [messages] messages.
List<String> _logReads(int messages) => [
  for (var read = 0; read <= messages; read++) 'sd_dart_log_read',
  'sd_dart_log_dropped',
];

const _loadCalls = [
  'sd_ctx_opt_create',
  'sd_dart_ctx_create_v2',
  'sd_opt_free+held',
  'sd_ctx_supports_image_generation+held',
  'sd_get_model_version_name+held',
];

// What ggml's Metal backend logs when a command buffer fails, and on every
// later graph until the backend is created again.
const _commandBufferFailed =
    'ggml - ggml_metal_synchronize: error: command buffer 0 failed with '
    'status 5\n'
    'ggml - error: Discarded (victim of GPU error/recovery) '
    '(00000005:kIOGPUCommandBufferCallbackErrorInnocentVictim)';
const _backendInErrorState =
    'ggml - ggml_metal_graph_compute: backend is in error state from a '
    'previous command buffer failure - recreate the backend to recover\n'
    'ggml_runner.cpp:785  - unet compute failed: GGML status: error '
    '(operation failed)';

final _reloadFailure = isA<LlamaInferenceException>().having(
  (error) => error.message,
  'message',
  allOf(
    contains('Metal backend in an error state'),
    contains('Dispose the ImageGenerationEngine and load the model again'),
    isNot(contains('It reports no reason')),
  ),
);

const _generateCalls = [
  'sd_img_gen_opt_create+held',
  'sd_dart_generate_image_v2+held',
  'sd_dart_last_error',
  'sd_result_free+held',
  'sd_opt_free+held',
];

// Real generation needs the opt-in runtime, which the root package does not
// bundle; example/basic_app/test/image_generation_e2e_test.dart covers it.
// The tests below run the worker's two isolates on a recording stand-in.
final _deviceLost = isA<LlamaGpuDeviceLostException>().having(
  (error) => error.message,
  'message',
  allOf(contains('Restart the app process'), contains('ComputeDevice.cpu')),
);

void main() {
  group('IP-Adapter program', () {
    const adapter = '/private/models/adapter.safetensors';
    const vision = '/private/models/vision.safetensors';
    const config = ImageGenerationSessionConfig(
      files: {'model': '/private/models/model.safetensors'},
      backend: 'MTL0',
      threads: 2,
      ipAdapterFiles: (adapter: adapter, vision: vision),
    );
    late FakeStableDiffusionRuntime runtime;
    late StableDiffusionImageWorker worker;
    final pixels = Uint8List.fromList([1, 2, 3, 4, 5, 6]);

    ImageGenerationSessionRequest adapted({
      double strength = 0.8,
      int count = 1,
      int seed = 42,
    }) => ImageGenerationSessionRequest(
      prompt: '<image: a red fox',
      negativePrompt: r'fog \<image:2>',
      width: 64,
      height: 128,
      steps: 2,
      guidanceScale: 7,
      seed: seed,
      count: count,
      sampler: ImageGenerationSampler.euler,
      scheduler: ImageGenerationScheduler.discrete,
      ipAdapter: ImageIpAdapterCondition(
        image: ImageIpAdapterPixels.rgb(width: 2, height: 1, pixels: pixels),
        strength: strength,
      ),
    );

    setUp(() async {
      runtime = FakeStableDiffusionRuntime()
        ..modelVersion = 'SD 1.x'
        ..enableIpAdapterProgram();
      StableDiffusionImageWorker.debugResetLogPositionForTesting();
      addTearDown(runtime.close);
      worker = await StableDiffusionImageWorker.start(
        config,
        logLevel: LlamaLogLevel.error,
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);
    });

    test(
      'refuses an unavailable program before creating a second context',
      () async {
        await runtime.flush();
        runtime.clearCalls();
        runtime.enableIpAdapterProgram(status: 5);
        await expectLater(
          StableDiffusionImageWorker.start(
            config,
            resolveCalls: runtime.resolver,
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        await runtime.flush();
        expect(
          runtime.calls('worker'),
          isNot(contains('sd_dart_ctx_create_v2')),
        );
      },
    );

    test(
      'probes and dispatches the Plus program independently of classic',
      () async {
        const plusConfig = ImageGenerationSessionConfig(
          files: {'model': '/private/models/model.safetensors'},
          backend: 'MTL0',
          threads: 2,
          ipAdapterFiles: (adapter: adapter, vision: vision),
          ipAdapterPlus: true,
        );
        await runtime.flush();
        runtime.clearCalls();
        await expectLater(
          StableDiffusionImageWorker.start(
            plusConfig,
            resolveCalls: runtime.resolver,
          ),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains('v0.5.0-9'),
            ),
          ),
        );
        await runtime.flush();
        expect(
          runtime.calls('worker'),
          isNot(contains('sd_dart_ctx_create_v2')),
        );

        runtime.enableIpAdapterProgram(status: 5, plusStatus: 0);
        final plus = await StableDiffusionImageWorker.start(
          plusConfig,
          resolveCalls: runtime.resolver,
        );
        addTearDown(plus.dispose);
        expect(plus.supportsIpAdapter, isTrue);
        expect(await plus.generate(adapted(), (_, _) {}), hasLength(1));
        await runtime.flush();
        const prefix = 'IP-Adapter program:';
        final call = runtime
            .calls('worker')
            .singleWhere((call) => call.startsWith(prefix));
        final decoded =
            jsonDecode(call.substring(prefix.length)) as List<Object?>;
        expect(decoded.first, 2);
        expect(decoded.last, containsPair('ip_adapter_path', [0, adapter]));
        expect(decoded.last, containsPair('ip_vision_path', [0, vision]));
      },
    );

    test(
      'forwards every named input and copies and frees both results',
      () async {
        expect(worker.supportsIpAdapter, isTrue);
        final progress = <(int, int)>[];
        final images = await worker.generate(adapted(count: 2), (step, steps) {
          progress.add((step, steps));
        });
        expect(images, hasLength(2));
        expect(progress, _upstreamReports(steps: 2, count: 2));
        expect(runtime.loadedFiles, config.files);
        await runtime.flush();
        final calls = runtime.calls('worker');
        const prefix = 'IP-Adapter program:';
        expect(
          calls
              .where((call) => call.startsWith(prefix))
              .map((call) => jsonDecode(call.substring(prefix.length))),
          [
            for (final seed in [42, 43])
              [
                1,
                {
                  'prompt': [0, r'\<image: a red fox'],
                  'negative_prompt': [0, r'fog \<image:2>'],
                  'width': [1, 64],
                  'height': [1, 128],
                  'steps': [1, 2],
                  'seed': [1, seed],
                  'cfg_scale': [2, 7.0],
                  'method': [0, 'euler'],
                  'scheduler': [0, 'discrete'],
                  'eta': [2, 0.0],
                  'ip_vision_path': [0, vision],
                  'ip_adapter_path': [0, adapter],
                  'ip_reference': [
                    3,
                    [
                      [3, 2, 1],
                      pixels,
                    ],
                  ],
                  'ip_strength': [2, 0.8],
                },
              ],
          ],
        );
        expect(
          calls.where((call) => call.startsWith('sd_result_free')),
          hasLength(2),
        );
        expect(calls.where((call) => call == 'sd_tensor_create'), hasLength(1));
        expect(calls.where((call) => call == 'sd_tensor_free'), hasLength(1));
        expect(runtime.liveInputTensors, 0);
      },
    );

    test(
      'still dispatches the program for zero strength and uses plain generation without a reference',
      () async {
        expect(
          await worker.generate(adapted(strength: 0), (_, _) {}),
          hasLength(1),
        );
        expect(
          await worker.generate(_request(width: 64, height: 128), (_, _) {}),
          hasLength(1),
        );
        await runtime.flush();
        final calls = runtime.calls('worker');
        expect(
          calls.where((call) => call.startsWith('IP-Adapter program:')).single,
          contains('"ip_strength":[2,0.0]'),
        );
        expect(
          calls.where((call) => call.startsWith('sd_dart_generate_image_v2')),
          hasLength(1),
        );
      },
    );

    test('wraps a zero-strength batch at the signed seed boundary', () async {
      const maxSeed = 0x7fffffffffffffff;
      final images = await worker.generate(
        adapted(strength: 0, count: 2, seed: maxSeed),
        (_, _) {},
      );
      expect(images, hasLength(2));
      await runtime.flush();
      const prefix = 'IP-Adapter program:';
      final seeds = runtime
          .calls('worker')
          .where((call) => call.startsWith(prefix))
          .map(
            (call) =>
                (jsonDecode(call.substring(prefix.length)) as List)[1]['seed'],
          );
      expect(seeds, [
        [1, maxSeed],
        [1, 0],
      ]);
    });

    test(
      'rejects an IP-Adapter request on a directly started plain worker',
      () async {
        final plain = await StableDiffusionImageWorker.start(
          _config,
          resolveCalls: runtime.resolver,
        );
        addTearDown(plain.dispose);
        await expectLater(
          plain.generate(adapted(), (_, _) {}),
          throwsA(isA<LlamaUnsupportedException>()),
        );
      },
    );

    test(
      'keeps Metal failure state and discards a nominally successful result',
      () async {
        runtime
          ..generationErrors = _commandBufferFailed
          ..returnImagesDespiteError = true;
        await expectLater(
          worker.generate(adapted(), (_, _) {}),
          throwsA(
            isA<LlamaInferenceException>().having(
              (error) => error.message,
              'message',
              contains('Metal'),
            ),
          ),
        );
        expect(runtime.liveInputTensors, 0);
        runtime.generationErrors = null;
        await expectLater(
          worker.generate(_request(), (_, _) {}),
          throwsA(isA<LlamaInferenceException>()),
        );
      },
    );

    test('preserves a redacted unsupported program error', () async {
      runtime
        ..requestStatusCode = 5
        ..generationErrors = "unsupported '$adapter'";
      await expectLater(
        worker.generate(adapted(), (_, _) {}),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            "unsupported '<IP-Adapter file>'",
          ),
        ),
      );
    });

    for (final axis in ['width', 'height']) {
      test(
        'discards a valid RGB tensor with the wrong output dimensions ($axis)',
        () async {
          runtime
            ..ipAdapterWrongWidth = axis == 'width'
            ..ipAdapterWrongHeight = axis == 'height';
          await expectLater(
            worker.generate(adapted(), (_, _) {}),
            throwsA(
              isA<LlamaInferenceException>().having(
                (error) => error.message,
                'message',
                contains('requested dimensions'),
              ),
            ),
          );
          expect(runtime.liveInputTensors, 0);
          await runtime.flush();
          expect(runtime.calls('worker'), contains('sd_result_free+held'));
        },
      );
    }

    test(
      'frees reference on cancellation, redacted load errors, OOM and device loss',
      () async {
        runtime.pauseAfter = 1;
        final pending = worker.generate(adapted(), (_, _) {});
        await runtime.pausedIn(pending);
        expect(runtime.liveInputTensors, 1);
        worker.cancel();
        runtime.resume();
        expect(await pending, isNull);
        expect(runtime.liveInputTensors, 0);
        runtime.pauseAfter = -1;
        final logs = <String>[];
        final logger = LlamaLogger.instance;
        final level = logger.level;
        logger
          ..setLevel(LlamaLogLevel.error)
          ..setHandler((record) => logs.add(record.message));
        addTearDown(() {
          logger
            ..setLevel(level)
            ..setHandler(null);
        });
        runtime
          ..requestStatusCode = 7
          ..generationErrors = "refused '$adapter' and '$vision'";
        await expectLater(
          worker.generate(adapted(), (_, _) {}),
          throwsA(
            isA<LlamaInferenceException>().having(
              (error) => error.message,
              'redacted error',
              allOf(
                contains('refused'),
                isNot(contains(adapter)),
                isNot(contains(vision)),
              ),
            ),
          ),
        );
        expect(runtime.liveInputTensors, 0);
        expect(
          logs,
          contains(
            allOf(
              contains('<IP-Adapter file>'),
              contains('<CLIP vision encoder file>'),
              isNot(contains(adapter)),
              isNot(contains(vision)),
            ),
          ),
        );
        runtime.generationErrors =
            "native loader refused '/elsewhere/untracked-model.safetensors'";
        logs.clear();
        await expectLater(
          worker.generate(adapted(), (_, _) {}),
          throwsA(
            isA<LlamaInferenceException>().having(
              (error) => error.message,
              'message',
              isNot(contains('/elsewhere/untracked-model.safetensors')),
            ),
          ),
        );
        expect(logs, isNotEmpty);
        expect(
          logs.join(' '),
          isNot(contains('/elsewhere/untracked-model.safetensors')),
        );
        runtime.generationErrors = null;
        for (final (status, error) in [
          (6, isA<LlamaImageOutOfMemoryException>()),
          (15, isA<LlamaGpuDeviceLostException>()),
        ]) {
          runtime.requestStatusCode = status;
          await expectLater(
            worker.generate(adapted(), (_, _) {}),
            throwsA(error),
          );
          expect(runtime.liveInputTensors, 0);
        }
        await worker.dispose();
        await runtime.flush();
        expect(runtime.calls('worker'), contains('sd_dart_exit_free'));
      },
    );
  });

  group('Vulkan device loss', () {
    late FakeStableDiffusionRuntime runtime;

    Future<StableDiffusionImageWorker> start([
      String backend = 'Vulkan0',
    ]) async {
      final worker = await StableDiffusionImageWorker.start(
        ImageGenerationSessionConfig(
          files: _config.files,
          backend: backend,
          threads: _config.threads,
        ),
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);
      return worker;
    }

    Future<List<GeneratedImage>?> generate(StableDiffusionImageWorker worker) =>
        worker.generate(_request(), (_, _) {});

    setUp(() {
      runtime = FakeStableDiffusionRuntime();
      addTearDown(runtime.close);
    });

    test('maps raw load refusal to the restart error', () async {
      runtime.loadStatusCode = 15;
      await expectLater(start(), throwsA(_deviceLost));
    });

    test(
      'maps raw generation refusal and still disposes the context',
      () async {
        final worker = await start();
        runtime.requestStatusCode = 15;
        await expectLater(generate(worker), throwsA(_deviceLost));
        await worker.dispose();
        await runtime.flush();
        expect(runtime.calls('worker'), contains('sd_dart_exit_free'));
      },
    );

    test(
      'maps the first failure and refuses requests on a sibling GPU',
      () async {
        final first = await start();
        final sibling = await start();
        runtime
          ..requestStatus = sd.sd_status_t.SD_STATUS_GENERATION_FAILED
          ..loseDeviceOnRequest = true;
        await expectLater(generate(first), throwsA(_deviceLost));
        await expectLater(generate(sibling), throwsA(_deviceLost));
        await expectLater(start(), throwsA(_deviceLost));
        await runtime.flush();
        expect(
          runtime
              .calls('worker')
              .where((name) => name.startsWith('sd_dart_generate_image_v2')),
          hasLength(1),
        );
      },
    );

    test('CPU work and errors remain independent of the GPU flag', () async {
      runtime
        ..deviceLost = true
        ..rejectLoad = true;
      await expectLater(start('cpu'), throwsA(isA<LlamaModelException>()));
      runtime.rejectLoad = false;
      final worker = await start('cpu');
      expect(await generate(worker), hasLength(1));
      runtime.requestStatus = sd.sd_status_t.SD_STATUS_GENERATION_FAILED;
      expect(await generate(worker), isNull);
    });

    test('uses the loss diagnostic on an older runtime', () async {
      runtime.hideGpuDeviceLost = true;
      final worker = await start();
      expect(await generate(worker), hasLength(1));
      runtime.generationErrors = 'vk::Device::waitForFences: ErrorDeviceLost';
      await expectLater(generate(worker), throwsA(_deviceLost));
    });

    test('returns a completed image even when the GPU flag changes', () async {
      final worker = await start();
      runtime.loseDeviceOnRequest = true;
      expect(await generate(worker), hasLength(1));
    });
  });

  test(
    'FLUX.2 klein requires 16-pixel dimensions and keeps sampling capabilities',
    () async {
      final runtime = FakeStableDiffusionRuntime()
        ..modelVersion = 'Flux.2 klein';
      addTearDown(runtime.close);
      final worker = await StableDiffusionImageWorker.start(
        _config,
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);
      expect(worker.supportedSamplers, contains(ImageGenerationSampler.euler));
      expect(
        worker.supportedSchedulers,
        contains(ImageGenerationScheduler.beta),
      );
      expect(worker.supportsCustomSigmas, isTrue);
      expect(worker.supportsImageEditing, isFalse);
      expect(worker.supportsReferenceImageEditing, isFalse);
      expect(worker.supportsSamplingPreviews, isFalse);
      worker.checkRequest(_request(width: 512, height: 512));
      for (final (width, height) in [(520, 512), (512, 520)]) {
        expect(
          () => worker.checkRequest(_request(width: width, height: height)),
          throwsA(
            isA<LlamaImageGenerationException>().having(
              (error) => error.message,
              'message',
              contains('multiples of 16'),
            ),
          ),
        );
      }
    },
  );

  test('PixArt requires 16-pixel dimensions', () async {
    final runtime = FakeStableDiffusionRuntime()..modelVersion = 'PixArt';
    addTearDown(runtime.close);
    final worker = await StableDiffusionImageWorker.start(
      _config,
      resolveCalls: runtime.resolver,
    );
    addTearDown(worker.dispose);
    worker.checkRequest(_request(width: 1024, height: 1024));
    worker.checkRequest(_request(width: 1040, height: 1024));
    for (final (width, height) in [(1032, 1024), (1024, 1032)]) {
      expect(
        () => worker.checkRequest(_request(width: width, height: height)),
        throwsA(
          isA<LlamaImageGenerationException>().having(
            (error) => error.message,
            'message',
            'PixArt requires width and height to be multiples of 16.',
          ),
        ),
      );
    }
  });

  test('ERNIE-Image requires 16-pixel dimensions', () async {
    final runtime = FakeStableDiffusionRuntime()..modelVersion = 'Ernie Image';
    addTearDown(runtime.close);
    final worker = await StableDiffusionImageWorker.start(
      _config,
      resolveCalls: runtime.resolver,
    );
    addTearDown(worker.dispose);
    worker.checkRequest(_request(width: 512, height: 512));
    worker.checkRequest(_request(width: 528, height: 512));
    for (final (width, height) in [(520, 512), (512, 520)]) {
      expect(
        () => worker.checkRequest(_request(width: width, height: height)),
        throwsA(
          isA<LlamaImageGenerationException>().having(
            (error) => error.message,
            'message',
            'ERNIE-Image requires width and height to be multiples of 16.',
          ),
        ),
      );
    }
  });

  test('Qwen Image 2.1 requires 32-pixel dimensions', () async {
    final runtime = FakeStableDiffusionRuntime()
      ..modelVersion = 'Qwen Image 2.1';
    addTearDown(runtime.close);
    final worker = await StableDiffusionImageWorker.start(
      _config,
      resolveCalls: runtime.resolver,
    );
    addTearDown(worker.dispose);
    worker.checkRequest(_request(width: 512, height: 512));
    worker.checkRequest(_request(width: 544, height: 512));
    for (final (width, height) in [(520, 512), (528, 512), (512, 528)]) {
      expect(
        () => worker.checkRequest(_request(width: width, height: height)),
        throwsA(
          isA<LlamaImageGenerationException>().having(
            (error) => error.message,
            'message',
            'Qwen Image 2.1 requires width and height to be multiples of 32.',
          ),
        ),
      );
    }
  });

  test('SDXL continues to accept 8-pixel dimensions', () async {
    final runtime = FakeStableDiffusionRuntime()..modelVersion = 'SDXL';
    addTearDown(runtime.close);
    final worker = await StableDiffusionImageWorker.start(
      _config,
      resolveCalls: runtime.resolver,
    );
    addTearDown(worker.dispose);
    worker.checkRequest(_request(width: 1032, height: 1024));
  });

  test('FLUX.2 dev continues to accept 8-pixel dimensions', () async {
    final runtime = FakeStableDiffusionRuntime()..modelVersion = 'Flux.2';
    addTearDown(runtime.close);
    final worker = await StableDiffusionImageWorker.start(
      _config,
      resolveCalls: runtime.resolver,
    );
    addTearDown(worker.dispose);
    worker.checkRequest(_request(width: 520, height: 512));
  });

  test('worker advertises and enforces the pinned sampling families', () async {
    for (final (family, exports, sde, heun, beta, ays) in [
      ('SD 1.x', true, true, true, true, true),
      ('SDXS (512-DS)', true, true, true, true, true),
      ('SDXL', true, true, true, true, true),
      ('SD 2.x', true, true, true, true, false),
      ('Flux', true, false, true, true, false),
      ('Z-Image', true, false, true, true, false),
      ('SD3.x', true, false, true, true, false),
      ('SeFi-Image', true, false, false, false, false),
      ('PiD', true, false, false, false, false),
      ('MiniT2I', true, false, true, false, false),
      ('MiniMax-H3-Image', true, false, true, false, false),
      ('SenseNova U1.5', true, false, true, false, false),
      ('Future family', true, false, false, false, false),
      ('', true, false, false, false, false),
      ('SD 1.x', false, true, true, true, false),
    ]) {
      final runtime = FakeStableDiffusionRuntime()
        ..modelVersion = family
        ..previewEnabled = exports;
      addTearDown(runtime.close);
      final worker = await StableDiffusionImageWorker.start(
        _config,
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);
      for (final (sampler, supported) in [
        (ImageGenerationSampler.dpmpp2mSde, sde),
        (ImageGenerationSampler.heun, heun),
        (ImageGenerationSampler.resMultistep, heun),
      ]) {
        expect(
          worker.supportedSamplers.contains(sampler),
          supported,
          reason: '$family $sampler',
        );
        if (!supported) {
          await expectLater(
            worker.generate(_request(sampler: sampler), (_, _) {}),
            throwsA(isA<LlamaUnsupportedException>()),
          );
        }
      }
      for (final (scheduler, supported) in [
        (ImageGenerationScheduler.beta, beta),
        (ImageGenerationScheduler.ays, ays),
      ]) {
        expect(
          worker.supportedSchedulers.contains(scheduler),
          supported,
          reason: '$family $scheduler',
        );
        if (!supported) {
          await expectLater(
            worker.generate(_request(scheduler: scheduler), (_, _) {}),
            throwsA(isA<LlamaUnsupportedException>()),
          );
        }
      }
      expect(
        runtime
            .calls('worker')
            .where((name) => name.startsWith('sd_dart_generate_image')),
        isEmpty,
      );
      if (family == 'SeFi-Image') {
        expect(worker.supportedSamplers, {ImageGenerationSampler.euler});
        expect(worker.supportedSchedulers, isEmpty);
        await worker.generate(
          _request(
            sampler: ImageGenerationSampler.lcm,
            scheduler: ImageGenerationScheduler.karras,
          ),
          (_, _) {},
        );
      }
    }
  });

  test('worker advertises and enforces custom sigma families', () async {
    for (final (family, supported) in [
      ('SD 1.x', true),
      ('SD 2.x', true),
      ('SDXS (512-DS)', true),
      ('P-H3-Image', true),
      ('Qwen Image 2.1', true),
      ('MiniT2I', false),
      ('SenseNova U1.5', false),
      ('MiniMax-H3-Image', false),
      ('SeFi-Image', false),
      ('PiD', false),
      ('', false),
    ]) {
      final runtime = FakeStableDiffusionRuntime()..modelVersion = family;
      addTearDown(runtime.close);
      final worker = await StableDiffusionImageWorker.start(
        _config,
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);
      expect(worker.supportsCustomSigmas, supported, reason: family);
      final generation = worker.generate(
        _request(sigmas: [2, 0.1, 0]),
        (_, _) {},
      );
      if (supported) {
        expect(await generation, hasLength(1));
      } else {
        await expectLater(
          generation,
          throwsA(isA<LlamaUnsupportedException>()),
        );
      }
      await runtime.flush();
      final calls = runtime.calls('worker');
      expect(calls.contains('sd_dart_generate_image_v2+held'), supported);
      expect(
        calls.where((call) => call.startsWith('sd_opt_set_floats')),
        supported
            ? ['sd_opt_set_floats:sample.sigmas:[2.0, 0.10000000149011612, 0.0]']
            : isEmpty,
      );
    }
  });

  test(
    'worker reports no custom sigma capability without the setter',
    () async {
      final runtime = FakeStableDiffusionRuntime()
        ..modelVersion = 'SD 1.x'
        ..hideSigmaSetter();
      addTearDown(runtime.close);
      final worker = await StableDiffusionImageWorker.start(
        _config,
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);
      expect(worker.supportsCustomSigmas, isFalse);
      expect(await worker.generate(_request(), (_, _) {}), hasLength(1));
    },
  );

  test(
    'worker refuses custom sigmas before generation without the setter',
    () async {
      for (final workerOnly in [false, true]) {
        final runtime = FakeStableDiffusionRuntime()
          ..modelVersion = 'SD 1.x'
          ..hideSigmaSetter(workerOnly: workerOnly);
        addTearDown(runtime.close);
        final worker = await StableDiffusionImageWorker.start(
          _config,
          resolveCalls: runtime.resolver,
        );
        addTearDown(worker.dispose);
        await expectLater(
          worker.generate(_request(sigmas: [2, 0.75, 0]), (_, _) {}),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains(workerOnly ? 'sd_opt_set_floats' : 'Custom sigmas'),
            ),
          ),
        );
        await runtime.flush();
        expect(
          runtime.calls('worker'),
          isNot(contains('sd_dart_generate_image_v2+held')),
        );
      }
    },
  );

  test('worker discards output after a custom sigma family changes', () async {
    final runtime = FakeStableDiffusionRuntime()..modelVersion = 'SD 1.x';
    addTearDown(runtime.close);
    final worker = await StableDiffusionImageWorker.start(
      _config,
      resolveCalls: runtime.resolver,
    );
    addTearDown(worker.dispose);
    final request = _request(sigmas: [2, 0.75, 0]);
    runtime.modelVersion = 'SD 2.x';
    expect(await worker.generate(request, (_, _) {}), hasLength(1));
    await runtime.flush();
    for (final family in [
      'SeFi-Image',
      'MiniT2I',
      'SenseNova U1.5',
      'MiniMax-H3-Image',
    ]) {
      runtime.clearCalls();
      runtime.modelVersion = family;
      await expectLater(
        worker.generate(request, (_, _) {}),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(contains('Custom sigmas'), contains(family)),
          ),
        ),
      );
      await runtime.flush();
      expect(
        runtime.calls('worker'),
        containsAllInOrder([
          'sd_dart_generate_image_v2+held',
          'sd_get_model_version_name+held',
          'sd_result_free+held',
        ]),
        reason: family,
      );
    }
    expect(await worker.generate(_request(), (_, _) {}), hasLength(1));
  });

  test(
    'worker refuses combinations with custom sigmas before native writes',
    () async {
      final runtime = FakeStableDiffusionRuntime()..modelVersion = 'SD 1.x';
      addTearDown(runtime.close);
      final worker = await StableDiffusionImageWorker.start(
        _config,
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);
      final rgb = ImageEditingPixels.rgb(
        width: 64,
        height: 64,
        pixels: Uint8List(64 * 64 * 3),
      );
      const sigmas = [2.0, 0.75, 0.0];
      for (final (request, field) in [
        (
          _request(
            sigmas: sigmas,
            scheduler: ImageGenerationScheduler.discrete,
          ),
          'scheduler',
        ),
        (_request(sigmas: sigmas, flowShift: 2), 'flowShift'),
        (_request(sigmas: sigmas, initialImage: rgb), 'image editing'),
        (
          _request(
            sigmas: sigmas,
            hiresFix: const ImageGenerationSessionHiresFix(
              width: 16,
              height: 16,
              steps: 2,
              denoisingStrength: 0.5,
              upscaler: ImageHiresUpscaler.latent,
            ),
          ),
          'hires fix',
        ),
        (
          _request(sigmas: sigmas, vaeTiling: const ImageVaeTiling()),
          'VAE tiling',
        ),
        (_request(sigmas: sigmas, circularX: true), 'seamless textures'),
        (
          _request(sigmas: sigmas, preview: const ImagePreviewOptions()),
          'preview',
        ),
        (_request(sigmas: sigmas, controlImage: rgb), 'ControlNet'),
        (
          _request(
            sigmas: sigmas,
            loras: const [
              ImageGenerationSessionLora(
                id: 'style',
                path: '/m/lora',
                scale: 1,
              ),
            ],
          ),
          'LoRA',
        ),
        (_request(sigmas: sigmas, references: [rgb]), 'reference editing'),
      ]) {
        await expectLater(
          worker.generate(request, (_, _) {}),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains(field),
            ),
          ),
        );
      }
      await expectLater(
        worker.generate(_request(sigmas: sigmas, steps: 1), (_, _) {}),
        throwsA(isA<LlamaImageGenerationException>()),
      );
      await runtime.flush();
      expect(
        runtime.calls('worker'),
        isNot(contains('sd_img_gen_opt_create+held')),
      );
    },
  );

  test(
    'custom sigma setter status is typed and the worker can be reused',
    () async {
      final runtime = FakeStableDiffusionRuntime()..modelVersion = 'SD 1.x';
      addTearDown(runtime.close);
      final allocations = calloc<Int32>(2);
      addTearDown(() => calloc.free(allocations));
      const sigmas = [6.0, 5.0, 4.0, 3.0, 2.0, 1.0, 0.0];
      final worker = await StableDiffusionImageWorker.start(
        _config,
        resolveCalls: runtime.resolver,
        generationAllocator: _CountingGenerationAllocator(
          allocations.address,
          sizeOf<Float>() * sigmas.length,
        ),
      );
      addTearDown(worker.dispose);
      final request = _request(steps: sigmas.length - 1, sigmas: sigmas);
      for (final (status, error) in [
        (
          sd.sd_status_t.SD_STATUS_UNKNOWN_KEY,
          isA<LlamaUnsupportedException>(),
        ),
        (
          sd.sd_status_t.SD_STATUS_UNSUPPORTED,
          isA<LlamaUnsupportedException>(),
        ),
        (
          sd.sd_status_t.SD_STATUS_INVALID_ARGUMENT,
          isA<LlamaInferenceException>(),
        ),
      ]) {
        runtime.rejectSigmasOption = status;
        await expectLater(worker.generate(request, (_, _) {}), throwsA(error));
        expect(allocations[0], 0, reason: 'arena released after $status');
      }
      expect(allocations[1], 3);
      runtime.rejectSigmasOption = sd.sd_status_t.SD_STATUS_OK;
      runtime.pauseAfter = 1;
      final generation = worker.generate(request, (_, _) {});
      await runtime.pausedIn(generation);
      expect(allocations[0], greaterThan(0));
      worker.cancel();
      runtime.resume();
      expect(await generation, isNull);
      expect(allocations[0], 0, reason: 'arena released after cancellation');
      runtime.pauseAfter = -1;
      expect(await worker.generate(request, (_, _) {}), hasLength(1));
      expect(allocations[0], 0, reason: 'arena released after success');
      expect(allocations[1], 5);
      await runtime.flush();
      expect(
        runtime.calls('worker').where((call) => call.startsWith('sd_opt_free')),
        hasLength(6),
      );
    },
  );

  for (final (sampler, scheduler, refreshedFamily) in [
    (ImageGenerationSampler.dpmpp2mSde, null, 'Flux'),
    (ImageGenerationSampler.heun, null, 'SeFi-Image'),
    (ImageGenerationSampler.resMultistep, null, 'SeFi-Image'),
    (null, ImageGenerationScheduler.ays, 'SD 2.x'),
    (null, ImageGenerationScheduler.beta, 'MiniT2I'),
  ]) {
    final selector = sampler?.name ?? scheduler!.name;
    test(
      'worker discards $selector output after a refresh to $refreshedFamily',
      () async {
        final runtime = FakeStableDiffusionRuntime()
          ..modelVersion = 'SD 1.x'
          ..previewEnabled = true;
        addTearDown(runtime.close);
        final worker = await StableDiffusionImageWorker.start(
          _config,
          resolveCalls: runtime.resolver,
        );
        addTearDown(worker.dispose);

        final request = _request(sampler: sampler, scheduler: scheduler);
        runtime.modelVersion = 'SDXL';
        expect(await worker.generate(request, (_, _) {}), isNotEmpty);
        await runtime.flush();
        runtime.clearCalls();

        runtime.modelVersion = refreshedFamily;
        await expectLater(
          worker.generate(request, (_, _) {}),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              allOf(contains(selector), contains(refreshedFamily)),
            ),
          ),
        );
        await runtime.flush();
        expect(
          runtime.calls('worker'),
          containsAllInOrder([
            'sd_dart_generate_image_v2+held',
            'sd_get_model_version_name+held',
            'sd_result_free+held',
          ]),
        );

        runtime.clearCalls();
        expect(
          await worker.generate(
            _request(
              sampler: ImageGenerationSampler.euler,
              scheduler: ImageGenerationScheduler.discrete,
            ),
            (_, _) {},
          ),
          isNotEmpty,
        );
        await runtime.flush();
        expect(
          runtime.calls('worker'),
          isNot(contains('sd_get_model_version_name+held')),
        );
      },
    );
  }

  test(
    'worker avoids the model-family getter after failed DPM++ SDE',
    () async {
      final runtime = FakeStableDiffusionRuntime()
        ..modelVersion = 'SD 1.x'
        ..generationErrors = 'model refresh failed';
      addTearDown(runtime.close);
      final worker = await StableDiffusionImageWorker.start(
        _config,
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);
      expect(
        await worker.generate(
          _request(sampler: ImageGenerationSampler.dpmpp2mSde),
          (_, _) {},
        ),
        isNull,
      );
      await runtime.flush();
      expect(
        runtime
            .calls('worker')
            .where((name) => name.startsWith('sd_get_model_version_name')),
        hasLength(1),
      );
    },
  );

  test(
    'worker preserves native unsupported status, redacts it and recovers',
    () async {
      final runtime = FakeStableDiffusionRuntime()
        ..modelVersion = 'SD 1.x'
        ..previewEnabled = true
        ..generationErrors = "scheduler ays refused model '/models/sdxs.gguf'"
        ..generationUnsupported = true;
      addTearDown(runtime.close);
      final worker = await StableDiffusionImageWorker.start(
        _config,
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);
      await expectLater(
        worker.generate(
          _request(scheduler: ImageGenerationScheduler.ays),
          (_, _) {},
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(contains('ays'), isNot(contains('/models/'))),
          ),
        ),
      );
      runtime.generationErrors = null;
      expect(await worker.generate(_request(), (_, _) {}), isNotEmpty);
    },
  );

  test(
    'invalid native options refuse selectors but preserve other errors',
    () async {
      final runtime = FakeStableDiffusionRuntime()
        ..modelVersion = 'SD 1.x'
        ..previewEnabled = true
        ..rejectSamplingOption = true;
      addTearDown(runtime.close);
      final worker = await StableDiffusionImageWorker.start(
        _config,
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);
      await expectLater(
        worker.generate(
          _request(sampler: ImageGenerationSampler.heun),
          (_, _) {},
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      await expectLater(
        worker.generate(
          _request(scheduler: ImageGenerationScheduler.beta),
          (_, _) {},
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      runtime.rejectInvalidPromptOption = true;
      await expectLater(
        worker.generate(_request(), (_, _) {}),
        throwsA(isA<LlamaInferenceException>()),
      );
    },
  );

  const previewConfig = ImageGenerationSessionConfig(
    files: {'model': '/models/checkpoint.gguf'},
    backend: 'cpu',
    threads: 2,
    previewRecipeVerified: true,
  );

  test('preview generation exposes native out-of-memory status', () async {
    final runtime = FakeStableDiffusionRuntime()
      ..previewEnabled = true
      ..requestStatus = sd.sd_status_t.SD_STATUS_OUT_OF_MEMORY;
    addTearDown(runtime.close);
    final worker = await StableDiffusionImageWorker.start(
      previewConfig,
      resolveCalls: runtime.resolver,
    );
    addTearDown(worker.dispose);
    await expectLater(
      worker.generateWithPreview(
        _request(preview: const ImagePreviewOptions(interval: 2)),
        (_, _) {},
        wantsPreview: () => false,
        onPreview: (_) {},
        setPreviewPoll: (_) {},
      ),
      throwsA(isA<LlamaImageOutOfMemoryException>()),
    );
  });

  test(
    'preview polling follows demand, delivers owned bytes and stops on cancel',
    () async {
      final runtime = FakeStableDiffusionRuntime()
        ..previewEnabled = true
        ..pauseAfter = 1;
      addTearDown(runtime.close);
      final timers = ManualProgressTimers();
      final worker = await StableDiffusionImageWorker.start(
        previewConfig,
        resolveCalls: runtime.resolver,
        progressTimer: timers.start,
      );
      addTearDown(worker.dispose);
      expect(worker.supportsSamplingPreviews, isTrue);

      final frames = <ImageGenerationPreview>[];
      var listening = false;
      void Function()? poll;
      final running = worker.generateWithPreview(
        _request(steps: 4, preview: const ImagePreviewOptions(interval: 2)),
        (_, _) {},
        wantsPreview: () => listening,
        onPreview: frames.add,
        setPreviewPoll: (callback) => poll = callback,
      );
      await runtime.pausedIn(running);
      expect(runtime.previewInterval, 2);
      runtime.publishPreviews(1);
      timers.poll();
      expect(runtime.previewReads, 0);

      listening = true;
      poll!();
      expect(frames.single.pixels, [1, 1, 1]);
      expect(frames.single.step, 2);
      listening = false;
      runtime.publishPreviews(3);
      timers.poll();
      expect(runtime.previewReads, 1);

      listening = true;
      runtime.previewBusy = true;
      poll!();
      expect(frames, hasLength(1));
      runtime.previewBusy = false;
      poll!();
      expect(frames.map((frame) => frame.sequence), [1, 4]);
      expect(frames.last.droppedCount, 2);
      expect(frames.last.pixels, [4, 4, 4]);
      expect(frames.first.pixels, [1, 1, 1]);

      worker.cancel();
      runtime.publishPreviews(1);
      timers.poll();
      expect(runtime.previewReads, 3);
      runtime.resume();
      expect(await running, isNull);
      expect(poll, isNull);
      expect(timers.active, 0);

      runtime.pauseAfter = -1;
      expect(await worker.generate(_request(), (_, _) {}), hasLength(1));
      await worker.dispose();
      expect(worker.supportsSamplingPreviews, isFalse);
    },
  );

  test(
    'the worker timer delivers batch previews, bounds reads and frees buffers',
    () async {
      final runtime = FakeStableDiffusionRuntime()
        ..previewEnabled = true
        ..pauseAfter = 1;
      addTearDown(runtime.close);
      final timers = ManualProgressTimers();
      final allocator = _CountingPreviewAllocator();
      final worker = await StableDiffusionImageWorker.start(
        previewConfig,
        resolveCalls: runtime.resolver,
        progressTimer: timers.start,
        previewAllocator: allocator,
      );
      addTearDown(worker.dispose);
      addTearDown(runtime.resume);

      final frames = <ImageGenerationPreview>[];
      final running = worker.generateWithPreview(
        _request(count: 2, steps: 4, preview: const ImagePreviewOptions()),
        (_, _) {},
        wantsPreview: () => true,
        onPreview: frames.add,
        setPreviewPoll: (_) {},
      );
      await runtime.pausedIn(running);
      for (final (pass, step, width, channels, size) in [
        (0, 1, 1, 3, 3),
        (3, 1, 1, 3, 3),
        (1, 0, 1, 3, 3),
        (1, 5, 1, 3, 3),
        (1, 1, 1, 2, 3),
        (1, 1, 0, 3, 0),
        (1, 1, 1, 3, 4),
        (1, 1, 1, 3, 6),
        (1, 1, 87382, 3, 262146),
      ]) {
        runtime.publishPreviews(
          1,
          samplePass: pass,
          step: step,
          width: width,
          channels: channels,
          byteSize: size,
        );
        timers.poll();
        expect(frames, isEmpty, reason: '$pass/$step/$width/$channels/$size');
      }

      runtime.publishPreviews(1, samplePass: 2);
      timers.poll();
      expect(frames.single.imageIndex, 1);
      expect(frames.single.imageCount, 2);
      expect(runtime.previewReads, 10);
      timers.poll();
      expect(runtime.previewAfter, frames.single.sequence);
      expect(frames, hasLength(1));
      expect(allocator.live.length, 2);

      runtime.resume();
      expect(await running, hasLength(2));
      expect(allocator.live, isEmpty);
    },
  );

  test(
    'preview native BUSY preserves the four-slot limit and allows retry',
    () async {
      final runtime = FakeStableDiffusionRuntime()
        ..previewEnabled = true
        ..previewSlotsFull = true;
      addTearDown(runtime.close);
      final worker = await StableDiffusionImageWorker.start(
        previewConfig,
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);
      Future<List<GeneratedImage>?> run() => worker.generateWithPreview(
        _request(preview: const ImagePreviewOptions()),
        (_, _) {},
        wantsPreview: () => false,
        onPreview: (_) {},
        setPreviewPoll: (_) {},
      );
      await expectLater(
        run(),
        throwsA(
          isA<LlamaStateException>().having(
            (error) => error.message,
            'limit',
            contains('four simultaneous'),
          ),
        ),
      );
      runtime.previewSlotsFull = false;
      expect(await run(), hasLength(1));
    },
  );

  test(
    'ordinary native BUSY does not report preview slot exhaustion',
    () async {
      final runtime = FakeStableDiffusionRuntime()
        ..previewEnabled = true
        ..ordinaryGenerationBusy = true;
      addTearDown(runtime.close);
      final worker = await StableDiffusionImageWorker.start(
        previewConfig,
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);
      expect(await worker.generate(_request(), (_, _) {}), isNull);
      runtime.ordinaryGenerationBusy = false;
      expect(await worker.generate(_request(), (_, _) {}), hasLength(1));
    },
  );

  test('a failed Metal command buffer disables preview capability', () async {
    final runtime = FakeStableDiffusionRuntime()..previewEnabled = true;
    addTearDown(runtime.close);
    final worker = await StableDiffusionImageWorker.start(
      previewConfig,
      resolveCalls: runtime.resolver,
    );
    addTearDown(worker.dispose);
    expect(worker.supportsSamplingPreviews, isTrue);
    runtime.generationErrors = _commandBufferFailed;
    Future<List<GeneratedImage>?> run() => worker.generateWithPreview(
      _request(preview: const ImagePreviewOptions()),
      (_, _) {},
      wantsPreview: () => false,
      onPreview: (_) {},
      setPreviewPoll: (_) {},
    );
    await expectLater(run(), throwsA(_reloadFailure));
    expect(worker.supportsSamplingPreviews, isFalse);
    await expectLater(run(), throwsA(_reloadFailure));
  });

  test(
    'preview generation refuses incompatible options and the ordinary entrypoint',
    () async {
      final runtime = FakeStableDiffusionRuntime()..previewEnabled = true;
      addTearDown(runtime.close);
      final worker = await StableDiffusionImageWorker.start(
        previewConfig,
        resolveCalls: runtime.resolver,
      );
      addTearDown(worker.dispose);
      const preview = ImagePreviewOptions();
      final image = ImageEditingPixels.rgb(
        width: 64,
        height: 64,
        pixels: Uint8List(64 * 64 * 3),
      );
      await expectLater(
        worker.generate(_request(preview: preview), (_, _) {}),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'entry point',
            contains('entry point'),
          ),
        ),
      );
      for (final (feature, request) in [
        (
          'VAE tiling',
          _request(preview: preview, vaeTiling: const ImageVaeTiling()),
        ),
        ('seamless textures', _request(preview: preview, circularX: true)),
        ('seamless textures', _request(preview: preview, circularY: true)),
        ('image editing', _request(preview: preview, initialImage: image)),
        ('ControlNet', _request(preview: preview, controlImage: image)),
        (
          'hires fix',
          _request(
            preview: preview,
            hiresFix: const ImageGenerationSessionHiresFix(
              width: 16,
              height: 16,
              steps: 2,
              denoisingStrength: 0.5,
              upscaler: ImageHiresUpscaler.latent,
            ),
          ),
        ),
        ('reference editing', _request(preview: preview, references: [image])),
        (
          'LoRA',
          _request(
            preview: preview,
            loras: const [
              ImageGenerationSessionLora(id: 'style', path: 'style', scale: 1),
            ],
          ),
        ),
      ]) {
        await expectLater(
          worker.generateWithPreview(
            request,
            (_, _) {},
            wantsPreview: () => false,
            onPreview: (_) {},
            setPreviewPoll: (_) {},
          ),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'incompatible option',
              contains('combined with $feature'),
            ),
          ),
        );
      }
    },
  );

  test(
    'previews are refused on the old runtime and on an unsupported model',
    () async {
      for (final (supportsExports, family, previewUnsupported) in [
        (false, 'SD 2.x', false),
        (true, 'SD 1.x', false),
        (true, 'SD 2.x', true),
      ]) {
        final runtime = FakeStableDiffusionRuntime()
          ..previewEnabled = supportsExports
          ..modelVersion = family
          ..previewUnsupported = previewUnsupported;
        try {
          final worker = await StableDiffusionImageWorker.start(
            previewConfig,
            resolveCalls: runtime.resolver,
          );
          try {
            expect(worker.supportsSamplingPreviews, isFalse);
            await expectLater(
              worker.generateWithPreview(
                _request(preview: const ImagePreviewOptions()),
                (_, _) {},
                wantsPreview: () => true,
                onPreview: (_) => fail('A preview escaped the refusal.'),
                setPreviewPoll: (_) =>
                    fail('A refused request started polling.'),
              ),
              throwsA(isA<LlamaUnsupportedException>()),
            );
            expect(await worker.generate(_request(), (_, _) {}), hasLength(1));
          } finally {
            await worker.dispose();
          }
        } finally {
          runtime.close();
        }
      }
    },
  );

  test(
    'a worker exit clears preview polling and surfaces its state error',
    () async {
      final runtime = FakeStableDiffusionRuntime()
        ..previewEnabled = true
        ..throwInGenerate = true;
      addTearDown(runtime.close);
      final timers = ManualProgressTimers();
      final worker = await StableDiffusionImageWorker.start(
        previewConfig,
        resolveCalls: runtime.resolver,
        progressTimer: timers.start,
      );
      addTearDown(worker.dispose);
      void Function()? poll;
      await expectLater(
        worker.generateWithPreview(
          _request(preview: const ImagePreviewOptions()),
          (_, _) {},
          wantsPreview: () => true,
          onPreview: (_) => fail('A failed generation emitted a preview.'),
          setPreviewPoll: (callback) => poll = callback,
        ),
        throwsA(isA<LlamaStateException>()),
      );
      expect(poll, isNull);
      expect(timers.active, 0);
      expect(worker.supportsSamplingPreviews, isFalse);
      expect(
        () =>
            worker.checkRequest(_request(preview: const ImagePreviewOptions())),
        throwsA(isA<LlamaStateException>()),
      );
      await expectLater(
        worker.generateWithPreview(
          _request(preview: const ImagePreviewOptions()),
          (_, _) {},
          wantsPreview: () => false,
          onPreview: (_) {},
          setPreviewPoll: (_) {},
        ),
        throwsA(
          isA<LlamaStateException>().having(
            (error) => error.message,
            'reload',
            contains('load the model again'),
          ),
        ),
      );
    },
  );

  test(
    'a worker whose runtime is missing fails its start and exits',
    () async {
      await expectLater(
        StableDiffusionImageWorker.start(_config),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    },
    skip: probeStableDiffusionRuntime().isAvailable
        ? 'the stable_diffusion runtime is bundled here'
        : false,
  );

  group('on a recording runtime', () {
    late FakeStableDiffusionRuntime runtime;
    late ManualProgressTimers timers;
    final workers = <StableDiffusionImageWorker>[];

    Future<StableDiffusionImageWorker> start({
      LlamaLogLevel logLevel = LlamaLogLevel.none,
      ImageGenerationSessionConfig config = _config,
    }) async {
      final worker = await StableDiffusionImageWorker.start(
        config,
        resolveCalls: runtime.resolver,
        progressTimer: timers.start,
        logLevel: logLevel,
      );
      workers.add(worker);
      return worker;
    }

    test(
      'required tiny-decoder policy fails closed on an older runtime before worker start',
      () async {
        await expectLater(
          start(
            config: const ImageGenerationSessionConfig(
              files: {'model': '/models/sdxs.gguf'},
              backend: 'gpu',
              threads: 1,
              requiresIntrinsicTinyDecoderV1: true,
            ),
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        await runtime.flush();
        expect(runtime.calls('worker'), isEmpty);
        expect(runtime.calls('caller'), isEmpty);
      },
    );

    test(
      'required tiny-decoder policy calls its native constructor and releases the context',
      () async {
        runtime.supportsIntrinsicTinyDecoderV1 = true;
        final worker = await start(
          config: const ImageGenerationSessionConfig(
            files: {'model': '/models/sdxs.gguf'},
            backend: 'cpu',
            threads: 1,
            requiresIntrinsicTinyDecoderV1: true,
          ),
        );
        await worker.dispose();
        await runtime.flush();
        expect(
          runtime.calls('worker'),
          contains('sd_dart_ctx_create_intrinsic_tiny_v2'),
        );
        expect(runtime.calls('worker'), contains('sd_dart_exit_free'));
      },
    );

    test(
      'worker capability loss returns a typed refusal before native creation',
      () async {
        runtime
          ..supportsIntrinsicTinyDecoderV1 = true
          ..intrinsicTinyMissingInWorker = true;
        await expectLater(
          start(
            config: const ImageGenerationSessionConfig(
              files: {'model': '/models/sdxs.gguf'},
              backend: 'cpu',
              threads: 1,
              requiresIntrinsicTinyDecoderV1: true,
            ),
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        await runtime.flush();
        expect(runtime.calls('worker'), isEmpty);
      },
    );

    test(
      'FP8 Metal preflight precedes native context creation, CPU forwards',
      () async {
        final directory = Directory.systemTemp.createTempSync('image-fp8-');
        addTearDown(() => directory.deleteSync(recursive: true));
        final file = File('${directory.path}/private-weights.bin')
          ..writeAsBytesSync(
            safetensorsHeader(
              [
                ('model.diffusion_model.weight', [1]),
              ],
              dtype: 'F8_E4M3',
              dataBytes: 1,
            ),
          );
        for (final backend in [null, 'gpu', 'MTL0']) {
          await expectLater(
            start(
              config: ImageGenerationSessionConfig(
                files: {'model': file.path},
                backend: backend,
                threads: 1,
              ),
            ),
            throwsA(isA<LlamaUnsupportedException>()),
          );
          await runtime.flush();
          expect(runtime.calls('worker'), isEmpty);
          expect(runtime.calls('caller'), isEmpty);
        }
        final worker = await start(
          config: ImageGenerationSessionConfig(
            files: {'model': file.path},
            backend: 'cpu',
            threads: 1,
          ),
        );
        await runtime.flush();
        expect(
          runtime
              .calls('worker')
              .any((call) => call.contains('sd_dart_ctx_create_v2')),
          isTrue,
        );
        await worker.dispose();
        runtime.clearCalls();
        file.writeAsBytesSync(
          safetensorsHeader([
            ('model.diffusion_model.weight', [1]),
          ], dataBytes: 2),
        );
        final metal = await start(
          config: ImageGenerationSessionConfig(
            files: {'model': file.path},
            backend: 'gpu',
            threads: 1,
          ),
        );
        await runtime.flush();
        expect(runtime.calls('worker'), contains('sd_dart_ctx_create_v2'));
        await metal.dispose();
      },
      skip: !(Platform.isMacOS || Platform.isIOS),
    );

    test(
      'a runtime that loads FP8 as F16 on Metal skips the preflight',
      () async {
        runtime.loadsFp8AsF16OnMetal = true;
        final directory = Directory.systemTemp.createTempSync('image-fp8-');
        addTearDown(() => directory.deleteSync(recursive: true));
        final file = File('${directory.path}/private-weights.bin')
          ..writeAsBytesSync(
            safetensorsHeader(
              [
                ('model.diffusion_model.weight', [1]),
              ],
              dtype: 'F8_E4M3',
              dataBytes: 1,
            ),
          );
        for (final model in [file.path, directory.path]) {
          for (final backend in [null, 'gpu', 'MTL0']) {
            final worker = await start(
              config: ImageGenerationSessionConfig(
                files: {'model': model},
                backend: backend,
                threads: 1,
              ),
            );
            await runtime.flush();
            expect(
              runtime.calls('worker'),
              contains('sd_dart_ctx_create_v2'),
              reason: '$model $backend',
            );
            await worker.dispose();
            runtime.clearCalls();
          }
        }
      },
      skip: !(Platform.isMacOS || Platform.isIOS),
    );

    /// A started worker, with the calls of its load forgotten.
    test('concurrent disposal waits for the same worker cleanup', () async {
      runtime.freeDelay = const Duration(milliseconds: 300);
      final worker = await start();
      final first = worker.dispose();
      final elapsed = Stopwatch()..start();
      await worker.dispose();
      elapsed.stop();
      expect(elapsed.elapsedMilliseconds, greaterThanOrEqualTo(200));
      await first;
    });

    /// A started worker, with the calls of its load forgotten.
    Future<StableDiffusionImageWorker> loaded({
      LlamaLogLevel logLevel = LlamaLogLevel.none,
    }) async {
      final worker = await start(logLevel: logLevel);
      await runtime.flush();
      runtime.clearCalls();
      return worker;
    }

    ImageGenerationSessionRequest edit({
      ImageGenerationScheduler scheduler = ImageGenerationScheduler.discrete,
    }) => ImageGenerationSessionRequest(
      prompt: 'edit',
      negativePrompt: '',
      width: 64,
      height: 64,
      steps: 4,
      guidanceScale: 1,
      seed: 42,
      count: 1,
      sampler: ImageGenerationSampler.euler,
      scheduler: scheduler,
      initialImage: ImageEditingPixels.rgb(
        width: 64,
        height: 64,
        pixels: Uint8List(64 * 64 * 3),
      ),
      strength: 0.5,
    );

    ImageGenerationSessionConfig editingConfig(String backend) =>
        ImageGenerationSessionConfig(
          files: const {'model': '/models/checkpoint.gguf'},
          backend: backend,
          threads: 1,
          imageEditingRecipeVerified: true,
          flashAttention: true,
          vaeDirectConvolution: backend == 'cpu',
        );

    Future<void> expectOutOfMemory(
      StableDiffusionImageWorker worker,
      ImageGenerationSessionRequest request,
    ) async {
      runtime.requestStatus = sd.sd_status_t.SD_STATUS_OUT_OF_MEMORY;
      await expectLater(
        worker.generate(request, (_, _) {}),
        throwsA(isA<LlamaImageOutOfMemoryException>()),
      );
    }

    test(
      'generation exposes native out-of-memory status and can retry',
      () async {
        final worker = await loaded();
        await expectOutOfMemory(worker, _request());
        runtime.requestStatus = sd.sd_status_t.SD_STATUS_GENERATION_FAILED;
        expect(await worker.generate(_request(), (_, _) {}), isNull);
        runtime.requestStatus = sd.sd_status_t.SD_STATUS_OK;
        expect(await worker.generate(_request(), (_, _) {}), hasLength(1));
      },
    );

    test(
      'backend failure takes precedence over out-of-memory status',
      () async {
        final worker = await loaded();
        runtime
          ..generationErrors = _backendInErrorState
          ..requestStatus = sd.sd_status_t.SD_STATUS_OUT_OF_MEMORY;
        await expectLater(
          worker.generate(_request(), (_, _) {}),
          throwsA(_reloadFailure),
        );

        await runtime.flush();
        runtime
          ..generationErrors = null
          ..requestStatus = sd.sd_status_t.SD_STATUS_OK
          ..clearCalls();
        await expectLater(
          worker.generate(_request(), (_, _) {}),
          throwsA(_reloadFailure),
        );
        await runtime.flush();
        expect(
          runtime
              .calls('worker')
              .where((call) => call.startsWith('sd_dart_generate_image')),
          isEmpty,
        );
      },
    );

    test(
      'worker cancellation takes precedence over out-of-memory status',
      () async {
        final worker = await loaded();
        runtime
          ..holdStart = true
          ..requestStatus = sd.sd_status_t.SD_STATUS_OUT_OF_MEMORY;
        final result = worker.generate(_request(), (_, _) {});
        await runtime.imageInputHeld();
        worker.cancel();
        runtime.holdStart = false;
        expect(await result, isNull);
      },
    );

    test('image editing exposes native out-of-memory status', () async {
      runtime.modelVersion = 'SD 1.x';
      final worker = await start(config: editingConfig('cpu'));
      await expectOutOfMemory(worker, edit());
    });

    for (final family in [
      'SD 1.x',
      'SD 2.x',
      'SDXL',
      'SD3.x',
      'Flux',
      'Z-Image',
      'Qwen Image',
      'SD 1.x Inpaint',
      'Instruct-Pix2Pix',
    ]) {
      for (final backend in ['cpu', 'gpu']) {
        test('editing admission for $family on $backend', () async {
          runtime.modelVersion = family;
          final worker = await start(config: editingConfig(backend));
          final supported = family == 'SD 1.x' || family == 'SD 2.x';
          expect(worker.supportsImageEditing, supported);
          await runtime.flush();
          runtime.clearCalls();
          if (supported) {
            expect(await worker.generate(edit(), (_, _) {}), hasLength(1));
          } else {
            await expectLater(
              worker.generate(edit(), (_, _) {}),
              throwsA(
                isA<LlamaUnsupportedException>().having(
                  (error) => error.message,
                  'detected family',
                  contains(family),
                ),
              ),
            );
            await runtime.flush();
            expect(runtime.calls('worker'), isEmpty);
          }
        });
      }
    }

    test(
      'editing refuses a refreshed family even with legacy selectors',
      () async {
        runtime.modelVersion = 'SD 2.x';
        final worker = await start(
          config: const ImageGenerationSessionConfig(
            files: {'model': '/models/checkpoint.gguf'},
            backend: 'cpu',
            threads: 1,
            imageEditingRecipeVerified: true,
          ),
        );
        await runtime.flush();
        runtime.clearCalls();
        runtime.modelVersion = 'SDXL';
        await expectLater(
          worker.generate(edit(), (_, _) {}),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'replacement family and recovery',
              allOf(
                contains('SDXL'),
                contains('Load a new ImageGenerationEngine'),
              ),
            ),
          ),
        );
        await runtime.flush();
        expect(
          runtime.calls('worker'),
          containsAllInOrder([
            'sd_dart_generate_image_v2+held',
            'sd_get_model_version_name+held',
            'sd_result_free+held',
          ]),
        );
        expect(await worker.generate(_request(), (_, _) {}), hasLength(1));
      },
    );

    test('editing refuses AYS after a refresh from SD 1.x to SD 2.x', () async {
      runtime
        ..modelVersion = 'SD 1.x'
        ..previewEnabled = true;
      final worker = await start(config: editingConfig('cpu'));
      final request = edit(scheduler: ImageGenerationScheduler.ays);
      expect(await worker.generate(request, (_, _) {}), hasLength(1));

      await runtime.flush();
      runtime.clearCalls();
      runtime.modelVersion = 'SD 2.x';
      await expectLater(
        worker.generate(request, (_, _) {}),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'scheduler, refreshed family and recovery',
            allOf(
              contains('ays'),
              contains('SD 2.x'),
              contains('Load a new ImageGenerationEngine'),
            ),
          ),
        ),
      );
      await runtime.flush();
      expect(
        runtime.calls('worker'),
        containsAllInOrder([
          'sd_dart_generate_image_v2+held',
          'sd_get_model_version_name+held',
          'sd_result_free+held',
        ]),
      );
    });

    test(
      'owned image inputs survive worker transport, held cancellation and reset',
      () async {
        runtime.modelVersion = 'SD 1.x';
        final worker = await start(
          config: const ImageGenerationSessionConfig(
            files: {'model': '/models/renamed.gguf'},
            backend: 'cpu',
            threads: 1,
            imageEditingRecipeVerified: true,
          ),
        );
        expect(worker.supportsImageEditing, isTrue);
        final rgb = Uint8List.fromList(
          List.generate(64 * 64 * 3, (i) => i % 251),
        );
        final mask = Uint8List.fromList(
          List.generate(64 * 64, (i) => i % 2 == 0 ? 0 : 255),
        );
        final image = ImageEditingPixels.rgb(
          width: 64,
          height: 64,
          pixels: rgb,
        );
        final ownedMask = ImageEditingPixels.mask(
          width: 64,
          height: 64,
          pixels: mask,
        );
        List<num> expected() => [
          64,
          64,
          3,
          rgb.fold<int>(0, (a, b) => a + b),
          [
            for (var i = 0; i < rgb.length; i++) rgb[i] * (i + 1),
          ].fold<int>(0, (a, b) => a + b),
          64,
          64,
          1,
          mask.fold<int>(0, (a, b) => a + b),
          [
            for (var i = 0; i < mask.length; i++) mask[i] * (i + 1),
          ].fold<int>(0, (a, b) => a + b),
          0.5,
        ];
        final original = expected();
        runtime
          ..holdStart = true
          ..pauseAfter = 0;
        final generation = worker.generate(
          ImageGenerationSessionRequest(
            prompt: 'edit',
            negativePrompt: '',
            width: 64,
            height: 64,
            steps: 4,
            guidanceScale: 1,
            seed: 42,
            count: 1,
            initialImage: image,
            mask: ownedMask,
            strength: 0.5,
          ),
          (_, _) {},
        );
        await runtime.imageInputHeld();
        expect(runtime.imageInputSnapshot(), original);
        rgb.fillRange(0, rgb.length, 0);
        mask.fillRange(0, mask.length, 0);
        image.pixels.fillRange(0, rgb.length, 255);
        ownedMask.pixels.fillRange(0, mask.length, 255);
        worker.cancel();
        runtime.holdStart = false;
        await runtime.pausedIn(generation);
        expect(runtime.imageInputSnapshot(afterHold: true), original);
        timers.poll();
        runtime.resume();
        expect(await generation, isNull);
        expect(runtime.liveInputTensors, 0);
        runtime.pauseAfter = -1;
        await worker.generate(_request(), (_, _) {});
        expect(runtime.imageInputSnapshot().take(10), everyElement(0));
        await runtime.flush();
        expect(
          runtime
              .calls('worker')
              .where((c) => c.startsWith('sd_dart_generate_image')),
          everyElement('sd_dart_generate_image_v2+held'),
        );
      },
    );

    group('LoRA', () {
      const loraConfig = ImageGenerationSessionConfig(
        files: {'model': '/models/sd15.safetensors'},
        backend: 'cpu',
        threads: 1,
        loras: {
          'lcm': '/models/lcm.safetensors',
          'style': '/models/style.safetensors',
        },
        loraRecipeVerified: true,
      );
      ImageGenerationSessionRequest loraRequest(
        List<ImageGenerationSessionLora> loras,
      ) => ImageGenerationSessionRequest(
        prompt: 'an apple',
        negativePrompt: '',
        width: 8,
        height: 8,
        steps: 2,
        guidanceScale: 1,
        seed: 7,
        count: 1,
        loras: loras,
      );
      const lcm = ImageGenerationSessionLora(
        id: 'lcm',
        path: '/models/lcm.safetensors',
        scale: 1,
      );
      const style = ImageGenerationSessionLora(
        id: 'style',
        path: '/models/style.safetensors',
        scale: .5,
      );

      test(
        'out-of-memory status takes precedence over LoRA refusal logs',
        () async {
          runtime
            ..modelVersion = 'SD 1.x'
            ..generationErrors =
                "required LoRA '/models/lcm.safetensors' applied no tensor to the model";
          final worker = await start(config: loraConfig);
          await expectOutOfMemory(worker, loraRequest([lcm]));
        },
      );

      test('adapters go through the required-LoRA call, other requests '
          'through the plain one', () async {
        runtime.modelVersion = 'SD 1.x';
        final worker = await start(config: loraConfig);
        expect(worker.supportsLoras, isTrue);
        runtime.clearCalls();
        expect(await worker.generate(loraRequest([lcm, style]), (_, _) {}), [
          isA<GeneratedImage>(),
        ]);
        expect(await worker.generate(_request(), (_, _) {}), [
          isA<GeneratedImage>(),
        ]);
        await runtime.flush();
        expect(
          runtime
              .calls('worker')
              .where((c) => c.startsWith('sd_dart_generate_image')),
          [
            'sd_dart_generate_image_required_loras_v2:2+held',
            'sd_dart_generate_image_v2+held',
          ],
        );
      });

      test('a refused adapter is LlamaImageLoraException naming it, and the '
          'model stays usable', () async {
        runtime.modelVersion = 'SD 1.x';
        final worker = await start(config: loraConfig);
        for (final (line, id) in [
          for (final reason in [
            'applied no tensor to the model',
            'is a high-noise LoRA, which image generation does not apply',
            'cannot be inspected',
            'has no diffusion or text-encoder tensors',
            'cannot be loaded',
            'matches no model weight',
          ])
            ("required LoRA '/models/lcm.safetensors' $reason", 'lcm'),
          (
            'required LoRA applied no tensor to the model: '
                '/models/style.safetensors',
            'style',
          ),
          (
            "cannot register required LoRA source '/models/lcm.safetensors'",
            'lcm',
          ),
          ('required LoRAs: 1 of 2 resolved', null),
        ]) {
          runtime.generationErrors = line;
          await expectLater(
            worker.generate(loraRequest([lcm, style]), (_, _) {}),
            throwsA(
              isA<LlamaImageLoraException>()
                  .having((error) => error.loraId, 'loraId', id)
                  .having(
                    (error) => error.message,
                    'message',
                    contains('applied no tensor to the model'),
                  ),
            ),
            reason: line,
          );
        }
        runtime.generationErrors = null;
        expect(await worker.generate(loraRequest([lcm]), (_, _) {}), [
          isA<GeneratedImage>(),
        ]);
      });

      test(
        'an unsupported LoRA weight reports its cause without the file path',
        () async {
          runtime
            ..modelVersion = 'SD 1.x'
            ..generationErrors =
                "LoRA '/models/lcm.safetensors' has unsupported tensor type 'i32' (down.weight)\n"
                "required LoRA '/models/lcm.safetensors' has a weight of an unsupported type";
          final worker = await start(config: loraConfig);
          await expectLater(
            worker.generate(loraRequest([lcm]), (_, _) {}),
            throwsA(
              isA<LlamaImageLoraException>()
                  .having((error) => error.loraId, 'loraId', 'lcm')
                  .having(
                    (error) => error.message,
                    'message',
                    allOf(
                      contains('unsupported tensor type'),
                      isNot(contains(lcm.path)),
                    ),
                  ),
            ),
          );
          runtime.generationErrors = null;
          expect(await worker.generate(_request(), (_, _) {}), [
            isA<GeneratedImage>(),
          ]);
        },
      );

      test(
        'a failure that names no LoRA stays a plain failed generation',
        () async {
          runtime.modelVersion = 'SD 1.x';
          final worker = await start(config: loraConfig);
          runtime.generationErrors = 'stable-diffusion.cpp:1 - sampling failed';
          expect(await worker.generate(loraRequest([lcm]), (_, _) {}), isNull);
        },
      );

      test(
        'adapters are refused before any native call without the '
        'verified recipe, the SD 1.x family or the required-LoRA call',
        () async {
          for (final kind in ['recipe', 'family', 'older']) {
            runtime.modelVersion = kind == 'family' ? 'SD 2.x' : 'SD 1.x';
            runtime.noRequiredLoras = kind == 'older';
            final worker = await start(
              config: kind == 'recipe'
                  ? const ImageGenerationSessionConfig(
                      files: {'model': '/models/sd15.safetensors'},
                      backend: 'cpu',
                      threads: 1,
                      loras: {'lcm': '/models/lcm.safetensors'},
                    )
                  : loraConfig,
            );
            expect(worker.supportsLoras, isFalse, reason: kind);
            await runtime.flush();
            runtime.clearCalls();
            await expectLater(
              worker.generate(loraRequest([lcm]), (_, _) {}),
              throwsA(isA<LlamaUnsupportedException>()),
              reason: kind,
            );
            await runtime.flush();
            expect(runtime.calls('worker'), isEmpty, reason: kind);
            await worker.dispose();
            runtime.noRequiredLoras = false;
          }
        },
      );

      test('the refusal parser matches only the adapters of the request', () {
        // The runtime appends the source location to every recorded error.
        expect(
          stableDiffusionRefusedLora(
            'required LoRA applied no tensor to the model: '
            '/models/style.safetensors --- diffusion_engine.cpp:1914',
            [lcm, style],
          ),
          'style',
        );
        expect(
          stableDiffusionRefusedLora(
            'required LoRA applied no tensor to the model: '
            '/models/style.safetensors.bak --- diffusion_engine.cpp:1914',
            [lcm, style],
          ),
          isNull,
        );
        // A path that only starts another one, before a space, is not it.
        const short = ImageGenerationSessionLora(
          id: 'short',
          path: '/models/my',
          scale: 1,
        );
        const spaced = ImageGenerationSessionLora(
          id: 'spaced',
          path: '/models/my lora.safetensors',
          scale: 1,
        );
        expect(
          stableDiffusionRefusedLora(
            'required LoRA applied no tensor to the model: '
            '/models/my lora.safetensors --- diffusion_engine.cpp:1914',
            [short, spaced],
          ),
          'spaced',
        );
        expect(
          stableDiffusionRefusedLora(
            'required LoRA applied no tensor to the model: /models/my',
            [short, spaced],
          ),
          'short',
        );
        expect(
          stableDiffusionRefusedLora(
            'required LoRA has no tensor for any model component: '
            '/models/style.safetensors',
            [lcm, style],
          ),
          'style',
        );
        expect(
          stableDiffusionRefusedLora(
            'required LoRA applied no tensor to the model: /other.safetensors',
            [lcm, style],
          ),
          isNull,
        );
        expect(
          stableDiffusionRefusedLora('unrelated: /models/lcm.safetensors', [
            lcm,
          ]),
          isNull,
        );
        expect(stableDiffusionLoraRefusalLogged('sampling failed'), isFalse);
      });
    });

    group('ControlNet', () {
      const controlConfig = ImageGenerationSessionConfig(
        files: {
          'model': '/models/renamed-sd15.safetensors',
          'controlNet': '/models/renamed-canny.safetensors',
        },
        backend: 'cpu',
        threads: 1,
        controlNetRecipeVerified: true,
      );
      final unionConfig = ImageGenerationSessionConfig(
        files: controlConfig.files,
        backend: 'gpu',
        threads: 1,
        flashAttention: true,
        controlNetRecipeVerified: true,
        controlNetUnionTypes: ImageControlNetType.values.toSet(),
      );

      ImageEditingPixels map() => ImageEditingPixels.rgb(
        width: 64,
        height: 64,
        pixels: Uint8List(64 * 64 * 3),
      );

      ImageGenerationSessionRequest controlRequest(
        ImageEditingPixels image, {
        ImageControlNetType? type,
      }) => ImageGenerationSessionRequest(
        prompt: 'a house',
        negativePrompt: '',
        width: 64,
        height: 64,
        steps: 4,
        guidanceScale: 7,
        seed: 42,
        count: 1,
        controlImage: image,
        controlStrength: 1.5,
        controlType: type,
      );

      test('ControlNet exposes native out-of-memory status', () async {
        runtime.modelVersion = 'SD 1.x';
        final worker = await start(config: controlConfig);
        await expectOutOfMemory(worker, controlRequest(map()));
      });

      test(
        'Union selector reaches native options and is reset for ordinary requests',
        () async {
          runtime.modelVersion = 'SDXL';
          final worker = await start(config: unionConfig);
          expect(worker.supportsControlNet, isTrue);
          for (final (type, name) in [
            (ImageControlNetType.canny, 'canny'),
            (ImageControlNetType.openpose, 'openpose'),
          ]) {
            expect(
              await worker.generate(
                controlRequest(map(), type: type),
                (_, _) {},
              ),
              isNotEmpty,
            );
            expect(runtime.controlTypeSnapshot(), name);
            expect(runtime.controlTypeSnapshot(afterHold: true), name);
          }
          expect(await worker.generate(_request(), (_, _) {}), isNotEmpty);
          expect(runtime.controlTypeSnapshot(), isNull);
        },
      );

      test(
        'ordinary SD 1.x refuses a selector before calling generate',
        () async {
          runtime.modelVersion = 'SD 1.x';
          final worker = await start(config: controlConfig);
          await runtime.flush();
          runtime.clearCalls();
          await expectLater(
            worker.generate(
              controlRequest(map(), type: ImageControlNetType.canny),
              (_, _) {},
            ),
            throwsA(isA<LlamaUnsupportedException>()),
          );
          await runtime.flush();
          expect(
            runtime.calls('worker'),
            isNot(contains(startsWith('sd_dart_generate_image_v2'))),
          );
          expect(
            await worker.generate(controlRequest(map()), (_, _) {}),
            isNotEmpty,
          );
          expect(runtime.controlTypeSnapshot(), isNull);
        },
      );

      test('Union rejects absent type and maps native type failures', () async {
        runtime.modelVersion = 'SDXL';
        final worker = await start(config: unionConfig);
        await runtime.flush();
        runtime.clearCalls();
        await expectLater(
          worker.generate(controlRequest(map()), (_, _) {}),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        await runtime.flush();
        expect(
          runtime.calls('worker'),
          isNot(contains(startsWith('sd_dart_generate_image_v2'))),
        );
        final request = controlRequest(map(), type: ImageControlNetType.canny);
        runtime.rejectControlType = true;
        await expectLater(
          worker.generate(request, (_, _) {}),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains('control_type'),
            ),
          ),
        );
        runtime.rejectControlType = false;
        for (final message in [
          'invalid type for this ControlNet',
          'this ControlNet is a union model and needs a control type',
          "control type 'tile' is not supported by this ControlNet Union",
        ]) {
          runtime.generationErrors = '$message /models/private-path';
          await expectLater(
            worker.generate(request, (_, _) {}),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                isNot(contains('/models/private-path')),
              ),
            ),
          );
        }
        runtime.generationErrors = null;
        expect(await worker.generate(request, (_, _) {}), isNotEmpty);
      });

      test(
        'Union rejects output after a native refresh to SDXL Inpaint',
        () async {
          runtime.modelVersion = 'SDXL';
          final worker = await start(config: unionConfig);
          runtime.holdStart = true;
          final generation = worker.generate(
            controlRequest(map(), type: ImageControlNetType.canny),
            (_, _) {},
          );
          await runtime.imageInputHeld();
          runtime
            ..modelVersion = 'SDXL Inpaint'
            ..holdStart = false;
          await expectLater(
            generation,
            throwsA(isA<LlamaUnsupportedException>()),
          );
        },
      );

      test('an Inpaint load cannot report Union capability', () async {
        runtime.modelVersion = 'SDXL Inpaint';
        final worker = await start(config: unionConfig);
        expect(worker.supportsControlNet, isFalse);
      });

      test('control input survives worker transport, held cancellation and '
          'reset, after the load proves the ControlNet', () async {
        runtime.modelVersion = 'SD 1.x';
        final worker = await start(config: controlConfig);
        expect(worker.modelVersion, 'SD 1.x');
        expect(worker.supportsControlNet, isTrue);
        expect(worker.supportsImageEditing, isFalse);
        expect(
          runtime.loadedFiles['controlNet'],
          '/models/renamed-canny.safetensors',
        );
        await runtime.flush();
        expect(
          runtime.calls('worker'),
          containsAllInOrder([
            'sd_dart_ctx_create_v2',
            'sd_dart_ctx_has_control_net_v2+held',
          ]),
        );
        final rgb = Uint8List.fromList(
          List.generate(64 * 64 * 3, (i) => i % 247),
        );
        final image = ImageEditingPixels.rgb(
          width: 64,
          height: 64,
          pixels: rgb,
        );
        final original = [
          64,
          64,
          3,
          rgb.fold<int>(0, (a, b) => a + b),
          [
            for (var i = 0; i < rgb.length; i++) rgb[i] * (i + 1),
          ].fold<int>(0, (a, b) => a + b),
          1.5,
        ];
        runtime
          ..holdStart = true
          ..pauseAfter = 0;
        final generation = worker.generate(controlRequest(image), (_, _) {});
        await runtime.imageInputHeld();
        expect(runtime.controlInputSnapshot(), original);
        rgb.fillRange(0, rgb.length, 0);
        image.pixels.fillRange(0, rgb.length, 255);
        worker.cancel();
        runtime.holdStart = false;
        await runtime.pausedIn(generation);
        expect(runtime.controlInputSnapshot(afterHold: true), original);
        timers.poll();
        runtime.resume();
        expect(await generation, isNull);
        runtime.pauseAfter = -1;
        await worker.generate(_request(), (_, _) {});
        expect(runtime.controlInputSnapshot().take(5), everyElement(0));
      });

      test(
        'a non-OK ControlNet residual failure surfaces only for control requests',
        () async {
          runtime.modelVersion = 'SD 1.x';
          final worker = await start(config: controlConfig);
          runtime.generationErrors = 'ControlNet did not return residuals';
          final image = ImageEditingPixels.rgb(
            width: 64,
            height: 64,
            pixels: Uint8List(64 * 64 * 3),
          );
          await expectLater(
            worker.generate(controlRequest(image), (_, _) {}),
            throwsA(
              isA<LlamaInferenceException>().having(
                (error) => error.message,
                'message',
                allOf(
                  contains('ControlNet'),
                  contains('failed the generation'),
                ),
              ),
            ),
          );
          expect(await worker.generate(_request(), (_, _) {}), isNull);
          runtime.returnImagesDespiteError = true;
          expect(await worker.generate(controlRequest(image), (_, _) {}), [
            isA<GeneratedImage>(),
          ]);
          runtime.generationErrors = null;
          expect(await worker.generate(controlRequest(image), (_, _) {}), [
            isA<GeneratedImage>(),
          ]);
        },
      );

      test('direct worker refuses control input without a proven ControlNet, '
          'its log or the SD 1.x family, before generation', () async {
        for (final kind in ['probe', 'older', 'no file', 'family']) {
          runtime.modelVersion = kind == 'family' ? 'SD 2.x' : 'SD 1.x';
          runtime.hideControlNet = kind == 'probe';
          runtime.olderRelease = kind == 'older';
          final worker = await start(
            config: kind == 'no file'
                ? const ImageGenerationSessionConfig(
                    files: {'model': '/models/sd15.safetensors'},
                    backend: 'cpu',
                    threads: 1,
                    controlNetRecipeVerified: true,
                  )
                : controlConfig,
          );
          expect(worker.supportsControlNet, isFalse, reason: kind);
          await runtime.flush();
          if (kind == 'no file') {
            expect(
              runtime.calls('worker'),
              isNot(contains('sd_dart_ctx_has_control_net_v2+held')),
            );
          }
          runtime.clearCalls();
          await expectLater(
            worker.generate(
              controlRequest(
                ImageEditingPixels.rgb(
                  width: 64,
                  height: 64,
                  pixels: Uint8List(64 * 64 * 3),
                ),
              ),
              (_, _) {},
            ),
            throwsA(isA<LlamaUnsupportedException>()),
            reason: kind,
          );
          await runtime.flush();
          expect(runtime.calls('worker'), isEmpty, reason: kind);
          await worker.dispose();
          runtime
            ..hideControlNet = false
            ..olderRelease = false;
        }
      });
    });

    group('reference image editing', () {
      const referenceConfig = ImageGenerationSessionConfig(
        files: {
          'diffusionModel': '/models/flux1-kontext-dev.gguf',
          'vae': '/models/ae.safetensors',
          'clipL': '/models/clip_l.gguf',
          't5xxl': '/models/t5xxl.gguf',
        },
        backend: 'gpu',
        threads: 1,
        verifiedReferenceEditingRecipe: ImageReferenceEditingRecipe.fluxKontext,
      );
      const kleinConfig = ImageGenerationSessionConfig(
        files: {
          'diffusionModel': '/models/klein.gguf',
          'vae': '/models/flux2-vae.safetensors',
          'llm': '/models/qwen3-4b.gguf',
        },
        backend: 'gpu',
        threads: 1,
        verifiedReferenceEditingRecipe: ImageReferenceEditingRecipe.flux2Klein,
      );
      ImageGenerationSessionRequest referenceRequest(
        List<ImageEditingPixels> references, {
        ImageReferenceEditingRecipe recipe =
            ImageReferenceEditingRecipe.fluxKontext,
      }) => ImageGenerationSessionRequest(
        prompt: 'make the fox blue',
        negativePrompt: '',
        width: 64,
        height: 128,
        steps: 4,
        guidanceScale: 1,
        seed: 42,
        count: 1,
        references: references,
        referenceRecipe: recipe,
      );
      List<int> snapshot(Uint8List pixels) => [
        64,
        128,
        3,
        pixels.fold<int>(0, (a, b) => a + b),
        [
          for (var i = 0; i < pixels.length; i++) pixels[i] * (i + 1),
        ].fold<int>(0, (a, b) => a + b),
      ];

      test('reference editing exposes native out-of-memory status', () async {
        runtime.modelVersion = 'Flux';
        final worker = await start(config: referenceConfig);
        await expectOutOfMemory(
          worker,
          referenceRequest([
            ImageEditingPixels.rgb(
              width: 64,
              height: 128,
              pixels: Uint8List(64 * 128 * 3),
            ),
          ]),
        );
      });

      test('the reference and preset reach the guarded generation and stay '
          'owned through a held cancel, and an ordinary request after it '
          'has none', () async {
        runtime.modelVersion = 'Flux';
        final worker = await start(config: referenceConfig);
        expect(worker, isA<ImageReferenceEditingSession>());
        expect(worker.supportsReferenceImageEditing, isTrue);
        final rgb = Uint8List.fromList(
          List.generate(64 * 128 * 3, (i) => i % 251),
        );
        final reference = ImageEditingPixels.rgb(
          width: 64,
          height: 128,
          pixels: rgb,
        );
        final original = [1, ...snapshot(rgb), ...List.filled(15, 0)];
        runtime
          ..holdStart = true
          ..pauseAfter = 0;
        final generation = worker.generate(
          referenceRequest([reference]),
          (_, _) {},
        );
        await runtime.imageInputHeld();
        expect(runtime.referenceInputSnapshot(), original);
        rgb.fillRange(0, rgb.length, 0);
        reference.pixels.fillRange(0, rgb.length, 255);
        worker.cancel();
        runtime.holdStart = false;
        await runtime.pausedIn(generation);
        expect(runtime.referenceInputSnapshot(afterHold: true), original);
        timers.poll();
        runtime.resume();
        expect(await generation, isNull);
        expect(runtime.liveInputTensors, 0);
        runtime.pauseAfter = -1;
        final images = await worker.generate(
          referenceRequest([reference]),
          (_, _) {},
        );
        expect(
          [for (final image in images!) (image.width, image.height)],
          [(64, 128)],
        );
        expect(runtime.liveInputTensors, 0);
        await worker.generate(_request(), (_, _) {});
        expect(runtime.referenceInputSnapshot(), everyElement(0));
        await runtime.flush();
        expect(
          runtime
              .calls('worker')
              .where((c) => c.startsWith('sd_dart_generate_image')),
          everyElement('sd_dart_generate_image_v2+held'),
        );
      });

      test(
        'FLUX.2 klein keeps four ordered references through cancellation, '
        'then accepts two references and clears them for a plain request',
        () async {
          runtime.modelVersion = 'Flux.2 klein';
          final worker = await start(config: kleinConfig);
          expect(worker.supportsReferenceImageEditing, isTrue);
          const recipe = ImageReferenceEditingRecipe.flux2Klein;
          ImageEditingPixels reference(int index) => ImageEditingPixels.rgb(
            width: 64,
            height: 128,
            pixels: Uint8List(64 * 128 * 3)
              ..[index] = 113
              ..[index + 10] = 17,
          );
          final references = [
            for (var index = 0; index < 4; index++) reference(index),
          ];
          final original = [
            4,
            for (final ref in references) ...snapshot(ref.pixels),
          ];
          runtime
            ..holdStart = true
            ..pauseAfter = 0;
          final generation = worker.generate(
            referenceRequest(references, recipe: recipe),
            (_, _) {},
          );
          await runtime.imageInputHeld();
          try {
            expect(runtime.referenceInputSnapshot(), original);
            for (final ref in references) {
              ref.pixels.fillRange(0, ref.pixels.length, 255);
            }
          } finally {
            worker.cancel();
            runtime.holdStart = false;
            await runtime.pausedIn(generation);
            timers.poll();
            runtime.resume();
          }
          expect(await generation, isNull);
          expect(runtime.referenceInputSnapshot(afterHold: true), original);
          expect(runtime.liveInputTensors, 0);

          runtime.pauseAfter = -1;
          final two = [reference(1), reference(0)];
          final images = await worker.generate(
            referenceRequest(two, recipe: recipe),
            (_, _) {},
          );
          expect(images, hasLength(1));
          expect(runtime.referenceInputSnapshot(), [
            2,
            for (final ref in two) ...snapshot(ref.pixels),
            ...List.filled(10, 0),
          ]);
          expect(runtime.liveInputTensors, 0);
          await worker.generate(_request(), (_, _) {});
          expect(runtime.referenceInputSnapshot(), everyElement(0));
          await worker.dispose();
          expect(worker.supportsReferenceImageEditing, isFalse);
          await expectLater(
            worker.generate(referenceRequest(two, recipe: recipe), (_, _) {}),
            throwsA(isA<LlamaStateException>()),
          );
        },
      );

      test('FLUX.2 klein exposes native out-of-memory status', () async {
        runtime.modelVersion = 'Flux.2 klein';
        final worker = await start(config: kleinConfig);
        final reference = ImageEditingPixels.rgb(
          width: 64,
          height: 128,
          pixels: Uint8List(64 * 128 * 3),
        );
        await expectOutOfMemory(
          worker,
          referenceRequest([
            reference,
            reference,
          ], recipe: ImageReferenceEditingRecipe.flux2Klein),
        );
        expect(runtime.liveInputTensors, 0);
      });

      test('direct worker refuses unqualified FLUX.2 klein requests', () async {
        final ref = ImageEditingPixels.rgb(
          width: 64,
          height: 128,
          pixels: Uint8List(64 * 128 * 3),
        );
        const klein = ImageReferenceEditingRecipe.flux2Klein;
        for (final (version, config, recipe, count) in [
          ('Flux.2 klein', kleinConfig, klein, 5),
          (
            'Flux.2 klein',
            kleinConfig,
            ImageReferenceEditingRecipe.fluxKontext,
            1,
          ),
          ('Flux', kleinConfig, klein, 1),
          (
            'Flux.2 klein',
            const ImageGenerationSessionConfig(
              files: {'diffusionModel': '/models/klein.gguf'},
              backend: 'gpu',
              threads: 1,
            ),
            klein,
            1,
          ),
        ]) {
          runtime.modelVersion = version;
          final worker = await start(config: config);
          await runtime.flush();
          runtime.clearCalls();
          await expectLater(
            worker.generate(
              referenceRequest(List.filled(count, ref), recipe: recipe),
              (_, _) {},
            ),
            throwsA(isA<LlamaUnsupportedException>()),
          );
          await runtime.flush();
          expect(runtime.calls('worker'), isEmpty);
          await worker.dispose();
        }
      });

      test('direct worker refuses references without recipe proof, for '
          'another family and in another number, before generation', () async {
        final reference = ImageEditingPixels.rgb(
          width: 64,
          height: 128,
          pixels: Uint8List(64 * 128 * 3),
        );
        for (final kind in ['no proof', 'family', 'two']) {
          runtime.modelVersion = kind == 'family' ? 'Flux Fill' : 'Flux';
          final worker = await start(
            config: kind == 'no proof'
                ? const ImageGenerationSessionConfig(
                    files: {'diffusionModel': '/models/flux1-dev.gguf'},
                    backend: 'gpu',
                    threads: 1,
                  )
                : referenceConfig,
          );
          expect(
            worker.supportsReferenceImageEditing,
            kind == 'two',
            reason: kind,
          );
          await runtime.flush();
          runtime.clearCalls();
          await expectLater(
            worker.generate(
              referenceRequest(
                kind == 'two' ? [reference, reference] : [reference],
              ),
              (_, _) {},
            ),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                contains('eference'),
              ),
            ),
            reason: kind,
          );
          await runtime.flush();
          expect(runtime.calls('worker'), isEmpty, reason: kind);
          await worker.dispose();
        }
      });
    });

    group('hires fix', () {
      const hiresConfig = ImageGenerationSessionConfig(
        files: {'model': '/models/sd15.safetensors'},
        backend: 'cpu',
        threads: 1,
        hiresFixRecipeVerified: true,
      );
      ImageGenerationSessionRequest hiresRequest({
        int steps = 3,
        int hiresSteps = 2,
        int count = 1,
        ImageVaeTiling? tiling,
      }) => ImageGenerationSessionRequest(
        prompt: 'a fox',
        negativePrompt: '',
        width: 64,
        height: 128,
        steps: steps,
        guidanceScale: 7,
        seed: 42,
        count: count,
        vaeTiling: tiling,
        hiresFix: ImageGenerationSessionHiresFix(
          width: 128,
          height: 192,
          steps: hiresSteps,
          denoisingStrength: 0.55,
          upscaler: ImageHiresUpscaler.latent,
        ),
      );

      test('hires fix exposes native out-of-memory status', () async {
        runtime.modelVersion = 'SD 1.x';
        final worker = await start(config: hiresConfig);
        await expectOutOfMemory(worker, hiresRequest());
      });

      test('the pass reaches the guarded generation, both passes report '
          'progress, and an ordinary request after it has none', () async {
        runtime.modelVersion = 'SD 1.x';
        final worker = await start(config: hiresConfig);
        expect(worker.supportsHiresFix, isTrue);
        await runtime.flush();
        runtime.clearCalls();
        final progress = <(int, int)>[];
        final images = await worker.generate(
          hiresRequest(count: 2),
          (step, steps) => progress.add((step, steps)),
        );
        expect(
          [for (final image in images!) (image.width, image.height)],
          [(128, 192), (128, 192)],
        );
        final (
          enabled,
          upscaler,
          width,
          height,
          steps,
          strength,
          scale,
          sigmas,
          modelPath,
        ) = runtime.lastHires;
        expect(
          (enabled, width, height, steps, scale, sigmas, modelPath),
          (true, 128, 192, 2, 0.0, 0, 0),
        );
        expect(upscaler, 1);
        expect(strength, closeTo(0.55, 0.000001));
        expect(progress, [
          ..._upstreamReports(steps: 3, count: 2),
          ..._upstreamReports(steps: 2, count: 2),
        ]);
        await runtime.flush();
        expect(runtime.calls('worker'), _generateCalls);

        final plain = await worker.generate(_request(), (_, _) {});
        expect((plain!.single.width, plain.single.height), (8, 8));
        expect(runtime.lastHires.$1, isFalse);
        expect(runtime.lastHires.$3, 0);
      });

      test('a cancel during the second pass stops it before its next step '
          'and returns no images', () async {
        runtime.modelVersion = 'SD 2.x';
        final worker = await start(config: hiresConfig);
        // 4 first-pass reports, then 0/3 and 1/3 of the second pass.
        runtime.pauseAfter = 6;
        final progress = <(int, int)>[];
        final generation = worker.generate(
          hiresRequest(hiresSteps: 3),
          (step, steps) => progress.add((step, steps)),
        );
        await runtime.pausedIn(generation);
        worker.cancel();
        runtime.resume();
        expect(await generation, isNull);
        expect(progress, [
          ..._upstreamReports(steps: 3, count: 1),
          (0, 3),
          (1, 3),
        ]);
        runtime.pauseAfter = -1;
        expect(await worker.generate(hiresRequest(), (_, _) {}), hasLength(1));
      });

      test('direct worker refuses a hires fix without recipe proof, for '
          'another family, and combined with another input, before '
          'generation', () async {
        for (final kind in ['no proof', 'family', 'tiling']) {
          runtime.modelVersion = switch (kind) {
            'family' => 'SDXL',
            'tiling' => 'SD 2.x',
            _ => 'SD 1.x',
          };
          final worker = await start(
            config: switch (kind) {
              'no proof' => _config,
              // Tiling alone is admitted, so only the combination refuses.
              'tiling' => const ImageGenerationSessionConfig(
                files: {'model': '/models/sd-turbo.gguf'},
                backend: 'cpu',
                threads: 1,
                hiresFixRecipeVerified: true,
                vaeTilingRecipeVerified: true,
              ),
              _ => hiresConfig,
            },
          );
          expect(worker.supportsHiresFix, kind == 'tiling', reason: kind);
          await runtime.flush();
          runtime.clearCalls();
          await expectLater(
            worker.generate(
              hiresRequest(
                tiling: kind == 'tiling' ? const ImageVaeTiling() : null,
              ),
              (_, _) {},
            ),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'message',
                contains('hires fix'),
              ),
            ),
            reason: kind,
          );
          await runtime.flush();
          expect(runtime.calls('worker'), isEmpty, reason: kind);
          await worker.dispose();
        }
      });
    });

    test(
      'direct worker refuses image editing without recipe proof before generation',
      () async {
        final worker = await loaded();
        expect(worker.supportsImageEditing, isFalse);
        await expectLater(
          worker.generate(
            ImageGenerationSessionRequest(
              prompt: 'edit',
              negativePrompt: '',
              width: 64,
              height: 64,
              steps: 1,
              guidanceScale: 1,
              seed: 42,
              count: 1,
              initialImage: ImageEditingPixels.rgb(
                width: 64,
                height: 64,
                pixels: Uint8List(64 * 64 * 3),
              ),
              strength: 0.5,
            ),
            (_, _) {},
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        await runtime.flush();
        expect(runtime.calls('worker'), isEmpty);
        expect(runtime.calls('caller'), isEmpty);
      },
    );

    test(
      'tiling survives worker transport and resets on the next request',
      () async {
        final worker = await start(
          config: const ImageGenerationSessionConfig(
            files: {'model': '/models/renamed.gguf'},
            backend: 'cpu',
            threads: 1,
            vaeTilingRecipeVerified: true,
          ),
        );
        await worker.generate(
          const ImageGenerationSessionRequest(
            prompt: 'a',
            negativePrompt: '',
            width: 512,
            height: 512,
            steps: 1,
            guidanceScale: 1,
            seed: 42,
            count: 1,
            vaeTiling: ImageVaeTiling(
              tileWidth: 128,
              tileHeight: 256,
              overlap: 0.25,
            ),
          ),
          (_, _) {},
        );
        expect(runtime.lastVaeTiling, (true, 128, 256, 0.25, 0.0, 0.0));
        await worker.generate(_request(), (_, _) {});
        expect(runtime.lastVaeTiling.$1, isFalse);
        await runtime.flush();
        expect(
          runtime
              .calls('worker')
              .where((c) => c == 'sd_dart_generate_image_v2+held')
              .length,
          2,
        );
      },
    );

    test(
      'direct worker tiling without decoder proof makes no native call',
      () async {
        final worker = await loaded();
        await expectLater(
          worker.generate(
            const ImageGenerationSessionRequest(
              prompt: 'a',
              negativePrompt: '',
              width: 512,
              height: 512,
              steps: 1,
              guidanceScale: 1,
              seed: 42,
              count: 1,
              vaeTiling: ImageVaeTiling(),
            ),
            (_, _) {},
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        await runtime.flush();
        expect(runtime.calls('caller'), isEmpty);
        expect(runtime.calls('worker'), isEmpty);
        await worker.generate(_request(), (_, _) {});
      },
    );

    test(
      'direct worker circular requests reject an unqualified native family',
      () async {
        final worker = await loaded();
        await expectLater(
          worker.generate(
            const ImageGenerationSessionRequest(
              prompt: 'stone',
              negativePrompt: '',
              width: 512,
              height: 512,
              steps: 4,
              guidanceScale: 1,
              seed: 42,
              count: 1,
              circularX: true,
            ),
            (_, _) {},
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        await runtime.flush();
        expect(runtime.calls('caller'), isEmpty);
        expect(runtime.calls('worker'), isEmpty);
        await worker.generate(_request(), (_, _) {});
      },
    );

    /// The records the calling isolate's logger hands its handler from now
    /// on, at [level].
    List<(LlamaLogLevel, String)> records({
      LlamaLogLevel level = LlamaLogLevel.debug,
    }) {
      final records = <(LlamaLogLevel, String)>[];
      final logger = LlamaLogger.instance;
      final previous = logger.level;
      logger
        ..setLevel(level)
        ..setHandler((record) => records.add((record.level, record.message)));
      addTearDown(() {
        logger
          ..setLevel(previous)
          ..setHandler(null);
      });
      return records;
    }

    setUp(() {
      runtime = FakeStableDiffusionRuntime();
      timers = ManualProgressTimers();
      StableDiffusionImageWorker.debugResetLogPositionForTesting();
    });

    tearDown(() async {
      for (final worker in workers) {
        await worker.dispose();
      }
      workers.clear();
      runtime.close();
    });

    test('a load enables the recorder before the worker creates its tracked '
        'context, and holds the context for its exit-free', () async {
      final worker = await start();
      await runtime.flush();

      expect(runtime.calls('caller'), _startCalls);
      expect(runtime.calls('worker'), _loadCalls);
      expect(worker.modelVersion, 'SD 2.x');
    });

    test('a load writes its files into the parameters after the runtime '
        'initialized them', () async {
      await start();

      expect(runtime.loadedModelPath, '/models/sdxs.gguf');
    });

    for (final capacity in [null, 0, 1, 64]) {
      test(
        'worker load reads conditioning capacity $capacity across isolates',
        () async {
          await start(
            config: ImageGenerationSessionConfig(
              files: _config.files,
              backend: _config.backend,
              threads: _config.threads,
              conditioningCacheSize: capacity,
            ),
          );
          expect(runtime.loadedConditioningCacheSize, capacity ?? 4);
        },
      );
    }

    test('a generation marks its start, reads the reports after the reply '
        'and stops its timer', () async {
      runtime.loadReports = 3;
      final worker = await loaded();
      final progress = <(int, int)>[];

      final images = await worker.generate(
        _request(),
        (step, steps) => progress.add((step, steps)),
      );
      await runtime.flush();

      expect(runtime.calls('caller'), [
        'sd_dart_progress_read:mark',
        'sd_dart_progress_read',
      ]);
      expect(runtime.calls('worker'), _generateCalls);
      expect(progress, [(0, 2), (1, 2), (2, 2)]);
      expect(timers.intervals, [const Duration(milliseconds: 50)]);
      expect(timers.active, 0);
      final GeneratedImage image = images!.single;
      expect((image.width, image.height, image.channels), (8, 8, 3));
      expect(image.pixels, List.filled(8 * 8 * 3, 1));
    });

    test('a poll during a generation delivers the reports so far, and the '
        'events of a batch of three match the unpolled stream', () async {
      final worker = await loaded();
      runtime.pauseAfter = 7;
      const steps = 4;
      const count = 3;
      final tracker = ImageGenerationProgressTracker(
        steps: steps,
        imageCount: count,
      );
      final events = <String>[];
      final generation = worker.generate(
        _request(steps: steps, count: count),
        (step, total) =>
            events.addAll(tracker.onNativeProgress(step, total).map(_describe)),
      );
      await runtime.pausedIn(generation);

      expect(events, isEmpty);
      timers.poll();
      expect(events, [
        'sampling 0/4 image 0/3',
        'sampling 1/4 image 0/3',
        'sampling 2/4 image 0/3',
        'sampling 3/4 image 0/3',
        'sampling 4/4 image 0/3',
        'sampling 0/4 image 1/3',
        'sampling 1/4 image 1/3',
      ]);
      runtime.resume();
      final images = await generation;
      await runtime.flush();

      final reference = ImageGenerationProgressTracker(
        steps: steps,
        imageCount: count,
      );
      expect(events, [
        for (final (step, total) in _upstreamReports(
          steps: steps,
          count: count,
        ))
          ...reference.onNativeProgress(step, total).map(_describe),
      ]);
      expect(events, hasLength(16));
      expect(events.last, 'decoding 0/3 image 2/3');
      expect(runtime.calls('caller'), [
        'sd_dart_progress_read:mark',
        'sd_dart_progress_read',
        'sd_dart_progress_read',
      ]);
      expect([for (final image in images!) image.pixels.first], [1, 2, 3]);
    });

    test('a second generation reads only its own reports', () async {
      final worker = await loaded();
      final first = <(int, int)>[];
      final second = <(int, int)>[];

      await worker.generate(_request(steps: 3), (a, b) => first.add((a, b)));
      await worker.generate(
        _request(steps: 1, count: 2),
        (a, b) => second.add((a, b)),
      );

      expect(first, _upstreamReports(steps: 3, count: 1));
      expect(second, _upstreamReports(steps: 1, count: 2));
    });

    test('reads until it holds the newest report when there are more than '
        'one read returns', () async {
      final worker = await loaded();
      runtime.decodeReports = 200;
      final progress = <(int, int)>[];

      await worker.generate(
        _request(steps: 4, count: 3),
        (step, steps) => progress.add((step, steps)),
      );
      await runtime.flush();

      expect(progress, _upstreamReports(steps: 4, count: 3, tiles: 200));
      // 215 reports, 64 a read.
      expect(runtime.calls('caller'), [
        'sd_dart_progress_read:mark',
        for (var read = 0; read < 4; read++) 'sd_dart_progress_read',
      ]);
    });

    test('one poll stops after 64 reads of a runtime that reports faster '
        'than it is read', () async {
      final worker = await loaded();
      runtime.pauseAfter = 0;
      var delivered = 0;
      final generation = worker.generate(_request(), (_, _) => delivered++);
      await runtime.pausedIn(generation);
      runtime.reportsPerRead = 100;

      timers.poll();
      await runtime.flush();

      expect(runtime.calls('caller'), [
        'sd_dart_progress_read:mark',
        for (var read = 0; read < 64; read++) 'sd_dart_progress_read',
      ]);
      expect(delivered, 64 * 64);
      runtime.reportsPerRead = 0;
      runtime.resume();
      await generation;
    });

    test('delivers the reports the runtime still has, in order, when it '
        'dropped older ones, and warns once', () async {
      runtime.close();
      runtime = FakeStableDiffusionRuntime(history: 8);
      final warnings = <String>[];
      final logger = LlamaLogger.instance;
      final level = logger.level;
      logger
        ..setLevel(LlamaLogLevel.warn)
        ..setHandler((record) => warnings.add(record.message));
      addTearDown(() {
        logger
          ..setLevel(level)
          ..setHandler(null);
      });
      final worker = await loaded();
      runtime.pauseAfter = 3;
      final progress = <(int, int)>[];
      final generation = worker.generate(
        _request(steps: 9, count: 2),
        (step, steps) => progress.add((step, steps)),
      );
      await runtime.pausedIn(generation);
      timers.poll();
      expect(progress, [(0, 9), (1, 9), (2, 9)]);

      runtime.resume();
      await generation;

      // 20 reports; the 17 after the poll leave the newest 8.
      final all = _upstreamReports(steps: 9, count: 2);
      expect(progress, [...all.take(3), ...all.skip(12)]);
      expect(warnings, hasLength(1));
      expect(warnings.single, contains('dropped 9 image-generation'));

      warnings.clear();
      progress.clear();
      runtime.pauseAfter = -1;
      await worker.generate(
        _request(steps: 2),
        (step, steps) => progress.add((step, steps)),
      );
      expect(progress, _upstreamReports(steps: 2, count: 1));
      expect(warnings, isEmpty);
    });

    test('the largest request cannot record more reports than the runtime '
        'keeps', () {
      expect(
        ImageGenerationRequest.maxCount * (ImageGenerationRequest.maxSteps + 1),
        lessThanOrEqualTo(StableDiffusionCalls.progressHistory),
      );
      // A hires pass can run one step more than asked.
      expect(
        ImageHiresFix.maxCount *
            (ImageGenerationRequest.maxSteps +
                1 +
                ImageGenerationRequest.maxSteps +
                2),
        lessThanOrEqualTo(StableDiffusionCalls.progressHistory),
      );
    });

    test('a cancel that the starting generation cleared is applied again by '
        'the next poll', () async {
      final worker = await loaded();
      runtime
        ..holdStart = true
        ..pauseAfter = 0;
      final progress = <(int, int)>[];
      final generation = worker.generate(
        _request(steps: 4),
        (step, steps) => progress.add((step, steps)),
      );
      worker.cancel();
      expect(runtime.cancelPending, isTrue);
      runtime.holdStart = false;
      await runtime.pausedIn(generation);
      expect(runtime.cancelPending, isFalse);

      timers.poll();
      expect(runtime.cancelPending, isTrue);
      runtime.resume();

      expect(await generation, isNull);
      await runtime.flush();
      expect(runtime.calls('caller'), [
        'sd_dart_progress_read:mark',
        'sd_dart_cancel_generation',
        'sd_dart_cancel_generation',
        'sd_dart_progress_read',
        'sd_dart_progress_read',
      ]);
      expect(runtime.calls('worker'), [
        'sd_img_gen_opt_create+held',
        'sd_dart_generate_image_v2+held',
        'sd_dart_last_error',
        'sd_opt_free+held',
      ]);
      expect(progress, [(0, 4)]);
    });

    test('a cancel during a generation stops it before the next step, and '
        'the next generation is not cancelled', () async {
      final worker = await loaded();
      runtime.pauseAfter = 2;
      final progress = <(int, int)>[];
      final generation = worker.generate(
        _request(steps: 4),
        (step, steps) => progress.add((step, steps)),
      );
      await runtime.pausedIn(generation);
      timers.poll();
      worker.cancel();
      runtime.resume();

      expect(await generation, isNull);
      await runtime.flush();
      expect(runtime.calls('caller'), [
        'sd_dart_progress_read:mark',
        'sd_dart_progress_read',
        'sd_dart_cancel_generation',
        'sd_dart_progress_read',
      ]);
      expect(progress, [(0, 4), (1, 4)]);

      runtime.clearCalls();
      runtime.pauseAfter = 1;
      final next = worker.generate(_request(), (_, _) {});
      await runtime.pausedIn(next);
      timers.poll();
      runtime.resume();
      expect(await next, hasLength(1));
      await runtime.flush();
      expect(runtime.calls('caller'), [
        'sd_dart_progress_read:mark',
        'sd_dart_progress_read',
        'sd_dart_progress_read',
      ]);
    });

    test('a cancel with no generation running is not applied to the next '
        'one', () async {
      final worker = await loaded();
      worker.cancel();
      runtime.pauseAfter = 0;
      final generation = worker.generate(_request(), (_, _) {});
      await runtime.pausedIn(generation);
      timers.poll();
      runtime.resume();

      expect(await generation, hasLength(1));
      await runtime.flush();
      expect(runtime.calls('caller'), [
        'sd_dart_cancel_generation',
        'sd_dart_progress_read:mark',
        'sd_dart_progress_read',
        'sd_dart_progress_read',
      ]);
    });

    test(
      'the default timer delivers progress while the generation runs',
      () async {
        final worker = await StableDiffusionImageWorker.start(
          _config,
          resolveCalls: runtime.resolver,
        );
        workers.add(worker);
        runtime.pauseAfter = 2;
        final progress = <(int, int)>[];
        final polled = Completer<void>();
        final generation = worker.generate(_request(steps: 4), (step, steps) {
          progress.add((step, steps));
          if (progress.length == 2) polled.complete();
        });
        await runtime.pausedIn(generation);

        await polled.future.timeout(const Duration(seconds: 10));
        expect(progress, [(0, 4), (1, 4)]);
        runtime.resume();
        await generation;
        expect(progress, _upstreamReports(steps: 4, count: 1));
      },
    );

    test('dispose frees the context through the exit-free after releasing '
        'its hold, and a later cancel calls nothing', () async {
      final worker = await loaded();

      await worker.dispose();
      worker.cancel();
      await runtime.flush();

      expect(runtime.calls('worker'), ['sd_dart_exit_free']);
      expect(runtime.calls('caller'), isEmpty);
    });

    test('a failed load creates nothing to free, and its error carries the '
        'reason the runtime logged, read right after the load, with the '
        'file named by role', () async {
      runtime.rejectLoad = true;

      await expectLater(
        start(),
        throwsA(
          isA<LlamaModelException>()
              .having(
                (error) => error.message,
                'message',
                allOf(
                  startsWith(
                    'stable-diffusion.cpp could not load the image model '
                    'files. The runtime reported: "model_loader.cpp:1061 - '
                    "cannot inspect model source '<checkpoint file>': No "
                    'such file or directory".',
                  ),
                  isNot(contains('Check that they form a model')),
                  isNot(contains('no reason')),
                ),
              )
              .having((error) => error.details, 'details', 'files: checkpoint')
              .having(
                (error) => '$error',
                'toString',
                isNot(contains('/models')),
              ),
        ),
      );
      await runtime.flush();

      expect(runtime.calls('caller'), _startCalls);
      expect(runtime.calls('worker'), [
        'sd_ctx_opt_create',
        'sd_dart_ctx_create_v2',
        'sd_dart_last_error',
        'sd_opt_free',
      ]);
    });

    test('a failed load for which the runtime logged no error says so and '
        'keeps the general advice', () async {
      runtime
        ..rejectLoad = true
        ..quietReject = true;

      await expectLater(
        start(),
        throwsA(
          isA<LlamaModelException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('Check that they form a model the runtime supports'),
              endsWith('The runtime logged no reason.'),
              isNot(contains('reported:')),
            ),
          ),
        ),
      );
    });

    test('a model that cannot generate images is freed through the '
        'exit-free', () async {
      runtime.videoOnly = true;

      await expectLater(
        start(),
        throwsA(
          isA<LlamaModelException>().having(
            (error) => error.message,
            'message',
            contains('does not support image generation'),
          ),
        ),
      );
      await runtime.flush();

      expect(runtime.calls('worker'), [
        'sd_ctx_opt_create',
        'sd_dart_ctx_create_v2',
        'sd_opt_free+held',
        'sd_ctx_supports_image_generation+held',
        'sd_dart_exit_free',
      ]);
    });

    test('a runtime without the sd_dart_ functions is unsupported, and '
        'nothing is called on it', () async {
      await expectLater(
        StableDiffusionImageWorker.start(_config, resolveCalls: () => null),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('sd_dart_progress_read'),
              contains('sd_dart_ctx_create_v2'),
              contains('stable-diffusion-native v0.5.0 or later'),
            ),
          ),
        ),
      );

      runtime.missingInWorker = true;
      await expectLater(start(), throwsA(isA<LlamaUnsupportedException>()));
      await runtime.flush();
      expect(runtime.calls('caller'), _startCalls);
      expect(runtime.calls('worker'), isEmpty);
    });

    test(
      'preserves an ABI mismatch from the worker before any context call',
      () async {
        runtime.wrongAbiInWorker = true;
        await expectLater(
          start(),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains('v2 image API'),
            ),
          ),
        );
        await runtime.flush();
        expect(runtime.calls('worker'), isEmpty);
      },
    );

    test('a generation that fails leaves its context held, so the worker\'s '
        'shutdown frees it through the exit-free', () async {
      final worker = await loaded();
      runtime.throwInGenerate = true;

      await expectLater(
        worker.generate(_request(), (_, _) {}),
        throwsA(isA<LlamaStateException>()),
      );
      await runtime.flush();

      expect(runtime.calls('worker'), [
        'sd_img_gen_opt_create+held',
        'sd_dart_generate_image_v2+held',
        'sd_opt_free+held',
        'uncaught generation error+held',
      ]);
    });

    test('a worker that dies in a generation fails it, stops its timer and '
        'stays safe to dispose, and a later cancel calls nothing', () async {
      final worker = await loaded();
      runtime.throwInGenerate = true;

      await expectLater(
        worker.generate(_request(), (_, _) {}),
        throwsA(isA<LlamaStateException>()),
      );
      expect(timers.active, 0);
      await expectLater(
        worker.generate(_request(), (_, _) {}),
        throwsA(isA<LlamaStateException>()),
      );
      worker.cancel();
      await worker.dispose();
      await runtime.flush();

      expect(runtime.calls('worker'), [
        'sd_img_gen_opt_create+held',
        'sd_dart_generate_image_v2+held',
        'sd_opt_free+held',
        'uncaught generation error+held',
      ]);
      expect(runtime.calls('caller'), ['sd_dart_progress_read:mark']);
    });

    for (final (name, errors) in [
      ('a failed command buffer', _commandBufferFailed),
      ('a backend in its error state', _backendInErrorState),
    ]) {
      test('a generation that fails with $name says to reload the model, and '
          'every later one fails the same way without native work', () async {
        final worker = await loaded();
        runtime.generationErrors = errors;

        await expectLater(
          worker.generate(_request(), (_, _) {}),
          throwsA(_reloadFailure),
        );
        await runtime.flush();
        expect(runtime.calls('worker'), [
          'sd_img_gen_opt_create+held',
          'sd_dart_generate_image_v2+held',
          'sd_dart_last_error',
          'sd_opt_free+held',
        ]);

        runtime
          ..generationErrors = null
          ..clearCalls();
        await expectLater(
          worker.generate(_request(), (_, _) {}),
          throwsA(_reloadFailure),
        );
        await runtime.flush();
        expect(runtime.calls('worker'), isEmpty);
        expect(runtime.calls('caller'), isEmpty);
      });
    }

    test(
      'an invalid option names only its key and leaves the context usable',
      () async {
        final worker = await loaded();
        runtime.rejectPromptOption = true;
        await expectLater(
          worker.generate(_request(), (_, _) {}),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('prompt (SD_STATUS_UNKNOWN_KEY)'),
                isNot(contains('a red fox')),
              ),
            ),
          ),
        );
        await runtime.flush();
        expect(runtime.calls('worker'), [
          'sd_img_gen_opt_create+held',
          'sd_opt_free+held',
        ]);
        runtime.rejectPromptOption = false;
        expect(await worker.generate(_request(), (_, _) {}), hasLength(1));
      },
    );

    test(
      'rejects a result with the wrong byte length and frees it once',
      () async {
        final worker = await loaded();
        runtime.badResultSize = true;
        expect(await worker.generate(_request(), (_, _) {}), isNull);
        await runtime.flush();
        expect(runtime.calls('worker'), _generateCalls);
      },
    );

    test('native cancellation wins over a recorded backend error', () async {
      final worker = await loaded();
      runtime
        ..generationErrors = _backendInErrorState
        ..returnImagesDespiteError = true
        ..pauseAfter = 2;
      final generation = worker.generate(_request(steps: 4), (_, _) {});
      await runtime.pausedIn(generation);
      worker.cancel();
      runtime.resume();
      expect(await generation, isNull);
      runtime
        ..generationErrors = null
        ..pauseAfter = -1;
      expect(await worker.generate(_request(), (_, _) {}), hasLength(1));
    });

    test('a generation that fails for another reason returns null, and the '
        'next one runs', () async {
      final worker = await loaded();
      runtime.generationErrors =
          'ggml_backend_cpu_buffer_type_alloc_buffer: failed to allocate '
          'buffer of size 1073741824';

      expect(await worker.generate(_request(), (_, _) {}), isNull);
      await runtime.flush();
      expect(runtime.calls('worker'), [
        'sd_img_gen_opt_create+held',
        'sd_dart_generate_image_v2+held',
        'sd_dart_last_error',
        'sd_opt_free+held',
      ]);

      runtime.generationErrors = null;
      expect(await worker.generate(_request(), (_, _) {}), hasLength(1));
    });

    for (final (name, errors) in [
      ('command-buffer failure', _commandBufferFailed),
      ('poisoned backend', _backendInErrorState),
    ]) {
      test('an apparent native success with $name rejects and frees its '
          'images even with logging disabled', () async {
        final worker = await loaded();
        runtime
          ..generationErrors = errors
          ..returnImagesDespiteError = true;

        await expectLater(
          worker.generate(_request(count: 2), (_, _) {}),
          throwsA(_reloadFailure),
        );
        await runtime.flush();
        expect(runtime.calls('worker'), _generateCalls);
        runtime
          ..generationErrors = null
          ..clearCalls();
        await expectLater(
          worker.generate(_request(), (_, _) {}),
          throwsA(_reloadFailure),
        );
        await runtime.flush();
        expect(runtime.calls('worker'), isEmpty);
        await worker.dispose();
        final fresh = await loaded();
        expect(await fresh.generate(_request(), (_, _) {}), hasLength(1));
      });
    }

    test('an apparent native success with an unrelated recorded error '
        'still returns its image', () async {
      final worker = await loaded();
      runtime
        ..generationErrors = 'unrelated optional backend diagnostic'
        ..returnImagesDespiteError = true;
      expect(await worker.generate(_request(), (_, _) {}), hasLength(1));
    });

    test(
      'a generation that succeeds checks for recorded backend failures',
      () async {
        final worker = await loaded();

        expect(await worker.generate(_request(), (_, _) {}), hasLength(1));
        await runtime.flush();
        expect(runtime.calls('worker'), _generateCalls);
      },
    );

    group('with a log level', () {
      test('the recorder is set to the level before the worker starts, and '
          'the worker reads what the load recorded after its calls on the '
          'context', () async {
        final logged = records();

        await start(logLevel: LlamaLogLevel.info);
        await runtime.flush();

        expect(runtime.calls('caller'), [
          'sd_dart_log_enable',
          'sd_dart_log_set_level:2',
          'sd_dart_progress_enable',
        ]);
        expect(runtime.calls('worker'), [..._loadCalls, ..._logReads(1)]);
        expect(logged, [
          (
            LlamaLogLevel.info,
            'stable_diffusion: stable-diffusion.cpp:262 - loading model from '
                "'<checkpoint file>'",
          ),
        ]);
      });

      test('a generation is followed by a read of what it recorded, after '
          'its images are freed', () async {
        final worker = await loaded(logLevel: LlamaLogLevel.debug);
        final logged = records();

        await worker.generate(_request(), (_, _) {});
        await runtime.flush();

        expect(runtime.calls('worker'), [..._generateCalls, ..._logReads(2)]);
        expect(logged, [
          (
            LlamaLogLevel.debug,
            'stable_diffusion: stable-diffusion.cpp:3120 - sampling',
          ),
          (
            LlamaLogLevel.info,
            'stable_diffusion: stable-diffusion.cpp:3391 - generating',
          ),
        ]);
      });

      test('forwarded runtime logs redact the LoRA path', () async {
        const path = '/adapters/lcm.safetensors';
        runtime.modelVersion = 'SD 1.x';
        final worker = await start(
          config: const ImageGenerationSessionConfig(
            files: {'model': '/models/sd15.safetensors'},
            backend: 'cpu',
            threads: 1,
            loras: {'lcm': path},
            loraRecipeVerified: true,
          ),
          logLevel: LlamaLogLevel.info,
        );
        final logged = records();
        runtime.log(2, utf8.encode("loading LoRA '$path'"));

        await worker.generate(_request(), (_, _) {});

        expect(
          logged,
          contains((
            LlamaLogLevel.info,
            "stable_diffusion: loading LoRA '<LoRA lcm file>'",
          )),
        );
        expect(
          logged.map((record) => record.$2),
          everyElement(isNot(contains(path))),
        );
      });

      test('the runtime records nothing below the level, and the logger of '
          'the calling isolate applies its own level again', () async {
        final worker = await loaded(logLevel: LlamaLogLevel.info);
        final logged = records(level: LlamaLogLevel.warn);
        runtime.log(3, utf8.encode('ggml - a warning'));

        await worker.generate(_request(), (_, _) {});
        await runtime.flush();

        // The warning and "generating"; "sampling" was not recorded.
        expect(runtime.calls('worker'), [..._generateCalls, ..._logReads(2)]);
        expect(logged, [
          (LlamaLogLevel.warn, 'stable_diffusion: ggml - a warning'),
        ]);
      });

      test('dispose reads what was recorded since the last read, after the '
          'context is freed', () async {
        final worker = await loaded(logLevel: LlamaLogLevel.info);
        final logged = records();
        runtime.log(4, utf8.encode('ggml - late error'));

        await worker.dispose();
        await runtime.flush();

        expect(runtime.calls('worker'), ['sd_dart_exit_free', ..._logReads(1)]);
        expect(logged, [
          (LlamaLogLevel.error, 'stable_diffusion: ggml - late error'),
        ]);
      });

      test('a second worker continues where the first one stopped '
          'reading', () async {
        final logged = records();
        final first = await start(logLevel: LlamaLogLevel.info);
        await first.generate(_request(), (_, _) {});
        await first.dispose();
        expect(logged, hasLength(2));
        logged.clear();
        runtime.clearCalls();

        await start(logLevel: LlamaLogLevel.info);
        await runtime.flush();

        expect(runtime.calls('worker'), [..._loadCalls, ..._logReads(1)]);
        expect(logged.single.$2, contains('loading model from'));
      });

      test('a drain that finishes after a later one does not move the read '
          'position back', () async {
        final first = await loaded(logLevel: LlamaLogLevel.info);
        final second = await loaded(logLevel: LlamaLogLevel.info);
        final logged = records(level: LlamaLogLevel.info);
        const generating =
            'stable_diffusion: stable-diffusion.cpp:3391 - generating';

        // The first drain reads its message and is held before it sends it;
        // the second one starts from the same position and reads both.
        runtime.holdNextLogDrain();
        final held = first.generate(_request(), (_, _) {});
        await runtime.logDrainHeld();
        await second.generate(_request(), (_, _) {});
        runtime.releaseLogDrain();
        await held;
        expect(logged.map((record) => record.$2), everyElement(generating));
        logged.clear();

        await second.generate(_request(), (_, _) {});

        expect(logged, [(LlamaLogLevel.info, generating)]);
      });

      test('a drain that finishes after a later one does not move the '
          'dropped count back', () async {
        final first = await loaded(logLevel: LlamaLogLevel.error);
        final second = await loaded(logLevel: LlamaLogLevel.error);
        final logged = records();

        // The first drain reads no drops and is held before it sends that;
        // the second one reads the three dropped meanwhile.
        runtime.holdNextLogDrain();
        final held = first.generate(_request(), (_, _) {});
        await runtime.logDrainHeld();
        runtime.dropUnrecorded(3);
        await second.generate(_request(), (_, _) {});
        runtime.releaseLogDrain();
        await held;
        await second.generate(_request(), (_, _) {});
        await runtime.flush();

        expect(logged, hasLength(1));
        expect(
          logged.single.$2,
          startsWith('The stable_diffusion runtime dropped 3 log messages'),
        );
      });

      test('messages the runtime dropped are reported in one warning, after '
          'the ones it kept', () async {
        runtime.close();
        runtime = FakeStableDiffusionRuntime(logHistory: 2);
        final worker = await loaded(logLevel: LlamaLogLevel.info);
        final logged = records();
        for (var i = 1; i <= 5; i++) {
          runtime.log(2, utf8.encode('message $i'));
        }

        await worker.generate(_request(), (_, _) {});

        // Six were recorded since the last read, and the newest two kept.
        expect(logged.take(2), [
          (LlamaLogLevel.info, 'stable_diffusion: message 5'),
          (
            LlamaLogLevel.info,
            'stable_diffusion: stable-diffusion.cpp:3391 - generating',
          ),
        ]);
        expect(logged, hasLength(3));
        expect(logged.last.$1, LlamaLogLevel.warn);
        expect(
          logged.last.$2,
          startsWith('The stable_diffusion runtime dropped 4 log messages'),
        );

        logged.clear();
        await worker.generate(_request(), (_, _) {});
        expect(logged, hasLength(1));
      });

      test('messages dropped with nothing new to read are reported once, '
          'not again by the next read', () async {
        final worker = await loaded(logLevel: LlamaLogLevel.error);
        final logged = records();
        runtime.dropUnrecorded(3);

        await worker.generate(_request(), (_, _) {});
        await worker.generate(_request(), (_, _) {});
        await runtime.flush();

        // Nothing is recorded at the error level, so the position stays.
        expect(runtime.calls('worker'), [
          ..._generateCalls,
          ..._logReads(0),
          ..._generateCalls,
          ..._logReads(0),
        ]);
        expect(logged, hasLength(1));
        expect(
          logged.single.$2,
          startsWith('The stable_diffusion runtime dropped 3 log messages'),
        );
      });

      test(
        'image generation forwards unrelated native path and slash diagnostics',
        () async {
          final worker = await loaded(logLevel: LlamaLogLevel.info);
          final logged = records();
          for (final message in [
            'MTL0: available weight/compute budget',
            'INT8 tensorwise/convrot is not supported',
            'backend diagnostic at /unrelated/runtime.dat',
          ]) {
            runtime.log(2, message.codeUnits);
          }
          await worker.generate(_request(), (_, _) {});
          expect(
            logged.map((record) => record.$2),
            containsAll([
              'stable_diffusion: MTL0: available weight/compute budget',
              'stable_diffusion: INT8 tensorwise/convrot is not supported',
              'stable_diffusion: backend diagnostic at /unrelated/runtime.dat',
            ]),
          );
        },
      );

      test('a failed load forwards what the runtime logged before it '
          'fails', () async {
        runtime.rejectLoad = true;
        final logged = records();

        await expectLater(
          start(logLevel: LlamaLogLevel.error),
          throwsA(isA<LlamaModelException>()),
        );
        await runtime.flush();

        expect(runtime.calls('worker'), [
          'sd_ctx_opt_create',
          'sd_dart_ctx_create_v2',
          'sd_dart_last_error',
          'sd_opt_free',
          ..._logReads(1),
        ]);
        expect(logged, [
          (
            LlamaLogLevel.error,
            'stable_diffusion: model_loader.cpp:1061 - cannot inspect model '
                "source '<checkpoint file>': No such file or directory",
          ),
        ]);
      });

      test('a model that cannot generate images is freed before the log is '
          'read', () async {
        runtime.videoOnly = true;

        await expectLater(
          start(logLevel: LlamaLogLevel.info),
          throwsA(isA<LlamaModelException>()),
        );
        await runtime.flush();

        expect(runtime.calls('worker'), [
          'sd_ctx_opt_create',
          'sd_dart_ctx_create_v2',
          'sd_opt_free+held',
          'sd_ctx_supports_image_generation+held',
          'sd_dart_exit_free',
          ..._logReads(1),
        ]);
      });
    });

    group('on a runtime older than the log, v0.2.0-1', () {
      setUp(() => runtime.olderRelease = true);

      test('a failed command buffer cannot be told apart from another '
          'failure, so the generation returns null', () async {
        final worker = await loaded();
        runtime.generationErrors = _backendInErrorState;

        expect(await worker.generate(_request(), (_, _) {}), isNull);
        await runtime.flush();
        expect(runtime.calls('worker'), [
          'sd_img_gen_opt_create+held',
          'sd_dart_generate_image_v2+held',
          'sd_opt_free+held',
        ]);
      });

      test('a worker loads, generates and disposes without any log call, '
          'whatever the log level', () async {
        final logged = records();

        final worker = await start(logLevel: LlamaLogLevel.debug);
        final images = await worker.generate(_request(), (_, _) {});
        await worker.dispose();
        await runtime.flush();

        expect(images, hasLength(1));
        expect(runtime.calls('caller'), [
          'sd_dart_progress_enable',
          'sd_dart_progress_read:mark',
          'sd_dart_progress_read',
        ]);
        expect(runtime.calls('worker'), [
          ..._loadCalls,
          ..._generateCalls.where((call) => call != 'sd_dart_last_error'),
          'sd_dart_exit_free',
        ]);
        expect(logged, isEmpty);
      });

      test('a failed load names the roles and the release that reports the '
          'reason', () async {
        runtime.rejectLoad = true;

        await expectLater(
          start(logLevel: LlamaLogLevel.debug),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('Check that they form a model the runtime supports'),
                endsWith(
                  'This stable_diffusion runtime does not report its reason: '
                  'that needs stable-diffusion-native v0.2.0-2 or later.',
                ),
              ),
            ),
          ),
        );
        await runtime.flush();

        expect(runtime.calls('worker'), [
          'sd_ctx_opt_create',
          'sd_dart_ctx_create_v2',
          'sd_opt_free',
        ]);
      });
    });
  });

  group('stableDiffusionBackendInErrorState', () {
    test('is true for a failed Metal command buffer and for the backend '
        'refusing a graph in its error state', () {
      expect(stableDiffusionBackendInErrorState(_commandBufferFailed), isTrue);
      expect(stableDiffusionBackendInErrorState(_backendInErrorState), isTrue);
    });

    test('is false for other errors and for none', () {
      expect(stableDiffusionBackendInErrorState(''), isFalse);
      expect(
        stableDiffusionBackendInErrorState(
          'ggml_backend_cpu_buffer_type_alloc_buffer: failed to allocate '
          'buffer of size 1073741824\n'
          'diffusion_engine.cpp:2594 - diffusion model compute failed',
        ),
        isFalse,
      );
    });
  });

  group('stableDiffusionModelLoadFailure', () {
    test('puts the runtime\'s reason first and keeps the roles a split '
        'checkpoint lacks', () {
      final error = stableDiffusionModelLoadFailure(
        {'diffusionModel': '/m/sdxs.gguf'},
        reason: "get sd version from file failed: ''",
        runtimeReportsReason: true,
      );

      expect(
        error.message,
        allOf(
          startsWith(
            'stable-diffusion.cpp could not load the image model files. The '
            'runtime reported: "get sd version from file failed: \'\'". '
            'Standalone diffusion weights',
          ),
          contains('need a vae or taesd file'),
          contains('need their text encoders'),
          isNot(contains('Check that they form a model')),
          isNot(contains('no reason')),
          isNot(contains('does not report')),
        ),
      );
      expect(error.details, 'files: diffusionModel');
    });

    test('says that the runtime logged no reason when it could have', () {
      final error = stableDiffusionModelLoadFailure({
        'model': '/m/sd_turbo.gguf',
      }, runtimeReportsReason: true);

      expect(error.message, contains('enough memory'));
      expect(error.message, endsWith('The runtime logged no reason.'));
    });

    test('names a missing VAE when a diffusionModel has none', () {
      final error = stableDiffusionModelLoadFailure({
        'diffusionModel': '/m/sd3.5_medium-Q8_0.gguf',
        'clipL': '/m/clip_l.gguf',
        'clipG': '/m/clip_g.gguf',
        't5xxl': '/m/t5xxl.gguf',
      });

      expect(error.message, contains('need a vae or taesd file'));
      expect(error.message, contains('is an ImageModelRole.checkpoint'));
      expect(error.message, isNot(contains('text encoders')));
      expect(error.details, 'files: diffusionModel, clipL, clipG, t5xxl');
      expect('$error', isNot(contains('/m/')));
    });

    test('names missing text encoders when a diffusionModel has none', () {
      final error = stableDiffusionModelLoadFailure({
        'diffusionModel': '/m/z_image_turbo-Q4_K.gguf',
        'vae': '/m/ae.safetensors',
      });

      expect(
        error.message,
        contains(
          'llm for Z-Image, Qwen-Image, Nucleus-Image, FLUX.2 klein and ERNIE-Image',
        ),
      );
      expect(error.message, contains('t5xxl for Chroma and PixArt'));
      expect(error.message, isNot(contains('vae or taesd')));
      expect(error.details, 'files: diffusionModel, vae');
    });

    test('each text encoder, llm included, counts as one', () {
      for (final role in ['clipL', 'clipG', 't5xxl', 'llm']) {
        final error = stableDiffusionModelLoadFailure({
          'diffusionModel': '/m/diffusion.gguf',
          'vae': '/m/vae.safetensors',
          role: '/m/encoder.gguf',
        });

        expect(error.message, isNot(contains('text encoders')), reason: role);
        expect(error.message, contains('enough memory'), reason: role);
      }
    });

    test('a taesd file stands in for the VAE', () {
      final error = stableDiffusionModelLoadFailure({
        'diffusionModel': '/m/flux1-schnell-Q4_0.gguf',
        'taesd': '/m/taef1.safetensors',
        'clipL': '/m/clip_l.gguf',
        't5xxl': '/m/t5xxl.gguf',
      });

      expect(error.message, isNot(contains('vae or taesd')));
      expect(error.message, contains('enough memory'));
    });

    test('a single-file checkpoint gets the general advice', () {
      final error = stableDiffusionModelLoadFailure({
        'model': '/m/sd_turbo.gguf',
      });

      expect(
        error.message,
        contains('ImageModelRole.checkpoint for a single file'),
      );
      expect(error.message, contains('enough memory'));
      expect(error.message, contains('does not report its reason'));
      expect(error.details, 'files: checkpoint');
    });
  });
}

String _describe(ImageGenerationProgressEvent event) =>
    '${event.phase.name} ${event.step}/${event.steps} '
    'image ${event.imageIndex}/${event.imageCount}';

final class _CountingPreviewAllocator implements Allocator {
  final live = <int>{};

  @override
  Pointer<T> allocate<T extends NativeType>(int byteCount, {int? alignment}) {
    // Leave room to run the oversized-frame mutation without reading off heap.
    final pointer = calloc.allocate<T>(byteCount + 8, alignment: alignment);
    live.add(pointer.address);
    return pointer;
  }

  @override
  void free(Pointer<NativeType> pointer) {
    expect(live.remove(pointer.address), isTrue);
    calloc.free(pointer);
  }
}

final class _CountingGenerationAllocator implements Allocator {
  _CountingGenerationAllocator(this.counterAddress, this.sigmaBufferBytes);

  final int counterAddress;
  final int sigmaBufferBytes;
  final live = <int>{};

  Pointer<Int32> get counters => Pointer.fromAddress(counterAddress);

  @override
  Pointer<T> allocate<T extends NativeType>(int byteCount, {int? alignment}) {
    final pointer = calloc.allocate<T>(byteCount, alignment: alignment);
    live.add(pointer.address);
    counters[0] = live.length;
    if (byteCount == sigmaBufferBytes) {
      counters[1]++;
    }
    return pointer;
  }

  @override
  void free(Pointer<NativeType> pointer) {
    if (!live.remove(pointer.address)) {
      throw StateError('The arena freed an unowned pointer.');
    }
    calloc.free(pointer);
    counters[0] = live.length;
  }
}
