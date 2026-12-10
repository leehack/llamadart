import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

const _inventoryMarker = 'FINE: Creating .tar.gz stream containing:\n';
final _lineBreak = RegExp(r'\r\n|[\n\r\x0b\x0c\x1c-\x1e\x85\u2028\u2029]');
const _inventoryRequired = ['pubspec.yaml', 'lib/llamadart.dart'];
const _required = [
  ..._inventoryRequired,
  'hook/build.dart',
  'example/basic_app/pubspec.yaml',
  'example/basic_app/bin/llamadart_litert_embedding_example.dart',
];
const _checkoutOnly = [
  'packages/llamadart_validation/',
  'example/chat_app/',
  'packages/genkit_llamadart/',
  'packages/llamadart_model_store/',
  'packages/llamadart_studio_core/',
  'packages/llamadart_studio/',
];

/// Reads the pinned SDK's verbose archive inventory, in archive order.
List<String> archiveFiles(String output, Directory root) {
  if (_inventoryMarker.allMatches(output).length != 1) {
    throw const FormatException(
      'pub did not report exactly one archive inventory',
    );
  }
  final canonicalRoot = root.resolveSymbolicLinksSync();
  final rootParts = p.split(canonicalRoot);
  final files = <String>{};
  final inventory = output.substring(
    output.indexOf(_inventoryMarker) + _inventoryMarker.length,
  );
  for (final line in inventory.split(_lineBreak)) {
    if (!line.startsWith('    | ')) break;
    final rawPath = line.substring(6);
    final sourceParts = p.split(rawPath)..removeWhere((part) => part == '.');
    final source = p.joinAll(sourceParts);
    if (!p.isAbsolute(source) || p.isRootRelative(source)) {
      throw const FormatException('pub reported a non-absolute archive path');
    }
    if (source.contains('\x00')) {
      throw const FormatException('archive source contains a null byte');
    }
    final resolved = _resolveSource(source, {});
    if (!p.equals(canonicalRoot, resolved) &&
        !p.isWithin(canonicalRoot, resolved)) {
      throw const FormatException('archive source escapes the package root');
    }
    final rootSpelling = p.joinAll(sourceParts.take(rootParts.length));
    final matchesRoot = p.equals(rootSpelling, canonicalRoot);
    if (Platform.isMacOS &&
        !matchesRoot &&
        rootSpelling.toLowerCase() == canonicalRoot.toLowerCase() &&
        !Link(rootSpelling).existsSync()) {
      throw const FormatException('archive source escapes the package root');
    }
    final type = FileSystemEntity.typeSync(source);
    if (type == FileSystemEntityType.directory) continue;
    if (type != FileSystemEntityType.file) {
      throw const FormatException('archive source is not a file');
    }
    // POSIX pathlib keeps exactly two leading slashes as a distinct anchor.
    final doubleSlashAnchor =
        !Platform.isWindows &&
        rawPath.startsWith('//') &&
        !rawPath.startsWith('///');
    if (sourceParts.length <= rootParts.length ||
        !matchesRoot ||
        doubleSlashAnchor) {
      throw const FormatException(
        'archive source is outside the root spelling',
      );
    }
    final relative = sourceParts.skip(rootParts.length).join('/');
    if (!files.add(relative)) {
      throw const FormatException('duplicate archive file');
    }
  }
  if (!files.containsAll(_inventoryRequired)) {
    throw const FormatException('incomplete pub archive inventory');
  }
  return files.toList();
}

String _resolveSource(String path, Set<String> links) {
  try {
    return File(path).resolveSymbolicLinksSync();
  } on FileSystemException {
    // An absent file can still escape via a symlink or an existing ancestor.
    final parent = p.dirname(path);
    if (parent == path) return path;
    final candidate = p.join(_resolveSource(parent, links), p.basename(path));
    final link = Link(candidate);
    if (!link.existsSync()) return p.normalize(candidate);
    if (!links.add(candidate)) {
      throw const FormatException('archive source is not a file');
    }
    try {
      return _resolveSource(
        p.join(p.dirname(candidate), link.targetSync()),
        links,
      );
    } finally {
      links.remove(candidate);
    }
  }
}

