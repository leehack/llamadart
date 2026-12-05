@TestOn('vm')
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/bounded_process.dart';

void main() {
  late Directory root;
  late File log;
  late Directory bin;
  late String python;

  setUp(() {
    root = Directory.systemTemp.createTempSync('static-server-callers-');
    log = File(p.join(root.path, 'calls.log'))..createSync();
    bin = Directory(p.join(root.path, 'bin'))..createSync();
    _writeExecutable(
      p.join(bin.path, 'dart'),
      '#!/usr/bin/env bash\necho "dart \$*" >> "${log.path}"\n',
    );
    _writeExecutable(p.join(bin.path, 'flutter'), '#!/usr/bin/env bash\n');
    // The port probe waits for the server like the real one, so the
    // backgrounded server stub is logged before the script tears it down.
    python = p.join(bin.path, 'fake-python');
    _writeExecutable(
      python,
      '#!/usr/bin/env bash\n'
      'if [[ "\${1:-}" == - ]]; then\n'
      '  for _ in \$(seq 1 50); do\n'
      '    grep -q "^dart " "${log.path}" && exit 0\n'
      '    sleep 0.1\n'
      '  done\n'
      '  exit 1\n'
      'fi\n'
      '[[ "\${1:-}" == -c ]] && exit 0\n'
      'echo "python \$*" >> "${log.path}"\n',
    );
  });

  tearDown(() => root.deleteSync(recursive: true));

  Future<List<String>> run(
    String script,
    Map<String, String> environment,
  ) async {
    final copy = p.join(root.path, script);
    Directory(p.dirname(copy)).createSync(recursive: true);
    File(script).copySync(copy);
    final result = await runBoundedProcess(
      'bash',
      [copy],
      timeout: const Duration(seconds: 20),
      environment: {
        'PATH': '${bin.path}:${Platform.environment['PATH']}',
        ...environment,
      },
    );
    expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    return log.readAsLinesSync();
  }

  test(
    'the multimodal regression gate serves the web build with the Dart server',
    () async {
      final web = Directory(
        p.join(root.path, 'example', 'chat_app', 'build', 'web'),
      )..createSync(recursive: true);
      File(p.join(web.path, 'index.html')).writeAsStringSync('');

      final calls =
          await run('tool/testing/run_webgpu_multimodal_regression_gate.sh', {
            'LLAMADART_SKIP_WEB_BUILD': '1',
            'PLAYWRIGHT_PYTHON': python,
            'PLAYWRIGHT_GATE_PORT': '7411',
          });

      expect(
        calls.first,
        'dart ${p.join(root.path, 'tool', 'testing', 'serve_static_with_headers.dart')} '
        '--port 7411 --directory ${web.path}',
      );
      expect(calls.skip(1), [
        startsWith('python ${p.join(root.path, 'tool', 'testing')}'),
        startsWith('python ${p.join(root.path, 'tool', 'testing')}'),
      ]);
      expect(calls.skip(1), everyElement(contains(' http://127.0.0.1:7411 ')));
    },
    skip: Platform.isWindows ? 'requires a POSIX Bash runtime' : false,
  );

  test(
    'the fair Web benchmark serves the repository with the Dart server',
    () async {
      _writeExecutable(
        p.join(root.path, 'scripts', 'fetch_webgpu_bridge_assets.sh'),
        '#!/usr/bin/env bash\n',
      );
      Directory(
        p.join(root.path, 'example', 'chat_app'),
      ).createSync(recursive: true);

      final calls = await run('tool/web_fair_litert_vs_llamadart.sh', {
        'PYTHON_BIN': python,
        'PORT': '7412',
        'TARGETS': 'litert_lm',
      });

      expect(
        calls.first,
        'dart ${p.join(root.path, 'tool', 'testing', 'serve_static_with_headers.dart')} '
        '--directory ${root.path} --port 7412',
      );
      expect(calls.skip(1), [
        startsWith(
          'python ${p.join(root.path, 'tool', 'testing', 'playwright_chat_app_benchmark.py')} '
          'http://127.0.0.1:7412/example/chat_app/build/web/ ',
        ),
      ]);
    },
    skip: Platform.isWindows ? 'requires a POSIX Bash runtime' : false,
  );
}

void _writeExecutable(String path, String contents) {
  Directory(p.dirname(path)).createSync(recursive: true);
  File(path).writeAsStringSync(contents);
  final chmod = Process.runSync('chmod', ['+x', path]);
  expect(chmod.exitCode, 0, reason: '${chmod.stderr}');
}
