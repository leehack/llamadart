# Image sampler and scheduler qualification

The reference is `sd-cli` from
[stable-diffusion-native v0.5.0-1](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-1),
with its carry patches and upstream commit
`da52b0f2ccd6310d0466acc3add1402bdde4d3ed` and ggml
`5db9ef67837ac4595b7d1470ef8070bf6c69b0f3`. Build in that owner checkout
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

## macOS arm64 results

Host: Apple M4 Max, macOS 27.2.1 (26B131). The runtime archive
SHA-256 was `7b8fc57b2ec4297417eea976d04dad3ac43bfa1725f78b4de3456ba32b569c8b`.
Its dylib SHA-256 was `337d21c925e5c57d0d8c45882dd83d4a4de71698eff91cbf688ed8617cac2ac9`.
Dart changed the install name and ad-hoc signature. The mapped dylib SHA-256
was `0486d0da8dfec3914371b4f6fdf47ebc9889b71242b5bf76f927c1c5eea05d35`.
The Mach-O payload from offset 3600 through the start of the code signature
at 76334576 matched byte for byte
(`c9547821a210cfd38221bd8d83839b46d788fe695a27f447d0c65b829a6c7fcf`).
The reference CLI SHA-256 was
`28df85bec1273a419bfbc1a9dc13a6a68ffc958d7521b5a5a09e5f7685fa7b8b`.

| Checkpoint | CPU | Metal |
| --- | --- | --- |
| SDXS 512-DS | PASS, 6 exact RGB pairs | PASS, 6 exact RGB pairs |
| SD Turbo | PASS, 5 exact RGB pairs | PASS, 5 exact RGB pairs |
| SD 1.5 | PASS, 6 exact RGB pairs | PASS, 6 exact RGB pairs |

SD Turbo refused AYS with `LlamaUnsupportedException` on CPU and MTL0.

SDXL-Lightning and Z-Image-Turbo were unmeasured. No selector parity was
measured on iOS, Android, Linux, Windows or macOS x64. The five additions
throw `LlamaUnsupportedException` on Web.

### Case evidence

Each row is one measurement. RGB hashes match across Dart and the reference
unless both hashes are shown. RSS is in bytes. Baseline MAE compares the Dart
result with the Euler/discrete baseline on the same model and backend.

