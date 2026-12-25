import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/core/image/local_diffusers_model.dart';
import 'package:test/test.dart';

void main() {
  const names = [
    'model_index.json',
    'scheduler/scheduler_config.json',
    'unet/diffusion_pytorch_model.safetensors',
    'vae/diffusion_pytorch_model.safetensors',
    'text_encoder/model.safetensors',
  ];
  final manifest = {for (final name in names) name: 'a' * 64};

  test('constructs without IO and retains the original source', () {
    final model = ImageGenerationModel.localDiffusersDirectory(
      '/missing/model',
    );
    expect(model.source.path, '/missing/model');
    expect(model.role, ImageModelRole.checkpoint);
    expect(model.components, isEmpty);
    expect(model.loras, isEmpty);
  });

  test('copies, normalizes and freezes the five per-file identities', () {
    final supplied = {for (final name in names) name: 'A' * 64};
    final model =
        ImageGenerationModel.localDiffusersDirectory(
              '/missing/model',
              sha256: supplied,
            )
            as LocalDiffusersModel;
    supplied.clear();
    expect(model.sha256, manifest);
    expect(() => model.sha256!.clear(), throwsUnsupportedError);
  });

  test('accepts exactly six canonical SDXL digests', () {
    const encoder = 'text_encoder_2/model.safetensors';
    final supplied = {...manifest, encoder: 'B' * 64};
    final model = LocalDiffusersModel('/missing/model', sha256: supplied);
    expect(model.sha256, {...manifest, encoder: 'b' * 64});
    supplied.remove('text_encoder/model.safetensors');
    expect(
      () => LocalDiffusersModel('/missing/model', sha256: supplied),
      throwsA(isA<LlamaArgumentException>()),
    );
  });

  test('accepts exact fp16 and mixed-variant identities', () {
    for (final sdxl in [false, true]) {
      for (final mixed in [false, true]) {
        final supplied = {
          for (final (i, name) in names.indexed)
            (i < 2 || (mixed && i > 2)
                    ? name
                    : name.replaceFirst('.safetensors', '.fp16.safetensors')):
                'B' * 64,
          if (sdxl) 'text_encoder_2/model.fp16.safetensors': 'B' * 64,
        };
        expect(
          LocalDiffusersModel('/missing/model', sha256: supplied).sha256,
          supplied.map((key, value) => MapEntry(key, value.toLowerCase())),
        );
      }
    }
  });

  test('rejects both variants of one component and unknown variants', () {
    for (final key in [
      'text_encoder/model.fp16.safetensors',
      'text_encoder/model.bf16.safetensors',
      'text_encoder_2/model.fp16.safetensors.index.json',
    ]) {
      expect(
        () => LocalDiffusersModel(
          '/missing/model',
          sha256: {...manifest, key: 'a' * 64},
        ),
        throwsA(isA<LlamaArgumentException>()),
      );
    }
  });

  test('rejects invalid local paths and identities without echoing input', () {
    final refusal = throwsA(
      isA<LlamaArgumentException>().having(
        (error) => error.toString(),
        'redacted exception',
        isNot(contains('sensitive')),
      ),
    );
    for (final path in [
      '',
      '   ',
      'https://example.org/sensitive',
      'hf://sensitive',
      '/sensitive\u0000',
    ]) {
      expect(() => ImageGenerationModel.localDiffusersDirectory(path), refusal);
    }
    for (final digest in ['sensitive', 'g' * 64, '${'a' * 64}\n']) {
      expect(
        () => ImageGenerationModel.localDiffusersDirectory(
          '/sensitive',
          sha256: {...manifest, names.first: digest},
        ),
        refusal,
      );
    }
    for (final key in [
      '../sensitive',
      'unet\\sensitive',
      'unet%2Fsensitive',
      'sensitive',
    ]) {
      expect(
        () => ImageGenerationModel.localDiffusersDirectory(
          '/sensitive',
          sha256: {...manifest}
            ..remove(names.first)
            ..[key] = 'a' * 64,
        ),
        refusal,
      );
    }
    expect(
      () => ImageGenerationModel.localDiffusersDirectory(
        '/sensitive',
        sha256: {...manifest}..remove('scheduler/scheduler_config.json'),
      ),
      refusal,
    );
  });
}
