@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../../tool/git/merge_only_proof.dart';

void main() {
  late _Repo seed;
  late Map<String, String> seedContents;
  late _Repo repo;

  setUpAll(() {
    seed = _Repo.seed();
    seedContents = seed.snapshot();
  });

  setUp(() {
    repo = _Repo.copy(seed);
    addTearDown(repo.close);
  });

  tearDownAll(() {
    try {
      expect(seed.snapshot(), seedContents);
    } finally {
      seed.close();
    }
  });

  Future<MergeOnlyProofResult> prove(
    String head,
    String base, {
    String? audit,
    String? directory,
    GitCommandRunner runner = runProofGit,
  }) => MergeOnlyProof(gitRunner: runner).verify(
    auditedHead: audit ?? repo.a,
    auditedBase: repo.b,
    head: head,
    base: base,
    workingDirectory: directory ?? repo.directory.path,
  );

  void rejected(MergeOnlyProofResult result, String predicate) {
    expect(result.accepted, isFalse);
    expect(result.failure?.id, predicate, reason: result.message);
  }

  test('01 clean refresh records exact trees and patch identities', () async {
    final n = repo.merge(repo.a, repo.m);
    final result = await prove(n, repo.m);
    expect(result.accepted, isTrue, reason: result.message);
    final step = result.steps.single;
    expect(step.head, n);
    expect(step.base, repo.m);
    expect(step.mergeTree, repo.tree(n));
    expect(step.prPatchId, await repo.patchId(repo.b, repo.a));
    expect(step.mainPatchId, await repo.patchId(repo.b, repo.m));
    expect(step.overlapPaths, isEmpty);
    expect(step.runtimeIdentityPathsChanged, isEmpty);
  });

  Future<MergeOnlyProofResult> chain(
    int length, {
    GitCommandRunner runner = runProofGit,
  }) async {
    var n = repo.a;
    var m = repo.b;
    for (final main in await repo.linearMain(length)) {
      m = main;
      n = repo.merge(n, m);
    }
    return prove(n, m, runner: runner);
  }

  test('02 repeated refreshes are reported in chronological order', () async {
    final result = await chain(2);
    expect(result.accepted, isTrue, reason: result.message);
    expect(result.steps.map((step) => step.base), hasLength(2));
    expect(repo.parents(result.steps.last.head).first, result.steps.first.head);
  });

  test('03 extra PR-side commit', () async {
    final a2 = repo.commit(repo.a, {'extra': 'PR side\n'});
    rejected(await prove(repo.merge(a2, repo.m), repo.m), 'S1');
  });

  test('04 second parent differs from the supplied base', () async {
    final x = repo.commit(repo.m, {'extra': 'main side\n'});
    rejected(await prove(repo.merge(repo.a, x), repo.m), 'S3');
  });

  String editedMerge() {
    final n = repo.merge(repo.a, repo.m);
    final edit = repo.commit(n, {'extra': 'merge edit\n'});
    return repo.commitTree(repo.tree(edit), [repo.a, repo.m]);
  }

  test('05 merge commit adds a file', () async {
    rejected(await prove(editedMerge(), repo.m), 'S4');
  });

  for (final (name, exitCode) in [
    ('05b wrong merge tree', 0),
    ('07b conflict exit', 1),
  ]) {
    test(name, () async {
      final n = repo.merge(repo.a, repo.m);
      final tree = exitCode == 0 ? repo.tree(repo.a) : repo.tree(n);
      final result = await prove(
        n,
        repo.m,
        runner: (args, {workingDirectory, input}) {
          if (args.contains('merge-tree')) {
            return Future.value(ProcessResult(0, exitCode, '$tree\n', ''));
          }
          return runProofGit(
            args,
            workingDirectory: workingDirectory,
            input: input,
          );
        },
      );
      rejected(result, 'S4');
    });
  }

  for (final manual in [false, true]) {
    test(
      manual ? '07 manual conflict resolution' : '06 merge -X ours',
      () async {
        final a = repo.edit(repo.b, 'f.txt', 'line', 10, 'pr');
        final m = repo.edit(repo.b, 'f.txt', 'line', 10, 'main');
        repo.git(['checkout', '--detach', a]);
        final String n;
        if (manual) {
          expect(repo.run(['merge', '--no-edit', m]).exitCode, 1);
          repo.write('f.txt', _lines('line', line: 10, value: 'pr and main'));
          repo.git(['add', 'f.txt']);
          repo.git(['commit', '--no-edit']);
          n = repo.git(['rev-parse', 'HEAD']);
        } else {
          repo.git(['merge', '-X', 'ours', '--no-edit', m]);
          n = repo.git(['rev-parse', 'HEAD']);
        }
        rejected(await prove(n, m, audit: a), 'S4');
      },
    );
  }

  test('08 rebased PR head', () async {
    repo.git(['checkout', '--detach', repo.a]);
    repo.git(['rebase', repo.m]);
    rejected(await prove(repo.git(['rev-parse', 'HEAD']), repo.m), 'S1');
  });

  test('08b a local graft cannot turn a rebased head into a merge', () async {
    repo.git(['checkout', '--detach', repo.a]);
    repo.git(['rebase', repo.m]);
    final rebased = repo.git(['rev-parse', 'HEAD']);
    File('${repo.directory.path}/.git/info/grafts')
      ..parent.createSync()
      ..writeAsStringSync('$rebased ${repo.a} ${repo.m}\n');
    expect(repo.git(['show', '-s', '--format=%P', rebased]), contains(repo.a));
    rejected(await prove(rebased, repo.m), 'S1');
  });

  group('inherited Git environment', () {
    late Directory scratch;
    late File probe;

    setUp(() {
      scratch = Directory.systemTemp.createTempSync('w2786-probe-');
      addTearDown(() => scratch.deleteSync(recursive: true));
      probe = File('${scratch.path}/probe.dart')
        ..writeAsStringSync("""
import 'dart:io';
import '${File('tool/git/merge_only_proof.dart').absolute.uri}';

Future<void> main(List<String> args) async {
  final result = await runProofGit(args);
  stdout.write(result.stdout);
  exitCode = result.exitCode;
}
""");
    });

    Future<ProcessResult> probeGit(
      Map<String, String> environment,
      List<String> args,
    ) => Process.run(
      Platform.resolvedExecutable,
      [probe.path, ...args],
      workingDirectory: repo.directory.path,
      environment: environment,
    );

    test('GIT_GRAFT_FILE cannot rewrite the parents it proves', () async {
      repo.git(['checkout', '--detach', repo.a]);
      repo.git(['rebase', repo.m]);
      final rebased = repo.git(['rev-parse', 'HEAD']);
      final grafts = File('${scratch.path}/grafts')
        ..writeAsStringSync('$rebased ${repo.a} ${repo.m}\n');
      final result = await probeGit(
        {'GIT_GRAFT_FILE': grafts.path},
        ['show', '-s', '--format=%P', rebased],
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect((result.stdout as String).trim(), repo.m);
    });

    test('GIT_CONFIG_GLOBAL cannot supply configuration', () async {
      final config = File('${scratch.path}/gitconfig')
        ..writeAsStringSync('[probe]\n\tvalue = leaked\n');
      final result = await probeGit(
        {'GIT_CONFIG_GLOBAL': config.path},
        ['config', '--get', 'probe.value'],
      );
      expect(result.stdout, isEmpty);
      expect(result.exitCode, 1, reason: '${result.stderr}');
    });
  });

  test('09 squash as PR head', () async {
    final tree = repo.mergeTree(repo.a, repo.m);
    rejected(await prove(repo.commitTree(tree, [repo.m]), repo.m), 'S1');
  });

  test('10a swapped parents', () async {
    final tree = repo.mergeTree(repo.a, repo.m);
    rejected(
      await prove(repo.commitTree(tree, [repo.m, repo.a]), repo.m),
      'S1',
    );
  });

  test('10b octopus merge', () async {
    final tree = repo.mergeTree(repo.a, repo.m);
    rejected(
      await prove(repo.commitTree(tree, [repo.a, repo.m, repo.b]), repo.m),
      'S1',
    );
  });

  test('11 main rewound', () async {
    final m = repo.commit(repo.root, {'other': 'rewound\n'});
    rejected(await prove(repo.merge(repo.a, m), m), 'S2');
  });

  test('11b audited base is off first-parent chain', () async {
    final x = repo.commit(repo.root, {'other': 'main line\n'});
    final m = repo.merge(x, repo.b);
    rejected(await prove(repo.merge(repo.a, m), m), 'S3');
  });

  test('11c a refresh must advance the base', () async {
    final n = repo.commitTree(repo.tree(repo.a), [repo.a, repo.b]);
    rejected(await prove(n, repo.b), 'S3');
  });

  test('12 history replaced on PR side', () async {
    final a2 = repo.edit(repo.b, 'g.txt', 'g', 5, 'different PR');
    rejected(await prove(repo.merge(a2, repo.m), repo.m), 'S1');
  });

  test('13 criss-cross with two merge bases', () async {
    final c = repo.commit(repo.root, {});
    final a = repo.merge(repo.a, c);
    final m = repo.merge(repo.m, c);
    expect(repo.git(['merge-base', '--all', a, m]).split('\n'), hasLength(2));
    rejected(await prove(repo.merge(a, m), m, audit: a), 'S2');
  });

  test('14 ignores a replacement that hides the edited tree', () async {
    final evil = editedMerge();
    final n = repo.merge(repo.a, repo.m);
    repo.git(['replace', evil, n]);
    rejected(await prove(evil, repo.m), 'S4');
  });

  test(
    '14b rejects shallow history even when the base object exists',
    () async {
      final n = repo.merge(repo.a, repo.m);
      repo.git(['branch', 'tip', n]);
      final shallow = '${repo.directory.path}/shallow';
      repo.git([
        'clone',
        '--depth',
        '3',
        '--branch',
        'tip',
        repo.directory.uri.toString(),
        shallow,
      ]);
      expect(
        FileSystemEntity.typeSync(shallow),
        FileSystemEntityType.directory,
      );
      rejected(await prove(n, repo.m, directory: shallow), 'shallowRepository');
    },
  );

  test('15a distant hunks report overlap', () async {
    final a = repo.edit(repo.b, 'f.txt', 'line', 5, 'pr');
    final m = repo.edit(repo.b, 'f.txt', 'line', 20, 'main');
    final result = await prove(repo.merge(a, m), m, audit: a);
    expect(result.accepted, isTrue, reason: result.message);
    expect(result.steps.single.overlapPaths, ['f.txt']);
  });

  for (final (name, pr, main, predicate) in [
    ('15b neighboring hunks', 'pr', 'main', 'S7-pr'),
    ('15c PR whitespace-only hunk', '  line10', 'main', 'S7-pr'),
    ('15d main whitespace-only hunk', 'pr', '  line12', 'S7-main'),
  ]) {
    test(name, () async {
      final a = repo.edit(repo.b, 'f.txt', 'line', 10, pr);
      final m = repo.edit(repo.b, 'f.txt', 'line', 12, main);
      rejected(await prove(repo.merge(a, m), m, audit: a), predicate);
    });
  }

  test('15e identical additions would drop part of the PR patch', () async {
    final a = repo.commit(repo.a, {'new.txt': 'same\n'});
    final m = repo.commit(repo.b, {'new.txt': 'same\n'});
    rejected(await prove(repo.merge(a, m), m, audit: a), 'S7-pr');
  });

  test('16a one-sided binary change', () async {
    final a = repo.commit(repo.b, {
      'bin.dat': [0, 2],
    });
    final result = await prove(repo.merge(a, repo.m), repo.m, audit: a);
    expect(result.accepted, isTrue, reason: result.message);
  });

  test('16b both sides change a binary file', () async {
    final a = repo.commit(repo.b, {
      'bin.dat': [0, 2],
    });
    final m = repo.commit(repo.b, {
      'bin.dat': [0, 3],
    });
    final n = repo.commitTree(repo.tree(a), [a, m]);
    rejected(await prove(n, m, audit: a), 'S4');
  });

  for (final prRenames in [true, false]) {
    test(
      prRenames
          ? '16c PR rename follows a main edit'
          : '16d main rename follows a PR edit',
      () async {
        final renamed = repo.rename(repo.b, 'ab.txt', 'a b.txt');
        final edited = repo.edit(
          repo.b,
          'ab.txt',
          'ab',
          6,
          '  ab06',
          count: 12,
        );
        final (a, m) = prRenames ? (renamed, edited) : (edited, renamed);
        rejected(await prove(repo.merge(a, m), m, audit: a), 'S6');
      },
    );
  }

  test('16e rename follows a content edit', () async {
    final a = repo.rename(repo.b, 'g.txt', 'h.txt');
    final m = repo.edit(repo.b, 'g.txt', 'g', 6, 'g06 main');
    rejected(await prove(repo.merge(a, m), m, audit: a), 'S6');
  });

  test('17 runtime identity paths are reported', () async {
    final m = repo.commit(repo.b, {'lib/src/hook/h.txt': 'hook\n'});
    final result = await prove(repo.merge(repo.a, m), m);
    expect(result.accepted, isTrue, reason: result.message);
    expect(result.steps.single.runtimeIdentityPathsChanged, [
      'lib/src/hook/h.txt',
    ]);
  });

  group('landed squash', () {
    Future<MergeOnlyProofResult> landed(String commit) =>
        const MergeOnlyProof().verifyLanded(
          auditedHead: repo.a,
          auditedBase: repo.b,
          landed: commit,
          workingDirectory: repo.directory.path,
        );

    test('18a squash onto audited and advanced base', () async {
      for (final p in [repo.b, repo.m]) {
        final result = await landed(
          repo.commitTree(repo.mergeTree(repo.a, p), [p]),
        );
        expect(result.accepted, isTrue, reason: result.message);
        expect(result.landed?.base, p);
      }
    });

    test(
      '18b whitespace edit changes tree but preserves patch identity',
      () async {
        final tree = repo.mergeTree(repo.a, repo.m);
        final clean = repo.commitTree(tree, [repo.m]);
        final edit = repo.edit(clean, 'g.txt', 'g', 5, 'g05  pr');
        rejected(
          await landed(repo.commitTree(repo.tree(edit), [repo.m])),
          'L2',
        );
      },
    );

    test('18c tree matches but the PR patch context changed', () async {
      final p = repo.edit(repo.b, 'g.txt', 'g', 7, 'g07 main');
      rejected(
        await landed(repo.commitTree(repo.mergeTree(repo.a, p), [p])),
        'L3',
      );
    });

    test('18d extra file changes the tree and patch identity', () async {
      final p = repo.m;
      final clean = repo.commitTree(repo.mergeTree(repo.a, p), [p]);
      final edit = repo.commit(clean, {'extra': 'extra\n'});
      rejected(await landed(repo.commitTree(repo.tree(edit), [p])), 'L2');
    });

    test('18e a merge commit is not a squash landing', () async {
      rejected(await landed(repo.merge(repo.a, repo.m)), 'L1');
    });
  });

  test('19a accepts exactly twenty refreshes', () async {
    final result = await chain(20);
    expect(result.accepted, isTrue, reason: result.message);
    expect(result.steps, hasLength(20));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('19b rejects twenty-one refreshes', () async {
    rejected(await chain(21), 'S1');
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('19c unexpected Git failures fail closed', () async {
    final result = await prove(
      repo.a,
      repo.m,
      runner: (args, {workingDirectory, input}) async {
        return ProcessResult(0, 128, '', 'fatal: fixture error');
      },
    );
    rejected(result, 'gitExecutionError');
  });

  test('19d an audit already at the PR head has no refresh to prove', () async {
    rejected(await prove(repo.a, repo.m), 'S1');
  });

  test('19e every diff disables renames and external drivers', () async {
    final n = repo.merge(repo.a, repo.m);
    final diffs = <List<String>>[];
    final result = await prove(
      n,
      repo.m,
      runner: (args, {workingDirectory, input}) {
        if (args.first == 'diff') diffs.add(args);
        return runProofGit(
          args,
          workingDirectory: workingDirectory,
          input: input,
        );
      },
    );
    expect(result.accepted, isTrue, reason: result.message);
    final paths = diffs.where((args) => args.contains('--raw'));
    final patches = diffs.where((args) => !args.contains('--raw'));
    expect(paths, isNotEmpty);
    expect(patches, isNotEmpty);
    for (final args in [...paths, ...patches]) {
      expect(args, containsAll(['--no-renames', '--no-ext-diff']));
    }
    for (final args in patches) {
      expect(args, containsAll(['--no-textconv', '--full-index']));
    }
  });

  for (final (name, configure) in <(String, void Function(_Repo))>[
    (
      'an external diff driver',
      (repo) => repo.git(['config', 'diff.external', 'true']),
    ),
    (
      'a textconv filter',
      (repo) {
        repo.git(['config', 'diff.hide.textconv', 'true']);
        File('${repo.directory.path}/.git/info/attributes')
          ..parent.createSync()
          ..writeAsStringSync('f.txt diff=hide\n');
      },
    ),
  ]) {
    test('19f repository-local $name cannot hide patch changes', () async {
      final a = repo.edit(repo.b, 'f.txt', 'line', 10, 'pr');
      final m = repo.edit(repo.b, 'f.txt', 'line', 12, 'main');
      configure(repo);
      rejected(await prove(repo.merge(a, m), m, audit: a), 'S7-pr');
    });
  }

  bool isParentBatch(List<String> args) =>
      args.first == 'rev-list' && args.contains('--parents');

  test('20a reads both ordered parents from a single batch', () async {
    final calls = <List<String>>[];
    final result = await chain(
      3,
      runner: (args, {workingDirectory, input}) {
        calls.add(args);
        return runProofGit(
          args,
          workingDirectory: workingDirectory,
          input: input,
        );
      },
    );
    expect(result.accepted, isTrue, reason: result.message);
    expect(calls.where(isParentBatch).single, [
      'rev-list',
      '--first-parent',
      '--parents',
      '--max-count=21',
      result.steps.last.head,
    ]);
    expect(calls.where((args) => args.contains('--format=%P')), isEmpty);
    expect(result.steps.map((step) => step.base), [
      for (final step in result.steps) repo.parents(step.head)[1],
    ]);
  });

  for (final (name, code, output) in [
    ('nonzero', 128, ''),
    ('malformed', 0, 'not a commit\n'),
  ]) {
    test('20b falls back when parent batch output is $name', () async {
      final n = repo.merge(repo.a, repo.m);
      var originalWalkCalls = 0;
      final expected = await prove(n, repo.m);
      final result = await prove(
        n,
        repo.m,
        runner: (args, {workingDirectory, input}) {
          if (isParentBatch(args)) {
            return Future.value(ProcessResult(0, code, output, ''));
          }
          if (args.contains('--format=%P')) originalWalkCalls++;
          return runProofGit(
            args,
            workingDirectory: workingDirectory,
            input: input,
          );
        },
      );
      expect(expected.accepted, isTrue, reason: expected.message);
      expect(result.toJson(), expected.toJson());
      expect(originalWalkCalls, 1);
    });
  }

  Future<void> expectGitFailure(
    String a,
    String n,
    String m,
    String message,
  ) async {
    final tool = File('tool/git/merge_only_proof.dart').absolute.path;
    final run = await Process.run(Platform.resolvedExecutable, [
      tool,
      '--audited-head',
      a,
      '--audited-base',
      repo.b,
      '--head',
      n,
      '--base',
      m,
    ], workingDirectory: repo.directory.path);
    final expected = const JsonEncoder.withIndent('  ').convert({
      'accepted': false,
      'failure': 'gitExecutionError',
      'message': 'gitExecutionError: $message',
      'audited_head_sha': a,
      'audited_base_sha': repo.b,
      'steps': <Object>[],
    });
    expect(run.exitCode, 1, reason: '${run.stderr}\n${run.stdout}');
    expect(run.stdout, '$expected\n');
    expect(run.stderr, isEmpty);
  }

  test('20c a missing head retains the original Git diagnostic', () async {
    await expectGitFailure(repo.a, '1' * 40, repo.m, 'git show exited 128.');
  });

  test('20d a config error from git show retains its diagnostic', () async {
    final n = repo.merge(repo.a, repo.m);
    repo.git(['config', 'log.abbrevCommit', 'invalid']);
    await expectGitFailure(repo.a, n, repo.m, 'git show exited 128.');
  });

  test('20e empty diffs retain patch-id config errors', () async {
    final a = repo.commit(repo.b, {});
    final m = repo.commitTree(repo.tree(repo.b), [repo.b]);
    final n = repo.merge(a, m);
    repo.git(['config', 'patchid.stable', 'invalid']);
    await expectGitFailure(a, n, m, 'git patch-id exited 128.');
  });

  test('20f a signed refresh head with log.showSignature fails S1', () async {
    const fakeGpg = 'w2839-fake-gpg';
    repo.write(fakeGpg, '''#!/bin/sh
echo '[GNUPG:] GOODSIG 0 Fixture'
echo 'fixture signature output' >&2
''');
    final gpgPath = '${repo.directory.path}/$fakeGpg';
    if (!Platform.isWindows) {
      final chmod = Process.runSync('chmod', ['+x', gpgPath]);
      expect(chmod.exitCode, 0, reason: '${chmod.stderr}');
    }
    final unsigned = repo.merge(repo.a, repo.m);
    final commit = repo.git(['cat-file', 'commit', unsigned]);
    final signed = commit.replaceFirst(
      '\n\n',
      '\n'
          'gpgsig -----BEGIN PGP SIGNATURE-----\n'
          ' \n'
          ' fixture\n'
          ' -----END PGP SIGNATURE-----\n\n',
    );
    final stored = await runProofGit(
      ['hash-object', '-t', 'commit', '-w', '--stdin'],
      workingDirectory: repo.directory.path,
      input: utf8.encode('$signed\n'),
    );
    expect(stored.exitCode, 0, reason: '${stored.stderr}');
    final head = (stored.stdout as String).trim();
    repo.git(['config', 'gpg.program', gpgPath]);
    repo.git(['config', 'log.showSignature', 'true']);
    expect(
      repo.git(['show', '-s', '--format=%P', head]),
      contains('fixture signature output'),
    );
    final result = await prove(head, repo.m);
    rejected(result, 'S1');
    expect(
      result.message,
      'S1: $head must have exactly two parents in PR, main order.',
    );
  });

  test('21 carries the previous main-to-refresh paths and patch', () async {
    final a = repo.edit(repo.b, 'f.txt', 'line', 5, 'pr');
    final first = repo.merge(a, repo.m);
    final m2 = repo.commit(repo.m, {'dropped.txt': 'main\n'});
    final second = repo.merge(first, m2);
    final carriedReads = <List<String>>[];
    final result = await prove(
      second,
      m2,
      audit: a,
      runner: (args, {workingDirectory, input}) async {
        final run = await runProofGit(
          args,
          workingDirectory: workingDirectory,
          input: input,
        );
        if (args.first == 'diff') {
          final pair = args.sublist(args.length - 2);
          if (pair[0] == repo.m && pair[1] == first) carriedReads.add(args);
          if (args.contains('--raw') && pair[0] == repo.b && pair[1] == a) {
            return ProcessResult(
              run.pid,
              run.exitCode,
              '${run.stdout}:metadata\x00dropped.txt\x00',
              run.stderr,
            );
          }
        }
        return run;
      },
    );
    expect(result.accepted, isTrue, reason: result.message);
    expect(result.steps.map((step) => step.overlapPaths), [
      ['f.txt'],
      <String>[],
    ]);
    expect(result.steps.map((step) => step.prPatchId), [
      await repo.patchId(repo.m, first),
      await repo.patchId(m2, second),
    ]);
    expect(carriedReads.where((args) => args.contains('--raw')), hasLength(1));
    expect(
      carriedReads.where((args) => args.contains('--full-index')),
      hasLength(1),
    );
  });

  test(
    '22a S2 precedes S3 and a concurrent history error is drained',
    () async {
      final n = repo.merge(repo.a, repo.m);
      final gitErrors = <Object>[];
      final completed = <String>[];
      final result = await runZonedGuarded(
        () => prove(
          n,
          repo.m,
          runner: (args, {workingDirectory, input}) async {
            if (args.first == 'merge-base') {
              await Future<void>.delayed(Duration.zero);
              completed.add('merge-base');
              return ProcessResult(0, 1, '', '');
            }
            if (args.first == 'rev-list' && !isParentBatch(args)) {
              completed.add('rev-list');
              throw ProcessException('git', args);
            }
            return runProofGit(
              args,
              workingDirectory: workingDirectory,
              input: input,
            );
          },
        ),
        (error, stack) => gitErrors.add(error),
      );
      expect(gitErrors, isEmpty);
      expect(completed, ['rev-list', 'merge-base']);
      rejected(result!, 'S2');
    },
  );

  test('22b S7-pr precedes an earlier completion for S7-main', () async {
    final a = repo.edit(repo.b, 'f.txt', 'line', 10, 'pr');
    final m = repo.edit(repo.b, 'f.txt', 'line', 12, 'main');
    final n = repo.merge(a, m);
    expect(await repo.patchId(repo.b, m), isNot(await repo.patchId(a, n)));
    final mainPatchesDone = Completer<void>();
    var mainPatches = 0;
    final result = await prove(
      n,
      m,
      audit: a,
      runner: (args, {workingDirectory, input}) async {
        if (args.contains('--full-index') &&
            args.last == n &&
            args[args.length - 2] == m) {
          await mainPatchesDone.future.timeout(const Duration(seconds: 5));
        }
        final run = await runProofGit(
          args,
          workingDirectory: workingDirectory,
          input: input,
        );
        if (args.first == 'patch-id' &&
            latin1.decode(input!).contains('\n+main\n')) {
          if (++mainPatches == 2) mainPatchesDone.complete();
        }
        return run;
      },
    );
    expect(mainPatches, 2);
    rejected(result, 'S7-pr');
  });

  test('22c merge-tree can recreate the object rev-parse needs', () async {
    final n = repo.merge(repo.a, repo.m);
    final tree = repo.tree(n);

    var mergeTreeComplete = false;
    var readAfterWrite = false;
    final result = await prove(
      n,
      repo.m,
      runner: (args, {workingDirectory, input}) async {
        if (args.first == 'merge-base') {
          repo.removeLooseObject(tree);
          expect(repo.run(['rev-parse', '$n^{tree}']).exitCode, 128);
        }
        if (args.last == '$n^{tree}') readAfterWrite = mergeTreeComplete;
        final run = await runProofGit(
          args,
          workingDirectory: workingDirectory,
          input: input,
        );
        if (args.first == 'merge-tree') mergeTreeComplete = true;
        return run;
      },
    );
    expect(readAfterWrite, isTrue);
    expect(result.accepted, isTrue, reason: result.message);
    expect(result.steps.single.mergeTree, tree);
  });

  test('22d S7-pr precedes a missing main-only blob error', () async {
    final a = repo.edit(repo.b, 'f.txt', 'line', 10, 'pr');
    final m = repo.commit(repo.b, {
      'f.txt': _lines('line', line: 12, value: 'main'),
      'main-only.txt': 'main only\n',
    });
    final n = repo.merge(a, m);
    final blob = repo.git(['rev-parse', '$m:main-only.txt']);
    repo.removeLooseObject(blob);
    final mainDiff = repo.run([
      'diff',
      '--no-renames',
      '--full-index',
      repo.b,
      m,
    ]);
    expect(mainDiff.exitCode, 128, reason: '${mainDiff.stderr}');
    rejected(await prove(n, m, audit: a), 'S7-pr');
  });
}

String _lines(String prefix, {int? line, String? value, int count = 30}) {
  final lines = List.generate(
    count,
    (i) =>
        i + 1 == line ? value! : '$prefix${(i + 1).toString().padLeft(2, '0')}',
  );
  return '${lines.join('\n')}\n';
}

class _Repo {
  _Repo.seed() {
    git(['init', '-qb', 'main', '--template=']);
    git(['config', 'core.autocrlf', 'false']);
    git(['config', 'core.fsync', 'none']);
    git(['config', 'gc.auto', '0']);
    root = commit(null, {'README': 'root\n'});
    b = commit(root, {
      'f.txt': _lines('line'),
      'g.txt': _lines('g'),
      'ab.txt': _lines('ab', count: 12),
      'bin.dat': [0, 1],
    });
    a = edit(b, 'g.txt', 'g', 5, 'g05 pr');
    m = edit(b, 'f.txt', 'line', 20, 'line20 main');
  }

  _Repo.copy(_Repo seed) {
    root = seed.root;
    b = seed.b;
    a = seed.a;
    m = seed.m;
    for (final entity in seed.directory.listSync(recursive: true)) {
      final path =
          '${directory.path}${entity.path.substring(seed.directory.path.length)}';
      if (entity is Directory) {
        Directory(path).createSync(recursive: true);
      } else if (entity is File) {
        File(path).parent.createSync(recursive: true);
        entity.copySync(path);
      }
    }
  }

  final directory = Directory.systemTemp.createTempSync('b-merge-proof-');
  late final String root;
  late final String b;
  late final String a;
  late final String m;

  void close() => directory.deleteSync(recursive: true);

  void removeLooseObject(String sha) {
    final object = File.fromUri(
      directory.uri.resolve(
        '.git/objects/${sha.substring(0, 2)}/${sha.substring(2)}',
      ),
    );
    if (Platform.isWindows) {
      // Git writes loose objects as read-only, which blocks deletion on Windows.
      final attrib = Process.runSync('attrib.exe', ['-R', object.path]);
      expect(attrib.exitCode, 0, reason: '${attrib.stdout}\n${attrib.stderr}');
    }
    object.deleteSync();
  }

  Map<String, String> snapshot() => {
    for (final file in directory.listSync(recursive: true).whereType<File>())
      file.path: base64.encode(file.readAsBytesSync()),
  };

  Future<List<String>> linearMain(int length) async {
    const ref = 'refs/heads/_chain_tmp';
    const identity = 'Fixture <fixture@example.invalid> 1767225600 +0000';
    final marks = File('${directory.path}/chain-marks');
    final commands = StringBuffer();
    for (var index = 0; index < length; index++) {
      commands
        ..writeln('commit $ref')
        ..writeln('mark :${index + 1}')
        ..writeln('committer $identity')
        ..write('data 8\nfixture\n')
        ..writeln('from ${index == 0 ? b : ':$index'}')
        ..write('M 100644 inline main-$index.txt\ndata 5\nmain\n\n');
    }
    commands.writeln('done');
    final result = await runProofGit(
      ['fast-import', '--quiet', '--done', '--export-marks=${marks.path}'],
      input: utf8.encode(commands.toString()),
      workingDirectory: directory.path,
    );
    expect(result.exitCode, 0, reason: result.stderr as String);
    final commits = [
      for (final mark in marks.readAsLinesSync()) mark.split(' ').last,
    ];
    expect(commits, hasLength(length));
    git(['update-ref', '-d', ref]);
    marks.deleteSync();
    return commits;
  }

  ProcessResult run(List<String> args) => Process.runSync(
    'git',
    args,
    workingDirectory: directory.path,
    environment: {
      'GIT_CONFIG_GLOBAL': '/dev/null',
      'GIT_CONFIG_NOSYSTEM': '1',
      'GIT_AUTHOR_NAME': 'Fixture',
      'GIT_AUTHOR_EMAIL': 'fixture@example.invalid',
      'GIT_COMMITTER_NAME': 'Fixture',
      'GIT_COMMITTER_EMAIL': 'fixture@example.invalid',
      'GIT_AUTHOR_DATE': '2026-01-01T00:00:00Z',
      'GIT_COMMITTER_DATE': '2026-01-01T00:00:00Z',
    },
  );

  String git(List<String> args) {
    final result = run(args);
    expect(
      result.exitCode,
      0,
      reason: 'git ${args.join(' ')}: ${result.stderr}',
    );
    return (result.stdout as String).trim();
  }

  void write(String path, Object value) {
    final file = File('${directory.path}/$path');
    file.parent.createSync(recursive: true);
    if (value is String) {
      file.writeAsStringSync(value);
    } else {
      file.writeAsBytesSync(value as List<int>);
    }
  }

  String commit(String? parent, Map<String, Object> files) {
    if (parent != null) git(['checkout', '--detach', parent]);
    files.forEach(write);
    git(['add', '--all']);
    git(['commit', '--allow-empty', '-m', 'fixture']);
    return git(['rev-parse', 'HEAD']);
  }

  String rename(String parent, String from, String to) {
    git(['checkout', '--detach', parent]);
    git(['mv', from, to]);
    git(['commit', '-m', 'rename']);
    return git(['rev-parse', 'HEAD']);
  }

  String edit(
    String parent,
    String path,
    String prefix,
    int line,
    String value, {
    int count = 30,
  }) => commit(parent, {
    path: _lines(prefix, line: line, value: value, count: count),
  });

  String tree(String commit) => git(['rev-parse', '$commit^{tree}']);
  List<String> parents(String commit) =>
      git(['show', '-s', '--format=%P', commit]).split(' ');

  String mergeTree(String a, String m) =>
      git(['merge-tree', '--write-tree', '--no-messages', a, m]);
  String merge(String a, String m) => commitTree(mergeTree(a, m), [a, m]);
  String commitTree(String tree, List<String> parents) => git([
    'commit-tree',
    tree,
    for (final parent in parents) ...['-p', parent],
    '-m',
    'fixture merge',
  ]);

  Future<String> patchId(String before, String after) async {
    final diff = await runProofGit([
      'diff',
      '--no-renames',
      '--full-index',
      before,
      after,
    ], workingDirectory: directory.path);
    expect(diff.exitCode, 0);
    final patch = await runProofGit(
      ['patch-id', '--stable'],
      input: latin1.encode(diff.stdout as String),
      workingDirectory: directory.path,
    );
    expect(patch.exitCode, 0);
    return (patch.stdout as String).split(' ').first;
  }
}
