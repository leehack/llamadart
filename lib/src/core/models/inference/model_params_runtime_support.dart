import 'dart:typed_data';

import '../../engine/engine_observer.dart';
import '../../exceptions.dart';
import '../config/flash_attention.dart';
import '../config/gpu_backend.dart';
import '../config/kv_cache_type.dart';
import 'model_params.dart';

/// The fields of [params] set away from their defaults that [runtime] does
/// not apply, natively or on the Web when [web] is true, each as a rejection
/// message names it.
///
/// [ModelParams.liteRtLmEmbeddingEngine] and LiteRT-LM LoRA limits are left
/// to the checks that already reject them with their own guidance.
List<String> modelParamsUnsupportedBy(
  ModelParams params,
  LlamaRuntime runtime, {
  required bool web,
}) => switch (runtime) {
  LlamaRuntime.llamaCpp => [
    ..._liteRtLmOnlyFields(params),
    if (web) ...[
      if (params.preferredBackend == GpuBackend.rpc) _rpcPreferenceField,
      ..._gpuDeviceFields(params),
      if (params.hexagonAssetsDir != null) 'hexagonAssetsDir',
      if (params.openVinoCacheDir != null) 'openVinoCacheDir',
      if (params.cudaRuntimeDir != null) 'cudaRuntimeDir',
      if (!params.useMmap) 'useMmap=false',
      if (params.useMlock) 'useMlock',
      ..._moeExpertFields(params),
      if (params.gpuMemoryFit != null) 'gpuMemoryFit',
      ..._ropeOverrideFields(params),
      if (params.poolingType != null) 'poolingType',
      if (params.maxParallelGenerations != 1) 'maxParallelGenerations',
    ] else ...[
      if (params.preferMemory64 != null) 'preferMemory64',
      if (params.modelBytesHint != null) 'modelBytesHint',
      if (params.jsBackedModelStaging != null) 'jsBackedModelStaging',
    ],
  ],
  LlamaRuntime.liteRtLm => [
    if (params.preferredBackend == GpuBackend.rpc) _rpcPreferenceField,
    if (params.contextSize <= 0) 'contextSize=${params.contextSize}',
    if (params.gpuLayers > 0 && params.gpuLayers != ModelParams.maxGpuLayers)
      'gpuLayers=${params.gpuLayers}',
    if (params.splitMode != ModelSplitMode.layer) 'splitMode',
    if (params.mainGpu != 0) 'mainGpu',
    ..._gpuDeviceFields(params),
    if (web) ...[
      if (params.loras.isNotEmpty) 'loras',
      ..._liteRtLmNativeOnlyFields(params),
      if (params.numberOfThreads != 0) 'numberOfThreads',
    ],
    if (params.numberOfThreadsBatch != 0) 'numberOfThreadsBatch',
    if (params.batchSize > 0) 'batchSize',
    if (params.microBatchSize > 0) 'microBatchSize',
    if (params.maxParallelSequences != 1) 'maxParallelSequences',
    if (params.maxParallelGenerations != 1) 'maxParallelGenerations',
    if (params.speculativeRollbackTokenMax != 0) 'speculativeRollbackTokenMax',
    if (!params.useMmap) 'useMmap=false',
    if (params.useMlock) 'useMlock',
    if (!web && params is LiteRtLmModelParams) ...[
      if (params.enableVision) 'enableVision',
      if (params.enableAudio) 'enableAudio',
      if (params.maxNumImages != null) 'maxNumImages',
      if (params.maxVisionTokensPerImage != null) 'maxVisionTokensPerImage',
    ],
    if (!web && params.loadMtp) 'loadMtp',
    if (params.flashAttention != FlashAttention.auto) 'flashAttention',
    if (params.cacheTypeK != KvCacheType.f16) 'cacheTypeK',
    if (params.cacheTypeV != KvCacheType.f16) 'cacheTypeV',
    if (params.kvUnified != null) 'kvUnified',
    if (params.ropeFrequencyBase != null) 'ropeFrequencyBase',
    if (params.ropeFrequencyScale != null) 'ropeFrequencyScale',
    ..._ropeOverrideFields(params),
    if (params.poolingType != null) 'poolingType',
    ..._moeExpertFields(params),
    if (params.gpuMemoryFit != null) 'gpuMemoryFit',
    if (params.hexagonAssetsDir != null) 'hexagonAssetsDir',
    if (params.openVinoCacheDir != null) 'openVinoCacheDir',
    if (params.cudaRuntimeDir != null) 'cudaRuntimeDir',
    if (params.preferMemory64 != null) 'preferMemory64',
    if (params.modelBytesHint != null) 'modelBytesHint',
    if (params.jsBackedModelStaging != null) 'jsBackedModelStaging',
  ],
};

