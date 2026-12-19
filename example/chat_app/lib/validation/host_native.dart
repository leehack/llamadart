import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:llamadart_validation/android_qualification_io.dart';
import 'package:llamadart_validation/io.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/npu_io.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'host.dart';
import 'internal_diagnostic_output.dart';

/// Creates the mobile/desktop Flutter filesystem host.
ValidationHost createHost({
  bool androidStagedModel = const bool.fromEnvironment(
    'VALIDATION_ANDROID_STAGED_MODEL',
  ),
  bool iosStagedModel = const bool.fromEnvironment(
    'VALIDATION_IOS_STAGED_MODEL',
  ),
  bool? captureNativeStderr,
  FileValidationJournal Function(Directory)? journalFactory,
}) => _NativeHost(
  androidStagedModel,
  iosStagedModel,
  captureNativeStderr ?? (Platform.isAndroid || Platform.isIOS),
  journalFactory ?? FileValidationJournal.new,
);

class _NativeHost implements ValidationHost {
  _NativeHost(
    this._androidStagedModel,
    this._iosStagedModel,
    this._captureNativeStderr,
    this._journalFactory,
  ) {
    if (_androidStagedModel && _iosStagedModel) {
      throw StateError('Cannot enable both Android and iOS staged models');
    }
  }

  static const _nativeStderrLimit = 8 * 1024 * 1024;
  static const _groupReadableMode = 420; // 0644
  final bool _captureNativeStderr;
  final FileValidationJournal Function(Directory) _journalFactory;
  AndroidQualificationStderr? _nativeStderr;
  LiteRtGpuStderr? _liteRtStderr;

  static const _npuChannel = MethodChannel('llamadart_validation/npu');
  final bool _androidStagedModel;
  final bool _iosStagedModel;
  NpuDispatchHost? _npu;
  String? _embeddingProjector;
  String? _probeLibrary;
  ({String head, String? config, Map<String, dynamic> evidence})? _decision;
  @override
  ValidationEngine createEngine(ValidationProfile profile) =>
      profile.nativeReference
      ? NativeNpuReferenceEngine(_npu! as NpuExecutionMonitor, _probeLibrary!)
      : profile.isEmbedding
      ? PublicEmbeddingValidationEngine(projector: _embeddingProjector!)
      : PublicValidationEngine(
          npu: _npu,
          decisionHead: _decision?.head,
          decisionConfig: _decision?.config,
        );
  FileValidationJournal? _journal;
  InternalDiagnosticOutput? _diagnostic;
  Directory? _output;
  http.Client? _client;
  @override
  void cancelPreparation() {
    _client?.close();
    if (Platform.isAndroid) {
      _npuChannel.invokeMethod<void>('cancel').catchError((Object _) {});
    }
  }

  @override
  String get outputLocation => _output?.path ?? '';

  bool _capturesPlacementOf(String backend) => Platform.isAndroid
      ? backend == 'vulkan'
      : Platform.isIOS
      ? backend == 'metal'
      : backend == 'vulkan' || backend == 'metal';

  @override
  Future<({String path, Map<String, dynamic> evidence})> prepare(
    ValidationProfile profile,
  ) async {
    _npu = null;
    _probeLibrary = null;
    _decision = null;
    _embeddingProjector = null;
    if (_captureNativeStderr &&
        _journal != null &&
        _nativeStderr == null &&
        _liteRtStderr == null) {
      if (profile.runtime == 'gguf' && _capturesPlacementOf(profile.backend)) {
        // The device provider skips files its shell user cannot read.
        _nativeStderr = AndroidQualificationStderr.capture(
          File(p.join(_output!.path, 'stderr.log')),
          mode: _groupReadableMode,
        );
      } else if (profile.runtime == 'litert' && profile.backend == 'gpu') {
        _liteRtStderr = LiteRtGpuStderr.capture(await getTemporaryDirectory());
      }
    }
    if (profile.backend == 'npu') {
      if (!Platform.isAndroid) {
        throw UnsupportedError('NPU app validation requires Android');
      }
      final value = Map<String, dynamic>.from(
        (await _npuChannel
            .invokeMapMethod<String, dynamic>('prepare', {
              'profile': profile.id,
              'filename': profile.filename,
            })
            .timeout(
              const Duration(minutes: 10),
              onTimeout: () {
                cancelPreparation();
                throw TimeoutException('NPU preparation exceeded ten minutes');
              },
            ))!,
      );
      final kit =
          jsonDecode(value.remove('kit') as String) as Map<String, dynamic>;
      final directory = value.remove('dispatch_directory') as String;
      final path = value.remove('path') as String;
      final target = profile.data['npu_target'] as Map;
      validateNpuDevice(profile, value);
      if (value['verified'] != true ||
          value['sha256'] != profile.modelHash ||
          !npuKitIdentityMatches(
            target,
            kit,
            runtimeTag: const String.fromEnvironment('VALIDATION_LITERT_TAG'),
          )) {
        throw StateError(
          'Installed NPU host identity does not match the profile/runtime',
        );
      }
      if (profile.npuModelDelivery == appPrivateStage) {
        value['source'] = 'android_staged';
      }
      final identity = {'device': value, 'kit': kit};
      if (profile.npuEvidence == dispatchProbe) {
        _probeLibrary = (target['libraries'] as Map).keys
            .cast<String>()
            .singleWhere((name) => name.startsWith('libLiteRtDispatch_'));
        _npu = AndroidNpuMonitor(directory, _probeLibrary!, identity);
      } else {
        _npu = AndroidNpuDispatchHost(directory, identity);
      }
      return (path: path, evidence: {...value, 'npu': identity});
    }
    final cache = Directory(
      p.join(
        (await getApplicationSupportDirectory()).path,
        'validation',
        'models',
      ),
    );
    if (_androidStagedModel) {
      final model = await prepareModel(
        profile,
        cache,
        suppliedPath: p.join(
          cache.path,
          profile.modelHash,
          pid.toString(),
          profile.filename,
        ),
        onProgress: _journal!.emitPreparation,
      );
      return (
        path: model.path,
        evidence: {...model.evidence, 'source': 'android_staged'},
      );
    }
    if (_iosStagedModel) {
      final documents = await getApplicationDocumentsDirectory();
      final stagedDir = Directory(
        p.join(documents.path, 'llamadart-staged', profile.modelHash),
      );
      File? stagedFile;
      if (stagedDir.existsSync()) {
        for (final entity in stagedDir.listSync(followLinks: false)) {
          if (entity is File && p.basename(entity.path) == profile.filename) {
            stagedFile = entity;
            break;
          }
        }
      }
      if (stagedFile == null) {
        throw const FileSystemException(
          'Staged iOS validation model is missing or has the wrong filename',
        );
      }
      final model = await prepareModel(
        profile,
        cache,
        suppliedPath: stagedFile.path,
        onProgress: _journal!.emitPreparation,
      );
      return (
        path: model.path,
        evidence: {
          ...model.evidence,
          'filename': profile.filename,
          'source': 'ios_staged',
        },
      );
    }
    _client = http.Client();
    try {
      final model = await prepareModel(
        profile,
        cache,
        client: _client,
        onProgress: _diagnostic?.emitPreparation ?? _journal!.emitPreparation,
        timeout: const Duration(minutes: 10),
      );
      if (profile.isEmbedding) {
        final projector = await prepareEmbeddingProjector(
          profile,
          cache,
          client: _client = http.Client(),
          onProgress: _diagnostic?.emitPreparation ?? _journal!.emitPreparation,
          timeout: const Duration(minutes: 10),
        );
        _embeddingProjector = projector.path;
        return (
          path: model.path,
          evidence: {
            ...model.evidence,
            'embedding_projector': projector.evidence,
          },
        );
      }
      if (!profile.isDecision) return model;
      final decision = _decision = await prepareDecisionAssets(
        profile,
        cache,
        client: () => _client = http.Client(),
        onProgress: _diagnostic?.emitPreparation ?? _journal!.emitPreparation,
        timeout: const Duration(minutes: 10),
      );
      return (
        path: model.path,
        evidence: {...model.evidence, ...decision.evidence},
      );
    } finally {
      _client?.close();
      _client = null;
    }
  }

