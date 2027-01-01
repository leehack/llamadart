import 'dart:convert';
import 'dart:typed_data';

/// A tensor in a header-only fixture: its name and stored shape (GGUF lists
/// the innermost dimension first, safetensors the outermost).
typedef FixtureTensor = (String name, List<int> shape);

/// The header of a GGUF file holding [metadata] (string, int, bool,
/// `List<String>`, [GgufU64] or [GgufArray] values) and [tensors], without
/// tensor data.
Uint8List ggufHeader({
  Map<String, Object> metadata = const {},
  List<FixtureTensor> tensors = const [],
  int tensorType = 0,
}) {
  final out = BytesBuilder();
  void u32(int value) => out.add(
    (ByteData(4)..setUint32(0, value, Endian.little)).buffer.asUint8List(),
  );
  void u64(int value) => out.add(_uint64Bytes(value));
  void string(String value) {
    final bytes = utf8.encode(value);
    u64(bytes.length);
    out.add(bytes);
  }

  out.add(ascii.encode('GGUF'));
  u32(3);
  u64(tensors.length);
  u64(metadata.length);
  for (final MapEntry(:key, :value) in metadata.entries) {
    string(key);
    switch (value) {
      case String():
        u32(8);
        string(value);
      case bool():
        u32(7);
        out.addByte(value ? 1 : 0);
      case int():
        u32(4);
        u32(value);
      case List<String>():
        u32(9);
        u32(8);
        u64(value.length);
        value.forEach(string);
      case GgufU64(:final value):
        u32(10);
        u64(value);
      case GgufArray(:final itemType, :final count, :final itemBytes):
        u32(9);
        u32(itemType);
        u64(count);
        out.add(Uint8List(itemBytes));
      default:
        throw ArgumentError.value(value, key);
    }
  }
  for (final (name, shape) in tensors) {
    string(name);
    u32(shape.length);
    shape.forEach(u64);
    u32(tensorType);
    u64(0);
  }
  return out.takeBytes();
}

/// A GGUF `uint64` metadata value.
final class GgufU64 {
  /// Creates a value.
  const GgufU64(this.value);

  /// The value.
  final int value;
}

/// A GGUF array of [count] items of scalar [itemType], declared with only
/// [itemBytes] bytes of data after it.
final class GgufArray {
  /// Creates an array declaration.
  const GgufArray(this.itemType, this.count, {this.itemBytes = 0});

  /// GGUF value type of the items, such as 0 for `uint8`.
  final int itemType;

  /// Declared item count.
  final int count;

  /// Bytes of item data actually written.
  final int itemBytes;
}

/// The header of a safetensors file holding [tensors], followed by
/// [dataBytes] zero bytes of tensor data.
Uint8List safetensorsHeader(
  List<FixtureTensor> tensors, {
  Map<String, String>? metadata,
  int dataBytes = 0,
  String dtype = 'F16',
  Map<String, String> dtypes = const {},
}) {
  final header = utf8.encode(
    jsonEncode(<String, Object?>{
      '__metadata__': ?metadata,
      for (final (name, shape) in tensors)
        name: {
          'dtype': dtypes[name] ?? dtype,
          'shape': shape,
          'data_offsets': [0, 0],
        },
    }),
  );
  return Uint8List.fromList([
    ..._uint64Bytes(header.length),
    ...header,
    ...Uint8List(dataBytes),
  ]);
}

/// [value] as 8 little-endian bytes, written as two 32-bit halves because
/// dart2js has no 64-bit accessors.
Uint8List _uint64Bytes(int value) =>
    (ByteData(8)
          ..setUint32(0, value % 0x100000000, Endian.little)
          ..setUint32(4, value ~/ 0x100000000, Endian.little))
        .buffer
        .asUint8List();

/// Header-only fixtures named after the files their tensor names and shapes
/// come from.
abstract final class ImageModelHeaders {
  static Uint8List ipAdapter({
    int width = 768,
    int projection = 1024,
    String dtype = 'F16',
    String? variantTensor,
    bool gguf = false,
  }) {
    final tensors = [
      ('image_proj.proj.weight', [4 * width, projection]),
      ('image_proj.proj.bias', [4 * width]),
      ('image_proj.norm.weight', [width]),
      ('image_proj.norm.bias', [width]),
      ('ip_adapter.1.to_k_ip.weight', [320, width]),
      ('ip_adapter.1.to_v_ip.weight', [320, width]),
      if (variantTensor != null) (variantTensor, [1, 1]),
    ];
    return gguf
        ? ggufHeader(
            tensors: [
              for (final (name, shape) in tensors)
                (name, shape.reversed.toList()),
            ],
            tensorType: 1,
          )
        : safetensorsHeader(tensors, dtype: dtype);
  }

  static Uint8List ipAdapterPlus({
    int dim = 768,
    int width = 768,
    int hidden = 1280,
    List<int> layers = const [0],
    String dtype = 'F16',
    List<int>? ggufLatents,
    Map<String, List<int>?> shapes = const {},
  }) {
    final tensors = <String, List<int>?>{
      'latents': [1, 16, dim],
      'proj_in.weight': [dim, hidden],
      'proj_in.bias': [dim],
      'proj_out.weight': [width, dim],
      'proj_out.bias': [width],
      'norm_out.weight': [width],
      'norm_out.bias': [width],
      for (final layer in layers) ...{
        for (final norm in ['0.norm1', '0.norm2', '1.0']) ...{
          'layers.$layer.$norm.weight': [dim],
          'layers.$layer.$norm.bias': [dim],
        },
        'layers.$layer.0.to_q.weight': [dim, dim],
        'layers.$layer.0.to_kv.weight': [2 * dim, dim],
        'layers.$layer.0.to_out.weight': [dim, dim],
        'layers.$layer.1.1.weight': [4 * dim, dim],
        'layers.$layer.1.3.weight': [dim, 4 * dim],
      },
      ...shapes,
    };
    final weights = [
      for (final MapEntry(key: name, :value) in tensors.entries)
        if (value != null) ('image_proj.$name', value),
      ('ip_adapter.1.to_k_ip.weight', [320, width]),
      ('ip_adapter.1.to_v_ip.weight', [320, width]),
    ];
    return ggufLatents == null
        ? safetensorsHeader(weights, dtype: dtype)
        : ggufHeader(
            tensors: [
              for (final (name, shape) in weights)
                (
                  name,
                  name == 'image_proj.latents'
                      ? ggufLatents
                      : shape.reversed.toList(),
                ),
            ],
            tensorType: 1,
          );
  }

