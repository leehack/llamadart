@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:test/test.dart';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/webgpu/webgpu_image_bridge.dart'
    show webGpuImageBridgeMinimumTag;

import '../../../support/fake_webgpu_image_bridge.dart';
import '../../../support/image_model_headers.dart';

const _checkpointUrl = 'https://models.example.com/sdxs.gguf';
const _taesdUrl = 'https://models.example.com/taesd.safetensors';
const _turboUrl = 'https://models.example.com/sd-turbo.gguf';
const _sd15Url = 'https://models.example.com/sd15.safetensors';

void main() {
  late void Function() restore;
  late FakeWebGpuImageBridge bridge;
  late _RecordingDownloads downloads;

  Future<void> useBridge(FakeWebGpuImageBridge fake) async {
    bridge = fake;
    restore = fake.install();
  }

  FakeWebGpuImageBridge defaultBridge({
    bool? staticFullVaeDecode = true,
    JSAny? staticFullVaeDecodeValue,
    bool? capabilitiesFullVaeDecode = true,
    JSAny? capabilitiesFullVaeDecodeValue,
  }) => FakeWebGpuImageBridge(
    staticFullVaeDecode: staticFullVaeDecode ?? false,
    omitStaticFullVaeDecode: staticFullVaeDecode == null,
    staticFullVaeDecodeValue: staticFullVaeDecodeValue,
    capabilitiesFullVaeDecode: capabilitiesFullVaeDecode ?? false,
    omitCapabilitiesFullVaeDecode: capabilitiesFullVaeDecode == null,
    capabilitiesFullVaeDecodeValue: capabilitiesFullVaeDecodeValue,
    files: {
      _checkpointUrl: _padded(ImageModelHeaders.sdxsCheckpoint),
      _taesdUrl: _padded(ImageModelHeaders.taesd),
      _turboUrl: _padded(ImageModelHeaders.sdTurboCheckpoint),
      _sd15Url: _padded(ImageModelHeaders.sd15Checkpoint()),
    },
  );

  setUp(() {
    downloads = _RecordingDownloads();
    restore = () {};
  });

  tearDown(() async {
    restore();
  });

  ImageGenerationModel sdxs() =>
      ImageGenerationModel(ModelSource.url(Uri.parse(_checkpointUrl)));

  Future<ImageGenerationEngine> loadSdxs({
    ImageGenerationModel? model,
    ImageModelParams params = const ImageModelParams(),
  }) => ImageGenerationEngine.load(
    model ?? sdxs(),
    params: params,
    store: ModelFileStore(downloadManager: downloads),
  );

  test(
    'rejects an IP-Adapter request before invoking the WebGPU bridge',
    () async {
      await useBridge(defaultBridge());
      final engine = await loadSdxs();
      addTearDown(engine.dispose);
      expect((await engine.capabilities).supportsIpAdapter, isFalse);
      await expectLater(
        engine.generate(
          IpAdapterImageGenerationRequest(
            prompt: 'a lighthouse',
            ipAdapter: ImageIpAdapterCondition(
              image: ImageIpAdapterPixels.rgb(
                width: 1,
                height: 1,
                pixels: Uint8List(3),
              ),
            ),
          ),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('WebGPU image bridge'),
          ),
        ),
      );
      expect(bridge.calls, isNot(contains('generateImage')));
    },
  );

  test('Web preserves Kontext request validation before refusal', () async {
    await useBridge(defaultBridge());
    final engine = await loadSdxs();
    addTearDown(engine.dispose);
    final ref = ImageEditingPixels.rgb(
      width: 64,
      height: 64,
      pixels: Uint8List(64 * 64 * 3),
    );
    for (final (refs, message) in [
      ([ref], 'qualified on stable_diffusion v0.3.0-1'),
      ([ref, ref], 'exactly one reference image'),
    ]) {
      await expectLater(
        engine.generate(
          ReferenceImageEditingRequest(
            prompt: 'edit',
            recipe: ImageReferenceEditingRecipe.fluxKontext,
            references: refs,
          ),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains(message),
          ),
        ),
      );
    }
    expect(bridge.calls, isNot(contains('generateImage')));
  });

  test('sampling previews are false at runtime and refused on Web', () async {
    await useBridge(defaultBridge());
    expect(
      (await ImageGenerationEngine.checkRuntime()).supportsSamplingPreviews,
      isFalse,
    );
    final engine = await loadSdxs();
    addTearDown(engine.dispose);
    expect((await engine.capabilities).supportsSamplingPreviews, isFalse);
    await expectLater(
      engine.generate(const PreviewImageGenerationRequest(prompt: 'a fox')),
      throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.message,
          'bridge limitation',
          contains('WebGPU image bridge'),
        ),
      ),
    );
    expect(bridge.calls, isNot(contains('generateImage')));
  });

  test(
    'FLUX.2 klein reference editing is refused before Web generation',
    () async {
      await useBridge(defaultBridge());
      final engine = await loadSdxs();
      addTearDown(engine.dispose);
      expect(
        (await engine.capabilities).supportsReferenceImageEditing,
        isFalse,
      );
      expect(
        (await engine.capabilities).supportedReferenceEditingRecipes,
        isEmpty,
      );
      await expectLater(
        engine.generate(
          ReferenceImageEditingRequest(
            prompt: 'edit',
            recipe: ImageReferenceEditingRecipe.flux2Klein,
            references: [
              ImageEditingPixels.rgb(
                width: 64,
                height: 64,
                pixels: Uint8List(64 * 64 * 3),
              ),
            ],
          ),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('unavailable on Web'),
          ),
        ),
      );
      expect(bridge.calls, isNot(contains('generateImage')));
    },
  );

  test(
    'Web reports only legacy selectors and refuses native options',
    () async {
      await useBridge(defaultBridge());
      final engine = await loadSdxs();
      addTearDown(engine.dispose);
      final caps = await engine.capabilities;
      expect(caps.supportsCustomSigmas, isFalse);
      expect(caps.supportedSamplers, {
        ImageGenerationSampler.euler,
        ImageGenerationSampler.eulerAncestral,
        ImageGenerationSampler.dpmpp2m,
        ImageGenerationSampler.lcm,
      });
      expect(caps.supportedSchedulers, {
        ImageGenerationScheduler.discrete,
        ImageGenerationScheduler.karras,
        ImageGenerationScheduler.sgmUniform,
        ImageGenerationScheduler.simple,
      });
      await expectLater(
        engine.generate(
          const ImageGenerationRequest(
            prompt: 'p',
            scheduler: ImageGenerationScheduler.beta,
          ),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(bridge.calls, isNot(contains('generateImage')));
      await expectLater(
        engine.generate(
          CustomSigmaImageGenerationRequest(prompt: 'p', sigmas: [1, 0]),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('WebGPU image bridge'),
          ),
        ),
      );
      expect(bridge.calls, isNot(contains('generateImage')));
    },
  );

  group('checkRuntime', () {
    test(
      'reports image generation supported with a version 1 bridge',
      () async {
        await useBridge(defaultBridge());

        final capabilities = await ImageGenerationEngine.checkRuntime();

        expect(capabilities.isSupported, isTrue);
        expect(capabilities.backendName, 'WebGPU');
        expect(capabilities.deviceNames, ['WebGPU']);
        expect(capabilities.runtimeVersion, 'master-1104-5dcfa79');
        expect(capabilities.supportsCancellation, isTrue);
        expect(capabilities.maxConcurrentTasks, 1);
        expect(bridge.calls, ['getImageGenerationCapabilities']);
      },
    );

    test('names the assets to vendor when the bridge is missing', () async {
      final capabilities = await ImageGenerationEngine.checkRuntime();

      expect(capabilities.isSupported, isFalse);
      expect(
        capabilities.unsupportedReason,
        allOf(
          contains('web_setup --image'),
          contains(webGpuImageBridgeMinimumTag),
          contains('LlamaWebGpuImageBridge'),
        ),
      );
    });

    final skew = <String, (FakeWebGpuImageBridge, String)>{
      'a newer static version': (
        FakeWebGpuImageBridge(staticVersion: 2),
        'API version 2',
      ),
      'a newer capabilities version': (
        FakeWebGpuImageBridge(capabilitiesVersion: 2),
        'API version 2',
      ),
      'a missing method': (
        FakeWebGpuImageBridge(missingMethods: {'readImageModelRange'}),
        'lacks readImageModelRange',
      ),
      'a string supported flag': (
        FakeWebGpuImageBridge(supportedValue: 'true'.toJS),
        'supported flag is true',
      ),
      'a numeric supported flag': (
        FakeWebGpuImageBridge(supportedValue: 1.toJS),
        'supported flag is 1',
      ),
    };
    for (final MapEntry(:key, value: (fake, expected)) in skew.entries) {
      test('reports unsupported for $key', () async {
        await useBridge(fake);

        final capabilities = await ImageGenerationEngine.checkRuntime();

        expect(capabilities.isSupported, isFalse);
        expect(capabilities.unsupportedReason, contains(expected));
        expect(
          bridge.calls.where((call) => call.startsWith('prefetch')),
          isEmpty,
        );
      });
    }

    final reasons = <String, String>{
      'WEBGPU_UNAVAILABLE': 'no WebGPU',
      'WEBGPU_ADAPTER_UNAVAILABLE': 'no WebGPU adapter',
      'SHADER_F16_UNAVAILABLE': 'shader-f16',
      'CROSS_ORIGIN_ISOLATION_REQUIRED': 'cross-origin isolated',
      'WORKER_UNAVAILABLE': 'Worker',
      'OPFS_UNAVAILABLE': 'OPFS',
    };
    for (final MapEntry(:key, :value) in reasons.entries) {
      test('names $key', () async {
        await useBridge(
          FakeWebGpuImageBridge(supported: false, reasons: [key]),
        );

        final capabilities = await ImageGenerationEngine.checkRuntime();

        expect(capabilities.isSupported, isFalse);
        expect(capabilities.unsupportedReason, contains(value));
      });
    }

    test('names every reason the bridge gives', () async {
      await useBridge(
        FakeWebGpuImageBridge(
          supported: false,
          reasons: const ['SHADER_F16_UNAVAILABLE', 'OPFS_UNAVAILABLE'],
        ),
      );

      final reason =
          (await ImageGenerationEngine.checkRuntime()).unsupportedReason;

      expect(reason, allOf(contains('shader-f16'), contains('OPFS')));
    });
  });

  group('load', () {
    test('refuses Diffusers directories before probing or fetching', () async {
      await useBridge(defaultBridge());
      await expectLater(
        loadSdxs(
          model: ImageGenerationModel.localDiffusersDirectory('/private'),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'diagnostic',
            contains('Diffusers directories'),
          ),
        ),
      );
      expect(bridge.calls, isEmpty);
      expect(downloads.requested, isEmpty);
    });

    test('requests nothing before the probe passes', () async {
      await useBridge(
        FakeWebGpuImageBridge(
          supported: false,
          reasons: const ['CROSS_ORIGIN_ISOLATION_REQUIRED'],
          files: {_checkpointUrl: _padded(ImageModelHeaders.sdxsCheckpoint)},
        ),
      );

      await expectLater(
        loadSdxs(),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('cross-origin isolated'),
          ),
        ),
      );

      expect(downloads.requested, isEmpty);
      expect(bridge.calls, ['getImageGenerationCapabilities']);
    });

    final refusals =
        <
          String,
          (
            ImageGenerationModel,
            ImageModelParams,
            ImageModelPlacement,
            ModelLoadOptions,
            String,
          )
        >{
          'ComputeDevice.cpu': (
            ImageGenerationModel(ModelSource.url(Uri.parse(_checkpointUrl))),
            const ImageModelParams(device: ComputeDevice.cpu),
            const ImageModelPlacement(),
            ModelLoadOptions.defaults,
            'ComputeDevice.cpu',
          ),
          'a text encoder placed on the CPU': (
            ImageGenerationModel(ModelSource.url(Uri.parse(_checkpointUrl))),
            const ImageModelParams(),
            const ImageModelPlacement(textEncoderOnCpu: true),
            ModelLoadOptions.defaults,
            'textEncoderOnCpu',
          ),
          'a GPU memory cap': (
            ImageGenerationModel(ModelSource.url(Uri.parse(_checkpointUrl))),
            const ImageModelParams(),
            const ImageModelPlacement(maxGpuMemoryGiB: 4),
            ModelLoadOptions.defaults,
            'maxGpuMemoryGiB',
          ),
          'a local path': (
            ImageGenerationModel(ModelSource.path('/models/sdxs.gguf')),
            const ImageModelParams(),
            const ImageModelPlacement(),
            ModelLoadOptions.defaults,
            'Local image model paths',
          ),
          'a local component': (
            ImageGenerationModel(
              ModelSource.url(Uri.parse(_checkpointUrl)),
              components: [
                ImageModelComponent.auto(ModelSource.path('taesd.safetensors')),
              ],
            ),
            const ImageModelParams(),
            const ImageModelPlacement(),
            ModelLoadOptions.defaults,
            'Local image model paths',
          ),
          'a bearer token': (
            ImageGenerationModel(ModelSource.url(Uri.parse(_checkpointUrl))),
            const ImageModelParams(),
            const ImageModelPlacement(),
            ModelLoadOptions(bearerToken: 'secret'),
            'Authenticated',
          ),
          'a checksum': (
            ImageGenerationModel(ModelSource.url(Uri.parse(_checkpointUrl))),
            const ImageModelParams(),
            const ImageModelPlacement(),
            ModelLoadOptions(sha256: 'a' * 64),
            'Checksum',
          ),
          'a cache directory': (
            ImageGenerationModel(ModelSource.url(Uri.parse(_checkpointUrl))),
            const ImageModelParams(),
            const ImageModelPlacement(),
            ModelLoadOptions(cacheDirectory: '/cache'),
            'cacheDirectory',
          ),
          'flash attention': (
            ImageGenerationModel(ModelSource.url(Uri.parse(_checkpointUrl))),
            const ImageModelParams(flashAttention: true),
            const ImageModelPlacement(),
            ModelLoadOptions.defaults,
            'flashAttention',
          ),
          'a conditioning cache': (
            ImageGenerationModel(ModelSource.url(Uri.parse(_checkpointUrl))),
            const ImageConditioningCacheParams(capacity: 4),
            const ImageModelPlacement(),
            ModelLoadOptions.defaults,
            'ImageConditioningCacheParams',
          ),
        };
    for (final MapEntry(
          :key,
          value: (model, params, placement, options, expected),
        )
        in refusals.entries) {
      test('refuses $key before anything downloads', () async {
        await useBridge(defaultBridge());

        await expectLater(
          ImageGenerationEngine.load(
            model,
            params: params,
            placement: placement,
            download: options,
            store: ModelFileStore(downloadManager: downloads),
          ),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              contains(expected),
            ),
          ),
        );

        expect(downloads.requested, isEmpty);
        expect(bridge.calls, ['getImageGenerationCapabilities']);
      });
    }

    test('prefetches, loads and generates a seeded image', () async {
      await useBridge(defaultBridge());
      final progress = <ModelDownloadProgress>[];

      final engine = await ImageGenerationEngine.load(
        sdxs(),
        store: ModelFileStore(downloadManager: downloads),
        onProgress: progress.add,
      );
      addTearDown(engine.dispose);

      final capabilities = await engine.capabilities;
      expect(capabilities.isSupported, isTrue);
      expect(capabilities.backendName, 'WebGPU');
      expect(capabilities.supportsImageEditing, isFalse);
      expect(capabilities.supportsHiresFix, isFalse);
      expect(engine.roles.keys, [ImageModelRole.checkpoint]);
      expect(downloads.requested, isEmpty);
      expect(bridge.calls.where((call) => call.startsWith('prefetch')), [
        'prefetchImageModel $_checkpointUrl',
      ]);
      expect(bridge.calls, contains('loadImageModel'));
      expect(progress.last.receivedBytes, progress.last.totalBytes);

      final events = <ImageGenerationEvent>[];
      final task = await engine.generate(
        const ImageGenerationRequest(
          prompt: 'a red fox in autumn leaves',
          width: 64,
          height: 64,
          steps: 2,
          guidanceScale: 1,
          seed: 42,
        ),
      );
      final listening = task.events.listen(events.add).asFuture<void>();
      final result = await task.result;
      await listening;

      expect(result.seed, 42);
      expect(result.images.single.width, 64);
      expect(result.images.single.channels, 3);
      expect(result.images.single.pixels, hasLength(64 * 64 * 3));
      expect(result.images.single.pixels.every((byte) => byte == 127), isTrue);
      expect(result.images.single.toPng(), isNotEmpty);
      expect(bridge.requests.single, {
        'prompt': 'a red fox in autumn leaves',
        'negativePrompt': '',
        'width': 64,
        'height': 64,
        'seed': 42,
        'steps': 2,
        'cfgScale': 1,
      });
      expect(
        events.whereType<ImageGenerationProgressEvent>().map(
          (event) => (event.phase, event.step, event.steps),
        ),
        containsAllInOrder([
          (ImageGenerationPhase.encodingPrompt, 0, 2),
          (ImageGenerationPhase.sampling, 1, 2),
          (ImageGenerationPhase.sampling, 2, 2),
          (ImageGenerationPhase.decoding, 0, 1),
        ]),
      );
    });

    test('loads a separate tiny autoencoder next to its checkpoint', () async {
      await useBridge(defaultBridge());

      final engine = await ImageGenerationEngine.load(
        ImageGenerationModel(
          ModelSource.url(Uri.parse(_turboUrl)),
          components: [
            ImageModelComponent.auto(ModelSource.url(Uri.parse(_taesdUrl))),
          ],
        ),
        store: ModelFileStore(downloadManager: downloads),
      );
      addTearDown(engine.dispose);

      expect(engine.roles.keys, [
        ImageModelRole.checkpoint,
        ImageModelRole.taesd,
      ]);
      expect(bridge.loadedFiles?.dartify(), {
        'model': _turboUrl,
        'taesd': _taesdUrl,
      });
    });

    final fullVaeModel = ImageGenerationModel(
      ModelSource.url(Uri.parse(_turboUrl)),
    );
    final fullVaeRefusal = throwsA(
      isA<LlamaUnsupportedException>().having(
        (error) => error.message,
        'message',
        allOf(contains('v0.1.100+'), contains('web_setup --image')),
      ),
    );

    test(
      'loads and generates with a full VAE when both flags are true',
      () async {
        await useBridge(defaultBridge());

        final engine = await loadSdxs(model: fullVaeModel);
        addTearDown(engine.dispose);

        expect(bridge.loadedFiles?.dartify(), {'model': _turboUrl});
        final result = await engine.generateImage(
          const ImageGenerationRequest(
            prompt: 'fox',
            width: 64,
            height: 64,
            steps: 1,
          ),
        );
        expect(result.images.single.pixels, hasLength(64 * 64 * 3));
        expect(bridge.calls, contains('generateImage'));
      },
    );

    test(
      'v0.1.99 refuses full VAE but loads SDXS and SD-Turbo with TAESD',
      () async {
        await useBridge(
          defaultBridge(
            staticFullVaeDecode: null,
            capabilitiesFullVaeDecode: null,
          ),
        );

        await expectLater(loadSdxs(model: fullVaeModel), fullVaeRefusal);
        expect(bridge.calls, isNot(contains('loadImageModel')));

        final tiny = await loadSdxs();
        expect(bridge.loadedFiles?.dartify(), {'model': _checkpointUrl});
        await tiny.dispose();

        final turbo = await loadSdxs(
          model: ImageGenerationModel(
            ModelSource.url(Uri.parse(_turboUrl)),
            components: [
              ImageModelComponent.auto(ModelSource.url(Uri.parse(_taesdUrl))),
            ],
          ),
        );
        addTearDown(turbo.dispose);
        expect(bridge.loadedFiles?.dartify(), {
          'model': _turboUrl,
          'taesd': _taesdUrl,
        });
      },
    );

    for (final (name, fake) in [
      ('only its static flag', defaultBridge(capabilitiesFullVaeDecode: null)),
      ('only its probe flag', defaultBridge(staticFullVaeDecode: null)),
      ('a false static flag', defaultBridge(staticFullVaeDecode: false)),
      ('a false probe flag', defaultBridge(capabilitiesFullVaeDecode: false)),
      (
        'a string static flag',
        defaultBridge(staticFullVaeDecodeValue: 'true'.toJS),
      ),
      (
        'a numeric probe flag',
        defaultBridge(capabilitiesFullVaeDecodeValue: 1.toJS),
      ),
    ]) {
      test('refuses a full VAE when the bridge reports $name', () async {
        await useBridge(fake);

        await expectLater(loadSdxs(model: fullVaeModel), fullVaeRefusal);

        expect(bridge.calls, isNot(contains('loadImageModel')));
      });
    }

    test(
      'refuses files that are not a checkpoint and a tiny decoder',
      () async {
        await useBridge(defaultBridge());
        bridge.files['https://models.example.com/ae.safetensors'] = _padded(
          ImageModelHeaders.fluxVae,
        );

        await expectLater(
          loadSdxs(
            model: ImageGenerationModel(
              ModelSource.url(Uri.parse(_checkpointUrl)),
              components: [
                ImageModelComponent.auto(
                  ModelSource.url(
                    Uri.parse('https://models.example.com/ae.safetensors'),
                  ),
                ),
              ],
            ),
          ),
          throwsA(isA<LlamaException>()),
        );

        expect(bridge.calls, isNot(contains('loadImageModel')));
      },
    );

    test('a cancelled download stops the load', () async {
      await useBridge(defaultBridge());
      final token = ModelDownloadCancelToken();
      bridge.abortWith('prefetchImageModel');

      await expectLater(
        ImageGenerationEngine.load(
          sdxs(),
          download: ModelLoadOptions(cancelToken: token),
          store: ModelFileStore(downloadManager: downloads),
        ),
        throwsA(isA<LlamaStateException>()),
      );

      expect(bridge.calls, isNot(contains('loadImageModel')));
    });

    test('a rejected load leaves the page free to load again', () async {
      await useBridge(defaultBridge());
      bridge.failWith('loadImageModel', 'MODEL_LOAD_FAILED', 'no memory');

      await expectLater(
        loadSdxs(),
        throwsA(
          isA<LlamaModelException>().having(
            (error) => error.message,
            'message',
            contains('no memory'),
          ),
        ),
      );

      final engine = await loadSdxs();
      addTearDown(engine.dispose);
      expect((await engine.capabilities).isSupported, isTrue);
    });
  });

  group('generate', () {
    Future<ImageGenerationEngine> loaded() async {
      await useBridge(defaultBridge());
      final engine = await loadSdxs();
      addTearDown(engine.dispose);
      return engine;
    }

    const request = ImageGenerationRequest(
      prompt: 'a lighthouse',
      width: 64,
      height: 64,
      steps: 4,
      guidanceScale: 1,
      seed: 7,
    );

    test(
      'keeps Web allocation failures as ordinary inference errors',
      () async {
        final engine = await loaded();
        bridge.failWith('generateImage', 'GENERATION_FAILED', 'out of memory');
        await expectLater(
          engine.generateImage(request),
          throwsA(
            allOf(
              isA<LlamaInferenceException>().having(
                (error) => error.message,
                'message',
                contains('out of memory'),
              ),
              isNot(isA<LlamaImageOutOfMemoryException>()),
            ),
          ),
        );
      },
    );

    test('cancels between sampling steps and generates again', () async {
      final engine = await loaded();
      bridge.holdGeneration = Completer<void>();

      final task = await engine.generate(request);
      final done = task.done;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      task.cancel();
      bridge.holdGeneration!.complete();
      final completion = await done;

      expect(completion.state, ImageGenerationCompletionState.cancelled);
      bridge.holdGeneration = null;
      final next = await engine.generateImage(request);
      expect(next.images, hasLength(1));
    });

    for (final (url, family) in [(_sd15Url, 'SD 1.x'), (_turboUrl, 'SD 2.x')]) {
      test('refuses editing a full-VAE $family checkpoint on Web', () async {
        await useBridge(defaultBridge());
        final engine = await loadSdxs(
          model: ImageGenerationModel(ModelSource.url(Uri.parse(url))),
        );
        addTearDown(engine.dispose);
        expect((await engine.capabilities).supportsImageEditing, isFalse);
        await expectLater(
          engine.generate(
            ImageEditingRequest(
              prompt: 'a lighthouse',
              initialImage: ImageEditingPixels.rgb(
                width: 64,
                height: 64,
                pixels: Uint8List(64 * 64 * 3),
              ),
            ),
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        expect(bridge.calls, isNot(contains('generateImage')));
      });
    }

    test('refuses hires fix like any unqualified '
        'session', () async {
      final engine = await loaded();

      await expectLater(
        engine.generate(
          const HiresFixImageGenerationRequest(
            prompt: 'a lighthouse',
            width: 64,
            height: 64,
            steps: 4,
            guidanceScale: 1,
            hiresFix: ImageHiresFix.size(
              width: 128,
              height: 128,
              steps: 2,
              denoisingStrength: 0.5,
            ),
          ),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    });

    test('refuses a flow shift before the task starts', () async {
      final engine = await loaded();

      await expectLater(
        engine.generate(
          const ImageGenerationRequest(
            prompt: 'a lighthouse',
            width: 64,
            height: 64,
            steps: 4,
            guidanceScale: 1,
            flowShift: 3,
          ),
        ),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('flowShift'),
          ),
        ),
      );

      expect(bridge.calls, isNot(contains('generateImage')));
      expect((await engine.generateImage(request)).images, hasLength(1));
    });

    test('maps the sampler and scheduler to the core names', () async {
      final engine = await loaded();

      await engine.generateImage(
        const ImageGenerationRequest(
          prompt: 'a',
          width: 64,
          height: 64,
          steps: 1,
          guidanceScale: 1,
          sampler: ImageGenerationSampler.eulerAncestral,
          scheduler: ImageGenerationScheduler.sgmUniform,
          count: 2,
          seed: 10,
        ),
      );

      expect(bridge.requests.map((r) => r['seed']), [10, 11]);
      expect(bridge.requests.first['sampleMethod'], 'euler_a');
      expect(bridge.requests.first['scheduler'], 'sgm_uniform');
    });

    test('warms up with one real step, as on any GPU', () async {
      final engine = await loaded();

      await engine.warmUp(width: 64, height: 64, guidanceScale: 1);

      expect(bridge.requests.single['steps'], 1);
      expect(bridge.requests.single['prompt'], 'warm-up');
    });

    test('a dispose frees the bridge so the page can load again', () async {
      final engine = await loaded();

      await engine.dispose();

      expect(bridge.disposeCount, 1);
      final again = await loadSdxs();
      await again.dispose();
      expect(bridge.disposeCount, 2);
    });

    test('a second engine is refused while one is loaded', () async {
      await loaded();
      bridge.failWith('loadImageModel', 'MODEL_ALREADY_LOADED', 'one model');

      await expectLater(loadSdxs(), throwsA(isA<LlamaStateException>()));
    });
  });
}

Uint8List _padded(Uint8List header) =>
    Uint8List(header.length + 64)..setRange(0, header.length, header);

final class _RecordingDownloads extends ThrowingModelDownloadManager {
  final List<ModelSource> requested = [];

  @override
  Future<ModelCacheEntry> ensureModel(
    ModelSource source, {
    ModelLoadOptions options = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) {
    requested.add(source);
    return super.ensureModel(source, options: options, onProgress: onProgress);
  }
}
