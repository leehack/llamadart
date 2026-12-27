# Custom sigma schedule qualification

Use `sd-cli` built from the [v0.5.0-1 owner release](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-1)
with its carry patches, upstream stable-diffusion.cpp
`da52b0f2ccd6310d0466acc3add1402bdde4d3ed`, and ggml
`5db9ef67837ac4595b7d1470ef8070bf6c69b0f3`. See the
[selector qualification build instructions](image_sampling_selectors.md).

Run from the repository root, once per local checkpoint. Pass `--dry-run`
first to inspect the command.

```bash
LLAMADART_IMAGE_CUSTOM_SIGMAS_CLI=/path/to/sd-cli \
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-custom-sigmas --model-path /path/to/checkpoint
```

| Checkpoint | Source revision | SHA-256 | Sigmas | CFG |
| --- | --- | --- | --- | --- |
| SDXS 512-DS, `sdxs-512-tinySDdistilled_Q8_0.gguf` | [concedo/sdxs-512-tinySDdistilled-GGUF](https://huggingface.co/concedo/sdxs-512-tinySDdistilled-GGUF/tree/3144d898d61492f8382ffcabec055733fc5b2a0e) | `409ab23582ee074c6b9d5395784fc0741b0599fb9d138686c69087c71678eb6a` | 8, 0 | 1 |
| SD Turbo, `sd_turbo-f16-q8_0.gguf` | [Green-Sky/SD-Turbo-GGUF](https://huggingface.co/Green-Sky/SD-Turbo-GGUF/tree/19a31586d02d64a73b4419bc193b3ecfaf38e1f0) | `d50be7655f0a554cf8041c145d88b210bd5f3c545423119dee62ae08cae51580` | 12, 5, 1, 0 | 1 |
| SD 1.5, `v1-5-pruned-emaonly.safetensors` | [stable-diffusion-v1-5](https://huggingface.co/stable-diffusion-v1-5/stable-diffusion-v1-5/tree/451f4fe16113bff5a5d2269ed5ad43b0592e9a14) | `6ce0161689b3853acaa03779ec93eafe75a02f4ced659bee03f50797806fa2fa` | 12, 4, 0 | 7 |

The comparison uses Euler, 512×512, seed 42, and four threads, with flash
attention, direct convolution and batched CFG off. The native CLI receives
the levels through `--sigmas`. CPU requires exact RGB parity. Metal requires
exact Dart replay and CLI parity with mean absolute byte difference at most
one and maximum difference at most two. Both devices check that the custom
schedule changes the image relative to the runtime's default schedule at the
same step count. The test cancels a batch after sampling starts, then checks
reuse and progress through every step and into decoding.

## Model admission

The custom sigma allowlist is independent of sampler and scheduler
admission. The image templates pass the first supplied sigma to `add_noise`
and the vector to the generic solver. `components.cpp:269` delegates initial
noise to the selected denoiser. `sampling.cpp:40–85` passes the supplied
vector to the solver and forwards its per-step sigma and target to the
predictor. `dit.cpp:334–368` uses the selected denoiser for scaling and
timestep conversion, and passes that timestep to the model. Source paths
below refer to the pinned upstream revision. [Pinned source](https://github.com/leejet/stable-diffusion.cpp/tree/da52b0f2ccd6310d0466acc3add1402bdde4d3ed/src)

The following 48 families use the supplied schedule for initial noise and
conditioning. CompVis noise is `latent + sigma * noise` and flow noise is
`(1 - sigma) * latent + sigma * noise`. These are the implementations in
`runtime/denoiser.hpp:1266` and `:1359`. Prediction selection and family time
conversions are in `dgl/models/denoising_parameterization.cpp:53–108,160–175`.
Source inspection establishes admission. The three real checkpoints above
establish macOS arm64 parity. The [Qwen Image 2.1 Turbo recipe](image_qwen_turbo.md)
was measured on Linux x64 with an NVIDIA L4 (Vulkan) and one 512×512 CPU
run. Dart and the CLI matched every RGB byte in the two same-library
controls. The clean upstream CLI build differed numerically.

| Runtime family names | Initial noise | Native conditioning evidence |
| --- | --- | --- |
| SD 1.x, SD 1.x Inpaint, Instruct-Pix2Pix, SD 1.x Tiny UNet, SD 2.x, SD 2.x Inpaint, SD 2.x Tiny UNet, SDXS (512-DS), SDXS (09), SDXL, SDXL Inpaint, SDXL Instruct-Pix2Pix, SDXL (Vega), SDXL (SSD1B) | CompVis, including v/EDM variants | The CompVis log-sigma interpolation or EDM log conversion drives the UNet timestep embedding (`runtime/denoiser.hpp:1225,1304`, `unet.hpp:576,865`). |
| PixArt | CompVis | The linear-beta training grid drives the AdaLN timestep embedding (`denoising_parameterization.cpp:127`, `pixart.hpp:263,391`). |
| Chroma, Chroma Radiance, Flex.2, Flux, Flux Control, Flux Fill, Flux.2, Flux.2 klein, Ovis Image, Longcat-Image | Flow | `FluxFlowDenoiser` supplies sigma directly to the shared Flux runner. The Chroma and standard time embeddings both consume it (`denoiser.hpp:1480`, `flux.hpp:1032,1061,1660`). |
| Flux.3 Image Klein | Flow | Its denoiser inherits the direct sigma mapping. The runner embeds the current timestep and, for flow-map weights, the solver's target sigma (`denoiser.hpp:1493`, `dit.cpp:360,387`, `flux3.hpp:163,282`). |
| Krea2, Lens | Flow | Both use the direct Flux sigma mapping with their own embeddings (`krea2.hpp:657,797`, `lens.hpp:90,423`). |
| Anima, Boogu Image | Flow | The parameterization divides the flow timestep by 1000 before the runner embeds it (`denoising_parameterization.cpp:162–166`, `anima.hpp:518,731`, `boogu.hpp:164,833`). |
| Ernie Image | Flow | The flow timestep feeds the sinusoidal embedding and AdaLN modulation (`ernie_image.hpp:353,454`). |
| Fibo-2.0 | Flow | The current timestep feeds the noise refiner and image transformer. Reference tokens use their own clean embedding (`fibo2.hpp:313–318,396`). |
| HiDream O1 | Flow | The model embeds the reversed normalized timestep (`denoising_parameterization.cpp:168`, `hidream_o1.hpp:202,399,458`). |
| Ideogram 4, Ideogram 4.6 | Flow | Each version embeds its reversed timestep, using the normalized form for 4.6 (`denoising_parameterization.cpp:168–172`, `ideogram4.hpp:345–365,475,634`). |
| Iris-3B | Flow | Its pixel template and runner use the supplied noise level and embed the current timestep via the pixel-DiT time embedder (`image_pixel.dgl:41,57–58`, `iris.hpp:347,409–417`). |
| LLaDA-Image | Flow | The text-to-image runner sends the current timestep into its timestep embedder (`llada_image.hpp:198,526–529`). |
| Mage Flow | Flow | The runner derives the embedding from the supplied timestep at the checkpoint's trained BF16 precision (`mage_flow.hpp:29–38,130,157`). |
| Ming-Image | Flow | Its custom shift affects generated schedules. Explicit sigmas use inherited flow noise and the reversed timestep embedding (`denoiser.hpp:1374–1411`, `denoising_parameterization.cpp:171`, `ming_image.hpp:51,106`). |
| MOSS-Image | Flow | The runner forms sine and cosine features from the current timestep and uses them in model modulation (`moss_image.hpp:201–203,307–325`). |
| Nucleus-Image | Flow | The current flow timestep drives the model's time embedding (`nucleus_image.hpp:362,406,476`). |
| P-H3-Image | Flow | Family detection requires the audio projection and the single-frame VAE. With audio channels, the runner accepts only a single output head. It derives current and optional endpoint conditioning from the supplied sigmas, with sinusoidal embeddings or interpolated AdaLN curves (`model_loader.cpp:614–625`, `generation.cpp:94–104`, `minimax_h3.hpp:108–122,887–910,1478–1519,1590–1601`). |
| Qwen Image, Qwen Image Layered | Flow | The shared runner embeds the current timestep for the generated image tokens, including when the layered template is selected (`image_layered.dgl:33–46`, `qwen_image.hpp:116,463,720`). |
| Qwen Image 2.1 | Flow | The distinct 2.1 runner also embeds the current timestep (`qwen_image_2_1.hpp:326–327,557`). |
| SD3.x | Flow | The MMDiT runner consumes the supplied flow timestep in its timestep embedder (`mmdit.hpp:275,915,1008`). |
| Z-Image, Z-Image L2P | Flow | The runners embed the reversed flow timestep (`denoising_parameterization.cpp:171–172`, `z_image.hpp:847,1127`, `z_image_l2p.hpp:141,221`). |

| Refused family | Reason in the pinned runtime |
| --- | --- |
| MiniT2I | Initial noise is always `noise * 2` (`denoiser.hpp:1624–1630`). |
| SenseNova U1.5 | Initial noise scaling uses image size alone (`denoiser.hpp:1688–1697`). |
| MiniMax-H3-Image | Its six-head PDD bank chooses weights by snapping the current and target sigmas to a seven-point grid (`minimax_h3.hpp:121,743–761,803–808`). |
| SeFi-Image | The supplied vector controls texture sampling while a separate semantic schedule is generated (`image_sefi.dgl:54–60`). |
| PiD | Its native image path requires a reference image (`generation_image.cpp:237–241`). |

Web, video, upscaler and unrecognized families are also excluded.

## macOS arm64 results

Apple M4 Max, macOS 27.2.1 (26B131). All six pairs had exact RGB parity.
Both devices passed cancellation, reuse, progress and the same-step
default-schedule comparison for every checkpoint. All Metal replays matched.

- Runtime archive SHA-256: `7b8fc57b2ec4297417eea976d04dad3ac43bfa1725f78b4de3456ba32b569c8b`
- Extracted dylib SHA-256: `337d21c925e5c57d0d8c45882dd83d4a4de71698eff91cbf688ed8617cac2ac9`
- Dart-mapped dylib SHA-256: `5e8cc6dd695bf864a607260748a3394e628f5edfe472150430ba1f35be2fad8d`
- Reference CLI SHA-256: `28df85bec1273a419bfbc1a9dc13a6a68ffc958d7521b5a5a09e5f7685fa7b8b`

Dart rewrites the dylib install name and ad-hoc signature. Bytes from offset
3600 to the code signature at 76334576 matched the extracted dylib
(`c9547821a210cfd38221bd8d83839b46d788fe695a27f447d0c65b829a6c7fcf`).

Each row is one run. The RGB hash is shared by Dart and the reference.
Baseline MAE measures the change against the runtime's default schedule
at the same step count. RSS is in bytes. Dart was sampled during the
generation after model load. CLI latency and peak RSS include model load.

| Checkpoint | Backend | RGB SHA-256 | MAE / max | Baseline MAE | Dart ms / RSS | CLI ms / RSS |
| --- | --- | --- | --- | --- | --- | --- |
| SDXS 512-DS | CPU | `f525cf4886d2c48a23d99af2fd028b251e95cf6aace04d3ccebae507c008e868` | 0.00000 / 0 | 36.33236 | 3189 / 1635581952 | 4055 / 867598336 |
| SDXS 512-DS | MTL0 | `d0b28cd994c253cf094866ee08ce30792d4c968dda94377be6f80d78dc922c6a` | 0.00000 / 0 | 35.95517 | 121 / 1159102464 | 995 / 856686592 |
| SD Turbo | CPU | `d519e53cf68685a399eacd418c2181f5a5ac69cc87ed6622c26dbb922be062f9` | 0.00000 / 0 | 29.81108 | 30666 / 4230496256 | 31266 / 2268184576 |
| SD Turbo | MTL0 | `44c0e9192a5c5b9d00741cf06a805add62af556648e1e0d9da0cf5e95087d7e7` | 0.00000 / 0 | 29.71223 | 1156 / 2514157568 | 2456 / 2144927744 |
| SD 1.5 | CPU | `cb4c80cf83f422e42a8b007807afbd6db17c7ee40793e01d2aac6c9277b004aa` | 0.00000 / 0 | 27.08804 | 38798 / 5127962624 | 40289 / 3250929664 |
| SD 1.5 | MTL0 | `241248ac1d1e51316f0a1e6952142bb815865b9bb9d0365b1df994018ec3c1d3` | 0.00000 / 0 | 27.08947 | 1352 / 3422617600 | 2924 / 3071131648 |
