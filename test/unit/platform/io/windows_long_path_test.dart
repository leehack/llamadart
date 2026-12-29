@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/src/platform/io/windows_long_path.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

void main() {
  String extended(String directory) => windowsExtendedPath(
    directory,
    context: path.Context(style: path.Style.windows, current: r'C:\work'),
  );

  test('prefixes an absolute path with backslashes', () {
    expect(extended(r'C:\a\b'), r'\\?\C:\a\b');
    expect(extended('C:/a/b'), r'\\?\C:\a\b');
    expect(extended(r'C:\a\.\c\..\b\'), r'\\?\C:\a\b');
    expect(extended(r'C:\'), r'\\?\C:\');
  });

  test('resolves a relative path first', () {
    expect(extended(r'a\b'), r'\\?\C:\work\a\b');
    expect(extended('../a'), r'\\?\C:\a');
    expect(extended(r'\a'), r'\\?\C:\a');
  });

  test('uses the UNC form for a network share', () {
    expect(extended(r'\\server\share\a'), r'\\?\UNC\server\share\a');
    expect(extended('//server/share/a'), r'\\?\UNC\server\share\a');
  });

  test('drops the trailing dots and spaces that Windows drops', () {
    String normalized(String directory) => normalizeWindowsDirectory(
      directory,
      context: path.Context(style: path.Style.windows, current: r'C:\work'),
    );

    expect(normalized(r'C:\a.\b'), r'C:\a\b');
    expect(normalized(r'C:\a\b. .'), r'C:\a\b');
    expect(normalized(r'C:\a..\b'), r'C:\a..\b');
    expect(normalized(r'C:\...\b'), r'C:\...\b');
    expect(normalized(r'C:\a \b'), r'C:\a \b');
    expect(normalized('//server/share/a.'), r'\\server\share\a');
    expect(normalized(r'C:\'), r'C:\');
    expect(extended(r'C:\a.\b'), r'\\?\C:\a\b');
  });

  test('keeps a path that already has a prefix', () {
    for (final prefixed in [
      r'\\?\C:\a',
      r'\\?\UNC\server\share\a',
      r'\\.\C:\a',
    ]) {
      expect(extended(prefixed), prefixed);
    }
  });

  test('reports entries under the directory as given', () async {
    final root = await Directory.systemTemp.createTemp('llamadart_long_');
    addTearDown(() => root.delete(recursive: true));
    final listed = Directory(path.join(root.path, 'listed'))..createSync();
    File(path.join(listed.path, 'file')).createSync();
    Directory(path.join(listed.path, 'directory')).createSync();
    final given = Directory(path.join(root.path, 'given'));

    final entries = await listAnyLength(
      given,
      extend: (_) => listed.path,
    ).toList();

    expect(
      {for (final entry in entries) entry.path: entry is Directory},
      {
        path.join(given.path, 'file'): false,
        path.join(given.path, 'directory'): true,
      },
    );
  });
}
