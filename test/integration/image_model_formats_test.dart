@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_image_worker.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_memory.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import 'package:llamadart/src/core/image/image_generation_driver.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../support/fake_stable_diffusion_runtime.dart';
import '../support/image_model_headers.dart';
import '../support/local_diffusers_fixture.dart';
import '../support/native_image_file_resolution.dart';

// Header fixtures exercise real file resolution and the worker's native
// parameter writes. The recording runtime does not validate tensor payloads
// or establish model/dtype compatibility.
void main() {
  late Directory directory;
  late FakeStableDiffusionRuntime runtime;
  late _RecordingDriver driver;
  final engines = <ImageGenerationEngine>[];

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('image-formats-');
    runtime = FakeStableDiffusionRuntime();
    driver = _RecordingDriver(runtime);
    debugImageGenerationDriverOverride = driver;
    StableDiffusionImageWorker.debugResetLogPositionForTesting();
  });

  tearDown(() async {
    for (final engine in engines) {
      await engine.dispose();
    }
    engines.clear();
    debugImageGenerationDriverOverride = null;
    runtime.close();
    await directory.delete(recursive: true);
  });

  Future<ModelSource> file(String name, List<int> bytes) async {
    final target = File(p.join(directory.path, name));
    await target.writeAsBytes(bytes);
    return ModelSource.path(target.path);
  }

  Future<ImageGenerationEngine> load(ImageGenerationModel model) async {
    final engine = await ImageGenerationEngine.load(
      model,
      params: const ImageModelParams(device: ComputeDevice.cpu),
    );
    engines.add(engine);
    return engine;
  }

  for (final (format, header) in [
    ('GGUF', ImageModelHeaders.sdTurboCheckpoint),
    ('Safetensors', ImageModelHeaders.sdxlCheckpoint),
  ]) {
    for (final name in ['model.gguf', 'model.safetensors', 'weights']) {
      test('$format checkpoint reaches native model_path as $name', () async {
        final source = await file(name, header);
        final engine = await load(ImageGenerationModel(source));

        expect(engine.roles, {ImageModelRole.checkpoint: source});
        expect(runtime.loadedFiles, {'model': source.path});
        expect(driver.starts, 1);
      });
    }
  }

  test('mixed split components retain their paths across the worker', () async {
    final diffusion = await file('diffusion', ImageModelHeaders.fluxDiffusion);
    final vae = await file('vae.gguf', ImageModelHeaders.fluxVae);
    final clip = await file('clip.safetensors', ImageModelHeaders.clipL);
    final t5 = await file('t5', ImageModelHeaders.t5xxl);
    final engine = await load(
      ImageGenerationModel(
        t5,
        components: [
          ImageModelComponent.auto(vae),
          ImageModelComponent.auto(diffusion),
          ImageModelComponent.auto(clip),
        ],
      ),
    );

    expect(engine.roles, {
      ImageModelRole.t5xxl: t5,
      ImageModelRole.vae: vae,
      ImageModelRole.diffusionModel: diffusion,
      ImageModelRole.clipL: clip,
    });
    expect(runtime.loadedFiles, {
      'diffusionModel': diffusion.path,
      'vae': vae.path,
      'clipL': clip.path,
      't5xxl': t5.path,
    });
  });

  for (final (name, header, components) in [
    (
      'SD-Turbo',
      ImageModelHeaders.sdTurboCheckpoint,
      {'taesd': ImageModelHeaders.taesd},
    ),
    (
      'SD 3.5',
      ImageModelHeaders.sd35Diffusion,
      {
        'vae': ImageModelHeaders.fluxVae,
        'clipL': ImageModelHeaders.clipL,
        'clipG': ImageModelHeaders.clipG,
        't5xxl': ImageModelHeaders.t5xxl,
      },
    ),
    (
      'Z-Image',
      ImageModelHeaders.zImageDiffusion,
      {'vae': ImageModelHeaders.fluxVae, 'llm': ImageModelHeaders.qwen3Llm},
    ),
  ]) {
    test('$name component roles reach their native path fields', () async {
      final main = await file('weights', header);
      final files = <String, String>{
        name == 'SD-Turbo' ? 'model' : 'diffusionModel': main.path!,
      };
      final sources = <ImageModelComponent>[];
      for (final MapEntry(key: role, value: bytes) in components.entries) {
        final source = await file(role, bytes);
        sources.add(ImageModelComponent.auto(source));
        files[role] = source.path!;
      }

      await load(ImageGenerationModel(main, components: sources));
      expect(runtime.loadedFiles, files);
    });
  }

  for (final extension in ['ckpt', 'pth', 'pt']) {
    test(
      'explicit .$extension role still permits native refusal and reuse',
      () async {
        // Inert signature bytes only: no pickle or Python code is executed.
        final source = await file('model.$extension', ImageModelHeaders.pickle);
        await expectLater(
          load(ImageGenerationModel(source)),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              contains('Cannot detect the role of the main file'),
            ),
          ),
        );
        expect(driver.starts, 0);

        runtime.rejectLoad = true;
        await expectLater(
          load(ImageGenerationModel(source, role: ImageModelRole.checkpoint)),
          throwsA(
            isA<LlamaModelException>()
                .having(
                  (error) => error.details,
                  'details',
                  'files: checkpoint',
                )
                .having(
                  (error) => '$error',
                  'redacted error',
                  isNot(contains(directory.path)),
                ),
          ),
        );
        expect(driver.starts, 1);
        expect(runtime.loadedFiles, {'model': source.path});

        runtime.rejectLoad = false;
        final supported = await file(
          'supported',
          ImageModelHeaders.sdxlCheckpoint,
        );
        await load(ImageGenerationModel(supported));
        expect(runtime.loadedFiles, {'model': supported.path});
      },
    );
  }

  for (final (name, bytes) in [
    ('lora.gguf', ImageModelHeaders.lora),
    ('decoder.safetensors', ImageModelHeaders.decoderOnlyTaesd),
    ('truncated.safetensors', Uint8List.fromList([32, 0, 0, 0, 0, 0, 0, 0])),
    ('unknown.gguf', ggufHeader(metadata: {'general.architecture': 'unknown'})),
    (
      'model.safetensors.index.json',
      utf8.encode('{"weight_map":{"a":"part.safetensors"}}'),
    ),
  ]) {
    test('$name is not admitted by its extension', () async {
      final source = await file(name, bytes);

      await expectLater(
        load(ImageGenerationModel(source)),
        throwsA(isA<LlamaModelException>()),
      );
      expect(driver.starts, 0);
    });
  }

  test('a ControlNet loaded through the real worker reports engine '
      'ControlNet support only when the runtime proves it', () async {
    driver
      ..operatingSystemOverride = 'macos'
      ..runtimeCommit = 'da52b0f';
    runtime.modelVersion = 'SD 1.x';
    final checkpoint = await file(
      'sd15.safetensors',
      ImageModelHeaders.sd15Checkpoint(),
    );
    final controlNet = await file(
      'canny.safetensors',
      ImageModelHeaders.sd15ControlNet(),
    );
    final model = ImageGenerationModel(
      checkpoint,
      components: [ImageModelComponent.auto(controlNet)],
    );
    const params = ImageModelParams(
      device: ComputeDevice.cpu,
      flashAttention: false,
      vaeDirectConvolution: false,
    );

    final engine = await ImageGenerationEngine.load(model, params: params);
    engines.add(engine);
    expect((await engine.capabilities).supportsControlNet, isTrue);
    expect(runtime.loadedFiles['controlNet'], controlNet.path);

    runtime.hideControlNet = true;
    await expectLater(
      ImageGenerationEngine.load(model, params: params),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });

  test('a Diffusers directory reaches native model_path once', () async {
    await writeDiffusersFixture(directory);
    driver
      ..operatingSystemOverride = 'macos'
      ..runtimeCommit = 'da52b0f';
    runtime.modelVersion = 'SD 1.x';
    final model = ImageGenerationModel.localDiffusersDirectory(directory.path);
    expect(
      (await ImageGenerationEngine.checkRuntime())
          .supportsLocalDiffusersDirectories,
      isFalse,
    );
    final engine = await load(model);
    expect(engine.roles, {ImageModelRole.checkpoint: model.source});
    expect(runtime.loadedFiles, {
      'model': await directory.resolveSymbolicLinks(),
    });
    expect(driver.starts, 1);
    expect(
      (await engine.capabilities).supportsLocalDiffusersDirectories,
      isTrue,
    );
    await engine.dispose();
    expect(
      (await engine.capabilities).supportsLocalDiffusersDirectories,
      isFalse,
    );
  });

  for (final platform in ['macos', 'linux', 'windows']) {
    for (final (tag, supportsSdxl) in [
      ('v0.5.0-2', false),
      ('v0.5.0-3', true),
    ]) {
      test(
        'SDXL Diffusers manifest admission on $platform with $tag',
        () async {
          await writeSdxlDiffusersFixture(directory);
          driver
            ..operatingSystemOverride = platform
            ..isLinuxX64 = platform == 'linux'
            ..isWindowsX64 = platform == 'windows'
            ..runtimeCommit = 'da52b0f'
            ..diffusersReleaseTag = tag;
          final progress = <ModelDownloadProgress>[];
          await expectLater(
            ImageGenerationEngine.load(
              ImageGenerationModel.localDiffusersDirectory(
                directory.path,
                sha256: {for (final path in diffusersSdxlFiles) path: '0' * 64},
              ),
              params: const ImageModelParams(device: ComputeDevice.cpu),
              onProgress: progress.add,
            ),
            throwsA(
              supportsSdxl
                  ? isA<LlamaModelException>().having(
                      (error) => error.message,
                      'digest error',
                      contains('SHA-256 mismatch'),
                    )
                  : isA<LlamaUnsupportedException>().having(
                      (error) => error.message,
                      'native floor',
                      contains('v0.5.0-3'),
                    ),
            ),
          );
          expect(progress, supportsSdxl ? isNotEmpty : isEmpty);
          expect(driver.starts, 0);
        },
      );
    }
  }

  for (final (platform, device, backend) in [
    ('macos', ComputeDevice.cpu, 'CPU'),
    for (final platform in ['linux', 'windows']) ...[
      (platform, ComputeDevice.cpu, 'CPU'),
      (platform, ComputeDevice.gpu, 'Vulkan0'),
    ],
  ]) {
    for (final family in ['SD 1.x', 'SDXS (512-DS)', 'SD 2.x', 'SDXL']) {
      for (final (tag, fp16, admitted) in [
        ('v0.5.0-3', false, true),
        ('v0.5.0-3', true, false),
        ('v0.5.0-4', true, true),
      ]) {
        test(
          '$family Diffusers admission on $platform $backend with $tag (fp16: $fp16)',
          () async {
            switch (family) {
              case 'SDXL':
                await writeSdxlDiffusersFixture(directory);
              case 'SD 2.x':
                await writeSd2DiffusersFixture(directory);
              case 'SDXS (512-DS)':
                await writeDiffusersFixture(directory, tiny: true);
              default:
                await writeDiffusersFixture(directory);
            }
            if (fp16) {
              await useDiffusersFp16(directory, [
                ...diffusersWeights,
                if (family == 'SDXL') diffusersText2,
              ]);
            }
            driver
              ..operatingSystemOverride = platform
              ..isLinuxX64 = platform == 'linux'
              ..isWindowsX64 = platform == 'windows'
              ..runtimeCommit = 'da52b0f'
              ..diffusersReleaseTag = tag
              ..devices = 'CPU\tRecording runtime\nVulkan0\tRecording Vulkan\n';
            runtime
              ..modelVersion = family
              ..loadsFp8AsF16OnMetal = true;
            final load = ImageGenerationEngine.load(
              ImageGenerationModel.localDiffusersDirectory(directory.path),
              params: ImageModelParams(device: device),
            );
            if (admitted) {
              final engine = await load;
              addTearDown(engine.dispose);
              final caps = await engine.capabilities;
              expect(caps.modelVersion, family);
              expect(caps.backendName, backend);
              expect(driver.starts, 1);
            } else {
              await expectLater(
                load,
                throwsA(
                  isA<LlamaUnsupportedException>().having(
                    (error) => error.message,
                    'native floor',
                    contains('v0.5.0-4'),
                  ),
                ),
              );
              expect(driver.starts, 0);
            }
          },
        );
      }
    }
  }

  group('SD 2.x Diffusers runtime', () {
    late ImageGenerationModel model;

    setUp(() {
      model = ImageGenerationModel.localDiffusersDirectory(directory.path);
      driver
        ..operatingSystemOverride = 'macos'
        ..runtimeCommit = 'da52b0f';
      runtime.modelVersion = 'SD 2.x';
    });

    for (final (type, prediction) in [
      ('epsilon', 'eps'),
      ('v_prediction', 'v'),
    ]) {
      test('loads $type using the native context prediction option', () async {
        await writeSd2DiffusersFixture(directory, predictionType: type);
        final engine = await load(model);
        expect((await engine.capabilities).modelVersion, 'SD 2.x');
        expect(runtime.loadedFiles, {
          'model': await directory.resolveSymbolicLinks(),
        });
        await runtime.flush();
        expect(
          runtime.calls('worker'),
          contains('context prediction $prediction'),
        );
        expect(driver.starts, 1);
      });
    }

    test(
      'disposes a context whose reported family differs from SD 2.x',
      () async {
        await writeSd2DiffusersFixture(directory);
        runtime.modelVersion = 'SD 1.x';
        await expectLater(
          load(model),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        await runtime.flush();
        expect(runtime.calls('worker'), contains('sd_dart_exit_free'));
      },
    );
  });

  group('SDXL Diffusers runtime', () {
    late ImageGenerationModel model;

    setUp(() async {
      await writeSdxlDiffusersFixture(directory);
      model = ImageGenerationModel.localDiffusersDirectory(directory.path);
      driver
        ..operatingSystemOverride = 'macos'
        ..runtimeCommit = 'da52b0f'
        ..diffusersReleaseTag = 'v0.5.0-3'
        ..devices = 'CPU\tRecording runtime\nMTL0\tRecording Metal\n';
      runtime
        ..modelVersion = 'SDXL'
        ..loadsFp8AsF16OnMetal = true;
    });

    for (final (device, backend) in [
      (ComputeDevice.cpu, 'CPU'),
      (ComputeDevice.gpu, 'MTL0'),
    ]) {
      test('loads the canonical directory on $backend', () async {
        final engine = await ImageGenerationEngine.load(
          model,
          params: ImageModelParams(device: device),
        );
        engines.add(engine);
        final capabilities = await engine.capabilities;
        expect(capabilities.modelVersion, 'SDXL');
        expect(capabilities.backendName, backend);
        expect(capabilities.supportsLocalDiffusersDirectories, isTrue);
        expect(runtime.loadedFiles, {
          'model': await directory.resolveSymbolicLinks(),
        });
        await runtime.flush();
        expect(
          runtime.calls('worker'),
          isNot(contains(startsWith('context prediction '))),
        );
        for (final request in [
          const TiledImageGenerationRequest(
            prompt: 'fox',
            vaeTiling: ImageVaeTiling(),
          ),
          const SeamlessImageGenerationRequest(prompt: 'fox', circularX: true),
          const HiresFixImageGenerationRequest(
            prompt: 'fox',
            hiresFix: ImageHiresFix.scale(2),
          ),
          ImageEditingRequest(
            prompt: 'fox',
            initialImage: ImageEditingPixels.rgb(
              width: 64,
              height: 64,
              pixels: Uint8List(64 * 64 * 3),
            ),
          ),
        ]) {
          await expectLater(
            engine.generateImage(request),
            throwsA(isA<LlamaUnsupportedException>()),
          );
        }
      });
    }

    for (final family in ['SDXL', 'SD 1.x', 'SDXS (512-DS)']) {
      test('$family preserves directory LoRA request behavior', () async {
        if (family != 'SDXL') {
          await diffusersFile(
            directory,
            diffusersText2,
          ).parent.delete(recursive: true);
          await writeDiffusersFixture(directory, tiny: family != 'SD 1.x');
        }
        runtime.modelVersion = family;
        final engine = await load(model);
        await runtime.flush();
        expect(
          runtime.calls('worker'),
          isNot(contains(startsWith('context prediction '))),
        );
        await expectLater(
          engine.generateImage(
            const LoraImageGenerationRequest(
              prompt: 'fox',
              loras: [ImageLoraWeight('unloaded', 1)],
            ),
          ),
          throwsA(
            isA<LlamaImageGenerationException>().having(
              (error) => error.message,
              'reason',
              contains('which the model did not load'),
            ),
          ),
        );
        final result = await engine.generateImage(
          const LoraImageGenerationRequest(
            prompt: 'fox',
            loras: [],
            steps: 1,
            guidanceScale: 1,
          ),
        );
        expect(result.images, hasLength(1));
      });
    }

    test(
      'disposes a context whose reported family differs from SDXL Base',
      () async {
        runtime.modelVersion = 'SDXL SSD-1B';
        await expectLater(
          load(model),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        await runtime.flush();
        expect(runtime.calls('worker'), contains('sd_dart_exit_free'));
      },
    );

    for (final (name, details) in [
      (
        'missing CLIP-G tensor',
        "Conditioner model tensor 'cond_stage_model.1.transformer.text_model.embeddings.token_embedding.weight' not in model metadata --- residency.cpp:900",
      ),
      (
        'wrong UNet shape',
        "Diffusion model tensor 'model.diffusion_model.input_blocks.0.0.weight' has wrong shape in model metadata: got [3, 3, 4, 319], expected [3, 3, 4, 320] --- residency.cpp:930",
      ),
      ('generic native failure', ''),
    ]) {
      test('keeps the native load reason for $name', () async {
        final path = await directory.resolveSymbolicLinks();
        final suffix = "line 46, column 17: cannot load component from '$path'";
        runtime
          ..loadDiagnostic = details.isEmpty ? suffix : '$details\n$suffix'
          ..rejectLoad = true;
        await expectLater(
          load(model),
          throwsA(
            isA<LlamaModelException>()
                .having(
                  (error) => error.details,
                  'details',
                  'files: checkpoint',
                )
                .having(
                  (error) => error.message,
                  'redacted native reason',
                  allOf([
                    contains("cannot load component from '<checkpoint file>'"),
                    if (details.isNotEmpty) contains(details),
                    isNot(contains(path)),
                  ]),
                ),
          ),
        );
      });
    }

    test('includes the second encoder in memory admission', () async {
      final total = [
        for (final name in [...diffusersWeights, diffusersText2])
          await diffusersFile(directory, name).length(),
      ].reduce((a, b) => a + b);
      driver.memoryBudget = (
        bytes: estimateImageGenerationMemoryBytes(total - 1),
        source: 'test',
      );
      await expectLater(
        load(model),
        throwsA(
          isA<LlamaImageMemoryException>().having(
            (error) => error.weightBytes,
            'four-file weight budget',
            total,
          ),
        ),
      );
      expect(driver.starts, 0);
    });

    test('retains unrelated native load errors', () async {
      final error = LlamaModelException('The device ran out of memory.');
      driver.onStart = () => throw error;
      await expectLater(load(model), throwsA(same(error)));
    });
  });

  group('desktop x64 Diffusers directories', () {
    for (final platform in ['linux', 'windows']) {
      for (final (device, backend) in [
        (ComputeDevice.cpu, 'CPU'),
        (ComputeDevice.gpu, 'Vulkan0'),
      ]) {
        for (final (family, prediction) in [
          ('SD 1.x', null),
          ('SDXS (512-DS)', null),
          ('SD 2.x', 'epsilon'),
          ('SD 2.x', 'v_prediction'),
          ('SDXL', null),
        ]) {
          test(
            'loads $family ${prediction ?? ''} on $platform $backend',
            () async {
              driver
                ..operatingSystemOverride = platform
                ..isLinuxX64 = platform == 'linux'
                ..isWindowsX64 = platform == 'windows'
                ..runtimeCommit = 'da52b0f'
                ..diffusersReleaseTag = 'v0.5.0-3'
                ..devices =
                    'CPU\tRecording runtime\nVulkan0\tRecording Vulkan\n';
              if (prediction != null) {
                await writeSd2DiffusersFixture(
                  directory,
                  predictionType: prediction,
                );
              } else if (family == 'SDXL') {
                await writeSdxlDiffusersFixture(directory);
              } else {
                await writeDiffusersFixture(
                  directory,
                  tiny: family.startsWith('SDXS'),
                );
              }
              runtime
                ..modelVersion = family
                ..loadsFp8AsF16OnMetal = true;
              final model = ImageGenerationModel.localDiffusersDirectory(
                directory.path,
              );
              final engine = await ImageGenerationEngine.load(
                model,
                params: ImageModelParams(device: device),
              );
              engines.add(engine);
              final caps = await engine.capabilities;
              expect(caps.backendName, backend);
              expect(caps.supportsLocalDiffusersDirectories, isTrue);
              expect(caps.supportsImageEditing, isFalse);
              expect(caps.supportsHiresFix, isFalse);
              expect(caps.supportsControlNet, isFalse);
              expect(caps.supportsSamplingPreviews, isFalse);
              expect(runtime.loadedFiles, {
                'model': await directory.resolveSymbolicLinks(),
              });
              await runtime.flush();
              if (prediction != null) {
                expect(
                  runtime.calls('worker'),
                  contains(
                    'context prediction ${prediction == 'epsilon' ? 'eps' : 'v'}',
                  ),
                );
              }

              const requests = [
                TiledImageGenerationRequest(
                  prompt: 'tiles',
                  vaeTiling: ImageVaeTiling(),
                ),
                SeamlessImageGenerationRequest(
                  prompt: 'seams',
                  circularX: true,
                ),
                HiresFixImageGenerationRequest(
                  prompt: 'hires',
                  hiresFix: ImageHiresFix.scale(2),
                ),
                PreviewImageGenerationRequest(prompt: 'preview'),
              ];
              for (final request in requests) {
                await expectLater(
                  engine.generate(request),
                  throwsA(isA<LlamaUnsupportedException>()),
                );
              }
              final image = ImageEditingPixels.rgb(
                width: 64,
                height: 64,
                pixels: Uint8List(64 * 64 * 3),
              );
              for (final request in [
                ImageEditingRequest(prompt: 'edit', initialImage: image),
                ReferenceImageEditingRequest(
                  prompt: 'reference',
                  recipe: ImageReferenceEditingRecipe.fluxKontext,
                  references: [image],
                ),
                ControlNetImageGenerationRequest(
                  prompt: 'control',
                  control: ImageControlNetCondition(image: image),
                ),
              ]) {
                await expectLater(
                  engine.generate(request),
                  throwsA(isA<LlamaUnsupportedException>()),
                );
              }
              await expectLater(
                engine.generate(
                  const LoraImageGenerationRequest(
                    prompt: 'adapter',
                    loras: [ImageLoraWeight('adapter', 1)],
                  ),
                ),
                throwsA(isA<LlamaImageGenerationException>()),
              );
            },
          );
        }
      }
    }

    for (final (platform, device, canFit) in [
      ('linux', ComputeDevice.cpu, false),
      ('linux', ComputeDevice.gpu, false),
      ('linux', ComputeDevice.gpu, true),
      ('windows', ComputeDevice.gpu, true),
    ]) {
      test(
        '$platform ${device.name} memory preflight (loads: $canFit)',
        () async {
          await writeDiffusersFixture(directory);
          runtime
            ..modelVersion = 'SD 1.x'
            ..loadsFp8AsF16OnMetal = true;
          final weightBytes = [
            for (final name in diffusersWeights)
              await diffusersFile(directory, name).length(),
          ].reduce((a, b) => a + b);
          final required = estimateImageGenerationMemoryBytes(weightBytes);
          final gpuBytes = required - weightBytes;
          const hostSource = 'MemAvailable in /proc/meminfo';
          final hostBudget = platform == 'linux'
              ? (
                  bytes: canFit ? weightBytes : weightBytes - 1,
                  source: hostSource,
                )
              : null;
          driver
            ..operatingSystemOverride = platform
            ..isLinuxX64 = platform == 'linux'
            ..isWindowsX64 = platform == 'windows'
            ..runtimeCommit = 'da52b0f'
            ..devices = 'CPU\tHost\nVulkan0\tNVIDIA L4\n'
            ..memoryBudget = device == ComputeDevice.cpu
                ? (bytes: required - 1, source: hostSource)
                : hostBudget
            ..gpuMemory = [
              (
                name: 'Vulkan0 (NVIDIA L4)',
                totalBytes: gpuBytes + 1,
                freeBytes: gpuBytes,
                integrated: false,
              ),
            ];
          final logs = <LlamaLogRecord>[];
          final logger = LlamaLogger.instance;
          final level = logger.level;
          logger
            ..setLevel(LlamaLogLevel.warn)
            ..setHandler(logs.add);
          addTearDown(() {
            logger
              ..setLevel(level)
              ..setHandler(null);
          });
          final loading = ImageGenerationEngine.load(
            ImageGenerationModel.localDiffusersDirectory(directory.path),
            params: ImageModelParams(device: device),
          );
          if (canFit) {
            engines.add(await loading);
            expect(driver.starts, 1);
            expect(driver.lastConfig!.flashAttention, isTrue);
            expect(driver.lastConfig!.autoFit, isTrue);
            expect(
              logs.map((record) => record.message),
              contains(
                allOf(
                  contains('Vulkan0'),
                  contains(
                    'Automatic fit can stream weights from system memory',
                  ),
                ),
              ),
            );
          } else {
            await expectLater(
              loading,
              throwsA(
                isA<LlamaImageMemoryException>()
                    .having(
                      (error) => error.requiredBytes,
                      'resident requirement',
                      required,
                    )
                    .having(
                      (error) => error.availableBytes,
                      'limit',
                      required - 1,
                    )
                    .having(
                      (error) => error.source,
                      'source',
                      contains(hostSource),
                    ),
              ),
            );
            expect(driver.starts, 0);
          }
        },
      );
    }

    for (final (platform, diagnostic) in [
      ('linux', 'Linux arm64'),
      ('windows', 'Windows arm64'),
      ('macos', 'macOS x64'),
      ('android', 'Android'),
      ('ios', 'iOS'),
    ]) {
      test('refuses $diagnostic before the runtime probe', () async {
        driver
          ..operatingSystemOverride = platform
          ..macosX64 = platform == 'macos';
        await expectLater(
          load(ImageGenerationModel.localDiffusersDirectory('missing/private')),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'host',
              contains(diagnostic),
            ),
          ),
        );
        expect(driver.probes, 0);
        expect(driver.starts, 0);
      });
    }

    for (final platform in ['linux', 'windows', 'macos']) {
      final otherGpu = platform == 'macos' ? 'Vulkan0' : 'MTL0';
      for (final backend in [otherGpu, 'CUDA0', 'OpenCL0', 'BLAS']) {
        test('refuses $backend on $platform before file access', () async {
          driver
            ..operatingSystemOverride = platform
            ..isLinuxX64 = platform == 'linux'
            ..isWindowsX64 = platform == 'windows'
            ..runtimeCommit = 'da52b0f'
            ..devices = '$backend\tRecording backend\n';
          await expectLater(
            ImageGenerationEngine.load(
              ImageGenerationModel.localDiffusersDirectory('missing/private'),
              params: ImageModelParams(
                device: backend == 'BLAS'
                    ? ComputeDevice.gpu
                    : ComputeDevice.auto,
              ),
            ),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'backend',
                contains(backend),
              ),
            ),
          );
          expect(driver.starts, 0);
        });
      }
    }
  });

  group('local Diffusers guards', () {
    late ImageGenerationModel model;

    setUp(() async {
      await writeDiffusersFixture(directory);
      model = ImageGenerationModel.localDiffusersDirectory(directory.path);
      driver
        ..operatingSystemOverride = 'macos'
        ..runtimeCommit = 'da52b0f';
      runtime.modelVersion = 'SD 1.x';
    });

    test('sums the three weight files in CPU memory preflight', () async {
      final size = [
        for (final name in diffusersWeights)
          await diffusersFile(directory, name).length(),
      ].reduce((a, b) => a + b);
      driver.memoryBudget = (
        bytes: estimateImageGenerationMemoryBytes(size - 1),
        source: 'test',
      );
      await expectLater(
        load(model),
        throwsA(
          isA<LlamaImageMemoryException>().having(
            (error) => error.weightBytes,
            'aggregate bytes',
            size,
          ),
        ),
      );
      expect(driver.starts, 0);
    });

    test(
      'directory and single file pass the same F32 convolution budget',
      () async {
        const shape = [64, 4, 3, 3];
        await writeDiffusersFixture(
          directory,
          extraUnet: {'conv_in.weight': (shape: shape, dtype: 'F32')},
        );
        await writeDiffusersWeights(directory, 'checkpoint.safetensors', {
          'model.diffusion_model.input_blocks.0.0.weight': (
            shape: shape,
            dtype: 'F32',
          ),
        });
        final diskBytes = [
          for (final name in diffusersWeights)
            await diffusersFile(directory, name).length(),
        ].reduce((a, b) => a + b);
        const saved = 64 * 4 * 3 * 3 * 2;
        final budget = estimateImageGenerationMemoryBytes(diskBytes - saved);
        driver.memoryBudget = (bytes: budget, source: 'test');
        final single = await load(
          ImageGenerationModel(
            ModelSource.path(
              diffusersFile(directory, 'checkpoint.safetensors').path,
            ),
            role: ImageModelRole.checkpoint,
          ),
        );
        await single.dispose();
        final engine = await load(model);
        await engine.dispose();
        driver.memoryBudget = (bytes: budget - 1, source: 'test');
        await expectLater(
          load(model),
          throwsA(
            isA<LlamaImageMemoryException>().having(
              (error) => error.weightBytes,
              'resident weight bytes',
              diskBytes - saved,
            ),
          ),
        );
        expect(driver.starts, 2);
      },
    );

    test('refuses v-prediction before starting a native session', () async {
      await writeDiffusersScheduler(directory, {
        ...diffusersSchedulerConfig,
        'prediction_type': 'v_prediction',
      });
      await expectLater(
        load(model),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            contains('scheduler prediction_type'),
          ),
        ),
      );
      expect(driver.starts, 0);
    });

    test('refuses added CLIP tokens before the image worker starts', () async {
      await writeDiffusersFixture(directory, textRows: 49409);
      await expectLater(
        load(model),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('Textual-inversion'),
              isNot(contains(directory.path)),
            ),
          ),
        ),
      );
      expect(driver.starts, 0);
    });

    test(
      'counts FP8 expansion and refuses FP8 on an incapable Metal runtime',
      () async {
        const tokenRows = 49408;
        await writeDiffusersFixture(directory);
        await writeDiffusersWeights(directory, diffusersText, {
          'text_model.embeddings.token_embedding.weight': (
            shape: [tokenRows, 768],
            dtype: 'F8_E4M3',
          ),
          'text_model.encoder.layers.0.layer_norm1.weight': (
            shape: [768],
            dtype: 'F32',
          ),
        });
        final diskBytes = [
          for (final name in diffusersWeights)
            await diffusersFile(directory, name).length(),
        ].reduce((a, b) => a + b);
        driver.memoryBudget = (
          bytes: estimateImageGenerationMemoryBytes(diskBytes),
          source: 'test',
        );
        await expectLater(
          load(model),
          throwsA(
            isA<LlamaImageMemoryException>().having(
              (error) => error.weightBytes,
              'expanded lookup weights',
              diskBytes + tokenRows * 768 * 3,
            ),
          ),
        );
        driver
          ..devices = 'MTL0\tMetal\nCPU\tCPU\n'
          ..loadsFp8AsF16OnMetal = false;
        await expectLater(
          ImageGenerationEngine.load(
            model,
            params: const ImageModelParams(device: ComputeDevice.gpu),
          ),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'FP8 Metal refusal',
              contains('FP8'),
            ),
          ),
        );
        expect(driver.starts, 0);
      },
    );

    for (final (platform, intel, commit, api, diagnostic) in [
      ('macos', true, 'da52b0f', true, 'macOS x64'),
      ('macos', false, 'be48649', true, 'macOS arm64 CPU or Metal'),
      ('macos', false, 'da52b0f', false, 'macOS arm64 CPU or Metal'),
      ('linux', false, 'be48649', true, 'Linux x64 CPU or Vulkan'),
      ('linux', false, 'da52b0f', false, 'Linux x64 CPU or Vulkan'),
      ('windows', false, 'be48649', true, 'Windows x64 CPU or Vulkan'),
      ('windows', false, 'da52b0f', false, 'Windows x64 CPU or Vulkan'),
    ]) {
      test(
        '$diagnostic refuses runtime $commit (upscaler API: $api) before file access',
        () async {
          driver
            ..operatingSystemOverride = platform
            ..macosX64 = intel
            ..isLinuxX64 = platform == 'linux'
            ..isWindowsX64 = platform == 'windows'
            ..runtimeCommit = commit
            ..hasUpscalerApi = api;
          await expectLater(
            load(
              ImageGenerationModel.localDiffusersDirectory('missing/private'),
            ),
            throwsA(
              isA<LlamaUnsupportedException>().having(
                (error) => error.message,
                'host or runtime',
                contains(diagnostic),
              ),
            ),
          );
          expect(driver.starts, 0);
        },
      );
    }

    test(
      'disposes a native session whose model family differs from its header',
      () async {
        runtime.modelVersion = 'SD 2.x';
        await expectLater(
          load(model),
          throwsA(isA<LlamaUnsupportedException>()),
        );
        await runtime.flush();
        expect(driver.starts, 1);
        expect(runtime.calls('worker'), contains('sd_dart_exit_free'));
      },
    );

    test('disposes a native session after cancellation during load', () async {
      final token = ModelDownloadCancelToken();
      driver.onStart = token.cancel;
      await expectLater(
        ImageGenerationEngine.load(
          model,
          params: const ImageModelParams(device: ComputeDevice.cpu),
          download: ModelLoadOptions(cancelToken: token),
        ),
        throwsA(isA<LlamaStateException>()),
      );
      await runtime.flush();
      expect(driver.starts, 1);
      expect(runtime.calls('worker'), contains('sd_dart_exit_free'));
    });

    test(
      'refuses changes after validation before the native worker starts',
      () async {
        await expectLater(
          ImageGenerationEngine.load(
            model,
            params: const ImageModelParams(device: ComputeDevice.cpu),
            onProgress: (_) => diffusersFile(
              directory,
              diffusersVae,
            ).writeAsBytesSync([0], mode: FileMode.append),
          ),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'identity recheck',
              contains('changed'),
            ),
          ),
        );
        expect(driver.starts, 0);
      },
    );

    for (final family in ['SD 1.x', 'SD 2.x', 'SDXS (512-DS)']) {
      test(
        'refuses unqualified request types for $family Diffusers directories',
        () async {
          if (family == 'SD 2.x') {
            await writeSd2DiffusersFixture(directory);
          } else if (family == 'SDXS (512-DS)') {
            await writeDiffusersFixture(directory, tiny: true);
          }
          runtime.modelVersion = family;
          final engine = await load(model);
          final caps = await engine.capabilities;
          expect(caps.supportsImageEditing, isFalse);
          expect(caps.supportsHiresFix, isFalse);
          expect(caps.supportsControlNet, isFalse);
          expect(caps.supportsSamplingPreviews, isFalse);
          final image = ImageEditingPixels.rgb(
            width: 64,
            height: 64,
            pixels: Uint8List(64 * 64 * 3),
          );
          for (final request in [
            ImageEditingRequest(prompt: 'edit', initialImage: image),
            ControlNetImageGenerationRequest(
              prompt: 'control',
              control: ImageControlNetCondition(image: image),
            ),
            const TiledImageGenerationRequest(
              prompt: 'tiles',
              vaeTiling: ImageVaeTiling(),
            ),
            const SeamlessImageGenerationRequest(
              prompt: 'seamless',
              circularX: true,
            ),
            const HiresFixImageGenerationRequest(
              prompt: 'hires',
              hiresFix: ImageHiresFix.scale(
                1.5,
                steps: 2,
                denoisingStrength: 0.4,
              ),
            ),
            const PreviewImageGenerationRequest(prompt: 'preview'),
          ]) {
            await expectLater(
              engine.generate(request),
              throwsA(isA<LlamaUnsupportedException>()),
            );
          }
          await expectLater(
            engine.generate(
              const LoraImageGenerationRequest(
                prompt: 'adapter',
                loras: [ImageLoraWeight('adapter', 1)],
              ),
            ),
            throwsA(isA<LlamaImageGenerationException>()),
          );
        },
      );
    }
  });

  test('a directory cannot bypass the individual-file contract', () async {
    await expectLater(
      load(ImageGenerationModel(ModelSource.path(directory.path))),
      throwsA(isA<LlamaModelException>()),
    );
    expect(driver.starts, 0);
  });
}

