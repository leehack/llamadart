@TestOn('vm')
library;

import 'dart:ffi';

import 'package:llamadart/src/backends/llama_cpp/cuda_driver_probe.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/runtime/llama_cpp_cuda_runtime.dart';
import 'package:test/test.dart';

int _version = 0;
int _versionResult = 0;
int _initResult = 0;
List<(int, int)> _devices = const [];
final List<String> _calls = [];

int _getVersion(Pointer<Int> out) {
  _calls.add('version');
  out.value = _version;
  return _versionResult;
}

int _init(int flags) {
  _calls.add('init');
  return _initResult;
}

int _getCount(Pointer<Int> out) {
  out.value = _devices.length;
  return 0;
}

int _getDevice(Pointer<Int> out, int ordinal) {
  _calls.add('device');
  out.value = 100 + ordinal;
  return 0;
}

int _getAttribute(Pointer<Int> out, int attribute, int device) {
  final (major, minor) = _devices[device - 100];
  out.value = attribute == 75 ? major : minor;
  return attribute == 75 || attribute == 76 ? 0 : 1;
}

final Map<String, Pointer<NativeType>> _symbols = {
  'cuDriverGetVersion': Pointer.fromFunction<Int Function(Pointer<Int>)>(
    _getVersion,
    999,
  ),
  'cuInit': Pointer.fromFunction<Int Function(UnsignedInt)>(_init, 999),
  'cuDeviceGetCount': Pointer.fromFunction<Int Function(Pointer<Int>)>(
    _getCount,
    999,
  ),
  'cuDeviceGet': Pointer.fromFunction<Int Function(Pointer<Int>, Int)>(
    _getDevice,
    999,
  ),
  'cuDeviceGetAttribute':
      Pointer.fromFunction<Int Function(Pointer<Int>, Int, Int)>(
        _getAttribute,
        999,
      ),
};

CudaDriverReport _probe() => probeCudaDriver((name) => _symbols[name]!);

CudaDriverReport _report(int version, List<(int, int)> devices) => (
  driverVersion: version,
  computeCapabilities: [
    for (final (major, minor) in devices) (major: major, minor: minor),
  ],
);

void main() {
  setUp(() {
    _version = 13000;
    _versionResult = 0;
    _initResult = 0;
    _devices = const [(7, 5), (5, 0)];
    _calls.clear();
  });

  group('probeCudaDriver', () {
    test('reads the driver version and each compute capability', () {
      final report = _probe();

      expect(report.driverVersion, 13000);
      expect(report.computeCapabilities, [
        (major: 7, minor: 5),
        (major: 5, minor: 0),
      ]);
      expect(_calls.take(2), ['version', 'init']);
    });

    test('lists no device when the driver cannot initialize', () {
      _initResult = 100;

      final report = _probe();

      expect(report.driverVersion, 13000);
      expect(report.computeCapabilities, isEmpty);
      expect(_calls, isNot(contains('device')));
    });

    test('refuses a driver that does not report its version', () {
      _versionResult = 1;

      expect(_probe, throwsA(isA<LlamaUnsupportedException>()));
    });

    test('refuses a library without the CUDA entry points', () {
      expect(
        () => probeCudaDriver((name) => throw ArgumentError(name)),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    });
  });

  group('requireCudaDriver', () {
    String? check(int version, List<(int, int)> devices) => requireCudaDriver(
      _report(version, devices),
      LlamaCppCudaVariant.cuda12,
    );

    Matcher unsupported(String message) => throwsA(
      isA<LlamaUnsupportedException>().having(
        (error) => error.message,
        'message',
        contains(message),
      ),
    );

    test('accepts a driver for CUDA 12.8 or later', () {
      expect(check(12080, [(7, 5)]), isNull);
      expect(check(13000, [(5, 0)]), isNull);
    });

    test('accepts an older CUDA 12 driver with a diagnostic', () {
      expect(check(12000, [(7, 5)]), contains('12.0'));
      expect(check(12070, [(7, 5)]), contains('12.7'));
    });

    test('refuses a driver older than CUDA 12', () {
      expect(() => check(11080, [(7, 5)]), unsupported('11.8'));
    });

    test('refuses a host without a GPU of compute capability 5.0', () {
      expect(() => check(13000, []), unsupported('compute capability 5.0'));
      expect(() => check(13000, [(3, 5)]), unsupported('3.5'));
      expect(check(13000, [(3, 5), (5, 0)]), isNull);
    });
  });
}
