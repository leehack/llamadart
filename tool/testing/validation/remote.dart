import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'android_consumer.dart';
import 'bundle.dart';
import 'image_profile.dart';
import 'npu.dart';
import 'process.dart';
import 'speech_profile.dart';

Object? _freeze(Object? value) => value is Map
    ? Map<String, dynamic>.unmodifiable(
        value.map((key, item) => MapEntry(key as String, _freeze(item))),
      )
    : value is List
    ? List<dynamic>.unmodifiable(value.map(_freeze))
    : value;

// Budget inputs are decimal USD. Scaling their binary doubles can cross a cent
// boundary, so round the canonical decimal form with integer arithmetic.
BigInt _usdScaled(num value, int digits, {required bool roundUp}) {
  final parts = value.toString().toLowerCase().split('e');
  final decimal = parts.first.split('.');
  final coefficient = BigInt.parse(decimal.join());
  final exponent = parts.length == 1 ? 0 : int.parse(parts.last);
  final fractionalDigits = decimal.length == 1 ? 0 : decimal.last.length;
  final shift = exponent + digits - fractionalDigits;
  if (shift >= 0) return coefficient * BigInt.from(10).pow(shift);
  final divisor = BigInt.from(10).pow(-shift);
  final scaled = coefficient ~/ divisor;
  return roundUp && coefficient.remainder(divisor) != BigInt.zero
      ? scaled + BigInt.one
      : scaled;
}

BigInt _usdCents(num value, {required bool roundUp}) =>
    _usdScaled(value, 2, roundUp: roundUp);

/// Explicit provider/account configuration and immutable upload identity.
class RemotePlan {
  RemotePlan(Map<String, dynamic> input)
    : json = _freeze(input) as Map<String, dynamic> {
    validate();
  }
  final Map<String, dynamic> json;
  String get runId => json['run_id'] as String;
  String get target => json['target'] as String;
  String get project => json['project'] as String;
  String get account => json['account'] as String;
  String get bundle => json['bundle'] as String;
  String get profile => json['profile'] as String;
  Map<String, dynamic> get settings => json['settings'] as Map<String, dynamic>;
  bool get firebase => target.startsWith('firebase-');
  bool get blaze => firebase && settings['billing_mode'] == 'blaze';
  bool get windows => target == 'gce-windows-cuda';
  bool get gceArm64Cpu => target == 'gce-linux-arm64-cpu';
  bool get ddp => target.startsWith('ddp-');
  bool get allowsVirtualDevice => settings['allow_virtual_device'] == true;
  bool get mobile => firebase || ddp;
  bool get gceBudget => !mobile && settings.containsKey('budget');
  bool get gceApprovedCharges =>
      gceBudget &&
      settings['budget'] is Map &&
      (settings['budget'] as Map)['funding'] == 'approved_charges';
  int get gceDiskGb => settings['disk_gb'] as int? ?? (windows ? 60 : 40);
  String get mobilePlatform => target.endsWith('-ios') ? 'ios' : 'android';
  String get ddpBucket => 'ddp-$runId';
  bool get androidStagedModel => json['android_staged_model'] == true;
  String? get consumerVariant => androidConsumerVariant(profile);
  Map? get consumerDevice => settings['android_consumer_device'] as Map?;
  bool get iosStagedModel => json['ios_staged_model'] == true;
  bool get speechValidation => json['speech_validation'] == true;

  static const firebaseTimeoutMinutes = 20;
  static const ddpMaxTimeoutMinutes = 30;
  static const firebasePhysicalHourlyUsd = 5;
  int get testTimeoutMinutes =>
      settings['test_timeout_minutes'] as int? ?? firebaseTimeoutMinutes;
  bool get usesFreeAllowance =>
      blaze && (settings['budget'] as Map?)?['funding'] == 'free_allowance';

  static final _billingAccountPattern = RegExp(
    r'^[A-F0-9]{6}-[A-F0-9]{6}-[A-F0-9]{6}$',
  );

  bool get _hasBillingAccount {
    final account = settings['billing_account'];
    return account is String && _billingAccountPattern.hasMatch(account);
  }

  /// Gross cost reservation, before any free allowance or promotional credit.
  /// Fractional cents round up; exact decimal cents remain unchanged.
  int get reservedUsdCents {
    // A DDP session is billed per minute, so its reservation is the rate times
    // the timeout, not the budget receipt's own cap.
    final cents = ddp
        ? (_usdScaled(settings['usd_per_minute'] as num, 6, roundUp: true) *
                      BigInt.from(testTimeoutMinutes) +
                  BigInt.from(9999)) ~/
              BigInt.from(10000)
        : _usdCents(
            (settings['budget'] as Map)['maximum_run_usd'] as num,
            roundUp: true,
          );
    if (!cents.isValidInt) {
      throw StateError('USD reservation exceeds the supported integer range');
    }
    return cents.toInt();
  }

  void validate() {
    if (json['schema_version'] != 1 ||
        !const [
          'firebase-android',
          'firebase-ios',
          'gce-linux-cuda',
          'gce-windows-cuda',
          'gce-linux-arm64-cpu',
          'ddp-android',
          'ddp-ios',
        ].contains(target)) {
      throw const FormatException('Invalid remote target/schema');
    }
    for (final value in [runId, project, profile]) {
      if (!RegExp(r'^[a-z][a-z0-9-]{0,62}$').hasMatch(value)) {
        throw const FormatException('Invalid remote identifier');
      }
    }
    if (!RegExp(r'^[^\s@]+@[^\s@]+$').hasMatch(account)) {
      throw const FormatException('Explicit account email required');
    }
    if (settings.containsKey('allow_virtual_device') &&
        (target != 'ddp-android' ||
            settings['allow_virtual_device'] is! bool)) {
      throw const FormatException(
        'allow_virtual_device requires a boolean in a DDP Android plan',
      );
    }
    if (json.containsKey('android_staged_model') &&
        (!androidStagedModel ||
            (target != 'firebase-android' && target != 'ddp-android'))) {
      throw const FormatException(
        'Staged model plans require Firebase or DDP Android',
      );
    }
    if (json.containsKey('ios_staged_model') &&
        (!iosStagedModel || target != 'ddp-ios')) {
      throw const FormatException('iOS staged model plans require DDP iOS');
    }
    if (speechValidation != isMobileSpeechProfileId(profile) ||
        (json.containsKey('speech_validation') &&
            (!speechValidation || !ddp))) {
      throw const FormatException(
        'Mobile speech validation requires a DDP speech plan',
      );
    }
    if (consumerVariant != null) {
      final device = settings['android_consumer_device'];
      if (target != 'ddp-android' ||
          !androidStagedModel ||
          allowsVirtualDevice ||
          device is! Map ||
          device.length != 3 ||
          device['model'] is! String ||
          !RegExp(
            r'^[A-Za-z0-9][A-Za-z0-9 ._+()/:-]{0,99}$',
          ).hasMatch(device['model'] as String) ||
          device['api'] is! int ||
          (device['api'] as int) < 29 ||
          !const {'old', 'modern'}.contains(device['class'])) {
        throw const FormatException(
          'Consumer release plans require physical DDP Android, a staged model and an exact model/API/class tuple',
        );
      }
    } else if (settings.containsKey('android_consumer_device')) {
      throw const FormatException(
        'Consumer device facts require a consumer release profile',
      );
    }
    if (!p.isAbsolute(bundle) ||
        !RegExp(
          r'^[0-9a-f]{64}$',
        ).hasMatch(json['bundle_sha256'] as String? ?? '')) {
      throw const FormatException(
        'Absolute verified bundle and checksum required',
      );
    }
    if (firebase) {
      if (settings['test_timeout_minutes'] != null &&
          (settings['test_timeout_minutes'] is! int ||
              testTimeoutMinutes < 1 ||
              testTimeoutMinutes > firebaseTimeoutMinutes)) {
        throw const FormatException('Firebase timeout must be 1-20 minutes');
      }
      if (!const [null, 'spark', 'blaze'].contains(settings['billing_mode'])) {
        throw const FormatException(
          'Firebase billing_mode must be spark or blaze',
        );
      }
      if (blaze && !_hasBillingAccount) {
        throw const FormatException(
          'Blaze requires an exact billing account ID',
        );
      }
      for (final field in ['device_model', 'device_version']) {
        if (!RegExp(
          r'^[A-Za-z0-9_.-]+$',
        ).hasMatch(settings[field] as String? ?? '')) {
          throw FormatException('Exact Firebase $field required');
        }
      }
    } else if (ddp) {
      if (runId.length > 56) {
        throw const FormatException('DDP run ID must fit the bucket name');
      }
      if (!RegExp(
        r'^[a-z0-9][a-z0-9-]{0,62}$',
      ).hasMatch(settings['device'] as String? ?? '')) {
        throw const FormatException('Exact DDP device ID required');
      }
      final timeout = settings['test_timeout_minutes'];
      if (timeout is! int || timeout < 1 || timeout > ddpMaxTimeoutMinutes) {
        throw const FormatException('DDP timeout must be 1-30 minutes');
      }
      if (speechValidation &&
          timeout <
              mobileSpeechPlatformTimeoutMinutes(mobilePlatform, profile)) {
        throw const FormatException(
          'DDP timeout must leave time for the speech app to record failures',
        );
      }
      final rate = settings['usd_per_minute'];
      if (rate is! num || !rate.isFinite || rate <= 0) {
        throw const FormatException('DDP requires a positive USD per minute');
      }
    } else {
      for (final field in ['zone', 'machine_type', 'network', 'iap_tag']) {
        if (!RegExp(
          r'^[a-z0-9-]+$',
        ).hasMatch(settings[field] as String? ?? '')) {
          throw FormatException('Explicit GCE $field required');
        }
      }
      final image = settings['image'] as String? ?? '';
      if (!RegExp(
        r'^projects/[a-z0-9-]+/global/images/[a-z0-9-]+$',
      ).hasMatch(image)) {
        throw const FormatException(
          'Use an immutable GCE image, not an image family',
        );
      }
      if (gceArm64Cpu) {
        if (settings['machine_type'] != 't2a-standard-8' ||
            !const [null, false].contains(settings['gpu_ready_image']) ||
            settings['driver_version'] != null ||
            settings['accelerator'] != null) {
          throw const FormatException(
            'Linux arm64 CPU requires t2a-standard-8 without GPU settings',
          );
        }
      } else if (settings['gpu_ready_image'] != true ||
          (settings['driver_version'] as String? ?? '').isEmpty) {
        throw const FormatException(
          'A qualified GPU-ready image and expected driver version are required',
        );
      }
      if (settings['accelerator'] != null &&
          !RegExp(
            r'^[a-z0-9-]+$',
          ).hasMatch(settings['accelerator'] as String)) {
        throw const FormatException('Invalid accelerator type');
      }
      final minimumDisk = windows ? 50 : 20;
      if (gceDiskGb < minimumDisk || gceDiskGb > 100) {
        throw FormatException('Disk size must be $minimumDisk-100 GB');
      }
      if (gceApprovedCharges && !_hasBillingAccount) {
        throw const FormatException(
          'GCE approved charges require an exact billing account ID',
        );
      }
    }
  }

