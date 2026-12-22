#include "c_api_v1_client.c"

#include <errno.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

static int child_gate = -1;
static pid_t child = -1;

static void hold_child_before_exec(void) {
  failure_hook = NULL;
  int gate[2];
  if (socketpair(AF_UNIX, SOCK_STREAM, 0, gate) != 0) return;
  child = fork();
  if (child == 0) {
    close(gate[1]);
    char signal;
    while (read(gate[0], &signal, 1) == -1 && errno == EINTR) {}
    _exit(0);
  }
  close(gate[0]);
  if (child == -1) {
    close(gate[1]);
    return;
  }
  child_gate = gate[1];
}

void fixture_fork_on_failure(void) { failure_hook = hold_child_before_exec; }
int fixture_child_before_exec(void) { return child > 0; }

int fixture_release_child(void) {
  failure_hook = NULL;
  if (child < 0) return 0;
  shutdown(child_gate, SHUT_WR);
  close(child_gate);
  pid_t reaped;
  do {
    reaped = waitpid(child, NULL, 0);
  } while (reaped == -1 && errno == EINTR);
  child = -1;
  // Dart's process-exit thread can reap an unregistered child first.
  return reaped >= 0 || errno == ECHILD ? 0 : errno;
}

#ifndef NPU_ABI
#define NPU_ABI 1
#endif

static int preflights, preflights_with_settings, observations, live_turns;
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
int fixture_npu_preflights_with_settings(void) {
  return preflights_with_settings;
}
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

static int npu_preflight(const void *settings, void **engine, int32_t *c,
                         int32_t *s) {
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

int litert_lm_native_npu_preflight(const void *settings, void **engine,
                                 int32_t *c, int32_t *s) {
  ++preflights;
  return npu_preflight(settings, engine, c, s);
}

#ifdef NPU_RESOLVED_SETTINGS_ABI
typedef struct {
  uint32_t struct_size, flags, metadata_present_mask, metadata_value_mask;
  uint32_t explicit_override_mask, explicit_value_mask, resolved_mask, reserved;
} resolved_settings;

static resolved_settings settings_result;

void fixture_npu_resolved_settings(uint32_t flags, uint32_t meta_p,
                                   uint32_t meta_v, uint32_t exp_p,
                                   uint32_t exp_v, uint32_t resolved) {
  settings_result = (resolved_settings){sizeof(resolved_settings), flags, meta_p,
                                        meta_v, exp_p, exp_v, resolved, 0};
}

#ifndef OMIT_NPU_SETTINGS_VERSION
int32_t litert_lm_native_npu_resolved_settings_abi_version(void) {
  return NPU_RESOLVED_SETTINGS_ABI;
}
#endif

#ifndef OMIT_NPU_SETTINGS_SIZE
uint32_t litert_lm_native_npu_resolved_settings_struct_size(void) {
#ifdef NPU_RESOLVED_SETTINGS_SIZE
  return NPU_RESOLVED_SETTINGS_SIZE;
#else
  return sizeof(resolved_settings);
#endif
}
#endif

#ifndef OMIT_NPU_PREFLIGHT_WITH_SETTINGS
int litert_lm_native_npu_preflight_with_settings(const void *settings,
                                                void **engine, int32_t *c,
                                                int32_t *s,
                                                resolved_settings *out) {
  ++preflights_with_settings;
  if (!out || out->struct_size != sizeof(*out)) {
    *engine = NULL;
    *c = 4;
    *s = 0;
    return 3;
  }
  const int status = npu_preflight(settings, engine, c, s);
  *out = settings_result;
  out->struct_size = sizeof(*out);
  return status;
}
#endif
#endif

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
