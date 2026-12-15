@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../../tool/testing/check_released_changelog_sections.dart';

const _notFound = '{"error":{"code":"NotFound"}}';
const _repoName = 'leehack/llamadart';
const _root = 'CHANGELOG.md';
const _docs = 'website/docs/changelog/recent-releases.md';
const _published = '## 1.2.3\n\n- Shipped.\n\n## 1.1.2\n\n- Older.\n';
const _archive = '## 1.0.0\n\n- Archived.\n';
const _new = '## 1.2.4\n\n- New.\n\n';
const _marker =
    '{"tag":"v1.2.3","commit":"1111111111111111111111111111111111111111"}';

const _pending = '## Unreleased\n\n- Seed.\n\n';
const _legacyDescription =
    'This page keeps the unreleased changes and the current and previous minor.\n\n';
const _legacyAttributes = """
# Other attributes
# Keep both sides' `## Unreleased` bullets in local merges and rebases. Union
# keeps both sides of any conflicting edit too, so resolve release-prep edits
# by hand (see website/docs/maintainers/release-workflow.md).
/CHANGELOG.md merge=union
/website/docs/changelog/recent-releases.md merge=union

""";

class _Repo {
  _Repo.seed({bool activated = true}) : root = _directory() {
    final template = root.createTempSync('empty-template-');
    try {
      git(['init', '-q', '-b', 'main', '--template=${template.path}']);
    } finally {
      template.deleteSync();
    }
    file('.git/config').writeAsStringSync('''
[core]
  fsync = none
[gc]
  auto = 0
''', mode: FileMode.append);
    base = commit({
      _root: '# Releases\n\n$_published',
      _docs: _published,
      changelogArchive: _archive,
      if (activated) changelogCutover: _marker,
      'pubspec.yaml': 'name: llamadart\nversion: 1.2.3\n',
      'packages/genkit_llamadart/file.txt': 'genkit\n',
    });
    if (!activated) {
      git(['tag', 'v1.2.3']);
      base = commit({
        _root: '# Releases\n\n$_pending$_published',
        _docs: '$_legacyDescription$_pending$_published',
        '.gitattributes': _legacyAttributes,
      });
    }
  }

