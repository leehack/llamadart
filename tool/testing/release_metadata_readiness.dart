import 'dart:io';

import 'package:html/dom.dart' as html;
import 'package:html/dom_parsing.dart' as html_syntax;
import 'package:html/parser.dart' as html_parser;
import 'package:markdown/markdown.dart' as md;
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:yaml/yaml.dart';

import 'check_released_changelog_sections.dart';

/// Fixed existing evidence for a core patch release with unchanged runtime pins.
const releaseMetadataRow = 'release-metadata-verification';
const releaseMetadataTest =
    'test/unit/tooling/verify_release_docs_companion_pins_test.dart';
const releaseMetadataVerifier =
    'tool/testing/verify_release_docs_versions.dart';
const releaseMetadataCommand =
    'dart run tool/testing/verify_release_docs_versions.dart --release-prep && '
    'dart test -p vm -j 1 $releaseMetadataTest';

const _apiSelectionDoc = 'website/docs/integrations/choosing-an-api.md';

/// Only current release documentation, not policy or versioned/MDX documents.
const releaseMetadataDocs = <String>{
  'CHANGELOG.md',
  'README.md',
  'website/docs/changelog/recent-releases.md',
  'website/docs/getting-started/installation.md',
  _apiSelectionDoc,
  'packages/llamadart_llama_cpp_flutter/README.md',
  'packages/llamadart_litert_lm_flutter/README.md',
  'packages/llamadart_stable_diffusion_flutter/README.md',
};
const releaseMetadataLocks = <String, String>{
  'example/chat_app/pubspec.lock': '../..',
  'packages/llamadart_studio/pubspec.lock': '../..',
  'packages/llamadart_validation/pubspec.lock': '../..',
  'website/examples/observability/pubspec.lock': '../../..',
};
final Set<String> releaseMetadataPaths = Set<String>.unmodifiable({
  'pubspec.yaml',
  ...releaseMetadataLocks.keys,
  ...releaseMetadataDocs,
});

/// Checks local package versions recorded by Pub without resolving dependencies.
List<String> checkTrackedLockfilePathVersions(
  Directory repoRoot, {
  Iterable<String>? lockfiles,
}) {
  final errors = <String>[];
  for (final lockfile in lockfiles ?? releaseMetadataLocks.keys) {
    final lockPath = p.posix.normalize(lockfile);
    if (!_isRepoRelativePath(lockPath)) {
      errors.add('Expected a repository-relative lockfile path.');
      continue;
    }
    final lock = _readVersionYaml(repoRoot, lockPath, lockPath, errors);
    if (lock == null) continue;
    final packages = lock['packages'];
    if (packages is! YamlMap) {
      errors.add('$lockPath requires a packages map.');
      continue;
    }
    for (final entry in packages.entries) {
      final package = entry.key;
      final locked = entry.value;
      if (locked is! YamlMap || locked['source'] != 'path') continue;

      final description = locked['description'];
      final rawPath = description is YamlMap ? description['path'] : null;
      final version = locked['version'];
      if (package is! String ||
          description is! YamlMap ||
          description['relative'] != true ||
          rawPath is! String ||
          rawPath.trim().isEmpty ||
          version is! String ||
          version.trim().isEmpty) {
        errors.add('$lockPath: $package requires a relative path and version.');
        continue;
      }
      final pubspecPath = p.posix.normalize(
        p.posix.join(p.posix.dirname(lockPath), rawPath, 'pubspec.yaml'),
      );
      if (!_isRepoRelativePath(pubspecPath)) {
        errors.add('$lockPath: $package path must stay inside the repository.');
        continue;
      }
      final pubspec = _readVersionYaml(
        repoRoot,
        pubspecPath,
        '$lockPath: $package target $pubspecPath',
        errors,
      );
      if (pubspec == null) continue;
      if (pubspec['name'] != package) {
        errors.add('$lockPath: $pubspecPath must name package $package.');
        continue;
      }
      final expected = pubspec.containsKey('version')
          ? pubspec['version']
          : '0.0.0';
      if (expected is! String || expected.trim().isEmpty) {
        errors.add('$lockPath: $pubspecPath requires a string version.');
      } else if (version != expected) {
        errors.add(
          '$lockPath locks $package at $version, but $pubspecPath specifies '
          '$expected. Regenerate the lockfile with the package\'s pinned SDK.',
        );
      }
    }
  }
  return errors;
}