  /// Enforces dated quota, credit and spend authorization evidence.
  void validateBudget(DateTime now) {
    if (ddp) return _validateDdpBudget(now);
    if (gceBudget) return _validateGceBudget(now);
    final receipt = _receipt(firebase ? 'quota' : 'credit', now);
    if (firebase) {
      if ((receipt['remaining_physical'] as int? ?? 0) < 1) {
        throw StateError('No physical execution quota');
      }
      if (blaze) _validateBlazeBudget(now);
    } else {
      _validateCredit(receipt, now);
    }
  }

  Map _receipt(String name, DateTime now) {
    final receipt = settings[name];
    if (receipt is! Map) {
      throw StateError('Missing current $name evidence');
    }
    final verified = DateTime.tryParse(receipt['verified_at'] as String? ?? '');
    if (verified == null ||
        verified.isAfter(now) ||
        now.difference(verified) > const Duration(minutes: 15)) {
      throw StateError(
        'Budget evidence must be verified within the last 15 minutes',
      );
    }
    if ((receipt['evidence'] as String? ?? '').trim().isEmpty) {
      throw StateError('Budget evidence must identify its checked source');
    }
    return receipt;
  }

  void _validateCredit(Map receipt, DateTime now, {num? requiredUsd}) {
    final expiry = DateTime.tryParse(receipt['expires_at'] as String? ?? '');
    final balance = receipt['available_usd'] as num? ?? 0;
    final maximum = requiredUsd ?? receipt['maximum_run_usd'] as num? ?? 0;
    if (receipt['applicable'] != true ||
        expiry == null ||
        expiry.difference(now) < const Duration(hours: 2) ||
        !maximum.isFinite ||
        !balance.isFinite ||
        maximum <= 0 ||
        balance < maximum * 2) {
      throw StateError(
        'Credit must cover all run costs with reserve and expiry margin',
      );
    }
  }

  void _validateDdpBudget(DateTime now) {
    final budget = _receipt('budget', now);
    final start = DateTime.tryParse(budget['window_start'] as String? ?? '');
    final end = DateTime.tryParse(budget['expires_at'] as String? ?? '');
    final perRun = budget['maximum_run_usd'] as num? ?? 0;
    final total = budget['maximum_total_usd'] as num? ?? 0;
    if (start == null ||
        end == null ||
        start.isAfter(now) ||
        end.difference(now) < const Duration(hours: 1) ||
        end.difference(start) > const Duration(hours: 24) ||
        !perRun.isFinite ||
        !total.isFinite ||
        perRun <= 0 ||
        total < perRun ||
        _usdCents(perRun, roundUp: false) < BigInt.from(reservedUsdCents)) {
      throw StateError(
        'DDP requires a bounded budget covering the timeout at the per-minute rate',
      );
    }
  }

  void _validateGceBudget(DateTime now) {
    final budget = _receipt('budget', now);
    final start = DateTime.tryParse(budget['window_start'] as String? ?? '');
    final end = DateTime.tryParse(budget['expires_at'] as String? ?? '');
    final perRun = budget['maximum_run_usd'];
    final total = budget['maximum_total_usd'];
    final funding = budget['funding'];
    if (start == null ||
        end == null ||
        start.isAfter(now) ||
        end.difference(now) < const Duration(hours: 1) ||
        end.difference(start) > const Duration(hours: 24) ||
        perRun is! num ||
        total is! num ||
        !perRun.isFinite ||
        !total.isFinite ||
        perRun <= 0 ||
        total < perRun ||
        !const ['credit', 'approved_charges'].contains(funding)) {
      throw StateError('GCE requires a bounded, authorized gross-cost budget');
    }
    if (funding == 'credit') {
      _validateCredit(_receipt('credit', now), now, requiredUsd: total);
    }
  }

  void _validateBlazeBudget(DateTime now) {
    final budget = _receipt('budget', now);
    final start = DateTime.tryParse(budget['window_start'] as String? ?? '');
    final end = DateTime.tryParse(budget['expires_at'] as String? ?? '');
    final perRun = budget['maximum_run_usd'] as num? ?? 0;
    final total = budget['maximum_total_usd'] as num? ?? 0;
    if (start == null ||
        end == null ||
        start.isAfter(now) ||
        end.difference(now) < const Duration(hours: 1) ||
        end.difference(start) > const Duration(hours: 24) ||
        !perRun.isFinite ||
        !total.isFinite ||
        perRun < testTimeoutMinutes * firebasePhysicalHourlyUsd / 60 ||
        total < perRun ||
        !const [
          'credit',
          'approved_charges',
          'free_allowance',
        ].contains(budget['funding'])) {
      throw StateError(
        'Blaze requires a bounded, authorized gross-cost budget',
      );
    }
    if (budget['funding'] == 'credit') {
      _validateCredit(_receipt('credit', now), now, requiredUsd: total);
    } else if (usesFreeAllowance) {
      final allowance = _receipt('free_allowance', now);
      final remaining = allowance['remaining_physical_minutes'];
      if (remaining is! int ||
          remaining > 30 ||
          remaining < testTimeoutMinutes + 1 ||
          DateTime.parse(allowance['verified_at'] as String).isBefore(start)) {
        throw StateError(
          'Verified free minutes must cover the timeout plus a rounding reserve',
        );
      }
    }
  }
}

/// Safe categories, never provider response bodies or credential-bearing URLs.
enum RemoteFailureKind {
  authentication,
  http,
  timeout,
  transport,
  invalidResponse,
}

/// A provider failure whose journal representation cannot contain secrets.
class RemoteProviderFailure implements Exception {
  const RemoteProviderFailure(this.kind, {this.httpStatus});
  final RemoteFailureKind kind;
  final int? httpStatus;

  bool get retryable =>
      kind == RemoteFailureKind.timeout ||
      kind == RemoteFailureKind.transport ||
      (kind == RemoteFailureKind.http &&
          (httpStatus == 408 ||
              httpStatus == 429 ||
              (httpStatus != null && httpStatus! >= 500)));

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    if (httpStatus != null) 'http_status': httpStatus,
  };
}

/// An assessment step failure whose [message] is redacted, so the controller
/// records it as the run's `error`.
class ValidationAssessmentFailure implements Exception {
  const ValidationAssessmentFailure(this.message);
  final String message;

  @override
  String toString() => message;
}

Map<String, dynamic> _safeFailure(Object error, String operation) => {
  'operation': operation,
  'error_type': error.runtimeType.toString(),
  if (error is RemoteProviderFailure) ...error.toJson(),
};

/// Provider adapter boundary exercised with deterministic fake responses.
abstract interface class RemoteProvider {
  Future<Map<String, dynamic>> preflight(RemotePlan plan);
  Future<Map<String, dynamic>> identify(RemotePlan plan, String remoteId);
  Future<Map<String, dynamic>> start(
    RemotePlan plan,
    void Function(Map<String, dynamic>) checkpoint,
  );
  Future<Map<String, dynamic>> status(
    RemotePlan plan,
    Map<String, dynamic> remote,
  );
  Future<void> collect(
    RemotePlan plan,
    Map<String, dynamic> remote,
    Directory output,
  );
  Future<Map<String, dynamic>> cleanup(
    RemotePlan plan,
    Map<String, dynamic> remote,
  );
}

class _OperationLock {
  _OperationLock(this.file, this.onRelease);
  final RandomAccessFile file;
  final void Function() onRelease;
  void release() {
    try {
      file.unlockSync();
    } finally {
      file.closeSync();
      onRelease();
    }
  }
}

/// Binds uploaded and replayed bundles to the saved target, including GCE ABI.
void requireRemoteBundleTarget(RemotePlan plan, Map<String, dynamic> manifest) {
  final expectedTarget = plan.mobile ? plan.mobilePlatform : 'desktop';
  if (manifest['target'] != expectedTarget) {
    throw StateError('Bundle target mismatch');
  }
  if (plan.mobile && manifest['profile'] != plan.profile) {
    throw StateError('Compiled mobile profile mismatch');
  }
  if (plan.androidStagedModel != (manifest['android_staged_model'] == true)) {
    throw StateError('Android staged model plan and bundle mismatch');
  }
  if (plan.consumerVariant != manifest[consumerBundleField] ||
      (plan.consumerVariant == null &&
          manifest.containsKey(consumerBundleField))) {
    throw StateError('Android consumer release plan and bundle mismatch');
  }
  if (plan.iosStagedModel != (manifest['ios_staged_model'] == true)) {
    throw StateError('iOS staged model plan and bundle mismatch');
  }
  if (plan.speechValidation != manifest.containsKey('speech_lock_sha256')) {
    throw StateError('Speech plan and bundle mismatch');
  }
  if (!plan.mobile) {
    final os = plan.windows ? 'windows' : 'linux';
    final arch = plan.gceArm64Cpu ? 'arm64' : 'x64';
    if (manifest['build_os'] != os || manifest['build_abi'] != '${os}_$arch') {
      throw StateError('GCE requires a matching $arch OS bundle');
    }
  }
}

bool _supportsGceProfile(RemotePlan plan, Map profile) {
  final backend = profile['backend'];
  if (plan.gceArm64Cpu && backend != 'cpu') return false;
  return switch (profile['runtime']) {
    'gguf' => const ['cpu', 'cuda', 'vulkan'].contains(backend),
    'litert' => const ['cpu', 'gpu'].contains(backend),
    _ => false,
  };
}

/// Persists intent before mutation and never replaces an uncertain submission.
class RemoteController {
  static final _lockedRoots = <String>{};
  RemoteController(
    this.root,
    this.provider, {
    DateTime Function()? now,
    Future<void> Function(Duration)? delay,
    this.assess,
  }) : now = now ?? DateTime.now,
       delay = delay ?? Future<void>.delayed;
  final Future<bool> Function(RemotePlan, Directory)? assess;
  bool cancelled = false;
  void cancel() => cancelled = true;
  final Directory root;
  final RemoteProvider provider;
  final DateTime Function() now;
  final Future<void> Function(Duration) delay;

  File _journal(String id) => File(p.join(root.path, id, 'orchestration.json'));
  void _save(String id, Map<String, dynamic> state) {
    final file = _journal(id);
    file.parent.createSync(recursive: true);
    final temporary = File('${file.path}.tmp');
    temporary.writeAsStringSync(jsonEncode(state), flush: true);
    temporary.renameSync(file.path);
  }

  Map<String, dynamic> read(String id) =>
      jsonDecode(_journal(id).readAsStringSync()) as Map<String, dynamic>;

  /// Validates all local dispatch inputs without contacting the provider.
  Future<void> dryRun(RemotePlan plan) async {
    plan.validateBudget(now().toUtc());
    await _verifyUpload(plan);
  }