/// Reports checkout-only entries and absent example/runtime files.
List<String> archiveErrors(List<String> files) => [
  for (final prefix in _checkoutOnly)
    if (files.any((path) => path.startsWith(prefix)))
      'checkout-only files included: $prefix',
  for (final path in files)
    if (path.startsWith('test/') &&
        (path.toLowerCase().endsWith('.wav') ||
            path.toLowerCase().endsWith('.flac')))
      'checkout-only test audio included: $path',
  for (final required in _required)
    if (!files.contains(required))
      'required packaged example/runtime file missing: $required',
];

typedef ArchiveCommand =
    Future<ProcessResult> Function(
      String executable,
      List<String> arguments,
      Directory workingDirectory,
    );

/// Validates pub's selection and resolves consumers from that exact file set.
Future<String> checkCoreArchive(
  Directory root, {
  String dart = 'dart',
  ArchiveCommand? run,
  Duration commandTimeout = const Duration(minutes: 5),
}) async {
  final runCommand =
      run ??
      (executable, arguments, cwd) =>
          _run(executable, arguments, cwd, commandTimeout);
  final canonicalRoot = Directory(root.resolveSymbolicLinksSync());
  final published = await runCommand(dart, [
    'pub',
    '--verbose',
    'publish',
    '--dry-run',
  ], canonicalRoot);
  final output = _newlines(published.stdout as String);
  final errors = _newlines(published.stderr as String);
  if (published.exitCode != 0) {
    throw FormatException(
      'pub dry-run failed (exit ${published.exitCode})\n'
      'stdout (tail):\n${_tail(output)}\nstderr (tail):\n${_tail(errors)}',
    );
  }
  final files = archiveFiles(output + errors, canonicalRoot);
  final archiveIssues = archiveErrors(files);
  if (archiveIssues.isNotEmpty) {
    throw FormatException(archiveIssues.join('; '));
  }

  final scratch = await Directory.systemTemp.createTemp(
    'llamadart-pub-consumer-',
  );
  try {
    var work = scratch.path;
    // Leave enough room for lexical parent segments in pub's selected paths
    // while keeping every copy inside the directory owned by this invocation.
    var parentDepth = 0;
    for (final path in files) {
      final depth = p
          .split(p.normalize(path))
          .takeWhile((part) => part == '..')
          .length;
      if (depth > parentDepth) parentDepth = depth;
    }
    for (var depth = 0; depth < parentDepth; depth++) {
      work = p.join(work, 'stage');
    }
    final package = Directory(p.join(work, 'package'));
    for (final path in files) {
      final target = File(p.normalize(p.join(package.path, path)));
      await target.parent.create(recursive: true);
      await File(p.join(canonicalRoot.path, path)).copy(target.path);
    }

    final consumer = Directory(p.join(work, 'consumer'));
    await consumer.create();
    await File(p.join(consumer.path, 'pubspec.yaml')).writeAsString(
      'name: llamadart_archive_consumer\npublish_to: none\n'
      'environment:\n  sdk: ">=3.10.7 <4.0.0"\n'
      'dependencies:\n  llamadart:\n    path: ../package\n',
    );
    await File(p.join(consumer.path, 'main.dart')).writeAsString(
      "import 'package:llamadart/llamadart.dart';\n"
      "void main() { print(const LlamaTextContent('Archive consumer')); }\n",
    );

    final example = Directory(p.join(package.path, 'example', 'basic_app'));
    for (final (cwd, arguments) in [
      (consumer, ['pub', 'get']),
      (consumer, ['analyze', 'main.dart']),
      (example, ['pub', 'get']),
      (example, ['analyze', 'bin']),
    ]) {
      final result = await runCommand(dart, arguments, cwd);
      if (result.exitCode != 0) {
        throw FormatException(
          'extracted-package consumer failed: dart ${arguments.join(' ')}\n'
          '${_newlines(result.stdout as String)}'
          '${_newlines(result.stderr as String)}',
        );
      }
    }
  } finally {
    await scratch.delete(recursive: true);
  }

  return 'Core pub dry-run passed; ${files.length} files staged; fresh consumer '
      'and packaged basic example resolved and analyzed without checkout-only '
      'packages.';
}

String _newlines(String text) =>
    text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

String _tail(String output) {
  const limit = 16 * 1024;
  if (output.length <= limit) return output;
  final runes = output.runes.toList();
  if (runes.length <= limit) return output;
  return String.fromCharCodes(runes.skip(runes.length - limit));
}

