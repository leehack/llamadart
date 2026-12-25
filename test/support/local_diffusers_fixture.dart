import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

const diffusersIndex = 'model_index.json';
const diffusersScheduler = 'scheduler/scheduler_config.json';
const diffusersUnet = 'unet/diffusion_pytorch_model.safetensors';
const diffusersVae = 'vae/diffusion_pytorch_model.safetensors';
const diffusersText = 'text_encoder/model.safetensors';
const diffusersFiles = [
  diffusersIndex,
  diffusersScheduler,
  ...diffusersWeights,
];
const diffusersWeights = [diffusersUnet, diffusersVae, diffusersText];

File diffusersFile(Directory root, String relative) =>
    File(p.join(root.path, relative));

String diffusersFp16(String name) =>
    name.replaceFirst('.safetensors', '.fp16.safetensors');

Future<void> useDiffusersFp16(Directory root, Iterable<String> paths) async {
  for (final path in paths) {
    await diffusersFile(
      root,
      path,
    ).rename(diffusersFile(root, diffusersFp16(path)).path);
  }
}

Future<void> writeDiffusersFixture(
  Directory root, {
  bool tiny = false,
  int textRows = 49408,
  int textWidth = 768,
  int unetWidth = 768,
  int unetChannels = 4,
  int unetOutputChannels = 4,
  bool pruned = false,
  bool? tinyVae,
  bool decoderOnly = false,
  Map<String, Object?> extraIndex = const {},
  Map<String, ({List<int> shape, String dtype})> extraUnet = const {},
}) async {
  final useTinyVae = tinyVae ?? tiny;
  await diffusersFile(root, diffusersIndex).writeAsString(
    jsonEncode({
      '_class_name': 'StableDiffusionPipeline',
      'unet': ['diffusers', 'UNet2DConditionModel'],
      'scheduler': ['diffusers', 'PNDMScheduler'],
      'text_encoder': ['transformers', 'CLIPTextModel'],
      'vae': ['diffusers', useTinyVae ? 'AutoencoderTiny' : 'AutoencoderKL'],
      ...extraIndex,
    }),
  );
  await writeDiffusersScheduler(root);
  await writeDiffusersWeights(root, diffusersUnet, {
    'conv_in.weight': (shape: [1, unetChannels, 1, 1], dtype: 'F32'),
    'conv_out.weight': (shape: [unetOutputChannels, 1, 1, 1], dtype: 'F16'),
    'down_blocks.0.attentions.0.transformer_blocks.0.attn2.to_k.weight': (
      shape: [1, unetWidth],
      dtype: 'F32',
    ),
    if (!tiny)
      'mid_block.resnets.1.conv1.weight': (shape: [1, 1, 1, 1], dtype: 'F32'),
    if (!tiny && !pruned)
      for (var block = 0; block < 4; block++) ...{
        'down_blocks.$block.resnets.1.conv2.weight': (
          shape: [1, 1, 1, 1],
          dtype: 'F16',
        ),
        'up_blocks.$block.resnets.2.conv2.weight': (
          shape: [1, 1, 1, 1],
          dtype: 'F16',
        ),
      },
    ...extraUnet,
  });
  await writeDiffusersWeights(root, diffusersVae, {
    if (useTinyVae) ...{
      'decoder.layers.0.weight': (shape: [1, 4, 1, 1], dtype: 'F32'),
      if (!decoderOnly)
        'encoder.layers.0.weight': (shape: [1, 3, 1, 1], dtype: 'F32'),
    } else
      'decoder.conv_in.weight': (shape: [1, 4, 1, 1], dtype: 'F32'),
  });
  await writeDiffusersWeights(root, diffusersText, {
    'text_model.embeddings.token_embedding.weight': (
      shape: [textRows, textWidth],
      dtype: 'F32',
    ),
    'text_model.encoder.layers.0.layer_norm1.weight': (
      shape: [textWidth],
      dtype: 'F32',
    ),
  });
}

