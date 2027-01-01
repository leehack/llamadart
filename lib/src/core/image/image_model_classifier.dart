import 'dart:convert';
import 'dart:typed_data';

import '../exceptions.dart';
import 'image_generation_model.dart';

/// Reads [length] bytes of a file from [offset]; returns fewer at its end.
typedef ImageModelFileReader =
    Future<Uint8List> Function(int offset, int length);

/// Shape and name of one tensor in a model file header.
class ImageModelTensor {
  /// Tensor name as stored in the file.
  final String name;

  /// Dimensions as stored: GGUF lists the innermost first, safetensors the
  /// outermost first.
  final List<int> shape;

  /// Safetensors dtype, when read from that container.
  final String? dtype;

  /// GGUF tensor type wire value, when read from that container.
  final int? ggufType;

  /// Creates a tensor description.
  const ImageModelTensor(this.name, this.shape, {this.dtype, this.ggufType});
}

/// The metadata and tensor list of a GGUF or safetensors file.
class ImageModelFileHeader {
  /// Whether the file is GGUF; otherwise it is safetensors.
  final bool isGguf;

  /// GGUF key-value metadata (array values are left out), or the
  /// safetensors `__metadata__` object.
  final Map<String, Object?> metadata;

  /// Every tensor, or none when [stoppedAtArchitecture].
  final List<ImageModelTensor> tensors;

  /// Whether reading stopped after `general.architecture` named a language
  /// model, without reading the rest of the header.
  final bool stoppedAtArchitecture;

  /// Creates a header.
  const ImageModelFileHeader({
    required this.isGguf,
    required this.metadata,
    required this.tensors,
    this.stoppedAtArchitecture = false,
  });

  /// GGUF `general.architecture`, if any.
  String? get architecture => metadata['general.architecture'] as String?;
}

/// GGUF architectures of llama.cpp language models, usable only as the `llm`
/// text encoder. Reading stops at `general.architecture` for these, before
/// their large tokenizer arrays.
const Set<String> imageModelLanguageModelArchitectures = <String>{
  'llama',
  'mistral',
  'mistral3',
  'qwen2',
  'qwen2vl',
  'qwen25vl',
  'qwen3',
  'qwen3moe',
  'qwen3vl',
  'gemma2',
  'gemma3',
  'glm4',
  'phi3',
  'minicpm',
  'llada',
  'llada-moe',
};

// Bounds on what a header may declare, so a crafted file fails fast instead
// of costing seconds and gigabytes. The largest real values, from 70 GGUF and
// safetensors files of image models and llama.cpp language models, are in
// parentheses; each bound leaves a wide margin above them.

/// GGUF tensors (1411, a Gemma 4 projector; the largest MoE models have
/// about 3000).
const int maxImageModelGgufTensors = 1 << 16;

/// GGUF metadata keys (56).
const int maxImageModelGgufKeys = 1 << 16;

/// Items in one GGUF array (514906, Gemma 4's tokenizer merges).
const int maxImageModelGgufArrayItems = 1 << 22;

/// Bytes in one GGUF string (16982, a chat template).
const int maxImageModelGgufStringBytes = 1 << 20;

/// Bytes of a whole GGUF header (15.8 MB, Gemma 4).
const int maxImageModelHeaderBytes = 64 << 20;

/// Bytes of a safetensors JSON header (0.39 MB, an SDXL checkpoint).
const int maxImageModelSafetensorsHeaderBytes = 16 << 20;
const Map<int, int> _ggufScalarBytes = <int, int>{
  0: 1,
  1: 1,
  2: 2,
  3: 2,
  4: 4,
  5: 4,
  6: 4,
  7: 1,
  10: 8,
  11: 8,
  12: 8,
};

/// Reads the header of a GGUF or safetensors file through [read], fetching
/// only the header bytes. Set [stopAtLanguageModelArchitecture] to false
/// when every tensor type is needed, including language-model encoders.
///
/// Throws [FormatException] when the file is neither, or its header is
/// truncated or implausible.
Future<ImageModelFileHeader> readImageModelFileHeader(
  ImageModelFileReader read, {
  bool stopAtLanguageModelArchitecture = true,
}) async {
  final reader = _HeaderReader(read);
  final magic = await reader.bytes(4);
  if (ascii.decode(magic, allowInvalid: true) == 'GGUF') {
    return _readGguf(reader, stopAtLanguageModelArchitecture);
  }
  reader.position = 0;
  final length = await reader.u64();
  if (length < 2 || length > maxImageModelSafetensorsHeaderBytes) {
    throw const FormatException('Not a GGUF or safetensors file.');
  }
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(await reader.bytes(length)));
  } on FormatException {
    throw const FormatException('Not a GGUF or safetensors file.');
  }
  if (json is! Map<String, Object?>) {
    throw const FormatException('Not a GGUF or safetensors file.');
  }
  final metadata = json['__metadata__'];
  final tensors = <ImageModelTensor>[];
  for (final MapEntry(key: name, value: info) in json.entries) {
    if (name == '__metadata__') {
      continue;
    }
    final shape = info is Map ? info['shape'] : null;
    if (shape is! List || shape.any((dim) => dim is! int)) {
      throw const FormatException('Malformed safetensors header.');
    }
    tensors.add(
      ImageModelTensor(
        name,
        shape.cast<int>(),
        dtype: info is Map && info['dtype'] is String
            ? info['dtype'] as String
            : null,
      ),
    );
  }
  return ImageModelFileHeader(
    isGguf: false,
    metadata: metadata is Map ? metadata.cast<String, Object?>() : const {},
    tensors: tensors,
  );
}

/// Reads the GGUF key/value metadata through [read], stopping after the key
/// [stopAt] or at the end of the block; tensor infos are not read. At most
/// [maxBytes] of the file are parsed.
///
/// Throws [FormatException] when the file is not GGUF, or its metadata is
/// truncated, implausible or longer than [maxBytes].
Future<Map<String, Object?>> readGgufMetadata(
  ImageModelFileReader read, {
  required int maxBytes,
  String? stopAt,
}) async {
  final reader = _HeaderReader(read, maxBytes: maxBytes);
  if (ascii.decode(await reader.bytes(4), allowInvalid: true) != 'GGUF') {
    throw const FormatException('Not a GGUF file.');
  }
  await reader.u32();
  await reader.u64();
  final metadata = <String, Object?>{};
  await _readGgufKeys(reader, metadata, (key, _) => key == stopAt);
  return metadata;
}

/// Reads key/value pairs into [metadata] until [stop] holds for one or the
/// block ends; returns whether [stop] ended it.
Future<bool> _readGgufKeys(
  _HeaderReader reader,
  Map<String, Object?> metadata,
  bool Function(String key, Object? value) stop,
) async {
  final keyCount = _checkedCount(await reader.u64(), maxImageModelGgufKeys);
  for (var i = 0; i < keyCount; i++) {
    final key = await reader.string();
    final value = await _ggufValue(reader, await reader.u32());
    if (value != null) {
      metadata[key] = value;
    }
    if (stop(key, value)) {
      return true;
    }
  }
  return false;
}

Future<ImageModelFileHeader> _readGguf(
  _HeaderReader reader,
  bool stopAtLanguageModelArchitecture,
) async {
  await reader.u32();
  final tensorCount = _checkedCount(
    await reader.u64(),
    maxImageModelGgufTensors,
  );
  final metadata = <String, Object?>{};
  if (await _readGgufKeys(
    reader,
    metadata,
    (key, value) =>
        stopAtLanguageModelArchitecture &&
        key == 'general.architecture' &&
        imageModelLanguageModelArchitectures.contains(value),
  )) {
    return ImageModelFileHeader(
      isGguf: true,
      metadata: metadata,
      tensors: const [],
      stoppedAtArchitecture: true,
    );
  }
  final tensors = <ImageModelTensor>[];
  for (var i = 0; i < tensorCount; i++) {
    final name = await reader.string();
    final dims = await reader.u32();
    if (dims > 8) {
      throw const FormatException('Malformed GGUF tensor info.');
    }
    final shape = <int>[for (var d = 0; d < dims; d++) await reader.u64()];
    final type = await reader.u32();
    await reader.u64();
    tensors.add(ImageModelTensor(name, shape, ggufType: type));
  }
  return ImageModelFileHeader(
    isGguf: true,
    metadata: metadata,
    tensors: tensors,
  );
}

int _checkedCount(int count, int max) {
  if (count < 0 || count > max) {
    throw const FormatException('Implausible GGUF header count.');
  }
  return count;
}

