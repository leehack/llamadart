import 'dart:ffi';

import 'bindings.dart';

const _wrapperAsset = 'package:llamadart/llamadart_wrapper';

typedef _VersionNative = Uint32 Function();
typedef _AttachNative = Int32 Function(Pointer<llama_context>, Uint32);

/// The result of `llama_dart_context_attach_threadpool`, as documented by
/// llamadart-native's `src/llama_dart_wrapper.h`.
enum ContextThreadpoolStatus {
  /// The pools are attached, or already were.
  attached(1),

  /// The CPU backend exports no ggml threadpool functions; the context keeps
  /// ggml's per-compute pool.
  unavailable(0),

  /// The context is not tracked, `poll` is out of range, a pool could not be
  /// created or teardown has begun; the context is unchanged.
  failed(-1);

  const ContextThreadpoolStatus(this.value);

  /// The value the wrapper returns.
  final int value;

  /// The status the wrapper returned as [value], or [failed] for a value this
  /// release does not know.
  static ContextThreadpoolStatus fromValue(int value) {
    for (final status in values) {
      if (status.value == value) return status;
    }
    return failed;
  }
}

/// The optional persistent CPU threadpool of llamadart-native, resolved as one
/// unit.
///
/// Without it ggml starts and joins a pool of worker threads for every graph
/// compute, and on some kernels (Android on Tensor G6) the fresh workers pile
/// onto one core and CPU generation falls to a few tokens per second.
/// [attach] gives a context pools that live as long as it does. The wrapper
/// owns them: they are freed after the context by its exit free, owner
/// release and exit teardown, so a caller never frees them.
///
/// A runtime that exports neither function, exports only one or reports a
/// version below [minimumVersion] resolves to `null`, and its contexts keep
/// the per-compute pool.
final class ContextThreadpoolApi {
  /// Creates an API from a resolved function.
  const ContextThreadpoolApi({required this.attachThreadpool});

  /// The oldest `llamadart-native` release that exports the functions.
  static const String minimumNativeRelease = 'v1.1.0-2';

  /// The version `llama_dart_threadpool_api_version` reports from
  /// [minimumNativeRelease].
  static const int minimumVersion = 1;

  /// ggml's polling level for the pools, in `[0, 100]`.
  static const int poll = 50;

  /// Resolves the functions from the loaded runtime, or returns `null` when
  /// the runtime lacks them.
  ///
  /// [isWindows] selects the asset the functions are bound to. [symbol]
  /// replaces the lookup: it returns the address of the function exported
  /// under a name, and throws [ArgumentError] when there is none.
  static ContextThreadpoolApi? tryResolve({
    bool isWindows = false,
    Pointer<NativeType> Function(String name)? symbol,
  }) {
    final resolve =
        symbol ?? (isWindows ? _wrapperAssetSymbol : _bindingsSymbol);
    try {
      final version = resolve(
        'llama_dart_threadpool_api_version',
      ).cast<NativeFunction<_VersionNative>>().asFunction<int Function()>();
      final attach = resolve(
        'llama_dart_context_attach_threadpool',
      ).cast<NativeFunction<_AttachNative>>().asFunction<_Attach>();
      if (version() < minimumVersion) return null;
      return ContextThreadpoolApi(attachThreadpool: attach);
    } on ArgumentError {
      return null;
    }
  }

  /// `llama_dart_context_attach_threadpool`: sizes pools from the thread
  /// counts the context was created with and attaches them.
  ///
  /// A call in flight for exit teardown. Returns the raw status.
  final int Function(Pointer<llama_context> context, int poll) attachThreadpool;
}

typedef _Attach = int Function(Pointer<llama_context>, int);

Pointer<NativeType> _bindingsSymbol(String name) => switch (name) {
  'llama_dart_threadpool_api_version' =>
    Native.addressOf<NativeFunction<_VersionNative>>(
      llama_dart_threadpool_api_version,
    ),
  'llama_dart_context_attach_threadpool' =>
    Native.addressOf<NativeFunction<_AttachNative>>(
      llama_dart_context_attach_threadpool,
    ),
  _ => throw ArgumentError.value(name, 'name', 'not bound'),
};

Pointer<NativeType> _wrapperAssetSymbol(String name) => switch (name) {
  'llama_dart_threadpool_api_version' =>
    Native.addressOf<NativeFunction<_VersionNative>>(_wrapperVersion),
  'llama_dart_context_attach_threadpool' =>
    Native.addressOf<NativeFunction<_AttachNative>>(_wrapperAttach),
  _ => throw ArgumentError.value(name, 'name', 'not bound'),
};

@Native<_VersionNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_threadpool_api_version',
)
external int _wrapperVersion();

@Native<_AttachNative>(
  assetId: _wrapperAsset,
  symbol: 'llama_dart_context_attach_threadpool',
)
external int _wrapperAttach(Pointer<llama_context> context, int poll);
