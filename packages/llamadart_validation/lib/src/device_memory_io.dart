import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

({int? memoryBytes, int? pageSizeBytes}) validationDeviceMemory() {
  if (Platform.isWindows) {
    try {
      return _windowsMemory();
    } on ArgumentError {
      return (memoryBytes: null, pageSizeBytes: null);
    }
  }
  final darwin = Platform.isIOS || Platform.isMacOS;
  final proc = Platform.isAndroid || Platform.isLinux;
  if (!darwin && !proc) return (memoryBytes: null, pageSizeBytes: null);
  return (
    memoryBytes: _positive(darwin ? _appleMemory : _procMemory),
    pageSizeBytes: _positive(_posixPageSize),
  );
}

int? _positive(int? Function() read) {
  try {
    final value = read();
    return value != null && value > 0 ? value : null;
  } on ArgumentError {
    return null;
  } on FileSystemException {
    return null;
  }
}

int _posixPageSize() => DynamicLibrary.process()
    .lookupFunction<Int Function(), int Function()>('getpagesize')();

int? _procMemory() {
  final line = RegExp(
    r'^MemTotal:[ \t]+([0-9]+) kB$',
    multiLine: true,
  ).firstMatch(File('/proc/meminfo').readAsStringSync());
  return line == null ? null : int.parse(line.group(1)!) * 1024;
}

int? _appleMemory() {
  final sysctl = DynamicLibrary.process()
      .lookupFunction<
        Int Function(
          Pointer<Utf8>,
          Pointer<Uint64>,
          Pointer<Size>,
          Pointer<Void>,
          Size,
        ),
        int Function(
          Pointer<Utf8>,
          Pointer<Uint64>,
          Pointer<Size>,
          Pointer<Void>,
          int,
        )
      >('sysctlbyname');
  return using((arena) {
    final value = arena<Uint64>();
    final size = arena<Size>()..value = sizeOf<Uint64>();
    final status = sysctl(
      'hw.memsize'.toNativeUtf8(allocator: arena),
      value,
      size,
      nullptr,
      0,
    );
    return status == 0 && size.value == sizeOf<Uint64>() ? value.value : null;
  });
}

({int? memoryBytes, int? pageSizeBytes}) _windowsMemory() {
  final getInfo = DynamicLibrary.open('psapi.dll')
      .lookupFunction<
        Int32 Function(Pointer<_PerformanceInformation>, Uint32),
        int Function(Pointer<_PerformanceInformation>, int)
      >('GetPerformanceInfo');
  return using((arena) {
    final info = arena<_PerformanceInformation>();
    final size = sizeOf<_PerformanceInformation>();
    info.ref.size = size;
    if (getInfo(info, size) == 0 || info.ref.pageSize == 0) {
      return (memoryBytes: null, pageSizeBytes: null);
    }
    return (
      memoryBytes: info.ref.physicalTotal == 0
          ? null
          : info.ref.physicalTotal * info.ref.pageSize,
      pageSizeBytes: info.ref.pageSize,
    );
  });
}

final class _PerformanceInformation extends Struct {
  @Uint32()
  external int size;
  @Size()
  external int commitTotal;
  @Size()
  external int commitLimit;
  @Size()
  external int commitPeak;
  @Size()
  external int physicalTotal;
  @Size()
  external int physicalAvailable;
  @Size()
  external int systemCache;
  @Size()
  external int kernelTotal;
  @Size()
  external int kernelPaged;
  @Size()
  external int kernelNonpaged;
  @Size()
  external int pageSize;
  @Uint32()
  external int handleCount;
  @Uint32()
  external int processCount;
  @Uint32()
  external int threadCount;
}
