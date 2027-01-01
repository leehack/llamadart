#include "stable_diffusion_v2_reference.h"

#include <vector>

int main(int argc, char** argv) {
    if (argc != 6) {
        std::fprintf(stderr, "usage: reference CHECKPOINT ADAPTER VISION BACKEND OUTPUT.ppm\n");
        return 2;
    }

    ReferenceOptions options(sd_ctx_opt_create(), sd_opt_free);
    if (!options) return 3;
    check_option("model_path", sd_opt_set_string(options.get(), "model_path", argv[1]));
    check_option("backend", sd_opt_set_string(options.get(), "backend", argv[4]));
    check_option("n_threads", sd_opt_set_int(options.get(), "n_threads", 2));
    check_option("eager_load", sd_opt_set_bool(options.get(), "eager_load", true));
    check_option("batched_cfg", sd_opt_set_bool(options.get(), "batched_cfg", false));
    check_option("auto_fit", sd_opt_set_bool(options.get(), "auto_fit", true));
    check_option("flash_attn_mode", sd_opt_set_string(options.get(), "flash_attn_mode", "off"));
    check_option("conv_direct_mode", sd_opt_set_string(options.get(), "conv_direct_mode", "off"));

    sd_ctx_t* raw_context = nullptr;
    const auto load_status = sd_dart_ctx_create_v2(options.get(), &raw_context);
    std::unique_ptr<sd_ctx_t, decltype(&sd_dart_exit_free)> context(raw_context, sd_dart_exit_free);
    if (load_status != SD_STATUS_OK || !context) return 3;

    // Same procedural reference as stable-diffusion-native's program_runtime_test.
    constexpr int size = 224;
    std::vector<uint8_t> rgb(size * size * 3);
    for (int y = 0; y < size; ++y) {
        for (int x = 0; x < size; ++x) {
            const int offset = (y * size + x) * 3;
            rgb[offset] = 220;
            rgb[offset + 1] = (x / 28) % 2 ? 40 : 160;
            rgb[offset + 2] = 20;
        }
    }
    const auto reference_handle = reference_tensor(size, size, 3, rgb.data());
    const sd_tensor_t* reference = reference_handle.get();
    if (!reference) return 4;
    const sd_dart_program_input_t inputs[] = {
        {"prompt", SD_DART_PROGRAM_INPUT_STRING, "a lighthouse", 0, 0, nullptr, 0},
        {"width", SD_DART_PROGRAM_INPUT_INT, nullptr, 512, 0, nullptr, 0},
        {"height", SD_DART_PROGRAM_INPUT_INT, nullptr, 512, 0, nullptr, 0},
        {"steps", SD_DART_PROGRAM_INPUT_INT, nullptr, 12, 0, nullptr, 0},
        {"seed", SD_DART_PROGRAM_INPUT_INT, nullptr, 7, 0, nullptr, 0},
        {"cfg_scale", SD_DART_PROGRAM_INPUT_FLOAT, nullptr, 0, 7, nullptr, 0},
        {"method", SD_DART_PROGRAM_INPUT_STRING, "euler", 0, 0, nullptr, 0},
        {"scheduler", SD_DART_PROGRAM_INPUT_STRING, "discrete", 0, 0, nullptr, 0},
        {"eta", SD_DART_PROGRAM_INPUT_FLOAT, nullptr, 0, 0, nullptr, 0},
        {"ip_vision_path", SD_DART_PROGRAM_INPUT_STRING, argv[3], 0, 0, nullptr, 0},
        {"ip_adapter_path", SD_DART_PROGRAM_INPUT_STRING, argv[2], 0, 0, nullptr, 0},
        {"ip_reference", SD_DART_PROGRAM_INPUT_TENSOR, nullptr, 0, 0, &reference, 1},
        {"ip_strength", SD_DART_PROGRAM_INPUT_FLOAT, nullptr, 0, 0.8, nullptr, 0},
    };
#ifdef LLAMADART_IP_ADAPTER_PLUS_REFERENCE
    constexpr auto program = SD_DART_PROGRAM_IP_ADAPTER_SD1_PLUS_TXT2IMG;
#else
    constexpr auto program = SD_DART_PROGRAM_IP_ADAPTER_SD1_TXT2IMG;
#endif
    sd_result_t* raw_result = nullptr;
    const auto status = sd_dart_run_image_program_v1(
        context.get(), program,
        inputs, sizeof(inputs) / sizeof(*inputs), &raw_result);
    const ReferenceResult result(raw_result, sd_result_free);
    const auto image = single_image(result.get());
    if (status != SD_STATUS_OK || !image.data || image.width != 512 || image.height != 512) {
        std::fprintf(stderr, "IP-Adapter reference failed with status %d\n", static_cast<int>(status));
        return 4;
    }

    auto* file = std::fopen(argv[5], "wb");
    if (!file) return 5;
    std::fprintf(file, "P6\n%d %d\n255\n", image.width, image.height);
    const auto bytes = static_cast<size_t>(image.width) * image.height * image.channels;
    const bool wrote = std::fwrite(image.data, 1, bytes, file) == bytes;
    return std::fclose(file) == 0 && wrote ? 0 : 5;
}