bool _isRepoRelativePath(String path) =>
    !p.posix.isAbsolute(path) &&
    path != '..' &&
    !path.startsWith('../') &&
    !path.contains(RegExp(r'[\\:\x00]'));

YamlMap? _readVersionYaml(
  Directory root,
  String path,
  String label,
  List<String> errors,
) {
  final file = File(p.joinAll([root.path, ...p.posix.split(path)]));
  try {
    final yaml = loadYaml(file.readAsStringSync());
    if (yaml is YamlMap) return yaml;
    errors.add('$label requires a YAML map.');
  } on FileSystemException {
    errors.add('$label could not be read.');
  } on YamlException {
    errors.add('$label contains malformed YAML.');
  } on FormatException {
    errors.add('$label could not be decoded as UTF-8.');
  }
  return null;
}

/// A literal Git blob and its mode; no candidate code is executed.
typedef ReadinessFile = ({String mode, String contents});
typedef ReadinessFilePair = ({ReadinessFile base, ReadinessFile head});

/// Validates a deliberately narrow core-only patch release transformation.
///
/// Companion version bumps, new files, pin updates and broader release work
/// remain on the ordinary changed-production-test route. All pairs must come
/// from the evaluator's exact Git base/head, never from the evidence JSON.
String? validateReleaseMetadata(Map<String, ReadinessFilePair> files) {
  if (!files.keys.toSet().containsAll(releaseMetadataPaths) ||
      files.keys.any((path) => !releaseMetadataPaths.contains(path))) {
    return 'Metadata release requires the complete fixed core pubspec, four generated '
        'consumer locks and current release-document inventory.';
  }
  for (final entry in files.entries) {
    if (entry.value.base.mode != '100644' ||
        entry.value.head.mode != '100644') {
      return 'Metadata release requires unchanged non-executable regular-file '
          'modes: ${entry.key}.';
    }
  }
  final core = releasePubspecVersionChange(files['pubspec.yaml']!, 'llamadart');
  if (core == null) {
    return 'Only the next core patch version scalar may change in pubspec; '
        'dependencies, SDK, hooks, overrides and other bytes must stay identical.';
  }
  final oldVersion = core.previous;
  final newVersion = core.next;
  final oldParts = oldVersion.split('.').map(int.parse).toList();
  final newParts = newVersion.split('.').map(int.parse).toList();
  if (oldParts[0] != newParts[0] ||
      oldParts[1] != newParts[1] ||
      oldParts[2] + 1 != newParts[2]) {
    return 'Only the next core patch version scalar may change in pubspec.';
  }

  for (final entry in releaseMetadataLocks.entries) {
    if (!matchesReleaseLockVersions(files[entry.key]!, {
      'llamadart': (version: core, relativePath: entry.value),
    })) {
      return 'Generated consumer lock ${entry.key} may change only the matching '
          'local llamadart version; package inventory, paths, hashes and SDK '
          'must stay identical.';
    }
  }
  for (final path in releaseMetadataDocs) {
    final pair = files[path];
    if (pair == null) continue;
    var baseProse = pair.base.contents;
    var headProse = pair.head.contents;
    if (path == _apiSelectionDoc) {
      final oldClaim = 'Published `llamadart $oldVersion`';
      final newClaim = 'Published `llamadart $newVersion`';
      if (oldClaim.allMatches(baseProse).length != 1 ||
          baseProse.replaceFirst(oldClaim, newClaim) != headProse) {
        return 'The API selection page may change only its published core '
            'version to the new patch: $path.';
      }
    }
    if (path.endsWith('README.md') || path.endsWith('installation.md')) {
      final dependencies = RegExp(
        r'^\s+llamadart:\s+\^([^\s#]+)',
        multiLine: true,
      ).allMatches(pair.head.contents).toList();
      if (dependencies.isEmpty ||
          dependencies.any((match) => match.group(1) != newVersion) ||
          _companionConstraints(pair.base.contents) !=
              _companionConstraints(pair.head.contents)) {
        return 'Current installation snippets must use the new core patch '
            'and preserve already-prepared companion constraints: $path.';
      }
    }
    if (path == 'CHANGELOG.md' ||
        path == 'website/docs/changelog/recent-releases.md') {
      try {
        final old = ChangelogHistory.parse(baseProse);
        final next = ChangelogHistory.parse(headProse);
        if (old.sections.keys.first != oldVersion ||
            next.sections.keys.first != newVersion ||
            old.preamble != next.preamble ||
            old.sections.values.join() != next.sections.values.skip(1).join()) {
          return 'Release changelogs must prepend the next patch and preserve '
              'all existing bytes: $path.';
        }
        final before = _baselineIdentity(old.sections.values.first);
        final after = _baselineIdentity(next.sections.values.first);
        if (before == null || after != before) {
          return 'Metadata release must preserve the previous runtime baseline: $path.';
        }
        baseProse = old.preamble;
        headProse = next.preamble + next.sections.values.first;
      } on FormatException {
        return 'Invalid release changelog: $path.';
      }
    }
    if (!_preservesInactiveMarkdown(baseProse, headProse) ||
        _frontMatter(pair.base.contents) != _frontMatter(pair.head.contents) ||
        (path != 'CHANGELOG.md' &&
            path != 'website/docs/changelog/recent-releases.md' &&
            _runtimeIdentities(pair.base.contents) !=
                _runtimeIdentities(pair.head.contents))) {
      return 'Metadata release docs require inactive Markdown, unchanged '
          'frontmatter and unchanged runtime identities: $path.';
    }
  }
  return null;
}

