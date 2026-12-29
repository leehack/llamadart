#!/usr/bin/env dart

import 'dart:convert';
import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'validation/aggregate.dart';
import 'validation/bundle.dart';
import 'validation/collect.dart';
import 'validation/coverage_catalog.dart';
import 'validation/npu.dart';
import 'validation/process.dart';
import 'validation/remote.dart';
import 'validation/speech.dart';
import 'validation/web.dart';

/// Builds portable bundles and explicitly dispatches/reconciles remote runs.
Future<void> main(List<String> arguments) async {
  try {
    if (arguments.isEmpty || arguments.first == '--help') {
      stdout.writeln(
        'llamadart validation\n'
        '  coverage [--platform <id>] [--backend <id>] [--use-case chat|stt|tts|decision]\n'
        '  aggregate --runs <directory-of-runs> --out <new-directory> [--platform <id>] [--backend <id>] [--use-case <id>]\n'
        '  voice --out <new-directory> [--chat-profile <primary-cpu-profile>] [--chat-model <file>]\n'
        '  speech --pack stt|voxtral-stt|granite-speech-stt|nemotron-omni-stt|tts|litert-asr --backend cpu|metal|vulkan|cuda|opencl --out <new-directory> [--model <file>] [--projector <file>]\n'
        '    nemotron-omni-stt requires --backend metal.\n'
        '  build --target desktop|android|web|ios|ios-inputs --out <new-directory> [--profile <id>] [--internal-diagnostic-run-id <new-id>]\n'
        '    Desktop build preview: --dry-run\n'
        '    Android LiteRT or GGUF (cpu, vulkan) chat staging: --model <private-local-file>\n'
        '    DDP iOS LiteRT or GGUF (cpu, metal) chat staging: --model <private-local-file>\n'
        '    DDP speech staging: --model <file> and --projector <file> or --tokenizer <file>\n'
        '    Android NPU: --kit <directory> --model <file> [--execution-path public_api|native_c_api]\n'
        '  local --profile <id> [--model <path>] [--projector <path>] [--out <new-directory>]\n'
        '  web --bundle <directory> --out <new-directory> [--profile <id>] [--local-model <path>] [--headed] [--port <port>]\n'
        '  report --out <run-directory>\n'
        '  npu-preflight --profile npu-qualcomm-sm8650|npu-tensor-g5|$tensorG6NpuProfile|npu-mediatek-mt6989 [--model <file>] [--kit <directory>] [--out <new-json>]\n'
        '  plan --target firebase-android|firebase-ios|ddp-android|ddp-ios|gce-linux-cuda|gce-windows-cuda|gce-linux-arm64-cpu --config <local-json> --bundle <directory> --out <plan.json>\n'
        '  admit-android-consumer --profile full|compact --app-apk <file> --test-apk <file> --prepared <directory> --launch <json> --launch-log <file> --model <file> --apkanalyzer <file> --out <directory>\n'
        '  run --plan <plan.json> [--dry-run]\n'
        '  status|collect|cleanup --run-id <id>\n'
        '  reassess --run-id <saved-id> --out <new-directory> (offline, prepared dependencies required)\n'
        '  reconcile --run-id <id> --remote-id <matrix-or-numeric-instance-id>\n'
        'Remote commands require explicit account/project and current quota/credit evidence.',
      );
      return;
    }
    final command = arguments.first;
    final options = _options(
      arguments.skip(1).toList(),
      coverage: command == 'coverage',
      aggregate: command == 'aggregate',
      speech: command == 'speech',
      voice: command == 'voice',
      dryRun: command == 'build' || command == 'run',
      consumer: command == 'admit-android-consumer',
      web: command == 'web',
    );
    if (options.containsKey('internal-diagnostic-run-id') &&
        command != 'build') {
      throw const FormatException('Internal diagnostics are a build option');
    }
    final root = File.fromUri(Platform.script).parent.parent.parent.path;
    final package = p.join(root, 'packages', 'llamadart_validation');
    final runRoot = Directory(p.join(root, '.dart_tool', 'validation', 'runs'));
    final profile = options['profile'] ?? 'tiny-gguf-cpu';
    String required(String key) =>
        options[key] ?? (throw FormatException('--$key is required'));
    if (command == 'coverage' || command == 'aggregate') {
      final rows = validationCoverage()
          .where(
            (row) =>
                (options['platform'] == null ||
                    row['platform'] == options['platform']) &&
                (options['backend'] == null ||
                    row['backend'] == options['backend']) &&
                (options['use-case'] == null ||
                    row['use_case'] == options['use-case']),
          )
          .toList();
      if (rows.isEmpty) {
        throw FormatException('No coverage rows match the filters.');
      }
      if (command == 'aggregate') {
        aggregateValidation(
          repository: root,
          runs: Directory(p.absolute(required('runs'))),
          output: Directory(p.absolute(required('out'))),
          plannedRows: rows,
        );
        return;
      }
      stdout.writeln(
        const JsonEncoder.withIndent('  ').convert({
          'schema_version': 1,
          'kind': 'planned_coverage_not_execution_results',
          'rows': rows,
        }),
      );
    } else if (command == 'reassess') {
      final id = required('run-id');
      if (!RegExp(r'^qa-[a-z0-9-]+$').hasMatch(id)) {
        throw const FormatException('Invalid run ID');
      }
      final result = await RemoteController(runRoot, GcloudProvider()).reassess(
        id,
        Directory(p.absolute(required('out'))),
        replay: (saved, output) => reassessSavedRun(root, saved, output),
      );
      stdout.writeln(
        jsonEncode({
          for (final key in [
            'kind',
            'run_id',
            'assertions_passed',
            if (result.containsKey('speech_functional_passed'))
              'speech_functional_passed',
            if (result.containsKey('device_hardware_type'))
              'device_hardware_type',
            'qualified',
          ])
            key: result[key],
        }),
      );
      if (result['qualified'] != true &&
          result['speech_functional_passed'] != true) {
        exitCode = 1;
      }
    } else if (command == 'voice') {
      final result = await executeCommand(
        Platform.resolvedExecutable,
        [
          'run',
          'bin/voice.dart',
          '--out',
          p.absolute(required('out')),
          if (options['chat-profile'] != null) ...[
            '--chat-profile',
            options['chat-profile']!,
          ],
          for (final name in ['chat-model', 'cache'])
            if (options[name] != null) ...[
              '--$name',
              p.absolute(options[name]!),
            ],
        ],
        directory: package,
        timeout: const Duration(minutes: 15),
      );
      stdout.write(result.output);
      stderr.write(result.error);
      exitCode = result.code;
    } else if (command == 'speech') {
      final result = await runSpeechPack(
        package,
        options,
        execute: executeCommand,
        operatingSystem: Platform.operatingSystem,
      );
      stdout.write(result.output);
      stderr.write(result.error);
      exitCode = result.code;
    } else if (command == 'npu-preflight') {
      final report = await inspectNpuInputs(
        root,
        required('profile'),
        modelPath: options['model'],
        kitPath: options['kit'],
      );
      final encoded = const JsonEncoder.withIndent('  ').convert(report);
      if (options['out'] case final output?) {
        final file = File(output);
        file.createSync(exclusive: true);
        file.writeAsStringSync('$encoded\n');
      }
      stdout.writeln(encoded);
      // No hardware execution means no qualification, even if inputs match.
      exitCode = report['dispatch_allowed'] == true ? 0 : 1;
    } else if (command == 'admit-android-consumer') {
      final bundle = await admitAndroidConsumerBundle(
        root,
        required('out'),
        variant: required('profile'),
        appApk: required('app-apk'),
        testApk: required('test-apk'),
        prepared: required('prepared'),
        launchReceipt: required('launch'),
        launchInstrumentLog: required('launch-log'),
        model: required('model'),
        apkanalyzer: required('apkanalyzer'),
      );
      stdout.writeln('Bundle: ${bundle.path}');
    } else if (command == 'build') {
      final dryRun = options.containsKey('dry-run');
      final bundle = await buildValidationBundle(
        root,
        required('target'),
        required('out'),
        profile: profile,
        team: options['team'],
        npuKit: options['kit'],
        model: options['model'],
        projector: options['projector'],
        tokenizer: options['tokenizer'],
        executionPath: options['execution-path'] ?? 'public_api',
        internalDiagnosticRunId: options['internal-diagnostic-run-id'],
        dryRun: dryRun,
      );
      stdout.writeln(
        dryRun
            ? 'Dry run: desktop bundle for $profile on ${Platform.operatingSystem} to ${bundle.path}'
            : 'Bundle: ${bundle.path}',
      );
    } else if (command == 'web') {
      exitCode = await runWebValidation(root, package, options);
    } else if (command == 'local' || command == 'report') {
      final localOutput = p.absolute(
        options['out'] ??
            p.join(
              runRoot.path,
              'local-${DateTime.now().microsecondsSinceEpoch}',
            ),
      );
      Directory? provenanceDirectory;
      if (command == 'local') {
        final provenance = await readValidationProvenance(root);
        provenanceDirectory = Directory.systemTemp.createTempSync(
          'llamadart-provenance-',
        );
        File(
          p.join(provenanceDirectory.path, 'environment.json'),
        ).writeAsStringSync(jsonEncode(provenance));
      }
      late CommandResult result;
      try {
        result = await executeCommand(
          Platform.resolvedExecutable,
          [
            'run',
            command == 'local' ? 'bin/run.dart' : 'bin/report.dart',
            if (command == 'local') ...[
              '--profile',
              profile,
              '--environment-file',
              p.join(provenanceDirectory!.path, 'environment.json'),
              if (options['model'] != null) ...[
                '--model',
                p.absolute(options['model']!),
              ],
              if (options['projector'] != null) ...[
                '--projector',
                p.absolute(options['projector']!),
              ],
              '--out',
              localOutput,
              '--cache',
              p.join(root, '.dart_tool', 'validation', 'model-cache'),
            ] else
              p.absolute(required('out')),
          ],
          directory: package,
          timeout: const Duration(minutes: 20),
        );
      } finally {
        provenanceDirectory?.deleteSync(recursive: true);
      }
      stdout.write(result.output);
      stderr.write(result.error);
      exitCode = result.code;
      if (command == 'local' && Directory(localOutput).existsSync()) {
        File(
          p.join(localOutput, 'stdout.log'),
        ).writeAsStringSync(result.output);
        final nativeLog = File(p.join(localOutput, 'stderr.log'))
          ..writeAsStringSync(result.error);
        final report = await executeCommand(Platform.resolvedExecutable, [
          'run',
          'bin/report.dart',
          localOutput,
          '--native-log',
          nativeLog.path,
        ], directory: package);
        if (result.code == 0 || result.code == 1) exitCode = report.code;
      }
    } else if (command == 'plan') {
      final config =
          jsonDecode(File(required('config')).readAsStringSync())
              as Map<String, dynamic>;
      final bundle = Directory(required('bundle')).absolute;
      final manifest = await verifyBundle(bundle);
      final target = required('target');
      if (target.startsWith('firebase-') && manifest['target'] == 'android') {
        final profileFile = File(p.join(bundle.path, 'profile.json'));
        if (profileFile.existsSync()) {
          requireRemoteNpuDelivery(
            jsonDecode(profileFile.readAsStringSync()) as Map,
            target,
          );
        }
      }
      final json = <String, dynamic>{
        'schema_version': 1,
        'run_id': 'qa-${DateTime.now().toUtc().microsecondsSinceEpoch}',
        'target': target,
        'profile': options['profile'] ?? manifest['profile'],
        'account': config['account'],
        'project': config['project'],
        'settings': config['settings'],
        'bundle': bundle.path,
        if (manifest['android_staged_model'] == true)
          'android_staged_model': true,
        if (manifest['ios_staged_model'] == true) 'ios_staged_model': true,
        if (manifest.containsKey('speech_lock_sha256'))
          'speech_validation': true,
        'bundle_sha256':
            (await sha256
                    .bind(
                      File(
                        p.join(bundle.path, 'bundle-manifest.json'),
                      ).openRead(),
                    )
                    .first)
                .toString(),
      };
      final plan = RemotePlan(json);
      plan.validateBudget(DateTime.now().toUtc());
      if (plan.consumerVariant != null || plan.speechValidation) {
        requireRemoteBundleTarget(plan, manifest);
      }
      File(required('out')).writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(json),
        flush: true,
      );
      stdout.writeln(
        'Plan written; no remote resources created: ${required('out')}',
      );
    } else {
      final controller = RemoteController(
        runRoot,
        GcloudProvider(),
        assess: (plan, directory) => assessCollectedRun(root, plan, directory),
      );
      final interrupt = ProcessSignal.sigint.watch().listen(
        (_) => controller.cancel(),
      );
      StreamSubscription<ProcessSignal>? termination;
      if (!Platform.isWindows) {
        termination = ProcessSignal.sigterm.watch().listen(
          (_) => controller.cancel(),
        );
      }
      try {
        Map<String, dynamic> state;
        if (command == 'run') {
          final plan = RemotePlan(
            jsonDecode(File(required('plan')).readAsStringSync())
                as Map<String, dynamic>,
          );
          if (options.containsKey('dry-run')) {
            await controller.dryRun(plan);
            stdout.writeln(
              'Dry run: verified ${plan.profile} bundle for ${plan.target}; no remote resources created',
            );
            return;
          }
          state = await controller.run(plan);
        } else if ([
          'status',
          'collect',
          'cleanup',
          'reconcile',
        ].contains(command)) {
          final id = required('run-id');
          if (!RegExp(r'^qa-[a-z0-9-]+$').hasMatch(id)) {
            throw const FormatException('Invalid run ID');
          }
          state = await controller.recover(
            id,
            command,
            remoteId: command == 'reconcile' ? required('remote-id') : null,
          );
        } else {
          throw FormatException('Unknown command: $command');
        }
        final deviceHardware = (state['remote'] as Map)['device_hardware_type'];
        stdout.writeln(
          jsonEncode({
            'phase': state['phase'],
            'device_hardware_type': ?deviceHardware,
            if (deviceHardware == 'VIRTUAL')
              'packaging_passed': state['packaging_passed'],
            if (state.containsKey('speech_functional_passed'))
              'speech_functional_passed': state['speech_functional_passed'],
            'cleanup': state['cleanup'],
            'collection': state['collection'],
            'error': state['error'],
          }),
        );
        if (state['qualified'] != true &&
            state['packaging_passed'] != true &&
            state['speech_functional_passed'] != true) {
          exitCode = 1;
        }
      } finally {
        await interrupt.cancel();
        await termination?.cancel();
      }
    }
  } catch (error) {
    stderr.writeln('Validation command failed: $error');
    exitCode = 1;
  }
}

