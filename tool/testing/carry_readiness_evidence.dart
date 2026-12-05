#!/usr/bin/env dart

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../git/merge_only_proof.dart';
import '../git/safe_pr_head_update.dart' as guarded;
import 'high_risk_readiness.dart';

typedef GitHubCommandRunner =
    Future<ProcessResult> Function(
      List<String> args, {
      String? workingDirectory,
    });

Future<ProcessResult> _runGitHub(
  List<String> args, {
  String? workingDirectory,
}) => Process.run(
  'gh',
  args,
  workingDirectory: workingDirectory,
  environment: {'GH_HOST': 'github.com', 'GH_PROMPT_DISABLED': '1'},
);

class CarryReadinessResult {
  const CarryReadinessResult(this.exitStatus, this.message, {this.destination});

  final int exitStatus;
  final String message;
  final Directory? destination;
}

class CarryReadinessEvidence {
  const CarryReadinessEvidence({
    this.gitRunner = runProofGit,
    this.writerGitRunner = guarded.defaultGitCommandRunner,
    this.ghRunner = _runGitHub,
  });

  static const _repository = 'leehack/llamadart';
  static const _originUrls = {
    'https://github.com/$_repository.git',
    'https://github.com/$_repository',
    'git@github.com:$_repository.git',
    'git@github.com:$_repository',
    'ssh://git@github.com/$_repository.git',
    'ssh://git@github.com/$_repository',
  };

  final GitCommandRunner gitRunner;
  final guarded.GitCommandRunner writerGitRunner;
  final GitHubCommandRunner ghRunner;

  Future<CarryReadinessResult> run({
    required String command,
    required int prNumber,
    required Directory source,
    String? writer,
    String? workingDirectory,
  }) async {
    var pushed = false;
    try {
      final refresh = command == 'refresh';
      if (prNumber < 1 ||
          (refresh
              ? !_validWriter(writer)
              : command != 'rebind' || writer != null)) {
        throw const _Refusal(
          'Use a positive PR number and a valid writer for refresh.',
          64,
        );
      }
      final evidence = await _readEvidence(source);
      final pr = await _observe(prNumber, workingDirectory);
      if (evidence['repository'] != _repository ||
          evidence['pr_number'] != prNumber ||
          evidence['pr_author'] is! String ||
          (evidence['pr_author'] as String).toLowerCase() !=
              pr.author.toLowerCase()) {
        throw const _Refusal(
          'Evidence repository, PR and author must match GitHub.',
        );
      }
      if (refresh && evidence['expected_pr_head_sha'] != pr.head) {
        throw const _Refusal(
          'The live PR head differs from the evidence head.',
        );
      }
      if (refresh && pr.headRepository != _repository) {
        throw const _Refusal(
          'Refresh requires a PR branch in leehack/llamadart. Rebind supports fork PRs.',
        );
      }
      if (refresh && !guarded.isValidBranchName(pr.branch)) {
        throw const _Refusal(
          'The PR branch is outside the guarded writer’s supported branch names.',
        );
      }
      await _checkOrigin(workingDirectory, refresh: refresh);
      final main = await _fetchMain(workingDirectory);
      await _requireMainBase(pr.base, main, workingDirectory);
      var head = pr.head;
      var base = pr.base;
      if (refresh) {
        if (main == pr.base) {
          throw const _Refusal('The PR base already matches origin/main.');
        }
        await _ensureHead(prNumber, pr.head, workingDirectory);
        base = main;
        head = await _makeMerge(pr.head, base, workingDirectory);
      } else {
        await _ensureHead(prNumber, pr.head, workingDirectory);
      }

      final destination = Directory(
        p.join(
          p.dirname(p.normalize(source.absolute.path)),
          'pr-$prNumber-readiness-${head.substring(0, 8)}',
        ),
      );
      return await _withDestination(destination, (staging) async {
        await _copyAttachments(source, staging);
        final rebound = _rebind(
          evidence,
          number: prNumber,
          head: head,
          base: base,
        );
        final context = PullRequestContext(
          repository: _repository,
          prNumber: prNumber,
          author: pr.author,
          headSha: head,
          baseSha: base,
        );
        final evaluation = await _evaluate(rebound, context, workingDirectory);
        if (refresh) {
          if (evaluation.exitStatus != 2) {
            throw _Refusal(evaluation.message);
          }
          final update = await guarded.SafePrHeadUpdate(gitRunner: _writerGit)
              .updatePrHead(
                remote: 'origin',
                branch: pr.branch,
                expectedHeadSha: pr.head,
                proposedHeadSha: head,
                writer: writer!,
                correlationId: rebound['correlation_id'] as String,
                workingDirectory: workingDirectory,
              );
          if (update.decision != guarded.PrHeadUpdateDecision.accepted) {
            throw _Refusal(
              'Guarded update ${update.failureClassification.name}: ${update.message}',
            );
          }
          pushed = true;
          final after = await _observe(prNumber, workingDirectory);
          if (after.head != head ||
              after.base != base ||
              after.author != pr.author) {
            throw const _Refusal(
              'GitHub now reports a different head, base or author.',
            );
          }
        }
        await _writeEvaluation(staging, rebound, evaluation);
        return CarryReadinessResult(
          evaluation.exitStatus,
          evaluation.message,
          destination: destination,
        );
      });
    } on _Refusal catch (error) {
      return CarryReadinessResult(
        error.exitStatus,
        _afterPush(error.message, pushed),
      );
    } on FileSystemException {
      return CarryReadinessResult(
        66,
        _afterPush('Could not read or write the evidence files.', pushed),
      );
    } on FormatException {
      return CarryReadinessResult(
        65,
        _afterPush('Invalid readiness evidence or GitHub JSON.', pushed),
      );
    } on ProcessException {
      return CarryReadinessResult(
        1,
        _afterPush('Could not start Git or GitHub CLI.', pushed),
      );
    }
  }

