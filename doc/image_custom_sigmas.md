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

The native source admits the generic solver families because their image
templates use the caller's full sigma vector as input to `sample`. SeFi-Image
still builds a semantic schedule, and PiD requires a reference image. Both
are refused. This scenario measures only the checkpoints above on macOS
arm64. Qwen Image 2.1 Turbo qualification remains in
[#1070](https://github.com/leehack/llamadart/issues/1070).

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