  @override
  Future<void> start(String runId) async {
    if (const bool.fromEnvironment('VALIDATION_INTERNAL_DIAGNOSTIC')) {
      if (!Platform.isAndroid) {
        throw UnsupportedError(
          'Internal diagnostic collection is Android-only',
        );
      }
      if (runId !=
          const String.fromEnvironment('VALIDATION_DIAGNOSTIC_RUN_ID')) {
        throw StateError('Diagnostic attempt id mismatch');
      }
      _diagnostic = InternalDiagnosticOutput.open(
        await getApplicationSupportDirectory(),
        {
          'run_id': runId,
          'profile_hash': const String.fromEnvironment(
            'VALIDATION_DIAGNOSTIC_PROFILE_HASH',
          ),
          'model_sha256': const String.fromEnvironment(
            'VALIDATION_DIAGNOSTIC_MODEL_SHA256',
          ),
          'model_bytes': const int.fromEnvironment(
            'VALIDATION_DIAGNOSTIC_MODEL_BYTES',
          ),
          'source_snapshot_sha256': const String.fromEnvironment(
            'VALIDATION_DIAGNOSTIC_SOURCE_SHA256',
          ),
          'source_commit': const String.fromEnvironment('VALIDATION_COMMIT'),
          'source_dirty': const bool.fromEnvironment(
            'VALIDATION_SOURCE_DIRTY',
            defaultValue: true,
          ),
          'hook_sha256': const String.fromEnvironment('VALIDATION_HOOK_SHA256'),
          'litert_tag': const String.fromEnvironment('VALIDATION_LITERT_TAG'),
          'expected_case_ids': const String.fromEnvironment(
            'VALIDATION_DIAGNOSTIC_CASE_IDS',
          ).split(','),
        },
      );
      _output = _diagnostic!.directory;
      return;
    }
    final base = Platform.isAndroid
        ? await getExternalStorageDirectory()
        : await getApplicationDocumentsDirectory();
    if (base == null) {
      throw StateError('No validation output directory available');
    }
    _output = Directory(p.join(base.path, 'validation', 'runs', runId));
    _journal = _journalFactory(_output!);
  }

  @override
  Future<void> emit(Map<String, dynamic> event) =>
      _diagnostic?.emit(event) ?? _journal!.emit(event);

  @override
  Future<ValidationReport> finish() async {
    if (_diagnostic != null) return _diagnostic!.finish();
    final capture = _nativeStderr;
    final liteRtCapture = _liteRtStderr;
    _nativeStderr = null;
    _liteRtStderr = null;
    final log = File(p.join(_output!.path, 'stderr.log'));
    try {
      _journal!.close();
    } finally {
      capture?.close();
      liteRtCapture?.finish(log);
    }
    String? nativeLog;
    if (capture != null) {
      if (log.lengthSync() <= _nativeStderrLimit) {
        nativeLog = utf8.decode(log.readAsBytesSync(), allowMalformed: true);
      }
    }
    return writeReports(_output!, nativeLog: nativeLog);
  }

  @override
  Future<void> export(String name, String text) async {
    await FilePicker.platform.saveFile(
      fileName: name,
      bytes: Uint8List.fromList(utf8.encode(text)),
    );
  }
}
