import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/exceptions.dart';
import '../../core/image/image_generation_model.dart';
import '../../core/image/image_model_classifier.dart';
import '../../core/image/local_diffusers_model.dart';
import '../../core/image/strict_json_scanner.dart';
import '../../core/models/download/model_download_manager.dart';
import '../../core/models/model_load_options.dart';

const _maxConfigBytes = 64 * 1024;
const _maxComponentEntries = 256;
const _componentDirs = ['unet', 'vae', 'text_encoder'];
const _requiredFiles = [
  diffusersIndexPath,
  diffusersSchedulerPath,
  ...diffusersWeightPaths,
];
const _weightRoles = [
  ImageModelRole.diffusionModel,
  ImageModelRole.vae,
  ImageModelRole.clipL,
];
const _dtypeBytes = {
  'F32': 4,
  'F16': 2,
  'BF16': 2,
  'I64': 8,
  'I32': 4,
  'F8_E4M3': 1,
  'F8_E5M2': 1,
  'I8': 1,
};
const _checkpointPrefixes = [
  'model.diffusion_model.',
  'first_stage_model.',
  'cond_stage_model.',
  'unet.',
  'vae.',
  'te.',
];

typedef _FileIdentity = ({int size, DateTime modified, DateTime changed});

/// Validates the files the native loader will open, without making a copy.
Future<ResolvedLocalDiffusersDirectory> resolveLocalDiffusersDirectory(
  LocalDiffusersModel model, {
  required ModelLoadOptions options,
  ModelDownloadProgressCallback? onProgress,
}) async {
  void cancelled() {
    if (options.cancelToken?.isCancelled ?? false) {
      throw LlamaStateException('Local Diffusers loading was cancelled.');
    }
  }

  cancelled();
  if (options.sha256 != null ||
      options.cacheDirectory != null ||
      options.cachePolicy != ModelCachePolicy.preferCached ||
      options.bearerToken != null ||
      options.headers.isNotEmpty ||
      !options.resume ||
      options.maxRetries != 3) {
    throw LlamaUnsupportedException(
      'Local Diffusers directories accept only cancellation in ModelLoadOptions. '
      'Use the factory to supply per-file identities.',
    );
  }
  try {
    final input = model.source.path!;
    if (p.split(input).contains('..')) {
      throw LlamaModelException(
        'Use a Diffusers directory path without parent traversal.',
      );
    }
    final root = await _canonicalRoot(p.normalize(p.absolute(input)));
    final identities = await _inspectLayout(root, cancelled);
    final tinyVae = await _readIndex(
      root,
      identities[diffusersIndexPath]!.size,
    );
    await _checkScheduler(root, identities[diffusersSchedulerPath]!.size);
    final weights = <String, Map<String, List<int>>>{};
    for (final name in diffusersWeightPaths) {
      cancelled();
      weights[name] = await _readWeights(root, name, identities[name]!.size);
    }
    final tiny = _checkRecipe(
      weights[diffusersUnetPath]!,
      weights[diffusersVaePath]!,
      weights[diffusersTextEncoderPath]!,
      tinyVae: tinyVae,
    );
    final totalBytes = identities.values.fold(
      0,
      (total, identity) => total + identity.size,
    );
    final manifest = model.sha256;
    if (manifest == null) {
      onProgress?.call(
        ModelDownloadProgress(
          receivedBytes: totalBytes,
          totalBytes: totalBytes,
        ),
      );
    } else {
      var received = 0;
      final paths = _requiredFiles.toList()..sort();
      for (final name in paths) {
        cancelled();
        final start = received;
        final file = File(p.join(root, name));
        final chunks = file.openRead(0, identities[name]!.size).map((chunk) {
          cancelled();
          received += chunk.length;
          onProgress?.call(
            ModelDownloadProgress(
              receivedBytes: received,
              totalBytes: totalBytes,
            ),
          );
          cancelled();
          return chunk;
        });
        final digest = await sha256.bind(chunks).single;
        if (received - start != identities[name]!.size ||
            digest.toString() != manifest[name]) {
          throw LlamaModelException(
            'SHA-256 mismatch for the Diffusers file $name.',
          );
        }
      }
    }
    cancelled();
    return (
      path: root,
      weightBytes:
          totalBytes -
          identities[diffusersIndexPath]!.size -
          identities[diffusersSchedulerPath]!.size,
      expectedModelVersion: tiny ? 'SDXS (512-DS)' : 'SD 1.x',
      usesTinyAutoencoder: tiny,
      weightFiles: {
        for (final (i, name) in diffusersWeightPaths.indexed)
          _weightRoles[i]: (
            path: p.join(root, name),
            size: identities[name]!.size,
          ),
      },
      recheck: () async {
        cancelled();
        try {
          if (await _canonicalRoot(root) != root) {
            throw LlamaModelException(
              'The Diffusers directory changed after validation.',
            );
          }
          final current = await _inspectLayout(root, cancelled);
          for (final name in _requiredFiles) {
            final before = identities[name]!;
            final after = current[name]!;
            if (before.size != after.size) {
              throw _changedFile('size');
            }
            if (before.modified != after.modified) {
              throw _changedFile('modification time');
            }
            if (before.changed != after.changed) {
              throw _changedFile('change time');
            }
          }
        } on FileSystemException {
          throw LlamaModelException(
            'Cannot recheck the Diffusers files before loading.',
          );
        }
        cancelled();
      },
    );
  } on FileSystemException {
    throw LlamaModelException(
      'Cannot read the Diffusers directory or its required files.',
    );
  }
}

