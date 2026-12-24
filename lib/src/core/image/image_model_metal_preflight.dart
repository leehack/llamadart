import 'dart:convert';
import 'dart:typed_data';

import '../exceptions.dart';
import 'image_generation_model.dart';
import 'image_model_classifier.dart';

/// Refuses FP8 weights before an image runtime older than
/// stable-diffusion-native v0.3.0-1 constructs a Metal context. This is a
/// kernel safety check, not model-family qualification.
/// [name] identifies a file by position or role, never by its private path.
Future<void> validateImageModelMetalDtypes(
  ImageModelFileReader read, {
  required String name,
  required bool isJsonIndex,
}) async {
  final Uint8List prefix;
  try {
    prefix = await read(0, 9);
  } catch (_) {
    throw LlamaModelException('Cannot read the header of $name.');
  }
  final gguf =
      prefix.length >= 4 &&
      ascii.decode(prefix.sublist(0, 4), allowInvalid: true) == 'GGUF';
  // Native format precedence gives GGUF magic priority over a .json suffix.
  // Other ordinary JSON indexes can name FP8 shards this reader cannot inspect.
  // The qualified local-set API is CPU-only.
  if (isJsonIndex && !gguf) {
    throw _uninspectable(name);
  }
  final safetensors =
      prefix.length >= 9 &&
      ((ByteData.sublistView(prefix).getUint32(0, Endian.little) > 2 &&
              ByteData.sublistView(prefix).getUint32(4, Endian.little) == 0) ||
          const [0x7b, 0x20, 0x09, 0x0a, 0x0d].contains(prefix[8]));
  // The pinned Torch ZIP/legacy parser accepts typed float/integer storage,
  // but no FP8 storage. Preserve its existing explicit-role native loading.
  if (!gguf && !safetensors) return;

  final ImageModelFileHeader header;
  try {
    header = await readImageModelFileHeader(
      read,
      stopAtLanguageModelArchitecture: false,
    );
  } on FormatException {
    throw _uninspectable(name);
  } catch (_) {
    throw LlamaModelException('Cannot read the header of $name.');
  }
  for (final tensor in header.tensors) {
    // Up to stable-diffusion-native v0.3.0 (upstream 0518b343, ggml dc998771).
    if (_isFp8(tensor)) {
      throw LlamaUnsupportedException(
        'FP8 image weights in $name are not supported on Metal by this '
        'stable_diffusion runtime: context creation can abort the process '
        '(https://github.com/leehack/llamadart/issues/1446). '
        'stable-diffusion-native v0.3.0-1 or later loads them as F16. '
        'Use ComputeDevice.cpu or compatible non-FP8 weights.',
      );
    }
    if (!header.isGguf && tensor.dtype == null) {
      throw _uninspectable(name);
    }
  }
}

LlamaUnsupportedException _uninspectable(String name) =>
    LlamaUnsupportedException(
      'Cannot verify the tensor dtypes of $name for Metal. This '
      'stable_diffusion runtime can abort on FP8 weights, which '
      'stable-diffusion-native v0.3.0-1 or later loads as F16; use a bounded '
      'GGUF or Safetensors header, or select ComputeDevice.cpu '
      '(https://github.com/leehack/llamadart/issues/1446).',
    );

/// The bytes runtime FP8 conversion adds to the file size: three per lookup
/// element loaded as F32 on every backend and one per other FP8 element when
/// [estimateNonLookupAsF16] is true. Returns zero without a readable GGUF
/// or Safetensors header.
Future<int> imageModelFp8ExtraBytes(
  ImageModelFileReader read, {
  required bool estimateNonLookupAsF16,
}) async {
  final ImageModelFileHeader header;
  try {
    header = await readImageModelFileHeader(
      read,
      stopAtLanguageModelArchitecture: false,
    );
  } catch (_) {
    return 0;
  }
  var bytes = 0;
  for (final tensor in header.tensors.where(_isFp8)) {
    final name = _normalizeFp8LookupTableName(tensor.name);
    // T5 uses its shared table and ignores the encoder token-weight duplicate.
    final isLookupTable =
        !name.endsWith('.encoder.embed_tokens.weight') &&
        fp8LookupTableSuffixes.any(name.endsWith);
    if (isLookupTable || estimateNonLookupAsF16) {
      final elements = tensor.shape.fold(1, (count, size) => count * size);
      bytes += elements * (isLookupTable ? 3 : 1);
    }
  }
  return bytes;
}

