#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <windows.h>
#include <shellapi.h>
#endif
#include "stable-diffusion.h"

static void log_message(enum sd_log_level_t level, const char* text, void* data) {
    if (level >= SD_LOG_INFO) fprintf(stderr, "%s\n", text);
}

static void check(sd_status_t status) {
    if (status == SD_STATUS_OK) return;
    fprintf(stderr, "native status %d: %s\n", status, sd_get_last_error());
    exit(2);
}

#ifdef _WIN32
static FILE* open_output(const char* path) {
    int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
    if (!length) return NULL;
    wchar_t* wide = malloc(length * sizeof(*wide));
    if (!wide) return NULL;
    FILE* output = NULL;
    if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, wide, length)) {
        output = _wfopen(wide, L"wb");
    }
    free(wide);
    return output;
}
#else
static FILE* open_output(const char* path) {
    return fopen(path, "wb");
}
#endif

static int run_reference(int argc, char** argv) {
    if (argc != 7 && argc != 9 && argc != 10 && argc != 11) return 2;
    const int width = argc >= 9 ? atoi(argv[7]) : 512;
    const int height = argc >= 9 ? atoi(argv[8]) : 512;
    const bool flash = argc == 11 && strcmp(argv[10], "diffusion") == 0;
    if (argc == 11 && !flash && strcmp(argv[10], "off") != 0) return 2;
    if (width <= 0 || height <= 0) return 2;
    sd_set_log_callback(log_message, NULL, false);
    sd_ctx_opt_t* options = sd_ctx_opt_create();
    check(sd_opt_set_string(options, "model_path", argv[1]));
    check(sd_opt_set_string(options, "backend", argv[2]));
    if (argc == 10 || (argc == 11 && strcmp(argv[9], "auto") != 0)) {
        check(sd_opt_set_string(options, "prediction", argv[9]));
    }
    check(sd_opt_set_int(options, "n_threads", 2));
    check(sd_opt_set_bool(options, "diffusion_flash_attn", flash));
    const char* direct_vae = getenv("LLAMADART_DIFFUSERS_REFERENCE_DIRECT_VAE");
    const bool vae_conv_direct = direct_vae != NULL && strcmp(direct_vae, "1") == 0;
    check(sd_opt_set_bool(options, "vae_conv_direct", vae_conv_direct));
    check(sd_opt_set_string(options, "flash_attn_mode", flash ? "off,diffusion=on" : "off"));
    check(sd_opt_set_string(options, "conv_direct_mode", vae_conv_direct ? "off,vae=on" : "off"));
    check(sd_opt_set_bool(options, "eager_load", true));
    check(sd_opt_set_bool(options, "auto_fit", true));
    check(sd_opt_set_bool(options, "batched_cfg", false));
    sd_ctx_t* context = NULL;
    check(sd_ctx_create(options, &context));
    sd_opt_free(options);
    printf("commit=%s family=%s\n", sd_commit(), sd_get_model_version_name(context));
    fflush(stdout);
    sd_img_gen_opt_t* request = sd_img_gen_opt_create();
    check(sd_opt_set_string(request, "prompt", argv[5]));
    check(sd_opt_set_string(request, "negative_prompt", ""));
    check(sd_opt_set_int(request, "width", width));
    check(sd_opt_set_int(request, "height", height));
    check(sd_opt_set_int(request, "seed", 42));
    check(sd_opt_set_int(request, "batch_count", 1));
    check(sd_opt_set_bool(request, "circular_x", false));
    check(sd_opt_set_bool(request, "circular_y", false));
    check(sd_opt_set_int(request, "sample.steps", atoi(argv[3])));
    check(sd_opt_set_string(request, "sample.scheduler", "discrete"));
    check(sd_opt_set_float(request, "sample.guidance.txt_cfg", atof(argv[4])));
    check(sd_opt_set_string(request, "sample.method", "euler"));
    sd_result_t* result = NULL;
    check(sd_generate_image(context, request, &result));
    const sd_tensor_t* image = sd_result_get_image(result, 0);
    const size_t size = sd_tensor_byte_size(image);
    FILE* output = open_output(argv[6]);
    if (!output || size != (size_t)width * height * 3 ||
        fwrite(sd_tensor_data(image), 1, size, output) != size ||
        fclose(output) != 0) return 3;
    sd_result_free(result);
    sd_opt_free(request);
    sd_ctx_free(context);
    return 0;
}

int main(int argc, char** argv) {
#ifdef _WIN32
    wchar_t** wide = CommandLineToArgvW(GetCommandLineW(), &argc);
    if (!wide) return 2;
    char** utf8 = calloc(argc, sizeof(*utf8));
    if (!utf8) {
        LocalFree(wide);
        return 2;
    }
    int count = 0;
    for (; count < argc; ++count) {
        int length = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, wide[count],
                                         -1, NULL, 0, NULL, NULL);
        if (!length) break;
        utf8[count] = malloc(length);
        if (!utf8[count] ||
            !WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, wide[count],
                                 -1, utf8[count], length, NULL, NULL)) break;
    }
    int result = count == argc ? run_reference(argc, utf8) : 2;
    for (int i = 0; i < argc; ++i) free(utf8[i]);
    free(utf8);
    LocalFree(wide);
    return result;
#else
    return run_reference(argc, argv);
#endif
}
