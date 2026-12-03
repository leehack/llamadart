import 'dart:convert';
import 'dart:io';

/// Environment variable supplying a pre-verified local Qwen3 tool fixture path.
const String genkitToolModelPathEnv = 'LLAMADART_INTEGRATION_TOOL_MODEL_PATH';

/// Dedicated Qwen3 tool and grammar contract suites that must execute in CI.
const List<String> requiredQwen3ToolSuites = <String>[
  'test/integration/genkit/plugin/real_model_constrained_grammar_test.dart',
  'test/integration/genkit/plugin/real_model_tool_calling_test.dart',
  'test/integration/genkit/plugin/real_model_constrained_tools_test.dart',
  'test/integration/genkit/plugin/real_model_rich_tool_schemas_test.dart',
];

/// Individual tests required inside mixed-fixture real-model suites.
const Map<String, List<String>>
requiredNamedRealModelTests = <String, List<String>>{
  'test/integration/genkit/plugin/real_model_inference_controls_test.dart':
      <String>[
        'native prefix reuse, batching and ngram speculation preserve greedy text',
        'Qwen3 thinking budget closes reasoning in chat and constrained JSON',
      ],
};

/// Pinned Hugging Face model specification extracted from test support.
class PinnedModelSpec {
  /// Creates a pinned model specification.
  const PinnedModelSpec({
    required this.repository,
    required this.fileName,
    required this.revision,
    required this.expectedSha256,
    required this.expectedSizeBytes,
  });

  /// Hugging Face repository identifier (`owner/name`).
  final String repository;

  /// Model file name within [repository].
  final String fileName;

  /// Immutable 40-character hexadecimal Git commit SHA in [repository].
  final String revision;

  /// Expected lowercase 64-character hexadecimal SHA-256 digest.
  final String expectedSha256;

  /// Expected exact byte size of the pinned model artifact.
  final int expectedSizeBytes;

  /// Cache file name matching `HuggingFaceModelSpec.cacheFileName`.
  String get cacheFileName =>
      '${repository.replaceAll('/', '__')}__${revision}__$fileName';

  /// Pinned download URL matching `HuggingFaceModelSpec.downloadUrl`.
  String get downloadUrl =>
      'https://huggingface.co/$repository/resolve/$revision/$fileName?download=true';
}

/// Result of provisioning and verifying the pinned Qwen3 tool fixture.
class ProvisionResult {
  /// Creates a provisioning result record.
  const ProvisionResult({
    required this.path,
    required this.cacheHit,
    required this.sizeBytes,
    required this.sha256,
  });

  /// Absolute path to the verified fixture file.
  final String path;

  /// Whether an existing cached file matched size and SHA-256 without download.
  final bool cacheHit;

  /// Verified byte length of the fixture file.
  final int sizeBytes;

  /// Verified lowercase SHA-256 digest of the fixture file.
  final String sha256;
}

/// Executed contract test recorded by [verifyGenkitRealModelContracts].
class VerifiedContractTest {
  /// Creates a verified test summary.
  const VerifiedContractTest({
    required this.suite,
    required this.name,
    required this.durationMs,
  });

  /// Normalized POSIX suite path relative to the package root.
  final String suite;

  /// Test name reported by `dart test`.
  final String name;

  /// Test duration in milliseconds reported by `dart test`.
  final int durationMs;
}

/// Outcome of verifying required real-model contracts from a test JSON log.
class ContractVerificationResult {
  /// Creates a contract verification result.
  const ContractVerificationResult({
    required this.failures,
    required this.verifiedTests,
  });

  /// Failure reasons discovered during verification; empty when [ok] is true.
  final List<String> failures;

  /// Required contract tests confirmed to have executed without skipping.
  final List<VerifiedContractTest> verifiedTests;

  /// Whether every required suite and named test executed and passed.
  bool get ok => failures.isEmpty;
}

final RegExp _integrationToolModelPattern = RegExp(
  r'\b(?:const\s+)?HuggingFaceModelSpec\s+integrationToolModel\s*=\s*(?:const\s+)?HuggingFaceModelSpec\s*\(',
);

