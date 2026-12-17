@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:llamadart_website/src/tooling/release_versions.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

late Directory _temp;
late String _repo;
late String _output;

void _git(List<String> arguments) {
  final result = Process.runSync(
    'git',
    arguments,
    workingDirectory: _repo,
    environment: {
      'GIT_CONFIG_GLOBAL': p.join(_temp.path, 'gitconfig'),
      'GIT_CONFIG_NOSYSTEM': '1',
      'GIT_AUTHOR_NAME': 'Test',
      'GIT_AUTHOR_EMAIL': 'test@example.invalid',
      'GIT_COMMITTER_NAME': 'Test',
      'GIT_COMMITTER_EMAIL': 'test@example.invalid',
    },
  );
  if (result.exitCode != 0) fail('git $arguments: ${result.stderr}');
}

void _write(String path, String content) {
  File(p.join(_repo, path))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(content);
}

void _pubspec(String version) => _write('pubspec.yaml', 'version: $version\n');

void _release(String tag, {String? sidebars, Map<String, String>? docs}) {
  for (final entry in (docs ?? {'intro.md': '$tag\n'}).entries) {
    _write('website/docs/${entry.key}', entry.value);
  }
  if (sidebars != null) _write('website/sidebars.json', sidebars);
  _git(['add', '-A']);
  _git(['commit', '--allow-empty', '-m', tag]);
  _git(['tag', tag]);
}

List<String> _materialize({String? require, bool includeCandidate = false}) =>
    materializeVersions(
      repoRoot: _repo,
      outputRoot: _output,
      require: require,
      includeCandidate: includeCandidate,
    );

String _read(String path) => File(p.join(_output, path)).readAsStringSync();

String _docs(String version, [String file = 'intro.md']) =>
    _read('versioned_docs/version-$version/$file');

String _sidebars(String version) =>
    _read('versioned_sidebars/version-$version-sidebars.json');

Matcher _stateError(String message) => throwsA(
  isA<StateError>().having((e) => e.message, 'message', contains(message)),
);

