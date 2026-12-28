import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/io.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

const _assets = 'packages/llamadart_validation/assets';

/// Resolves only app-private staged files. A missing sidecar never downloads.
String resolveMobileSpeechArtifact(
  Directory staging,
  SpeechArtifact artifact, {
  required String target,
  required int processId,
}) {
  if (target != 'android' && target != 'ios') {
    throw UnsupportedError('Speech artifact staging requires Android or iOS');
  }
  var directory = staging.path;
  for (final part in [
    '',
    artifact.lock['sha256'] as String,
    if (target == 'android') '$processId',
  ]) {
    directory = p.join(directory, part);
    if (FileSystemEntity.typeSync(directory, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const FileSystemException(
        'Staged speech artifact directory is missing or linked',
      );
    }
  }
  final path = p.join(directory, artifact.lock['filename'] as String);
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw const FileSystemException(
      'Staged speech artifact is missing or linked',
    );
  }
  return path;
}

Uint8List verifyMobileSpeechFixture(ByteData data, Map fixture) {
  final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  if (fixture['filename'] != 'jfk.wav' ||
      bytes.length != fixture['bytes'] ||
      sha256.convert(bytes).toString() != fixture['sha256']) {
    throw const FormatException(
      'Bundled speech fixture does not match its lock',
    );
  }
  return bytes;
}

/// Runs the locked speech checks and writes evidence beside ordinary journals.
Future<({Map<String, Object?> report, List<String> problems})>
runMobileSpeechValidation(String profileId) async {
  final target = Platform.operatingSystem;
  if (!Platform.isAndroid && !Platform.isIOS) {
    throw UnsupportedError('Speech validation requires an Android or iOS app');
  }
  if (!isMobileSpeechProfileId(profileId)) {
    throw const FormatException('Unknown mobile speech profile');
  }
  const androidStaged = bool.fromEnvironment('VALIDATION_ANDROID_STAGED_MODEL');
  const iosStaged = bool.fromEnvironment('VALIDATION_IOS_STAGED_MODEL');
  if (androidStaged && !Platform.isAndroid || iosStaged && !Platform.isIOS) {
    throw StateError('Speech staging does not match the app platform');
  }
  final stagedSource = androidStaged || iosStaged ? '${target}_staged' : null;
  final started = DateTime.now().toUtc();
  final runId = '${started.microsecondsSinceEpoch}-$pid';
  final storage = Platform.isAndroid
      ? await getExternalStorageDirectory()
      : await getApplicationDocumentsDirectory();
  if (storage == null) {
    throw StateError('Speech evidence directory unavailable');
  }
  final output = Directory(p.join(storage.path, 'validation', 'runs', runId));
  Future<({Map<String, Object?> report, List<String> problems})> validate(
    void Function() checkDeadline,
  ) async {
    Directory? fixtureDir;
    try {
      final profile = requireSpeechProfile(
        jsonDecode(
              await rootBundle.loadString(
                '$_assets/speech_profiles/$profileId.json',
              ),
            )
            as Map,
        target,
      );
      if (profile.id != profileId) {
        throw const FormatException('Bundled speech profile differs');
      }
      final pack = profile.pack;
      final backend = profile.backend;
      final lockData = await rootBundle.load('$_assets/speech/$pack.json');
      final lockBytes = lockData.buffer.asUint8List(
        lockData.offsetInBytes,
        lockData.lengthInBytes,
      );
      if (sha256.convert(lockBytes).toString() !=
          const String.fromEnvironment('VALIDATION_SPEECH_LOCK_SHA256')) {
        throw const FormatException(
          'Bundled speech lock differs from the compiled lock',
        );
      }
      final lock = jsonDecode(utf8.decode(lockBytes)) as Map<String, Object?>;
      final artifacts = speechArtifactLocks(lock, pack: pack);
      final support = await getApplicationSupportDirectory();
      final cache = Directory(p.join(support.path, 'validation', 'models'));
      final staging = iosStaged
          ? Directory(p.join(storage.path, 'llamadart-staged'))
          : cache;
      final supplied = <String, String>{
        if (stagedSource != null)
          for (final artifact in artifacts)
            artifact.role: resolveMobileSpeechArtifact(
              staging,
              artifact,
              target: target,
              processId: pid,
            ),
      };
      Uint8List? fixtureBytes;
      File? fixtureFile;
      if (pack != 'tts') {
        fixtureBytes = verifyMobileSpeechFixture(
          await rootBundle.load('$_assets/speech/jfk.wav'),
          lock['fixture'] as Map,
        );
        final temp = await getTemporaryDirectory();
        fixtureDir = await temp.createTemp('validation-speech-fixture-$runId-');
        fixtureFile = await File(
          p.join(fixtureDir.path, 'jfk.wav'),
        ).writeAsBytes(fixtureBytes);
      }
      final identity = <String, Object?>{
        'profile': profileId,
        'source_commit': const String.fromEnvironment('VALIDATION_COMMIT'),
        'source_dirty':
            const String.fromEnvironment('VALIDATION_SOURCE_DIRTY') != 'false',
        'hook_sha256': const String.fromEnvironment('VALIDATION_HOOK_SHA256'),
        'native_tag': const String.fromEnvironment('VALIDATION_NATIVE_TAG'),
        'litert_tag': const String.fromEnvironment('VALIDATION_LITERT_TAG'),
        'bridge_tag': const String.fromEnvironment('VALIDATION_BRIDGE_TAG'),
      };
      checkDeadline();
      final result = await runLockedSpeechPack(
        lock,
        backend: GpuBackend.values.byName(backend),
        cache: cache,
        output: output,
        suppliedPaths: supplied,
        fixtureFile: fixtureFile,
        stagedSource: stagedSource,
        timeout: const Duration(minutes: 10),
        onCheckFinished: (id, status) async {
          checkDeadline();
          await recordMobileSpeechProgress(output, id, status);
          checkDeadline();
        },
        environment: {
          ...identity,
          'platform': target,
          'os': target,
          'build_mode': kReleaseMode
              ? 'release'
              : kProfileMode
              ? 'profile'
              : 'debug',
          'run_id': runId,
          'started_at': started.toIso8601String(),
        },
      );
      return (
        report: result,
        problems: verifySpeechReport(
          result,
          lock: lock,
          expectedBundle: {...identity, 'target': target},
          expectedBackend: backend,
          expectedProfileId: profileId,
          expectedStagedSource: stagedSource,
          fixtureBytes: fixtureBytes,
        ),
      );
    } finally {
      await fixtureDir?.delete(recursive: true);
    }
  }

  return runMobileSpeechWithEvidence(
    output,
    validate,
    timeout: mobileSpeechAppTimeout(target, profileId),
  );
}