/// Parses `integrationToolModel` from `real_model_test_support.dart` source.
PinnedModelSpec parseIntegrationToolModelSpec(String source) {
  final stripped = _stripDartComments(source);
  final matches = _integrationToolModelPattern.allMatches(stripped).toList();
  if (matches.isEmpty) {
    throw const FormatException(
      'Could not locate integrationToolModel in spec source.',
    );
  }
  if (matches.length > 1) {
    throw const FormatException(
      'Found multiple integrationToolModel declarations in spec source.',
    );
  }

  final openParenIndex = matches.single.end - 1;
  final closeParenIndex = _findMatchingParen(stripped, openParenIndex);
  final body = stripped.substring(openParenIndex + 1, closeParenIndex);
  final namedArgs = _parseNamedArguments(body);

  String requireStringField(String name) {
    final raw = namedArgs[name];
    if (raw == null) {
      throw FormatException('Missing required field "$name".');
    }
    return _parseDartStringLiteralSequence(raw, name);
  }

  final repository = requireStringField('repository');
  final fileName = requireStringField('fileName');
  final revision = requireStringField('revision').toLowerCase();
  final expectedSha256 = requireStringField('expectedSha256').toLowerCase();

  final sizeRaw = namedArgs['expectedSizeBytes'];
  if (sizeRaw == null) {
    throw const FormatException('Missing required field "expectedSizeBytes".');
  }
  final normalizedSize = sizeRaw.replaceAll('_', '').trim();
  final expectedSizeBytes = int.tryParse(normalizedSize);
  if (expectedSizeBytes == null || expectedSizeBytes <= 0) {
    throw FormatException(
      'Invalid expectedSizeBytes "$sizeRaw": expected a positive integer.',
    );
  }

  final repoParts = repository.split('/');
  if (!RegExp(r'^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$').hasMatch(repository) ||
      repoParts.any((part) => part == '.' || part == '..')) {
    throw FormatException('Invalid repository "$repository".');
  }
  if (!RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(fileName) ||
      fileName == '.' ||
      fileName.contains('..')) {
    throw FormatException('Invalid fileName "$fileName".');
  }
  if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(revision)) {
    throw FormatException('Invalid revision "$revision".');
  }
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedSha256)) {
    throw FormatException('Invalid expectedSha256 "$expectedSha256".');
  }

  return PinnedModelSpec(
    repository: repository,
    fileName: fileName,
    revision: revision,
    expectedSha256: expectedSha256,
    expectedSizeBytes: expectedSizeBytes,
  );
}

/// Computes the lowercase SHA-256 hex digest of [file] using OS tools.
Future<String> computeFileSha256(File file) async {
  late final ProcessResult result;
  if (Platform.isLinux) {
    result = await Process.run('sha256sum', <String>[file.path]);
  } else if (Platform.isMacOS) {
    result = await Process.run('shasum', <String>['-a', '256', file.path]);
  } else if (Platform.isWindows) {
    result = await Process.run('certutil', <String>[
      '-hashfile',
      file.path,
      'SHA256',
    ]);
  } else {
    throw UnsupportedError(
      'Unsupported platform for SHA-256 verification: ${Platform.operatingSystem}',
    );
  }

  if (result.exitCode != 0) {
    throw StateError(
      'SHA-256 verification failed for ${file.path} (exit ${result.exitCode}).',
    );
  }

  final stdoutText = '${result.stdout}';
  if (Platform.isWindows) {
    for (final line in LineSplitter.split(stdoutText)) {
      final compact = line.replaceAll(RegExp(r'\s+'), '').toLowerCase();
      if (RegExp(r'^[0-9a-f]{64}$').hasMatch(compact)) {
        return compact;
      }
    }
  } else {
    final match = RegExp(r'^\s*([0-9a-fA-F]{64})\b').firstMatch(stdoutText);
    if (match != null) {
      return match.group(1)!.toLowerCase();
    }
  }

  throw StateError('Unable to parse SHA-256 digest for ${file.path}.');
}

