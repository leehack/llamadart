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