  static String _afterPush(String message, bool pushed) => pushed
      ? 'The guarded push succeeded. Rebind is incomplete. $message'
      : message;

  static bool _validWriter(String? writer) =>
      writer != null &&
      RegExp(r'^[A-Za-z0-9][A-Za-z0-9._:@/-]{0,127}$').hasMatch(writer);

  Future<Map<String, dynamic>> _readEvidence(Directory source) async {
    final file = File(p.join(source.path, 'readiness.json'));
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const _Refusal(
        'The source must contain a regular readiness.json file.',
        66,
      );
    }
    final evidence = decodeStrictJsonObject(await file.readAsString());
    if (evidence['schema'] != HighRiskReadinessResult.schema ||
        !const {
          HighRiskReadinessResult.schemaVersion,
          HighRiskReadinessResult.carryOverSchemaVersion,
        }.contains(evidence['schema_version']) ||
        !evidence.containsKey('evaluation') ||
        evidence['evaluation'] != null) {
      throw const _Refusal(
        'Use an unevaluated readiness input with a supported schema version.',
        65,
      );
    }
    return evidence;
  }

  Future<_ObservedPr> _observe(int number, String? directory) async {
    final pr = await _api([
      'api',
      'repos/$_repository/pulls/$number',
    ], directory);
    final head = pr['head'];
    final base = pr['base'];
    final user = pr['user'];
    if (pr['state'] != 'open' || head is! Map || base is! Map || user is! Map) {
      throw const _Refusal('GitHub must report a complete open PR.');
    }
    final headSha = head['sha'];
    final baseSha = base['sha'];
    final branch = head['ref'];
    final author = user['login'];
    final fork = head['repo'];
    final upstream = base['repo'];
    if (!_validSha(headSha) ||
        !_validSha(baseSha) ||
        branch is! String ||
        branch.isEmpty ||
        author is! String ||
        fork is! Map ||
        fork['full_name'] is! String ||
        upstream is! Map ||
        upstream['full_name'] != _repository ||
        base['ref'] != 'main') {
      throw const _Refusal(
        'GitHub returned an incomplete PR identity or a base outside main.',
      );
    }
    await _checkReviewThreads(number, headSha as String, directory);
    return _ObservedPr(
      headSha,
      baseSha as String,
      author,
      branch,
      fork['full_name'] as String,
    );
  }

  Future<void> _checkReviewThreads(
    int number,
    String head,
    String? directory,
  ) async {
    String? cursor;
    final seen = <String>{};
    do {
      final response = await _api([
        'api',
        'graphql',
        '-f',
        'query=$_threadsQuery',
        '-F',
        'number=$number',
        if (cursor != null) ...['-f', 'cursor=$cursor'],
      ], directory);
      final data = response['data'];
      final repository = data is Map ? data['repository'] : null;
      final pr = repository is Map ? repository['pullRequest'] : null;
      final threads = pr is Map ? pr['reviewThreads'] : null;
      final nodes = threads is Map ? threads['nodes'] : null;
      final page = threads is Map ? threads['pageInfo'] : null;
      if (response.containsKey('errors') ||
          pr is! Map ||
          pr['headRefOid'] != head ||
          nodes is! List ||
          page is! Map ||
          page['hasNextPage'] is! bool ||
          nodes.any((node) => node is! Map || node['isResolved'] is! bool)) {
        throw const _Refusal(
          'GitHub review threads could not be bound to the observed PR head.',
        );
      }
      if (nodes.any((node) => (node as Map)['isResolved'] == false)) {
        throw const _Refusal('GitHub reports unresolved review threads.');
      }
      final next = page['endCursor'];
      if (page['hasNextPage'] == true) {
        if (next is! String || next.isEmpty || !seen.add(next)) {
          throw const _Refusal(
            'GitHub review-thread pagination did not advance.',
          );
        }
        cursor = next;
      } else {
        cursor = null;
      }
    } while (cursor != null);
  }

  Future<Map<String, dynamic>> _api(
    List<String> args,
    String? directory,
  ) async {
    final result = await ghRunner(args, workingDirectory: directory);
    if (result.exitCode != 0) {
      throw _Refusal('GitHub API exited ${result.exitCode}.');
    }
    return decodeStrictJsonObject(result.stdout as String);
  }

  Future<void> _checkOrigin(String? directory, {required bool refresh}) async {
    final branch = await _git([
      'symbolic-ref',
      '--short',
      '-q',
      'HEAD',
    ], directory);
    if (branch != 'main') throw const _Refusal('Run from a main checkout.');
    final origin = await _git(['remote', 'get-url', 'origin'], directory);
    if (!_originUrls.contains(origin)) {
      throw const _Refusal(
        'origin must fetch from github.com/leehack/llamadart.',
      );
    }
    if (refresh) {
      final pushUrl = await _git(
        ['remote', 'get-url', '--push', '--all', 'origin'],
        directory,
        runner: _writerGit,
      );
      if (!_originUrls.contains(pushUrl)) {
        throw const _Refusal(
          'origin must have one push URL for github.com/leehack/llamadart.',
        );
      }
    }
  }

  Future<String> _fetchMain(String? directory) async {
    await _git([
      'fetch',
      '--no-tags',
      'origin',
      'refs/heads/main:refs/remotes/origin/main',
    ], directory);
    final sha = await _git([
      'rev-parse',
      'refs/remotes/origin/main',
    ], directory);
    if (!_validSha(sha)) {
      throw const _Refusal('Could not resolve the fetched origin/main.');
    }
    return sha;
  }

  Future<void> _requireMainBase(
    String base,
    String main,
    String? directory,
  ) async {
    final history = await _git(['rev-list', '--first-parent', main], directory);
    if (!const LineSplitter().convert(history).contains(base)) {
      throw const _Refusal(
        'The observed base is outside origin/main first-parent history.',
      );
    }
  }

  Future<void> _ensureHead(
    int number,
    String expected,
    String? directory,
  ) async {
    final probe = await gitRunner([
      'cat-file',
      '-t',
      expected,
    ], workingDirectory: directory);
    if (probe.exitCode == 0 && (probe.stdout as String).trim() == 'commit') {
      return;
    }
    await _git([
      'fetch',
      '--no-tags',
      'origin',
      'refs/pull/$number/head',
    ], directory);
    final fetched = await _git(['rev-parse', 'FETCH_HEAD^{commit}'], directory);
    if (fetched != expected) {
      throw const _Refusal('The PR head changed when it was fetched.');
    }
  }

  Future<String> _makeMerge(String head, String base, String? directory) async {
    final result = await gitRunner([
      'merge-tree',
      '--write-tree',
      '--name-only',
      '-z',
      '--messages',
      head,
      base,
    ], workingDirectory: directory);
    final fields = (result.stdout as String).split('\x00');
    if (result.exitCode == 1) {
      final paths = fields
          .skip(1)
          .takeWhile((path) => path.isNotEmpty)
          .map(
            (path) => jsonEncode(
              utf8.decode(latin1.encode(path), allowMalformed: true),
            ),
          );
      throw _Refusal(
        'Merge conflicts in ${paths.join(', ')}. Resolve the merge and obtain a delta audit.',
        3,
      );
    }
    if (result.exitCode != 0 || !_validSha(fields.first)) {
      throw const _Refusal(
        'Git could not build the merge tree. Git 2.38 or later is required.',
      );
    }
    final merge = await _git(
      [
        'commit-tree',
        fields.first,
        '-p',
        head,
        '-p',
        base,
        '-m',
        "Merge origin/main into PR head",
      ],
      directory,
      runner: _writerGit,
    );
    if (!_validSha(merge)) {
      throw const _Refusal('Git could not write the merge commit.');
    }
    return merge;
  }

  Future<ProcessResult> _writerGit(
    List<String> args, {
    String? workingDirectory,
  }) => writerGitRunner([
    '--no-replace-objects',
    ...args,
  ], workingDirectory: workingDirectory);

  Future<String> _git(
    List<String> args,
    String? directory, {
    guarded.GitCommandRunner? runner,
  }) async {
    final result = runner == null
        ? await gitRunner(args, workingDirectory: directory)
        : await runner(args, workingDirectory: directory);
    if (result.exitCode != 0) {
      throw _Refusal('git ${args.first} exited ${result.exitCode}.');
    }
    return (result.stdout as String).trim();
  }

  static bool _validSha(Object? value) =>
      value is String &&
      value == value.trim().toLowerCase() &&
      guarded.isValidCommitSha(value);

  static Map<String, dynamic> _rebind(
    Map<String, dynamic> evidence, {
    required int number,
    required String head,
    required String base,
  }) => {
    ...evidence,
    'schema_version': HighRiskReadinessResult.carryOverSchemaVersion,
    'expected_pr_head_sha': head,
    'current_base_sha': base,
    'correlation_id': 'r$number-audit-${head.substring(0, 8)}',
    'timestamp': DateTime.now().toUtc().toIso8601String(),
    'audit_carry_over': {'kind': 'merge-only'},
  };

  Future<HighRiskReadinessResult> _evaluate(
    Map<String, dynamic> rebound,
    PullRequestContext context,
    String? directory,
  ) => HighRiskReadinessEvaluator(
    mergeOnlyProver: MergeOnlyProof(gitRunner: gitRunner).verify,
  ).evaluate(evidence: rebound, context: context, workingDirectory: directory);

  static Future<CarryReadinessResult> _withDestination(
    Directory destination,
    Future<CarryReadinessResult> Function(Directory) action,
  ) async {
    final lock = File('${destination.path}.lock');
    try {
      await lock.create(exclusive: true);
    } on FileSystemException {
      if (await lock.exists()) {
        throw const _Refusal('A rebind for this head is already running.');
      }
      rethrow;
    }
    Directory? staging;
    try {
      if (await FileSystemEntity.type(destination.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw const _Refusal('The destination for this head already exists.');
      }
      staging = await Directory(
        destination.parent.path,
      ).createTemp('.carry-readiness-');
      final result = await action(staging);
      await staging.rename(destination.path);
      return result;
    } finally {
      if (staging != null && await staging.exists()) {
        await staging.delete(recursive: true);
      }
      await lock.delete();
    }
  }

  static Future<void> _copyAttachments(
    Directory input,
    Directory output, {
    bool root = true,
  }) async {
    const owned = {
      'readiness.json',
      'evaluation.json',
      'evaluation.exit',
      'evaluation.stderr',
    };
    await for (final item in input.list(followLinks: false)) {
      final name = p.basename(item.path);
      if (root && owned.contains(name)) continue;
      final path = p.join(output.path, name);
      if (item is File) {
        await item.copy(path);
      } else if (item is Directory) {
        await _copyAttachments(
          item,
          await Directory(path).create(),
          root: false,
        );
      } else {
        throw const _Refusal(
          'Evidence attachments must be regular files or directories.',
        );
      }
    }
  }

  static Future<void> _writeEvaluation(
    Directory staging,
    Map<String, dynamic> evidence,
    HighRiskReadinessResult evaluation,
  ) async {
    String path(String name) => p.join(staging.path, name);
    await File(path('readiness.json')).writeAsString(
      '${const JsonEncoder.withIndent('  ').convert(evidence)}\n',
    );
    await File(
      path('evaluation.json'),
    ).writeAsString('${evaluation.toFormattedJson()}\n');
    await File(
      path('evaluation.exit'),
    ).writeAsString('${evaluation.exitStatus}\n');
    await File(path('evaluation.stderr')).writeAsString('');
  }
}

