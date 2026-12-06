#!/usr/bin/env dart

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'safe_pr_head_update.dart' show isValidCommitSha;

typedef GitCommandRunner =
    Future<ProcessResult> Function(
      List<String> args, {
      String? workingDirectory,
      List<int>? input,
    });

typedef MergeOnlyProver =
    Future<MergeOnlyProofResult> Function({
      required String auditedHead,
      required String auditedBase,
      required String head,
      required String base,
      String? workingDirectory,
    });

/// Git output is decoded losslessly so raw path and patch bytes can round trip.
Future<ProcessResult> runProofGit(
  List<String> args, {
  String? workingDirectory,
  List<int>? input,
}) async {
  final nullDevice = Platform.isWindows ? 'NUL' : '/dev/null';
  final environment = Map<String, String>.of(Platform.environment)
    ..removeWhere(
      (key, _) =>
          key == 'GIT_CONFIG' ||
          key == 'GIT_CONFIG_PARAMETERS' ||
          key == 'GIT_CONFIG_COUNT' ||
          key == 'GIT_EXTERNAL_DIFF' ||
          key == 'GIT_DIFF_OPTS',
    )
    ..addAll({
      'GIT_CONFIG_GLOBAL': nullDevice,
      'GIT_CONFIG_NOSYSTEM': '1',
      // --no-replace-objects leaves grafts, which rewrite parents the same way.
      'GIT_GRAFT_FILE': nullDevice,
    });
  final command = ['--no-replace-objects', ...args];
  if (input == null) {
    return Process.run(
      'git',
      command,
      workingDirectory: workingDirectory,
      environment: environment,
      includeParentEnvironment: false,
      stdoutEncoding: latin1,
      stderrEncoding: latin1,
    );
  }
  final process = await Process.start(
    'git',
    command,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: false,
  );
  final result = Future.wait<Object>([
    process.exitCode,
    latin1.decoder.bind(process.stdout).join(),
    latin1.decoder.bind(process.stderr).join(),
  ]);
  process.stdin.add(input);
  await process.stdin.close();
  final values = await result;
  return ProcessResult(process.pid, values[0] as int, values[1], values[2]);
}

enum MergeOnlyFailure {
  invalidInput('invalidInput'),
  shallowRepository('shallowRepository'),
  gitExecutionError('gitExecutionError'),
  parentChain('S1'),
  mergeBase('S2'),
  mainHistory('S3'),
  mergeTree('S4'),
  changedPaths('S6'),
  prPatch('S7-pr'),
  mainPatch('S7-main'),
  landedParent('L1'),
  landedTree('L2'),
  landedPatch('L3');

  const MergeOnlyFailure(this.id);

  final String id;
}

class MergeOnlyStep {
  const MergeOnlyStep({
    required this.head,
    required this.base,
    required this.mergeTree,
    required this.prPatchId,
    required this.mainPatchId,
    required this.overlapPaths,
    required this.runtimeIdentityPathsChanged,
  });

  final String head;
  final String base;
  final String mergeTree;
  final String? prPatchId;
  final String? mainPatchId;
  final List<String> overlapPaths;
  final List<String> runtimeIdentityPathsChanged;

  Map<String, Object?> toJson() => {
    'head_sha': head,
    'base_sha': base,
    'merge_tree': mergeTree,
    'pr_patch_id': prPatchId,
    'main_patch_id': mainPatchId,
    'overlap_paths': overlapPaths,
    'runtime_identity_paths_changed': runtimeIdentityPathsChanged,
  };
}

class LandedSquashProof {
  const LandedSquashProof({
    required this.head,
    required this.base,
    required this.mergeTree,
    required this.prPatchId,
  });

  final String head;
  final String base;
  final String mergeTree;
  final String? prPatchId;

  Map<String, Object?> toJson() => {
    'head_sha': head,
    'base_sha': base,
    'merge_tree': mergeTree,
    'pr_patch_id': prPatchId,
  };
}

class MergeOnlyProofResult {
  const MergeOnlyProofResult({
    required this.auditedHead,
    required this.auditedBase,
    this.failure,
    this.message,
    this.steps = const [],
    this.landed,
  });

  final String auditedHead;
  final String auditedBase;
  final MergeOnlyFailure? failure;
  final String? message;
  final List<MergeOnlyStep> steps;
  final LandedSquashProof? landed;

  bool get accepted => failure == null;

  Map<String, Object?> carryOverJson() => {
    'audited_head_sha': auditedHead,
    'audited_base_sha': auditedBase,
    'steps': [for (final step in steps) step.toJson()],
  };

  Map<String, Object?> toJson() => {
    'accepted': accepted,
    'failure': failure?.id,
    'message': message,
    ...carryOverJson(),
    if (landed case final proof?) 'landed': proof.toJson(),
  };
}

