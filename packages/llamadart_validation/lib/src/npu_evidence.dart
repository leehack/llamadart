import 'package:llamadart/llamadart.dart';

import 'manifest.dart';

/// Installed and hash-verified native dispatch inputs.
abstract interface class NpuDispatchHost {
  /// Installed, read-only Android native library directory.
  String get dispatchDirectory;

  /// Non-secret vendor, device and library identities recorded with every run.
  Map<String, dynamic> get identity;
}

/// Platform adapter for a hash-verified, same-process native dispatch probe.
abstract interface class NpuExecutionMonitor implements NpuDispatchHost {
  /// Schema, sync started/completed/failed, async submitted/failed, in-flight.
  List<int> snapshot();
}

/// Checks deltas, never confusing async acceptance or prior work with completion.
Map<String, dynamic> npuGenerationEvidence(List<int> before, List<int> after) {
  final shape =
      before.length == 7 &&
      after.length == 7 &&
      before[0] == 1 &&
      after[0] == 1 &&
      before.every((v) => v >= 0) &&
      after.every((v) => v >= 0);
  final monotonic =
      shape &&
      List.generate(5, (i) => after[i + 1] >= before[i + 1]).every((v) => v);
  final delta = monotonic
      ? [for (var i = 1; i < 6; i++) after[i] - before[i]]
      : <int>[];
  final verified =
      monotonic &&
      before[6] == 0 &&
      after[6] == 0 &&
      delta[0] > 0 &&
      delta[1] == delta[0] &&
      delta[2] == 0 &&
      delta[3] == 0 &&
      delta[4] == 0;
  return {
    'schema_version': 1,
    'before': before,
    'after': after,
    'verified': verified,
    'synchronous_completed': monotonic ? delta[1] : null,
    'placement': verified
        ? 'npu_participation_cpu_partitions_unknown'
        : 'unverified',
    'reason': verified
        ? 'Completed synchronous vendor calls during this generation; CPU partition coverage unknown'
        : 'Missing, reset, failed, in-flight or async-only execution proof',
  };
}

/// A chat stream can emit a stop chunk even if cancellation prevented a send.
bool noOutputForEarlyNpuCancel(Map<dynamic, dynamic> output) =>
    switch (output) {
      {'chunks': 0} => true,
      {
        'chunks': 1,
        'chunks_before_cancel': 0,
        'content': '',
        'thinking': '',
        'finish_reasons': ['stop'],
        'tool_call_deltas': [],
        'stream_completed': true,
        'completion_order_valid': true,
      } =>
        true,
      _ => false,
    };

/// Records terminal placement and distinguishes a requested abort from proof.
Map<String, dynamic> npuPlacementEvidence({
  required String compatibility,
  required String engine,
  required String turn,
  required bool cancelRequested,
  int schemaVersion = 2,
  int? turnId,
  int? previousTurnId,
  bool allowAbsentOnEarlyCancel = false,
}) {
  final admitted = compatibility == 'compatible' && engine == 'admitted';
  final hasTurnIdentity = schemaVersion >= 2;
  final hasFreshTurnId =
      turnId != null &&
      turnId > 0 &&
      (previousTurnId == null || turnId > previousTurnId);
  final currentTurn = !hasTurnIdentity || hasFreshTurnId;
  final verified = admitted && currentTurn && turn == 'participated';
  final aborted =
      admitted && currentTurn && turn == 'aborted' && cancelRequested;
  final absentOnEarlyCancel =
      hasTurnIdentity &&
      admitted &&
      cancelRequested &&
      allowAbsentOnEarlyCancel &&
      turn == 'none' &&
      turnId == null;
  return {
    'schema_version': schemaVersion,
    'abi': 1,
    'compatibility': compatibility,
    'engine': engine,
    'turn': turn,
    if (hasTurnIdentity) 'turn_id': turnId,
    if (hasTurnIdentity) 'previous_turn_id': previousTurnId,
    'verified': verified,
    'consistent': verified || aborted || absentOnEarlyCancel,
    'placement': verified
        ? 'npu_participation_cpu_partitions_unknown'
        : 'unverified',
    'reason': switch ((verified, aborted, absentOnEarlyCancel)) {
      (true, _, _) =>
        'Completed turn observed NPU participation; CPU partition coverage unknown',
      (_, true, _) => 'Requested cancellation aborted an admitted NPU turn',
      (_, _, true) => 'Requested early cancellation ended before a native send',
      _
          when hasTurnIdentity &&
              turnId != null &&
              previousTurnId != null &&
              turnId <= previousTurnId =>
        'Stale NPU placement report: turn_id $turnId did not advance past previous_turn_id $previousTurnId',
      _ => 'Missing or unsuccessful terminal NPU placement evidence',
    },
  };
}

/// Records executor configuration independently of placement evidence.
Map<String, dynamic> npuResolvedSettingsEvidence(
  LiteRtLmNpuResolvedSettings settings,
) => {
  'available': settings.available,
  'generic_plugin_path': settings.genericPluginPath,
  'has_executor_metadata': settings.hasExecutorMetadata,
  'has_npu_metadata': settings.hasNpuMetadata,
  'missing_npu_metadata': settings.missingNpuMetadata,
  'uses_ringbuffer': settings.usesRingbuffer,
  'ringbuffer_forced_cache_update': settings.ringbufferForcedCacheUpdate,
  'metadata_options': {
    for (final MapEntry(:key, :value) in settings.metadataOptions.entries)
      key.name: value,
  },
  'explicit_overrides': {
    for (final MapEntry(:key, :value) in settings.explicitOverrides.entries)
      key.name: value,
  },
  'resolved_options': settings.resolvedOptions
      .map((option) => option.name)
      .toList(),
};

/// Rejects an incompatible installed-app device before native library loading.
void validateNpuDevice(ValidationProfile profile, Map<String, dynamic> device) {
  final target = profile.data['npu_target'] as Map;
  final aliases = target['device_soc_models'] as List;
  if (device['abi'] != target['abi'] ||
      device['android_api'] is! int ||
      (device['android_api'] as int) < (target['minimum_android_api'] as int) ||
      !aliases.any(
        (soc) => '$soc'.toLowerCase() == '${device['soc_model']}'.toLowerCase(),
      )) {
    throw StateError(
      'NPU device identity does not match ${target['soc']} / ${target['abi']}',
    );
  }
}
