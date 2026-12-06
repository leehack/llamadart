// The legacy service fixture, recording the tools JSON it is configured with.
#include <stdio.h>

#include "c_api_legacy_service.c"

static char recorded_tools[1024];

void litert_lm_conversation_config_set_tools(void *config, const char *tools) {
  snprintf(recorded_tools, sizeof recorded_tools, "%s", tools);
}

const char *fixture_recorded_tools(void) { return recorded_tools; }

void litert_lm_session_config_set_sampler_params(void *config, void *sampler) {}