class MergeOnlyProof {
  const MergeOnlyProof({this.gitRunner = runProofGit});

  final GitCommandRunner gitRunner;
  static const _maxSteps = 20;

  Future<MergeOnlyProofResult> verify({
    required String auditedHead,
    required String auditedBase,
    required String head,
    required String base,
    String? workingDirectory,
  }) => _prove(auditedHead, auditedBase, [head, base], workingDirectory, (
    git,
  ) async {
    if (head == auditedHead) {
      _reject(MergeOnlyFailure.parentChain, 'No merge-only refresh to prove.');
    }
    final chain = <(String, String)>[];
    final parentBatch = await git.firstParentBatch(head, _maxSteps + 1);
    var cursor = head;
    while (cursor != auditedHead) {
      if (chain.length >= _maxSteps) {
        _reject(
          MergeOnlyFailure.parentChain,
          'The refresh chain exceeds $_maxSteps commits.',
        );
      }
      final parents = parentBatch[cursor] ?? await git.parents(cursor);
      if (parents.length != 2) {
        _reject(
          MergeOnlyFailure.parentChain,
          '$cursor must have exactly two parents in PR, main order.',
        );
      }
      chain.add((cursor, parents[1]));
      cursor = parents[0];
    }

    var a = auditedHead;
    var b = auditedBase;
    ({Set<String> paths, String? patch})? carriedPr;
    final steps = <MergeOnlyStep>[];
    for (final (n, m) in chain.reversed) {
      final (readMergeBases, readHistory) = await (
        _deferError(
          git.run(['merge-base', '--all', a, m], allowedExits: const {0, 1}),
        ),
        _deferError(git.text(['rev-list', '--first-parent', m])),
      ).wait;
      final mergeBases = readMergeBases();
      if (mergeBases.exitCode != 0 ||
          (mergeBases.stdout as String).trim() != b) {
        _reject(
          MergeOnlyFailure.mergeBase,
          '$a and $m must have $b as their sole merge base.',
        );
      }
      if (b == m) {
        _reject(
          MergeOnlyFailure.mainHistory,
          'The base did not advance at $n.',
        );
      }
      final history = readHistory();
      if (!const LineSplitter().convert(history).contains(b)) {
        _reject(
          MergeOnlyFailure.mainHistory,
          '$b is outside the first-parent history of $m.',
        );
      }
      if (n == head && m != base) {
        _reject(
          MergeOnlyFailure.mainHistory,
          '$m differs from the supplied base $base.',
        );
      }
      final tree = await git.requireMergeTree(
        a,
        m,
        n,
        MergeOnlyFailure.mergeTree,
      );
      final carried = carriedPr;
      final (readPrPaths, readMainPaths, readFromPr, readFromMain) = await (
        _deferError(
          carried == null ? git.changed(b, a) : Future.value(carried.paths),
        ),
        _deferError(git.changed(b, m)),
        _deferError(git.changed(a, n)),
        _deferError(git.changed(m, n)),
      ).wait;
      final prPaths = readPrPaths();
      final mainPaths = readMainPaths();
      if (!mainPaths.containsAll(readFromPr())) {
        _reject(
          MergeOnlyFailure.changedPaths,
          '$n changes paths relative to its PR parent outside the main delta.',
        );
      }
      final fromMain = readFromMain();
      if (!prPaths.containsAll(fromMain)) {
        _reject(
          MergeOnlyFailure.changedPaths,
          '$n changes paths relative to its main parent outside the PR delta.',
        );
      }
      final (
        readPrPatch,
        readNewPrPatch,
        readMainPatch,
        readNewMainPatch,
      ) = await (
        _deferError(
          carried == null ? git.patchId(b, a) : Future.value(carried.patch),
        ),
        _deferError(git.patchId(m, n)),
        _deferError(git.patchId(b, m)),
        _deferError(git.patchId(a, n)),
      ).wait;
      final prPatch = readPrPatch();
      final newPrPatch = readNewPrPatch();
      if (prPatch != newPrPatch) {
        _reject(MergeOnlyFailure.prPatch, 'The PR patch ID changed at $n.');
      }
      final mainPatch = readMainPatch();
      if (mainPatch != readNewMainPatch()) {
        _reject(MergeOnlyFailure.mainPatch, 'The main patch ID changed at $n.');
      }
      steps.add(
        MergeOnlyStep(
          head: n,
          base: m,
          mergeTree: tree,
          prPatchId: prPatch,
          mainPatchId: mainPatch,
          overlapPaths: _displayPaths(prPaths.intersection(mainPaths)),
          runtimeIdentityPathsChanged: _displayPaths(
            mainPaths.where(_isRuntimeIdentityPath),
          ),
        ),
      );
      carriedPr = (paths: fromMain, patch: newPrPatch);
      a = n;
      b = m;
    }
    return MergeOnlyProofResult(
      auditedHead: auditedHead,
      auditedBase: auditedBase,
      steps: List.unmodifiable(steps),
    );
  });

