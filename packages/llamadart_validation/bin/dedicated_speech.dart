import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/io.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/runtime_environment.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  Directory? owned;
  try {
    final options = parseOptions(args, {
      'pack',
      'backend',
      'model',
      'tokenizer',
      'out',
      'cache',
    });
    if (options['pack'] != 'litert-asr' || options['backend'] != 'cpu') {
      throw ArgumentError('Dedicated speech requires litert-asr and cpu');
    }
    requireValidationRuntimeEnvironment();
    final output = Directory(
      options['out'] ?? (throw ArgumentError('--out required')),
    );
    if (output.existsSync()) throw StateError('Output must be new');
    output.createSync(recursive: true);
    File(p.join(output.path, '.speech-owner')).createSync(exclusive: true);
    owned = output;
    final assets = p.join(
      File.fromUri(Platform.script).parent.parent.path,
      'assets',
      'speech',
    );
    final lock =
        jsonDecode(File(p.join(assets, 'litert-asr.json')).readAsStringSync())
            as Map<String, dynamic>;
    final result = await runLockedSpeechPack(
      lock,
      backend: GpuBackend.cpu,
      cache: Directory.current,
      output: output,
      requireSuppliedPaths: true,
      suppliedPaths: {
        for (final role in speechLockedArtifacts['litert-asr']!)
          role: ?options[role],
      },
      fixtureFile: File(p.join(assets, lock['fixture']['filename'] as String)),
    );
    final report = File(p.join(output.path, 'speech-results.json'));
    stdout.writeln('Speech report: ${report.path}');
    final capabilityProblems = verifySpeechCapabilityJournal(
      jsonDecode(await report.readAsString()) as Map<String, Object?>,
      lock: lock,
    );
    for (final problem in capabilityProblems) {
      stderr.writeln('Speech capability evidence: $problem');
    }
    if (result['functional_pass'] != true || capabilityProblems.isNotEmpty) {
      exitCode = 1;
    }
  } catch (error) {
    stderr.writeln('Dedicated speech validation failed: ${error.runtimeType}');
    if (owned != null) {
      await File(p.join(owned.path, 'failure.json')).writeAsString(
        jsonEncode({'qualified': false, 'error_type': '${error.runtimeType}'}),
      );
    }
    exitCode = 1;
  }
}
