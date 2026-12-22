import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as path;

class _BoundaryScope {
  final String name;
  final String targetPath;
  final Set<String> forbiddenUris;
  final Set<String> forbiddenUriPrefixes;
  final bool followsDefaultImports;
  final bool checksConditionalUris;

  const _BoundaryScope({
    required this.name,
    required this.targetPath,
    required this.forbiddenUris,
    this.forbiddenUriPrefixes = const {},
    this.followsDefaultImports = false,
    this.checksConditionalUris = false,
  });
}

class _BoundaryViolation {
  final String scope;
  final String filePath;
  final int line;
  final String directive;
  final String uri;

  const _BoundaryViolation({
    required this.scope,
    required this.filePath,
    required this.line,
    required this.directive,
    required this.uri,
  });
}

const List<_BoundaryScope> _scopes = <_BoundaryScope>[
  _BoundaryScope(
    name: 'dinja-public-api',
    targetPath: 'lib',
    forbiddenUris: {},
    forbiddenUriPrefixes: {'package:dinja/src/'},
    checksConditionalUris: true,
  ),
  _BoundaryScope(
    name: 'core',
    targetPath: 'lib/src/core',
    forbiddenUris: <String>{'dart:io', 'dart:ffi', 'package:ffi/ffi.dart'},
  ),
  _BoundaryScope(
    name: 'public-entrypoint',
    targetPath: 'lib/llamadart.dart',
    forbiddenUris: <String>{'dart:io', 'dart:ffi', 'package:ffi/ffi.dart'},
    followsDefaultImports: true,
  ),
  _BoundaryScope(
    name: 'backend-entrypoint',
    targetPath: 'lib/backend.dart',
    forbiddenUris: <String>{'dart:io', 'dart:ffi', 'package:ffi/ffi.dart'},
    followsDefaultImports: true,
  ),
  _BoundaryScope(
    name: 'bindings-entrypoint',
    targetPath: 'lib/llama_cpp_bindings.dart',
    forbiddenUris: <String>{'dart:io', 'dart:ffi', 'package:ffi/ffi.dart'},
    followsDefaultImports: true,
  ),
  _BoundaryScope(
    name: 'web-backend',
    targetPath: 'lib/src/backends/web',
    forbiddenUris: <String>{'dart:io', 'dart:ffi', 'package:ffi/ffi.dart'},
  ),
  _BoundaryScope(
    name: 'webgpu-backend',
    targetPath: 'lib/src/backends/webgpu',
    forbiddenUris: <String>{'dart:io', 'dart:ffi', 'package:ffi/ffi.dart'},
  ),
];

typedef _DirectiveUri = ({
  String directive,
  String uri,
  int line,
  bool conditional,
});

void main() {
  final String repoRoot = Directory.current.path;
  final List<_BoundaryViolation> violations = <_BoundaryViolation>[];
  final List<String> scopeErrors = <String>[];
  final parsedFiles = <String, List<_DirectiveUri>>{};

  List<_DirectiveUri> directivesFor(File file) => parsedFiles.putIfAbsent(
    path.normalize(file.path),
    () => _readDirectives(file),
  );

  for (final _BoundaryScope scope in _scopes) {
    final FileSystemEntityType entityType = FileSystemEntity.typeSync(
      scope.targetPath,
      followLinks: true,
    );

    if (entityType == FileSystemEntityType.notFound) {
      scopeErrors.add(
        "Scope '${scope.name}' target not found: ${scope.targetPath}",
      );
      continue;
    }

    final List<File> dartFiles = scope.followsDefaultImports
        ? _collectDefaultImportClosure(scope.targetPath, directivesFor)
        : _collectDartFiles(scope.targetPath, entityType);
    for (final File file in dartFiles) {
      for (final (:directive, :uri, :line, :conditional) in directivesFor(
        file,
      )) {
        if (conditional && !scope.checksConditionalUris) continue;
        if (!scope.forbiddenUris.contains(uri) &&
            !scope.forbiddenUriPrefixes.any(uri.startsWith)) {
          continue;
        }

        violations.add(
          _BoundaryViolation(
            scope: scope.name,
            filePath: path.relative(file.path, from: repoRoot),
            line: line,
            directive: directive,
            uri: uri,
          ),
        );
      }
    }
  }

  if (scopeErrors.isNotEmpty) {
    stderr.writeln('[platform-boundary] scope configuration errors:');
    for (final String error in scopeErrors) {
      stderr.writeln('  - $error');
    }
    exitCode = 1;
    return;
  }

  if (violations.isEmpty) {
    stdout.writeln(
      '[platform-boundary] OK: no forbidden imports/exports found.',
    );
    return;
  }

  stderr.writeln(
    '[platform-boundary] Found ${violations.length} forbidden '
    'import/export directive(s):',
  );
  for (final _BoundaryViolation violation in violations) {
    stderr.writeln(
      '  - ${violation.filePath}:${violation.line} '
      '[${violation.scope}] ${violation.directive} ${violation.uri}',
    );
  }

  exitCode = 1;
}

List<_DirectiveUri> _readDirectives(File file) {
  final parsed = parseString(
    content: file.readAsStringSync(),
    throwIfDiagnostics: false,
  );
  return [
    for (final directive
        in parsed.unit.directives.whereType<NamespaceDirective>())
      for (final (literal, conditional) in [
        (directive.uri, false),
        for (final configuration in directive.configurations)
          (configuration.uri, true),
      ])
        if (literal.stringValue case final String uri)
          (
            directive: directive is ImportDirective ? 'import' : 'export',
            uri: uri,
            line: parsed.lineInfo.getLocation(literal.offset).lineNumber,
            conditional: conditional,
          ),
  ];
}

List<File> _collectDartFiles(
  String targetPath,
  FileSystemEntityType entityType,
) {
  if (entityType == FileSystemEntityType.file) {
    return <File>[
      File(targetPath),
    ].where((File file) => file.path.endsWith('.dart')).toList(growable: false);
  }

  final Directory directory = Directory(targetPath);
  return directory
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .where((File file) => file.path.endsWith('.dart'))
      .toList(growable: false);
}

/// The library at [entrypoint] and every library it reaches through the
/// default URI of its imports and exports.
///
/// The `if (dart.library...)` branches of a conditional directive are
/// skipped, so native code stays allowed there; the default URI must not
/// need it.
List<File> _collectDefaultImportClosure(
  String entrypoint,
  List<_DirectiveUri> Function(File) directivesFor,
) {
  final Set<String> visited = <String>{};
  final List<String> pending = <String>[path.normalize(entrypoint)];
  while (pending.isNotEmpty) {
    final String current = pending.removeLast();
    final file = File(current);
    if (!visited.add(current) || !file.existsSync()) {
      continue;
    }
    for (final reference in directivesFor(file)) {
      if (reference.conditional) continue;
      final String? target = _packageLibraryPath(current, reference.uri);
      if (target != null) {
        pending.add(target);
      }
    }
  }
  return visited
      .where((String filePath) => File(filePath).existsSync())
      .map(File.new)
      .toList(growable: false);
}

String? _packageLibraryPath(String fromFile, String uri) {
  const String packagePrefix = 'package:llamadart/';
  if (uri.startsWith(packagePrefix)) {
    return path.normalize(
      path.join('lib', uri.substring(packagePrefix.length)),
    );
  }
  if (Uri.parse(uri).hasScheme) {
    return null;
  }
  return path.normalize(path.join(path.dirname(fromFile), uri));
}
