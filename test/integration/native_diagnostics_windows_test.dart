@TestOn('vm && windows')
@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';

void main() {
  test('doctor --check opens the Windows test runner assets', () async {
    final config = Isolate.packageConfigSync!;
    final helper = Isolate.resolvePackageUriSync(
      Uri.parse(
        'package:llamadart/src/platform/io/native_diagnostics_child.dart',
      ),
    )!;
    final doctor = helper.resolve('../../../../bin/doctor.dart');
    Future<ProcessResult> run(List<String> arguments) =>
        Process.run(Platform.resolvedExecutable, [
          '--disable-dart-dev',
          '--packages=${config.toFilePath()}',
          doctor.toFilePath(),
          '--check',
          ...arguments,
        ]);

    // Reuse the host test runner's manifest. dart run could rebuild libraries
    // that other tests have loaded into the Windows VM.
    final result = await run(['--json']);
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    final report = jsonDecode(result.stdout as String) as Map;
    final checks = {
      for (final check in report['native_checks'] as List)
        (check as Map)['runtime']: check,
    };
    expect(checks['llama_cpp']!['code'], 'SURFACE_OBSERVED');
    if (Abi.current() == Abi.windowsX64) {
      expect(
        checks['llama_cpp']!['emitted_assets']['core'],
        contains('vcomp140'),
      );
      expect(checks['litert_lm']!['code'], 'SURFACE_OBSERVED');
    } else {
      expect(checks['litert_lm']!['code'], 'ASSET_NOT_DECLARED');
    }
    expect(checks['stable_diffusion']!['code'], 'ASSET_NOT_DECLARED');

    final text = await run([]);
    expect(text.exitCode, 0, reason: '${text.stdout}${text.stderr}');
    expect(text.stdout, matches(RegExp(r'llama\.cpp\s+OK')));
    if (Abi.current() == Abi.windowsX64) {
      expect(text.stdout, matches(RegExp(r'LiteRT-LM\s+OK')));
    }
  });
}