| Checkpoint | Backend | Sampler / scheduler | RGB SHA-256 | MAE / max | Baseline MAE | Dart ms / RSS | CLI ms / RSS |
| --- | --- | --- | --- | --- | --- | --- | --- |
| SDXS 512-DS | CPU | euler / discrete | `2341c77a64db2dbc56be4702c5ced5a6d25f5381d49ae05b4180d9a824c0157c` | 0.00000 / 0 | — | 3309 / 1634516992 | 4159 / 860930048 |
| SDXS 512-DS | CPU | dpm++2m_sde / discrete | `2341c77a64db2dbc56be4702c5ced5a6d25f5381d49ae05b4180d9a824c0157c` | 0.00000 / 0 | 0.00000 | 3301 / 1639317504 | 4121 / 867811328 |
| SDXS 512-DS | CPU | heun / discrete | `2341c77a64db2dbc56be4702c5ced5a6d25f5381d49ae05b4180d9a824c0157c` | 0.00000 / 0 | 0.00000 | 3246 / 1641529344 | 4072 / 862994432 |
| SDXS 512-DS | CPU | res_multistep / discrete | `2341c77a64db2dbc56be4702c5ced5a6d25f5381d49ae05b4180d9a824c0157c` | 0.00000 / 0 | 0.00000 | 3330 / 1643528192 | 4093 / 862208000 |
| SDXS 512-DS | CPU | euler / ays | `94f06e69216cbed2d872e0375f1b9e4f533252b4467a84636b62a5069e154d1d` | 0.00000 / 0 | 2.89211 | 3229 / 1646116864 | 4082 / 862765056 |
| SDXS 512-DS | CPU | euler / beta | `2341c77a64db2dbc56be4702c5ced5a6d25f5381d49ae05b4180d9a824c0157c` | 0.00000 / 0 | 0.00000 | 3211 / 1641660416 | 4043 / 864894976 |
| SDXS 512-DS | MTL0 | euler / discrete | `305f930e993dbb087ceef4d926a7e8c632970bbc11f5d721d078bbcb6fb7e361` | 0.00000 / 0 | — | 132 / 1156333568 | 1530 / 855687168 |
| SDXS 512-DS | MTL0 | dpm++2m_sde / discrete | `305f930e993dbb087ceef4d926a7e8c632970bbc11f5d721d078bbcb6fb7e361` | 0.00000 / 0 | 0.00000 | 115 / 1156120576 | 1009 / 856473600 |
| SDXS 512-DS | MTL0 | heun / discrete | `305f930e993dbb087ceef4d926a7e8c632970bbc11f5d721d078bbcb6fb7e361` | 0.00000 / 0 | 0.00000 | 117 / 1158217728 | 1014 / 856670208 |
| SDXS 512-DS | MTL0 | res_multistep / discrete | `305f930e993dbb087ceef4d926a7e8c632970bbc11f5d721d078bbcb6fb7e361` | 0.00000 / 0 | 0.00000 | 112 / 1160708096 | 990 / 855359488 |
| SDXS 512-DS | MTL0 | euler / ays | `3c83ca9d417cc103841021d84372a666c3ee444fde684ad60d3ff33c37ad5181` | 0.00000 / 0 | 0.25653 | 115 / 1158742016 | 1007 / 855883776 |
| SDXS 512-DS | MTL0 | euler / beta | `305f930e993dbb087ceef4d926a7e8c632970bbc11f5d721d078bbcb6fb7e361` | 0.00000 / 0 | 0.00000 | 116 / 1161478144 | 1005 / 854376448 |
| SD Turbo | CPU | euler / discrete | `3d404f83fef072773541d8335ccfe13949e3e19e5ece0ec26c907b40a7865415` | 0.00000 / 0 | — | 34809 / 4227727360 | 35972 / 2268528640 |
| SD Turbo | CPU | dpm++2m_sde / discrete | `11175c7eb2756c9cacf57816795aa67bebd701e4a5b34103dc61b501f721c7ec` | 0.00000 / 0 | 77.95886 | 34564 / 4232232960 | 36101 / 2266841088 |
| SD Turbo | CPU | heun / discrete | `bf02ac082c3a1ca14e4b458c35c77963daa7fadc0368d6fbfbd95c3fd4fb58b6` | 0.00000 / 0 | 44.41349 | 47767 / 4237803520 | 49841 / 2264104960 |
| SD Turbo | CPU | res_multistep / discrete | `3ab97821805767e9f2dfcbe46d0baf424bcf930e9b6ada5add0661cee1230488` | 0.00000 / 0 | 41.36959 | 34435 / 4240883712 | 36494 / 2310602752 |
| SD Turbo | CPU | euler / beta | `7b1723748ceba10c3dd9e05b994658cbfeefc283285cebd9f27c69e09a08d4c7` | 0.00000 / 0 | 22.45387 | 34850 / 4237393920 | 36062 / 2269446144 |
| SD Turbo | MTL0 | euler / discrete | `861b4d2fb8418289cb273066d42acac8b3ca22f7b2119cbaa58a919eea408e40` | 0.00000 / 0 | — | 1395 / 2518646784 | 2984 / 2150023168 |
| SD Turbo | MTL0 | dpm++2m_sde / discrete | `f00d4dfe4502f97e3f8f14a6553ff8a863dcadd123ddb6290f489339ef9940d1` | 0.00000 / 0 | 77.77052 | 1306 / 2515845120 | 2589 / 2143731712 |
| SD Turbo | MTL0 | heun / discrete | `3c101edbb68939bb63ef445ad415bd255ac2b4cece7945bec4d4a485d1af8957` | 0.00000 / 0 | 44.27914 | 1729 / 2519384064 | 3029 / 2144010240 |
| SD Turbo | MTL0 | res_multistep / discrete | `011bbc1f35523a275ab1593a21f90cd56fb301dc8984596afd799294ed8d30c0` | 0.00000 / 0 | 41.57267 | 1310 / 2524119040 | 2612 / 2143830016 |
| SD Turbo | MTL0 | euler / beta | `e8abfbc3a3a9099d9d59738cd48dfd1c575ef9bd4f8760e81fa9cd9122e70559` | 0.00000 / 0 | 22.54745 | 1313 / 2522611712 | 2584 / 2145976320 |
| SD 1.5 | CPU | euler / discrete | `755439edf33f93224acffb3ec77422fa1f607d10eb7f1b8b95e099dd716926ac` | 0.00000 / 0 | — | 128911 / 5125685248 | 130102 / 3243327488 |
| SD 1.5 | CPU | dpm++2m_sde / discrete | `906d8181baa79ed96a641f4837eab19884618ad5674bf62ccfc54c920a366628` | 0.00000 / 0 | 67.70531 | 129400 / 5137809408 | 135826 / 3242868736 |
| SD 1.5 | CPU | heun / discrete | `76d9f9c96efb205578455556a22b5f7f2853253975d2fcf935a9ae4f5001b1da` | 0.00000 / 0 | 21.90177 | 227214 / 5143887872 | 235477 / 3251552256 |
| SD 1.5 | CPU | res_multistep / discrete | `607c56b9503712bb34f65155ba4fcd246dc8b3ad008b8b13e86a1e634ad1ca38` | 0.00000 / 0 | 25.56723 | 128060 / 5144969216 | 130884 / 3256254464 |
| SD 1.5 | CPU | euler / ays | `52fc4c2226bbd2458dff75ee78a58ce6f8e295d71c67e6ed329a00aa1a057a21` | 0.00000 / 0 | 19.50904 | 127429 / 5137825792 | 130092 / 3259072512 |
| SD 1.5 | CPU | euler / beta | `ea075736d5ff3dbbe66effb98783b2294e51a3cb357f43c1166d5c7ecc3e2953` | 0.00000 / 0 | 8.68782 | 126697 / 5144477696 | 134864 / 3276832768 |
| SD 1.5 | MTL0 | euler / discrete | `640d7cd5fc1c1addcffc7caf233440f43ea1db7ac8c29a3b4e0231396de6c138` | 0.00000 / 0 | — | 3876 / 3437232128 | 5195 / 3070803968 |
| SD 1.5 | MTL0 | dpm++2m_sde / discrete | `d8b5ab72868a727d74ac40aac25a39ce392e40619297238bd5e680ab8060329d` | 0.00000 / 0 | 67.69242 | 3816 / 3432448000 | 5165 / 3079356416 |
| SD 1.5 | MTL0 | heun / discrete | `626dff897f3e72a8f2dd02afd94f8c78f4bda4d484256c2c74b1c2cf81abe88c` | 0.00000 / 0 | 21.86989 | 6596 / 3435134976 | 13732 / 3065774080 |
| SD 1.5 | MTL0 | res_multistep / discrete | `54a5c1a6529a2c5beeac3890d5c0daeec847515c712917f360f01c4044857304` | 0.00000 / 0 | 25.24959 | 3821 / 3259187200 | 5481 / 3078602752 |
| SD 1.5 | MTL0 | euler / ays | `77c9ca6887de03dc7caee1b9affebb34916265a6df0a76a71663cf51fef8064e` | 0.00000 / 0 | 19.61423 | 3827 / 3266904064 | 5386 / 3066068992 |
| SD 1.5 | MTL0 | euler / beta | `d33c63e507312df01fd250e09e2c420b34bdf5ce3c50cd503ee4ccbe02d5c35d` | 0.00000 / 0 | 8.65304 | 3818 / 3271131136 | 5426 / 3068985344 |