  Future<void> _verifyUpload(RemotePlan plan) async {
    final bundle = Directory(plan.bundle);
    final manifest = await verifyBundle(bundle);
    if (manifest['source_dirty'] != false) {
      throw StateError('Remote runs require a clean committed bundle');
    }
    requireRemoteBundleTarget(plan, manifest);
    final digest = await sha256
        .bind(File(p.join(bundle.path, 'bundle-manifest.json')).openRead())
        .first;
    if (digest.toString() != plan.json['bundle_sha256']) {
      throw StateError('Bundle changed after planning');
    }
    // verifyBundle already binds speech sidecars, the lock and the test target.
    if (plan.consumerVariant != null || plan.speechValidation) return;
    final profileFile = File(
      p.join(
        bundle.path,
        plan.mobile ? 'profile.json' : 'assets/profiles/${plan.profile}.json',
      ),
    );
    final profile = jsonDecode(profileFile.readAsStringSync()) as Map;
    requireRemoteNpuDelivery(profile, plan.target);
    final npu = manifest['npu'];
    final validNpu =
        plan.target == 'firebase-android' &&
        npu is Map &&
        npu['schema_version'] == 1 &&
        profile['backend'] == 'npu' &&
        npu['runtime_tag'] ==
            npuLockedRuntimeTag(profile['npu_target'] as Map) &&
        npu['model_sha256'] == (profile['model'] as Map?)?['sha256'] &&
        npu['device_model'] == plan.settings['device_model'] &&
        manifest['execution_path'] == profile['execution_path'];
    requireExecutableValidationProfile(profile, verifiedAndroidKit: validNpu);
    if (isImageGenerationProfile(profile)) {
      requireImageGenerationProfile(profile, manifest['target'] as String);
      if (manifest['test_target'] != imageProfileTestTarget(profile) ||
          manifest['stable_diffusion_tag'] is! String) {
        throw StateError('Image bundle lacks its test target or runtime pin');
      }
    }
    if (profile['backend'] == 'npu') {
      var checkout = Directory.current.absolute;
      while (!File(
        p.join(checkout.path, 'tool/testing/validation/check_npu_apk.py'),
      ).existsSync()) {
        if (checkout.parent.path == checkout.path) {
          throw StateError('Cannot locate NPU APK verifier');
        }
        checkout = checkout.parent;
      }
      await verifyNpuApks(checkout.path, bundle);
    }
    if (profile['id'] != plan.profile ||
        (!plan.mobile && !_supportsGceProfile(plan, profile))) {
      throw StateError('Profile/backend is incompatible with remote target');
    }
  }

  /// Executes one attempt. Reusing an ID cannot consume quota twice.
  Future<Map<String, dynamic>> run(RemotePlan plan) async {
    root.createSync(recursive: true);
    final lock = _lock();
    // The duplicate check must be inside the same lock as dispatch.
    if (_journal(plan.runId).existsSync()) {
      lock.release();
      throw StateError('Run already exists; use status, collect or cleanup');
    }
    var started = false;
    final state = <String, dynamic>{
      'schema_version': 1,
      'plan': plan.json,
      'phase': 'PREFLIGHT',
      'cleanup': 'NOT_REQUIRED',
      'remote': <String, dynamic>{},
    };
    try {
      for (final directory in root.listSync().whereType<Directory>()) {
        final file = File(p.join(directory.path, 'orchestration.json'));
        if (!file.existsSync()) continue;
        final prior = jsonDecode(file.readAsStringSync()) as Map;
        if (prior['cleanup'] != 'VERIFIED' &&
            prior['cleanup'] != 'NOT_REQUIRED') {
          throw StateError('An earlier remote run has unresolved cleanup');
        }
      }
      plan.validateBudget(now().toUtc());
      if (plan.firebase) {
        final cutoff = plan.blaze
            ? DateTime.parse(
                (plan.settings['budget'] as Map)['window_start'] as String,
              )
            : now().toUtc().subtract(const Duration(hours: 24));
        var count = 0;
        var reserved = BigInt.zero;
        var reservedMinutes = 0;
        final allowanceChecked = plan.usesFreeAllowance
            ? DateTime.parse(
                (plan.settings['free_allowance'] as Map)['verified_at']
                    as String,
              )
            : null;
        for (final directory in root.listSync().whereType<Directory>()) {
          final file = File(p.join(directory.path, 'orchestration.json'));
          if (file.existsSync()) {
            final previous = jsonDecode(file.readAsStringSync()) as Map;
            if ((DateTime.tryParse(
                      previous['dispatched_at'] as String? ?? '',
                    )?.isBefore(cutoff) ==
                    false) &&
                (previous['plan'] as Map?)?['project'] == plan.project &&
                ((previous['plan'] as Map?)?['target'] as String? ?? '')
                    .startsWith('firebase-')) {
              count++;
              if (plan.blaze &&
                  ((previous['plan'] as Map?)?['settings']
                          as Map?)?['billing_mode'] ==
                      'blaze') {
                final cost = previous['reserved_usd_cents'];
                if (cost is! int || cost <= 0) {
                  throw StateError(
                    'Earlier Blaze submission has no cost reservation',
                  );
                }
                reserved += BigInt.from(cost);
                final dispatched = DateTime.parse(
                  previous['dispatched_at'] as String,
                );
                if (allowanceChecked != null &&
                    !dispatched.isBefore(allowanceChecked)) {
                  final minutes = previous['reserved_physical_minutes'];
                  if (minutes is! int || minutes <= 0) {
                    throw StateError(
                      'Earlier Blaze submission has no minute reservation',
                    );
                  }
                  reservedMinutes += minutes;
                }
              }
            }
          }
        }
        if (plan.blaze) {
          final total =
              (plan.settings['budget'] as Map)['maximum_total_usd'] as num;
          if (reserved + BigInt.from(plan.reservedUsdCents) >
              _usdCents(total, roundUp: false)) {
            throw StateError(
              'Blaze budget is already reserved by earlier submissions',
            );
          }
          state['reserved_usd_cents'] = plan.reservedUsdCents;
          state['reserved_physical_minutes'] = plan.testTimeoutMinutes + 1;
          if (plan.usesFreeAllowance &&
              reservedMinutes + plan.testTimeoutMinutes + 1 >
                  (plan.settings['free_allowance']
                      as Map)['remaining_physical_minutes']) {
            throw StateError(
              'Free minutes are already reserved by earlier submissions',
            );
          }
        } else if (count >= 4) {
          throw StateError(
            'Four physical submissions already dispatched in the last 24 hours',
          );
        }
      } else if (plan.ddp || plan.gceBudget) {
        _requireBudgetRoom(plan);
        state['reserved_usd_cents'] = plan.reservedUsdCents;
      }
      await _verifyUpload(plan);
      if (plan.consumerVariant != null) {
        final run = Directory(p.join(root.path, plan.runId));
        Directory(p.join(run.path, 'consumer')).createSync(recursive: true);
        for (final member in [
          'bundle-manifest.json',
          ...consumerReceiptPaths,
        ]) {
          File(p.join(plan.bundle, member)).copySync(p.join(run.path, member));
        }
      }
      (state['remote'] as Map).addAll(await provider.preflight(plan));
      plan.validateBudget(now().toUtc());
      if (cancelled) throw StateError('Cancelled before submission');
      state['phase'] = 'SUBMITTING';
      state['cleanup'] = 'UNKNOWN';
      state['dispatched_at'] = now().toUtc().toIso8601String();
      state['deadline'] = now()
          .toUtc()
          .add(
            Duration(
              minutes: plan.ddp
                  ? plan.testTimeoutMinutes + 30
                  : plan.firebase && !plan.androidStagedModel
                  ? 45
                  : 60,
            ),
          )
          .toIso8601String();
      _save(plan.runId, state);
      started = true;
      final startedRemote = await provider.start(plan, (remote) {
        (state['remote'] as Map).addAll(remote);
        _save(plan.runId, state);
        if (cancelled) throw StateError('Cancelled during setup');
      });
      (state['remote'] as Map).addAll(startedRemote);
      state['phase'] = 'RUNNING';
      _save(plan.runId, state);
      final deadline = DateTime.parse(state['deadline'] as String);
      var consecutivePollFailures = 0;
      while (true) {
        if (cancelled) throw StateError('Run cancelled by operator');
        if (!now().isBefore(deadline)) {
          throw TimeoutException('Remote run deadline exceeded');
        }
        final Map<String, dynamic> result;
        try {
          result = await provider.status(
            plan,
            Map<String, dynamic>.from(state['remote'] as Map),
          );
          consecutivePollFailures = 0;
        } on RemoteProviderFailure catch (error) {
          consecutivePollFailures++;
          final failures =
              state.putIfAbsent('poll_failures', () => <dynamic>[]) as List;
          failures.add({
            ..._safeFailure(error, 'status'),
            'attempt': consecutivePollFailures,
          });
          if (failures.length > 16) failures.removeAt(0);
          _save(plan.runId, state);
          if (!error.retryable ||
              consecutivePollFailures >= 3 ||
              !now().isBefore(deadline)) {
            rethrow;
          }
          await delay(Duration(seconds: consecutivePollFailures * 2));
          continue;
        }
        (state['remote'] as Map).addAll(result);
        _save(plan.runId, state);
        if (result['terminal'] == true) break;
        if (!now().isBefore(deadline)) {
          throw TimeoutException('Remote run deadline exceeded');
        }
        await delay(const Duration(seconds: 15));
      }
      state['phase'] = 'COLLECTING';
      _save(plan.runId, state);
      await provider.collect(
        plan,
        Map<String, dynamic>.from(state['remote'] as Map),
        Directory(p.join(root.path, plan.runId, 'remote-results')),
      );
      state['collection'] = 'COMPLETE';
    } catch (error) {
      final failedSession = (state['remote'] as Map)['session_id'];
      state['failure'] = {
        ..._safeFailure(error, state['phase'] as String),
        if (plan.ddp && failedSession is String) 'session_id': failedSession,
      };
      state['error'] = error is LocalNpuDeliveryRequired
          ? error.message
          : 'Remote operation failed (${error.runtimeType}); inspect journal failure diagnostics';
      state['phase'] = started ? 'INTERRUPTED' : 'PREFLIGHT_FAILED';
      _save(plan.runId, state);
    } finally {
      if (started) {
        // GCE results must be retrieved before deleting its disk. Firebase
        // artifacts remain available and must be collected after cancellation.
        if (!plan.firebase &&
            state['collection'] != 'COMPLETE' &&
            (state['remote'] as Map).isNotEmpty) {
          try {
            await provider.collect(
              plan,
              Map<String, dynamic>.from(state['remote'] as Map),
              Directory(p.join(root.path, plan.runId, 'remote-results')),
            );
            state['collection'] = 'COMPLETE';
          } catch (_) {
            state['collection'] = 'INCOMPLETE';
          }
        }
        try {
          final cleanup = await provider.cleanup(
            plan,
            _cleanupRemote(plan, state),
          );
          state['cleanup_details'] = cleanup;
          state['cleanup'] = cleanup['verified'] == true
              ? 'VERIFIED'
              : 'UNKNOWN';
        } catch (_) {
          state['cleanup'] = 'UNKNOWN';
        }
        if (plan.firebase &&
            state['collection'] != 'COMPLETE' &&
            (state['remote'] as Map).isNotEmpty) {
          try {
            final terminal = await provider.status(
              plan,
              Map<String, dynamic>.from(state['remote'] as Map),
            );
            (state['remote'] as Map).addAll(terminal);
            if (terminal['terminal'] != true) {
              throw StateError(
                'Final Firebase artifacts are not available yet',
              );
            }
            await provider.collect(
              plan,
              Map<String, dynamic>.from(state['remote'] as Map),
              Directory(p.join(root.path, plan.runId, 'remote-results')),
            );
            state['collection'] = 'COMPLETE';
          } catch (error) {
            state['collection'] = 'INCOMPLETE';
            state['collection_failure'] = _safeFailure(
              error,
              'collect_terminal',
            );
          }
        }
        await _finishAssessment(plan, state);
        _save(plan.runId, state);
        File(p.join(root.path, plan.runId, 'cleanup.json')).writeAsStringSync(
          jsonEncode({
            'status': state['cleanup'],
            'details': state['cleanup_details'],
          }),
          flush: true,
        );
      }
      lock.release();
    }
    return state;
  }

