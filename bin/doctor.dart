import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:llamadart/src/core/diagnostics/runtime_setup_report.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/platform/io/doctor_check_text.dart';
import 'package:llamadart/src/platform/io/native_diagnostics.dart';

const String _usage = '''
Usage: dart run llamadart:doctor [--json]
       dart run llamadart:doctor --check [--devices] [--runtime <llama_cpp|litert_lm|stable_diffusion>] [--json]
       dart run llamadart:doctor --help

Produces a model-free desktop setup report (macOS, Linux, Windows).
The default report initializes no native libraries and starts no commands.
With --check, each runtime is loaded in a separate process.
Add --devices to inspect backends, GPUs and default selection without a model.
Before main, dart run's build hook can prepare/download assets or fail.
Web/mobile and Flutter app/device/browser validation are outside this scope.
Exit codes: 0 report/help, 1 report unavailable, 2 check failed, 64 invalid arguments.''';

Future<void> main(
  List<String> arguments, {
  bool Function()? isStderrTerminal,
}) async {
  if (arguments.length == 1 &&
      const {'--help', '-h'}.contains(arguments.single)) {
    stdout.writeln(_usage);
    return;
  }
  void invalid() {
    stderr.writeln('doctor: invalid arguments. Use --help.');
    exitCode = 64;
  }

  final flags = <String>{};
  String? runtime;
  for (var i = 0; i < arguments.length; i++) {
    final flag = arguments[i];
    if (!const {'--json', '--check', '--runtime', '--devices'}.contains(flag) ||
        !flags.add(flag)) {
      invalid();
      return;
    }
    if (flag == '--runtime') {
      if (++i == arguments.length ||
          !nativeDiagnosticRuntimes.contains(arguments[i])) {
        invalid();
        return;
      }
      runtime = arguments[i];
    }
  }
  final check = flags.contains('--check');
  final json = flags.contains('--json');
  final devices = flags.contains('--devices');
  if ((runtime != null || devices) && !check) {
    invalid();
    return;
  }
  final interrupt = Completer<void>();
  final signals = <StreamSubscription<ProcessSignal>>[];
  ProcessSignal? interruptedBy;
  if (check && (Platform.isMacOS || Platform.isLinux)) {
    for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm]) {
      signals.add(
        signal.watch().listen((signal) {
          if (interrupt.isCompleted) return;
          interruptedBy = signal;
          interrupt.complete();
        }),
      );
    }
  }
  try {
    final report = await collectLlamaRuntimeSetupReport();
    if (check) {
      final checks = await runAllNativeDiagnostics(
        runtime: runtime,
        probeDevices: devices,
        cancellation: signals.isEmpty ? null : interrupt,
        onStart:
            devices &&
                (isStderrTerminal?.call() ??
                    stdioType(stderr) == StdioType.terminal)
            ? (runtime) => stderr.writeln(doctorCheckProgressLine(runtime))
            : null,
      );
      if (interruptedBy != null) throw const NativeDiagnosticInterrupted();
      stdout.writeln(
        json
            ? jsonEncode(
                doctorCheckJsonReport(report, checks, probeDevices: devices),
              )
            : doctorCheckTextReport(
                report,
                checks,
                explicitRuntime: runtime != null,
                probeDevices: devices,
              ),
      );
      exitCode =
          doctorCheckHasFailures(
            report,
            checks,
            explicitRuntime: runtime != null,
          )
          ? 2
          : 0;
    } else {
      stdout.writeln(json ? jsonEncode(report.toJson()) : report.toText());
    }
  } on NativeDiagnosticInterrupted {
    stderr.writeln('doctor: check interrupted.');
    exitCode = interruptedBy == ProcessSignal.sigint ? 130 : 143;
  } on LlamaUnsupportedException {
    stderr.writeln(
      'doctor: report unavailable. Run on macOS, Linux or Windows desktop; '
      'validate mobile/Web in the intended app/device/browser.',
    );
    exitCode = 1;
  } catch (_) {
    // Raw failures can contain local paths or environment values.
    stderr.writeln('doctor: report unavailable. Retry on a supported desktop.');
    exitCode = 1;
  } finally {
    for (final signal in signals) {
      await signal.cancel();
    }
  }
}
