#include <chrono>
#include <cstdint>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <memory>
#include <string>
#ifndef _WIN32
#include <sys/resource.h>
#endif
#include <vector>

#include "sd_dart_wrapper.h"
#include "stable-diffusion.h"

namespace {

constexpr int side = 512;
constexpr size_t rgb_bytes = side * side * 3;
using Tensor = std::unique_ptr<sd_tensor_t, decltype(&sd_tensor_free)>;
using Options = std::unique_ptr<sd_opt_t, decltype(&sd_opt_free)>;
using Context = std::unique_ptr<sd_ctx_t, decltype(&sd_dart_exit_free)>;
using Result = std::unique_ptr<sd_result_t, decltype(&sd_result_free)>;

[[noreturn]] void fail(const char* operation) {
    const char* error = sd_get_last_error();
    std::cerr << operation << " failed: " << (error ? error : "") << '\n';
    std::exit(EXIT_FAILURE);
}

void check(sd_status_t status, const char* operation) {
    if (status != SD_STATUS_OK) fail(operation);
}

Tensor read_rgb(const std::string& path) {
    std::ifstream input(path, std::ios::binary);
    std::vector<uint8_t> bytes(rgb_bytes);
    if (!input.read(reinterpret_cast<char*>(bytes.data()), static_cast<std::streamsize>(bytes.size())) ||
        input.peek() != std::ifstream::traits_type::eof()) {
        fail("read reference RGB");
    }
    const int64_t shape[] = {3, side, side};
    Tensor tensor(sd_tensor_create(SD_TENSOR_U8, 3, shape, bytes.data(), bytes.size()),
                  sd_tensor_free);
    if (!tensor) fail("create reference tensor");
    return tensor;
}

void render(sd_ctx_t* ctx, const char* prompt,
            const std::vector<const sd_tensor_t*>& refs, const std::string& path) {
    auto* opt = sd_img_gen_opt_create();
    const Options owned(opt, sd_opt_free);
    if (!opt) fail("create image options");
    check(sd_opt_set_string(opt, "prompt", prompt), "prompt");
    check(sd_opt_set_int(opt, "width", side), "width");
    check(sd_opt_set_int(opt, "height", side), "height");
    check(sd_opt_set_int(opt, "seed", 42), "seed");
    check(sd_opt_set_int(opt, "batch_count", 1), "count");
    check(sd_opt_set_int(opt, "sample.steps", 4), "steps");
    check(sd_opt_set_float(opt, "sample.guidance.txt_cfg", 1.0), "guidance");
    check(sd_opt_set_tensors(opt, "ref_images", refs.data(), refs.size()), "ref_images");

    sd_result_t* native = nullptr;
    const auto start = std::chrono::steady_clock::now();
    check(sd_dart_generate_image_v2(ctx, opt, &native), "generate");
    const Result result(native, sd_result_free);
    const auto elapsed = std::chrono::steady_clock::now() - start;
    if (!result || sd_result_get_image_count(result.get()) != 1) fail("read result");
    const auto* image = sd_result_get_image(result.get(), 0);
    if (!image || sd_tensor_type(image) != SD_TENSOR_U8 ||
        sd_tensor_rank(image) != 3 || sd_tensor_dim(image, 0) != 3 ||
        sd_tensor_dim(image, 1) != side || sd_tensor_dim(image, 2) != side ||
        sd_tensor_byte_size(image) != rgb_bytes || !sd_tensor_data(image)) {
        fail("verify result shape");
    }
    std::ofstream output(path, std::ios::binary);
    output.write(static_cast<const char*>(sd_tensor_data(image)), static_cast<std::streamsize>(rgb_bytes));
    output.close();
    if (!output) fail("write result");

    std::cout << "ORACLE " << refs.size() << " refs: "
              << std::chrono::duration_cast<std::chrono::milliseconds>(elapsed).count()
              << " ms";
#ifndef _WIN32
    rusage usage{};
    if (getrusage(RUSAGE_SELF, &usage) != 0) fail("measure peak RSS");
#if defined(__APPLE__)
    std::cout << "; peak RSS " << usage.ru_maxrss << " bytes";
#else
    std::cout << "; peak RSS " << usage.ru_maxrss << " KiB";
#endif
#endif
    std::cout << '\n';
}

}  // namespace

int main(int argc, char** argv) {
    const char* backend = argc > 7 ? argv[7] : "gpu";
    const std::string flash = argc > 8 ? argv[8] : "on";
    const std::string direct = argc > 9 ? argv[9] : "off";
    if (argc < 7 || argc > 10 || (flash != "on" && flash != "off") ||
        (direct != "on" && direct != "off")) {
        std::cerr << "Usage: reference MODEL LLM VAE FIXTURE_DIR EDIT_PROMPT ORDER_PROMPT "
                     "[BACKEND] [FLASH=on|off] [DIRECT=on|off]\n";
        return EXIT_FAILURE;
    }
    const std::string dir = argv[4];
    const auto circle = read_rgb(dir + "/circle-bar.rgb");
    const auto red = read_rgb(dir + "/red.rgb");
    const auto blue = read_rgb(dir + "/blue.rgb");

    auto* opt = sd_ctx_opt_create();
    const Options owned(opt, sd_opt_free);
    if (!opt) fail("create context options");
    check(sd_opt_set_string(opt, "diffusion_model_path", argv[1]), "transformer");
    check(sd_opt_set_string(opt, "llm_path", argv[2]), "text encoder");
    check(sd_opt_set_string(opt, "vae_path", argv[3]), "VAE");
    check(sd_opt_set_string(opt, "backend", backend), "backend");
    check(sd_opt_set_bool(opt, "eager_load", true), "eager load");
    check(sd_opt_set_bool(opt, "auto_fit", true), "automatic fit");
    check(sd_opt_set_bool(opt, "batched_cfg", false), "batched CFG");
    check(sd_opt_set_bool(opt, "diffusion_flash_attn", flash == "on"), "diffusion flash attention");
    check(sd_opt_set_bool(opt, "vae_conv_direct", direct == "on"), "VAE direct convolution");
    check(sd_opt_set_string(opt, "flash_attn_mode", flash == "on" ? "off,diffusion=on" : "off"), "flash attention");
    check(sd_opt_set_string(opt, "conv_direct_mode", direct == "on" ? "off,vae=on" : "off"), "direct convolutions");
    check(sd_opt_set_int(opt, "n_threads", 2), "threads");
    sd_ctx_t* native = nullptr;
    check(sd_dart_ctx_create_v2(opt, &native), "load");
    const Context ctx(native, sd_dart_exit_free);
    if (!ctx) fail("read context");
    render(ctx.get(), argv[5], {circle.get()}, dir + "/oracle-one.rgb");
    render(ctx.get(), argv[6], {red.get(), blue.get()}, dir + "/oracle-two.rgb");
}