/// Reads one GGUF value of [type]; arrays are skipped and return `null`.
Future<Object?> _ggufValue(_HeaderReader reader, int type) async {
  if (type == 8) {
    return reader.string();
  }
  if (type == 9) {
    final itemType = await reader.u32();
    final count = _checkedCount(
      await reader.u64(),
      maxImageModelGgufArrayItems,
    );
    if (itemType == 8) {
      for (var i = 0; i < count; i++) {
        await reader.skip(_checkedStringLength(await reader.u64()));
      }
    } else {
      final size =
          _ggufScalarBytes[itemType] ??
          (throw const FormatException('Malformed GGUF array.'));
      await reader.skip(size * count);
    }
    return null;
  }
  final size =
      _ggufScalarBytes[type] ??
      (throw const FormatException('Malformed GGUF value.'));
  final data = ByteData.sublistView(await reader.bytes(size));
  return switch (type) {
    0 => data.getUint8(0),
    1 => data.getInt8(0),
    2 => data.getUint16(0, Endian.little),
    3 => data.getInt16(0, Endian.little),
    4 => data.getUint32(0, Endian.little),
    5 => data.getInt32(0, Endian.little),
    6 => data.getFloat32(0, Endian.little),
    7 => data.getUint8(0) != 0,
    10 => _uint64(data),
    11 => _uint64(data),
    _ => data.getFloat64(0, Endian.little),
  };
}

/// The little-endian 64-bit value at the start of [data], read as two
/// 32-bit halves because dart2js has no 64-bit accessors.
int _uint64(ByteData data) =>
    data.getUint32(4, Endian.little) * 0x100000000 +
    data.getUint32(0, Endian.little);

int _checkedStringLength(int length) {
  if (length < 0 || length > maxImageModelGgufStringBytes) {
    throw const FormatException('Implausible GGUF string length.');
  }
  return length;
}

/// Sequential reader that fetches in growing blocks.
class _HeaderReader {
  _HeaderReader(this._read, {this.maxBytes = maxImageModelHeaderBytes});

  final ImageModelFileReader _read;
  final int maxBytes;
  int _blockSize = 64 * 1024;
  Uint8List _buffer = Uint8List(0);
  int _bufferStart = 0;
  int position = 0;

  Future<Uint8List> bytes(int count) async {
    _checkBudget(count);
    final start = position - _bufferStart;
    if (start < 0 || start + count > _buffer.length) {
      final fetchLength = count > _blockSize ? count : _blockSize;
      _buffer = await _read(position, fetchLength);
      _bufferStart = position;
      if (_blockSize < (16 << 20)) {
        _blockSize *= 2;
      }
      if (_buffer.length < count) {
        throw const FormatException('Truncated model file header.');
      }
    }
    final offset = position - _bufferStart;
    position += count;
    return Uint8List.sublistView(_buffer, offset, offset + count);
  }

  Future<void> skip(int count) async {
    if (count < 0) {
      throw const FormatException('Malformed model file header.');
    }
    _checkBudget(count);
    position += count;
  }

  void _checkBudget(int count) {
    if (position + count > maxBytes) {
      throw const FormatException('Model file header is too large.');
    }
  }

  Future<int> u32() async =>
      ByteData.sublistView(await bytes(4)).getUint32(0, Endian.little);

  Future<int> u64() async => _uint64(ByteData.sublistView(await bytes(8)));

  Future<String> string() async => utf8.decode(
    await bytes(_checkedStringLength(await u64())),
    allowMalformed: true,
  );
}

/// What a file's header shows it is.
enum ImageModelFileKind {
  /// A file stable-diffusion.cpp loads in one of the [ImageModelRole]s.
  component,

  /// A LoRA adapter.
  lora,

  /// An image upscaler.
  upscaler,

  /// A vision encoder or multimodal projector, used only for image editing.
  visionEncoder,

  /// A decoder-only tiny autoencoder export, which the runtime rejects.
  decoderOnlyTaesd,

  /// No known image-model layout.
  unknown,
}

/// The outcome of classifying one file header.
class ImageModelFileClassification {
  /// What the file is.
  final ImageModelFileKind kind;

  /// Role the file loads in, when [kind] is
  /// [ImageModelFileKind.component].
  final ImageModelRole? role;

  /// Latent channels the file's diffusion weights produce or its decoder
  /// takes, when the header shows them.
  final int? latentChannels;

  /// The header signals the classification rests on, for error messages.
  final String signals;

  /// Whether a checkpoint's embedded decoder is a tiny autoencoder, as in
  /// SDXS.
  final bool embedsTinyAutoencoder;

  /// Width of the text context the first cross-attention block of a UNet
  /// checkpoint or original-layout ControlNet takes: 768 for SD 1.x, 1024
  /// for SD 2.x. `null` when the header does not show it.
  final int? crossAttentionWidth;

  /// Input channels of a recognized ControlNet hint block.
  final int? controlHintChannels;

  /// Whether the header identifies a complete SDXL Base layout.
  final bool sdxlBaseCheckpoint;

  /// Number of types in a recognized SDXL ControlNet Union header.
  final int? controlNetUnionTypeCount;

  /// Whether separate diffusion weights have the FLUX.1 [dev] and Kontext
  /// transformer layout: double blocks, a guidance embedder and 64-wide
  /// patch input (16 latent channels in 2x2 patches, no inpainting or
  /// control channels).
  final bool fluxGuidanceTransformer;

  /// Whether the Safetensors header has the encoder and standard FLUX.2 decoder.
  final bool flux2StandardVae;

  /// Creates a classification.
  const ImageModelFileClassification(
    this.kind,
    this.signals, {
    this.role,
    this.latentChannels,
    this.embedsTinyAutoencoder = false,
    this.crossAttentionWidth,
    this.controlHintChannels,
    this.sdxlBaseCheckpoint = false,
    this.controlNetUnionTypeCount,
    this.fluxGuidanceTransformer = false,
    this.flux2StandardVae = false,
  });

  const ImageModelFileClassification._role(
    ImageModelRole this.role,
    this.signals, {
    this.latentChannels,
    this.embedsTinyAutoencoder = false,
    this.crossAttentionWidth,
    this.controlHintChannels,
    this.sdxlBaseCheckpoint = false,
    this.controlNetUnionTypeCount,
    this.fluxGuidanceTransformer = false,
    this.flux2StandardVae = false,
  }) : kind = ImageModelFileKind.component;
}

const List<String> _checkpointPrefixes = <String>[
  'model.diffusion_model.',
  'first_stage_model.',
  'cond_stage_model.',
  'conditioner.embedders.',
  'text_encoders.',
];

final RegExp _loraName = RegExp(
  r'(lora_(up|down|A|B)\b|\.lora\.(up|down)|lora_unet_|lora_te|hada_w1|lokr_w)',
);