/// Downloads [url] to [destination] via `curl`, passing [hfToken] via stdin.
Future<void> downloadWithCurl(
  Uri url,
  File destination, {
  String? hfToken,
}) async {
  final hasToken = hfToken != null && hfToken.isNotEmpty;
  if (hasToken && RegExp(r'[\r\n\x00"\\]').hasMatch(hfToken)) {
    throw ArgumentError(
      'HF_TOKEN contains unsupported control or quote characters.',
    );
  }

  final args = <String>[
    '--silent',
    '--show-error',
    '--fail',
    '--location',
    '--retry',
    '8',
    '--retry-all-errors',
    '--retry-delay',
    '10',
    '--retry-max-time',
    '600',
    '--connect-timeout',
    '30',
    if (hasToken) ...<String>['--config', '-'],
    '--output',
    destination.path,
    url.toString(),
  ];

  final process = await Process.start('curl', args);
  final stdoutDone = process.stdout.drain<void>();
  final stderrDone = process.stderr.drain<void>();

  Future<void> deliverStdin() async {
    if (hasToken) {
      process.stdin.write('header = "Authorization: Bearer $hfToken"\n');
    }
    await process.stdin.close();
  }

  await Future.wait<void>(<Future<void>>[
    stdoutDone,
    stderrDone,
    deliverStdin().catchError((Object _) {}),
  ]);

  final exitCode = await process.exitCode;
  if (exitCode != 0) {
    throw StateError(
      'curl failed while downloading pinned fixture (exit $exitCode).',
    );
  }
}

/// Provisions and verifies [spec] inside [cacheDir], reusing valid cached bytes.
Future<ProvisionResult> provisionToolModel({
  required PinnedModelSpec spec,
  required Directory cacheDir,
  String? hfToken,
  Future<String> Function(File file)? sha256OfFile,
  Future<void> Function(Uri url, File destination, {String? hfToken})?
  downloadFile,
}) async {
  final sha256 = sha256OfFile ?? computeFileSha256;
  final download = downloadFile ?? downloadWithCurl;

  await cacheDir.create(recursive: true);
  final targetFile = File(
    '${cacheDir.path}${Platform.pathSeparator}${spec.cacheFileName}',
  );
  final partFile = File('${targetFile.path}.part');

  if (await targetFile.exists()) {
    final cachedSize = await targetFile.length();
    if (cachedSize == spec.expectedSizeBytes) {
      final cachedDigest = (await sha256(targetFile)).toLowerCase();
      if (cachedDigest == spec.expectedSha256) {
        return ProvisionResult(
          path: targetFile.absolute.path,
          cacheHit: true,
          sizeBytes: cachedSize,
          sha256: cachedDigest,
        );
      }
    }
    await targetFile.delete();
  }

  if (await partFile.exists()) {
    await partFile.delete();
  }

  try {
    await download(Uri.parse(spec.downloadUrl), partFile, hfToken: hfToken);
    if (!await partFile.exists()) {
      throw StateError(
        'Downloaded ${spec.fileName} is missing from staging path.',
      );
    }
    final actualSize = await partFile.length();
    if (actualSize != spec.expectedSizeBytes) {
      throw StateError(
        'Downloaded ${spec.fileName} size $actualSize did not match '
        'expected ${spec.expectedSizeBytes}.',
      );
    }
    final actualDigest = (await sha256(partFile)).toLowerCase();
    if (actualDigest != spec.expectedSha256) {
      throw StateError(
        'Downloaded ${spec.fileName} SHA-256 $actualDigest did not match '
        'expected ${spec.expectedSha256}.',
      );
    }
    await partFile.rename(targetFile.path);
    return ProvisionResult(
      path: targetFile.absolute.path,
      cacheHit: false,
      sizeBytes: actualSize,
      sha256: actualDigest,
    );
  } finally {
    if (await partFile.exists()) {
      await partFile.delete();
    }
  }
}

