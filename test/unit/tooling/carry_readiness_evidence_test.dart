@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../../tool/git/merge_only_proof.dart';
import '../../../tool/testing/carry_readiness_evidence.dart';

void main() {
  late _Fixture fixture;

  setUp(() {
    fixture = _Fixture();
    addTearDown(fixture.close);
  });

  test(
    '30 refresh proves, guards, pushes and evaluates the candidate',
    () async {
      final result = await fixture.run('refresh');
      expect(result.exitStatus, 2, reason: result.message);
      final n = fixture.remoteHead;
      expect(n, isNot(fixture.a));
      expect(
        fixture.git(['show', '-s', '--format=%P', n]),
        '${fixture.a} ${fixture.m}',
      );
      expect(fixture.pushCalls, 1);
      expect(fixture.guardedPushCalls, 1);
      final output = fixture.readOutput(n, 'evaluation.json');
      expect(output['independent_audit']['audit_head_sha'], fixture.a);
      expect(
        output['evaluation']['audit_carry_over']['steps'].single['head_sha'],
        n,
      );
      expect(
        fixture.outputFile(n, 'evaluation.exit').readAsStringSync().trim(),
        '2',
      );
    },
  );

  test('31 conflict leaves the remote and evidence untouched', () async {
    fixture.advanceMain(conflict: true);
    final result = await fixture.run('refresh');
    expect(result.exitStatus, 3, reason: result.message);
    expect(result.message, contains(_source));
    expect(fixture.remoteHead, fixture.a);
    expect(fixture.pushCalls, 0);
    expect(fixture.evidenceRoot.listSync(), hasLength(1));
  });

  test('32 verifies the live old head before any Git operation', () async {
    fixture.replaceRemoteHead();
    final result = await fixture.run('refresh');
    expect(result.exitStatus, 1);
    expect(result.message, contains('evidence head'));
    expect(fixture.commandCalls, isEmpty);
    expect(fixture.pushCalls, 0);
  });

  test('33 unresolved review threads refuse both commands', () async {
    fixture.unresolved = true;
    for (final command in ['refresh', 'rebind']) {
      final result = await fixture.run(command);
      expect(result.exitStatus, 1);
      expect(result.message, contains('unresolved'));
    }
    expect(fixture.commandCalls, isEmpty);
  });

  test('33 an observed side base outside main first-parent fails', () async {
    final side = fixture.a;
    fixture.observedBase = side;
    final result = await fixture.run('rebind');
    expect(result.exitStatus, 1);
    expect(result.message, contains('first-parent'));
    expect(fixture.evidenceRoot.listSync(), hasLength(1));
  });

  test(
    '34 rebind preserves audit, matrix, evidence and attachment bytes',
    () async {
      final n = fixture.prepareExternalRefresh();
      fixture.branchRef = 'révision';
      final inputFile = File('${fixture.input.path}/readiness.json');
      final before = inputFile.readAsBytesSync();
      final result = await fixture.run('rebind');
      expect(result.exitStatus, 2, reason: result.message);
      final rebound = fixture.readOutput(n, 'readiness.json');
      final original = jsonDecode(utf8.decode(before)) as Map;
      for (final field in [
        'independent_audit',
        'matrix_row_evidence',
        'test_evidence',
      ]) {
        expect(jsonEncode(rebound[field]), jsonEncode(original[field]));
      }
      expect(rebound['expected_pr_head_sha'], n);
      expect(rebound['current_base_sha'], fixture.m);
      expect(rebound['correlation_id'], 'r419-audit-${n.substring(0, 8)}');
      expect(rebound['evaluation'], isNull);
      expect(fixture.outputFile(n, 'attachment.bin').readAsBytesSync(), [
        0,
        255,
        10,
      ]);
      expect(inputFile.readAsBytesSync(), before);
      expect(
        File('${fixture.input.path}/evaluation.json').existsSync(),
        isFalse,
      );
      expect(fixture.pushCalls, 0);

      final replay = await fixture.run('rebind');
      expect(replay.exitStatus, 1);
      expect(replay.message, contains('already exists'));
      expect(fixture.outputFile(n, 'attachment.bin').readAsBytesSync(), [
        0,
        255,
        10,
      ]);
    },
  );

  test('36 a failed self-evaluation refuses before the push', () async {
    fixture.rewriteEvidence(
      (evidence) => evidence['independent_audit']['decision'] = 'rejected',
    );
    final result = await fixture.run('refresh');
    expect(result.exitStatus, 1);
    expect(result.message, contains('audit decision'));
    expect(fixture.pushCalls, 0);
    expect(fixture.remoteHead, fixture.a);
    expect(fixture.evidenceRoot.listSync(), hasLength(1));
  });

  for (final (name, change) in <(String, void Function(_Fixture))>[
    ('head', (fixture) => fixture.afterPushHead = 'f' * 40),
    ('base', (fixture) => fixture.afterPushBase = 'e' * 40),
    ('author', (fixture) => fixture.afterPushAuthor = 'someone-else'),
  ]) {
    test('37 a changed $name after the push is reported', () async {
      change(fixture);
      final result = await fixture.run('refresh');
      expect(result.exitStatus, 1);
      expect(result.message, startsWith('The guarded push succeeded.'));
      expect(result.message, contains('different head, base or author'));
      expect(fixture.pushCalls, 1);
      expect(fixture.evidenceRoot.listSync(), hasLength(1));
    });
  }

  test('38 refresh refuses fork PR branches but rebind accepts them', () async {
    fixture.headRepository = 'someone/llamadart';
    final refresh = await fixture.run('refresh');
    expect(refresh.exitStatus, 1);
    expect(refresh.message, contains('Refresh requires a PR branch'));
    expect(fixture.pushCalls, 0);

    fixture.prepareExternalRefresh();
    final rebind = await fixture.run('rebind');
    expect(rebind.exitStatus, 2, reason: rebind.message);
  });

  test('39 a fetched PR head must match the observed head', () async {
    fixture.hideLocalHead = true;
    fixture.git(['push', 'origin', '${fixture.m}:refs/pull/419/head']);
    final result = await fixture.run('refresh');
    expect(result.exitStatus, 1);
    expect(result.message, contains('changed when it was fetched'));
    expect(fixture.pushCalls, 0);
  });

  test('40 both commands require a main checkout', () async {
    fixture.git(['checkout', '-q', 'topic']);
    for (final command in ['refresh', 'rebind']) {
      final result = await fixture.run(command);
      expect(result.exitStatus, 1);
      expect(result.message, contains('main checkout'));
    }
    expect(fixture.pushCalls, 0);
    expect(fixture.evidenceRoot.listSync(), hasLength(1));
  });

  test('41 origin must fetch from the repository', () async {
    fixture.originUrl = 'https://github.com/someone/llamadart.git';
    for (final command in ['refresh', 'rebind']) {
      final result = await fixture.run(command);
      expect(result.exitStatus, 1);
      expect(result.message, contains('origin must fetch from'));
    }
    expect(fixture.pushCalls, 0);
  });

  test('42 refresh requires exactly the repository push URL', () async {
    for (final url in [
      'https://github.com/someone/llamadart.git',
      '$_originUrl\n$_originUrl',
    ]) {
      fixture.pushUrl = url;
      final result = await fixture.run('refresh');
      expect(result.exitStatus, 1);
      expect(result.message, contains('one push URL'));
    }
    expect(fixture.pushCalls, 0);
  });

  test('35 the writer only uses SafePrHeadUpdate', () {
    final source = File(
      'tool/testing/carry_readiness_evidence.dart',
    ).readAsStringSync();
    expect(source, contains('SafePrHeadUpdate'));
    expect(source, isNot(matches(RegExp(r"""['"]push['"]|git\s+push"""))));
  });
}

