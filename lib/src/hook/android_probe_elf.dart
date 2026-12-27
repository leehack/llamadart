import 'dart:io';
import 'dart:typed_data';

/// Dynamic-linker facts needed before opening an Android library for diagnostics.
typedef AndroidProbeElf = ({bool unloadable, List<String> needed});

/// Reads the dynamic table of a 64-bit Android shared object, possibly stored
/// inside an APK. An unsupported or incomplete table supplies no admission.
AndroidProbeElf? readAndroidProbeElf(
  String file, {
  int start = 0,
  int? length,
}) {
  try {
    final input = File(file).openSync();
    try {
      final size = length ?? input.lengthSync();
      ByteData read(int offset, int count) {
        if (offset < 0 || count < 0 || offset > size - count) {
          throw const FormatException('ELF read outside the object');
        }
        input.setPositionSync(start + offset);
        final bytes = input.readSync(count);
        if (bytes.length != count) {
          throw const FormatException('Incomplete ELF table');
        }
        return ByteData.sublistView(bytes);
      }

      const le = Endian.little;
      final elf = read(0, 64);
      if (elf.getUint32(0, Endian.big) != 0x7f454c46 ||
          elf.getUint8(4) != 2 ||
          elf.getUint8(5) != 1 ||
          elf.getUint16(16, le) != 3) {
        return null;
      }
      final entrySize = elf.getUint16(54, le);
      final count = elf.getUint16(56, le);
      if (entrySize != 56 || count == 0 || count > 128) return null;
      final phdr = elf.getUint64(32, le);
      final loads = <({int offset, int address, int size})>[];
      int? dynamicOffset;
      var dynamicSize = 0;
      for (var i = 0; i < count; i++) {
        final segment = read(phdr + i * entrySize, entrySize);
        final offset = segment.getUint64(8, le);
        final size = segment.getUint64(32, le);
        switch (segment.getUint32(0, le)) {
          case 1: // PT_LOAD
            loads.add((
              offset: offset,
              address: segment.getUint64(16, le),
              size: size,
            ));
          case 2: // PT_DYNAMIC
            if (dynamicOffset != null) return null;
            dynamicOffset = offset;
            dynamicSize = size;
        }
      }
      if (dynamicOffset == null || dynamicSize < 16 || dynamicSize > 65536) {
        return null;
      }
      final table = read(dynamicOffset, dynamicSize);
      final needed = <int>[];
      int? stringsAddress;
      int? stringsSize;
      var unloadable = true;
      var ended = false;
      for (var i = 0; i <= table.lengthInBytes - 16; i += 16) {
        final tag = table.getInt64(i, le);
        final value = table.getUint64(i + 8, le);
        if (tag == 0) {
          ended = true;
          break;
        }
        switch (tag) {
          case 1: // DT_NEEDED
            needed.add(value);
          case 5: // DT_STRTAB
            stringsAddress = value;
          case 10: // DT_STRSZ
            stringsSize = value;
          case 30: // DT_FLAGS / DF_STATIC_TLS
            unloadable &= value & 0x10 == 0;
          case 0x6ffffffb: // DT_FLAGS_1 / DF_1_GLOBAL, DF_1_NODELETE
            unloadable &= value & 0xa == 0;
          case 0x7ffffffd || 0x7fffffff: // DT_AUXILIARY, DT_FILTER
            return null;
        }
      }
      if (!ended) return null;
      if (needed.isEmpty) return (unloadable: unloadable, needed: const []);
      if (stringsAddress == null || stringsSize == null) return null;
      for (final load in loads) {
        final relative = stringsAddress - load.address;
        if (relative < 0 || relative > load.size - stringsSize) continue;
        final names = <String>[];
        for (final index in needed) {
          if (index < 0 || index >= stringsSize) return null;
          final remaining = stringsSize - index;
          final bytes = read(
            load.offset + relative + index,
            remaining < 256 ? remaining : 256,
          ).buffer.asUint8List();
          final end = bytes.indexOf(0);
          if (end <= 0) return null;
          final name = String.fromCharCodes(bytes.take(end));
          if (!RegExp(r'^lib[A-Za-z0-9_.+-]+\.so$').hasMatch(name)) return null;
          names.add(name);
        }
        return (unloadable: unloadable, needed: names);
      }
      return null;
    } finally {
      input.closeSync();
    }
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

/// Checks all app-supplied dependencies before a cold probe can open [name].
bool isAndroidProbeClosureUnloadable(
  String name,
  AndroidProbeElf? Function(String name) read,
) {
  final pending = [name];
  final visited = <String>{};
  // These bionic libraries are already required by the Flutter process.
  const platform = {
    'libc.so',
    'libdl.so',
    'libm.so',
    'liblog.so',
    'libandroid.so',
  };
  while (pending.isNotEmpty) {
    final name = pending.removeLast();
    if (!visited.add(name)) continue;
    final elf = read(name);
    if (elf == null || !elf.unloadable) return false;
    pending.addAll(
      elf.needed.where((dependency) => !platform.contains(dependency)),
    );
  }
  return true;
}

/// Fails the build hook when a pinned Android artifact becomes unsafe to probe.
void verifyAndroidProbeLibraries(Map<String, String> files) {
  final elf = <String, AndroidProbeElf?>{};
  for (final name in files.keys) {
    if (name != 'libllamadart.so' &&
        name != 'libstable-diffusion.so' &&
        !RegExp(r'^libggml-cpu(?:-[^/]+)?\.so$').hasMatch(name)) {
      continue;
    }
    if (!isAndroidProbeClosureUnloadable(name, (dependency) {
      return elf.putIfAbsent(dependency, () {
        final file = files[dependency];
        return file == null ? null : readAndroidProbeElf(file);
      });
    })) {
      throw StateError(
        'Android diagnostic probe $name has an unsafe or unverified ELF dependency closure.',
      );
    }
  }
}