Map<String, String> _options(
  List<String> args, {
  bool coverage = false,
  bool aggregate = false,
  bool speech = false,
  bool voice = false,
  bool dryRun = false,
  bool consumer = false,
  bool web = false,
}) {
  final allowed = coverage || aggregate
      ? {
          'platform',
          'backend',
          'use-case',
          if (aggregate) ...['runs', 'out'],
        }
      : speech
      ? {'pack', 'backend', 'out', 'model', 'projector', 'tokenizer', 'cache'}
      : voice
      ? {'out', 'cache', 'chat-model', 'chat-profile'}
      : web
      ? {'bundle', 'out', 'profile', 'local-model', 'port'}
      : consumer
      ? {
          'profile',
          'app-apk',
          'test-apk',
          'prepared',
          'launch',
          'launch-log',
          'model',
          'apkanalyzer',
          'out',
        }
      : {
          'team',
          'target',
          'out',
          'profile',
          'model',
          'projector',
          'tokenizer',
          'kit',
          'execution-path',
          'internal-diagnostic-run-id',
          'config',
          'bundle',
          'plan',
          'run-id',
          'remote-id',
        };
  final options = <String, String>{};
  for (var i = 0; i < args.length; i++) {
    if (web && args[i] == '--headed' && !options.containsKey('headed')) {
      options['headed'] = 'true';
      continue;
    }
    if (dryRun && args[i] == '--dry-run') {
      if (options.containsKey('dry-run')) {
        throw const FormatException('Unknown/duplicate option: dry-run');
      }
      options['dry-run'] = 'true';
      continue;
    }
    if (!args[i].startsWith('--') ||
        i + 1 >= args.length ||
        args[i + 1].startsWith('--')) {
      throw const FormatException('Options require --name value');
    }
    final key = args[i].substring(2);
    if (!allowed.contains(key) || options.containsKey(key)) {
      throw FormatException('Unknown/duplicate option: $key');
    }
    options[key] = args[++i];
  }
  return options;
}