/// Classifies a file from its [header] alone.
ImageModelFileClassification classifyImageModelFile(
  ImageModelFileHeader header,
) {
  final architecture = header.architecture;
  if (header.stoppedAtArchitecture) {
    return ImageModelFileClassification._role(
      ImageModelRole.llm,
      'GGUF architecture $architecture',
    );
  }
  final tensors = header.tensors;
  final byName = <String, ImageModelTensor>{
    for (final tensor in tensors) tensor.name: tensor,
  };
  bool anyName(bool Function(String name) test) =>
      tensors.any((tensor) => test(tensor.name));
  bool hasPrefix(String prefix) => anyName((name) => name.startsWith(prefix));

  if (anyName(_loraName.hasMatch)) {
    return const ImageModelFileClassification(
      ImageModelFileKind.lora,
      'LoRA tensor names',
    );
  }
  if (hasPrefix('control_model.') ||
      anyName(
        (name) =>
            name.contains('input_hint_block') || name.startsWith('controlnet_'),
      )) {
    // stable-diffusion.cpp strips `control_model.` and loads SD 1.x
    // ControlNets only in this layout; it converts Diffusers names for SDXL.
    final prefix = hasPrefix('control_model.') ? 'control_model.' : '';
    final unionTypes = _sdxlUnionTypeCount(byName, header.isGguf, prefix);
    if (unionTypes != null) {
      return ImageModelFileClassification._role(
        ImageModelRole.controlNet,
        'SDXL ControlNet Union tensor names',
        crossAttentionWidth: 2048,
        controlHintChannels: 3,
        controlNetUnionTypeCount: unionTypes,
      );
    }
    final hint = byName['${prefix}input_hint_block.0.weight'];
    final original =
        hint != null &&
        byName.containsKey('${prefix}zero_convs.0.0.weight') &&
        byName.containsKey('${prefix}middle_block_out.0.weight');
    return ImageModelFileClassification._role(
      ImageModelRole.controlNet,
      'ControlNet tensor names',
      crossAttentionWidth: original
          ? _crossAttentionWidth(byName, header.isGguf, prefix)
          : null,
      controlHintChannels: original
          ? _convInputChannels(hint, header.isGguf)
          : null,
    );
  }

  final prefixed = tensors
      .where((tensor) => _checkpointPrefixes.any(tensor.name.startsWith))
      .length;
  if (tensors.isNotEmpty && prefixed > tensors.length * 0.9) {
    if (!hasPrefix('model.diffusion_model.')) {
      return const ImageModelFileClassification(
        ImageModelFileKind.unknown,
        'checkpoint names without diffusion weights',
      );
    }
    const prefix = 'model.diffusion_model.';
    final latents = _diffusionLatentChannels(byName, header.isGguf, prefix);
    final tinyVae = hasPrefix('first_stage_model.decoder.layers.');
    final contextWidth = _crossAttentionWidth(byName, header.isGguf, prefix);
    final hasOriginalSdxlEncoders =
        (hasPrefix('conditioner.embedders.0.') ||
            hasPrefix('cond_stage_model.0.')) &&
        (hasPrefix('conditioner.embedders.1.') ||
            hasPrefix('cond_stage_model.1.'));
    // --convert-name drops the first encoder index and normalizes OpenCLIP
    // suffixes. The token tables distinguish CLIP-L from the indexed CLIP-G.
    const clipTokenTable =
        'transformer.text_model.embeddings.token_embedding.weight';
    final hasConvertedSdxlEncoders =
        header.isGguf &&
        _linearShape(byName['cond_stage_model.$clipTokenTable'], true) ==
            (49408, 768) &&
        _linearShape(byName['cond_stage_model.1.$clipTokenTable'], true) ==
            (49408, 1280);
    final sdxlBase =
        latents == 4 &&
        byName['${prefix}out.2.weight']?.shape.length == 4 &&
        !tinyVae &&
        !byName.containsKey(
          '${prefix}input_blocks.1.1.transformer_blocks.0.attn2.to_k.weight',
        ) &&
        _convInputChannels(
              byName['${prefix}input_blocks.0.0.weight'],
              header.isGguf,
            ) ==
            4 &&
        _convInputChannels(
              byName['first_stage_model.decoder.conv_in.weight'],
              header.isGguf,
            ) ==
            4 &&
        _linearShape(
              byName['${prefix}label_emb.0.0.weight'],
              header.isGguf,
            )?.$2 ==
            2816 &&
        _linearShape(
              byName['${prefix}input_blocks.4.1.transformer_blocks.0.attn2.to_k.weight'],
              header.isGguf,
            )?.$2 ==
            2048 &&
        byName.containsKey(
          '${prefix}middle_block.1.transformer_blocks.0.attn2.to_k.weight',
        ) &&
        byName.containsKey(
          '${prefix}output_blocks.3.1.transformer_blocks.1.attn2.to_k.weight',
        ) &&
        (hasOriginalSdxlEncoders || hasConvertedSdxlEncoders);
    return ImageModelFileClassification._role(
      ImageModelRole.checkpoint,
      'checkpoint tensor names',
      latentChannels: latents,
      embedsTinyAutoencoder: tinyVae,
      crossAttentionWidth: contextWidth,
      sdxlBaseCheckpoint: sdxlBase,
    );
  }

  if (header.isGguf && architecture == 'clip') {
    return const ImageModelFileClassification(
      ImageModelFileKind.visionEncoder,
      'GGUF architecture clip',
    );
  }
  if (architecture == 't5' ||
      architecture == 't5encoder' ||
      hasPrefix('enc.blk.') ||
      hasPrefix('encoder.block.') ||
      (hasPrefix('shared.') && hasPrefix('encoder.'))) {
    return const ImageModelFileClassification._role(
      ImageModelRole.t5xxl,
      'T5 encoder tensor names',
    );
  }
  if ((architecture != null &&
          imageModelLanguageModelArchitectures.contains(architecture)) ||
      (hasPrefix('blk.') && hasPrefix('token_embd.')) ||
      (hasPrefix('model.layers.') &&
          anyName((name) => name.contains('self_attn.q_proj')))) {
    return const ImageModelFileClassification._role(
      ImageModelRole.llm,
      'language-model tensor names',
    );
  }
  if (hasPrefix('visual.blocks.') ||
      hasPrefix('v.blk.') ||
      hasPrefix('vision_model.')) {
    return const ImageModelFileClassification(
      ImageModelFileKind.visionEncoder,
      'vision encoder tensor names',
    );
  }

  final tokenEmbedding =
      byName['text_model.embeddings.token_embedding.weight'] ??
      byName['transformer.text_model.embeddings.token_embedding.weight'] ??
      byName['token_embedding.weight'] ??
      byName['model.token_embedding.weight'];
  if (tokenEmbedding != null && tokenEmbedding.shape.isNotEmpty) {
    final width = tokenEmbedding.shape.reduce((a, b) => a < b ? a : b);
    return ImageModelFileClassification._role(
      width >= 1280 ? ImageModelRole.clipG : ImageModelRole.clipL,
      'CLIP text encoder of width $width',
    );
  }

  if (hasPrefix('decoder.layers.') || hasPrefix('encoder.layers.')) {
    return ImageModelFileClassification._role(
      ImageModelRole.taesd,
      'tiny autoencoder tensor names',
      latentChannels: _convInputChannels(
        byName['decoder.layers.0.weight'],
        header.isGguf,
      ),
    );
  }
  if (tensors.isNotEmpty &&
      tensors.length < 100 &&
      anyName(RegExp(r'^\d+\.(conv\.)?\d*\.?(weight|bias)$').hasMatch)) {
    return const ImageModelFileClassification(
      ImageModelFileKind.decoderOnlyTaesd,
      'decoder-only tiny autoencoder names',
    );
  }
  if (hasPrefix('decoder.')) {
    final vaeHasEncoder = hasPrefix('encoder.');
    if (vaeHasEncoder ||
        hasPrefix('post_quant_conv') ||
        hasPrefix('decoder.conv_in')) {
      return ImageModelFileClassification._role(
        ImageModelRole.vae,
        'VAE tensor names',
        latentChannels: _vaeLatentChannels(byName, header.isGguf),
        flux2StandardVae:
            !header.isGguf &&
            vaeHasEncoder &&
            switch (byName['decoder.conv_in.weight']?.shape) {
              [512, 32, 3, 3] => true,
              _ => false,
            },
      );
    }
  }

  const diffusionPrefixes = <String>[
    'input_blocks.',
    'down_blocks.',
    'joint_blocks.',
    'double_blocks.',
    'single_transformer_blocks.',
    'cap_embedder.',
    'transformer_blocks.',
    'blocks.',
    'layers.',
  ];
  if (diffusionPrefixes.any(hasPrefix)) {
    final patchInput = byName['img_in.weight'];
    return ImageModelFileClassification._role(
      ImageModelRole.diffusionModel,
      'diffusion tensor names',
      latentChannels: _diffusionLatentChannels(byName, header.isGguf, ''),
      fluxGuidanceTransformer:
          hasPrefix('double_blocks.') &&
          byName.containsKey('guidance_in.in_layer.weight') &&
          patchInput != null &&
          patchInput.shape.length == 2 &&
          (header.isGguf ? patchInput.shape[0] : patchInput.shape[1]) == 64,
    );
  }
  if (hasPrefix('conv_first') ||
      anyName((name) => name.contains('RRDB')) ||
      hasPrefix('model.0.')) {
    return const ImageModelFileClassification(
      ImageModelFileKind.upscaler,
      'upscaler tensor names',
    );
  }
  return const ImageModelFileClassification(
    ImageModelFileKind.unknown,
    'no known image-model tensor names',
  );
}

int? _sdxlUnionTypeCount(
  Map<String, ImageModelTensor> byName,
  bool isGguf,
  String prefix,
) {
  ImageModelTensor? tensor(String name) => byName['$prefix$name'];
  (int, int)? linear(String name) => _linearShape(tensor(name), isGguf);

  final typeEmbedding = linear('control_add_embedding.linear_1.weight');
  final int types;
  switch (typeEmbedding) {
    case (1280, 1536):
      types = 6;
    case (1280, 2048):
      types = 8;
    default:
      return null;
  }
  // Upstream infers the fusion layer count from ln_1. Without it, Union
  // would still load but silently skip the layer.
  if (linear('control_add_embedding.linear_2.weight') != (1280, 1280) ||
      linear('task_embedding') != (types, 320) ||
      linear('spatial_ch_projs.weight') != (320, 320) ||
      tensor('transformer_layes.0.ln_1.weight') == null ||
      (tensor('transformer_layes.0.attn.in_proj_weight') == null &&
          tensor('transformer_layes.0.attn.in_proj.weight') == null)) {
    return null;
  }

  final diffusers =
      _convInputChannels(
            tensor('controlnet_cond_embedding.conv_in.weight'),
            isGguf,
          ) ==
          3 &&
      tensor('controlnet_down_blocks.0.weight') != null &&
      tensor('controlnet_mid_block.weight') != null &&
      _convInputChannels(tensor('conv_in.weight'), isGguf) == 4 &&
      linear('add_embedding.linear_1.weight')?.$2 == 2816 &&
      linear(
            'down_blocks.1.attentions.0.transformer_blocks.0.attn2.to_k.weight',
          )?.$2 ==
          2048;
  final original =
      _convInputChannels(tensor('input_hint_block.0.weight'), isGguf) == 3 &&
      tensor('zero_convs.0.0.weight') != null &&
      tensor('middle_block_out.0.weight') != null &&
      _convInputChannels(tensor('input_blocks.0.0.weight'), isGguf) == 4 &&
      linear('label_emb.0.0.weight')?.$2 == 2816 &&
      linear('input_blocks.4.1.transformer_blocks.0.attn2.to_k.weight')?.$2 ==
          2048;
  return diffusers || original ? types : null;
}