/// Returns the bytes saved when a UNet checkpoint's F32 convolution weights
/// load as F16, including those in its embedded autoencoder. With
/// [diffusersRole], uses the names of that component in a validated Diffusers
/// directory. Returns zero for unreadable or unrecognized headers and if the
/// F32 tensors cannot fit in [fileBytes].
Future<int> imageModelF32ConvolutionSavedBytes(
  ImageModelFileReader read, {
  required int fileBytes,
  ImageModelRole? diffusersRole,
}) async {
  if (diffusersRole != null &&
      diffusersRole != ImageModelRole.diffusionModel &&
      diffusersRole != ImageModelRole.vae) {
    return 0;
  }
  final ImageModelFileHeader header;
  try {
    header = await readImageModelFileHeader(
      read,
      stopAtLanguageModelArchitecture: false,
    );
  } catch (_) {
    return 0;
  }
  if (diffusersRole != null
      ? header.isGguf
      : !header.tensors.any(
          (tensor) =>
              tensor.name.startsWith('model.diffusion_model.input_blocks.'),
        )) {
    return 0;
  }
  var f32Elements = 0;
  var savedBytes = 0;
  for (final tensor in header.tensors) {
    if (tensor.dtype != 'F32' && tensor.ggufType != 0) continue;
    var elements = 1;
    for (final size in tensor.shape) {
      if (size < 0 || (size > 0 && elements > fileBytes ~/ size)) return 0;
      elements *= size;
    }
    if (elements > fileBytes ~/ 4 - f32Elements) return 0;
    f32Elements += elements;
    if (tensor.shape.length == 4 &&
        tensor.shape[header.isGguf ? 3 : 0] > 1 &&
        tensor.name.endsWith('.weight') &&
        _f16ConvolutionName(tensor.name, diffusersRole)) {
      savedBytes += elements * 2;
    }
  }
  return savedBytes;
}

bool _f16ConvolutionName(String name, ImageModelRole? diffusersRole) =>
    switch (diffusersRole) {
      ImageModelRole.diffusionModel =>
        name == 'conv_in.weight' ||
            name == 'conv_out.weight' ||
            const [
              'down_blocks.',
              'mid_block.',
              'up_blocks.',
            ].any(name.startsWith),
      ImageModelRole.vae =>
        name == 'quant_conv.weight' ||
            name == 'post_quant_conv.weight' ||
            const ['encoder.', 'decoder.'].any(name.startsWith),
      null => _f16ConvolutionPrefixes.any(name.startsWith),
      _ => false,
    };

// Modules under these names create every four-dimensional parameter as F16
// (Conv2d and Conv3d in stable-diffusion.cpp's ggml_block.hpp). Other
// families can keep the stored type, so they are left at file size.
const _f16ConvolutionPrefixes = <String>[
  'model.diffusion_model.input_blocks.',
  'model.diffusion_model.middle_block.',
  'model.diffusion_model.output_blocks.',
  'model.diffusion_model.out.',
  'first_stage_model.',
];

String _normalizeFp8LookupTableName(String tensorName) {
  // Standalone encoders can store block names without a component prefix.
  var name = '.$tensorName';
  for (final (from, to) in _fp8LookupTableRenames) {
    final index = name.indexOf(from);
    if (index != -1) {
      name = name.replaceRange(index, index + from.length, to);
    }
  }
  return name;
}

// Native name_conversion.cpp renames these before choosing parameter dtypes.
const _fp8LookupTableRenames = <(String, String)>[
  ('.token_embd.', '.model.embed_tokens.'),
  ('.model.language_model.word_embeddings.', '.model.embed_tokens.'),
  ('.attn_rel_b.', '.layer.0.SelfAttention.relative_attention_bias.'),
  ('.v.position_embd.weight', '.pos_embed.weight'),
];

bool _isFp8(ImageModelTensor tensor) =>
    tensor.dtype == 'F8_E4M3' ||
    tensor.dtype == 'F8_E5M2' ||
    tensor.ggufType == 43 ||
    tensor.ggufType == 44;

/// Weight names used to estimate FP8 lookup-table promotion to F16 on Metal.
/// The native runtime identifies these tensors by their registered operators.
const List<String> fp8LookupTableSuffixes = [
  '.token_embedding.weight',
  '.shared.weight',
  '.embed_tokens.weight',
  '.relative_attention_bias.weight',
  '.pos_embed.weight',
  '.embed.weight',
  '.addition_t_embedding.weight',
  '.embed_image_indicator.weight',
];
