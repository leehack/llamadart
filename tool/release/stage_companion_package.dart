import 'dart:io';

/// Publisher staging excludes generated resolution/build files before pub
/// applies the package's own ignore rules, outside ancestor .pubignore files.
const Set<String> companionStagingExclusions = {
  '.dart_tool',
  'build',
  'pubspec.lock',
  'pubspec_overrides.yaml',
};

const _strictExclusions = {
  ...companionStagingExclusions,
  '.git',
  '.github',
  'coverage',
  '__pycache__',
};
const _requiredFiles = ['pubspec.yaml', 'README.md', 'CHANGELOG.md', 'LICENSE'];
const _excludedSuffixes = ['.log', '.profraw', '.pyc'];
final _separator = Platform.pathSeparator;

String _child(String parent, String name) =>
    parent.endsWith(_separator) ? '$parent$name' : '$parent$_separator$name';

String _absolutePath(String path) => File(
  Platform.isWindows ? path.replaceAll('/', _separator) : path,
).absolute.path;

String _canonicalPath(String path, Set<String> links) {
  final parent = File(path).parent.path;
  if (parent == path) return Directory(path).resolveSymbolicLinksSync();

  final directory = _canonicalPath(parent, links);
  final name = path.split(_separator).lastWhere((part) => part.isNotEmpty);
  if (name == '.') return directory;
  if (name == '..') return File(directory).parent.path;
  final candidate = _child(directory, name);
  if (FileSystemEntity.typeSync(candidate, followLinks: false) !=
      FileSystemEntityType.link) {
    return candidate;
  }
  if (!links.add(candidate)) {
    throw const FormatException('Destination has a symlink loop');
  }
  try {
    final target = File(Link(candidate).targetSync());
    return _canonicalPath(
      target.isAbsolute ? target.path : _child(directory, target.path),
      links,
    );
  } finally {
    links.remove(candidate);
  }
}

bool _exists(String path) =>
    FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;

void _checkCompanionTarget(String root, Directory destination) {
  final normalized = Directory.fromUri(
    destination.absolute.uri.normalizePath(),
  );
  final parent = normalized.parent.resolveSymbolicLinksSync();
  final name = normalized.uri.pathSegments.where((s) => s.isNotEmpty).last;
  final target = '$parent${Platform.pathSeparator}$name';
  if (FileSystemEntity.typeSync(target, followLinks: false) !=
          FileSystemEntityType.notFound ||
      target == root ||
      target.startsWith('$root${Platform.pathSeparator}')) {
    throw StateError('Choose a new staging directory outside the package.');
  }
}

Directory _strictTarget(String root, Directory destination) {
  final target = _canonicalPath(_absolutePath(destination.path), {});
  final comparableRoot = Platform.isWindows ? root.toLowerCase() : root;
  final comparableTarget = Platform.isWindows ? target.toLowerCase() : target;
  if (comparableTarget == comparableRoot ||
      comparableTarget.startsWith(_child(comparableRoot, ''))) {
    throw const FormatException(
      'Destination must be outside the source package',
    );
  }
  if (_exists(target)) {
    throw const FormatException(
      'Destination already exists; choose a new directory',
    );
  }
  return Directory(target);
}

Iterable<(FileSystemEntity, String)> _entries(
  Directory directory,
  String prefix, {
  required bool refuseSymlinks,
}) sync* {
  final exclusions = refuseSymlinks
      ? _strictExclusions
      : companionStagingExclusions;
  for (final entity in directory.listSync(followLinks: false)) {
    final name = entity.uri.pathSegments.lastWhere((part) => part.isNotEmpty);
    if (exclusions.contains(name)) continue;
    final relative = '$prefix$name';
    if (entity is Directory) {
      if (!refuseSymlinks) yield (entity, relative);
      yield* _entries(
        entity,
        '$relative$_separator',
        refuseSymlinks: refuseSymlinks,
      );
      continue;
    }
    if (refuseSymlinks) {
      if (entity is Link) {
        throw FormatException('Package contains a symlink: $relative');
      }
      if (FileSystemEntity.typeSync(entity.path, followLinks: false) !=
              FileSystemEntityType.file ||
          _excludedSuffixes.any(name.endsWith)) {
        continue;
      }
    }
    yield (entity, relative);
  }
}

void _copyEntries(
  Directory destination,
  Iterable<(FileSystemEntity, String)> entries,
) {
  destination.createSync(recursive: true);
  for (final (entity, relative) in entries) {
    final path = _child(destination.path, relative);
    if (entity is Directory) {
      Directory(path).createSync();
    } else if (entity is File) {
      File(path).parent.createSync(recursive: true);
      entity.copySync(path);
    } else if (entity is Link) {
      Link(path).createSync(entity.targetSync());
    } else {
      throw StateError('Companion staging requires regular files.');
    }
  }
}

