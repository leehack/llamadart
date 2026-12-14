#pragma once

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <memory>

#include "stable-diffusion.h"
#include "sd_dart_wrapper.h"

using ReferenceOptions = std::unique_ptr<sd_opt_t, decltype(&sd_opt_free)>;
using ReferenceTensor = std::unique_ptr<sd_tensor_t, decltype(&sd_tensor_free)>;
using ReferenceResult = std::unique_ptr<sd_result_t, decltype(&sd_result_free)>;

inline void check_option(const char* key, sd_status_t status) {
    if (status == SD_STATUS_OK) return;
    std::fprintf(stderr, "Option %s rejected with status %d\n", key, static_cast<int>(status));
    std::exit(9);
}

inline ReferenceTensor reference_tensor(int width, int height, int channels, const uint8_t* data) {
    const int64_t shape[] = {channels, width, height};
    return {sd_tensor_create(SD_TENSOR_U8, 3, shape, data,
                             static_cast<size_t>(width) * height * channels),
            sd_tensor_free};
}

struct ReferenceImage {
    int width = 0;
    int height = 0;
    int channels = 0;
    const void* data = nullptr;
};

inline ReferenceImage single_image(const sd_result_t* result) {
    if (!result || sd_result_get_image_count(result) != 1) return {};
    const auto* tensor = sd_result_get_image(result, 0);
    if (!tensor) return {};
    const auto channels = static_cast<int>(sd_tensor_dim(tensor, 0));
    const auto width = static_cast<int>(sd_tensor_dim(tensor, 1));
    const auto height = static_cast<int>(sd_tensor_dim(tensor, 2));
    if (width <= 0 || height <= 0 || channels != 3 ||
        sd_tensor_byte_size(tensor) != static_cast<size_t>(width) * height * channels) return {};
    return {width, height, channels, sd_tensor_data(tensor)};
}
