#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <memory>
#include <string>

#include "sd_dart_wrapper.h"
#include "stable-diffusion.h"

namespace {
using Clock = std::chrono::steady_clock;
using Options = std::unique_ptr<sd_opt_t, decltype(&sd_opt_free)>;
using Context = std::unique_ptr<sd_ctx_t, decltype(&sd_dart_exit_free)>;
using Result = std::unique_ptr<sd_result_t, decltype(&sd_result_free)>;

constexpr char kPrompt[] =
    "A wildlife photograph of a black-and-white magpie perched "
    "on a thin branch amid dense sunlit green leaves and deep black "
    "shadows, sharply detailed high-contrast summer foliage.";
constexpr float kSigmas[] = {
    1.0f, 0.978453f, 0.95418f, 0.926626f, 0.89508f,
    0.845148f, 0.704534f, 0.414568f, 0.0f,
};

[[noreturn]] void fail(const char* operation) {
    std::cerr << operation << ": " << sd_get_last_error() << '\n';
    std::exit(EXIT_FAILURE);
}

void check(sd_status_t status, const char* operation) {
    if (status != SD_STATUS_OK) fail(operation);
}

void timing(const std::string& label, Clock::time_point start) {
    std::cout << label << " "
              << std::chrono::duration_cast<std::chrono::milliseconds>(
                     Clock::now() - start).count()
              << " ms" << std::endl;
}

Context load(const char* model, const char* llm, const char* vae, const char* decoder_key) {
    const auto start = Clock::now();
    const Options opt(sd_ctx_opt_create(), sd_opt_free);
    if (!opt) fail("create context options");
    check(sd_opt_set_string(opt.get(), "model_path", model), "checkpoint");
    check(sd_opt_set_string(opt.get(), "llm_path", llm), "llm");
    check(sd_opt_set_string(opt.get(), decoder_key, vae), "decoder");
    check(sd_opt_set_string(opt.get(), "backend", "MTL0"), "backend");
    check(sd_opt_set_bool(opt.get(), "eager_load", true), "eager_load");
    check(sd_opt_set_bool(opt.get(), "batched_cfg", false), "batched_cfg");
    check(sd_opt_set_bool(opt.get(), "auto_fit", true), "auto_fit");
    check(sd_opt_set_bool(opt.get(), "diffusion_flash_attn", true), "diffusion_flash_attn");
    check(sd_opt_set_string(opt.get(), "flash_attn_mode", "off,diffusion=on"), "flash_attn_mode");
    check(sd_opt_set_bool(opt.get(), "vae_conv_direct", false), "vae_conv_direct");
    check(sd_opt_set_string(opt.get(), "conv_direct_mode", "off"), "conv_direct_mode");
    check(sd_opt_set_int(opt.get(), "n_threads", 2), "threads");
    sd_ctx_t* ctx = nullptr;
    check(sd_dart_ctx_create_v2(opt.get(), &ctx), "load");
    if (!ctx || std::strcmp(sd_get_model_version_name(ctx), "Qwen Image 2.1") != 0)
        fail("verify Qwen Image 2.1 context");
    timing("load", start);
    return Context(ctx, sd_dart_exit_free);
}

struct Cancel {
    sd_ctx_t* ctx;
    bool fired = false;
};

void cancel_at_first_step(const sd_generation_progress_t* event, void* userdata) {
    auto& cancel = *static_cast<Cancel*>(userdata);
    if (!cancel.fired && std::strcmp(event->stage, "sampling") == 0 &&
        event->completed == 1) {
        cancel.fired = true;
        sd_dart_cancel_generation(cancel.ctx, SD_CANCEL_ALL);
    }
}

enum class Schedule { custom, ordinary, cancel };

void render(sd_ctx_t* ctx, const std::string& label, const std::string& dir,
            Schedule schedule = Schedule::custom, int width = 1024, int height = 1024) {
    const Options opt(sd_img_gen_opt_create(), sd_opt_free);
    if (!opt) fail("create image options");
    check(sd_opt_set_string(opt.get(), "prompt", kPrompt), "prompt");
    check(sd_opt_set_string(opt.get(), "negative_prompt", ""), "negative prompt");
    check(sd_opt_set_int(opt.get(), "width", width), "width");
    check(sd_opt_set_int(opt.get(), "height", height), "height");
    check(sd_opt_set_int(opt.get(), "seed", 1070), "seed");
    check(sd_opt_set_int(opt.get(), "batch_count", 1), "count");
    check(sd_opt_set_bool(opt.get(), "circular_x", false), "circular x");
    check(sd_opt_set_bool(opt.get(), "circular_y", false), "circular y");
    check(sd_opt_set_string(opt.get(), "sample.method", "euler"), "Euler");
    check(sd_opt_set_float(opt.get(), "sample.guidance.txt_cfg", 1.0), "guidance");
    if (schedule == Schedule::ordinary) {
        check(sd_opt_set_int(opt.get(), "sample.steps", 8), "steps");
    } else {
        check(sd_opt_set_floats(opt.get(), "sample.sigmas", kSigmas, 9), "sigmas");
    }

    Cancel cancellation{ctx};
    if (schedule == Schedule::cancel) {
        check(sd_ctx_set_progress_callback(ctx, cancel_at_first_step, &cancellation, nullptr),
              "register cancellation callback");
    }
    const auto start = Clock::now();
    sd_result_t* raw = nullptr;
    const auto status = sd_generate_image(ctx, opt.get(), &raw);
    const Result result(raw, sd_result_free);
    timing(label, start);
    if (schedule == Schedule::cancel) {
        check(sd_ctx_set_progress_callback(ctx, nullptr, nullptr, nullptr), "clear callback");
        if (!cancellation.fired || status != SD_STATUS_CANCELLED || result)
            fail("verify cancellation at step 1");
        return;
    }
    check(status, "generate");
    if (!result || sd_result_get_image_count(result.get()) != 1) fail("verify image count");
    const auto* image = sd_result_get_image(result.get(), 0);
    if (!image || sd_tensor_type(image) != SD_TENSOR_U8 ||
        sd_tensor_rank(image) != 3 || !sd_tensor_data(image))
        fail("verify interleaved image");
    const auto channels = sd_tensor_dim(image, 0);
    const auto actual_width = sd_tensor_dim(image, 1);
    const auto actual_height = sd_tensor_dim(image, 2);
    const auto bytes = sd_tensor_byte_size(image);
    std::cout << label << ": requested " << width << "x" << height
              << ", received " << actual_width << "x" << actual_height
              << "x" << channels << ", " << bytes << " bytes" << std::endl;
    const bool rounded = label == "rounded";
    if (channels != 4 ||
        actual_width != (rounded ? 512 : width) ||
        actual_height != (rounded ? 544 : height) ||
        bytes != static_cast<size_t>(actual_width) * actual_height * 4)
        fail("verify RGBA shape");
    std::ofstream output(dir + "/oracle-" + label + ".rgba", std::ios::binary);
    output.write(static_cast<const char*>(sd_tensor_data(image)), bytes);
    output.close();
    if (!output) fail("write RGBA");
}
}  // namespace