  /// Includes earlier submissions for this provider and project in the window.
  void _requireBudgetRoom(RemotePlan plan) {
    final budget = plan.settings['budget'] as Map;
    final provider = plan.ddp ? 'DDP' : 'GCE';
    final start = DateTime.parse(budget['window_start'] as String);
    var reserved = BigInt.from(plan.reservedUsdCents);
    for (final directory in root.listSync().whereType<Directory>()) {
      final file = File(p.join(directory.path, 'orchestration.json'));
      if (!file.existsSync()) continue;
      final previous = jsonDecode(file.readAsStringSync()) as Map;
      final earlier = previous['plan'] as Map?;
      final target = earlier?['target'] as String? ?? '';
      final sameProvider = plan.ddp
          ? target.startsWith('ddp-')
          : target.startsWith('gce-') &&
                ((earlier?['settings'] as Map?)?.containsKey('budget') ??
                    false);
      if (DateTime.tryParse(
                previous['dispatched_at'] as String? ?? '',
              )?.isBefore(start) !=
              false ||
          earlier?['project'] != plan.project ||
          !sameProvider) {
        continue;
      }
      final cost = previous['reserved_usd_cents'];
      if (cost is! int || cost <= 0) {
        throw StateError(
          'Earlier $provider submission has no cost reservation',
        );
      }
      reserved += BigInt.from(cost);
    }
    if (reserved >
        _usdCents(budget['maximum_total_usd'] as num, roundUp: false)) {
      throw StateError(
        '$provider budget is already reserved by earlier submissions',
      );
    }
  }

  /// DDP results live in the run's own bucket, so cleanup must know whether
  /// they were retrieved before it may delete that bucket.
  Map<String, dynamic> _cleanupRemote(
    RemotePlan plan,
    Map<String, dynamic> state,
  ) => {
    ...Map<String, dynamic>.from(state['remote'] as Map),
    if (plan.ddp) 'results_collected': state['collection'] == 'COMPLETE',
  };

  _OperationLock _lock() {
    root.createSync(recursive: true);
    final key = root.resolveSymbolicLinksSync();
    if (_lockedRoots.contains(key)) {
      throw StateError('Another remote operation is active');
    }
    final file = File(
      p.join(root.path, '.remote.lock'),
    ).openSync(mode: FileMode.append);
    _lockedRoots.add(key);
    try {
      // OS-held lock releases on process exit, without deleting another owner's file.
      file.lockSync(FileLock.exclusive);
      return _OperationLock(file, () => _lockedRoots.remove(key));
    } catch (_) {
      _lockedRoots.remove(key);
      file.closeSync();
      throw StateError('Another remote operation is active');
    }
  }

  Future<void> _finishAssessment(
    RemotePlan plan,
    Map<String, dynamic> state,
  ) async {
    final remote = state['remote'] as Map;
    final providerPassed = savedProviderPassed(plan, remote);
    var assertions = false;
    final previousFailure = state.remove('assessment_error');
    if (previousFailure != null && state['error'] == previousFailure) {
      state['error'] = null;
    }
    if (state['collection'] == 'COMPLETE' && assess != null) {
      try {
        assertions = await assess!(
          plan,
          Directory(p.join(root.path, plan.runId)),
        );
      } on ValidationAssessmentFailure catch (failure) {
        state['assessment'] = 'INCOMPLETE';
        if (state['error'] == null) {
          state['error'] = state['assessment_error'] = failure.message;
        }
      } catch (_) {
        state['assessment'] = 'INCOMPLETE';
      }
    }

    if (providerPassed && assertions) _recoverPollingFailure(plan, state);
    final deviceHardware = remote['device_hardware_type'];
    final passed =
        providerPassed &&
        assertions &&
        state['error'] == null &&
        state['cleanup'] == 'VERIFIED';
    state['qualified'] =
        passed && !plan.speechValidation && deviceHardware != 'VIRTUAL';
    if (plan.speechValidation) state['speech_functional_passed'] = passed;
    if (deviceHardware == 'VIRTUAL') state['packaging_passed'] = passed;
    if (state['collection'] == 'COMPLETE' && state['cleanup'] == 'VERIFIED') {
      state['phase'] = passed ? 'COMPLETE' : 'FAILED';
    }
    File(
      p.join(root.path, plan.runId, 'remote-summary.json'),
    ).writeAsStringSync(
      jsonEncode({
        'qualified': state['qualified'],
        if (plan.speechValidation) 'speech_functional_passed': passed,
        'device_hardware_type': ?deviceHardware,
        if (deviceHardware == 'VIRTUAL') 'packaging_passed': passed,
        'provider_passed': providerPassed,
        'assertions_passed': assertions,
        'cleanup': state['cleanup'],
        'collection': state['collection'],
        'error': state['error'],
        if (state['recovered_events'] != null)
          'recovered_events': state['recovered_events'],
      }),
      flush: true,
    );
  }

  /// A poll timeout is transient once collection and cleanup completed for the
  /// session it hit; the assessed journal then decides the verdict.
  void _recoverPollingFailure(RemotePlan plan, Map<String, dynamic> state) {
    final failure = state['failure'];
    final session = (state['remote'] as Map)['session_id'];
    if (!plan.ddp ||
        state['error'] == null ||
        state['collection'] != 'COMPLETE' ||
        state['cleanup'] != 'VERIFIED' ||
        failure is! Map ||
        failure['operation'] != 'RUNNING' ||
        failure['error_type'] != 'TimeoutException' ||
        session is! String ||
        failure['session_id'] != session) {
      return;
    }
    (state.putIfAbsent('recovered_events', () => <dynamic>[]) as List).add({
      ...failure,
      'error': state['error'],
      'recovered_at': now().toUtc().toIso8601String(),
    });
    state['error'] = null;
    state.remove('failure');
  }

  /// Reads a saved run under the lifecycle lock, without consulting a provider.
  Future<Map<String, dynamic>> reassess(
    String id,
    Directory output, {
    required Future<Map<String, dynamic>> Function(Directory, Directory) replay,
  }) async {
    if (!RegExp(r'^qa-[a-z0-9-]+$').hasMatch(id)) {
      throw const FormatException('Invalid run ID');
    }
    final lock = _lock();
    try {
      return await replay(Directory(p.join(root.path, id)), output);
    } finally {
      lock.release();
    }
  }

  /// Recovery operations use saved IDs under the same lock; never resubmit.
  Future<Map<String, dynamic>> recover(
    String id,
    String action, {
    String? remoteId,
  }) async {
    if (!RegExp(r'^[a-z][a-z0-9-]{0,62}$').hasMatch(id)) {
      throw const FormatException('Invalid run id');
    }
    final lock = _lock();
    Map<String, dynamic>? recoveryState;
    try {
      final state = read(id);
      recoveryState = state;
      final plan = RemotePlan(Map<String, dynamic>.from(state['plan'] as Map));
      final remote = Map<String, dynamic>.from(state['remote'] as Map);
      if (action == 'reconcile') {
        if (remoteId == null || state['dispatched_at'] == null) {
          throw StateError(
            'Reconciliation requires a submitted run and remote ID',
          );
        }
        final key = plan.ddp
            ? 'session_id'
            : plan.firebase
            ? 'matrix_id'
            : 'instance_id';
        if (remote[key] != null && remote[key] != remoteId) {
          throw StateError('Cannot replace an established remote identity');
        }
        final identified = await provider.identify(plan, remoteId);
        if (identified[key] != remoteId) {
          throw StateError('Provider did not establish the requested identity');
        }
        remote.addAll(identified);
        state['remote'] = remote;
        state['reconciled_at'] = now().toUtc().toIso8601String();
        // Persist identity before report generation or a later cleanup operation.
        _save(id, state);
      } else if (action == 'status') {
        remote.addAll(await provider.status(plan, remote));
        state['remote'] = remote;
      } else if (action == 'collect') {
        state['collection'] = 'INCOMPLETE';
        state['qualified'] = false;
        _save(id, state);
        if (plan.mobile) {
          remote.addAll(await provider.status(plan, remote));
          state['remote'] = remote;
          _save(id, state);
          if (remote['terminal'] != true) {
            throw StateError('Mobile collection requires terminal status');
          }
        }
        await provider.collect(
          plan,
          remote,
          Directory(p.join(root.path, id, 'remote-results')),
        );
        state['collection'] = 'COMPLETE';
      } else if (action == 'cleanup') {
        if (plan.firebase) {
          // A legacy collection may contain only a queued snapshot. Cleanup
          // changes provider state, so explicit recollection is required.
          state['collection'] = 'INCOMPLETE';
          state['qualified'] = false;
          _save(id, state);
        }
        final result = await provider.cleanup(
          plan,
          _cleanupRemote(plan, state),
        );
        state['cleanup_details'] = result;
        state['cleanup'] = result['verified'] == true ? 'VERIFIED' : 'UNKNOWN';
        File(p.join(root.path, id, 'cleanup.json')).writeAsStringSync(
          jsonEncode({'status': state['cleanup'], 'details': result}),
          flush: true,
        );
        _save(id, state);
        if (plan.firebase) {
          remote.addAll(await provider.status(plan, remote));
          state['remote'] = remote;
        }
      } else {
        throw const FormatException('Unknown recovery action');
      }
      await _finishAssessment(plan, state);
      _save(id, state);
      return state;
    } catch (error) {
      final state = recoveryState;
      if (state != null) {
        state['collection'] = 'INCOMPLETE';
        state['recovery_failure'] = _safeFailure(error, 'recovery_$action');
        await _finishAssessment(
          RemotePlan(Map<String, dynamic>.from(state['plan'] as Map)),
          state,
        );
        _save(id, state);
      }
      rethrow;
    } finally {
      lock.release();
    }
  }
}

/// gcloud transport with explicit account/project, never global config changes.
class GcloudProvider implements RemoteProvider {
  GcloudProvider({
    this.execute = executeCommand,
    this.gcloud = 'gcloud',
    http.Client Function()? createHttpClient,
  }) : createHttpClient = createHttpClient ?? http.Client.new,
       _ddp = DdpProvider(execute: execute, gcloud: gcloud);
  final CommandExecutor execute;
  final String gcloud;
  final http.Client Function() createHttpClient;
  final DdpProvider _ddp;