Future<ProcessResult> _run(
  String executable,
  List<String> arguments,
  Directory workingDirectory,
  Duration timeLimit,
) async {
  final process = await Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory.path,
  );
  unawaited(process.stdin.close());
  var exited = false;
  final exit = process.exitCode.then((code) {
    exited = true;
    return code;
  });
  final output = [StringBuffer(), StringBuffer()];
  final streams = [process.stdout, process.stderr];
  final subscriptions = [
    for (var i = 0; i < streams.length; i++)
      streams[i].transform(utf8.decoder).listen(output[i].write),
  ];
  try {
    final results = await Future.wait([
      exit,
      for (final subscription in subscriptions) subscription.asFuture<void>(),
    ], eagerError: true).timeout(timeLimit);
    return ProcessResult(
      process.pid,
      results.first as int,
      output[0].toString(),
      output[1].toString(),
    );
  } on TimeoutException {
    throw FormatException(
      'dart ${arguments.join(' ')} timed out after ${timeLimit.inSeconds} seconds',
    );
  } finally {
    if (!exited && process.kill(ProcessSignal.sigkill)) await exit;
    await Future.wait([
      for (final subscription in subscriptions) subscription.cancel(),
    ]);
  }
}

const _usage =
    'usage: dart tool/release/check_core_archive.dart '
    '[-h] [--root ROOT] [--dart DART]';

final _negativeNumber = RegExp(r'^-(?:\d+|\d*\.\d+)$');

Future<void> main(List<String> arguments) async {
  String? rootPath;
  var dart = 'dart';
  const options = ['--help', '--root', '--dart'];
  final unknown = <String>[];
  try {
    for (var i = 0; i < arguments.length; i++) {
      final argument = arguments[i];
      if (argument == '--') {
        unknown.addAll(arguments.skip(i));
        break;
      }
      final equal = argument.indexOf('=');
      final flag = equal < 0 ? argument : argument.substring(0, equal);
      final option = options
          .where((name) => flag.startsWith('--') && name.startsWith(flag))
          .singleOrNull;
      if (argument.startsWith('-h') || option == '--help') {
        if (equal >= 0 && (flag == '-h' || option == '--help')) {
          throw FormatException('unexpected value for $flag');
        }
        stdout.writeln(
          "$_usage\n\nValidate pub's selected files and resolve consumers from "
          'that exact file set.\nNo publication, model download or native build '
          'is performed. Run after workspace preparation from a clean '
          "checkout, with CI's pinned Dart SDK on PATH.\n\n"
          'options:\n  -h, --help   show this help message and exit\n'
          '  --root ROOT\n  --dart DART',
        );
        return;
      }
      if (option == null) {
        unknown.add(argument);
        continue;
      }
      if (equal < 0 &&
          (i + 1 == arguments.length ||
              !_isOptionValue(arguments[i + 1], options))) {
        throw FormatException('argument $option: expected one argument');
      }
      final value = equal >= 0 ? argument.substring(equal + 1) : arguments[++i];
      if (option == '--root') {
        rootPath = value.isEmpty ? '.' : value;
      } else {
        dart = value;
      }
    }
    if (unknown.isNotEmpty) {
      throw FormatException('unrecognized arguments: ${unknown.join(' ')}');
    }
  } on FormatException catch (error) {
    stderr.writeln('$_usage\n${error.message}');
    exitCode = 2;
    return;
  }
  try {
    stdout.writeln(
      await checkCoreArchive(Directory(rootPath ?? _scriptRoot()), dart: dart),
    );
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 1;
  } on IOException catch (error) {
    stderr.writeln('Core pub archive check failed: $error');
    exitCode = 1;
  }
}

bool _isOptionValue(String value, List<String> options) {
  if (!value.startsWith('-') ||
      value == '-' ||
      _negativeNumber.hasMatch(value)) {
    return true;
  }
  // argparse treats a token containing a space as positional unless its
  // spelling first matches an option.
  final flag = value.split('=').first;
  return value.contains(' ') &&
      !value.startsWith('-h') &&
      !options.any((name) => name.startsWith(flag));
}

String _scriptRoot() {
  final script = File.fromUri(Platform.script).resolveSymbolicLinksSync();
  return p.dirname(p.dirname(p.dirname(script)));
}