/// Verifies `dart test --file-reporter json:` lines fail-closed for CI.
ContractVerificationResult verifyGenkitRealModelContracts({
  required Iterable<String> lines,
  required String packageRoot,
  List<String> requiredSuites = requiredQwen3ToolSuites,
  Map<String, List<String>> requiredNamedTests = requiredNamedRealModelTests,
}) {
  final suitesById = <int, String?>{};
  final testsById = <int, _RecordedTest>{};
  var started = false;
  var done = false;
  bool? doneSuccess;
  var lastTime = 0;

  ContractVerificationResult failure(String message) =>
      ContractVerificationResult(
        failures: <String>[message],
        verifiedTests: const <VerifiedContractTest>[],
      );

  var sawAnyLine = false;
  for (final rawLine in lines) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) continue;
    sawAnyLine = true;

    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException catch (error) {
      return failure('Malformed test reporter JSON: ${error.message}');
    }
    if (decoded is! Map<String, dynamic>) {
      return failure('Test reporter event must be a JSON object.');
    }

    final time = decoded['time'];
    final type = decoded['type'];
    if (time is! int || time < 0 || time < lastTime || type is! String) {
      return failure('Invalid test reporter event header.');
    }
    lastTime = time;

    if (done) {
      return failure('Unexpected test reporter event "$type" after done.');
    }
    if (!started && type != 'start') {
      return failure('Test reporter stream must begin with "start".');
    }

    switch (type) {
      case 'start':
        if (started) {
          return failure('Duplicate "start" event in test reporter stream.');
        }
        started = true;
      case 'suite':
        final suite = decoded['suite'];
        if (suite is! Map<String, dynamic>) {
          return failure('Malformed "suite" event in test reporter stream.');
        }
        final id = suite['id'];
        final path = suite['path'];
        if (id is! int || (path != null && path is! String)) {
          return failure('Malformed "suite" fields in test reporter stream.');
        }
        if (suitesById.containsKey(id)) {
          return failure('Duplicate suite id $id in test reporter stream.');
        }
        suitesById[id] = path is String
            ? _normalizeSuitePath(path, packageRoot)
            : null;
      case 'testStart':
        final test = decoded['test'];
        if (test is! Map<String, dynamic>) {
          return failure('Malformed "testStart" event.');
        }
        final id = test['id'];
        final suiteId = test['suiteID'];
        final name = test['name'];
        if (id is! int || suiteId is! int || name is! String) {
          return failure('Malformed "testStart" fields.');
        }
        if (testsById.containsKey(id)) {
          return failure('Duplicate test id $id in test reporter stream.');
        }
        if (!suitesById.containsKey(suiteId)) {
          return failure('Unknown suite id $suiteId for test "$name".');
        }
        final metadata = test['metadata'];
        final metadataSkip = metadata is Map<String, dynamic>
            ? metadata['skip'] == true
            : false;
        testsById[id] = _RecordedTest(
          id: id,
          suiteId: suiteId,
          suitePath: suitesById[suiteId],
          name: name,
          metadataSkip: metadataSkip,
          startTimeMs: time,
        );
      case 'error':
        final testId = decoded['testID'];
        if (testId is! int) {
          return failure('Malformed "error" event.');
        }
        final recorded = testsById[testId];
        if (recorded == null) {
          return failure('Error event for unknown test id $testId.');
        }
        recorded.result = decoded['isFailure'] == true ? 'failure' : 'error';
        recorded.hidden = false;
      case 'testDone':
        final testId = decoded['testID'];
        final result = decoded['result'];
        final skipped = decoded['skipped'];
        final hidden = decoded['hidden'];
        if (testId is! int ||
            result is! String ||
            skipped is! bool ||
            hidden is! bool) {
          return failure('Malformed "testDone" event.');
        }
        final recorded = testsById[testId];
        if (recorded == null || recorded.completed) {
          return failure('Invalid or duplicate "testDone" for test $testId.');
        }
        recorded.completed = true;
        recorded.durationMs = time - recorded.startTimeMs;
        // A retry can succeed after an error for the same test ID.
        recorded.result = result;
        recorded.skipped = skipped;
        recorded.hidden = recorded.result != 'success' ? false : hidden;
      case 'done':
        done = true;
        doneSuccess = decoded['success'] as bool?;
    }
  }

  if (!sawAnyLine || !started) {
    return failure('Test reporter stream is empty or missing "start".');
  }
  if (!done || doneSuccess == null) {
    return failure('Test reporter stream is missing "done".');
  }

  final incompleteTests = testsById.values.where((t) => !t.completed).toList();
  if (incompleteTests.isNotEmpty) {
    return failure(
      'Incomplete test(s) without testDone: '
      '${incompleteTests.map((t) => t.name).join(', ')}.',
    );
  }

  final failures = <String>[];
  if (doneSuccess != true) {
    failures.add('Test run reported done.success=$doneSuccess.');
  }

  final testsBySuite = <String, List<_RecordedTest>>{};
  for (final recorded in testsById.values) {
    final suitePath = recorded.suitePath;
    if (suitePath != null) {
      testsBySuite
          .putIfAbsent(suitePath, () => <_RecordedTest>[])
          .add(recorded);
    }
  }

  final knownSuites = suitesById.values.whereType<String>().toSet();
  final verifiedTests = <VerifiedContractTest>[];

  for (final suitePath in requiredSuites) {
    if (!knownSuites.contains(suitePath)) {
      failures.add('Missing required Qwen3 contract suite: $suitePath.');
      continue;
    }
    final suiteTests = testsBySuite[suitePath] ?? const <_RecordedTest>[];
    final visibleTests = suiteTests.where((t) => !t.hidden).toList();
    var executedCount = 0;
    for (final test in visibleTests) {
      if (test.result != 'success') {
        failures.add(
          'Required contract test failed (${test.result}): '
          '$suitePath: ${test.name}.',
        );
      } else if (test.skipped || test.metadataSkip) {
        failures.add(
          'Required contract test skipped: $suitePath: ${test.name}.',
        );
      } else if (!test.name.startsWith('loading ')) {
        executedCount++;
        verifiedTests.add(
          VerifiedContractTest(
            suite: suitePath,
            name: test.name,
            durationMs: test.durationMs ?? 0,
          ),
        );
      }
    }
    if (executedCount == 0) {
      failures.add(
        'No non-skipped Qwen3 contract test executed in suite: $suitePath.',
      );
    }
  }

  for (final entry in requiredNamedTests.entries) {
    final suitePath = entry.key;
    if (!knownSuites.contains(suitePath)) {
      failures.add('Missing required real-model suite: $suitePath.');
      continue;
    }
    final visibleTests = (testsBySuite[suitePath] ?? const <_RecordedTest>[])
        .where((t) => !t.hidden)
        .toList();
    for (final requiredName in entry.value) {
      final matching = visibleTests
          .where((t) => t.name == requiredName)
          .toList();
      if (matching.isEmpty) {
        failures.add(
          'Missing required test "$requiredName" in suite $suitePath.',
        );
        continue;
      }
      if (matching.length > 1) {
        failures.add(
          'Expected unique test "$requiredName" in suite $suitePath, '
          'found ${matching.length}.',
        );
        continue;
      }
      final test = matching.single;
      if (test.result != 'success') {
        failures.add(
          'Required test failed (${test.result}): $suitePath: ${test.name}.',
        );
      } else if (test.skipped || test.metadataSkip) {
        failures.add('Required test skipped: $suitePath: ${test.name}.');
      } else {
        verifiedTests.add(
          VerifiedContractTest(
            suite: suitePath,
            name: test.name,
            durationMs: test.durationMs ?? 0,
          ),
        );
      }
    }
  }

  return ContractVerificationResult(
    failures: failures,
    verifiedTests: verifiedTests,
  );
}