LlamaModelException _changedFile(String property) => LlamaModelException(
  'A Diffusers file changed after validation ($property).',
);

Future<String> _canonicalRoot(String path) async {
  if (await FileSystemEntity.type(path, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw LlamaModelException(
      'A Diffusers root must be a regular directory without a symbolic link.',
    );
  }
  return Directory(path).resolveSymbolicLinks();
}

Future<Map<String, _FileIdentity>> _inspectLayout(
  String root,
  void Function() cancelled,
) async {
  final ambiguous = await FileSystemEntity.type(
    p.join(root, 'model.safetensors.index.json'),
    followLinks: false,
  );
  if (ambiguous != FileSystemEntityType.notFound) {
    throw LlamaUnsupportedException(
      'A Diffusers directory cannot also contain a root checkpoint shard index.',
    );
  }
  for (final name in ['text_encoder_2', 'transformer']) {
    final type = await FileSystemEntity.type(
      p.join(root, name),
      followLinks: false,
    );
    if (type == FileSystemEntityType.link) {
      throw LlamaModelException(
        'A Diffusers component cannot be a symbolic link.',
      );
    }
    if (type != FileSystemEntityType.notFound) {
      throw LlamaUnsupportedException(
        'Diffusers $name components are unsupported.',
      );
    }
  }
  await _componentDirectory(root, 'scheduler');
  final identities = <String, _FileIdentity>{
    diffusersIndexPath: await _fileIdentity(root, diffusersIndexPath),
    diffusersSchedulerPath: await _fileIdentity(root, diffusersSchedulerPath),
  };
  for (final (index, directory) in _componentDirs.indexed) {
    cancelled();
    final component = await _componentDirectory(root, directory);
    var count = 0;
    var hasVariant = false;
    await for (final entry in component.list(followLinks: false)) {
      cancelled();
      if (++count > _maxComponentEntries) {
        throw LlamaUnsupportedException(
          'A Diffusers component has too many files to inspect.',
        );
      }
      final name = p.basename(entry.path).toLowerCase();
      if (name.endsWith('.index.json')) {
        throw LlamaUnsupportedException(
          'Sharded Diffusers $directory weights are unsupported.',
        );
      }
      hasVariant |=
          name.endsWith('.fp16.safetensors') ||
          name.endsWith('.bf16.safetensors') ||
          name.endsWith('.bin');
    }
    final name = diffusersWeightPaths[index];
    if (hasVariant &&
        await FileSystemEntity.type(p.join(root, name), followLinks: false) ==
            FileSystemEntityType.notFound) {
      throw LlamaUnsupportedException(
        'Diffusers requires canonical $directory Safetensors weights. '
        'Variant-only weights are unsupported.',
      );
    }
    identities[name] = await _fileIdentity(root, name);
  }
  return identities;
}

Future<Directory> _componentDirectory(String root, String name) async {
  final path = p.join(root, name);
  final directory = Directory(path);
  if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.directory ||
      await directory.resolveSymbolicLinks() != path) {
    throw LlamaModelException(
      'Diffusers requires a regular $name component directory.',
    );
  }
  return directory;
}

