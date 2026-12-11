import 'dart:ffi';

import 'bindings.dart';

const _wrapperAsset = 'package:llamadart/llamadart_wrapper';

typedef _VersionNative = Uint32 Function();
typedef _SetNative =
    Int32 Function(
      Pointer<llama_context>,
      Pointer<llama_dart_control_vector>,
      Size,
      Int32,
      Int32,
    );
typedef _Set =
    int Function(
      Pointer<llama_context>,
      Pointer<llama_dart_control_vector>,
      int,
      int,
      int,
    );

/// The result of `llama_dart_set_control_vectors`, as documented by
/// llamadart-native's `src/llama_dart_wrapper.h`.
enum ControlVectorStatus {
  /// The files replaced the context's control vector.
  ok(0),

  /// Nothing was applied; the context keeps what it had and stays usable.
  rejected(-1),

  /// The apply step failed: the context is only fit to be freed.
  contextUnusable(-2);

  const ControlVectorStatus(this.value);

  /// The value the wrapper returns.
  final int value;

  /// The status the wrapper returned as [value], or [contextUnusable] for a
  /// value this release does not know.
  static ControlVectorStatus fromValue(int value) {
    for (final status in values) {
      if (status.value == value) return status;
    }
    return contextUnusable;
  }
}

/// The optional control-vector call of llamadart-native.
///
/// A runtime must export both functions and report [minimumVersion]. Releases
/// before [minimumNativeRelease] can export the call alone, and theirs logs
/// the caller's file path.
final class ControlVectorApi {
  /// Creates an API from a resolved function.
  const ControlVectorApi({required this.set});

  /// The oldest `llamadart-native` release this package calls.
  static const String minimumNativeRelease = 'v1.1.1-4';

  /// The version `llama_dart_control_vector_api_version` reports from
  /// [minimumNativeRelease].
  static const int minimumVersion = 1;

  /// Resolves the functions from the loaded runtime, or returns `null` when
  /// the runtime lacks them.
  ///
  /// [isWindows] selects the asset the functions are bound to. [symbol]
  /// replaces the lookup: it returns the address of the function exported
  /// under a name, and throws [ArgumentError] when there is none.
  static ControlVectorApi? tryResolve({
    bool isWindows = false,
    Pointer<NativeType> Function(String name)? symbol,
  }) {
    final resolve =
        symbol ?? (isWindows ? _wrapperAssetSymbol : _bindingsSymbol);
    try {
      final version = resolve(
        'llama_dart_control_vector_api_version',
      ).cast<NativeFunction<_VersionNative>>().asFunction<int Function()>();
      final set = resolve(
        'llama_dart_set_control_vectors',
      ).cast<NativeFunction<_SetNative>>().asFunction<_Set>();
      if (version() < minimumVersion) return null;
      return ControlVectorApi(set: set);
    } on ArgumentError {
      return null;
    }
  }

  /// `llama_dart_set_control_vectors`: replaces the context's control vector
  /// with the sum of `count` files over the 1-based layer range, where a bound
  /// of 0 means the default and `count` 0 removes it.
  ///
  /// A call in flight for exit teardown. Returns the raw status.
  final int Function(
    Pointer<llama_context> context,
    Pointer<llama_dart_control_vector> vectors,
    int count,
    int layerStart,
    int layerEnd,
  )
  set;
}

Pointer<NativeType> _bindingsSymbol(String name) => switch (name) {
  'llama_dart_control_vector_api_version' =>
    Native.addressOf<NativeFunction<_VersionNative>>(
      llama_dart_control_vector_api_version,
    ),
  'llama_dart_set_control_vectors' =>
    Native.addressOf<NativeFunction<_SetNative>>(
      llama_dart_set_control_vectors,
    ),
  _ => throw ArgumentError.value(name, 'name', 'not bound'),
};

Pointer<NativeType> _wrapperAssetSymbol(String name) => switch (name) {
  'llama_dart_control_vector_api_version' =>
    Native.addressOf<NativeFunction<_VersionNative>>(_wrapperVersion),
  'llama_dart_set_control_vectors' =>
    Native.addressOf<NativeFunction<_SetNative>>(_wrapperSet),
  _ => throw ArgumentError.value(name, 'name', 'not bound'),
};

@Native<_VersionNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_control_vector_api_version',
)
external int _wrapperVersion();

@Native<_SetNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_set_control_vectors',
)
external int _wrapperSet(
  Pointer<llama_context> context,
  Pointer<llama_dart_control_vector> vectors,
  int count,
  int layerStart,
  int layerEnd,
);
