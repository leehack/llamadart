import 'dart:ffi';

import 'package:ffi/ffi.dart';

import '../../core/exceptions.dart';
import '../../core/runtime/llama_cpp_cuda_runtime.dart';

/// What the NVIDIA driver reports.
typedef CudaDriverReport = ({
  /// The newest CUDA version the driver runs: 12080 is 12.8.
  int driverVersion,
  List<({int major, int minor})> computeCapabilities,
});

const int _computeCapabilityMajor = 75;
const int _computeCapabilityMinor = 76;

/// Reads the driver through [lookup], which resolves a symbol of `nvcuda.dll`
/// and throws [ArgumentError] when it is missing.
CudaDriverReport probeCudaDriver(
  Pointer<NativeType> Function(String symbol) lookup,
) {
  Pointer<NativeFunction<T>> symbol<T extends Function>(String name) =>
      lookup(name).cast<NativeFunction<T>>();
  try {
    final getVersion = symbol<Int Function(Pointer<Int>)>(
      'cuDriverGetVersion',
    ).asFunction<int Function(Pointer<Int>)>();
    final init = symbol<Int Function(UnsignedInt)>(
      'cuInit',
    ).asFunction<int Function(int)>();
    final getCount = symbol<Int Function(Pointer<Int>)>(
      'cuDeviceGetCount',
    ).asFunction<int Function(Pointer<Int>)>();
    final getDevice = symbol<Int Function(Pointer<Int>, Int)>(
      'cuDeviceGet',
    ).asFunction<int Function(Pointer<Int>, int)>();
    final getAttribute = symbol<Int Function(Pointer<Int>, Int, Int)>(
      'cuDeviceGetAttribute',
    ).asFunction<int Function(Pointer<Int>, int, int)>();

    return using((arena) {
      final out = arena<Int>();
      if (getVersion(out) != 0) {
        throw LlamaUnsupportedException(
          'The NVIDIA driver does not report its CUDA version.',
        );
      }
      final driverVersion = out.value;
      final capabilities = <({int major, int minor})>[];
      // cuInit fails on a host without a usable GPU.
      if (init(0) == 0 && getCount(out) == 0) {
        final count = out.value;
        final device = arena<Int>();
        for (var index = 0; index < count; index++) {
          if (getDevice(device, index) != 0) continue;
          if (getAttribute(out, _computeCapabilityMajor, device.value) != 0) {
            continue;
          }
          final major = out.value;
          if (getAttribute(out, _computeCapabilityMinor, device.value) != 0) {
            continue;
          }
          capabilities.add((major: major, minor: out.value));
        }
      }
      return (driverVersion: driverVersion, computeCapabilities: capabilities);
    });
  } on ArgumentError {
    throw LlamaUnsupportedException(
      'nvcuda.dll lacks the CUDA driver entry points. Update the NVIDIA driver.',
    );
  }
}

/// Throws [LlamaUnsupportedException] when [report] cannot run [variant], and
/// returns a diagnostic for a driver older than the toolkit that built it.
String? requireCudaDriver(
  CudaDriverReport report,
  LlamaCppCudaVariant variant,
) {
  final (:minimum, :built, :capability) = switch (variant) {
    LlamaCppCudaVariant.cuda12 => (minimum: 12000, built: 12080, capability: 5),
  };
  String name(int version) => '${version ~/ 1000}.${version % 1000 ~/ 10}';
  final driver = report.driverVersion;
  if (driver < minimum) {
    throw LlamaUnsupportedException(
      'The NVIDIA driver supports CUDA ${name(driver)}; the ${variant.name} '
      'runtime needs CUDA ${name(minimum)} or later. Update the driver.',
    );
  }
  if (!report.computeCapabilities.any((gpu) => gpu.major >= capability)) {
    final found = report.computeCapabilities
        .map((gpu) => '${gpu.major}.${gpu.minor}')
        .join(', ');
    throw LlamaUnsupportedException(
      'The ${variant.name} runtime needs an NVIDIA GPU with compute capability '
      '$capability.0 or later; the driver reports '
      '${found.isEmpty ? 'no usable GPU' : found}.',
    );
  }
  return driver < built
      ? 'The NVIDIA driver supports CUDA ${name(driver)} and the runtime was '
            'built with CUDA ${name(built)}; update the driver if loading or '
            'generation fails.'
      : null;
}
