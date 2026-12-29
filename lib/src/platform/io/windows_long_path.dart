import 'dart:io';

import 'package:path/path.dart' as path;

/// [directory] made absolute and spelled as Win32 reads it. The `\\?\` form
/// turns Win32's own trimming off, so both forms must start from this.
String normalizeWindowsDirectory(String directory, {path.Context? context}) {
  final windows =
      context ??
      path.Context(style: path.Style.windows, current: Directory.current.path);
  // package:path reads `//server/share` as rooted on the current drive.
  final absolute = windows.normalize(
    windows.absolute(directory.replaceAll('/', r'\')),
  );
  final segments = absolute.split(r'\');
  for (var i = 0; i < segments.length; i++) {
    final segment = segments[i];
    if (i == segments.length - 1) {
      segments[i] = segment.replaceFirst(_trailingDotsAndSpaces, '');
    } else if (segment.endsWith('.') && !segment.endsWith('..')) {
      segments[i] = segment.substring(0, segment.length - 1);
    }
  }
  return segments.join(r'\');
}

final RegExp _trailingDotsAndSpaces = RegExp(r'[. ]+$');

/// [directory] as an absolute path with the `\\?\` prefix, which lets Windows
/// list it at any length, even without long path support.
String windowsExtendedPath(String directory, {path.Context? context}) {
  if (directory.startsWith(r'\\?\') || directory.startsWith(r'\\.\')) {
    return directory;
  }
  final absolute = normalizeWindowsDirectory(directory, context: context);
  return absolute.startsWith(r'\\')
      ? '${r'\\?\UNC'}${absolute.substring(1)}'
      : '${r'\\?\'}$absolute';
}

/// Lists [directory] without following links, at any path length on Windows.
/// Entries are reported under [directory] as given, so their paths compare
/// with paths built from it.
Stream<FileSystemEntity> listAnyLength(
  Directory directory, {
  String Function(String directory)? extend,
}) => _extended(
  directory,
  extend,
).list(followLinks: false).map((entity) => _under(directory, entity));

/// [listAnyLength], blocking the isolate.
List<FileSystemEntity> listAnyLengthSync(Directory directory) => [
  for (final entity in _extended(directory, null).listSync(followLinks: false))
    _under(directory, entity),
];

Directory _extended(
  Directory directory,
  String Function(String directory)? extend,
) {
  final extended =
      extend ?? (Platform.isWindows ? windowsExtendedPath : (String d) => d);
  return Directory(extended(directory.path));
}

FileSystemEntity _under(Directory directory, FileSystemEntity entity) {
  final child = path.join(directory.path, path.basename(entity.path));
  return switch (entity) {
    Directory() => Directory(child),
    Link() => Link(child),
    _ => File(child),
  };
}
