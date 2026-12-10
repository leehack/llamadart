import 'dart:convert';
import 'dart:io';

const _repository = 'leehack/llamadart';
const _cloneUrl = 'https://github.com/$_repository';
const _pubspec = 'packages/genkit_llamadart/pubspec.yaml';
const _packageUrl = '$_cloneUrl/tree/main/packages/genkit_llamadart';
const _panaArguments = [
  'pub',
  'global',
  'run',
  'pana',
  '.',
  '--exit-code-threshold',
  '0',
];

final _sha = RegExp(r'^[0-9a-f]{40}$');
const _zeroSha = '0000000000000000000000000000000000000000';

Object? _field(Object? object, String field) {
  if (object is Map<String, dynamic> && object.containsKey(field)) {
    return object[field];
  }
  throw FormatException('Missing GitHub event field: $field');
}

Object? _repositoryName(Object? object, String key) =>
    _field(_field(object, key), 'full_name');

Future<List<int>> _git(String root, List<String> arguments) async {
  final result = await Process.run(
    'git',
    ['-C', root, ...arguments],
    stdoutEncoding: null,
    stderrEncoding: null,
  );
  final diagnostics = result.stderr as List<int>;
  if (diagnostics.isNotEmpty) stderr.add(diagnostics);
  if (result.exitCode != 0) {
    throw FormatException(
      'git ${arguments.first} failed (exit ${result.exitCode})',
    );
  }
  return result.stdout as List<int>;
}

Future<String> _gitText(String root, List<String> arguments) async =>
    utf8.decode(await _git(root, arguments)).trim();

Future<bool> _isAncestor(
  String root,
  String ancestor,
  String descendant,
) async {
  final result = await Process.run(
    'git',
    ['-C', root, 'merge-base', '--is-ancestor', ancestor, descendant],
    stdoutEncoding: null,
    stderrEncoding: null,
  );
  final output = result.stdout as List<int>;
  if (output.isNotEmpty) stdout.add(output);
  return result.exitCode == 0;
}

Future<String?> _candidateCommit(
  String root,
  Map<String, String> environment,
) async {
  if (environment['GITHUB_EVENT_NAME'] != 'pull_request') return null;
  final path = environment['GITHUB_EVENT_PATH'];
  if (path == null) throw const FormatException('Missing GITHUB_EVENT_PATH');
  final payload = await File(path).readAsBytes();
  if (payload.length >= 3 &&
      payload[0] == 0xef &&
      payload[1] == 0xbb &&
      payload[2] == 0xbf) {
    throw const FormatException('GitHub event must not start with a UTF-8 BOM');
  }
  final event = jsonDecode(utf8.decode(payload));
  if (environment['GITHUB_REPOSITORY'] != _repository ||
      _repositoryName(event, 'repository') != _repository) {
    throw const FormatException('Candidate scoring requires this repository');
  }
  final pr = _field(event, 'pull_request');
  final base = _field(pr, 'base');
  if (_repositoryName(base, 'repo') != _repository) {
    throw const FormatException('Candidate scoring requires this repository');
  }
  final head = _field(pr, 'head');
  if (_repositoryName(head, 'repo') != _repository) return null;

  final merge = environment['GITHUB_SHA'] ?? '';
  final baseSha = _field(base, 'sha');
  final headSha = _field(head, 'sha');
  bool validSha(Object? value) =>
      value is String && _sha.hasMatch(value) && value != _zeroSha;
  if (!validSha(merge) || !validSha(baseSha) || !validSha(headSha)) {
    throw const FormatException(
      'Candidate scoring requires exact GitHub revisions',
    );
  }
  if (await _gitText(root, ['rev-parse', 'HEAD']) != merge) {
    throw const FormatException('Checkout differs from GitHub tested merge');
  }
  if (await _gitText(root, ['rev-parse', '--is-shallow-repository']) !=
      'false') {
    throw const FormatException(
      'Candidate source needs complete checkout; use fetch-depth: 0',
    );
  }
  final parents = (await _gitText(root, [
    'show',
    '-s',
    '--format=%P',
    merge,
  ])).split(RegExp(r'\s+'));
  // GitHub's recorded base can lag behind the merge's first parent.
  final ref = switch (_field(base, 'ref')) {
    null => 'None',
    true => 'True',
    false => 'False',
    final value => value.toString(),
  };
  final tip = 'refs/remotes/origin/$ref';
  if (parents.length != 2 ||
      parents[1] != headSha ||
      !await _isAncestor(root, baseSha as String, parents[0]) ||
      !await _isAncestor(root, parents[0], tip)) {
    throw const FormatException(
      'Tested merge does not match GitHub PR base and head',
    );
  }
  return merge;
}

String _child(String directory, String name) =>
    directory.endsWith(Platform.pathSeparator)
    ? '$directory$name'
    : '$directory${Platform.pathSeparator}$name';