(int, int)? _linearShape(ImageModelTensor? weight, bool isGguf) =>
    switch (weight?.shape) {
      [final first, final second] => isGguf ? (second, first) : (first, second),
      _ => null,
    };

/// Input channels of a 2D or 3D convolution weight: torch stores
/// `[out, in, ...kernel]`, GGUF the reverse.
int? _convInputChannels(ImageModelTensor? weight, bool isGguf) {
  final rank = weight?.shape.length;
  if (rank != 4 && rank != 5) {
    return null;
  }
  return isGguf ? weight!.shape[rank! - 2] : weight!.shape[1];
}

/// Latent channels a VAE decodes: the input channels of its first decoder
/// convolution, `conv_in` in the AutoencoderKL and Diffusers layouts and
/// `conv1`, a 3D convolution, in the Wan one (Wan 2.x, Qwen-Image).
///
/// stable-diffusion.cpp's GGUF export folds a fifth dimension into the
/// fourth, storing a 3D convolution as `[w, h, t, in * out]`; the bias then
/// gives `out`.
int? _vaeLatentChannels(Map<String, ImageModelTensor> byName, bool isGguf) {
  final name = byName.containsKey('decoder.conv_in.weight')
      ? 'decoder.conv_in'
      : 'decoder.conv1';
  final weight = byName['$name.weight'];
  final channels = _convInputChannels(weight, isGguf);
  if (!isGguf || weight == null || weight.shape.length != 4) {
    return channels;
  }
  final out = switch (byName['$name.bias']?.shape) {
    [final count] when count > 0 => count,
    _ => null,
  };
  final last = weight.shape[3];
  if (out == null || last == out) {
    return channels;
  }
  return last % out == 0 ? last ~/ out : null;
}

int? _imageVectorSize(ImageModelTensor? tensor) => switch (tensor?.shape) {
  [final size] => size,
  _ => null,
};

bool _isIpAttentionTensor(String name) =>
    name.contains('.to_k_ip.') || name.contains('.to_v_ip.');

bool _isImageFloat(ImageModelTensor tensor) =>
    const {'F32', 'F16', 'BF16', 'F8_E4M3', 'F8_E5M2'}.contains(tensor.dtype) ||
    const {0, 1, 30, 43, 44}.contains(tensor.ggufType);

bool _isQuantizedImageTensor(ImageModelTensor tensor) =>
    tensor.shape.length >= 2 &&
    switch (tensor.ggufType ?? -1) {
      2 || 3 || (>= 6 && <= 23) || 29 || 34 || 35 || (>= 39 && <= 42) => true,
      _ => false,
    };

String? _imageAdapterProjection(
  ImageModelFileHeader header,
  ImageModelFileClassification classification,
) {
  if (classification.kind != ImageModelFileKind.unknown) return null;
  final names = header.tensors.map((tensor) => tensor.name);
  if (!names.any(_isIpAttentionTensor)) return null;
  for (final prefix in ['ip_adapter.image_proj.', 'image_proj.']) {
    if (names.any((name) => name.startsWith(prefix))) return prefix;
  }
  return null;
}

Future<bool> _hasPickledImageAdapterKeys(ImageModelFileReader read) async {
  try {
    // PyTorch stores the adapter keys in its leading pickle metadata.
    final prefix = latin1.decode(await read(0, 64 << 10));
    if (!prefix.startsWith('\x80') &&
        !(prefix.startsWith('PK\x03\x04') && prefix.contains('/data.pkl'))) {
      return false;
    }
    bool hasKey(String key) =>
        prefix.contains('X\x0a\x00\x00\x00$key') ||
        prefix.contains('\x8c\x0a$key');
    return hasKey('image_proj') && hasKey('ip_adapter');
  } catch (_) {
    return false;
  }
}

void _checkClassicIpAdapter(
  Map<String, ImageModelTensor> tensors,
  bool gguf,
  String prefix,
) {
  if (tensors.containsKey('${prefix}proj.0.weight')) {
    throw LlamaUnsupportedException(
      'IP-Adapter FaceID projections are unsupported. '
      'Use a classic or Plus SD 1.5 IP-Adapter.',
    );
  }
  if (tensors.containsKey('${prefix}latents')) {
    throw LlamaUnsupportedException(
      'IP-Adapter contains both classic and Plus projections. '
      'Use a single SD 1.5 IP-Adapter.',
    );
  }
  final width = _imageVectorSize(tensors['${prefix}norm.weight']) ?? 0;
  final projection = _linearShape(tensors['${prefix}proj.weight'], gguf);
  if (width != 768 ||
      projection == null ||
      projection.$1 < width ||
      projection.$1 % width != 0 ||
      projection.$2 != 1024 ||
      _imageVectorSize(tensors['${prefix}proj.bias']) != projection.$1 ||
      _imageVectorSize(tensors['${prefix}norm.bias']) != width) {
    throw LlamaUnsupportedException(
      'IP-Adapter needs a classic SD 1.5 projection with text width 768 '
      'and CLIP ViT-H/14 input width 1024.',
    );
  }
  _checkIpAdapterWeights(tensors, gguf, prefix);
}

void _checkPlusIpAdapter(Map<String, ImageModelTensor> tensors, String prefix) {
  final latents = tensors['${prefix}latents']!.shape;
  final dim = switch (latents) {
    [1, final int queries, final int width]
        when queries > 0 && width > 0 && width % 64 == 0 =>
      width,
    _ => 0,
  };
  const contextWidth = 768;
  bool vector(String name, int length) =>
      _imageVectorSize(tensors['$prefix$name']) == length;
  (int, int)? linear(String name) =>
      _linearShape(tensors['$prefix$name'], false);
  LlamaUnsupportedException incompatible() => LlamaUnsupportedException(
    'IP-Adapter Plus needs an SD 1.5 resampler with text width 768 '
    'and CLIP ViT-H/14 hidden width 1280.',
  );

  if (dim == 0 ||
      linear('proj_in.weight') != (dim, 1280) ||
      !vector('proj_in.bias', dim) ||
      linear('proj_out.weight') != (contextWidth, dim) ||
      !vector('proj_out.bias', contextWidth) ||
      !vector('norm_out.weight', contextWidth) ||
      !vector('norm_out.bias', contextWidth)) {
    throw incompatible();
  }

  final feedForwardWidth = linear('layers.0.1.1.weight')?.$1 ?? 0;
  var depth = 0;
  while (tensors.containsKey('${prefix}layers.$depth.0.to_q.weight')) {
    final layer = 'layers.$depth.';
    final kv = linear('${layer}0.to_kv.weight');
    // The owner program uses a fixed-size ggml graph for this resampler.
    if (depth == 8 ||
        feedForwardWidth <= 0 ||
        linear('${layer}0.to_q.weight') != (dim, dim) ||
        kv == null ||
        kv.$1.isOdd ||
        kv.$1 ~/ 2 != dim ||
        kv.$2 != dim ||
        linear('${layer}0.to_out.weight') != (dim, dim) ||
        linear('${layer}1.1.weight') != (feedForwardWidth, dim) ||
        linear('${layer}1.3.weight') != (dim, feedForwardWidth) ||
        !['0.norm1', '0.norm2', '1.0'].every(
          (name) =>
              vector('$layer$name.weight', dim) &&
              vector('$layer$name.bias', dim),
        )) {
      throw incompatible();
    }
    depth++;
  }
  final layerPrefix = '${prefix}layers.';
  if (depth == 0 ||
      tensors.keys.where((name) => name.startsWith(layerPrefix)).any((name) {
        final layer = name.substring(layerPrefix.length).split('.').first;
        final index = int.tryParse(layer);
        return index == null ||
            index < 0 ||
            index >= depth ||
            '$index' != layer;
      })) {
    throw incompatible();
  }
  _checkIpAdapterWeights(tensors, false, prefix);
}

void _checkIpAdapterWeights(
  Map<String, ImageModelTensor> tensors,
  bool gguf,
  String prefix,
) {
  const width = 768;
  const keySuffix = '.to_k_ip.weight';
  const valueSuffix = '.to_v_ip.weight';
  var hasPair = false;
  for (final MapEntry(key: name, value: tensor) in tensors.entries) {
    if (!name.startsWith(prefix) && !_isIpAttentionTensor(name)) continue;
    if (!_isImageFloat(tensor)) {
      throw LlamaUnsupportedException(
        'IP-Adapter projection and attention weights must be floating-point.',
      );
    }
    if (name.endsWith(keySuffix)) {
      final layer = name.substring(0, name.length - keySuffix.length);
      final key = _linearShape(tensor, gguf);
      if (key == null ||
          key.$1 < 1 ||
          key.$2 != width ||
          _linearShape(tensors['$layer$valueSuffix'], gguf) != key) {
        throw LlamaUnsupportedException(
          'IP-Adapter needs paired SD 1.5 attention weights with input width 768.',
        );
      }
      hasPair = true;
    }
  }
  if (!hasPair) {
    throw LlamaUnsupportedException(
      'IP-Adapter needs paired SD 1.5 attention weights.',
    );
  }
}

