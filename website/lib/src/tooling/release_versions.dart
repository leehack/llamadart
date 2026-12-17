import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

final _releaseVersion = RegExp(
  r'^(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}$',
);
final _pubspecVersion = RegExp(r'^version:\s*(\S+)', multiLine: true);
const _oldestDocumented = '0.6.2';

/// Writes the released docs under [outputRoot] in the `versions.json`,
/// `versioned_docs/` and `versioned_sidebars/` layout, and returns the versions,
/// newest first.
///
/// Each `vMAJOR.MINOR.PATCH` tag contributes its `website/docs` and
/// `website/sidebars.json`, overlaid with `website/version_overrides/<version>/`.
/// With [includeCandidate], the working-tree docs are added for a root pubspec
/// version newer than every tag.
List<String> materializeVersions({
  required String repoRoot,
  required String outputRoot,
  String? require,
  bool includeCandidate = false,
}) {
  final root = p.absolute(repoRoot);
  final output = p.absolute(outputRoot);
  final tagged = {
    for (final tag in LineSplitter.split(_git(root, ['tag', '--list', 'v*'])))
      if (_releaseVersion.hasMatch(tag.substring(1))) tag.substring(1),
  };

  final overrides = p.join(root, 'website', 'version_overrides');
  if (Directory(overrides).existsSync()) {
    for (final entry in Directory(overrides).listSync()) {
      if (entry is! Directory) continue;
      final name = p.basename(entry.path);
      if (!tagged.contains(name)) {
        throw StateError(
          'website/version_overrides/$name has no tag v$name. Fetch all tags '
          '(`git fetch --tags`, or `fetch-depth: 0` in actions/checkout).',
        );
      }
      if (_compare(name, _oldestDocumented) < 0) {
        throw StateError(
          'website/version_overrides/$name is below the docs floor '
          '($_oldestDocumented).',
        );
      }
    }
  }

  final pubspec = _pubspecVersion.firstMatch(
    File(p.join(root, 'pubspec.yaml')).readAsStringSync(),
  )![1]!;
  final cap = pubspec.split('.').take(2).map(int.parse).toList();
  final versions = [
    for (final version in tagged)
      if (_compare(version, _oldestDocumented) >= 0 &&
          _compare(version, '${cap[0]}.${cap[1]}.0', parts: 2) <= 0)
        version,
  ];
  final candidate =
      includeCandidate &&
          _releaseVersion.hasMatch(pubspec) &&
          tagged.every((version) => _compare(pubspec, version) > 0)
      ? pubspec
      : null;
  if (candidate != null) versions.add(candidate);
  versions.sort((a, b) => _compare(b, a));

  if (require != null && !versions.contains(require)) {
    throw StateError('Docs version $require is not available from the tags.');
  }
  if (versions.isEmpty) {
    throw StateError('No release tags found. Fetch all tags.');
  }

  final docsRoot = p.join(output, 'versioned_docs');
  final sidebarsRoot = p.join(output, 'versioned_sidebars');
  _removeGenerated(docsRoot, RegExp(r'^version-\d+\.\d+\.\d+$'));
  _removeGenerated(
    sidebarsRoot,
    RegExp(r'^version-\d+\.\d+\.\d+-sidebars\.json$'),
  );

  final temp = Directory.systemTemp.createTempSync('materialize_versions');
  try {
    for (final version in versions) {
      final docs = p.join(docsRoot, 'version-$version');
      final sidebars = File(
        p.join(sidebarsRoot, 'version-$version-sidebars.json'),
      );
      Directory(docs).createSync(recursive: true);
      sidebars.parent.createSync(recursive: true);
      if (version == candidate) {
        _copyTree(p.join(root, 'website', 'docs'), docs);
        File(p.join(root, 'website', 'sidebars.json')).copySync(sidebars.path);
        continue;
      }

      final archive = p.join(temp.path, '$version.tar');
      _git(root, [
        // A checkout's line-ending settings must not rewrite the archive.
        '-c', 'core.autocrlf=false', '-c', 'core.eol=lf',
        'archive', '--format=tar', '--output=$archive',
        'v$version:website/docs',
      ]);
      _run('tar', ['-xf', archive, '-C', docs]);
      File(archive).deleteSync();

      final override = p.join(overrides, version);
      final overrideDocs = p.join(override, 'docs');
      if (Directory(overrideDocs).existsSync()) _copyTree(overrideDocs, docs);
      final overrideSidebars = File(p.join(override, 'sidebars.json'));
      if (overrideSidebars.existsSync()) {
        overrideSidebars.copySync(sidebars.path);
        continue;
      }
      final tagSidebars = Process.runSync(
        'git',
        ['show', 'v$version:website/sidebars.json'],
        workingDirectory: root,
        stdoutEncoding: null,
      );
      if (tagSidebars.exitCode != 0) {
        throw StateError(
          'v$version has no website/sidebars.json; add '
          'website/version_overrides/$version/sidebars.json.',
        );
      }
      sidebars.writeAsBytesSync(tagSidebars.stdout as List<int>);
    }
  } finally {
    temp.deleteSync(recursive: true);
  }

  File(p.join(output, 'versions.json')).writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(versions)}\n',
  );
  return versions;
}

int _compare(String a, String b, {int parts = 3}) {
  final left = a.split('.').map(int.parse).toList();
  final right = b.split('.').map(int.parse).toList();
  for (var i = 0; i < parts; i++) {
    final comparison = left[i].compareTo(right[i]);
    if (comparison != 0) return comparison;
  }
  return 0;
}

String _git(String root, List<String> arguments) =>
    _run('git', arguments, workingDirectory: root);

String _run(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
}) {
  final result = Process.runSync(
    executable,
    arguments,
    workingDirectory: workingDirectory,
  );
  if (result.exitCode != 0) {
    throw ProcessException(
      executable,
      arguments,
      '${result.stderr}',
      result.exitCode,
    );
  }
  return result.stdout as String;
}

void _removeGenerated(String directory, RegExp name) {
  if (!Directory(directory).existsSync()) return;
  for (final entry in Directory(directory).listSync()) {
    if (name.hasMatch(p.basename(entry.path))) {
      entry.deleteSync(recursive: true);
    }
  }
}

void _copyTree(String from, String to) {
  for (final entity in Directory(from).listSync(recursive: true)) {
    if (entity is! File) continue;
    final target = File(p.join(to, p.relative(entity.path, from: from)));
    target.parent.createSync(recursive: true);
    entity.copySync(target.path);
  }
}
