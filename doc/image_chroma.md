# Chroma1-HD text-to-image on macOS Metal

The qualified recipe is Chroma1-HD Q4_K_M with a T5 v1.1 XXL Q4_K_M encoder
and the 16-channel FLUX.1 VAE. It uses macOS arm64 Metal and the opt-in
`stable_diffusion` runtime. The three files can be passed in any order.
The runtime reports `Chroma`.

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

All three weights are available under Apache 2.0.

| Role | File and pinned source | SHA-256 |
| --- | --- | --- |
| `diffusionModel` | `Chroma1-HD-Q4_K_M.gguf` from [silveroxides/Chroma1-HD-GGUF](https://huggingface.co/silveroxides/Chroma1-HD-GGUF/tree/d3b77bf4eb5b84c0b50e9a1e83f6e8074ed85f82), based on [lodestones/Chroma1-HD](https://huggingface.co/lodestones/Chroma1-HD/tree/0e0c60ece1e82b17cb7f77342d765ba5024c40c0) | `086f561e371d442b82b2c3689149da75046754c62a35293932cda397fc2bf9d2` |
| `t5xxl` | `t5-v1_1-xxl-encoder-Q4_K_M.gguf` from [city96/t5-v1_1-xxl-encoder-gguf](https://huggingface.co/city96/t5-v1_1-xxl-encoder-gguf/tree/005a6ea51a7d0b84d677b3e633bb52a8c85a83d9) | `6be2b0b7e2de7cf2919340c88cb802a103a997ce46c53131cec91958c1db1af4` |
| `vae` | `ae.safetensors` from [second-state/FLUX.1-schnell-GGUF](https://huggingface.co/second-state/FLUX.1-schnell-GGUF/tree/8c45a2ba25e2d02bd34230989fb54983f39e44ec) | `afc8e28272cd15db3919bacdb6918ce9c1ed22e96cb12c4d5ed0fba823529e38` |

## Request and memory settings

Start at 512×512, 20 steps and `guidanceScale: 4.0`. Leave `sampler`,
`scheduler` and `flowShift` unset to use the runtime's Euler sampler, Flux
schedule and 1.0 flow shift. Width and height use multiples of 8. The same
request at 520×512 returned exactly 520×512. The runtime uses its default
diffusion attention mask (`chroma_use_dit_mask=true`).

The 8.19 GiB of weights give a Dart estimate of 10.74 GiB with weights
resident, or 2.55 GiB working memory if Metal streams weights from disk.
With auto-fit enabled and no modules assigned to the CPU, a known budget
below the resident estimate triggers a warning that streaming can slow
generation. The check refuses when that budget is below the streaming estimate. Actual memory depends on the device
and other processes, and the 16 GB configuration has no qualification run.

## Repeat the check

From the repository root, use the pinned Flutter SDK and set `WEIGHTS` to
the directory containing the three local files. The runner verifies file
hashes and writes PNGs to `build/image-chroma`. Set
`LLAMADART_IMAGE_OUTPUT_DIR` to choose another directory.

```bash
LLAMADART_CHROMA_T5XXL="$WEIGHTS/t5-v1_1-xxl-encoder-Q4_K_M.gguf" \
LLAMADART_CHROMA_VAE="$WEIGHTS/ae.safetensors" \
LLAMADART_CHROMA_DEVICE=gpu \
dart run tool/testing/run_local_e2e.dart --scenario image-chroma \
  --model-path "$WEIGHTS/Chroma1-HD-Q4_K_M.gguf"
```

Run with `--dry-run` first to see the test command and environment. The
scenario always checks missing encoder and missing VAE diagnostics. Set any
of the following optional paths to add a negative probe.

| Environment variable | Pinned input | Expected result |
| --- | --- | --- |
| `LLAMADART_CHROMA_WRONG_T5` | [Flan-T5-Small](https://huggingface.co/google/flan-t5-small/tree/0fc9ddf78a1e988dac52e2dac162b0ede4fd74ab) `model.safetensors` (`495fa51e204676f1a857a9fc13c4c89f3f5ba9f480b898cebca02add25e6d749`) | `LlamaModelException` before native load, naming its width 512 and the required 4096 |
| `LLAMADART_CHROMA_NON_T5_ENCODER` | [Qwen3-4B-Q4_K_M.gguf](https://huggingface.co/unsloth/Qwen3-4B-GGUF/blob/22c9fc8a8c7700b76a1789366280a6a5a1ad1120/Qwen3-4B-Q4_K_M.gguf) (`f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a`) | The pinned runtime loads and its generation failure surfaces as `LlamaInferenceException` |
| `LLAMADART_CHROMA_MISMATCHED_DECODER` | 32-channel FLUX.2 `vae.safetensors` (`868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3`) | `LlamaModelException` naming the incompatible latent-channel count |

Dart refuses a single text encoder at load when its header proves a T5 width
mismatch. The load-failure hint names the `t5xxl` role.

## Recorded Metal results

On an Apple M4 Max with 64 GiB and macOS 27.2.1, the test used Metal
device `MTL0`. Load took 13.478 s and reload took 32.666 s. The test
process peaked at 8.25 GiB RSS. An earlier direct Dart probe of the same
weights and runtime measured 8.81 GiB peak footprint. These figures are
observations from one machine.

| Output or operation | Size / steps | Elapsed |
| --- | --- | --- |
| Fox | 512×512 / 20 | 97.611 s |
| Same-seed repeat | 512×512 / 20 | 111.762 s |
| Cat holding a sign | 512×512 / 20 | 109.559 s |
| Non-square fox | 520×512 / 10 | 55.654 s |
| Cancel at step 2 | 512×512 / 20 requested | 15.948 s |
| Fox after cancel | 512×512 / 20 | 104.339 s |
| Fox after reload | 512×512 / 20 | 99.152 s |

The seed-42 fox PNG matched byte for byte on repeat, after cancellation,
and after reload. Its RGB SHA-256 matched upstream `sd-cli` at
`9a5bfbd482502537614b8e8505b7b8d2b01693e4de3b113b3afa429a70b72b3f`
with the same 512×512, 20-step, guidance-4 request. The images showed a red
fox among autumn leaves and a tabby holding a legible `chroma.cpp` sign.
The wrong-width T5 gave `LlamaModelException` in 6 ms and the scenario
exited normally.

## Qualification limits

Chroma1-Base, Chroma1-Flash, Chroma1-Radiance, legacy Chroma checkpoints,
other quantizations and tiny autoencoders are unqualified. The recipe has
no qualification for CPU, Vulkan, CUDA, other operating systems, mobile
or Web. Image editing, reference editing, ControlNet, hires fix, VAE tiling,
seamless textures, sampling previews, and LoRA are unavailable for this
recipe. Dart leaves Chroma's native mask options at their runtime defaults.
