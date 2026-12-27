@TestOn('vm')
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../../tool/ci/test_shards.dart';
import 'support/markdown_reader_exemptions.dart';
import 'support/markdown_readers.dart';

const String _inventoryPath = 'tool/ci/markdown_test_suites.txt';
const String _exemptionsPath =
    'test/unit/tooling/support/markdown_reader_exemptions.dart';
const _templateSetupAction = './.github/actions/prepare-llama-cpp-templates';
const _templateCachePath = '.dart_tool/llama_cpp_templates';
const _templateRefPath = 'tool/testing/llama_cpp_templates.ref';

void expectMarkdownJob(Map job) {
  expect(job['runs-on'], 'ubuntu-latest');
  expect(job['continue-on-error'], anyOf(isNull, isFalse));
  final step = (job['steps'] as List).cast<Map>().singleWhere(
    (step) => step['name'] == 'Run Markdown tests',
  );
  expect(step.containsKey('if'), isFalse);
  expect(step['continue-on-error'], anyOf(isNull, isFalse));
  expect(
    step['run'],
    'xargs dart test -p vm -j 1 --exclude-tags local-only '
    '< $_inventoryPath',
  );
}

const _freeSuitesCommand =
    r'dart test -p vm -j 1 --exclude-tags local-only ${{ steps.shard.outputs.files }}';
const _tinyGgufCache = 'Cache tiny GGUF test model';
const _tinyGgufDownload = 'Download tiny GGUF test model';
const _shardSelection = 'Select shard test files';
const _nodeWarmup = 'Load Node for tooling fixtures';
const _modelDirectoryEnv = 'LLAMADART_TEST_MODELS_DIR';
const _trackedMarkdown = "git ls-files -z -- '*.md' ':(exclude)test/**'";
const _deleteMarkdown = 'Delete tracked Markdown outside test';
const _deletedMarkdownRun = 'Run Markdown-free suites with deleted Markdown';
const _freeSuiteSteps = <String, String>{
  'Overwrite tracked Markdown outside test':
      '$_trackedMarkdown | while IFS= read -r -d \'\' path; do\n'
      r'  if [[ -L "$path" ]]; then rm -- "$path"; fi'
      '\n'
      r"  printf '%s\n' 'Markdown content unavailable in this job.' > "
      r'"$path"'
      '\ndone\n',
  'Run Markdown-free suites with overwritten Markdown': _freeSuitesCommand,
  _deleteMarkdown: '$_trackedMarkdown | xargs -0 -r rm --',
  _deletedMarkdownRun: _freeSuitesCommand,
};

void expectMarkdownFreeJob(Map job, Map linuxVm) {
  expect(
    job['name'],
    r'Markdown-Free Tests (${{ matrix.shard }}/${{ strategy.job-total }})',
  );
  expect(job['needs'], 'changes');
  expect(job['if'], "needs.changes.outputs.markdown-free == 'true'");
  expect(job['runs-on'], 'ubuntu-latest');
  expect(job['timeout-minutes'], 30);
  expect(job['continue-on-error'], anyOf(isNull, isFalse));
  expect(job['strategy'], {
    'fail-fast': false,
    'matrix': {
      'shard': [1, 2, 3],
    },
  });

  final steps = (job['steps'] as List).cast<Map>();
  final names = [
    _tinyGgufCache,
    _tinyGgufDownload,
    _shardSelection,
    _nodeWarmup,
    ..._freeSuiteSteps.keys,
  ];
  final selected = steps.where((step) => names.contains(step['name'])).toList();
  expect(selected.map((step) => step['name']), orderedEquals(names));
  for (final step in selected) {
    expect(
      step['continue-on-error'],
      anyOf(isNull, isFalse),
      reason: '${step['name']}',
    );
  }

  final [cache, download, shard, node, ...passes] = selected;
  final linuxSteps = (linuxVm['steps'] as List).cast<Map>();
  for (final step in [cache, download, node]) {
    final name = step['name'];
    expect(
      step,
      linuxSteps.singleWhere((candidate) => candidate['name'] == name),
      reason: '$name',
    );
  }
  expect(cache['with'], {
    'path': '.dart_tool/test_models/stories15M.gguf',
    'key': r'tiny-gguf-stories15M-${{ runner.os }}-v1',
  });
  expect(download['if'], "steps.tiny-gguf-cache.outputs.cache-hit != 'true'");
  expect(download['env'], {'HF_TOKEN': r'${{ secrets.HF_TOKEN }}'});
  expect(
    download['run'],
    allOf(
      startsWith('bash tool/ci/download_hf_model.sh'),
      contains('/resolve/main/stories15M.gguf'),
      contains('.dart_tool/test_models/stories15M.gguf'),
    ),
  );
  expect(
    node['if'],
    "contains(steps.shard.outputs.files, 'test/unit/tooling/playwright_chat_app_real_model_smoke_test.dart')",
  );
  expect(node['timeout-minutes'], 5);
  expect(node['run'], contains("node -e 'console.log(process.version)'"));
  expect(shard['id'], 'shard');
  expect(shard.containsKey('if'), isFalse);
  expect(
    shard['run'],
    r'dart tool/ci/test_shards.dart markdown-free ${{ matrix.shard }} ${{ strategy.job-total }}',
  );

  for (final step in passes) {
    final name = step['name'];
    expect(step.containsKey('if'), isFalse, reason: '$name');
    if (name == _deletedMarkdownRun) {
      expect(step['run'], endsWith('\n$_freeSuitesCommand\n'), reason: '$name');
      expect(step['shell'], 'bash', reason: '$name');
    } else {
      expect(step['run'], _freeSuiteSteps[name], reason: '$name');
    }
    if (_freeSuiteSteps[name] == _freeSuitesCommand) {
      expect(step['env'], {
        _modelDirectoryEnv: r'${{ github.workspace }}/.dart_tool/test_models',
      }, reason: '$name');
    } else {
      expect(step['shell'], 'bash', reason: '$name');
    }
  }
}

