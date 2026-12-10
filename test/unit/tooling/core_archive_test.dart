@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../tool/release/check_core_archive.dart';
import 'support/bounded_process.dart';

const _marker = 'FINE: Creating .tar.gz stream containing:\n';
const _required = [
  'pubspec.yaml',
  'lib/llamadart.dart',
  'hook/build.dart',
  'example/basic_app/pubspec.yaml',
  'example/basic_app/bin/llamadart_litert_embedding_example.dart',
];
const _privateFile = 'packages/llamadart_validation/pubspec.yaml';

void main() {
  late Directory root;
  String source(String path) => p.join(root.path, path);
  String inventory(Iterable<String> files) =>
      'noise\n$_marker${files.map((file) => '    | $file\n').join()}'
      'MSG : Validating package...\n';

  void create(String path) {
    final file = File(source(path));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(path);
  }

  Future<ProcessResult> runCli(List<String> arguments) => runBoundedProcess(
    Platform.resolvedExecutable,
    [p.absolute('tool/release/check_core_archive.dart'), ...arguments],
    timeout: const Duration(seconds: 15),
    workingDirectory: root.path,
  );

  String fakeDart(String shell) {
    final file = File(source('fake-dart'))
      ..writeAsStringSync('#!/bin/sh\n$shell');
    final chmod = Process.runSync('chmod', ['u+x', file.path]);
    expect(chmod.exitCode, 0, reason: '${chmod.stderr}');
    return file.path;
  }

  setUp(() {
    final temp = Directory.systemTemp.createTempSync('core-archive-test-');
    root = Directory(temp.resolveSymbolicLinksSync());
    addTearDown(() => temp.deleteSync(recursive: true));
  });

  test('fixture log exceptions do not unignore other logs', () async {
    const prefix =
        'packages/llamadart_validation/native/android_litert/fixtures/dart_transport/';
    final manifest =
        jsonDecode(File('${prefix}manifest.json').readAsStringSync())
            as Map<String, Object?>;
    final fixtureLogs = [
      for (final path in manifest.keys)
        if (path.endsWith('/stderr.log')) '$prefix$path',
    ];
    const unrelated = [
      'runtime.log',
      '${prefix}unicode-0085/s24.native.launch/runtime.log',
      '${prefix}unicode-0085/s24.native.other/stderr.log',
      '${prefix}unicode-2030/s24.native.launch/stderr.log',
    ];
    File('.gitignore').copySync(source('.gitignore'));
    create('empty-global-ignore');
    Future<ProcessResult> git(List<String> args) => runBoundedProcess(
      'git',
      args,
      timeout: const Duration(seconds: 10),
      workingDirectory: root.path,
    );
    final init = await git(['init', '-q']);
    expect(init.exitCode, 0, reason: '${init.stderr}');
    create('.git/info/exclude');
    Future<ProcessResult> ignored(List<String> paths) => git([
      '-c',
      'core.excludesFile=${source('empty-global-ignore')}',
      'check-ignore',
      '--no-index',
      '--',
      ...paths,
    ]);
    expect(fixtureLogs, isNotEmpty);
    final kept = await ignored(fixtureLogs);
    expect(kept.exitCode, 1, reason: '${kept.stdout}${kept.stderr}');
    expect(kept.stdout, isEmpty);
    final excluded = await ignored(unrelated);
    expect(excluded.exitCode, 0, reason: '${excluded.stderr}');
    expect(
      const LineSplitter().convert(excluded.stdout as String),
      unorderedEquals(unrelated),
    );
  });

  test('pub inventory preserves nested files and fails on drift', () {
    for (final file in _required) {
      create(file);
    }
    final output = inventory([
      source('.'),
      source(_required[0]),
      source('lib'),
      source(_required[1]),
    ]);
    expect(archiveFiles(output, root), _required.take(2));
    expect(
      archiveFiles('$output    | relative/post-inventory-note\n', root),
      _required.take(2),
    );

    final cases = {
      'pub did not report exactly one archive inventory': [
        output.replaceFirst(_marker, 'changed\n'),
        output + output,
      ],
      'pub reported a non-absolute archive path': [
        inventory([source(_required[0]), 'relative/lib.dart']),
      ],
      'archive source escapes the package root': [
        inventory([source(_required[0]), p.join(root.parent.path, 'outside')]),
      ],
      'archive source is not a file': [
        inventory([source(_required[0]), source('absent.dart')]),
      ],
      'duplicate archive file': [
        inventory([
          source(_required[0]),
          source(_required[1]),
          source(_required[0]),
        ]),
      ],
      'incomplete pub archive inventory': [
        inventory([source(_required[0])]),
      ],
      if (!Platform.isWindows)
        'archive source is outside the root spelling': [
          inventory([source(_required[0]), '/${source(_required[1])}']),
        ],
    };
    for (final MapEntry(key: diagnostic, value: inputs) in cases.entries) {
      for (final input in inputs) {
        expect(
          () => archiveFiles(input, root),
          _archiveFailure(diagnostic),
          reason: input,
        );
      }
    }
  });

  test(
    'checks resolved targets while preserving in-root symlink spelling',
    () {
      for (final file in _required.take(2)) {
        create(file);
      }
      final outside = root.parent.createTempSync('archive-outside-');
      addTearDown(() => outside.deleteSync(recursive: true));
      final insideLink = Link(source('inside'));
      final outsideLink = Link(source('outside'));
      final missingLink = Link(source('missing'));
      insideLink.createSync(source(_required.first));
      outsideLink.createSync(outside.path);
      missingLink.createSync(p.join(outside.path, 'absent.dart'));
      final required = _required.take(2).map(source).toList();
      expect(archiveFiles(inventory([...required, insideLink.path]), root), [
        ..._required.take(2),
        'inside',
      ]);
      for (final path in [outsideLink.path, missingLink.path]) {
        expect(
          () => archiveFiles(inventory([...required, path]), root),
          _archiveFailure('archive source escapes the package root'),
        );
      }
    },
    skip: Platform.isWindows
        ? 'Creating file symlinks can require developer mode.'
        : false,
  );

  test('rejects a case-variant root reported by pub', () {
    final canonical = Directory(source('MixedCase'))..createSync();
    final alias = source('mixedcase');
    File(p.join(canonical.path, 'pubspec.yaml')).writeAsStringSync('');
    expect(
      () => archiveFiles(inventory([p.join(alias, 'pubspec.yaml')]), canonical),
      _archiveFailure('archive source escapes the package root'),
    );
  }, skip: !Platform.isMacOS);

  test('CLI rejects a cyclic inventory symlink with exit 1', () async {
    Link(source('loop')).createSync('loop');
    final dart = fakeDart(
      "printf '%s\\n' 'FINE: Creating .tar.gz stream containing:'\n"
      r'printf "    | %s/loop\n" "$PWD"'
      '\n',
    );
    final result = await runCli(['--root', root.path, '--dart', dart]);
    expect(result.exitCode, 1, reason: '${result.stderr}');
    expect(result.stdout, isEmpty);
    expect(result.stderr, contains('archive source is not a file'));
  }, skip: Platform.isWindows);

  test('checkout-only entries and missing files produce ordered errors', () {
    const excluded = [
      'packages/llamadart_validation/',
      'example/chat_app/',
      'packages/genkit_llamadart/',
      'packages/llamadart_model_store/',
      'packages/llamadart_studio_core/',
      'packages/llamadart_studio/',
    ];
    const audio = [
      'test/fixtures/librispeech_dev_clean/1272-128104-0000.wav',
      'test/e2e/backends/fixtures/clip.FLAC',
    ];
    expect(
      archiveErrors([..._required, 'example/basic_app/assets/demo.wav']),
      isEmpty,
    );
    expect(
      archiveErrors([
        for (final prefix in excluded.reversed) '${prefix}pubspec.yaml',
        ...audio,
        '${excluded.first}other.dart',
      ]),
      [
        for (final prefix in excluded) 'checkout-only files included: $prefix',
        for (final path in audio) 'checkout-only test audio included: $path',
        for (final path in _required)
          'required packaged example/runtime file missing: $path',
      ],
    );
  });

  test(
    'production check rejects private files before resolving consumers',
    () async {
      for (final file in [..._required, _privateFile]) {
        create(file);
      }
      var calls = 0;
      await expectLater(
        checkCoreArchive(
          root,
          run: (_, _, _) async {
            calls++;
            return ProcessResult(
              0,
              0,
              inventory([..._required, _privateFile].map(source)),
              '',
            );
          },
        ),
        _archiveFailure(
          'checkout-only files included: packages/llamadart_validation/',
        ),
      );
      expect(calls, 1);
    },
  );

  test(
    'reports bounded pub diagnostic tails without resolving consumers',
    () async {
      var calls = 0;
      await expectLater(
        checkCoreArchive(
          root,
          run: (_, _, _) async {
            calls++;
            return ProcessResult(
              0,
              65,
              'discarded stdout prefix\n${'🌱' * 20000}\nSDK stdout cause',
              'discarded stderr prefix\n${'y' * 20000}\r\nSDK stderr cause',
            );
          },
        ),
        _archiveFailure(
          'pub dry-run failed (exit 65)\n'
          'stdout (tail):\n${'🌱' * (16384 - '\nSDK stdout cause'.length)}\nSDK stdout cause\n'
          'stderr (tail):\n${'y' * (16384 - '\nSDK stderr cause'.length)}\nSDK stderr cause',
        ),
      );
      expect(calls, 1);
    },
  );

  test('rejects pub killed by a signal before parsing its inventory', () async {
    await expectLater(
      checkCoreArchive(
        root,
        run: (_, _, _) async => ProcessResult(0, -9, '', 'interrupted'),
      ),
      _archiveFailure(
        'pub dry-run failed (exit -9)\n'
        'stdout (tail):\n\nstderr (tail):\ninterrupted',
      ),
    );
  });

  test('a pub timeout kills and reaps the child', () async {
    final pidFile = File(source('child.pid'));
    final dart = fakeDart(
      r'printf "%s" "$$" > child.pid'
      '\nexec sleep 10\n',
    );
    try {
      await expectLater(
        checkCoreArchive(
          root,
          dart: dart,
          commandTimeout: const Duration(seconds: 1),
        ),
        _archiveFailure(
          'dart pub --verbose publish --dry-run timed out after 1 seconds',
        ),
      );
    } finally {
      final pid = pidFile.readAsStringSync();
      final child = Process.runSync('kill', ['-0', pid]);
      if (child.exitCode == 0) {
        Process.killPid(int.parse(pid), ProcessSignal.sigkill);
        fail('Timed-out pub child survived.');
      }
    }
  }, skip: Platform.isWindows);

  for (final failAt in [null, 1, 2, 3, 4]) {
    test(
      'stages only pub files and cleans up (failing command: $failAt)',
      () async {
        for (final file in [..._required, _privateFile]) {
          create(file);
        }
        const expected = [
          ['pub', '--verbose', 'publish', '--dry-run'],
          ['pub', 'get'],
          ['analyze', 'main.dart'],
          ['pub', 'get'],
          ['analyze', 'bin'],
        ];
        var calls = 0;
        Directory? scratch;
        final check = checkCoreArchive(
          root,
          dart: 'fixture-dart',
          run: (dart, args, cwd) async {
            expect(dart, 'fixture-dart');
            final call = calls++;
            expect(args, expected[call]);
            if (call == 0) {
              expect(cwd.path, root.path);
              return ProcessResult(
                0,
                0,
                'noise\r\n',
                inventory(_required.map(source)).replaceAll('\n', '\r\n'),
              );
            }
            scratch ??= cwd.parent;
            final staged = p.join(scratch!.path, 'package');
            expect(
              cwd.path,
              call < 3
                  ? p.join(scratch!.path, 'consumer')
                  : p.join(staged, 'example', 'basic_app'),
            );
            expect(File(p.join(staged, _privateFile)).existsSync(), isFalse);
            for (final file in _required) {
              expect(File(p.join(staged, file)).readAsStringSync(), file);
            }
            final consumer = p.join(scratch!.path, 'consumer');
            expect(
              File(p.join(consumer, 'pubspec.yaml')).readAsStringSync(),
              contains('    path: ../package'),
            );
            expect(
              File(p.join(consumer, 'main.dart')).readAsStringSync(),
              contains("import 'package:llamadart/llamadart.dart';"),
            );
            return ProcessResult(
              0,
              call == failAt ? 42 : 0,
              'consumer stdout\r\n',
              'consumer stderr',
            );
          },
        );
        if (failAt == null) {
          expect(
            await check,
            'Core pub dry-run passed; 5 files staged; fresh consumer and '
            'packaged basic example resolved and analyzed without checkout-only packages.',
          );
          expect(calls, expected.length);
        } else {
          await expectLater(
            check,
            _archiveFailure(
              'extracted-package consumer failed: dart '
              '${expected[failAt].join(' ')}\nconsumer stdout\nconsumer stderr',
            ),
          );
          expect(calls, failAt + 1);
        }
        expect(scratch!.existsSync(), isFalse);
      },
    );
  }

  test('CLI accepts long help and short help with trailing flags', () async {
    for (final flag in ['--help', '-hx']) {
      final help = await runCli([flag]);
      expect(help.exitCode, 0, reason: '${help.stderr}');
      expect(help.stdout, contains('--root ROOT'));
      expect(help.stderr, isEmpty);
    }
  });

  test('CLI rejects a missing option value', () async {
    final malformed = await runCli(['--dart']);
    expect(malformed.exitCode, 2);
    expect(malformed.stdout, isEmpty);
    expect(
      malformed.stderr,
      contains('argument --dart: expected one argument'),
    );
  });

  test('CLI treats a space-containing dash value as a root path', () async {
    final result = await runCli(['--root', '-x y']);
    expect(result.exitCode, 1, reason: '${result.stderr}');
    expect(result.stdout, isEmpty);
    expect(result.stderr, contains('Core pub archive check failed:'));
  });

  test('CLI reports a missing Dart executable with exit 1', () async {
    final result = await runCli([
      '--root',
      root.path,
      '--dart',
      source('missing-dart'),
    ]);
    expect(result.exitCode, 1, reason: '${result.stderr}');
    expect(result.stdout, isEmpty);
    expect(result.stderr, contains('Core pub archive check failed:'));
  });
}

Matcher _archiveFailure(String message) => throwsA(
  isA<FormatException>().having((error) => error.message, 'message', message),
);
