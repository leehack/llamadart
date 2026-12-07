@TestOn('vm && (mac-os || linux)')
@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../../support/dart_script_snapshot.dart';

void main() {
  late Directory directory;
  late String library, script;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('v1_exit_creation_');
    library = '${directory.path}/fixture.${Platform.isMacOS ? 'dylib' : 'so'}';
    final built = await Process.run('cc', [
      '-shared',
      '-fPIC',
      '-pthread',
      'test/fixtures/litert_lm/c_api_v1_engine_slot.c',
      '-o',
      library,
    ]);
    expect(built.exitCode, 0, reason: '${built.stderr}');
    script = await compileDartScript(
      'test/fixtures/litert_lm_v1_exit_creation.dart',
    );
  });
  tearDownAll(() => directory.delete(recursive: true));

  Future<({int exitCode, String stderr})> run(String mode) async {
    final scratch = await directory.createTemp(mode);
    final process = await Process.start(
      Platform.resolvedExecutable,
      [script, library, mode, scratch.path],
      environment: {
        'LLAMADART_FIXTURE_ENGINE_EXIT': '1',
        'LLAMADART_FIXTURE_LIBRARY': library,
        'LLAMADART_FIXTURE_SCRATCH': scratch.path,
      },
    );
    final stdoutDone = process.stdout.drain<void>();
    final stderrText = process.stderr.transform(utf8.decoder).join();
    try {
      final exitCode = await process.exitCode.timeout(
        const Duration(seconds: 10),
      );
      await stdoutDone;
      return (exitCode: exitCode, stderr: await stderrText);
    } finally {
      process.kill(ProcessSignal.sigkill);
      await scratch.delete(recursive: true);
    }
  }

  for (final mode in [
    'runtime-detached',
    'backend-dispose',
    'settled-control',
  ]) {
    test('$mode leaves no engine alive at exit', () async {
      final result = await run(mode);
      expect(result.exitCode, 0, reason: result.stderr);
      expect(
        result.stderr,
        contains('ENGINE_EXIT live=0 created=1 deleted=1'),
        reason: result.stderr,
      );
    });
  }
}
