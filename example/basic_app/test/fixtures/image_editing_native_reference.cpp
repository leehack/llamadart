// Independent pinned-runtime C reference; see doc/image_editing.md.
#include <cstdio>
#include <string>
#include <vector>
#include "stable_diffusion_v2_reference.h"

int main(int argc, char** argv) {
    if (argc != 3) {
        std::fprintf(stderr, "usage: reference MODEL OUTPUT_PREFIX\n");
        return 2;
    }
    constexpr int size = 256;
    std::vector<uint8_t> rgb(size * size * 3), mask(size * size);
    for (int y = 0; y < size; ++y) for (int x = 0; x < size; ++x) {
        const int i = y * size + x;
        rgb[i * 3] = (x / 32 % 2) ? 220 : 40;
        rgb[i * 3 + 1] = (y / 32 % 2) ? 200 : 60;
        rgb[i * 3 + 2] = (x + y) % 256;
    }
    ReferenceOptions context_options(sd_ctx_opt_create(), sd_opt_free);
    if (!context_options) return 3;
    check_option("model_path", sd_opt_set_string(context_options.get(), "model_path", argv[1]));
    check_option("backend", sd_opt_set_string(context_options.get(), "backend", "cpu"));
    check_option("n_threads", sd_opt_set_int(context_options.get(), "n_threads", 4));
    check_option("eager_load", sd_opt_set_bool(context_options.get(), "eager_load", true));
    check_option("batched_cfg", sd_opt_set_bool(context_options.get(), "batched_cfg", false));
    check_option("flash_attn_mode", sd_opt_set_string(context_options.get(), "flash_attn_mode", "off"));
    check_option("conv_direct_mode", sd_opt_set_string(context_options.get(), "conv_direct_mode", "off"));
    sd_dart_log_enable();
    sd_dart_log_set_level(2);
    sd_ctx_t* context = nullptr;
    const auto load_status = sd_dart_ctx_create_v2(context_options.get(), &context);
    context_options.reset();
    if (load_status != SD_STATUS_OK || !context) return 3;
    std::fprintf(stderr, "FAMILY=%s\n", sd_get_model_version_name(context));
    // ordinary, unmasked 1, unmasked .5, white, black, left-white, ordinary reset.
    for (int mode = 0; mode < 7; ++mode) {
        ReferenceOptions options(sd_img_gen_opt_create(), sd_opt_free);
        if (!options) { sd_dart_exit_free(context); return 4; }
        check_option("prompt", sd_opt_set_string(options.get(), "prompt", "a colorful painting of a small wooden house in a green meadow"));
        check_option("width", sd_opt_set_int(options.get(), "width", size));
        check_option("height", sd_opt_set_int(options.get(), "height", size));
        check_option("seed", sd_opt_set_int(options.get(), "seed", 42));
        check_option("sample.steps", sd_opt_set_int(options.get(), "sample.steps", 4));
        check_option("sample.guidance.txt_cfg", sd_opt_set_float(options.get(), "sample.guidance.txt_cfg", 1));
        check_option("sample.method", sd_opt_set_string(options.get(), "sample.method", "euler"));
        check_option("sample.scheduler", sd_opt_set_string(options.get(), "sample.scheduler", "discrete"));
        if (mode > 0 && mode < 6) {
            const auto tensor = reference_tensor(size, size, 3, rgb.data());
            check_option("init_image", sd_opt_set_tensor(options.get(), "init_image", tensor.get()));
            check_option("strength", sd_opt_set_float(options.get(), "strength", mode == 2 ? 0.5f : 1.0f));
        }
        if (mode >= 3 && mode <= 5) {
            for (int i = 0; i < size * size; ++i)
                mask[i] = mode == 3 || (mode == 5 && i % size < size / 2) ? 255 : 0;
            const auto tensor = reference_tensor(size, size, 1, mask.data());
            check_option("mask_image", sd_opt_set_tensor(options.get(), "mask_image", tensor.get()));
        }
        sd_result_t* raw_result = nullptr;
        const auto status = sd_dart_generate_image_v2(context, options.get(), &raw_result);
        ReferenceResult result_handle(raw_result, sd_result_free);
        const auto image = single_image(raw_result);
        if (status != SD_STATUS_OK || !image.data) {
            sd_dart_exit_free(context);
            return 4;
        }
        const auto path = std::string(argv[2]) + "-" + std::to_string(mode) + ".ppm";
        auto* file = std::fopen(path.c_str(), "wb");
        if (!file) { sd_dart_exit_free(context); return 5; }
        std::fprintf(file, "P6\n%d %d\n255\n", image.width, image.height);
        std::fwrite(image.data, 1, image.width * image.height * 3, file);
        std::fclose(file);

        std::fprintf(stderr, "WROTE=%s\n", path.c_str());
    }
    sd_dart_exit_free(context);
}