class _RecordedTest {
  _RecordedTest({
    required this.id,
    required this.suiteId,
    required this.suitePath,
    required this.name,
    required this.metadataSkip,
    required this.startTimeMs,
  });

  final int id;
  final int suiteId;
  final String? suitePath;
  final String name;
  final bool metadataSkip;
  final int startTimeMs;

  bool completed = false;
  int? durationMs;
  String? result;
  bool skipped = false;
  bool hidden = false;
}

String? _normalizeSuitePath(String rawPath, String packageRoot) {
  String cleanPosix(String value) {
    var normalized = value.replaceAll('\\', '/').trim();
    while (normalized.endsWith('/') && normalized.length > 1) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  var candidate = cleanPosix(rawPath);
  final root = cleanPosix(packageRoot);
  if (root.isNotEmpty && root != '.' && candidate.startsWith('$root/')) {
    candidate = candidate.substring(root.length + 1);
  } else if (candidate.startsWith('/') ||
      RegExp(r'^[A-Za-z]:/').hasMatch(candidate)) {
    var resolvedRoot = cleanPosix(Directory(packageRoot).absolute.uri.path);
    if (RegExp(r'^/[A-Za-z]:/').hasMatch(resolvedRoot)) {
      resolvedRoot = resolvedRoot.substring(1);
    }
    if (resolvedRoot.isNotEmpty && candidate.startsWith('$resolvedRoot/')) {
      candidate = candidate.substring(resolvedRoot.length + 1);
    }
  }
  while (candidate.startsWith('./')) {
    candidate = candidate.substring(2);
  }
  if (candidate.isEmpty ||
      candidate.startsWith('/') ||
      RegExp(r'^[A-Za-z]:/').hasMatch(candidate)) {
    return null;
  }
  final segments = candidate.split('/');
  if (segments.any((s) => s.isEmpty || s == '.' || s == '..')) {
    return null;
  }
  return candidate;
}

String _stripDartComments(String source) {
  final out = StringBuffer();
  var i = 0;
  while (i < source.length) {
    if (i + 1 < source.length && source[i] == '/' && source[i + 1] == '/') {
      while (i < source.length && source[i] != '\n') {
        i++;
      }
      continue;
    }
    if (i + 1 < source.length && source[i] == '/' && source[i + 1] == '*') {
      var depth = 1;
      i += 2;
      while (i < source.length && depth > 0) {
        if (i + 1 < source.length && source[i] == '/' && source[i + 1] == '*') {
          depth++;
          i += 2;
        } else if (i + 1 < source.length &&
            source[i] == '*' &&
            source[i + 1] == '/') {
          depth--;
          i += 2;
        } else {
          if (source[i] == '\n') out.write('\n');
          i++;
        }
      }
      out.write(' ');
      continue;
    }

    final stringEnd = _scanDartStringEnd(source, i);
    if (stringEnd != null) {
      out.write(source.substring(i, stringEnd));
      i = stringEnd;
      continue;
    }

    out.write(source[i]);
    i++;
  }
  return out.toString();
}

int? _scanDartStringEnd(String source, int start) {
  if (start >= source.length) return null;
  var cursor = start;
  var isRaw = false;
  if (source[cursor] == 'r' &&
      cursor + 1 < source.length &&
      (source[cursor + 1] == '\'' || source[cursor + 1] == '"')) {
    isRaw = true;
    cursor++;
  }
  final quote = source[cursor];
  if (quote != '\'' && quote != '"') return null;

  final isTriple =
      cursor + 2 < source.length &&
      source[cursor + 1] == quote &&
      source[cursor + 2] == quote;
  final delimiter = isTriple ? '$quote$quote$quote' : quote;
  cursor += delimiter.length;

  while (cursor < source.length) {
    if (!isRaw && source[cursor] == '\\') {
      cursor += 2;
      continue;
    }
    if (!isRaw &&
        source[cursor] == r'$' &&
        cursor + 1 < source.length &&
        source[cursor + 1] == '{') {
      cursor = _skipInterpolation(source, cursor + 2);
      continue;
    }
    if (source.startsWith(delimiter, cursor)) {
      return cursor + delimiter.length;
    }
    cursor++;
  }
  throw FormatException('Unterminated string literal at offset $start.');
}

int _skipInterpolation(String source, int start) {
  var depth = 1;
  var cursor = start;
  while (cursor < source.length) {
    final nestedStringEnd = _scanDartStringEnd(source, cursor);
    if (nestedStringEnd != null) {
      cursor = nestedStringEnd;
      continue;
    }
    if (source[cursor] == '{') {
      depth++;
    } else if (source[cursor] == '}') {
      depth--;
      if (depth == 0) return cursor + 1;
    }
    cursor++;
  }
  throw FormatException('Unterminated string interpolation at offset $start.');
}

int _findMatchingParen(String source, int openIndex) {
  var depth = 0;
  var i = openIndex;
  while (i < source.length) {
    final stringEnd = _scanDartStringEnd(source, i);
    if (stringEnd != null) {
      i = stringEnd;
      continue;
    }
    final ch = source[i];
    if (ch == '(') {
      depth++;
    } else if (ch == ')') {
      depth--;
      if (depth == 0) return i;
    }
    i++;
  }
  throw const FormatException(
    'Unbalanced parentheses in integrationToolModel declaration.',
  );
}

Map<String, String> _parseNamedArguments(String body) {
  final args = <String, String>{};
  var start = 0;
  var parenDepth = 0;
  var bracketDepth = 0;
  var braceDepth = 0;
  var i = 0;

  void addSegment(int end) {
    final segment = body.substring(start, end).trim();
    if (segment.isEmpty) return;
    final colon = segment.indexOf(':');
    if (colon <= 0) {
      throw FormatException('Invalid named argument "$segment".');
    }
    final name = segment.substring(0, colon).trim();
    final value = segment.substring(colon + 1).trim();
    if (args.containsKey(name)) {
      throw FormatException('Duplicate named argument "$name".');
    }
    args[name] = value;
  }

  while (i < body.length) {
    final stringEnd = _scanDartStringEnd(body, i);
    if (stringEnd != null) {
      i = stringEnd;
      continue;
    }
    switch (body[i]) {
      case '(':
        parenDepth++;
      case ')':
        parenDepth--;
      case '[':
        bracketDepth++;
      case ']':
        bracketDepth--;
      case '{':
        braceDepth++;
      case '}':
        braceDepth--;
      case ',':
        if (parenDepth == 0 && bracketDepth == 0 && braceDepth == 0) {
          addSegment(i);
          start = i + 1;
        }
    }
    i++;
  }
  addSegment(body.length);
  return args;
}

String _parseDartStringLiteralSequence(String expression, String fieldName) {
  final buffer = StringBuffer();
  var i = 0;
  var count = 0;
  while (i < expression.length) {
    if (expression[i].trim().isEmpty) {
      i++;
      continue;
    }
    final end = _scanDartStringEnd(expression, i);
    if (end == null) {
      throw FormatException(
        'Field "$fieldName" must be string literal(s), got "$expression".',
      );
    }
    final token = expression.substring(i, end);
    final isRaw = token.startsWith('r');
    final bodyStart = isRaw ? 1 : 0;
    final quote = token[bodyStart];
    final delimLen = token.startsWith('$quote$quote$quote', bodyStart) ? 3 : 1;
    final inner = token.substring(
      bodyStart + delimLen,
      token.length - delimLen,
    );
    buffer.write(isRaw ? inner : _unescapeDartString(inner, fieldName));
    count++;
    i = end;
  }
  if (count == 0) {
    throw FormatException('Field "$fieldName" cannot be empty.');
  }
  return buffer.toString();
}

String _unescapeDartString(String raw, String fieldName) {
  final out = StringBuffer();
  var i = 0;
  while (i < raw.length) {
    if (raw[i] != '\\') {
      out.write(raw[i]);
      i++;
      continue;
    }
    if (i + 1 >= raw.length) {
      throw FormatException('Trailing escape in "$fieldName".');
    }
    final next = raw[i + 1];
    switch (next) {
      case '\\':
      case '\'':
      case '"':
      case r'$':
        out.write(next);
      case 'n':
        out.write('\n');
      case 'r':
        out.write('\r');
      case 't':
        out.write('\t');
      default:
        throw FormatException(
          'Unsupported escape "\\$next" in field "$fieldName".',
        );
    }
    i += 2;
  }
  return out.toString();
}

String _usage() => '''Usage:
  dart tool/ci/genkit_real_model_ci.dart provision-tool-model \\
    --spec-file <path> --cache-dir <dir> [--github-output <path>]

  dart tool/ci/genkit_real_model_ci.dart verify-contracts \\
    --reporter-file <path> --package-root <dir>
''';

Map<String, String> _parseCliFlags(
  List<String> args,
  Set<String> allowedFlags,
) {
  final parsed = <String, String>{};
  for (var i = 0; i < args.length; i++) {
    final flag = args[i];
    if (!allowedFlags.contains(flag)) {
      throw FormatException('Unknown option: $flag');
    }
    if (i + 1 >= args.length) {
      throw FormatException('Missing value for option: $flag');
    }
    final value = args[++i];
    if (parsed.containsKey(flag)) {
      throw FormatException('Duplicate option: $flag');
    }
    parsed[flag] = value;
  }
  return parsed;
}

/// CLI entry point for provisioning the Qwen3 fixture and checking skip guards.
Future<void> main(List<String> args) async {
  if (args.isEmpty || args.first == '--help' || args.first == '-h') {
    stdout.write(_usage());
    exitCode = args.isEmpty ? 64 : 0;
    return;
  }

  final command = args.first;
  final rest = args.sublist(1);
  try {
    switch (command) {
      case 'provision-tool-model':
        final flags = _parseCliFlags(rest, <String>{
          '--spec-file',
          '--cache-dir',
          '--github-output',
        });
        final specPath = flags['--spec-file'];
        final cacheDirPath = flags['--cache-dir'];
        if (specPath == null ||
            specPath.isEmpty ||
            cacheDirPath == null ||
            cacheDirPath.isEmpty) {
          throw const FormatException(
            '--spec-file and --cache-dir are required.',
          );
        }
        final specSource = await File(specPath).readAsString();
        final spec = parseIntegrationToolModelSpec(specSource);
        final result = await provisionToolModel(
          spec: spec,
          cacheDir: Directory(cacheDirPath),
          hfToken: Platform.environment['HF_TOKEN'],
        );
        final githubOutput = flags['--github-output'];
        if (githubOutput != null && githubOutput.isNotEmpty) {
          if (result.path.contains('\n') || result.path.contains('\r')) {
            throw StateError('Provisioned path contains newline characters.');
          }
          await File(
            githubOutput,
          ).writeAsString('model-path=${result.path}\n', mode: FileMode.append);
        }
        stdout.writeln(
          'Verified ${spec.fileName} (${result.cacheHit ? 'cache hit' : 'downloaded'}, '
          '${result.sizeBytes} bytes, sha256 ${result.sha256}).',
        );
      case 'verify-contracts':
        final flags = _parseCliFlags(rest, <String>{
          '--reporter-file',
          '--package-root',
        });
        final reporterPath = flags['--reporter-file'];
        final packageRoot = flags['--package-root'];
        if (reporterPath == null ||
            reporterPath.isEmpty ||
            packageRoot == null ||
            packageRoot.isEmpty) {
          throw const FormatException(
            '--reporter-file and --package-root are required.',
          );
        }
        final reporterFile = File(reporterPath);
        if (!await reporterFile.exists()) {
          stderr.writeln('Reporter file does not exist: $reporterPath');
          exitCode = 1;
          return;
        }
        final lines = await reporterFile.readAsLines();
        final verification = verifyGenkitRealModelContracts(
          lines: lines,
          packageRoot: packageRoot,
        );
        for (final test in verification.verifiedTests) {
          stdout.writeln(
            'PASS (executed, skipped=false): ${test.suite}: ${test.name} '
            '(${test.durationMs}ms)',
          );
        }
        if (!verification.ok) {
          for (final issue in verification.failures) {
            stderr.writeln('FAIL: $issue');
          }
          exitCode = 1;
          return;
        }
        stdout.writeln(
          'Verified ${verification.verifiedTests.length} required Genkit '
          'real-model contract test(s) executed without skipping.',
        );
      default:
        stderr.write('Unknown subcommand: $command\n${_usage()}');
        exitCode = 64;
    }
  } on FormatException catch (error) {
    stderr.writeln('${error.message}\n${_usage()}');
    exitCode = 64;
  } on Object catch (error) {
    stderr.writeln('$error');
    exitCode = 1;
  }
}
