import 'dart:io';

import 'system_memory_reader.dart';

/// Reads `/proc/meminfo` on Android and Linux.
SystemMemory? readSystemMemory() {
  if (!Platform.isAndroid && !Platform.isLinux) {
    return null;
  }
  try {
    return parseProcMeminfo(File('/proc/meminfo').readAsStringSync());
  } on FileSystemException {
    return null;
  }
}
