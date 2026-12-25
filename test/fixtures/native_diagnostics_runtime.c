#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#if defined(PROBE_GGML_BASE)
const char *ggml_backend_reg_name(void *reg) { return "CUDA"; }
#elif defined(PROBE_GGML_CORE)
static char device;
size_t ggml_backend_dev_count(void) { return 1; }
void *ggml_backend_dev_get(size_t index) { return index == 0 ? &device : NULL; }
void *ggml_backend_dev_backend_reg(void *dev) { return dev; }
unsigned int ggml_backend_dev_type(void *dev) { return 1; }
const char *ggml_backend_dev_name(void *dev) { return "CUDA0"; }
const char *ggml_backend_dev_description(void *dev) { return "NVIDIA L4"; }
#elif defined(PROBE_VULKAN_RETRY)
struct instance_info {
  uint32_t type;
  void *next;
  uint32_t flags;
  void *application;
};

int vkEnumerateInstanceVersion(uint32_t *version) {
  *version = (1u << 22) | (1u << 12);
  return 0;
}

int vkCreateInstance(const struct instance_info *info, void *alloc, void **instance) {
  if (info->application) return -9;
  *instance = (void *)info;
  return 0;
}

int vkEnumeratePhysicalDevices(void *instance, uint32_t *count, void **devices) {
  *count = 1;
  if (devices) devices[0] = instance;
  return 0;
}

void vkGetPhysicalDeviceProperties(void *dev, uint32_t *properties) {
  properties[0] = 1u << 22;
  properties[4] = 2;
  strcpy((char *)&properties[5], "NVIDIA L4");
}

void vkDestroyInstance(void *instance, void *alloc) {}
void *vkGetInstanceProcAddr(void *instance, const char *name) { return NULL; }
#else
#ifndef PROBE_ABI
#define PROBE_ABI 1
#endif

#ifndef PROBE_SPLIT_PRIMARY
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
#endif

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

#ifndef PROBE_SPLIT_PRIMARY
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
#endif
#endif