final class _RecordingDriver
    with NativeImageFileResolution
    implements ImageGenerationDriver {
  _RecordingDriver(this.runtime);

  final FakeStableDiffusionRuntime runtime;
  int starts = 0;
  ImageGenerationSessionConfig? lastConfig;
  int probes = 0;
  String? operatingSystemOverride;
  String runtimeCommit = 'fixture';
  bool macosX64 = false;
  bool hasUpscalerApi = true;
  String? diffusersReleaseTag;
  bool loadsFp8AsF16OnMetal = true;
  String devices = 'CPU\tRecording runtime\n';
  ImageGenerationMemoryBudget? memoryBudget;
  List<StableDiffusionGpuMemory>? gpuMemory;
  void Function()? onStart;

  @override
  String get operatingSystem =>
      operatingSystemOverride ?? Platform.operatingSystem;

  @override
  bool get isMacosX64 => macosX64;

  @override
  bool isLinuxX64 = false;

  @override
  bool isWindowsX64 = false;

  @override
  Future<StableDiffusionRuntimeStatus> probeInBackground() async {
    probes++;
    final calls = resolveFakeStableDiffusionExports(
      (name) => !hasUpscalerApi && name == 'sd_dart_upscale_v1'
          ? throw ArgumentError.value(name)
          : Pointer.fromAddress(0x1000),
      releaseTag: diffusersReleaseTag ?? 'unknown',
    );
    return StableDiffusionRuntimeStatus.available(
      version: 'recording-runtime',
      commit: runtimeCommit,
      supportsUpscalerV1: hasUpscalerApi,
      supportsSdxlDiffusersV1: calls?.supportsSdxlDiffusersV1 ?? false,
      supportsDiffusersFp16V1: calls?.supportsDiffusersFp16V1 ?? false,
      loadsFp8AsF16OnMetal: loadsFp8AsF16OnMetal,
      devices: parseStableDiffusionDeviceList(devices),
    );
  }

  @override
  int? fileSize(String path) => stableDiffusionFileSize(path);

  @override
  Future<Uint8List> readFileRange(String path, int offset, int length) =>
      readStableDiffusionFileRange(path, offset, length);

  @override
  Future<ImageGenerationMemoryLimits> memoryLimits(
    ImageGenerationComputeDevice device, {
    required bool runtimePicksGpu,
    List<StableDiffusionGpuMemory>? gpus,
  }) async => device == ImageGenerationComputeDevice.otherGpu && gpus != null
      ? stableDiffusionGpuMemoryLimits(
          gpus,
          runtimePicksGpu: runtimePicksGpu,
          hostBudget: () => memoryBudget,
        )
      : (refuse: memoryBudget, slower: null);

  @override
  Future<List<StableDiffusionGpuMemory>?> readGpuMemory() async => gpuMemory;

  @override
  Future<ImageGenerationSession> start(ImageGenerationSessionConfig config) {
    starts++;
    lastConfig = config;
    onStart?.call();
    return StableDiffusionImageWorker.start(
      config,
      resolveCalls: runtime.resolver,
    );
  }
}