  Future<MergeOnlyProofResult> verifyLanded({
    required String auditedHead,
    required String auditedBase,
    required String landed,
    String? workingDirectory,
  }) =>
      _prove(auditedHead, auditedBase, [landed], workingDirectory, (git) async {
        final parents = await git.parents(landed);
        if (parents.length != 1) {
          _reject(
            MergeOnlyFailure.landedParent,
            '$landed must have exactly one parent.',
          );
        }
        final parent = parents.single;
        final tree = await git.requireMergeTree(
          auditedHead,
          parent,
          landed,
          MergeOnlyFailure.landedTree,
        );
        final patch = await git.patchId(auditedBase, auditedHead);
        if (patch != await git.patchId(parent, landed)) {
          _reject(
            MergeOnlyFailure.landedPatch,
            'The PR patch ID changed in the squash landing.',
          );
        }
        return MergeOnlyProofResult(
          auditedHead: auditedHead,
          auditedBase: auditedBase,
          landed: LandedSquashProof(
            head: landed,
            base: parent,
            mergeTree: tree,
            prPatchId: patch,
          ),
        );
      });

  Future<MergeOnlyProofResult> _prove(
    String auditedHead,
    String auditedBase,
    List<String> observed,
    String? directory,
    Future<MergeOnlyProofResult> Function(_ProofGit git) check,
  ) async {
    try {
      if (![auditedHead, auditedBase, ...observed].every(
        (sha) => isValidCommitSha(sha) && sha == sha.trim().toLowerCase(),
      )) {
        _reject(
          MergeOnlyFailure.invalidInput,
          'Full lowercase commit SHAs are required.',
        );
      }
      final git = _ProofGit(gitRunner, directory);
      final shallow = await git.text(['rev-parse', '--is-shallow-repository']);
      if (shallow == 'true') {
        _reject(
          MergeOnlyFailure.shallowRepository,
          'Proof requires complete Git history.',
        );
      }
      if (shallow != 'false') {
        _reject(
          MergeOnlyFailure.gitExecutionError,
          'Unexpected Git shallow-repository result.',
        );
      }
      return await check(git);
    } on _ProofRejection catch (error) {
      return MergeOnlyProofResult(
        auditedHead: auditedHead,
        auditedBase: auditedBase,
        failure: error.failure,
        message: '${error.failure.id}: ${error.message}',
      );
    } on ProcessException {
      return MergeOnlyProofResult(
        auditedHead: auditedHead,
        auditedBase: auditedBase,
        failure: MergeOnlyFailure.gitExecutionError,
        message: 'gitExecutionError: Could not run Git.',
      );
    }
  }
}

class _ProofGit {
  const _ProofGit(this.runner, this.directory);

  final GitCommandRunner runner;
  final String? directory;

  Future<ProcessResult> run(
    List<String> args, {
    List<int>? input,
    Set<int> allowedExits = const {0},
  }) async {
    final result = await runner(
      args,
      workingDirectory: directory,
      input: input,
    );
    if (!allowedExits.contains(result.exitCode)) {
      final version = args.first == 'merge-tree' && result.exitCode == 129
          ? ' Git 2.38 or later with merge-tree --write-tree is required.'
          : '';
      _reject(
        MergeOnlyFailure.gitExecutionError,
        'git ${args.first} exited ${result.exitCode}.$version',
      );
    }
    return result;
  }

  Future<String> text(List<String> args) async =>
      ((await run(args)).stdout as String).trim();

  Future<List<String>> parents(String sha) async {
    final value = await text(['show', '-s', '--format=%P', sha]);
    return value.isEmpty ? const [] : value.split(' ');
  }

  Future<Map<String, List<String>>> firstParentBatch(
    String head,
    int limit,
  ) async {
    try {
      final history = await text([
        'rev-list',
        '--first-parent',
        '--parents',
        '--max-count=$limit',
        head,
      ]);
      final parents = <String, List<String>>{};
      for (final line in const LineSplitter().convert(history)) {
        final fields = line.split(' ');
        if (!fields.every(isValidCommitSha) ||
            parents.containsKey(fields.first)) {
          return const {};
        }
        parents[fields.first] = fields.sublist(1);
      }
      if (!parents.containsKey(head)) return const {};
      // Git show can fail or emit signature text under repository-local config.
      final shown = await text([
        'show',
        '-s',
        '--no-walk=unsorted',
        '--format=%H% P',
        ...parents.keys,
      ]);
      return shown == history ? parents : const {};
    } on _ProofRejection {
      // The original walk reports the failing command and preserves S1 order.
      return const {};
    } on ProcessException {
      return const {};
    }
  }

