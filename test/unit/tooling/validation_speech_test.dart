@TestOn('vm')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/speech_catalog.dart';
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/speech_runner.dart';
import '../../../tool/testing/validation/process.dart';
import '../../../tool/testing/validation/speech.dart';

void main() {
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

    final packs = [
      ...ggufSpeechTranscriptionAdapters.keys,
      'tts',
      'litert-asr',
    ];
    expect(usage!.group(1)!.split('|'), unorderedEquals(packs));
    expect(
      usage.group(2)!.split('|'),
      unorderedEquals({
        for (final pack in packs) ...speechCapabilityBackends[pack]!,
      }),
    );
  });

  for (final (os, pack, entryPoint, expectedEnvironment) in [
    (
      'macos',
      'litert-asr',
      'bin/dedicated_speech.dart',
      {'MallocLargeCache': '0'},
    ),
    ('linux', 'stt', 'bin/speech.dart', null),
    ('windows', 'tts', 'bin/speech.dart', null),
  ]) {
    test('launches $pack with the $os footprint environment', () async {
      const result = CommandResult(3, 'output', 'error');
      final packageDirectory = p.join('packages', 'llamadart_validation');
      expect(
        await runSpeechPack(
          packageDirectory,
          {'pack': pack, 'out': 'results', 'model': 'weights'},
          execute: (binary, args, {directory, timeout, environment}) async {
            expect(binary, Platform.resolvedExecutable);
            expect(args, [
              'run',
              entryPoint,
              '--pack',
              pack,
              '--backend',
              'cpu',
              '--out',
              p.absolute('results'),
              '--model',
              p.absolute('weights'),
            ]);
            expect(directory, packageDirectory);
            expect(timeout, const Duration(minutes: 15));
            expect(environment, expectedEnvironment);
            return result;
          },
          operatingSystem: os,
        ),
        same(result),
      );
    });
  }
}
