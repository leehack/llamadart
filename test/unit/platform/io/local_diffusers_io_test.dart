@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/image/local_diffusers_model.dart';
import 'package:llamadart/src/platform/io/local_diffusers_io.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../support/local_diffusers_fixture.dart';

void main() {
  late Directory parent;
  late Directory root;

  setUp(() async {
    parent = await Directory.systemTemp.createTemp('diff1219-private-');
    root = await Directory(p.join(parent.path, 'model')).create();
    await writeDiffusersFixture(root);
  });

  tearDown(() => parent.delete(recursive: true));

  Future<ResolvedLocalDiffusersDirectory> resolve({
    String? path,
    Map<String, String>? identities,
    bool supportsFp16Variant = false,
    ModelLoadOptions options = ModelLoadOptions.defaults,
    void Function(ModelDownloadProgress)? onProgress,
  }) => resolveLocalDiffusersDirectory(
    LocalDiffusersModel(path ?? root.path, sha256: identities),
    options: options,
    supportsFp16Variant: supportsFp16Variant,
    onProgress: onProgress,
  );

  Matcher refused<T extends LlamaException>([String? diagnostic]) => throwsA(
    isA<T>().having(
      (error) => error.toString(),
      'redacted',
      allOf([
        isNot(contains(parent.path)),
        isNot(contains('private-payload')),
        if (diagnostic != null) contains(diagnostic),
      ]),
    ),
  );

  Future<Map<String, String>> hashFiles([
    Iterable<String> paths = diffusersFiles,
  ]) async => {
    for (final name in paths)
      name: (await sha256.bind(diffusersFile(root, name).openRead()).single)
          .toString(),
  };

  void expectNativeWeightPaths(ResolvedLocalDiffusersDirectory directory) {
    expect(
      directory.weightFiles.values.map((weight) => weight.path),
      everyElement(isNot(contains(Platform.isWindows ? '/' : r'\'))),
    );
  }

  test(
    'loads a non-ASCII model directory and returns native separators',
    () async {
      root = await root.rename(p.join(parent.path, '모델-café'));
      final result = await resolve();
      expect(result.path, await root.resolveSymbolicLinks());
      expectNativeWeightPaths(result);
      expect(
        result.weightFiles.values.map((file) => file.path),
        unorderedEquals([
          for (final name in diffusersWeights)
            p.normalize(p.join(result.path, name)),
        ]),
      );
      await result.recheck();
    },
  );

  for (final name in ['unet', diffusersIndex]) {
    test('refuses a non-canonical on-disk spelling of $name', () async {
      final original = p.join(root.path, name);
      final intermediate = p.join(root.path, 'private-payload');
      final renamed = p.join(root.path, name.toUpperCase());
      if (name == 'unet') {
        await (await Directory(original).rename(intermediate)).rename(renamed);
      } else {
        await (await File(original).rename(intermediate)).rename(renamed);
      }
      await expectLater(resolve(), refused<LlamaModelException>());
    });
  }

  if (Platform.isWindows) {
    test(
      'normalizes mixed separators in a Windows root and its weights',
      () async {
        final result = await resolve(path: '${parent.path}/model');
        expect(result.path, await root.resolveSymbolicLinks());
        expectNativeWeightPaths(result);
        await result.recheck();
      },
    );

    test(
      'refuses explicit Windows device path prefixes with a redacted error',
      () async {
        for (final prefix in [r'\\?\', r'\\.\', '//?/', '//./']) {
          await expectLater(
            resolve(path: '$prefix${root.path}'),
            refused<LlamaModelException>('device or extended-length'),
          );
        }
      },
    );

    test(
      'refuses a long ordinary Windows path with a redacted error',
      () async {
        final long = await Directory(
          p.join(root.path, 'a' * 120, 'b' * 120, 'c' * 40),
        ).create(recursive: true);
        expect((await long.resolveSymbolicLinks()).length, greaterThan(259));
        await expectLater(
          resolve(path: long.path),
          refused<LlamaModelException>('shorter Windows path'),
        );
      },
    );

    test('refuses long native component paths even if the root fits', () async {
      final name = 'a' * (245 - root.path.length - 1);
      final deep = await Directory(p.join(root.path, name)).create();
      await writeDiffusersFixture(deep);
      await expectLater(
        resolve(path: deep.path),
        refused<LlamaModelException>('shorter Windows path'),
      );
    });

    test(
      'refuses a Windows path only the fp16 filename makes too long',
      () async {
        final base = await root.resolveSymbolicLinks();
        final name = 'a' * (259 - diffusersUnet.length - base.length - 2);
        final deep = await Directory(p.join(base, name)).create();
        await writeDiffusersFixture(deep);
        final resolved = await resolve(path: deep.path);
        expect(
          resolved.weightFiles[ImageModelRole.diffusionModel]!.path.length,
          259,
        );
        await useDiffusersFp16(deep, [diffusersUnet]);
        await expectLater(
          resolve(path: deep.path, supportsFp16Variant: true),
          refused<LlamaModelException>('shorter Windows path'),
        );
      },
    );

    test('does not fall back past a dangling Windows junction', () async {
      await useDiffusersFp16(root, [diffusersUnet]);
      final component = p.join(root.path, 'unet');
      final target = await Directory(p.join(component, 'target')).create();
      final canonical = p.posix.basename(diffusersUnet);
      final created = await Process.run('cmd.exe', [
        '/c',
        'mklink',
        '/J',
        canonical,
        'target',
      ], workingDirectory: component);
      expect(created.exitCode, 0, reason: created.stderr.toString());
      await target.delete();
      await expectLater(
        resolve(supportsFp16Variant: true),
        refused<LlamaModelException>(diffusersUnet),
      );
    });

    for (final component in [false, true]) {
      test(
        'refuses an NTFS junction at the ${component ? 'component' : 'root'}',
        () async {
          late String link;
          if (component) {
            await Directory(
              p.join(root.path, 'unet'),
            ).rename(p.join(root.path, 'target'));
            final created = await Process.run('cmd.exe', [
              '/c',
              'mklink',
              '/J',
              'unet',
              'target',
            ], workingDirectory: root.path);
            expect(created.exitCode, 0, reason: created.stderr.toString());
            link = p.join(root.path, 'unet');
          } else {
            final created = await Process.run('cmd.exe', [
              '/c',
              'mklink',
              '/J',
              'alias',
              'model',
            ], workingDirectory: parent.path);
            expect(created.exitCode, 0, reason: created.stderr.toString());
            link = p.join(parent.path, 'alias');
          }
          expect(
            await FileSystemEntity.type(link, followLinks: false),
            FileSystemEntityType.link,
          );
          await expectLater(
            resolve(path: component ? root.path : link),
            refused<LlamaModelException>(
              component ? 'regular unet component' : 'regular directory',
            ),
          );
        },
      );
    }

    test('gives a redacted diagnostic for a bare Windows share', () async {
      await expectLater(
        resolve(path: r'\\private-payload\share\'),
        refused<LlamaModelException>('subdirectory of the Windows share'),
      );
    });

    test('accepts a regular directory through a subst drive', () async {
      final drive = [
        for (final letter in 'ZYXWVUTSRQPONMLKJIHGFED'.split('')) '$letter:',
      ].firstWhere((drive) => !Directory('$drive\\').existsSync());
      final created = await Process.run('subst.exe', [drive, parent.path]);
      expect(created.exitCode, 0, reason: created.stderr.toString());
      addTearDown(() async {
        final removed = await Process.run('subst.exe', [drive, '/d']);
        expect(removed.exitCode, 0, reason: removed.stderr.toString());
      });
      final alias = Directory('$drive\\model');
      final result = await resolve(path: alias.path);
      expect(result.path, await alias.resolveSymbolicLinks());
      expect(await FileSystemEntity.identical(result.path, root.path), isTrue);
      await result.recheck();
    });
  }

  group('fp16 Diffusers weights', () {
    test('normalizes probes and returned fp16 paths before use', () async {
      await useDiffusersFp16(root, [diffusersUnet]);
      final resolvedRoot = await root.resolveSymbolicLinks();
      final overrides = _AliasedRoot(root.path, resolvedRoot);
      final result = await IOOverrides.runWithIOOverrides(
        () => resolve(supportsFp16Variant: true),
        overrides,
      );
      final variant = diffusersFp16(diffusersUnet);
      final expected = p.normalize(p.join(resolvedRoot, variant));
      expect(result.weightFiles[ImageModelRole.diffusionModel]!.path, expected);
      expect(overrides.probes, contains(expected));
      expect(
        overrides.probes,
        isNot(contains(p.join(overrides.alias, variant))),
      );
    });

    for (final (family, prediction) in [
      ('SD 1.x', null),
      ('SDXS (512-DS)', null),
      ('SD 2.x', 'eps'),
      ('SD 2.x', 'v'),
      ('SDXL', null),
    ]) {
      test(
        'admits $family ${prediction ?? ''} with exact fp16 paths',
        () async {
          final sdxl = family == 'SDXL';
          if (sdxl) {
            await writeSdxlDiffusersFixture(root);
          } else if (prediction != null) {
            await writeSd2DiffusersFixture(
              root,
              predictionType: prediction == 'v' ? 'v_prediction' : 'epsilon',
            );
          } else if (family.startsWith('SDXS')) {
            await writeDiffusersFixture(root, tiny: true);
          }
          final paths = [...diffusersWeights, if (sdxl) diffusersText2];
          await useDiffusersFp16(root, paths);
          final active = paths.map(diffusersFp16);
          final result = await resolve(
            supportsFp16Variant: true,
            identities: await hashFiles([
              diffusersIndex,
              diffusersScheduler,
              ...active,
            ]),
          );
          expect(result.expectedModelVersion, family);
          expect(result.prediction, prediction);
          expect(
            result.weightFiles.values.map((file) => file.path),
            unorderedEquals(
              active.map((name) => p.normalize(p.join(result.path, name))),
            ),
          );
          expect(
            result.weightBytes,
            result.weightFiles.values.fold<int>(
              0,
              (sum, file) => sum + file.size,
            ),
          );
          await result.recheck();
        },
      );
    }

    test('loads mixed SDXL with unused canonical UNet shards', () async {
      await writeSdxlDiffusersFixture(root);
      await useDiffusersFp16(root, [diffusersUnet]);
      await diffusersFile(root, '$diffusersUnet.index.json').create();
      await diffusersFile(
        root,
        'unet/diffusion_pytorch_model-00001-of-00002.safetensors',
      ).create();
      for (final name in [diffusersVae, diffusersText, diffusersText2]) {
        await diffusersFile(
          root,
          diffusersFp16(name),
        ).writeAsString('inactive');
      }
      final active = [
        diffusersFp16(diffusersUnet),
        diffusersVae,
        diffusersText,
        diffusersText2,
      ];
      final result = await resolve(
        supportsFp16Variant: true,
        identities: await hashFiles([
          diffusersIndex,
          diffusersScheduler,
          ...active,
        ]),
      );
      expect(
        result.weightFiles.values.map((file) => file.path),
        unorderedEquals(
          active.map((name) => p.normalize(p.join(result.path, name))),
        ),
      );
    });

    test(
      'canonical wins and a same-size variant manifest fails admission',
      () async {
        final canonical = diffusersFile(root, diffusersUnet);
        await canonical.copy(
          diffusersFile(root, diffusersFp16(diffusersUnet)).path,
        );
        final manifest = await hashFiles();
        final result = await resolve(
          supportsFp16Variant: true,
          identities: manifest,
        );
        expect(
          result.weightFiles[ImageModelRole.diffusionModel]!.path,
          p.normalize(p.join(result.path, diffusersUnet)),
        );
        final digest = manifest.remove(diffusersUnet)!;
        manifest[diffusersFp16(diffusersUnet)] = digest;
        await expectLater(
          resolve(supportsFp16Variant: true, identities: manifest),
          refused<LlamaArgumentException>('identities'),
        );
      },
    );

    test(
      'old runtime refuses fp16 before malformed headers or digest checks',
      () async {
        await useDiffusersFp16(root, diffusersWeights);
        await diffusersFile(
          root,
          diffusersFp16(diffusersUnet),
        ).writeAsString('malformed');
        final active = [
          diffusersIndex,
          diffusersScheduler,
          ...diffusersWeights.map(diffusersFp16),
        ];
        await expectLater(
          resolve(identities: {for (final path in active) path: '0' * 64}),
          refused<LlamaUnsupportedException>('v0.5.0-4'),
        );
      },
    );

    for (final kind in [
      'link',
      'dangling link',
      'directory',
      'malformed file',
    ]) {
      test('does not fall back past a canonical $kind', () async {
        final canonical = diffusersFile(root, diffusersUnet);
        final variant = await canonical.rename(
          diffusersFile(root, diffusersFp16(diffusersUnet)).path,
        );
        switch (kind) {
          case 'link':
            await Link(canonical.path).create(variant.path);
          case 'dangling link':
            await Link(canonical.path).create(p.join(parent.path, 'missing'));
          case 'directory':
            await Directory(canonical.path).create();
          case 'malformed file':
            await canonical.writeAsString('broken');
        }
        await expectLater(
          resolve(supportsFp16Variant: true),
          refused<LlamaModelException>(diffusersUnet),
        );
      });
    }

    test('does not fall back past a canonical FIFO', () async {
      final path = diffusersFile(root, diffusersUnet).path;
      await useDiffusersFp16(root, [diffusersUnet]);
      final created = await Process.run('mkfifo', [path]);
      expect(created.exitCode, 0, reason: created.stderr.toString());
      await expectLater(
        resolve(supportsFp16Variant: true),
        refused<LlamaModelException>(diffusersUnet),
      );
    }, skip: Platform.isWindows ? 'POSIX named pipe' : null);

    for (final uppercase in [false, if (Platform.isWindows) true]) {
      test(
        'refuses a listed canonical UNet when its type lookup fails (uppercase: $uppercase)',
        () async {
          final canonical = diffusersFile(root, diffusersUnet);
          final variant = await canonical.rename(
            diffusersFile(root, diffusersFp16(diffusersUnet)).path,
          );
          await variant.copy(
            p.join(
              canonical.parent.path,
              uppercase
                  ? p.basename(canonical.path).toUpperCase()
                  : p.basename(canonical.path),
            ),
          );
          final path = p.normalize(
            p.join(await root.resolveSymbolicLinks(), diffusersUnet),
          );
          await expectLater(
            IOOverrides.runWithIOOverrides(
              () => resolve(supportsFp16Variant: true),
              _UnavailableType(path),
            ),
            refused<LlamaModelException>(diffusersUnet),
          );
        },
      );
    }

    test('rejects a symlink at the selected fp16 path', () async {
      final canonical = diffusersFile(root, diffusersUnet);
      final target = await canonical.rename(p.join(parent.path, 'weights'));
      final variant = diffusersFp16(diffusersUnet);
      await Link(diffusersFile(root, variant).path).create(target.path);
      await expectLater(
        resolve(supportsFp16Variant: true),
        refused<LlamaModelException>(variant),
      );
    });

    for (final (index, unsharded) in [
      (diffusersUnet, false),
      (diffusersFp16(diffusersUnet), false),
      (diffusersFp16(diffusersUnet), true),
      ('unet/other.safetensors', true),
    ]) {
      test('refuses $index shard index (unsharded fp16: $unsharded)', () async {
        await useDiffusersFp16(root, [diffusersUnet]);
        if (!unsharded) {
          await diffusersFile(root, diffusersFp16(diffusersUnet)).delete();
        }
        await diffusersFile(root, '$index.index.json').create();
        await expectLater(
          resolve(supportsFp16Variant: true),
          refused<LlamaUnsupportedException>('Sharded'),
        );
      });
    }

    for (final (name, prefix) in [
      (diffusersText, '1.'),
      (diffusersText2, '1.'),
      (diffusersText2, '0.'),
    ]) {
      test(
        'rejects ${prefix}prefixed tensors in ${diffusersFp16(name)}',
        () async {
          final tensor = {
            '${prefix}text_model.embeddings.token_embedding.weight': [1, 1],
          };
          await writeSdxlDiffusersFixture(
            root,
            text: name == diffusersText ? tensor : const {},
            text2: name == diffusersText2 ? tensor : const {},
          );
          await useDiffusersFp16(root, [name]);
          await expectLater(
            resolve(supportsFp16Variant: true),
            refused<LlamaModelException>(diffusersFp16(name)),
          );
        },
      );
    }

    test('refuses an fp16 SD 2.x encoder with 24 layers', () async {
      await writeSd2DiffusersFixture(root, layers: 24);
      await useDiffusersFp16(root, [diffusersText]);
      await expectLater(
        resolve(supportsFp16Variant: true),
        refused<LlamaUnsupportedException>('23-layer'),
      );
    });

    for (final canonicalAdded in [true, false]) {
      test(
        'recheck detects ${canonicalAdded ? 'canonical addition' : 'fp16 modification'}',
        () async {
          await useDiffusersFp16(root, [diffusersUnet]);
          final result = await resolve(supportsFp16Variant: true);
          final variant = diffusersFile(root, diffusersFp16(diffusersUnet));
          if (canonicalAdded) {
            await variant.copy(diffusersFile(root, diffusersUnet).path);
          } else {
            await variant.writeAsString('changed');
          }
          await expectLater(
            result.recheck(),
            refused<LlamaModelException>('changed after validation'),
          );
        },
      );
    }

    for (final family in ['SD 1.x', 'SD 2.x', 'SDXS']) {
      for (final supportsFp16 in [false, true]) {
        test(
          '$family refuses a stray second encoder (fp16: $supportsFp16)',
          () async {
            if (family == 'SD 2.x') await writeSd2DiffusersFixture(root);
            if (family == 'SDXS') await writeDiffusersFixture(root, tiny: true);
            final stray = diffusersFile(root, diffusersFp16(diffusersText2));
            await stray.parent.create();
            await stray.writeAsString('unexpected second encoder');
            await expectLater(
              resolve(supportsFp16Variant: supportsFp16),
              refused<LlamaUnsupportedException>('text_encoder_2'),
            );
          },
        );
      }
    }

    for (final family in ['SD 1.x', 'SD 2.x', 'SDXS', 'SDXL']) {
      test(
        '$family names the active fp16 VAE with a malformed shape',
        () async {
          const wrongDecoder = [1, 3, 1, 1];
          switch (family) {
            case 'SD 2.x':
              await writeSd2DiffusersFixture(
                root,
                vae: {'decoder.conv_in.weight': wrongDecoder},
              );
            case 'SDXL':
              await writeSdxlDiffusersFixture(
                root,
                vae: {'decoder.conv_in.weight': wrongDecoder},
              );
            default:
              final tiny = family == 'SDXS';
              await writeDiffusersFixture(root, tiny: tiny);
              await writeDiffusersWeights(root, diffusersVae, {
                (tiny ? 'decoder.layers.0.weight' : 'decoder.conv_in.weight'): (
                  shape: wrongDecoder,
                  dtype: 'F16',
                ),
                if (tiny)
                  'encoder.layers.0.weight': (
                    shape: [1, 3, 1, 1],
                    dtype: 'F16',
                  ),
              });
          }
          await useDiffusersFp16(root, [diffusersVae]);
          await expectLater(
            resolve(supportsFp16Variant: true),
            refused<LlamaModelException>(diffusersFp16(diffusersVae)),
          );
        },
      );
    }

    test(
      'SD 2.x names the active fp16 OpenCLIP file with a malformed shape',
      () async {
        await writeSd2DiffusersFixture(
          root,
          text: {
            'text_model.embeddings.position_embedding.weight': [76, 1024],
          },
        );
        await useDiffusersFp16(root, [diffusersText]);
        await expectLater(
          resolve(supportsFp16Variant: true),
          refused<LlamaModelException>(diffusersFp16(diffusersText)),
        );
      },
    );
  });

  group('unsupported Diffusers UNet conditioning', () {
    for (final tensor in [
      'class_embedding.weight',
      'encoder_hid_proj.weight',
    ]) {
      for (final family in ['SD 1.x', 'SD 2.x', 'SDXS', 'SDXL Base']) {
        for (final fp16 in [false, true]) {
          test('$family refuses $tensor (fp16: $fp16)', () async {
            switch (family) {
              case 'SD 2.x':
                await writeSd2DiffusersFixture(
                  root,
                  unet: {
                    tensor: [1, 1],
                  },
                );
              case 'SDXL Base':
                await writeSdxlDiffusersFixture(
                  root,
                  unet: {
                    tensor: [1, 1],
                  },
                );
              default:
                await writeDiffusersFixture(
                  root,
                  tiny: family == 'SDXS',
                  extraUnet: {
                    tensor: (shape: [1, 1], dtype: 'F16'),
                  },
                );
            }
            if (fp16) await useDiffusersFp16(root, [diffusersUnet]);
            await expectLater(
              resolve(supportsFp16Variant: fp16),
              refused<LlamaUnsupportedException>('UNet conditioning'),
            );
          });
        }
      }
    }
  });

  group('SD 2.x', () {
    for (final prediction in ['epsilon', 'v_prediction']) {
      test('admits $prediction with 23 OpenCLIP layers', () async {
        await writeSd2DiffusersFixture(root, predictionType: prediction);
        final result = await resolve(
          identities: prediction == 'epsilon' ? await hashFiles() : null,
        );
        expect(result.expectedModelVersion, 'SD 2.x');
        expect(result.prediction, prediction == 'epsilon' ? 'eps' : 'v');
        expect(result.usesTinyAutoencoder, isFalse);
        expect(result.weightFiles.keys.toSet(), {
          ImageModelRole.diffusionModel,
          ImageModelRole.vae,
          ImageModelRole.clipL,
        });
      });
    }

    test('defaults an omitted prediction to native epsilon', () async {
      await writeSd2DiffusersFixture(root);
      await writeDiffusersScheduler(root);
      expect((await resolve()).prediction, 'eps');
    });

    for (final (field, value) in <(String, Object?)>[
      ('prediction_type', 'sample'),
      ('prediction_type', 'velocity'),
      ('prediction_type', 'v'),
      ('rescale_betas_zero_snr', true),
    ]) {
      test('refuses $field $value', () async {
        await writeSd2DiffusersFixture(root);
        await writeDiffusersScheduler(root, {
          ...diffusersSchedulerConfig,
          field: value,
        });
        await expectLater(
          resolve(),
          refused<LlamaUnsupportedException>(
            field == 'prediction_type'
                ? 'v_prediction for SD 2.x'
                : 'scheduler $field',
          ),
        );
      });
    }

    for (final (tensor, shape) in <(String, List<int>?)>[
      ('down_blocks.0.attentions.0.proj_in.weight', [320, 320, 1, 1]),
      ('down_blocks.0.attentions.0.proj_out.weight', [320, 320, 1, 1]),
      ('down_blocks.3.resnets.1.conv2.weight', null),
      ('up_blocks.3.resnets.2.conv2.weight', null),
      ('mid_block.resnets.0.conv1.weight', null),
      ('mid_block.resnets.1.conv1.weight', null),
      ('conv_out.weight', [4, 321, 3, 3]),
      ('time_embedding.linear_1.weight', [1280, 321]),
      ('down_blocks.0.attentions.0.proj_in.weight', null),
      ('down_blocks.0.attentions.0.proj_out.weight', null),
      ('down_blocks.4.resnets.0.conv1.weight', [1, 1, 1, 1]),
      ('time_embedding.cond_proj', [320, 256]),
      ('time_embedding.cond_proj.weight', [320, 256]),
      ('edm_vpred.sigma_max', [1]),
      ('edm_vpred.sigma_min', [1]),
      ('add_embedding.linear_1.weight', [1280, 2816]),
      ('conv_in.weight', [320, 8, 3, 3]),
      ('conv_in.weight', [320, 9, 3, 3]),
    ]) {
      test('refuses UNet override $tensor = $shape', () async {
        await writeSd2DiffusersFixture(root, unet: {tensor: shape});
        await expectLater(
          resolve(),
          refused<LlamaUnsupportedException>('SD 2.x'),
        );
      });
    }

    test('refuses an incompatible VAE decoder shape', () async {
      await writeSd2DiffusersFixture(
        root,
        vae: {
          'decoder.conv_in.weight': [511, 4, 3, 3],
        },
      );
      await expectLater(resolve(), refused<LlamaModelException>('VAE layout'));
    });

    for (final (tensor, shape) in <(String, List<int>?)>[
      ('text_model.encoder.layers.22.self_attn.q_proj.weight', null),
      ('text_model.embeddings.position_embedding.weight', [76, 1024]),
      ('text_model.final_layer_norm.weight', [1023]),
    ]) {
      test('refuses encoder override $tensor = $shape', () async {
        await writeSd2DiffusersFixture(root, text: {tensor: shape});
        await expectLater(resolve(), refused<LlamaModelException>('OpenCLIP'));
      });
    }

    test('refuses a 24-layer OpenCLIP export', () async {
      await writeSd2DiffusersFixture(
        root,
        predictionType: 'v_prediction',
        layers: 24,
      );
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>('23-layer OpenCLIP export'),
      );
    });

    test('refuses weights beyond OpenCLIP layer 23', () async {
      await writeSd2DiffusersFixture(
        root,
        text: {
          'text_model.encoder.layers.24.layer_norm1.weight': [1024],
        },
      );
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>('23-layer OpenCLIP export'),
      );
    });

    test('refuses an expanded vocabulary', () async {
      await writeSd2DiffusersFixture(
        root,
        text: {
          'text_model.embeddings.token_embedding.weight': [49409, 1024],
        },
      );
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>('Textual-inversion'),
      );
    });

    test('refuses a second encoder', () async {
      await writeSd2DiffusersFixture(
        root,
        index: {
          'text_encoder_2': ['transformers', 'CLIPTextModel'],
        },
      );
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>('component schema'),
      );
    });
  });

  group('SDXL Base', () {
    test(
      'validates six identities, all four weight roles and recheck',
      () async {
        await writeSdxlDiffusersFixture(
          root,
          index: {
            'transformer': [null, null],
            'feature_extractor': [null, null],
            'image_encoder': [null, null],
            'tokenizer': ['transformers', 'CLIPTokenizer'],
            'tokenizer_2': ['transformers', 'CLIPTokenizer'],
          },
        );
        final identities = <String, String>{};
        var total = 0;
        for (final name in diffusersSdxlFiles) {
          final file = diffusersFile(root, name);
          total += await file.length();
          identities[name] = (await sha256.bind(file.openRead()).single)
              .toString();
        }
        final progress = <ModelDownloadProgress>[];
        final result = await resolve(
          identities: identities,
          onProgress: progress.add,
        );
        expect(result.expectedModelVersion, 'SDXL');
        expect(result.usesTinyAutoencoder, isFalse);
        expect(result.weightFiles.keys.toSet(), {
          ImageModelRole.diffusionModel,
          ImageModelRole.vae,
          ImageModelRole.clipL,
          ImageModelRole.clipG,
        });
        expect(
          result.weightFiles[ImageModelRole.clipG]!.path,
          p.normalize(p.join(result.path, diffusersText2)),
        );
        expect(
          result.weightBytes,
          total -
              await diffusersFile(root, diffusersIndex).length() -
              await diffusersFile(root, diffusersScheduler).length(),
        );
        expect(progress.last.receivedBytes, total);
        expect(progress.last.totalBytes, total);
        await result.recheck();
        await diffusersFile(
          root,
          diffusersText2,
        ).writeAsString('changed', mode: FileMode.append);
        await expectLater(
          result.recheck(),
          refused<LlamaModelException>('changed after validation'),
        );
      },
    );

    for (final layout in {
      'Refiner addition embedding': {
        'add_embedding.linear_1.weight': [1280, 2560],
      },
      'Inpaint': {
        'conv_in.weight': [320, 9, 3, 3],
      },
      'Instruct-Pix2Pix': {
        'conv_in.weight': [320, 8, 3, 3],
      },
      'SSD-1B mid block': {'mid_block.resnets.1.conv1.weight': null},
      'Vega attention depth': {
        'up_blocks.1.attentions.0.transformer_blocks.1.attn2.to_k.weight': null,
      },
      'v-prediction marker': {'v_pred': <int>[]},
      'EDM max marker': {'edm_vpred.sigma_max': <int>[]},
      'EDM min marker': {'edm_vpred.sigma_min': <int>[]},
      'LCM conditioning projection': {
        'time_embedding.cond_proj.weight': [320, 256],
      },
      'cross-attention width': {
        'up_blocks.1.attentions.0.transformer_blocks.1.attn2.to_k.weight': [
          640,
          1280,
        ],
      },
      'extra UNet stage': {
        'up_blocks.3.resnets.0.conv2.weight': [1, 1, 1, 1],
      },
      'extra UNet transformer block': {
        'down_blocks.1.attentions.0.transformer_blocks.2.attn2.to_k.weight': [
          640,
          2048,
        ],
      },
      'missing residual block': {'up_blocks.2.resnets.2.conv2.weight': null},
    }.entries) {
      test('rejects ${layout.key}', () async {
        await writeSdxlDiffusersFixture(root, unet: layout.value);
        await expectLater(resolve(), refused<LlamaUnsupportedException>());
      });
    }

    for (final tensor in [
      'decoder.conv_in.weight',
      'encoder.conv_in.weight',
      'quant_conv.weight',
      'post_quant_conv.weight',
    ]) {
      test('rejects the wrong SDXL VAE shape for $tensor', () async {
        await writeSdxlDiffusersFixture(
          root,
          vae: {
            tensor: [1, 1, 1, 1],
          },
        );
        await expectLater(
          resolve(),
          refused<LlamaModelException>('SDXL Base VAE layout'),
        );
      });
    }

    test(
      'rejects an index changed while validating the SDXL directory',
      () async {
        await writeSdxlDiffusersFixture(root);
        final index = diffusersFile(root, diffusersIndex);
        await expectLater(
          resolve(
            options: ModelLoadOptions(cancelToken: _IndexChangingToken(index)),
          ),
          refused<LlamaModelException>('index identity'),
        );
      },
    );

    for (final index in <String, Object?>{
      '_class_name': 'StableDiffusionXLImg2ImgPipeline',
      'vae': ['diffusers', 'AutoencoderTiny'],
      'tokenizer': ['transformers', 'BertTokenizer'],
      'tokenizer_2': ['transformers', 'T5TokenizerFast'],
      'force_zeros_for_empty_prompt': false,
    }.entries) {
      test('rejects incompatible ${index.key}', () async {
        await writeSdxlDiffusersFixture(root, index: {index.key: index.value});
        await expectLater(resolve(), refused<LlamaUnsupportedException>());
      });
    }

    for (final scheduler in <Map<String, Object?>>[
      {'_class_name': 'EDMDPMSolverMultistepScheduler'},
      {'_class_name': 'LCMScheduler'},
      {'prediction_type': 'v_prediction'},
      {'prediction_type': 'sample'},
      {'rescale_betas_zero_snr': true},
    ]) {
      test('rejects scheduler override $scheduler', () async {
        await writeSdxlDiffusersFixture(root);
        await writeDiffusersScheduler(root, {
          ...diffusersSchedulerConfig,
          ...scheduler,
        });
        await expectLater(resolve(), refused<LlamaUnsupportedException>());
      });
    }

    const token = 'text_model.embeddings.token_embedding.weight';
    test('rejects expanded CLIP vocabularies', () async {
      await writeSdxlDiffusersFixture(
        root,
        text: {
          token: [57475, 768],
        },
      );
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>('49,408'),
      );
      await writeSdxlDiffusersFixture(
        root,
        text2: {
          token: [57475, 1280],
        },
      );
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>('49,408'),
      );
    });

    for (final tensors in <Map<String, List<int>?>>[
      {'text_projection.weight': null},
      {
        'text_projection.weight': [1280, 768],
      },
      {
        token: null,
        'embeddings.token_embedding.weight': [49408, 1280],
      },
      {'text_model.encoder.layers.31.self_attn.q_proj.weight': null},
      {
        'text_model.encoder.layers.32.self_attn.q_proj.weight': [1],
      },
      for (final prefix in [
        'te.1.',
        'clip_g.',
        'conditioner.embedders.',
        '1.',
        '0.',
      ])
        {
          '${prefix}text_projection.weight': [1],
        },
    ]) {
      test('rejects malformed second encoder $tensors', () async {
        await writeSdxlDiffusersFixture(root, text2: tensors);
        await expectLater(resolve(), refused<LlamaModelException>());
      });
    }

    for (final tensors in <Map<String, List<int>?>>[
      {
        token: null,
        'embeddings.token_embedding.weight': [49408, 768],
      },
      {'text_model.encoder.layers.11.self_attn.q_proj.weight': null},
      {
        'text_model.encoder.layers.12.self_attn.q_proj.weight': [1],
      },
    ]) {
      test('rejects malformed first encoder $tensors', () async {
        await writeSdxlDiffusersFixture(root, text: tensors);
        await expectLater(resolve(), refused<LlamaModelException>());
      });
    }

    test('rejects a missing second encoder directory', () async {
      await writeSdxlDiffusersFixture(root);
      await diffusersFile(root, diffusersText2).parent.delete(recursive: true);
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>(diffusersText2),
      );
    });

    test(
      'gates the fp16 second encoder and still refuses its shard index',
      () async {
        await writeSdxlDiffusersFixture(root);
        final encoder = diffusersFile(root, diffusersText2);
        await encoder.rename(
          p.join(encoder.parent.path, 'model.fp16.safetensors'),
        );
        await expectLater(
          resolve(),
          refused<LlamaUnsupportedException>('v0.5.0-4'),
        );
        await File(
          p.join(encoder.parent.path, 'model.fp16.safetensors.index.json'),
        ).create();
        await expectLater(
          resolve(),
          refused<LlamaUnsupportedException>('Sharded'),
        );
      },
    );

    test('rejects symlinks in the second encoder paths', () async {
      await writeSdxlDiffusersFixture(root);
      final encoder = diffusersFile(root, diffusersText2);
      final moved = await encoder.rename(
        p.join(parent.path, 'encoder.safetensors'),
      );
      await Link(encoder.path).create(moved.path);
      await expectLater(
        resolve(),
        refused<LlamaModelException>(diffusersText2),
      );
      await encoder.delete();
      await encoder.parent.delete();
      await Link(encoder.parent.path).create(parent.path);
      await expectLater(
        resolve(),
        refused<LlamaModelException>('text_encoder_2'),
      );
    });

    test('rechecks the absence of a transformer component', () async {
      await writeSdxlDiffusersFixture(root);
      final result = await resolve();
      await Directory(p.join(root.path, 'transformer')).create();
      await expectLater(
        result.recheck(),
        refused<LlamaUnsupportedException>('transformer'),
      );
    });

    test('checks the manifest family', () async {
      final five = {for (final path in diffusersFiles) path: '0' * 64};
      await expectLater(
        resolve(identities: {...five, diffusersText2: '0' * 64}),
        refused<LlamaArgumentException>('identities'),
      );
      await writeSdxlDiffusersFixture(root);
      await expectLater(
        resolve(identities: five),
        refused<LlamaArgumentException>('identities'),
      );
    });
  });

  for (final tiny in [false, true]) {
    test(
      'validates in place with a ${tiny ? 'tiny' : 'full'} VAE and benign siblings',
      () async {
        if (tiny) await writeDiffusersFixture(root, tiny: true);
        for (final sibling in [
          'tokenizer/vocab.json',
          'safety_checker/model.safetensors',
          'feature_extractor/config.json',
          'vae_large/diffusion_pytorch_model.safetensors',
          'unet/diffusion_pytorch_model.fp16.safetensors',
          'unet/diffusion_pytorch_model.non_ema.safetensors',
          'text_encoder/config.json',
          'vae/diffusion_pytorch_model.bf16.safetensors',
          'standalone.safetensors',
          'README.md',
          '.gitattributes',
        ]) {
          final file = diffusersFile(root, sibling);
          await file.parent.create(recursive: true);
          await file.writeAsString('ignored');
        }
        final progress = <ModelDownloadProgress>[];
        final result = await resolve(onProgress: progress.add);
        expect(result.path, await root.resolveSymbolicLinks());
        expect(result.expectedModelVersion, tiny ? 'SDXS (512-DS)' : 'SD 1.x');
        expect(result.usesTinyAutoencoder, tiny);
        final expected = [
          for (final name in diffusersWeights)
            await diffusersFile(root, name).length(),
        ].reduce((a, b) => a + b);
        expect(result.weightBytes, expected);
        expect(progress, hasLength(1));
        expect(
          progress.single.totalBytes,
          expected +
              await diffusersFile(root, diffusersIndex).length() +
              await diffusersFile(root, diffusersScheduler).length(),
        );
        expect(progress.single.receivedBytes, progress.single.totalBytes);
        await result.recheck();
      },
    );
  }

  test(
    'rejects missing roots, files in place of roots, and parent traversal',
    () async {
      for (final path in [
        p.join(parent.path, 'missing'),
        diffusersFile(root, diffusersIndex).path,
        p.join(root.path, '..', 'model'),
      ]) {
        await expectLater(resolve(path: path), refused<LlamaModelException>());
      }
    },
  );

  test(
    'rejects symlinked roots, including trailing separators and dots',
    () async {
      final link = await Link(p.join(parent.path, 'alias')).create(root.path);
      for (final path in [link.path, '${link.path}/', '${link.path}/.']) {
        await expectLater(resolve(path: path), refused<LlamaModelException>());
      }
    },
  );

  for (final component in ['unet', 'vae', 'text_encoder', 'scheduler']) {
    test('rejects a symlinked $component directory', () async {
      final original = Directory(p.join(root.path, component));
      final relocated = await original.rename(p.join(parent.path, component));
      await Link(original.path).create(relocated.path);
      await expectLater(resolve(), refused<LlamaModelException>());
    });

    test('rejects a missing $component directory', () async {
      await Directory(p.join(root.path, component)).delete(recursive: true);
      await expectLater(resolve(), refused<LlamaModelException>());
    });
  }

  for (final name in diffusersFiles) {
    test('rejects a symlinked $name, even with the correct bytes', () async {
      final original = diffusersFile(root, name);
      final relocated = await original.rename(
        p.join(parent.path, 'private-payload'),
      );
      await Link(original.path).create(relocated.path);
      await expectLater(resolve(), refused<LlamaModelException>());
    });

    test('requires $name', () async {
      await diffusersFile(root, name).delete();
      await expectLater(resolve(), refused<LlamaModelException>());
    });
  }

  for (final name in ['text_encoder_2', 'transformer']) {
    test('rejects unexpected $name on disk', () async {
      await Directory(p.join(root.path, name)).create();
      await expectLater(resolve(), refused<LlamaUnsupportedException>(name));
    });

    test('rejects dangling $name links', () async {
      await Link(
        p.join(root.path, name),
      ).create(p.join(parent.path, 'missing'));
      await expectLater(resolve(), refused<LlamaModelException>());
    });
  }

  test('refuses ambiguous root shard indexes', () async {
    await diffusersFile(
      root,
      'model.safetensors.index.json',
    ).writeAsString('{}');
    await expectLater(
      resolve(),
      refused<LlamaUnsupportedException>('root checkpoint shard index'),
    );
  });

  for (final name in diffusersWeights) {
    test('refuses a shard index alongside canonical $name', () async {
      await diffusersFile(
        root,
        '$name.index.json',
      ).writeAsString('{"weight_map":{"tensor":"../../private-payload"}}');
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>('Sharded'),
      );
    });
  }

  for (final (file, variant) in [
    (diffusersVae, 'vae/diffusion_pytorch_model.bf16.safetensors'),
    (diffusersUnet, 'unet/diffusion_pytorch_model.non_ema.safetensors'),
    (diffusersText, 'text_encoder/pytorch_model.bin'),
  ]) {
    test('refuses variant-only $variant', () async {
      await diffusersFile(root, file).rename(diffusersFile(root, variant).path);
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>('Variant-only'),
      );
    });
  }

  test('bounds component enumeration at 256 entries', () async {
    for (var i = 0; i < 256; i++) {
      await diffusersFile(root, 'unet/ignored-$i').create();
    }
    await expectLater(
      resolve(),
      refused<LlamaUnsupportedException>('too many files'),
    );
  });

  for (final extra in <Map<String, Object?>>[
    {'_class_name': 'StableDiffusionXLPipeline'},
    {'_class_name': 'FluxPipeline'},
    {'unet': 'wrong'},
    {
      'text_encoder': ['transformers', 'OtherTextModel'],
    },
    {
      'vae': ['diffusers', 'Unknown'],
    },
    for (final component in [
      'text_encoder_2',
      'text_encoder_3',
      'transformer',
      'controlnet',
      'prior',
    ])
      {
        component: ['diffusers', 'Unknown'],
      },
  ]) {
    test('refuses index schema $extra', () async {
      await writeDiffusersFixture(root, extraIndex: extra);
      await expectLater(resolve(), refused<LlamaUnsupportedException>());
    });
  }

  for (final (name, content) in [
    ('malformed', '{"private-payload":'),
    ('non-object', '[]'),
    ('duplicate', '{"a":1,"a":2}'),
    ('oversized', ' ' * 65537),
    ('deeply nested', '{"a":${'[' * 33}0${']' * 33}}'),
  ]) {
    test('refuses $name model index JSON', () async {
      await diffusersFile(root, diffusersIndex).writeAsString(content);
      await expectLater(resolve(), refused<LlamaModelException>());
    });
  }

  const schedulerUsesSdBetaEndpoints = {
    'DDIMScheduler': false,
    'DDPMScheduler': false,
    'DEISMultistepScheduler': false,
    'DPMSolverMultistepScheduler': false,
    'DPMSolverSDEScheduler': true,
    'DPMSolverSinglestepScheduler': false,
    'EulerAncestralDiscreteScheduler': false,
    'EulerDiscreteScheduler': false,
    'HeunDiscreteScheduler': true,
    'KDPM2AncestralDiscreteScheduler': true,
    'KDPM2DiscreteScheduler': true,
    'LMSDiscreteScheduler': false,
    'PNDMScheduler': false,
    'UniPCMultistepScheduler': false,
  };
  for (final MapEntry(key: scheduler, value: usesSdBetaEndpoints)
      in schedulerUsesSdBetaEndpoints.entries) {
    test('admits $scheduler with a compatible schedule', () async {
      await writeDiffusersScheduler(root, {
        ...diffusersSchedulerConfig,
        '_class_name': scheduler,
        'timestep_spacing': 'trailing',
      });
      expect((await resolve()).expectedModelVersion, 'SD 1.x');
    });

    for (final field in ['beta_start', 'beta_end', 'beta_schedule']) {
      test('applies the $scheduler default when $field is absent', () async {
        await writeDiffusersScheduler(
          root,
          {...diffusersSchedulerConfig, '_class_name': scheduler}
            ..remove(field),
        );
        if (usesSdBetaEndpoints && field != 'beta_schedule') {
          expect((await resolve()).expectedModelVersion, 'SD 1.x');
        } else {
          await expectLater(
            resolve(),
            refused<LlamaUnsupportedException>('scheduler $field'),
          );
        }
      });
    }
  }

  test('refuses a Python non-finite value in model_index.json', () async {
    final file = diffusersFile(root, diffusersIndex);
    final index = await file.readAsString();
    await file.writeAsString(
      '${index.substring(0, index.length - 1)},"ignored":-Infinity}',
    );
    await expectLater(
      resolve(),
      refused<LlamaModelException>('Invalid or duplicate-key JSON'),
    );
  });

  test(
    'admits epsilon DPM-Solver with Python non-finite sampler values',
    () async {
      final file = diffusersFile(root, diffusersScheduler);
      await writeDiffusersScheduler(root, {
        ...diffusersSchedulerConfig,
        '_class_name': 'DPMSolverMultistepScheduler',
        'prediction_type': 'epsilon',
      });
      final config = await file.readAsString();
      await file.writeAsString(
        '${config.substring(0, config.length - 1)},'
        '"lambda_min_clipped":-Infinity,"ignored":[NaN,Infinity]}',
      );
      expect((await resolve()).expectedModelVersion, 'SD 1.x');
    },
  );

  for (final (field, value) in [
    ('beta_start', 'NaN'),
    ('beta_start', 'Infinity'),
    ('beta_start', '-Infinity'),
    ('beta_end', 'Infinity'),
    ('num_train_timesteps', '-Infinity'),
    ('trained_betas', 'NaN'),
    ('trained_betas', '[0.00085,Infinity]'),
  ]) {
    test('refuses non-finite scheduler $field ($value)', () async {
      final config = jsonEncode({...diffusersSchedulerConfig}..remove(field));
      await diffusersFile(root, diffusersScheduler).writeAsString(
        '${config.substring(0, config.length - 1)},"$field":$value}',
      );
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>('scheduler $field'),
      );
    });
  }

  for (final (field, value) in <(String, Object?)>[
    ('prediction_type', 'v_prediction'),
    ('prediction_type', null),
    ('beta_start', 0.0001),
    ('beta_end', 0.02),
    ('beta_schedule', 'linear'),
    ('num_train_timesteps', 750),
    ('trained_betas', [0.001]),
    ('rescale_betas_zero_snr', true),
  ]) {
    test('refuses incompatible scheduler $field ($value)', () async {
      await writeDiffusersScheduler(root, {
        ...diffusersSchedulerConfig,
        field: value,
      });
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>('scheduler $field'),
      );
    });
  }

  for (final scheduler in [
    'LCMScheduler',
    'TCDScheduler',
    'FlowMatchEulerDiscreteScheduler',
    'private-payload',
  ]) {
    test('refuses an unsupported scheduler class ($scheduler)', () async {
      await writeDiffusersScheduler(root, {
        ...diffusersSchedulerConfig,
        '_class_name': scheduler,
      });
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>('scheduler class'),
      );
    });
  }

  test('admits the native CLIP token table size', () async {
    await writeDiffusersFixture(root, textRows: 49408);
    expect((await resolve()).expectedModelVersion, 'SD 1.x');
  });

  for (final rows in [49407, 49409]) {
    test('refuses a CLIP token table with $rows rows', () async {
      await writeDiffusersFixture(root, textRows: rows);
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>(
          'Textual-inversion exports with added tokens are unsupported',
        ),
      );
    });
  }

  for (final (label, text, diagnostic) in [
    ('malformed', '{', 'invalid or duplicate-key'),
    (
      'duplicate',
      '{"_class_name":"PNDMScheduler","_class_name":"PNDMScheduler"}',
      'invalid or duplicate-key',
    ),
    ('oversized', ' ' * 65537, 'exceeds 64 KiB'),
    ('deep', '{"x":${'[' * 33}0${']' * 33}}', 'invalid or duplicate-key'),
  ]) {
    test('refuses $label scheduler metadata', () async {
      await diffusersFile(root, diffusersScheduler).writeAsString(text);
      await expectLater(
        resolve(),
        refused<LlamaModelException>(
          diagnostic == 'invalid or duplicate-key'
              ? 'Invalid or duplicate-key'
              : diagnostic,
        ),
      );
    });
  }

  for (final channels in [8, 9]) {
    test('refuses a $channels-channel UNet', () async {
      await writeDiffusersFixture(root, unetChannels: channels);
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>('four-channel'),
      );
    });
  }

  test('refuses SDXL UNet embeddings with SD 1.x index metadata', () async {
    await writeDiffusersFixture(
      root,
      extraUnet: {
        'add_embedding.linear_1.weight': (shape: [1], dtype: 'F32'),
      },
    );
    await expectLater(
      resolve(),
      refused<LlamaUnsupportedException>('four-channel'),
    );
  });

  test('refuses 1024-wide SDXS-09', () async {
    await writeSd2DiffusersFixture(root, tinyVae: true);
    await expectLater(
      resolve(),
      refused<LlamaUnsupportedException>('SDXS 512-DS'),
    );
  });

  for (final tiny in [false, true]) {
    test(
      'rejects the wrong VAE class for the ${tiny ? 'tiny' : 'full'} UNet',
      () async {
        await writeDiffusersFixture(root, tiny: tiny, tinyVae: !tiny);
        await expectLater(
          resolve(),
          refused<LlamaModelException>('VAE layout'),
        );
      },
    );
  }

  test('refuses the other narrow tiny UNet layout', () async {
    await writeDiffusersFixture(
      root,
      tiny: true,
      extraUnet: {
        'up_blocks.2.attentions.1.norm.weight': (shape: [1], dtype: 'F32'),
      },
    );
    await expectLater(
      resolve(),
      refused<LlamaUnsupportedException>('SDXS 512-DS'),
    );
  });

  test('rejects mixed UNet and CLIP widths', () async {
    await writeDiffusersFixture(root, textWidth: 1024);
    await expectLater(
      resolve(),
      refused<LlamaModelException>('layouts must match'),
    );
  });

  test('rejects decoder-only TAESD', () async {
    await writeDiffusersFixture(root, tiny: true, decoderOnly: true);
    await expectLater(
      resolve(),
      refused<LlamaModelException>('include its encoder'),
    );
  });

  for (final prefix in [
    'unet.',
    'vae.',
    'te.',
    'model.diffusion_model.',
    'first_stage_model.',
    'cond_stage_model.',
  ]) {
    test('rejects an already-prefixed tensor $prefix', () async {
      await writeDiffusersFixture(
        root,
        extraUnet: {
          '${prefix}private-payload': (shape: [1], dtype: 'F32'),
        },
      );
      await expectLater(resolve(), refused<LlamaModelException>());
    });
  }

  for (final rank in [5, 6]) {
    test('native rank boundary: $rank', () async {
      await writeDiffusersFixture(
        root,
        extraUnet: {
          'rank_probe.weight': (shape: List.filled(rank, 1), dtype: 'F32'),
        },
      );
      if (rank == 5) {
        expect((await resolve()).expectedModelVersion, 'SD 1.x');
      } else {
        await expectLater(resolve(), refused<LlamaModelException>());
      }
    });
  }

  test('rejects truncated tensor payload beyond end of file', () async {
    final file = diffusersFile(root, diffusersUnet);
    final length = await file.length();
    final contents = await file.open(mode: FileMode.append);
    try {
      await contents.truncate(length - 1);
    } finally {
      await contents.close();
    }
    await expectLater(
      resolve(),
      refused<LlamaModelException>('Safetensors weights'),
    );
  });

  Future<({Map<String, dynamic> header, int payload})> readWeights(
    String name,
  ) async {
    final raw = await diffusersFile(root, name).readAsBytes();
    final end = 8 + ByteData.sublistView(raw).getUint64(0, Endian.little);
    return (
      header:
          jsonDecode(utf8.decode(raw.sublist(8, end))) as Map<String, dynamic>,
      payload: raw.length - end,
    );
  }

  test('rejects a declared Safetensors header longer than its file', () async {
    final file = diffusersFile(root, diffusersUnet);
    final raw = await file.readAsBytes();
    ByteData.sublistView(raw).setUint64(0, raw.length - 7, Endian.little);
    await file.writeAsBytes(raw);
    await expectLater(
      resolve(),
      refused<LlamaModelException>('header length exceeds the file size'),
    );
  });

  test('rejects duplicate tensors in a valid recipe', () async {
    final valid = await readWeights(diffusersUnet);
    final duplicate = jsonEncode({
      'conv_out.weight': valid.header['conv_out.weight'],
    });
    final header = jsonEncode(valid.header);
    await writeDiffusersRawWeights(
      root,
      diffusersUnet,
      '${header.substring(0, header.length - 1)},${duplicate.substring(1)}',
      valid.payload,
    );
    await expectLater(
      resolve(),
      refused<LlamaModelException>('duplicate-key JSON'),
    );
  });

  test('rejects invalid metadata in a valid recipe', () async {
    final valid = await readWeights(diffusersUnet);
    valid.header['__metadata__'] = {'private-payload': 2};
    await writeDiffusersRawWeights(
      root,
      diffusersUnet,
      jsonEncode(valid.header),
      valid.payload,
    );
    await expectLater(
      resolve(),
      refused<LlamaModelException>('metadata must be an object of strings'),
    );
  });

  test('rejects a masquerading second text encoder tensor prefix', () async {
    final valid = await readWeights(diffusersText);
    valid.header['1.private-payload'] = {
      'dtype': 'F32',
      'shape': [1],
      'data_offsets': [valid.payload, valid.payload + 4],
    };
    await writeDiffusersRawWeights(
      root,
      diffusersText,
      jsonEncode(valid.header),
      valid.payload + 4,
    );
    await expectLater(
      resolve(),
      refused<LlamaModelException>('invalid tensor name or component prefix'),
    );
  });

  for (final (description, shape, beginDelta, added, diagnostic) in [
    ('overlap', [1], -2, 2, 'overlapping tensor spans'),
    ('gap', [1], 2, 6, 'gap between tensor spans'),
    ('length mismatch', [2], 0, 4, 'tensor byte length does not match'),
    ('negative dimension', [-1], 0, 4, 'invalid tensor dimension'),
    ('fractional dimension', [1.5], 0, 4, 'invalid tensor dimension'),
    (
      'element count overflow',
      [1 << 62, 4],
      0,
      0,
      'tensor element count overflows',
    ),
    ('byte length overflow', [1 << 62], 0, 0, 'tensor byte length overflows'),
  ]) {
    test('rejects $description in a valid recipe', () async {
      final valid = await readWeights(diffusersUnet);
      valid.header['probe.weight'] = {
        'dtype': 'F32',
        'shape': shape,
        'data_offsets': [valid.payload + beginDelta, valid.payload + added],
      };
      await writeDiffusersRawWeights(
        root,
        diffusersUnet,
        jsonEncode(valid.header),
        valid.payload + added,
      );
      await expectLater(resolve(), refused<LlamaModelException>(diagnostic));
    });
  }

  test('rejects negative offsets in a valid recipe', () async {
    final valid = await readWeights(diffusersUnet);
    valid.header['probe.weight'] = {
      'dtype': 'F32',
      'shape': [1],
      'data_offsets': [-1, 3],
    };
    await writeDiffusersRawWeights(
      root,
      diffusersUnet,
      jsonEncode(valid.header),
      valid.payload,
    );
    await expectLater(
      resolve(),
      refused<LlamaModelException>('Safetensors weights'),
    );
  });

  test('rejects trailing payload bytes in a valid recipe', () async {
    final file = diffusersFile(root, diffusersUnet);
    await file.writeAsBytes([0], mode: FileMode.append);
    await expectLater(
      resolve(),
      refused<LlamaModelException>('trailing payload bytes'),
    );
  });

  test('rejects the wrong UNet output channels', () async {
    await writeDiffusersFixture(root, unetOutputChannels: 5);
    await expectLater(
      resolve(),
      refused<LlamaUnsupportedException>('four output channels'),
    );
  });

  test('rejects an SD 1.x UNet pruned like BK-SDM', () async {
    await writeDiffusersFixture(root, pruned: true);
    await expectLater(
      resolve(),
      refused<LlamaUnsupportedException>('full UNet residual block layout'),
    );
  });

  test('rejects an oversized weight header', () async {
    await writeDiffusersRawWeights(
      root,
      diffusersUnet,
      ' ' * ((16 << 20) + 1),
      0,
    );
    await expectLater(resolve(), refused<LlamaModelException>());
  });

  for (final dtype in ['U8', 'BOOL', 'private-payload']) {
    test('rejects unsupported dtype $dtype', () async {
      await writeDiffusersFixture(
        root,
        extraUnet: {
          'dtype_probe.weight': (shape: [1], dtype: dtype),
        },
      );
      await expectLater(resolve(), refused<LlamaUnsupportedException>('dtype'));
    });
  }

  test(
    'hashes all files with aggregate progress and rejects content mismatches',
    () async {
      final manifest = await hashFiles();
      final progress = <ModelDownloadProgress>[];
      final resolved = await resolve(
        identities: manifest,
        onProgress: progress.add,
      );
      expect(progress.length, greaterThanOrEqualTo(diffusersFiles.length));
      expect(
        progress.map((item) => item.receivedBytes),
        orderedEquals(
          progress.map((item) => item.receivedBytes).toList()..sort(),
        ),
      );
      expect(progress.last.receivedBytes, progress.last.totalBytes);
      await resolved.recheck();
      await expectLater(
        resolve(identities: {...manifest, diffusersScheduler: '0' * 64}),
        refused<LlamaModelException>('SHA-256 mismatch'),
      );
    },
  );

  test('observes cancellation before IO and during a hash', () async {
    final early = ModelDownloadCancelToken()..cancel();
    await expectLater(
      resolve(
        path: 'missing',
        options: ModelLoadOptions(cancelToken: early),
      ),
      refused<LlamaStateException>(),
    );
    final token = ModelDownloadCancelToken();
    await expectLater(
      resolve(
        identities: await hashFiles(),
        options: ModelLoadOptions(cancelToken: token),
        onProgress: (progress) {
          expect(progress.receivedBytes, lessThan(progress.totalBytes!));
          token.cancel();
        },
      ),
      refused<LlamaStateException>(),
    );
  });

  for (final (label, options) in [
    ('sha256', ModelLoadOptions(sha256: 'a' * 64)),
    ('cacheDirectory', ModelLoadOptions(cacheDirectory: '/private-payload')),
    ('cachePolicy', ModelLoadOptions(cachePolicy: ModelCachePolicy.refresh)),
    ('bearerToken', ModelLoadOptions(bearerToken: 'private-payload')),
    ('headers', ModelLoadOptions(headers: {'x': 'private-payload'})),
    ('resume', ModelLoadOptions(resume: false)),
    ('maxRetries', ModelLoadOptions(maxRetries: 0)),
  ]) {
    test('rejects non-default $label', () async {
      await expectLater(
        resolve(options: options),
        refused<LlamaUnsupportedException>(),
      );
    });
  }

  test('rechecks scheduler file size before load', () async {
    final result = await resolve();
    await diffusersFile(
      root,
      diffusersScheduler,
    ).writeAsString(' ', mode: FileMode.append);
    await expectLater(
      result.recheck(),
      refused<LlamaModelException>('after validation (size)'),
    );
  });

  test('rechecks modification time before load', () async {
    final result = await resolve();
    await diffusersFile(
      root,
      diffusersUnet,
    ).setLastModified(DateTime.utc(2012));
    await expectLater(
      result.recheck(),
      refused<LlamaModelException>('after validation (modification time)'),
    );
  });

  test(
    'rechecks change time even when size and mtime match',
    () async {
      final file = diffusersFile(root, diffusersUnet);
      final before = await file.stat();
      final result = await resolve();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final mode = before.mode & 0x1ff == 0x180 ? '644' : '600';
      final change = await Process.run('chmod', [mode, file.path]);
      expect(change.exitCode, 0, reason: '${change.stderr}');
      final after = await file.stat();
      expect(after.size, before.size);
      expect(after.modified, before.modified);
      expect(after.changed, isNot(before.changed));
      await expectLater(
        result.recheck(),
        refused<LlamaModelException>('after validation (change time)'),
      );
    },
    skip: Platform.isWindows ? 'Independent ctime mutation uses chmod.' : null,
  );

  test('rechecks component topology before load', () async {
    final result = await resolve();
    await Directory(p.join(root.path, 'text_encoder_2')).create();
    await expectLater(result.recheck(), refused<LlamaUnsupportedException>());
  });
}