void _checkIpAdapterVisionEncoder(
  Map<String, ImageModelTensor> tensors,
  bool gguf,
) {
  final patch =
      tensors['vision_model.embeddings.patch_embedding.weight']!.shape;
  final channels = gguf ? patch.reversed.toList() : patch;
  final matchesPatch = switch (channels) {
    [1280, 3, 14, 14] => true,
    _ => false,
  };
  if (_linearShape(tensors['visual_projection.weight'], gguf) != (1024, 1280) ||
      !matchesPatch) {
    throw LlamaUnsupportedException(
      'IP-Adapter needs a CLIP ViT-H/14 vision encoder with projection width 1024.',
    );
  }
  for (final MapEntry(key: name, value: tensor) in tensors.entries) {
    if ((name.startsWith('vision_model.') ||
            name.startsWith('visual_projection.')) &&
        !name.endsWith('.position_ids') &&
        !_isImageFloat(tensor) &&
        !_isQuantizedImageTensor(tensor)) {
      throw LlamaUnsupportedException(
        'The IP-Adapter vision encoder needs floating-point or quantized weights.',
      );
    }
  }
}

/// Input width of the cross-attention key in the first attention block of a
/// UNet whose names start with [prefix]: torch stores `[out, in]`, GGUF the
/// reverse.
int? _crossAttentionWidth(
  Map<String, ImageModelTensor> byName,
  bool isGguf,
  String prefix,
) {
  final key =
      byName['${prefix}input_blocks.1.1.transformer_blocks.0.attn2.to_k.weight'];
  if (key == null || key.shape.length != 2) {
    return null;
  }
  return isGguf ? key.shape[0] : key.shape[1];
}

/// Latent channels of diffusion weights whose names start with [prefix].
///
/// A UNet's output convolution gives them exactly; its input can take more
/// (9 for inpainting checkpoints). Transformers that unpatchify 2x2 patches
/// (SD 3.5, FLUX, Z-Image, Nucleus-Image) output 4 values per latent channel;
/// that guess counts only when it gives a family's 4 or 16 channels.
///
/// Nucleus-Image's output layer is a bias-less `proj_out`, read only beside
/// the tensors stable-diffusion.cpp detects the family by: Qwen-Image 2.1
/// has the same layer but outputs one value per latent channel.
int? _diffusionLatentChannels(
  Map<String, ImageModelTensor> byName,
  bool isGguf,
  String prefix,
) {
  final unetOutput =
      byName['${prefix}out.2.weight'] ?? byName['${prefix}conv_out.weight'];
  if (unetOutput != null && unetOutput.shape.length == 4) {
    return isGguf ? unetOutput.shape[3] : unetOutput.shape[0];
  }
  final nucleusImage =
      byName.containsKey(
        '${prefix}transformer_blocks.3.img_mlp.experts.gate_up_proj',
      ) &&
      byName.containsKey('${prefix}img_in.weight') &&
      byName.containsKey(
        '${prefix}time_text_embed.timestep_embedder.linear_1.weight',
      );
  final patchOutput = switch ((
    byName['${prefix}final_layer.linear.bias']?.shape,
    nucleusImage ? byName['${prefix}proj_out.weight']?.shape : null,
  )) {
    ([final width], _) => width,
    (_, [final first, final second]) => isGguf ? second : first,
    _ => null,
  };
  final patches = patchOutput != null && patchOutput % 4 == 0
      ? patchOutput ~/ 4
      : null;
  return patches == 4 || patches == 16 ? patches : null;
}

const _diffusionTensorPrefixes = [
  '',
  'model.diffusion_model.',
  'diffusion_model.',
  'transformer.',
  'unet.',
];

({int? latentChannels})? _flux2Latents(ImageModelFileHeader? header) {
  if (header == null) return null;
  final byName = {for (final tensor in header.tensors) tensor.name: tensor};
  if (byName.keys.any(
    (name) =>
        name.endsWith('dual_time_embed.semantic_embedder.linear_1.weight'),
  )) {
    return null;
  }
  for (final prefix in _diffusionTensorPrefixes) {
    if (!byName.containsKey(
      '${prefix}double_stream_modulation_img.lin.weight',
    )) {
      continue;
    }
    final output = _linearShape(
      byName['${prefix}final_layer.linear.weight'] ??
          byName['${prefix}proj_out.weight'],
      header.isGguf,
    )?.$1;
    return (latentChannels: output == 128 ? 32 : null);
  }
  return null;
}

({int? latentChannels})? _ernieImageLatents(ImageModelFileHeader? header) {
  if (header == null) return null;
  final byName = {for (final tensor in header.tensors) tensor.name: tensor};
  for (final prefix in _diffusionTensorPrefixes) {
    if (!byName.containsKey('${prefix}layers.0.adaLN_sa_ln.weight')) continue;
    final patchShape = byName['${prefix}x_embedder.proj.weight']?.shape;
    final unitPatch = switch ((header.isGguf, patchShape)) {
      (_, null) || (true, [1, 1, _, _]) || (false, [_, _, 1, 1]) => true,
      _ => false,
    };
    final output =
        _linearShape(
          byName['${prefix}final_linear.weight'],
          header.isGguf,
        )?.$1 ??
        _imageVectorSize(byName['${prefix}final_linear.bias']);
    // The FLUX.2 decoder unpacks four values per latent channel.
    return (latentChannels: unitPatch && output == 128 ? 32 : null);
  }
  return null;
}

int? _qwenImage21Latents(ImageModelFileHeader? header) {
  if (header == null) return null;
  final byName = {for (final tensor in header.tensors) tensor.name: tensor};
  final prefixes = _diffusionTensorPrefixes
      .where((prefix) => byName.containsKey('${prefix}txt_in.text_norm.weight'))
      .toList();
  if (prefixes.length != 1) return null;

  final prefix = prefixes.single;
  final output = byName['${prefix}proj_out.weight'];
  if (output?.dtype == 'I8' || _linearShape(output, header.isGguf)?.$1 != 64) {
    return null;
  }
  final input = byName['${prefix}img_in.weight'];
  if (input != null &&
      input.dtype != 'I8' &&
      _linearShape(input, header.isGguf)?.$2 != 64) {
    return null;
  }
  return 64;
}

/// The family and encoder width of diffusion weights that stable-diffusion.cpp
/// feeds one language-model encoder's states without checking their width, or
/// `null` when the header does not prove both. Families that share a
/// signature, told apart as the runtime's version detection does, are `null`.
({String family, int width})? _llmTextProjection(ImageModelFileHeader? header) {
  if (header == null) return null;
  final byName = {for (final tensor in header.tensors) tensor.name: tensor};
  bool has(String name) =>
      _diffusionTensorPrefixes.any((p) => byName.containsKey('$p$name'));
  // Packed types (I8, bitsandbytes U8, MLX U32) store several input features
  // per element, so their stored axis does not prove the logical width.
  int? input(List<String> names) {
    final found = [
      for (final prefix in _diffusionTensorPrefixes)
        for (final name in names) ?byName['$prefix$name'],
    ];
    if (found.length != 1 ||
        const {'I8', 'U8', 'U32'}.contains(found.single.dtype)) {
      return null;
    }
    final tensor = found.single;
    final width = tensor.shape.length == 1
        ? tensor.shape.single
        : _linearShape(tensor, header.isGguf)?.$2;
    return width != null && width > 0 ? width : null;
  }

  if (_diffusionTensorPrefixes.any(
    (p) =>
        byName.containsKey(
          '${p}transformer_blocks.3.img_mlp.experts.gate_up_proj',
        ) &&
        byName.containsKey('${p}img_in.weight') &&
        byName.containsKey(
          '${p}time_text_embed.timestep_embedder.linear_1.weight',
        ),
  )) {
    final width = input(['txt_norm.weight']);
    return width == null ? null : (family: 'Nucleus-Image', width: width);
  }
  if (has('txt_in.text_norm.weight')) {
    final width = input(['txt_in.in_layer.weight']);
    return width == null ? null : (family: 'Qwen Image 2.1', width: width);
  }
  if (has('transformer_blocks.0.img_mod.1.weight')) {
    // Lens and Mage-Flow take other encoders.
    if (has('transformer_blocks.0.attn.norm_added_q.weight') &&
        has('transformer_blocks.0.img_mlp.w1.weight')) {
      return null;
    }
    final patchInput = input(['img_in.weight']);
    if (patchInput == null || patchInput == 128) return null;
    if (input(['txt_in.weight']) != 3584) return null;
    final layered = has('time_text_embed.addition_t_embedding.weight');
    return (family: layered ? 'Qwen-Image Layered' : 'Qwen-Image', width: 3584);
  }
  final sefi = byName.keys.any(
    (name) =>
        name.endsWith('dual_time_embed.semantic_embedder.linear_1.weight'),
  );
  if (has('cap_embedder.0.weight')) {
    // LLaDA-Image and Ming-Image share the caption embedder.
    final l2p = has('local_decoder.out_conv.weight');
    if (has('sigvq_embedder.1.weight') ||
        byName.keys.any(
          (name) => name.endsWith('connector.layers.0.self_attn.q_proj.weight'),
        ) ||
        (!l2p && !has('x_pad_token'))) {
      return null;
    }
    final width = input(['cap_embedder.1.weight']);
    return width == null
        ? null
        : (family: l2p ? 'Z-Image L2P' : 'Z-Image', width: width);
  }
  if (has('layers.0.adaLN_sa_ln.weight')) {
    final width = input(['text_proj.weight']);
    return width == null ? null : (family: 'ERNIE-Image', width: width);
  }
  if (!sefi && !has('double_stream_modulation_img.lin.weight')) return null;
  // These concatenate three hidden layers of the encoder.
  final context = input(['txt_in.weight', 'context_embedder.weight']);
  if (context == null || context % 3 != 0) return null;
  final dev =
      has('single_blocks.47.linear1.weight') ||
      has('single_transformer_blocks.47.attn.to_q.weight');
  return (
    family: sefi
        ? 'SeFi-Image'
        : dev
        ? 'FLUX.2 dev'
        : 'FLUX.2 klein',
    width: context ~/ 3,
  );
}