class _ObservedPr {
  const _ObservedPr(
    this.head,
    this.base,
    this.author,
    this.branch,
    this.headRepository,
  );

  final String head;
  final String base;
  final String author;
  final String branch;
  final String headRepository;
}

class _Refusal implements Exception {
  const _Refusal(this.message, [this.exitStatus = 1]);

  final String message;
  final int exitStatus;
}

const _threadsQuery = r'''
query($number: Int!, $cursor: String) {
  repository(owner: "leehack", name: "llamadart") {
    pullRequest(number: $number) {
      headRefOid
      reviewThreads(first: 100, after: $cursor) {
        nodes { isResolved }
        pageInfo { hasNextPage endCursor }
      }
    }
  }
}
''';

const _usage = '''
Usage:
  carry_readiness_evidence.dart refresh --pr N --from <evidence-dir> --writer <id>
  carry_readiness_evidence.dart rebind --pr N --from <evidence-dir>
''';

Future<void> main(List<String> args) async {
  final options = <String, String>{};
  if (args.length == 1 && (args.single == '--help' || args.single == '-h')) {
    stdout.write(_usage);
    return;
  }
  for (var i = 1; i + 1 < args.length; i += 2) {
    if (!const {'--pr', '--from', '--writer'}.contains(args[i]) ||
        options.containsKey(args[i])) {
      break;
    }
    options[args[i]] = args[i + 1];
  }
  final number = int.tryParse(options['--pr'] ?? '');
  final source = options['--from'];
  if (args.length != 1 + 2 * options.length ||
      number == null ||
      source == null ||
      source.isEmpty) {
    stderr.write(_usage);
    exitCode = 64;
    return;
  }
  final result = await const CarryReadinessEvidence().run(
    command: args.first,
    prNumber: number,
    source: Directory(source),
    writer: options['--writer'],
  );
  if (result.destination case final output?) stdout.writeln(output.path);
  if (result.exitStatus == 1 || result.exitStatus >= 3) {
    stderr.writeln(result.message);
  }
  exitCode = result.exitStatus;
}
