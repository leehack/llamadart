@TestOn('vm')
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

import '../../../tool/testing/release_metadata_readiness.dart';

const _studioLock = 'packages/llamadart_studio/pubspec.lock';
const _corePubspec = 'pubspec.yaml';
const _locks = [_studioLock];
const _cliCheck =
    'errors.addAll(checkTrackedLockfilePathVersions(Directory.current));';

bool _checksPathVersionsInMain(String source) {
  final main = parseString(content: source).unit.declarations
      .whereType<FunctionDeclaration>()
      .singleWhere((function) => function.name.lexeme == 'main');
  final body = main.functionExpression.body as BlockFunctionBody;
  final checks = body.block.statements.whereType<IfStatement>().singleWhere(
    (statement) => statement.expression.toSource() == 'errors.isEmpty',
  );
  return (checks.thenStatement as Block).statements.any(
    (statement) => statement.toSource() == _cliCheck,
  );
}

String _pathEntry(String package, String path, String version) =>
    '  $package:\n'
    '    description:\n'
    '      path: "$path"\n'
    '      relative: true\n'
    '    source: path\n'
    '    version: "$version"\n';

void main() {
  test('checks path versions in every tracked lockfile', () {
    final result = Process.runSync('git', ['ls-files', '-z', '*pubspec.lock']);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final locks = (result.stdout as String)
        .split('\x00')
        .where((path) => path.isNotEmpty)
        .toList();
    final consumers = <String, Object?>{};
    for (final path in locks) {
      final lock = loadYaml(File(path).readAsStringSync()) as YamlMap;
      final core = (lock['packages'] as YamlMap)['llamadart'];
      if (core is YamlMap && core['source'] == 'path') {
        consumers[path] = core['description']['path'];
      }
    }
    expect(releaseMetadataLocks, consumers);
    expect(
      checkTrackedLockfilePathVersions(Directory.current, lockfiles: locks),
      isEmpty,
    );
  });

  test(
    'release docs CLI checks locked path versions before reporting success',
    () {
      final source = File(
        'tool/testing/verify_release_docs_versions.dart',
      ).readAsStringSync();
      expect(_checksPathVersionsInMain(source), isTrue);
    },
  );

  test(
    'release docs CLI contract rejects deletion and bypass of the path check',
    () {
      final source = File(
        'tool/testing/verify_release_docs_versions.dart',
      ).readAsStringSync();
      expect(
        _checksPathVersionsInMain(source.replaceFirst(_cliCheck, '')),
        isFalse,
      );
      expect(
        _checksPathVersionsInMain(
          source.replaceFirst(_cliCheck, 'if (false) { $_cliCheck }'),
        ),
        isFalse,
      );
    },
  );

  group('offline path versions', () {
    late Directory root;
    const packages = [
      ('llamadart', '../..', _corePubspec, '0.26.0'),
      (
        'llamadart_llama_cpp_flutter',
        '../llamadart_llama_cpp_flutter',
        'packages/llamadart_llama_cpp_flutter/pubspec.yaml',
        '0.26.0',
      ),
      (
        'llamadart_studio_core',
        '../llamadart_studio_core',
        'packages/llamadart_studio_core/pubspec.yaml',
        '0.1.0',
      ),
      (
        'llamadart_validation',
        '../llamadart_validation',
        'packages/llamadart_validation/pubspec.yaml',
        '0.0.0',
      ),
    ];
    void write(String path, String contents) {
      File('${root.path}/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync(contents);
    }

    List<String> check() =>
        checkTrackedLockfilePathVersions(root, lockfiles: _locks);

    setUp(() {
      root = Directory.systemTemp.createTempSync('tracked-lockfile-');
      addTearDown(() => root.deleteSync(recursive: true));
      for (final (package, _, pubspec, version) in packages) {
        write(
          pubspec,
          'name: $package\n'
          '${package == 'llamadart_validation' ? '' : 'version: $version\n'}',
        );
      }
    });

    test('matches local versions and ignores hosted and SDK versions', () {
      write(
        _studioLock,
        'packages:\n'
        '${packages.map((entry) => _pathEntry(entry.$1, entry.$2, entry.$4)).join()}'
        '  hosted_package: {source: hosted, version: "999.0.0"}\n'
        '  flutter: {source: sdk, version: "999.0.0"}\n',
      );
      expect(check(), isEmpty);
    });

    for (final (package, path, pubspec, version) in packages) {
      test('rejects stale $package', () {
        const stale = '0.23.0';
        write(_studioLock, 'packages:\n${_pathEntry(package, path, stale)}');
        expect(check(), [
          allOf(
            contains(_studioLock),
            contains(package),
            contains(stale),
            contains(pubspec),
            contains(version),
          ),
        ]);
      });
    }

    for (final (label, contents) in [
      ('missing lockfile', null),
      ('malformed lockfile', 'packages: ['),
      ('non-map packages', 'packages: []'),
      (
        'non-relative entry',
        'packages:\n${_pathEntry('llamadart', '../..', '0.26.0').replaceFirst('relative: true', 'relative: false')}',
      ),
    ]) {
      test('rejects $label', () {
        if (contents != null) write(_studioLock, contents);
        expect(check(), [contains(_studioLock)]);
      });
    }

    for (final (label, path) in [
      ('path escaping the repository', '../../../outside'),
      ('absolute path', '/outside'),
    ]) {
      test('rejects $label', () {
        write(
          _studioLock,
          'packages:\n${_pathEntry('llamadart', path, '0.26.0')}',
        );
        expect(check(), [
          allOf(
            contains(_studioLock),
            contains('must stay inside the repository'),
          ),
        ]);
      });
    }

    for (final (label, contents) in [
      ('missing pubspec', null),
      ('malformed pubspec', 'name: ['),
      ('different package name', 'name: another_package\nversion: 0.26.0'),
      ('non-string version', 'name: llamadart\nversion: 26'),
    ]) {
      test('rejects $label', () {
        write(
          _studioLock,
          'packages:\n${_pathEntry('llamadart', '../..', '0.26.0')}',
        );
        if (contents == null) {
          File('${root.path}/$_corePubspec').deleteSync();
        } else {
          write(_corePubspec, contents);
        }
        expect(check(), [allOf(contains(_studioLock), contains(_corePubspec))]);
      });
    }
  });
}
