import 'dart:typed_data';

import 'package:test/test.dart';

import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/image/image_generation_model.dart';
import 'package:llamadart/src/core/image/image_model_classifier.dart';

import '../../../support/image_model_headers.dart';

ImageModelFileReader _reader(Uint8List bytes, {List<int>? fetched}) =>
    (offset, length) async {
      final start = offset.clamp(0, bytes.length);
      final end = (offset + length).clamp(0, bytes.length);
      fetched?.add(end - start);
      return Uint8List.sublistView(bytes, start, end);
    };

/// A sparse GGUF of two `uint64` arrays: 4194304 items (32 MiB of zeros),
/// then [secondCount] items whose data ends the header 64 MiB minus 6 bytes
/// in at 4194294 items.
ImageModelFileReader _twoArrays(int secondCount) {
  final first = ggufHeader(metadata: {'a': const GgufArray(10, 4194304)})
    ..buffer.asByteData().setUint32(16, 2, Endian.little);
  final second = Uint8List.sublistView(
    ggufHeader(metadata: {'b': GgufArray(10, secondCount)}),
    24,
  );
  final secondOffset = first.length + 4194304 * 8;
  return (offset, length) async {
    final bytes = Uint8List(length);
    for (final (start, segment) in [(0, first), (secondOffset, second)]) {
      for (var i = 0; i < segment.length; i++) {
        final at = start + i - offset;
        if (at >= 0 && at < length) {
          bytes[at] = segment[i];
        }
      }
    }
    return bytes;
  };
}

Future<ImageModelFileClassification> _classify(Uint8List bytes) async =>
    classifyImageModelFile(await readImageModelFileHeader(_reader(bytes)));

Future<ImageModelAssignment> _assign(List<Object> files) =>
    assignImageModelRoles([
      for (final file in files)
        switch (file) {
          Uint8List bytes => ImageModelFileInput(read: _reader(bytes)),
          (Uint8List bytes, ImageModelRole role) => ImageModelFileInput(
            read: _reader(bytes),
            role: role,
          ),
          _ => throw ArgumentError.value(file),
        },
    ]);

Matcher _modelError(Object messageMatcher) => throwsA(
  isA<LlamaModelException>().having(
    (error) => error.message,
    'message',
    messageMatcher,
  ),
);

const _diffusionPrefixes = [
  '',
  'model.diffusion_model.',
  'diffusion_model.',
  'transformer.',
  'unet.',
];

typedef _Diffusion =
    Uint8List Function({bool gguf, String prefix, String dtype, int? embedded});

final List<({String name, int width, int wrong, _Diffusion diffusion})>
_llmWidthFamilies = [
  for (final diffusers in [false, true])
    (
      name: 'FLUX.2 dev',
      width: 5120,
      wrong: diffusers ? 4096 : 2560,
      diffusion: ({gguf = true, prefix = '', dtype = 'F16', embedded}) =>
          ImageModelHeaders.flux2Diffusion(
            dev: true,
            diffusers: diffusers,
            contextWidth: 15360,
            gguf: gguf,
            prefix: prefix,
            dtype: dtype,
            embeddedEncoderWidth: embedded,
          ),
    ),
  for (final (width, wrong) in [(2048, 2560), (2560, 2048), (4096, 2560)])
    (
      name: 'SeFi-Image',
      width: width,
      wrong: wrong,
      diffusion: ({gguf = true, prefix = '', dtype = 'F16', embedded}) =>
          ImageModelHeaders.flux2Diffusion(
            sefi: true,
            contextWidth: 3 * width,
            gguf: gguf,
            prefix: prefix,
            dtype: dtype,
            embeddedEncoderWidth: embedded,
          ),
    ),
  for (final l2p in [false, true])
    (
      name: l2p ? 'Z-Image L2P' : 'Z-Image',
      width: 2560,
      wrong: l2p ? 2048 : 1024,
      diffusion: ({gguf = true, prefix = '', dtype = 'F16', embedded}) =>
          ImageModelHeaders.zImageDiffusionHeader(
            l2p: l2p,
            gguf: gguf,
            prefix: prefix,
            dtype: dtype,
            embeddedEncoderWidth: embedded,
          ),
    ),
  for (final layered in [false, true])
    (
      name: layered ? 'Qwen-Image Layered' : 'Qwen-Image',
      width: 3584,
      wrong: 2048,
      diffusion: ({gguf = true, prefix = '', dtype = 'F16', embedded}) =>
          ImageModelHeaders.qwenImageDiffusionHeader(
            layered: layered,
            gguf: gguf,
            prefix: prefix,
            dtype: dtype,
            embeddedEncoderWidth: embedded,
          ),
    ),
  (
    name: 'Qwen Image 2.1',
    width: 4096,
    wrong: 2560,
    diffusion: ({gguf = true, prefix = '', dtype = 'BF16', embedded}) =>
        ImageModelHeaders.qwenImage21DiffusionHeader(
          gguf: gguf,
          prefix: prefix,
          dtype: dtype,
          embeddedEncoderWidth: embedded,
        ),
  ),
  (
    name: 'ERNIE-Image',
    width: 3072,
    wrong: 2560,
    diffusion: ({gguf = true, prefix = '', dtype = 'F16', embedded}) =>
        ImageModelHeaders.ernieImageDiffusionHeader(
          gguf: gguf,
          prefix: prefix,
          dtype: dtype,
          embeddedEncoderWidth: embedded,
        ),
  ),
  (
    name: 'Nucleus-Image',
    width: 4096,
    wrong: 2560,
    diffusion: ({gguf = true, prefix = '', dtype = 'F16', embedded}) =>
        ImageModelHeaders.nucleusImageDiffusionHeader(
          gguf: gguf,
          prefix: prefix,
          dtype: dtype,
          embeddedEncoderWidth: embedded,
        ),
  ),
];