  @override
  Future<Map<String, dynamic>> identify(
    RemotePlan plan,
    String remoteId,
  ) async {
    if (plan.ddp) return _ddp.identify(plan, remoteId);
    if (plan.firebase) {
      final value = await matrix(plan, remoteId);
      final labels =
          ((value['clientInfo'] as Map?)?['clientInfoDetails'] as List? ?? [])
              .whereType<Map>()
              .where((item) => item['key'] == 'matrixLabel')
              .toList();
      if (value['projectId'] != plan.project ||
          value['testMatrixId'] != remoteId ||
          labels.length != 1 ||
          labels.single['value'] != plan.runId) {
        throw StateError('Matrix project, ID or run label mismatch');
      }
      return {'matrix_id': remoteId, 'matrix': value};
    }
    if (!RegExp(r'^[0-9]+$').hasMatch(remoteId)) {
      throw const FormatException('Expected the numeric GCE instance ID');
    }
    final vm = await _describeVm(plan);
    final disks = (vm['disks'] as List? ?? []).whereType<Map>().toList();
    final disk =
        '/projects/${plan.project}/zones/${plan.settings['zone']}/disks/${plan.runId}';
    if (vm['id'] != remoteId ||
        vm['name'] != plan.runId ||
        (vm['labels'] as Map?)?['llamadart-validation'] != plan.runId ||
        !(vm['zone'] as String? ?? '').endsWith(
          '/zones/${plan.settings['zone']}',
        ) ||
        disks.length != 1 ||
        disks.single['boot'] != true ||
        disks.single['autoDelete'] != true ||
        !(disks.single['source'] as String? ?? '').endsWith(disk)) {
      throw StateError('VM identity or owned boot disk mismatch');
    }
    return {
      'instance_id': remoteId,
      'creation_confirmed': true,
      'disks': [disks.single['source']],
    };
  }

  Future<CommandResult> command(
    RemotePlan plan,
    List<String> args, {
    String? directory,
    Duration? timeout,
  }) => execute(
    gcloud,
    [
      ...args,
      '--project=${plan.project}',
      '--account=${plan.account}',
      '--quiet',
    ],
    directory: directory,
    timeout: timeout,
  );

  Future<Map<String, dynamic>> matrix(
    RemotePlan plan,
    String id, {
    bool cancel = false,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) {
      throw const FormatException('Invalid matrix ID');
    }
    final token = await execute(gcloud, [
      'auth',
      'print-access-token',
      '--account=${plan.account}',
    ]);
    if (token.code != 0) {
      throw const RemoteProviderFailure(RemoteFailureKind.authentication);
    }
    final client = createHttpClient();
    try {
      final url = Uri.parse(
        'https://testing.googleapis.com/v1/projects/${plan.project}/testMatrices/$id${cancel ? ':cancel' : ''}',
      );
      final headers = {'Authorization': 'Bearer ${token.output.trim()}'};
      final response =
          await (cancel
                  ? client.post(url, headers: headers)
                  : client.get(url, headers: headers))
              .timeout(const Duration(seconds: 45));
      if (response.statusCode != 200) {
        throw RemoteProviderFailure(
          RemoteFailureKind.http,
          httpStatus: response.statusCode,
        );
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        throw const RemoteProviderFailure(RemoteFailureKind.invalidResponse);
      }
      return decoded;
    } on TimeoutException {
      throw const RemoteProviderFailure(RemoteFailureKind.timeout);
    } on SocketException {
      throw const RemoteProviderFailure(RemoteFailureKind.transport);
    } on http.ClientException {
      throw const RemoteProviderFailure(RemoteFailureKind.transport);
    } on FormatException {
      throw const RemoteProviderFailure(RemoteFailureKind.invalidResponse);
    } finally {
      client.close();
    }
  }

  @override
  Future<Map<String, dynamic>> preflight(RemotePlan plan) async {
    if (plan.ddp) return _ddp.preflight(plan);
    if (Platform.isWindows && !plan.firebase) {
      throw UnsupportedError(
        'Run the GCE controller on macOS/Linux; Windows is supported as a test guest',
      );
    }
    final billing = jsonObject(
      await command(plan, [
        'billing',
        'projects',
        'describe',
        plan.project,
        '--format=json',
      ]),
    );
    if (plan.firebase) {
      if (plan.blaze) {
        if (billing['billingEnabled'] != true ||
            billing['billingAccountName'] !=
                'billingAccounts/${plan.settings['billing_account']}') {
          throw StateError(
            'Blaze billing account does not match the approved plan',
          );
        }
      } else if (billing['billingEnabled'] != false) {
        throw StateError('Firebase project must remain unbilled Spark');
      }
      final platform = plan.target == 'firebase-ios' ? 'ios' : 'android';
      final result = await command(plan, [
        'firebase',
        'test',
        platform,
        'models',
        'list',
        '--format=json',
      ]);
      if (result.code != 0) throw StateError('Cannot verify Firebase catalog');
      final models = (jsonDecode(result.output) as List).cast<Map>();
      final selected = models
          .where((m) => m['id'] == plan.settings['device_model'])
          .toList();
      if (selected.length != 1 ||
          (!plan.target.endsWith('-ios') &&
              selected.single['form'] != 'PHYSICAL') ||
          !(selected.single['supportedVersionIds'] as List? ?? []).contains(
            plan.settings['device_version'],
          )) {
        throw StateError(
          'Selected device/OS is unavailable in the current catalog',
        );
      }
    } else {
      if (billing['billingEnabled'] != true) {
        throw StateError('GCE project has no active billing/credit link');
      }
      if (plan.gceApprovedCharges &&
          billing['billingAccountName'] !=
              'billingAccounts/${plan.settings['billing_account']}') {
        throw StateError(
          'GCE billing account does not match the approved plan',
        );
      }
      final result = await command(plan, [
        'compute',
        'instances',
        'list',
        '--filter=name=${plan.runId}',
        '--format=json',
      ]);
      if (result.code != 0 || (jsonDecode(result.output) as List).isNotEmpty) {
        throw StateError('GCE run name already exists or cannot be checked');
      }
      final firewalls = await command(plan, [
        'compute',
        'firewall-rules',
        'list',
        '--format=json',
      ]);
      if (firewalls.code != 0) throw StateError('Cannot verify IAP access');
      final usable = (jsonDecode(firewalls.output) as List).cast<Map>().any(
        (rule) =>
            rule['disabled'] != true &&
            rule['direction'] == 'INGRESS' &&
            (rule['network'] as String? ?? '').endsWith(
              '/networks/${plan.settings['network']}',
            ) &&
            (rule['sourceRanges'] as List? ?? []).contains('35.235.240.0/20') &&
            (rule['targetTags'] as List? ?? []).contains(
              plan.settings['iap_tag'],
            ) &&
            (rule['allowed'] as List? ?? []).cast<Map>().any(
              (allow) =>
                  allow['IPProtocol'] == 'tcp' &&
                  (allow['ports'] as List? ?? []).contains('22'),
            ),
      );
      if (!usable) {
        throw StateError(
          'Prepare the configured IAP SSH firewall before VM use',
        );
      }
      final image = jsonObject(
        await command(plan, [
          'compute',
          'images',
          'describe',
          plan.settings['image'] as String,
          '--format=json',
        ]),
      );
      if (image['status'] != 'READY' ||
          image['architecture'] != (plan.gceArm64Cpu ? 'ARM64' : 'X86_64')) {
        throw StateError(
          'Pinned GCE image is unavailable or has the wrong architecture',
        );
      }
    }
    return {};
  }

  @override
  Future<Map<String, dynamic>> start(
    RemotePlan plan,
    void Function(Map<String, dynamic>) checkpoint,
  ) async {
    if (plan.ddp) return _ddp.start(plan, checkpoint);
    if (!plan.firebase) return _startVm(plan, checkpoint);
    final ios = plan.target == 'firebase-ios';
    final profile =
        jsonDecode(File(p.join(plan.bundle, 'profile.json')).readAsStringSync())
            as Map;
    final image = isImageGenerationProfile(profile);
    final stagedModel = plan.androidStagedModel
        ? profile['model'] as Map
        : null;
    final stagedPayload = stagedModel == null
        ? null
        : androidStagedModelPayloadFor(stagedModel);
    final args = [
      'firebase',
      'test',
      ios ? 'ios' : 'android',
      'run',
      '--type=${ios ? 'xctest' : 'instrumentation'}',
      if (!ios) '--app=${p.join(plan.bundle, 'app.apk')}',
      '--test=${p.join(plan.bundle, ios ? 'tests.zip' : 'test.apk')}',
      '--device=model=${plan.settings['device_model']},version=${plan.settings['device_version']}',
      '--async',
      '--timeout=${plan.testTimeoutMinutes}m',
      '--num-flaky-test-attempts=0',
      '--no-record-video',
      '--client-details=matrixLabel=${plan.runId}',
      '--results-dir=${plan.runId}',
      '--format=json',
      if (!ios) ...[
        // The APK also contains an independently admitted S24 runner.
        '--test-targets=class com.example.llamadart_chat_example.MainActivityTest',
        '--no-use-orchestrator',
      ],
      if (stagedModel != null) ...[
        '--other-files=${androidStagedModelDevicePath(stagedPayload!)}=$stagedPayload',
        '--environment-variables=validationStageModelName=${stagedModel['filename']},'
            'validationStageModelSha256=${stagedModel['sha256']},'
            'validationStageModelBytes=${stagedModel['bytes']}',
      ],
      if (!ios)
        '--directories-to-pull=${image ? androidImageProfileDirectory(profile) : androidValidationDirectory}',
    ];
    final result = await command(
      plan,
      args,
      directory: stagedModel == null ? null : plan.bundle,
      timeout: Duration(minutes: stagedModel == null ? 10 : 25),
    );
    // gcloud --async returns a console URL, even with --format=json. Its
    // creation receipt names the matrix; verify ownership through the API.
    final ids = RegExp(
      r'^Test \[([A-Za-z0-9_-]+)\] has been created in the Google Cloud\.\s*$',
      multiLine: true,
    ).allMatches(result.error).map((match) => match[1]!).toSet();
    if (ids.length != 1) {
      throw StateError(
        'Submission response lacks matrix ID; reconcile without resubmitting',
      );
    }
    final id = ids.single;
    checkpoint({'submission_candidate_id': id});
    final remote = await identify(plan, id);
    checkpoint(remote);
    if (result.code != 0) {
      throw StateError('Submission failed after creating a verified matrix');
    }
    return remote;
  }

  @override
  Future<Map<String, dynamic>> status(
    RemotePlan plan,
    Map<String, dynamic> remote,
  ) async {
    if (plan.ddp) return _ddp.status(plan, remote);
    if (!plan.firebase) return _vmStatus(plan, remote);
    final id = remote['matrix_id'] as String?;
    if (id == null) {
      throw StateError('Unknown matrix ID; manual reconciliation required');
    }
    final result = await matrix(plan, id);
    return {
      'matrix': result,
      'state': result['state'],
      'terminal': const [
        'FINISHED',
        'ERROR',
        'INVALID',
        'CANCELLED',
      ].contains(result['state']),
    };
  }