int main(int argc, char** argv) {
    if (argc < 5 || argc > 6) {
        std::cerr << "Usage: reference CHECKPOINT LLM DECODER OUTPUT_DIR [rounded|wrong-llm|wrong-taesd]\n";
        return EXIT_FAILURE;
    }
    const std::string mode = argc == 6 ? argv[5] : "";
    if (!mode.empty() && mode != "rounded" && mode != "wrong-llm" && mode != "wrong-taesd")
        return EXIT_FAILURE;
    sd_set_log_callback([](sd_log_level_t level, const char* message, void*) {
        if (level >= SD_LOG_INFO) std::fputs(message, stderr);
    }, nullptr, true);
    const std::string dir = argv[4];
    const auto decoder_key = mode == "wrong-taesd" ? "taesd_path" : "vae_path";
    auto ctx = load(argv[1], argv[2], argv[3], decoder_key);
    if (!mode.empty()) {
        if (mode == "rounded") {
            render(ctx.get(), "rounded", dir, Schedule::custom, 520, 528);
        } else {
            render(ctx.get(), mode, dir, Schedule::custom, 512, 512);
        }
        return EXIT_SUCCESS;
    }
    render(ctx.get(), "foliage", dir);
    render(ctx.get(), "repeat", dir);
    render(ctx.get(), "cancel-step-1", dir, Schedule::cancel);
    render(ctx.get(), "reuse", dir);
    render(ctx.get(), "ordinary", dir, Schedule::ordinary);
    ctx.reset();
    ctx = load(argv[1], argv[2], argv[3], decoder_key);
    render(ctx.get(), "reload", dir);
}
