import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

// The private harness depends on llamadart, so the root tool shares its locks
// and binding checks via source imports to avoid a package dependency cycle.
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/android_consumer_profile.dart';
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/android_qualification_io.dart';
import 'process.dart';

const consumerPackage = 'com.example.llamadart_chat_example';
const consumerTestClass = '$consumerPackage.MainActivityTest';
const consumerRunner = 'androidx.test.runner.AndroidJUnitRunner';
const consumerComponent = '$consumerPackage.test/$consumerRunner';
const consumerTestTarget =
    'integration_test/android_consumer_profile_test.dart';
const consumerModelDevicePath = '/data/local/tmp/llamadart-smoke.gguf';
const consumerRunDirectory =
    '/sdcard/Android/data/$consumerPackage/files/android_qualification';
const consumerBundleField = 'android_consumer_cpu_profile';

String? androidConsumerVariant(String id) => switch (id) {
  'android-consumer-full' => 'full',
  'android-consumer-compact' => 'compact',
  _ => null,
};

Map<String, dynamic> consumerModelLock(String variant) =>
    AndroidConsumerProfilePlan(variant).fixture.model.cast<String, dynamic>();

Map<String, Object?> consumerBundleProfile(String variant) => {
  'id': 'android-consumer-$variant',
  'runtime': 'gguf',
  'backend': 'cpu',
  'model': consumerModelLock(variant),
};

const consumerReceiptPaths = [
  'consumer/binding.json',
  'consumer/plan.json',
  'consumer/source-inventory.json',
  'consumer/apk-verification.json',
  'consumer/launch.json',
  'consumer/launch-instrument.log',
];

Map<String, dynamic> _readObject(File file) =>
    jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;

bool _matches(String pattern, Object? value) =>
    value is String && RegExp(pattern).hasMatch(value);

bool _isSha256(Object? value) => _matches(r'^[0-9a-f]{64}$', value);

String _digest(File file) => sha256.convert(file.readAsBytesSync()).toString();

Future<Map<String, dynamic>> verifyConsumerApkPair(
  String repository,
  Directory bundle,
  String apkanalyzer, {
  CommandExecutor execute = executeCommand,
}) async {
  final result = await execute('python3', [
    p.join(
      repository,
      'packages/llamadart_validation/native/android_qualification/verify_apk.py',
    ),
    '--apk',
    p.join(bundle.path, 'app.apk'),
    '--test-apk',
    p.join(bundle.path, 'test.apk'),
    '--binding',
    p.join(bundle.path, consumerReceiptPaths[0]),
    '--plan',
    p.join(bundle.path, consumerReceiptPaths[1]),
    '--apkanalyzer',
    apkanalyzer,
  ], timeout: const Duration(minutes: 8));
  if (result.code != 0) {
    throw StateError('Consumer APK verification failed: ${result.error}');
  }
  return jsonDecode(result.output) as Map<String, dynamic>;
}

/// Checks evidence of the explicitly selected Android test completing once.
bool consumerInstrumentationPassed(String log) {
  bool exactlyOnce(String line) =>
      RegExp(
        '^${RegExp.escape(line)}\r?\$',
        multiLine: true,
      ).allMatches(log).length ==
      1;
  return exactlyOnce('INSTRUMENTATION_STATUS_CODE: 1') &&
      exactlyOnce('INSTRUMENTATION_STATUS_CODE: 0') &&
      exactlyOnce('INSTRUMENTATION_CODE: -1') &&
      exactlyOnce('OK (1 test)') &&
      log.contains('INSTRUMENTATION_STATUS: class=$consumerTestClass') &&
      log.contains('INSTRUMENTATION_STATUS: id=AndroidJUnitRunner') &&
      !RegExp(
        r'INSTRUMENTATION_(?:FAILED|ABORTED)|FAILURES!!!|Process crashed',
      ).hasMatch(log);
}

