import 'dart:ffi';

import '../../core/engine/litert_lm_npu_placement_report.dart';
import '../../core/exceptions.dart';

const _npuPlacementRuntimeFloor = 'v0.20.0-1';
const _npuResolvedSettingsRuntimeFloor = 'v0.20.1-1';

/// Describes the capability required for a forced NPU request.
LlamaUnsupportedException liteRtLmNpuPlacementUnsupported(
  String reason, {
  String? nativeError,
}) => LlamaUnsupportedException(
  'LiteRT-LM NPU placement on ${Abi.current()}: $reason. '
  '${nativeError == null ? '' : '$nativeError '}'
  'Use Android with litert-lm-native $_npuPlacementRuntimeFloor or newer '
  '(NPU placement ABI 1), '
  'a compatible model, and a vendor dispatch library supporting the '
  'LiteRT dispatch interface ABI 1, or select CPU or GPU.',
);

/// Rejects a request unless the dispatch and partition are confirmed.
void requireLiteRtLmNpuAdmission(LiteRtLmNpuPlacementReport placement) {
  if (!liteRtLmNpuEngineAdmitted(placement)) {
    throw liteRtLmNpuPlacementUnsupported(
      'engine preflight reported ${placement.engine.name} placement and '
      '${placement.compatibility.name} compatibility',
    );
  }
}

/// Whether preflight confirmed both dispatch compatibility and admission.
bool liteRtLmNpuEngineAdmitted(LiteRtLmNpuPlacementReport placement) =>
    placement.compatibility == LiteRtLmNpuCompatibility.compatible &&
    placement.engine == LiteRtLmNpuEnginePlacement.admitted;

/// Rejects completed sends without a positive participation observation.
void requireLiteRtLmNpuParticipation(LiteRtLmNpuTurnPlacement turn) {
  if (turn != LiteRtLmNpuTurnPlacement.participated) {
    throw liteRtLmNpuPlacementUnsupported(
      'the completed turn did not establish NPU participation (${turn.name})',
    );
  }
}

/// Decodes the owner ABI without treating unknown values as positive evidence.
LiteRtLmNpuPlacementReport liteRtLmNpuPreflightFromWire(
  int compatibility,
  int settlement, {
  LiteRtLmNpuResolvedSettings? resolvedSettings,
}) => LiteRtLmNpuPlacementReport(
  compatibility: switch (compatibility) {
    0 => LiteRtLmNpuCompatibility.unavailable,
    1 => LiteRtLmNpuCompatibility.compatible,
    2 => LiteRtLmNpuCompatibility.unsupportedProtocol,
    3 => LiteRtLmNpuCompatibility.incompatible,
    _ => LiteRtLmNpuCompatibility.unknown,
  },
  engine: switch (settlement) {
    1 => LiteRtLmNpuEnginePlacement.admitted,
    2 => LiteRtLmNpuEnginePlacement.resolvedElsewhere,
    _ => LiteRtLmNpuEnginePlacement.unknown,
  },
  resolvedSettings: resolvedSettings,
);

/// The owner's 32-byte output record for resolved-settings ABI 1.
final class LiteRtLmNativeNpuResolvedSettingsStruct extends Struct {
  /// Initialized by the caller before native preflight.
  @Uint32()
  external int structSize;

  /// Availability, executor selection, metadata and ring-buffer flags.
  @Uint32()
  external int flags;

  /// Options with an explicit metadata entry, including disabled entries.
  @Uint32()
  external int metadataPresentMask;

  /// Enabled values for options present in [metadataPresentMask].
  @Uint32()
  external int metadataValueMask;

  /// Options explicitly overridden by the engine settings.
  @Uint32()
  external int explicitOverrideMask;

  /// Enabled values for options present in [explicitOverrideMask].
  @Uint32()
  external int explicitValueMask;

  /// Enabled values after defaults, overrides and layout constraints.
  @Uint32()
  external int resolvedMask;

  /// Reserved for the owner ABI.
  @Uint32()
  external int reserved;
}

/// Native preflight signature with the additional ABI 1 output record.
typedef LiteRtLmNpuPreflightWithSettingsNative =
    Int Function(
      Pointer<Void>,
      Pointer<Pointer<Void>>,
      Pointer<Int32>,
      Pointer<Int32>,
      Pointer<LiteRtLmNativeNpuResolvedSettingsStruct>,
    );