  static Uint8List clipVision({
    int projection = 1024,
    int hidden = 1280,
    String dtype = 'F16',
  }) => safetensorsHeader([
    ('visual_projection.weight', [projection, hidden]),
    ('vision_model.embeddings.patch_embedding.weight', [hidden, 3, 14, 14]),
    ('vision_model.encoder.layers.0.layer_norm1.weight', [hidden]),
  ], dtype: dtype);

  /// SDXS-512 GGUF: a checkpoint whose embedded decoder is a tiny
  /// autoencoder.
  static final Uint8List sdxsCheckpoint = ggufHeader(
    tensorType: 1,
    tensors: [
      ('model.diffusion_model.input_blocks.0.0.weight', [3, 3, 4, 320]),
      ('model.diffusion_model.out.2.weight', [3, 3, 320, 4]),
      ('first_stage_model.decoder.layers.0.weight', [3, 3, 4, 64]),
      (
        'cond_stage_model.transformer.text_model.final_layer_norm.weight',
        [768],
      ),
    ],
  );

  /// SD-Turbo GGUF: a checkpoint with a full VAE.
  static final Uint8List sdTurboCheckpoint = ggufHeader(
    tensorType: 1,
    tensors: [
      ('model.diffusion_model.input_blocks.0.0.weight', [3, 3, 4, 320]),
      ('model.diffusion_model.out.2.weight', [3, 3, 320, 4]),
      ('first_stage_model.decoder.conv_in.weight', [3, 3, 4, 512]),
      ('first_stage_model.quant_conv.weight', [1, 1, 8, 8]),
      ('cond_stage_model.model.token_embedding.weight', [1024, 49408]),
    ],
  );

  /// SDXL-Lightning safetensors checkpoint.
  static final Uint8List sdxlCheckpoint = safetensorsHeader([
    ('model.diffusion_model.input_blocks.0.0.weight', [320, 4, 3, 3]),
    ('model.diffusion_model.out.2.weight', [4, 320, 3, 3]),
    ('first_stage_model.decoder.conv_in.weight', [512, 4, 3, 3]),
    (
      'conditioner.embedders.0.transformer.text_model.final_layer_norm.weight',
      [768],
    ),
  ]);

  /// Full checkpoint layout as in Animagine XL 3.1.
  static Uint8List sdxlBase({
    bool gguf = false,
    int inputChannels = 4,
    int adm = 2816,
    int context = 2048,
    bool originalOutput = true,
    bool middleBlock = true,
    bool outputBlock = true,
    bool includeClipL = true,
    bool includeClipG = true,
    bool convertedClip = false,
    int clipLWidth = 768,
  }) => _fromSafetensorsOrder(gguf, [
    (
      'model.diffusion_model.input_blocks.0.0.weight',
      [320, inputChannels, 3, 3],
    ),
    (
      'model.diffusion_model.${originalOutput ? 'out.2' : 'conv_out'}.weight',
      [4, 320, 3, 3],
    ),
    ('first_stage_model.decoder.conv_in.weight', [512, 4, 3, 3]),
    ('model.diffusion_model.label_emb.0.0.weight', [1280, adm]),
    (
      'model.diffusion_model.input_blocks.4.1.transformer_blocks.0.attn2.to_k.weight',
      [640, context],
    ),
    if (middleBlock)
      (
        'model.diffusion_model.middle_block.1.transformer_blocks.0.attn2.to_k.weight',
        [1280, context],
      ),
    if (outputBlock)
      (
        'model.diffusion_model.output_blocks.3.1.transformer_blocks.1.attn2.to_k.weight',
        [640, context],
      ),
    if (includeClipL)
      (
        convertedClip
            ? 'cond_stage_model.transformer.text_model.embeddings.token_embedding.weight'
            : 'conditioner.embedders.0.transformer.text_model.embeddings.token_embedding.weight',
        [49408, clipLWidth],
      ),
    if (includeClipG)
      (
        convertedClip
            ? 'cond_stage_model.1.transformer.text_model.embeddings.token_embedding.weight'
            : 'conditioner.embedders.1.model.token_embedding.weight',
        [49408, 1280],
      ),
  ]);

