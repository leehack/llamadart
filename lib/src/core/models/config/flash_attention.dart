/// Selects llama.cpp's `flash_attn_type`. Required when [KvCacheType] is
/// not [KvCacheType.f16] — llama.cpp refuses non-F16 KV cache without it.
enum FlashAttention {
  /// Use the backend default. Native CPU contexts use off with an F16 KV
  /// cache. A quantized K or V cache enables flash attention.
  auto,

  /// Force on.
  enabled,

  /// Force off.
  disabled,
}