/// Checks that the retained local launch is for this pair or a separately
/// identified model-free release pipeline control, with the raw result attached.
void requireConsumerLaunch(
  Map launch,
  String log,
  String appSha,
  String testSha,
) {
  final samePair =
      launch['app_apk_sha256'] == appSha &&
      launch['test_apk_sha256'] == testSha;
  final identifiedControl =
      launch['kind'] == 'model-free-release-pipeline' &&
      launch['app_apk_sha256'] != appSha &&
      _isSha256(launch['app_apk_sha256']) &&
      _isSha256(launch['test_apk_sha256']) &&
      _matches(r'^[a-f0-9]{40}$', launch['source_commit']) &&
      _matches(r'^integration_test/[a-z0-9_]+\.dart$', launch['test_target']) &&
      launch['test_target'] != consumerTestTarget;
  if (launch['build_mode'] != 'release' ||
      launch['component'] != consumerComponent ||
      launch['test_class'] != consumerTestClass ||
      !_matches(r'^\S.*$', launch['device_build']) ||
      launch['instrument_log_sha256'] !=
          sha256.convert(utf8.encode(log)).toString() ||
      !((launch['kind'] == 'consumer-pair' && samePair) || identifiedControl) ||
      !consumerInstrumentationPassed(log)) {
    throw StateError(
      'Successful local release instrumentation launch required',
    );
  }
}

/// Validates the source, runtime, APK and launch receipts against an inventory
/// whose files have already been hashed.
Map<String, dynamic> requireConsumerReceipts(
  Directory bundle,
  Map manifest,
  Map files,
  String variant,
) {
  if (manifest['target'] != 'android' ||
      manifest[consumerBundleField] != variant ||
      manifest['profile'] != 'android-consumer-$variant' ||
      manifest['source_dirty'] != false ||
      manifest['test_target'] != consumerTestTarget ||
      manifest['build_mode'] != 'release' ||
      manifest['android_staged_model'] != true ||
      ![
        'app.apk',
        'test.apk',
        'profile.json',
        ...consumerReceiptPaths,
      ].every(files.containsKey)) {
    throw StateError('Incomplete Android consumer release bundle');
  }
  File file(String name) => File(p.join(bundle.path, name));
  final profile = AndroidConsumerProfilePlan(variant);
  final binding = readAndroidQualificationBinding(
    file(consumerReceiptPaths[0]).readAsStringSync(),
    profile.fixture,
    consumerCpuProfile: variant,
    consumerPlanHash: profile.hash,
  );
  final source = _readObject(file(consumerReceiptPaths[2]));
  final apk = _readObject(file(consumerReceiptPaths[3]));
  final test = apk['instrumentation'] as Map?;
  final appSha = (files['app.apk'] as Map)['sha256'] as String;
  final testSha = (files['test.apk'] as Map)['sha256'] as String;
  if (jsonEncode(_readObject(file('profile.json'))) !=
          jsonEncode(consumerBundleProfile(variant)) ||
      (files[consumerReceiptPaths[1]] as Map)['sha256'] != profile.hash ||
      (files[consumerReceiptPaths[2]] as Map)['sha256'] !=
          binding['source_inventory_sha256'] ||
      (source['example/chat_app/pubspec.yaml'] as Map?)?['sha256'] !=
          binding['consumer_pubspec_sha256'] ||
      !_isSha256(
        (source['example/chat_app/pubspec.lock'] as Map?)?['sha256'],
      ) ||
      (source['hook/build.dart'] as Map?)?['sha256'] !=
          binding['hook_sha256'] ||
      (source['lib/src/hook/native_bundle_config.dart'] as Map?)?['sha256'] !=
          binding['selector_sha256'] ||
      manifest['source_commit'] != binding['source_commit'] ||
      manifest['source_tree'] != binding['source_tree'] ||
      apk['qualified'] != false ||
      apk['android_launch_observed'] != false ||
      apk['apk_sha256'] != appSha ||
      test?['test_apk_sha256'] != testSha ||
      test?['target_package'] != consumerPackage ||
      test?['runner'] != consumerRunner ||
      test?['test_runtime_annotations_verified'] != true ||
      test?['release_manifests_verified'] != true ||
      appSha == testSha) {
    throw StateError('Consumer APK, source or runtime receipt mismatch');
  }
  requireConsumerLaunch(
    _readObject(file(consumerReceiptPaths[4])),
    file(consumerReceiptPaths[5]).readAsStringSync(),
    appSha,
    testSha,
  );
  return binding;
}

