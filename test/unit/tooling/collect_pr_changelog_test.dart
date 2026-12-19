@TestOn('vm')
@Timeout(Duration(minutes: 2))
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../../tool/release/collect_pr_changelog.dart';
import '../../../tool/release/pr_changelog.dart';
import '../../../tool/testing/check_released_changelog_sections.dart' as policy;
import '../../support/dart_script_snapshot.dart';

const _root = 'CHANGELOG.md';
const _docs = 'website/docs/changelog/recent-releases.md';
const _archive = 'doc/changelog_archive.md';
const _marker = 'tool/release/changelog_pr_cutover.json';
const _resolutions = 'tool/release/pr_resolutions';
const _collector = 'tool/release/collect_pr_changelog.dart';
const _rootIntro = '# Notes\n\n[Archive](doc/changelog_archive.md)\n\n';
const _docsIntro =
    '---\ntitle: Releases\n---\n\n[All releases](CHANGELOG.md)\n\n';
const _oldRelease =
    '## 0.20.2\n\n- Older note,  with spacing.\n\n'
    '## 0.19.3\n\n- Previous minor.\n\n';
const _defaultClaim =
    '- Keep the default WebGPU bridge assets at `v9.9.86` (unchanged from 0.20.2).';
const _baseline =
    'Runtime baseline: native llama.cpp `v1.0.0-2` and Web use upstream '
    '`v1.0.0@1111111111111111111111111111111111111111`; native LiteRT-LM uses '
    '`v0.19.1-5` and stable-diffusion uses `v0.4.0`. Web LiteRT-LM uses '
    '`@litert-lm/core@0.19.0`. Manifest SHA-256: '
    '`2222222222222222222222222222222222222222222222222222222222222222`.';

const _identity = {
  'GIT_AUTHOR_NAME': 'Release fixture',
  'GIT_AUTHOR_EMAIL': 'fixture@example.invalid',
  'GIT_COMMITTER_NAME': 'Release fixture',
  'GIT_COMMITTER_EMAIL': 'fixture@example.invalid',
};
const _coauthorBlock = '---------\n\nCo-authored-by: A <a@example.invalid>';
const _signoff = 'Signed-off-by: B <b@example.invalid>';

late final _Repo _seedRepo;
late final _Repo _minorSeedRepo;
late final String _collectorSnapshot;

String _fixtureBridgeDefault(String tag) =>
    r'ASSETS_TAG="${WEBGPU_BRIDGE_ASSETS_TAG:-'
    '$tag'
    r'}"';

class _Repo {
  _Repo(
    this.dir, {
    String? legacyRoot,
    String? legacyDocs,
    String previous = '0.20.2',
    String history = _oldRelease,
    String activationSection = 'N/A: Enables maintainer tooling.',
    String? taggedVersion,
  }) : from = 'v$previous' {
    final template = dir.createTempSync('empty-template-');
    try {
      git(['init', '-b', 'main', '--template=${template.path}']);
    } finally {
      template.deleteSync();
    }
    file('.git/config').writeAsStringSync('''
[core]
  autocrlf = false
  fsync = none
[gc]
  auto = 0
''', mode: FileMode.append);
    commit('Previous release', {
      'pubspec.yaml':
          'name: llamadart\nversion: ${taggedVersion ?? previous}\n',
      _root: '$_rootIntro$history',
      _docs: '$_docsIntro$history',
      _archive: '# Archive\n\n## 0.8.0\n\n- Archived.\n',
      'scripts/fetch_webgpu_bridge_assets.sh': _fixtureBridgeDefault('v9.9.86'),
      'tool/testing/check_webgpu_bridge_tag.dart': '''
const String bridgeLlamaCppTag = 'v1.0.0';
const String bridgeLlamaCppCommit = '1111111111111111111111111111111111111111';
''',
      'lib/src/hook/native_release_pins.dart': '''
const llamaCppTag = 'v1.0.0-2';
const liteRtLmReleaseTag = 'v0.19.1-5';
const stableDiffusionReleaseTag = 'v0.4.0';
''',
      'lib/src/web_setup/web_bridge_setup.dart': '''
const String webBridgeManifestSha256 =
    '2222222222222222222222222222222222222222222222222222222222222222';
''',
      'example/chat_app/web/index.html':
          'https://cdn.jsdelivr.net/npm/@litert-lm/core@0.19.0/+esm',
    });
    git(['tag', '-a', from, '-m', 'Annotated release']);
    boundary = commit('Last legacy main change', {
      _root: '$_rootIntro## Unreleased\n\n${legacyRoot ?? ''}$history',
      _docs:
          '$_docsIntro## Unreleased\n\n${legacyDocs ?? legacyRoot ?? ''}$history',
    });
    activation = commit(
      'Activate changelog collection (#1)\n\n## Changelog\n$activationSection',
      {
        _marker: jsonEncode({'commit': boundary, 'tag': from}),
        _root: '$_rootIntro$history',
        _docs: '$_docsIntro$history',
      },
    );
  }

  _Repo.copyFrom(this.dir, _Repo seed)
    : from = seed.from,
      boundary = seed.boundary,
      activation = seed.activation {
    for (final entry in seed.dir.listSync(
      recursive: true,
      followLinks: false,
    )) {
      final destination =
          '${dir.path}${entry.path.substring(seed.dir.path.length)}';
      switch (entry) {
        case Directory():
          Directory(destination).createSync(recursive: true);
        case File():
          File(destination).parent.createSync(recursive: true);
          entry.copySync(destination);
        default:
          throw StateError('Unexpected fixture entry: ${entry.path}');
      }
    }
  }

  static final _commitSha = RegExp(r'^[0-9a-f]{40}$');
  final Directory dir;
  final String from;
  late final String boundary;
  late final String activation;

  String get head {
    var head = file('.git/HEAD').readAsStringSync().trim();
    if (head.startsWith('ref: ')) {
      final ref = file('.git/${head.substring(5)}');
      if (ref.existsSync()) head = ref.readAsStringSync().trim();
    }
    return _commitSha.hasMatch(head) ? head : git(['rev-parse', 'HEAD']).trim();
  }

