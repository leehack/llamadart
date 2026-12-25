#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#if defined(REGISTRY)
size_t ggml_backend_dev_count(void) {
#ifdef EMPTY_REGISTRY
  return 0;
#else
  return 2;
#endif
}
void *ggml_backend_dev_get(size_t index) { return (void *)(uintptr_t)(index + 1); }
void *ggml_backend_load(const char *path) { return path && *path && !strstr(path, "cuda") && !strstr(path, "hip") ? (void *)1 : NULL; }
void ggml_backend_register(void *registry) { (void)registry; }
#endif

#if defined(PROPERTIES)
struct device_props {
  const char *name;
  const char *description;
  size_t free;
  size_t total;
  unsigned type;
  const char *id;
  bool caps[6];
};
void *ggml_backend_dev_backend_reg(void *dev) { return dev; }
const char *ggml_backend_reg_name(void *reg) { return reg == (void *)1 ? "CUDA" : "Vulkan"; }
unsigned ggml_backend_dev_type(void *dev) { return 1; }
const char *ggml_backend_dev_name(void *dev) { return dev == (void *)1 ? "CUDA0" : "Vulkan0"; }
const char *ggml_backend_dev_description(void *dev) { return "Fixture GPU"; }
void ggml_backend_dev_get_props(void *dev, struct device_props *out) {
  *out = (struct device_props){ggml_backend_dev_name(dev), "Fixture GPU", 1024, 2048, 1, "private-card-id"};
}
void ggml_backend_dev_memory(void *dev, size_t *free, size_t *total) {
  *free = 1024;
  *total = 2048;
}
#endif

#if defined(VULKAN)
int vkEnumerateInstanceVersion(uint32_t *version) {
  *version = (1u << 22) | (3u << 12);
  return 0;
}
int vkCreateInstance(const void *config, const void *alloc, void **instance) {
  *instance = (void *)1;
  return 0;
}
void vkDestroyInstance(void *instance, const void *alloc) {}
int vkEnumeratePhysicalDevices(void *instance, uint32_t *count, void **devices) {
  *count = 2;
  if (devices) {
    devices[0] = (void *)1;
    devices[1] = (void *)2;
  }
  return 0;
}
void vkGetPhysicalDeviceProperties(void *device, uint32_t *props) {
  props[0] = (1u << 22) | (3u << 12);
  props[4] = 2;
  strcpy((char *)(props + 5), device == (void *)1 ? "Fixture GPU" : "Fixture GPU (other driver)");
}
struct chain_header {
  uint32_t type;
  void *next;
};
static void get_props2(void *device, struct chain_header *props) {
  vkGetPhysicalDeviceProperties(device, (uint32_t *)(props + 1));
  struct chain_header *id = props->next;
  if (id && id->type == 1000071004) {
    memset(id + 1, 1, 16);
  }
}
void *vkGetInstanceProcAddr(void *instance, const char *name) {
  return strcmp(name, "vkGetPhysicalDeviceProperties2") == 0 ? (void *)get_props2 : NULL;
}
#endif

#if defined(IMAGE)
static bool enabled;
static int log_level;
void sd_dart_log_enable(void) { enabled = true; }
void sd_dart_log_set_level(int level) { log_level = level; }
int sd_dart_gpu_device_count(void) { return enabled && log_level == 5 ? 1 : -1; }
size_t sd_list_devices(char *buffer, size_t size) {
  const char *list = "MTL0\tFixture GPU\n";
  if (!enabled || log_level != 5) return 0;
  if (size > strlen(list)) memcpy(buffer, list, strlen(list) + 1);
  return strlen(list);
}
int sd_dart_gpu_device_memory(int index, void *out) { return -1; }
#endif
