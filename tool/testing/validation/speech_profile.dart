import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

// The root package cannot depend on the private harness that consumes it.
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/speech_profile.dart';
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/speech_report_verifier.dart';

// ignore: avoid_relative_lib_imports
export '../../../packages/llamadart_validation/lib/src/speech_profile.dart';

const speechLockFile = 'speech-lock.json';

/// Reads the two-artifact lock bound to the bundle inventory and profile.
({SpeechProfile profile, Map<String, Object?> lock}) requireSpeechBundle(
  Directory directory,
  Map<String, dynamic> manifest,
  Map files,
  Map profile,
) {
  final target = manifest['target'];
  if (target is! String ||
      manifest['profile'] != profile['id'] ||
      manifest['test_target'] != speechValidationTestTarget ||
      files.containsKey('qa-app.apk')) {
    throw StateError('Invalid speech bundle identity or test target');
  }
  final speechProfile = requireSpeechProfile(profile, target);
  final bytes = File(p.join(directory.path, speechLockFile)).readAsBytesSync();
  final hash = sha256.convert(bytes).toString();
  final entry = files[speechLockFile];
  if (hash != manifest['speech_lock_sha256'] ||
      entry is! Map ||
      entry['sha256'] != hash ||
      entry['bytes'] != bytes.length) {
    throw StateError('Speech bundle lock checksum mismatch');
  }
  final lock = jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
  final artifacts = speechArtifactLocks(lock, pack: speechProfile.pack);
  final staged =
      manifest.containsKey('android_staged_model') ||
      manifest.containsKey('ios_staged_model');
  final payloads = files.keys
      .cast<String>()
      .where((name) => name.startsWith('staged-'))
      .toSet();
  if (staged &&
          (manifest['${target}_staged_model'] != true ||
              manifest.containsKey(
                target == 'ios' ? 'android_staged_model' : 'ios_staged_model',
              )) ||
      payloads.length != (staged ? artifacts.length : 0)) {
    throw StateError('Speech staging requires both locked sidecars');
  }
  if (staged) {
    for (final artifact in artifacts) {
      final receipt = files[artifact.payload];
      if (receipt is! Map ||
          receipt['sha256'] != artifact.lock['sha256'] ||
          receipt['bytes'] != artifact.lock['bytes']) {
        throw StateError(
          'Speech sidecar disagrees with the ${artifact.role} lock',
        );
      }
    }
  }
  return (profile: speechProfile, lock: lock);
}

/// Grades only bounded raw provider evidence against the planned bundle.
bool gradeCollectedSpeechRun(
  Directory run,
  String package,
  SpeechProfile profile,
  Map<String, Object?> lock,
  Map<String, dynamic> bundle, {
  required String? stagedSource,
}) {
  final reportDir = Directory(p.join(run.path, 'report'))
    ..createSync(recursive: true);
  final retained = File(p.join(reportDir.path, 'speech-results.json'));
  if (retained.existsSync()) retained.deleteSync();
  final problems = <String>[];
  final skipped = <Map<String, String>>[];
  final source = Directory(p.join(run.path, 'remote-results'));
  final files =
      (source.existsSync()
              ? source.listSync(recursive: true, followLinks: false)
              : const <FileSystemEntity>[])
          .whereType<File>()
          .toList();
  final candidates = files
      .where((file) => p.basename(file.path) == 'speech-results.json')
      .toList();
  final incomplete =
      candidates.isEmpty &&
      files.any((file) => p.basename(file.path) == mobileSpeechProgressFile);
  if (candidates.length != 1) {
    problems.add(
      incomplete
          ? 'Incomplete speech run: progress was collected without a final report'
          : 'Expected a unique speech-results.json in the collected run',
    );
  } else if (candidates.single.lengthSync() > 2 * 1024 * 1024) {
    problems.add('Speech report exceeds the collection size limit');
  } else {
    try {
      final receipt =
          jsonDecode(candidates.single.readAsStringSync())
              as Map<String, Object?>;
      candidates.single.copySync(retained.path);
      final fixture = profile.pack == 'tts'
          ? null
          : File(
              p.join(package, 'assets', 'speech', 'jfk.wav'),
            ).readAsBytesSync();
      problems.addAll(
        verifySpeechReport(
          receipt,
          lock: lock,
          fixtureBytes: fixture,
          expectedBundle: bundle,
          expectedBackend: profile.backend,
          expectedProfileId: profile.id,
          expectedStagedSource: stagedSource,
        ),
      );
      final preparation = receipt['preparation'];
      if (stagedSource == null &&
          preparation is Map &&
          preparation.values.whereType<Map>().any(
            (entry) => entry.containsKey('source'),
          )) {
        problems.add('Download-based speech run reports a staged source');
      }
      if (receipt['checks'] case final List checks) {
        for (final row in checks.whereType<Map>()) {
          if (row['status'] == 'SKIP' &&
              const [
                'peak_memory_bound',
                'leak_slope_bound',
                'interrupt_memory_bound',
              ].contains(row['id']) &&
              row['skip_reason'] is String) {
            skipped.add({
              'id': row['id'] as String,
              'reason': row['skip_reason'] as String,
            });
          }
        }
      }
    } on FormatException {
      problems.add('Malformed collected speech report');
    } on TypeError {
      problems.add('Malformed collected speech report');
    } on FileSystemException {
      problems.add('Cannot read collected speech report or locked fixture');
    }
  }
  File(p.join(reportDir.path, 'speech-verdict.json')).writeAsStringSync(
    jsonEncode({
      'schema_version': 1,
      'kind': 'speech_verdict',
      'profile': profile.id,
      'backend': profile.backend,
      'qualified': false,
      'speech_functional_passed': problems.isEmpty,
      if (incomplete) 'assessment': 'INCOMPLETE',
      'skipped_memory_checks': skipped,
      'problems': problems,
    }),
    flush: true,
  );
  return problems.isEmpty;
}
