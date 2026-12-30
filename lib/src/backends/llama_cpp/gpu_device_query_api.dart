import 'dart:ffi';

import 'bindings.dart';

typedef _CountNative = Int32 Function();
typedef _InfoNative =
    Int32 Function(Int32, Pointer<llama_dart_gpu_device_info>);

/// Guarded copy-out queries from an admitted llama.cpp runtime.
final class LlamaCppGpuDeviceApi {
  const LlamaCppGpuDeviceApi._(this.deviceCount, this._deviceInfo);

  /// Resolves the optional queries as a pair before either can run.
  static LlamaCppGpuDeviceApi? tryResolve(
    Pointer<NativeType> Function(String) symbol,
  ) {
    try {
      return LlamaCppGpuDeviceApi._(
        symbol(
          'llama_dart_gpu_device_count',
        ).cast<NativeFunction<_CountNative>>().asFunction(),
        symbol(
          'llama_dart_gpu_device_get_info',
        ).cast<NativeFunction<_InfoNative>>().asFunction(),
      );
    } on ArgumentError {
      return null;
    }
  }

  /// Returns the GPU count or a negative `llama_dart_gpu_status`.
  final int Function() deviceCount;
  final int Function(int, Pointer<llama_dart_gpu_device_info>) _deviceInfo;

  /// Copies a device's facts into [out] and returns its query status.
  int deviceInfo(int index, Pointer<llama_dart_gpu_device_info> out) {
    out.ref.struct_size = sizeOf<llama_dart_gpu_device_info>();
    return _deviceInfo(index, out);
  }
}
