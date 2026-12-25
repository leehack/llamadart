#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "stable-diffusion.h"

static void log_message(enum sd_log_level_t level, const char* text, void* data) {
    if (level >= SD_LOG_INFO) fprintf(stderr, "%s\n", text);
}

static void check(sd_status_t status) {
    if (status == SD_STATUS_OK) return;
    fprintf(stderr, "native status %d: %s\n", status, sd_get_last_error());
    exit(2);
}

int main(int argc, char** argv) {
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
    check(sd_opt_set_bool(options, "vae_conv_direct", false));
    check(sd_opt_set_string(options, "flash_attn_mode", flash ? "off,diffusion=on" : "off"));
    check(sd_opt_set_string(options, "conv_direct_mode", "off"));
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
    FILE* output = fopen(argv[6], "wb");
    if (!output || size != (size_t)width * height * 3 ||
        fwrite(sd_tensor_data(image), 1, size, output) != size ||
        fclose(output) != 0) return 3;
    sd_result_free(result);
    sd_opt_free(request);
    sd_ctx_free(context);
    return 0;
}