  _Repo.copyFrom(_Repo seed) : root = _directory(), base = seed.base {
    for (final entry in seed.root.listSync(
      recursive: true,
      followLinks: false,
    )) {
      final destination =
          '${root.path}${entry.path.substring(seed.root.path.length)}';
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

  static Directory _directory() {
    final directory = Directory.systemTemp.createTempSync('clact2-policy-');
    addTearDown(() => directory.deleteSync(recursive: true));
    return directory;
  }

  static final _commitSha = RegExp(r'^[0-9a-f]{40}$');
  final Directory root;
  late String base;

  String git(List<String> args) {
    final result = Process.runSync(
      'git',
      ['-c', 'commit.gpgsign=false', '-c', 'core.autocrlf=false', ...args],
      workingDirectory: root.path,
      environment: {
        'GIT_AUTHOR_NAME': 'Fixture',
        'GIT_AUTHOR_EMAIL': 'fixture@example.invalid',
        'GIT_COMMITTER_NAME': 'Fixture',
        'GIT_COMMITTER_EMAIL': 'fixture@example.invalid',
      },
    );
    if (result.exitCode != 0) fail('git ${args.join(' ')}: ${result.stderr}');
    return (result.stdout as String).trim();
  }

  File file(String name) => File('${root.path}/$name');

  String _readHeadSha() {
    var head = file('.git/HEAD').readAsStringSync().trim();
    if (head.startsWith('ref: ')) {
      final ref = file('.git/${head.substring(5)}');
      if (ref.existsSync()) head = ref.readAsStringSync().trim();
    }
    return _commitSha.hasMatch(head) ? head : git(['rev-parse', 'HEAD']);
  }

  String commit(Map<String, String> changes) {
    for (final entry in changes.entries) {
      file(entry.key)
        ..createSync(recursive: true)
        ..writeAsStringSync(entry.value);
    }
    git(['add', '-A']);
    git(['commit', '-qm', 'Fixture', '--allow-empty']);
    return _readHeadSha();
  }

  String prep({
    String version = '1.2.4',
    Map<String, String> edits = const {},
  }) {
    final notes = '## $version\n\n- New.\n\n$_published';
    return commit({
      'pubspec.yaml': 'name: llamadart\nversion: $version\n',
      _root: '# Releases\n\n$notes',
      _docs: notes,
      ...edits,
    });
  }

  Future<List<String>> check(
    String head, {
    bool prep = false,
    String repo = _repoName,
    String? eventBase,
    void Function(String)? log,
    GithubLookup? lookup,
    RecoveryTagLookup? tags,
    RecoveryPubGet? pub,
    String? proposedMerge,
    String baseRef = 'main',
    String headRef = 'fixture',
  }) {
    final event = {
      'pull_request': {
        'base': {'sha': eventBase ?? base, 'ref': baseRef},
        'head': {
          'sha': head,
          'ref': headRef,
          'repo': {'full_name': repo},
        },
        'labels': [
          if (prep) {'name': 'release-prep'},
        ],
      },
    };
    return checkReleasedChangelogSections(
      root,
      event,
      repository: _repoName,
      log: log,
      lookup:
          lookup ??
          ((_, {required paginate}) => fail("Unexpected GitHub lookup")),
      tags: tags ?? ((_) => fail("Unexpected tag lookup")),
      pub: pub ?? ((_) => fail("Unexpected pub.dev lookup")),
      proposedMerge: proposedMerge,
    );
  }
}

class _RecoveryFixture {
  _RecoveryFixture(
    this.repo, {
    this.version = '1.2.4',
    this.baseRef = 'main',
    Map<String, String> prepEdits = const {},
    Map<String, String> beforeEdits = const {},
    Map<String, String> publishedEdits = const {},
    bool twoParents = false,
  }) {
    if (baseRef != 'main') repo.git(['switch', '-c', baseRef]);
    if (publishedEdits.isNotEmpty) repo.base = repo.commit(publishedEdits);
    repo.git(['tag', 'v1.2.3']);
    remote = Directory.systemTemp.createTempSync('w2117-remote-');
    addTearDown(() => remote.deleteSync(recursive: true));
    repo.git(['init', '--bare', remote.path]);
    original = repo.base;
    tag('v1.2.3', original);
    before = repo.commit({'ordinary.txt': 'keep this\n', ...beforeEdits});
    final single = repo.prep(
      version: version,
      edits: {'README.md': 'attempt\n', ...prepEdits},
    );
    prep = twoParents
        ? repo.git([
            'commit-tree',
            '$single^{tree}',
            '-p',
            before,
            '-p',
            original,
            '-m',
            'Two-parent prep',
          ])
        : single;
    if (twoParents) repo.git(['checkout', '--detach', prep]);
    repo.base = repo.commit({'later.txt': 'also keep this\n'});
  }

  final _Repo repo;
  final String version;
  final String baseRef;
  late final Directory remote;
  late final String original;
  late final String before;
  late final String prep;
  String get path => 'tool/release/recoveries/$prep.json';
  final _proposedMerges = <(String, String), String>{};

  void tag(String name, String sha) {
    repo.git([
      '--git-dir=${remote.path}',
      'fetch',
      '--no-tags',
      repo.root.path,
      sha,
    ]);
    repo.git([
      '--git-dir=${remote.path}',
      'update-ref',
      'refs/tags/$name',
      sha,
    ]);
  }

  Map<String, Object> pullDetail({String? headRef, String? pullBase}) => {
    'number': 42,
    'merged': true,
    'merge_commit_sha': prep,
    'head': {
      'ref': headRef ?? 'release/prep-$version',
      'repo': {'full_name': _repoName},
    },
    'base': {
      'ref': pullBase ?? baseRef,
      'sha': original,
      'repo': {'full_name': _repoName},
    },
  };

  Map<String, Object> activity(String tip, {int id = 10}) => {
    'id': id,
    'ref': 'refs/heads/$baseRef',
    'activity_type': 'pr_merge',
    'before': tip,
    'after': prep,
  };

  String record({String? markerVersion, String? markerBefore}) =>
      '${jsonEncode({'version': markerVersion ?? version, 'prep': prep, 'before': markerBefore ?? before, 'pr': 42})}\n';

  String recovery({
    String? markerBefore,
    String? recordPath,
    String? recordContents,
    bool wider = false,
    Map<String, String> edits = const {},
  }) {
    repo.git(['checkout', '--detach', repo.base]);
    final parents = repo
        .git(['rev-list', '--parents', '-n', '1', prep])
        .split(' ');
    repo.git([
      'revert',
      '--no-commit',
      if (parents.length > 2) ...['-m', '1'],
      prep,
    ]);
    if (wider) repo.git(['rm', 'ordinary.txt']);
    return repo.commit({
      (recordPath ?? path):
          recordContents ?? record(markerBefore: markerBefore),
      ...edits,
    });
  }

  Future<List<String>> check(
    String head, {
    Object? pages,
    Map<String, Object>? pull,
    List<Map<String, Object>>? timeline,
    Object? releases,
    RecoveryPubGet? pub,
    String? eventBase,
    String? proposedMerge,
    bool routed = false,
    String repository = _repoName,
    bool failActivity = false,
  }) => repo.check(
    head,
    repo: repository,
    prep: routed,
    eventBase: eventBase,
    baseRef: baseRef,
    proposedMerge:
        proposedMerge ??
        _proposedMerges.putIfAbsent(
          (head, eventBase ?? repo.base),
          () => repo.git([
            'commit-tree',
            '$head^{tree}',
            '-p',
            eventBase ?? repo.base,
            '-p',
            head,
            '-m',
            'Proposed recovery',
          ]),
        ),
    lookup: (endpoint, {required paginate}) async {
      if (endpoint == 'repos/$_repoName/pulls/42') {
        expect(paginate, isFalse);
        return pull ?? pullDetail();
      }
      if (endpoint == 'repos/$_repoName/issues/42/timeline?per_page=100' &&
          timeline != null) {
        expect(paginate, isTrue);
        return [timeline];
      }
      if (endpoint.startsWith('repos/$_repoName/activity?')) {
        expect(paginate, isTrue);
        final encodedRef = Uri.encodeQueryComponent('refs/heads/$baseRef');
        expect(
          endpoint,
          'repos/$_repoName/activity?ref=$encodedRef&activity_type=pr_merge&per_page=100',
        );
        if (failActivity) throw const FormatException('GitHub read failed.');
        return pages ??
            [
              [activity(before)],
            ];
      }
      if (endpoint == 'repos/$_repoName/releases?per_page=100') {
        expect(paginate, isTrue);
        return releases ?? [<Object>[]];
      }
      fail('Unexpected endpoint $endpoint');
    },
    tags: (refs) async =>
        repo.git(['ls-remote', '--tags', remote.path, ...refs]),
    pub: pub ?? ((_) async => (status: 404, body: _notFound)),
  );
}

void main() {
  late _Repo repo;
  late _Repo seed;

  setUpAll(() {
    seed = _Repo.seed();
    final seedRefs = seed.git(['show-ref', '--head']);
    addTearDown(() {
      expect(seed.git(['show-ref', '--head']), seedRefs, reason: 'Seed refs');
      expect(
        seed.git(['status', '--porcelain']),
        isEmpty,
        reason: 'Seed status',
      );
    });
    final probe = _Repo.copyFrom(seed);
    expect(probe._readHeadSha(), probe.git(['rev-parse', 'HEAD']));
    probe.git(['pack-refs', '--all']);
    expect(probe._readHeadSha(), probe.git(['rev-parse', 'HEAD']));
    probe.git(['checkout', '--detach', 'HEAD']);
    expect(probe._readHeadSha(), probe.git(['rev-parse', 'HEAD']));
  });
  setUp(() => repo = _Repo.copyFrom(seed));

  test(
    'an exact unpublished prep recovery preserves ordinary main work',
    () async {
      final fixture = _RecoveryFixture(repo, prepEdits: {_root: 'malformed\n'});
      final head = fixture.recovery();
      expect(await fixture.check(head), isEmpty);
      expect(await fixture.check(head), isEmpty);
      expect(repo.file('ordinary.txt').readAsStringSync(), 'keep this\n');
      expect(repo.file('later.txt').readAsStringSync(), 'also keep this\n');
      expect(await fixture.check(head, proposedMerge: head), [
        contains('tested merge'),
      ]);
      expect(await fixture.check(head, routed: true), [
        contains('ordinary same-repository'),
      ]);
      expect(await fixture.check(head, repository: 'fork/repo'), [
        contains('ordinary same-repository'),
      ]);
      expect(checkReleasePrepTrees(repo.root, repo.base, head), [
        contains('preserve all'),
      ]);
    },
  );

  test(
    'rejects a tested recovery tree that differs from the PR head',
    () async {
      final fixture = _RecoveryFixture(repo);
      final exact = fixture.recovery();
      final head = repo.commit({'ordinary.txt': 'changed in the PR\n'});
      final testedMerge = repo.git([
        'commit-tree',
        '$exact^{tree}',
        '-p',
        repo.base,
        '-p',
        head,
        '-m',
        'Proposed recovery',
      ]);
      expect(await fixture.check(head, proposedMerge: testedMerge), [
        'The tested recovery tree differs from the PR head.',
      ]);
    },
  );

  test('proves unpublished recovery on the matching patch base', () async {
    final fixture = _RecoveryFixture(repo, baseRef: 'release/1.2.x');
    final head = fixture.recovery();
    expect(await fixture.check(head), isEmpty);
    expect(
      await fixture.check(head, pull: fixture.pullDetail(pullBase: 'main')),
      [contains('same-repository release/1.2.x prep')],
    );
    final wrongActivity = fixture.activity(fixture.before)
      ..['ref'] = 'refs/heads/main';
    expect(
      await fixture.check(
        head,
        pages: [
          [wrongActivity],
        ],
      ),
      [contains('Malformed GitHub release/1.2.x merge activity')],
    );
  });

  for (final (baseRef, version) in [
    ('release/1.3.x', '1.2.4'),
    ('release/1.2.x', '1.2.0'),
    ('release/1.2-prep', '1.2.4'),
  ]) {
    test('recovery rejects $version on $baseRef', () async {
      final fixture = _RecoveryFixture(
        repo,
        baseRef: baseRef,
        version: version,
      );
      expect(await fixture.check(fixture.recovery()), [
        contains(
          'Recovery version $version does not match the patch base $baseRef',
        ),
      ]);
    });
  }

  test(
    'recovery marker version must match the attempted core version',
    () async {
      final fixture = _RecoveryFixture(repo);
      final head = fixture.recovery(
        recordContents: fixture.record(markerVersion: '1.2.5'),
      );
      expect(await fixture.check(head), [
        contains('attempted stable core version'),
      ]);
    },
  );

  test('recovery record path must use the full prep SHA', () async {
    final fixture = _RecoveryFixture(repo);
    for (final path in [
      'tool/release/recoveries/${fixture.before}.json',
      'tool/release/recoveries/nested/${fixture.prep}.json',
      'tool/release/recoveries/${fixture.prep}.JSON',
      'tool/release/recoveries/${fixture.prep}',
    ]) {
      final head = fixture.recovery(recordPath: path);
      expect(await fixture.check(head), [
        contains('Invalid canonical'),
      ], reason: path);
    }
  });

  test('recovery record bytes must be canonical', () async {
    final fixture = _RecoveryFixture(repo);
    final canonical = fixture.record();
    final fields = jsonDecode(canonical) as Map<String, dynamic>;
    final variants = {
      'pretty-printed':
          '${const JsonEncoder.withIndent(' ').convert(fields)}\n',
      'reordered': '${jsonEncode({'prep': fields['prep'], ...fields})}\n',
      'missing newline': canonical.trimRight(),
      'CRLF': '${canonical.trimRight()}\r\n',
      'duplicate key': '{"version":"9.9.9",${canonical.substring(1)}',
      'extra key': '${jsonEncode({...fields, 'extra': 1})}\n',
      'uppercase SHA':
          '${jsonEncode({...fields, 'before': fixture.before.toUpperCase()})}\n',
      'string PR': '${jsonEncode({...fields, 'pr': '42'})}\n',
      'zero PR': '${jsonEncode({...fields, 'pr': 0})}\n',
      'prerelease version': fixture.record(markerVersion: '1.2.4-dev'),
    };
    expect(await fixture.check(fixture.recovery()), isEmpty);
    for (final entry in variants.entries) {
      repo.file(fixture.path).writeAsStringSync(entry.value);
      repo.git(['add', '--', fixture.path]);
      // Each candidate must introduce the record and reverse the prep
      // relative to the original event base.
      final head = repo.git([
        'commit-tree',
        repo.git(['write-tree']),
        '-p',
        repo.base,
        '-m',
        'Fixture',
      ]);
      expect(await fixture.check(head), [
        contains('Invalid canonical'),
      ], reason: entry.key);
    }
  });

  test('a prep that decreases the core version cannot be recovered', () async {
    final fixture = _RecoveryFixture(repo, version: '1.2.2');
    expect(await fixture.check(fixture.recovery()), [
      contains('attempted stable core version increase'),
    ]);
  });

  test(
    'label-routed recovery requires release-prep at the merge event',
    () async {
      final fixture = _RecoveryFixture(repo);
      final head = fixture.recovery();
      final pull = fixture.pullDetail(headRef: 'custom-prep');
      const label = {'name': 'release-prep'};
      const labeled = {'event': 'labeled', 'label': label};
      const unlabeled = {'event': 'unlabeled', 'label': label};
      final merged = {'event': 'merged', 'commit_id': fixture.prep};
      expect(
        await fixture.check(
          head,
          pull: pull,
          timeline: [labeled, merged, unlabeled],
        ),
        isEmpty,
      );
      for (final timeline in [
        [merged, labeled],
        [labeled, unlabeled, merged],
        [labeled],
      ]) {
        expect(await fixture.check(head, pull: pull, timeline: timeline), [
          contains('outside core prep routing at merge'),
        ], reason: '$timeline');
      }
      expect(
        await fixture.check(
          head,
          pull: pull,
          timeline: [labeled, merged, merged],
        ),
        [contains('Conflicting merged events')],
      );
    },
  );

  test(
    'a Genkit prep branch cannot recover as core even with the core label',
    () async {
      final fixture = _RecoveryFixture(repo);
      final head = fixture.recovery();
      expect(
        await fixture.check(
          head,
          pull: fixture.pullDetail(
            headRef: 'release/genkit_llamadart-prep-1.2.4',
          ),
          timeline: [
            {
              'event': 'labeled',
              'label': {'name': 'release-prep'},
            },
            {'event': 'merged', 'commit_id': fixture.prep},
          ],
        ),
        [contains('does not identify the same-repository main prep')],
      );
    },
  );

  test(
    'both exact inverses cannot substitute for the GitHub boundary',
    () async {
      final fixture = _RecoveryFixture(repo);
      final narrow = fixture.recovery();
      final wide = fixture.recovery(
        markerBefore: fixture.original,
        wider: true,
      );
      expect(await fixture.check(narrow), isEmpty);
      expect(await fixture.check(wide), [contains('prove one main commit')]);
      final rebase = [
        [fixture.activity(fixture.original)],
      ];
      expect(await fixture.check(narrow, pages: rebase), [
        contains('prove one main commit'),
      ]);
      expect(await fixture.check(wide, pages: rebase), [
        contains('prove one main commit'),
      ]);
    },
  );

  test(
    'rejects both claimed boundaries of a four-commit update like #2030',
    () async {
      repo.git(['tag', 'v1.2.3']);
      final original = repo.base;
      repo.commit({'first': 'ab\n'});
      repo.commit({'second': 'cd\n'});
      final parent = repo.commit({'third': 'ef\n'});
      final prep = repo.prep();
      repo.base = prep;
      final recoveryPath = 'tool/release/recoveries/$prep.json';
      for (final before in [original, parent]) {
        repo.git(['checkout', '--detach', prep]);
        repo.git([
          'restore',
          '--staged',
          '--worktree',
          '--source=$before',
          '.',
        ]);
        final head = repo.commit({
          recoveryPath:
              '${jsonEncode({'version': '1.2.4', 'prep': prep, 'before': before, 'pr': 2030})}\n',
        });
        final proposed = repo.git([
          'commit-tree',
          '$head^{tree}',
          '-p',
          prep,
          '-p',
          head,
          '-m',
          'Recovery',
        ]);
        final problems = await repo.check(
          head,
          proposedMerge: proposed,
          lookup: (endpoint, {required paginate}) async {
            if (!paginate) {
              return {
                'number': 2030,
                'merged': true,
                'merge_commit_sha': prep,
                'base': {
                  'ref': 'main',
                  'repo': {'full_name': _repoName},
                },
                'head': {
                  'ref': 'release/prep-1.2.4',
                  'repo': {'full_name': _repoName},
                },
              };
            }
            return [
              [
                {
                  'id': 50596625102,
                  'ref': 'refs/heads/main',
                  'activity_type': 'pr_merge',
                  'before': original,
                  'after': prep,
                },
              ],
            ];
          },
        );
        expect(problems, [contains('prove one main commit')]);
      }
    },
  );

  test(
    'rejects missing, malformed, conflicting or failed GitHub activity',
    () async {
      final fixture = _RecoveryFixture(repo);
      final head = fixture.recovery();
      for (final pages in [
        [[]],
        [],
        [
          [fixture.activity(fixture.before)],
          null,
        ],
        [
          [
            fixture.activity(fixture.before),
            fixture.activity(fixture.before, id: 11),
          ],
        ],
        [
          [
            {...fixture.activity(fixture.before), 'ref': 'refs/heads/other'},
          ],
        ],
        [
          [
            {...fixture.activity(fixture.before), 'activity_type': 'push'},
          ],
        ],
      ]) {
        expect(await fixture.check(head, pages: pages), isNotEmpty);
      }
      expect(await fixture.check(head, failActivity: true), [
        contains('GitHub read failed'),
      ]);
      expect(
        await fixture.check(
          head,
          pull: {...fixture.pullDetail(), 'number': 43},
        ),
        [contains('identify')],
      );
    },
  );

  test('a recorded two-parent main update cannot be recovered', () async {
    final fixture = _RecoveryFixture(repo, twoParents: true);
    expect(await fixture.check(fixture.recovery()), [
      contains('prove one main commit'),
    ]);
  });

  test('requires previous release ancestry and numbered bytes', () async {
    final fixture = _RecoveryFixture(
      repo,
      beforeEdits: {_root: _published.replaceFirst('Shipped.', 'Changed.')},
    );
    final head = fixture.recovery();
    expect(await fixture.check(head), [contains('previous published history')]);
    repo.git(['tag', '-f', 'v1.2.3', head]);
    fixture.tag('v1.2.3', head);
    expect(await fixture.check(head), [
      contains('pre-prep first-parent chain'),
    ]);
  });

  test(
    'recovery requires the owner tag to match the previous release',
    () async {
      final fixture = _RecoveryFixture(repo);
      final head = fixture.recovery();
      expect(await fixture.check(head), isEmpty);

      fixture.tag('v1.2.3', fixture.before);
      expect(await fixture.check(head), [
        contains('disagrees with the previous release'),
      ]);

      repo.git([
        '--git-dir=${fixture.remote.path}',
        'update-ref',
        '-d',
        'refs/tags/v1.2.3',
      ]);
      expect(await fixture.check(head), [
        contains('disagrees with the previous release'),
      ]);
    },
  );

  test(
    'the authenticated prep must still be on current first-parent main',
    () async {
      final fixture = _RecoveryFixture(repo);
      final lookalike = repo.git([
        'commit-tree',
        '${fixture.prep}^{tree}',
        '-p',
        fixture.before,
        '-m',
        'Lookalike',
      ]);
      repo.base = lookalike;
      expect(await fixture.check(fixture.recovery()), [
        contains('prove one main commit'),
      ]);
    },
  );

  test(
    'records are permanent and only one recovery per version can land',
    () async {
      final fixture = _RecoveryFixture(repo);
      final valid = fixture.recovery();
      expect(await fixture.check(valid), isEmpty);
      final persisted = repo.file(fixture.path).readAsStringSync();
      final second = repo.prep();
      repo.base = second;
      repo.git(['revert', '--no-commit', second]);
      final secondRecovery = repo.commit({
        'tool/release/recoveries/$second.json':
            '${jsonEncode({'version': '1.2.4', 'prep': second, 'before': valid, 'pr': 43})}\n',
      });
      expect(await fixture.check(secondRecovery), [
        contains('already has a consumed recovery'),
      ]);

      repo.base = valid;
      repo.git(['checkout', '--detach', valid]);
      final changed = repo.commit({fixture.path: '$persisted\n'});
      expect(await fixture.check(changed), [
        contains('preserve all existing records'),
      ]);
      repo.git(['rm', fixture.path]);
      final removed = repo.commit({});
      expect(await fixture.check(removed), [
        contains('preserve all existing records'),
      ]);
      final renamed = repo.commit({'${fixture.path}.moved': persisted});
      expect(await fixture.check(renamed), [
        contains('preserve all existing records'),
      ]);

      repo.base = fixture.prep;
      repo.git(['checkout', '--detach', fixture.prep]);
      repo.git(['revert', '--no-commit', fixture.prep]);
      final twoRecords = repo.commit({
        fixture.path: persisted,
        'tool/release/recoveries/${fixture.before}.json': '{}\n',
      });
      expect(await fixture.check(twoRecords), [
        contains('add one regular record'),
      ]);
    },
  );

  test(
    'a published unchanged companion can stay but cannot be tagged at the failed prep',
    () async {
      const name = 'llamadart_llama_cpp_flutter';
      const version = '1.2.2';
      final fixture = _RecoveryFixture(
        repo,
        publishedEdits: {
          'packages/$name/pubspec.yaml': 'name: $name\nversion: $version\n',
        },
      );
      final head = fixture.recovery();
      Future<({int status, String body})> get(Uri uri) async =>
          uri.path.endsWith('/$version')
          ? (
              status: 200,
              body: '{"version":"$version","pubspec":{"name":"$name"}}',
            )
          : (status: 404, body: _notFound);
      expect(await fixture.check(head, pub: get), isEmpty);
      fixture.tag('$name-v$version', fixture.prep);
      expect(await fixture.check(head, pub: get), [
        contains('$name-v$version already exists'),
      ]);
    },
  );

  test('rejects changed blobs, modes, paths and overlapping edits', () async {
    final fixture = _RecoveryFixture(repo);
    expect(
      await fixture.check(fixture.recovery(edits: {'README.md': 'wrong\n'})),
      [contains('exactly invert')],
    );
    expect(await fixture.check(fixture.recovery(edits: {'unexpected': '\n'})), [
      contains('exactly invert'),
    ]);
    fixture.recovery();
    repo.git(['update-index', '--chmod=+x', _root]);
    repo.git(['commit', '-qm', 'Change restored mode']);
    expect(await fixture.check(repo.git(['rev-parse', 'HEAD'])), [
      contains('exactly invert'),
    ]);
    repo.git(['restore', '--worktree', _root]);
    final exact = fixture.recovery();
    repo.git(['checkout', '--detach', fixture.before]);
    final stale = repo.commit({'moved.txt': '\n'});
    expect(await fixture.check(exact, eventBase: stale), [
      contains('up-to-date'),
    ]);
  });

  test(
    'rejects publication and probes the actual bumped companion version',
    () async {
      const companion = 'llamadart_llama_cpp_flutter';
      final fixture = _RecoveryFixture(
        repo,
        prepEdits: {
          'packages/$companion/darwin/$companion/Package.swift': '// fixture',
          'packages/$companion/pubspec.yaml':
              'name: $companion\nversion: 1.2.9\n',
        },
      );
      final head = fixture.recovery();
      final paths = <String>[];
      expect(
        await fixture.check(
          head,
          pub: (uri) async {
            paths.add(uri.path);
            return (status: 404, body: _notFound);
          },
        ),
        isEmpty,
      );
      expect(paths, [
        '/api/packages/llamadart/versions/1.2.4',
        '/api/packages/$companion/versions/1.2.9',
      ]);
      for (final status in [200, 401, 503]) {
        expect(
          await fixture.check(
            head,
            pub: (uri) async => (
              status: uri.path.endsWith('/1.2.9') ? status : 404,
              body: _notFound,
            ),
          ),
          [contains('HTTP $status')],
        );
      }
      expect(
        await fixture.check(
          head,
          releases: [
            [
              {'tag_name': 'v1.2.4', 'draft': true},
            ],
          ],
        ),
        [contains('GitHub Release')],
      );
      fixture.tag('$companion-v1.2.9', fixture.original);
      expect(await fixture.check(head), [
        contains('$companion-v1.2.9 already exists'),
      ]);
      fixture.tag('v1.2.4', fixture.prep);
      expect(await fixture.check(head), [contains('v1.2.4 already exists')]);
    },
  );

  test(
    'recovery requires a pub.dev NotFound error body for HTTP 404',
    () async {
      final fixture = _RecoveryFixture(repo);
      final head = fixture.recovery();
      expect(await fixture.check(head), isEmpty);
      for (final body in ['{}', '{"error":{"code":"Unavailable"}}']) {
        expect(
          await fixture.check(
            head,
            pub: (_) async => (status: 404, body: body),
          ),
          [contains('Malformed pub.dev 404')],
          reason: body,
        );
      }
      expect(
        await fixture.check(
          head,
          pub: (_) async => (status: 404, body: '<html>'),
        ),
        isNotEmpty,
      );
    },
  );

  for (final (path, replacement) in [
    (_root, '# Moved intro\n\n$_published'),
    (_docs, '## Unreleased\n\n- Pending.\n\n$_published'),
    (changelogArchive, '$_archive\n'),
    (changelogCutover, '$_marker\n'),
  ]) {
    test(
      'ordinary PR protects $path even from a clean merge checkout',
      () async {
        final head = repo.commit({path: replacement});
        repo.git(['checkout', '-q', '--detach', repo.base]);
        expect(await repo.check(head), [contains(path)]);
      },
    );
  }

  test('deletion, rename and executable modes are protected', () async {
    repo.file(changelogCutover).deleteSync();
    repo.file(changelogArchive).renameSync(repo.file('archive.md').path);
    repo.git(['update-index', '--chmod=+x', _root]);
    repo.git(['commit', '-qam', 'evidence', '--allow-empty']);
    expect(
      await repo.check(repo.git(['rev-parse', 'HEAD'])),
      containsAll([contains(changelogCutover)]),
    );
    expect(await repo.check(repo.git(['rev-parse', 'HEAD~1'])), isEmpty);
  });

  test('allows an exact prep with published bytes unchanged', () async {
    expect(await repo.check(repo.prep(), prep: true), isEmpty);
  });

  group('published companion changelog sections', () {
    const package = 'llamadart_llama_cpp_flutter';
    const path = 'packages/$package/CHANGELOG.md';
    const older = '## 1.2.2\n\n- Older companion.\n';
    const recent = '## 1.2.3\n\n- Shipped companion.\n\n';
    const newSection = '## 1.2.4\n\n- New companion.\n\n';

    setUp(() {
      final first = repo.commit({path: older});
      repo.git(['tag', '$package-v1.2.2', first]);
      final patch = repo.commit({path: '$recent$older'});
      repo.git(['tag', '-a', '$package-v1.2.3', patch, '-m', 'Published']);
      repo.git(['checkout', '-q', '--detach', repo.base]);
    });

    test(
      'accepts exact sections from both tags, including an off-branch tag',
      () async {
        final candidate = repo.prep(edits: {path: '$newSection$recent$older'});
        expect(await repo.check(candidate, prep: true), isEmpty);
        expect(checkReleasePrepTrees(repo.root, repo.base, candidate), isEmpty);
      },
    );

    test(
      'rejects a core version downgrade that drops companion history',
      () async {
        final candidate = repo.prep(version: '1.2.0', edits: {path: older});
        expect(await repo.check(candidate, prep: true), [
          'Core release prep cannot lower the root version from 1.2.3 to 1.2.0.',
        ]);
        expect(checkReleasePrepTrees(repo.root, repo.base, candidate), [
          contains('must bump the root version'),
        ]);
      },
    );

    test('reports a malformed companion tag as a validation error', () async {
      const malformed = '$package-v1.2.3-rc.1';
      repo.git(['tag', malformed, '$package-v1.2.3']);
      final candidate = repo.prep(edits: {path: '$newSection$recent$older'});
      final error = 'Malformed Apple companion tag $malformed.';
      expect(await repo.check(candidate, prep: true), [error]);
      expect(checkReleasePrepTrees(repo.root, repo.base, candidate), [error]);
    });

    test('ignores companion tags newer than the core candidate', () async {
      const otherPackage = 'llamadart_litert_lm_flutter';
      final future = repo.commit({
        path: '## 1.2.10\n\n- Later patch.\n\n$recent$older',
        'packages/$otherPackage/CHANGELOG.md': '## 1.3.0\n\n- Later minor.\n',
      });
      repo.git(['tag', '$package-v1.2.10', future]);
      repo.git(['tag', '$otherPackage-v1.3.0', future]);
      repo.git(['checkout', '-q', '--detach', repo.base]);

      final candidate = repo.prep(edits: {path: '$newSection$recent$older'});
      expect(await repo.check(candidate, prep: true), isEmpty);
      expect(checkReleasePrepTrees(repo.root, repo.base, candidate), isEmpty);
    });

    test(
      'replays a landed core prep before a lagging companion shipped',
      () async {
        final historical = repo.prep(
          version: '1.2.5',
          edits: {path: '$recent$older'},
        );
        repo.git(['tag', 'v1.2.5', historical]);
        final shipped = repo.commit({
          'pubspec.yaml': 'name: llamadart\nversion: 1.2.6\n',
          path: '$newSection$recent$older',
        });
        repo.git(['tag', 'v1.2.6', shipped]);
        repo.git(['tag', '-a', '$package-v1.2.4', shipped, '-m', 'Published']);

        expect(await repo.check(historical, prep: true), isEmpty);
        expect(
          checkReleasePrepTrees(repo.root, repo.base, historical),
          isEmpty,
        );

        repo.git(['checkout', '-q', '--detach', repo.base]);
        final current = repo.prep(
          version: '1.2.6',
          edits: {path: '$recent$older'},
        );
        final error = contains('$path must preserve section 1.2.4');
        expect(await repo.check(current, prep: true), [error]);
        expect(checkReleasePrepTrees(repo.root, repo.base, current), [error]);
      },
    );

    test(
      'requires a stable shipping core version in an eligible companion tag',
      () async {
        final shipped = repo.commit({
          'pubspec.yaml': 'name: llamadart\nversion: 1.2.4-rc.1\n',
          path: '$newSection$recent$older',
        });
        const tag = '$package-v1.2.4';
        repo.git(['tag', tag, shipped]);
        repo.git(['checkout', '-q', '--detach', repo.base]);
        final candidate = repo.prep(edits: {path: '$newSection$recent$older'});
        final error =
            '$tag:pubspec.yaml must identify its stable shipping core version.';
        expect(await repo.check(candidate, prep: true), [error]);
        expect(checkReleasePrepTrees(repo.root, repo.base, candidate), [error]);
      },
    );

    test(
      'requires a tag at the core candidate version to contain its section',
      () async {
        repo.git(['tag', '$package-v1.2.4', '$package-v1.2.3']);
        final candidate = repo.prep(edits: {path: '$newSection$recent$older'});
        final error = contains('must contain its published section 1.2.4');
        expect(await repo.check(candidate, prep: true), [error]);
        expect(checkReleasePrepTrees(repo.root, repo.base, candidate), [error]);
      },
    );

    for (final otherPackage in [
      'llamadart_litert_lm_flutter',
      'llamadart_stable_diffusion_flutter',
    ]) {
      test('checks the published history of $otherPackage', () async {
        final otherPath = 'packages/$otherPackage/CHANGELOG.md';
        final shipped = repo.commit({otherPath: recent});
        repo.git(['tag', '$otherPackage-v1.2.3', shipped]);
        repo.git(['checkout', '-q', '--detach', repo.base]);

        final candidate = repo.prep(
          edits: {path: '$newSection$recent$older', otherPath: newSection},
        );
        final error = contains(
          '$otherPath must preserve section 1.2.3 from $otherPackage-v1.2.3',
        );
        expect(await repo.check(candidate, prep: true), [error]);
        expect(checkReleasePrepTrees(repo.root, repo.base, candidate), [error]);
      });
    }

    for (final (name, history, error) in [
      ('missing', older, 'must preserve section 1.2.3'),
      (
        'rewritten',
        '${recent.replaceFirst('Shipped', 'Edited')}$older',
        'must match $package-v1.2.3 exactly',
      ),
      (
        'changed only by trailing whitespace',
        '$recent\n$older',
        'must match $package-v1.2.3 exactly',
      ),
      (
        'out of order',
        '$older$recent',
        'must keep published sections in descending order',
      ),
    ]) {
      test('rejects a published section that is $name', () async {
        final candidate = repo.prep(edits: {path: '$newSection$history'});
        expect(await repo.check(candidate, prep: true), [contains(error)]);
        expect(checkReleasePrepTrees(repo.root, repo.base, candidate), [
          contains(error),
        ]);
      });
    }
  });

  test(
    'unusable tree and blob batches replay the original reads in order',
    () async {
      final invalid = repo.prep(
        edits: {_root: 'no headings\n', _docs: '## not a release\n'},
      );
      final tool = File(
        'tool/testing/check_released_changelog_sections.dart',
      ).absolute.path;
      final shim = repo.root.createTempSync('git-shim-');
      final event = File('${shim.path}/event')
        ..writeAsStringSync(
          jsonEncode({
            'pull_request': {
              'base': {'sha': repo.base, 'ref': 'main'},
              'head': {
                'sha': invalid,
                'ref': 'release/prep-1.2.4',
                'repo': {'full_name': _repoName},
              },
            },
          }),
        );
      final git = File('${shim.path}/git')
        ..writeAsStringSync(r'''#!/bin/sh
case "$1:$2:$#" in
  ls-tree:-z:8)
    case "$FAIL_BATCH" in
      tree-exit) echo hit >> "$SHIM_LOG"; exit 128 ;;
      tree-record) echo hit >> "$SHIM_LOG"; printf 'bad record\0'; exit 0 ;;
      tree-short)
        echo hit >> "$SHIM_LOG"
        exec "$REAL_GIT" ls-tree -z "$3" -- "$5"
        ;;
    esac
    ;;
  cat-file:--batch:2)
    case "$FAIL_BATCH" in
      cat-exit) echo hit >> "$SHIM_LOG"; exit 128 ;;
      cat-record) echo hit >> "$SHIM_LOG"; printf 'bad header\n'; exit 0 ;;
      cat-short)
        echo hit >> "$SHIM_LOG"
        IFS= read -r request
        printf '%s\n' "$request" | "$REAL_GIT" "$@"
        exit $?
        ;;
    esac
    while IFS= read -r request; do
      printf '%s\n' "$request" >> "$SHIM_INPUT"
    done
    echo closed >> "$SHIM_LOG"
    exec "$REAL_GIT" "$@" < "$SHIM_INPUT"
    ;;
  show:*:10)
    case "$FAIL_BATCH" in
      show-exit) echo hit >> "$SHIM_LOG"; exit 128 ;;
      show-order)
        echo hit >> "$SHIM_LOG"
        "$REAL_GIT" "$1" "${10}" "$9" "$8" "$7" "$6" "$5" "$4" "$3" "$2"
        exit $?
        ;;
    esac
    ;;
  show:*:2)
    case "$2" in *:CHANGELOG.md) echo original >> "$SHIM_LOG" ;; esac
    ;;
esac
exec "$REAL_GIT" "$@"
''');
      expect(Process.runSync('chmod', ['+x', git.path]).exitCode, 0);
      final realGit = Process.runSync('/bin/sh', ['-c', 'command -v git']);
      expect(realGit.exitCode, 0);
      for (final fault in [
        'tree-exit',
        'tree-record',
        'tree-short',
        'cat-exit',
        'cat-record',
        'cat-short',
        'show-exit',
        'show-order',
        'normal',
      ]) {
        final log = File('${shim.path}/$fault');
        final result = await Process.run(
          Platform.resolvedExecutable,
          [tool],
          workingDirectory: repo.root.path,
          environment: {
            'PATH': '${shim.path}:${Platform.environment['PATH']}',
            'REAL_GIT': (realGit.stdout as String).trim(),
            'FAIL_BATCH': fault,
            'SHIM_LOG': log.path,
            'SHIM_INPUT': '${shim.path}/$fault-input',
            'GITHUB_EVENT_NAME': 'pull_request',
            'GITHUB_EVENT_PATH': event.path,
            'GITHUB_REPOSITORY': _repoName,
          },
        );
        expect(
          log.readAsLinesSync(),
          contains(fault == 'normal' ? 'closed' : 'hit'),
          reason: fault,
        );
        expect(
          log.readAsLinesSync(),
          fault == 'normal'
              ? isNot(contains('original'))
              : contains('original'),
          reason: fault,
        );
        expect(result.exitCode, 1, reason: fault);
        expect(result.stdout, 'Core release prep: true\n', reason: fault);
        expect(
          result.stderr,
          '$_root: Changelog has no release headings.\n',
          reason: fault,
        );
      }
    },
    skip: Platform.isWindows ? 'Uses a POSIX Git executable shim.' : false,
  );

  test(
    'a timed-out blob batch does not wait for a helper holding its pipes',
    () async {
      final invalid = repo.prep(
        edits: {_root: 'no headings\n', _docs: '## not a release\n'},
      );
      final tool = File(
        'tool/testing/check_released_changelog_sections.dart',
      ).absolute.path;
      final shim = repo.root.createTempSync('git-shim-');
      final event = File('${shim.path}/event')
        ..writeAsStringSync(
          jsonEncode({
            'pull_request': {
              'base': {'sha': repo.base, 'ref': 'main'},
              'head': {
                'sha': invalid,
                'ref': 'release/prep-1.2.4',
                'repo': {'full_name': _repoName},
              },
            },
          }),
        );
      final helper = File('${shim.path}/helper-pid');
      final git = File('${shim.path}/git')
        ..writeAsStringSync(r'''#!/bin/sh
case "$1:$2:$#" in
  cat-file:--batch:2)
    sleep 300 &
    echo $! > "$SHIM_HELPER"
    exec sleep 300
    ;;
esac
exec "$REAL_GIT" "$@"
''');
      expect(Process.runSync('chmod', ['+x', git.path]).exitCode, 0);
      final realGit = Process.runSync('/bin/sh', ['-c', 'command -v git']);
      expect(realGit.exitCode, 0);
      final checker = await Process.start(
        Platform.resolvedExecutable,
        [tool],
        workingDirectory: repo.root.path,
        environment: {
          'PATH': '${shim.path}:${Platform.environment['PATH']}',
          'REAL_GIT': (realGit.stdout as String).trim(),
          'SHIM_HELPER': helper.path,
          'GITHUB_EVENT_NAME': 'pull_request',
          'GITHUB_EVENT_PATH': event.path,
          'GITHUB_REPOSITORY': _repoName,
        },
      );
      addTearDown(() {
        checker.kill(ProcessSignal.sigkill);
        if (helper.existsSync()) {
          Process.killPid(
            int.parse(helper.readAsStringSync().trim()),
            ProcessSignal.sigkill,
          );
        }
      });
      final stdout = utf8.decodeStream(checker.stdout);
      final stderr = utf8.decodeStream(checker.stderr);
      final exitCode = await checker.exitCode.timeout(
        const Duration(seconds: 40),
        onTimeout: () => -1,
      );
      expect(helper.existsSync(), isTrue);
      expect(exitCode, 1, reason: 'the checker is still waiting on the helper');
      expect(await stdout, 'Core release prep: true\n');
      expect(await stderr, '$_root: Changelog has no release headings.\n');
    },
    timeout: const Timeout(Duration(seconds: 90)),
    skip: Platform.isWindows ? 'Uses a POSIX Git executable shim.' : false,
  );

  test(
    'recovery replays companion reads when the batched listing is unusable',
    () async {
      final fixture = _RecoveryFixture(
        repo,
        publishedEdits: {
          for (final name in ['a', 'z'])
            'packages/$name/darwin/$name/Package.swift': '// Package\n',
          'packages/a/pubspec.yaml': 'name: a\nversion: 1.2.2\n',
          'packages/z/pubspec.yaml': 'invalid\n',
        },
      );
      final head = fixture.recovery();
      final merge = repo.git([
        'commit-tree',
        '$head^{tree}',
        '-p',
        repo.base,
        '-p',
        head,
        '-m',
        'Tested recovery',
      ]);
      final shim = repo.root.createTempSync('git-shim-');
      final event = File('${shim.path}/event')
        ..writeAsStringSync(
          jsonEncode({
            'pull_request': {
              'base': {'sha': repo.base, 'ref': 'main'},
              'head': {
                'sha': head,
                'ref': 'fixture',
                'repo': {'full_name': _repoName},
              },
            },
          }),
        );
      final gh = File('${shim.path}/gh')
        ..writeAsStringSync(r'''#!/bin/sh
case "$*" in
  *pulls/42) printf '%s\n' "$GH_PULL" ;;
  *activity*) printf '%s\n' "$GH_ACTIVITY" ;;
  *) exit 1 ;;
esac
''');
      final git = File('${shim.path}/git')
        ..writeAsStringSync(r'''#!/bin/sh
case "$1:$2:$4:$5:$#" in
  ls-tree:-z:--:packages/*:6)
    case "$FAIL_BATCH" in
      companion-exit) echo hit >> "$SHIM_LOG"; exit 128 ;;
      companion-record) echo hit >> "$SHIM_LOG"; printf 'unframed\0'; exit 0 ;;
      companion-empty) echo hit >> "$SHIM_LOG"; exit 0 ;;
      companion-partial)
        echo hit >> "$SHIM_LOG"
        exec "$REAL_GIT" ls-tree -z "$3" -- "$6"
        ;;
      *) echo batch >> "$SHIM_LOG" ;;
    esac
    ;;
esac
case "$1:$2:$3" in
  ls-tree:-z:-r)
    case "$FAIL_BATCH" in
      recursive-empty) echo hit >> "$SHIM_LOG"; exit 0 ;;
      recursive-partial)
        echo hit >> "$SHIM_LOG"
        exec "$REAL_GIT" ls-tree -z -r "$4" -- packages/z
        ;;
    esac
    ;;
  rev-parse:*^'{tree}':*^'{tree}')
    case "$FAIL_BATCH" in
      tree-id-exit) echo hit >> "$SHIM_LOG"; exit 128 ;;
      tree-id-record) echo hit >> "$SHIM_LOG"; printf 'short\n'; exit 0 ;;
    esac
    ;;
  ls-remote:--tags:*)
    printf '%s\trefs/tags/v1.2.3\n' "$PREVIOUS_RELEASE"
    exit 0
    ;;
esac
exec "$REAL_GIT" "$@"
''');
      expect(Process.runSync('chmod', ['+x', gh.path, git.path]).exitCode, 0);
      final realGit = Process.runSync('/bin/sh', ['-c', 'command -v git']);
      expect(realGit.exitCode, 0);
      final tool = File(
        'tool/testing/check_released_changelog_sections.dart',
      ).absolute.path;
      for (final fault in [
        'companion-exit',
        'companion-record',
        'companion-empty',
        'companion-partial',
        'recursive-empty',
        'recursive-partial',
        'tree-id-exit',
        'tree-id-record',
        'normal',
      ]) {
        final log = File('${shim.path}/$fault');
        final result = await Process.run(
          Platform.resolvedExecutable,
          [tool],
          workingDirectory: repo.root.path,
          environment: {
            'PATH': '${shim.path}:${Platform.environment['PATH']}',
            'REAL_GIT': (realGit.stdout as String).trim(),
            'FAIL_BATCH': fault,
            'SHIM_LOG': log.path,
            'GITHUB_EVENT_NAME': 'pull_request',
            'GITHUB_EVENT_PATH': event.path,
            'GITHUB_REPOSITORY': _repoName,
            'GITHUB_SHA': merge,
            'PREVIOUS_RELEASE': fixture.original,
            'GH_PULL': jsonEncode(fixture.pullDetail()),
            'GH_ACTIVITY': jsonEncode([
              [fixture.activity(fixture.before)],
            ]),
          },
        );
        expect(
          log.readAsLinesSync(),
          fault.startsWith('recursive')
              ? isNot(contains('hit'))
              : contains(fault == 'normal' ? 'batch' : 'hit'),
          reason: fault,
        );
        expect(result.exitCode, 1, reason: fault);
        expect(result.stdout, 'Core release prep: false\n', reason: fault);
        expect(
          result.stderr,
          'Cannot determine publication identity for packages/z/pubspec.yaml.\n',
          reason: fault,
        );
      }
    },
    skip: Platform.isWindows
        ? 'Uses POSIX Git and GitHub executable shims.'
        : false,
  );

  for (final mode in ['executable', 'symlink', 'missing']) {
    test(
      'recovery rejects a $mode companion pubspec',
      () async {
        const name = 'llamadart_llama_cpp_flutter';
        const path = 'packages/$name/pubspec.yaml';
        repo.base = repo.commit({
          'packages/$name/darwin/$name/Package.swift': '// Package\n',
          if (mode != 'missing') path: 'name: $name\nversion: 1.2.2\n',
        });
        if (mode != 'missing') {
          final id = repo.git(['rev-parse', '${repo.base}:$path']);
          final fileMode = mode == 'symlink' ? '120000' : '100755';
          repo.git(['update-index', '--cacheinfo', '$fileMode,$id,$path']);
          repo.git(['commit', '-qm', 'Set companion pubspec mode']);
          repo.git(['checkout-index', '--force', '--', path]);
          repo.base = repo._readHeadSha();
        }
        final fixture = _RecoveryFixture(repo);
        final head = fixture.recovery();
        expect(await fixture.check(head), [
          'Cannot determine publication identity for $path.',
        ]);
      },
      skip: mode == 'symlink' && Platform.isWindows
          ? 'Requires Git symlinks.'
          : false,
    );
  }

  test('imports no patch sections when the previous line has no tags', () {
    expect(
      readPublishedPatchSections(
        repo.root,
        version: '1.3.0',
        previousVersion: '1.2.0',
        through: repo.base,
      ),
      isEmpty,
    );
  });

  group('minor prep imports', () {
    const minor = '## 1.0.0\n\n- Previous minor.\n\n';
    const newMinor = '## 1.1.0\n\n- New minor.\n\n';
    const archived = '## 0.9.0\n\n- Archived.\n';
    String section(String version, String path) =>
        '## $version\n\n'
        "- Keep ${path == _root ? 'the ' : ''}default WebGPU bridge assets.\n"
        '- Tagged café note.  \n\n';

    String createPatch(String version, {String? pubspecVersion}) =>
        repo.commit({
          'pubspec.yaml':
              'name: llamadart\nversion: ${pubspecVersion ?? version}\n',
          _root: '# Releases\n\n${section(version, _root)}$minor',
          _docs: '${section(version, _docs)}$minor$archived',
        });

    late String secondPatch;
    setUp(() {
      repo.base = repo.commit({
        'pubspec.yaml': 'name: llamadart\nversion: 1.0.0\n',
        _root: '# Releases\n\n$minor',
        _docs: '$minor$archived',
        changelogArchive: archived,
      });
      repo.git(['tag', 'v1.0.0']);
      repo.commit({'main.txt': 'Next minor development.\n'});
      repo.git(['tag', 'v1.0.3']);
      repo.base = repo.git(['rev-parse', 'HEAD']);
      repo.git(['switch', '-c', 'release/1.0.x', 'v1.0.0']);
      repo.git(['tag', 'v1.0.1', createPatch('1.0.1')]);
      secondPatch = createPatch('1.0.2');
      repo.git(['switch', 'main']);
    });

    String candidate({
      String version = '1.1.0',
      String? rootImport,
      String? docsImport,
      List<String> imports = const ['1.0.2', '1.0.1'],
    }) {
      final current = version == '1.1.0'
          ? newMinor
          : '## $version\n\n- New.\n\n';
      String imported(String path) =>
          imports.map((release) => section(release, path)).join();
      return repo.prep(
        version: version,
        edits: {
          _root: '# Releases\n\n$current${rootImport ?? imported(_root)}$minor',
          _docs:
              '$current${docsImport ?? imported(_docs)}$minor'
              '${version == '1.1.0' ? '' : archived}',
        },
      );
    }

    test('accepts exact tag bytes and rejects a late missing patch', () async {
      final initial = candidate(imports: ['1.0.1']);
      expect(await repo.check(initial, prep: true), isEmpty);
      repo.git(['tag', '-a', 'v1.0.2', secondPatch, '-m', 'Late patch']);
      expect(await repo.check(initial, prep: true), isNotEmpty);
      expect(await repo.check(candidate(), prep: true), isEmpty);
    });

    List<PublishedPatch> imports() => readPublishedPatchSections(
      repo.root,
      version: '1.1.0',
      previousVersion: '1.0.0',
      through: repo.base,
    );

    test('rejects a patch tag whose section matches and pubspec differs', () {
      repo.git(['switch', 'release/1.0.x']);
      repo.git([
        'tag',
        'v1.0.4',
        createPatch('1.0.4', pubspecVersion: '1.0.5'),
      ]);

      expect(
        imports,
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Core tag v1.0.4 disagrees with its root pubspec.',
          ),
        ),
      );
    });

    test('rejects patch imports when the minor tag is missing', () {
      repo.git(['tag', '-d', 'v1.0.0']);

      expect(
        imports,
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            contains('v1.0.0'),
          ),
        ),
      );
    });

