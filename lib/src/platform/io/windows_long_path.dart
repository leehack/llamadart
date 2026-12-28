import 'dart:io';

import 'package:path/path.dart' as path;

/// [directory] as an absolute path with the `\\?\` prefix, which lets Windows
/// list it at any length, even without long path support.
String windowsExtendedPath(String directory, {path.Context? context}) {
  if (directory.startsWith(r'\\?\') || directory.startsWith(r'\\.\')) {
    return directory;
  }
  final windows =
      context ??
      path.Context(style: path.Style.windows, current: Directory.current.path);
  // package:path reads `//server/share` as rooted on the current drive.
  final absolute = windows.normalize(
    windows.absolute(directory.replaceAll('/', r'\')),
  );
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
}) {
  final extended =
      extend ?? (Platform.isWindows ? windowsExtendedPath : (String d) => d);
  return Directory(extended(directory.path)).list(followLinks: false).map((
    entity,
  ) {
    final child = path.join(directory.path, path.basename(entity.path));
    return switch (entity) {
      Directory() => Directory(child),
      Link() => Link(child),
      _ => File(child),
    };
  });
}
