import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import '../../core/exceptions.dart';
import '../../core/image/image_generation_model.dart';
import '../../core/image/image_model_classifier.dart';
import '../../core/image/local_diffusers_model.dart';
import '../../core/image/strict_json_scanner.dart';
import '../../core/models/download/model_download_manager.dart';
import '../../core/models/model_load_options.dart';

const _maxConfigBytes = 64 * 1024;
const _maxComponentEntries = 256;
const _weightRoles = [
  ImageModelRole.diffusionModel,
  ImageModelRole.vae,
  ImageModelRole.clipL,
  ImageModelRole.clipG,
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

const _sdxlCheckpointPrefixes = [
  'conditioner.embedders.',
  'te1.',
  'te2.',
  'clip_l.',
  'clip_g.',
  'text_encoder.',
  'text_encoder_2.',
];

enum _DiffusersPipeline { sd, sdxs, sdxl }

typedef _FileIdentity = ({int size, DateTime modified, DateTime changed});

/// Validates the files the native loader will open, without making a copy.
///
/// A known unsupported runtime can refuse SDXL before inspecting its weights.
Future<ResolvedLocalDiffusersDirectory> resolveLocalDiffusersDirectory(
  LocalDiffusersModel model, {
  required ModelLoadOptions options,
  bool supportsSdxl = true,
  bool supportsFp16Variant = false,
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
    final source = model.source.path!;
    final input = Platform.isWindows ? source.replaceAll('/', r'\') : source;
    if (Platform.isWindows) _checkWindowsPathSyntax(input);
    if (p.split(input).contains('..')) {
      throw LlamaModelException(
        'Use a Diffusers directory path without parent traversal.',
      );
    }
    final root = await _canonicalRoot(p.normalize(p.absolute(input)));
    // Capture the index identity before reading the pipeline class.
    final indexIdentity = await _fileIdentity(root, diffusersIndexPath);
    final pipeline = await _readIndex(root, indexIdentity.size);
    cancelled();
    final sdxl = pipeline == _DiffusersPipeline.sdxl;
    if (sdxl && !supportsSdxl) {
      throw LlamaUnsupportedException(
        'SDXL Base local Diffusers directories require stable-diffusion-native '
        '$stableDiffusionSdxlDiffusersRelease or later.',
      );
    }
    final (identities, weightPaths) = await _inspectLayout(
      root,
      cancelled,
      sdxl: sdxl,
      supportsFp16Variant: supportsFp16Variant,
    );
    if (identities[diffusersIndexPath] != indexIdentity) {
      throw _changedFile('index identity');
    }
    final manifest = model.sha256;
    if (manifest != null && !_sameKeys(manifest, identities)) {
      throw LlamaArgumentException(
        'Diffusers identities must match the active files of the pipeline.',
      );
    }
    final predictionType = await _checkScheduler(
      root,
      identities[diffusersSchedulerPath]!.size,
      allowVelocity: pipeline == _DiffusersPipeline.sd,
    );
    final weights = <ImageModelRole, Map<String, List<int>>>{};
    for (final MapEntry(key: role, value: name) in weightPaths.entries) {
      cancelled();
      weights[role] = await _readWeights(
        root,
        name,
        identities[name]!.size,
        role: role,
        sdxl: sdxl,
      );
    }
    final unet = weights[ImageModelRole.diffusionModel]!;
    if (unet.keys.any(
      (name) =>
          name.startsWith('class_embedding.') ||
          name.startsWith('encoder_hid_proj.'),
    )) {
      throw LlamaUnsupportedException(
        'Diffusers UNet conditioning with class_embedding or encoder_hid_proj '
        'is unsupported.',
      );
    }
    final vae = weights[ImageModelRole.vae]!;
    final text = weights[ImageModelRole.clipL]!;
    final token = text['text_model.embeddings.token_embedding.weight'];
    final sd2 =
        pipeline == _DiffusersPipeline.sd &&
        token?.length == 2 &&
        token![1] == 1024;
    final bool tiny;
    if (sdxl) {
      _checkSdxlRecipe(
        unet,
        vae,
        text,
        weights[ImageModelRole.clipG]!,
        weightPaths,
      );
      tiny = false;
    } else if (sd2) {
      _checkSd2Recipe(unet, vae, text, weightPaths);
      tiny = false;
    } else {
      if (predictionType != 'epsilon') {
        throw _unsupportedPrediction();
      }
      tiny = _checkRecipe(
        unet,
        vae,
        text,
        tinyVae: pipeline == _DiffusersPipeline.sdxs,
        vaePath: weightPaths[ImageModelRole.vae]!,
      );
    }
    final totalBytes = identities.values.fold(
      0,
      (total, identity) => total + identity.size,
    );
    if (manifest == null) {
      onProgress?.call(
        ModelDownloadProgress(
          receivedBytes: totalBytes,
          totalBytes: totalBytes,
        ),
      );
    } else {
      var received = 0;
      final paths = identities.keys.toList()..sort();
      for (final name in paths) {
        cancelled();
        final start = received;
        final file = File(_childPath(root, name));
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
      expectedModelVersion: switch (pipeline) {
        _DiffusersPipeline.sd => sd2 ? 'SD 2.x' : 'SD 1.x',
        _DiffusersPipeline.sdxs => 'SDXS (512-DS)',
        _DiffusersPipeline.sdxl => 'SDXL',
      },
      prediction: sd2 ? (predictionType == 'v_prediction' ? 'v' : 'eps') : null,
      usesTinyAutoencoder: tiny,
      weightFiles: {
        for (final MapEntry(key: role, value: name) in weightPaths.entries)
          role: (path: _childPath(root, name), size: identities[name]!.size),
      },
      recheck: () async {
        cancelled();
        try {
          if (await _canonicalRoot(root) != root) {
            throw LlamaModelException(
              'The Diffusers directory changed after validation.',
            );
          }
          final (current, _) = await _inspectLayout(
            root,
            cancelled,
            sdxl: sdxl,
            supportsFp16Variant: supportsFp16Variant,
          );
          if (!_sameKeys(current, identities)) {
            throw _changedFile('active weight paths');
          }
          for (final name in identities.keys) {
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
  if (Platform.isWindows) _checkWindowsPathSyntax(path);
  if (await FileSystemEntity.type(path, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw LlamaModelException(
      'A Diffusers root must be a regular directory without a symbolic link.',
    );
  }
  return _resolveCanonicalPath(Directory(path));
}

String _childPath(String root, String name) {
  final path = p.normalize(p.join(root, name));
  if (Platform.isWindows) _checkWindowsNativePathLength(path);
  return path;
}

bool _hasWindowsDevicePrefix(String path) =>
    path.startsWith(r'\\?\') || path.startsWith(r'\\.\');

void _checkWindowsPathSyntax(String path) {
  if (_hasWindowsDevicePrefix(path)) {
    throw LlamaModelException(
      'Use a standard Windows drive or UNC path for Diffusers directories. '
      'Windows device or extended-length path prefixes are unsupported.',
    );
  }
  if (path.startsWith(r'\\') && path == p.rootPrefix(p.normalize(path))) {
    throw LlamaModelException(
      'Place the Diffusers directory in a subdirectory of the Windows share.',
    );
  }
}

Future<String> _resolveCanonicalPath(FileSystemEntity entity) async {
  final resolved = await entity.resolveSymbolicLinks();
  if (!Platform.isWindows) return resolved;
  // Dart keeps this prefix on resolved UNC paths, including mapped shares.
  final path = resolved.toUpperCase().startsWith(r'\\?\UNC\')
      ? r'\\' + resolved.substring(8)
      : resolved;
  if (_hasWindowsDevicePrefix(path) || !p.isAbsolute(path)) {
    throw LlamaModelException(
      'Cannot resolve a standard Windows drive or UNC path for the Diffusers directory.',
    );
  }
  _checkWindowsPathSyntax(path);
  _checkWindowsNativePathLength(path);
  return path;
}

void _checkWindowsNativePathLength(String path) {
  // The native loader joins paths with forward slashes, which are invalid
  // under the extended-length namespace. MAX_PATH includes the final NUL.
  if (path.length >= 260) {
    throw LlamaModelException(
      'Use a shorter Windows path for the Diffusers directory and its files '
      '(at most 259 UTF-16 code units per full path).',
    );
  }
}

bool _sameKeys(Map<String, Object> first, Map<String, Object> second) =>
    first.length == second.length && first.keys.every(second.containsKey);

Future<(Map<String, _FileIdentity>, Map<ImageModelRole, String>)>
_inspectLayout(
  String root,
  void Function() cancelled, {
  required bool sdxl,
  required bool supportsFp16Variant,
}) async {
  final canonicalPaths = sdxl ? diffusersSdxlWeightPaths : diffusersWeightPaths;
  final ambiguous = await FileSystemEntity.type(
    _childPath(root, 'model.safetensors.index.json'),
    followLinks: false,
  );
  if (ambiguous != FileSystemEntityType.notFound) {
    throw LlamaUnsupportedException(
      'A Diffusers directory cannot also contain a root checkpoint shard index.',
    );
  }
  for (final name in [if (!sdxl) 'text_encoder_2', 'transformer']) {
    final type = await FileSystemEntity.type(
      _childPath(root, name),
      followLinks: false,
    );
    if (type == FileSystemEntityType.link) {
      throw LlamaModelException(
        'A Diffusers component cannot be a symbolic link.',
      );
    }
    if (type == FileSystemEntityType.notFound) continue;
    throw LlamaUnsupportedException(
      'Diffusers $name components are unsupported.',
    );
  }
  await _componentDirectory(root, 'scheduler');
  final identities = <String, _FileIdentity>{
    diffusersIndexPath: await _fileIdentity(root, diffusersIndexPath),
    diffusersSchedulerPath: await _fileIdentity(root, diffusersSchedulerPath),
  };
  final weightPaths = <ImageModelRole, String>{};
  for (final (i, canonical) in canonicalPaths.indexed) {
    cancelled();
    final directory = p.posix.dirname(canonical);
    if (sdxl && await _isMissing(root, directory)) {
      throw LlamaUnsupportedException(
        'Diffusers requires canonical $canonical.',
      );
    }
    final component = await _componentDirectory(root, directory);
    final missingCanonical = await _isMissing(root, canonical);
    final fp16 = diffusersFp16Path(canonical);
    final useFp16 = missingCanonical && !await _isMissing(root, fp16);
    final active = useFp16 ? fp16 : canonical;
    final canonicalName = p.posix.basename(canonical);
    final variantPrefix = '${p.posix.basenameWithoutExtension(canonicalName)}.';
    final unusedIndex = '$canonicalName.index.json';
    var hasVariant = false;
    await for (final basename in _componentEntries(component, cancelled)) {
      // A type lookup can report notFound on error even when the entry exists.
      final name = basename.toLowerCase();
      if (useFp16 && (Platform.isWindows ? name : basename) == canonicalName) {
        throw LlamaModelException(
          'Cannot inspect the canonical Diffusers file $canonical.',
        );
      }
      if (name.endsWith('.index.json') &&
          !(useFp16 && basename == unusedIndex)) {
        throw LlamaUnsupportedException(
          'Sharded Diffusers $directory weights are unsupported.',
        );
      }
      hasVariant |=
          name.endsWith('.fp16.safetensors') ||
          name.endsWith('.bf16.safetensors') ||
          name.endsWith('.bin') ||
          (name != canonicalName &&
              name.startsWith(variantPrefix) &&
              name.endsWith('.safetensors'));
    }
    if (useFp16 && !supportsFp16Variant) {
      throw LlamaUnsupportedException(
        'Local Diffusers directories using .fp16.safetensors weights require '
        'stable-diffusion-native $stableDiffusionDiffusersFp16Release or later.',
      );
    }
    if (!useFp16 && missingCanonical && (hasVariant || sdxl)) {
      throw LlamaUnsupportedException(
        sdxl
            ? 'Diffusers requires canonical $canonical or its fp16 variant. '
                  'Variant-only weights other than fp16 are unsupported.'
            : 'Diffusers requires canonical $directory Safetensors weights or their fp16 '
                  'variant. Variant-only weights other than fp16 are unsupported.',
      );
    }
    identities[active] = await _fileIdentity(root, active);
    weightPaths[_weightRoles[i]] = active;
  }
  return (identities, weightPaths);
}

Stream<String> _componentEntries(
  Directory component,
  void Function() cancelled,
) async* {
  var count = 0;
  await for (final entry in component.list(followLinks: false)) {
    cancelled();
    if (++count > _maxComponentEntries) {
      throw LlamaUnsupportedException(
        'A Diffusers component has too many files to inspect.',
      );
    }
    yield p.basename(entry.path);
  }
}

Future<bool> _isMissing(String root, String name) async =>
    await FileSystemEntity.type(_childPath(root, name), followLinks: false) ==
    FileSystemEntityType.notFound;

Future<Directory> _componentDirectory(String root, String name) async {
  final path = _childPath(root, name);
  final directory = Directory(path);
  if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.directory ||
      await _resolveCanonicalPath(directory) != path) {
    throw LlamaModelException(
      'Diffusers requires a regular $name component directory.',
    );
  }
  return directory;
}

Future<_FileIdentity> _fileIdentity(String root, String name) async {
  final path = _childPath(root, name);
  final file = File(path);
  if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file ||
      await _resolveCanonicalPath(file) != path) {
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
  final file = await File(_childPath(root, name)).open();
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

Future<String> _checkScheduler(
  String root,
  int size, {
  required bool allowVelocity,
}) async {
  final config = await _readConfig(root, diffusersSchedulerPath, size);
  final defaults = _schedulerClasses[config['_class_name']];
  if (defaults == null) {
    throw LlamaUnsupportedException(
      'Unsupported Diffusers scheduler class in _class_name.',
    );
  }

  final predictionType = config.containsKey('prediction_type')
      ? config['prediction_type']
      : 'epsilon';
  if (predictionType is! String ||
      (predictionType != 'epsilon' &&
          !(allowVelocity && predictionType == 'v_prediction'))) {
    throw _unsupportedPrediction(allowVelocity: allowVelocity);
  }
  final trainingSchedule = {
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
        'Unsupported Diffusers scheduler $field for the native training schedule.',
      );
    }
  }
  return predictionType;
}

LlamaUnsupportedException _unsupportedPrediction({
  bool allowVelocity = false,
}) => LlamaUnsupportedException(
  allowVelocity
      ? 'Unsupported Diffusers scheduler prediction_type. '
            'Use epsilon, or v_prediction for SD 2.x.'
      : 'Unsupported Diffusers scheduler prediction_type for the native epsilon training schedule.',
);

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

Future<_DiffusersPipeline> _readIndex(String root, int size) async {
  final index = await _readConfig(root, diffusersIndexPath, size);
  final pipeline = index['_class_name'];
  final sdxl = pipeline == 'StableDiffusionXLPipeline';
  const unsupported = ['text_encoder_3', 'transformer', 'controlnet', 'prior'];
  if ((!sdxl && pipeline != 'StableDiffusionPipeline') ||
      !_classMatches(index['unet'], 'diffusers', 'UNet2DConditionModel') ||
      !_classMatches(index['text_encoder'], 'transformers', 'CLIPTextModel') ||
      unsupported.any(
        (name) => sdxl ? !_isUnsetComponent(index[name]) : index[name] != null,
      ) ||
      (!sdxl && index['text_encoder_2'] != null)) {
    throw LlamaUnsupportedException(
      'Unsupported Diffusers pipeline class or component schema.',
    );
  }
  if (_classMatches(index['vae'], 'diffusers', 'AutoencoderKL')) {
    if (!sdxl) return _DiffusersPipeline.sd;
  } else if (!sdxl &&
      _classMatches(index['vae'], 'diffusers', 'AutoencoderTiny')) {
    return _DiffusersPipeline.sdxs;
  } else {
    throw LlamaUnsupportedException('Unsupported Diffusers VAE class.');
  }
  if (!_classMatches(
        index['text_encoder_2'],
        'transformers',
        'CLIPTextModelWithProjection',
      ) ||
      (index['force_zeros_for_empty_prompt'] != null &&
          index['force_zeros_for_empty_prompt'] != true)) {
    throw LlamaUnsupportedException(
      'Unsupported SDXL Diffusers component schema.',
    );
  }
  for (final name in ['tokenizer', 'tokenizer_2']) {
    final tokenizer = index[name];
    if (!_isUnsetComponent(tokenizer) &&
        !_classMatches(tokenizer, 'transformers', 'CLIPTokenizer')) {
      throw LlamaUnsupportedException(
        'Unsupported SDXL Diffusers $name class.',
      );
    }
  }
  return _DiffusersPipeline.sdxl;
}

bool _isUnsetComponent(Object? value) =>
    value == null ||
    (value is List &&
        value.length == 2 &&
        value[0] == null &&
        value[1] == null);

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
  int length, {
  required ImageModelRole role,
  required bool sdxl,
}) async {
  final file = await File(_childPath(root, name)).open();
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
          (sdxl && _sdxlCheckpointPrefixes.any(tensor.startsWith)) ||
          (role == ImageModelRole.clipL && tensor.startsWith('1.')) ||
          (role == ImageModelRole.clipG &&
              (tensor.startsWith('0.') || tensor.startsWith('1.')))) {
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
  required String vaePath,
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
    throw _invalidWeights(
      vaePath,
      'the VAE layout must match the UNet and include its encoder for SDXS',
    );
  }
  return tiny;
}

void _checkSd2Recipe(
  Map<String, List<int>> unet,
  Map<String, List<int>> vae,
  Map<String, List<int>> text,
  Map<ImageModelRole, String> paths,
) {
  const baseShapes = {
    'conv_in.weight': [320, 4, 3, 3],
    'conv_out.weight': [4, 320, 3, 3],
    'time_embedding.linear_1.weight': [1280, 320],
  };
  final extraBlocks = RegExp(r'^(?:down|up)_blocks\.(?![0123]\.)\d+\.');
  final attention = unet.entries.where(
    (entry) => entry.key.endsWith('.attn2.to_k.weight'),
  );
  if (attention.isEmpty ||
      attention.any(
        (entry) => entry.value.length != 2 || entry.value[1] != 1024,
      )) {
    throw LlamaModelException(
      'Diffusers UNet and CLIP text encoder layouts must match.',
    );
  }
  if (baseShapes.entries.any(
        (entry) => !_hasShape(unet[entry.key], entry.value),
      ) ||
      unet['mid_block.resnets.0.conv1.weight']?.length != 4 ||
      unet['mid_block.resnets.1.conv1.weight']?.length != 4 ||
      unet.keys.any(extraBlocks.hasMatch) ||
      unet.keys.any(
        (name) =>
            name.startsWith('add_embedding.') ||
            name == 'time_embedding.cond_proj' ||
            name.startsWith('time_embedding.cond_proj.') ||
            name == 'edm_vpred.sigma_max' ||
            name == 'edm_vpred.sigma_min',
      )) {
    throw LlamaUnsupportedException(
      'Diffusers requires the SD 2.x base text-to-image UNet layout.',
    );
  }
  for (var block = 0; block < 4; block++) {
    if (unet['down_blocks.$block.resnets.1.conv2.weight']?.length != 4 ||
        unet['up_blocks.$block.resnets.2.conv2.weight']?.length != 4) {
      throw LlamaUnsupportedException(
        'Diffusers requires the full SD 2.x UNet residual layout.',
      );
    }
  }
  final attentionBlocks = RegExp(r'^(?:down_blocks|mid_block|up_blocks)\.');
  for (final suffix in ['.proj_in.weight', '.proj_out.weight']) {
    final projections = unet.entries.where(
      (entry) => entry.key.endsWith(suffix),
    );
    if (!projections.any((entry) => attentionBlocks.hasMatch(entry.key)) ||
        projections.any((entry) => entry.value.length != 2)) {
      throw LlamaUnsupportedException(
        'Diffusers SD 2.x requires linear UNet attention projections.',
      );
    }
  }

  if (_fullVaeShapes.entries.any(
    (entry) => !_hasShape(vae[entry.key], entry.value),
  )) {
    throw _invalidWeights(
      paths[ImageModelRole.vae]!,
      'expected the SD 2.x VAE layout',
    );
  }
  final token = text['text_model.embeddings.token_embedding.weight']!;
  if (token[0] != 49408) {
    throw LlamaUnsupportedException(
      'Diffusers CLIP token table must have 49,408 rows. '
      'Textual-inversion exports with added tokens are unsupported.',
    );
  }
  // The native SD 2.x conditioner stops after layer 22, even if more weights load.
  final extraLayers = RegExp(
    r'^text_model\.encoder\.layers\.(?!(?:[0-9]|1[0-9]|2[0-2])\.)\d+(?:\.|$)',
  );
  if (text.keys.any(extraLayers.hasMatch)) {
    throw LlamaUnsupportedException(
      'SD 2.x Diffusers directories require the 23-layer OpenCLIP export.',
    );
  }
  if (!_hasShape(token, [49408, 1024]) ||
      !_hasShape(text['text_model.embeddings.position_embedding.weight'], [
        77,
        1024,
      ]) ||
      !_hasShape(text['text_model.final_layer_norm.weight'], [1024])) {
    throw _invalidWeights(
      paths[ImageModelRole.clipL]!,
      'invalid SD 2.x OpenCLIP layout',
    );
  }
  for (var layer = 0; layer < 23; layer++) {
    if (!_hasShape(
      text['text_model.encoder.layers.$layer.self_attn.q_proj.weight'],
      [1024, 1024],
    )) {
      throw _invalidWeights(
        paths[ImageModelRole.clipL]!,
        'invalid SD 2.x OpenCLIP layer $layer',
      );
    }
  }
}

const _fullVaeShapes = {
  'decoder.conv_in.weight': [512, 4, 3, 3],
  'encoder.conv_in.weight': [128, 3, 3, 3],
  'quant_conv.weight': [8, 8, 1, 1],
  'post_quant_conv.weight': [4, 4, 1, 1],
};

void _checkSdxlRecipe(
  Map<String, List<int>> unet,
  Map<String, List<int>> vae,
  Map<String, List<int>> clipL,
  Map<String, List<int>> clipG,
  Map<ImageModelRole, String> paths,
) {
  const baseShapes = {
    'conv_in.weight': [320, 4, 3, 3],
    'conv_out.weight': [4, 320, 3, 3],
    'time_embedding.linear_1.weight': [1280, 320],
    'add_embedding.linear_1.weight': [1280, 2816],
    'add_embedding.linear_2.weight': [1280, 1280],
    'mid_block.attentions.0.transformer_blocks.9.attn2.to_k.weight': [
      1280,
      2048,
    ],
  };
  if (unet.keys.any(
    (name) =>
        name == 'time_embedding.cond_proj' ||
        name.startsWith('time_embedding.cond_proj.'),
  )) {
    throw LlamaUnsupportedException(
      'Diffusers does not support LCM conditioning projections in SDXL Base UNets.',
    );
  }
  final attention = unet.entries.where(
    (entry) => entry.key.endsWith('.attn2.to_k.weight'),
  );
  final extraBlocks = RegExp(
    r'^(?:down|up)_blocks\.(?![012]\.)\d+\.|^down_blocks\.1\.attentions\.\d+\.transformer_blocks\.(?![01]\.)\d+\.',
  );
  if (baseShapes.entries.any(
        (entry) => !_hasShape(unet[entry.key], entry.value),
      ) ||
      attention.isEmpty ||
      attention.any(
        (entry) => entry.value.length != 2 || entry.value[1] != 2048,
      ) ||
      unet.keys.any(extraBlocks.hasMatch) ||
      unet['mid_block.resnets.0.conv1.weight']?.length != 4 ||
      unet['mid_block.resnets.1.conv1.weight']?.length != 4) {
    throw LlamaUnsupportedException(
      'Diffusers requires the SDXL Base UNet layout.',
    );
  }
  if (const [
    'v_pred',
    'edm_vpred.sigma_max',
    'edm_vpred.sigma_min',
  ].any(unet.containsKey)) {
    throw LlamaUnsupportedException(
      'SDXL Diffusers UNet must use epsilon prediction.',
    );
  }
  for (final (direction, count) in [('down', 2), ('up', 3)]) {
    for (var block = 0; block < 3; block++) {
      for (var residual = 0; residual < count; residual++) {
        if (unet['${direction}_blocks.$block.resnets.$residual.conv2.weight']
                ?.length !=
            4) {
          throw LlamaUnsupportedException(
            'Diffusers requires the full SDXL Base UNet residual layout.',
          );
        }
      }
    }
  }
  for (final (block, count, lastLayer) in [
    ('down_blocks.1', 2, 1),
    ('down_blocks.2', 2, 9),
    ('up_blocks.0', 3, 9),
    ('up_blocks.1', 3, 1),
  ]) {
    for (var index = 0; index < count; index++) {
      if (!unet.containsKey(
        '$block.attentions.$index.transformer_blocks.$lastLayer.attn2.to_k.weight',
      )) {
        throw LlamaUnsupportedException(
          'Diffusers requires the full SDXL Base UNet attention layout.',
        );
      }
    }
  }

  if (_fullVaeShapes.entries.any(
    (entry) => !_hasShape(vae[entry.key], entry.value),
  )) {
    throw _invalidWeights(
      paths[ImageModelRole.vae]!,
      'expected the SDXL Base VAE layout',
    );
  }
  _checkSdxlEncoder(
    clipL,
    paths[ImageModelRole.clipL]!,
    width: 768,
    layers: 12,
  );
  _checkSdxlEncoder(
    clipG,
    paths[ImageModelRole.clipG]!,
    width: 1280,
    layers: 32,
  );
  if (!_hasShape(clipG['text_projection.weight'], [1280, 1280])) {
    throw _invalidWeights(
      paths[ImageModelRole.clipG]!,
      'invalid text_projection.weight',
    );
  }
}

void _checkSdxlEncoder(
  Map<String, List<int>> encoder,
  String name, {
  required int width,
  required int layers,
}) {
  final token = encoder['text_model.embeddings.token_embedding.weight'];
  if (token != null && token.length == 2 && token[0] != 49408) {
    throw LlamaUnsupportedException(
      'Diffusers CLIP token table must have 49,408 rows.',
    );
  }
  if (!_hasShape(token, [49408, width]) ||
      !_hasShape(encoder['text_model.embeddings.position_embedding.weight'], [
        77,
        width,
      ]) ||
      !_hasShape(encoder['text_model.final_layer_norm.weight'], [width]) ||
      encoder.keys.any(
        (key) => key.startsWith('text_model.encoder.layers.$layers.'),
      )) {
    throw _invalidWeights(name, 'invalid SDXL CLIP encoder layout');
  }
  for (var layer = 0; layer < layers; layer++) {
    if (!_hasShape(
      encoder['text_model.encoder.layers.$layer.self_attn.q_proj.weight'],
      [width, width],
    )) {
      throw _invalidWeights(name, 'invalid SDXL CLIP encoder layer $layer');
    }
  }
}

bool _hasShape(List<int>? found, List<int> expected) =>
    found != null &&
    found.length == expected.length &&
    expected.indexed.every((entry) => found[entry.$1] == entry.$2);