Future<_FileIdentity> _fileIdentity(String root, String name) async {
  final path = p.normalize(p.join(root, name));
  final file = File(path);
  if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file ||
      await file.resolveSymbolicLinks() != path) {
    throw LlamaModelException(
      'Diffusers requires a regular, confined $name file.',
    );
  }
  final stat = await file.stat();
  if (stat.type != FileSystemEntityType.file ||
      (!Platform.isWindows && stat.mode & 0xf000 != 0x8000)) {
    throw LlamaModelException('Diffusers requires a regular $name file.');
  }
  return (size: stat.size, modified: stat.modified, changed: stat.changed);
}

Future<Map<String, dynamic>> _readConfig(
  String root,
  String name,
  int size,
) async {
  if (size > _maxConfigBytes) {
    throw LlamaModelException('Diffusers $name exceeds 64 KiB.');
  }
  final file = await File(p.join(root, name)).open();
  try {
    final data = await file.read(size);
    if (data.length != size) {
      throw LlamaModelException('Diffusers $name is truncated.');
    }
    return _readJsonObject(data, name);
  } finally {
    await file.close();
  }
}

Future<void> _checkScheduler(String root, int size) async {
  final config = await _readConfig(root, diffusersSchedulerPath, size);
  final defaults = _schedulerClasses[config['_class_name']];
  if (defaults == null) {
    throw LlamaUnsupportedException(
      'Unsupported Diffusers scheduler class in _class_name.',
    );
  }

  // The native SD 1.x/SDXS directory route computes one CompVis epsilon schedule.
  final trainingSchedule = {
    'prediction_type': (fallback: 'epsilon', native: 'epsilon'),
    'beta_start': (fallback: defaults.betaStart, native: 0.00085),
    'beta_end': (fallback: defaults.betaEnd, native: 0.012),
    'beta_schedule': (fallback: 'linear', native: 'scaled_linear'),
    'num_train_timesteps': (fallback: 1000, native: 1000),
    'trained_betas': (fallback: null, native: null),
    'rescale_betas_zero_snr': (fallback: false, native: false),
  };
  for (final MapEntry(key: field, value: expected)
      in trainingSchedule.entries) {
    final value = config.containsKey(field) ? config[field] : expected.fallback;
    if (value != expected.native ||
        (field == 'num_train_timesteps' && value is! int)) {
      throw LlamaUnsupportedException(
        'Unsupported Diffusers scheduler $field for the native epsilon '
        'training schedule.',
      );
    }
  }
}

const _standardBetaEndpoints = (betaStart: 0.0001, betaEnd: 0.02);
const _sdBetaEndpoints = (betaStart: 0.00085, betaEnd: 0.012);

// Diffusers v0.36.0 constructor defaults. Both endpoint pairs default to linear.
const _schedulerClasses = {
  'DDIMScheduler': _standardBetaEndpoints,
  'DDPMScheduler': _standardBetaEndpoints,
  'DEISMultistepScheduler': _standardBetaEndpoints,
  'DPMSolverMultistepScheduler': _standardBetaEndpoints,
  'DPMSolverSDEScheduler': _sdBetaEndpoints,
  'DPMSolverSinglestepScheduler': _standardBetaEndpoints,
  'EulerAncestralDiscreteScheduler': _standardBetaEndpoints,
  'EulerDiscreteScheduler': _standardBetaEndpoints,
  'HeunDiscreteScheduler': _sdBetaEndpoints,
  'KDPM2AncestralDiscreteScheduler': _sdBetaEndpoints,
  'KDPM2DiscreteScheduler': _sdBetaEndpoints,
  'LMSDiscreteScheduler': _standardBetaEndpoints,
  'PNDMScheduler': _standardBetaEndpoints,
  'UniPCMultistepScheduler': _standardBetaEndpoints,
};