void expectTemplateSetupBefore(Map job, String beforeStep) {
  final steps = (job['steps'] as List).cast<Map>();
  final setup = steps.where((step) => step['uses'] == _templateSetupAction);
  expect(setup, hasLength(1), reason: 'Prepare the same pinned templates');
  expect(setup.single.containsKey('if'), isFalse);
  expect(setup.single['continue-on-error'], anyOf(isNull, isFalse));
  final setupIndex = steps.indexOf(setup.single);
  final checkoutIndex = steps.indexWhere(
    (step) => '${step['uses']}'.startsWith('actions/checkout@'),
  );
  expect(checkoutIndex, isNonNegative);
  expect(setupIndex, greaterThan(checkoutIndex));
  expect(
    setupIndex,
    lessThan(steps.indexWhere((step) => step['name'] == beforeStep)),
  );
}

void expectTemplateSetupAction(Map action) {
  final runs = action['runs'] as Map;
  expect(runs['using'], 'composite');
  final steps = (runs['steps'] as List).cast<Map>().toList();
  expect(steps.map((step) => step['name']), [
    'Cache llama.cpp chat templates',
    'Download llama.cpp chat templates',
    'Require llama.cpp chat templates in tests',
  ]);
  final [cache, download, require] = steps;
  expect(cache['uses'], 'actions/cache@v6');
  expect(cache['id'], 'llama-cpp-templates-cache');
  expect(cache['if'], isNull);
  expect(cache['with'], {
    'path': _templateCachePath,
    'key': 'llama-cpp-templates-\${{ hashFiles(\'$_templateRefPath\') }}',
  });
  expect(
    download['if'],
    "steps.llama-cpp-templates-cache.outputs.cache-hit != 'true'",
  );
  expect(download['shell'], 'bash');
  expect(
    download['run'],
    allOf([
      contains('< $_templateRefPath'),
      contains(
        r'https://github.com/ggml-org/llama.cpp/archive/refs/tags/$ref.tar.gz',
      ),
      contains('tar -xz -C $_templateCachePath --strip-components=3'),
      contains(r'"llama.cpp-$ref/models/templates"'),
    ]),
  );
  expect(require['if'], isNull);
  expect(require['shell'], 'bash');
  expect(
    require['run'],
    '{\n'
    '  echo "LLAMA_CPP_TEMPLATES_DIR=\$GITHUB_WORKSPACE/$_templateCachePath"\n'
    "  echo 'REQUIRE_LLAMA_CPP_TEMPLATES=1'\n"
    '} >> "\$GITHUB_ENV"\n',
  );
}

/// A scratch checkout: the files written to it are the discoverable universe.
class _Tree {
  _Tree() : root = Directory.systemTemp.createTempSync('markdown_readers');

  final Directory root;
  final Set<String> files = {};

  void write(String path, String content) {
    File(p.join(root.path, path))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
    files.add(path);
  }

