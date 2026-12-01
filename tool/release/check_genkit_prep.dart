import 'dart:convert';
import 'dart:io';

final _branch = RegExp(r'^release/genkit_llamadart-v(\d+\.\d+\.\d+)$');
// The release workflow keeps CR in the version field, while Dart's `$` can
// match immediately before it.
final _version = RegExp(r'^version:[ \t]+(\S+)[ \t]*$(?!\r)', multiLine: true);
final _heading = RegExp(r'^## (\S+) - (\d{4})-(\d{2})-(\d{2})$');

/// Returns why a Genkit release-prep branch is inconsistent, or no entries.
List<String> genkitPrepProblems({
  required String branch,
  required String pubspec,
  required String changelog,
}) {
  final branchVersion = _branch.firstMatch(branch)?.group(1);
  if (branchVersion == null) {
    return ['Branch $branch is not release/genkit_llamadart-vX.Y.Z.'];
  }

  final pubspecVersion = _version.firstMatch(pubspec)?.group(1);
  final problems = <String>[];
  if (pubspecVersion != branchVersion) {
    problems.add(
      'pubspec version ${pubspecVersion ?? '<missing>'} does not match '
      'branch version $branchVersion.',
    );
  }

  if (changelog.startsWith('\uFEFF')) {
    problems.add('CHANGELOG.md must not start with a UTF-8 byte-order mark.');
    return problems;
  }

  final firstHeading = changelog
      .split('\n')
      .firstWhere((line) => line.startsWith('## '), orElse: () => '');
  final match = _heading.firstMatch(firstHeading);
  if (match == null) {
    problems.add(
      'CHANGELOG.md must start with "## $branchVersion - YYYY-MM-DD", '
      'found "${firstHeading.isEmpty ? '<none>' : firstHeading}".',
    );
    return problems;
  }
  if (match.group(1) != branchVersion) {
    problems.add(
      'Top changelog version ${match.group(1)} does not match branch '
      'version $branchVersion.',
    );
  }
  final year = int.parse(match.group(2)!);
  final month = int.parse(match.group(3)!);
  final day = int.parse(match.group(4)!);
  final date = DateTime.utc(year, month, day);
  if (date.year != year || date.month != month || date.day != day) {
    problems.add('Top changelog date ${firstHeading.substring(3)} is invalid.');
  }
  return problems;
}

String _readChangelog() {
  final bytes = File(
    'packages/genkit_llamadart/CHANGELOG.md',
  ).readAsBytesSync();
  final text = utf8.decode(bytes);
  // The UTF-8 decoder drops an initial BOM that the release workflow sees.
  if (bytes.length >= 3 &&
      bytes[0] == 0xEF &&
      bytes[1] == 0xBB &&
      bytes[2] == 0xBF) {
    return '\uFEFF$text';
  }
  return text;
}

void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('usage: check_genkit_prep.dart <head-branch>');
    exit(64);
  }
  final problems = genkitPrepProblems(
    branch: args.single,
    pubspec: File('packages/genkit_llamadart/pubspec.yaml').readAsStringSync(),
    changelog: _readChangelog(),
  );
  if (problems.isEmpty) return;
  problems.forEach(stderr.writeln);
  exit(1);
}
