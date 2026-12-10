@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../../tool/ci/check_genkit_package_score.dart';
import 'support/bounded_process.dart';

const _source = 'tool/ci/check_genkit_package_score.dart';
const _repository = 'leehack/llamadart';
const _cloneUrl = 'https://github.com/$_repository';
const _pubspecPath = 'packages/genkit_llamadart/pubspec.yaml';
const _publicSource = 'Pana source: public repository default branch';
const _legacy = 'repository: https://github.com/leehack/genkit-llamadart\n';
const _monorepo =
    'repository: $_cloneUrl/tree/main/packages/genkit_llamadart\n';
const _baseManifest = 'name: genkit_llamadart\nversion: 3.4.0\n$_legacy';
const _candidate = 'name: genkit_llamadart\nversion: 3.4.1\n';

class _Candidate {
  _Candidate() {
    final scratch = Directory.systemTemp.createTempSync('genkit-score-');
    addTearDown(() => scratch.deleteSync(recursive: true));
    final folder = scratch.resolveSymbolicLinksSync();
    root = Directory(p.join(folder, 'checkout'))..createSync();
    package = Directory(p.join(folder, 'staged package'))..createSync();
    metadata = File(
      p.join(root.path, 'packages', 'genkit_llamadart', 'pubspec.yaml'),
    );
    git(['init', '--quiet', '-b', 'main']);
    for (final (key, value) in [
      ('user.email', 'test@example.invalid'),
      ('user.name', 'Fixture'),
      ('commit.gpgsign', 'false'),
      ('core.autocrlf', 'false'),
    ]) {
      git(['config', key, value]);
    }
    metadata.parent.createSync(recursive: true);
    metadata.writeAsStringSync(_baseManifest);
    git(['add', '.']);
    git(['commit', '--quiet', '-m', 'base']);
    base = git(['rev-parse', 'HEAD']);
    git(['checkout', '--quiet', '-b', 'candidate']);
    metadata.writeAsStringSync('$_candidate$_monorepo');
    git(['add', '.']);
    git(['commit', '--quiet', '-m', 'candidate']);
    head = git(['rev-parse', 'HEAD']);
    git(['checkout', '--quiet', 'main']);
    git(['merge', '--quiet', '--no-ff', '-m', 'tested merge', 'candidate']);
    merge = git(['rev-parse', 'HEAD']);
    git(['update-ref', 'refs/remotes/origin/main', 'main']);
    metadata.copySync(stagedManifest.path);
    event = File(p.join(folder, 'event.json'));
    environment = {
      for (final entry in Platform.environment.entries)
        if (!entry.key.startsWith('GIT_CONFIG_')) entry.key: entry.value,
      'GITHUB_EVENT_NAME': 'pull_request',
      'GITHUB_REPOSITORY': _repository,
      'GITHUB_SHA': merge,
      'GITHUB_EVENT_PATH': event.path,
      'GIT_ALLOW_PROTOCOL': 'file',
    };
  }

  late Directory root;
  late final Directory package;
  late final File metadata;
  late final File event;
  late final String base;
  late final String head;
  late String merge;
  late final Map<String, String> environment;
  var headRepository = _repository;
  var baseRepository = _repository;
  var eventRepository = _repository;
  Object? eventBaseSha;
  Object? eventHeadSha;
  final sources = <String>[];
  final panaEnvironments = <Map<String, String>>[];

  File get stagedManifest => File(p.join(package.path, 'pubspec.yaml'));

  String git(List<String> arguments, {Map<String, String>? environment}) {
    final result = Process.runSync(
      'git',
      ['-C', root.path, ...arguments],
      environment: environment,
      includeParentEnvironment: environment == null,
    );
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    return (result.stdout as String).trim();
  }

  void writeEvent() {
    event.writeAsStringSync(
      jsonEncode({
        'repository': {'full_name': eventRepository},
        'pull_request': {
          'head': {
            'sha': eventHeadSha ?? head,
            'repo': {'full_name': headRepository},
          },
          'base': {
            'sha': eventBaseSha ?? base,
            'ref': 'main',
            'repo': {'full_name': baseRepository},
          },
        },
      }),
    );
  }