  /// Present on disk but outside the universe, like an ignored path.
  void writeUntracked(String path, String content) {
    File(p.join(root.path, path))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  void delete(String path) {
    File(p.join(root.path, path)).deleteSync();
    files.remove(path);
  }

  MarkdownReaders readers({
    Map<String, String> packageRoots = const {'llamadart': 'lib'},
    Set<String> tables = const {},
  }) => MarkdownReaders(
    files: files,
    root: root.path,
    packageRoots: packageRoots,
    evidenceTables: tables,
  );

  List<String> problems({
    Set<String> inventory = const {},
    Map<String, Exemption> suites = const {},
    Map<String, Exemption> helpers = const {},
    Map<String, String> packageRoots = const {'llamadart': 'lib'},
    Set<String> tables = const {},
  }) => readerProblems(
    readers: readers(packageRoots: packageRoots, tables: tables),
    inventory: inventory,
    suiteExemptions: suites,
    helperExemptions: helpers,
  );

  /// Evidence of [suite] as the exemption contract records it today.
  Map<String, String> evidence(String suite) => readers().reach(suite).recorded;

  void close() => root.deleteSync(recursive: true);
}

Exemption _exempt(
  Map<String, String> evidence, {
  String reason = 'Checked by hand.',
  String? gate,
}) => (reason: reason, evidence: evidence, gate: gate);

_Tree _tree() {
  final tree = _Tree();
  addTearDown(tree.close);
  return tree;
}

List<String> _evidenceTableDeclarationProblems(String path, String source) {
  final parsed = parseString(content: source, throwIfDiagnostics: false);
  final problems = [
    for (final error in parsed.errors) 'evidence table $path: ${error.message}',
  ];
  for (final declaration in parsed.unit.declarations) {
    final allowed = switch (declaration) {
      FunctionTypeAlias() || GenericTypeAlias() => true,
      TopLevelVariableDeclaration(:final variables) => variables.isConst,
      _ => false,
    };
    if (!allowed) {
      final line = parsed.lineInfo.getLocation(declaration.offset).lineNumber;
      problems.add(
        'evidence table $path:$line: only directives, typedefs and '
        'top-level const variables are allowed',
      );
    }
  }
  return problems;
}

void main() {
  final inventory = File(_inventoryPath).readAsLinesSync();
  final rootTests =
      Directory('test')
          .listSync(recursive: true)
          .whereType<File>()
          .map((file) => file.path.replaceAll(r'\', '/'))
          .where((path) => path.endsWith('_test.dart'))
          .toList()
        ..sort();

  test('the inventory is sorted, unique root test files', () {
    expect(inventory, isNotEmpty);
    expect(inventory, orderedEquals([...inventory.toSet()]..sort()));
    expect(rootTests, containsAll(inventory));
    expect(
      inventory,
      contains('test/unit/tooling/markdown_test_suites_test.dart'),
    );
  });

  test('the Markdown lane covers the site build script', () {
    expect(
      inventory,
      contains('test/unit/tooling/build_site_script_test.dart'),
    );
  });

  test('the Markdown-free shards cover every non-inventory root suite', () {
    final workflow =
        loadYaml(File('.github/workflows/ci.yml').readAsStringSync()) as Map;
    final matrix =
        workflow['jobs']['markdown-free-tests']['strategy']['matrix'] as Map;
    final selected = laneFiles('markdown-free', rootTests);
    expect(selected.toSet().intersection(inventory.toSet()), isEmpty);
    expect([...selected, ...inventory], unorderedEquals(rootTests));
    expect(
      selected,
      containsAll([
        for (final entry in suiteExemptions.entries)
          if (entry.value.gate == null) entry.key,
      ]),
    );
    final shards = partitionTests(
      selected,
      readWeights()[testShardLanes['markdown-free']]!,
      (matrix['shard'] as List).length,
    );
    expect(shards, everyElement(isNotEmpty));
    expect(shards.expand((shard) => shard), unorderedEquals(selected));
  });

  test('the workflow row attributes both desktop SDK inputs', () {
    final row = File('doc/ci_selection.md').readAsLinesSync().singleWhere(
      (line) => line.startsWith('| Workflow/selector or unclassified paths |'),
    );
    expect(
      row,
      contains('`.flutter-version` for `windows-2022` and `macos-15`'),
    );
    expect(
      row,
      isNot(contains('`packages/llamadart_validation/` for `macos-15`')),
    );
  });

  test('the Markdown Tests job runs the inventory on Linux', () {
    final workflow =
        loadYaml(File('.github/workflows/ci.yml').readAsStringSync())
            as YamlMap;
    expectMarkdownJob(workflow['jobs']['markdown-tests'] as Map);
  });

  test('the Markdown job contract rejects masking its test step', () {
    final workflow =
        loadYaml(File('.github/workflows/ci.yml').readAsStringSync()) as Map;
    final job = workflow['jobs']['markdown-tests'] as Map;
    final steps = (job['steps'] as List).cast<Map>();
    for (final mutation in [
      {'continue-on-error': true},
      {'if': false},
      {
        'run':
            '${steps.singleWhere((s) => s['name'] == 'Run Markdown tests')['run']} || exit 0',
      },
    ]) {
      final mutated = {
        ...job,
        'steps': [
          for (final step in steps)
            if (step['name'] == 'Run Markdown tests')
              {...step, ...mutation}
            else
              step,
        ],
      };
      expect(
        () => expectMarkdownJob(mutated),
        throwsA(isA<TestFailure>()),
        reason: '$mutation',
      );
    }
  });

  test('the Markdown-Free Tests job runs each shard under both controls', () {
    final workflow =
        loadYaml(File('.github/workflows/ci.yml').readAsStringSync()) as Map;
    final jobs = workflow['jobs'] as Map;
    expectMarkdownFreeJob(
      jobs['markdown-free-tests'] as Map,
      jobs['test-linux-vm'] as Map,
    );
  });

  test(
    'the deletion pass runs its suites without Markdown blobs and restores Git',
    () {
      final workflow =
          loadYaml(File('.github/workflows/ci.yml').readAsStringSync()) as Map;
      final steps = (workflow['jobs']['markdown-free-tests']['steps'] as List)
          .cast<Map>();
      String run(String name) =>
          (steps.singleWhere((step) => step['name'] == name)['run'] as String)
              .replaceAll(r'${{ steps.shard.outputs.files }}', 'suite.dart');

      // A stand-in on PATH, so that the step has to reach its own command.
      final bin = _tree();
      final dart = File('${bin.root.path}/dart')
        ..writeAsStringSync(r'''
#!/usr/bin/env bash
test ! -e README.md || exit 90
git show HEAD:README.md && exit 91
git cat-file -e "$README_BLOB" && exit 92
test "$(git show HEAD:test/nested/fixture.md)" = fixture || exit 93
test "$(git show HEAD:code.txt)" = code || exit 94
echo "suites ran: $*"
exit "$SUITE_EXIT"
''');
      Process.runSync('chmod', ['+x', dart.path]);

      for (final suiteExit in [0, 7]) {
        final checkout = _tree();
        final result = Process.runSync(
          'bash',
          [
            '-eo',
            'pipefail',
            '-c',
            r'''
git init --quiet
git fast-import --quiet <<'EOF'
commit refs/heads/input
committer Fixture <fixture@example.invalid> 0 +0000
data 0
M 100644 inline README.md
data 4
docs
M 100644 inline test/nested/fixture.md
data 7
fixture
M 100644 inline code.txt
data 4
code
EOF
git reset --hard --quiet refs/heads/input
export README_BLOB=$(git rev-parse HEAD:README.md)
'''
                '\n${run(_deleteMarkdown)}\n${run(_deletedMarkdownRun)}',
          ],
          workingDirectory: checkout.root.path,
          environment: {
            'PATH': '${bin.root.path}:${Platform.environment['PATH']}',
            'RUNNER_TEMP': _tree().root.path,
            'SUITE_EXIT': '$suiteExit',
          },
        );
        final output = '${result.stdout}${result.stderr}';
        expect(
          result.stdout,
          contains(
            'suites ran: test -p vm -j 1 --exclude-tags local-only suite.dart',
          ),
          reason: output,
        );
        expect(result.exitCode, suiteExit, reason: output);
        final original = Process.runSync('git', [
          'show',
          'HEAD:README.md',
        ], workingDirectory: checkout.root.path);
        expect(original.stdout, 'docs', reason: '${original.stderr}');
      }
    },
    skip: Platform.isWindows ? 'The CI control uses Linux Bash.' : false,
  );

  const templateConsumers = {
    'markdown-free-tests': 'Overwrite tracked Markdown outside test',
    'test-linux-vm': 'Run VM tests',
  };

  test('both Linux VM lanes require the same pinned llama.cpp templates', () {
    final workflow =
        loadYaml(File('.github/workflows/ci.yml').readAsStringSync()) as Map;
    for (final MapEntry(key: job, value: beforeStep)
        in templateConsumers.entries) {
      expectTemplateSetupBefore(workflow['jobs'][job] as Map, beforeStep);
    }
    final action =
        loadYaml(File('$_templateSetupAction/action.yml').readAsStringSync())
            as Map;
    expectTemplateSetupAction(action);
  });

  test('the Linux VM job contracts reject unavailable template setup', () {
    final workflow =
        loadYaml(File('.github/workflows/ci.yml').readAsStringSync()) as Map;
    for (final MapEntry(key: name, value: beforeStep)
        in templateConsumers.entries) {
      final job = workflow['jobs'][name] as Map;
      final steps = (job['steps'] as List).cast<Map>();
      final index = steps.indexWhere(
        (step) => step['uses'] == _templateSetupAction,
      );
      final setup = steps[index];
      final withoutSetup = [...steps]..removeAt(index);
      for (final MapEntry(key: mutation, value: mutated) in {
        'missing': withoutSetup,
        'conditional': [...steps]..[index] = {...setup, 'if': false},
        'failure masked': [...steps]
          ..[index] = {...setup, 'continue-on-error': true},
        'too late': [...withoutSetup, setup],
      }.entries) {
        expect(
          () =>
              expectTemplateSetupBefore({...job, 'steps': mutated}, beforeStep),
          throwsA(isA<TestFailure>()),
          reason: '$name: $mutation',
        );
      }
    }
  });

  test(
    'the shared template contract rejects missing download or environment',
    () {
      final action =
          loadYaml(File('$_templateSetupAction/action.yml').readAsStringSync())
              as Map;
      final runs = action['runs'] as Map;
      final steps = (runs['steps'] as List).cast<Map>();
      final [cache, download, require] = steps;
      final export = require['run'] as String;
      for (final MapEntry(key: mutation, value: mutated) in {
        'download missing': [cache, require],
        'download disabled': [
          cache,
          {...download, 'if': false},
          require,
        ],
        'download ref unpinned': [
          cache,
          {
            ...download,
            'run': (download['run'] as String).replaceFirst(
              _templateRefPath,
              'wrong.ref',
            ),
          },
          require,
        ],
        'cache key unpinned': [
          {
            ...cache,
            'with': {...cache['with'] as Map, 'key': 'unpinned'},
          },
          download,
          require,
        ],
        for (final variable in [
          'LLAMA_CPP_TEMPLATES_DIR',
          'REQUIRE_LLAMA_CPP_TEMPLATES',
        ])
          '$variable missing': [
            cache,
            download,
            {
              ...require,
              'run': export.replaceFirst(RegExp('.*$variable.*\\n'), ''),
            },
          ],
      }.entries) {
        expect(
          () => expectTemplateSetupAction({
            ...action,
            'runs': {...runs, 'steps': mutated},
          }),
          throwsA(isA<TestFailure>()),
          reason: mutation,
        );
      }
    },
  );

  test('the Markdown-free contract rejects missing or fail-fast shards', () {
    final workflow =
        loadYaml(File('.github/workflows/ci.yml').readAsStringSync()) as Map;
    final jobs = workflow['jobs'] as Map;
    final job = jobs['markdown-free-tests'] as Map;
    final linuxVm = jobs['test-linux-vm'] as Map;
    final strategy = job['strategy'] as Map;
    for (final mutation in [
      {...strategy, 'matrix': <String, Object>{}},
      {...strategy, 'fail-fast': true},
    ]) {
      expect(
        () => expectMarkdownFreeJob({...job, 'strategy': mutation}, linuxVm),
        throwsA(isA<TestFailure>()),
        reason: '$mutation',
      );
    }
  });

  test('the Markdown-free contract rejects any other selection output', () {
    final workflow =
        loadYaml(File('.github/workflows/ci.yml').readAsStringSync()) as Map;
    final jobs = workflow['jobs'] as Map;
    final job = jobs['markdown-free-tests'] as Map;
    final linuxVm = jobs['test-linux-vm'] as Map;
    for (final condition in [
      "needs.changes.outputs.test-linux-coverage == 'true'",
      null,
    ]) {
      expect(
        () => expectMarkdownFreeJob({...job, 'if': condition}, linuxVm),
        throwsA(isA<TestFailure>()),
        reason: '$condition',
      );
    }
  });

  test(
    'the Markdown-free job contract rejects broken fixture setup and passes',
    () {
      final workflow =
          loadYaml(File('.github/workflows/ci.yml').readAsStringSync()) as Map;
      final jobs = workflow['jobs'] as Map;
      final job = jobs['markdown-free-tests'] as Map;
      final linuxVm = jobs['test-linux-vm'] as Map;
      final steps = (job['steps'] as List).cast<Map>().toList();
      for (final (index, step) in steps.indexed) {
        final name = step['name'];
        if (![
          _tinyGgufCache,
          _tinyGgufDownload,
          _shardSelection,
          _nodeWarmup,
          ..._freeSuiteSteps.keys,
        ].contains(name)) {
          continue;
        }
        for (final mutation in <Map<String, Object?>?>[
          null,
          {'continue-on-error': true},
          {'if': false},
          if (step['run'] case final String run)
            {'run': '${run.trimRight()} || true'},
          if (name == _tinyGgufCache)
            {
              'with': {...step['with'] as Map, 'key': 'wrong-cache-key'},
            },
          if (step['run'] == _freeSuitesCommand) {'env': <String, Object>{}},
        ]) {
          final mutated = [...steps];
          if (mutation == null) {
            mutated.removeAt(index);
          } else {
            mutated[index] = {...step, ...mutation};
          }
          expect(
            () => expectMarkdownFreeJob({...job, 'steps': mutated}, linuxVm),
            throwsA(isA<TestFailure>()),
            reason: '$name: $mutation',
          );
        }
        final reordered = [...steps]
          ..removeAt(index)
          ..add(step);
        if (name != _freeSuiteSteps.keys.last) {
          expect(
            () => expectMarkdownFreeJob({...job, 'steps': reordered}, linuxVm),
            throwsA(isA<TestFailure>()),
            reason: '$name runs too late',
          );
        }
      }
    },
  );

  test('the reader inventory, engine and exemptions have CODEOWNERS', () {
    expect(
      File('.github/CODEOWNERS').readAsLinesSync(),
      containsAll([
        '/tool/ci/markdown_test_suites.txt @leehack',
        'tool/ci/test_shards.dart @leehack',
        '/test/unit/tooling/markdown_test_suites_test.dart @leehack',
        '/test/unit/tooling/support/markdown_readers.dart @leehack',
        '/test/unit/tooling/support/markdown_reader_exemptions.dart @leehack',
      ]),
    );
  });

  test('every evidence table is a Markdown-free guard input', () {
    final lines = File('tool/ci/select_jobs.py').readAsLinesSync();
    final start = lines.indexOf('MARKDOWN_FREE_INPUTS = (');
    final inputs = lines
        .sublist(start + 1, lines.indexOf(')', start))
        .map((line) => line.trim());
    expect(const {...evidenceTables}, contains(_exemptionsPath));
    expect(
      inputs,
      containsAll([for (final table in evidenceTables) "'$table',"]),
    );
  });

  test(
    'every suite that may read Markdown is listed or exempt with evidence',
    () {
      final files = repositoryFiles();
      expect(
        _evidenceTableDeclarationProblems(
          _exemptionsPath,
          File(_exemptionsPath).readAsStringSync(),
        ),
        isEmpty,
      );
      expect([
        for (final table in evidenceTables)
          if (table != _exemptionsPath && files.contains(table))
            ..._evidenceTableDeclarationProblems(
              table,
              File(table).readAsStringSync(),
            ),
      ], isEmpty);
      final problems = readerProblems(
        readers: MarkdownReaders(
          files: files,
          packageRoots: workspacePackageRoots(files),
          evidenceTables: evidenceTables,
        ),
        inventory: inventory.toSet(),
        suiteExemptions: suiteExemptions,
        helperExemptions: helperExemptions,
      );
      expect(
        problems,
        isEmpty,
        reason:
            'List a suite that reads tracked Markdown in $_inventoryPath, or '
            'exempt it in test/unit/tooling/support/markdown_reader_exemptions.dart '
            'after reading what it reaches.',
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  group('discovery finds', () {
    void expectFinds(
      String name,
      Map<String, String> files,
      String evidence, {
      String suite = 'test/a_test.dart',
      Map<String, String> packageRoots = const {'llamadart': 'lib'},
    }) {
      test(name, () {
        final tree = _tree();
        files.forEach(tree.write);
        final reach = tree.readers(packageRoots: packageRoots).reach(suite);
        expect(reach.recorded.values.join(';'), contains(evidence));
        expect(tree.problems(packageRoots: packageRoots), [contains(suite)]);
      });
    }

    for (final code in [
      "File('NOTES.md').readAsStringSync();",
      "File('README').readAsStringSync();",
      "Directory('skills').listSync();",
      "Directory('doc').listSync();",
      "File('website/sidebars.json').existsSync();",
      "Process.runSync('git', ['ls-files']);",
      "Directory('.').listSync(recursive: true);",
    ]) {
      test('a suite that has $code', () {
        final tree = _tree()
          ..write('test/a_test.dart', 'void main() { $code }');
        expect(tree.readers().reach('test/a_test.dart').recorded, isNotEmpty);
      });
    }

    const extra = {'extra_pkg': 'packages/extra/lib'};
    expectFinds(
      'a conditional import branch',
      {
        'test/a_test.dart':
            "import 'package:extra_pkg/stub.dart'\n"
            "    if (dart.library.io) 'package:extra_pkg/io_reader.dart';\n"
            'void main() {}',
        'packages/extra/lib/stub.dart': 'const x = 1;',
        'packages/extra/lib/io_reader.dart': "final a = File('README.md');",
      },
      '.md | README',
      packageRoots: extra,
    );
    expectFinds(
      'a package import through a workspace root',
      {
        'test/a_test.dart':
            "import 'package:extra_pkg/reader.dart';\nvoid main() {}",
        'packages/extra/lib/reader.dart': "final b = Directory('doc');",
      },
      'doc/',
      packageRoots: extra,
    );
    expectFinds('a path joined from literals', {
      'test/a_test.dart':
          "void main() { Process.runSync('python3', "
          "[p.join('tool', 'docs', 'reader.py')]); }",
      'tool/docs/reader.py': "open('CHANGELOG.md')\n",
    }, '.md | CHANGELOG');
    expectFinds('a path joined with plus', {
      'test/a_test.dart': "void main() { run('tool/docs/' + 'reader.py'); }",
      'tool/docs/reader.py': "open('CHANGELOG.md')\n",
    }, '.md | CHANGELOG');
    expectFinds('an interpolated script path', {
      'test/a_test.dart':
          "void main() { Process.runSync('python3', "
          "['\$root/tool/docs/reader.py']); }",
      'tool/docs/reader.py': "open('CHANGELOG.md')\n",
    }, '.md | CHANGELOG');
    expectFinds('a script under a working directory', {
      'test/a_test.dart':
          "void main() { Process.runSync('dart', ['tool/cut.dart'], "
          "workingDirectory: 'site'); }",
      'site/tool/cut.dart': "final c = File('docs/a.md');",
    }, '.md');
    expectFinds('a unittest discover of a directory', {
      'test/a_test.dart':
          "void main() { Process.runSync('python3', ['-m', 'unittest', "
          "'discover', '-s', 'test/ci', '-p', 'test_reader.py']); }",
      'test/ci/test_reader.py': 'import reader_lib\n',
      'tool/ci/reader_lib.py': "open('AGENTS.md')\n",
    }, '.md | AGENTS');
    expectFinds('a discover without a pattern', {
      'test/a_test.dart':
          "void main() { run(['unittest', 'discover', '-s', 'test/ci']); }",
      'test/ci/test_other.py': "open('AGENTS.md')\n",
    }, '.md | AGENTS');
    expectFinds('a Python import of a sibling module', {
      'test/a_test.dart': "void main() { run('tool/x/entry.py'); }",
      'tool/x/entry.py': 'from helpers import load\n',
      'tool/x/helpers.py': "open('README.md')\n",
    }, '.md | README');
    expectFinds('a walk rooted at the working directory', {
      'test/a_test.dart': 'void main() { Directory.current.listSync(); }',
    }, 'listSync');
    expectFinds('a walk rooted at the working directory URI', {
      'test/a_test.dart':
          'void main() { Directory.fromUri(Uri.base).listSync(); }',
    }, 'listSync');
    expectFinds('a walk in a helper beside a repository root', {
      'test/a_test.dart': "import 'walk.dart';\nvoid main() {}",
      'test/walk.dart':
          'void walk() { Directory(Directory.current.path).listSync(); }',
    }, 'listSync');
    expectFinds('a git grep of tracked content', {
      'test/a_test.dart':
          "void main() { Process.runSync('git', ['grep', '-l', 'x']); }",
    }, 'git grep');
    expectFinds('an import with no file', {
      'test/a_test.dart': "import 'gone.dart';\nvoid main() {}",
    }, 'unresolved gone.dart');
    expectFinds(
      'a package import with no file',
      {
        'test/a_test.dart':
            "import 'package:extra_pkg/gone.dart';\nvoid main() {}",
      },
      'unresolved package:extra_pkg/gone.dart',
      packageRoots: extra,
    );
  });

  group('discovery ignores', () {
    void expectClean(String name, Map<String, String> files) {
      test(name, () {
        final tree = _tree();
        files.forEach(tree.write);
        expect(tree.readers().reach('test/a_test.dart').recorded, isEmpty);
        expect(tree.problems(), isEmpty);
      });
    }

    expectClean('an import cycle', {
      'test/a_test.dart': "import 'cycle_a.dart';\nvoid main() {}",
      'test/cycle_a.dart': "import 'cycle_b.dart';",
      'test/cycle_b.dart': "import 'cycle_a.dart';",
    });
    expectClean('a comment', {
      'test/a_test.dart': '// See README.md and doc/x.md.\nvoid main() {}',
    });
    expectClean('a directive inside a string', {
      'test/a_test.dart':
          'const text = "import \'gone.dart\'; export \'gone2.dart\';";\n'
          'void main() {}',
    });
    expectClean('a walk of a temp directory', {
      'test/a_test.dart':
          "void main() { Directory.systemTemp.createTempSync('x').listSync(); "
          "Process.runSync('find', ['/tmp']); }",
    });
    expectClean('an external package', {
      'test/a_test.dart': "import 'package:path/path.dart';\nvoid main() {}",
    });
    expectClean('a name that no script matches', {
      'test/a_test.dart': "void main() { File('data.json'); }",
    });

    test('a generated path outside the file universe', () {
      final tree = _tree()
        ..write(
          'test/a_test.dart',
          "void main() { Process.runSync('dart', ['.dart_tool/gen/reader.dart']); }",
        )
        ..writeUntracked(
          '.dart_tool/gen/reader.dart',
          "final d = File('README.md');",
        );
      expect(tree.readers().reach('test/a_test.dart').recorded, isEmpty);
    });

    test('git tokens in a file that does not mention git', () {
      final tree = _tree()
        ..write('test/a_test.dart', "void main() { run('checkout', 'show'); }");
      expect(tree.readers().reach('test/a_test.dart').recorded, isEmpty);
    });
  });

  group('the file universe', () {
    test('lists untracked files, drops ignored paths and broken links', () {
      final tree = _tree();
      final git = Process.runSync('git', [
        'init',
        '--quiet',
      ], workingDirectory: tree.root.path);
      expect(git.exitCode, 0, reason: '${git.stderr}');
      tree
        ..write('.gitignore', 'ignored/\n')
        ..write('test/a_test.dart', 'void main() {}')
        ..writeUntracked('ignored/x.dart', 'const x = 1;');
      try {
        Link(
          p.join(tree.root.path, 'dangling'),
        ).createSync(p.join(tree.root.path, 'missing'));
        Link(p.join(tree.root.path, 'loop')).createSync('loop');
        Link(
          p.join(tree.root.path, 'dirlink'),
        ).createSync(p.join(tree.root.path, 'test'));
      } on FileSystemException {
        markTestSkipped('This host cannot create symbolic links.');
        return;
      }
      expect(repositoryFiles(root: tree.root.path), {
        '.gitignore',
        'test/a_test.dart',
      });
    });

    test('reads package names from pubspecs, shallowest first', () {
      final tree = _tree()
        ..write('pubspec.yaml', 'name: llamadart\n')
        ..write('packages/x/pubspec.yaml', 'name: x_pkg\n')
        ..write('example/y/pubspec.yaml', 'name: llamadart\n');
      expect(workspacePackageRoots(tree.files, root: tree.root.path), {
        'llamadart': 'lib',
        'x_pkg': 'packages/x/lib',
      });
    });
  });

  group('readerProblems', () {
    const suite = 'test/a_test.dart';
    const helper = 'tool/reader.dart';

    _Tree readerTree() => _tree()
      ..write(suite, "import '../tool/reader.dart';\nvoid main() {}")
      ..write(helper, "final a = File('a.md');");

    test('accepts a listed suite and an exempt suite with its evidence', () {
      final tree = readerTree();
      expect(tree.problems(inventory: {suite}), isEmpty);
      expect(
        tree.problems(suites: {suite: _exempt(tree.evidence(suite))}),
        isEmpty,
      );
    });

    test('reports a reader removed from the inventory', () {
      final tree = readerTree();
      expect(tree.problems(inventory: {suite}), isEmpty);
      expect(tree.problems(), [
        allOf(contains(suite), contains('$helper: .md')),
      ]);
    });

    test('reports a suite that is both listed and exempt', () {
      final tree = readerTree();
      expect(
        tree.problems(
          inventory: {suite},
          suites: {suite: _exempt(tree.evidence(suite))},
        ),
        [contains('listed in the inventory and exempt')],
      );
    });

    test('reports an exempt helper that gains a README read', () {
      final tree = readerTree();
      final exempt = {suite: _exempt(tree.evidence(suite))};
      tree.write(helper, "final a = File('a.md'); final b = File('README');");
      expect(tree.problems(suites: exempt), [
        allOf(contains('evidence changed'), contains('.md | README')),
      ]);
    });

    test('reports a helper with no evidence that gains a README read', () {
      final tree = _tree()
        ..write(suite, "import '../tool/reader.dart';\nvoid main() {}")
        ..write(helper, "final a = File('a.json');")
        ..write('test/b_test.dart', "import '../tool/reader.dart';");
      expect(tree.problems(), isEmpty);
      tree.write(helper, "final a = File('README');");
      expect(tree.problems(), [contains(suite), contains('test/b_test.dart')]);
    });

    test('reports an exempt suite whose evidence gained a file', () {
      final tree = readerTree();
      final exempt = {suite: _exempt(tree.evidence(suite))};
      tree
        ..write(helper, "import 'more.dart'; final a = File('a.md');")
        ..write('tool/more.dart', "final c = Directory('doc');");
      expect(tree.problems(suites: exempt), [
        allOf(contains('evidence changed'), contains('tool/more.dart')),
      ]);
    });

    test('reports renamed and deleted evidence files', () {
      final tree = readerTree();
      final exempt = {suite: _exempt(tree.evidence(suite))};
      tree
        ..write('tool/renamed.dart', "final a = File('a.md');")
        ..write(suite, "import '../tool/renamed.dart';")
        ..delete(helper);
      expect(tree.problems(suites: exempt), [
        allOf(contains('evidence changed'), contains('renamed.dart')),
      ]);
      tree
        ..write(suite, "import '../tool/missing.dart';")
        ..delete('tool/renamed.dart');
      expect(tree.problems(suites: exempt), [
        allOf(contains('evidence changed'), contains('unresolved')),
      ]);
    });

    group('helper exemptions', () {
      Map<String, Exemption> helpers(_Tree tree) => {
        'lib/walk.dart': _exempt({
          'lib/walk.dart': tree.readers().evidenceOf('lib/walk.dart'),
        }),
      };

      _Tree walkTree() => _tree()
        ..write(suite, "import '../lib/walk.dart';\nvoid main() {}")
        ..write('lib/walk.dart', 'void w() { Directory.current.listSync(); }');

      test('report a helper exemption with no reason', () {
        final tree = walkTree();
        expect(
          tree.problems(
            helpers: {
              'lib/walk.dart': _exempt({
                'lib/walk.dart': tree.readers().evidenceOf('lib/walk.dart'),
              }, reason: ' '),
            },
          ),
          [contains('helper lib/walk.dart: exemption has no reason')],
        );
      });

      test('stop a helper counting as evidence while its tokens hold', () {
        final tree = walkTree();
        expect(tree.problems(), [contains(suite)]);
        expect(tree.problems(helpers: helpers(tree)), isEmpty);
      });

      test('report a helper that gains a README read', () {
        final tree = walkTree();
        final exempt = helpers(tree);
        tree.write(
          'lib/walk.dart',
          "void w() { Directory.current.listSync(); File('README'); }",
        );
        expect(tree.problems(helpers: exempt), [
          allOf(
            contains('helper lib/walk.dart'),
            contains('README | listSync'),
          ),
        ]);
      });

      test('report a helper that adds a read reusing a recorded token', () {
        final tree = walkTree();
        final exempt = helpers(tree);
        tree.write(
          'lib/walk.dart',
          'void w() { Directory.current.listSync(); '
              "Directory('/other').listSync(); }",
        );
        expect(tree.problems(helpers: exempt), [
          contains('helper lib/walk.dart: evidence changed'),
        ]);
      });

      test('accept a helper edit that leaves its token lines alone', () {
        final tree = walkTree();
        final exempt = helpers(tree);
        tree.write(
          'lib/walk.dart',
          '// moved\n'
              'int unrelated() => 1;\n'
              'void w() {   Directory.current.listSync();   }\n',
        );
        expect(tree.problems(helpers: exempt), isEmpty);
      });

      test('report a renamed or deleted helper', () {
        final tree = walkTree()
          ..write('lib/walk2.dart', 'const x = 1;')
          ..write(suite, "import '../lib/walk2.dart';\nvoid main() {}")
          ..delete('lib/walk.dart');
        expect(tree.problems(helpers: helpers(tree)), [
          contains('no such file'),
        ]);
      });

      test('report a helper no suite reaches any more', () {
        final tree = walkTree()..write(suite, 'void main() {}');
        expect(tree.problems(helpers: helpers(tree)), [
          contains('no suite reaches it'),
        ]);
      });

      test('report a helper that names no Markdown any more', () {
        final tree = walkTree()..write('lib/walk.dart', 'void w() {}');
        expect(
          tree.problems(helpers: helpers(tree)),
          contains(contains('names no Markdown')),
        );
      });

      test('leave a newly reachable reader in the suite evidence', () {
        final tree = walkTree()
          ..write('test/b_test.dart', "import '../tool/new_reader.dart';")
          ..write('tool/new_reader.dart', "final a = File('README.md');");
        expect(tree.problems(helpers: helpers(tree)), [
          allOf(contains('test/b_test.dart'), contains('new_reader.dart')),
        ]);
      });
    });

    test('reports an exempt suite whose helper reuses a recorded token', () {
      final tree = readerTree();
      final exempt = {suite: _exempt(tree.evidence(suite))};
      expect(tree.problems(suites: exempt), isEmpty);
      tree.write(helper, "final a = File('a.md'); final b = File('b.md');");
      expect(tree.problems(suites: exempt), [
        allOf(contains('evidence changed'), contains(helper)),
      ]);
      tree.write(helper, "final a = File('c.md');");
      expect(tree.problems(suites: exempt), [contains('evidence changed')]);
    });

    test('reports an exempt suite whose helper stops naming Markdown', () {
      final tree = readerTree();
      final recorded = tree.evidence(suite);
      expect(recorded, isNotEmpty);
      final exempt = {suite: _exempt(recorded)};
      expect(tree.problems(suites: exempt), isEmpty);

      tree.write(helper, 'const value = 1;');
      expect(tree.evidence(suite), isEmpty);
      expect(tree.problems(suites: exempt), [
        allOf(contains('$suite: evidence changed from'), contains('to (none)')),
      ]);
    });

    test('keeps an exempt suite valid across edits to other lines', () {
      final tree = readerTree();
      final exempt = {suite: _exempt(tree.evidence(suite))};
      tree.write(
        helper,
        "// note\nint other() => 2;\nfinal a =   File('a.md');\n",
      );
      expect(tree.problems(suites: exempt), isEmpty);
    });

    test('reports an exemption behind a gate the suite lacks', () {
      final tree = readerTree();
      expect(
        tree.problems(
          suites: {suite: _exempt(tree.evidence(suite), gate: 'local-only')},
        ),
        [contains('local-only tag')],
      );
      tree.write(
        suite,
        "@Tags(['e2e', 'local-only'])\nlibrary;\n"
        "import '../tool/reader.dart';\nvoid main() {}",
      );
      expect(
        tree.problems(
          suites: {suite: _exempt(tree.evidence(suite), gate: 'local-only')},
        ),
        isEmpty,
      );
    });

    test('reports a gate named only in a commented-out annotation', () {
      final tree = readerTree();
      for (final annotation in [
        "// @Tags(['local-only'])",
        "/* @Tags(['local-only']) */",
      ]) {
        tree.write(
          suite,
          "$annotation\nlibrary;\nimport '../tool/reader.dart';\n"
          'void main() {}',
        );
        expect(
          tree.problems(
            suites: {suite: _exempt(tree.evidence(suite), gate: 'local-only')},
          ),
          [contains('local-only tag')],
          reason: annotation,
        );
      }
    });

    test('reports an exemption with no evidence or no reason', () {
      final tree = _tree()..write(suite, 'void main() {}');
      expect(tree.problems(suites: {suite: _exempt({})}), [
        contains('records no evidence'),
      ]);
      final readerSuite = readerTree();
      expect(
        readerSuite.problems(
          suites: {suite: _exempt(readerSuite.evidence(suite), reason: ' ')},
        ),
        [contains('no reason')],
      );
    });

    test('reports an exemption for a file that is not a suite', () {
      final tree = readerTree();
      expect(
        tree.problems(
          inventory: {suite},
          suites: {'test/gone_test.dart': _exempt(tree.evidence(suite))},
        ),
        [contains('not a root test suite')],
      );
    });

    group('evidence tables', () {
      const table = 'test/support/table.dart';
      const engine = 'test/support/engine.dart';
      const selector = 'tool/select.py';
      const recorded = 'tool/recorded.py';

      test('allow only directives, typedefs and const variables', () {
        expect(
          _evidenceTableDeclarationProblems(
            table,
            'import "engine.dart";\n'
            'typedef Evidence = ({String path});\n'
            'const Evidence evidence = (path: "README.md");',
          ),
          isEmpty,
        );
        for (final source in [
          "final x = MarkdownReaders(files: {'README.md'}).tokensOf('README.md');",
          'var value = 1;',
          'late final int value;',
          'void read() {}',
          'int get value => 1;',
          'class Table { int get value => 1; }',
          'class Table = Base with Mixin;',
          'mixin Table {}',
          'enum Table { value }',
          'extension Table on int {}',
          'extension type Table(int value) {}',
        ]) {
          expect(_evidenceTableDeclarationProblems(table, source), [
            'evidence table $table:1: only directives, typedefs and '
                'top-level const variables are allowed',
          ], reason: source);
        }
        expect(
          _evidenceTableDeclarationProblems(table, 'const value = ;'),
          isNotEmpty,
        );
      });

      _Tree tableTree({String imports = ''}) => _tree()
        ..write(suite, "void main() { run('$selector'); }")
        ..write(selector, "INPUTS = ('$table',)")
        ..write(
          table,
          "import 'engine.dart';\n$imports"
          "const evidence = {'$recorded': '.md | README @00000000'};",
        )
        ..write(engine, "import 'dart:io';\nfinal a = File('NOTES.md');")
        ..write(recorded, "open('README.md')");

      test('are followed through their directives only', () {
        final tree = tableTree();
        expect(tree.readers().reach(suite).recorded.keys, {
          table,
          engine,
          recorded,
        });
        final reach = tree.readers(tables: {table}).reach(suite);
        expect(reach.recorded.keys, {engine});
        expect(reach.files, containsAll([table, engine]));
        expect(reach.files, isNot(contains(recorded)));
        expect(
          tree.problems(
            tables: {table},
            suites: {suite: _exempt(reach.recorded)},
          ),
          isEmpty,
        );
      });

      for (final uri in [
        'dart:io',
        'package:file/local.dart',
        'package:llamadart/missing.dart',
      ]) {
        test('report an import of $uri that discovery cannot follow', () {
          final checked = tableTree();
          final evidence = checked.readers(tables: {table}).reach(suite);
          final tree = tableTree(imports: "import '$uri';\n");
          expect(
            tree.problems(
              tables: {table},
              suites: {suite: _exempt(evidence.recorded)},
            ),
            [
              allOf(
                contains('evidence changed'),
                contains('$table: '),
                contains(uri),
              ),
            ],
          );
        });
      }

      test('report a table that is not a file', () {
        expect(
          tableTree().problems(inventory: {suite}, tables: {'gone.dart'}),
          [contains('evidence table gone.dart: no such file')],
        );
      });
    });

    test('compares the recorded tokens, not only their presence', () {
      final tree = readerTree();
      expect(
        tree.problems(
          suites: {
            suite: _exempt({helper: '.md | README @00000000'}),
          },
        ),
        [contains('evidence changed')],
      );
    });
  });
}