  File file(String path) => File('${dir.path}/$path');
  void write(String path, String contents) {
    file(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(contents);
  }

  String git(List<String> args) {
    final result = Process.runSync(
      'git',
      args,
      workingDirectory: dir.path,
      environment: _identity,
    );
    if (result.exitCode != 0) {
      throw StateError('git ${args.join(' ')}: ${result.stderr}');
    }
    return result.stdout as String;
  }

  String commit(String message, [Map<String, String> changes = const {}]) {
    changes.forEach(write);
    git(['add', '-A']);
    git(['commit', '--allow-empty', '-m', message]);
    return head;
  }

  String pr(
    int number,
    String section, [
    Map<String, String> changes = const {},
  ]) => commit('Change (#$number)\n\n## Changelog\n$section', changes);

  List<String> args({
    String version = '0.20.3',
    String? through,
    String? from,
    String? baseRef,
    bool write = false,
    String? curated,
    String? verify,
    String? candidate,
    String? review,
  }) => [
    '--version',
    version,
    '--from',
    from ?? this.from,
    '--through',
    through ?? head,
    if (baseRef != null) ...['--base-ref', baseRef],
    if (write) '--write',
    if (curated != null) ...['--curated', curated],
    if (verify != null) ...['--verify-input', verify],
    if (candidate != null) ...['--candidate', candidate],
    if (review != null) ...['--review', review],
  ];

  Future<ProcessResult> cli(List<String> args) => Process.run(
    Platform.resolvedExecutable,
    [_collectorSnapshot, ...args],
    workingDirectory: dir.path,
    environment: const {'GH_HOST': 'github.com'},
  );
}

_Repo _repo() => _Repo.copyFrom(_repoDirectory(), _seedRepo);

_Repo _minorRepo({String version = '0.21.0'}) => version == '0.21.0'
    ? _Repo.copyFrom(_repoDirectory(), _minorSeedRepo)
    : _addMinorRelease(_repo(), version);

_Repo _addMinorRelease(_Repo repo, String version) {
  final history = '## $version\n\n- Minor release.\n\n$_oldRelease';
  repo.pr(2, 'N/A: Minor release.', {
    'pubspec.yaml': 'name: llamadart\nversion: $version\n',
    _root: '$_rootIntro$history',
    _docs: '$_docsIntro$history',
  });
  repo.git(['tag', 'v$version']);
  return repo;
}

Directory _repoDirectory() {
  final dir = Directory.systemTemp.createTempSync('clpre-changelog-git-');
  addTearDown(() => dir.deleteSync(recursive: true));
  return dir;
}

_Repo _customRepo({
  String? legacyRoot,
  String? legacyDocs,
  String previous = '0.20.2',
  String history = _oldRelease,
  String activationSection = 'N/A: Enables maintainer tooling.',
  String? taggedVersion,
}) => _Repo(
  _repoDirectory(),
  legacyRoot: legacyRoot,
  legacyDocs: legacyDocs,
  previous: previous,
  history: history,
  activationSection: activationSection,
  taggedVersion: taggedVersion,
);

String _draft(String stdout) => stdout.substring(stdout.indexOf('## 0.20.3\n'));

String _receiptBlock(String output) => RegExp(
  r'^## Release notes input\n\nPrevious-tag: [^\n]+\nThrough: [a-f0-9]{40}\nInput-SHA256: [a-f0-9]{64}\n',
  multiLine: true,
).firstMatch(output)!.group(0)!;

Matcher _formatError(String message) => isA<FormatException>().having(
  (e) => e.message,
  'message',
  contains(message),
);

String _changelogFixture(String name) =>
    File('test/fixtures/release_prep/$name.txt').readAsStringSync();

Map<String, Object?> _ledgerRow(String output, int number) => output
    .split('\n')
    .where((line) => line.startsWith('{'))
    .map((line) => jsonDecode(line) as Map<String, Object?>)
    .singleWhere((row) => row['pr'] == number);

String _resolutionRecord(
  String sha,
  String digest, {
  int pr = 42,
  String version = '0.20.3',
}) =>
    '${jsonEncode({'version': version, 'sha': sha, 'pr': pr, 'sectionSha256': digest})}\n';

Future<String> _resolutionDigest(_Repo repo, String body) async {
  final input = repo.file('.git/resolution-body.md')..writeAsStringSync(body);
  return (await _collect(repo, ['--section-sha256', input.path])).trim();
}

void _verifySeedOnTearDown(_Repo seed) {
  final seedRefs = seed.git(['show-ref', '--head']);
  addTearDown(() {
    expect(seed.git(['show-ref', '--head']), seedRefs, reason: 'Seed refs');
    expect(seed.git(['status', '--porcelain']), isEmpty, reason: 'Seed status');
  });
}

void main() {
  setUpAll(() async {
    _seedRepo = _Repo(_repoDirectory());
    _verifySeedOnTearDown(_seedRepo);
    _minorSeedRepo = _addMinorRelease(_repo(), '0.21.0');
    _verifySeedOnTearDown(_minorSeedRepo);
    final probe = _repo();
    expect(probe.head, probe.git(['rev-parse', 'HEAD']).trim());
    probe.git(['pack-refs', '--all']);
    expect(probe.head, probe.git(['rev-parse', 'HEAD']).trim());
    probe.git(['checkout', '--detach', 'HEAD']);
    expect(probe.head, probe.git(['rev-parse', 'HEAD']).trim());
    _collectorSnapshot = await compileDartScript(_collector);
  });

  group('reviewed PR resolution', () {
    const body = '## Changelog\nN/A: Package maintenance.';
    late _Repo repo;
    late String commit;
    late String path;
    late String digest;

    setUp(() async {
      repo = _repo();
      commit = repo.commit('Prepare the companion package');
      path = '$_resolutions/$commit.json';
      digest = await _resolutionDigest(repo, body);
    });

    for (final (section, disposition) in [
      ('N/A: Package maintenance.', 'n/a'),
      ('- Keep the resolved core note.', 'included'),
    ]) {
      test('collects $disposition notes and verifies the receipt', () async {
        final authored = '## Changelog\n$section';
        final expectedDigest = await _resolutionDigest(repo, authored);
        final through = repo.pr(43, 'N/A: Reviews the resolution.', {
          path: _resolutionRecord(commit, expectedDigest),
        });
        final pull = _pull(42, commit, body: authored);
        final responses = <String, Object?>{
          'commits/$commit/pulls': [
            [pull],
          ],
          'pulls/42': {...pull, 'commits': 1},
        };
        final calls = <String>[];
        final output = await _collect(
          repo,
          repo.args(write: true),
          responses,
          calls,
        );
        expect(calls, ['commits/$commit/pulls', 'pulls/42']);
        expect(_ledgerRow(output, 42), {
          'sha': commit,
          'pr': 42,
          'source': 'api',
          'disposition': disposition,
          'resolution': path,
          'sectionSha256': expectedDigest,
          if (disposition == 'n/a')
            'reason': 'Package maintenance.'
          else
            'bullets': [
              {'target': 'core', 'text': 'Keep the resolved core note.'},
            ],
        });
        for (final changelog in [_root, _docs]) {
          final notes = repo.file(changelog).readAsStringSync();
          expect(notes, contains('## 0.20.3\n'));
          expect(notes, isNot(contains('Package maintenance.')));
          if (disposition == 'included') expect(notes, contains('$section\n'));
        }

        final receipt = repo.file('.git/resolution-receipt.md')
          ..writeAsStringSync(_receiptBlock(output));
        repo.write(path, 'Uncommitted edit.\n');
        expect(
          await _collect(repo, repo.args(verify: receipt.path), responses),
          contains('Release notes input verified.'),
        );
        expect(_receiptBlock(output), contains('Through: $through\n'));
      });
    }

    test('ignores old resolutions outside the new release window', () async {
      repo.pr(43, 'N/A: Reviews the resolution.', {
        path: _resolutionRecord(commit, digest),
      });
      repo.commit('Release 0.20.3', {
        'pubspec.yaml': 'name: llamadart\nversion: 0.20.3\n',
        _root: '$_rootIntro## 0.20.3\n\n- Released.\n\n$_oldRelease',
        _docs: '$_docsIntro## 0.20.3\n\n- Released.\n\n$_oldRelease',
      });
      repo.git(['tag', '-a', 'v0.20.3', '-m', 'Next release']);
      repo.pr(44, '- New release note.');
      final output = await _collect(
        repo,
        repo.args(version: '0.20.4', from: 'v0.20.3'),
      );
      expect(output, contains('- New release note.'));
      expect(output, isNot(contains(path)));
    });

    test('ignores working-tree, staged and newer commit records', () async {
      repo.write(path, _resolutionRecord(commit, digest));
      final calls = <String>[];
      Future<void> check() => expectLater(
        _collect(repo, repo.args(through: commit), {}, calls),
        throwsA(_formatError('missing final PR number in commit subject')),
      );
      await check();
      repo.git(['add', path]);
      await check();
      repo.pr(43, 'N/A: Reviews the resolution.');
      await check();
      expect(calls, isEmpty);
    });

    test('keeps the anchored subject PR ahead of a resolution', () async {
      final repo = _repo();
      final numbered = repo.pr(4, '- Keep the landed note.');
      final path = '$_resolutions/$numbered.json';
      repo.pr(43, 'N/A: Reviews the resolution.', {
        path: _resolutionRecord(numbered, digest, pr: 99),
      });
      final output = await _collect(repo, repo.args());
      expect(_ledgerRow(output, 4)['source'], 'git');
      expect(output, isNot(contains(path)));
    });

    test('uses the anchored subject PR on the API path', () async {
      final repo = _repo();
      final numbered = repo.commit('Keep the authored note (#4)');
      final path = '$_resolutions/$numbered.json';
      repo.pr(43, 'N/A: Reviews the resolution.', {
        path: _resolutionRecord(numbered, digest, pr: 9),
      });
      final pull = _pull(4, numbered, body: '## Changelog\n- Authored note.');
      final calls = <String>[];
      final output = await _collect(repo, repo.args(), {
        'commits/$numbered/pulls': [
          [pull],
        ],
        'pulls/4': pull,
      }, calls);
      expect(calls, ['commits/$numbered/pulls', 'pulls/4']);
      expect(_ledgerRow(output, 4)['source'], 'api');
      expect(output, contains('- Authored note.'));
      expect(output, isNot(contains(path)));
    });

    test('rejects a resolution for an unnumbered landed changelog', () async {
      final repo = _repo();
      final landed = repo.commit(
        'Prepare the companion package\n\n## Changelog\n- Landed note.',
      );
      repo.pr(43, 'N/A: Reviews the resolution.', {
        '$_resolutions/$landed.json': _resolutionRecord(landed, digest),
      });
      final pull = _pull(42, landed, body: body);
      final calls = <String>[];
      await expectLater(
        _collect(repo, repo.args(), {
          'commits/$landed/pulls': [
            [pull],
          ],
          'pulls/42': {...pull, 'commits': 1},
        }, calls),
        throwsA(
          _formatError('PR resolution cannot replace a landed Changelog'),
        ),
      );
      expect(calls, isEmpty);
    });

    for (final (kind, message) in [
      ('wrong version', 'PR resolution version 0.20.4 does not match 0.20.3'),
      ('wrong SHA', 'invalid canonical PR resolution record'),
      ('extra key', 'invalid canonical PR resolution record'),
      ('duplicate key', 'invalid canonical PR resolution record'),
      ('whitespace', 'invalid canonical PR resolution record'),
      ('invalid JSON', 'invalid PR resolution JSON'),
      ('executable', 'must be a regular non-executable file'),
      ('symlink', 'must be a regular non-executable file'),
    ]) {
      test('rejects a record with $kind', () async {
        final valid = _resolutionRecord(commit, digest);
        final source = switch (kind) {
          'wrong version' => _resolutionRecord(
            commit,
            digest,
            version: '0.20.4',
          ),
          'wrong SHA' => _resolutionRecord(repo.activation, digest),
          'extra key' => valid.replaceFirst('{', '{"extra":0,'),
          'duplicate key' => valid.replaceFirst('{', '{"pr":42,'),
          'whitespace' => ' $valid',
          'invalid JSON' => '{\n',
          _ => valid,
        };
        repo.write(path, source);
        if (kind == 'executable') {
          repo.git(['add', '--chmod=+x', path]);
          repo.git(['commit', '-m', 'Add executable resolution (#43)']);
        } else {
          if (kind == 'symlink') {
            repo.file(path).deleteSync();
            Link(repo.file(path).path).createSync('elsewhere.json');
          }
          repo.pr(43, 'N/A: Fixture resolution.');
        }
        await expectLater(
          _collect(repo, repo.args()),
          throwsA(_formatError(message)),
        );
      });
    }

    for (final (kind, message) in [
      ('missing association', 'no matching merged main PR association'),
      ('wrong PR', 'no matching merged main PR association'),
      ('wrong merge SHA', 'PR association has the wrong merge commit'),
      ('ambiguous associations', 'ambiguous merged main PR associations'),
      ('unmerged detail', 'PR detail conflicts'),
      ('foreign repo detail', 'PR detail conflicts'),
      ('non-main detail', 'PR detail conflicts'),
      ('multiple commits', 'resolved PR must contain exactly one commit'),
      ('missing commit count', 'resolved PR must contain exactly one commit'),
      (
        'non-integer commit count',
        'resolved PR must contain exactly one commit',
      ),
      (
        'edited body',
        'Changelog digest conflicts with the reviewed resolution',
      ),
    ]) {
      test('rejects GitHub evidence with $kind', () async {
        repo.pr(43, 'N/A: Reviews the resolution.', {
          path: _resolutionRecord(commit, digest),
        });
        final pull = _pull(42, commit, body: body);
        final associations = switch (kind) {
          'missing association' => [],
          'wrong PR' => [_pull(44, commit)],
          'wrong merge SHA' => [_pull(42, repo.activation)],
          'ambiguous associations' => [pull, _pull(44, commit)],
          _ => [pull],
        };
        final detail = _pull(
          42,
          commit,
          body: kind == 'edited body' ? '## Changelog\n- Edited.' : body,
          merged: kind != 'unmerged detail',
          repository: kind == 'foreign repo detail'
              ? 'fork/llamadart'
              : 'leehack/llamadart',
          branch: kind == 'non-main detail' ? 'other' : 'main',
        );
        await expectLater(
          _collect(repo, repo.args(), {
            'commits/$commit/pulls': [associations],
            'pulls/42': {
              ...detail,
              if (kind != 'missing commit count')
                'commits': switch (kind) {
                  'multiple commits' => 2,
                  'non-integer commit count' => 1.0,
                  _ => 1,
                },
            },
          }),
          throwsA(_formatError(message)),
        );
      });
    }

    test('rejects a shared batch association before reading details', () async {
      final previous = repo.pr(44, '- Keep the constituent note.');
      final batch = repo.commit('Land the batch tip');
      repo.pr(43, 'N/A: Reviews the resolution.', {
        '$_resolutions/$batch.json': _resolutionRecord(batch, digest),
      });
      final pull = _pull(42, batch, body: body);
      final calls = <String>[];
      await expectLater(
        _collect(repo, repo.args(), {
          'commits/$batch/pulls': [
            [pull],
          ],
          'commits/$previous/pulls': [
            [pull],
          ],
          'pulls/42': {...pull, 'commits': 1},
        }, calls),
        throwsA(_formatError('shared batch association')),
      );
      expect(calls, ['commits/$batch/pulls', 'commits/$previous/pulls']);
    });
  });

  test('pins the committed PR #2180 resolution', () {
    const sha = '48af8ec5bc294620bd63a1e1818f6c6593afb5d3';
    const digest =
        'c99db03b6bdb4ef1bc771c35d31d2c766d52dd77f21fe94896266271ceb0a14e';
    final source = File('$_resolutions/$sha.json').readAsStringSync();
    expect(
      source,
      '{"version":"0.20.7","sha":"$sha","pr":2180,"sectionSha256":"$digest"}\n',
    );
    expect(jsonDecode(source), {
      'version': '0.20.7',
      'sha': sha,
      'pr': 2180,
      'sectionSha256': digest,
    });
  });

  for (final (wide, skipped, badInverse, failure, ambiguous, baseRef) in [
    (false, 0, false, null, false, 'main'),
    (false, 0, false, null, false, 'release/0.20.x'),
    (
      false,
      0,
      false,
      'Recovery version 0.20.3 does not match the patch base develop.',
      false,
      'develop',
    ),
    (
      false,
      0,
      false,
      'does not identify the same-repository release/0.20.x prep',
      false,
      'release/0.20.x',
    ),
    (false, 0, false, null, true, 'main'),
    (true, 0, false, 'prove one main commit', false, 'main'),
    (false, 3, false, 'prove one main commit', false, 'main'),
    (true, 3, false, 'prove one main commit', false, 'main'),
    (false, 0, true, 'exactly invert', false, 'main'),
    (false, 0, false, 'read failed', false, 'main'),
    (false, 0, false, 'missing final PR', false, 'main'),
  ]) {
    test(
      'collector recovery wide=$wide priorRows=$skipped inverse=${!badInverse} result=$failure ambiguous=$ambiguous base=$baseRef',
      () async {
        final repo = _repo();
        if (baseRef != 'main') repo.git(['switch', '-c', baseRef]);
        final original = repo.head;
        for (var index = 0; index < skipped - 1; index++) {
          repo.pr(30 + index, '- Keep main row $index.', {
            'extra$index.txt': 'extra',
          });
        }
        final before = repo.pr(41, '- Keep the ordinary change.', {
          'ordinary.txt': 'kept',
        });
        final prep = repo.commit(
          ambiguous
              ? 'Prepare release (#42)\n\n${_changelogFixture('landed_changelog_dash')}'
              : 'Prep with edited subject\n\n## Release notes input\n\nThrough: invalid',
          {
            'pubspec.yaml': 'name: llamadart\nversion: 0.20.3\n',
            _root: '$_rootIntro## 0.20.3\n\n- Attempt.\n\n$_oldRelease',
            _docs: '$_docsIntro## 0.20.3\n\n- Attempt.\n\n$_oldRelease',
          },
        );
        if (failure == 'missing final PR') {
          repo.commit('Unresolved ordinary main commit');
        } else {
          repo.pr(43, '- Keep the intervening change.');
        }
        final restored = wide ? original : before;
        repo.git(['revert', '--no-commit', prep]);
        if (wide) {
          repo.git([
            'rm',
            'ordinary.txt',
            for (var i = 0; i < skipped - 1; i++) 'extra$i.txt',
          ]);
        }
        final recovery = repo.pr(44, 'N/A: Restores the unpublished prep.', {
          'tool/release/recoveries/$prep.json':
              '{"version":"0.20.3","prep":"$prep","before":"$restored","pr":42}\n',
          if (badInverse) 'extra-change': 'unexpected',
        });
        Future<String> collect(
          String body, {
          required bool write,
        }) => runPrChangelogCollector(
          repo.args(write: write, baseRef: baseRef == 'main' ? null : baseRef),
          directory: repo.dir,
          lookup: (endpoint, {required paginate}) async {
            if (endpoint == 'repos/leehack/llamadart/pulls/42') {
              return {
                'number': 42,
                'merged': true,
                'merge_commit_sha': prep,
                'base': {
                  'ref': failure?.startsWith('does not identify') == true
                      ? 'main'
                      : baseRef,
                  'sha': original,
                  'repo': {'full_name': 'leehack/llamadart'},
                },
                'head': {
                  'ref': 'release/prep-0.20.3',
                  'repo': {'full_name': 'leehack/llamadart'},
                },
                'body': body,
              };
            }
            if (endpoint.startsWith('repos/leehack/llamadart/activity?')) {
              if (failure == 'read failed') {
                throw const FormatException('GitHub read failed.');
              }
              final encodedRef = Uri.encodeQueryComponent(
                'refs/heads/$baseRef',
              );
              expect(
                endpoint,
                'repos/leehack/llamadart/activity?ref=$encodedRef&activity_type=pr_merge&per_page=100',
              );
              expect(paginate, isTrue);
              return [
                [
                  {
                    'id': 50596625102,
                    'ref': 'refs/heads/$baseRef',
                    'activity_type': 'pr_merge',
                    'before': skipped == 0 ? before : original,
                    'after': prep,
                  },
                ],
              ];
            }
            fail('Unexpected lookup: $endpoint');
          },
        );
        final work = collect(
          '## Changelog\n- Never substitute this mutable text.',
          write: true,
        );
        if (failure != null) {
          await expectLater(work, throwsA(_formatError(failure)));
          expect(repo.git(['status', '--porcelain']), isEmpty);
        } else {
          final output = await work;
          expect(
            output,
            contains(
              jsonEncode({
                'sha': prep,
                'pr': 42,
                'source': 'recovery',
                'disposition': 'recovered-prep',
                'recovery': recovery,
              }),
            ),
          );
          expect(output, contains('- Keep the ordinary change.'));
          expect(output, contains('- Keep the intervening change.'));
          expect(output, contains('Through: $recovery'));
          expect(output, isNot(contains('Never substitute')));
          if (ambiguous) {
            expect(output, isNot(contains('ambiguous landed Changelog')));
            final replay = await collect(
              '## Changelog\nN/A: Edited after merge.',
              write: false,
            );
            expect(replay, output);
          }
        }
      },
    );
  }

  test('minor writer imports tagged patch bytes and binds late tags', () async {
    final repo = _minorRepo(version: '1.0.0');
    final through = repo.pr(3, '- Main change.');
    repo.git(['switch', '-c', 'release/1.0.x', 'v1.0.0']);

    String patch(int number, String path) =>
        '## 1.0.$number\n\n'
        "- Keep ${path == _root ? 'the ' : ''}default WebGPU bridge assets at "
        '`v9.9.86` (unchanged from 1.0.0).\n'
        '- Published café note $number.  \n\n';

    String commitPatch(int number) {
      final version = '1.0.$number';
      return repo.pr(3 + number, 'N/A: Patch prep.', {
        'pubspec.yaml': 'name: llamadart\nversion: $version\n',
        for (final path in [_root, _docs])
          path: repo
              .git(['show', 'v1.0.0:$path'])
              .replaceFirst('## 1.0.0\n', '${patch(number, path)}## 1.0.0\n'),
      });
    }

    final first = commitPatch(1);
    repo.git(['tag', '-a', 'v1.0.1', first, '-m', 'First patch']);
    final second = commitPatch(2);
    repo.git(['switch', 'main']);
    final args = repo.args(version: '1.1.0', from: 'v1.0.0', through: through);
    final oldReceipt = repo.file('.git/pr3b-receipt.md')
      ..writeAsStringSync(_receiptBlock(await _collect(repo, args)));
    expect(
      await _collect(repo, [...args, '--verify-input', oldReceipt.path]),
      contains('Release notes input verified.'),
    );

    repo.git(['tag', 'v1.0.2', second]);
    final output = await _collect(repo, [...args, '--write']);
    for (final path in [_root, _docs]) {
      final text = repo.file(path).readAsStringSync();
      final headings = RegExp(
        r'^## (\S+)$',
        multiLine: true,
      ).allMatches(text).map((match) => match[1]);
      expect(headings.take(4), ['1.1.0', '1.0.2', '1.0.1', '1.0.0']);
      expect(text, contains('${patch(2, path)}${patch(1, path)}## 1.0.0\n'));
    }
    expect(
      output.split('\n').where((line) => line.contains('"source":"patch-tag"')),
      [
        jsonEncode({'sha': second, 'source': 'patch-tag', 'tag': 'v1.0.2'}),
        jsonEncode({'sha': first, 'source': 'patch-tag', 'tag': 'v1.0.1'}),
      ],
    );
    await expectLater(
      _collect(repo, [...args, '--verify-input', oldReceipt.path]),
      throwsA(_formatError('Input-SHA256')),
    );
    final freshReceipt = repo.file('.git/pr3b-receipt.md')
      ..writeAsStringSync(_receiptBlock(output));
    expect(
      await _collect(repo, [...args, '--verify-input', freshReceipt.path]),
      contains('Release notes input verified.'),
    );
  });

  test('imported patch bytes count toward the root archive boundary', () async {
    final minor = '## 1.0.0\n\n- ${'x' * (256 * 1024 - 4096)}.\n\n';
    final patch = '## 1.0.1\n\n- ${'y' * 5000}.\n\n';
    final repo = _customRepo(previous: '1.0.0', history: minor);
    const rootPreamble = 'Releases before 1.0.0 are in the archive.\n\n';
    const archivePreamble =
        'Releases of `llamadart` before 1.0.0, moved verbatim from root.\n\n';
    const oldArchive = '## 0.8.0\n\n- Archived.\n';
    final through = repo.pr(2, '- Main change.', {
      _root: '$rootPreamble$minor',
      _archive: '$archivePreamble$oldArchive',
    });
    repo.git(['switch', '-c', 'release/1.0.x', 'v1.0.0']);
    repo.pr(3, 'N/A: Patch prep.', {
      'pubspec.yaml': 'name: llamadart\nversion: 1.0.1\n',
      _root: '$rootPreamble$patch',
      _docs: '$_docsIntro$patch$minor',
      _archive: '$archivePreamble$minor$oldArchive',
    });
    repo.git(['tag', 'v1.0.1']);
    repo.git(['switch', 'main']);

    await _collect(
      repo,
      repo.args(version: '1.1.0', from: 'v1.0.0', write: true),
    );
    final candidate = repo.commit('Minor prep', {
      'pubspec.yaml': 'name: llamadart\nversion: 1.1.0\n',
    });
    final root = repo.file(_root).readAsStringSync();
    expect(root, startsWith(rootPreamble.replaceFirst('1.0.0', '1.0.1')));
    expect(root, endsWith(patch));
    expect(
      repo.file(_archive).readAsStringSync(),
      archivePreamble.replaceFirst('1.0.0', '1.0.1') + minor + oldArchive,
    );
    expect(policy.checkReleasePrepTrees(repo.dir, through, candidate), isEmpty);
  });

  for (final (label, tagVersion, fork, subject, path, accepted) in [
    (
      'off-chain patch cut',
      '0.21.1',
      'v0.21.0',
      '0.21.1',
      'website/versioned_docs/version-0.21.1/guide.md',
      true,
    ),
    ('wrong fork', '0.21.1', 'main', '0.21.1', 'website/versions.json', false),
    (
      'wrong fork before the minor',
      '0.21.1',
      'before-minor',
      '0.21.1',
      'website/versions.json',
      false,
    ),
    (
      'off-chain minor tag',
      '0.22.0',
      'v0.21.0',
      '0.22.0',
      'website/versions.json',
      false,
    ),
    (
      'unknown tag',
      '0.21.1',
      'v0.21.0',
      '0.21.2',
      'website/versions.json',
      false,
    ),
    ('unexpected path', '0.21.1', 'v0.21.0', '0.21.1', 'tool/edit.dart', false),
    (
      'non-docs commit',
      '0.21.1',
      'v0.21.0',
      null,
      'website/versions.json',
      false,
    ),
  ]) {
    test('generated docs on main: $label', () async {
      final repo = _minorRepo();
      repo.git(['tag', 'before-minor', repo.activation]);
      repo.pr(3, '- Main change.');
      repo.git(['switch', '-c', 'release/0.21.x', fork]);
      repo.pr(4, '- Squash backport.');
      repo.pr(5, 'N/A: Patch prep.', {
        'pubspec.yaml': 'name: llamadart\nversion: $tagVersion\n',
        for (final path in [_root, _docs])
          path: repo
              .git(['show', 'HEAD:$path'])
              .replaceFirst(
                '## 0.21.0\n',
                '## $tagVersion\n\n- Published patch notes.\n\n## 0.21.0\n',
              ),
      });
      repo.git(['tag', '-a', 'v$tagVersion', '-m', 'Annotated release']);
      repo.git(['switch', 'main']);
      final cut = repo.commit(
        subject == null ? 'Direct push' : 'docs: cut version $subject',
        {
          path: 'changed\n',
          if (accepted)
            'website/versioned_sidebars/version-0.21.1-sidebars.json': '{}\n',
          if (accepted) 'website/versions.json': '[]\n',
        },
      );

      final collection = _collect(
        repo,
        repo.args(version: '0.22.0', from: 'v0.21.0'),
      );
      if (accepted) {
        final output = await collection;
        expect(
          output,
          contains(
            jsonEncode({
              'sha': cut,
              'pr': null,
              'source': 'git',
              'disposition': 'generated-docs',
            }),
          ),
        );
        expect(output, contains('- Main change.'));
        expect(output, isNot(contains('Squash backport.')));
      } else {
        final error = fork == 'v0.21.0'
            ? 'WARNING $cut: missing final PR number in commit subject.'
            : 'Patch tag v$tagVersion must fork from main at v0.21.0.';
        await expectLater(collection, throwsA(_formatError(error)));
      }
    });
  }

  test(
    'collects a squash backport offline with an unchanged receipt',
    () async {
      final repo = _minorRepo();
      final fix = repo.pr(3, '- Patch note.', {'fix.txt': 'fixed\n'});
      repo.git(['switch', '-c', 'release/0.21.x', 'v0.21.0']);
      repo.git(['cherry-pick', '--no-commit', fix]);
      final backport = repo.commit(
        'Backport a fix (#4)\n\n'
        'Backport of https://github.com/leehack/llamadart/pull/3\n'
        '(cherry picked from commit $fix)\n\n'
        '## Changelog\n- Patch note.',
      );
      final output = await _collect(
        repo,
        repo.args(
          version: '0.21.1',
          from: 'v0.21.0',
          baseRef: 'release/0.21.x',
          through: 'release/0.21.x',
        ),
      );
      expect(_ledgerRow(output, 4)['sha'], backport);
      expect(output, contains('- Patch note.'));
      expect(
        output,
        await _collect(repo, repo.args(version: '0.21.1', from: 'v0.21.0')),
      );
    },
  );

  for (final (associationBase, detailBase, failure) in [
    ('release/0.21.x', 'release/0.21.x', null),
    (
      'main',
      'release/0.21.x',
      'no matching merged release/0.21.x PR association',
    ),
    (
      'release/0.21.x',
      'main',
      'PR detail conflicts with the commit association',
    ),
  ]) {
    test('patch collector fallback: $associationBase / $detailBase', () async {
      final repo = _minorRepo();
      repo.git(['switch', '-c', 'release/0.21.x', 'v0.21.0']);
      final commit = repo.commit('Backport a fix (#4)');
      final result = _collect(
        repo,
        repo.args(
          version: '0.21.1',
          from: 'v0.21.0',
          baseRef: 'release/0.21.x',
        ),
        {
          'commits/$commit/pulls': [
            [_pull(4, commit, branch: associationBase)],
          ],
          'pulls/4': _pull(
            4,
            commit,
            branch: detailBase,
            body: '## Changelog\n- Patch note.',
          ),
        },
      );
      if (failure == null) {
        expect(
          (await result),
          contains('"pr":4,"source":"api","disposition":"included"'),
        );
      } else {
        await expectLater(result, throwsA(_formatError(failure)));
      }
    });
  }

  test('pins the committed changelog cutover tag and first parent', () {
    expect(jsonDecode(File(_marker).readAsStringSync()), {
      'tag': 'v0.20.2',
      'commit': 'adbb25f0af22e769208e43b69851e34c24a97ce5',
    });
  });

  test(
    'CLI writes both files from first-parent Git with immutable history',
    () async {
      final repo = _repo();
      repo.git(['switch', '-c', 'side']);
      repo.pr(50, '- Side history.');
      repo.git(['tag', 'v9.0.0']);
      repo.git(['switch', 'main']);
      repo.git(['tag', 'genkit_llamadart-v9.0.0']);
      repo.pr(3, '- Same note.');
      repo.commit(
        'Change mentioning (#91) (#4)\n\n## Changelog\n- Same note.\n\nSigned-off-by: Fixture <fixture@example.invalid>',
      );
      repo.pr(5, 'N/A: Test fixtures only.');
      repo.commit('docs: cut version 0.20.2', {'website/versions.json': '[]'});
      final through = repo.head;
      repo.git(['switch', '-c', 'prep']);
      repo.pr(60, '- Later change.');

      final result = await repo.cli(repo.args(through: through, write: true));
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final stdout = result.stdout as String;
      expect(stdout, contains('"pr":4'));
      expect(stdout, contains('generated-docs'));
      expect(stdout, isNot(contains('Later change.')));
      expect(stdout, isNot(contains('Side history.')));
      const section =
          '## 0.20.3\n\n- Same note.\n- Same note.\n$_defaultClaim\n\n$_baseline\n\n';
      expect(
        repo.file(_root).readAsStringSync(),
        '$_rootIntro$section$_oldRelease',
      );
      expect(
        repo.file(_docs).readAsStringSync(),
        '$_docsIntro${section.replaceFirst('Keep the default', 'Keep default')}$_oldRelease',
      );
      final rerun = await repo.cli(repo.args(through: through, write: true));
      expect(rerun.exitCode, 0, reason: '${rerun.stderr}');
      expect(
        repo.file(_root).readAsStringSync(),
        '$_rootIntro$section$_oldRelease',
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  for (final (shape, receiptEnding, lineEnding, valid, rewrapped) in [
    ('no trailers', '', '\n', true, false),
    ('only a sign-off', '\n\n$_signoff', '\n', true, false),
    (
      'a GitHub co-author block',
      '\n\n$_coauthorBlock\nCo-authored-by: B <b@example.invalid>',
      '\n',
      true,
      false,
    ),
    (
      'a GitHub co-author block with blank lines',
      '\n\n$_coauthorBlock\n\nCo-authored-by: B <b@example.invalid>',
      '\n',
      true,
      false,
    ),
    (
      'a mixed-case folded co-author trailer',
      '\n\nCo-Authored-By: A\n <a@example.invalid>',
      '\n',
      true,
      false,
    ),
    (
      'CRLF and a GitHub co-author block',
      '\n\n$_coauthorBlock',
      '\r\n',
      true,
      false,
    ),
    (
      'a user separator and sign-off',
      '\n\n---------\n\n$_signoff',
      '\n',
      false,
      false,
    ),
    (
      'a user sign-off paragraph before a GitHub co-author block',
      '\n\n$_signoff\n\n$_coauthorBlock',
      '\n',
      false,
      false,
    ),
    (
      'trailing field whitespace before a GitHub co-author block',
      '  \n\n$_coauthorBlock',
      '\n',
      false,
      false,
    ),
    ('a rewrapped receipt', '', '\n', true, true),
    (
      'a rewrapped receipt and co-author block',
      '\n\n$_coauthorBlock',
      '\n',
      true,
      true,
    ),
    (
      'a rewrapped receipt and directly appended sign-off',
      '\n$_signoff',
      '\n',
      true,
      true,
    ),
  ]) {
    test('verifies the immutable prep message with $shape', () async {
      final repo = _repo();
      final through = repo.pr(3, '- Included note.');
      final preview = await _collect(repo, repo.args(write: true));
      repo.git(['add', '-A']);
      final tree = repo.git(['write-tree']).trim();
      var receipt = _receiptBlock(preview).trimRight();
      if (rewrapped) {
        receipt = receipt.replaceFirst('Input-SHA256: ', 'Input-SHA256:\n');
      }
      final message =
          'Prepare release (#10)\n\n## Changelog\nN/A: Cuts the release.\n\n'
          '$receipt$receiptEnding\n';
      final input = repo.file('.git/clact4-landed-message.md')
        ..writeAsStringSync(message.replaceAll('\n', lineEnding));
      final candidate = repo.git([
        'commit-tree',
        tree,
        '-p',
        through,
        '-F',
        input.path,
      ]).trim();
      input.writeAsStringSync(
        repo.git(['show', '-s', '--format=%B', candidate]),
      );
      final result = _collect(
        repo,
        repo.args(through: through, verify: input.path, candidate: candidate),
      );
      if (valid) {
        expect(await result, contains('Release notes input verified.'));
      } else {
        await expectLater(
          result,
          throwsA(_formatError('duplicate or malformed field')),
        );
      }
    });
  }

  test('reads the final changelog before a GitHub co-author block', () async {
    final repo = _repo();
    final commit = repo.commit(
      'Sync release (#4)\n\n## Changelog\n- Refreshed native pins.\n\n'
      '---------\n\nCo-authored-by: A <a@example.invalid>\n'
      'Co-authored-by: B <b@example.invalid>',
    );
    final output = await _collect(repo, repo.args());
    expect(
      output,
      contains(
        '"sha":"$commit","pr":4,"source":"git","disposition":"included"',
      ),
    );
    expect(_draft(output), contains('- Refreshed native pins.'));
  });

  for (final (failure, headline, message) in [
    (null, 'Prepare release (#10)', 'rewrapped'),
    ('a fenced receipt', 'Prepare release (#10)', 'fenced'),
    ('a null body', 'Prepare release (#10)', null),
    ('a null headline', null, 'rewrapped'),
    ('a wrong PR suffix', 'Prepare release (#11)', 'rewrapped'),
    ('a failed fetch', 'Prepare release (#10)', 'unavailable'),
  ]) {
    test(
      failure == null
          ? 'prep CI verifies each squash attribution variant and the GitHub message'
          : 'prep CI rejects the GitHub message with $failure',
      () async {
        final repo = _repo();
        final through = repo.pr(3, '- Included note.');
        final preview = await _collect(repo, repo.args(write: true));
        final body =
            '## Changelog\nN/A: Cuts the release.\n\n${_receiptBlock(preview)}';
        const title = 'Prepare release';
        final head = repo.commit(title, {
          'pubspec.yaml': 'name: llamadart\nversion: 0.20.3\n',
        });
        final tree = repo.git(['rev-parse', 'HEAD^{tree}']).trim();
        final merge = repo.git([
          'commit-tree',
          tree,
          '-p',
          through,
          '-p',
          head,
          '-m',
          'Test merge',
        ]).trim();
        repo.git(['checkout', '--detach', merge]);
        final event = repo.file('.git/clact4-prep-event.json');
        void setBody(String body) => event.writeAsStringSync(
          jsonEncode({
            'pull_request': {
              'number': 10,
              'title': title,
              'body': body,
              'base': {'ref': 'release/0.20.x', 'sha': through},
              'head': {'sha': head},
            },
          }),
        );
        setBody(body);
        final script = File('tool/release/verify_release_candidate.sh');
        repo.write(script.path, script.readAsStringSync());
        repo.write('.git/dart', r'''#!/usr/bin/env bash
if [[ "$1" == tool/testing/check_released_changelog_sections.dart ]]; then
  echo 'Core release prep: true'
elif [[ "$2" == tool/release/collect_pr_changelog.dart ]]; then
  shift 2
  exec "$FIXTURE_DART" "$FIXTURE_COLLECTOR" "$@"
fi
''');
        // Stands in for GitHub's viewerMergeHeadlineText and viewerMergeBodyText.
        final github = repo.file('.git/clact4-github-squash.json');
        final rewrapped = body.trimRight().replaceFirst(
          'Input-SHA256: ',
          'Input-SHA256:\n',
        );
        if (message != 'unavailable') {
          github.writeAsStringSync(
            jsonEncode({
              'data': {
                'repository': {
                  'pullRequest': {
                    'viewerMergeHeadlineText': headline,
                    'viewerMergeBodyText': switch (message) {
                      'rewrapped' => rewrapped,
                      'fenced' => rewrapped.replaceFirst(
                        '## Release notes input',
                        '```',
                      ),
                      _ => null,
                    },
                  },
                },
              },
            }),
          );
        }
        repo.write('.git/gh', r'''#!/usr/bin/env bash
[[ "$*" == "api graphql -f owner=owner -f name=repo -F number=10 -f query="* ]] || exit 64
[[ "$*" == *'viewerMergeHeadlineText(mergeType: SQUASH)'* ]] || exit 64
[[ "$*" == *'viewerMergeBodyText(mergeType: SQUASH)'* ]] || exit 64
exec cat "$FIXTURE_GITHUB_SQUASH"
''');
        final chmod = Process.runSync('chmod', [
          '+x',
          repo.file('.git/dart').path,
          repo.file('.git/gh').path,
        ]);
        expect(chmod.exitCode, 0, reason: '${chmod.stderr}');
        final workflow =
            loadYaml(
                  File('.github/workflows/pr_changelog.yml').readAsStringSync(),
                )
                as YamlMap;
        final steps = workflow['jobs']['release-prep']['steps'] as YamlList;
        final verify = steps.cast<YamlMap>().singleWhere(
          (step) =>
              step['name'] == 'Check the real PR head and tested merge result',
        );
        final env = {
          ..._identity,
          'GITHUB_EVENT_PATH': event.path,
          'RUNNER_TEMP': repo.file('.git').path,
          'PATH': '${repo.file('.git').path}:${Platform.environment['PATH']}',
          'FIXTURE_DART': Platform.resolvedExecutable,
          'FIXTURE_COLLECTOR': _collectorSnapshot,
          'FIXTURE_GITHUB_SQUASH': github.path,
          'GITHUB_REPOSITORY': 'owner/repo',
        };
        Future<ProcessResult> run() => Process.run(
          'bash',
          ['-c', verify['run'] as String],
          workingDirectory: repo.dir.path,
          environment: env,
        );
        final result = await run();
        final verified = 'Release notes input verified.'.allMatches(
          result.stdout as String,
        );
        if (failure != null) {
          expect(
            result.exitCode,
            isNot(0),
            reason: '${result.stdout}\n${result.stderr}',
          );
          expect(verified, hasLength(4));
          if (message == 'fenced') {
            expect(
              result.stderr,
              contains("GitHub's default squash message fails verification."),
            );
          }
          return;
        }

        expect(
          result.exitCode,
          0,
          reason: '${result.stdout}\n${result.stderr}',
        );
        expect(verified, hasLength(5));
        final squash = repo.head;
        expect(repo.git(['show', '-s', '--format=%P', squash]).trim(), through);
        expect(repo.git(['rev-parse', 'HEAD^{tree}']).trim(), tree);
        expect(
          repo.git(['show', '-s', '--format=%B', squash]).trimRight(),
          '$title (#10)\n\n$rewrapped',
        );

        final mismatched = await run();
        expect(mismatched.exitCode, isNot(0));
        expect(mismatched.stdout, isNot(contains('Core release prep: true')));

        for (final ending in ['\n\n$_signoff\n', '  \n']) {
          repo.git(['checkout', '--detach', merge]);
          setBody('${body.trimRight()}$ending');
          final rejected = await run();
          expect(
            rejected.exitCode,
            isNot(0),
            reason: '${rejected.stdout}\n${rejected.stderr}',
          );
          expect(
            rejected.stderr,
            contains('Squash variant with co-author trailer failed'),
          );
          expect(
            rejected.stderr,
            contains(
              'End the receipt block with no trailing attribution or whitespace.',
            ),
          );
        }

        repo.git(['checkout', '--detach', merge]);
        setBody(body);
        repo.write(
          script.path,
          r'''
if grep -q '^Signed-off-by:' "$3" && ! grep -q '^Co-authored-by:' "$3"; then
  exit 1
fi
''' +
              script.readAsStringSync(),
        );
        final signoffRejected = await run();
        expect(
          signoffRejected.exitCode,
          1,
          reason: '${signoffRejected.stdout}\n${signoffRejected.stderr}',
        );
        expect(
          'Release notes input verified.'.allMatches(
            signoffRejected.stdout as String,
          ),
          hasLength(1),
        );
        expect(
          signoffRejected.stderr,
          contains('Squash variant with sign-off trailer failed.'),
        );
      },
      skip: Platform.isWindows ? 'Runs the Bash workflow step.' : false,
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }

  test(
    'rejects write in verification and candidate without verification',
    () async {
      final repo = _repo();
      final preview = await _collect(repo, repo.args());
      final input = repo.file('.git/clact2-receipt.md')
        ..writeAsStringSync(_receiptBlock(preview));
      for (final args in [
        repo.args(write: true, verify: input.path),
        repo.args(candidate: repo.head),
        repo.args(baseRef: ''),
      ]) {
        await expectLater(
          _collect(repo, args),
          throwsA(_formatError('Usage:')),
        );
      }
      expect(repo.git(['status', '--porcelain']), isEmpty);
    },
  );
  test('keeps the loose-list bullet glued to a Git trailer (ADV3)', () async {
    final repo = _repo();
    final commit = repo.commit(
      'Change (#4)\n\n## Changelog\n- A note.\n\n- B note.\n'
      'Signed-off-by: X <x@example.invalid>',
    );
    final message = repo.file('message')
      ..writeAsStringSync(repo.git(['show', '-s', '--format=%B', commit]));
    expect(
      repo.git(['interpret-trailers', '--parse', '--no-divider', message.path]),
      'Signed-off-by: X <x@example.invalid>\n',
    );
    final output = await _collect(repo, repo.args());
    expect(output, contains('WARNING $commit (#4):'));
    expect(_draft(output), contains('- A note.\n- B note.'));
    expect(output, isNot(contains('Signed-off-by:')));
  });

  test(
    'removes folded Git trailers on either side of a loose bullet',
    () async {
      final repo = _repo();
      final commit = repo.commit(
        'Change (#4)\n\n## Changelog\n- A note.\n\n'
        'Signed-off-by: X <x@example.invalid>\n  Folded value.\n'
        '- B note.\nCo-authored-by:\n  Y <y@example.invalid>',
      );
      final output = await _collect(repo, repo.args());
      expect(output, contains('WARNING $commit (#4): kept non-trailer lines'));
      expect(_draft(output), contains('- A note.\n- B note.'));
      expect(output, isNot(contains('Folded value.')));
    },
  );

  for (final (kind, body) in [
    ('omitted comment', '- A note.\n\n- B note.\n# Heading'),
    ('glued heading', '- A note.'),
    ('unit separator', '- First.\n\n- Keep \x1f this.'),
    ('record separator', '- First.\n\n- Keep \x1e this.'),
  ]) {
    test('reports only the unaligned commit with $kind', () async {
      final repo = _repo();
      repo.git(['config', 'core.commentChar', '#']);
      final bad = repo.commit(
        'Change (#4)\n\n## Changelog\n$body\nSigned-off-by: X <x@example.invalid>',
      );
      final good = repo.pr(5, '- Keep the later note.');
      await expectLater(
        _collect(repo, repo.args()),
        throwsA(
          allOf([
            _formatError(
              'WARNING $bad (#4): Cannot safely separate Git trailers',
            ),
            _formatError(
              '"sha":"$bad","pr":4,"source":"git","disposition":"unresolved"',
            ),
            _formatError(
              '"sha":"$good","pr":5,"source":"git","disposition":"included"',
            ),
            _formatError('Keep the later note.'),
            isNot(_formatError('## Release notes input')),
          ]),
        ),
      );
    });
  }

  test(
    'CLI prints the incomplete ledger and exits nonzero without a receipt',
    () async {
      final repo = _repo();
      final missing = repo.commit('Unknown direct push');
      final later = repo.pr(4, '- A later valid note.');
      final result = await repo.cli(repo.args());
      expect(result.exitCode, 1);
      expect(result.stdout, contains('WARNING $missing'));
      expect(result.stdout, contains('"sha":"$later","pr":4'));
      expect(result.stdout, contains('INCOMPLETE'));
      expect(result.stdout, isNot(contains('## Release notes input')));
    },
  );

  test('warns about conflicting duplicate PR sections (ADV1)', () async {
    final repo = _repo();
    final first = repo.pr(7, '- First landing.');
    final matching = repo.commit(
      'Same section (#7)\n\n## Changelog\n- [core] First landing.',
    );
    final different = repo.commit(
      'Follow-up direct push (#7)\n\n## Changelog\n- Different follow-up note.',
    );
    final output = await _collect(repo, repo.args());
    expect(
      output,
      contains(
        'WARNING $different (#7): Changelog section differs from $first',
      ),
    );
    expect(output, isNot(contains('WARNING $matching')));
    expect('First landing.'.allMatches(_draft(output)), hasLength(1));
    expect(_draft(output), isNot(contains('Different follow-up note.')));
  });

  test(
    'issues an input receipt and independently checks all three fields',
    () async {
      final repo = _repo();
      final through = repo.pr(9, '- First note.');
      final output = await _collect(repo, repo.args());
      final receipt = _receiptBlock(output);
      final receiptFile = repo.file('.git/clpre-receipt.md');
      receiptFile.writeAsStringSync(
        '## Changelog\nN/A: Prepares the release.\n\n$receipt',
      );
      expect(
        await _collect(repo, repo.args(verify: receiptFile.path)),
        contains('Release notes input verified.'),
      );
      for (final label in ['Previous-tag', 'Through', 'Input-SHA256']) {
        receiptFile.writeAsStringSync(
          receipt.replaceFirstMapped(
            RegExp('^$label: (.*)([0-9a-f])\$', multiLine: true),
            (match) => '$label: ${match[1]}${match[2] == '0' ? '1' : '0'}',
          ),
        );
        await expectLater(
          _collect(repo, repo.args(verify: receiptFile.path)),
          throwsA(_formatError('$label does not match')),
        );
      }
      receiptFile.writeAsStringSync(receipt);
      repo.pr(10, 'N/A: Internal maintenance.');
      await expectLater(
        _collect(repo, repo.args(verify: receiptFile.path)),
        throwsA(_formatError('Through does not match')),
      );
      expect(
        await _collect(
          repo,
          repo.args(verify: receiptFile.path, through: through),
        ),
        contains('Release notes input verified.'),
      );
    },
  );

  test('hashes the golden JSONL input in order with a final LF', () async {
    final repo = _customRepo(legacyRoot: '- Seed café.\n\n');
    final first = repo.pr(
      4,
      '- Fixture note.\n- [packages/genkit_llamadart] Package note.',
    );
    final last = repo.pr(4, '- Different note.');
    final previous = repo.git(['rev-parse', '${repo.from}^{commit}']).trim();
    final boundary = repo.boundary;
    final activation = repo.activation;
    final golden =
        '''
{"version":"0.20.3","previousTag":"v0.20.2","previousSha":"$previous","through":"$last","cutoverTag":"v0.20.2","cutoverSha":"$boundary","activationSha":"$activation"}
{"sha":"$boundary","source":"legacy-seed","target":"core","text":"Seed café."}
{"sha":"$activation","pr":1,"source":"git","disposition":"n/a","sectionSha256":"b7f96b7b559169a4b6132b21424227f837fae1e54a3968b8b0544af97246b1de","reason":"Enables maintainer tooling."}
{"sha":"$first","pr":4,"source":"git","disposition":"included","sectionSha256":"96d99d0973a16f4f4d7722fe3aedbae3bc5de11dbf45c2cae3924aacee1e959b","bullets":[{"target":"core","text":"Fixture note."},{"target":"packages/genkit_llamadart","text":"Package note."}]}
{"sha":"$last","pr":4,"source":"git","disposition":"duplicate-pr","sectionSha256":"2315e4528f90a220599d685dbbf3ea15ebb7dceb3fe3b2b96692375ebb703156","bullets":[{"target":"core","text":"Different note."}]}
{"sha":"$last","pr":4,"reviewCode":"divergent-duplicate","reviewShas":["$first","$last"]}
''';
    final hash = sha256.convert(utf8.encode(golden));
    final expected =
        '## Release notes input\n\nPrevious-tag: v0.20.2@$previous\nThrough: $last\nInput-SHA256: $hash\n';
    for (var repeat = 0; repeat < 2; repeat++) {
      final preview = await _collect(repo, repo.args());
      expect(preview, contains(expected));
    }
    final body = repo.file('.git/clpre-digest.md')
      ..writeAsStringSync(
        '## Summary\n\n## Changelog\n- [core] Fixture note.\n- [packages/genkit_llamadart] Package note.',
      );
    final digest = await _collect(repo, ['--section-sha256', body.path]);
    expect(
      digest,
      '96d99d0973a16f4f4d7722fe3aedbae3bc5de11dbf45c2cae3924aacee1e959b\n',
    );
    body.writeAsStringSync('## Changelog\n- ');
    await expectLater(
      _collect(repo, ['--section-sha256', body.path]),
      throwsFormatException,
    );
  });

  test(
    'detects effective API changes without requiring a different core draft',
    () async {
      final repo = _repo();
      final landed = repo.commit('Missing body (#4)');
      Map<String, Object?> lookup(String body, {bool reorderedPages = false}) {
        final exact = _pull(4, landed, body: body);
        final irrelevant = _pull(91, landed, branch: 'side');
        return {
          'commits/$landed/pulls': reorderedPages
              ? [
                  [irrelevant],
                  [exact],
                ]
              : [
                  [exact],
                  [irrelevant],
                ],
          'pulls/4': exact,
        };
      }

      const core = '- Core stays the same.';
      const a = '- [packages/genkit_llamadart] First package note.';
      const b = '- [packages/genkit_llamadart] Second package note.';
      const section = '## Changelog\n$core\n$a\n$b';
      final preview = await _collect(repo, repo.args(), lookup(section));
      final reordered = await _collect(
        repo,
        repo.args(),
        lookup(section, reorderedPages: true),
      );
      expect(reordered, preview);

      final prep = repo.commit(
        'Prepare release (#10)\n\n## Changelog\nN/A: Prepares a release.\n\n${_receiptBlock(preview)}',
      );
      final input = repo.file('.git/clpre-landed-body.md')
        ..writeAsStringSync(repo.git(['show', '-s', '--format=%B', prep]));
      final command = repo.args(through: landed, verify: input.path);
      for (final changed in [
        section.replaceFirst('First package note.', 'Edited package note.'),
        section.replaceFirst(
          'packages/genkit_llamadart',
          'packages/llamadart_model_store',
        ),
        '## Changelog\n$core\n$b\n$a',
        'Reverts leehack/llamadart#123\n\n$section',
      ]) {
        final current = await _collect(
          repo,
          repo.args(through: landed),
          lookup(changed),
        );
        expect(_draft(current), _draft(preview));
        await expectLater(
          _collect(repo, command, lookup(changed)),
          throwsA(_formatError('Input-SHA256 does not match')),
        );
      }
      expect(
        await _collect(repo, command, lookup(section)),
        contains('Release notes input verified.'),
      );
    },
  );

  test(
    'requires review for both divergent duplicates and suppressed authored reverts',
    () async {
      final repo = _repo();
      final first = repo.pr(4, '- First landing.');
      final duplicate = repo.pr(4, '- Divergent note.');
      final feature = repo.pr(5, '- Added the feature.', {
        'feature.txt': 'Enabled.\n',
      });
      repo.file('feature.txt').deleteSync();
      final reversal = repo.commit(
        'Reverse a feature (#6)\n\nThis reverts commit $feature.\n\n## Changelog\n- The reversal uses a separate migration.',
      );
      final preview = await _collect(repo, repo.args());
      expect(preview, contains('The reversal uses a separate migration.'));
      expect(preview, contains('"reverts":["$feature"]'));
      expect(
        preview,
        contains(
          'exact revert of $feature suppressed authored reversal notes.',
        ),
      );
      expect(preview, contains('Divergent note.'));
      final input = repo.file('.git/clpre-review.md')
        ..writeAsStringSync(_receiptBlock(preview));
      final verify = repo.args(verify: input.path);
      final missing = _formatError(
        'missing dispositions for $first, $duplicate, $feature, $reversal',
      );
      await expectLater(_collect(repo, verify), throwsA(missing));
      await expectLater(
        _collect(repo, repo.args(write: true)),
        throwsA(missing),
      );

      input.writeAsStringSync(
        '${_receiptBlock(preview)}\n## Release notes review\n'
        '- $first Keep the first landing as the actual behavior.\n'
        '- $duplicate Omit the duplicate because it only adds fixture coverage.\n'
        '- $feature Omit the cancelled feature.\n'
        '- $reversal Keep the migration in the separate upgrade guide.\n',
      );
      expect(
        await _collect(repo, verify),
        contains('Release notes input verified.'),
      );
      expect(
        _receiptBlock(
          await _collect(repo, repo.args(write: true, review: input.path)),
        ),
        _receiptBlock(preview),
      );
    },
  );

  test('cancels an unambiguous inverse with N/A without a review', () async {
    final repo = _repo();
    final feature = repo.pr(5, '- Added the feature.', {
      'feature.txt': 'Enabled.\n',
    });
    repo.file('feature.txt').deleteSync();
    final reversal = repo.commit(
      'Reverse a feature (#6)\n\nThis reverts commit $feature.\n\n## Changelog\nN/A: Cancels the unshipped feature.',
    );
    final preview = await _collect(repo, repo.args(write: true));
    expect(
      preview,
      contains(
        '"sha":"$reversal","pr":6,"source":"git","disposition":"exact-revert"',
      ),
    );
    expect(_draft(preview), isNot(contains('Added the feature.')));
  });

  test(
    'requires a SHA-specific disposition for a removed candidate note',
    () async {
      final repo = _repo();
      final retained = repo.pr(8, '- Keep this note.');
      final source = repo.pr(9, '- Restore the missing feature.');
      final through = repo.head;
      final output = await _collect(repo, repo.args(write: true));
      final receipt = _receiptBlock(output);
      final candidate = repo.commit('Prepare release (#10)', {
        for (final path in [_root, _docs])
          path: repo
              .file(path)
              .readAsStringSync()
              .replaceFirst('- Restore the missing feature.\n', ''),
      });
      final file = repo.file('.git/clpre-receipt.md');
      final args = repo.args(
        through: through,
        verify: file.path,
        candidate: candidate,
      );
      for (final review in [
        '',
        '## Release notes review\n- ${repo.activation} Combined in the release summary.\n',
        '## Release notes review\n- $source TBD\n',
      ]) {
        file.writeAsStringSync('$receipt\n$review');
        await expectLater(_collect(repo, args), throwsA(_formatError(source)));
      }
      file.writeAsStringSync(
        '$receipt\n## Release notes review\n- $source Combined in the release summary.\n',
      );
      final result = await _collect(repo, args);
      expect(result, contains('Release notes input verified.'));
      expect(result, contains('--- generated/CHANGELOG.md'));
      expect(result, contains('\n-- Restore the missing feature.\n'));
      file.writeAsStringSync(
        '${file.readAsStringSync()}'
        '- $retained Accounted for in maintainer notes.\n',
      );
      await expectLater(
        _collect(repo, args),
        throwsA(_formatError('unrelated dispositions for $retained')),
      );
    },
  );

  test(
    'one candidate bullet cannot account for two identical sources',
    () async {
      final repo = _repo();
      final first = repo.pr(2, '- Shared wording.');
      final through = repo.pr(3, '- Shared wording.');
      final preview = await _collect(repo, repo.args(write: true));
      final candidate = repo.commit('Prepare release (#10)', {
        for (final path in [_root, _docs])
          path: repo
              .file(path)
              .readAsStringSync()
              .replaceFirst('- Shared wording.\n', ''),
      });
      final input = repo.file('.git/clact2-receipt.md')
        ..writeAsStringSync(_receiptBlock(preview));
      await expectLater(
        _collect(
          repo,
          repo.args(through: through, verify: input.path, candidate: candidate),
        ),
        throwsA(_formatError('missing dispositions for $first, $through')),
      );
    },
  );

  for (final writeCurated in [false, true]) {
    final operation = writeCurated ? 'writer' : 'candidate verifier';
    test(
      '$operation rejects an unledgered bullet restoring a reverted release note',
      () async {
        final repo = _repo();
        const version = '0.20.3';
        const includedNote = '- Recognize v0.21.0 in maintainer pin tooling.';
        const revertedNote = '- Update the pinned native runtime to v0.21.0.';
        repo.pr(3236, includedNote);
        final reverted = repo.pr(3237, revertedNote, {
          'runtime.txt': 'v0.21.0\n',
        });
        repo.file('runtime.txt').deleteSync();
        final through = repo.commit(
          'Revert runtime update (#3246)\n\nThis reverts commit $reverted.\n\n'
          '## Changelog\nN/A: Cancels the unshipped runtime update.',
        );
        final preview = await _collect(
          repo,
          repo.args(version: version, write: true),
        );
        expect(
          preview,
          contains(
            '"sha":"$reverted","pr":3237,"source":"git","disposition":"reverted"',
          ),
        );
        final input = repo.file('.git/clpre-receipt.md')
          ..writeAsStringSync(_receiptBlock(preview));
        final candidate = repo.commit('Prepare release (#3248)', {
          for (final path in [_root, _docs])
            path: repo
                .file(path)
                .readAsStringSync()
                .replaceFirst(
                  '$includedNote\n',
                  '$includedNote\n$revertedNote\n',
                ),
        });
        final curated = repo.file('.git/clpre-curated.md')
          ..writeAsStringSync('$includedNote\n$revertedNote\n');
        final args = writeCurated
            ? repo.args(
                through: through,
                write: true,
                curated: curated.path,
                review: input.path,
              )
            : repo.args(
                through: through,
                verify: input.path,
                candidate: candidate,
              );
        await expectLater(
          _collect(repo, args),
          throwsA(_formatError('no reviewed source')),
        );

        input.writeAsStringSync(
          '${_receiptBlock(preview)}\n## Release notes review\n'
          '- $reverted Retain the runtime update.\n\n'
          '## Release notes bullet sources\n- $reverted ${revertedNote.substring(2)}\n',
        );
        await expectLater(
          _collect(repo, args),
          throwsA(_formatError('$reverted has no included core note')),
        );
      },
    );
  }

  test('rejects a paragraph immediately after the release heading', () async {
    final repo = _repo();
    final through = repo.pr(3, '- Draft note.');
    final preview = await _collect(repo, repo.args(write: true));
    final input = repo.file('.git/clpre-receipt.md')
      ..writeAsStringSync(_receiptBlock(preview));
    final candidate = repo.commit('Prepare release (#10)', {
      _root: repo
          .file(_root)
          .readAsStringSync()
          .replaceFirst('## 0.20.3\n\n', '## 0.20.3\n\nUnreviewed prose.\n\n'),
    });
    await expectLater(
      _collect(
        repo,
        repo.args(through: through, verify: input.path, candidate: candidate),
      ),
      throwsA(_formatError('expected release bullets followed by')),
    );
  });

  test('rejects a source row for an unchanged release bullet', () async {
    final repo = _repo();
    final through = repo.pr(3, '- Draft note.');
    final preview = await _collect(repo, repo.args(write: true));
    final candidate = repo.commit('Prepare release (#10)');
    final input = repo.file('.git/clpre-receipt.md')
      ..writeAsStringSync(
        '${_receiptBlock(preview)}\n## Release notes review\n'
        '- $through Reviewed the installation wording.\n\n'
        '## Release notes bullet sources\n- $through Draft note.\n',
      );
    await expectLater(
      _collect(
        repo,
        repo.args(through: through, verify: input.path, candidate: candidate),
      ),
      throwsA(_formatError('mapping for an unchanged or absent bullet')),
    );
  });

  test(
    'requires a disposition for every source mapped to an added bullet',
    () async {
      final repo = _repo();
      final first = repo.pr(3, '- Added setup guidance.');
      final through = repo.pr(4, '- Added troubleshooting guidance.');
      const added = 'Setup and troubleshooting have a common entry point.';
      final preview = await _collect(repo, repo.args(write: true));
      final candidate = repo.commit('Prepare release (#10)', {
        for (final path in [_root, _docs])
          path: repo
              .file(path)
              .readAsStringSync()
              .replaceFirst('- Added setup guidance.\n', '- $added\n'),
      });
      final input = repo.file('.git/clpre-receipt.md');
      final receiptAndMappings =
          '${_receiptBlock(preview)}\n## Release notes bullet sources\n'
          '- $first $added\n- $through $added\n\n'
          '## Release notes review\n'
          '- $first Reworded the setup note to describe the shared entry point.\n';
      input.writeAsStringSync(receiptAndMappings);
      final args = repo.args(
        through: through,
        verify: input.path,
        candidate: candidate,
      );
      await expectLater(
        _collect(repo, args),
        throwsA(_formatError('missing dispositions for $through')),
      );
      input.writeAsStringSync(
        '$receiptAndMappings- $through Kept the troubleshooting note and linked it to setup.\n',
      );
      expect(
        await _collect(repo, args),
        contains('Release notes input verified.'),
      );
    },
  );

  test('a hidden candidate bullet still requires a disposition', () async {
    final repo = _repo();
    final source = repo.pr(9, '- Restore the missing feature.');
    final draft = await _collect(repo, repo.args(write: true));
    final input = repo.file('.git/clpre-receipt.md')
      ..writeAsStringSync(_receiptBlock(draft));
    final original = {
      for (final path in [_root, _docs])
        path: repo.file(path).readAsStringSync(),
    };
    for (final (open, close) in [('~~~markdown', '~~~'), ('<!--', '-->')]) {
      final candidate = repo.commit('Prepare release (#10)', {
        for (final entry in original.entries)
          entry.key: entry.value.replaceFirst(
            '- Restore the missing feature.',
            '$open\n- Restore the missing feature.\n- Example.\n$close',
          ),
      });
      await expectLater(
        _collect(
          repo,
          repo.args(through: source, verify: input.path, candidate: candidate),
        ),
        throwsA(_formatError('missing dispositions for $source')),
      );
    }
  });

  test(
    'accepts supported native nightlies for the matching upstream family',
    () async {
      final repo = _repo();
      for (final tag in ['b1049', 'b1049-1', 'b1049-llamadart.1']) {
        repo.pr(9, 'N/A: Tests native pin inputs.', {
          'tool/testing/check_webgpu_bridge_tag.dart': repo
              .file('tool/testing/check_webgpu_bridge_tag.dart')
              .readAsStringSync()
              .replaceAll('v1.0.0', 'b1049'),
          'lib/src/hook/native_release_pins.dart':
              "const llamaCppTag = '$tag';\nconst liteRtLmReleaseTag = 'v0.19.1-5';\nconst stableDiffusionReleaseTag = 'v0.4.0';\n",
        });
        expect(
          await _collect(repo, repo.args()),
          contains('native llama.cpp `$tag` and Web use upstream `b1049@'),
        );
      }
      for (final tag in ['b01049', 'b1049-0', 'b1050-2', 'v1.0.0-2']) {
        repo.pr(9, 'N/A: Tests native pin inputs.', {
          'lib/src/hook/native_release_pins.dart':
              "const llamaCppTag = '$tag';\nconst liteRtLmReleaseTag = 'v0.19.1-5';\nconst stableDiffusionReleaseTag = 'v0.4.0';\n",
        });
        await expectLater(_collect(repo, repo.args()), throwsFormatException);
      }
    },
  );

  test('rejects an activation commit with a bullet instead of N/A', () async {
    final repo = _customRepo(activationSection: '- Adds a release note.');
    await expectLater(
      _collect(repo, repo.args()),
      throwsA(_formatError('introduced by its N/A activation commit')),
    );
  });

  test('rejects --from when it differs from the latest heading', () async {
    final repo = _customRepo(
      history: '## 0.20.4\n\n- Later release.\n\n$_oldRelease',
    );
    await expectLater(
      _collect(repo, repo.args()),
      throwsA(
        _formatError('--from does not match the latest pinned changelog'),
      ),
    );
  });

  test(
    'rejects a core tag whose version differs from the root pubspec',
    () async {
      final repo = _customRepo(taggedVersion: '0.20.1');
      await expectLater(
        _collect(repo, repo.args()),
        throwsA(
          _formatError('Core tag v0.20.2 disagrees with its root pubspec'),
        ),
      );
    },
  );

  test(
    'rejects shallow history even when the entire range is present',
    () async {
      final repo = _repo();
      final shallow = File('${repo.dir.path}/.git/shallow')
        ..writeAsStringSync(repo.git(['rev-parse', '${repo.from}^{commit}']));
      expect(shallow.readAsStringSync(), isNotEmpty);
      expect(repo.git(['rev-parse', '--is-shallow-repository']).trim(), 'true');
      await expectLater(
        _collect(repo, repo.args()),
        throwsA(_formatError('needs full Git history')),
      );
    },
  );

  test(
    'includes the matching legacy seed once and skips it after a newer tag',
    () async {
      final repo = _customRepo(
        legacyRoot: '- Seed note.\n  Preserve  wrapping.\n\n',
      );
      repo.pr(3, '- First post-cutover note.');
      final first = await _collect(repo, repo.args(write: true));
      expect(_draft(first), contains('Seed note.\n  Preserve  wrapping.'));
      expect('Seed note.'.allMatches(_draft(first)), hasLength(1));
      expect(first, contains('"source":"legacy-seed"'));
      repo.commit('Release 0.20.3', {
        'pubspec.yaml': 'name: llamadart\nversion: 0.20.3\n',
      });
      repo.git(['tag', 'v0.20.3']);
      repo.pr(4, '- Next release note.');
      final second = await _collect(
        repo,
        repo.args(version: '0.20.4', from: 'v0.20.3'),
      );
      expect(second, isNot(contains('Seed note.')));
      expect(second, contains('Next release note.'));
    },
  );

  test('rejects unequal legacy seed blobs', () async {
    final repo = _customRepo(
      legacyRoot: '- First.\n\n',
      legacyDocs: '- Second.\n\n',
    );
    await expectLater(
      _collect(repo, repo.args()),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('Legacy Unreleased entries differ'),
        ),
      ),
    );
  });

  test('rejects a cutover that is not the activation parent', () async {
    final repo = _repo();
    final tagCommit = repo.git(['rev-parse', '${repo.from}^{commit}']).trim();
    repo.pr(43, 'N/A: Changes the fixture.', {
      _marker: jsonEncode({'commit': tagCommit, 'tag': repo.from}),
    });
    await expectLater(_collect(repo, repo.args()), throwsFormatException);
  });

  test(
    'retains the previous published minor across a major rollover and patch gaps',
    () async {
      const minor = '## 0.20.0\n\n- Zero.\n\n';
      const headHistory = '## 0.20.2\r\n\r\n- Two.  \r\n\r\n$minor';
      const tail = '## 0.18.7\n\n* Older  release.\n';
      final repo = _customRepo(previous: '0.20.0', history: '$minor$tail');
      repo.pr(2, 'N/A: Historical main-branch patch.', {
        'pubspec.yaml': 'name: llamadart\nversion: 0.20.2\n',
        _root: '$_rootIntro$headHistory$tail',
        _docs: '$_docsIntro$headHistory$tail',
      });
      repo.git(['tag', 'v0.20.2']);
      await _collect(
        repo,
        repo.args(version: '1.0.0', from: 'v0.20.2', write: true),
      );
      final root = repo.file(_root).readAsStringSync();
      final docs = repo.file(_docs).readAsStringSync();
      expect(root, startsWith('$_rootIntro## 1.0.0\n'));
      expect(root, endsWith('$headHistory$tail'));
      expect(docs, startsWith('$_docsIntro## 1.0.0\n'));
      expect(docs, endsWith(headHistory));
    },
  );

  test(
    'only moves a whole root section to the archive when size requires it',
    () async {
      final oldest = '## 0.18.7\n\n- ${'x' * (256 * 1024)}.\n';
      final repo = _customRepo(history: '$_oldRelease$oldest');
      const rootPrefix = 'Releases before 0.18.7 are in the\narchive.\n\n';
      const archivePrefix =
          'Releases of `llamadart` before 0.18.7, moved verbatim from\nroot.\n\n';
      final priorArchive = repo.file(_archive).readAsStringSync();
      repo.commit(
        'Boundary wording (#10)\n\n## Changelog\nN/A: Test archive introductions.',
        {
          _root: '$rootPrefix$_oldRelease$oldest',
          _archive: priorArchive.replaceFirst('# Archive\n\n', archivePrefix),
        },
      );
      await _collect(repo, repo.args(write: true));
      final released = repo.file(_root).readAsStringSync();
      expect(released, startsWith(rootPrefix.replaceFirst('0.18.7', '0.19.3')));
      expect(released, endsWith(_oldRelease));
      expect(
        repo.file(_archive).readAsStringSync(),
        priorArchive
            .replaceFirst(
              '# Archive\n\n',
              archivePrefix.replaceFirst('0.18.7', '0.19.3'),
            )
            .replaceFirst('## 0.8.0', '$oldest## 0.8.0'),
      );
    },
  );

  test(
    'uses the pinned WebGPU update note and current runtime baseline',
    () async {
      final repo = _repo();
      repo.pr(
        3,
        '- Aligned the default WebGPU bridge assets to `v9.9.87` with a new feature.',
        {
          'scripts/fetch_webgpu_bridge_assets.sh': _fixtureBridgeDefault(
            'v9.9.87',
          ),
          'example/chat_app/web/index.html':
              'https://cdn.jsdelivr.net/npm/@litert-lm/core@0.20.0/+esm',
        },
      );
      final draft = _draft(await _collect(repo, repo.args(write: true)));
      expect('default WebGPU bridge assets'.allMatches(draft), hasLength(1));
      expect(draft, contains('with a new feature.'));
      expect(draft, contains('@litert-lm/core@0.20.0'));
      expect(
        repo.file(_docs).readAsStringSync(),
        contains('Aligned default WebGPU bridge assets'),
      );
    },
  );

  test(
    'writes reviewed canonical prose and refuses to replace it with a draft',
    () async {
      final repo = _repo();
      final through = repo.pr(3, '- Draft note.');
      const reviewedNote = 'Reviewed the release setup for maintainers.';
      final curated = repo.file('.git/clpre-curated.md')
        ..writeAsStringSync('- $reviewedNote\n');
      final review = repo.file('.git/clpre-review.md')
        ..writeAsStringSync(
          '## Release notes review\n- $through Reworded the setup note for release readers.\n\n'
          '## Release notes bullet sources\n- $through $reviewedNote\n',
        );
      final uncurated = await _collect(
        repo,
        repo.args(through: through, write: true),
      );
      await expectLater(
        _collect(
          repo,
          repo.args(through: through, write: true, curated: curated.path),
        ),
        throwsA(_formatError('no reviewed source')),
      );
      final written = await _collect(
        repo,
        repo.args(
          through: through,
          write: true,
          curated: curated.path,
          review: review.path,
        ),
      );
      expect(_receiptBlock(written), _receiptBlock(uncurated));
      final root = repo.file(_root).readAsStringSync();
      final docs = repo.file(_docs).readAsStringSync();
      expect(root, contains('- $reviewedNote'));
      expect(docs, contains('- $reviewedNote'));
      expect(
        await _collect(repo, repo.args(through: through)),
        contains('- Draft note.'),
      );
      await expectLater(
        _collect(repo, repo.args(through: through, write: true)),
        throwsFormatException,
      );
      expect(repo.file(_root).readAsStringSync(), root);
      expect(repo.file(_docs).readAsStringSync(), docs);
      final wrappedReview = review.readAsStringSync().replaceFirst(
        reviewedNote,
        'Reviewed the release setup\nfor maintainers.',
      );
      final candidate = repo.commit(
        'Prepare release (#10)\n\n$wrappedReview\n${_receiptBlock(written)}',
      );
      final input = repo.file('.git/clpre-receipt.md')
        ..writeAsStringSync(repo.git(['show', '-s', '--format=%B', candidate]));
      final verify = repo.args(
        through: through,
        verify: input.path,
        candidate: candidate,
      );
      expect(
        await _collect(repo, verify),
        contains('Release notes input verified.'),
      );
      input.writeAsStringSync(
        '${_receiptBlock(written)}\n## Release notes bullet sources\n- $through $reviewedNote\n',
      );
      await expectLater(
        _collect(repo, verify),
        throwsA(_formatError('missing dispositions for $through')),
      );
    },
  );

  test('invalid second output leaves the first output unchanged', () async {
    final repo = _repo();
    final root = repo.file(_root).readAsStringSync();
    repo.write(_docs, 'Dirty docs changelog.\n');
    await expectLater(
      _collect(repo, repo.args(write: true)),
      throwsFormatException,
    );
    expect(repo.file(_root).readAsStringSync(), root);
    expect(repo.file(_docs).readAsStringSync(), 'Dirty docs changelog.\n');
  });

  test('restores the first output if replacing the second fails', () async {
    final repo = _repo();
    final root = repo.file(_root);
    final docs = repo.file(_docs);
    final priorRoot = root.readAsBytesSync();
    final priorDocs = docs.readAsBytesSync();
    final overrides = _FailSecondReplacement(docs.path, () {
      expect(root.readAsStringSync(), contains('## 0.20.3'));
      expect(docs.readAsBytesSync(), priorDocs);
    });
    await expectLater(
      IOOverrides.runWithIOOverrides(
        () => _collect(repo, repo.args(write: true)),
        overrides,
      ),
      throwsA(
        isA<FileSystemException>().having(
          (e) => e.message,
          'message',
          'Fixture refused the second replacement.',
        ),
      ),
    );
    expect(root.readAsBytesSync(), priorRoot);
    expect(docs.readAsBytesSync(), priorDocs);
  });

  test(
    'rejects every release operation for a direct push or merge and keeps later notes',
    () async {
      final repo = _repo();
      repo.git(['switch', '-c', 'side']);
      repo.pr(50, '- Side branch note.', {'side.txt': 'Side.'});
      repo.git(['switch', 'main']);
      final unknown = repo.commit('docs: cut version 0.20.2', {
        'code.dart': 'Code.',
      });
      repo.git(['merge', '--no-ff', '--no-edit', 'side']);
      final merge = repo.head;
      final good = repo.pr(51, '- Keep the later note.');
      final review = repo.file('.git/clpre-review.md')
        ..writeAsStringSync(
          '## Release notes review\n- $unknown Keep as internal maintenance.\n',
        );
      final curated = repo.file('.git/clpre-curated.md')
        ..writeAsStringSync('- Keep the later note.\n- An editorial note.\n');
      final outputs = {
        for (final path in [_root, _docs, _archive])
          path: repo.file(path).readAsBytesSync(),
      };
      for (final args in [
        repo.args(),
        repo.args(write: true),
        repo.args(write: true, curated: curated.path),
        repo.args(write: true, curated: curated.path, review: review.path),
        repo.args(verify: review.path),
      ]) {
        await expectLater(
          _collect(repo, args),
          throwsA(
            allOf([
              _formatError('WARNING $unknown: missing final PR number'),
              _formatError('WARNING $merge: unsupported main commit shape'),
              _formatError(
                '"sha":"$good","pr":51,"source":"git","disposition":"included"',
              ),
              _formatError('INCOMPLETE'),
              isNot(_formatError('Side branch note.')),
              isNot(_formatError('## Release notes input')),
            ]),
          ),
        );
      }
      for (final entry in outputs.entries) {
        expect(repo.file(entry.key).readAsBytesSync(), entry.value);
      }
      expect(repo.file('.git/cps-changelog-write.lock').existsSync(), isFalse);
    },
  );

  for (final (number, sha, digest) in [
    (
      2093,
      '5804c8fedc4d3891af87030039b956a606557a8b',
      '48987105406d8e6a6922fb86fb2d603566e5adc565cba0770a0c04f869a6c9e3',
    ),
    (
      2109,
      '030220c111a10416390d97981a72f93756738de7',
      '2300506502f8388889c6d2a418c4b3afd381bf7ad137756234f279bda08758e4',
    ),
  ]) {
    test(
      'collects the landed #$number wrap ($sha) without API access',
      () async {
        final repo = _repo();
        final landed = _changelogFixture('pr_${number}_changelog_landed');
        final authored = _changelogFixture('pr_${number}_changelog_authored');
        final bullet = parsePrChangelog(authored).bullets.single;
        expect(() => parsePrChangelog(landed), throwsFormatException);
        final commit = repo.commit(
          'Change (#$number)\n\n$landed\n$_coauthorBlock\n$_signoff',
        );

        final output = await _collect(repo, repo.args());
        expect(_ledgerRow(output, number), {
          'sha': commit,
          'pr': number,
          'source': 'git',
          'disposition': 'included',
          'sectionSha256': digest,
          'bullets': [
            {'target': 'core', 'text': bullet.text},
          ],
        });
        expect(_draft(output), contains('- ${bullet.text}\n'));
      },
    );
  }

  group('ambiguous landed dash', () {
    const number = 4;
    late _Repo repo;
    late String commit;
    late String landed;
    late List<String> lines;

    setUp(() {
      repo = _repo();
      landed = _changelogFixture('landed_changelog_dash');
      commit = repo.commit('Change (#$number)\n\n$landed');
      lines = landed
          .split('\n')
          .where((line) => line.startsWith('- '))
          .toList();
    });

    test('uses the verified authored one- and two-bullet forms', () async {
      expect(parsePrChangelog(landed).bullets, hasLength(2));
      final inputs = [
        ['${lines.first}  ${lines.last}'],
        lines,
      ];
      final receipts = <String>[];
      for (final bullets in inputs) {
        final body = '## Changelog\n${bullets.join('\n')}';
        final pull = _pull(number, commit, body: body);
        final calls = <String>[];
        final output = await _collect(repo, repo.args(), {
          'commits/$commit/pulls': [
            [pull],
          ],
          'pulls/$number': pull,
        }, calls);
        expect(calls, ['commits/$commit/pulls', 'pulls/$number']);
        final ledger = _ledgerRow(output, number);
        expect(ledger['source'], 'api');
        expect(ledger['disposition'], 'included');
        expect(ledger['bullets'], [
          for (final bullet in bullets)
            {'target': 'core', 'text': bullet.substring(2)},
        ]);
        expect(output, contains('WARNING $commit (#$number):'));
        expect(output, contains('ambiguous landed Changelog boundary'));
        expect(_draft(output), contains('${bullets.join('\n')}\n'));
        receipts.add(_receiptBlock(output));
      }
      expect(receipts.first, isNot(receipts.last));
    });

    test(
      'blocks missing or invalid provenance before rendering or writing',
      () async {
        final before = repo.file(_root).readAsBytesSync();
        final docs = repo.file(_docs).readAsBytesSync();
        final matches = 'commits/$commit/pulls';
        for (final (responses, message) in [
          (
            {
              matches: [[]],
            },
            'no matching merged main PR association',
          ),
          (
            {
              matches: [
                [_pull(number, commit)],
              ],
              'pulls/$number': _pull(number, repo.activation, body: landed),
            },
            'PR detail conflicts with the commit association',
          ),
        ]) {
          await expectLater(
            _collect(repo, repo.args(write: true), responses),
            throwsA(
              allOf([
                _formatError('$commit (#$number)'),
                _formatError('ambiguous landed Changelog boundary'),
                _formatError(message),
                isNot(_formatError('## Release notes input')),
                isNot(_formatError('## 0.20.3')),
              ]),
            ),
          );
          expect(repo.file(_root).readAsBytesSync(), before);
          expect(repo.file(_docs).readAsBytesSync(), docs);
        }
      },
    );
  });

  test('blocks writing when a joined landed bullet opens a comment', () async {
    final repo = _repo();
    final commit = repo.pr(
      4,
      '\n- Keep `a visible in the rendered release notes when parsing backtick xy\n'
      'b `<!--` and everything after this is hidden in rendered Markdown',
    );
    repo.pr(5, '\n- Second note stays visible.');
    final before = {
      for (final path in [_root, _docs])
        path: repo.file(path).readAsBytesSync(),
    };

    await expectLater(
      _collect(repo, repo.args(write: true), {
        'commits/$commit/pulls': [[]],
      }),
      throwsA(
        allOf([
          _formatError('WARNING $commit (#4): no matching merged main PR'),
          _formatError('INCOMPLETE'),
        ]),
      ),
    );
    for (final entry in before.entries) {
      expect(repo.file(entry.key).readAsBytesSync(), entry.value);
    }
  });

  test('association fallback rejects manually wrapped API text', () async {
    final repo = _repo();
    final commit = repo.commit('Missing landed section (#4)');
    final pull = _pull(
      4,
      commit,
      body: _changelogFixture('pr_2109_changelog_landed'),
    );
    await expectLater(
      _collect(repo, repo.args(), {
        'commits/$commit/pulls': [
          [pull],
        ],
        'pulls/4': pull,
      }),
      throwsA(_formatError('associated PR has no valid Changelog section')),
    );
  });

  test(
    'uses paginated association fallback and the exact merged main PR',
    () async {
      final repo = _repo();
      final commit = repo.commit('Title with (#91) (#4)');
      final pull = _pull(4, commit, body: '## Changelog\n- Recovered note.');
      final output = await _collect(repo, repo.args(), {
        'commits/$commit/pulls': [
          [_pull(91, commit, branch: 'side')],
          [pull],
        ],
        'pulls/4': pull,
      });
      expect(
        output,
        contains('"pr":4,"source":"api","disposition":"included"'),
      );
      expect(output, contains('"sectionSha256"'));
      expect(_draft(output), contains('Recovered note.'));
    },
  );

  for (final (kind, missingFirst, missingLast, numbered, envelopeNote) in [
    (
      'planner replay with envelope N/A',
      true,
      false,
      true,
      'N/A: Contains the constituent PRs listed below.',
    ),
    (
      'first member with envelope union',
      true,
      false,
      true,
      '- Envelope union.',
    ),
    ('last member at the envelope SHA', false, true, true, '- Envelope union.'),
    ('sole member at the envelope SHA', true, true, true, '- Envelope union.'),
    ('missing anchored suffix', true, true, false, '- Envelope union.'),
  ]) {
    test('blocks batch fallback for $kind', () async {
      final repo = _repo();
      final a = missingFirst
          ? repo.commit(
              numbered ? 'One mentions (#91) (#4)' : 'One (#4) in prose',
            )
          : repo.pr(4, '- First constituent note.');
      final b = missingLast && missingFirst
          ? a
          : missingLast
          ? repo.commit('Two (#5)')
          : repo.pr(5, '- Second constituent note.');
      final bad = missingFirst ? a : b;
      final number = numbered ? (missingFirst ? 4 : 5) : null;
      final wrapper = _pull(999990, b, body: '## Changelog\n$envelopeNote');
      final calls = <String>[];
      final outputs = {
        for (final path in [_root, _docs, _archive])
          path: repo.file(path).readAsStringSync(),
      };
      final result = _collect(repo, repo.args(write: true), {
        'commits/$a/pulls': [
          [wrapper],
        ],
        'commits/$b/pulls': [
          [wrapper],
        ],
        'pulls/999990': wrapper,
      }, calls);
      await expectLater(
        result,
        throwsA(
          allOf([
            _formatError('"sha":"$bad","pr":$number'),
            _formatError('"disposition":"unresolved"'),
            if (a != b)
              _formatError(
                missingFirst
                    ? 'Second constituent note.'
                    : 'First constituent note.',
              ),
          ]),
        ),
      );
      expect(calls, isNot(contains('pulls/999990')));
      for (final entry in outputs.entries) {
        expect(repo.file(entry.key).readAsStringSync(), entry.value);
      }
    });
  }

  test(
    'renders validated constituents offline one time in their landed order',
    () async {
      final repo = _repo();
      repo.pr(4, '- First constituent note.');
      repo.pr(5, '- Second constituent note.');
      final result = await _collect(repo, repo.args());
      expect(
        _draft(result),
        startsWith(
          '## 0.20.3\n\n- First constituent note.\n- Second constituent note.\n',
        ),
      );
      expect('constituent note.'.allMatches(_draft(result)), hasLength(2));
    },
  );

  test('reports an invalid associated body as unresolved', () async {
    final repo = _repo();
    final invalid = repo.commit('Unusable pull request (#4)');
    final pull = _pull(4, invalid, body: '## Changelog\n- ');
    await expectLater(
      _collect(repo, repo.args(write: true), {
        'commits/$invalid/pulls': [
          [pull],
        ],
        'pulls/4': pull,
      }),
      throwsA(
        allOf(
          _formatError(
            'WARNING $invalid (#4): associated PR has no valid Changelog section',
          ),
          _formatError('"disposition":"unresolved"'),
        ),
      ),
    );
  });

  test('blocks a matching exact PR shared by adjacent commits', () async {
    final repo = _repo();
    final first = repo.pr(4, '- Valid member.');
    final last = repo.commit('Missing body (#5)');
    final envelope = _pull(
      5,
      last,
      body: '## Changelog\nN/A: Contains constituent PRs.',
    );
    final calls = <String>[];
    await expectLater(
      _collect(repo, repo.args(), {
        'commits/$first/pulls': [
          [envelope],
        ],
        'commits/$last/pulls': [
          [envelope],
        ],
        'pulls/5': envelope,
      }, calls),
      throwsA(_formatError('WARNING $last (#5): shared batch association')),
    );
    expect(calls, isNot(contains('pulls/5')));
  });

  test('rejects ambiguity between an exact PR and a rebase envelope', () async {
    final repo = _repo();
    final first = repo.commit('Missing body (#4)');
    final last = repo.pr(5, '- Last commit.');
    final exact = _pull(4, first, body: '## Changelog\n- Exact PR.');
    final envelope = _pull(10, last, body: '## Changelog\n- Batch PR.');
    await expectLater(
      _collect(repo, repo.args(), {
        'commits/$first/pulls': [
          [exact],
          [envelope],
        ],
        'commits/$last/pulls': [
          [envelope],
        ],
        'pulls/4': exact,
        'pulls/10': envelope,
      }),
      throwsA(
        _formatError(
          '$first (#4): ambiguous merged main PR associations (#4, #10)',
        ),
      ),
    );
  });

  test('rejects conflicting merge SHAs for the same PR across pages', () async {
    final repo = _repo();
    final commit = repo.commit('Missing body (#4)');
    final valid = _pull(4, commit, body: '## Changelog\n- Exact detail.');
    await expectLater(
      _collect(repo, repo.args(), {
        'commits/$commit/pulls': [
          [valid],
          [_pull(4, repo.activation)],
        ],
        'pulls/4': valid,
      }),
      throwsA(
        _formatError(
          '$commit (#4): PR association has conflicting merge commits',
        ),
      ),
    );
  });

  test('rejects a subject PR associated with the wrong merge SHA', () async {
    final repo = _repo();
    final commit = repo.commit('Missing body (#4)');
    final unrelated = repo.pr(5, '- Later squash.');
    await expectLater(
      _collect(repo, repo.args(), {
        'commits/$commit/pulls': [
          [_pull(4, unrelated)],
        ],
        'commits/$unrelated/pulls': [[]],
      }),
      throwsA(
        _formatError('$commit (#4): PR association has the wrong merge commit'),
      ),
    );
  });

  test(
    'ignores an envelope whose merge commit precedes the candidate',
    () async {
      final repo = _repo();
      final earlier = repo.pr(3, '- Landed earlier.');
      final commit = repo.commit('Missing body (#4)');
      final envelope = _pull(
        10,
        earlier,
        body: '## Changelog\n- Earlier batch.',
      );
      await expectLater(
        _collect(repo, repo.args(), {
          'commits/$commit/pulls': [
            [envelope],
          ],
        }),
        throwsA(
          allOf(
            _formatError('WARNING $commit (#4): no matching merged main PR'),
            isNot(_formatError('Earlier batch.')),
          ),
        ),
      );
    },
  );

  for (final mismatch in ['sha', 'repository', 'branch']) {
    test('rejects a fallback detail with the wrong $mismatch', () async {
      final repo = _repo();
      final commit = repo.commit('Missing body (#4)');
      final detail = _pull(
        4,
        mismatch == 'sha' ? repo.activation : commit,
        body: '## Changelog\n- Wrong identity.',
        repository: mismatch == 'repository'
            ? 'another/llamadart'
            : 'leehack/llamadart',
        branch: mismatch == 'branch' ? 'side' : 'main',
      );
      await expectLater(
        _collect(repo, repo.args(), {
          'commits/$commit/pulls': [
            [_pull(4, commit)],
          ],
          'pulls/4': detail,
        }),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('$commit (#4): PR detail conflicts'),
          ),
        ),
      );
    });
  }

  test(
    'fails with commit identity on GitHub errors or truncated pages',
    () async {
      final repo = _repo();
      final commit = repo.commit('Missing body (#4)');
      for (final result in [
        const HttpException('rate limited'),
        [[], 'truncated'],
      ]) {
        await expectLater(
          _collect(repo, repo.args(), {'commits/$commit/pulls': result}),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('$commit (#4)'),
            ),
          ),
        );
      }
    },
  );

  for (final kind in ['exact', 'partial', 'extra']) {
    test('$kind revert has the right disposition', () async {
      final repo = _repo();
      repo.pr(3, '- Context.', {'one.txt': 'Old.\n', 'two.txt': 'Old.\n'});
      final target = repo.pr(4, '- Original feature.', {
        'one.txt': 'New.\n',
        'two.txt': 'New.\n',
      });
      final revert = repo.commit(
        'Reverse part or all (#5)\n\n## Changelog\n- Reversal note.\n\nReverts-Commit: $target',
        {
          'one.txt': 'Old.\n',
          if (kind != 'partial') 'two.txt': 'Old.\n',
          if (kind == 'extra') 'other.txt': 'Extra.\n',
        },
      );
      final output = await _collect(repo, repo.args());
      final draft = _draft(output);
      if (kind == 'exact') {
        expect(draft, isNot(contains('Original feature.')));
        expect(draft, isNot(contains('Reversal note.')));
        expect(output, contains('"disposition":"exact-revert"'));
        expect(output, contains('"disposition":"reverted"'));
      } else {
        expect(draft, contains('Original feature.'));
        expect(draft, contains('Reversal note.'));
        expect(
          output,
          contains('WARNING $revert (#5): revert of $target (target #4)'),
        );
      }
    });
  }

  test('keeps all notes when an exact revert has another bullet', () async {
    final repo = _repo();
    final target = repo.pr(4, '- Original feature.', {'one.txt': 'New.\n'});
    repo.file('one.txt').deleteSync();
    final revert = repo.commit(
      'Revert (#5)\n\nThis reverts commit $target.\n\n## Changelog\n'
      '- Reverted feature.\n- Separate user-visible effect.',
    );
    final result = await _collect(repo, repo.args());
    expect(result, contains('WARNING $revert (#5)'));
    expect(_draft(result), contains('Original feature.'));
    expect(_draft(result), contains('Separate user-visible effect.'));
  });

  test('warns and keeps both notes for a GitHub UI revert (ADV6)', () async {
    final repo = _repo();
    final original = repo.pr(4, '- Original feature.', {'one.txt': 'New.\n'});
    repo.file('one.txt').deleteSync();
    final revert = repo.commit(
      'Revert "Change (#4)" (#5)\n\nReverts leehack/llamadart#4\n\n'
      '## Changelog\n- Reverted feature.',
    );
    final output = await _collect(repo, repo.args());
    expect(
      output,
      contains('WARNING $revert (#5): GitHub revert of leehack/llamadart#4'),
    );
    expect(
      _draft(output),
      contains('- Original feature.\n- Reverted feature.'),
    );
    final jsonLines = const LineSplitter().convert(output);
    final previous = repo.git(['rev-parse', '${repo.from}^{commit}']).trim();
    final canonical = [
      jsonEncode({
        'version': '0.20.3',
        'previousTag': repo.from,
        'previousSha': previous,
        'through': revert,
        'cutoverTag': repo.from,
        'cutoverSha': repo.boundary,
        'activationSha': repo.activation,
      }),
      ...jsonLines.where((line) => line.startsWith('{')),
      jsonEncode({
        'sha': revert,
        'pr': 5,
        'reviewCode': 'github-revert',
        'reviewShas': [revert, original],
        'reference': 'leehack/llamadart#4',
      }),
    ];
    final digest = sha256.convert(utf8.encode('${canonical.join('\n')}\n'));
    expect(_receiptBlock(output), contains('Input-SHA256: $digest'));
  });

  test('keeps the chain for a partial revert of a revert', () async {
    final repo = _repo();
    final target = repo.pr(4, '- Original feature.', {
      'one.txt': 'First.\n',
      'two.txt': 'Second.\n',
    });
    repo.file('one.txt').deleteSync();
    repo.file('two.txt').deleteSync();
    final reversal = repo.commit(
      'Revert (#5)\n\nThis reverts commit $target.\n\n## Changelog\n- Reverted feature.',
    );
    final partial = repo.commit(
      'Partly restore (#6)\n\nThis reverts commit $reversal.\n\n## Changelog\n- Partly restored feature.',
      {'one.txt': 'First.\n'},
    );
    final result = await _collect(repo, repo.args());
    expect(result, contains('WARNING $partial (#6)'));
    expect(_draft(result), contains('Original feature.'));
    expect(_draft(result), contains('Reverted feature.'));
    expect(_draft(result), contains('Partly restored feature.'));
  });

  test(
    'keeps both notes when only the API body claims an exact inverse',
    () async {
      final repo = _repo();
      final target = repo.pr(4, '- Original feature.', {'one.txt': 'New.\n'});
      repo.file('one.txt').deleteSync();
      final revert = repo.commit('Reverse a feature (#5)');
      final pull = _pull(
        5,
        revert,
        body:
            'This reverts commit $target.\n\n## Changelog\n- Revert the feature.',
      );
      final result = await _collect(repo, repo.args(), {
        'commits/$target/pulls': [
          [_pull(4, target)],
        ],
        'commits/$revert/pulls': [
          [pull],
        ],
        'pulls/5': pull,
      });
      expect(result, contains('WARNING $revert (#5): revert of $target'));
      expect(_draft(result), contains('Original feature.'));
      expect(_draft(result), contains('Revert the feature.'));
    },
  );

  test('revert of an exact revert restores the original once', () async {
    final repo = _repo();
    final target = repo.pr(4, '- Original feature.', {'one.txt': 'New.\n'});
    repo.file('one.txt').deleteSync();
    final reversal = repo.commit(
      'Revert (#5)\n\nThis reverts commit $target.\n\n## Changelog\n- Reverted feature.',
    );
    repo.commit(
      'Restore (#6)\n\nThis reverts commit $reversal.\n\n## Changelog\n- Restored feature.',
      {'one.txt': 'New.\n'},
    );
    final draft = _draft(await _collect(repo, repo.args()));
    expect('Original feature.'.allMatches(draft), hasLength(1));
    expect(draft, isNot(contains('Reverted feature.')));
    expect(draft, isNot(contains('Restored feature.')));
  });

  test(
    'keeps reversals of shipped notes and does not infer a revert from a subject',
    () async {
      final repo = _repo();
      final shipped = repo.git(['rev-parse', '${repo.from}^{commit}']).trim();
      repo.commit(
        'Revert shipped change (#4)\n\nThis reverts commit $shipped.\n\n## Changelog\n- Reversed a shipped change.',
      );
      repo.commit('Revert (#5)\n\n## Changelog\n- Ordinary note.');
      final draft = _draft(await _collect(repo, repo.args()));
      expect(draft, contains('Reversed a shipped change.'));
      expect(draft, contains('Ordinary note.'));
    },
  );

  test('an inverse does not account for a missing batch member', () async {
    final repo = _repo();
    final a = repo.commit('One (#4)', {'one.txt': 'New.\n'});
    final b = repo.commit('Two (#5)');
    repo.file('one.txt').deleteSync();
    final revert = repo.commit(
      'Revert (#6)\n\nThis reverts commit $a.\n\n## Changelog\n- Reverted batch constituent.',
    );
    final wrapper = _pull(10, b, body: '## Changelog\n- Batch union.');
    await expectLater(
      _collect(repo, repo.args(), {
        'commits/$a/pulls': [
          [wrapper],
        ],
        'commits/$b/pulls': [
          [wrapper],
        ],
        'pulls/10': wrapper,
      }),
      throwsA(
        allOf([
          _formatError('WARNING $a (#4): no matching merged main PR'),
          _formatError('WARNING $revert (#6): revert of $a (target #4)'),
          _formatError('Reverted batch constituent.'),
          isNot(_formatError('Batch union.')),
        ]),
      ),
    );
  });
}

