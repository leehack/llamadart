import 'dart:convert';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_validation/io.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:llamadart_validation/src/runtime_environment.dart';
import 'package:llamadart_validation/src/speech_runner.dart';
import 'package:path/path.dart' as p;

/// Runs locked GGUF speech packs; output is explicitly diagnostic qualification.
Future<void> main(List<String> args) async {
  Directory? output;
  var ownsOutput = false;
  try {
    final options = parseOptions(args, {
      'pack',
      'backend',
      'model',
      'projector',
      'out',
      'cache',
    });
    final pack = options['pack'] ?? '';
    final isTranscription = ggufSpeechTranscriptionAdapters.containsKey(pack);
    if (!isTranscription && pack != 'tts') {
      throw ArgumentError(
        "--pack must be ${[...ggufSpeechTranscriptionAdapters.keys, 'tts'].join(', ')}",
      );
    }
    final backend = GpuBackend.values.byName(options['backend'] ?? 'cpu');
    final allowedBackends = speechCapabilityBackends[pack]!;
    if (!allowedBackends.contains(backend.name)) {
      stderr.writeln(
        '$pack requires --backend ${allowedBackends.join(' or ')}.',
      );
      exitCode = 1;
      return;
    }
    requireValidationRuntimeEnvironment();
    output = Directory(
      options['out'] ?? (throw ArgumentError('--out is required')),
    );
    if (output.existsSync()) throw StateError('Output must be a new directory');
    output.createSync(recursive: true);
    File(p.join(output.path, '.speech-owner')).createSync(exclusive: true);
    ownsOutput = true;
    final assets = Directory(
      p.join(
        File.fromUri(Platform.script).parent.parent.path,
        'assets',
        'speech',
      ),
    );
    final lock =
        jsonDecode(File(p.join(assets.path, '$pack.json')).readAsStringSync())
            as Map<String, dynamic>;
    final fixture = lock['fixture'] as Map<String, dynamic>?;
    final result = await runLockedSpeechPack(
      lock,
      backend: backend,
      cache: Directory(
        options['cache'] ??
            p.join(
              Directory.current.path,
              '.dart_tool',
              'validation',
              'model-cache',
            ),
      ),
      output: output,
      suppliedPaths: {
        for (final role in speechLockedArtifacts[pack]!) role: ?options[role],
      },
      fixtureFile: fixture == null
          ? null
          : File(p.join(assets.path, fixture['filename'] as String)),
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
    // Do not expose URLs or caller paths through raw native error strings.
    stderr.writeln('Speech validation failed: ${error.runtimeType}');
    if (ownsOutput && output != null && output.existsSync()) {
      await File(p.join(output.path, 'failure.json')).writeAsString(
        jsonEncode({'qualified': false, 'error_type': '${error.runtimeType}'}),
      );
    }
    exitCode = 1;
  }
}
