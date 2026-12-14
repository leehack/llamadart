// Independent pinned-runtime C reference; see doc/image_controlnet.md.
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>
#include "stable_diffusion_v2_reference.h"

constexpr int size = 256;

// White three-pixel lines on black, as image_controlnet_e2e_test.dart draws.
static void line(std::vector<uint8_t>& rgb, int x0, int y0, int x1, int y1) {
    const int steps = std::abs(x1 - x0) > std::abs(y1 - y0) ? std::abs(x1 - x0) : std::abs(y1 - y0);
    for (int i = 0; i <= steps; ++i) {
        // Dart's ~/ truncates toward zero, as C++ integer division does.
        const int x = x0 + (x1 - x0) * i / steps;
        const int y = y0 + (y1 - y0) * i / steps;
        for (int dy = -1; dy <= 1; ++dy) for (int dx = -1; dx <= 1; ++dx) {
            const int px = x + dx, py = y + dy;
            if (px < 0 || py < 0 || px >= size || py >= size) continue;
            for (int c = 0; c < 3; ++c) rgb[(py * size + px) * 3 + c] = 255;
        }
    }
}

int main(int argc, char** argv) {
    if (argc != 4) {
        std::fprintf(stderr, "usage: reference MODEL CONTROLNET OUTPUT_PREFIX\n");
        return 2;
    }
    std::vector<uint8_t> house(size * size * 3), cross(size * size * 3);
    line(house, 64, 224, 192, 224);
    line(house, 64, 224, 64, 128);
    line(house, 192, 224, 192, 128);
    line(house, 56, 128, 128, 56);
    line(house, 128, 56, 200, 128);
    line(house, 56, 128, 200, 128);
    line(cross, 16, 16, 240, 240);
    line(cross, 240, 16, 16, 240);

    ReferenceOptions context_options(sd_ctx_opt_create(), sd_opt_free);
    if (!context_options) return 3;
    check_option("model_path", sd_opt_set_string(context_options.get(), "model_path", argv[1]));
    check_option("control_net_path", sd_opt_set_string(context_options.get(), "control_net_path", argv[2]));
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
    std::fprintf(stderr, "FAMILY=%s CONTROLNET=%d\n", sd_get_model_version_name(context),
                 sd_dart_ctx_has_control_net_v2(context) ? 1 : 0);
    // ordinary, house at 1, house at 0, cross at 1, house at 2, ordinary reset.
    for (int mode = 0; mode < 6; ++mode) {
        ReferenceOptions options(sd_img_gen_opt_create(), sd_opt_free);
        if (!options) { sd_dart_exit_free(context); return 4; }
        check_option("prompt", sd_opt_set_string(options.get(), "prompt", "a small wooden house in a green meadow, photograph"));
        check_option("width", sd_opt_set_int(options.get(), "width", size));
        check_option("height", sd_opt_set_int(options.get(), "height", size));
        check_option("seed", sd_opt_set_int(options.get(), "seed", 42));
        check_option("sample.steps", sd_opt_set_int(options.get(), "sample.steps", 8));
        check_option("sample.guidance.txt_cfg", sd_opt_set_float(options.get(), "sample.guidance.txt_cfg", 7));
        check_option("sample.method", sd_opt_set_string(options.get(), "sample.method", "euler"));
        check_option("sample.scheduler", sd_opt_set_string(options.get(), "sample.scheduler", "discrete"));
        if (mode > 0 && mode < 5) {
            const auto tensor = reference_tensor(size, size, 3, mode == 3 ? cross.data() : house.data());
            check_option("control_image", sd_opt_set_tensor(options.get(), "control_image", tensor.get()));
            check_option("control_strength", sd_opt_set_float(options.get(), "control_strength", mode == 2 ? 0.0f : mode == 4 ? 2.0f : 1.0f));
        }
        sd_result_t* raw_result = nullptr;
        const auto status = sd_dart_generate_image_v2(context, options.get(), &raw_result);
        ReferenceResult result_handle(raw_result, sd_result_free);
        const auto image = single_image(raw_result);
        if (status != SD_STATUS_OK || !image.data) {
            sd_dart_exit_free(context);
            return 4;
        }
        const auto path = std::string(argv[3]) + "-" + std::to_string(mode) + ".ppm";
        auto* file = std::fopen(path.c_str(), "wb");
        if (!file) { sd_dart_exit_free(context); return 5; }
        std::fprintf(file, "P6\n%d %d\n255\n", image.width, image.height);
        std::fwrite(image.data, 1, image.width * image.height * 3, file);
        std::fclose(file);

        std::fprintf(stderr, "WROTE=%s\n", path.c_str());
    }
    sd_dart_exit_free(context);
}