/// Dart callable for the native resolved-settings preflight.
typedef LiteRtLmNpuPreflightWithSettingsDart =
    int Function(
      Pointer<Void>,
      Pointer<Pointer<Void>>,
      Pointer<Int32>,
      Pointer<Int32>,
      Pointer<LiteRtLmNativeNpuResolvedSettingsStruct>,
    );

/// Optional preflight export that also reports executor configuration.
const liteRtLmNpuPreflightWithSettingsSymbol =
    'litert_lm_native_npu_preflight_with_settings';

/// Why the runtime cannot provide resolved settings, or null for ABI 1.
String? liteRtLmNpuResolvedSettingsAbiUnsupported(DynamicLibrary library) {
  const versionSymbol = 'litert_lm_native_npu_resolved_settings_abi_version';
  const sizeSymbol = 'litert_lm_native_npu_resolved_settings_struct_size';
  for (final symbol in const [
    versionSymbol,
    sizeSymbol,
    liteRtLmNpuPreflightWithSettingsSymbol,
  ]) {
    if (!library.providesSymbol(symbol)) return 'runtime is missing $symbol';
  }
  final version = library.lookupFunction<Int32 Function(), int Function()>(
    versionSymbol,
  )();
  if (version != 1) return 'runtime reports NPU resolved-settings ABI $version';
  final size = library.lookupFunction<Uint32 Function(), int Function()>(
    sizeSymbol,
  )();
  if (size != 32) {
    return 'runtime reports an NPU resolved-settings struct size of $size bytes';
  }
  final dartSize = sizeOf<LiteRtLmNativeNpuResolvedSettingsStruct>();
  if (dartSize != 32) {
    return 'Dart NPU resolved-settings struct size is $dartSize bytes';
  }
  return null;
}

const _settingsAvailable = 1 << 0;
const _genericPluginPath = 1 << 1;
const _hasExecutorMetadata = 1 << 2;
const _hasNpuMetadata = 1 << 3;
const _usesRingbuffer = 1 << 4;
const _ringbufferForcedCacheUpdate = 1 << 5;

const _optionBits = {
  LiteRtLmNpuExecutorOption.neonGreedySampling: 1 << 0,
  LiteRtLmNpuExecutorOption.handwrittenMasking: 1 << 1,
  LiteRtLmNpuExecutorOption.handwrittenCacheUpdate: 1 << 2,
  LiteRtLmNpuExecutorOption.handwrittenPerLayerEmbeddings: 1 << 3,
  LiteRtLmNpuExecutorOption.nonGreedySampling: 1 << 4,
};

Map<LiteRtLmNpuExecutorOption, bool> _decodeOptions(int present, int values) =>
    {
      for (final MapEntry(:key, :value) in _optionBits.entries)
        if (present & value != 0) key: values & value != 0,
    };

/// Copies the native result before its allocation is freed.
LiteRtLmNpuResolvedSettings liteRtLmNpuResolvedSettingsFromWire(
  LiteRtLmNativeNpuResolvedSettingsStruct wire,
) {
  final flags = wire.flags;
  // A failing engine can leave metadata and masks before resolution completes.
  if (flags & _settingsAvailable == 0) {
    return const LiteRtLmNpuResolvedSettings.unavailable();
  }
  final genericPluginPath = flags & _genericPluginPath != 0;
  return LiteRtLmNpuResolvedSettings(
    genericPluginPath: genericPluginPath,
    hasExecutorMetadata: flags & _hasExecutorMetadata != 0,
    hasNpuMetadata: flags & _hasNpuMetadata != 0,
    usesRingbuffer: flags & _usesRingbuffer != 0,
    ringbufferForcedCacheUpdate: flags & _ringbufferForcedCacheUpdate != 0,
    metadataOptions: genericPluginPath
        ? const {}
        : _decodeOptions(wire.metadataPresentMask, wire.metadataValueMask),
    explicitOverrides: genericPluginPath
        ? const {}
        : _decodeOptions(wire.explicitOverrideMask, wire.explicitValueMask),
    resolvedOptions: {
      if (!genericPluginPath)
        for (final MapEntry(:key, :value) in _optionBits.entries)
          if (wire.resolvedMask & value != 0) key,
    },
  );
}