/// Source identity comes from the isolated preparation, not the tool's HEAD.
Map<String, dynamic> consumerBundleProvenance(
  Directory bundle,
  String variant,
) {
  final binding = _readObject(
    File(p.join(bundle.path, consumerReceiptPaths[0])),
  );
  return {
    'target': 'android',
    'profile': 'android-consumer-$variant',
    consumerBundleField: variant,
    'build_mode': 'release',
    'test_target': consumerTestTarget,
    'source_commit': binding['source_commit'],
    'source_tree': binding['source_tree'],
    'source_dirty': binding['source_dirty'],
    'android_staged_model': true,
  };
}

/// Resolves the single pulled nonce envelope inside the owned execution.
Directory? consumerEnvelope(Directory execution) {
  final root = Directory(
    p.joinAll([
      execution.path,
      'artifacts',
      ...consumerRunDirectory.split('/').skip(1),
    ]),
  );
  if (!root.existsSync()) return null;
  final entries = root.listSync(followLinks: false);
  if (entries.length != 1 || entries.single is! Directory) return null;
  final entry = entries.single as Directory;
  return _matches(
        r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$',
        p.basename(entry.path),
      )
      ? entry
      : null;
}

/// Android normally stops this process after instrumentation returns. Require
/// that observed lifecycle and retain native or system crash records for its PID.
Future<bool> retainConsumerProcessLog(File log, File output, int pid) async {
  if (log.lengthSync() > 128 * 1024 * 1024) return false;
  final package = RegExp.escape(consumerPackage);
  final start = RegExp('ActivityManager: Start proc $pid:$package/');
  final finish = RegExp(
    'ActivityManager: Killing $pid:$package/.*due to finished inst',
  );
  final thread = RegExp(
    r'^\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}\s+(\d+)\s+\d+\s+[VDIWEF]\s+',
  );
  final tombstone = RegExp('\\bpid: *$pid\\b.*>>> $package <<<');
  final systemDeath = RegExp(
    'ActivityManager: (?:Process $package \\(pid $pid\\) has died|Killing $pid:$package/)',
  );
  final failure = RegExp(
    r'SIGILL|illegal instruction|SIGSEGV|SIGABRT|fatal signal|fatal exception|watchdog.*(?:fail|timeout)|ANR in',
    caseSensitive: false,
  );
  var starts = 0;
  var finishes = 0;
  var appLines = 0;
  var failed = false;
  final sink = output.openWrite();
  try {
    await for (final line
        in log
            .openRead()
            .transform(const Utf8Decoder(allowMalformed: true))
            .transform(const LineSplitter())) {
      final launch = start.hasMatch(line);
      final completed = finish.hasMatch(line);
      final death = systemDeath.hasMatch(line);
      final crash = tombstone.hasMatch(line);
      if (launch) starts++;
      final appLine =
          starts == 1 && finishes == 0 && thread.firstMatch(line)?[1] == '$pid';
      if (appLine) appLines++;
      if (launch || completed || death || appLine || crash) sink.writeln(line);
      if (crash ||
          (appLine && failure.hasMatch(line)) ||
          (death && finishes == 0 && !completed)) {
        failed = true;
      }
      if (completed) finishes++;
    }
  } finally {
    await sink.close();
  }
  return !failed && starts == 1 && finishes == 1 && appLines > 0;
}

