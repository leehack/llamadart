#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

#ifdef _WIN32
#define API __declspec(dllexport)
#else
#define API
#endif

struct mtmd_helper_cap {
  bool chat, vision, audio, video, audio_stream, audio_duplex;
  bool text_gen, audio_gen, audio_gen_spk_ref;
};

API struct mtmd_helper_cap mtmd_helper_get_capabilities(
    const void *model, const void *projector) {
  (void)model;
  (void)projector;
  return (struct mtmd_helper_cap){.vision = true, .video = false};
}

struct params {
  uint32_t struct_size;
  const char *dir;
  float fps;
  int64_t timestamp_interval;
  bool no_soundtrack;
  bool no_pixel_aspect;
  int32_t stall_ms;
  int32_t max_frames;
  int64_t max_bytes;
  const int8_t *cancel;
  const char *id;
};

struct support {
  uint32_t struct_size;
  bool process_launch;
  bool ffmpeg_found;
  bool ffprobe_found;
};

struct info {
  uint32_t struct_size, width, height;
  float fps;
  int32_t frames;
};

struct progress {
  uint32_t struct_size;
  int32_t frames, items;
  int64_t bytes;
};

static int version, outcome, tools, opened, stepped, freed, taken, length;
static int8_t *cancel;
static struct params received;

API void configure_video(int api_version, int status, int tool_support) {
  version = api_version;
  outcome = status;
  tools = tool_support;
  opened = stepped = freed = taken = length = 0;
}

API int video_observation(int field) {
  switch (field) {
    case 0: return opened;
    case 1: return stepped;
    case 2: return freed;
    case 3: return taken;
    case 4: return length;
    case 5: return received.max_frames;
    case 6: return (int)(received.fps * 100);
    case 7: return received.max_bytes == 268435456;
    case 8: return received.no_soundtrack;
    case 9: return received.dir != NULL;
    default: return -1;
  }
}

API uint32_t llama_dart_video_api_version(void) { return version; }

API struct params llama_dart_video_params_default(void) {
  const struct params defaults = {
    .struct_size = sizeof(struct params), .fps = 4.0f,
    .timestamp_interval = 5000, .stall_ms = 10000,
    .max_frames = 256, .max_bytes = 268435456
  };
  return defaults;
}

API int llama_dart_video_get_support(const char *dir, struct support *out) {
  if (dir || out->struct_size != sizeof(*out)) return -1;
  out->process_launch = tools & 1;
  out->ffmpeg_found = tools & 2;
  out->ffprobe_found = tools & 4;
  return out->process_launch ? 0 : -2;
}

API void *llama_dart_video_open(void *projector, const char *path,
    const uint8_t *bytes, size_t size, const struct params *params, int *status) {
  ++opened;
  if (!projector || params->struct_size != sizeof(*params) ||
      (!path && (!bytes || size == 0)) || (path && (bytes || size))) {
    *status = -1;
    return NULL;
  }
  received = *params;
  length = (int)size;
  cancel = (int8_t *)params->cancel;
  if (outcome == -10) {
    *status = outcome;
    return NULL;
  }
  *status = 0;
  return &received;
}

API int llama_dart_video_get_info(void *session, struct info *out) {
  if (session != &received || out->struct_size != sizeof(*out)) return -1;
  *out = outcome == -14
      ? (struct info){sizeof(*out), 1920, 1080, 4.0f, 120}
      : (struct info){sizeof(*out), 320, 180, 4.0f, 8};
  return 0;
}

API int llama_dart_video_step(void *session, struct progress *out) {
  if (session != &received || out->struct_size != sizeof(*out)) return -1;
  if (outcome == -12 && received.fps < 0.01f) return outcome;
  if (++stepped == 1) {
    out->frames = out->items = outcome == -14 ? 43 : 1;
    out->bytes = outcome == -14 ? 267494400 : 172800;
    return 0;
  }
  if (outcome == -6) {
    if (!cancel) return -13;
    *cancel = 1;
  }
  return outcome < 0 ? outcome : 1;
}

API void *llama_dart_video_take_bitmap(void *session, int *status) {
  ++taken;
  if (outcome == 3 && cancel) *cancel = 1;
  *status = outcome == 2 ? -3 : 0;
  return *status == 0 ? &taken : NULL;
}

API void llama_dart_video_cancel(void *session) { (void)session; }
API int llama_dart_video_set_cancel_flag(void *session, const int8_t *flag) {
  (void)session;
  cancel = (int8_t *)flag;
  return 0;
}
API const char *llama_dart_video_last_error(void *session) {
  (void)session;
  return "video exceeded max_frames";
}
API void llama_dart_video_free(void *session) {
  if (session == &received) ++freed;
}

API void mtmd_bitmap_free(void *bitmap) { (void)bitmap; }
