// Independent C reference for the historical v0.3.0-1 recipe.
#include <chrono>
#include <cmath>
#include <cstdio>
#include <string>
#include <vector>
#include "stable_diffusion_v2_reference.h"

// The fixture of image_reference_editing_e2e_test.dart: a red disk above a
// dark bar on a light gray background.
static std::vector<uint8_t> reference_pixels(int size) {
    std::vector<uint8_t> pixels(static_cast<size_t>(size) * size * 3);
    for (int y = 0; y < size; ++y) {
        for (int x = 0; x < size; ++x) {
            const int dx = x - 256;
            const int dy = y - 224;
            uint8_t r = 225, g = 225, b = 225;
            if (dx * dx + dy * dy <= 120 * 120) {
                r = 200, g = 30, b = 30;
            } else if (y >= 432 && y < 464 && x >= 64 && x < 448) {
                r = g = b = 40;
            }
            uint8_t* pixel = &pixels[(static_cast<size_t>(y) * size + x) * 3];
            pixel[0] = r, pixel[1] = g, pixel[2] = b;
        }
    }
    return pixels;
}

int main(int argc, char** argv) {
    if (argc != 7) {
        std::fprintf(stderr,
                     "usage: reference DIFFUSION VAE CLIP_L T5XXL edit|plain OUTPUT.ppm\n");
        return 2;
    }
    const std::string mode = argv[5];
    const int size = 512;

    ReferenceOptions context_options(sd_ctx_opt_create(), sd_opt_free);
    if (!context_options) return 3;
    check_option("diffusion_model_path", sd_opt_set_string(context_options.get(), "diffusion_model_path", argv[1]));
    check_option("vae_path", sd_opt_set_string(context_options.get(), "vae_path", argv[2]));
    check_option("clip_l_path", sd_opt_set_string(context_options.get(), "clip_l_path", argv[3]));
    check_option("t5xxl_path", sd_opt_set_string(context_options.get(), "t5xxl_path", argv[4]));
    check_option("backend", sd_opt_set_string(context_options.get(), "backend", "gpu"));
    check_option("eager_load", sd_opt_set_bool(context_options.get(), "eager_load", true));
    check_option("batched_cfg", sd_opt_set_bool(context_options.get(), "batched_cfg", false));
    // ImageModelParams defaults on Metal: diffusion flash attention on, direct
    // VAE convolution off.
    check_option("diffusion_flash_attn", sd_opt_set_bool(context_options.get(), "diffusion_flash_attn", true));
    check_option("vae_conv_direct", sd_opt_set_bool(context_options.get(), "vae_conv_direct", false));
    check_option("flash_attn_mode", sd_opt_set_string(context_options.get(), "flash_attn_mode", "off,diffusion=on"));
    check_option("conv_direct_mode", sd_opt_set_string(context_options.get(), "conv_direct_mode", "off"));
    sd_dart_progress_enable();
    sd_dart_log_enable();
    sd_dart_log_set_level(2);
    sd_ctx_t* context = nullptr;
    const auto load_status = sd_dart_ctx_create_v2(context_options.get(), &context);
    context_options.reset();
    if (load_status != SD_STATUS_OK || !context) return 3;
    std::fprintf(stderr, "FAMILY=%s\n", sd_get_model_version_name(context));

    std::vector<uint8_t> pixels = reference_pixels(size);
    ReferenceOptions options(sd_img_gen_opt_create(), sd_opt_free);
    if (!options) { sd_dart_exit_free(context); return 4; }
    check_option("prompt", sd_opt_set_string(options.get(), "prompt", "Change the red circle to blue. Keep the gray background and the dark bar."));
    check_option("negative_prompt", sd_opt_set_string(options.get(), "negative_prompt", ""));
    check_option("width", sd_opt_set_int(options.get(), "width", size));
    check_option("height", sd_opt_set_int(options.get(), "height", size));
    check_option("seed", sd_opt_set_int(options.get(), "seed", 42));
    check_option("batch_count", sd_opt_set_int(options.get(), "batch_count", 1));
    check_option("sample.steps", sd_opt_set_int(options.get(), "sample.steps", 20));
    check_option("sample.guidance.txt_cfg", sd_opt_set_float(options.get(), "sample.guidance.txt_cfg", 1.0f));
    check_option("sample.method", sd_opt_set_string(options.get(), "sample.method", "euler"));
    if (mode == "edit") {
        const auto tensor = reference_tensor(size, size, 3, pixels.data());
        const sd_tensor_t* refs[] = {tensor.get()};
        check_option("ref_images", sd_opt_set_tensors(options.get(), "ref_images", refs, 1));
    }
    sd_result_t* raw_result = nullptr;
    const auto start = std::chrono::steady_clock::now();
    const auto status = sd_dart_generate_image_v2(context, options.get(), &raw_result);
    ReferenceResult result_handle(raw_result, sd_result_free);
    const auto image = single_image(raw_result);
    const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::steady_clock::now() - start);
    if (status != SD_STATUS_OK || !image.data) {
        sd_dart_exit_free(context);
        return 4;
    }
    std::fprintf(stderr, "SIZE=%dx%d ELAPSED_MS=%lld\n", image.width, image.height,
                 static_cast<long long>(elapsed.count()));
    auto* file = std::fopen(argv[6], "wb");
    if (!file) {

        sd_dart_exit_free(context);
        return 5;
    }
    std::fprintf(file, "P6\n%d %d\n255\n", image.width, image.height);
    std::fwrite(image.data, 1, image.width * image.height * 3, file);
    std::fclose(file);

    sd_dart_exit_free(context);
}