const _rpcPreferenceField = 'preferredBackend=GpuBackend.rpc';

/// Why the RPC selection is refused outside native llama.cpp.
const rpcBackendNativeOnlyMessage =
    'GpuBackend.rpc is experimental and requires native llama.cpp with '
    'caller-registered ggml RPC devices.';

List<String> _ropeOverrideFields(ModelParams params) => [
  if (params.ropeScalingType != null) 'ropeScalingType',
  if (params.yarnExtFactor != null) 'yarnExtFactor',
  if (params.yarnAttnFactor != null) 'yarnAttnFactor',
  if (params.yarnBetaFast != null) 'yarnBetaFast',
  if (params.yarnBetaSlow != null) 'yarnBetaSlow',
  if (params.yarnOrigCtx != null) 'yarnOrigCtx',
];

List<String> _moeExpertFields(ModelParams params) => [
  if (params.cpuMoeLayers != 0) 'cpuMoeLayers',
  if (params.moeCacheBytes != 0) 'moeCacheBytes',
];

/// Throws [LlamaUnsupportedException] naming each field of [params] that
/// [runtime] would not apply, natively or on the Web when [web] is true,
/// instead of loading the model without it.
void checkModelParamsSupportedBy(
  ModelParams params,
  LlamaRuntime runtime, {
  required bool web,
}) {
  checkModelParamsTypeFor(params, runtime);
  final unsupported = modelParamsUnsupportedBy(params, runtime, web: web);
  if (unsupported.isEmpty) return;
  throw LlamaUnsupportedException(
    unsupportedModelParamsMessage(unsupported, runtime, web: web),
  );
}

/// Throws [LlamaUnsupportedException] when [params] is a runtime-specific
/// subtype for another runtime than [runtime].
void checkModelParamsTypeFor(ModelParams params, LlamaRuntime runtime) {
  final (type, typeRuntime, model) = switch (params) {
    LlamaCppModelParams() => (
      'LlamaCppModelParams',
      LlamaRuntime.llamaCpp,
      'llama.cpp (GGUF)',
    ),
    LiteRtLmModelParams() => (
      'LiteRtLmModelParams',
      LlamaRuntime.liteRtLm,
      'LiteRT-LM (.litertlm)',
    ),
    _ => (null, null, null),
  };
  if (type == null || typeRuntime == runtime) return;
  final (other, otherModel) = runtime == LlamaRuntime.liteRtLm
      ? ('LiteRtLmModelParams', 'LiteRT-LM (.litertlm)')
      : ('LlamaCppModelParams', 'llama.cpp (GGUF)');
  throw LlamaUnsupportedException(
    '$type configures $model models, but this model runs on $otherModel. '
    'Use $other.',
  );
}

/// The message of the [LlamaUnsupportedException] for the [unsupported]
/// fields of a load in [runtime], natively or on the Web when [web] is true.
String unsupportedModelParamsMessage(
  List<String> unsupported,
  LlamaRuntime runtime, {
  required bool web,
}) {
  final fields = unsupported.join(', ');
  final message = switch ((runtime, web)) {
    (LlamaRuntime.llamaCpp, false) =>
      'llama.cpp does not apply these ModelParams natively: $fields. The '
          'liteRtLm* fields apply only to LiteRT-LM (.litertlm) models, and '
          'preferMemory64, modelBytesHint and jsBackedModelStaging only to '
          'llama.cpp on the Web. '
          'Leave them unset for this model.',
    (LlamaRuntime.llamaCpp, true) =>
      'llama.cpp on the Web does not apply these ModelParams: $fields. The '
          'liteRtLm* fields apply only to LiteRT-LM (.litertlm) models, and '
          'the Web runtime neither memory-maps nor locks model weights, keeps '
          'MoE experts in host memory, nor fits a load to free GPU memory. '
          'The bridge takes no RoPE scaling type, YaRN or pooling overrides, '
          'and runs one generation at a time, so maxParallelGenerations stays '
          '1. Leave them unset for this model.',
    (LlamaRuntime.liteRtLm, false) =>
      'LiteRtLmBackend does not support llama.cpp-specific ModelParams: '
          '$fields. Supported LiteRT-LM load options are contextSize, '
          'chatTemplate, device or the deprecated liteRtLmBackend for '
          'explicit CPU/GPU/NPU selection, preferredBackend, all-or-CPU '
          'gpuLayers hints, numberOfThreads, and the LiteRT-LM options of '
          'LiteRtLmModelParams '
          '(liteRtLm* fields on ModelParams).',
    (LlamaRuntime.liteRtLm, true) =>
      'LiteRtLmBackend web does not support these native or '
          'llama.cpp-specific ModelParams: $fields. Supported LiteRT-LM web '
          'load options are contextSize, chatTemplate, device or the '
          'deprecated liteRtLmBackend for CPU/GPU selection, '
          'preferredBackend, all-or-CPU gpuLayers hints, and loadMtp or '
          'WebGPU media (enableVision, enableAudio, maxNumImages and '
          'maxVisionTokensPerImage).',
  };
  if (runtime == LlamaRuntime.liteRtLm &&
      !web &&
      unsupported.any(
        const {
          'enableVision',
          'enableAudio',
          'maxNumImages',
          'maxVisionTokensPerImage',
        }.contains,
      )) {
    return '$message The media load options are WebGPU-only. Native '
        'LiteRT-LM manages the bundle encoders automatically.';
  }
  return unsupported.contains(_rpcPreferenceField)
      ? '$message $rpcBackendNativeOnlyMessage'
      : message;
}

