// Independent direct-C settings reference for the local-only texture suite.
// Compile against the extracted pinned runtime bundle; see
// doc/image_seamless_textures.md. No Dart mapping helper is involved.
#include <cstddef>
#include <cstdio>
#include <string>

#include "stable_diffusion_v2_reference.h"


int main(int argc, char** argv) {
    if (argc != 5) {
        std::fprintf(stderr, "usage: reference MODEL cpu|gpu TAESD|none OUTPUT_PREFIX\n");
        return 2;
    }
    ReferenceOptions context_options(sd_ctx_opt_create(), sd_opt_free);
    if (!context_options) return 3;
    check_option("model_path", sd_opt_set_string(context_options.get(), "model_path", argv[1]));
    check_option("backend", sd_opt_set_string(context_options.get(), "backend", argv[2]));
    check_option("n_threads", sd_opt_set_int(context_options.get(), "n_threads", 4));
    check_option("eager_load", sd_opt_set_bool(context_options.get(), "eager_load", true));
    check_option("batched_cfg", sd_opt_set_bool(context_options.get(), "batched_cfg", false));
    check_option("flash_attn_mode", sd_opt_set_string(context_options.get(), "flash_attn_mode", "off"));
    check_option("conv_direct_mode", sd_opt_set_string(context_options.get(), "conv_direct_mode", "off"));
    if (std::string(argv[3]) != "none") {
        check_option("taesd_path", sd_opt_set_string(context_options.get(), "taesd_path", argv[3]));
    }
    sd_dart_log_enable();
    sd_dart_log_set_level(0);
    sd_ctx_t* context = nullptr;
    const auto load_status = sd_dart_ctx_create_v2(context_options.get(), &context);
    context_options.reset();
    if (load_status != SD_STATUS_OK || !context) return 3;
    std::fprintf(stderr, "FAMILY=%s\n", sd_get_model_version_name(context));
    for (int mode = 0; mode < 5; ++mode) {
        ReferenceOptions options(sd_img_gen_opt_create(), sd_opt_free);
        if (!options) { sd_dart_exit_free(context); return 4; }
        check_option("prompt", sd_opt_set_string(options.get(), "prompt", "seamless texture of weathered gray stone, uniform rough stone surface, flat lighting, top down"));
        check_option("width", sd_opt_set_int(options.get(), "width", 512));
        check_option("height", sd_opt_set_int(options.get(), "height", 512));
        check_option("seed", sd_opt_set_int(options.get(), "seed", 42));
        check_option("sample.steps", sd_opt_set_int(options.get(), "sample.steps", 4));
        check_option("sample.guidance.txt_cfg", sd_opt_set_float(options.get(), "sample.guidance.txt_cfg", 1));
        check_option("sample.method", sd_opt_set_string(options.get(), "sample.method", "euler"));
        check_option("sample.scheduler", sd_opt_set_string(options.get(), "sample.scheduler", "discrete"));
        check_option("circular_x", sd_opt_set_bool(options.get(), "circular_x", mode == 1 || mode == 3));
        check_option("circular_y", sd_opt_set_bool(options.get(), "circular_y", mode == 2 || mode == 3));
        sd_result_t* raw_result = nullptr;
        const auto status = sd_dart_generate_image_v2(context, options.get(), &raw_result);
        ReferenceResult result_handle(raw_result, sd_result_free);
        const auto image = single_image(raw_result);
        if (status != SD_STATUS_OK || !image.data) {
            sd_dart_exit_free(context);
            return 4;
        }
        const auto path = std::string(argv[4]) + "-" + std::to_string(mode) + ".ppm";
        auto* file = std::fopen(path.c_str(), "wb");
        if (!file) {

            sd_dart_exit_free(context);
            return 5;
        }
        std::fprintf(file, "P6\n%d %d\n255\n", image.width, image.height);
        std::fwrite(image.data, 1, image.width * image.height * 3, file);
        std::fclose(file);

        std::fprintf(stderr, "WROTE=%s\n", path.c_str());
    }
    sd_dart_exit_free(context);
}