/// Grades a pulled journal and the process that produced it. The remote
/// controller independently requires provider success and verified cleanup.
Future<bool> assessConsumerExecution(
  String repository,
  Directory execution,
  Directory report, {
  required String variant,
  required Map device,
  required Map binding,
  required String appSha,
  required File providerLog,
  required File instrumentationLog,
  CommandExecutor execute = executeCommand,
}) async {
  final envelope = consumerEnvelope(execution);
  if (envelope == null ||
      !providerLog.existsSync() ||
      !instrumentationLog.existsSync()) {
    return false;
  }
  final journal = File(p.join(envelope.path, 'diagnostic.jsonl'));
  final done = File(p.join(envelope.path, 'watchdog.done'));
  if (!journal.existsSync() || journal.lengthSync() > 64 * 1024 * 1024) {
    return false;
  }
  final rows = const LineSplitter().convert(journal.readAsStringSync());
  if (rows.length < 2) return false;
  final manifest = jsonDecode(rows.first) as Map;
  final summary = jsonDecode(rows.last) as Map;
  final pid = manifest['pid'];
  if (pid is! int || pid <= 0) return false;
  report.createSync(recursive: true);
  final processPassed = await retainConsumerProcessLog(
    providerLog,
    File(p.join(report.path, 'consumer-process.log')),
    pid,
  );
  final plan = AndroidConsumerProfilePlan(variant);
  if (!processPassed ||
      !consumerInstrumentationPassed(instrumentationLog.readAsStringSync()) ||
      !done.existsSync() ||
      done.readAsStringSync() != p.basename(envelope.path) ||
      File(p.join(envelope.path, 'watchdog-failure.json')).existsSync() ||
      manifest['event'] != 'manifest' ||
      manifest['schema'] != 1 ||
      manifest['qualified'] != false ||
      jsonEncode(manifest['plan']) != jsonEncode(plan.wire) ||
      manifest['execution_binding'] !=
          androidQualificationExecutionHash(binding.cast<String, dynamic>()) ||
      jsonEncode(manifest['binding']) != jsonEncode(binding) ||
      manifest['device_model'] != device['model'] ||
      manifest['android_api'] != device['api'] ||
      manifest['device_class'] != device['class'] ||
      !_matches(r'^\S.*$', manifest['device_build']) ||
      summary['event'] != 'summary' ||
      summary['qualified'] != false ||
      summary['functional_assertions_passed'] != true ||
      summary['raw_export_complete'] != true) {
    return false;
  }
  final cases = summary['case_inventory'];
  if (cases is! Map ||
      cases.length != plan.caseIds.length ||
      !plan.caseIds.every((id) => (cases[id] as Map?)?['status'] == 'PASS')) {
    return false;
  }
  final scratch = Directory.systemTemp.createTempSync('android-consumer-raw-');
  try {
    final raw = Directory(p.join(scratch.path, 'raw'));
    final decoded = await execute('python3', [
      p.join(
        repository,
        'packages/llamadart_validation/native/android_qualification/decode_raw.py',
      ),
      journal.path,
      '--out',
      raw.path,
    ], timeout: const Duration(minutes: 2));
    if (decoded.code != 0) return false;
    final apk = File(p.join(raw.path, 'app_apk.sha256'));
    if (!apk.existsSync() || !apk.readAsStringSync().startsWith('$appSha ')) {
      return false;
    }
    final recovered = Directory(p.join(report.path, 'consumer-raw'))
      ..createSync();
    for (final file in raw.listSync().whereType<File>()) {
      final name = p.basename(file.path);
      final pulled = File(p.join(envelope.path, name));
      if (pulled.existsSync() && _digest(pulled) != _digest(file)) return false;
      file.copySync(p.join(recovered.path, name));
    }
    File(p.join(report.path, 'consumer-summary.json')).writeAsStringSync(
      jsonEncode({
        'nonce': p.basename(envelope.path),
        'pid': pid,
        'device_model': manifest['device_model'],
        'android_api': manifest['android_api'],
        'device_class': manifest['device_class'],
        'device_build': manifest['device_build'],
        'cases': cases,
      }),
    );
    return true;
  } finally {
    scratch.deleteSync(recursive: true);
  }
}
