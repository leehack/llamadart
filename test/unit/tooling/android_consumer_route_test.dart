@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/android_consumer_profile.dart';
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/android_qualification_io.dart';
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/android_qualification_raw_export.dart';
import '../../../tool/testing/validation/android_consumer.dart';

const instrumentLog =
    '''
INSTRUMENTATION_STATUS: class=$consumerTestClass
INSTRUMENTATION_STATUS: id=AndroidJUnitRunner
INSTRUMENTATION_STATUS_CODE: 1
INSTRUMENTATION_STATUS_CODE: 0
OK (1 test)
INSTRUMENTATION_CODE: -1
''';

String digest(String text) => sha256.convert(utf8.encode(text)).toString();

void main() {
  test(
    'local release launch must execute the selected test for a bound pair',
    () {
      final appSha = 'a' * 64;
      final testSha = 'b' * 64;
      final release = {
        'kind': 'consumer-pair',
        'app_apk_sha256': appSha,
        'test_apk_sha256': testSha,
        'build_mode': 'release',
        'component': consumerComponent,
        'test_class': consumerTestClass,
        'device_build': 'local-arm64-build',
        'instrument_log_sha256': digest(instrumentLog),
      };
      requireConsumerLaunch(release, instrumentLog, appSha, testSha);
      for (final bad in [
        {...release, 'test_apk_sha256': 'c' * 64},
        {...release, 'build_mode': 'debug'},
        {...release, 'component': '$consumerPackage.test/custom.Runner'},
        {...release, 'kind': 'model-free-release-pipeline'},
      ]) {
        expect(
          () => requireConsumerLaunch(bad, instrumentLog, appSha, testSha),
          throwsStateError,
        );
      }
      final zeroTests = instrumentLog.replaceFirst(
        'OK (1 test)',
        'OK (0 tests)',
      );
      expect(
        () => requireConsumerLaunch(
          {...release, 'instrument_log_sha256': digest(zeroTests)},
          zeroTests,
          appSha,
          testSha,
        ),
        throwsStateError,
      );
      requireConsumerLaunch(
        {
          ...release,
          'kind': 'model-free-release-pipeline',
          'app_apk_sha256': 'd' * 64,
          'test_apk_sha256': 'e' * 64,
          'source_commit': 'f' * 40,
          'test_target': 'integration_test/model_free_release_test.dart',
        },
        instrumentLog,
        appSha,
        testSha,
      );
    },
  );

  test(
    'consumer collection needs the nonce, raw export and a clean app lifetime',
    () async {
      const nonce = '80c7b174-41b0-4d60-a8a9-e621fd600512';
      const pid = 8301;
      const device = {'model': 'SM-A057G', 'api': 35, 'class': 'old'};
      final appSha = 'a' * 64;
      final plan = AndroidConsumerProfilePlan('compact');
      final binding = <String, dynamic>{'source_commit': 'b' * 40};
      final scratch = Directory.systemTemp.createTempSync(
        'consumer-route-test-',
      );
      addTearDown(() => scratch.deleteSync(recursive: true));
      final execution = Directory(p.join(scratch.path, 'execution-000'));
      final envelope = Directory(
        p.joinAll([
          execution.path,
          'artifacts',
          ...consumerRunDirectory.split('/').skip(1),
          nonce,
        ]),
      )..createSync(recursive: true);
      File(p.join(envelope.path, 'watchdog.done')).writeAsStringSync(nonce);
      final instrument = File(p.join(execution.path, 'instrument.log'))
        ..writeAsStringSync(instrumentLog);
      final logcat = File(p.join(execution.path, 'logcat.txt'));
      const log = [
        '12-19 16:02:58.601  2206  2262 I ActivityManager: Start proc $pid:$consumerPackage/u0a273 for added application $consumerPackage',
        '12-19 16:02:59.601  1234  1234 F libc: Fatal signal 11 (SIGSEGV) in another process',
        '12-19 16:03:00.601  $pid  $pid I flutter : consumer release smoke',
        '12-19 16:06:11.020  2206  9370 I ActivityManager: Killing $pid:$consumerPackage/u0a273 (adj 0): stop $consumerPackage due to finished inst',
      ];
      logcat.writeAsStringSync(log.join('\n'));
      final rows = <Map<String, dynamic>>[
        {
          'event': 'manifest',
          'schema': 1,
          'plan': plan.wire,
          'binding': binding,
          'execution_binding': androidQualificationExecutionHash(binding),
          'pid': pid,
          'device_model': device['model'],
          'android_api': device['api'],
          'device_class': device['class'],
          'device_build': 'samsung/a05s/a05s:15/device/build:user/release-keys',
          'qualified': false,
        },
      ];
      final names = {
        'cpuinfo.txt': 'CPU architecture',
        'app_apk.sha256': '$appSha  /data/app/base.apk\n',
        'vkjson.json': '{}',
      };
      for (final id in plan.caseIds) {
        rows.add({'event': 'case_started', 'case_id': id});
        final name = '$id.stderr.log';
        names[name] = 'CPU runtime settings\n';
        names['$id.maps'] = 'mapped cpu library\n';
        for (final event in [
          'public_geometry_stderr_snapshot',
          'public_stderr_capture',
        ]) {
          rows.add({
            'event': event,
            'case_id': id,
            'bytes': names[name]!.length,
            'sha256': digest(names[name]!),
          });
        }
      }
      for (final MapEntry(:key, :value) in names.entries) {
        File(p.join(envelope.path, key)).writeAsStringSync(value);
      }
      expect(
        exportAndroidQualificationRaw(envelope, names.keys, rows.add),
        isTrue,
      );
      rows.add({
        'event': 'summary',
        'qualified': false,
        'functional_assertions_passed': true,
        'raw_export_complete': true,
        'case_inventory': {
          for (final id in plan.caseIds) id: {'status': 'PASS'},
        },
      });
      final journal = File(p.join(envelope.path, 'diagnostic.jsonl'))
        ..writeAsStringSync('${rows.map(jsonEncode).join('\n')}\n');
      final original = journal.readAsStringSync();
      final report = Directory(p.join(scratch.path, 'report'));
      Future<bool> assess({Map? facts}) => assessConsumerExecution(
        Directory.current.path,
        execution,
        report,
        variant: plan.profile,
        device: facts ?? device,
        binding: binding,
        appSha: appSha,
        providerLog: logcat,
        instrumentationLog: instrument,
      );

      // Android shell collection can omit a mode-0600 stderr file. Recovery
      // must verify the complete in-journal export before using those bytes.
      File(
        p.join(envelope.path, '${plan.caseIds.first}.stderr.log'),
      ).deleteSync();
      expect(await assess(), isTrue);
      expect(
        File(
          p.join(
            report.path,
            'consumer-raw',
            '${plan.caseIds.first}.stderr.log',
          ),
        ).existsSync(),
        isTrue,
      );
      expect(
        File(p.join(report.path, 'consumer-process.log')).readAsStringSync(),
        isNot(contains('another process')),
      );
      expect(await assess(facts: {...device, 'api': 34}), isFalse);

      logcat.writeAsStringSync(
        [
          ...log.take(3),
          '12-19 16:03:01.601  $pid  $pid F libc: Fatal signal 4 (SIGILL)',
          log.last,
        ].join('\n'),
      );
      expect(await assess(), isFalse);
      logcat.writeAsStringSync(log.take(3).join('\n'));
      expect(await assess(), isFalse);
      logcat.writeAsStringSync(log.join('\n'));

      journal.writeAsStringSync(
        original.replaceFirst('"base64":"', '"base64":"QQ=='),
      );
      expect(await assess(), isFalse);
      journal.writeAsStringSync(original);
      File(
        p.join(envelope.path, 'watchdog.done'),
      ).writeAsStringSync('old nonce');
      expect(await assess(), isFalse);
    },
  );
}
