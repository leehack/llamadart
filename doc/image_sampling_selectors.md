# Image sampler and scheduler qualification

The reference is `sd-cli` from
[stable-diffusion-native v0.5.0-1](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-1),
with its carry patches and upstream commit
`da52b0f2ccd6310d0466acc3add1402bdde4d3ed`. Build in that owner checkout
from the release tag with the recursive submodule initialized.

```bash
cmake -S . -B /path/to/reference-build -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DSD_BUILD_EXAMPLES=ON -DSD_METAL=ON -DSD_BUILD_SHARED_LIBS=ON \
  -DSD_OPENSSL=OFF -DSD_BUILD_BORINGSSL=OFF -DSD_WEBP=OFF -DSD_WEBM=OFF \
  -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DGGML_METAL_EMBED_LIBRARY=ON \
  -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_OSX_SYSROOT=macosx \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=13.3
cmake --build /path/to/reference-build --target sd-cli -j2
```

From the llamadart root, run the scenario once per checkpoint. Add
`--dry-run` to inspect the command before running it.

```bash
LLAMADART_IMAGE_SELECTOR_CLI=/path/to/sd-cli \
dart run tool/testing/run_local_e2e.dart --scenario image-sampling-selectors \
  --model-path /path/to/checkpoint
```

| Checkpoint | Pinned source revision | SHA-256 |
| --- | --- | --- |
| SDXS 512-DS, `sdxs-512-tinySDdistilled_Q8_0.gguf` | [concedo/sdxs-512-tinySDdistilled-GGUF](https://huggingface.co/concedo/sdxs-512-tinySDdistilled-GGUF/tree/3144d898d61492f8382ffcabec055733fc5b2a0e) | `409ab23582ee074c6b9d5395784fc0741b0599fb9d138686c69087c71678eb6a` |
| SD Turbo, `sd_turbo-f16-q8_0.gguf` | [Green-Sky/SD-Turbo-GGUF](https://huggingface.co/Green-Sky/SD-Turbo-GGUF/tree/19a31586d02d64a73b4419bc193b3ecfaf38e1f0) | `d50be7655f0a554cf8041c145d88b210bd5f3c545423119dee62ae08cae51580` |
| SD 1.5, `v1-5-pruned-emaonly.safetensors` | [stable-diffusion-v1-5](https://huggingface.co/stable-diffusion-v1-5/stable-diffusion-v1-5/tree/451f4fe16113bff5a5d2269ed5ad43b0592e9a14) | `6ce0161689b3853acaa03779ec93eafe75a02f4ced659bee03f50797806fa2fa` |

The scenario uses 512×512, seed 42, four threads, and disables flash attention,
direct convolutions and batched CFG. CPU requires exact RGB parity. Metal
requires exact replay through Dart and, against the reference, mean absolute
difference at most 1 and maximum difference at most 2 in byte values. At four
or more steps, the scenario also checks that each selector changes the
Euler/discrete baseline. The SD Turbo run verifies the typed AYS refusal
before trying Beta on the same engine. Each case reports RGB SHA-256,
differences, latency, and process RSS. The Dart RSS figure is sampled over
the generation with the model already loaded. The CLI RSS includes model load.

| Host/backend | SDXS 512-DS (1 step) | SD Turbo (4 steps) | SD 1.5 (10 steps) |
| --- | --- | --- | --- |
| macOS arm64 CPU | NOT_RUN | NOT_RUN | NOT_RUN |
| macOS arm64 Metal | NOT_RUN | NOT_RUN | NOT_RUN |

SDXL-Lightning and Z-Image-Turbo were unmeasured. No selector parity was
measured on iOS, Android, Linux, Windows or macOS x64. The five additions
throw `LlamaUnsupportedException` on Web.