void main() {
  group('legacy component roles with adapter-like tensor names', () {
    final checkpoint = ImageModelHeaders.sd15Checkpoint();
    Uint8List visionTower(int patch, int hidden, int projection, {int? text}) =>
        safetensorsHeader([
          (
            'vision_model.embeddings.patch_embedding.weight',
            [hidden, 3, patch, patch],
          ),
          ('vision_model.encoder.layers.0.layer_norm1.weight', [hidden]),
          ('visual_projection.weight', [projection, hidden]),
          if (text != null)
            ('text_model.embeddings.token_embedding.weight', [49408, text]),
        ]);

    for (final (name, file, role) in [
      (
        'mixed ViT-L CLIP-L',
        visionTower(14, 1024, 768, text: 768),
        ImageModelRole.clipL,
      ),
      (
        'mixed ViT-L CLIP-G',
        visionTower(14, 1024, 768, text: 1280),
        ImageModelRole.clipG,
      ),
      (
        'mixed ViT-H CLIP-L',
        visionTower(14, 1280, 1024, text: 768),
        ImageModelRole.clipL,
      ),
      ('SigLIP', visionTower(16, 1152, 1152), ImageModelRole.llm),
    ]) {
      test(
        'keeps explicit and automatic roles from the base for $name',
        () async {
          final detected = await _classify(file);
          expect(detected.kind, ImageModelFileKind.visionEncoder);
          expect(detected.signals, 'vision encoder tensor names');
          expect((await _assign([checkpoint, (file, role)])).roles, {
            ImageModelRole.checkpoint: 0,
            role: 1,
          });
          await expectLater(
            _assign([checkpoint, file]),
            _modelError(
              'Component 1 is a vision encoder or projector, used only for image '
              'editing, which image generation does not support.',
            ),
          );
        },
      );
    }

    test(
      'keeps the first legacy error during automatic role discovery',
      () async {
        await expectLater(
          _assign([checkpoint, visionTower(14, 1024, 768), Uint8List(0)]),
          _modelError(
            startsWith('Component 1 is a vision encoder or projector'),
          ),
        );
      },
    );

    test(
      'preserves LoRA, ControlNet, and diffusion classification with adapter-like keys',
      () async {
        const shared = [
          ('image_proj.latents', [1, 1]),
          ('ip_adapter.1.to_k_ip.weight', [320, 768]),
        ];
        final lora = safetensorsHeader([
          ...shared,
          ('lora_unet_down.lora_down.weight', [4, 320]),
        ]);
        final control = safetensorsHeader([
          ...shared,
          ('control_model.input_hint_block.0.weight', [16, 3, 3, 3]),
        ]);
        final diffusion = safetensorsHeader([
          ...shared,
          ('input_blocks.0.0.weight', [320, 4, 3, 3]),
          ('out.2.weight', [4, 320, 3, 3]),
        ]);
        expect((await _classify(lora)).kind, ImageModelFileKind.lora);
        expect((await _assign([checkpoint, control])).roles, {
          ImageModelRole.checkpoint: 0,
          ImageModelRole.controlNet: 1,
        });
        expect((await _assign([diffusion])).roles, {
          ImageModelRole.diffusionModel: 0,
        });
      },
    );
  });

  group('SD 1.5 IP-Adapter Plus', () {
    final checkpoint = ImageModelHeaders.sd15Checkpoint();
    final vision = ImageModelHeaders.clipVision();
    final adapter = ImageModelHeaders.ipAdapterPlus();

    test('recognizes the Plus resampler in either component order', () async {
      for (final files in [
        [vision, checkpoint, adapter],
        [adapter, vision, checkpoint],
      ]) {
        final assignment = await _assign(files);
        expect(
          assignment.roles[ImageModelRole.ipAdapter],
          files.indexOf(adapter),
        );
        expect(assignment.ipAdapterPlus, isTrue);
        expect(assignment.ipAdapterRecipeVerified, isTrue);
      }
    });

    for (final latents in [
      [768, 16],
      [768, 16, 1],
      [1, 16, 768],
    ]) {
      test('refuses Plus GGUF with stored latent shape $latents', () async {
        await expectLater(
          _assign([
            checkpoint,
            vision,
            ImageModelHeaders.ipAdapterPlus(ggufLatents: latents),
          ]),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              equals(
                'IP-Adapter Plus (SD 1.5) does not support GGUF adapters. '
                'Use the safetensors file.',
              ),
            ),
          ),
        );
      });
    }

    for (final (description, layers, valid) in [
      ('exactly eight layers', [0, 1, 2, 3, 4, 5, 6, 7], true),
      ('nine layers', [0, 1, 2, 3, 4, 5, 6, 7, 8], false),
      ('a layer gap', [0, 2], false),
    ]) {
      test('validates the Plus layer sequence with $description', () async {
        final result = _assign([
          checkpoint,
          vision,
          ImageModelHeaders.ipAdapterPlus(layers: layers),
        ]);
        if (valid) {
          expect((await result).ipAdapterRecipeVerified, isTrue);
        } else {
          await expectLater(result, throwsA(isA<LlamaUnsupportedException>()));
        }
      });
    }

    for (final (tensor, shape) in <(String, List<int>?)>[
      ('proj_in.bias', [769]),
      ('proj_out.weight', [768, 769]),
      ('proj_out.bias', [769]),
      ('norm_out.weight', [769]),
      ('norm_out.bias', [769]),
      ('layers.1.0.to_q.weight', [768, 769]),
      ('layers.1.0.to_kv.weight', null),
      ('layers.1.0.to_kv.weight', [1537, 768]),
      ('layers.1.0.to_kv.weight', [1538, 768]),
      ('layers.1.0.to_kv.weight', [1536, 769]),
      ('layers.1.0.to_out.weight', [768, 769]),
      ('layers.0.1.1.weight', null),
      ('layers.1.1.1.weight', [3073, 768]),
      ('layers.1.1.3.weight', [768, 3073]),
      for (final norm in ['0.norm1', '0.norm2', '1.0'])
        for (final param in ['weight', 'bias'])
          ('layers.1.$norm.$param', [769]),
    ]) {
      test('refuses a malformed Plus $tensor with shape $shape', () async {
        await expectLater(
          _assign([
            checkpoint,
            vision,
            ImageModelHeaders.ipAdapterPlus(
              layers: [0, 1],
              shapes: {tensor: shape},
            ),
          ]),
          throwsA(isA<LlamaUnsupportedException>()),
        );
      });
    }

    test('refuses malformed and non-SD 1.5 Plus adapters', () async {
      for (final malformed in [
        ImageModelHeaders.ipAdapterPlus(dim: 769),
        ImageModelHeaders.ipAdapterPlus(width: 2048),
        ImageModelHeaders.ipAdapterPlus(hidden: 1024),
        ImageModelHeaders.ipAdapterPlus(layers: [1]),
        ImageModelHeaders.ipAdapterPlus(dtype: 'I32'),
      ]) {
        await expectLater(
          _assign([checkpoint, vision, malformed]),
          throwsA(isA<LlamaUnsupportedException>()),
        );
      }
    });
  });

  group('classic SD 1.5 IP-Adapter', () {
    final checkpoint = ImageModelHeaders.sd15Checkpoint();
    final vision = ImageModelHeaders.clipVision();
    final adapter = ImageModelHeaders.ipAdapter();

    test('recognizes a classic F16 GGUF adapter', () async {
      final assignment = await _assign([
        checkpoint,
        vision,
        ImageModelHeaders.ipAdapter(gguf: true),
      ]);
      expect(assignment.roles[ImageModelRole.ipAdapter], 2);
      expect(assignment.ipAdapterPlus, isFalse);
      expect(assignment.ipAdapterRecipeVerified, isTrue);
    });

    test('names FaceID and suggests the supported adapter variants', () async {
      await expectLater(
        _assign([
          checkpoint,
          vision,
          ImageModelHeaders.ipAdapter(
            variantTensor: 'image_proj.proj.0.weight',
          ),
        ]),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'message',
            equals(
              'IP-Adapter FaceID projections are unsupported. '
              'Use a classic or Plus SD 1.5 IP-Adapter.',
            ),
          ),
        ),
      );
    });

    test('assigns adapter and vision independently of file order', () async {
      final assignment = await _assign([vision, checkpoint, adapter]);
      expect(assignment.roles, {
        ImageModelRole.clipVision: 0,
        ImageModelRole.checkpoint: 1,
        ImageModelRole.ipAdapter: 2,
      });
      expect(assignment.ipAdapterRecipeVerified, isTrue);
      expect(assignment.ipAdapterPlus, isFalse);
      expect(
        (await _classify(ImageModelHeaders.mmproj)).kind,
        ImageModelFileKind.visionEncoder,
      );
    });

    test(
      'pairs an explicit adapter with an automatic vision encoder',
      () async {
        final assignment = await _assign([
          checkpoint,
          vision,
          (adapter, ImageModelRole.ipAdapter),
        ]);
        expect(assignment.roles[ImageModelRole.clipVision], 1);
        expect(assignment.ipAdapterRecipeVerified, isTrue);
      },
    );

    test('keeps an explicit older role for adapter-like weights', () async {
      final assignment = await _assign([
        checkpoint,
        (
          ImageModelHeaders.ipAdapter(variantTensor: 'image_proj.latents'),
          ImageModelRole.clipL,
        ),
      ]);
      expect(assignment.roles, {
        ImageModelRole.checkpoint: 0,
        ImageModelRole.clipL: 1,
      });
    });

    test(
      'reports the automatic pickle adapter error in either order',
      () async {
        final pickle = Uint8List.fromList([
          ...ImageModelHeaders.pickle,
          ...'X\x0a\x00\x00\x00image_projX\x0a\x00\x00\x00ip_adapter'.codeUnits,
        ]);
        final zip = Uint8List.fromList([
          ...'PK\x03\x04some-archive/data.pkl'.codeUnits,
          ...pickle,
        ]);
        for (final bytes in [pickle, zip]) {
          for (final (components, unreadable) in [
            ([vision, bytes], 2),
            ([bytes, vision], 1),
          ]) {
            await expectLater(
              _assign([checkpoint, ...components]),
              _modelError(
                startsWith(
                  'Cannot detect the role of component $unreadable: '
                  'it is not a GGUF or safetensors file.',
                ),
              ),
            );
          }
        }
        await expectLater(
          _assign([checkpoint, vision, ImageModelHeaders.pickle]),
          _modelError(
            startsWith('Component 1 is a vision encoder or projector'),
          ),
        );
      },
    );

    test('requires a checkpoint and both components', () async {
      await expectLater(
        _assign([adapter, vision]),
        _modelError(contains('diffusion weights')),
      );
      await expectLater(
        _assign([checkpoint, adapter]),
        _modelError(contains('clipVision')),
      );
      await expectLater(
        _assign([checkpoint, vision]),
        _modelError(contains('vision encoder or projector')),
      );
      await expectLater(
        _assign([checkpoint, (vision, ImageModelRole.clipVision)]),
        _modelError(contains('ipAdapter')),
      );
      await expectLater(
        _assign([checkpoint, (vision, ImageModelRole.ipAdapter), vision]),
        _modelError(contains('ipAdapter')),
      );
    });

    test('requires the full embedded VAE and refuses a tiny override', () async {
      for (final decoder in [
        <FixtureTensor>[],
        [
          ('first_stage_model.decoder.conv_in.weight', [512, 4, 3, 3]),
          ('first_stage_model.decoder.layers.0.weight', [64, 4, 3, 3]),
        ],
      ]) {
        final base = safetensorsHeader([
          ('model.diffusion_model.input_blocks.0.0.weight', [320, 4, 3, 3]),
          ('model.diffusion_model.out.2.weight', [4, 320, 3, 3]),
          (
            'model.diffusion_model.input_blocks.1.1.transformer_blocks.0.attn2.to_k.weight',
            [320, 768],
          ),
          ...decoder,
        ]);
        final assignment = await _assign([base, adapter, vision]);
        expect(assignment.ipAdapterRecipeVerified, isFalse);
      }
    });

    test('rejects unsupported headers and extra components', () async {
      for (final file in [
        ImageModelHeaders.ipAdapter(variantTensor: 'image_proj.latents'),
        ImageModelHeaders.ipAdapter(variantTensor: 'image_proj.proj.0.weight'),
        ImageModelHeaders.ipAdapter(width: 2048),
        ImageModelHeaders.ipAdapter(projection: 1280),
        ImageModelHeaders.ipAdapter(dtype: 'I32'),
      ]) {
        await expectLater(
          _assign([checkpoint, file, vision]),
          throwsA(isA<LlamaUnsupportedException>()),
        );
      }
      for (final file in [
        ImageModelHeaders.clipVision(projection: 768, hidden: 1024),
        ImageModelHeaders.clipVision(dtype: 'I32'),
      ]) {
        await expectLater(
          _assign([checkpoint, adapter, file]),
          throwsA(isA<LlamaUnsupportedException>()),
        );
      }
      expect(
        (await _assign([
          ImageModelHeaders.sdTurboCheckpoint,
          adapter,
          vision,
        ])).ipAdapterRecipeVerified,
        isFalse,
      );
      expect(
        (await _assign([
          checkpoint,
          adapter,
          vision,
          ImageModelHeaders.sd15ControlNet(),
        ])).ipAdapterRecipeVerified,
        isFalse,
      );
    });
  });

  group('Chroma component compatibility', () {
    final chroma = ImageModelHeaders.chromaDiffusion();
    final vae = ImageModelHeaders.fluxVae;
    final valid = ImageModelHeaders.t5Encoder(4096);

    for (final diffusionGguf in [true, false]) {
      for (final encoderGguf in [true, false]) {
        for (final role in [
          ImageModelRole.t5xxl,
          ImageModelRole.llm,
          ImageModelRole.clipL,
          ImageModelRole.clipG,
        ]) {
          test(
            'diffusion GGUF: $diffusionGguf, encoder GGUF: $encoderGguf, role: ${role.name}, with a decoder',
            () async {
              final diffusion = ImageModelHeaders.chromaDiffusion(
                gguf: diffusionGguf,
              );
              final roles = (await _assign([
                (
                  ImageModelHeaders.t5Encoder(
                    4096,
                    gguf: encoderGguf,
                    withDecoder: true,
                  ),
                  role,
                ),
                vae,
                diffusion,
              ])).roles;
              expect(roles, {
                role: 0,
                ImageModelRole.vae: 1,
                ImageModelRole.diffusionModel: 2,
              });
              await expectLater(
                _assign([
                  diffusion,
                  (
                    ImageModelHeaders.t5Encoder(
                      512,
                      gguf: encoderGguf,
                      withDecoder: true,
                    ),
                    role,
                  ),
                  vae,
                ]),
                _modelError(
                  contains(
                    'The ${role.name} text encoder (component 1) has width 512, '
                    'but this Chroma model requires width 4096.',
                  ),
                ),
              );
            },
          );
        }
      }
    }

    test(
      'multiple text sources leave native T5 tensor selection intact',
      () async {
        for (final prefix in ['', 'te3.']) {
          final assignment = await _assign([
            chroma,
            (valid, ImageModelRole.llm),
            (
              ImageModelHeaders.t5Encoder(512, gguf: false, prefix: prefix),
              ImageModelRole.t5xxl,
            ),
            vae,
          ]);
          expect(assignment.roles[ImageModelRole.t5xxl], 2);
        }
        final assignment = await _assign([
          chroma,
          valid,
          ImageModelHeaders.clipL,
          vae,
        ]);
        expect(assignment.roles[ImageModelRole.clipL], 2);
      },
    );

    test(
      'a standalone Chroma transformer leaves missing T5 to native load',
      () async {
        final assignment = await _assign([chroma, vae]);
        expect(assignment.roles, {
          ImageModelRole.diffusionModel: 0,
          ImageModelRole.vae: 1,
        });
      },
    );

    test(
      'opaque, empty, packed, unrecognized and ambiguous widths fall through',
      () async {
        for (final encoder in [
          Uint8List.fromList([1, 2, 3]),
          Uint8List.fromList(
            '{"weight_map":{"x":"part.safetensors"}}'.codeUnits,
          ),
          ggufHeader(),
          ggufHeader(
            metadata: {'general.architecture': 'qwen3'},
            tensors: [
              ('token_embd.weight', [2560, 32768]),
            ],
          ),
          (ggufHeader(
            metadata: {'general.architecture': 'qwen3'},
            tensors: [
              ('enc.blk.0.ffn_gate.weight', [512, 10240]),
            ],
          )..buffer.asByteData().setUint32(8, 2, Endian.little)),
          ImageModelHeaders.t5Encoder(512, gguf: false, dtype: 'I8'),
          ImageModelHeaders.t5Encoder(512, gguf: false, prefix: 'te3.'),
          ggufHeader(
            tensors: [
              ('enc.blk.0.ffn_gate.weight', [512, 10240]),
              ('encoder.blk.0.ffn_gate.weight', [4096, 10240]),
            ],
          ),
        ]) {
          final assignment = await _assign([
            chroma,
            (encoder, ImageModelRole.t5xxl),
            vae,
          ]);
          expect(assignment.roles[ImageModelRole.t5xxl], 1);
        }
        await _assign([
          ImageModelHeaders.chromaDiffusion(gguf: false, dtype: 'I8'),
          ImageModelHeaders.t5Encoder(512),
          vae,
        ]);
      },
    );

    test(
      'mixed fallback tensor layouts do not prove the loaded width',
      () async {
        final mixed = ggufHeader(
          tensors: [
            ('enc.blk.0.ffn_gate.weight', [512, 10240]),
            ('te3.enc.blk.0.ffn_gate.weight', [4096, 10240]),
            (
              'model.diffusion_model.double_blocks.0.img_attn.qkv.weight',
              [3072, 9216],
            ),
          ],
        );
        await _assign([chroma, (mixed, ImageModelRole.llm), vae]);
      },
    );

    test(
      'two aliases for the transformer projection do not prove its width',
      () async {
        final mixed = ImageModelHeaders.chromaDiffusion(
          embedded: [
            ('transformer.context_embedder.weight', [512, 3072]),
          ],
        );
        await _assign([mixed, ImageModelHeaders.t5Encoder(512), vae]);
      },
    );

    test('GGUF width can be read after the architecture probe', () async {
      final encoder = ggufHeader(
        metadata: {'general.architecture': 'qwen3'},
        tensors: [
          ('enc.blk.0.ffn_gate.weight', [512, 10240]),
        ],
      );
      await expectLater(
        _assign([chroma, (encoder, ImageModelRole.t5xxl), vae]),
        _modelError(
          contains('has width 512, but this Chroma model requires width 4096'),
        ),
      );
    });

    test('a single checkpoint can supply the embedded T5', () async {
      for (final prefix in ['text_encoders.t5xxl.transformer.', 'te3.']) {
        final checkpoint = ImageModelHeaders.chromaDiffusion(
          prefix: 'model.diffusion_model.',
          embedded: [
            ('${prefix}enc.blk.0.ffn_gate.weight', [512, 10240]),
          ],
        );
        await expectLater(
          _assign([(checkpoint, ImageModelRole.checkpoint), vae]),
          _modelError(
            contains('checkpoint text encoder (the main file) has width 512'),
          ),
        );
        await _assign([(checkpoint, ImageModelRole.checkpoint), vae, valid]);
      }
    });

    test('Chroma Radiance checks the T5 without a VAE', () async {
      final radiance = (
        ImageModelHeaders.chromaDiffusion(radiance: true),
        ImageModelRole.diffusionModel,
      );
      await _assign([radiance, valid]);
      await expectLater(
        _assign([radiance, ImageModelHeaders.t5Encoder(512)]),
        _modelError(contains('this Chroma Radiance model requires width 4096')),
      );
    });

    test('a name that only ends like T5 keeps a bare T5 unproven', () async {
      await _assign([
        chroma,
        (
          safetensorsHeader([
            (
              'encoder.block.0.layer.1.DenseReluDense.wi_0.weight',
              [10240, 512],
            ),
            ('extra.shared.weight', [32128, 512]),
          ]),
          ImageModelRole.clipL,
        ),
      ]);
    });

    test('FLUX.1 retains native handling of a narrow T5', () async {
      final flux = ggufHeader(
        tensors: [
          ('double_blocks.0.img_attn.qkv.weight', [3072, 9216]),
          ('txt_in.weight', [4096, 3072]),
          ('final_layer.linear.bias', [64]),
        ],
      );
      final assignment = await _assign([
        flux,
        ImageModelHeaders.t5Encoder(512),
        vae,
      ]);
      expect(assignment.roles[ImageModelRole.t5xxl], 1);
    });

    test('the FLUX.2 discriminator rules out Chroma', () async {
      await _assign([
        ImageModelHeaders.chromaDiffusion(flux2: true),
        ImageModelHeaders.t5Encoder(512),
      ]);
    });

    test('existing decoder checks refuse 4 and 32 latent channels', () async {
      for (final (decoder, channels) in [
        (ImageModelHeaders.sdxlVae, 4),
        (ImageModelHeaders.taesd, 4),
        (ImageModelHeaders.flux2Vae(), 32),
      ]) {
        await expectLater(
          _assign([chroma, valid, decoder]),
          _modelError(
            allOf(
              contains('decodes $channels-channel latents'),
              contains('produce 16-channel latents'),
            ),
          ),
        );
      }
    });
  });

  group('PixArt component compatibility', () {
    final pixArt = ImageModelHeaders.pixArtDiffusion();
    final vae = ImageModelHeaders.sdxlVae;
    final valid = ImageModelHeaders.t5Encoder(4096);
    final narrow = ImageModelHeaders.t5Encoder(512);

    for (final original in [false, true]) {
      for (final diffusionGguf in [true, false]) {
        for (final encoderGguf in [true, false]) {
          for (final role in [
            ImageModelRole.t5xxl,
            ImageModelRole.llm,
            ImageModelRole.clipL,
            ImageModelRole.clipG,
          ]) {
            test('original layout: $original, diffusion GGUF: $diffusionGguf, '
                'encoder GGUF: $encoderGguf, role: ${role.name}', () async {
              final diffusion = ImageModelHeaders.pixArtDiffusion(
                original: original,
                gguf: diffusionGguf,
              );
              final assignment = await _assign([
                diffusion,
                (ImageModelHeaders.t5Encoder(4096, gguf: encoderGguf), role),
                vae,
              ]);
              expect(assignment.roles, {
                ImageModelRole.diffusionModel: 0,
                role: 1,
                ImageModelRole.vae: 2,
              });
              await expectLater(
                _assign([
                  diffusion,
                  (ImageModelHeaders.t5Encoder(512, gguf: encoderGguf), role),
                  vae,
                ]),
                _modelError(
                  contains(
                    'The ${role.name} text encoder (component 1) has width '
                    '512, but this PixArt model requires width 4096.',
                  ),
                ),
              );
            });
          }
        }
      }
    }

    test('every diffusion tensor prefix is recognized', () async {
      for (final prefix in [
        'model.diffusion_model.',
        'diffusion_model.',
        'transformer.',
        'unet.',
      ]) {
        for (final original in [false, true]) {
          await expectLater(
            _assign([
              (
                ImageModelHeaders.pixArtDiffusion(
                  original: original,
                  prefix: prefix,
                ),
                ImageModelRole.diffusionModel,
              ),
              narrow,
              vae,
            ]),
            _modelError(contains('this PixArt model requires width 4096')),
          );
        }
      }
    });

    test(
      'multiple text sources leave native T5 tensor selection intact',
      () async {
        final assignment = await _assign([
          pixArt,
          (valid, ImageModelRole.llm),
          (narrow, ImageModelRole.t5xxl),
          vae,
        ]);
        expect(assignment.roles[ImageModelRole.t5xxl], 2);
      },
    );

    test('a missing T5 is left to native load', () async {
      final assignment = await _assign([pixArt, vae]);
      expect(assignment.roles, {
        ImageModelRole.diffusionModel: 0,
        ImageModelRole.vae: 1,
      });
    });

    test('opaque, packed and ambiguous widths fall through', () async {
      for (final encoder in [
        Uint8List.fromList([1, 2, 3]),
        ggufHeader(),
        ImageModelHeaders.t5Encoder(512, gguf: false, dtype: 'I8'),
        ggufHeader(
          tensors: [
            ('enc.blk.0.ffn_gate.weight', [512, 10240]),
            ('encoder.blk.0.ffn_gate.weight', [4096, 10240]),
          ],
        ),
      ]) {
        final assignment = await _assign([
          pixArt,
          (encoder, ImageModelRole.t5xxl),
          vae,
        ]);
        expect(assignment.roles[ImageModelRole.t5xxl], 1);
      }
      await _assign([
        ImageModelHeaders.pixArtDiffusion(gguf: false, dtype: 'I8'),
        narrow,
        vae,
      ]);
    });

    test(
      'two aliases for the transformer projection do not prove its width',
      () async {
        for (final name in [
          'transformer.caption_projection.linear_1.weight',
          'transformer.y_embedder.y_proj.fc1.weight',
        ]) {
          await _assign([
            ImageModelHeaders.pixArtDiffusion(
              embedded: [
                (name, [4096, 1152]),
              ],
            ),
            narrow,
            vae,
          ]);
        }
      },
    );

    test('the LTX-AV audio projection rules out PixArt', () async {
      for (final original in [false, true]) {
        await _assign([
          (
            ImageModelHeaders.pixArtDiffusion(
              original: original,
              ltxAudio: true,
            ),
            ImageModelRole.diffusionModel,
          ),
          narrow,
          vae,
        ]);
      }
    });

    test('LTX-AV without a PixArt patch embedding rules out PixArt', () async {
      await _assign([
        (
          ImageModelHeaders.pixArtDiffusion(patchEmbed: false),
          ImageModelRole.diffusionModel,
        ),
        narrow,
        vae,
      ]);
    });

    test('a single checkpoint can supply the embedded T5', () async {
      final checkpoint = ImageModelHeaders.pixArtDiffusion(
        prefix: 'model.diffusion_model.',
        embedded: [
          (
            'text_encoders.t5xxl.transformer.enc.blk.0.ffn_gate.weight',
            [512, 10240],
          ),
        ],
      );
      await expectLater(
        _assign([(checkpoint, ImageModelRole.checkpoint), vae]),
        _modelError(
          contains('checkpoint text encoder (the main file) has width 512'),
        ),
      );
      await _assign([(checkpoint, ImageModelRole.checkpoint), vae, valid]);
    });

    test('other diffusion families keep native T5 handling', () async {
      for (final diffusion in [
        ImageModelHeaders.wideTransformer,
        ImageModelHeaders.sd35Diffusion,
        ImageModelHeaders.fluxDiffusion,
        ImageModelHeaders.fluxKontextDiffusion,
        ImageModelHeaders.fluxFillDiffusion,
        ImageModelHeaders.zImageDiffusion,
        ImageModelHeaders.nucleusImageDiffusion,
        ImageModelHeaders.nucleusImageDiffusionSafetensors,
        ImageModelHeaders.qwenImage21Diffusion,
        ImageModelHeaders.flux2Diffusion(dev: true),
      ]) {
        final assignment = await _assign([
          diffusion,
          (narrow, ImageModelRole.t5xxl),
        ]);
        expect(assignment.roles.length, 2);
        expect(assignment.roles[ImageModelRole.t5xxl], 1);
      }
    });

    test('decoder width is left to native load', () async {
      for (final decoder in [
        ImageModelHeaders.sdxlVae,
        ImageModelHeaders.fluxVae,
        ImageModelHeaders.flux2Vae(),
      ]) {
        final assignment = await _assign([pixArt, valid, decoder]);
        expect(assignment.roles[ImageModelRole.vae], 2);
      }
    });
  });

  group('ERNIE-Image component compatibility', () {
    final originalVae = ImageModelHeaders.flux2Vae();
    final diffusersVae = safetensorsHeader([
      ('encoder.conv_in.weight', [128, 3, 3, 3]),
      ('decoder.conv_in.weight', [512, 32, 3, 3]),
      ('decoder.mid_block.resnets.0.conv1.weight', [512, 512, 3, 3]),
    ]);
    final taef2 = safetensorsHeader([
      ('decoder.layers.0.weight', [64, 32, 3, 3]),
    ]);
    final standard = ImageModelHeaders.ernieImageDiffusionHeader();
    final ministral = ImageModelHeaders.ministral3TextEncoder(3072);

    for (final gguf in [true, false]) {
      final format = gguf ? 'GGUF' : 'Safetensors';
      final diffusion = ImageModelHeaders.ernieImageDiffusionHeader(gguf: gguf);
      final encoder = ImageModelHeaders.ministral3TextEncoder(3072, gguf: gguf);

      test('$format recognizes the matching split recipe', () async {
        for (final vae in [originalVae, diffusersVae]) {
          final assignment = await _assign([encoder, vae, diffusion]);
          expect(assignment.roles, {
            ImageModelRole.llm: 0,
            ImageModelRole.vae: 1,
            ImageModelRole.diffusionModel: 2,
          });
          expect(assignment.flux2KleinReferenceEditingRecipeVerified, isFalse);
        }
      });

      for (final (decoder, role, channels) in [
        (ImageModelHeaders.fluxVae, 'vae', 16),
        (ImageModelHeaders.sdxlVae, 'vae', 4),
        (ImageModelHeaders.taesd, 'taesd', 4),
      ]) {
        test('$format refuses a $channels-channel $role', () async {
          await expectLater(
            _assign([diffusion, encoder, decoder]),
            _modelError(
              allOf(
                contains('The $role file'),
                contains('decodes $channels-channel latents'),
                contains('32-channel latents'),
              ),
            ),
          );
        });
      }

      test('$format leaves unproven latent sizes to the runtime', () async {
        for (final diffusion in [
          ImageModelHeaders.ernieImageDiffusionHeader(gguf: gguf, patchSize: 2),
          ImageModelHeaders.ernieImageDiffusionHeader(
            gguf: gguf,
            outChannels: 64,
          ),
        ]) {
          final assignment = await _assign([
            diffusion,
            encoder,
            ImageModelHeaders.fluxVae,
          ]);
          expect(assignment.roles[ImageModelRole.vae], 2);
        }
      });
    }

    test('checks the selected TAESD in place of the VAE', () async {
      final assignment = await _assign([
        standard,
        ministral,
        ImageModelHeaders.fluxVae,
        taef2,
      ]);
      expect(assignment.roles[ImageModelRole.taesd], 3);
      await expectLater(
        _assign([standard, ministral, originalVae, ImageModelHeaders.taesd]),
        _modelError(
          allOf(contains('The taesd file'), contains('32-channel latents')),
        ),
      );
    });

    test(
      'uses the native patch size default when the tensor is absent',
      () async {
        await expectLater(
          _assign([
            ImageModelHeaders.ernieImageDiffusionHeader(
              includeXEmbedder: false,
            ),
            ministral,
            ImageModelHeaders.fluxVae,
          ]),
          _modelError(contains('32-channel latents')),
        );
      },
    );
  });

  group('FLUX.2 component compatibility', () {
    final klein = ImageModelHeaders.flux2Diffusion();
    final vae = ImageModelHeaders.flux2Vae();
    final valid = ImageModelHeaders.flux2TextEncoder(2560);

    for (final gguf in [true, false]) {
      final format = gguf ? 'GGUF' : 'Safetensors';
      final diffusion = ImageModelHeaders.flux2Diffusion(gguf: gguf);

      test('$format refuses narrower and wider encoder tensors', () async {
        for (final width in [2048, 4096]) {
          await expectLater(
            _assign([
              diffusion,
              ImageModelHeaders.flux2TextEncoder(width, gguf: gguf),
              vae,
            ]),
            _modelError(
              allOf(
                contains('FLUX.2 klein'),
                contains('component 1'),
                contains('$width'),
                contains('2560'),
              ),
            ),
          );
        }
      });

      test('$format accepts matching encoders with 26 or 36 layers', () async {
        for (final layers in [26, 36]) {
          final encoder = ImageModelHeaders.flux2TextEncoder(
            2560,
            gguf: gguf,
            layers: layers,
          );
          final result = await _assign([encoder, vae, diffusion]);
          expect(result.roles[ImageModelRole.llm], 0);
          expect(result.roles[ImageModelRole.diffusionModel], 2);
          expect(result.flux2KleinReferenceEditingRecipeVerified, isTrue);
        }
      });

      test('$format refuses VAE and TAESD latent mismatch', () async {
        for (final (decoder, channels) in [
          (ImageModelHeaders.fluxVae, 16),
          (ImageModelHeaders.sdxlVae, 4),
          (ImageModelHeaders.taesd, 4),
        ]) {
          await expectLater(
            _assign([diffusion, valid, decoder]),
            _modelError(
              allOf(
                contains('decodes $channels-channel latents'),
                contains('32-channel latents'),
              ),
            ),
          );
        }
        final result = await _assign([
          diffusion,
          valid,
          ImageModelHeaders.flux2Vae(smallDecoder: true),
        ]);
        expect(result.roles[ImageModelRole.vae], 2);
        expect(result.flux2KleinReferenceEditingRecipeVerified, isFalse);
      });
    }

    final taef2 = safetensorsHeader([
      ('decoder.layers.0.weight', [64, 32, 3, 3]),
    ]);
    test(
      'reference editing requires the three qualified component roles',
      () async {
        final decoderOnly = safetensorsHeader([
          ('decoder.conv_in.weight', [512, 32, 3, 3]),
        ]);
        for (final (name, files) in <(String, List<Uint8List>)>[
          ('decoder only', [klein, valid, decoderOnly]),
          ('tiny decoder', [klein, valid, taef2]),
          ('extra component', [klein, valid, vae, ImageModelHeaders.clipL]),
          (
            'FLUX.2 dev',
            [ImageModelHeaders.flux2Diffusion(dev: true), valid, vae],
          ),
          (
            'SD 1.5 IP-Adapter',
            [
              ImageModelHeaders.sd15Checkpoint(),
              ImageModelHeaders.ipAdapter(),
              ImageModelHeaders.clipVision(),
            ],
          ),
        ]) {
          expect(
            (await _assign(files)).flux2KleinReferenceEditingRecipeVerified,
            isFalse,
            reason: name,
          );
        }
      },
    );
    for (final dev in [false, true]) {
      final family = dev ? 'FLUX.2 dev' : 'FLUX.2 klein';
      final diffusion = ImageModelHeaders.flux2Diffusion(dev: dev);
      test('$family accepts a matched TAESD beside an unused VAE', () async {
        final assignment = await _assign([
          diffusion,
          valid,
          ImageModelHeaders.fluxVae,
          taef2,
        ]);
        expect(assignment.roles[ImageModelRole.vae], 2);
        expect(assignment.roles[ImageModelRole.taesd], 3);
        expect(assignment.decodesWithTinyAutoencoder, isTrue);
      });

      test('$family checks a selected TAESD or a standalone VAE', () async {
        await expectLater(
          _assign([diffusion, valid, vae, ImageModelHeaders.taesd]),
          _modelError(
            allOf(contains('taesd'), contains('decodes 4-channel latents')),
          ),
        );
        await expectLater(
          _assign([diffusion, valid, ImageModelHeaders.fluxVae]),
          _modelError(
            allOf(contains('vae'), contains('decodes 16-channel latents')),
          ),
        );
      });
    }

    test('other families still validate both explicit decoders', () async {
      await expectLater(
        _assign([
          ImageModelHeaders.sd15Checkpoint(),
          ImageModelHeaders.fluxVae,
          ImageModelHeaders.taesd,
        ]),
        _modelError(contains('decodes 16-channel latents')),
      );
    });

    test('derives the wider encoder width from the 9B transformer', () async {
      final diffusion = ImageModelHeaders.flux2Diffusion(contextWidth: 12288);
      final wider = ImageModelHeaders.flux2TextEncoder(4096);
      await expectLater(
        _assign([diffusion, valid, vae]),
        _modelError(allOf(contains('2560'), contains('4096'))),
      );
      final assignment = await _assign([diffusion, wider, vae]);
      expect(assignment.roles[ImageModelRole.llm], 1);
      expect(assignment.flux2KleinReferenceEditingRecipeVerified, isFalse);
    });

    test('allows encoders whose token table cannot be read', () async {
      for (final encoder in [
        Uint8List.fromList([0x50, 0x4b, 3, 4]),
        Uint8List.fromList(
          '{"weight_map":{"model.embed_tokens.weight":"missing.safetensors"}}'
              .codeUnits,
        ),
        ggufHeader(metadata: {'general.architecture': 'qwen3'}),
      ]) {
        final result = await _assign([
          klein,
          (encoder, ImageModelRole.llm),
          vae,
        ]);
        expect(result.roles[ImageModelRole.llm], 1);
        expect(result.flux2KleinReferenceEditingRecipeVerified, isFalse);
      }
    });

    test(
      'optional reference proof reuses text-to-image header reads',
      () async {
        final reads = <(int, int, int)>[];
        final weights = [klein, vae, ImageModelHeaders.pickle];
        final assignment = await assignImageModelRoles([
          for (final (index, bytes) in weights.indexed)
            ImageModelFileInput(
              role: index == 2 ? ImageModelRole.llm : null,
              read: (offset, length) {
                reads.add((index, offset, length));
                return _reader(bytes)(offset, length);
              },
            ),
        ]);
        expect(assignment.roles, {
          ImageModelRole.diffusionModel: 0,
          ImageModelRole.vae: 1,
          ImageModelRole.llm: 2,
        });
        expect(assignment.flux2KleinReferenceEditingRecipeVerified, isFalse);
        expect(reads, [(0, 0, 65536), (1, 0, 65536), (2, 0, 65536)]);
      },
    );

    test(
      'allows packed transformer headers with an unproven context width',
      () async {
        final packed = safetensorsHeader([
          ('double_blocks.0.img_attn.qkv.weight', [9216, 1536]),
          ('double_stream_modulation_img.lin.weight', [18432, 1536]),
          ('txt_in.weight', [3072, 3840]),
          ('final_layer.linear.weight', [128, 1536]),
        ], dtype: 'I8');
        expect(
          (await _assign([packed, valid, vae])).roles[ImageModelRole.llm],
          1,
        );
      },
    );

    test(
      'allows a transformer context width that is not divisible by three',
      () async {
        final diffusion = ImageModelHeaders.flux2Diffusion(contextWidth: 7681);
        final encoder = ImageModelHeaders.flux2TextEncoder(2048);
        expect(
          (await _assign([diffusion, encoder, vae])).roles[ImageModelRole.llm],
          1,
        );
      },
    );

    test(
      'allows a truncated GGUF encoder after its role was detected',
      () async {
        final truncated = Uint8List.sublistView(valid, 0, valid.length - 1);
        await expectLater(
          readImageModelFileHeader(
            _reader(truncated),
            stopAtLanguageModelArchitecture: false,
          ),
          throwsFormatException,
        );
        final assignment = await _assign([klein, truncated, vae]);
        expect(assignment.roles[ImageModelRole.llm], 1);
      },
    );

    test('checks the nested language_model embedding name', () async {
      final encoder = safetensorsHeader([
        ('model.language_model.embed_tokens.weight', [151936, 2048]),
        ('model.layers.0.self_attn.q_proj.weight', [4096, 2048]),
      ]);
      await expectLater(
        _assign([klein, encoder, vae]),
        _modelError(allOf(contains('2048'), contains('2560'))),
      );
    });

    test('ignores an unprefixed embedding tensor in a checkpoint', () async {
      final checkpoint = safetensorsHeader([
        (
          'model.diffusion_model.double_stream_modulation_img.lin.weight',
          [18432, 3072],
        ),
        ('model.diffusion_model.txt_in.weight', [3072, 7680]),
        ('model.embed_tokens.weight', [151936, 2048]),
      ]);
      final assignment = await _assign([
        (checkpoint, ImageModelRole.checkpoint),
      ]);
      expect(assignment.roles, {ImageModelRole.checkpoint: 0});
    });

    test('recognizes the Diffusers projection aliases', () async {
      Uint8List transformer({bool dev = false}) => safetensorsHeader([
        ('transformer_blocks.0.attn.to_q.weight', [3072, 3072]),
        ('double_stream_modulation_img.lin.weight', [18432, 3072]),
        ('context_embedder.weight', [3072, 7680]),
        ('proj_out.weight', [128, 3072]),
        if (dev)
          ('single_transformer_blocks.47.attn.to_q.weight', [3072, 3072]),
      ]);
      final wrong = ImageModelHeaders.flux2TextEncoder(2048, gguf: false);
      await expectLater(
        _assign([transformer(), wrong, vae]),
        _modelError(allOf(contains('2048'), contains('2560'))),
      );
      await expectLater(
        _assign([transformer(dev: true), wrong, vae]),
        _modelError(
          allOf(contains('FLUX.2 dev'), contains('2048'), contains('2560')),
        ),
      );
    });

    test('checks embedded encoder or an explicit fallback role', () async {
      final wrong = ImageModelHeaders.flux2TextEncoder(2048, gguf: false);
      final checkpoint = ImageModelHeaders.flux2Diffusion(
        prefix: 'model.diffusion_model.',
        embeddedEncoderWidth: 2048,
      );
      await expectLater(
        _assign([checkpoint]),
        _modelError(
          allOf(contains('the main file'), contains('2048'), contains('2560')),
        ),
      );
      final matchingCheckpoint = ImageModelHeaders.flux2Diffusion(
        prefix: 'model.diffusion_model.',
        embeddedEncoderWidth: 2560,
      );
      expect((await _assign([matchingCheckpoint])).roles, {
        ImageModelRole.checkpoint: 0,
      });
      await expectLater(
        _assign([klein, (wrong, ImageModelRole.clipL), vae]),
        _modelError(
          allOf(contains('clipL'), contains('2048'), contains('2560')),
        ),
      );
    });

    test(
      'takes the first present encoder role even when its width is unknown',
      () async {
        final wrong = ImageModelHeaders.flux2TextEncoder(2048);
        final opaque = Uint8List.fromList([0x50, 0x4b, 3, 4]);
        final result = await _assign([
          (wrong, ImageModelRole.clipL),
          klein,
          (opaque, ImageModelRole.llm),
          vae,
        ]);
        expect(result.roles[ImageModelRole.llm], 2);
      },
    );

    const order = [
      ImageModelRole.llm,
      ImageModelRole.checkpoint,
      ImageModelRole.clipL,
      ImageModelRole.t5xxl,
      ImageModelRole.clipG,
    ];
    for (var index = 0; index < order.length - 1; index++) {
      final earlier = order[index];
      final later = order[index + 1];
      test('selects ${earlier.name} ahead of ${later.name}', () async {
        const checkpoint = ImageModelRole.checkpoint;
        final primary = earlier == checkpoint || later == checkpoint
            ? ImageModelHeaders.flux2Diffusion(
                prefix: 'model.diffusion_model.',
                embeddedEncoderWidth: earlier == checkpoint ? 2560 : 2048,
              )
            : klein;
        final assignment = await _assign([
          if (later != checkpoint)
            (ImageModelHeaders.flux2TextEncoder(2048), later),
          primary,
          if (earlier != checkpoint) (valid, earlier),
        ]);
        expect(assignment.roles.keys, containsAll([earlier, later]));
      });
    }
  });

  group('language-model encoder width', () {
    for (final family in _llmWidthFamilies) {
      final (:name, :width, :wrong, :diffusion) = family;
      for (final gguf in [true, false]) {
        final format = gguf ? 'GGUF' : 'safetensors';
        Uint8List encoder(int width, {String dtype = 'F16'}) =>
            ImageModelHeaders.flux2TextEncoder(width, gguf: gguf, dtype: dtype);
        Matcher mismatch(String where) => _modelError(
          allOf(
            contains('this $name model'),
            contains(where),
            contains('width $wrong'),
            contains('requires width $width'),
          ),
        );

        test('$name $width refuses $wrong in $format', () async {
          for (final prefix in _diffusionPrefixes) {
            await expectLater(
              _assign([
                (
                  diffusion(gguf: gguf, prefix: prefix),
                  ImageModelRole.diffusionModel,
                ),
                encoder(wrong),
              ]),
              mismatch('component 1'),
              reason: prefix,
            );
          }
          await expectLater(
            _assign([
              diffusion(
                gguf: gguf,
                prefix: 'model.diffusion_model.',
                embedded: wrong,
              ),
            ]),
            mismatch('the main file'),
          );
          for (final role in [
            ImageModelRole.clipL,
            ImageModelRole.t5xxl,
            ImageModelRole.clipG,
          ]) {
            await expectLater(
              _assign([diffusion(gguf: gguf), (encoder(wrong), role)]),
              mismatch('The ${role.name} text encoder'),
            );
          }
        });

        test('$name $width accepts its own width in $format', () async {
          final result = await _assign([diffusion(gguf: gguf), encoder(width)]);
          expect(result.roles[ImageModelRole.llm], 1);
          await _assign([
            diffusion(
              gguf: gguf,
              prefix: 'model.diffusion_model.',
              embedded: width,
            ),
          ]);
        });

        test('$name $width stops at an unreadable first role in $format', () {
          final opaque = Uint8List.fromList([0x50, 0x4b, 3, 4]);
          return _assign([
            diffusion(gguf: gguf),
            (opaque, ImageModelRole.llm),
            (encoder(wrong), ImageModelRole.clipL),
          ]);
        });
      }

      test('$name $width leaves a packed I8 transformer to the runtime', () {
        return _assign([
          diffusion(gguf: false, dtype: 'I8'),
          ImageModelHeaders.flux2TextEncoder(wrong, gguf: false),
        ]);
      });

      test('$name $width checks the stored width of I8 embeddings', () async {
        Uint8List encoder(int width) =>
            ImageModelHeaders.flux2TextEncoder(width, gguf: false, dtype: 'I8');
        await expectLater(
          _assign([diffusion(gguf: false), encoder(wrong)]),
          _modelError(contains('width $wrong, but this $name model')),
        );
        final result = await _assign([diffusion(gguf: false), encoder(width)]);
        expect(result.roles[ImageModelRole.llm], 1);
      });
    }

    final wrongWidth = ImageModelHeaders.flux2TextEncoder(1024);

    test('leaves families that share a signature to the runtime', () async {
      for (final (name, diffusion) in [
        ('LLaDA-Image', ImageModelHeaders.zImageDiffusionHeader(llada: true)),
        (
          'Ming-Image without pad tokens',
          ImageModelHeaders.zImageDiffusionHeader(xPadToken: false),
        ),
        (
          'Ming-Image with a connector',
          ImageModelHeaders.zImageDiffusionHeader(mingConnector: true),
        ),
        (
          'Qwen-Image 2.1',
          ImageModelHeaders.qwenImageDiffusionHeader(qwen21: true),
        ),
        ('Lens', ImageModelHeaders.qwenImageDiffusionHeader(lens: true)),
        (
          'Mage-Flow',
          ImageModelHeaders.qwenImageDiffusionHeader(imgInWidth: 128),
        ),
        (
          'no patch input',
          ImageModelHeaders.qwenImageDiffusionHeader(imgInWidth: null),
        ),
        (
          'other Qwen-Image text input',
          ImageModelHeaders.qwenImageDiffusionHeader(textWidth: 4096),
        ),
        (
          'Nucleus-Image without txt_norm',
          ImageModelHeaders.nucleusImageDiffusionHeader(includeTxtNorm: false),
        ),
        (
          'indivisible FLUX.2 context',
          ImageModelHeaders.flux2Diffusion(dev: true, contextWidth: 15361),
        ),
      ]) {
        await expectLater(
          _assign([(diffusion, ImageModelRole.diffusionModel), wrongWidth]),
          completes,
          reason: name,
        );
      }
    });

    test('two text projections leave the width unproven', () async {
      for (final second in [
        'context_embedder.weight',
        'transformer.txt_in.weight',
      ]) {
        await _assign([
          (
            safetensorsHeader([
              ('double_stream_modulation_img.lin.weight', [18432, 3072]),
              ('txt_in.weight', [3072, 7680]),
              (second, [3072, 15360]),
            ]),
            ImageModelRole.diffusionModel,
          ),
          wrongWidth,
        ]);
      }
    });

    test('Z-Image L2P needs no pad tokens', () async {
      await expectLater(
        _assign([
          ImageModelHeaders.zImageDiffusionHeader(l2p: true, xPadToken: false),
          wrongWidth,
        ]),
        _modelError(contains('this Z-Image L2P model')),
      );
    });

    test('reads the custom widths a transformer declares', () async {
      for (final diffusion in [
        ImageModelHeaders.zImageDiffusionHeader(capWidth: 5120),
        ImageModelHeaders.nucleusImageDiffusionHeader(textWidth: 5120),
      ]) {
        await expectLater(
          _assign([diffusion, ImageModelHeaders.flux2TextEncoder(4096)]),
          _modelError(contains('requires width 5120')),
        );
      }
    });

    test('a FLUX.2 dev mismatch precedes the decoder check', () async {
      await expectLater(
        _assign([
          ImageModelHeaders.flux2Diffusion(dev: true, contextWidth: 15360),
          wrongWidth,
          ImageModelHeaders.sdxlVae,
        ]),
        _modelError(contains('requires width 5120')),
      );
    });

    final zImage = ImageModelHeaders.zImageDiffusionHeader();
    Uint8List llm(List<FixtureTensor> tensors) => safetensorsHeader(tensors);

    test('checks the nested word_embeddings name', () async {
      await expectLater(
        _assign([
          zImage,
          (
            llm([
              ('model.language_model.word_embeddings.weight', [151936, 1024]),
            ]),
            ImageModelRole.llm,
          ),
        ]),
        _modelError(contains('width 1024')),
      );
    });

    test('checks the published int8 8B encoder', () async {
      final encoder = ImageModelHeaders.qwen3Vl8bInt8Llm;
      for (final diffusion in [
        ImageModelHeaders.flux2Diffusion(),
        ImageModelHeaders.zImageDiffusionHeader(),
      ]) {
        await expectLater(
          _assign([diffusion, encoder]),
          _modelError(contains('width 4096, but this')),
        );
      }
      final result = await _assign([
        ImageModelHeaders.flux2Diffusion(contextWidth: 12288),
        encoder,
      ]);
      expect(result.roles[ImageModelRole.llm], 1);
    });

    Uint8List twoTables(int text, int audio, {bool audioFirst = false}) {
      final tables = <FixtureTensor>[
        ('model.embed_tokens.weight', [151936, text]),
        ('model.audio_tower.embed_tokens.weight', [128, audio]),
      ];
      return llm(audioFirst ? tables.reversed.toList() : tables);
    }

    test('refuses embedding tables that all have another width', () async {
      for (final audioFirst in [false, true]) {
        await expectLater(
          _assign([
            zImage,
            (twoTables(1024, 768, audioFirst: audioFirst), ImageModelRole.llm),
          ]),
          _modelError(contains('width 768 and 1024')),
        );
      }
    });

    test('leaves embedding tables with one fitting width to load', () async {
      for (final (text, audio) in [(2560, 768), (768, 2560)]) {
        final result = await _assign([
          zImage,
          (twoTables(text, audio), ImageModelRole.llm),
        ]);
        expect(result.roles[ImageModelRole.llm], 1);
      }
    });

    test('an unrecognized embedding table alone proves no width', () async {
      await _assign([
        zImage,
        (
          llm([
            ('model.audio_tower.embed_tokens.weight', [128, 768]),
          ]),
          ImageModelRole.llm,
        ),
      ]);
    });

    test('a vision embedding table does not hide the width', () async {
      await expectLater(
        _assign([
          zImage,
          (
            llm([
              ('model.embed_tokens.weight', [151936, 1024]),
              ('model.visual.embed_tokens.weight', [128, 768]),
            ]),
            ImageModelRole.llm,
          ),
        ]),
        _modelError(contains('width 1024')),
      );
    });

    test(
      'ignores bare names the runtime files under another encoder',
      () async {
        for (final other in [
          'encoder.block.0.layer.0.SelfAttention.q.weight',
          'enc.blk.0.attn_q.weight',
          'encoder.blk.0.attn_q.weight',
          'text_model.encoder.layers.0.mlp.fc1.weight',
          'cond_stage_model.transformer.weight',
          'conditioner.embedders.0.weight',
          'text_encoders.clip_l.weight',
          'te.weight',
          'clip_l.weight',
        ]) {
          await expectLater(
            _assign([
              zImage,
              (
                llm([
                  ('token_embd.weight', [32128, 4096]),
                  (other, [4096, 4096]),
                ]),
                ImageModelRole.t5xxl,
              ),
            ]),
            completes,
            reason: other,
          );
        }
      },
    );
  });

  group('SDXL ControlNet Union headers', () {
    for (final gguf in [false, true]) {
      final format = gguf ? 'GGUF' : 'safetensors';
      test('$format requires the full SDXL Base layout', () async {
        final full = ImageModelHeaders.sdxlBase(gguf: gguf);
        expect((await _classify(full)).sdxlBaseCheckpoint, isTrue);
        final variants = {
          'alternate output': ImageModelHeaders.sdxlBase(
            gguf: gguf,
            originalOutput: false,
          ),
          'Inpaint': ImageModelHeaders.sdxlBase(gguf: gguf, inputChannels: 9),
          'Instruct-Pix2Pix': ImageModelHeaders.sdxlBase(
            gguf: gguf,
            inputChannels: 8,
          ),
          'Refiner': ImageModelHeaders.sdxlBase(
            gguf: gguf,
            adm: 2560,
            context: 1280,
            includeClipL: false,
          ),
          'SSD-1B': ImageModelHeaders.sdxlBase(gguf: gguf, middleBlock: false),
          'Vega': ImageModelHeaders.sdxlBase(gguf: gguf, outputBlock: false),
          'SD 1.x': ImageModelHeaders.sd15Checkpoint(),
          'SD 2.x': ImageModelHeaders.sd15Checkpoint(contextWidth: 1024),
        };
        for (final MapEntry(key: name, value: header) in variants.entries) {
          expect(
            (await _classify(header)).sdxlBaseCheckpoint,
            isFalse,
            reason: name,
          );
        }
      });

      test(
        '$format reads the Union type count in both tensor layouts',
        () async {
          for (final diffusers in [false, true]) {
            for (final prefix in ['', 'control_model.']) {
              for (final types in [6, 8]) {
                final result = await _classify(
                  ImageModelHeaders.sdxlUnion(
                    gguf: gguf,
                    diffusers: diffusers,
                    prefix: prefix,
                    types: types,
                  ),
                );
                expect(result.role, ImageModelRole.controlNet);
                expect(result.controlNetUnionTypeCount, types);
                expect(result.crossAttentionWidth, 2048);
                expect(result.controlHintChannels, 3);
              }
            }
          }
        },
      );

      test('$format rejects ordinary or incomplete Union headers', () async {
        for (final header in [
          ImageModelHeaders.sdxlUnion(gguf: gguf, union: false),
          ImageModelHeaders.sdxlUnion(gguf: gguf, fusionNorm: false),
          ImageModelHeaders.sdxlUnion(gguf: gguf, fusionProjection: false),
          ImageModelHeaders.sdxlUnion(gguf: gguf, taskRows: 8),
          ImageModelHeaders.sdxlUnion(gguf: gguf, controlWidth: 1537),
          ImageModelHeaders.sdxlUnion(gguf: gguf, controlWidth: 0),
          ImageModelHeaders.sdxlUnion(gguf: gguf, types: 9),
        ]) {
          expect((await _classify(header)).controlNetUnionTypeCount, isNull);
        }
      });
    }

    test(
      'converted GGUF requires the exact SDXL Base and both CLIP encoders',
      () async {
        expect(
          (await _classify(
            ImageModelHeaders.sdxlBase(gguf: true, convertedClip: true),
          )).sdxlBaseCheckpoint,
          isTrue,
        );
        final variants = {
          'refiner': ImageModelHeaders.sdxlBase(
            gguf: true,
            convertedClip: true,
            adm: 2560,
            context: 1280,
            includeClipL: false,
          ),
          'inpaint': ImageModelHeaders.sdxlBase(
            gguf: true,
            convertedClip: true,
            inputChannels: 9,
          ),
          'SSD-1B': ImageModelHeaders.sdxlBase(
            gguf: true,
            convertedClip: true,
            middleBlock: false,
          ),
          'Vega': ImageModelHeaders.sdxlBase(
            gguf: true,
            convertedClip: true,
            outputBlock: false,
          ),
          'CLIP-G alone': ImageModelHeaders.sdxlBase(
            gguf: true,
            convertedClip: true,
            includeClipL: false,
          ),
          'wrong CLIP-L width': ImageModelHeaders.sdxlBase(
            gguf: true,
            convertedClip: true,
            clipLWidth: 1280,
          ),
        };
        for (final MapEntry(key: label, value: header) in variants.entries) {
          expect(
            (await _classify(header)).sdxlBaseCheckpoint,
            isFalse,
            reason: label,
          );
        }
      },
    );

    test(
      'converted GGUF with CLIP-L alone cannot identify SDXL Base',
      () async {
        final result = await _classify(
          ImageModelHeaders.sdxlBase(
            gguf: true,
            convertedClip: true,
            includeClipG: false,
          ),
        );
        expect(result.role, ImageModelRole.checkpoint);
        expect(result.sdxlBaseCheckpoint, isFalse);
      },
    );

    test(
      'converted CLIP names do not qualify a Safetensors checkpoint',
      () async {
        final result = await _classify(
          ImageModelHeaders.sdxlBase(convertedClip: true),
        );
        expect(result.role, ImageModelRole.checkpoint);
        expect(result.sdxlBaseCheckpoint, isFalse);
      },
    );

    test('assignment requires exactly one compatible base and Union', () async {
      final base = ImageModelHeaders.sdxlBase();
      final union = ImageModelHeaders.sdxlUnion();
      final sd15 = ImageModelHeaders.sd15Checkpoint();
      final canny = ImageModelHeaders.sd15ControlNet();
      for (final (files, ordinary, count) in <(List<Object>, bool, int?)>[
        ([base, union], false, 6),
        (
          [ImageModelHeaders.sdxlBase(gguf: true, convertedClip: true), union],
          false,
          6,
        ),
        ([sd15, union], false, null),
        ([base, canny], false, null),
        ([base, union, (Uint8List(8), ImageModelRole.vae)], false, null),
        ([sd15, canny], true, null),
      ]) {
        final assignment = await _assign(files);
        expect(assignment.controlNetRecipeVerified, ordinary);
        expect(assignment.sdxlUnionControlNetTypeCount, count);
      }
    });
  });

  group('classifyImageModelFile', () {
    test('assigns each component its role from GGUF or safetensors '
        'headers', () async {
      final cases = <String, (Uint8List, ImageModelRole, int?)>{
        'SDXS checkpoint': (
          ImageModelHeaders.sdxsCheckpoint,
          ImageModelRole.checkpoint,
          4,
        ),
        'SD-Turbo checkpoint': (
          ImageModelHeaders.sdTurboCheckpoint,
          ImageModelRole.checkpoint,
          4,
        ),
        'SDXL checkpoint': (
          ImageModelHeaders.sdxlCheckpoint,
          ImageModelRole.checkpoint,
          4,
        ),
        'SD 3.5 diffusion': (
          ImageModelHeaders.sd35Diffusion,
          ImageModelRole.diffusionModel,
          16,
        ),
        'FLUX diffusion': (
          ImageModelHeaders.fluxDiffusion,
          ImageModelRole.diffusionModel,
          16,
        ),
        'Z-Image diffusion': (
          ImageModelHeaders.zImageDiffusion,
          ImageModelRole.diffusionModel,
          16,
        ),
        'Nucleus-Image diffusion': (
          ImageModelHeaders.nucleusImageDiffusion,
          ImageModelRole.diffusionModel,
          16,
        ),
        'Nucleus-Image safetensors diffusion': (
          ImageModelHeaders.nucleusImageDiffusionSafetensors,
          ImageModelRole.diffusionModel,
          16,
        ),
        'Qwen-Image 2.1 diffusion': (
          ImageModelHeaders.qwenImage21Diffusion,
          ImageModelRole.checkpoint,
          null,
        ),
        'Qwen-Image VAE': (
          ImageModelHeaders.qwenImageVae,
          ImageModelRole.vae,
          16,
        ),
        'Qwen-Image VAE GGUF': (
          ImageModelHeaders.qwenImageVaeGguf,
          ImageModelRole.vae,
          16,
        ),
        'Qwen-Image VAE folded GGUF': (
          ImageModelHeaders.qwenImageVaeFoldedGguf,
          ImageModelRole.vae,
          16,
        ),
        'Qwen-Image VAE Diffusers': (
          ImageModelHeaders.qwenImageVaeDiffusers,
          ImageModelRole.vae,
          16,
        ),
        'Wan 2.2 VAE': (ImageModelHeaders.wan22Vae, ImageModelRole.vae, 48),
        'Qwen-Image 2.1 VAE': (
          ImageModelHeaders.qwenImage21Vae,
          ImageModelRole.vae,
          64,
        ),
        'FLUX ae': (ImageModelHeaders.fluxVae, ImageModelRole.vae, 16),
        'FLUX ae GGUF': (ImageModelHeaders.fluxVaeGguf, ImageModelRole.vae, 16),
        'SDXL VAE': (ImageModelHeaders.sdxlVae, ImageModelRole.vae, 4),
        'TAESD': (ImageModelHeaders.taesd, ImageModelRole.taesd, 4),
        'TAEF1': (ImageModelHeaders.taef1, ImageModelRole.taesd, 16),
        'CLIP-L': (ImageModelHeaders.clipL, ImageModelRole.clipL, null),
        'CLIP-G': (ImageModelHeaders.clipG, ImageModelRole.clipG, null),
        'T5-XXL': (ImageModelHeaders.t5xxl, ImageModelRole.t5xxl, null),
        'Qwen3': (ImageModelHeaders.qwen3Llm, ImageModelRole.llm, null),
        'ControlNet': (
          ImageModelHeaders.controlNet,
          ImageModelRole.controlNet,
          null,
        ),
        'Diffusers ControlNet': (
          ImageModelHeaders.diffusersControlNet,
          ImageModelRole.controlNet,
          null,
        ),
      };
      for (final MapEntry(key: name, value: (bytes, role, channels))
          in cases.entries) {
        final classification = await _classify(bytes);
        expect(classification.kind, ImageModelFileKind.component, reason: name);
        expect(classification.role, role, reason: name);
        expect(classification.latentChannels, channels, reason: name);
      }
    });

    test('names what a non-component file is', () async {
      final cases = <String, (Uint8List, ImageModelFileKind)>{
        'LoRA': (ImageModelHeaders.lora, ImageModelFileKind.lora),
        'upscaler': (ImageModelHeaders.upscaler, ImageModelFileKind.upscaler),
        'mmproj': (ImageModelHeaders.mmproj, ImageModelFileKind.visionEncoder),
        'decoder-only TAESD': (
          ImageModelHeaders.decoderOnlyTaesd,
          ImageModelFileKind.decoderOnlyTaesd,
        ),
        'unknown': (ImageModelHeaders.unknown, ImageModelFileKind.unknown),
      };
      for (final MapEntry(key: name, value: (bytes, kind)) in cases.entries) {
        final classification = await _classify(bytes);
        expect(classification.kind, kind, reason: name);
        expect(classification.role, isNull, reason: name);
      }
    });

    test(
      'reads text-context width and hint channels for ControlNet admission',
      () async {
        final cases = <String, (Uint8List, int?, int?)>{
          'SD 1.x checkpoint': (ImageModelHeaders.sd15Checkpoint(), 768, null),
          'SD 2.x context checkpoint': (
            ImageModelHeaders.sd15Checkpoint(contextWidth: 1024),
            1024,
            null,
          ),
          'checkpoint without an attention key': (
            ImageModelHeaders.sdTurboCheckpoint,
            null,
            null,
          ),
          'original ControlNet': (ImageModelHeaders.sd15ControlNet(), 768, 3),
          'unprefixed ControlNet': (
            ImageModelHeaders.sd15ControlNet(prefix: ''),
            768,
            3,
          ),
          'GGUF ControlNet': (
            ImageModelHeaders.sd15ControlNet(gguf: true),
            768,
            3,
          ),
          'SD 2.x ControlNet': (
            ImageModelHeaders.sd15ControlNet(contextWidth: 1024),
            1024,
            3,
          ),
          'four-channel hint': (
            ImageModelHeaders.sd15ControlNet(hintChannels: 4),
            768,
            4,
          ),
          'ControlNet missing zero convolutions': (
            ImageModelHeaders.controlNet,
            null,
            null,
          ),
          'Diffusers ControlNet': (
            ImageModelHeaders.diffusersControlNet,
            null,
            null,
          ),
        };
        for (final MapEntry(key: name, value: (bytes, width, hint))
            in cases.entries) {
          final classification = await _classify(bytes);
          expect(classification.crossAttentionWidth, width, reason: name);
          expect(classification.controlHintChannels, hint, reason: name);
        }
      },
    );

    test('a checkpoint reports an embedded tiny autoencoder', () async {
      expect(
        (await _classify(
          ImageModelHeaders.sdxsCheckpoint,
        )).embedsTinyAutoencoder,
        isTrue,
      );
      expect(
        (await _classify(
          ImageModelHeaders.sdTurboCheckpoint,
        )).embedsTinyAutoencoder,
        isFalse,
      );
    });
  });

  group('readImageModelFileHeader', () {
    test('stops a language-model GGUF at general.architecture', () async {
      final fetched = <int>[];

      final header = await readImageModelFileHeader(
        _reader(ImageModelHeaders.qwen3Llm, fetched: fetched),
      );

      expect(header.stoppedAtArchitecture, isTrue);
      expect(header.architecture, 'qwen3');
      expect(header.tensors, isEmpty);
      expect(
        fetched.fold<int>(0, (sum, bytes) => sum + bytes),
        lessThan(ImageModelHeaders.qwen3Llm.length),
      );
    });

    test('reads every tensor of other GGUFs and of safetensors', () async {
      final gguf = await readImageModelFileHeader(
        _reader(ImageModelHeaders.fluxDiffusion),
      );
      expect(gguf.isGguf, isTrue);
      expect(gguf.tensors.map((t) => t.name), [
        'double_blocks.0.img_attn.qkv.weight',
        'img_in.weight',
        'final_layer.linear.bias',
      ]);
      expect(gguf.tensors[1].shape, [64, 3072]);

      final safetensors = await readImageModelFileHeader(
        _reader(
          safetensorsHeader(
            [
              ('decoder.conv_in.weight', [512, 16, 3, 3]),
            ],
            metadata: {'format': 'pt'},
            dataBytes: 32,
          ),
        ),
      );
      expect(safetensors.isGguf, isFalse);
      expect(safetensors.metadata, {'format': 'pt'});
      expect(safetensors.tensors.single.shape, [512, 16, 3, 3]);
    });

    test('rejects files that are neither GGUF nor safetensors, and truncated '
        'headers', () async {
      for (final bytes in [
        ImageModelHeaders.pickle,
        Uint8List(3),
        Uint8List.sublistView(ImageModelHeaders.fluxDiffusion, 0, 40),
        Uint8List.sublistView(ImageModelHeaders.fluxVae, 0, 20),
      ]) {
        await expectLater(
          readImageModelFileHeader(_reader(bytes)),
          throwsFormatException,
        );
      }
    });

    test('rejects a Safetensors shape containing a string dimension', () async {
      final json =
          '{"weight":{"dtype":"F16","shape":[1,"4"],"data_offsets":[0,8]}}';
      final bytes = Uint8List(8 + json.length);
      ByteData.sublistView(bytes).setUint32(0, json.length, Endian.little);
      bytes.setRange(8, bytes.length, json.codeUnits);

      await expectLater(
        readImageModelFileHeader(_reader(bytes)),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Malformed safetensors header.',
          ),
        ),
      );
    });

    test('rejects a GGUF tensor whose rank exceeds eight', () async {
      final bytes = ggufHeader(tensors: [('weight', List.filled(9, 1))]);

      await expectLater(
        readImageModelFileHeader(_reader(bytes)),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Malformed GGUF tensor info.',
          ),
        ),
      );
    });
  });

  group('header bounds', () {
    Future<Object?> read(Uint8List bytes, {List<int>? fetched}) async {
      try {
        return await readImageModelFileHeader(_reader(bytes, fetched: fetched));
      } on FormatException catch (error) {
        return error;
      }
    }

    test('accepts the largest counts it allows', () async {
      final tensors = await read(
        ggufHeader(
          tensors: [
            for (var i = 0; i < 65536; i++) ('t$i', [1]),
          ],
        ),
      );
      expect((tensors as ImageModelFileHeader).tensors, hasLength(65536));

      final keys = await read(
        ggufHeader(metadata: {for (var i = 0; i < 65536; i++) 'k$i': i}),
      );
      expect((keys as ImageModelFileHeader).metadata, hasLength(65536));

      final array = await read(
        ggufHeader(metadata: {'a': const GgufArray(0, 4194304)}),
      );
      expect(array, isA<ImageModelFileHeader>());

      final string = await read(ggufHeader(metadata: {'s': 'x' * 1048576}));
      expect(
        ((string as ImageModelFileHeader).metadata['s'] as String).length,
        1048576,
      );

      expect(
        await readImageModelFileHeader(_twoArrays(4194294)),
        isA<ImageModelFileHeader>(),
      );

      final json = '{"__metadata__":{"pad":"';
      final padding = (16 << 20) - json.length - 3;
      final safetensors = await read(
        Uint8List.fromList([
          ...(ByteData(
            8,
          )..setUint32(0, 16 << 20, Endian.little)).buffer.asUint8List(),
          ...'$json${'x' * padding}"}}'.codeUnits,
        ]),
      );
      expect(safetensors, isA<ImageModelFileHeader>());
    });

    test('rejects a count, string or header beyond its bound without reading '
        'it', () async {
      const count = 'Implausible GGUF header count.';
      final cases = <String, (Uint8List, String)>{
        'tensors': (
          ggufHeader(
            tensors: [
              ('t', [1]),
            ],
          )..buffer.asByteData().setUint32(8, 65537, Endian.little),
          count,
        ),
        'keys': (
          ggufHeader(metadata: {'k': 1})
            ..buffer.asByteData().setUint32(16, 65537, Endian.little),
          count,
        ),
        'array items': (
          ggufHeader(metadata: {'a': const GgufArray(0, 4194305)}),
          count,
        ),
        'string bytes': (
          ggufHeader(metadata: {'s': 'x'})
            ..buffer.asByteData().setUint32(37, 1048577, Endian.little),
          'Implausible GGUF string length.',
        ),
        'safetensors header': (
          Uint8List.fromList([
            ...(ByteData(8)..setUint32(0, (16 << 20) + 1, Endian.little)).buffer
                .asUint8List(),
            ...'{}'.codeUnits,
          ]),
          'Not a GGUF or safetensors file.',
        ),
      };
      for (final MapEntry(key: name, value: (bytes, message))
          in cases.entries) {
        final fetched = <int>[];
        final stopwatch = Stopwatch()..start();

        expect(
          await read(bytes, fetched: fetched),
          isA<FormatException>().having((e) => e.message, 'message', message),
          reason: name,
        );
        expect(
          stopwatch.elapsed,
          lessThan(const Duration(seconds: 1)),
          reason: name,
        );
        expect(
          fetched.fold<int>(0, (sum, length) => sum + length),
          lessThanOrEqualTo(bytes.length),
          reason: name,
        );
      }
    });

    test('rejects a header that would pass 64 MiB', () async {
      await expectLater(
        readImageModelFileHeader(_twoArrays(4194295)),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Model file header is too large.',
          ),
        ),
      );
    });

    test('reads both halves of 64-bit values', () async {
      final header = await readImageModelFileHeader(
        _reader(ggufHeader(metadata: {'size': const GgufU64(0x100000005)})),
      );

      expect(header.metadata['size'], 0x100000005);
    });
  });

  group('readGgufMetadata', () {
    test('reads the key/value block without the tensor infos', () async {
      final header = ggufHeader(
        metadata: {'clip.audio.projector_type': 'qwen3a'},
        tensors: [
          ('a.weight', [4, 4]),
        ],
      );
      final metadataOnly = Uint8List.sublistView(
        header,
        0,
        header.length -
            ggufHeader(
              tensors: [
                ('a.weight', [4, 4]),
              ],
            ).length +
            24,
      );
      await expectLater(
        readImageModelFileHeader(_reader(metadataOnly)),
        throwsFormatException,
      );

      expect(await readGgufMetadata(_reader(metadataOnly), maxBytes: 1 << 20), {
        'clip.audio.projector_type': 'qwen3a',
      });
    });

    test('stops after the requested key', () async {
      final header = ggufHeader(
        metadata: {'clip.projector_type': 'qwen3a', 'later': 'value'},
      );
      final throughStopKey = Uint8List.sublistView(
        header,
        0,
        header.length - ggufHeader(metadata: {'later': 'value'}).length + 24,
      );

      expect(
        await readGgufMetadata(
          _reader(throughStopKey),
          maxBytes: 1 << 20,
          stopAt: 'clip.projector_type',
        ),
        {'clip.projector_type': 'qwen3a'},
      );
    });

    test('rejects metadata past maxBytes', () async {
      final bytes = ggufHeader(
        metadata: {
          'padding': const GgufArray(0, 2 << 20, itemBytes: 2 << 20),
          'clip.audio.projector_type': 'qwen3tts_spkenc',
        },
      );

      expect(
        (await readGgufMetadata(
          _reader(bytes),
          maxBytes: 64 << 20,
        ))['clip.audio.projector_type'],
        'qwen3tts_spkenc',
      );
      await expectLater(
        readGgufMetadata(_reader(bytes), maxBytes: 1 << 20),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Model file header is too large.',
          ),
        ),
      );
    });

    test('rejects a file that is not GGUF', () async {
      await expectLater(
        readGgufMetadata(
          _reader(
            safetensorsHeader([
              ('a', <int>[1]),
            ]),
          ),
          maxBytes: 1 << 20,
        ),
        throwsFormatException,
      );
    });
  });

  group('assignImageModelRoles', () {
    test(
      'tiling requires positive checkpoint and decoder header proof',
      () async {
        for (final (headers, expected) in [
          ([ImageModelHeaders.sdTurboCheckpoint], true),
          (
            [ImageModelHeaders.sdTurboCheckpoint, ImageModelHeaders.taesd],
            true,
          ),
          ([ImageModelHeaders.sdxsCheckpoint], false),
          ([(Uint8List(8), ImageModelRole.checkpoint)], false),
          (
            [
              ImageModelHeaders.sdTurboCheckpoint,
              (Uint8List(8), ImageModelRole.taesd),
            ],
            false,
          ),
          ([ImageModelHeaders.fluxDiffusion, ImageModelHeaders.fluxVae], false),
        ]) {
          expect((await _assign(headers)).vaeTilingDecoderVerified, expected);
        }
      },
    );

    test(
      'ControlNet admission requires SD 1.x checkpoint and ControlNet proof',
      () async {
        final checkpoint = ImageModelHeaders.sd15Checkpoint();
        final control = ImageModelHeaders.sd15ControlNet();
        for (final (name, headers, expected) in <(String, List<Object>, bool)>[
          ('SD 1.x pair', [checkpoint, control], true),
          ('order', [control, checkpoint], true),
          (
            'explicit agreeing role',
            [checkpoint, (control, ImageModelRole.controlNet)],
            true,
          ),
          (
            'GGUF ControlNet',
            [checkpoint, ImageModelHeaders.sd15ControlNet(gguf: true)],
            true,
          ),
          ('no ControlNet', [checkpoint], false),
          (
            'SD 2.x base',
            [ImageModelHeaders.sd15Checkpoint(contextWidth: 1024), control],
            false,
          ),
          (
            'SD 2.x ControlNet',
            [checkpoint, ImageModelHeaders.sd15ControlNet(contextWidth: 1024)],
            false,
          ),
          (
            'four-channel hint',
            [checkpoint, ImageModelHeaders.sd15ControlNet(hintChannels: 4)],
            false,
          ),
          (
            'Diffusers layout',
            [checkpoint, ImageModelHeaders.diffusersControlNet],
            false,
          ),
          (
            'explicit role without a header',
            [checkpoint, (Uint8List(8), ImageModelRole.controlNet)],
            false,
          ),
          (
            'explicit role over another layout',
            [checkpoint, (ImageModelHeaders.taesd, ImageModelRole.controlNet)],
            false,
          ),
          (
            'unknown checkpoint width',
            [ImageModelHeaders.sdTurboCheckpoint, control],
            false,
          ),
          (
            'tiny embedded decoder',
            [ImageModelHeaders.sdxsCheckpoint, control],
            false,
          ),
          (
            'extra component',
            [checkpoint, control, ImageModelHeaders.taesd],
            false,
          ),
          (
            'split diffusion model',
            [
              ImageModelHeaders.fluxDiffusion,
              ImageModelHeaders.fluxVae,
              control,
            ],
            false,
          ),
        ]) {
          final assignment = await _assign(headers);
          expect(assignment.controlNetRecipeVerified, expected, reason: name);
          if (expected) {
            expect(assignment.roles.keys, {
              ImageModelRole.checkpoint,
              ImageModelRole.controlNet,
            }, reason: name);
          }
        }
        await expectLater(
          _assign([checkpoint, control, control]),
          _modelError(contains('both controlNet files')),
        );
      },
    );

    test('FLUX.1 Kontext admission requires a FLUX guidance transformer with '
        'exactly the FLUX autoencoder, CLIP-L and T5-XXL', () async {
      final kontext = ImageModelHeaders.fluxKontextDiffusion;
      final ae = ImageModelHeaders.fluxVae;
      final clipL = ImageModelHeaders.clipL;
      final t5 = ImageModelHeaders.t5xxl;
      for (final (name, headers, expected) in <(String, List<Object>, bool)>[
        ('Kontext set', [kontext, ae, clipL, t5], true),
        ('order', [t5, clipL, ae, kontext], true),
        (
          'explicit agreeing role',
          [(kontext, ImageModelRole.diffusionModel), ae, clipL, t5],
          true,
        ),
        (
          'FLUX.1-schnell without a guidance embedder',
          [ImageModelHeaders.fluxDiffusion, ae, clipL, t5],
          false,
        ),
        (
          'FLUX.1-Fill patch input',
          [ImageModelHeaders.fluxFillDiffusion, ae, clipL, t5],
          false,
        ),
        (
          'explicit role without a header',
          [(Uint8List(8), ImageModelRole.diffusionModel), ae, clipL, t5],
          false,
        ),
        (
          'explicit role over another layout',
          [(t5, ImageModelRole.diffusionModel), ae, clipL],
          false,
        ),
        (
          'no FLUX double blocks',
          [
            ggufHeader(
              tensors: [
                ('transformer_blocks.0.attn.to_q.weight', [3072, 3072]),
                ('guidance_in.in_layer.weight', [256, 3072]),
                ('img_in.weight', [64, 3072]),
                ('final_layer.linear.bias', [64]),
              ],
            ),
            ae,
            clipL,
            t5,
          ],
          false,
        ),
        (
          'unknown transformer latent channels',
          [
            ggufHeader(
              tensors: [
                ('double_blocks.0.img_attn.qkv.weight', [3072, 9216]),
                ('guidance_in.in_layer.weight', [256, 3072]),
                ('img_in.weight', [64, 3072]),
                ('final_layer.linear.bias', [128]),
              ],
            ),
            ae,
            clipL,
            t5,
          ],
          false,
        ),
        ('no autoencoder', [kontext, clipL, t5], false),
        (
          'explicit VAE role without a header',
          [kontext, (Uint8List(8), ImageModelRole.vae), clipL, t5],
          false,
        ),
        (
          'CLIP-G in place of CLIP-L',
          [kontext, ae, ImageModelHeaders.clipG, t5],
          false,
        ),
        (
          'CLIP-G in place of T5-XXL',
          [kontext, ae, clipL, ImageModelHeaders.clipG],
          false,
        ),
        ('no CLIP-L', [kontext, ae, t5], false),
        ('no T5-XXL', [kontext, ae, clipL], false),
        (
          'tiny autoencoder in place of ae',
          [kontext, ImageModelHeaders.taef1, clipL, t5],
          false,
        ),
        (
          'extra component',
          [kontext, ae, clipL, t5, ImageModelHeaders.clipG],
          false,
        ),
        (
          'SD 3.5 transformer',
          [ImageModelHeaders.sd35Diffusion, ae, clipL, t5],
          false,
        ),
      ]) {
        expect(
          (await _assign(headers)).fluxKontextRecipeVerified,
          expected,
          reason: name,
        );
      }
    });

    test('assigns roles whatever the order of the files', () async {
      final assignment = await _assign([
        ImageModelHeaders.t5xxl,
        ImageModelHeaders.fluxVae,
        ImageModelHeaders.fluxDiffusion,
        ImageModelHeaders.clipL,
      ]);

      expect(assignment.roles, {
        ImageModelRole.t5xxl: 0,
        ImageModelRole.vae: 1,
        ImageModelRole.diffusionModel: 2,
        ImageModelRole.clipL: 3,
      });
      expect(assignment.decodesWithTinyAutoencoder, isFalse);
    });

    test('reports a tiny autoencoder from a taesd file or an embedded '
        'one', () async {
      expect(
        (await _assign([
          ImageModelHeaders.sdxsCheckpoint,
        ])).decodesWithTinyAutoencoder,
        isTrue,
      );
      expect(
        (await _assign([
          ImageModelHeaders.sdTurboCheckpoint,
        ])).decodesWithTinyAutoencoder,
        isFalse,
      );
      expect(
        (await _assign([
          ImageModelHeaders.taesd,
          ImageModelHeaders.sdTurboCheckpoint,
        ])).decodesWithTinyAutoencoder,
        isTrue,
      );
    });

    test('refuses non-component files, naming them by position', () async {
      final cases = <Uint8List, String>{
        ImageModelHeaders.lora: 'Component 1 is a LoRA adapter',
        ImageModelHeaders.upscaler: 'Component 1 is an upscaler',
        ImageModelHeaders.mmproj: 'Component 1 is a vision encoder',
        ImageModelHeaders.decoderOnlyTaesd:
            'Component 1 is a decoder-only tiny autoencoder',
        ImageModelHeaders.unknown:
            'Component 1 is not a known image-model file',
        ImageModelHeaders.pickle: 'Cannot detect the role of component 1',
      };
      for (final MapEntry(key: bytes, value: message) in cases.entries) {
        await expectLater(
          _assign([ImageModelHeaders.sdTurboCheckpoint, bytes]),
          _modelError(startsWith(message)),
          reason: message,
        );
      }
      await expectLater(
        _assign([ImageModelHeaders.unknown]),
        _modelError(
          allOf(
            startsWith('The main file is not a known image-model file'),
            contains('ImageModelComponent(source, role: ...)'),
          ),
        ),
      );
    });

    test('a read failure names the file by position only', () async {
      await expectLater(
        assignImageModelRoles([
          ImageModelFileInput(
            read: _reader(ImageModelHeaders.sdTurboCheckpoint),
          ),
          ImageModelFileInput(
            read: (offset, length) async =>
                throw StateError('cannot open /private/models/vae.gguf'),
          ),
        ]),
        _modelError('Cannot read the header of component 1.'),
      );
    });

    test('takes an explicit role for a file it cannot classify', () async {
      final assignment = await _assign([
        (ImageModelHeaders.pickle, ImageModelRole.checkpoint),
        ImageModelHeaders.taesd,
      ]);

      expect(assignment.roles, {
        ImageModelRole.checkpoint: 0,
        ImageModelRole.taesd: 1,
      });
    });

    test('an explicit role resolves files with the same layout', () async {
      await expectLater(
        _assign([
          ImageModelHeaders.sdTurboCheckpoint,
          ImageModelHeaders.taesd,
          ImageModelHeaders.taesd,
        ]),
        _modelError(
          'Component 1 and component 2 are both taesd files; pass one file '
          'per role.',
        ),
      );

      final assignment = await _assign([
        ImageModelHeaders.sdTurboCheckpoint,
        ImageModelHeaders.sdxlVae,
        (ImageModelHeaders.fluxVae, ImageModelRole.taesd),
      ]);
      expect(assignment.roles[ImageModelRole.taesd], 2);
    });

    test('needs exactly one source of diffusion weights', () async {
      await expectLater(
        _assign([ImageModelHeaders.clipL, ImageModelHeaders.fluxVae]),
        _modelError(contains('None of the image model files holds diffusion')),
      );
      await expectLater(
        _assign([
          ImageModelHeaders.sdTurboCheckpoint,
          ImageModelHeaders.fluxDiffusion,
        ]),
        _modelError(
          allOf(
            contains('both a checkpoint (the main file)'),
            contains('separate diffusion weights (component 1)'),
          ),
        ),
      );
    });

    test('refuses a decoder for other latent channels', () async {
      await expectLater(
        _assign([
          ImageModelHeaders.fluxDiffusion,
          ImageModelHeaders.taesd,
          ImageModelHeaders.clipL,
          ImageModelHeaders.t5xxl,
        ]),
        _modelError(
          'The taesd file (component 1) decodes 4-channel latents, but the '
          'diffusion weights (the main file) produce 16-channel latents. Use '
          'the decoder made for this model family.',
        ),
      );
      await expectLater(
        _assign([ImageModelHeaders.sdxlVae, ImageModelHeaders.sd35Diffusion]),
        _modelError(startsWith('The vae file (the main file) decodes 4')),
      );
      await expectLater(
        _assign([ImageModelHeaders.sdTurboCheckpoint, ImageModelHeaders.taef1]),
        _modelError(contains('16-channel latents')),
      );

      final inpainting = await _assign([
        ImageModelHeaders.inpaintingCheckpoint,
        ImageModelHeaders.sdxlVae,
      ]);
      expect(inpainting.roles[ImageModelRole.vae], 1);
      await expectLater(
        _assign([
          ImageModelHeaders.inpaintingCheckpoint,
          ImageModelHeaders.taef1,
        ]),
        _modelError(contains('produce 4-channel latents')),
      );

      final unknownChannels = await _assign([
        ImageModelHeaders.wideTransformer,
        ImageModelHeaders.taesd,
      ]);
      expect(unknownChannels.roles[ImageModelRole.taesd], 1);

      final matched = await _assign([
        ImageModelHeaders.zImageDiffusion,
        ImageModelHeaders.fluxVae,
        ImageModelHeaders.qwen3Llm,
      ]);
      expect(matched.roles.keys, [
        ImageModelRole.diffusionModel,
        ImageModelRole.vae,
        ImageModelRole.llm,
      ]);
    });

    test('Nucleus-Image loads with the Qwen-Image VAE in every published '
        'layout and refuses the Wan 2.2 one', () async {
      for (final vae in [
        ImageModelHeaders.qwenImageVae,
        ImageModelHeaders.qwenImageVaeGguf,
        ImageModelHeaders.qwenImageVaeFoldedGguf,
        ImageModelHeaders.qwenImageVaeDiffusers,
      ]) {
        for (final diffusion in [
          ImageModelHeaders.nucleusImageDiffusion,
          ImageModelHeaders.nucleusImageDiffusionSafetensors,
        ]) {
          final assignment = await _assign([
            diffusion,
            ImageModelHeaders.qwen3Llm,
            vae,
          ]);
          expect(assignment.roles, {
            ImageModelRole.diffusionModel: 0,
            ImageModelRole.llm: 1,
            ImageModelRole.vae: 2,
          });
          expect(assignment.fluxKontextRecipeVerified, isFalse);
          expect(assignment.vaeTilingDecoderVerified, isFalse);
          expect(assignment.controlNetRecipeVerified, isFalse);
          expect(assignment.decodesWithTinyAutoencoder, isFalse);
        }
      }
      await expectLater(
        _assign([
          ImageModelHeaders.nucleusImageDiffusion,
          ImageModelHeaders.qwen3Llm,
          ImageModelHeaders.wan22Vae,
        ]),
        _modelError(
          'The vae file (component 2) decodes 48-channel latents, but the '
          'diffusion weights (the main file) produce 16-channel latents. Use '
          'the decoder made for this model family.',
        ),
      );
      await expectLater(
        _assign([
          ImageModelHeaders.nucleusImageDiffusion,
          ImageModelHeaders.qwen3Llm,
          ImageModelHeaders.sdxlVae,
        ]),
        _modelError(contains('decodes 4-channel latents')),
      );
    });

    test('Qwen-Image 2.1 keeps loading with its 64-channel VAE', () async {
      final assignment = await _assign([
        ImageModelHeaders.qwenImage21Diffusion,
        ImageModelHeaders.qwen3Llm,
        ImageModelHeaders.qwenImage21Vae,
      ]);
      expect(assignment.roles.keys, [
        ImageModelRole.checkpoint,
        ImageModelRole.llm,
        ImageModelRole.vae,
      ]);
    });

    group('Qwen Image 2.1 pre-load validation', () {
      final gguf = ImageModelHeaders.qwenImage21DiffusionHeader(
        prefix: 'model.diffusion_model.',
      );
      final safetensors = ImageModelHeaders.qwenImage21DiffusionHeader(
        gguf: false,
      );
      for (final (layout, diffusion, role)
          in <(String, Object, ImageModelRole)>[
            ('automatic GGUF', gguf, ImageModelRole.checkpoint),
            (
              'automatic Safetensors',
              safetensors,
              ImageModelRole.diffusionModel,
            ),
            (
              'explicit GGUF',
              (gguf, ImageModelRole.diffusionModel),
              ImageModelRole.diffusionModel,
            ),
            (
              'explicit Safetensors',
              (safetensors, ImageModelRole.diffusionModel),
              ImageModelRole.diffusionModel,
            ),
          ]) {
        test('$layout accepts its 64-channel decoders', () async {
          final full = await _assign([
            diffusion,
            ImageModelHeaders.qwenImage21Vae,
          ]);
          final tiny = await _assign([diffusion, ImageModelHeaders.taeqi21]);
          expect(full.roles, {role: 0, ImageModelRole.vae: 1});
          expect(tiny.roles, {role: 0, ImageModelRole.taesd: 1});
        });

        for (final (channels, decoder) in [
          (16, ImageModelHeaders.qwenImageVae),
          (32, ImageModelHeaders.flux2Vae()),
          (4, ImageModelHeaders.taesd),
        ]) {
          test('$layout refuses a $channels-channel decoder', () async {
            await expectLater(
              _assign([diffusion, decoder]),
              _modelError(
                allOf(
                  contains('decodes $channels-channel latents'),
                  contains('produce 64-channel latents'),
                ),
              ),
            );
          });
        }
      }

      test(
        'checks only the active decoder when a TAESD replaces the VAE',
        () async {
          final assignment = await _assign([
            gguf,
            ImageModelHeaders.qwenImageVae,
            ImageModelHeaders.taeqi21,
          ]);
          expect(assignment.roles[ImageModelRole.vae], 1);
          expect(assignment.roles[ImageModelRole.taesd], 2);
          await expectLater(
            _assign([
              gguf,
              ImageModelHeaders.qwenImage21Vae,
              ImageModelHeaders.taesd,
            ]),
            _modelError(
              contains(
                'The taesd file (component 2) decodes 4-channel latents',
              ),
            ),
          );
        },
      );

      for (final width in [576, 3584]) {
        test('refuses a $width-wide encoder', () async {
          await expectLater(
            _assign([gguf, ImageModelHeaders.flux2TextEncoder(width)]),
            _modelError(
              contains(
                'has width $width, but this Qwen Image 2.1 model requires width 4096',
              ),
            ),
          );
        });
      }

      test('accepts BF16 and I8 Safetensors encoder embeddings', () async {
        for (final encoder in [
          ImageModelHeaders.flux2TextEncoder(4096, gguf: false, dtype: 'BF16'),
          ImageModelHeaders.qwen3Vl8bInt8Llm,
        ]) {
          final result = await _assign([gguf, encoder]);
          expect(result.roles[ImageModelRole.llm], 1);
        }
      });

      test(
        'leaves an I8 or contradictory latent projection to the runtime',
        () async {
          for (final diffusion in [
            ImageModelHeaders.qwenImage21DiffusionHeader(
              gguf: false,
              dtype: 'I8',
            ),
            ImageModelHeaders.qwenImage21DiffusionHeader(inChannels: 32),
            ImageModelHeaders.qwenImage21DiffusionHeader(outChannels: 32),
          ]) {
            final result = await _assign([
              diffusion,
              ImageModelHeaders.qwenImageVae,
            ]);
            expect(result.roles[ImageModelRole.vae], 1);
          }
        },
      );

      test('checks the decoder when only the input projection is I8', () async {
        final diffusion = safetensorsHeader(
          [
            ('img_in.weight', [4096, 32]),
            ('proj_out.weight', [64, 4096]),
            ('txt_in.text_norm.weight', [4096]),
          ],
          dtypes: {'img_in.weight': 'I8'},
        );
        await expectLater(
          _assign([
            (diffusion, ImageModelRole.diffusionModel),
            ImageModelHeaders.qwenImageVae,
          ]),
          _modelError(contains('decodes 16-channel latents')),
        );
      });

      for (final dtype in ['I8', 'U8', 'U32']) {
        test(
          'leaves a packed $dtype encoder projection to the runtime',
          () async {
            final diffusion = safetensorsHeader(
              [
                ('proj_out.weight', [64, 4096]),
                ('txt_in.text_norm.weight', [4096]),
                ('txt_in.in_layer.weight', [4096, 512]),
              ],
              dtypes: {'txt_in.in_layer.weight': dtype},
            );
            final assignment = await _assign([
              (diffusion, ImageModelRole.diffusionModel),
              ImageModelHeaders.flux2TextEncoder(4096),
            ]);
            expect(assignment.roles[ImageModelRole.llm], 1);
          },
        );
      }

      test('leaves multiple Qwen Image 2.1 prefixes to the runtime', () async {
        final diffusion = safetensorsHeader([
          ('txt_in.text_norm.weight', [4096]),
          ('proj_out.weight', [64, 4096]),
          ('model.diffusion_model.txt_in.text_norm.weight', [4096]),
        ]);
        final assignment = await _assign([
          (diffusion, ImageModelRole.diffusionModel),
          ImageModelHeaders.qwenImageVae,
        ]);
        expect(assignment.roles[ImageModelRole.vae], 1);
      });
    });

    test('checks the channels of a file whose explicit role its header '
        'agrees with', () async {
      await expectLater(
        _assign([
          ImageModelHeaders.fluxDiffusion,
          (ImageModelHeaders.taesd, ImageModelRole.taesd),
        ]),
        _modelError(contains('decodes 4-channel latents')),
      );
    });
  });
}
