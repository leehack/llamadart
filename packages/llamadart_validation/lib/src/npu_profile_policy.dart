import 'manifest.dart';

/// Runtime lock for new builds of the legacy dispatch-probe profiles.
const npuRuntimeTag = '0.17.0-6';
const npuLiteRtRevision = '9fe5be45564c868408e6514c8aabb83e211a0911';
const npuDispatchHeaderHash =
    '11dd4d98bd084157ac987b1ee1951f3f96e2b3ca6b51a27c10e645686bf0e3ee';

const dispatchProbe = 'dispatch_probe';
const placementAbi1 = 'placement_abi_1';
const apkAsset = 'apk_asset';
const appPrivateStage = 'app_private_stage';

String npuEvidenceKind(Map target) {
  if (!target.containsKey('evidence')) return dispatchProbe;
  return switch (target['evidence']) {
    dispatchProbe => dispatchProbe,
    placementAbi1 => placementAbi1,
    _ => throw const ValidationProfileException(
      'Unknown NPU npu_target.evidence',
    ),
  };
}

String npuModelDelivery(Map target) {
  if (!target.containsKey('model_delivery')) return apkAsset;
  return switch (target['model_delivery']) {
    apkAsset => apkAsset,
    appPrivateStage => appPrivateStage,
    _ => throw const ValidationProfileException('Unknown NPU model delivery'),
  };
}

Map _placementKitLock(Map target) {
  final lock = target['kit_lock'];
  if (lock is! Map ||
      lock.length != 4 ||
      lock['runtime_tag'] is! String ||
      lock['dispatch_source'] is! String ||
      lock['dispatch_source_sha256'] is! String ||
      !RegExp(
        r'^[a-f0-9]{64}$',
      ).hasMatch(lock['dispatch_source_sha256'] as String) ||
      lock['dispatch_source_bytes'] is! int ||
      (lock['dispatch_source_bytes'] as int) < 1) {
    throw const ValidationProfileException(
      'placement_abi_1 requires a valid npu_target.kit_lock',
    );
  }
  return lock;
}

String npuLockedRuntimeTag(Map target) =>
    npuEvidenceKind(target) == placementAbi1
    ? _placementKitLock(target)['runtime_tag'] as String
    : npuRuntimeTag;

/// Legacy imports compare against the recorded runtime. New builds pass their
/// locked runtime here, while placement ABI 1 binds both to the profile lock.
bool npuKitIdentityMatches(Map target, Map kit, {required Object? runtimeTag}) {
  final placement = npuEvidenceKind(target) == placementAbi1;
  // Legacy installed-app receipts historically matched the supplied tag.
  if (kit['target'] != target['soc'] || kit['runtime_tag'] != runtimeTag) {
    return false;
  }
  if (!placement) {
    return kit['litert_revision'] == npuLiteRtRevision &&
        kit['dispatch_header_sha256'] == npuDispatchHeaderHash;
  }
  return kit['schema_version'] == 1 &&
      _placementKitLock(
        target,
      ).entries.every((entry) => kit[entry.key] == entry.value);
}
