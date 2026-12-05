import 'dart:io';

import 'stage_companion_package.dart' as companion;

const _exclusions = {
  ...companion.companionStagingExclusions,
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

/// Copies Genkit's package inputs outside ancestor pubignore rules.
///
/// Validate the source before creating the destination. Pub applies the
/// package's own ignore rules to the standalone copy at publication time.
Directory stageGenkitPackage(Directory source, Directory destination) {
  final root = _canonicalPath(_absolutePath(source.path), {});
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

  final files = <(File, String)>[];
  void collect(Directory directory, String prefix) {
    for (final entity in directory.listSync(followLinks: false)) {
      final name = entity.path.split(_separator).last;
      if (_exclusions.contains(name)) continue;
      final relative = '$prefix$name';
      if (entity is Link) {
        throw FormatException('Package contains a symlink: $relative');
      }
      if (entity is Directory) {
        collect(entity, '$relative$_separator');
      } else if (FileSystemEntity.typeSync(entity.path, followLinks: false) ==
              FileSystemEntityType.file &&
          !_excludedSuffixes.any(name.endsWith)) {
        files.add((File(entity.path), relative));
      }
    }
  }

  final package = Directory(root);
  if (package.existsSync()) collect(package, '');
  for (final name in _requiredFiles) {
    if (!File(_child(root, name)).existsSync()) {
      throw FormatException('Missing package file: $name');
    }
  }

  final staged = Directory(target);
  staged.parent.createSync(recursive: true);
  // Directory.createSync is idempotent. Reserve this destination so two
  // staging invocations cannot both populate it.
  final reservation = File('$target.stage-lock')..createSync(exclusive: true);
  try {
    if (_exists(target)) {
      throw const FormatException(
        'Destination already exists; choose a new directory',
      );
    }
    staged.createSync();
    for (final (File source, String relative) in files) {
      final copy = File(_child(target, relative));
      copy.parent.createSync(recursive: true);
      source.copySync(copy.path);
    }
  } finally {
    reservation.deleteSync();
  }
  return staged;
}

const _program = 'stage_genkit_package.dart';
const _usage = 'usage: $_program [-h] destination';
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

void main(List<String> args) {
  final parsed = _destination(args);
  if (parsed.error case final error?) {
    stderr.writeln(_usage);
    stderr.writeln('$_program: error: $error');
    exitCode = 2;
    return;
  }
  if (parsed.destination case final destination?) {
    try {
      final script = File.fromUri(Platform.script).resolveSymbolicLinksSync();
      final root = File(script).parent.parent.parent.path;
      final source = Directory(
        _child(_child(root, 'packages'), 'genkit_llamadart'),
      );
      final staged = stageGenkitPackage(source, Directory(destination));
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