  /// xinsir's SDXL ControlNet Union tensor signatures.
  static Uint8List sdxlUnion({
    bool gguf = false,
    bool diffusers = true,
    String prefix = '',
    int types = 6,
    int? taskRows,
    int? controlWidth,
    bool fusionNorm = true,
    bool fusionProjection = true,
    bool union = true,
  }) => _fromSafetensorsOrder(gguf, [
    if (diffusers) ...[
      ('${prefix}controlnet_cond_embedding.conv_in.weight', [16, 3, 3, 3]),
      ('${prefix}controlnet_down_blocks.0.weight', [320, 320, 1, 1]),
      ('${prefix}controlnet_mid_block.weight', [1280, 1280, 1, 1]),
      ('${prefix}conv_in.weight', [320, 4, 3, 3]),
      ('${prefix}add_embedding.linear_1.weight', [1280, 2816]),
      (
        '${prefix}down_blocks.1.attentions.0.transformer_blocks.0.attn2.to_k.weight',
        [640, 2048],
      ),
    ] else ...[
      ('${prefix}input_hint_block.0.weight', [16, 3, 3, 3]),
      ('${prefix}zero_convs.0.0.weight', [320, 320, 1, 1]),
      ('${prefix}middle_block_out.0.weight', [1280, 1280, 1, 1]),
      ('${prefix}input_blocks.0.0.weight', [320, 4, 3, 3]),
      ('${prefix}label_emb.0.0.weight', [1280, 2816]),
      (
        '${prefix}input_blocks.4.1.transformer_blocks.0.attn2.to_k.weight',
        [640, 2048],
      ),
    ],
    if (union) ...[
      (
        '${prefix}control_add_embedding.linear_1.weight',
        [1280, controlWidth ?? types * 256],
      ),
      ('${prefix}control_add_embedding.linear_2.weight', [1280, 1280]),
      ('${prefix}task_embedding', [taskRows ?? types, 320]),
      ('${prefix}spatial_ch_projs.weight', [320, 320]),
      if (fusionNorm) ('${prefix}transformer_layes.0.ln_1.weight', [320]),
      if (fusionProjection)
        (
          '${prefix}transformer_layes.0.attn.in_proj${diffusers ? '_' : '.'}weight',
          [960, 320],
        ),
    ],
  ]);

  static Uint8List _fromSafetensorsOrder(
    bool gguf,
    List<FixtureTensor> tensors, {
    String dtype = 'F16',
    Map<String, Object> metadata = const {},
  }) => gguf
      ? ggufHeader(
          metadata: metadata,
          tensors: [
            for (final (name, shape) in tensors)
              (name, shape.reversed.toList()),
          ],
        )
      : safetensorsHeader(tensors, dtype: dtype);

  /// An SD 1.x inpainting checkpoint: its UNet takes 9 input channels
  /// (latents, masked image and mask) and outputs 4 latent channels.
  static final Uint8List inpaintingCheckpoint = safetensorsHeader([
    ('model.diffusion_model.input_blocks.0.0.weight', [320, 9, 3, 3]),
    ('model.diffusion_model.out.2.weight', [4, 320, 3, 3]),
    ('first_stage_model.decoder.conv_in.weight', [512, 4, 3, 3]),
    ('cond_stage_model.transformer.text_model.final_layer_norm.weight', [768]),
  ]);

  /// A diffusion transformer whose final layer outputs 128 values per
  /// patch, which the 2x2-patch channel guess does not cover.
  static final Uint8List wideTransformer = ggufHeader(
    tensors: [
      ('double_blocks.0.img_attn.qkv.weight', [3072, 9216]),
      ('final_layer.linear.bias', [128]),
    ],
  );

  /// SD 3.5 Large Turbo GGUF diffusion transformer (16 latent channels).
  static final Uint8List sd35Diffusion = ggufHeader(
    tensors: [
      ('joint_blocks.0.context_block.attn.qkv.weight', [2432, 7296]),
      ('x_embedder.proj.weight', [2, 2, 16, 2432]),
      ('final_layer.linear.bias', [64]),
    ],
  );

  /// FLUX.1-schnell GGUF diffusion transformer (16 latent channels).
  static final Uint8List fluxDiffusion = ggufHeader(
    tensors: [
      ('double_blocks.0.img_attn.qkv.weight', [3072, 9216]),
      ('img_in.weight', [64, 3072]),
      ('final_layer.linear.bias', [64]),
    ],
  );

  /// Chroma diffusion header in the original transformer layout.
  static Uint8List chromaDiffusion({
    bool gguf = true,
    String prefix = '',
    String dtype = 'F16',
    bool radiance = false,
    bool flux2 = false,
    List<FixtureTensor> embedded = const [],
  }) {
    final tensors = <FixtureTensor>[
      ('${prefix}double_blocks.0.img_attn.qkv.weight', [3072, 9216]),
      ('${prefix}distilled_guidance_layer.in_proj.weight', [64, 5120]),
      ('${prefix}txt_in.weight', [4096, 3072]),
      if (!radiance) ('${prefix}final_layer.linear.bias', [64]),
      if (radiance) ('${prefix}nerf_final_layer_conv.weight', [64, 16]),
      if (flux2)
        ('${prefix}double_stream_modulation_img.lin.weight', [3072, 3072]),
      ...embedded,
    ];
    return gguf
        ? ggufHeader(tensors: tensors)
        : safetensorsHeader([
            for (final (name, shape) in tensors)
              (name, shape.reversed.toList()),
          ], dtype: dtype);
  }

  /// PixArt transformer tensors in the Diffusers or original layout, with
  /// shapes in GGUF axis order.
  static Uint8List pixArtDiffusion({
    bool gguf = true,
    bool original = false,
    String prefix = '',
    String dtype = 'F16',
    bool ltxAudio = false,
    bool patchEmbed = true,
    List<FixtureTensor> embedded = const [],
  }) {
    final tensors = <FixtureTensor>[
      if (original) ...[
        ('${prefix}x_embedder.proj.weight', [2, 2, 4, 1152]),
        ('${prefix}t_block.1.weight', [1152, 6912]),
        ('${prefix}y_embedder.y_proj.fc1.weight', [4096, 1152]),
        ('${prefix}blocks.0.attn.qkv.weight', [1152, 3456]),
        ('${prefix}final_layer.linear.bias', [32]),
      ] else ...[
        ('${prefix}adaln_single.emb.timestep_embedder.linear_1.bias', [1152]),
        if (patchEmbed) ('${prefix}pos_embed.proj.weight', [2, 2, 4, 1152]),
        ('${prefix}adaln_single.linear.weight', [1152, 6912]),
        ('${prefix}caption_projection.linear_1.weight', [4096, 1152]),
        ('${prefix}transformer_blocks.0.attn1.to_q.weight', [1152, 1152]),
        ('${prefix}proj_out.bias', [32]),
      ],
      if (ltxAudio) ('${prefix}audio_patchify_proj.weight', [128, 2048]),
      ...embedded,
    ];
    return gguf
        ? ggufHeader(tensors: tensors)
        : safetensorsHeader([
            for (final (name, shape) in tensors)
              (name, shape.reversed.toList()),
          ], dtype: dtype);
  }