String _canonicalPath(String path, Set<String> links) {
  final parent = File(path).parent.path;
  if (path == parent) return path;
  final directory = _canonicalPath(parent, links);
  final name = path
      .split(Platform.pathSeparator)
      .lastWhere((part) => part.isNotEmpty);
  if (name == '.') return directory;
  if (name == '..') return File(directory).parent.path;
  final candidate = _child(directory, name);
  if (FileSystemEntity.typeSync(candidate, followLinks: false) !=
      FileSystemEntityType.link) {
    return candidate;
  }
  if (!links.add(candidate)) {
    throw const FormatException('Path has a symlink loop');
  }
  try {
    final target = File(Link(candidate).targetSync());
    return _canonicalPath(
      target.isAbsolute ? target.path : _child(directory, target.path),
      links,
    );
  } finally {
    links.remove(candidate);
  }
}

String _resolve(String path) => _canonicalPath(
  File(Platform.isWindows ? path.replaceAll('/', r'\') : path).absolute.path,
  {},
);

String _mirrorUri(String path) {
  // Python's pathlib URI quotes every non-unreserved path byte except '/'.
  const scheme = 'file:';
  final uri = File(path).absolute.uri.toString().substring(scheme.length);
  final hasDrive = Platform.isWindows && RegExp(r'^///[A-Za-z]:').hasMatch(uri);
  final escaped = uri.replaceAllMapped(RegExp(r"[!$&'()*+,;=:@]"), (match) {
    if (hasDrive && match.start == '///C'.length) {
      return ':';
    }
    return '%${match[0]!.codeUnitAt(0).toRadixString(16).toUpperCase()}';
  });
  return '$scheme$escaped';
}

Future<Directory> _createMirrorDirectory() async {
  // A missing or unwritable TMPDIR should fall back as tempfile does.
  final environment = Platform.environment;
  final locations = [
    for (final key in ['TMPDIR', 'TEMP', 'TMP']) ?environment[key],
    if (Platform.isWindows)
      Directory.systemTemp.path
    else ...[
      '/tmp',
      '/var/tmp',
      '/usr/tmp',
    ],
    Directory.current.path,
  ];
  for (final location in locations) {
    if (location.isEmpty) continue;
    try {
      final path = Directory(location).absolute.uri.normalizePath();
      return await Directory.fromUri(path).createTemp('genkit-pana-source-');
    } on FileSystemException {
      continue;
    }
  }
  throw const FileSystemException('No writable directory for Git mirror');
}

final _decimalDigit = RegExp(r'^\p{Decimal_Number}$', unicode: true);
final _decimalCount = RegExp(r'^[+-]?[0-9](?:_?[0-9])*$');
final _countWhitespace = RegExp(
  r'^\p{White_Space}+|\p{White_Space}+$',
  unicode: true,
);

BigInt _gitConfigCount(String value) {
  // int() accepts decimal digits from any script and single digit separators.
  final normalized = StringBuffer();
  var digits = 0;
  for (final rune in value.replaceAll(_countWhitespace, '').runes) {
    if (!_decimalDigit.hasMatch(String.fromCharCode(rune))) {
      normalized.writeCharCode(rune);
      continue;
    }
    var first = rune;
    while (_decimalDigit.hasMatch(String.fromCharCode(first - 1))) {
      first--;
    }
    normalized.writeCharCode(0x30 + (rune - first) % 10);
    digits++;
  }
  final decimal = normalized.toString();
  if (digits > 4300 || !_decimalCount.hasMatch(decimal)) {
    throw const FormatException('GIT_CONFIG_COUNT must be a decimal integer');
  }
  final count = BigInt.parse(decimal.replaceAll('_', ''));
  if (count.isNegative) {
    throw const FormatException('Invalid Git configuration count');
  }
  return count;
}

Future<int> _runPana(
  List<String> arguments, {
  required String workingDirectory,
  required Map<String, String> environment,
}) async {
  final child = await Process.start(
    'dart',
    arguments,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: false,
    mode: ProcessStartMode.inheritStdio,
  );
  return child.exitCode;
}

Future<void> _writeSource(String line) async {
  stdout.writeln(line);
  await stdout.flush();
}

/// Scores the unchanged staged package against the source tested by CI.
Future<int> scoreGenkitPackage(
  String package,
  String root, {
  Map<String, String>? environment,
  Future<void> Function(String) writeSource = _writeSource,
  Future<int> Function(
        List<String> arguments, {
        required String workingDirectory,
        required Map<String, String> environment,
      })
      runPana =
      _runPana,
}) async {
  package = _resolve(package.isEmpty ? '.' : package);
  root = _resolve(root);
  final childEnvironment = Map<String, String>.of(
    environment ?? Platform.environment,
  );

  Future<int> score(String source) async {
    await writeSource('Pana source: $source');
    return runPana(
      _panaArguments,
      workingDirectory: package,
      environment: childEnvironment,
    );
  }

  final revision = await _candidateCommit(root, childEnvironment);
  if (revision == null) return score('public repository default branch');
  final metadata = File(_child(package, 'pubspec.yaml'));
  final entry = (await _gitText(root, [
    'ls-tree',
    revision,
    '--',
    _pubspec,
  ])).split(RegExp(r'\s+'));
  if (entry.length != 4 || entry[0] != '100644' || entry[1] != 'blob') {
    throw const FormatException(
      'Candidate package manifest must be a regular Git blob',
    );
  }
  final content = await metadata.readAsBytes();
  if (FileSystemEntity.isLinkSync(metadata.path) ||
      !_sameBytes(content, await _git(root, ['show', '$revision:$_pubspec']))) {
    throw const FormatException(
      'Staged manifest differs from tested candidate',
    );
  }
  // Match a literal LF-delimited byte line, with optional CR, like Python's regex.
  final repositoryLine = 'repository: $_packageUrl';
  if (!latin1
      .decode(content)
      .split('\n')
      .any((line) => line == repositoryLine || line == '$repositoryLine\r')) {
    return score('public repository (archive does not name monorepo)');
  }

  final folder = await _createMirrorDirectory();
  try {
    final mirror = _child(folder.path, 'source.git');
    for (final arguments in [
      ['clone', '--bare', '--shared', '--quiet', '--', root, mirror],
      ['--git-dir', mirror, 'update-ref', 'refs/heads/main', revision],
      ['--git-dir', mirror, 'symbolic-ref', 'HEAD', 'refs/heads/main'],
    ]) {
      final child = await Process.start(
        'git',
        arguments,
        mode: ProcessStartMode.inheritStdio,
      );
      final code = await child.exitCode;
      if (code != 0) {
        throw FormatException('Git mirror setup failed (exit $code)');
      }
    }

    // Scope the rewrite to Pana and retain Git config already set by the job.
    final count = _gitConfigCount(childEnvironment['GIT_CONFIG_COUNT'] ?? '0');
    childEnvironment['GIT_CONFIG_COUNT'] = '${count + BigInt.one}';
    childEnvironment['GIT_CONFIG_KEY_$count'] =
        'url.${_mirrorUri(mirror)}.insteadOf';
    childEnvironment['GIT_CONFIG_VALUE_$count'] = _cloneUrl;
    return await score(
      'tested PR merge $revision (isolated Git mirror; public URL checks unchanged)',
    );
  } finally {
    await folder.delete(recursive: true);
  }
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

const _usage =
    'usage: dart tool/ci/check_genkit_package_score.dart [-h] package';
const _help =
    '''
$_usage

Score an unchanged Genkit archive against the source actually tested by CI.

Pana verifies remote default-branch metadata, which cannot describe a repository
migration before it merges. Same-repository PRs use an isolated Git mirror of
GitHub's exact tested merge commit. Main and publishers use the public source.

positional arguments:
  package

options:
  -h, --help  show this help message and exit
''';

final _negativeNumber = RegExp(
  r'^-(?:\p{Decimal_Number}+|\p{Decimal_Number}*\.\p{Decimal_Number}+)\n?$',
  unicode: true,
);

String? _packageArgument(List<String> arguments) {
  final positional = <String>[];
  var sawUnknownOption = false;
  var afterOptions = false;
  for (final argument in arguments) {
    if (afterOptions) {
      positional.add(argument);
      continue;
    }
    if (argument == '--') {
      afterOptions = true;
      continue;
    }
    final flag = argument.split('=').first;
    if (argument.startsWith('-h') ||
        (flag.startsWith('--') &&
            flag.length > 2 &&
            '--help'.startsWith(flag))) {
      if (argument.startsWith('-h-') ||
          (argument != flag && (flag == '-h' || flag.startsWith('--')))) {
        throw const FormatException('Help does not take an argument');
      }
      return null;
    }
    if (argument.startsWith('-') &&
        argument != '-' &&
        !_negativeNumber.hasMatch(argument) &&
        !argument.contains(' ')) {
      sawUnknownOption = true;
    } else {
      positional.add(argument);
    }
  }
  if (sawUnknownOption || positional.length != 1) {
    throw const FormatException('Expected exactly one package path');
  }
  return positional.single;
}

Future<void> main(List<String> arguments) async {
  final String? package;
  try {
    package = _packageArgument(arguments);
  } on FormatException catch (error) {
    stderr.writeln('$_usage\n${error.message}');
    exitCode = 2;
    return;
  }
  if (package == null) {
    stdout.write(_help);
    return;
  }
  try {
    final script = File(
      File.fromUri(Platform.script).resolveSymbolicLinksSync(),
    );
    exitCode = await scoreGenkitPackage(
      package,
      script.parent.parent.parent.path,
    );
  } on FormatException catch (error) {
    stderr.writeln(
      'Genkit package score verification failed: ${error.message}',
    );
    exitCode = 1;
  } on IOException catch (error) {
    stderr.writeln('Genkit package score verification failed: $error');
    exitCode = 1;
  }
}
