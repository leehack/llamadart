import 'dart:ffi';

import 'bindings.dart';

const _wrapperAsset = 'package:llamadart/llamadart_wrapper';
const _versionSymbol = 'llama_dart_image_token_budget_api_version';
const _probeSymbol = 'llama_dart_mtmd_supports_image_token_budget';

typedef _VersionNative = Uint32 Function();
typedef _SupportsNative = Int32 Function(Pointer<Char>, Int32, Int32);
typedef _Supports = int Function(Pointer<Char>, int, int);

/// What the native GGUF probe reports about the requested resize budget.
enum ImageTokenBudgetStatus {
  /// The probe could not read or check the projector metadata.
  error(-1),

  /// The projector does not apply the requested bounds.
  unsupported(0),

  /// The probe accepted the requested bounds.
  supported(1),

  /// The projector uses the bounds but rejects the requested values.
  outOfRange(2);

  const ImageTokenBudgetStatus(this.value);

  /// The value returned by the native probe.
  final int value;

  /// Decodes a native [value], treating unknown statuses as [error].
  static ImageTokenBudgetStatus fromValue(int value) => switch (value) {
    0 => unsupported,
    1 => supported,
    2 => outOfRange,
    _ => error,
  };
}

/// An optional native probe with path-safe GGUF metadata reads.
final class ImageTokenBudgetApi {
  /// Creates an API from the resolved probe function.
  const ImageTokenBudgetApi({required this.supports});

  /// The first release whose probe does not log the projector path argument.
  static const String minimumNativeRelease = 'v1.1.1-4';

  /// The first API version with path-safe probing.
  static const int minimumVersion = 1;

  /// Explains the capability and exports required by the runtime.
  static const String unsupportedReason =
      'The loaded native runtime does not support path-safe GGUF projector '
      'image-token budgets. They require $_versionSymbol at API version '
      '$minimumVersion or later and $_probeSymbol from llamadart-native '
      '$minimumNativeRelease or later.';

  /// Resolves both exports. [symbol] throws [ArgumentError] for a missing name.
  static ImageTokenBudgetApi? tryResolve({
    bool isWindows = false,
    Pointer<NativeType> Function(String name)? symbol,
  }) {
    final resolve =
        symbol ?? (isWindows ? _wrapperAssetSymbol : _bindingsSymbol);
    try {
      final version = resolve(
        _versionSymbol,
      ).cast<NativeFunction<_VersionNative>>().asFunction<int Function()>();
      if (version() < minimumVersion) return null;
      final supports = resolve(
        _probeSymbol,
      ).cast<NativeFunction<_SupportsNative>>().asFunction<_Supports>();
      return ImageTokenBudgetApi(supports: supports);
    } on ArgumentError {
      return null;
    }
  }

  /// Checks a projector's GGUF metadata. Zero requests the default bound.
  final int Function(Pointer<Char> path, int min, int max) supports;
}

Pointer<NativeType> _bindingsSymbol(String name) => switch (name) {
  _versionSymbol => Native.addressOf<NativeFunction<_VersionNative>>(
    llama_dart_image_token_budget_api_version,
  ),
  _probeSymbol => Native.addressOf<NativeFunction<_SupportsNative>>(
    llama_dart_mtmd_supports_image_token_budget,
  ),
  _ => throw ArgumentError.value(name, 'name', 'not bound'),
};

Pointer<NativeType> _wrapperAssetSymbol(String name) => switch (name) {
  _versionSymbol => Native.addressOf<NativeFunction<_VersionNative>>(
    _wrapperVersion,
  ),
  _probeSymbol => Native.addressOf<NativeFunction<_SupportsNative>>(
    _wrapperSupports,
  ),
  _ => throw ArgumentError.value(name, 'name', 'not bound'),
};

@Native<_VersionNative>(assetId: _wrapperAsset, symbol: _versionSymbol)
external int _wrapperVersion();

@Native<_SupportsNative>(assetId: _wrapperAsset, symbol: _probeSymbol)
external int _wrapperSupports(Pointer<Char> path, int min, int max);
