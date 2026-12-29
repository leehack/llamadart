# PixArt-Σ text-to-image on macOS Metal

The qualified recipe is PixArt-Σ XL-2 1024-MS (the official F32 transformer)
with a T5 v1.1 XXL Q4_K_M encoder and the repository's 4-channel VAE. It uses
macOS arm64 Metal and the opt-in `stable_diffusion` runtime. The three files
can be passed in any order. The runtime reports `PixArt`.

## Runtime and weights

The qualification used the [stable-diffusion-native v0.5.0-6](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-6)
archive from owner commit `5f9f33a56790e610eb123e8e83a0b5646dd77cfe`
and upstream [stable-diffusion.cpp da52b0f2ccd6](https://github.com/leejet/stable-diffusion.cpp/tree/da52b0f2ccd6310d0466acc3add1402bdde4d3ed).
The macOS arm64 archive SHA-256 is
`c55befaa6a9d686b2b8660c0d59bd102ae230eebbb6dc28cfcb2b2dc96da9b0b`.
The extracted dylib SHA-256 is
`d4ce9cd5c19578fb5d59e7c39cf6193af639427244b279f894020bd74fdf6c0e`.
Dart reports the staged dylib hash separately because it rewrites and signs
the Mach-O library during launch.

The transformer and VAE are under the
[CreativeML Open RAIL++-M licence](https://huggingface.co/PixArt-alpha/PixArt-Sigma-XL-2-1024-MS/tree/e102b3591cc82e97071b8b4cb90d834d0c487207),
which restricts some uses. The T5 encoder is under Apache 2.0.

| Role | File and pinned source | SHA-256 |
| --- | --- | --- |
| `diffusionModel` | `transformer/diffusion_pytorch_model.safetensors` (2,443,492,488 bytes) from [PixArt-alpha/PixArt-Sigma-XL-2-1024-MS](https://huggingface.co/PixArt-alpha/PixArt-Sigma-XL-2-1024-MS/tree/e102b3591cc82e97071b8b4cb90d834d0c487207) | `2fa4dee9229c02b03163f57bdb8e80c7a5ee364b7161796abe9c05e8dd13f239` |
| `t5xxl` | `t5-v1_1-xxl-encoder-Q4_K_M.gguf` from [city96/t5-v1_1-xxl-encoder-gguf](https://huggingface.co/city96/t5-v1_1-xxl-encoder-gguf/tree/005a6ea51a7d0b84d677b3e633bb52a8c85a83d9) | `6be2b0b7e2de7cf2919340c88cb802a103a997ce46c53131cec91958c1db1af4` |
| `vae` | `vae/diffusion_pytorch_model.safetensors` (334,643,238 bytes) from the same PixArt revision | `1b909373b28f2137098b0fd9dbc6f97f8410854f31f84ddc9fa04b077b0ace2c` |

## Request settings

Use 1024×1024, 20 steps and `guidanceScale: 4.5`. Leave `sampler`,
`scheduler` and `flowShift` unset to use the runtime's Euler sampler and
discrete schedule. Width and height must be multiples of 16: the runtime
rounds other sizes up, so `llamadart` refuses them. Smaller sizes such as
512×512 run on this checkpoint but give badly degraded images.

The three files total 5.28 GiB.

## Repeat the check

From the repository root, use the pinned Flutter SDK and set `WEIGHTS` to
the directory containing the three local files, renamed as below. The runner
verifies file hashes and writes PNGs to `build/image-pixart`. Set
`LLAMADART_IMAGE_OUTPUT_DIR` to choose another directory.

```bash
LLAMADART_PIXART_T5XXL="$WEIGHTS/t5-v1_1-xxl-encoder-Q4_K_M.gguf" \
LLAMADART_PIXART_VAE="$WEIGHTS/pixart-sigma-vae.safetensors" \
LLAMADART_PIXART_DEVICE=gpu \
dart run tool/testing/run_local_e2e.dart --scenario image-pixart \
  --model-path "$WEIGHTS/pixart-sigma-transformer.safetensors"
```

Run with `--dry-run` first to see the test command and environment. The
scenario always checks missing encoder and missing VAE diagnostics. Set
either of the following optional paths to add a negative probe.

| Environment variable | Pinned input | Expected result |
| --- | --- | --- |
| `LLAMADART_PIXART_WRONG_T5` | [Flan-T5-Small](https://huggingface.co/google/flan-t5-small/tree/0fc9ddf78a1e988dac52e2dac162b0ede4fd74ab) `model.safetensors` (`495fa51e204676f1a857a9fc13c4c89f3f5ba9f480b898cebca02add25e6d749`) | `LlamaModelException` before native load, naming its width 512 and the required 4096. Without the check the process aborts in the first sampling step |
| `LLAMADART_PIXART_MISMATCHED_DECODER` | 32-channel FLUX.2 `vae.safetensors` (`868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3`) | The pinned runtime fails to load the files, as `LlamaModelException` |

## Recorded Metal results

On an Apple M4 Max with 64 GiB and macOS 27.2.1, the test used Metal
device `MTL0`. Load took 6.625 s and reload took 17.916 s. The test process
peaked at 5.42 GiB RSS. These figures are observations from one machine that
was also running other work, which the later, slower renders may reflect.

| Output or operation | Size / steps | Elapsed |
| --- | --- | --- |
| Fox | 1024×1024 / 20 | 39.949 s |
| Same-seed repeat | 1024×1024 / 20 | 39.430 s |
| Cat holding a sign | 1024×1024 / 20 | 41.132 s |
| Non-square fox | 1040×1024 / 10 | 37.829 s |
| Cancel at step 2 | 1024×1024 / 20 requested | 11.221 s |
| Fox after cancel | 1024×1024 / 20 | 72.881 s |
| Fox after reload | 1024×1024 / 20 | 72.674 s |

The seed-42 fox PNG matched byte for byte on repeat, after cancellation, and
after reload. Its RGB SHA-256,
`99f140d7c87e6ae19e4f6f4c6b94a7ec803906d84e14d4ea5b4de942474e35f4`, matched a
direct C API run of the published dylib on the same files and request. The
scenario pins that hash from an M4 Max; another GPU may render different pixels.
The images showed a red fox among autumn leaves and a tabby holding a sign; the
sign's requested word was not legible. A 1032×1024 request was refused. The
wrong-width T5 gave `LlamaModelException` in 5 ms and the scenario exited
normally. The optional mismatched-decoder probe was not run.

## Qualification limits

| Checkpoint | Status |
| --- | --- |
| PixArt-Σ XL-2 1024-MS | Qualified |
| PixArt-Σ 512-MS, 2K-MS and 256 | Same tensor layout; not run, unqualified |
| PixArt-α XL-2 1024-MS and LCM 1024 | The runtime detects them and picks their VAE scale; it ignores their resolution and aspect-ratio conditioning weights; not run, unqualified |
| PixArt-α XL-2 512 | Does not work through `llamadart`: it needs the runtime option `pixart_vae_scale_factor=0.18215`, which `llamadart` cannot pass, so it decodes with the wrong scale |

Quantized transformers, other encoder quantizations, TAESD decoders, CPU,
Vulkan, CUDA, other operating systems, mobile and Web are unqualified. Image
editing, reference editing, ControlNet, hires fix, VAE tiling, seamless
textures, sampling previews and LoRA are unavailable for this recipe.
