@TestOn('vm')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../tool/testing/validation/process.dart';
import '../../../tool/testing/validation/speech.dart';

void main() {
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