void main() {
  setUp(() {
    _temp = Directory.systemTemp.createTempSync('release_versions');
    addTearDown(() => _temp.deleteSync(recursive: true));
    File(p.join(_temp.path, 'gitconfig')).createSync();
    _repo = p.join(_temp.path, 'repo');
    _output = p.join(_temp.path, 'output');
    Directory(_repo).createSync();
    Directory(_output).createSync();
    _git(['init', '-b', 'main']);
    _pubspec('0.10.0');
  });

  test('writes every release tag, newest first', () {
    _release('v0.6.1', sidebars: '{}\n');
    _release('v0.9.2');
    _release('v0.9.10');
    _git(['checkout', '-b', 'patch']);
    _release('v0.9.11', sidebars: '{"patch": []}\n');
    _git(['checkout', 'main']);
    _release('v0.10.0', docs: {'intro.md': 'ten\n', 'guides/a.md': 'a\n'});

    expect(_materialize(), ['0.10.0', '0.9.11', '0.9.10', '0.9.2']);
    expect(jsonDecode(_read('versions.json')), _materialize());
    expect(_read('versions.json'), startsWith('[\n  "0.10.0",\n'));
    expect(_docs('0.10.0', 'guides/a.md'), 'a\n');
    expect(_docs('0.9.11'), 'v0.9.11\n');
    expect(_sidebars('0.9.11'), '{"patch": []}\n');
    expect(_sidebars('0.10.0'), '{}\n');
  });

  test('ignores tags that are not core releases', () {
    _release('v0.9.0', sidebars: '{}\n');
    for (final tag in [
      'genkit_llamadart-v3.0.0',
      'llamadart_llama_cpp_flutter-v0.9.1',
      'b9999',
      'v0.9.1-rc.1',
      'v0.9.1+1',
      'v0.9',
    ]) {
      _git(['tag', tag]);
    }

    expect(_materialize(), ['0.9.0']);
  });

  test('ignores release tags with a leading zero in any component', () {
    _release('v0.9.0', sidebars: '{}\n');
    for (final tag in ['v00.9.0', 'v0.09.0', 'v0.9.00', 'v0.010.0']) {
      _git(['tag', tag]);
    }

    expect(_materialize(), ['0.9.0']);
    expect(_materialize(includeCandidate: true), ['0.10.0', '0.9.0']);
    expect(() => _materialize(require: '0.09.0'), _stateError('0.09.0'));
  });

  test('overrides replace and add files and supply sidebars', () {
    _release('v0.8.0', docs: {'intro.md': 'tagged\n', 'kept.md': 'kept\n'});
    expect(_materialize, _stateError('version_overrides/0.8.0/sidebars.json'));

    _write('website/version_overrides/0.8.0/sidebars.json', '{"o": []}\n');
    _write('website/version_overrides/0.8.0/docs/intro.md', 'edited\n');
    _write('website/version_overrides/0.8.0/docs/new/page.md', 'added\n');

    _materialize();
    expect(_docs('0.8.0'), 'edited\n');
    expect(_docs('0.8.0', 'kept.md'), 'kept\n');
    expect(_docs('0.8.0', 'new/page.md'), 'added\n');
    expect(_sidebars('0.8.0'), '{"o": []}\n');
  });

  test('rejects an override whose tag is missing', () {
    _release('v0.9.0', sidebars: '{}\n');
    _write('website/version_overrides/0.9.1/docs/intro.md', 'edited\n');

    expect(_materialize, _stateError('fetch-depth: 0'));
  });

  test('rejects an override for a tagged release below the docs floor', () {
    _release('v0.6.1', sidebars: '{}\n');
    _release('v0.6.2');
    _write('website/version_overrides/0.6.1/docs/intro.md', 'edited\n');

    expect(
      _materialize,
      _stateError('website/version_overrides/0.6.1 is below the docs floor'),
    );
    expect(File(p.join(_output, 'versions.json')).existsSync(), isFalse);
  });

  test('skips tags of a newer minor line than the pubspec', () {
    _release('v0.9.0', sidebars: '{}\n');
    _release('v0.9.1');
    _release('v0.10.0');
    _release('v1.0.0');
    _pubspec('0.9.0');

    expect(_materialize(), ['0.9.1', '0.9.0']);
  });

  test('adds the working tree only for a newer untagged version', () {
    _release('v0.9.0', sidebars: '{}\n');
    _write('website/docs/intro.md', 'next\n');
    _write('website/sidebars.json', '{"next": []}\n');

    expect(_materialize(), ['0.9.0']);
    expect(_materialize(includeCandidate: true), ['0.10.0', '0.9.0']);
    expect(_docs('0.10.0'), 'next\n');
    expect(_sidebars('0.10.0'), '{"next": []}\n');
    expect(_docs('0.9.0'), 'v0.9.0\n');

    _pubspec('0.10.0-dev');
    expect(_materialize(includeCandidate: true), ['0.9.0']);
    _git(['tag', 'v0.10.1']);
    for (final version in ['0.10.0', '0.10.1']) {
      _pubspec(version);
      expect(_materialize(includeCandidate: true), [
        '0.10.1',
        '0.9.0',
      ], reason: version);
    }
  });

  test('fails before writing when the required version is absent', () {
    _release('v0.9.0', sidebars: '{}\n');

    expect(_materialize(require: '0.9.0'), ['0.9.0']);
    File(p.join(_output, 'versions.json')).deleteSync();
    expect(() => _materialize(require: '0.9.1'), _stateError('0.9.1'));
    expect(File(p.join(_output, 'versions.json')).existsSync(), isFalse);
  });

  test('a rerun removes stale versions and files', () {
    _release('v0.9.0', sidebars: '{}\n');
    _release('v0.9.1');
    _materialize();
    _write('../output/versioned_docs/version-0.9.0/stale.md', 'stale\n');
    _write('../output/versioned_docs/notes.md', 'mine\n');
    _git(['tag', '-d', 'v0.9.1']);

    expect(_materialize(), ['0.9.0']);
    final remaining = [
      for (final entity in Directory(_output).listSync(recursive: true))
        if (entity is File)
          p.posix.joinAll(p.split(p.relative(entity.path, from: _output))),
    ]..sort();
    expect(remaining, [
      'versioned_docs/notes.md',
      'versioned_docs/version-0.9.0/intro.md',
      'versioned_sidebars/version-0.9.0-sidebars.json',
      'versions.json',
    ]);
  });
}