  @override
  Future<void> collect(
    RemotePlan plan,
    Map<String, dynamic> remote,
    Directory output,
  ) async {
    if (plan.ddp) return _ddp.collect(plan, remote, output);
    output.createSync(recursive: true);
    if (!plan.firebase) {
      final result = await command(plan, [
        'compute',
        'scp',
        if (plan.windows) '--scp-flag=-O',
        '--recurse',
        '--tunnel-through-iap',
        '--zone=${plan.settings['zone']}',
        '${plan.runId}:validation/${plan.runId}/results',
        output.path,
      ], timeout: const Duration(minutes: 10));
      if (result.code != 0) throw StateError('VM result retrieval failed');
      return;
    }
    final result = await matrix(plan, remote['matrix_id'] as String);
    if (!const [
      'FINISHED',
      'ERROR',
      'INVALID',
      'CANCELLED',
    ].contains(result['state'])) {
      throw StateError('Firebase collection requires a terminal matrix');
    }
    final uri =
        ((result['resultStorage'] as Map?)?['googleCloudStorage']
                as Map?)?['gcsPath']
            as String?;
    if (uri == null ||
        !uri.startsWith('gs://test-lab-') ||
        !uri.contains(plan.runId)) {
      throw StateError('No verified default Test Lab result location');
    }
    final transfer = await command(plan, [
      'storage',
      'cp',
      '--recursive',
      uri,
      output.path,
    ], timeout: const Duration(minutes: 10));
    if (transfer.code != 0) {
      throw StateError('Firebase result retrieval failed');
    }
    File(
      p.join(output.path, 'matrix.json'),
    ).writeAsStringSync(jsonEncode(result));
  }

  @override
  Future<Map<String, dynamic>> cleanup(
    RemotePlan plan,
    Map<String, dynamic> remote,
  ) async {
    if (plan.ddp) return _ddp.cleanup(plan, remote);
    if (!plan.firebase) return _deleteVm(plan, remote);
    final id = remote['matrix_id'] as String?;
    if (id == null) {
      return {
        'verified': false,
        'reason': 'unknown submission; recover matrix ID first',
      };
    }
    var value = await status(plan, remote);
    if (value['terminal'] != true) {
      await matrix(plan, id, cancel: true);
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(seconds: 3));
        value = await status(plan, remote);
        if (value['terminal'] == true) break;
      }
    }
    return {
      'verified': value['terminal'] == true,
      'matrix_id': id,
      'state': value['state'],
    };
  }

  Future<Map<String, dynamic>> _describeVm(RemotePlan plan) async => jsonObject(
    await command(plan, [
      'compute',
      'instances',
      'describe',
      plan.runId,
      '--zone=${plan.settings['zone']}',
      '--format=json',
    ]),
  );

  Future<CommandResult> _ssh(RemotePlan plan, String script) => command(plan, [
    'compute',
    'ssh',
    plan.runId,
    '--tunnel-through-iap',
    '--zone=${plan.settings['zone']}',
    '--command=$script',
  ], timeout: const Duration(minutes: 3));

  String _windowsSshScript(String script) =>
      'powershell -NoProfile -NonInteractive -Command "$script"';

  String _windowsTaskName(RemotePlan plan) =>
      powershellQuote('llamadart-validation-${plan.runId}');

  String _startWindowsTask(RemotePlan plan, String base) => _windowsSshScript(
    r"$ErrorActionPreference = 'Stop'; "
    r'$bundleDir = (Resolve-Path -LiteralPath '
    '${powershellQuote(base)}).Path; '
    r"$wrapper = Join-Path $bundleDir 'run-remote.ps1'; "
    r'$arguments = '
    '${powershellQuote('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File ')} + '
    r'[char]34 + $wrapper + [char]34 + '
    '${powershellQuote(' -Profile ${plan.profile}')}; '
    r"$action = New-ScheduledTaskAction -Execute 'powershell.exe' "
    r'-Argument $arguments -WorkingDirectory $bundleDir; '
    r"$principal = New-ScheduledTaskPrincipal -UserId 'NT AUTHORITY\SYSTEM' "
    '-LogonType ServiceAccount -RunLevel Highest; '
    r'$settings = New-ScheduledTaskSettingsSet '
    '-ExecutionTimeLimit ([TimeSpan]::FromMinutes(25)) '
    '-MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries; '
    'Register-ScheduledTask -TaskName ${_windowsTaskName(plan)} '
    r'-Action $action -Principal $principal -Settings $settings | Out-Null; '
    'Start-ScheduledTask -TaskName ${_windowsTaskName(plan)}',
  );

  Future<Map<String, dynamic>> _windowsVmStatus(
    RemotePlan plan,
    Object? vmState,
  ) async {
    final task = _windowsTaskName(plan);
    final exitFile = powershellQuote('validation/${plan.runId}/exit-code.txt');
    final result = await _ssh(
      plan,
      _windowsSshScript(
        r"$ErrorActionPreference = 'Stop'; "
        r'$task = Get-ScheduledTask -TaskName '
        '$task -ErrorAction SilentlyContinue; '
        r'$state = $null; $lastResult = $null; $exitCode = $null; '
        r'if ($task) { $state = [string]$task.State; '
        r'$lastResult = (Get-ScheduledTaskInfo -TaskName '
        '$task -ErrorAction Stop).LastTaskResult }; '
        r'$contents = Get-Content -LiteralPath '
        '$exitFile -Raw -ErrorAction SilentlyContinue; '
        r'$parsed = 0; if ([int]::TryParse([string]$contents, [ref]$parsed)) { '
        r'$exitCode = $parsed }; '
        r'@{exit_code = $exitCode; task_state = $state; last_task_result = $lastResult} | ConvertTo-Json -Compress',
      ),
    );
    if (result.code != 0) return {'terminal': false, 'state': vmState};
    final Object? decoded;
    try {
      decoded = jsonDecode(result.output.trim());
    } on FormatException {
      throw const RemoteProviderFailure(RemoteFailureKind.invalidResponse);
    }
    if (decoded is! Map<String, dynamic>) {
      throw const RemoteProviderFailure(RemoteFailureKind.invalidResponse);
    }
    final status = decoded;
    final exitCode = status['exit_code'];
    final state = status['task_state'];
    final lastResult = status['last_task_result'];
    if (!status.containsKey('exit_code') ||
        !status.containsKey('task_state') ||
        !status.containsKey('last_task_result') ||
        (exitCode != null && exitCode is! int) ||
        (state != null && state is! String) ||
        (lastResult != null && lastResult is! int)) {
      throw const RemoteProviderFailure(RemoteFailureKind.invalidResponse);
    }
    const taskHasNotRun = 0x41303;
    final pending =
        state == 'Running' ||
        state == 'Queued' ||
        (state == 'Ready' && lastResult == taskHasNotRun);
    return {
      'terminal': exitCode != null || !pending,
      'test_exit_code': exitCode,
      'state': vmState,
      'task_state': state,
      'last_task_result': lastResult,
    };
  }

  Future<Map<String, dynamic>> _startVm(
    RemotePlan plan,
    void Function(Map<String, dynamic>) checkpoint,
  ) async {
    final deadline = DateTime.now()
        .toUtc()
        .add(const Duration(minutes: 60))
        .toIso8601String();
    final instance =
        jsonDecode(
              (await command(plan, [
                'compute',
                'instances',
                'create',
                plan.runId,
                '--zone=${plan.settings['zone']}',
                '--machine-type=${plan.settings['machine_type']}',
                '--image=${plan.settings['image']}',
                '--boot-disk-size=${plan.gceDiskGb}GB',
                '--boot-disk-auto-delete',
                '--labels=llamadart-validation=${plan.runId}',
                '--termination-time=$deadline',
                '--instance-termination-action=DELETE',
                '--maintenance-policy=TERMINATE',
                '--no-service-account',
                '--no-scopes',
                if (plan.settings['accelerator'] != null)
                  '--accelerator=type=${plan.settings['accelerator']},count=1',
                '--metadata=block-project-ssh-keys=TRUE${plan.windows ? ',enable-windows-ssh=TRUE' : ''}',
                '--network=${plan.settings['network']}',
                '--tags=${plan.settings['iap_tag']}',
                '--format=json',
              ], timeout: const Duration(minutes: 5))).output,
            )
            as List;
    if (instance.length != 1) {
      throw StateError('Unexpected GCE creation response');
    }
    final vm = Map<String, dynamic>.from(instance.single as Map);
    final remote = <String, dynamic>{
      'instance_id': vm['id'],
      'deadline': deadline,
      'disks': [
        for (final disk in vm['disks'] as List) (disk as Map)['source'],
      ],
      'creation_confirmed': true,
    };
    checkpoint(remote);
    final scheduling = vm['scheduling'] as Map?;
    if (scheduling?['instanceTerminationAction'] != 'DELETE' ||
        scheduling?['terminationTime'] == null) {
      throw StateError('Provider did not confirm deletion deadline');
    }
    var ready = false;
    final readyDeadline = DateTime.now().add(const Duration(minutes: 15));
    while (DateTime.now().isBefore(readyDeadline)) {
      checkpoint(remote);
      if (!plan.gceArm64Cpu) {
        final probe = await _ssh(
          plan,
          'nvidia-smi --query-gpu=driver_version --format=csv,noheader',
        );
        if (probe.code != 0 ||
            !probe.output
                .trim()
                .split('\n')
                .every((v) => v.trim() == plan.settings['driver_version'])) {
          await Future<void>.delayed(const Duration(seconds: 15));
          continue;
        }
      }
      final prerequisites = await _ssh(
        plan,
        plan.windows
            ? _windowsSshScript(
                'foreach ($command in @('
                "'Get-FileHash', 'Register-ScheduledTask', 'Start-ScheduledTask', "
                "'Get-ScheduledTask', 'Get-ScheduledTaskInfo')) { "
                r'if (-not (Get-Command $command -ErrorAction SilentlyContinue)) { exit 65 } }',
              )
            : 'python3 --version && timeout --version && command -v sha256sum',
      );
      ready = prerequisites.code == 0;
      if (ready) break;
      await Future<void>.delayed(const Duration(seconds: 15));
    }
    if (!ready) {
      throw StateError('Pinned GCE image did not meet guest prerequisites');
    }
    final base = 'validation/${plan.runId}';
    final make = plan.windows
        ? 'powershell -NoProfile -Command "New-Item -ItemType Directory -Force ${powershellQuote(base)} | Out-Null"'
        : 'mkdir -p ${shellQuote(base)}';
    if ((await _ssh(plan, make)).code != 0) {
      throw StateError('Remote directory preparation failed');
    }
    checkpoint(remote);
    final upload = await command(plan, [
      'compute',
      'scp',
      if (plan.windows) '--scp-flag=-O',
      '--recurse',
      '--tunnel-through-iap',
      '--zone=${plan.settings['zone']}',
      '${plan.bundle}/.',
      '${plan.runId}:$base/',
    ], timeout: const Duration(minutes: 10));
    if (upload.code != 0) throw StateError('Bundle upload failed');
    checkpoint(remote);
    // Verify the manifest against the controller's immutable upload identity before executing code.
    final manifest = await verifyBundle(Directory(plan.bundle));
    final wrapper = plan.windows ? 'run-remote.ps1' : 'run-remote.sh';
    final wrapperHash = (manifest['files'] as Map)[wrapper]['sha256'];
    final verify = plan.windows
        ? 'powershell -NoProfile -Command "if ((Get-FileHash -Algorithm SHA256 ${powershellQuote('$base/bundle-manifest.json')}).Hash.ToLower() -ne ${powershellQuote(plan.json['bundle_sha256'] as String)}) { exit 65 }; if ((Get-FileHash -Algorithm SHA256 ${powershellQuote('$base/$wrapper')}).Hash.ToLower() -ne ${powershellQuote(wrapperHash as String)}) { exit 65 }"'
        : 'cd ${shellQuote(base)} && echo ${shellQuote('${plan.json['bundle_sha256']}  bundle-manifest.json\n$wrapperHash  $wrapper')} | sha256sum -c -';
    if ((await _ssh(plan, verify)).code != 0) {
      throw StateError('Uploaded manifest checksum mismatch');
    }
    // The execution wrapper must be included and checksum-verified in the bundle.
    final script = plan.windows
        ? _startWindowsTask(plan, base)
        : 'cd ${shellQuote(base)} && { nohup sh run-remote.sh ${shellQuote(plan.profile)}${plan.gceArm64Cpu ? ' cpu' : ''} > supervisor.log 2>&1 < /dev/null & }';
    if ((await _ssh(plan, script)).code != 0) {
      throw StateError('Uncertain VM job start; do not rerun');
    }
    return remote;
  }

  Future<Map<String, dynamic>> _vmStatus(
    RemotePlan plan,
    Map<String, dynamic> remote,
  ) async {
    final vm = await _describeVm(plan);
    if (remote['instance_id'] != null && vm['id'] != remote['instance_id']) {
      throw StateError('VM identity changed');
    }
    if (vm['status'] == 'TERMINATED') {
      return {'terminal': true, 'state': 'STOPPED'};
    }
    if (plan.windows) return _windowsVmStatus(plan, vm['status']);
    final result = await _ssh(
      plan,
      'cat validation/${plan.runId}/exit-code.txt',
    );
    final code = int.tryParse(result.output.trim());
    return {
      'terminal': result.code == 0 && code != null,
      'test_exit_code': code,
      'state': vm['status'],
    };
  }

  Future<Map<String, dynamic>> _deleteVm(
    RemotePlan plan,
    Map<String, dynamic> remote,
  ) async {
    final found = await command(plan, [
      'compute',
      'instances',
      'list',
      '--filter=name=${plan.runId}',
      '--format=json',
    ]);
    if (found.code != 0) {
      return {'verified': false, 'reason': 'cannot inventory VM'};
    }
    final instances = (jsonDecode(found.output) as List).cast<Map>();
    if (instances.isNotEmpty) {
      if (instances.length != 1 ||
          (instances.single['labels'] as Map?)?['llamadart-validation'] !=
              plan.runId ||
          (remote['instance_id'] != null &&
              instances.single['id'] != remote['instance_id'])) {
        throw StateError('Cleanup refused: VM ownership/identity mismatch');
      }
      final vm = instances.single;
      final disks = (vm['disks'] as List? ?? []).cast<Map>();
      final expectedDisk =
          '/projects/${plan.project}/zones/${plan.settings['zone']}/disks/${plan.runId}';
      if (remote['instance_id'] == null ||
          vm['id'] != remote['instance_id'] ||
          !(vm['zone'] as String? ?? '').endsWith(
            '/zones/${plan.settings['zone']}',
          ) ||
          disks.length != 1 ||
          disks.single['boot'] != true ||
          disks.single['autoDelete'] != true ||
          !(disks.single['source'] as String? ?? '').endsWith(expectedDisk) ||
          !(remote['disks'] as List? ?? []).contains(disks.single['source'])) {
        return {
          'verified': false,
          'reason':
              'resource identity or owned boot disk not established; manual reconciliation required',
        };
      }
      final result = await command(plan, [
        'compute',
        'instances',
        'delete',
        plan.runId,
        '--zone=${plan.settings['zone']}',
        '--delete-disks=boot',
      ]);
      if (result.code != 0) {
        return {'verified': false, 'reason': 'VM deletion failed'};
      }
    }
    if (remote['creation_confirmed'] != true || remote['instance_id'] == null) {
      return {
        'verified': false,
        'reason': 'uncertain creation cannot be resolved by an empty inventory',
      };
    }
    final after = await command(plan, [
      'compute',
      'instances',
      'list',
      '--filter=name=${plan.runId}',
      '--format=json',
    ]);
    final disks = await command(plan, [
      'compute',
      'disks',
      'list',
      '--filter=name=${plan.runId}',
      '--format=json',
    ]);
    return {
      'verified':
          after.code == 0 &&
          disks.code == 0 &&
          (jsonDecode(after.output) as List).isEmpty &&
          (jsonDecode(disks.output) as List).isEmpty,
      'instance': plan.runId,
      'disk_policy':
          'only automatic boot disk; no persistent auxiliary resources',
    };
  }
}

