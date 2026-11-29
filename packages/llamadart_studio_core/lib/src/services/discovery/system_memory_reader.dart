import 'package:meta/meta.dart';

import 'system_memory_reader_stub.dart'
    if (dart.library.io) 'system_memory_reader_io.dart'
    as impl;

/// Host RAM in bytes as the OS reports it.
@immutable
class SystemMemory {
  /// Creates a [SystemMemory].
  const SystemMemory({required this.totalBytes, required this.availableBytes});

  /// Physical memory (`MemTotal`).
  final int totalBytes;

  /// Memory the kernel can hand out without swapping (`MemAvailable`), or `0`
  /// when the OS does not report it.
  final int availableBytes;
}

/// Reads current host memory, or `null` when the platform does not expose it.
typedef SystemMemoryReader = SystemMemory? Function();

/// Parses `/proc/meminfo` text, or returns `null` without a `MemTotal` line.
SystemMemory? parseProcMeminfo(String contents) {
  int? kibOf(String key) {
    final match = RegExp(
      '^$key:\\s+(\\d+)\\s*kB',
      multiLine: true,
    ).firstMatch(contents);
    final value = match == null ? null : int.tryParse(match.group(1)!);
    return value == null ? null : value * 1024;
  }

  final total = kibOf('MemTotal');
  if (total == null || total <= 0) {
    return null;
  }
  return SystemMemory(
    totalBytes: total,
    availableBytes: kibOf('MemAvailable') ?? 0,
  );
}

/// Reads `/proc/meminfo` on Android and Linux; `null` elsewhere (iOS, macOS,
/// Windows and Web expose no equivalent without native calls).
SystemMemory? readSystemMemory() => impl.readSystemMemory();