  /// First gated T5 projection in GGUF or Safetensors axis order; with
  /// [withDecoder], every tensor name pattern of a full `flan-t5-small` file
  /// or its GGUF equivalents.
  static Uint8List t5Encoder(
    int width, {
    bool gguf = true,
    String prefix = '',
    String dtype = 'F16',
    bool withDecoder = false,
  }) {
    final square = [width, width];
    final feedForwardIn = [10240, width];
    final embedding = [32128, width];
    final List<FixtureTensor> tensors;
    if (gguf) {
      List<FixtureTensor> block(String stack, List<String> attentions) => [
        for (final attention in attentions)
          for (final part in ['q', 'k', 'v', 'o', 'rel_b', 'norm'])
            ('$stack.blk.0.${attention}_$part.weight', square),
        for (final part in ['up', 'down', 'norm'])
          ('$stack.blk.0.ffn_$part.weight', feedForwardIn),
      ];
      tensors = [
        ('enc.blk.0.ffn_gate.weight', feedForwardIn),
        if (withDecoder) ...[
          ('token_embd.weight', embedding),
          ('output.weight', embedding),
          ...block('enc', ['attn']),
          ('enc.output_norm.weight', [width]),
          ('dec.blk.0.ffn_gate.weight', feedForwardIn),
          ...block('dec', ['attn', 'cross_attn']),
          ('dec.output_norm.weight', [width]),
          ('encoder.blk.0.attn_q.weight', square),
          ('encoder.output_norm.weight', [width]),
          ('decoder.output_norm.weight', [width]),
        ],
      ];
    } else {
      List<FixtureTensor> attention(String name) => [
        for (final part in ['q', 'k', 'v', 'o']) ('$name.$part.weight', square),
      ];
      tensors = [
        ('encoder.block.0.layer.1.DenseReluDense.wi_0.weight', feedForwardIn),
        if (withDecoder) ...[
          ('shared.weight', embedding),
          ('lm_head.weight', embedding),
          for (final stack in ['encoder', 'decoder']) ...[
            ('$stack.embed_tokens.weight', embedding),
            ...attention('$stack.block.0.layer.0.SelfAttention'),
            (
              '$stack.block.0.layer.0.SelfAttention.'
                  'relative_attention_bias.weight',
              [32, 8],
            ),
            ('$stack.block.0.layer.0.layer_norm.weight', [width]),
            ('$stack.final_layer_norm.weight', [width]),
          ],
          ('encoder.block.0.layer.1.DenseReluDense.wi_1.weight', feedForwardIn),
          ('encoder.block.0.layer.1.DenseReluDense.wi.weight', feedForwardIn),
          ('encoder.block.0.layer.1.DenseReluDense.wo.weight', [width, 10240]),
          ('encoder.block.0.layer.1.layer_norm.weight', [width]),
          ...attention('decoder.block.0.layer.1.EncDecAttention'),
          ('decoder.block.0.layer.1.layer_norm.weight', [width]),
          ('decoder.block.0.layer.2.DenseReluDense.wi_0.weight', feedForwardIn),
          ('decoder.block.0.layer.2.DenseReluDense.wi_1.weight', feedForwardIn),
          ('decoder.block.0.layer.2.DenseReluDense.wo.weight', [width, 10240]),
          ('decoder.block.0.layer.2.layer_norm.weight', [width]),
        ],
      ];
    }
    return _fromSafetensorsOrder(
      gguf,
      [for (final (name, shape) in tensors) ('$prefix$name', shape)],
      dtype: dtype,
      metadata: const {'general.architecture': 't5encoder'},
    );
  }

  /// FLUX.1-Kontext-dev GGUF diffusion transformer: the FLUX.1-schnell
  /// layout plus a guidance embedder.
  static final Uint8List fluxKontextDiffusion = ggufHeader(
    tensors: [
      ('double_blocks.0.img_attn.qkv.weight', [3072, 9216]),
      ('guidance_in.in_layer.weight', [256, 3072]),
      ('img_in.weight', [64, 3072]),
      ('final_layer.linear.bias', [64]),
    ],
  );

  /// FLUX.1-Fill-dev GGUF diffusion transformer: a guidance embedder and
  /// 384-wide patch input for the masked image and mask.
  static final Uint8List fluxFillDiffusion = ggufHeader(
    tensors: [
      ('double_blocks.0.img_attn.qkv.weight', [3072, 9216]),
      ('guidance_in.in_layer.weight', [256, 3072]),
      ('img_in.weight', [384, 3072]),
      ('final_layer.linear.bias', [64]),
    ],
  );

  /// Z-Image-Turbo GGUF diffusion transformer (16 latent channels).
  static final Uint8List zImageDiffusion = ggufHeader(
    tensors: [
      ('cap_embedder.1.weight', [2560, 3840]),
      ('layers.0.attention.qkv.weight', [3840, 11520]),
      ('final_layer.linear.bias', [64]),
    ],
  );