Future<void> writeSd2DiffusersFixture(
  Directory root, {
  String predictionType = 'epsilon',
  int layers = 23,
  bool tinyVae = false,
  Map<String, List<int>?> unet = const {},
  Map<String, List<int>?> vae = const {},
  Map<String, List<int>?> text = const {},
  Map<String, Object?> index = const {},
}) async {
  await diffusersFile(root, diffusersIndex).writeAsString(
    jsonEncode({
      '_class_name': 'StableDiffusionPipeline',
      'unet': ['diffusers', 'UNet2DConditionModel'],
      'text_encoder': ['transformers', 'CLIPTextModel'],
      'vae': ['diffusers', tinyVae ? 'AutoencoderTiny' : 'AutoencoderKL'],
      ...index,
    }),
  );
  await writeDiffusersScheduler(root, {
    ...diffusersSchedulerConfig,
    'prediction_type': predictionType,
  });

  Future<void> weights(String file, Map<String, List<int>?> shapes) =>
      writeDiffusersWeights(root, file, {
        for (final MapEntry(key: name, value: shape) in shapes.entries)
          if (shape != null) name: (shape: shape, dtype: 'F16'),
      });
  await weights(diffusersUnet, {
    'conv_in.weight': [320, 4, 3, 3],
    'conv_out.weight': [4, 320, 3, 3],
    'time_embedding.linear_1.weight': [1280, 320],
    'mid_block.resnets.0.conv1.weight': [1, 1, 3, 3],
    'mid_block.resnets.1.conv1.weight': [1, 1, 3, 3],
    'down_blocks.0.attentions.0.proj_in.weight': [320, 320],
    'down_blocks.0.attentions.0.proj_out.weight': [320, 320],
    'down_blocks.0.attentions.0.transformer_blocks.0.attn2.to_k.weight': [
      320,
      1024,
    ],
    for (var block = 0; block < 4; block++) ...{
      'down_blocks.$block.resnets.1.conv2.weight': [1, 1, 3, 3],
      'up_blocks.$block.resnets.2.conv2.weight': [1, 1, 3, 3],
    },
    ...unet,
  });
  await weights(diffusersVae, {
    if (tinyVae) ...{
      'encoder.layers.0.weight': [1, 3, 1, 1],
      'decoder.layers.0.weight': [1, 4, 1, 1],
    } else ...{
      'decoder.conv_in.weight': [512, 4, 3, 3],
      'encoder.conv_in.weight': [128, 3, 3, 3],
      'quant_conv.weight': [8, 8, 1, 1],
      'post_quant_conv.weight': [4, 4, 1, 1],
    },
    ...vae,
  });
  await weights(diffusersText, {
    'text_model.embeddings.token_embedding.weight': [49408, 1024],
    'text_model.embeddings.position_embedding.weight': [77, 1024],
    'text_model.final_layer_norm.weight': [1024],
    for (var layer = 0; layer < layers; layer++)
      'text_model.encoder.layers.$layer.self_attn.q_proj.weight': [1024, 1024],
    ...text,
  });
}

const diffusersSchedulerConfig = <String, Object?>{
  '_class_name': 'PNDMScheduler',
  'beta_start': 0.00085,
  'beta_end': 0.012,
  'beta_schedule': 'scaled_linear',
};

Future<void> writeDiffusersScheduler(
  Directory root, [
  Map<String, Object?> config = diffusersSchedulerConfig,
]) async {
  final file = diffusersFile(root, diffusersScheduler);
  await file.parent.create(recursive: true);
  await file.writeAsString(jsonEncode(config));
}

Future<void> writeDiffusersWeights(
  Directory root,
  String relative,
  Map<String, ({List<int> shape, String dtype})> tensors,
) async {
  var offset = 0;
  final header = <String, Object>{};
  for (final MapEntry(key: name, value: tensor) in tensors.entries) {
    final elements = tensor.shape.fold(
      1,
      (product, dimension) => product * dimension,
    );
    final width = switch (tensor.dtype) {
      'I64' => 8,
      'F32' || 'I32' => 4,
      'F16' || 'BF16' => 2,
      _ => 1,
    };
    final end = offset + elements * width;
    header[name] = {
      'shape': tensor.shape,
      'dtype': tensor.dtype,
      'data_offsets': [offset, end],
    };
    offset = end;
  }
  await writeDiffusersRawWeights(root, relative, jsonEncode(header), offset);
}

