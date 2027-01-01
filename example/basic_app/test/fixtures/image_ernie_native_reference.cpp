#include <chrono>
#include <cstring>
#include <cstdlib>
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

[[noreturn]] void fail(const char* operation) {
    const char* error = sd_get_last_error();
    std::cerr << operation << ": " << (error ? error : "") << '\n';
    std::exit(EXIT_FAILURE);
}

void check(sd_status_t status, const char* operation) {
    if (status != SD_STATUS_OK) {
        std::cerr << "Status " << static_cast<int>(status) << " from " << operation << '\n';
        fail(operation);
    }
}

void timing(const std::string& label, Clock::time_point start) {
    std::cout << label << " "
              << std::chrono::duration_cast<std::chrono::milliseconds>(
                     Clock::now() - start).count()
              << " ms" << std::endl;
}

Context load(char** argv, const char* backend, bool flash, bool direct) {
    const auto start = Clock::now();
    const Options opt(sd_ctx_opt_create(), sd_opt_free);
    if (!opt) fail("create context options");
    check(sd_opt_set_string(opt.get(), "diffusion_model_path", argv[1]), "diffusion");
    check(sd_opt_set_string(opt.get(), "llm_path", argv[2]), "llm");
    check(sd_opt_set_string(opt.get(), "vae_path", argv[3]), "vae");
    check(sd_opt_set_string(opt.get(), "backend", backend), "backend");
    check(sd_opt_set_bool(opt.get(), "eager_load", true), "eager_load");
    check(sd_opt_set_bool(opt.get(), "batched_cfg", false), "batched_cfg");
    check(sd_opt_set_bool(opt.get(), "auto_fit", true), "auto_fit");
    check(sd_opt_set_bool(opt.get(), "diffusion_flash_attn", flash), "diffusion_flash_attn");
    check(sd_opt_set_string(opt.get(), "flash_attn_mode", flash ? "off,diffusion=on" : "off"), "flash_attn_mode");
    check(sd_opt_set_bool(opt.get(), "vae_conv_direct", direct), "vae_conv_direct");
    check(sd_opt_set_string(opt.get(), "conv_direct_mode", direct ? "off,vae=on" : "off"), "conv_direct_mode");
    check(sd_opt_set_int(opt.get(), "n_threads", 2), "threads");
    sd_ctx_t* ctx = nullptr;
    check(sd_dart_ctx_create_v2(opt.get(), &ctx), "load");
    if (!ctx || std::strcmp(sd_get_model_version_name(ctx), "Ernie Image") != 0)
        fail("verify Ernie Image context");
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

void render(sd_ctx_t* ctx, int side, const std::string& path, bool cancel = false) {
    const char* prompt = side == 512
        ? "a red fox sitting in autumn leaves, sunlit forest, sharp photograph"
        : "a lovely cat holding a sign that says 'ernie.cpp', bright studio photo";
    const Options opt(sd_img_gen_opt_create(), sd_opt_free);
    if (!opt) fail("create image options");
    check(sd_opt_set_string(opt.get(), "prompt", prompt), "prompt");
    check(sd_opt_set_string(opt.get(), "negative_prompt", ""), "negative prompt");
    check(sd_opt_set_int(opt.get(), "width", side), "width");
    check(sd_opt_set_int(opt.get(), "height", side), "height");
    check(sd_opt_set_int(opt.get(), "seed", 42), "seed");
    check(sd_opt_set_int(opt.get(), "batch_count", 1), "count");
    check(sd_opt_set_bool(opt.get(), "circular_x", false), "circular x");
    check(sd_opt_set_bool(opt.get(), "circular_y", false), "circular y");
    check(sd_opt_set_int(opt.get(), "sample.steps", 8), "steps");
    check(sd_opt_set_float(opt.get(), "sample.guidance.txt_cfg", 1.0), "guidance");

    Cancel cancellation{ctx};
    if (cancel) {
        check(sd_ctx_set_progress_callback(ctx, cancel_at_first_step, &cancellation, nullptr),
              "register cancellation callback");
    }
    const auto start = Clock::now();
    sd_result_t* raw = nullptr;
    const auto status = sd_generate_image(ctx, opt.get(), &raw);
    const Result result(raw, sd_result_free);
    timing(path, start);
    if (cancel) {
        check(sd_ctx_set_progress_callback(ctx, nullptr, nullptr, nullptr),
              "clear callback");
        if (!cancellation.fired || status != SD_STATUS_CANCELLED || result)
            fail("verify cancellation at step 1");
        return;
    }
    check(status, "generate");
    if (!result || sd_result_get_image_count(result.get()) != 1) fail("verify image count");
    const auto* image = sd_result_get_image(result.get(), 0);
    const auto bytes = static_cast<size_t>(side) * side * 3;
    if (!image || sd_tensor_type(image) != SD_TENSOR_U8 ||
        sd_tensor_rank(image) != 3 || sd_tensor_dim(image, 0) != 3 ||
        sd_tensor_dim(image, 1) != side || sd_tensor_dim(image, 2) != side ||
        sd_tensor_byte_size(image) != bytes || !sd_tensor_data(image))
        fail("verify interleaved RGB");
    std::ofstream output(path, std::ios::binary);
    output.write(static_cast<const char*>(sd_tensor_data(image)), static_cast<std::streamsize>(bytes));
    output.close();
    if (!output) fail("write RGB");
}
}  // namespace

int main(int argc, char** argv) {
    const std::string backend = argc > 5 ? argv[5] : "MTL0";
    const std::string flash = argc > 6 ? argv[6] : "on";
    const std::string direct = argc > 7 ? argv[7] : "off";
    const std::string max_side = argc > 8 ? argv[8] : "1024";
    if (argc < 5 || argc > 9 || (flash != "on" && flash != "off") ||
        (direct != "on" && direct != "off") ||
        (max_side != "512" && max_side != "1024")) {
        std::cerr << "Usage: reference DIFFUSION LLM VAE OUTPUT_DIR "
                     "[BACKEND] [FLASH=on|off] [DIRECT=on|off] [MAX_SIDE=512|1024]\n";
        return EXIT_FAILURE;
    }
    const std::string dir = argv[4];
    auto ctx = load(argv, backend.c_str(), flash == "on", direct == "on");
    render(ctx.get(), 512, dir + "/oracle-fox.rgb");
    if (max_side == "1024") render(ctx.get(), 1024, dir + "/oracle-cat.rgb");
    render(ctx.get(), 512, dir + "/oracle-repeat.rgb");
    render(ctx.get(), 512, "cancel step 1", true);
    render(ctx.get(), 512, dir + "/oracle-reuse.rgb");
    ctx.reset();
    ctx = load(argv, backend.c_str(), flash == "on", direct == "on");
    render(ctx.get(), 512, dir + "/oracle-reload.rgb");
}
