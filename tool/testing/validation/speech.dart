import 'dart:io';

import 'package:path/path.dart' as p;

// A package dependency on the private harness would create a cycle.
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/process_memory_io.dart';
import 'process.dart';

Future<CommandResult> runSpeechPack(
  String packageDirectory,
  Map<String, String> options, {
  required CommandExecutor execute,
  required String operatingSystem,
}) {
  final pack =
      options['pack'] ?? (throw const FormatException('--pack is required'));
  final out =
      options['out'] ?? (throw const FormatException('--out is required'));
  return execute(
    Platform.resolvedExecutable,
    [
      'run',
      pack == 'litert-asr' ? 'bin/dedicated_speech.dart' : 'bin/speech.dart',
      '--pack',
      pack,
      '--backend',
      options['backend'] ?? 'cpu',
      '--out',
      p.absolute(out),
      for (final name in ['model', 'projector', 'tokenizer', 'cache'])
        if (options[name] case final path?) ...['--$name', p.absolute(path)],
    ],
    directory: packageDirectory,
    timeout: const Duration(minutes: 15),
    environment: footprintEnvironmentFor(operatingSystem),
  );
}
