#ifdef REUSE_ENGINE_ADDRESS
#define litert_lm_engine_create fixture_base_engine_create
#define litert_lm_engine_delete fixture_base_engine_delete
#endif
#include "c_api_v1_client.c"

#ifdef REUSE_ENGINE_ADDRESS
#undef litert_lm_engine_create
#undef litert_lm_engine_delete

// Use one address for both engine lifetimes so stale memo entries collide.
int litert_lm_engine_create(void *settings, void **out) {
  static int engine;
  assert(settings);
  *out = &engine;
  ++live;
  return 0;
}

void litert_lm_engine_delete(void *engine) {
  assert(engine);
  --live;
}
#endif

#ifndef TOOL_CONSTRAINT_PROBE_ABI
#define TOOL_CONSTRAINT_PROBE_ABI 1
#endif

static int probe_status = 0;
static int processor_unsupported = 0;
static int probe_count = 0;
static int set_tool_choice_count = 0;
static void *last_probe_engine = NULL;
static char last_probe_tools[8192];
static char last_probe_tool_choice[1024];
static char last_optional_args_tool_choice[1024];

void fixture_set_tool_constraint_probe_status(int status_code) {
  probe_status = status_code;
}

void fixture_set_tool_constraint_processor_unsupported(int value) {
  processor_unsupported = value;
}

void fixture_reset_tool_constraint_probe(void) {
  processor_unsupported = 0;
  probe_status = 0;
  probe_count = 0;
  set_tool_choice_count = 0;
  last_probe_engine = NULL;
  last_probe_tools[0] = 0;
  last_probe_tool_choice[0] = 0;
  last_optional_args_tool_choice[0] = 0;
}

int fixture_tool_constraint_probe_count(void) { return probe_count; }
int fixture_set_tool_choice_count(void) { return set_tool_choice_count; }
intptr_t fixture_tool_constraint_last_engine(void) {
  return (intptr_t)last_probe_engine;
}
const char *fixture_tool_constraint_last_tools(void) {
  return last_probe_tools;
}
const char *fixture_tool_constraint_last_tool_choice(void) {
  return last_probe_tool_choice;
}
const char *fixture_last_optional_args_tool_choice(void) {
  return last_optional_args_tool_choice;
}

#ifndef OMIT_TOOL_CONSTRAINT_PROBE_ABI
int32_t litert_lm_native_tool_constraint_probe_abi_version(void) {
  return TOOL_CONSTRAINT_PROBE_ABI;
}
#endif

#ifndef OMIT_TOOL_CONSTRAINT_PROBE_FN
int litert_lm_native_probe_tool_call_constraint(
    void *engine,
    const char *tools_json,
    const char *tool_choice_json) {
  probe_count++;
  last_probe_engine = engine;
  snprintf(
      last_probe_tools,
      sizeof last_probe_tools,
      "%s",
      tools_json ? tools_json : "(null)");
  snprintf(
      last_probe_tool_choice,
      sizeof last_probe_tool_choice,
      "%s",
      tool_choice_json ? tool_choice_json : "(null)");
  if (processor_unsupported) {
    snprintf(last_error, sizeof last_error, "%s",
             "UNIMPLEMENTED: CreateConstraint is not implemented.");
  } else if (probe_status != 0) {
    snprintf(
        last_error,
        sizeof last_error,
        "probe status %d /secret/model/path/fail",
        probe_status);
  }
  return probe_status;
}
#endif

#ifndef OMIT_OPTIONAL_ARGS_SET_TOOL_CHOICE
int litert_lm_conversation_optional_args_set_tool_choice(
    void *args,
    const char *tool_choice_json) {
  assert(args);
  if (status(97)) return 13;
  set_tool_choice_count++;
  snprintf(
      last_optional_args_tool_choice,
      sizeof last_optional_args_tool_choice,
      "%s",
      tool_choice_json ? tool_choice_json : "(null)");
  return 0;
}
#endif
