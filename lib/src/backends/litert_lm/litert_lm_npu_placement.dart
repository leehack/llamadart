import 'dart:ffi';

import '../../core/engine/litert_lm_npu_placement_report.dart';
import '../../core/exceptions.dart';

const _npuPlacementRuntimeFloor = 'v0.20.0-1';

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
  int settlement,
) => LiteRtLmNpuPlacementReport(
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
);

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