  /// FLUX `ae.safetensors` (16 latent channels).
  static final Uint8List fluxVae = safetensorsHeader([
    ('decoder.conv_in.weight', [512, 16, 3, 3]),
    ('encoder.conv_in.weight', [128, 3, 3, 3]),
  ]);

  /// The FLUX autoencoder as a GGUF (`pig_flux_vae_fp32-f16.gguf`): a 2D
  /// first decoder convolution with its bias.
  static final Uint8List fluxVaeGguf = ggufHeader(
    tensors: [
      ('decoder.conv_in.bias', [512]),
      ('decoder.conv_in.weight', [3, 3, 16, 512]),
      ('encoder.conv_in.weight', [3, 3, 3, 128]),
    ],
  );

  /// SDXL VAE (4 latent channels).
  static final Uint8List sdxlVae = safetensorsHeader([
    ('decoder.conv_in.weight', [512, 4, 3, 3]),
    ('encoder.conv_in.weight', [128, 3, 3, 3]),
    ('post_quant_conv.weight', [4, 4, 1, 1]),
  ]);

  /// Nucleus-Image Q5_1 GGUF diffusion transformer (16 latent channels in 2x2
  /// patches), with the tensors stable-diffusion.cpp detects the family by;
  /// its `proj_out` has no bias.
  static final Uint8List nucleusImageDiffusion = ggufHeader(
    tensors: [
      ('img_in.weight', [64, 2048]),
      ('proj_out.weight', [2048, 64]),
      ('time_text_embed.timestep_embedder.linear_1.weight', [2048, 8192]),
      ('transformer_blocks.0.img_mod.1.weight', [2048, 8192]),
      ('transformer_blocks.3.img_mlp.experts.gate_up_proj', [2688, 2048, 64]),
    ],
  );

  /// `Nucleus-Image-singlefile.safetensors`: the same transformer.
  static final Uint8List nucleusImageDiffusionSafetensors = safetensorsHeader([
    ('img_in.weight', [2048, 64]),
    ('proj_out.weight', [64, 2048]),
    ('time_text_embed.timestep_embedder.linear_1.weight', [8192, 2048]),
    ('transformer_blocks.0.img_mod.1.weight', [8192, 2048]),
    ('transformer_blocks.3.img_mlp.experts.gate_up_proj', [64, 2048, 2688]),
  ]);

  /// Qwen-Image 2.1 GGUF transformer: prefixed names, and a `proj_out` that
  /// outputs one value per latent channel (64), not 2x2 patches.
  static final Uint8List qwenImage21Diffusion = qwenImage21DiffusionHeader(
    prefix: 'model.diffusion_model.',
    includeInLayer: false,
  );

  /// Qwen Image 2.1 transformer, including the encoder-width projection.
  static Uint8List qwenImage21DiffusionHeader({
    bool gguf = true,
    String prefix = '',
    int textWidth = 4096,
    int outChannels = 64,
    int inChannels = 64,
    String dtype = 'BF16',
    bool includeInLayer = true,
    int? embeddedEncoderWidth,
  }) => _fromSafetensorsOrder(gguf, [
    ('${prefix}img_in.weight', [4096, inChannels]),
    ('${prefix}proj_out.weight', [outChannels, 4096]),
    ('${prefix}time_text_embed.timestep_embedder.linear_1.weight', [4096, 256]),
    ('${prefix}txt_in.text_norm.weight', [textWidth]),
    if (includeInLayer) ('${prefix}txt_in.in_layer.weight', [4096, textWidth]),
    ('${prefix}transformer_blocks.0.img_mlp.gate_up.weight', [24576, 4096]),
    ..._embeddedEncoder(embeddedEncoderWidth),
  ], dtype: dtype);

  /// `qwen_image_vae.safetensors`, also the Wan 2.1 VAE layout (16 latent
  /// channels): its first decoder convolution is 3D.
  static final Uint8List qwenImageVae = safetensorsHeader([
    ('conv2.weight', [16, 16, 1, 1, 1]),
    ('decoder.conv1.bias', [384]),
    ('decoder.conv1.weight', [384, 16, 3, 3, 3]),
    ('encoder.conv1.weight', [96, 3, 3, 3, 3]),
  ]);

  /// The Qwen-Image VAE as a GGUF that keeps five dimensions
  /// (`pig_qwen_image_vae_fp32-f16.gguf`).
  static final Uint8List qwenImageVaeGguf = ggufHeader(
    tensors: [
      ('conv2.weight', [1, 1, 1, 16, 16]),
      ('decoder.conv1.bias', [384]),
      ('decoder.conv1.weight', [3, 3, 3, 16, 384]),
      ('encoder.conv1.weight', [3, 3, 3, 3, 96]),
    ],
  );

  /// The Qwen-Image VAE as stable-diffusion.cpp's converter writes it: the
  /// input and output channels folded into the fourth dimension.
  static final Uint8List qwenImageVaeFoldedGguf = ggufHeader(
    tensors: [
      ('conv2.weight', [1, 1, 1, 256]),
      ('decoder.conv1.bias', [384]),
      ('decoder.conv1.weight', [3, 3, 3, 6144]),
      ('encoder.conv1.weight', [3, 3, 3, 288]),
    ],
  );

  /// The Qwen-Image VAE in the Diffusers layout
  /// (`vae/diffusion_pytorch_model.safetensors`).
  static final Uint8List qwenImageVaeDiffusers = safetensorsHeader([
    ('decoder.conv_in.bias', [384]),
    ('decoder.conv_in.weight', [384, 16, 3, 3, 3]),
    ('encoder.conv_in.weight', [96, 3, 3, 3, 3]),
    ('post_quant_conv.weight', [16, 16, 1, 1, 1]),
  ]);

