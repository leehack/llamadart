import 'dart:io';

const _studioPackages = {'llamadart_studio', 'llamadart_studio_core'};

/// Returns root SDK format targets in traversal order.
List<String> formatTargets(Directory root) {
  final targets = <String>[];
  for (final entity in _entries(root)) {
    final name = _name(entity);
    if (name.startsWith('.')) continue;
    if (name == 'packages' && Directory(entity.path).existsSync()) {
      for (final package in _entries(Directory(entity.path))) {
        final packageName = _name(package);
        if (!packageName.startsWith('.') &&
            !_studioPackages.contains(packageName) &&
            _isDartTarget(package)) {
          targets.add('packages${Platform.pathSeparator}$packageName');
        }
      }
    } else if (_isDartTarget(entity)) {
      targets.add(name);
    }
  }
  return targets;
}

String _name(FileSystemEntity entity) =>
    entity.path.split(Platform.pathSeparator).last;

List<FileSystemEntity> _entries(Directory directory) =>
    directory.listSync(followLinks: false)..sort((left, right) {
      final a = _name(left);
      final b = _name(right);
      return Platform.isWindows
          ? a.toLowerCase().compareTo(b.toLowerCase())
          : a.compareTo(b);
    });

bool _isDartTarget(FileSystemEntity entity) =>
    entity.path.endsWith('.dart') || Directory(entity.path).existsSync();

Future<void> main() async {
  try {
    final script = File.fromUri(Platform.script).resolveSymbolicLinksSync();
    final root = File(script).parent.parent.parent;
    final process = await Process.start(
      'dart',
      [
        'format',
        '--output=none',
        '--set-exit-if-changed',
        ...formatTargets(root),
      ],
      workingDirectory: root.path,
      mode: ProcessStartMode.inheritStdio,
    );
    exitCode = await process.exitCode;
  } on ProcessException catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  } on FileSystemException catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  }
}
