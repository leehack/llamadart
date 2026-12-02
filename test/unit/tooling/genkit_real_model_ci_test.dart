@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:test/test.dart';

import '../../../tool/ci/genkit_real_model_ci.dart';

List<String> _buildReporterLines({
  List<String> skippedSuites = const <String>[],
  bool skipThinkingBudget = false,
  String? failingSuite,
  bool postDoneError = false,
  bool omitTestDone = false,
  bool doneSuccess = true,
  bool omitDone = false,
  bool hiddenOnlySuite = false,
  bool metadataSkip = false,
  String Function(String suite)? formatSuitePath,
}) {
  final events = <Map<String, dynamic>>[
    <String, dynamic>{'type': 'start', 'time': 0},
  ];
  var time = 10;
  var suiteId = 0;
  var testId = 1;

  void addSuite(
    String rawSuite,
    List<({String name, bool skipped, bool failed, bool hidden})> tests,
  ) {
    final id = suiteId++;
    final suitePath = formatSuitePath != null
        ? formatSuitePath(rawSuite)
        : rawSuite;
    events.add(<String, dynamic>{
      'type': 'suite',
      'time': time++,
      'suite': <String, dynamic>{'id': id, 'platform': 'vm', 'path': suitePath},
    });
    final loadId = testId++;
    events.add(<String, dynamic>{
      'type': 'testStart',
      'time': time++,
      'test': <String, dynamic>{
        'id': loadId,
        'name': 'loading $suitePath',
        'suiteID': id,
        'groupIDs': const <int>[],
        'metadata': <String, dynamic>{'skip': false, 'skipReason': null},
      },
    });
    events.add(<String, dynamic>{
      'type': 'testDone',
      'time': time++,
      'testID': loadId,
      'result': 'success',
      'skipped': false,
      'hidden': true,
    });
    for (final item in tests) {
      final currentTestId = testId++;
      events.add(<String, dynamic>{
        'type': 'testStart',
        'time': time++,
        'test': <String, dynamic>{
          'id': currentTestId,
          'name': item.name,
          'suiteID': id,
          'groupIDs': const <int>[],
          'metadata': <String, dynamic>{
            'skip': metadataSkip && item.skipped,
            'skipReason': metadataSkip && item.skipped ? 'disabled' : null,
          },
        },
      });
      if (item.failed && !postDoneError) {
        events.add(<String, dynamic>{
          'type': 'error',
          'time': time++,
          'testID': currentTestId,
          'error': 'assertion failed',
          'stackTrace': '',
          'isFailure': true,
        });
      }
      if (!omitTestDone) {
        events.add(<String, dynamic>{
          'type': 'testDone',
          'time': time++,
          'testID': currentTestId,
          'result': item.failed && !postDoneError ? 'failure' : 'success',
          'skipped': item.skipped,
          'hidden': item.hidden,
        });
      }
      if (item.failed && postDoneError) {
        events.add(<String, dynamic>{
          'type': 'error',
          'time': time++,
          'testID': currentTestId,
          'error': 'late uncaught error',
          'stackTrace': '',
          'isFailure': false,
        });
      }
    }
  }

  for (final suite in requiredQwen3ToolSuites) {
    final isSkipped = skippedSuites.contains(suite);
    final isFailing = failingSuite == suite;
    addSuite(
      suite,
      hiddenOnlySuite && suite == requiredQwen3ToolSuites.first
          ? const <({String name, bool skipped, bool failed, bool hidden})>[]
          : <({String name, bool skipped, bool failed, bool hidden})>[
              (
                name: 'contract in $suite',
                skipped: isSkipped,
                failed: isFailing,
                hidden: false,
              ),
            ],
    );
  }

  for (final entry in requiredNamedRealModelTests.entries) {
    addSuite(entry.key, <
      ({String name, bool skipped, bool failed, bool hidden})
    >[
      for (final name in entry.value)
        (
          name: name,
          skipped: skipThinkingBudget && name.contains('Qwen3 thinking budget'),
          failed: false,
          hidden: false,
        ),
      (
        name:
            'Qwen3.5 runs recommended nonthinking sampling with presence penalty',
        skipped: true,
        failed: false,
        hidden: false,
      ),
    ]);
  }

  // Unrelated optional real-model suites may skip in CI without failing.
  for (final optionalSuite in const <String>[
    'test/integration/genkit/media/real_model_speech_test.dart',
    'test/integration/genkit/examples/real_model_examples_test.dart',
  ]) {
    addSuite(
      optionalSuite,
      <({String name, bool skipped, bool failed, bool hidden})>[
        (
          name: 'optional contract in $optionalSuite',
          skipped: true,
          failed: false,
          hidden: false,
        ),
      ],
    );
  }

  if (!omitDone) {
    events.add(<String, dynamic>{
      'type': 'done',
      'time': time++,
      'success': doneSuccess,
    });
  }
  return events.map(jsonEncode).toList(growable: false);
}

