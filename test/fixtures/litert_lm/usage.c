#include <stdint.h>

#ifndef USAGE_ABI
#define USAGE_ABI 1
#endif
#ifndef USAGE_SIZE
#define USAGE_SIZE 32
#endif

typedef struct {
  uint32_t struct_size, flags;
  int64_t prompt_tokens, completion_tokens, cached_prompt_tokens;
} usage;
_Static_assert(sizeof(usage) == 32, "version 1 usage wire size");

static int usage_mode, usage_reads;
void fixture_usage_mode(int mode) { usage_mode = mode; }
int fixture_usage_reads(void) { return usage_reads; }
int32_t litert_lm_native_usage_abi_version(void) { return USAGE_ABI; }
uint32_t litert_lm_native_usage_struct_size(void) { return USAGE_SIZE; }

#ifndef OMIT_USAGE_GETTER
int32_t stream_proxy_get_usage(const void *data, usage *out) {
#ifdef LITERT_V1_CONVERSATION_FIXTURE
  assert(data && data == receiver_data && proxies > 0 && drained && !active);
  assert(((const proxy *)data)->final_seen);
#else
  (void)data;
#endif
  ++usage_reads;
  if (!out || out->struct_size != sizeof(*out)) return 0;
  out->flags = usage_mode == 1 ? 0 : usage_mode == 4 ? 3 : 1;
  out->prompt_tokens = usage_mode == 2 ? -1 : 27;
  out->completion_tokens = usage_mode == 5 ? -1 : usage_mode == 6 ? 0 : 3;
  out->cached_prompt_tokens = usage_mode == 4 ? 7 : -1;
  return usage_mode == 3 ? 0 : 1;
}
#endif