/// Shared path-free diagnostic for logs and the typed load adjustment.
String liteRtLmNpuMissingMetadataMessage(LiteRtLmNpuResolvedSettings settings) {
  final enabled = settings.resolvedOptions.isEmpty
      ? 'none'
      : settings.resolvedOptions.map((option) => option.name).join(', ');
  return 'LiteRT-LM NPU model lacks LlmNpuExecutorMetadata. '
      'Enabled resolved options: $enabled. '
      '${settings.ringbufferForcedCacheUpdate ? 'The ring-buffer KV cache forced handwritten cache updates. ' : ''}'
      'Refresh cached bundles from before 2026-11-05 if an updated bundle is available.';
}

/// Describes the runtime upgrade needed for optional settings diagnostics.
String liteRtLmNpuResolvedSettingsSkewWarning(String reason) =>
    'LiteRT-LM NPU resolved settings are unavailable: $reason. '
    'Use litert-lm-native $_npuResolvedSettingsRuntimeFloor or newer for '
    'resolved-settings ABI 1 (32 bytes).';

/// Native signature of the status/out NPU preflight call.
typedef LiteRtLmNpuPreflightNative =
    Int Function(
      Pointer<Void>,
      Pointer<Pointer<Void>>,
      Pointer<Int32>,
      Pointer<Int32>,
    );

/// Dart signature of the status/out NPU preflight call.
typedef LiteRtLmNpuPreflightDart =
    int Function(
      Pointer<Void>,
      Pointer<Pointer<Void>>,
      Pointer<Int32>,
      Pointer<Int32>,
    );

/// Engine preflight export.
const liteRtLmNpuPreflightSymbol = 'litert_lm_native_npu_preflight';

/// Turn allocation export.
const liteRtLmNpuTurnCreateSymbol = 'litert_lm_native_npu_turn_create';

/// Observed streaming send export.
const liteRtLmNpuSendStreamSymbol = 'litert_lm_native_npu_send_stream';

/// Turn observation export.
const liteRtLmNpuTurnReadSymbol = 'litert_lm_native_npu_turn_read';

/// Turn release export.
const liteRtLmNpuTurnDeleteSymbol = 'litert_lm_native_npu_turn_delete';

/// Why the library's placement ABI is unusable, or null if ABI 1 is present.
String? liteRtLmNpuPlacementAbiUnsupported(DynamicLibrary library) {
  const versionSymbol = 'litert_lm_native_npu_abi_version';
  for (final symbol in const [
    versionSymbol,
    liteRtLmNpuPreflightSymbol,
    liteRtLmNpuTurnCreateSymbol,
    'litert_lm_native_npu_send',
    liteRtLmNpuSendStreamSymbol,
    liteRtLmNpuTurnReadSymbol,
    liteRtLmNpuTurnDeleteSymbol,
  ]) {
    if (!library.providesSymbol(symbol)) return 'runtime is missing $symbol';
  }
  final version = library.lookupFunction<Int32 Function(), int Function()>(
    versionSymbol,
  )();
  return version == 1 ? null : 'runtime reports NPU placement ABI $version';
}

/// Resolves the optional per-turn progress reader when both ABI 1 exports exist.
int Function(Pointer<Void>)? liteRtLmNpuTurnProgressReader(
  DynamicLibrary library,
) {
  const version = 'litert_lm_native_npu_turn_progress_abi_version';
  const participating = 'litert_lm_native_npu_turn_participating';
  if (!library.providesSymbol(version) ||
      !library.providesSymbol(participating)) {
    return null;
  }
  final abiVersion = library.lookupFunction<Int32 Function(), int Function()>(
    version,
  )();
  if (abiVersion != 1) return null;
  return library.lookupFunction<
    Int32 Function(Pointer<Void>),
    int Function(Pointer<Void>)
  >(participating);
}

/// Decodes the owner ABI's per-turn execution result.
LiteRtLmNpuTurnPlacement liteRtLmNpuTurnFromWire(int placement) =>
    switch (placement) {
      1 => LiteRtLmNpuTurnPlacement.participated,
      2 => LiteRtLmNpuTurnPlacement.cpuFallback,
      3 => LiteRtLmNpuTurnPlacement.pending,
      4 => LiteRtLmNpuTurnPlacement.aborted,
      5 => LiteRtLmNpuTurnPlacement.released,
      _ => LiteRtLmNpuTurnPlacement.none,
    };