Future<ImageModelFileHeader?> _completeImageModelHeader(
  ImageModelFileHeader? header,
  ImageModelFileReader read,
) async {
  if (header?.stoppedAtArchitecture != true) return header;
  try {
    return await readImageModelFileHeader(
      read,
      stopAtLanguageModelArchitecture: false,
    );
  } catch (_) {
    return null;
  }
}

Future<Set<int>> _imageTextEncoderWidths(
  ImageModelFileHeader? header,
  ImageModelFileReader read, {
  required bool embedded,
}) async {
  header = await _completeImageModelHeader(header, read);
  if (header == null) return const {};
  const prefix = 'text_encoders.llm.';
  // With any of these the runtime does not file bare names under the language
  // model.
  final useBare =
      !embedded &&
      !const [
        'cond_stage_model.',
        'conditioner.embedders.',
        'text_encoders.',
        'te.',
        'clip_l.',
        'encoder.block.',
        'enc.blk.',
        'encoder.blk.',
        'text_model.',
      ].any((p) => header!.tensors.any((t) => t.name.startsWith(p)));
  const tables = {
    'model.embed_tokens.weight',
    'model.language_model.embed_tokens.weight',
    'model.language_model.word_embeddings.weight',
    'token_embd.weight',
  };
  final widths = <int>{};
  var named = false;
  for (final tensor in header.tensors) {
    final name = tensor.name.startsWith(prefix)
        ? tensor.name.substring(prefix.length)
        : useBare
        ? tensor.name
        : '';
    // The runtime sizes the model by any `embed_tokens` table, so each one is a
    // candidate width.
    final known = tables.contains(name);
    if (!known &&
        (!name.endsWith('embed_tokens.weight') || name.contains('visual.'))) {
      continue;
    }
    final width = _linearShape(tensor, header.isGguf)?.$2;
    if (width == null || width <= 0) continue;
    named |= known;
    widths.add(width);
  }
  return named ? widths : const {};
}

({String family, int width})? _chromaTextProjection(
  ImageModelFileHeader? header,
) {
  if (header == null) return null;
  final byName = {for (final tensor in header.tensors) tensor.name: tensor};
  if (_diffusionTensorPrefixes.any(
    (prefix) =>
        byName.containsKey('${prefix}double_stream_modulation_img.lin.weight'),
  )) {
    return null;
  }
  final projections = [
    for (final prefix in _diffusionTensorPrefixes)
      for (final name in ['txt_in.weight', 'context_embedder.weight'])
        if (byName.containsKey('$prefix$name')) '$prefix$name',
  ];
  if (projections.length != 1) return null;
  for (final prefix in _diffusionTensorPrefixes) {
    final radiance = byName.keys.any(
      (name) => name.startsWith('${prefix}nerf_final_layer_conv.'),
    );
    final chroma =
        byName.containsKey(
          '${prefix}distilled_guidance_layer.in_proj.weight',
        ) &&
        byName.keys.any(
          (name) =>
              name.startsWith('${prefix}double_blocks.') ||
              name.startsWith('${prefix}single_transformer_blocks.'),
        );
    if (!radiance && !chroma) continue;
    final projection = byName['${prefix}txt_in.weight'];
    final width = _linearShape(projection, header.isGguf)?.$2;
    if (projection?.dtype == 'I8' || width == null || width <= 0) {
      return null;
    }
    return (family: radiance ? 'Chroma Radiance' : 'Chroma', width: width);
  }
  return null;
}

({String family, int width})? _pixArtTextProjection(
  ImageModelFileHeader? header,
) {
  if (header == null) return null;
  const original = 'y_embedder.y_proj.fc1.weight';
  const diffusers = 'caption_projection.linear_1.weight';
  final byName = {for (final tensor in header.tensors) tensor.name: tensor};
  final projections = [
    for (final prefix in _diffusionTensorPrefixes)
      for (final name in [original, diffusers])
        if (byName.containsKey('$prefix$name')) '$prefix$name',
  ];
  if (projections.length != 1) return null;
  for (final prefix in _diffusionTensorPrefixes) {
    bool has(String name) => byName.containsKey('$prefix$name');
    // LTX-AV shares the Diffusers timestep embedding.
    if (has('audio_patchify_proj.weight')) continue;
    final String projectionName;
    if (has('t_block.1.weight') && has('x_embedder.proj.weight')) {
      projectionName = original;
    } else if (has('adaln_single.emb.timestep_embedder.linear_1.bias') &&
        has('pos_embed.proj.weight') &&
        has('adaln_single.linear.weight')) {
      projectionName = diffusers;
    } else {
      continue;
    }
    final projection = byName['$prefix$projectionName'];
    final width = _linearShape(projection, header.isGguf)?.$2;
    if (projection?.dtype == 'I8' || width == null || width <= 0) {
      return null;
    }
    return (family: 'PixArt', width: width);
  }
  return null;
}

final _standaloneT5TensorName = RegExp(
  r'^(?:(?:encoder|decoder)\.(?:block\.\d+\.layer\.\d+\.'
  r'(?:(?:SelfAttention|EncDecAttention)\.(?:[qkvo]|relative_attention_bias)|'
  r'DenseReluDense\.(?:wi(?:_[01])?|wo)|layer_norm)|final_layer_norm|embed_tokens)'
  r'|(?:enc|dec|encoder|decoder)\.(?:blk\.\d+\.'
  r'(?:attn_(?:[qkvo]|rel_b|norm)|cross_attn_(?:[qkvo]|rel_b|norm)|'
  r'ffn_(?:gate|up|down|norm))|output_norm)'
  r'|shared|token_embd|lm_head|output)\.weight$',
);

int? _chromaT5Width(ImageModelFileHeader header, ImageModelRole role) {
  const canonical = 'text_encoders.t5xxl.transformer.';
  const legacy = 'te3.';
  const projections = {
    'encoder.block.0.layer.1.DenseReluDense.wi_0.weight',
    'enc.blk.0.ffn_gate.weight',
    'encoder.blk.0.ffn_gate.weight',
  };
  bool hasPrefix(String prefix) =>
      header.tensors.any((tensor) => tensor.name.startsWith(prefix));
  // The base path adds a T5 prefix to an otherwise unprefixed T5. An
  // explicit t5xxl path adds it before legacy alias conversion.
  final hasConditionerPrefix = const [
    'cond_stage_model.',
    'conditioner.embedders.',
    'text_encoders.',
    'te.',
    'clip_l.',
  ].any(hasPrefix);
  final checkpoint = role == ImageModelRole.checkpoint;
  // Native prefixes bare encoder blocks only if no diffusion family was
  // detected. Known T5 tensor names prove that without guessing on mixed files.
  final useBare =
      role == ImageModelRole.t5xxl ||
      (!checkpoint &&
          header.tensors.every(
            (tensor) => _standaloneT5TensorName.hasMatch(tensor.name),
          ));
  final useLegacy =
      role != ImageModelRole.t5xxl &&
      (hasConditionerPrefix ||
          (checkpoint && hasPrefix('model.diffusion_model.')));

  // The first gated FFN projection sets model_dim after the embedding
  // table and the first attention Q projection in the native T5 config.
  final widths = <int>{};
  for (final tensor in header.tensors) {
    final name = tensor.name;
    final projection = name.startsWith(canonical)
        ? name.substring(canonical.length)
        : useLegacy && name.startsWith(legacy)
        ? name.substring(legacy.length)
        : useBare
        ? name
        : '';
    if (!projections.contains(projection)) continue;
    final width = _linearShape(tensor, header.isGguf)?.$2;
    if (tensor.dtype == 'I8' || width == null || width <= 0) return null;
    widths.add(width);
  }
  return widths.length == 1 ? widths.single : null;
}

