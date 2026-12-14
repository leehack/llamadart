// Independent direct-C control for bounded local complete-checkpoint sets.
// Compile with the checksum-verified pinned bundle's headers and library.
#include <cstdio>

#include "stable_diffusion_v2_reference.h"

int main(int argc, char** argv) {
    if (argc != 3) return 2;
    ReferenceOptions context_options(sd_ctx_opt_create(), sd_opt_free);
    if (!context_options) return 3;
    check_option("model_path", sd_opt_set_string(context_options.get(), "model_path", argv[1]));
    check_option("backend", sd_opt_set_string(context_options.get(), "backend", "cpu"));
    check_option("n_threads", sd_opt_set_int(context_options.get(), "n_threads", 4));
    check_option("eager_load", sd_opt_set_bool(context_options.get(), "eager_load", true));
    check_option("batched_cfg", sd_opt_set_bool(context_options.get(), "batched_cfg", false));
    check_option("conditioning_cache_size", sd_opt_set_int(context_options.get(), "conditioning_cache_size", 0));
    check_option("flash_attn_mode", sd_opt_set_string(context_options.get(), "flash_attn_mode", "off"));
    check_option("conv_direct_mode", sd_opt_set_string(context_options.get(), "conv_direct_mode", "off"));
    sd_ctx_t* context = nullptr;
    const auto load_status = sd_dart_ctx_create_v2(context_options.get(), &context);
    context_options.reset();
    if (load_status != SD_STATUS_OK || !context) return 3;
    std::fprintf(stderr, "FAMILY=%s\n", sd_get_model_version_name(context));
    ReferenceOptions options(sd_img_gen_opt_create(), sd_opt_free);
    if (!options) { sd_dart_exit_free(context); return 4; }
    check_option("prompt", sd_opt_set_string(options.get(), "prompt", "a red fox in a green forest, watercolor painting"));
    check_option("width", sd_opt_set_int(options.get(), "width", 128));
    check_option("height", sd_opt_set_int(options.get(), "height", 128));
    check_option("seed", sd_opt_set_int(options.get(), "seed", 42));
    check_option("sample.steps", sd_opt_set_int(options.get(), "sample.steps", 1));
    check_option("sample.guidance.txt_cfg", sd_opt_set_float(options.get(), "sample.guidance.txt_cfg", 1));
    check_option("sample.method", sd_opt_set_string(options.get(), "sample.method", "euler"));
    check_option("sample.scheduler", sd_opt_set_string(options.get(), "sample.scheduler", "discrete"));
    sd_result_t* raw_result = nullptr;
    const auto status = sd_dart_generate_image_v2(context, options.get(), &raw_result);
    ReferenceResult result_handle(raw_result, sd_result_free);
    const auto image = single_image(raw_result);
    int result = 0;
    if (status != SD_STATUS_OK || !image.data ||
        image.width != 128 || image.height != 128 || image.channels != 3) {
        result = 4;
    } else {
        auto* output = std::fopen(argv[2], "wb");
        if (!output) result = 5;
        else {
            std::fprintf(output, "P6\n128 128\n255\n");
            if (std::fwrite(image.data, 1, 128 * 128 * 3, output) != 128 * 128 * 3)
                result = 6;
            std::fclose(output);
        }
    }

    sd_dart_exit_free(context);
    return result;
}