/// Developer Device Platform transport: one private bucket and one session per
/// run, both labelled or named after the run so every later call can prove it
/// owns them.
class DdpProvider implements RemoteProvider {
  DdpProvider({
    this.execute = executeCommand,
    this.gcloud = 'gcloud',
    Future<void> Function(Duration)? delay,
  }) : delay = delay ?? Future<void>.delayed;
  final CommandExecutor execute;
  final String gcloud;
  final Future<void> Function(Duration) delay;

  static const _ownerLabel = 'llamadart-validation';

  Future<CommandResult> command(
    RemotePlan plan,
    List<String> args, {
    Duration? timeout,
  }) => execute(gcloud, [
    ...args,
    '--project=${plan.project}',
    '--account=${plan.account}',
    '--quiet',
  ], timeout: timeout);

  List<String> _deviceRun(List<String> args) => [
    'alpha',
    'device-run',
    ...args,
  ];

  /// The bucket resource, or null when it provably does not exist.
  Future<Map<String, dynamic>?> _bucket(RemotePlan plan) async {
    final result = await command(plan, [
      'storage',
      'buckets',
      'describe',
      'gs://${plan.ddpBucket}',
      '--format=json',
    ]);
    if (result.code == 0) {
      final value = jsonDecode(result.output);
      if (value is! Map<String, dynamic>) {
        throw const RemoteProviderFailure(RemoteFailureKind.invalidResponse);
      }
      return value;
    }
    if (result.error.contains('404')) return null;
    throw const RemoteProviderFailure(RemoteFailureKind.transport);
  }

  Map<String, dynamic> _ownedBucket(
    RemotePlan plan,
    Map<String, dynamic> bucket,
  ) {
    if (bucket['name'] != plan.ddpBucket ||
        (bucket['labels'] as Map?)?[_ownerLabel] != plan.runId) {
      throw StateError('Bucket name or run label mismatch');
    }
    return bucket;
  }

  /// A session that is this run's, proven by project, ID, run label, device
  /// and output bucket; never trusts an ID alone.
  Future<Map<String, dynamic>> _session(RemotePlan plan, String id) async {
    if (!RegExp(r'^session-[A-Za-z0-9-]+$').hasMatch(id)) {
      throw const FormatException('Expected a DDP session ID');
    }
    final result = await command(
      plan,
      _deviceRun(['sessions', 'describe', id, '--full', '--format=json']),
      timeout: const Duration(minutes: 2),
    );
    if (result.code != 0) {
      throw const RemoteProviderFailure(RemoteFailureKind.transport);
    }
    final Object? value;
    try {
      value = jsonDecode(result.output);
    } on FormatException {
      throw const RemoteProviderFailure(RemoteFailureKind.invalidResponse);
    }
    if (value is! Map<String, dynamic>) {
      throw const RemoteProviderFailure(RemoteFailureKind.invalidResponse);
    }
    final config = value['sessionConfig'] as Map?;
    final jobs = (config?['jobConfigs'] as List? ?? []).whereType<Map>();
    final devices = [
      for (final job in jobs)
        for (final device
            in ((job['allocationConfig'] as Map?)?['deviceConfigs'] as List? ??
                    [])
                .whereType<Map>())
          (device['requirement'] as Map?)?['deviceId'],
    ];
    final output =
        ((config?['outputDirectoryConfig'] as Map?)?['gcsOutputDirectory']
                as Map?)?['path']
            as String?;
    if (value['name'] !=
            'projects/${plan.project}/locations/global/sessions/$id' ||
        jobs.length != 1 ||
        (jobs.single['labels'] as Map?)?[_ownerLabel] != plan.runId ||
        devices.length != 1 ||
        devices.single != plan.settings['device'] ||
        output != 'gs://${plan.ddpBucket}/automation/sessions') {
      throw StateError(
        'Session project, ID, run label, device or bucket mismatch',
      );
    }
    return value;
  }

  @override
  Future<Map<String, dynamic>> identify(
    RemotePlan plan,
    String remoteId,
  ) async {
    final session = await _session(plan, remoteId);
    return {'session_id': remoteId, 'session_name': session['name']};
  }

  @override
  Future<Map<String, dynamic>> preflight(RemotePlan plan) async {
    final billing = jsonObject(
      await command(plan, [
        'billing',
        'projects',
        'describe',
        plan.project,
        '--format=json',
      ]),
    );
    if (billing['billingEnabled'] != true) {
      throw StateError('DDP project has no active billing/credit link');
    }
    final device = jsonObject(
      await command(
        plan,
        _deviceRun([
          'devices',
          'describe',
          '${plan.settings['device']}',
          '--format=json',
        ]),
      ),
    );
    final hardware = device['hardware_type'];
    final acceptedHardware =
        hardware == 'PHYSICAL' ||
        (plan.allowsVirtualDevice && hardware == 'VIRTUAL');
    if (device['id'] != plan.settings['device'] ||
        !acceptedHardware ||
        '${device['platform']}'.toLowerCase() != plan.mobilePlatform ||
        device['availability'] == 'NONE' ||
        !(device['supportedProducts'] as List? ?? []).whereType<Map>().any(
          (product) => product['product'] == 'AUTOMATION',
        )) {
      throw StateError(
        'Selected DDP device must be an available ${plan.mobilePlatform} '
        '${plan.allowsVirtualDevice ? 'physical or virtual' : 'physical'} '
        'automation device',
      );
    }
    if (await _bucket(plan) != null) {
      throw StateError('DDP result bucket already exists or is not ours');
    }
    return {'device_hardware_type': hardware};
  }

