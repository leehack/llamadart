// Independent direct-C control for the local-only image container suite.
// Compile with the checksum-verified pinned bundle's headers and library.
#include <chrono>
#include <cstdio>
#include <cstring>
#include <filesystem>
#if defined(__APPLE__) || defined(__linux__)
#include <dlfcn.h>
#endif
#include <string>

#include "stable_diffusion_v2_reference.h"

namespace {
using Clock = std::chrono::steady_clock;
const auto started = Clock::now();
bool original_mode = false;
std::string quoted(const char* value) {
    std::string out = "\"";
    for (const unsigned char c : std::string(value ? value : "")) {
        if (c == '\\' || c == '\"') out += '\\';
        if (c < 32) { char escaped[7]; std::snprintf(escaped, sizeof(escaped), "\\u%04x", c); out += escaped; }
        else out += c;
    }
    return out + "\"";
}
void stage(const char* name, long long load_ms = -1) {
    if (!original_mode) return;
    const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - started).count();
    std::printf("SD24_STAGE {\"schema\":1,\"stage\":%s,\"elapsedMs\":%lld,\"loadMs\":%lld}\n",
                quoted(name).c_str(), static_cast<long long>(ms), load_ms);
    std::fflush(stdout);
}
}

int main(int argc, char** argv) {
    original_mode = argc == 6 && std::strcmp(argv[1], "--original-mode") == 0;
    if (!original_mode && argc != 3) return 2;
    const char* model = argv[original_mode ? 2 : 1];
    const char* output_path = argv[original_mode ? 4 : 2];
    if (original_mode) {
#if defined(__APPLE__) || defined(__linux__)
        Dl_info binding{};
        if (!dladdr(reinterpret_cast<void*>(&sd_dart_ctx_create_v2), &binding) || !binding.dli_fname) return 8;
        std::printf("SD24_BINDING {\"schema\":1,\"route\":\"native\",\"mappedLibraryPath\":%s}\n", quoted(binding.dli_fname).c_str());
        std::fflush(stdout);
        std::error_code path_error;
        const auto mapped = std::filesystem::canonical(binding.dli_fname, path_error);
        if (path_error) return 8;
        const auto expected = std::filesystem::canonical(argv[5], path_error);
        if (path_error || mapped != expected) return 8;
#else
        return 8;
#endif
    }
    ReferenceOptions context_options(sd_ctx_opt_create(), sd_opt_free);
    if (!context_options) return 3;
    check_option("model_path", sd_opt_set_string(context_options.get(), "model_path", model));
    if (original_mode) check_option("taesd_path", sd_opt_set_string(context_options.get(), "taesd_path", argv[3]));
    check_option("backend", sd_opt_set_string(context_options.get(), "backend", "cpu"));
    check_option("n_threads", sd_opt_set_int(context_options.get(), "n_threads", 4));
    check_option("eager_load", sd_opt_set_bool(context_options.get(), "eager_load", true));
    check_option("batched_cfg", sd_opt_set_bool(context_options.get(), "batched_cfg", false));
    check_option("conditioning_cache_size", sd_opt_set_int(context_options.get(), "conditioning_cache_size", original_mode ? 4 : 0));
    if (original_mode) {
        check_option("diffusion_flash_attn", sd_opt_set_bool(context_options.get(), "diffusion_flash_attn", true));
        check_option("vae_conv_direct", sd_opt_set_bool(context_options.get(), "vae_conv_direct", false));
        check_option("auto_fit", sd_opt_set_bool(context_options.get(), "auto_fit", true));
    }
    check_option("flash_attn_mode", sd_opt_set_string(context_options.get(), "flash_attn_mode", original_mode ? "off,diffusion=on" : "off"));
    check_option("conv_direct_mode", sd_opt_set_string(context_options.get(), "conv_direct_mode", "off"));
    if (original_mode) {
        std::puts(R"json(SD24_CONFIG {"backend":"cpu","threads":4,"cache":4,"eager":true,"batchedCfg":false,"diffusionFlash":true,"vaeDirect":false,"flashMode":"off,diffusion=on","convMode":"off","autoFit":true})json");
        std::fflush(stdout);
    }
    stage("load_begin");
    const auto load_started = Clock::now();
    sd_ctx_t* context = nullptr;
    const auto load_status = sd_dart_ctx_create_v2(context_options.get(), &context);
    context_options.reset();
    const auto load_ms = std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now() - load_started).count();
    stage("load_end", load_ms);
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
    stage("generation_begin", load_ms);
    const auto status = sd_dart_generate_image_v2(context, options.get(), &raw_result);
    ReferenceResult result_handle(raw_result, sd_result_free);
    const auto image = single_image(raw_result);
    stage("generation_end", load_ms);
    int result = 0;
    if (status != SD_STATUS_OK || !image.data ||
        image.width != 128 || image.height != 128 || image.channels != 3) {
        result = 4;
    } else {
        auto* output = std::fopen(output_path, original_mode ? "wbx" : "wb");
        if (!output) result = 5;
        else {
            std::fprintf(output, "P6\n128 128\n255\n");
            if (std::fwrite(image.data, 1, 128 * 128 * 3, output) != 128 * 128 * 3)
                result = 6;
            std::fclose(output);
        }
    }
    stage("pixels_written", load_ms);

    sd_dart_exit_free(context);
    stage("disposed", load_ms);
    return result != 0 ? result : original_mode && load_ms >= 45000 ? 7 : 0;
}