typedef ReleaseVersionChange = ({String previous, String next});
typedef LockedReleaseVersion = ({
  ReleaseVersionChange version,
  String relativePath,
});

const _stableVersion =
    r'(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)';
final _coreRange = RegExp('^>=($_stableVersion) <($_stableVersion)\$');

/// Checks a version bump and, for a companion, an optional core floor raise.
ReleaseVersionChange? releasePubspecVersionChange(
  ReadinessFilePair pair,
  String package, {
  Version? companionCore,
}) {
  final before = _readReleasePubspec(pair.base.contents, package);
  final after = _readReleasePubspec(pair.head.contents, package);
  if (before == null || after == null || before.version == after.version) {
    return null;
  }
  final bumped = pair.base.contents.replaceFirst(
    RegExp('^version: ${RegExp.escape(before.version)}\$', multiLine: true),
    'version: ${after.version}',
  );
  if (bumped != pair.head.contents &&
      (companionCore == null ||
          _raiseCompanionFloor(
                bumped,
                before.core,
                after.core,
                companionCore,
              ) !=
              pair.head.contents)) {
    return null;
  }
  return (previous: before.version, next: after.version);
}

({String version, String? core})? _readReleasePubspec(
  String source,
  String package,
) {
  try {
    final parsed = loadYaml(source);
    final matches = RegExp(
      '^version: $_stableVersion\$',
      multiLine: true,
    ).allMatches(source).toList();
    if (parsed is! YamlMap ||
        parsed['name'] != package ||
        matches.length != 1) {
      return null;
    }
    final version = matches.single.group(0)!.substring('version: '.length);
    if (parsed['version'] != version) return null;
    final dependencies = parsed['dependencies'];
    final core = dependencies is YamlMap ? dependencies['llamadart'] : null;
    return (version: version, core: core is String ? core : null);
  } on YamlException {
    return null;
  }
}

String? _raiseCompanionFloor(
  String bumped,
  String? before,
  String? after,
  Version core,
) {
  final oldRange = _coreRange.firstMatch(before ?? '');
  final newRange = _coreRange.firstMatch(after ?? '');
  if (oldRange == null || newRange == null) return null;
  final previousFloor = Version.parse(oldRange[1]!);
  final nextFloor = Version.parse(newRange[1]!);
  final upper = Version(core.major, core.minor + 1, 0).toString();
  if (oldRange[2] != upper ||
      newRange[2] != upper ||
      previousFloor.major != core.major ||
      previousFloor.minor != core.minor ||
      nextFloor <= previousFloor ||
      nextFloor > core) {
    return null;
  }

  final oldLine = RegExp(
    "^  llamadart: '${RegExp.escape(before!)}'\$",
    multiLine: true,
  );
  if (oldLine.allMatches(bumped).length != 1) return null;
  return bumped.replaceFirst(oldLine, "  llamadart: '$after'");
}