Future<void> writeDiffusersRawWeights(
  Directory root,
  String relative,
  String header,
  int payloadBytes,
) async {
  final encoded = utf8.encode(header);
  final length = ByteData(8)..setUint64(0, encoded.length, Endian.little);
  final file = diffusersFile(root, relative);
  await file.parent.create(recursive: true);
  final output = await file.open(mode: FileMode.write);
  try {
    await output.writeFrom(length.buffer.asUint8List());
    await output.writeFrom(encoded);
    await output.truncate(8 + encoded.length + payloadBytes);
  } finally {
    await output.close();
  }
}

const diffusersText2 = 'text_encoder_2/model.safetensors';
const diffusersSdxlFiles = [...diffusersFiles, diffusersText2];

Future<void> writeSdxlDiffusersFixture(
  Directory root, {
  Map<String, Object?> index = const {},
  Map<String, List<int>?> unet = const {},
  Map<String, List<int>?> vae = const {},
  Map<String, List<int>?> text = const {},
  Map<String, List<int>?> text2 = const {},
}) async {
  await diffusersFile(root, diffusersIndex).writeAsString(
    jsonEncode({
      '_class_name': 'StableDiffusionXLPipeline',
      'unet': ['diffusers', 'UNet2DConditionModel'],
      'vae': ['diffusers', 'AutoencoderKL'],
      'text_encoder': ['transformers', 'CLIPTextModel'],
      'text_encoder_2': ['transformers', 'CLIPTextModelWithProjection'],
      ...index,
    }),
  );
  await writeDiffusersScheduler(root);

  Future<void> weights(String file, Map<String, List<int>?> shapes) =>
      writeDiffusersWeights(root, file, {
        for (final entry in shapes.entries)
          if (entry.value case final shape?)
            entry.key: (shape: shape, dtype: 'F16'),
      });

  await weights(diffusersUnet, {
    'conv_in.weight': [320, 4, 3, 3],
    'conv_out.weight': [4, 320, 3, 3],
    'time_embedding.linear_1.weight': [1280, 320],
    'add_embedding.linear_1.weight': [1280, 2816],
    'add_embedding.linear_2.weight': [1280, 1280],
    'mid_block.resnets.0.conv1.weight': [1, 1, 1, 1],
    'mid_block.resnets.1.conv1.weight': [1, 1, 1, 1],
    'mid_block.attentions.0.transformer_blocks.9.attn2.to_k.weight': [
      1280,
      2048,
    ],
    for (var block = 0; block < 3; block++) ...{
      for (var residual = 0; residual < 2; residual++)
        'down_blocks.$block.resnets.$residual.conv2.weight': [1, 1, 1, 1],
      for (var residual = 0; residual < 3; residual++)
        'up_blocks.$block.resnets.$residual.conv2.weight': [1, 1, 1, 1],
    },
    for (var attention = 0; attention < 2; attention++) ...{
      'down_blocks.1.attentions.$attention.transformer_blocks.1.attn2.to_k.weight':
          [640, 2048],
      'down_blocks.2.attentions.$attention.transformer_blocks.9.attn2.to_k.weight':
          [1280, 2048],
    },
    for (var attention = 0; attention < 3; attention++) ...{
      'up_blocks.0.attentions.$attention.transformer_blocks.9.attn2.to_k.weight':
          [1280, 2048],
      'up_blocks.1.attentions.$attention.transformer_blocks.1.attn2.to_k.weight':
          [640, 2048],
    },
    ...unet,
  });
  await weights(diffusersVae, {
    'decoder.conv_in.weight': [512, 4, 3, 3],
    'encoder.conv_in.weight': [128, 3, 3, 3],
    'quant_conv.weight': [8, 8, 1, 1],
    'post_quant_conv.weight': [4, 4, 1, 1],
    ...vae,
  });

  Map<String, List<int>> encoder(int width, int layers) => {
    'text_model.embeddings.token_embedding.weight': [49408, width],
    'text_model.embeddings.position_embedding.weight': [77, width],
    'text_model.final_layer_norm.weight': [width],
    for (var layer = 0; layer < layers; layer++)
      'text_model.encoder.layers.$layer.self_attn.q_proj.weight': [
        width,
        width,
      ],
  };
  await weights(diffusersText, {...encoder(768, 12), ...text});
  await weights(diffusersText2, {
    ...encoder(1280, 32),
    'text_projection.weight': [1280, 1280],
    ...text2,
  });
}