  Future<int> score({
    void Function(Map<String, String>)? verifyChild,
    int panaExit = 0,
  }) {
    writeEvent();
    return scoreGenkitPackage(
      package.path,
      root.path,
      environment: environment,
      writeSource: (source) async => sources.add(source),
      runPana:
          (arguments, {required workingDirectory, required environment}) async {
            expect(arguments, [
              'pub',
              'global',
              'run',
              'pana',
              '.',
              '--exit-code-threshold',
              '0',
            ]);
            expect(
              Directory(workingDirectory).resolveSymbolicLinksSync(),
              package.resolveSymbolicLinksSync(),
            );
            panaEnvironments.add(Map.of(environment));
            verifyChild?.call(environment);
            return panaExit;
          },
    );
  }

  Future<void> rejects(String message) async {
    await expectLater(
      score(),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          message,
        ),
      ),
    );
    expect(panaEnvironments, isEmpty);
    expect(sources, isEmpty);
  }

  void replaceMerge(String tree, List<String> parents) {
    merge = git([
      'commit-tree',
      tree,
      for (final parent in parents) ...['-p', parent],
      '-m',
      'fixture merge',
    ]);
    git(['update-ref', 'HEAD', merge]);
    environment['GITHUB_SHA'] = merge;
  }

  String advanceBase() {
    git(['checkout', '--quiet', '-B', 'moved', base]);
    File('${root.path}/other.txt').writeAsStringSync('main moved\n');
    git(['add', '.']);
    git(['commit', '--quiet', '-m', 'main moved']);
    final moved = git(['rev-parse', 'HEAD']);
    git(['update-ref', 'refs/remotes/origin/main', moved]);
    return moved;
  }
}

