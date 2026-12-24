#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#ifndef PROBE_ABI
#define PROBE_ABI 1
#endif

__attribute__((constructor)) static void startup(void) {
  fprintf(stdout, "PRIVATE_DIAGNOSTIC_TOKEN /Users/private-user/key\n");
  fprintf(stderr, "PRIVATE_DIAGNOSTIC_TOKEN https://private.invalid/?token=SECRET\n");
  fflush(stdout);
  fflush(stderr);
#if defined(PROBE_ABORT)
  abort();
#elif defined(PROBE_HANG)
  const char *marker = getenv("PROBE_SIGNAL_MARKER");
  if (marker) {
    FILE *file = fopen(marker, "w");
    if (file) {
      fprintf(file, "%d", getpid());
      fclose(file);
    }
  }
  sleep(60);
#endif
}

void llama_model_default_params(void) {}
void llama_model_load_from_file(void) {}
#ifndef PROBE_MISSING_SYMBOL
void llama_decode(void) {}
#endif
void llama_dart_model_load_from_file(void) {}
void llama_dart_init_from_model(void) {}
void llama_dart_sampler_sample(void) {}
void llama_dart_exit_free(void) {}
int32_t llama_dart_tts_api_version(void) { return PROBE_ABI; }

const char *llama_dart_build_identity(void) {
#if defined(PROBE_WRONG_COMMIT)
  return "llamadart-native-build/1;llama.cpp=0000000000000000000000000000000000000000;";
#else
  return "llamadart-native-build/1;llama.cpp=" PROBE_ADMITTED_COMMIT ";backends=cpu;";
#endif
}

#ifdef PROBE_EXIT_ABORT
static void abort_at_exit(void) { abort(); }
#endif

size_t ggml_backend_dev_count(void) {
#ifdef PROBE_EXIT_ABORT
  atexit(abort_at_exit);
#endif
#if defined(PROBE_DEVICES_ABORT)
  abort();
#elif defined(PROBE_DEVICES_HANG)
  sleep(60);
#endif
  return 0;
}
