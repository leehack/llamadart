#include "c_api_v1_client.c"

#ifndef NPU_ABI
#define NPU_ABI 1
#endif

static int preflights, observations, live_turns;
static int32_t compatibility = 1, settlement = 1, turn_result = 1;
static int preflight_status;
static int progress_reads, terminal_reads;
static int32_t participating;
static const void *progress_turn;

void fixture_npu_preflight(int32_t c, int32_t s, int status) {
  compatibility = c;
  settlement = s;
  preflight_status = status;
}

void fixture_npu_turn_result(int32_t result) { turn_result = result; }
void fixture_npu_participating(int32_t value) { participating = value; }
int fixture_npu_preflights(void) { return preflights; }
int fixture_npu_observations(void) { return observations; }
int fixture_npu_live_turns(void) { return live_turns; }
int fixture_npu_progress_reads(void) { return progress_reads; }
int fixture_npu_terminal_reads(void) { return terminal_reads; }
void fixture_npu_stream_error(void) {
  assert(active);
  borrowed_chunk chunk = {.error = "fixture stream failure", .final = true};
  receiver(receiver_data, &chunk);
}

int32_t litert_lm_native_npu_abi_version(void) { return NPU_ABI; }

int litert_lm_native_npu_preflight(const void *settings, void **engine,
                                 int32_t *c, int32_t *s) {
  ++preflights;
  assert(!strcmp(settings_text[1], "npu"));
  const int status = litert_lm_engine_create((void *)settings, engine);
  if (status != 0) {
    snprintf(last_error, sizeof last_error,
             "cannot open %s from %s using %s "
             "(https://user:secret@example.test/model?token=private)",
             settings_text[0], settings_text[4], settings_text[5]);
  }
  *c = compatibility;
  *s = settlement;
  return preflight_status ? preflight_status : status;
}

void *litert_lm_native_npu_turn_create(void) {
  int *turn = calloc(1, sizeof *turn);
  ++live_turns;
  return turn;
}

int litert_lm_native_npu_send(void *turn, void *conversation,
                            const char *message, const char *context,
                            const void *options, void **response) {
  abort();  // All Dart conversation sends use the streaming entry point.
}

int litert_lm_native_npu_send_stream(void *turn, void *conversation,
                                   const char *message, const char *context,
                                   const void *options,
                                   chunk_callback callback, void *data) {
  assert(!*(int *)turn);
  *(int *)turn = 1;
  progress_turn = turn;
  participating = 0;
  ++observations;
  return litert_lm_conversation_send_message_stream(
      conversation, message, context, options, callback, data);
}

#ifndef OMIT_NPU_READ
int32_t litert_lm_native_npu_turn_read(const void *turn) {
  assert(*(const int *)turn && drained && !active);
  ++terminal_reads;
  return turn_result;
}
#endif

#if defined(NPU_PROGRESS_ABI) && !defined(OMIT_NPU_PROGRESS_VERSION)
int32_t litert_lm_native_npu_turn_progress_abi_version(void) {
  return NPU_PROGRESS_ABI;
}
#endif

#if defined(NPU_PROGRESS_ABI) && !defined(OMIT_NPU_PARTICIPATING)
int32_t litert_lm_native_npu_turn_participating(const void *turn) {
  assert(turn && turn == progress_turn && live_turns == 1 && active);
  ++progress_reads;
  return participating;
}
#endif

void litert_lm_native_npu_turn_delete(void **turn) {
  assert(!active);
  if (*turn) {
    --live_turns;
    progress_turn = NULL;
    free(*turn);
    *turn = NULL;
  }
}