final class _AliasedRoot extends IOOverrides {
  _AliasedRoot(this.root, String canonical)
    : alias = '$canonical${p.separator}.';

  final String root;
  final String alias;
  final probes = <String>[];

  @override
  Directory createDirectory(String path) =>
      path == root ? _ResolvedDirectory(alias) : super.createDirectory(path);

  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) {
    probes.add(path);
    return super.fseGetType(path, followLinks);
  }
}

final class _ResolvedDirectory implements Directory {
  _ResolvedDirectory(this.path);

  @override
  final String path;

  @override
  Future<String> resolveSymbolicLinks() async => path;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _UnavailableType extends IOOverrides {
  _UnavailableType(this.path);

  final String path;

  @override
  Future<FileSystemEntityType> fseGetType(
    String path,
    bool followLinks,
  ) async => path == this.path
      ? FileSystemEntityType.notFound
      : super.fseGetType(path, followLinks);
}

final class _IndexChangingToken extends ModelDownloadCancelToken {
  _IndexChangingToken(this.index);

  final File index;
  int _checks = 0;

  @override
  bool get isCancelled {
    // The second cancellation check is after reading the pipeline index.
    if (++_checks == 2) {
      index.writeAsStringSync(' ', mode: FileMode.append);
    }
    return super.isCancelled;
  }
}
