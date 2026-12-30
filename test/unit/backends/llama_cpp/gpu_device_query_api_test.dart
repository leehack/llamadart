@TestOn('vm')
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/gpu_device_query_api.dart';
import 'package:test/test.dart';

const _countExport = 'llama_dart_gpu_device_count';
const _infoExport = 'llama_dart_gpu_device_get_info';

void main() {
  late List<int> calls;
  late int countStatus;
  late int infoStatus;
  late int callerSize;
  late NativeCallable<Int32 Function()> count;
  late NativeCallable<
    Int32 Function(Int32, Pointer<llama_dart_gpu_device_info>)
  >
  info;

  setUp(() {
    calls = [];
    countStatus = 1;
    infoStatus = 0;
    count = NativeCallable<Int32 Function()>.isolateLocal(() {
      calls.add(-1);
      return countStatus;
    }, exceptionalReturn: -5);
    info =
        NativeCallable<
          Int32 Function(Int32, Pointer<llama_dart_gpu_device_info>)
        >.isolateLocal((int index, Pointer<llama_dart_gpu_device_info> out) {
          calls.add(index);
          callerSize = out.ref.struct_size;
          if (callerSize != 344 || index < 0 || index >= countStatus) return -3;
          return infoStatus;
        }, exceptionalReturn: -5);
    addTearDown(count.close);
    addTearDown(info.close);
  });

  LlamaCppGpuDeviceApi? resolve({String? missing}) =>
      LlamaCppGpuDeviceApi.tryResolve((symbol) {
        if (symbol == missing) throw ArgumentError('missing export');
        return switch (symbol) {
          _countExport => count.nativeFunction,
          _infoExport => info.nativeFunction,
          _ => throw StateError('Unexpected export $symbol'),
        };
      });

  test('resolves both exports before making any native call', () {
    expect(resolve(missing: _countExport), isNull);
    expect(resolve(missing: _infoExport), isNull);
    expect(resolve(), isNotNull);
    expect(calls, isEmpty);
  });

  test('passes the exact ABI size and index for each info query', () {
    final api = resolve()!;
    expect(api.deviceCount(), 1);
    using((arena) {
      final out = arena<llama_dart_gpu_device_info>();
      expect(api.deviceInfo(0, out), 0);
      expect(callerSize, sizeOf<llama_dart_gpu_device_info>());
      expect(callerSize, 344);
      expect(api.deviceInfo(1, out), -3);
      expect(api.deviceInfo(-1, out), -3);
    });
    expect(calls, [-1, 0, 1, -1]);
  });

  test('preserves the signed results of both native calls', () {
    final api = resolve()!;
    using((arena) {
      final out = arena<llama_dart_gpu_device_info>();
      for (final status in llama_dart_gpu_status.values) {
        infoStatus = status.value;
        expect(api.deviceInfo(0, out), status.value);
      }
      for (final status in llama_dart_gpu_status.values) {
        countStatus = status.value;
        expect(api.deviceCount(), status.value);
      }
    });
  });
}