  Future<String> requireMergeTree(
    String head,
    String base,
    String actual,
    MergeOnlyFailure failure,
  ) async {
    final merged = await run(
      ['merge-tree', '--write-tree', '--no-messages', head, base],
      allowedExits: const {0, 1},
    );
    if (merged.exitCode != 0) {
      _reject(failure, 'Git reports merge conflicts for $head and $base.');
    }
    final tree = (merged.stdout as String).trim();
    // merge-tree can write the very object rev-parse needs to read.
    if (tree != await text(['rev-parse', '$actual^{tree}'])) {
      _reject(failure, '$actual does not have the clean merge tree.');
    }
    return tree;
  }

  Future<Set<String>> changed(String from, String to) async {
    final result = await run([
      'diff',
      '--no-renames',
      '--no-ext-diff',
      '--raw',
      '-z',
      from,
      to,
    ]);
    final fields = (result.stdout as String).split('\x00');
    if (fields.length.isEven || fields.last.isNotEmpty) {
      _reject(
        MergeOnlyFailure.gitExecutionError,
        'Unexpected raw Git diff format.',
      );
    }
    return {for (var i = 1; i < fields.length; i += 2) fields[i]};
  }

  Future<String?> patchId(String from, String to) async {
    final diff = await run([
      'diff',
      '--no-renames',
      '--no-ext-diff',
      '--no-textconv',
      '--full-index',
      '--no-color',
      '--diff-algorithm=myers',
      '--unified=3',
      '--src-prefix=a/',
      '--dst-prefix=b/',
      from,
      to,
    ]);
    final patch = await run([
      'patch-id',
      '--stable',
    ], input: latin1.encode(diff.stdout as String));
    final output = (patch.stdout as String).trim();
    if (output.isEmpty && (diff.stdout as String).isEmpty) return null;
    final id = output.split(' ').first;
    if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(id)) {
      _reject(
        MergeOnlyFailure.gitExecutionError,
        'Unexpected Git patch-id output.',
      );
    }
    return id;
  }
}

// Wait for concurrent Git calls to settle, then surface errors in proof order.
Future<T Function()> _deferError<T>(Future<T> result) async {
  try {
    final value = await result;
    return () => value;
  } catch (error, stack) {
    return () => Error.throwWithStackTrace(error, stack);
  }
}

class _ProofRejection implements Exception {
  const _ProofRejection(this.failure, this.message);
  final MergeOnlyFailure failure;
  final String message;
}

Never _reject(MergeOnlyFailure failure, String message) =>
    throw _ProofRejection(failure, message);

bool _isRuntimeIdentityPath(String path) =>
    path.startsWith('hook/') ||
    path.startsWith('lib/src/hook/') ||
    path == 'pubspec.lock' ||
    path == '.flutter-version' ||
    path == 'scripts/fetch_webgpu_bridge_assets.sh';

List<String> _displayPaths(Iterable<String> paths) =>
    paths
        .map((path) => utf8.decode(latin1.encode(path), allowMalformed: true))
        .toList()
      ..sort();

Future<void> main(List<String> args) async {
  final values = <String, String>{};
  const options = {
    '--audited-head',
    '--audited-base',
    '--head',
    '--base',
    '--landed',
  };
  for (var index = 0; index + 1 < args.length; index += 2) {
    if (!options.contains(args[index]) || values.containsKey(args[index])) {
      break;
    }
    values[args[index]] = args[index + 1];
  }
  final auditedHead = values['--audited-head'];
  final auditedBase = values['--audited-base'];
  final head = values['--head'];
  final base = values['--base'];
  final landed = values['--landed'];
  if (values.length * 2 != args.length ||
      auditedHead == null ||
      auditedBase == null ||
      (landed == null
          ? head == null || base == null
          : head != null || base != null)) {
    stderr.writeln(
      'Usage: merge_only_proof.dart --audited-head A --audited-base B (--head N --base M | --landed L)',
    );
    exitCode = 64;
    return;
  }
  const proof = MergeOnlyProof();
  final result = landed == null
      ? await proof.verify(
          auditedHead: auditedHead,
          auditedBase: auditedBase,
          head: head!,
          base: base!,
        )
      : await proof.verifyLanded(
          auditedHead: auditedHead,
          auditedBase: auditedBase,
          landed: landed,
        );
  stdout.writeln(const JsonEncoder.withIndent('  ').convert(result.toJson()));
  exitCode = result.accepted ? 0 : 1;
}