  /// `wan2.2_vae.safetensors` (48 latent channels).
  static final Uint8List wan22Vae = safetensorsHeader([
    ('conv2.weight', [48, 48, 1, 1, 1]),
    ('decoder.conv1.bias', [1024]),
    ('decoder.conv1.weight', [1024, 48, 3, 3, 3]),
    ('encoder.conv1.weight', [160, 12, 3, 3, 3]),
  ]);

  /// `qwen_image_2.1_vae_bf16.safetensors` (64 latent channels).
  static final Uint8List qwenImage21Vae = safetensorsHeader([
    ('conv2.weight', [64, 64, 1, 1, 1]),
    ('decoder.conv1.bias', [1152]),
    ('decoder.conv1.weight', [1152, 64, 1, 3, 3]),
    ('encoder.conv1.weight', [96, 4, 1, 3, 3]),
  ]);

  /// TAESD and TAESDXL (4 latent channels).
  static final Uint8List taesd = safetensorsHeader([
    ('decoder.layers.0.weight', [64, 4, 3, 3]),
    ('encoder.layers.0.weight', [64, 3, 3, 3]),
  ]);

  /// Qwen Image 2.1 tiny autoencoder (64 latent channels on decode).
  static final Uint8List taeqi21 = safetensorsHeader([
    ('decoder.layers.0.weight', [256, 64, 3, 3]),
    ('encoder.layers.0.weight', [256, 16, 3, 3]),
  ]);

  /// TAEF1 and TAESD3 (16 latent channels).
  static final Uint8List taef1 = safetensorsHeader([
    ('decoder.layers.0.weight', [64, 16, 3, 3]),
    ('encoder.layers.0.weight', [64, 3, 3, 3]),
  ]);

  /// `taesd_decoder.safetensors`: a decoder-only export.
  static final Uint8List decoderOnlyTaesd = safetensorsHeader([
    ('1.weight', [64, 4, 3, 3]),
    ('3.conv.0.weight', [64, 64, 3, 3]),
  ]);

  /// CLIP-L GGUF text encoder.
  static final Uint8List clipL = ggufHeader(
    tensors: [
      ('text_model.embeddings.token_embedding.weight', [768, 49408]),
    ],
  );

  /// CLIP-G GGUF text encoder.
  static final Uint8List clipG = ggufHeader(
    tensors: [
      ('text_model.embeddings.token_embedding.weight', [1280, 49408]),
    ],
  );

  /// T5-XXL GGUF encoder.
  static final Uint8List t5xxl = ggufHeader(
    tensors: [
      ('encoder.block.0.layer.0.SelfAttention.q.weight', [4096, 4096]),
      ('shared.weight', [4096, 32128]),
    ],
  );

  /// Qwen3 GGUF: `general.architecture` comes before a large tokenizer.
  static final Uint8List qwen3Llm = ggufHeader(
    metadata: {
      'general.architecture': 'qwen3',
      'tokenizer.ggml.tokens': List<String>.filled(50000, 'token'),
    },
    tensors: [
      ('token_embd.weight', [2560, 151936]),
      ('blk.0.attn_q.weight', [2560, 4096]),
    ],
  );

  /// FLUX.2 transformer tensor shapes in either supported axis order, under
  /// the original or [diffusers] tensor names.
  static Uint8List flux2Diffusion({
    bool gguf = true,
    bool dev = false,
    bool sefi = false,
    bool diffusers = false,
    int contextWidth = 7680,
    String prefix = '',
    String dtype = 'F16',
    int? embeddedEncoderWidth,
    bool includeOutputProjection = true,
  }) {
    final hidden = contextWidth == 7680 ? 3072 : 4096;
    return _fromSafetensorsOrder(gguf, [
      ('${prefix}double_blocks.0.img_attn.qkv.weight', [3 * hidden, hidden]),
      (
        '${prefix}double_stream_modulation_img.lin.weight',
        [6 * hidden, hidden],
      ),
      (
        '$prefix${diffusers ? 'context_embedder' : 'txt_in'}.weight',
        [hidden, contextWidth],
      ),
      if (includeOutputProjection)
        (
          '$prefix${diffusers ? 'proj_out' : 'final_layer.linear'}.weight',
          [sefi ? 144 : 128, hidden],
        ),
      if (dev)
        (
          '$prefix${diffusers ? 'single_transformer_blocks.47.attn.to_q' : 'single_blocks.47.linear1'}.weight',
          [7 * hidden, hidden],
        ),
      if (sefi)
        (
          '${prefix}dual_time_embed.semantic_embedder.linear_1.weight',
          [hidden, 16],
        ),
      ..._embeddedEncoder(embeddedEncoderWidth),
    ], dtype: dtype);
  }

  static List<FixtureTensor> _embeddedEncoder(int? width) => [
    if (width != null) ...[
      ('text_encoders.llm.model.embed_tokens.weight', [151936, width]),
      ('first_stage_model.decoder.conv_in.weight', [512, 32, 3, 3]),
    ],
  ];

  static Uint8List ernieImageDiffusionHeader({
    bool gguf = true,
    String prefix = '',
    int textWidth = 3072,
    int outChannels = 128,
    int patchSize = 1,
    String dtype = 'BF16',
    int? embeddedEncoderWidth,
    bool includeXEmbedder = true,
  }) => _fromSafetensorsOrder(
    gguf,
    [
      ('${prefix}layers.0.adaLN_sa_ln.weight', [4096]),
      ('${prefix}text_proj.weight', [4096, textWidth]),
      if (includeXEmbedder)
        ('${prefix}x_embedder.proj.weight', [4096, 128, patchSize, patchSize]),
      ('${prefix}final_linear.weight', [outChannels, 4096]),
      ('${prefix}final_linear.bias', [outChannels]),
      ..._embeddedEncoder(embeddedEncoderWidth),
    ],
    dtype: dtype,
    metadata: {'general.architecture': 'wan'},
  );

