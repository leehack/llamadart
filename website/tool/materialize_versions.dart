// Builds the released docs versions from the release tags. Run from `website/`:
//
//   dart run tool/materialize_versions.dart [--output DIR] [--require VERSION]
//
// DOCS_CANDIDATE=1 also adds the working-tree docs for an untagged newer
// pubspec version.
import 'dart:io';

import 'package:llamadart_website/src/tooling/release_versions.dart';

void main(List<String> args) {
  final options = {'--output': '.', '--require': null as String?};
  for (var i = 0; i < args.length; i += 2) {
    if (!options.containsKey(args[i]) || i + 1 >= args.length) {
      stderr.writeln(
        'Usage: dart run tool/materialize_versions.dart '
        '[--output DIR] [--require VERSION]',
      );
      exit(64);
    }
    options[args[i]] = args[i + 1];
  }
  try {
    final versions = materializeVersions(
      repoRoot: Directory.current.parent.path,
      outputRoot: options['--output']!,
      require: options['--require'],
      includeCandidate: Platform.environment['DOCS_CANDIDATE'] == '1',
    );
    stdout.writeln(
      '[docs] Materialized ${versions.length} versions; latest '
      '${versions.first}.',
    );
  } on StateError catch (error) {
    stderr.writeln('[docs] ${error.message}');
    exit(1);
  } on ProcessException catch (error) {
    stderr.writeln(
      '[docs] `${error.executable} ${error.arguments.join(' ')}` failed: '
      '${error.message.trim()}',
    );
    exit(1);
  }
}