/// Persists a completed check without copying its model or transcript evidence.
Future<void> recordMobileSpeechProgress(
  Directory output,
  String id,
  String status,
) async {
  final row = jsonEncode({'id': id, 'status': status});
  await File(
    p.join(output.path, mobileSpeechProgressFile),
  ).writeAsString('$row\n', mode: FileMode.append, flush: true);
  debugPrintSynchronously('LLAMADART_SPEECH_PROGRESS $row');
}

/// Keeps failure evidence in the same directory as the runner's raw report.
Future<T> runMobileSpeechWithEvidence<T>(
  Directory output,
  Future<T> Function(void Function() checkDeadline) validate, {
  required Duration timeout,
}) async {
  if (await FileSystemEntity.type(output.path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    throw StateError('Speech evidence directory already exists');
  }
  await output.create(recursive: true);
  final clock = Stopwatch()..start();
  void checkDeadline() {
    if (clock.elapsed >= timeout) {
      throw TimeoutException('Mobile speech app deadline exceeded', timeout);
    }
  }

  try {
    return await validate(checkDeadline).timeout(timeout);
  } catch (error) {
    await File(p.join(output.path, 'failure.json')).writeAsString(
      jsonEncode({'qualified': false, 'error_type': '${error.runtimeType}'}),
      flush: true,
    );
    rethrow;
  }
}