  static Uint8List ministral3TextEncoder(int width, {bool gguf = true}) =>
      _fromSafetensorsOrder(
        gguf,
        gguf
            ? [
                ('token_embd.weight', [131072, width]),
              ]
            : [
                ('model.embed_tokens.weight', [131072, width]),
                ('model.layers.0.self_attn.q_proj.weight', [4096, width]),
              ],
        dtype: 'BF16',
        metadata: {
          'general.architecture': 'mistral3',
          'mistral3.block_count': 26,
        },
      );

  /// Z-Image or Z-Image [l2p] transformer; [llada] and [mingConnector] add
  /// the names of the families that share its caption embedder.
  static Uint8List zImageDiffusionHeader({
    bool gguf = true,
    String prefix = '',
    String dtype = 'F16',
    int capWidth = 2560,
    bool l2p = false,
    bool xPadToken = true,
    bool llada = false,
    bool mingConnector = false,
    int? embeddedEncoderWidth,
  }) => _fromSafetensorsOrder(gguf, [
    ('${prefix}cap_embedder.0.weight', [capWidth]),
    ('${prefix}cap_embedder.1.weight', [3840, capWidth]),
    ('${prefix}layers.0.attention.qkv.weight', [11520, 3840]),
    ('${prefix}final_layer.linear.bias', [64]),
    if (xPadToken) ('${prefix}x_pad_token', [1, 3840]),
    if (l2p) ('${prefix}local_decoder.out_conv.weight', [3, 64, 3, 3]),
    if (llada) ('${prefix}sigvq_embedder.1.weight', [3840, 1152]),
    if (mingConnector)
      (
        'text_encoders.llm.connector.layers.0.self_attn.q_proj.weight',
        [2560, 2560],
      ),
    ..._embeddedEncoder(embeddedEncoderWidth),
  ], dtype: dtype);

  /// Qwen-Image or Qwen-Image [layered] transformer; [qwen21] and [lens] add
  /// the names of the families that share its modulation layer, as does a
  /// 128-wide [imgInWidth] (Mage-Flow).
  static Uint8List qwenImageDiffusionHeader({
    bool gguf = true,
    String prefix = '',
    String dtype = 'F16',
    int textWidth = 3584,
    int? imgInWidth = 64,
    bool layered = false,
    bool qwen21 = false,
    bool lens = false,
    int? embeddedEncoderWidth,
  }) => _fromSafetensorsOrder(gguf, [
    if (imgInWidth != null) ('${prefix}img_in.weight', [3072, imgInWidth]),
    ('${prefix}txt_in.weight', [3072, textWidth]),
    ('${prefix}txt_norm.weight', [textWidth]),
    ('${prefix}transformer_blocks.0.img_mod.1.weight', [18432, 3072]),
    if (layered)
      ('${prefix}time_text_embed.addition_t_embedding.weight', [2, 3072]),
    if (qwen21) ('${prefix}txt_in.text_norm.weight', [textWidth]),
    if (lens) ...[
      ('${prefix}transformer_blocks.0.attn.norm_added_q.weight', [128]),
      ('${prefix}transformer_blocks.0.img_mlp.w1.weight', [8192, 3072]),
    ],
    ..._embeddedEncoder(embeddedEncoderWidth),
  ], dtype: dtype);

  /// [nucleusImageDiffusion] with its text normalization, which sets the
  /// encoder width.
  static Uint8List nucleusImageDiffusionHeader({
    bool gguf = true,
    String prefix = '',
    String dtype = 'F16',
    int textWidth = 4096,
    bool includeTxtNorm = true,
    int? embeddedEncoderWidth,
  }) => _fromSafetensorsOrder(gguf, [
    ('${prefix}img_in.weight', [2048, 64]),
    ('${prefix}proj_out.weight', [64, 2048]),
    (
      '${prefix}time_text_embed.timestep_embedder.linear_1.weight',
      [8192, 2048],
    ),
    ('${prefix}transformer_blocks.0.img_mod.1.weight', [8192, 2048]),
    (
      '${prefix}transformer_blocks.3.img_mlp.experts.gate_up_proj',
      [64, 2048, 2688],
    ),
    if (includeTxtNorm) ('${prefix}txt_norm.weight', [textWidth]),
    ..._embeddedEncoder(embeddedEncoderWidth),
  ], dtype: dtype);

  /// Standard or small-decoder FLUX.2 VAE.
  static Uint8List flux2Vae({bool smallDecoder = false, bool gguf = false}) =>
      _fromSafetensorsOrder(gguf, [
        ('encoder.conv_in.weight', [128, 3, 3, 3]),
        ('decoder.conv_in.weight', [smallDecoder ? 384 : 512, 32, 3, 3]),
      ]);

  /// `pxyllvr/qwen3vl_8b_int8_convrot` `qwen3vl_8b_int8_convrot.safetensors`:
  /// the embedding table and linear weights are `I8`.
  static final Uint8List qwen3Vl8bInt8Llm = safetensorsHeader(
    [
      ('model.embed_tokens.weight_scale', [151936, 1]),
      ('model.layers.0.self_attn.q_proj.weight_scale', [4096, 1]),
      ('model.layers.0.input_layernorm.weight', [4096]),
      ('model.norm.weight', [4096]),
      ('model.visual.blocks.0.attn.qkv.weight', [3456, 1152]),
      ('model.visual.merger.linear_fc2.weight', [4096, 4608]),
      ('model.visual.patch_embed.proj.weight', [1152, 3, 2, 16, 16]),
      ('model.visual.pos_embed.weight', [2304, 1152]),
      ('lm_head.weight', [151936, 4096]),
      ('model.embed_tokens.weight', [151936, 4096]),
      ('model.layers.0.self_attn.q_proj.weight', [4096, 4096]),
      ('model.embed_tokens.comfy_quant', [72]),
    ],
    dtype: 'BF16',
    dtypes: {
      'model.embed_tokens.weight_scale': 'F32',
      'model.layers.0.self_attn.q_proj.weight_scale': 'F32',
      'lm_head.weight': 'I8',
      'model.embed_tokens.weight': 'I8',
      'model.layers.0.self_attn.q_proj.weight': 'I8',
      'model.embed_tokens.comfy_quant': 'U8',
    },
  );

