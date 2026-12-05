import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'litert_lm_runtime_client_contract.dart';

/// Version 1 wire layout used by the owner bridge's optional usage ABI.
final class NativeLiteRtLmUsage extends Struct {
  /// Buffer size the caller supplies before reading usage.
  @Uint32()
  external int structSize;

  /// Availability bits for this turn and its cached prompt tokens.
  @Uint32()
  external int flags;

  /// Tokens prefilled during this turn, including any initial preface.
  @Int64()
  external int promptTokens;

  /// Sampled tokens after native stop and rollback accounting.
  @Int64()
  external int completionTokens;

  /// Cache reuse count if the bridge supplied it.
  @Int64()
  external int cachedPromptTokens;
}

const _version = 'litert_lm_native_usage_abi_version';
const _size = 'litert_lm_native_usage_struct_size';
const _getter = 'stream_proxy_get_usage';
const _usageSize = 32;
const _available = 1;
const _cachedPromptTokensAvailable = 2;

/// Probes every required export before admitting the by-reference ABI.
LiteRtLmTurnUsage? Function(Pointer<Void>)? liteRtLmUsageReader(
  DynamicLibrary library,
) {
  if (!library.providesSymbol(_version) ||
      !library.providesSymbol(_size) ||
      !library.providesSymbol(_getter) ||
      library.lookupFunction<Int32 Function(), int Function()>(_version)() !=
          1 ||
      sizeOf<NativeLiteRtLmUsage>() != _usageSize ||
      library.lookupFunction<Uint32 Function(), int Function()>(_size)() !=
          _usageSize) {
    return null;
  }
  final read = library
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<NativeLiteRtLmUsage>),
        int Function(Pointer<Void>, Pointer<NativeLiteRtLmUsage>)
      >(_getter);
  return (proxy) {
    final buffer = calloc<NativeLiteRtLmUsage>();
    try {
      final usage = buffer.ref;
      usage.structSize = _usageSize;
      if (read(proxy, buffer) != 1 ||
          (usage.flags & _available) == 0 ||
          usage.promptTokens < 0 ||
          usage.completionTokens < 0) {
        return null;
      }
      return (
        promptTokens: usage.promptTokens,
        completionTokens: usage.completionTokens,
        cachedPromptTokens:
            (usage.flags & _cachedPromptTokensAvailable) != 0 &&
                usage.cachedPromptTokens >= 0
            ? usage.cachedPromptTokens
            : null,
      );
    } finally {
      calloc.free(buffer);
    }
  };
}