  @override
  Future<Map<String, dynamic>> start(
    RemotePlan plan,
    void Function(Map<String, dynamic>) checkpoint,
  ) async {
    final remote = <String, dynamic>{};
    void record(Map<String, dynamic> update) {
      remote.addAll(update);
      checkpoint(Map<String, dynamic>.from(update));
    }

    final bucket = plan.ddpBucket;
    final ios = plan.mobilePlatform == 'ios';
    final profile =
        jsonDecode(File(p.join(plan.bundle, 'profile.json')).readAsStringSync())
            as Map;
    final speechStaged =
        plan.speechValidation &&
        (ios ? plan.iosStagedModel : plan.androidStagedModel);
    final sidecars = speechStaged
        ? speechArtifactLocks(
            jsonDecode(
                  File(p.join(plan.bundle, speechLockFile)).readAsStringSync(),
                )
                as Map,
            pack: requireSpeechProfile(profile, plan.mobilePlatform).pack,
          )
        : const <SpeechArtifact>[];
    String pushSpeechArtifact(SpeechArtifact artifact) {
      final destination = ios
          ? iosStagedModelDevicePath(artifact.lock)
          : artifact.role == 'model'
          ? androidStagedModelDevicePath(artifact.payload)
          : '/data/local/tmp/llamadart-validation-secondary.${artifact.payload.split('.').last}';
      return 'gs://$bucket/inputs/${artifact.payload}=$destination';
    }

    Iterable<String> stagingArguments(SpeechArtifact artifact) sync* {
      final prefix = artifact.role == 'model'
          ? 'validationStageModel'
          : 'validationStageSecondary';
      yield '${prefix}Name=${artifact.lock['filename']}';
      yield '${prefix}Sha256=${artifact.lock['sha256']}';
      yield '${prefix}Bytes=${artifact.lock['bytes']}';
    }

    record({'bucket': bucket, 'bucket_requested': true});
    final created = await command(plan, [
      'storage',
      'buckets',
      'create',
      'gs://$bucket',
      '--location=US',
      '--uniform-bucket-level-access',
      '--public-access-prevention',
      '--soft-delete-duration=0',
      '--labels=$_ownerLabel=${plan.runId}',
    ]);
    if (created.code != 0) throw StateError('DDP bucket creation failed');
    final owned = await _bucket(plan);
    if (owned == null) throw StateError('DDP bucket is missing after creation');
    _ownedBucket(plan, owned);
    record({'bucket_confirmed': true});
    final consumer = plan.consumerVariant;
    final consumerDevice = plan.consumerDevice;
    final stagedModel = consumer != null
        ? consumerModelLock(consumer)
        : !plan.speechValidation &&
              (ios ? plan.iosStagedModel : plan.androidStagedModel)
        ? profile['model'] as Map
        : null;
    final stagedPayload = stagedModel == null
        ? null
        : androidStagedModelPayloadFor(stagedModel);
    final inputs = [
      ...ios ? ['tests.zip'] : ['app.apk', 'test.apk'],
      ?stagedPayload,
      for (final artifact in sidecars) artifact.payload,
    ];
    final upload = await command(
      plan,
      [
        'storage',
        'cp',
        for (final input in inputs) p.join(plan.bundle, input),
        'gs://$bucket/inputs/',
      ],
      timeout: Duration(
        minutes: stagedModel == null && sidecars.isEmpty ? 15 : 30,
      ),
    );
    if (upload.code != 0) throw StateError('DDP input upload failed');
    final minutes = plan.testTimeoutMinutes;
    final labels =
        '--labels=$_ownerLabel=${plan.runId},llamadart-profile=${plan.profile}';
    final args = _deviceRun([
      'sessions',
      'submit',
      ios ? 'xctest' : 'instrumentation',
      '--device=${plan.settings['device']}',
      '--bucket-name=$bucket',
      '--async',
      '--format=json',
      '--flaky-test-attempts=1',
      labels,
      if (ios) ...[
        '--test=gs://$bucket/inputs/tests.zip',
        '--xctest-timeout=${minutes}m',
        if (sidecars.isNotEmpty)
          '--other-files-to-push=${sidecars.map(pushSpeechArtifact).join(',')}'
        else if (stagedModel != null)
          '--other-files-to-push=gs://$bucket/inputs/$stagedPayload='
              '${iosStagedModelDevicePath(stagedModel)}',
        if (!isImageGenerationProfile(profile))
          '--paths-to-pull=$iosValidationRunsDevicePath',
      ] else ...[
        '--target-app=gs://$bucket/inputs/app.apk',
        '--test=gs://$bucket/inputs/test.apk',
        '--test-targets=class=$consumerTestClass',
        '--test-runner-class=$consumerRunner',
        '--instrumentation-timeout=${minutes}m',
        if (consumerDevice != null) ...[
          '--other-files-to-push=gs://$bucket/inputs/$stagedPayload=$consumerModelDevicePath',
          '--additional-test-options=stageModel=true,androidQualificationScenario=consumer-cpu,'
              'androidConsumerDeviceClass=${consumerDevice['class']},'
              'androidConsumerDeviceModel=${consumerDevice['model']},'
              'androidConsumerDeviceApi=${consumerDevice['api']}',
        ] else if (sidecars.isNotEmpty) ...[
          '--other-files-to-push=${sidecars.map(pushSpeechArtifact).join(',')}',
          '--additional-test-options=${sidecars.expand(stagingArguments).join(',')}',
        ] else if (stagedModel != null) ...[
          '--other-files-to-push=gs://$bucket/inputs/$stagedPayload='
              '${androidStagedModelDevicePath(stagedPayload!)}',
          '--additional-test-options=validationStageModelName=${stagedModel['filename']},'
              'validationStageModelSha256=${stagedModel['sha256']},'
              'validationStageModelBytes=${stagedModel['bytes']}',
        ],
        '--paths-to-pull=${consumer != null
            ? consumerRunDirectory
            : isImageGenerationProfile(profile)
            ? androidImageProfileDirectory(profile)
            : androidValidationDirectory}',
      ],
    ]);
    record({'submission_attempted': true});
    final result = await command(
      plan,
      args,
      timeout: const Duration(minutes: 10),
    );
    // Only the creation receipt names the session. Without exactly one ID the
    // submission is uncertain and must be reconciled, never repeated.
    final ids = RegExp(
      r'^Creating session \[(session-[A-Za-z0-9-]+)\]',
      multiLine: true,
    ).allMatches('${result.error}\n${result.output}').map((m) => m[1]!).toSet();
    if (ids.length != 1) {
      throw StateError(
        'Submission response lacks session ID; reconcile without resubmitting',
      );
    }
    final id = ids.single;
    record({'submission_candidate_id': id});
    record(await identify(plan, id));
    if (result.code != 0) {
      throw StateError('Submission failed after creating a verified session');
    }
    return remote;
  }

  @override
  Future<Map<String, dynamic>> status(
    RemotePlan plan,
    Map<String, dynamic> remote,
  ) async {
    final id = remote['session_id'] as String?;
    if (id == null) {
      throw StateError('Unknown session ID; manual reconciliation required');
    }
    final report = (await _session(plan, id))['sessionReport'] as Map?;
    final state = (report?['status'] as Map?)?['statusType'] as String?;
    return {
      'state': state ?? 'PENDING',
      'result': (report?['result'] as Map?)?['resultType'],
      'terminal': state == 'DONE',
    };
  }

  @override
  Future<void> collect(
    RemotePlan plan,
    Map<String, dynamic> remote,
    Directory output,
  ) async {
    final id = remote['session_id'] as String?;
    if (id == null) {
      throw StateError('Unknown session ID; manual reconciliation required');
    }
    final session = await _session(plan, id);
    if (((session['sessionReport'] as Map?)?['status']
            as Map?)?['statusType'] !=
        'DONE') {
      throw StateError('DDP collection requires a terminal session');
    }
    final owned = await _bucket(plan);
    if (owned == null) throw StateError('DDP result bucket is gone');
    _ownedBucket(plan, owned);
    output.createSync(recursive: true);
    final transfer = await command(plan, [
      'storage',
      'cp',
      '--recursive',
      'gs://${plan.ddpBucket}/automation/sessions/$id',
      output.path,
    ], timeout: const Duration(minutes: 10));
    if (transfer.code != 0) throw StateError('DDP result retrieval failed');
    List<String> children(Directory directory, String prefix) => directory
        .listSync(followLinks: false)
        .whereType<Directory>()
        .map((entry) => p.basename(entry.path))
        .where((name) => name.startsWith(prefix))
        .toList();
    final root = Directory(p.join(output.path, id));
    if (!root.existsSync() ||
        children(root, 'job-').join() != 'job-000' ||
        children(
              Directory(p.join(root.path, 'job-000')),
              'execution-',
            ).join() !=
            'execution-000') {
      throw StateError('DDP results are not exactly one job and execution');
    }
    File(
      p.join(output.path, 'session.json'),
    ).writeAsStringSync(jsonEncode(session));
  }

  @override
  Future<Map<String, dynamic>> cleanup(
    RemotePlan plan,
    Map<String, dynamic> remote,
  ) async {
    if (remote['bucket_requested'] != true) {
      return {'verified': true, 'reason': 'no DDP resource was requested'};
    }
    final id = remote['session_id'] as String?;
    String? result;
    if (id == null) {
      if (remote['submission_attempted'] == true) {
        return {
          'verified': false,
          'reason': 'uncertain submission; reconcile the session ID first',
        };
      }
    } else {
      var value = await status(plan, remote);
      if (value['terminal'] != true) {
        final cancel = await command(
          plan,
          _deviceRun(['sessions', 'cancel', id]),
        );
        if (cancel.code != 0) {
          return {'verified': false, 'reason': 'session cancellation failed'};
        }
        for (var i = 0; i < 20 && value['terminal'] != true; i++) {
          await delay(const Duration(seconds: 3));
          value = await status(plan, remote);
        }
      }
      if (value['terminal'] != true) {
        return {
          'verified': false,
          'session_id': id,
          'reason': 'session is still running after cancellation',
        };
      }
      result = value['result'] as String?;
    }
    final bucket = await _bucket(plan);
    if (bucket != null) {
      _ownedBucket(plan, bucket);
      if (id != null &&
          remote['results_collected'] != true &&
          result != 'CANCELLED') {
        return {
          'verified': false,
          'session_id': id,
          'reason': 'results are not collected; run collect before cleanup',
        };
      }
      final removed = await command(plan, [
        'storage',
        'rm',
        '--recursive',
        'gs://${plan.ddpBucket}',
      ], timeout: const Duration(minutes: 10));
      if (removed.code != 0) {
        return {'verified': false, 'reason': 'bucket deletion failed'};
      }
    }
    final remaining = await command(plan, [
      'storage',
      'buckets',
      'list',
      '--filter=name=${plan.ddpBucket}',
      '--format=json',
    ]);
    return {
      'verified':
          remaining.code == 0 && (jsonDecode(remaining.output) as List).isEmpty,
      'bucket': plan.ddpBucket,
      'session_id': id,
    };
  }
}

/// Interprets a captured provider result; this does not refresh remote status.
bool savedProviderPassed(RemotePlan plan, Map remote) {
  if (plan.ddp) {
    return remote['state'] == 'DONE' && remote['result'] == 'PASSED';
  }
  if (plan.firebase) {
    return remote['state'] == 'FINISHED' &&
        (remote['matrix'] as Map?)?['outcomeSummary'] == 'SUCCESS';
  }
  return remote['terminal'] == true && remote['test_exit_code'] == 0;
}