    test('rejects an off-chain minor tag before importing patches', () {
      repo.git(['tag', '-d', 'v1.0.0']);
      repo.git(['tag', 'v1.0.0', secondPatch]);

      expect(
        imports,
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            'Core tag v1.0.0 is off the main first-parent chain.',
          ),
        ),
      );
    });

    test('rejects a patch tag forked from main after the minor', () {
      repo.git(['switch', '--detach', repo.base]);
      repo.git(['tag', 'v1.0.4', createPatch('1.0.4')]);

      expect(
        imports,
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            allOf(contains('v1.0.4'), contains('v1.0.0')),
          ),
        ),
      );
    });

    for (final path in [_root, _docs]) {
      test('rejects changed tagged bytes in $path', () async {
        repo.git(['tag', 'v1.0.2', secondPatch]);
        final changed =
            section('1.0.2', path).replaceFirst('  \n', '\n') +
            section('1.0.1', path);
        expect(
          await repo.check(
            candidate(
              rootImport: path == _root ? changed : null,
              docsImport: path == _docs ? changed : null,
            ),
            prep: true,
          ),
          isNotEmpty,
        );
      });
    }

    for (final (label, imports) in [
      ('an on-chain tag', ['1.0.3', '1.0.2', '1.0.1']),
      ('an unknown tag', ['1.0.4', '1.0.2', '1.0.1']),
      ('out-of-order tags', ['1.0.1', '1.0.2']),
    ]) {
      test('rejects $label', () async {
        repo.git(['tag', 'v1.0.2', secondPatch]);
        expect(
          await repo.check(candidate(imports: imports), prep: true),
          isNotEmpty,
        );
      });
    }

    test('rejects imports in patch prep', () async {
      repo.git(['tag', 'v1.0.2', secondPatch]);
      expect(
        await repo.check(candidate(version: '1.0.4'), prep: true),
        isNotEmpty,
      );
      expect(
        await repo.check(candidate(version: '1.0.4', imports: []), prep: true),
        isEmpty,
      );
    });
  });

  for (final (label, edits) in [
    ('preamble', {_root: '# Changed intro\n\n$_new$_published'}),
    (
      'removed retained patch',
      {_docs: '$_new${_published.split('## 1.1.2').first}'},
    ),
    (
      'changed retained bytes',
      {
        _root:
            '# Releases\n\n$_new${_published.replaceFirst('Shipped.', 'Shipped. ')}',
      },
    ),
    (
      'changed retained docs bytes',
      {_docs: '$_new${_published.replaceFirst('Shipped.', 'Shipped. ')}'},
    ),
    ('extra heading', {_docs: '$_new## Accidental heading\n\n$_published'}),
    ('changed archive join', {changelogArchive: '$_archive\n'}),
    ('repin', {changelogCutover: '$_marker\n'}),
  ]) {
    test('core prep rejects $label', () async {
      expect(await repo.check(repo.prep(edits: edits), prep: true), isNotEmpty);
    });
  }

  test(
    'a release-prep label cannot grant a fork or a Genkit change access',
    () async {
      final head = repo.prep();
      expect(await repo.check(head, prep: true, repo: 'fork/repo'), isNotEmpty);
      final genkit = repo.commit({
        'packages/genkit_llamadart/file.txt': 'other',
      });
      expect(await repo.check(genkit, prep: true), isNotEmpty);
    },
  );

  test(
    'core prep moves history only to meet the changelog size limit',
    () async {
      final previousMinor = _published.indexOf('## 1.1.2');
      final head = repo.prep(
        edits: {
          _root: '# Releases\n\n$_new${_published.substring(0, previousMinor)}',
          changelogArchive: '${_published.substring(previousMinor)}$_archive',
        },
      );
      expect(await repo.check(head, prep: true), [
        contains('pub.dev size limit'),
      ]);
    },
  );

  test(
    'event mode rejects a routed prep that only lowers pubspec.yaml',
    () async {
      final head = repo.commit({
        'pubspec.yaml': 'name: llamadart\nversion: 1.2.2\n',
      });
      const problems = [
        'Core release prep cannot lower the root version from 1.2.3 to 1.2.2.',
      ];
      expect(await repo.check(head), isEmpty);
      expect(await repo.check(head, prep: true), problems);
      expect(await repo.check(head, headRef: 'release/prep-1.2.2'), problems);
    },
  );

  test('a metadata-only pubspec edit uses ordinary protection', () async {
    final head = repo.commit({
      'pubspec.yaml': 'name: llamadart\nversion: 1.2.3\ndescription: Changed\n',
    });
    final logs = <String>[];
    expect(await repo.check(head, prep: true, log: logs.add), isEmpty);
    expect(logs, ['Core release prep: false']);
  });

  test('Unreleased must precede all numbered sections at cutover', () async {
    expect(
      () => ChangelogHistory.parse(
        '$_published\n$_pending',
        allowUnreleased: true,
      ),
      throwsFormatException,
    );
  });

  test(
    'legacy seed parity is required and numbered bytes stay fixed',
    () async {
      final legacy = ChangelogHistory.parse(
        '## Unreleased\n\n- Seed.\n\n$_published',
        allowUnreleased: true,
      );
      expect(legacySeedNotes(legacy, legacy), ['Seed.']);
      final different = ChangelogHistory.parse(
        '## Unreleased\n\n- Other.\n\n$_published',
        allowUnreleased: true,
      );
      expect(() => legacySeedNotes(legacy, different), throwsFormatException);
    },
  );

  test('event accepts exactly one migration against its pinned main', () async {
    final legacy = _Repo.seed(activated: false);
    final expected = {
      _root: '# Releases\n\n$_published',
      _docs: 'This page keeps the current and previous minor.\n\n$_published',
      '.gitattributes': '# Other attributes\n',
      changelogCutover: '{"tag":"v1.2.3","commit":"${legacy.base}"}\n',
    };
    final head = legacy.commit(expected);
    String tested(String target, String head) => legacy.git([
      'commit-tree',
      legacy.git(['merge-tree', '--write-tree', target, head]),
      '-p',
      target,
      '-p',
      head,
      '-m',
      'Tested merge',
    ]);
    final current = tested(legacy.base, head);
    expect(await legacy.check(head, proposedMerge: current), isEmpty);
    expect(await legacy.check(head), [contains('last legacy main')]);
    final wrongMarker = legacy.commit({
      changelogCutover: '{"tag":"v1.2.3","commit":"$head"}\n',
    });
    expect(
      await legacy.check(
        wrongMarker,
        proposedMerge: tested(legacy.base, wrongMarker),
      ),
      [contains('last legacy main')],
    );
    legacy.git(['checkout', '--detach', legacy.base]);
    final movedMain = legacy.commit({'other.txt': 'A change on main\n'});
    expect(
      await legacy.check(head, eventBase: movedMain, proposedMerge: current),
      [contains('last legacy main')],
    );
    expect(
      await legacy.check(head, proposedMerge: tested(movedMain, head)),
      [contains('last legacy main')],
      reason: 'The event base is stale: the tested merge sits on a newer main.',
    );
    legacy.git(['checkout', '--detach', head]);
    final mutated = legacy.commit({_root: '${expected[_root]}\n'});
    expect(
      await legacy.check(mutated, proposedMerge: tested(legacy.base, mutated)),
      [contains('prescribed pending wording')],
    );
  });
}