/// Checks that only the listed checkout-local package versions changed.
bool matchesReleaseLockVersions(
  ReadinessFilePair pair,
  Map<String, LockedReleaseVersion> changes,
) {
  if (changes.isEmpty) return false;
  final Object? parsed;
  try {
    parsed = loadYaml(pair.base.contents);
  } on YamlException {
    return false;
  }
  if (parsed is! YamlMap || parsed['packages'] is! YamlMap) return false;
  final packages = parsed['packages'] as YamlMap;
  var expected = pair.base.contents;
  for (final entry in changes.entries) {
    final package = packages[entry.key];
    final version = entry.value.version;
    if (package is! YamlMap ||
        package['source'] != 'path' ||
        package['version'] != version.previous) {
      return false;
    }
    final description = package['description'];
    if (description is! YamlMap ||
        description['path'] != entry.value.relativePath ||
        description['relative'] != true) {
      return false;
    }
    final block = RegExp(
      '^  ${RegExp.escape(entry.key)}:\n'
      r'(?:    [^\n]*\n|      [^\n]*\n)*',
      multiLine: true,
    ).allMatches(expected).toList();
    final oldLine = RegExp(
      '^    version: "${RegExp.escape(version.previous)}"\$',
      multiLine: true,
    );
    if (block.length != 1 || oldLine.allMatches(block.single[0]!).length != 1) {
      return false;
    }
    final match = block.single;
    expected = expected.replaceRange(
      match.start,
      match.end,
      match[0]!.replaceFirst(oldLine, '    version: "${version.next}"'),
    );
  }
  return expected == pair.head.contents;
}

bool _preservesInactiveMarkdown(String base, String head) {
  final before = _htmlRegions(base);
  final after = _htmlRegions(head);
  return before != null &&
      after != null &&
      _sameRegions(before, after) &&
      _sameRegions(_markdownHtmlContext(base), _markdownHtmlContext(head));
}

bool _sameRegions(List<String> before, List<String> after) =>
    before.length == after.length &&
    before.indexed.every((entry) => entry.$2 == after[entry.$1]);

final _mdxSyntax = RegExp(
  r'\{[^}]*\}|^\s*(?:import|export)\b[^\n]*',
  multiLine: true,
);
final _angleSyntax = RegExp(r'<[^>]*>');

List<String>? _htmlRegions(String source) {
  final prose = _markdownProse(source);
  if (prose == null || _mdxSyntax.hasMatch(prose)) return null;
  final matches = _angleSyntax.allMatches(prose).toList();
  if (matches.isEmpty) return [];

  // The HTML parser collapses CRLF, which would shift the raw source offsets.
  final fragment = html_parser.parseFragment(
    prose.replaceAll('\r\n', ' \n'),
    generateSpans: true,
  );
  final regions = <({int start, int end})>[];
  for (final node in fragment.nodes) {
    if (node is html.Text) continue;
    final start = node.sourceSpan?.start.offset;
    final end =
        node is html.Element && !html_syntax.isVoidElement(node.localName)
        ? node.endSourceSpan?.end.offset
        : node.sourceSpan?.end.offset;
    if (start == null || end == null) return null;
    regions.add((start: start, end: end));
  }
  if (matches.any(
    (match) => !regions.any(
      (region) => region.start <= match.start && match.end <= region.end,
    ),
  )) {
    return null;
  }
  // Compare the original bytes through the closing tag, including any
  // backticks in attributes or script bodies masked by the Markdown scan.
  return [
    for (final region in regions) source.substring(region.start, region.end),
  ];
}

List<String> _markdownHtmlContext(String source) {
  // Unchanged tags can become active when surrounding Markdown changes, for
  // example when an indented code example is converted to raw HTML.
  final regions = <String>[];
  md.Document(
    blockSyntaxes: [_RecordedHtmlBlock(regions)],
    inlineSyntaxes: [_RecordedInlineHtml(regions)],
    extensionSet: md.ExtensionSet.gitHubFlavored,
  ).parse(source);
  return regions;
}

