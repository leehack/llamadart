@TestOn('vm')
library;

import 'dart:io';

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
    ModelLoadOptions options = ModelLoadOptions.defaults,
    void Function(ModelDownloadProgress)? onProgress,
  }) => resolveLocalDiffusersDirectory(
    LocalDiffusersModel(path ?? root.path, sha256: identities),
    options: options,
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

  Future<Map<String, String>> hashFiles() async => {
    for (final name in diffusersFiles)
      name: (await sha256.bind(diffusersFile(root, name).openRead()).single)
          .toString(),
  };

  for (final tiny in [false, true]) {
    test(
      'validates in place with a ${tiny ? 'tiny' : 'full'} VAE and benign siblings',
      () async {
        if (tiny) await writeDiffusersFixture(root, tiny: true);
        for (final sibling in [
          'scheduler/scheduler_config.json',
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
          for (final name in diffusersFiles.skip(1))
            await diffusersFile(root, name).length(),
        ].reduce((a, b) => a + b);
        expect(result.weightBytes, expected);
        expect(progress, hasLength(1));
        expect(
          progress.single.totalBytes,
          expected + await diffusersFile(root, diffusersIndex).length(),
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

  for (final component in ['unet', 'vae', 'text_encoder']) {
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

  for (final name in diffusersFiles.skip(1)) {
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
    (diffusersUnet, 'unet/diffusion_pytorch_model.fp16.safetensors'),
    (diffusersVae, 'vae/diffusion_pytorch_model.bf16.safetensors'),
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

  for (final tiny in [false, true]) {
    test('refuses 1024-wide ${tiny ? 'SDXS-09' : 'SD 2.x'}', () async {
      await writeDiffusersFixture(
        root,
        tiny: tiny,
        textWidth: 1024,
        unetWidth: 1024,
      );
      await expectLater(
        resolve(),
        refused<LlamaUnsupportedException>('SDXS 512-DS'),
      );
    });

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

  for (final (description, header, size) in [
    (
      'duplicate tensors',
      '{"x":{"dtype":"F32","shape":[1],"data_offsets":[0,4]},"x":{"dtype":"F32","shape":[1],"data_offsets":[4,8]}}',
      8,
    ),
    (
      'overlap',
      '{"x":{"dtype":"F32","shape":[1],"data_offsets":[0,4]},"y":{"dtype":"F32","shape":[1],"data_offsets":[2,6]}}',
      6,
    ),
    ('gap', '{"x":{"dtype":"F32","shape":[1],"data_offsets":[1,5]}}', 5),
    (
      'length mismatch',
      '{"x":{"dtype":"F32","shape":[2],"data_offsets":[0,4]}}',
      4,
    ),
    (
      'negative dimension',
      '{"x":{"dtype":"F32","shape":[-1],"data_offsets":[0,4]}}',
      4,
    ),
    (
      'fractional dimension',
      '{"x":{"dtype":"F32","shape":[1.5],"data_offsets":[0,4]}}',
      4,
    ),
    (
      'overflow',
      '{"x":{"dtype":"F32","shape":[9223372036854775807,2],"data_offsets":[0,4]}}',
      4,
    ),
    (
      'negative offset',
      '{"x":{"dtype":"F32","shape":[1],"data_offsets":[-1,3]}}',
      4,
    ),
    ('invalid metadata', '{"__metadata__":{"private-payload":2}}', 0),
  ]) {
    test('rejects $description', () async {
      await writeDiffusersRawWeights(root, diffusersUnet, header, size);
      await expectLater(resolve(), refused<LlamaModelException>());
    });
  }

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
      expect(progress, hasLength(4));
      expect(
        progress.map((item) => item.receivedBytes),
        orderedEquals(
          progress.map((item) => item.receivedBytes).toList()..sort(),
        ),
      );
      expect(progress.last.receivedBytes, progress.last.totalBytes);
      await resolved.recheck();
      await expectLater(
        resolve(identities: {...manifest, diffusersText: '0' * 64}),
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

  test(
    'rechecks file size, modification times, and topology before load',
    () async {
      final file = diffusersFile(root, diffusersUnet);
      var resolved = await resolve();
      await file.writeAsBytes([0], mode: FileMode.append);
      await expectLater(
        resolved.recheck(),
        refused<LlamaModelException>('changed'),
      );
      await writeDiffusersFixture(root);
      resolved = await resolve();
      await file.setLastModified(DateTime.utc(2012));
      await expectLater(
        resolved.recheck(),
        refused<LlamaModelException>('changed'),
      );
      resolved = await resolve();
      await Directory(p.join(root.path, 'text_encoder_2')).create();
      await expectLater(
        resolved.recheck(),
        refused<LlamaUnsupportedException>(),
      );
    },
  );
}