const _originUrl = 'https://github.com/leehack/llamadart.git';
const _source = 'lib/src/backends/example_backend.dart';
const _test = 'test/unit/backends/example_backend_test.dart';

class _Fixture {
  _Fixture() {
    work.createSync();
    git(['init', '-qb', 'main']);
    git(['config', 'user.name', 'Carry-over fixture']);
    git(['config', 'user.email', 'fixture@example.invalid']);
    git(['config', 'core.autocrlf', 'false']);
    b = commit({'README': 'root\n'});
    git(['checkout', '-qb', 'topic']);
    a = commit({
      _source: 'void productionCall() {}',
      _test:
          "void main() { test('regression case', () { productionCall(); }); }",
    });
    git(['checkout', '-q', 'main']);
    m = commit({'main.txt': 'main\n'});
    git(['init', '--bare', remote.path]);
    git(['remote', 'add', 'origin', remote.path]);
    git(['push', 'origin', 'main', 'topic']);
    input = Directory(
      '${evidenceRoot.path}/pr-419-readiness-${a.substring(0, 8)}',
    )..createSync(recursive: true);
    File('${input.path}/readiness.json').writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(_evidence()),
    );
    File('${input.path}/attachment.bin').writeAsBytesSync([0, 255, 10]);
  }

  final root = Directory.systemTemp.createTempSync('b-carry-readiness-');
  Directory get work => Directory('${root.path}/work');
  Directory get remote => Directory('${root.path}/remote.git');
  Directory get evidenceRoot => Directory('${root.path}/evidence');
  late Directory input;
  late String a;
  late String b;
  late String m;
  String? observedBase;
  String branchRef = 'topic';
  bool unresolved = false;
  String headRepository = 'leehack/llamadart';
  String originUrl = _originUrl;
  String pushUrl = _originUrl;
  bool hideLocalHead = false;
  String? afterPushHead;
  String? afterPushBase;
  String? afterPushAuthor;
  final commandCalls = <List<String>>[];
  int pushCalls = 0;
  int guardedPushCalls = 0;

  String get remoteHead =>
      git(['--git-dir', remote.path, 'rev-parse', 'refs/heads/topic']);

  String git(List<String> args) {
    final result = Process.runSync('git', args, workingDirectory: work.path);
    expect(
      result.exitCode,
      0,
      reason: 'git ${args.join(' ')}: ${result.stderr}',
    );
    return (result.stdout as String).trim();
  }

  void close() => root.deleteSync(recursive: true);

  String commit(Map<String, String> files) {
    for (final entry in files.entries) {
      File('${work.path}/${entry.key}')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync(entry.value);
    }
    git(['add', '--all']);
    git(['commit', '-qm', 'fixture']);
    return git(['rev-parse', 'HEAD']);
  }

  void advanceMain({required bool conflict}) {
    m = commit({
      if (conflict)
        _source: 'void conflictingCall() {}'
      else
        'more.txt': 'again',
    });
    git(['push', 'origin', 'main']);
  }

  void replaceRemoteHead() {
    final newHead = prepareExternalRefresh();
    expect(remoteHead, newHead);
  }

  String prepareExternalRefresh() {
    final tree = git(['merge-tree', '--write-tree', a, m]);
    final n = git(['commit-tree', tree, '-p', a, '-p', m, '-m', 'merge']);
    git(['push', 'origin', '$n:refs/heads/topic']);
    return n;
  }

  void rewriteEvidence(void Function(Map<String, dynamic>) change) {
    final file = File('${input.path}/readiness.json');
    final evidence =
        jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    change(evidence);
    file.writeAsStringSync(jsonEncode(evidence));
  }

  File outputFile(String n, String name) =>
      File('${evidenceRoot.path}/pr-419-readiness-${n.substring(0, 8)}/$name');

  Map<String, dynamic> readOutput(String n, String name) =>
      jsonDecode(outputFile(n, name).readAsStringSync())
          as Map<String, dynamic>;

  Future<CarryReadinessResult> run(String command) =>
      CarryReadinessEvidence(
        gitRunner: (args, {workingDirectory, input}) {
          commandCalls.add(args);
          if (args.take(2).join(' ') == 'remote get-url') {
            return Future.value(ProcessResult(0, 0, '$originUrl\n', ''));
          }
          if (hideLocalHead && args.take(2).join(' ') == 'cat-file -t') {
            return Future.value(ProcessResult(0, 128, '', ''));
          }
          return runProofGit(
            args,
            workingDirectory: workingDirectory,
            input: input,
          );
        },
        writerGitRunner: (args, {workingDirectory}) {
          if (args.contains('get-url')) {
            return Future.value(ProcessResult(0, 0, '$pushUrl\n', ''));
          }
          if (args.contains('push')) {
            pushCalls++;
            if (args.any((arg) => arg.startsWith('core.hooksPath='))) {
              guardedPushCalls++;
            }
          }
          return Process.run('git', args, workingDirectory: workingDirectory);
        },
        ghRunner: (args, {workingDirectory}) async {
          final afterPush = pushCalls > 0;
          final tip = (afterPush ? afterPushHead : null) ?? remoteHead;
          final Object output;
          if (args.contains('graphql')) {
            output = {
              'data': {
                'repository': {
                  'pullRequest': {
                    'headRefOid': tip,
                    'reviewThreads': {
                      'nodes': [
                        if (unresolved) {'isResolved': false},
                      ],
                      'pageInfo': {'hasNextPage': false, 'endCursor': null},
                    },
                  },
                },
              },
            };
          } else {
            output = {
              'state': 'open',
              'head': {
                'sha': tip,
                'ref': branchRef,
                'repo': {'full_name': headRepository},
              },
              'base': {
                'sha':
                    (afterPush ? afterPushBase : null) ??
                    observedBase ??
                    (remoteHead == a ? b : m),
                'ref': 'main',
                'repo': {'full_name': 'leehack/llamadart'},
              },
              'user': {
                'login': (afterPush ? afterPushAuthor : null) ?? 'contributor',
              },
            };
          }
          return ProcessResult(0, 0, jsonEncode(output), '');
        },
      ).run(
        command: command,
        prNumber: 419,
        source: input,
        writer: command == 'refresh' ? 'fixture-writer' : null,
        workingDirectory: work.path,
      );

  Map<String, Object?> _evidence() {
    const row = 'high-risk-exact-head-independent-qa';
    return {
      'schema': 'llamadart.high-risk-readiness-evidence',
      'schema_version': '2.0.0',
      'timestamp': '2026-12-05T00:00:00Z',
      'correlation_id': 'r419-audit-${a.substring(0, 8)}',
      'repository': 'leehack/llamadart',
      'pr_number': 419,
      'expected_pr_head_sha': a,
      'current_base_sha': b,
      'pr_author': 'contributor',
      'classification': 'high-risk',
      'surfaces': ['backendRuntime'],
      'required_matrix_row_ids': [row],
      'matrix_row_evidence': {
        row: {
          'row_id': row,
          'result': 'pass',
          'command': 'independent audit',
          'evidence_notes': 'Preserve notes verbatim.',
        },
      },
      'independent_audit': {
        'auditor_identity': 'independent-reviewer',
        'audit_kind': 'operator-owned',
        'audit_head_sha': a,
        'audit_base_sha': b,
        'decision': 'accepted',
        'unresolved_review_threads': 0,
        'known_pr_caused_p1_regressions': 0,
        'summary': 'Review of the original head.',
      },
      'structured_output_evidence': null,
      'affected_test_paths': [_test],
      'test_evidence': {
        _test: {
          'test_case': 'regression case',
          'test_snippet': 'productionCall();',
          'production_refs': [
            {'path': _source, 'snippet': 'productionCall()'},
          ],
          'command': 'dart test $_test',
          'head_result': 'pass',
          'control_result': 'fail',
          'control_kind': 'mutation',
          'control_description': 'Remove productionCall.',
          'evidence_notes': 'Keep this evidence unchanged.',
        },
      },
      'evaluation': null,
    };
  }
}