/// One file to assign: its explicit role, if any, and a reader of its local
/// copy.
class ImageModelFileInput {
  /// Role the caller gave, or `null` to detect it.
  final ImageModelRole? role;

  /// Reads the file's bytes.
  final ImageModelFileReader read;

  /// Creates an input.
  const ImageModelFileInput({required this.read, this.role});
}

/// How errors name the file at [index]: the main file, then components
/// counted from 1.
String describeImageModelFile(int index) =>
    index == 0 ? 'the main file' : 'component $index';

/// The roles [assignImageModelRoles] gave a set of files.
class ImageModelAssignment {
  /// Index of the file in each role.
  final Map<ImageModelRole, int> roles;

  /// Whether a tiny autoencoder decodes: a [ImageModelRole.taesd] file, or a
  /// checkpoint whose header shows an embedded one.
  final bool decodesWithTinyAutoencoder;

  /// Header proof of a four-channel embedded full VAE or TAESD decoder.
  final bool vaeTilingDecoderVerified;

  /// Header proof of exactly an SD 1.x checkpoint with its embedded full VAE
  /// and an original-layout SD 1.x ControlNet with a three-channel hint.
  final bool controlNetRecipeVerified;

  /// Header proof of the SD 1.5 checkpoint, adapter and vision encoder.
  final bool ipAdapterRecipeVerified;

  /// Whether the detected IP-Adapter uses the Plus resampler.
  final bool ipAdapterPlus;

  /// Type count when the files are exactly an SDXL Base checkpoint and
  /// SDXL ControlNet Union.
  final int? sdxlUnionControlNetTypeCount;

  /// Header proof of exactly a 16-channel FLUX guidance transformer, the
  /// 16-channel FLUX autoencoder, CLIP-L and T5-XXL: the file set FLUX.1
  /// Kontext [dev] loads with.
  final bool fluxKontextRecipeVerified;

  /// Header proof of a split FLUX.2 klein 4B transformer, a matching text
  /// encoder and the standard FLUX.2 Safetensors VAE with an encoder.
  final bool flux2KleinReferenceEditingRecipeVerified;

  /// Creates an assignment.
  const ImageModelAssignment(
    this.roles, {
    required this.decodesWithTinyAutoencoder,
    this.vaeTilingDecoderVerified = false,
    this.controlNetRecipeVerified = false,
    this.ipAdapterRecipeVerified = false,
    this.ipAdapterPlus = false,
    this.sdxlUnionControlNetTypeCount,
    this.fluxKontextRecipeVerified = false,
    this.flux2KleinReferenceEditingRecipeVerified = false,
  });
}