void main() {
  group('candidate source', () {
    late _Candidate fixture;
    setUp(() => fixture = _Candidate());

    test(
      'uses the exact merge and leaves archive and Git config unchanged',
      () async {
        final bytes = fixture.stagedManifest.readAsBytesSync();
        final config = File('${fixture.root.path}/.git/config');
        final previousConfig = config.readAsBytesSync();
        final originalEnvironment = Map.of(fixture.environment);
        late Directory mirror;
        expect(
          await fixture.score(
            verifyChild: (child) {
              expect(child['GIT_CONFIG_COUNT'], '1');
              expect(child['GIT_CONFIG_VALUE_0'], _cloneUrl);
              final key = child['GIT_CONFIG_KEY_0']!;
              expect(key, startsWith('url.file:'));
              expect(key, endsWith('/source.git.insteadOf'));
              mirror = Directory.fromUri(
                Uri.parse(key.substring(4, key.length - '.insteadOf'.length)),
              );
              expect(mirror.existsSync(), isTrue);

              final clone = '${fixture.root.parent.path}/pana-source';
              fixture.git([
                'clone',
                '--quiet',
                '--config',
                'core.autocrlf=false',
                _cloneUrl,
                clone,
              ], environment: child);
              expect(
                fixture.git(['-C', clone, 'rev-parse', 'HEAD']),
                fixture.merge,
              );
              expect(File('$clone/$_pubspecPath').readAsBytesSync(), bytes);
              expect(
                fixture.git(['show', '${fixture.base}:$_pubspecPath']),
                contains('version: 3.4.0'),
              );
            },
          ),
          0,
        );
        expect(fixture.sources, [
          'Pana source: tested PR merge ${fixture.merge} (isolated Git mirror; public URL checks unchanged)',
        ]);
        expect(mirror.existsSync(), isFalse);
        expect(fixture.stagedManifest.readAsBytesSync(), bytes);
        expect(config.readAsBytesSync(), previousConfig);
        expect(fixture.environment, originalEnvironment);
      },
    );

    test(
      'main and manual runs use public source and hold the score threshold',
      () async {
        for (final event in ['push', 'workflow_dispatch']) {
          fixture.environment['GITHUB_EVENT_NAME'] = event;
          expect(await fixture.score(panaExit: 127), 127);
          expect(fixture.sources.last, _publicSource);
          expect(fixture.panaEnvironments.last, fixture.environment);
        }
      },
    );

    test('fork PR uses public source without a candidate checkout', () async {
      fixture.headRepository = 'someone/fork';
      fixture.environment.remove('GITHUB_SHA');
      expect(await fixture.score(), 0);
      expect(fixture.sources, [_publicSource]);
      expect(fixture.panaEnvironments.single, fixture.environment);
    });

    test('legacy manifest keeps the public source', () async {
      fixture.metadata.writeAsStringSync('$_candidate$_legacy');
      fixture.git(['add', '.']);
      fixture.replaceMerge(fixture.git(['write-tree']), [
        fixture.base,
        fixture.head,
      ]);
      fixture.metadata.copySync(fixture.stagedManifest.path);
      expect(await fixture.score(), 0);
      expect(fixture.sources, [
        'Pana source: public repository (archive does not name monorepo)',
      ]);
      expect(fixture.panaEnvironments.single, fixture.environment);
    });

    test('executable manifest Git blob stops before Pana', () async {
      fixture.git(['update-index', '--chmod=+x', _pubspecPath]);
      fixture.replaceMerge(fixture.git(['write-tree']), [
        fixture.base,
        fixture.head,
      ]);
      await fixture.rejects(
        'Candidate package manifest must be a regular Git blob',
      );
    });

    test('rejects stale checkout or event revisions', () async {
      final different = '1' * 40;
      fixture.environment['GITHUB_SHA'] = different;
      await fixture.rejects('Checkout differs from GitHub tested merge');
      fixture.environment['GITHUB_SHA'] = fixture.merge;
      fixture.eventBaseSha = different;
      await fixture.rejects(
        'Tested merge does not match GitHub PR base and head',
      );
      fixture.eventBaseSha = fixture.base;
      fixture.eventHeadSha = different;
      await fixture.rejects(
        'Tested merge does not match GitHub PR base and head',
      );
    });

    test(
      'accepts a stale recorded base that is an ancestor of the first parent',
      () async {
        final moved = fixture.advanceBase();
        fixture.replaceMerge(fixture.git(['rev-parse', 'main^{tree}']), [
          moved,
          fixture.head,
        ]);
        expect(await fixture.score(), 0);
        expect(fixture.panaEnvironments, hasLength(1));
      },
    );

    test('rejects a merge with the wrong head', () async {
      final moved = fixture.advanceBase();
      fixture.replaceMerge(fixture.git(['rev-parse', 'main^{tree}']), [
        moved,
        fixture.base,
      ]);
      await fixture.rejects(
        'Tested merge does not match GitHub PR base and head',
      );
    });

    test('rejects a first parent outside the recorded base ancestry', () async {
      final tree = fixture.git(['rev-parse', 'main^{tree}']);
      final orphan = fixture.git(['commit-tree', tree, '-m', 'unrelated']);
      fixture.git(['update-ref', 'refs/remotes/origin/main', orphan]);
      fixture.replaceMerge(tree, [orphan, fixture.head]);
      await fixture.rejects(
        'Tested merge does not match GitHub PR base and head',
      );
    });

    test('rejects a first parent outside the base branch tip', () async {
      final moved = fixture.advanceBase();
      fixture.git(['update-ref', 'refs/remotes/origin/main', fixture.base]);
      fixture.replaceMerge(fixture.git(['rev-parse', 'main^{tree}']), [
        moved,
        fixture.head,
      ]);
      await fixture.rejects(
        'Tested merge does not match GitHub PR base and head',
      );
    });

    test('invalid SHA or repository stops before Pana', () async {
      for (final invalid in ['0' * 40, 'not-a-sha', null, '${'1' * 40}\n']) {
        if (invalid == null) {
          fixture.environment.remove('GITHUB_SHA');
        } else {
          fixture.environment['GITHUB_SHA'] = invalid;
        }
        await fixture.rejects(
          'Candidate scoring requires exact GitHub revisions',
        );
      }
      fixture.environment['GITHUB_SHA'] = fixture.merge;
      fixture.eventHeadSha = 123;
      await fixture.rejects(
        'Candidate scoring requires exact GitHub revisions',
      );
      fixture.eventHeadSha = fixture.head;
      fixture.environment['GITHUB_REPOSITORY'] = 'someone/other';
      await fixture.rejects('Candidate scoring requires this repository');
      fixture.environment['GITHUB_REPOSITORY'] = _repository;
      fixture.eventRepository = 'someone/other';
      await fixture.rejects('Candidate scoring requires this repository');
      fixture.eventRepository = _repository;
      fixture.baseRepository = 'someone/other';
      await fixture.rejects('Candidate scoring requires this repository');
    });

    test('shallow checkout stops before Pana', () async {
      final shallow = '${fixture.root.parent.path}/shallow';
      fixture.git([
        'clone',
        '--quiet',
        '--config',
        'core.autocrlf=false',
        '--depth',
        '1',
        fixture.root.uri.toString(),
        shallow,
      ]);
      fixture.root = Directory(shallow);
      await fixture.rejects(
        'Candidate source needs complete checkout; use fetch-depth: 0',
      );
    });

    test('modified archive stops before Pana', () async {
      fixture.stagedManifest.writeAsStringSync('name: another_package\n');
      await fixture.rejects('Staged manifest differs from tested candidate');
    });

    test(
      'symlinked manifest stops before Pana even with matching bytes',
      () async {
        fixture.stagedManifest.deleteSync();
        Link(fixture.stagedManifest.path).createSync(fixture.metadata.path);
        await fixture.rejects('Staged manifest differs from tested candidate');
      },
      skip: Platform.isWindows ? 'Windows symlinks require elevation.' : false,
    );

    test(
      'score failure propagates and preserves existing Git config',
      () async {
        fixture.environment.addAll({
          'GIT_CONFIG_COUNT': '1',
          'GIT_CONFIG_KEY_0': 'fetch.fsckObjects',
          'GIT_CONFIG_VALUE_0': 'true',
        });
        expect(await fixture.score(panaExit: 127), 127);
        final child = fixture.panaEnvironments.single;
        expect(child['GIT_CONFIG_COUNT'], '2');
        expect(child['GIT_CONFIG_KEY_0'], 'fetch.fsckObjects');
        expect(child['GIT_CONFIG_VALUE_0'], 'true');
        expect(child['GIT_CONFIG_VALUE_1'], _cloneUrl);
        expect(fixture.environment['GIT_CONFIG_COUNT'], '1');
      },
    );

    test('negative Git config count stops before scoring', () async {
      fixture.environment['GIT_CONFIG_COUNT'] = '-1';
      await fixture.rejects('Invalid Git configuration count');
    });

    test('CLI falls back to TEMP when TMPDIR is unusable', () async {
      fixture.writeEvent();
      final script = File('${fixture.root.path}/$_source');
      script.parent.createSync(recursive: true);
      File(_source).copySync(script.path);
      final bin = Directory('${fixture.root.parent.path}/bin')..createSync();
      final dart = File('${bin.path}/dart')
        ..writeAsStringSync(r'''#!/bin/sh
printf '%s\n' "$GIT_CONFIG_KEY_0"
''');
      expect(Process.runSync('chmod', ['0755', dart.path]).exitCode, 0);
      final fallback = Directory('${fixture.root.parent.path}/temp fallback')
        ..createSync();
      for (final tmpdir in ['', '${fixture.root.path}/absent']) {
        final result = await runBoundedProcess(
          Platform.resolvedExecutable,
          [script.path, fixture.package.path],
          environment: {
            ...fixture.environment,
            'PATH': '${bin.path}:${fixture.environment['PATH']}',
            'TMPDIR': tmpdir,
            'TEMP': fallback.path,
          },
          timeout: const Duration(seconds: 10),
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect(
          result.stdout,
          contains('url.${fallback.uri}genkit-pana-source-'),
        );
        expect(fallback.listSync(), isEmpty);
      }
    }, skip: Platform.isWindows ? 'Uses a POSIX Dart executable shim.' : false);
  });

  test('CLI help and malformed arguments preserve exit status', () async {
    for (final (args, status) in <(List<String>, int)>[
      (['--h'], 0),
      (['-hx'], 0),
      (['--invalid', '--help'], 0),
      ([], 2),
      (['one', 'two'], 2),
      (['--help=x'], 2),
      (['-h=x'], 2),
      (['-h-'], 2),
      (['-1e3'], 2),
      (['-1.'], 2),
    ]) {
      final result = await runBoundedProcess(Platform.resolvedExecutable, [
        _source,
        ...args,
      ], timeout: const Duration(seconds: 10));
      expect(result.exitCode, status, reason: '$args\n${result.stderr}');
      expect(
        status == 0 ? result.stdout : result.stderr,
        contains('[-h] package'),
      );
    }
  });

  test('CLI rejects a GitHub event with a UTF-8 BOM', () async {
    final scratch = Directory.systemTemp.createTempSync('genkit-score-event-');
    addTearDown(() => scratch.deleteSync(recursive: true));
    final event = File('${scratch.path}/event.json')
      ..writeAsStringSync('\ufeff{}');
    final result = await runBoundedProcess(
      Platform.resolvedExecutable,
      [_source, scratch.path],
      environment: {
        'GITHUB_EVENT_NAME': 'pull_request',
        'GITHUB_EVENT_PATH': event.path,
        'GITHUB_REPOSITORY': _repository,
      },
      timeout: const Duration(seconds: 10),
    );
    expect(result.exitCode, 1);
    expect(result.stdout, isEmpty);
    expect(
      result.stderr,
      contains('GitHub event must not start with a UTF-8 BOM'),
    );
  });

  test('CLI exits 1 when the Pana executable is missing', () async {
    final scratch = Directory.systemTemp.createTempSync(
      'genkit-score-no-dart-',
    );
    addTearDown(() => scratch.deleteSync(recursive: true));
    final result = await runBoundedProcess(
      Platform.resolvedExecutable,
      [_source, scratch.path],
      environment: {'GITHUB_EVENT_NAME': 'push', 'PATH': scratch.path},
      timeout: const Duration(seconds: 10),
    );
    expect(result.exitCode, 1, reason: '${result.stderr}');
    expect(result.stdout, '$_publicSource\n');
    expect(
      result.stderr,
      contains('Genkit package score verification failed:'),
    );
  }, skip: Platform.isWindows ? 'Uses POSIX executable lookup.' : false);

  test(
    'CLI forwards the package and passes through Pana exit and streams',
    () async {
      final scratch = Directory.systemTemp.createTempSync('genkit-score-cli-');
      addTearDown(() => scratch.deleteSync(recursive: true));
      final path = scratch.resolveSymbolicLinksSync();
      final dart = File('$path/dart')
        ..writeAsStringSync(r'''#!/bin/sh
printf '%s\n' "$PWD" "$@"
echo fixture-diagnostic >&2
exit 37
''');
      expect(Process.runSync('chmod', ['0755', dart.path]).exitCode, 0);
      for (final (args, directory) in [
        ([''], path),
        (['--', '-h'], '$path/-h'),
        (['-1'], '$path/-1'),
        (['-x y'], '$path/-x y'),
        (['dir with spaces'], '$path/dir with spaces'),
        (['missing/../dir with spaces'], '$path/dir with spaces'),
      ]) {
        Directory(directory).createSync(recursive: true);
        final result = await runBoundedProcess(
          Platform.resolvedExecutable,
          [File(_source).absolute.path, ...args],
          workingDirectory: path,
          environment: {
            'GITHUB_EVENT_NAME': 'push',
            'PATH': '$path:${Platform.environment['PATH'] ?? ''}',
          },
          timeout: const Duration(seconds: 10),
        );
        expect(result.exitCode, 37, reason: '$args\n${result.stderr}');
        expect(
          result.stdout,
          '$_publicSource\n$directory\npub\nglobal\nrun\npana\n.\n--exit-code-threshold\n0\n',
        );
        expect(result.stderr, 'fixture-diagnostic\n');
      }
    },
    skip: Platform.isWindows ? 'Uses a POSIX Dart executable shim.' : false,
  );

  test('Genkit CI invokes the Dart gate from the checkout root', () {
    final ci = loadYaml(File('.github/workflows/ci.yml').readAsStringSync());
    final job = ci['jobs']['genkit'];
    final steps = job['steps'] as YamlList;
    expect(steps.first['with'], {
      'fetch-depth': 0,
      'persist-credentials': false,
    });
    final index = steps.indexWhere(
      (step) => step['name'] == 'Verify standalone adapter archive and score',
    );
    expect(index, greaterThan(0));
    final step = steps[index];
    expect(
      step['working-directory'] ??
          job['defaults']?['run']?['working-directory'] ??
          ci['defaults']?['run']?['working-directory'],
      isNull,
    );
    expect(
      step['if'],
      r"${{ !cancelled() && matrix.part == 'lower bounds and published' }}",
    );
    expect(step['continue-on-error'], isNull);
    expect(
      steps
          .take(index)
          .any(
            (step) => '${step['uses']}'.startsWith('subosito/flutter-action@'),
          ),
      isTrue,
    );
    expect((step['run'] as String).trimRight().split('\n'), [
      r'dart tool/release/stage_companion_package.dart --refuse-symlinks packages/genkit_llamadart "$RUNNER_TEMP/genkit-package"',
      r'(cd "$RUNNER_TEMP/genkit-package" && dart pub get && dart pub publish --dry-run)',
      'dart pub global activate pana',
      r'dart tool/ci/check_genkit_package_score.dart "$RUNNER_TEMP/genkit-package"',
    ]);
    final publisher = File(
      '.github/workflows/publish_genkit_pubdev.yml',
    ).readAsStringSync();
    expect(
      publisher,
      contains('dart pub global run pana . --exit-code-threshold 0'),
    );
    expect(publisher, isNot(contains(_source)));
  });
}