class _RecordedHtmlBlock extends md.HtmlBlockSyntax {
  _RecordedHtmlBlock(this.regions);

  final List<String> regions;

  @override
  md.Node parse(md.BlockParser parser) {
    final node = super.parse(parser);
    regions.add(node.textContent.trim());
    return node;
  }
}

class _RecordedInlineHtml extends md.InlineHtmlSyntax {
  _RecordedInlineHtml(this.regions);

  final List<String> regions;

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    regions.add(match[0]!);
    return super.onMatch(parser, match);
  }
}

String? _markdownProse(String source) {
  final prose = StringBuffer();
  String? fence;
  // Preserve offsets so HTML spans in the masked Markdown map to raw source.
  for (final line in source.split('\n')) {
    final marker = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$').firstMatch(line);
    if (fence != null) {
      if (marker != null &&
          marker.group(1)![0] == fence[0] &&
          marker.group(1)!.length >= fence.length &&
          marker.group(2)!.trim().isEmpty) {
        fence = null;
      }
      prose.writeln(' ' * line.length);
      continue;
    }
    if (marker != null) {
      if ((marker.group(1)![0] == '`' && marker.group(2)!.contains('`')) ||
          marker.group(2)!.toLowerCase().contains('mdx-code-block')) {
        return null;
      }
      fence = marker.group(1)!;
      prose.writeln(' ' * line.length);
      continue;
    }
    // Mask only matching inline backtick runs. Unmatched or escaped delimiters
    // never hide syntax. This keeps fenced/inline-to-active changes observable.
    var offset = 0;
    while (offset < line.length) {
      if (line[offset] != '`') {
        prose.write(line[offset++]);
        continue;
      }
      var slashes = 0;
      for (var index = offset - 1; index >= 0 && line[index] == r'\'; index--) {
        slashes++;
      }
      var end = offset;
      while (end < line.length && line[end] == '`') {
        end++;
      }
      final delimiter = line.substring(offset, end);
      int? closing;
      if (slashes.isEven) {
        var candidate = end;
        while ((candidate = line.indexOf('`', candidate)) >= 0) {
          var after = candidate;
          while (after < line.length && line[after] == '`') {
            after++;
          }
          if (after - candidate == delimiter.length) {
            closing = after;
            break;
          }
          candidate = after;
        }
      }
      if (closing == null) {
        prose.write(delimiter);
        offset = end;
      } else {
        prose.write(' ' * (closing - offset));
        offset = closing;
      }
    }
    prose.writeln();
  }
  if (fence != null) return null;
  return prose.toString().substring(0, source.length);
}

String _frontMatter(String source) =>
    RegExp(r'^---\n[\s\S]*?\n---\n').firstMatch(source)?.group(0) ?? '';

String? _baselineIdentity(String section) {
  final baseline = RegExp(
    r'^Runtime baseline: native llama\.cpp `([^`]+)` and Web use upstream '
    r'`([^`]+@[a-f0-9]{40})`; native LiteRT-LM uses `([^`]+)` and '
    r'stable-diffusion uses `([^`]+)`\. Web LiteRT-LM uses `(@litert-lm/core@[^`]+)`\. '
    r'Manifest SHA-256: `([a-f0-9]{64})`\.$',
    multiLine: true,
  ).allMatches(section).toList();
  return baseline.length == 1 ? baseline.single[0] : null;
}

String _runtimeIdentities(String source) {
  final identities = RegExp(
    r'\bv[0-9]+\.[0-9]+\.[0-9]+(?:[-.][A-Za-z0-9]+)*\b|'
    r'\bb[0-9]+(?:[-.][A-Za-z0-9]+)*\b|\b[0-9a-f]{40,64}\b',
  ).allMatches(source).map((match) => match.group(0)!).toSet().toList()..sort();
  return identities.join('\n');
}

String _companionConstraints(String source) =>
    RegExp(
          r'^\s+(llamadart_(?:llama_cpp|litert_lm)_flutter):\s+\^([^\s#]+)',
          multiLine: true,
        )
        .allMatches(source)
        .map((match) => '${match.group(1)}:${match.group(2)}')
        .join('\n');