final class _FailSecondReplacement extends IOOverrides {
  _FailSecondReplacement(this.destination, this.beforeFailure);

  final String destination;
  final void Function() beforeFailure;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    return file.uri.pathSegments.last == 'next'
        ? _StagedFile(file, destination, beforeFailure)
        : file;
  }
}

class _StagedFile implements File {
  _StagedFile(this.file, this.destination, this.beforeFailure);

  final File file;
  final String destination;
  final void Function() beforeFailure;

  @override
  void writeAsStringSync(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) => file.writeAsStringSync(
    contents,
    mode: mode,
    encoding: encoding,
    flush: flush,
  );

  @override
  File renameSync(String newPath) {
    if (newPath == destination) {
      beforeFailure();
      throw const FileSystemException(
        'Fixture refused the second replacement.',
      );
    }
    return file.renameSync(newPath);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<String> _collect(
  _Repo repo,
  List<String> arguments, [
  Map<String, Object?> responses = const {},
  List<String>? calls,
]) => runPrChangelogCollector(
  arguments,
  directory: repo.dir,
  lookup: (path, {required paginate}) async {
    final endpoint = path.substring('repos/leehack/llamadart/'.length);
    expect(paginate, endpoint.startsWith('commits/'));
    calls?.add(endpoint);
    expect(
      responses,
      contains(endpoint),
      reason: 'Unexpected GitHub lookup: $endpoint',
    );
    final response = responses[endpoint];
    if (response is Exception) throw response;
    return response;
  },
);

Map<String, Object?> _pull(
  int number,
  String sha, {
  String? body,
  bool merged = true,
  String branch = 'main',
  String repository = 'leehack/llamadart',
}) => {
  'number': number,
  'merge_commit_sha': sha,
  'merged_at': merged ? '2026-11-19T00:00:00Z' : null,
  'base': {
    'ref': branch,
    'repo': {'full_name': repository},
  },
  'head': {
    'repo': {'full_name': 'fork/llamadart'},
  },
  'body': body,
};
