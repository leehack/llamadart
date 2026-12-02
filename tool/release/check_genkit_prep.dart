import 'dart:convert';
import 'dart:io';

final _branch = RegExp(r'^release/genkit_llamadart-v(\d+\.\d+\.\d+)$');
final _stableVersion = RegExp(r'^\d+\.\d+\.\d+$');
// Reject trailing CR so the check matches POSIX shell parsing line-for-line.
final _versionLine = RegExp(r'^version:[ \t]+(\S+)[ \t]*$(?!\r)');
final _heading = RegExp(r'^## (\S+) - (\d{4})-(\d{2})-(\d{2})$');

/// Validates Genkit release-prep metadata and returns the resolved version
/// when valid, alongside any diagnostic problems.
({String? version, List<String> problems}) validateGenkitPrep({
  String? branch,
  required String pubspec,
  required String changelog,
}) {
  final problems = <String>[];
  String? expectedVersion;

  if (branch != null) {
    final branchVersion = _branch.firstMatch(branch)?.group(1);
    if (branchVersion == null) {
      return (
        version: null,
        problems: ['Branch $branch is not release/genkit_llamadart-vX.Y.Z.'],
      );
    }
    expectedVersion = branchVersion;
  }

  if (pubspec.startsWith('\uFEFF')) {
    problems.add('pubspec.yaml must not start with a UTF-8 byte-order mark.');
  }

  final versionLines = pubspec
      .split('\n')
      .where((line) => line.startsWith('version:'))
      .toList(growable: false);
  String? pubspecVersion;
  if (versionLines.length > 1) {
    problems.add('pubspec.yaml must contain a single top-level version line.');
  } else if (versionLines.length == 1) {
    pubspecVersion = _versionLine.firstMatch(versionLines.single)?.group(1);
  }

  if (branch != null) {
    if (pubspecVersion != expectedVersion) {
      problems.add(
        'pubspec version ${pubspecVersion ?? '<missing>'} does not match '
        'branch version $expectedVersion.',
      );
    }
  } else {
    if (pubspecVersion == null || !_stableVersion.hasMatch(pubspecVersion)) {
      problems.add(
        'pubspec version ${pubspecVersion ?? '<missing>'} is not a stable '
        'X.Y.Z version.',
      );
      return (version: null, problems: problems);
    }
    expectedVersion = pubspecVersion;
  }

  if (changelog.startsWith('\uFEFF')) {
    problems.add('CHANGELOG.md must not start with a UTF-8 byte-order mark.');
    return (version: null, problems: problems);
  }

  final firstHeading = changelog
      .split('\n')
      .firstWhere((line) => line.startsWith('## '), orElse: () => '');
  final match = _heading.firstMatch(firstHeading);
  if (match == null) {
    problems.add(
      'CHANGELOG.md must start with "## $expectedVersion - YYYY-MM-DD", '
      'found "${firstHeading.isEmpty ? '<none>' : firstHeading}".',
    );
    return (version: null, problems: problems);
  }
  if (match.group(1) != expectedVersion) {
    problems.add(
      'Top changelog version ${match.group(1)} does not match '
      '${branch == null ? 'pubspec' : 'branch'} version $expectedVersion.',
    );
  }
  final year = int.parse(match.group(2)!);
  final month = int.parse(match.group(3)!);
  final day = int.parse(match.group(4)!);
  final date = DateTime.utc(year, month, day);
  if (date.year != year || date.month != month || date.day != day) {
    problems.add('Top changelog date ${firstHeading.substring(3)} is invalid.');
  }
  return (
    version: problems.isEmpty ? expectedVersion : null,
    problems: problems,
  );
}

/// Returns why a Genkit release-prep branch or package is inconsistent, or no entries.
List<String> genkitPrepProblems({
  String? branch,
  required String pubspec,
  required String changelog,
}) => validateGenkitPrep(
  branch: branch,
  pubspec: pubspec,
  changelog: changelog,
).problems;

String? _readFilePreservingBom(String path, List<String> problems) {
  final file = File(path);
  if (!file.existsSync()) {
    problems.add('Missing required file: $path.');
    return null;
  }
  try {
    final bytes = file.readAsBytesSync();
    final text = utf8.decode(bytes);
    // The UTF-8 decoder drops an initial BOM that shell readers see.
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      return '\uFEFF$text';
    }
    return text;
  } on FileSystemException catch (error) {
    problems.add('Failed to read $path: ${error.message}.');
    return null;
  } on FormatException catch (error) {
    problems.add('Failed to decode $path as UTF-8: ${error.message}.');
    return null;
  }
}

void _usage() {
  stderr.writeln(
    'usage: check_genkit_prep.dart [--print-version] (<head-branch> | --label-only)',
  );
}

void main(List<String> args) {
  var printVersion = false;
  var labelOnly = false;
  String? branch;

  for (final arg in args) {
    if (arg == '--print-version') {
      if (printVersion) {
        _usage();
        exit(64);
      }
      printVersion = true;
    } else if (arg == '--label-only') {
      if (labelOnly) {
        _usage();
        exit(64);
      }
      labelOnly = true;
    } else if (arg.startsWith('-')) {
      _usage();
      exit(64);
    } else if (branch == null) {
      branch = arg;
    } else {
      _usage();
      exit(64);
    }
  }

  if (labelOnly == (branch != null)) {
    _usage();
    exit(64);
  }

  final fileProblems = <String>[];
  final pubspec = _readFilePreservingBom(
    'packages/genkit_llamadart/pubspec.yaml',
    fileProblems,
  );
  final changelog = _readFilePreservingBom(
    'packages/genkit_llamadart/CHANGELOG.md',
    fileProblems,
  );
  if (fileProblems.isNotEmpty || pubspec == null || changelog == null) {
    fileProblems.forEach(stderr.writeln);
    exit(1);
  }

  final result = validateGenkitPrep(
    branch: labelOnly ? null : branch,
    pubspec: pubspec,
    changelog: changelog,
  );
  if (result.problems.isNotEmpty) {
    result.problems.forEach(stderr.writeln);
    exit(1);
  }
  if (printVersion) {
    stdout.writeln(result.version);
  }
}
