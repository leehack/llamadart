@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/speech_catalog.dart';
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/speech_runner.dart';
import '../../../tool/testing/validation/aggregate.dart';

const profilePath =
    'packages/llamadart_validation/assets/profiles/gemma4-gguf-cpu.json';

void main() {
  late Directory scratch;
  late Directory runs;
  late Directory output;

  setUp(() {
    scratch = Directory.systemTemp.createTempSync('wval-aggregate-');
    runs = Directory(p.join(scratch.path, 'runs'))..createSync();
    output = Directory(p.join(scratch.path, 'output'));
  });
  tearDown(() => scratch.deleteSync(recursive: true));

  void write(String directory, String name, Map<String, dynamic> value) {
    final file = File(p.join(runs.path, directory, name));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(jsonEncode(value));
  }

  void evidence(
    String id, {
    String platform = 'macos_arm64',
    bool qualified = true,
    bool assertions = true,
    bool remote = false,
    bool changedModel = false,
    List<String> gaps = const [],
  }) {
    final profile = jsonDecode(File(profilePath).readAsStringSync()) as Map;
    if (changedModel) (profile['model'] as Map)['sha256'] = 'different';
    write(id, remote ? 'report/results.json' : 'results.json', {
      'schema_version': 2,
      'manifest': {
        'run_id': id,
        'profile': profile,
        'environment': {'os': platform.split('_').first, 'build_abi': platform},
      },
      'summary': {
        'qualified': qualified,
        'assertions_passed': assertions,
        'qualification_gaps': gaps,
      },
    });
    if (remote) {
      write(id, 'orchestration.json', {
        'plan': {
          'run_id': id,
          'profile': profile['id'],
          'target': 'gce-linux-cuda',
        },
      });
      write(id, 'remote-summary.json', {
        'qualified': false,
        'provider_passed': true,
        'assertions_passed': true,
        'collection': 'COMPLETE',
        'cleanup': 'INCOMPLETE',
      });
    }
  }

  Future<ProcessResult> aggregate([List<String> filters = const []]) =>
      Process.run(Platform.resolvedExecutable, [
        'tool/testing/validation.dart',
        'aggregate',
        '--runs',
        runs.path,
        '--out',
        output.path,
        ...filters,
      ]);

  test('speech help lists every supported pack and backend', () async {
    final result = await Process.run(Platform.resolvedExecutable, [
      'tool/testing/validation.dart',
      '--help',
    ]);
    expect(result.exitCode, 0, reason: result.stderr as String);
    final usage = RegExp(
      r'^  speech --pack (\S+) --backend (\S+) ',
      multiLine: true,
    ).firstMatch(result.stdout as String);
    expect(usage, isNotNull, reason: 'Missing speech usage in validation help');
    expect(usage!.group(1)!.split('|'), contains('nemotron-omni-stt'));
    expect(
      result.stdout,
      contains('nemotron-omni-stt requires --backend metal'),
    );

    final packs = [
      ...ggufSpeechTranscriptionAdapters.keys,
      'tts',
      'litert-asr',
    ];
    expect(usage.group(1)!.split('|'), unorderedEquals(packs));
    expect(
      usage.group(2)!.split('|'),
      unorderedEquals({
        for (final pack in packs) ...speechCapabilityBackends[pack]!,
      }),
    );
  });

  test(
    'aggregates exact runs and keeps every status and gap visible',
    () async {
      evidence('qualified');
      evidence(
        'failed',
        qualified: false,
        assertions: false,
        gaps: ['assertion_failure'],
      );
      evidence('functional', platform: 'linux_x64', remote: true);
      evidence('virtual', platform: 'android_arm64', remote: true);
      write('virtual', 'orchestration.json', {
        'plan': {
          'run_id': 'virtual',
          'profile': 'gemma4-gguf-cpu',
          'target': 'ddp-android',
        },
      });
      write('virtual', 'remote-summary.json', {
        'device_hardware_type': 'VIRTUAL',
        'qualified': false,
        'provider_passed': true,
        'assertions_passed': true,
        'collection': 'COMPLETE',
        'cleanup': 'VERIFIED',
      });
      evidence('wrong-model', changedModel: true);
      evidence('wrong-abi', platform: 'macos_riscv64');
      evidence('wrong-arch', platform: 'linux_arm64', remote: true);
      final result = await aggregate();
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      final report =
          jsonDecode(
                File(p.join(output.path, 'coverage.json')).readAsStringSync(),
              )
              as Map;
      final rows = (report['rows'] as List).cast<Map>();
      Map row(String id) => rows.singleWhere((row) => row['id'] == id);
      final mac = row('macos-arm64/gguf/cpu/gemma4-e2b/chat');
      expect(mac['status'], 'qualified');
      expect(
        (mac['runs'] as List).map((run) => run['status']),
        unorderedEquals(['qualified', 'failed']),
      );
      final linux = row('linux-x64/gguf/cpu/gemma4-e2b/chat');
      expect(linux['status'], 'functional');
      expect(
        (linux['runs'] as List).single['gaps'],
        contains('cleanup_unverified'),
      );
      final android = row('android-arm64/gguf/cpu/gemma4-e2b/chat');
      expect(android['status'], 'functional');
      expect(
        (android['runs'] as List).single['gaps'],
        contains('virtual_device'),
      );
      expect(row('ios-arm64/gguf/cpu/gemma4-e2b/chat')['status'], 'not_run');
      final exempt = row('ios-arm64/litert/npu/gemma4-e2b/chat');
      expect(exempt['status'], 'exempt');
      expect(
        exempt['issue'],
        'https://github.com/leehack/llamadart/issues/514',
      );
      expect(
        (report['unmatched_runs'] as List).map((run) => run['directory']),
        unorderedEquals(['wrong-model', 'wrong-abi', 'wrong-arch']),
      );
      final html = File(
        p.join(output.path, 'coverage.html'),
      ).readAsStringSync();
      expect(html, contains('cleanup_unverified'));
      expect(html, contains('Qualified'));
      expect(html, contains('https://github.com/leehack/llamadart/issues/514'));
    },
  );

  test('applies the coverage filters', () async {
    Directory(p.join(runs.path, 'evidence&run')).createSync();
    final result = await aggregate([
      '--platform',
      'macos-arm64',
      '--backend',
      'cpu',
      '--use-case',
      'chat',
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    final report =
        jsonDecode(
              File(p.join(output.path, 'coverage.json')).readAsStringSync(),
            )
            as Map;
    for (final row in report['rows'] as List) {
      expect(row['platform'], 'macos-arm64');
      expect(row['backend'], 'cpu');
      expect(row['use_case'], 'chat');
      expect(row['status'], 'not_run');
    }
    final html = File(p.join(output.path, 'coverage.html')).readAsStringSync();
    expect(html, contains('evidence&amp;run'));
    expect(html, isNot(contains('evidence&run')));
  });

  test('escapes evidence labels containing angle brackets', () {
    final html = renderValidationHeatmap(const [], const [
      {'directory': '<script>', 'reason': 'missing_results_json'},
    ]);
    expect(html, contains('&lt;script&gt;'));
    expect(html, isNot(contains('<script>')));
  });
}
