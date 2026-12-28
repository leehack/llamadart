import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as p;

const _probedTest = 'test/unit/tooling/high_risk_readiness_test.dart';

// The probed cases read these as text, so no import reaches them.
const _data = [
  'lib/src/backends/linux_vulkan_probe_io.dart',
  'lib/src/backends/linux_vulkan_probe_stub.dart',
  'lib/src/backends/litert_lm/litert_lm_embedding_native.dart',
  'lib/src/backends/litert_lm/litert_lm_runtime_facade.dart',
  'tool/testing/high_risk_readiness_evidence.schema.json',
];

/// Repository files that [path] under [root] imports, exports or parts,
/// including every conditional branch.
Iterable<String> localImports(String path, [String root = '.']) sync* {
  final unit = parseString(
    content: File('$root/$path').readAsStringSync(),
  ).unit;
  for (final directive in unit.directives.whereType<UriBasedDirective>()) {
    for (final literal in [
      directive.uri,
      if (directive is NamespaceDirective)
        for (final configuration in directive.configurations) configuration.uri,
    ]) {
      final uri = Uri.parse(literal.stringValue!);
      if (uri.isScheme('package') && uri.pathSegments.first == 'llamadart') {
        yield p.posix.joinAll(['lib', ...uri.pathSegments.skip(1)]);
      } else if (!uri.hasScheme) {
        yield p.posix.normalize(p.posix.join(p.posix.dirname(path), uri.path));
      }
    }
  }
}

/// Copies what the analyzer compatibility probe compiles and reads into
/// [destination], and returns the compiled paths.
Set<String> writeAnalyzerFixture(String destination) {
  final paths = <String>{};
  final pending = [_probedTest];
  while (pending.isNotEmpty) {
    final path = pending.removeLast();
    if (paths.add(path)) pending.addAll(localImports(path));
  }
  for (final path in {...paths, ..._data}) {
    final file = File('$destination/$path');
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(File(path).readAsBytesSync());
  }
  return paths;
}
