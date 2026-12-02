import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'bindings.dart';

/// Dart signature of the owner probe.
typedef OpenVinoProbe =
    int Function(
      Pointer<llama_dart_openvino_request>,
      Pointer<llama_dart_openvino_info>,
    );

/// Dart signature of the owner open.
typedef OpenVinoOpen =
    int Function(
      Pointer<llama_dart_openvino_request>,
      Pointer<llama_dart_openvino_info>,
      Pointer<ggml_backend_dev_t>,
    );

typedef _NativeProbe =
    Int32 Function(
      Pointer<llama_dart_openvino_request>,
      Pointer<llama_dart_openvino_info>,
    );
typedef _NativeOpen =
    Int32 Function(
      Pointer<llama_dart_openvino_request>,
      Pointer<llama_dart_openvino_info>,
      Pointer<ggml_backend_dev_t>,
    );

/// Raw diagnostics and optional borrowed device returned by the owner ABI.
typedef OpenVinoCallResult = ({
  int statusCode,
  int npuDriverVersion,
  String openvinoVersion,
  String deviceDescription,
  String detail,
  ggml_backend_dev_t device,
});

/// The optional llama.cpp wrapper ABI for the private OpenVINO device.
final class OpenVinoApi {
  /// Creates the API from the resolved owner functions.
  const OpenVinoApi({
    required OpenVinoProbe probe,
    required OpenVinoOpen open,
    Allocator allocator = calloc,
  }) : _probe = probe,
       _open = open,
       _allocator = allocator;

  final OpenVinoProbe _probe;
  final OpenVinoOpen _open;
  final Allocator _allocator;

  /// Resolves all three symbols and admits exactly the supported ABI.
  static OpenVinoApi? tryResolve({
    Pointer<NativeType> Function(String name)? symbol,
  }) {
    final lookup = symbol ?? _bindingsSymbol;
    try {
      final version = lookup(
        'llama_dart_openvino_api_version',
      ).cast<NativeFunction<Uint32 Function()>>().asFunction<int Function()>();
      if (version() != LLAMA_DART_OPENVINO_API_VERSION) return null;
      return OpenVinoApi(
        probe: lookup('llama_dart_openvino_probe')
            .cast<
              NativeFunction<
                Int32 Function(
                  Pointer<llama_dart_openvino_request>,
                  Pointer<llama_dart_openvino_info>,
                )
              >
            >()
            .asFunction<OpenVinoProbe>(),
        open: lookup('llama_dart_openvino_open')
            .cast<
              NativeFunction<
                Int32 Function(
                  Pointer<llama_dart_openvino_request>,
                  Pointer<llama_dart_openvino_info>,
                  Pointer<ggml_backend_dev_t>,
                )
              >
            >()
            .asFunction<OpenVinoOpen>(),
      );
    } on ArgumentError {
      return null;
    }
  }

  /// Copies the result out of the transient C request and info structs.
  OpenVinoCallResult check({
    required String sidecarDir,
    required String? cacheDir,
    required llama_dart_openvino_device device,
    required bool opening,
  }) => using((arena) {
    final request = arena<llama_dart_openvino_request>();
    request.ref
      ..struct_size = sizeOf<llama_dart_openvino_request>()
      ..device = device.value
      ..sidecar_dir = sidecarDir.toNativeUtf8(allocator: arena).cast<Char>()
      ..cache_dir =
          cacheDir?.toNativeUtf8(allocator: arena).cast<Char>() ?? nullptr
      ..flags = 0;
    final info = arena<llama_dart_openvino_info>();
    info.ref.struct_size = sizeOf<llama_dart_openvino_info>();
    final out = opening ? arena<ggml_backend_dev_t>() : null;
    if (out != null) out.value = nullptr;
    final status = out == null
        ? _probe(request, info)
        : _open(request, info, out);
    return (
      statusCode: status,
      npuDriverVersion: info.ref.npu_driver_version,
      openvinoVersion: _read(info.ref.openvino_version, 64),
      deviceDescription: _read(info.ref.device_description, 256),
      detail: _read(info.ref.detail, 512),
      device: status == 0 ? (out?.value ?? nullptr) : nullptr,
    );
  }, _allocator);

  static String _read(Array<Char> field, int size) {
    final bytes = <int>[];
    for (var i = 0; i < size && field[i] != 0; i++) {
      bytes.add(field[i] & 0xff);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static Pointer<NativeType> _bindingsSymbol(String name) => switch (name) {
    'llama_dart_openvino_api_version' =>
      Native.addressOf<NativeFunction<Uint32 Function()>>(
        llama_dart_openvino_api_version,
      ),
    'llama_dart_openvino_probe' =>
      Native.addressOf<NativeFunction<_NativeProbe>>(llama_dart_openvino_probe),
    'llama_dart_openvino_open' => Native.addressOf<NativeFunction<_NativeOpen>>(
      llama_dart_openvino_open,
    ),
    _ => throw ArgumentError.value(name),
  };
}