void main() {
  group('parseIntegrationToolModelSpec', () {
    test('parses pinned Qwen3 fixture from real_model_test_support.dart', () {
      final source = File(
        'packages/genkit_llamadart/test/integration/genkit/test_support/'
        'real_model_test_support.dart',
      ).readAsStringSync();

      final spec = parseIntegrationToolModelSpec(source);
      expect(spec.repository, 'unsloth/Qwen3-1.7B-GGUF');
      expect(spec.fileName, 'Qwen3-1.7B-Q4_K_M.gguf');
      expect(spec.revision, 'd7f544eead698dbd1f15126ef60b45a1e1933222');
      expect(
        spec.expectedSha256,
        'b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897',
      );
      expect(spec.expectedSizeBytes, 1107409472);
      expect(
        spec.cacheFileName,
        'unsloth__Qwen3-1.7B-GGUF__d7f544eead698dbd1f15126ef60b45a1e1933222__Qwen3-1.7B-Q4_K_M.gguf',
      );
      expect(
        spec.downloadUrl,
        'https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/'
        'd7f544eead698dbd1f15126ef60b45a1e1933222/Qwen3-1.7B-Q4_K_M.gguf?download=true',
      );
    });

    test(
      'ignores commented declarations and handles adjacent string literals',
      () {
        const source = '''
// const HuggingFaceModelSpec integrationToolModel = HuggingFaceModelSpec(
//   repository: 'evil/commented-out',
// );
/*
const HuggingFaceModelSpec integrationToolModel = HuggingFaceModelSpec(
  repository: 'evil/block-commented',
  /* nested */
);
*/
String helper() => '\${'x'}';
const HuggingFaceModelSpec integrationToolModel = HuggingFaceModelSpec(
  repository: 'unsloth/Qwen3-1.7B-GGUF',
  fileName: 'Qwen3-1.7B-Q4_K_M.gguf',
  revision: 'd7f544eead698dbd1f15126ef60b45a1e1933222',
  expectedSha256:
      'b139949c5bd74937ad8ed8c8cf3d9ffb'
      '1e99c866c823204dc42c0d91fa181897',
  expectedSizeBytes: 1107409472,
);
''';
        final spec = parseIntegrationToolModelSpec(source);
        expect(
          spec.expectedSha256,
          'b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897',
        );
      },
    );

    test('rejects missing, duplicate, and invalid specs', () {
      expect(
        () => parseIntegrationToolModelSpec('const int x = 1;'),
        throwsFormatException,
      );

      const validDecl = '''
const HuggingFaceModelSpec integrationToolModel = HuggingFaceModelSpec(
  repository: 'unsloth/Qwen3-1.7B-GGUF',
  fileName: 'Qwen3-1.7B-Q4_K_M.gguf',
  revision: 'd7f544eead698dbd1f15126ef60b45a1e1933222',
  expectedSha256: 'b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897',
  expectedSizeBytes: 1107409472,
);
''';
      expect(
        () => parseIntegrationToolModelSpec('$validDecl\n$validDecl'),
        throwsFormatException,
      );

      for (final invalid in <String>[
        validDecl.replaceFirst(
          'd7f544eead698dbd1f15126ef60b45a1e1933222',
          'main',
        ),
        validDecl.replaceFirst(
          'b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897',
          'short',
        ),
        validDecl.replaceFirst('1107409472', '0'),
        validDecl.replaceFirst('Qwen3-1.7B-Q4_K_M.gguf', '../escape.gguf'),
      ]) {
        expect(
          () => parseIntegrationToolModelSpec(invalid),
          throwsFormatException,
          reason: invalid,
        );
      }
    });
  });

  group('provisionToolModel and OS digest verification', () {
    test('computeFileSha256 matches package:crypto on a real file', () async {
      final temp = await Directory.systemTemp.createTemp('genkit-sha-');
      addTearDown(() => temp.delete(recursive: true));
      final payload = utf8.encode('genkit-qwen3-fixture-checksum-check');
      final file = File('${temp.path}/sample.bin')..writeAsBytesSync(payload);

      final actual = await computeFileSha256(file);
      final expected = crypto.sha256.convert(payload).toString();
      expect(actual, expected);
    });

    test('warm cache hit reuses verified bytes with zero downloads', () async {
      final temp = await Directory.systemTemp.createTemp('genkit-warm-');
      addTearDown(() => temp.delete(recursive: true));
      final payload = utf8.encode('verified-model-bytes');
      final spec = PinnedModelSpec(
        repository: 'unsloth/Qwen3-1.7B-GGUF',
        fileName: 'Qwen3-1.7B-Q4_K_M.gguf',
        revision: 'd7f544eead698dbd1f15126ef60b45a1e1933222',
        expectedSha256: crypto.sha256.convert(payload).toString(),
        expectedSizeBytes: payload.length,
      );
      final cached = File('${temp.path}/${spec.cacheFileName}')
        ..writeAsBytesSync(payload);
      var downloads = 0;

      final result = await provisionToolModel(
        spec: spec,
        cacheDir: temp,
        downloadFile: (_, _, {hfToken}) async => downloads++,
      );
      expect(downloads, 0);
      expect(result.cacheHit, isTrue);
      expect(result.path, cached.absolute.path);
      expect(result.sizeBytes, payload.length);
      expect(result.sha256, spec.expectedSha256);
    });

    test('corrupt cached bytes are discarded and re-downloaded', () async {
      final temp = await Directory.systemTemp.createTemp('genkit-corrupt-');
      addTearDown(() => temp.delete(recursive: true));
      final goodBytes = utf8.encode('good-model-payload');
      final spec = PinnedModelSpec(
        repository: 'unsloth/Qwen3-1.7B-GGUF',
        fileName: 'Qwen3-1.7B-Q4_K_M.gguf',
        revision: 'd7f544eead698dbd1f15126ef60b45a1e1933222',
        expectedSha256: crypto.sha256.convert(goodBytes).toString(),
        expectedSizeBytes: goodBytes.length,
      );
      final cached = File('${temp.path}/${spec.cacheFileName}')
        ..writeAsBytesSync(utf8.encode('bad-bytes'));

      final result = await provisionToolModel(
        spec: spec,
        cacheDir: temp,
        hfToken: 'secret-token',
        downloadFile: (url, destination, {hfToken}) async {
          expect(url.toString(), spec.downloadUrl);
          expect(hfToken, 'secret-token');
          expect(destination.path, endsWith('.part'));
          await destination.writeAsBytes(goodBytes);
        },
      );
      expect(result.cacheHit, isFalse);
      expect(cached.readAsBytesSync(), goodBytes);
      expect(File('${cached.path}.part').existsSync(), isFalse);
    });

    test('bad downloaded checksum deletes partial file and throws', () async {
      final temp = await Directory.systemTemp.createTemp('genkit-bad-dl-');
      addTearDown(() => temp.delete(recursive: true));
      final goodBytes = utf8.encode('expected-good-bytes');
      final badBytes = utf8.encode('tampered-bad-bytess');
      expect(badBytes.length, goodBytes.length);
      final spec = PinnedModelSpec(
        repository: 'unsloth/Qwen3-1.7B-GGUF',
        fileName: 'Qwen3-1.7B-Q4_K_M.gguf',
        revision: 'd7f544eead698dbd1f15126ef60b45a1e1933222',
        expectedSha256: crypto.sha256.convert(goodBytes).toString(),
        expectedSizeBytes: goodBytes.length,
      );

      await expectLater(
        provisionToolModel(
          spec: spec,
          cacheDir: temp,
          downloadFile: (_, destination, {hfToken}) async {
            await destination.writeAsBytes(badBytes);
          },
        ),
        throwsStateError,
      );
      expect(temp.listSync(), isEmpty);
    });

    test('bad downloaded byte count deletes partial file and throws', () async {
      final temp = await Directory.systemTemp.createTemp('genkit-bad-size-');
      addTearDown(() => temp.delete(recursive: true));
      final goodBytes = utf8.encode('expected-good-bytes');
      final spec = PinnedModelSpec(
        repository: 'unsloth/Qwen3-1.7B-GGUF',
        fileName: 'Qwen3-1.7B-Q4_K_M.gguf',
        revision: 'd7f544eead698dbd1f15126ef60b45a1e1933222',
        expectedSha256: crypto.sha256.convert(goodBytes).toString(),
        expectedSizeBytes: goodBytes.length,
      );

      await expectLater(
        provisionToolModel(
          spec: spec,
          cacheDir: temp,
          downloadFile: (_, destination, {hfToken}) async {
            await destination.writeAsBytes(utf8.encode('short'));
          },
        ),
        throwsStateError,
      );
      expect(temp.listSync(), isEmpty);
    });

    test(
      'downloadWithCurl rejects unsafe HF_TOKEN without leaking it',
      () async {
        final temp = await Directory.systemTemp.createTemp(
          'genkit-curl-token-',
        );
        addTearDown(() => temp.delete(recursive: true));
        for (final unsafe in <String>[
          'hf_bad\nheader = "X-Evil: 1"',
          'hf_bad\rvalue',
          'hf_bad"quote',
          r'hf_bad\slash',
        ]) {
          await expectLater(
            () => downloadWithCurl(
              Uri.parse('https://example.invalid/model.gguf'),
              File('${temp.path}/out.gguf'),
              hfToken: unsafe,
            ),
            throwsA(
              isA<ArgumentError>().having(
                (error) => error.toString(),
                'message',
                isNot(contains('hf_bad')),
              ),
            ),
          );
        }
      },
    );
  });

  group('verifyGenkitRealModelContracts skip guard', () {
    test('passes when required contracts run and unrelated ones skip', () {
      final lines = _buildReporterLines();
      final result = verifyGenkitRealModelContracts(
        lines: lines,
        packageRoot: '.',
      );
      expect(result.ok, isTrue, reason: result.failures.join('\n'));
      expect(
        result.verifiedTests.map((t) => t.suite).toSet(),
        equals(<String>{
          ...requiredQwen3ToolSuites,
          ...requiredNamedRealModelTests.keys,
        }),
      );
    });

    test('passes when a required contract succeeds on retry', () async {
      final temp = await Directory.systemTemp.createTemp('genkit-retry-');
      addTearDown(() => temp.delete(recursive: true));
      final suite = File('${temp.path}/retry_test.dart')
        ..writeAsStringSync('''
import 'package:test/test.dart';

void main() {
  var attempts = 0;
  test('required contract', () => expect(++attempts, 2), retry: 1);
}
''');
      final reporter = File('${temp.path}/reporter.jsonl');
      final run = await Process.run(Platform.resolvedExecutable, <String>[
        'test',
        '-p',
        'vm',
        '--reporter=silent',
        '--file-reporter=json:${reporter.path}',
        suite.path,
      ]);
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');

      final result = verifyGenkitRealModelContracts(
        lines: reporter.readAsLinesSync(),
        packageRoot: temp.path,
        requiredSuites: ['retry_test.dart'],
        requiredNamedTests: const {},
      );
      expect(result.ok, isTrue, reason: result.failures.join('\n'));
      expect(result.verifiedTests.single.name, 'required contract');
    });

    test('normalizes absolute POSIX and Windows paths under packageRoot', () {
      final posixResult = verifyGenkitRealModelContracts(
        lines: _buildReporterLines(
          formatSuitePath: (suite) =>
              '/home/runner/work/llamadart/llamadart/packages/genkit_llamadart/$suite',
        ),
        packageRoot:
            '/home/runner/work/llamadart/llamadart/packages/genkit_llamadart/',
      );
      expect(posixResult.ok, isTrue, reason: posixResult.failures.join('\n'));

      final windowsResult = verifyGenkitRealModelContracts(
        lines: _buildReporterLines(
          formatSuitePath: (suite) =>
              'C:\\repo\\packages\\genkit_llamadart\\${suite.replaceAll('/', '\\')}',
        ),
        packageRoot: r'C:\repo\packages\genkit_llamadart',
      );
      expect(
        windowsResult.ok,
        isTrue,
        reason: windowsResult.failures.join('\n'),
      );
    });

    test('fails when any required Qwen3 tool or grammar suite skips', () {
      for (final suite in requiredQwen3ToolSuites) {
        final result = verifyGenkitRealModelContracts(
          lines: _buildReporterLines(skippedSuites: <String>[suite]),
          packageRoot: '.',
        );
        expect(result.ok, isFalse, reason: suite);
        expect(
          result.failures.any(
            (failure) => failure.contains(suite) && failure.contains('skipped'),
          ),
          isTrue,
          reason: result.failures.join('\n'),
        );
      }
    });

    test('fails when metadata.skip skips a required suite', () {
      final result = verifyGenkitRealModelContracts(
        lines: _buildReporterLines(
          skippedSuites: <String>[requiredQwen3ToolSuites.first],
          metadataSkip: true,
        ),
        packageRoot: '.',
      );
      expect(result.ok, isFalse);
      expect(result.failures.join('\n'), contains('skipped'));
    });

    test(
      'fails when Qwen3 thinking budget test skips while SmolLM2 passes',
      () {
        final result = verifyGenkitRealModelContracts(
          lines: _buildReporterLines(skipThinkingBudget: true),
          packageRoot: '.',
        );
        expect(result.ok, isFalse);
        expect(
          result.failures.single,
          contains('Qwen3 thinking budget closes reasoning in chat'),
        );
      },
    );

    test(
      'fails on missing suite, hidden-only suite, failure, and bad stream',
      () {
        final withoutFirstSuite = _buildReporterLines(
          formatSuitePath: (suite) => suite == requiredQwen3ToolSuites.first
              ? 'test/other_unrelated_test.dart'
              : suite,
        );
        expect(
          verifyGenkitRealModelContracts(
            lines: withoutFirstSuite,
            packageRoot: '.',
          ).ok,
          isFalse,
        );

        expect(
          verifyGenkitRealModelContracts(
            lines: _buildReporterLines(hiddenOnlySuite: true),
            packageRoot: '.',
          ).ok,
          isFalse,
        );

        expect(
          verifyGenkitRealModelContracts(
            lines: _buildReporterLines(
              failingSuite: requiredQwen3ToolSuites.last,
              doneSuccess: false,
            ),
            packageRoot: '.',
          ).ok,
          isFalse,
        );

        expect(
          verifyGenkitRealModelContracts(
            lines: _buildReporterLines(
              failingSuite: requiredQwen3ToolSuites.last,
              postDoneError: true,
            ),
            packageRoot: '.',
          ).ok,
          isFalse,
        );

        expect(
          verifyGenkitRealModelContracts(
            lines: _buildReporterLines(omitTestDone: true),
            packageRoot: '.',
          ).ok,
          isFalse,
        );

        expect(
          verifyGenkitRealModelContracts(
            lines: _buildReporterLines(doneSuccess: false),
            packageRoot: '.',
          ).ok,
          isFalse,
        );

        expect(
          verifyGenkitRealModelContracts(
            lines: _buildReporterLines(omitDone: true),
            packageRoot: '.',
          ).ok,
          isFalse,
        );

        expect(
          verifyGenkitRealModelContracts(
            lines: const <String>['{not json'],
            packageRoot: '.',
          ).ok,
          isFalse,
        );
      },
    );

    test('CLI verify-contracts exits 0 on pass and 1 on skip', () async {
      final temp = await Directory.systemTemp.createTemp('genkit-cli-');
      addTearDown(() => temp.delete(recursive: true));
      final passLog = File('${temp.path}/pass.jsonl')
        ..writeAsStringSync('${_buildReporterLines().join('\n')}\n');
      final skipLog = File('${temp.path}/skip.jsonl')
        ..writeAsStringSync(
          '${_buildReporterLines(skippedSuites: <String>[requiredQwen3ToolSuites.first]).join('\n')}\n',
        );

      final passRun = await Process.run(Platform.resolvedExecutable, <String>[
        'tool/ci/genkit_real_model_ci.dart',
        'verify-contracts',
        '--reporter-file',
        passLog.path,
        '--package-root',
        '.',
      ]);
      expect(passRun.exitCode, 0, reason: '${passRun.stderr}');
      expect('${passRun.stdout}', contains('PASS (executed, skipped=false):'));

      final skipRun = await Process.run(Platform.resolvedExecutable, <String>[
        'tool/ci/genkit_real_model_ci.dart',
        'verify-contracts',
        '--reporter-file',
        skipLog.path,
        '--package-root',
        '.',
      ]);
      expect(skipRun.exitCode, 1);
      expect('${skipRun.stderr}', contains(requiredQwen3ToolSuites.first));
    });
  });

  group('repository drift guards', () {
    test('required Qwen3 suites and named tests match repository files', () {
      const pkgRoot = 'packages/genkit_llamadart';
      for (final suite in requiredQwen3ToolSuites) {
        final file = File('$pkgRoot/$suite');
        expect(file.existsSync(), isTrue, reason: suite);
        final content = file.readAsStringSync();
        expect(
          content,
          contains('resolveIntegrationToolModelPath()'),
          reason: suite,
        );
      }
      for (final entry in requiredNamedRealModelTests.entries) {
        final file = File('$pkgRoot/${entry.key}');
        expect(file.existsSync(), isTrue, reason: entry.key);
        final content = file.readAsStringSync();
        for (final name in entry.value) {
          expect(content, contains(name), reason: '${entry.key}: $name');
        }
      }

      final toolTaggedSuites =
          Directory('$pkgRoot/test')
              .listSync(recursive: true)
              .whereType<File>()
              .where((file) => file.path.endsWith('_test.dart'))
              .where((file) => file.readAsStringSync().contains("'tool-model'"))
              .map(
                (file) => file.path
                    .replaceAll('\\', '/')
                    .substring('$pkgRoot/'.length),
              )
              .toList()
            ..sort();
      expect(toolTaggedSuites, unorderedEquals(requiredQwen3ToolSuites));
    });
  });
}