/// Copies publisher inputs to a new standalone directory.
///
/// Companion staging preserves links and empty directories. Genkit uses
/// [refuseSymlinks] to validate the source, require its publication files,
/// and copy only regular files that pass its additional exclusions.
Directory stageCompanionPackage(
  Directory source,
  Directory destination, {
  bool refuseSymlinks = false,
}) {
  if (!refuseSymlinks) {
    final root = source.resolveSymbolicLinksSync();
    _checkCompanionTarget(root, destination);
    _copyEntries(
      destination,
      _entries(Directory(root), '', refuseSymlinks: false),
    );
    return destination;
  }

  final root = _canonicalPath(_absolutePath(source.path), {});
  final staged = _strictTarget(root, destination);
  final package = Directory(root);
  final entries = package.existsSync()
      ? _entries(package, '', refuseSymlinks: true).toList()
      : <(FileSystemEntity, String)>[];
  for (final name in _requiredFiles) {
    if (!File(_child(root, name)).existsSync()) {
      throw FormatException('Missing package file: $name');
    }
  }

  staged.parent.createSync(recursive: true);
  // Directory.createSync is idempotent, so concurrent stagers need a reservation.
  final reservation = File('${staged.path}.stage-lock')
    ..createSync(exclusive: true);
  try {
    if (_exists(staged.path)) {
      throw const FormatException(
        'Destination already exists; choose a new directory',
      );
    }
    _copyEntries(staged, entries);
  } finally {
    reservation.deleteSync();
  }
  return staged;
}

const _program = 'stage_companion_package.dart';
const _usage = 'usage: $_program --refuse-symlinks source [-h] destination';
const _help =
    '''
$_usage

Stage the independent package outside ancestor archive exclusions.

Like the Apple companion publishers, publish a standalone copy: pub applies
ancestor .pubignore rules even when invoked inside a nested package.

positional arguments:
  destination

options:
  -h, --help  show this help message and exit
''';
final _negativeNumber = RegExp(r'^-(?:[0-9]+|[0-9]*\.[0-9]+)$');
const _helpOptions = {'-h', '--h', '--he', '--hel', '--help'};

({String? destination, String? error}) _destination(List<String> args) {
  String? destination;
  var endOfOptions = false;
  final extra = <String>[];
  for (final arg in args) {
    if (!endOfOptions && arg == '--') {
      endOfOptions = true;
      continue;
    }
    if (!endOfOptions) {
      final equals = arg.indexOf('=');
      if (equals > 0 && _helpOptions.contains(arg.substring(0, equals))) {
        final value = arg.substring(equals + 1);
        return (
          destination: null,
          error: "argument -h/--help: ignored explicit argument '$value'",
        );
      }
      if (arg.startsWith('-h') || _helpOptions.contains(arg)) {
        return (destination: null, error: null);
      }
      if (arg.startsWith('-') && arg != '-' && !_negativeNumber.hasMatch(arg)) {
        extra.add(arg);
        continue;
      }
    }
    if (destination == null) {
      destination = arg;
    } else {
      extra.add(arg);
    }
  }
  if (destination == null) {
    return (
      destination: null,
      error: 'the following arguments are required: destination',
    );
  }
  if (extra.isNotEmpty) {
    return (
      destination: null,
      error: 'unrecognized arguments: ${extra.join(' ')}',
    );
  }
  return (destination: destination, error: null);
}

void _runStrictStaging(List<String> arguments) {
  final parsed = _destination(arguments.skip(1).toList());
  if (parsed.error case final error?) {
    stderr.writeln(_usage);
    stderr.writeln('$_program: error: $error');
    exitCode = 2;
    return;
  }
  if (parsed.destination case final destination?) {
    try {
      final staged = stageCompanionPackage(
        Directory(arguments.first),
        Directory(destination),
        refuseSymlinks: true,
      );
      stdout.write('${staged.path}${Platform.isWindows ? '\r\n' : '\n'}');
    } on FormatException catch (error) {
      stderr.writeln(error.message);
      exitCode = 1;
    } on FileSystemException catch (error) {
      stderr.writeln(error);
      exitCode = 1;
    }
    return;
  }
  stdout.write(_help);
}

void main(List<String> arguments) {
  if (arguments.isNotEmpty && arguments.first == '--refuse-symlinks') {
    _runStrictStaging(arguments.skip(1).toList());
    return;
  }
  if (arguments.length != 2) {
    stderr.writeln(
      'Usage: dart tool/release/stage_companion_package.dart <source> <new-directory>',
    );
    exitCode = 64;
    return;
  }
  try {
    stageCompanionPackage(Directory(arguments[0]), Directory(arguments[1]));
  } on Object {
    stderr.writeln(
      'Could not stage companion package; no package was published.',
    );
    exitCode = 1;
  }
}
