// Independent pinned-runtime C reference; see doc/image_hires_fix.md.
#include <chrono>
#include <cstdio>
#include <cstring>
#include <map>
#include <string>
#include <vector>
#include "stable_diffusion_v2_reference.h"

struct Recipe {
    int steps;
    float cfg;
    int hires_steps;
    float strength;
};

// The recipes of image_hires_fix_e2e_test.dart: 512 square, then 768 square.
static const std::map<std::string, Recipe> recipes = {
    {"sd15", {12, 7.0f, 8, 0.55f}},
    {"turbo", {2, 1.0f, 2, 0.5f}},
};

int main(int argc, char** argv) {
    if (argc != 6 || !recipes.count(argv[3])) {
        std::fprintf(stderr,
                     "usage: reference MODEL cpu|gpu sd15|turbo base|final|hires OUTPUT.ppm\n");
        return 2;
    }
    const Recipe recipe = recipes.at(argv[3]);
    const std::string mode = argv[4];

    ReferenceOptions context_options(sd_ctx_opt_create(), sd_opt_free);
    if (!context_options) return 3;
    check_option("model_path", sd_opt_set_string(context_options.get(), "model_path", argv[1]));
    check_option("backend", sd_opt_set_string(context_options.get(), "backend", argv[2]));
    check_option("eager_load", sd_opt_set_bool(context_options.get(), "eager_load", true));
    check_option("batched_cfg", sd_opt_set_bool(context_options.get(), "batched_cfg", false));
    check_option("flash_attn_mode", sd_opt_set_string(context_options.get(), "flash_attn_mode", "off"));
    check_option("conv_direct_mode", sd_opt_set_string(context_options.get(), "conv_direct_mode", "off"));
    sd_dart_progress_enable();
    sd_dart_log_enable();
    sd_dart_log_set_level(2);
    sd_ctx_t* context = nullptr;
    const auto load_status = sd_dart_ctx_create_v2(context_options.get(), &context);
    context_options.reset();
    if (load_status != SD_STATUS_OK || !context) return 3;
    std::fprintf(stderr, "FAMILY=%s\n", sd_get_model_version_name(context));

    ReferenceOptions options(sd_img_gen_opt_create(), sd_opt_free);
    if (!options) { sd_dart_exit_free(context); return 4; }
    check_option("prompt", sd_opt_set_string(options.get(), "prompt", "a red fox sitting in a snowy forest, photograph"));
    check_option("negative_prompt", sd_opt_set_string(options.get(), "negative_prompt", "blurry"));
    check_option("width", sd_opt_set_int(options.get(), "width", mode == "final" ? 768 : 512));
    check_option("height", sd_opt_set_int(options.get(), "height", mode == "final" ? 768 : 512));
    check_option("seed", sd_opt_set_int(options.get(), "seed", 42));
    check_option("batch_count", sd_opt_set_int(options.get(), "batch_count", 1));
    check_option("sample.steps", sd_opt_set_int(options.get(), "sample.steps", recipe.steps));
    check_option("sample.guidance.txt_cfg", sd_opt_set_float(options.get(), "sample.guidance.txt_cfg", recipe.cfg));
    check_option("sample.method", sd_opt_set_string(options.get(), "sample.method", "euler"));
    check_option("sample.scheduler", sd_opt_set_string(options.get(), "sample.scheduler", "discrete"));
    if (mode == "hires") {
        check_option("hires.enabled", sd_opt_set_bool(options.get(), "hires.enabled", true));
        check_option("hires.upscaler", sd_opt_set_string(options.get(), "hires.upscaler", "latent"));
        check_option("hires.target_width", sd_opt_set_int(options.get(), "hires.target_width", 768));
        check_option("hires.target_height", sd_opt_set_int(options.get(), "hires.target_height", 768));
        check_option("hires.steps", sd_opt_set_int(options.get(), "hires.steps", recipe.hires_steps));
        check_option("hires.denoising_strength", sd_opt_set_float(options.get(), "hires.denoising_strength", recipe.strength));
    }
    uint64_t before = 0;
    sd_dart_progress_read(0, nullptr, 0, &before);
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
    // Sampling reports per step total, to compare with the Dart progress.
    std::map<int, int> totals;
    std::vector<sd_dart_progress_t> reports(64);
    for (uint64_t after = before, latest = before;;) {
        const size_t read = sd_dart_progress_read(after, reports.data(), reports.size(), &latest);
        for (size_t i = 0; i < read; ++i) {
            totals[reports[i].steps]++;
            after = reports[i].sequence;
        }
        if (read == 0 || after >= latest) break;
    }
    for (const auto& [total, reported] : totals) {
        std::fprintf(stderr, "REPORTS total=%d count=%d\n", total, reported);
    }
    std::fprintf(stderr, "SIZE=%dx%d ELAPSED_MS=%lld\n", image.width, image.height,
                 static_cast<long long>(elapsed.count()));
    auto* file = std::fopen(argv[5], "wb");
    if (!file) {

        sd_dart_exit_free(context);
        return 5;
    }
    std::fprintf(file, "P6\n%d %d\n255\n", image.width, image.height);
    std::fwrite(image.data, 1, image.width * image.height * 3, file);
    std::fclose(file);

    sd_dart_exit_free(context);
}
