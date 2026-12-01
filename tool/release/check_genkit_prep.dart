import 'dart:io';

final _branch = RegExp(r'^release/genkit_llamadart-v(\d+\.\d+\.\d+)$');
final _version = RegExp(r'^version:[ \t]*(\S+)[ \t]*$', multiLine: true);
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

void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('usage: check_genkit_prep.dart <head-branch>');
    exit(64);
  }
  final problems = genkitPrepProblems(
    branch: args.single,
    pubspec: File('packages/genkit_llamadart/pubspec.yaml').readAsStringSync(),
    changelog: File(
      'packages/genkit_llamadart/CHANGELOG.md',
    ).readAsStringSync(),
  );
  if (problems.isEmpty) return;
  problems.forEach(stderr.writeln);
  exit(1);
}