  /// Qwen3 encoder with the hidden width stored in its token table.
  static Uint8List flux2TextEncoder(
    int width, {
    bool gguf = true,
    int layers = 36,
    String dtype = 'F16',
  }) => gguf
      ? ggufHeader(
          metadata: {
            'general.architecture': 'qwen3',
            'qwen3.embedding_length': 2560,
            'qwen3.block_count': layers,
            'tokenizer.ggml.tokens': ['token'],
          },
          tensors: [
            ('token_embd.weight', [width, 151936]),
            ('blk.${layers - 1}.attn_q.weight', [width, 4096]),
          ],
        )
      : safetensorsHeader([
          ('model.embed_tokens.weight', [151936, width]),
          ('model.layers.${layers - 1}.self_attn.q_proj.weight', [4096, width]),
        ], dtype: dtype);

  /// A LoRA adapter for an SDXL UNet.
  static final Uint8List lora = safetensorsHeader([
    ('lora_unet_down_blocks_0_attentions_0_proj_in.lora_down.weight', [4, 320]),
    ('lora_unet_down_blocks_0_attentions_0_proj_in.lora_up.weight', [320, 4]),
  ]);

  /// A ControlNet.
  static final Uint8List controlNet = safetensorsHeader([
    ('control_model.input_hint_block.0.weight', [16, 3, 3, 3]),
    ('control_model.input_blocks.0.0.weight', [320, 4, 3, 3]),
  ]);

  /// An SD 1.x safetensors checkpoint with its full VAE. The cross-attention
  /// key of its first attention block takes a [contextWidth]-wide text
  /// context: 768 for SD 1.x, 1024 for SD 2.x.
  static Uint8List sd15Checkpoint({int contextWidth = 768}) =>
      safetensorsHeader([
        ('model.diffusion_model.input_blocks.0.0.weight', [320, 4, 3, 3]),
        (
          'model.diffusion_model.input_blocks.1.1.transformer_blocks.0.attn2.'
              'to_k.weight',
          [320, contextWidth],
        ),
        ('model.diffusion_model.out.2.weight', [4, 320, 3, 3]),
        ('first_stage_model.decoder.conv_in.weight', [512, 4, 3, 3]),
        (
          'cond_stage_model.transformer.text_model.final_layer_norm.weight',
          [768],
        ),
      ]);

  /// An SD 1.x ControlNet in the original (lllyasviel) layout, as in
  /// `control_v11p_sd15_canny`, with names under [prefix]; shapes follow
  /// stable-diffusion.cpp's `ControlNetBlock` for SD 1.x.
  static Uint8List sd15ControlNet({
    String prefix = 'control_model.',
    int contextWidth = 768,
    int hintChannels = 3,
    bool gguf = false,
  }) {
    final tensors = <FixtureTensor>[
      ('${prefix}input_hint_block.0.weight', [16, hintChannels, 3, 3]),
      ('${prefix}input_blocks.0.0.weight', [320, 4, 3, 3]),
      (
        '${prefix}input_blocks.1.1.transformer_blocks.0.attn2.to_k.weight',
        [320, contextWidth],
      ),
      ('${prefix}zero_convs.0.0.weight', [320, 320, 1, 1]),
      ('${prefix}middle_block_out.0.weight', [1280, 1280, 1, 1]),
    ];
    return gguf
        ? ggufHeader(
            tensors: [
              for (final (name, shape) in tensors)
                (name, shape.reversed.toList()),
            ],
          )
        : safetensorsHeader(tensors);
  }

  /// An SD 1.x ControlNet in the Diffusers layout, which stable-diffusion.cpp
  /// converts only for SDXL.
  static final Uint8List diffusersControlNet = safetensorsHeader([
    ('controlnet_cond_embedding.conv_in.weight', [16, 3, 3, 3]),
    (
      'down_blocks.0.attentions.0.transformer_blocks.0.attn2.to_k.weight',
      [320, 768],
    ),
    ('controlnet_down_blocks.0.weight', [320, 320, 1, 1]),
    ('controlnet_mid_block.weight', [1280, 1280, 1, 1]),
  ]);

  /// An ESRGAN upscaler.
  static final Uint8List upscaler = safetensorsHeader([
    ('conv_first.weight', [64, 3, 3, 3]),
    ('body.0.rdb1.conv1.weight', [32, 64, 3, 3]),
  ]);

  /// A llama.cpp multimodal projector GGUF.
  static final Uint8List mmproj = ggufHeader(
    metadata: {'general.architecture': 'clip', 'clip.has_vision_encoder': true},
    tensors: [
      ('v.blk.0.attn_q.weight', [1024, 1024]),
    ],
  );

  /// A safetensors file with no image-model tensor names.
  static final Uint8List unknown = safetensorsHeader([
    ('head.dense.weight', [768, 768]),
    ('head.out_proj.weight', [2, 768]),
  ]);

  /// The first bytes of a pickled `.ckpt` file.
  static final Uint8List pickle = Uint8List.fromList([
    0x80,
    0x02,
    0x7d,
    0x71,
    0x00,
    ...List<int>.filled(64, 0x58),
  ]);
}