/// Assigns each of [files] its runtime role, from its header unless the
/// caller set one.
///
/// Throws [LlamaModelException] for a file that is not an image-model
/// component (a LoRA, upscaler, vision encoder, decoder-only
/// TAESD or unknown layout), for two files in one role, for a set without
/// diffusion weights or with both a checkpoint and separate diffusion
/// weights, and for a VAE or TAESD whose latent channels differ from the
/// diffusion model's. Throws [LlamaUnsupportedException] for a recognized
/// eight-type SDXL ControlNet Union ProMax. Also rejects a verified encoder
/// width mismatch for FLUX.2, SeFi-Image, Z-Image, Qwen-Image, Qwen Image 2.1,
/// Nucleus-Image or ERNIE-Image, or for the single text encoder of a Chroma
/// or PixArt model.
/// Errors omit local paths.
Future<ImageModelAssignment> assignImageModelRoles(
  List<ImageModelFileInput> files,
) async {
  final roles = <ImageModelRole, int>{};
  final headers = <ImageModelRole, ImageModelFileHeader>{};
  final latents = <ImageModelRole, int>{};
  final contextWidths = <ImageModelRole, int>{};
  int? controlHintChannels;
  int? unionTypes;
  var sdxlBase = false;
  var fluxGuidanceTransformer = false;
  var flux2StandardVae = false;
  var embeddedTinyAutoencoder = false;
  var embeddedFullVae = false;
  final inspections =
      <int, Future<(ImageModelFileHeader, ImageModelFileClassification)>>{};
  Future<(ImageModelFileHeader, ImageModelFileClassification)> inspect(
    int index,
  ) => inspections.putIfAbsent(index, () async {
    final header = await readImageModelFileHeader(files[index].read);
    return (header, classifyImageModelFile(header));
  });

  LlamaModelException undetectedRole(int index) => LlamaModelException(
    'Cannot detect the role of ${describeImageModelFile(index)}: it is not '
    'a GGUF or safetensors file. Pass it as ImageModelComponent(source, role: ...).',
  );

  Future<bool> hasAdapterComponent() async {
    for (final (index, file) in files.indexed) {
      if (file.role == ImageModelRole.ipAdapter) return true;
      if (file.role != null) continue;
      try {
        final (header, classification) = await inspect(index);
        if (_imageAdapterProjection(header, classification) != null) {
          return true;
        }
      } on FormatException {
        if (await _hasPickledImageAdapterKeys(file.read)) {
          throw undetectedRole(index);
        }
      } catch (_) {
        // Assignment reports file errors in the caller's order.
      }
    }
    return false;
  }

  Future<bool>? adapterSelected;
  var ipAdapterPlus = false;
  for (final (index, file) in files.indexed) {
    final name = describeImageModelFile(index);
    final explicit = file.role;
    ImageModelFileHeader? header;
    ImageModelFileClassification? classification;
    try {
      (header, classification) = await inspect(index);
      final projection =
          explicit == null || explicit == ImageModelRole.ipAdapter
          ? _imageAdapterProjection(header, classification)
          : null;
      if (projection != null) {
        final tensors = {
          for (final tensor in header.tensors) tensor.name: tensor,
        };
        ipAdapterPlus =
            tensors.containsKey('${projection}latents') &&
            !tensors.containsKey('${projection}proj.weight') &&
            !tensors.containsKey('${projection}proj.0.weight');
        if (ipAdapterPlus) {
          // GGUF conversion can drop the singleton latent axis the Plus
          // native program requires.
          if (header.isGguf) {
            throw LlamaUnsupportedException(
              'IP-Adapter Plus (SD 1.5) does not support GGUF adapters. '
              'Use the safetensors file.',
            );
          }
          _checkPlusIpAdapter(tensors, projection);
        } else {
          _checkClassicIpAdapter(tensors, header.isGguf, projection);
        }
        classification = ImageModelFileClassification._role(
          ImageModelRole.ipAdapter,
          ipAdapterPlus
              ? 'SD 1.5 IP-Adapter Plus tensor names and shapes'
              : 'classic SD 1.5 IP-Adapter tensor names and shapes',
        );
      }
      if (explicit == ImageModelRole.clipVision ||
          (explicit == null &&
              classification.kind == ImageModelFileKind.visionEncoder)) {
        final tensors = {
          for (final tensor in header.tensors) tensor.name: tensor,
        };
        if (tensors.containsKey(
              'vision_model.embeddings.patch_embedding.weight',
            ) &&
            tensors.keys.any(
              (name) => name.startsWith('vision_model.encoder.layers.'),
            ) &&
            (explicit != null ||
                await (adapterSelected ??= hasAdapterComponent()))) {
          _checkIpAdapterVisionEncoder(tensors, header.isGguf);
          classification = const ImageModelFileClassification._role(
            ImageModelRole.clipVision,
            'CLIP ViT-H/14 vision encoder tensor names and shapes',
          );
        }
      }
      if (classification.role == ImageModelRole.checkpoint &&
          (explicit == null || explicit == ImageModelRole.checkpoint)) {
        embeddedFullVae = header.tensors.any(
          (tensor) => tensor.name == 'first_stage_model.decoder.conv_in.weight',
        );
      }
    } on FormatException {
      if (explicit == null) {
        throw undetectedRole(index);
      }
    } on LlamaException {
      rethrow;
    } catch (_) {
      // The read error can name the file's path; keep it out of the message.
      throw LlamaModelException('Cannot read the header of $name.');
    }
    if (classification?.controlNetUnionTypeCount == 8) {
      throw LlamaUnsupportedException(
        'The eight-type SDXL ControlNet Union ProMax component is unsupported. '
        'Use the six-type SDXL ControlNet Union checkpoint.',
      );
    }
    final role = explicit ?? _detectedRole(classification!, name);
    if (classification?.role != role &&
        (role == ImageModelRole.ipAdapter ||
            role == ImageModelRole.clipVision)) {
      if (classification == null) {
        throw LlamaUnsupportedException(
          'IP-Adapter requires a readable GGUF or Safetensors header for ${role.name}.',
        );
      }
      throw LlamaModelException(
        'The $name header does not identify ${role.name}.',
      );
    }
    final previous = roles[role];
    if (previous != null) {
      throw LlamaModelException(
        '${_capitalized(describeImageModelFile(previous))} and $name are '
        'both ${role.name} files; pass one file per role.',
      );
    }
    roles[role] = index;
    if (header != null) headers[role] = header;
    final channels = classification?.role == role
        ? classification!.latentChannels
        : null;
    if (channels != null) {
      latents[role] = channels;
    }
    if (classification?.role == role) {
      if (classification!.crossAttentionWidth case final width?) {
        contextWidths[role] = width;
      }
      if (role == ImageModelRole.controlNet) {
        controlHintChannels = classification.controlHintChannels;
        unionTypes = classification.controlNetUnionTypeCount;
      } else if (role == ImageModelRole.checkpoint) {
        sdxlBase = classification.sdxlBaseCheckpoint;
      } else if (role == ImageModelRole.vae) {
        flux2StandardVae = classification.flux2StandardVae;
      }
      fluxGuidanceTransformer |= classification.fluxGuidanceTransformer;
    }
    if (role == ImageModelRole.checkpoint &&
        (classification?.embedsTinyAutoencoder ?? false)) {
      embeddedTinyAutoencoder = true;
    }
  }
  if (roles.containsKey(ImageModelRole.checkpoint) &&
      roles.containsKey(ImageModelRole.diffusionModel)) {
    throw LlamaModelException(
      'The image model files include both a checkpoint '
      '(${describeImageModelFile(roles[ImageModelRole.checkpoint]!)}) and '
      'separate diffusion weights '
      '(${describeImageModelFile(roles[ImageModelRole.diffusionModel]!)}).',
    );
  }
  final diffusion = roles.containsKey(ImageModelRole.checkpoint)
      ? ImageModelRole.checkpoint
      : roles.containsKey(ImageModelRole.diffusionModel)
      ? ImageModelRole.diffusionModel
      : null;
  if (diffusion == null) {
    throw LlamaModelException(
      'None of the image model files holds diffusion weights: pass a '
      'checkpoint or diffusion model.',
    );
  }
  final hasAdapter = roles.containsKey(ImageModelRole.ipAdapter);
  final hasVision = roles.containsKey(ImageModelRole.clipVision);
  if (hasAdapter != hasVision) {
    final missing = hasAdapter
        ? ImageModelRole.clipVision
        : ImageModelRole.ipAdapter;
    throw LlamaModelException(
      'IP-Adapter requires its paired ${missing.name} component.',
    );
  }
  final llmProjection = _llmTextProjection(headers[diffusion]);
  var llmWidthVerified = false;
  if (llmProjection case final llm?) {
    // The runtime uses the first supplied path, even if Dart cannot inspect it.
    for (final encoder in const [
      ImageModelRole.llm,
      ImageModelRole.checkpoint,
      ImageModelRole.clipL,
      ImageModelRole.t5xxl,
      ImageModelRole.clipG,
    ]) {
      final index = roles[encoder];
      if (index == null) continue;
      final widths = await _imageTextEncoderWidths(
        headers[encoder],
        files[index].read,
        embedded: encoder == ImageModelRole.checkpoint,
      );
      final matchesWidth = widths.contains(llm.width);
      if (encoder == ImageModelRole.llm) llmWidthVerified = matchesWidth;
      if (widths.isNotEmpty && !matchesWidth) {
        final actual = (widths.toList()..sort()).join(' and ');
        throw LlamaModelException(
          'The ${encoder.name} text encoder (${describeImageModelFile(index)}) '
          'has width $actual, but this ${llm.family} model requires width '
          '${llm.width}. Use a text encoder that fits this model.',
        );
      }
      break;
    }
  }
  final t5Projection =
      _chromaTextProjection(headers[diffusion]) ??
      _pixArtTextProjection(headers[diffusion]);
  if (t5Projection != null) {
    final textRoles = const [
      ImageModelRole.t5xxl,
      ImageModelRole.llm,
      ImageModelRole.checkpoint,
      ImageModelRole.clipL,
      ImageModelRole.clipG,
    ].where(roles.containsKey).toList();
    // Native can merge tensors from several text sources. A single file
    // lets us prove the width without interpreting that merge.
    if (textRoles.length == 1) {
      final role = textRoles.first;
      final index = roles[role]!;
      final header = await _completeImageModelHeader(
        headers[role],
        files[index].read,
      );
      final actual = header == null ? null : _chromaT5Width(header, role);
      if (actual != null && actual != t5Projection.width) {
        throw LlamaModelException(
          'The ${role.name} text encoder (${describeImageModelFile(index)}) '
          'has width $actual, but this ${t5Projection.family} model requires '
          'width ${t5Projection.width}. Use a T5 encoder that fits this model.',
        );
      }
    }
  }
  final flux2 = _flux2Latents(headers[diffusion]);
  final ernie = flux2 == null ? _ernieImageLatents(headers[diffusion]) : null;
  final qwen21 = flux2 == null && ernie == null
      ? _qwenImage21Latents(headers[diffusion])
      : null;
  final diffusionChannels =
      flux2?.latentChannels ??
      ernie?.latentChannels ??
      qwen21 ??
      latents[diffusion];
  if (diffusionChannels != null) {
    // For FLUX.2, ERNIE-Image and Qwen Image 2.1, the TAESD replaces the full VAE.
    final usesTaesd =
        (flux2 != null || ernie != null || qwen21 != null) &&
        roles.containsKey(ImageModelRole.taesd);
    for (final decoder in const [ImageModelRole.vae, ImageModelRole.taesd]) {
      if (usesTaesd && decoder == ImageModelRole.vae) continue;
      final channels = latents[decoder];
      if (channels != null && channels != diffusionChannels) {
        throw LlamaModelException(
          'The ${decoder.name} file '
          '(${describeImageModelFile(roles[decoder]!)}) decodes '
          '$channels-channel latents, but the diffusion weights '
          '(${describeImageModelFile(roles[diffusion]!)}) produce '
          '$diffusionChannels-channel latents. Use the decoder made for this '
          'model family.',
        );
      }
    }
  }
  return ImageModelAssignment(
    roles,
    vaeTilingDecoderVerified:
        latents[ImageModelRole.checkpoint] == 4 &&
        (roles.containsKey(ImageModelRole.taesd)
            ? latents[ImageModelRole.taesd] == 4
            : embeddedFullVae),
    decodesWithTinyAutoencoder:
        roles.containsKey(ImageModelRole.taesd) || embeddedTinyAutoencoder,
    controlNetRecipeVerified:
        roles.length == 2 &&
        roles.containsKey(ImageModelRole.checkpoint) &&
        roles.containsKey(ImageModelRole.controlNet) &&
        latents[ImageModelRole.checkpoint] == 4 &&
        embeddedFullVae &&
        !embeddedTinyAutoencoder &&
        contextWidths[ImageModelRole.checkpoint] == 768 &&
        contextWidths[ImageModelRole.controlNet] == 768 &&
        controlHintChannels == 3,
    ipAdapterPlus: ipAdapterPlus,
    ipAdapterRecipeVerified:
        hasAdapter &&
        roles.length == 3 &&
        latents[ImageModelRole.checkpoint] == 4 &&
        embeddedFullVae &&
        !embeddedTinyAutoencoder &&
        contextWidths[ImageModelRole.checkpoint] == 768,
    sdxlUnionControlNetTypeCount: roles.length == 2 && sdxlBase
        ? unionTypes
        : null,
    fluxKontextRecipeVerified:
        roles.length == 4 &&
        roles.containsKey(ImageModelRole.clipL) &&
        roles.containsKey(ImageModelRole.t5xxl) &&
        fluxGuidanceTransformer &&
        latents[ImageModelRole.diffusionModel] == 16 &&
        latents[ImageModelRole.vae] == 16,
    flux2KleinReferenceEditingRecipeVerified:
        roles.length == 3 &&
        diffusion == ImageModelRole.diffusionModel &&
        flux2?.latentChannels == 32 &&
        llmProjection == (family: 'FLUX.2 klein', width: 2560) &&
        llmWidthVerified &&
        flux2StandardVae,
  );
}

ImageModelRole _detectedRole(
  ImageModelFileClassification classification,
  String name,
) {
  final role = classification.role;
  if (role != null) {
    return role;
  }
  final what = switch (classification.kind) {
    ImageModelFileKind.lora =>
      'a LoRA adapter, which loads through ImageGenerationModel.loras, '
          'not as a component',
    ImageModelFileKind.upscaler =>
      'an upscaler, which image generation does '
          'not load',
    ImageModelFileKind.visionEncoder =>
      'a vision encoder or projector, used '
          'only for image editing, which image generation does not support',
    ImageModelFileKind.decoderOnlyTaesd =>
      'a decoder-only tiny autoencoder, '
          'which the runtime rejects; use the full TAESD file '
          '(diffusion_pytorch_model.safetensors)',
    ImageModelFileKind.component || ImageModelFileKind.unknown =>
      'not a known image-model file (${classification.signals}). If it is '
          'one, pass it as ImageModelComponent(source, role: ...)',
  };
  throw LlamaModelException('${_capitalized(name)} is $what.');
}

String _capitalized(String text) =>
    text.isEmpty ? text : text[0].toUpperCase() + text.substring(1);
