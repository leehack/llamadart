@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

import '../../../tool/ci/check_format.dart';
import 'support/bounded_process.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('check_format_');
    addTearDown(() => root.deleteSync(recursive: true));
  });

  test('selects root and package targets except hidden paths and Studio', () {
    for (final path in [
      'lib',
      'test',
      'tool',
      'example',
      'website',
      '.dart_tool',
      'packages/llamadart_studio',
      'packages/llamadart_studio_core',
      'packages/llamadart_model_store',
      'packages/future_package',
      'packages/.hidden',
    ]) {
      Directory('${root.path}/$path').createSync(recursive: true);
    }
    for (final path in [
      'main.dart',
      'README.md',
      'packages/utility.dart',
      'packages/README.md',
    ]) {
      File('${root.path}/$path').createSync();
    }
    expect(formatTargets(root), [
      'example',
      'lib',
      'main.dart',
      for (final path in [
        'future_package',
        'llamadart_model_store',
        'utility.dart',
      ])
        'packages${Platform.pathSeparator}$path',
      'test',
      'tool',
      'website',
    ]);
  });

  test('CLI forwards formatter output and exit code without writing', () async {
    final script = File('tool/ci/check_format.dart').copySync(
      (File(
        '${root.path}/tool/ci/check_format.dart',
      )..createSync(recursive: true)).path,
    );
    final unformatted = File('${root.path}/entry.dart')
      ..writeAsStringSync('void main( ){ }\n');
    final result = await runBoundedProcess(
      Platform.resolvedExecutable,
      [script.path, '--ignored'],
      timeout: const Duration(seconds: 30),
      workingDirectory: root.parent.path,
    );
    expect(result.exitCode, 1, reason: '${result.stdout}\n${result.stderr}');
    expect(result.stderr, isEmpty);
    expect(result.stdout, contains('Changed entry.dart'));
    expect(unformatted.readAsStringSync(), 'void main( ){ }\n');
  });

  test('Analyze & Lint invokes the Dart root format check', () {
    final workflow = File('.github/workflows/ci.yml').readAsStringSync();
    expect(workflow, contains('run: dart tool/ci/check_format.dart'));
  });
}