Future<bool> _readIndex(String root, int size) async {
  final index = await _readConfig(root, diffusersIndexPath, size);
  const unsupported = [
    'text_encoder_2',
    'text_encoder_3',
    'transformer',
    'controlnet',
    'prior',
  ];
  if (index['_class_name'] != 'StableDiffusionPipeline' ||
      !_classMatches(index['unet'], 'diffusers', 'UNet2DConditionModel') ||
      !_classMatches(index['text_encoder'], 'transformers', 'CLIPTextModel') ||
      unsupported.any((name) => index[name] != null)) {
    throw LlamaUnsupportedException(
      'Unsupported Diffusers pipeline class or component schema.',
    );
  }
  if (_classMatches(index['vae'], 'diffusers', 'AutoencoderTiny')) return true;
  if (_classMatches(index['vae'], 'diffusers', 'AutoencoderKL')) return false;
  throw LlamaUnsupportedException('Unsupported Diffusers VAE class.');
}

bool _classMatches(Object? value, String library, String name) =>
    value is List &&
    value.length == 2 &&
    value[0] == library &&
    value[1] == name;

Map<String, dynamic> _readJsonObject(Uint8List bytes, String name) {
  try {
    final text = utf8.decode(bytes);
    final value = name == diffusersSchedulerPath
        ? decodeDiffusersSchedulerJson(text)
        : decodeStrictImageJson(text);
    if (value is Map<String, dynamic>) return value;
  } on FormatException {
    // JSON decoder exceptions may include the supplied text.
  }
  throw LlamaModelException(
    'Invalid or duplicate-key JSON in Diffusers $name.',
  );
}

Future<Map<String, List<int>>> _readWeights(
  String root,
  String name,
  int length,
) async {
  final file = await File(p.join(root, name)).open();
  try {
    final prefix = await file.read(8);
    if (prefix.length != 8) throw _invalidWeights(name);
    final headerLength = ByteData.sublistView(
      prefix,
    ).getUint64(0, Endian.little);
    if (headerLength <= 2 ||
        headerLength > maxImageModelSafetensorsHeaderBytes) {
      throw _invalidWeights(name);
    }
    if (headerLength > length - 8) {
      throw _invalidWeights(name, 'the header length exceeds the file size');
    }
    final bytes = await file.read(headerLength);
    if (bytes.length != headerLength) throw _invalidWeights(name);
    final header = _readJsonObject(bytes, name);
    final payload = length - 8 - headerLength;
    final shapes = <String, List<int>>{};
    final spans = <(int, int)>[];
    for (final MapEntry(key: tensor, value: data) in header.entries) {
      if (tensor == '__metadata__') {
        if (data is! Map || data.values.any((value) => value is! String)) {
          throw _invalidWeights(name, 'metadata must be an object of strings');
        }
        continue;
      }
      if (tensor.isEmpty ||
          _checkpointPrefixes.any(tensor.startsWith) ||
          (name == diffusersTextEncoderPath && tensor.startsWith('1.'))) {
        throw _invalidWeights(name, 'invalid tensor name or component prefix');
      }
      if (data is! Map) throw _invalidWeights(name);
      final bytes = _dtypeBytes[data['dtype']];
      if (bytes == null) {
        throw LlamaUnsupportedException(
          'Unsupported Safetensors dtype in Diffusers $name.',
        );
      }
      final shape = data['shape'];
      final offsets = data['data_offsets'];
      // SD_MAX_DIMS in the qualified native reader is five.
      if (shape is! List ||
          shape.length > 5 ||
          offsets is! List ||
          offsets.length != 2 ||
          offsets[0] is! int ||
          offsets[1] is! int) {
        throw _invalidWeights(name);
      }
      final begin = offsets[0] as int;
      final end = offsets[1] as int;
      if (begin < 0 || end < begin || end > payload) {
        throw _invalidWeights(name);
      }
      var elements = 1;
      const maxInt64 = 0x7fffffffffffffff;
      for (final dimension in shape) {
        if (dimension is! int || dimension < 0) {
          throw _invalidWeights(name, 'invalid tensor dimension');
        }
        if (dimension != 0 && elements > maxInt64 ~/ dimension) {
          throw _invalidWeights(name, 'tensor element count overflows');
        }
        elements *= dimension;
      }
      if (elements > maxInt64 ~/ bytes) {
        throw _invalidWeights(name, 'tensor byte length overflows');
      }
      if (end - begin != elements * bytes) {
        throw _invalidWeights(
          name,
          'tensor byte length does not match its span',
        );
      }
      spans.add((begin, end));
      shapes[tensor] = shape.cast<int>();
    }
    spans.sort((a, b) {
      final byStart = a.$1.compareTo(b.$1);
      return byStart == 0 ? a.$2.compareTo(b.$2) : byStart;
    });
    var offset = 0;
    for (final (begin, end) in spans) {
      if (begin < offset) {
        throw _invalidWeights(name, 'overlapping tensor spans');
      }
      if (begin > offset) {
        throw _invalidWeights(name, 'gap between tensor spans');
      }
      offset = end;
    }
    if (shapes.isEmpty) throw _invalidWeights(name);
    if (offset < payload) throw _invalidWeights(name, 'trailing payload bytes');
    return shapes;
  } finally {
    await file.close();
  }
}

