import 'dart:ffi';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import '../../hook/android_probe_elf.dart';

typedef _Entry = ({
  String path,
  String file,
  int start,
  int? length,
  String packaging,
});

/// Discovers installed Android libraries without asking the linker to load them.
final class AndroidSetupLibraryInventory {
  /// Resolves the app installation from its mapped APKs and process name.
  AndroidSetupLibraryInventory(
    String? maps,
    Abi abi, {
    String? processName,
    String? appDirectory,
  }) {
    final layout = switch (abi) {
      Abi.androidArm64 => (apk: 'arm64-v8a', extracted: 'arm64'),
      Abi.androidX64 => (apk: 'x86_64', extracted: 'x86_64'),
      _ => null,
    };
    if (layout == null) return;
    final root =
        appDirectory ?? androidMappedAppDirectory(maps ?? '', processName);
    if (root == null) return;
    final native = Directory(p.join(root, 'lib', layout.extracted));
    if (native.existsSync()) {
      try {
        for (final file
            in native.listSync(followLinks: false).whereType<File>()) {
          final name = p.basename(file.path);
          _add(name, (
            path: file.path,
            file: file.path,
            start: 0,
            length: null,
            packaging: 'extracted_jnilibs',
          ));
        }
      } on FileSystemException {
        // An unreadable extracted directory leaves library presence unknown.
      }
    }
    try {
      for (final apk in Directory(
        root,
      ).listSync(followLinks: false).whereType<File>()) {
        if (apk.path.endsWith('.apk')) _readApk(apk.path, 'lib/${layout.apk}/');
      }
    } on FileSystemException {
      // APK discovery is best effort. An unknown path is never cold-opened.
    }
  }

  final _entries = <String, _Entry>{};
  final _ambiguous = <String>{};

  void _add(String name, _Entry entry) {
    if (!RegExp(r'^lib[A-Za-z0-9_.+-]+\.so$').hasMatch(name)) return;
    final existing = _entries[name];
    if (existing == null || entry.packaging == 'extracted_jnilibs') {
      _entries[name] = entry;
    } else if (existing.packaging != 'extracted_jnilibs') {
      _ambiguous.add(name);
    }
  }

  void _readApk(String file, String prefix) {
    final input = InputFileStream(file);
    try {
      final zip = ZipDirectory()..read(input);
      for (final entry in zip.fileHeaders) {
        if (!entry.filename.startsWith(prefix)) continue;
        final name = entry.filename.substring(prefix.length);
        final path = '$file!/${entry.filename}';
        // Compressed entries establish packaging only. They cannot be checked
        // or opened at an ELF offset inside the APK.
        int? length;
        var start = 0;
        if (entry.compressionMethod == 0 &&
            entry.generalPurposeBitFlag & 1 == 0) {
          final local = input.subset(
            position: entry.localHeaderOffset,
            length: 30,
          );
          if (local.readUint32() != 0x04034b50) continue;
          local.setPosition(26);
          start =
              entry.localHeaderOffset +
              30 +
              local.readUint16() +
              local.readUint16();
          length = entry.uncompressedSize;
        }
        _add(name, (
          path: path,
          file: file,
          start: start,
          length: length,
          packaging: 'apk_backed',
        ));
      }
    } on FormatException {
      // Bad package metadata cannot admit a cold probe.
    } on RangeError {
      // Bad package offsets cannot admit a cold probe.
    } finally {
      input.closeSync();
    }
  }

  /// Returns a pathname only when the object's whole app dependency closure is safe.
  String? coldPath(String name) {
    if (!isAndroidProbeClosureUnloadable(name, (dependency) {
      if (_ambiguous.contains(dependency)) return null;
      final entry = _entries[dependency];
      if (entry == null ||
          (entry.packaging == 'apk_backed' && entry.length == null)) {
        return null;
      }
      return readAndroidProbeElf(
        entry.file,
        start: entry.start,
        length: entry.length,
      );
    })) {
      return null;
    }
    return _entries[name]?.path;
  }

  /// Packaging observed from the app files, even if a load is unchecked.
  String? packaging(String name) => _entries[name]?.packaging;
}

/// Resolves the current app even if instrumentation maps a second app's APK.
String? androidMappedAppDirectory(String maps, String? processName) {
  final roots = {
    for (final match in RegExp(
      r' (/data/app/[^\n!]*?)/[^/\n]+\.apk(?:!/[^\n]*)?(?: \(deleted\))?$',
      multiLine: true,
    ).allMatches(maps))
      match[1]!,
  };
  final package = processName?.split('\u0000').first.split(':').first;
  if (package != null && RegExp(r'^[a-zA-Z0-9_.]+$').hasMatch(package)) {
    final matching = roots.where((root) {
      final name = p.posix.basename(root);
      return name == package || name.startsWith('$package-');
    }).toList();
    if (matching.length == 1) return matching.single;
    return null;
  }
  return roots.length == 1 ? roots.single : null;
}
