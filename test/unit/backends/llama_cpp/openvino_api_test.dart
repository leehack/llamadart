@TestOn('vm')
library;

import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:llamadart/src/backends/llama_cpp/openvino_api.dart';
import 'package:test/test.dart';

import '../../../support/recording_allocator.dart';

int _version = 1;
int _apiVersion() => _version;

int _probe(
  Pointer<llama_dart_openvino_request> request,
  Pointer<llama_dart_openvino_info> info,
) => 0;

int _open(
  Pointer<llama_dart_openvino_request> request,
  Pointer<llama_dart_openvino_info> info,
  Pointer<ggml_backend_dev_t> out,
) => 0;

void main() {
  final symbols = <String, Pointer<NativeType>>{
    'llama_dart_openvino_api_version': Pointer.fromFunction<Uint32 Function()>(
      _apiVersion,
      0,
    ),
    'llama_dart_openvino_probe':
        Pointer.fromFunction<
          Int32 Function(
            Pointer<llama_dart_openvino_request>,
            Pointer<llama_dart_openvino_info>,
          )
        >(_probe, 0),
    'llama_dart_openvino_open':
        Pointer.fromFunction<
          Int32 Function(
            Pointer<llama_dart_openvino_request>,
            Pointer<llama_dart_openvino_info>,
            Pointer<ggml_backend_dev_t>,
          )
        >(_open, 0),
  };
  test('requires all three symbols and exactly the supported ABI', () {
    Pointer<NativeType> lookup(String name) => symbols[name]!;
    _version = 1;
    expect(OpenVinoApi.tryResolve(symbol: lookup), isNotNull);
    for (final missing in symbols.keys) {
      expect(
        OpenVinoApi.tryResolve(
          symbol: (name) {
            if (name == missing) throw ArgumentError(name);
            return lookup(name);
          },
        ),
        isNull,
        reason: missing,
      );
    }
    _version = 2;
    expect(OpenVinoApi.tryResolve(symbol: lookup), isNull);
  });

  test(
    'marshals sized requests, bounds text, and releases every allocation',
    () {
      final allocator = RecordingAllocator();
      final device = Pointer<ggml_backend_device>.fromAddress(42);
      var status = 0;

      int probe(
        Pointer<llama_dart_openvino_request> request,
        Pointer<llama_dart_openvino_info> info,
      ) {
        expect(request.ref.struct_size, sizeOf<llama_dart_openvino_request>());
        expect(info.ref.struct_size, sizeOf<llama_dart_openvino_info>());
        expect(request.ref.flags, 0);
        expect(request.ref.device, 1);
        expect(request.ref.sidecar_dir.cast<Utf8>().toDartString(), '/bundle');
        for (var i = 0; i < 64; i++) {
          info.ref.openvino_version[i] = 65;
        }
        info.ref.device_description[0] = -1;
        info.ref.device_description[1] = 0;
        info.ref.npu_driver_version = 1729;
        return status;
      }

      final api = OpenVinoApi(
        allocator: allocator,
        probe: (request, info) {
          expect(request.ref.cache_dir, nullptr);
          return probe(request, info);
        },
        open: (request, info, out) {
          expect(request.ref.cache_dir.cast<Utf8>().toDartString(), '/cache');
          expect(out.value, nullptr);
          out.value = device;
          return probe(request, info);
        },
      );
      OpenVinoCallResult check({required bool opening}) => api.check(
        sidecarDir: '/bundle',
        cacheDir: opening ? '/cache' : null,
        device: llama_dart_openvino_device.LLAMA_DART_OPENVINO_DEVICE_NPU,
        opening: opening,
      );
      final result = check(opening: false);
      expect(result.openvinoVersion, 'A' * 64);
      expect(result.deviceDescription, '\uFFFD');
      expect(result.npuDriverVersion, 1729);
      expect(result.device, nullptr);
      expect(check(opening: true).device, device);
      status = 8;
      expect(check(opening: true).device, nullptr);
      allocator.expectAllFreed();

      final failing = OpenVinoApi(
        allocator: allocator,
        probe: (_, _) => throw StateError('probe'),
        open: (_, _, _) => throw StateError('open'),
      );
      expect(
        () => failing.check(
          sidecarDir: '/bundle',
          cacheDir: '/cache',
          opening: true,
          device: llama_dart_openvino_device.LLAMA_DART_OPENVINO_DEVICE_NPU,
        ),
        throwsStateError,
      );
      allocator.expectAllFreed();
    },
  );
}