LlamaModelException _invalidWeights(String name, [String? reason]) =>
    LlamaModelException(
      'Malformed or incomplete Diffusers Safetensors weights in $name'
      '${reason == null ? '.' : ': $reason.'}',
    );

bool _checkRecipe(
  Map<String, List<int>> unet,
  Map<String, List<int>> vae,
  Map<String, List<int>> text, {
  required bool tinyVae,
}) {
  final convIn = unet['conv_in.weight'];
  final convOut = unet['conv_out.weight'];
  if (convIn == null ||
      convIn.length != 4 ||
      convOut == null ||
      convOut.length != 4 ||
      !unet.keys.any((name) => name.startsWith('down_blocks.'))) {
    throw LlamaModelException('Diffusers requires a complete UNet layout.');
  }
  if (convOut[0] != 4) {
    throw LlamaUnsupportedException(
      'Diffusers UNet must have four output channels.',
    );
  }
  if (convIn[1] != 4 ||
      unet.keys.any((name) => name.startsWith('add_embedding.'))) {
    throw LlamaUnsupportedException(
      'Diffusers requires a four-channel base text-to-image UNet.',
    );
  }
  final tokenEmbedding = text['text_model.embeddings.token_embedding.weight'];
  final attention = unet.entries.where(
    (entry) => entry.key.endsWith('.attn2.to_k.weight'),
  );
  if (tokenEmbedding == null ||
      tokenEmbedding.length != 2 ||
      !text.keys.any(
        (name) => name.startsWith('text_model.encoder.layers.0.'),
      ) ||
      attention.isEmpty ||
      attention.any(
        (entry) =>
            entry.value.length != 2 || entry.value[1] != tokenEmbedding[1],
      )) {
    throw LlamaModelException(
      'Diffusers UNet and CLIP text encoder layouts must match.',
    );
  }
  final width = tokenEmbedding[1];
  final tiny = !unet.keys.any(
    (name) => name.startsWith('mid_block.resnets.1.'),
  );
  if (width != 768 ||
      (tiny &&
          unet.keys.any(
            (name) => name.startsWith('up_blocks.2.attentions.1.'),
          ))) {
    throw LlamaUnsupportedException(
      'Diffusers supports only SD 1.x and SDXS 512-DS.',
    );
  }
  if (tokenEmbedding[0] != 49408) {
    throw LlamaUnsupportedException(
      'Diffusers CLIP token table must have 49,408 rows. '
      'Textual-inversion exports with added tokens are unsupported.',
    );
  }
  if (!tiny) {
    // The native SD 1.x UNet fixes four down/up stages at two and three
    // residual blocks per stage. Pruned BK-SDM headers omit these weights.
    for (var block = 0; block < 4; block++) {
      if (unet['down_blocks.$block.resnets.1.conv2.weight']?.length != 4 ||
          unet['up_blocks.$block.resnets.2.conv2.weight']?.length != 4) {
        throw LlamaUnsupportedException(
          'Diffusers SD 1.x requires the full UNet residual block layout.',
        );
      }
    }
  }
  final decoder =
      vae[tinyVae ? 'decoder.layers.0.weight' : 'decoder.conv_in.weight'];
  if (tinyVae != tiny ||
      decoder == null ||
      decoder.length != 4 ||
      decoder[1] != 4 ||
      (tinyVae &&
          !vae.keys.any((name) => name.startsWith('encoder.layers.')))) {
    throw LlamaModelException(
      'The Diffusers VAE layout must match the UNet and include its encoder for SDXS.',
    );
  }
  return tiny;
}