/// The name of the type [params] was built with, as messages name it.
String modelParamsTypeName(ModelParams params) => switch (params) {
  LlamaCppModelParams() => 'LlamaCppModelParams',
  LiteRtLmModelParams() => 'LiteRtLmModelParams',
  _ => 'ModelParams',
};

/// The LiteRT-LM option [field], a `liteRtLm*` field of [ModelParams], as
/// [params] spells it: without the prefix on [LiteRtLmModelParams].
String liteRtLmOptionName(ModelParams params, String field) =>
    params is LiteRtLmModelParams
    ? '${field[8].toLowerCase()}${field.substring(9)}'
    : field;

List<String> _liteRtLmOnlyFields(ModelParams params) => [
  if (params.liteRtLmBackend != LiteRtLmBackendPreference.auto)
    'liteRtLmBackend',
  ..._liteRtLmNativeOnlyFields(params),
];

List<String> _liteRtLmNativeOnlyFields(ModelParams params) => [
  for (final (field, isSet) in [
    ('liteRtLmActivationDataType', params.liteRtLmActivationDataType != null),
    ('liteRtLmPrefillChunkSize', params.liteRtLmPrefillChunkSize != null),
    (
      'liteRtLmParallelFileSectionLoading',
      params.liteRtLmParallelFileSectionLoading != null,
    ),
    ('liteRtLmDispatchLibDir', params.liteRtLmDispatchLibDir != null),
    ('liteRtLmCacheDir', params.liteRtLmCacheDir != null),
    (
      'liteRtLmMaxProgramCacheBytes',
      params.liteRtLmMaxProgramCacheBytes != null,
    ),
  ])
    if (isSet) liteRtLmOptionName(params, field),
];

List<String> _gpuDeviceFields(ModelParams params) => [
  if (params.gpuDevices != null) 'gpuDevices',
  if (params.tensorSplit != null) 'tensorSplit',
];

/// The signed limit exposed by llama.cpp's training context accessor.
const int maxLlamaTrainingContextLength = 0x7FFFFFFF;

/// Validates a new training context length before llama.cpp stores it.
void validateYarnTrainingContextLength({
  required int originalLength,
  required double frequencyScale,
  required String field,
  required num? value,
}) {
  // C++ converts the original length to float32, divides in float32, then
  // truncates to an integer. The float32 value immediately above the signed
  // limit is 2^31, so even a quotient just below the limit can round to it.
  final native = Float32List(2)
    ..[0] = originalLength.toDouble()
    ..[1] = frequencyScale;
  if (native[1] == 0) return; // A zero override selects the trained scale.
  native[0] = native[0] / native[1];
  final length = native[0];
  if (!length.isFinite ||
      length < 1 ||
      length > maxLlamaTrainingContextLength) {
    throw LlamaArgumentException(
      'ModelParams.$field would derive a YaRN training context of $length '
      'tokens from $originalLength / ${native[1]}. The length must fit '
      'in 1..$maxLlamaTrainingContextLength.',
      name: field,
      invalidValue: value,
    );
  }
}
