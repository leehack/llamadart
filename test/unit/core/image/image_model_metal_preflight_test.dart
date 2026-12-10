import 'dart:convert';
import 'dart:typed_data';

import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/image/image_model_classifier.dart';
import 'package:llamadart/src/core/image/image_model_metal_preflight.dart';
import 'package:test/test.dart';

import '../../../support/image_model_headers.dart';

void main() {
  const tensor = ('model.diffusion_model.weight', <int>[1]);
  Future<void> validate(Uint8List bytes, {bool index = false}) =>
      validateImageModelMetalDtypes(
        (offset, length) async => Uint8List.sublistView(
          bytes,
          offset.clamp(0, bytes.length),
          (offset + length).clamp(0, bytes.length),
        ),
        name: 'the main file',
        isJsonIndex: index,
      );

  for (final dtype in ['F8_E4M3', 'F8_E5M2']) {
    test('refuses Safetensors $dtype before native loading', () async {
      await expectLater(
        validate(safetensorsHeader([tensor], dtype: dtype, dataBytes: 1)),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (e) => e.message,
            'reason',
            contains('FP8 image weights in the main file'),
          ),
        ),
      );
    });
  }
  for (final type in [43, 44]) {
    test(
      'refuses GGUF $type including language-model encoder tensors',
      () async {
        await expectLater(
          validate(
            ggufHeader(
              metadata: {'general.architecture': 'qwen3'},
              tensors: [tensor],
              tensorType: type,
            ),
          ),
          throwsA(isA<LlamaUnsupportedException>()),
        );
      },
    );
  }
  test(
    'does not infer FP8 from metadata, names or unsupported dtype strings',
    () async {
      for (final dtype in ['F16', 'F32', 'BF16', 'I8', 'unknown']) {
        await validate(
          safetensorsHeader(
            [
              ('FP8_tensor', [1]),
            ],
            dtype: dtype,
            metadata: {'format': 'FP8'},
          ),
        );
      }
      for (final type in [0, 1, 8, 30, 42, 45]) {
        await validate(ggufHeader(tensors: [tensor], tensorType: type));
      }
    },
  );
  test(
    'Torch and unknown containers retain native explicit-role loading',
    () async {
      for (final bytes in [
        Uint8List.fromList([0x50, 0x4b, 3, 4]),
        ImageModelHeaders.pickle,
        Uint8List.fromList(utf8.encode('unknown format')),
      ]) {
        await validate(bytes);
      }
    },
  );
  test(
    'bounds a claimed oversized Safetensors header before reading it',
    () async {
      final bytes =
          (ByteData(9)
                ..setUint32(
                  0,
                  maxImageModelSafetensorsHeaderBytes + 1,
                  Endian.little,
                )
                ..setUint8(8, 0x7b))
              .buffer
              .asUint8List();
      await expectLater(
        validate(bytes),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    },
  );
  test(
    'truncated GGUF and malformed Safetensors cannot bypass inspection',
    () async {
      await expectLater(
        validate(Uint8List.fromList(ascii.encode('GGUF'))),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      final missingDtype = safetensorsHeader([tensor]);
      final text = utf8
          .decode(missingDtype.sublist(8))
          .replaceAll('"F16"', 'null');
      final bytes = Uint8List.fromList([
        ...(ByteData(8)..setUint32(0, utf8.encode(text).length, Endian.little))
            .buffer
            .asUint8List(),
        ...utf8.encode(text),
      ]);
      await expectLater(
        validate(bytes),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    },
  );
  test(
    'GGUF magic takes precedence over a JSON suffix, as in the native loader',
    () async {
      await validate(ggufHeader(tensors: [tensor]), index: true);
      await expectLater(
        validate(ggufHeader(tensors: [tensor], tensorType: 43), index: true),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    },
  );
  test('does not forward uninspected JSON shard indexes to Metal', () async {
    await expectLater(
      validate(Uint8List(0), index: true),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });
  test('read errors cannot leak paths', () async {
    await expectLater(
      validateImageModelMetalDtypes(
        (_, _) async => throw Exception('/private/secret-model'),
        name: 'component 1',
        isJsonIndex: false,
      ),
      throwsA(
        isA<LlamaModelException>().having(
          (e) => e.toString(),
          'private path',
          isNot(contains('secret-model')),
        ),
      ),
    );
  });
  group('imageModelFp8ExtraBytes', () {
    Future<int> extra(Uint8List bytes, {bool estimateNonLookupAsF16 = true}) =>
        imageModelFp8ExtraBytes(
          (offset, length) async => Uint8List.sublistView(
            bytes,
            offset.clamp(0, bytes.length),
            (offset + length).clamp(0, bytes.length),
          ),
          estimateNonLookupAsF16: estimateNonLookupAsF16,
        );
    const tensors = [
      ('model.diffusion_model.a.weight', <int>[2, 3]),
      ('model.diffusion_model.b.weight', <int>[4]),
    ];
    const lookupTableSuffixes = [
      '.token_embedding.weight',
      '.shared.weight',
      '.embed_tokens.weight',
      '.relative_attention_bias.weight',
      '.pos_embed.weight',
      '.embed.weight',
      '.addition_t_embedding.weight',
      '.embed_image_indicator.weight',
    ];

    test('lists each lookup-table suffix once', () {
      expect(fp8LookupTableSuffixes, hasLength(8));
      expect(fp8LookupTableSuffixes, unorderedEquals(lookupTableSuffixes));
    });

    Future<void> expectFp8ExtraBytes(String name, int expected) async {
      final weights = [
        (name, [8, 4]),
      ];
      for (final dtype in ['F8_E4M3', 'F8_E5M2']) {
        expect(await extra(safetensorsHeader(weights, dtype: dtype)), expected);
      }
      for (final type in [43, 44]) {
        expect(
          await extra(ggufHeader(tensors: weights, tensorType: type)),
          expected,
        );
      }
      expect(await extra(safetensorsHeader(weights)), 0);
      expect(await extra(ggufHeader(tensors: weights, tensorType: 1)), 0);
    }

    for (final suffix in lookupTableSuffixes) {
      for (final name in [
        suffix.substring(1),
        'text_encoders.clip_l.transformer$suffix',
      ]) {
        test('reserves F32 for lookup table $name', () async {
          await expectFp8ExtraBytes(name, 96);
        });
      }
    }

    test('is one byte per FP8 element in linear weights', () async {
      for (final dtype in ['F8_E4M3', 'F8_E5M2']) {
        expect(await extra(safetensorsHeader(tensors, dtype: dtype)), 10);
      }
      for (final type in [43, 44]) {
        expect(await extra(ggufHeader(tensors: tensors, tensorType: type)), 10);
      }
    });

    test(
      'reserves F32 for lookup tables and expands other FP8 only on Metal',
      () async {
        const weights = [
          ('text_encoders.t5xxl.transformer.shared.weight', <int>[8, 4]),
          (
            'text_encoders.t5xxl.transformer.encoder.embed_tokens.weight',
            <int>[8, 4],
          ),
          ('model.diffusion_model.linear.weight', <int>[4, 4]),
        ];
        for (final header in [
          safetensorsHeader(weights, dtype: 'F8_E4M3'),
          ggufHeader(tensors: weights, tensorType: 44),
        ]) {
          expect(await extra(header), 144);
          expect(await extra(header, estimateNonLookupAsF16: false), 96);
        }
        expect(await extra(safetensorsHeader(weights)), 0);
      },
    );

    for (final (name, extraBytes) in const [
      ('encoder.embed_tokens.weight', 32),
      ('text_encoders.t5xxl.transformer.encoder.embed_tokens.weight', 32),
      ('shared.weight', 96),
      ('model.embed_tokens.weight', 96),
    ]) {
      test('accounts for FP8 encoder tensor $name', () async {
        final header = safetensorsHeader([
          (name, [8, 4]),
        ], dtype: 'F8_E4M3');
        expect(await extra(header), extraBytes);
      });
    }

    for (final name in const [
      'token_embd.weight',
      'text_encoders.llm.token_embd.weight',
      'text_encoders.t5xxl.transformer.token_embd.weight',
      'model.language_model.word_embeddings.weight',
      'text_encoders.llm.model.language_model.word_embeddings.weight',
      'blk.0.attn_rel_b.weight',
      'text_encoders.t5xxl.transformer.blk.0.attn_rel_b.weight',
      'v.position_embd.weight',
      'text_encoders.llm.visual.v.position_embd.weight',
    ]) {
      test('reserves F32 for renamed lookup table $name', () async {
        await expectFp8ExtraBytes(name, 96);
      });
    }

    for (final name in const [
      'my_token_embd.weight',
      'token_embd.bias',
      'model.language_model.word_embeddings.bias',
      'blk.0.attn_rel_b.bias',
      'v.position_embd.weight.scale',
      'encoder.embed_tokens.weight',
      'text_encoders.t5xxl.transformer.encoder.embed_tokens.weight',
    ]) {
      test('estimates F16 for non-lookup FP8 tensor $name', () async {
        await expectFp8ExtraBytes(name, 32);
      });
    }

    test('is 0 for other dtypes and unreadable headers', () async {
      expect(await extra(safetensorsHeader(tensors)), 0);
      expect(await extra(ggufHeader(tensors: tensors, tensorType: 1)), 0);
      expect(await extra(Uint8List.fromList([123, 125])), 0);
      expect(
        await imageModelFp8ExtraBytes(
          (_, _) async => throw Exception(),
          estimateNonLookupAsF16: true,
        ),
        0,
      );
    });
  });
}
