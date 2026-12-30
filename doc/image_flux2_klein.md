# FLUX.2 klein 4B text-to-image

The qualified split recipes use the distilled or Base 4B Q4_0 transformer,
Qwen3-4B Q4_K_M, and a 32-channel FLUX.2 VAE on macOS arm64 Metal. Use
`ImageModelComponent.auto` or assign `diffusionModel`, `llm` and `vae`
explicitly. The qualification used
[stable-diffusion-native v0.5.0-6](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-6)
(owner `5f9f33a56790`, stable-diffusion.cpp `da52b0f2ccd6`).

## Weights

The [distilled 4B](https://huggingface.co/black-forest-labs/FLUX.2-klein-4B/tree/e7b7dc27f91deacad38e78976d1f2b499d76a294)
and [Base 4B](https://huggingface.co/black-forest-labs/FLUX.2-klein-base-4B/tree/a3b4f4849157f664bdbc776fd7453c2783562f4d)
models and all generation files below use Apache 2.0. The
[9B](https://huggingface.co/black-forest-labs/FLUX.2-klein-9B/blob/1498bcb8aaebb230bae82c34b02ecc4087beebac/LICENSE.md)
and [Base 9B](https://huggingface.co/black-forest-labs/FLUX.2-klein-base-9B/blob/8e4154e4c94c6eb08644d0761d404e1c28d325c2/LICENSE.md)
files are gated under the FLUX Non-Commercial License. Neither 9B variant
was tested.

| Role | Pinned file | SHA-256 |
| --- | --- | --- |
| `diffusionModel`, distilled | [flux-2-klein-4b-Q4_0.gguf](https://huggingface.co/leejet/FLUX.2-klein-4B-GGUF/blob/3b1f5a9dc3abb32238b053aeb3d823c30afdacbd/flux-2-klein-4b-Q4_0.gguf) | `d1023499ef3f2f82ff7c50e6778495195c1b6cc34835741778868428111f9ff4` |
| `diffusionModel`, Base | [flux-2-klein-base-4b-Q4_0.gguf](https://huggingface.co/leejet/FLUX.2-klein-base-4B-GGUF/blob/d12671125306ca6b5f6db1b33ed4c80c8511a53f/flux-2-klein-base-4b-Q4_0.gguf) | `c3a2854510677b7aa37dd7547d908c54889a76c6d6aa3ffe902fcaa092d1328b` |
| `llm` | [Qwen3-4B-Q4_K_M.gguf](https://huggingface.co/unsloth/Qwen3-4B-GGUF/blob/22c9fc8a8c7700b76a1789366280a6a5a1ad1120/Qwen3-4B-Q4_K_M.gguf) | `f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a` |
| `vae` | [flux2-vae.safetensors](https://huggingface.co/Comfy-Org/flux2-klein-4B/blob/5b3abca5c0dc1ecd4eaf3340868d09063fc1c965/split_files/vae/flux2-vae.safetensors) | `868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3` |
| Alternative `vae`, distilled | [full_encoder_small_decoder.safetensors](https://huggingface.co/black-forest-labs/FLUX.2-small-decoder/blob/a3efc24f613ef42d9428af62fdbd6f5fd8856c4a/full_encoder_small_decoder.safetensors) | `ea4273f02d1fafbf8e1d1c2cf6018ed8748652eb0bf34f2dd91171f16f15ab62` |

One transformer, the text encoder and the standard VAE total 5,293,871,164
bytes (4.93 GiB) on disk. The small-decoder alternative includes both the
encoder and the decoder. Automatic role assignment rejects the decoder-only
export before native load because its tensors do not identify a known image-model
file. With an explicit `vae` role, native loading fails with `LlamaModelException`.

| Negative probe | Pinned file | SHA-256 |
| --- | --- | --- |
| Wrong encoder width | [Qwen3-1.7B-Q4_K_M.gguf](https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/blob/d7f544eead698dbd1f15126ef60b45a1e1933222/Qwen3-1.7B-Q4_K_M.gguf) | `b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897` |
| Alternate wrong width | [SmolLM2-135M-Instruct-Q2_K.gguf](https://huggingface.co/unsloth/SmolLM2-135M-Instruct-GGUF/blob/9e6855bc4be717fca1ef21360a1db4b29d5c559a/SmolLM2-135M-Instruct-Q2_K.gguf) | `c53fe6626c7165ebfd8de5db22edc3f719b813da001e662bc5cb453f2540a076` |
| 16-channel VAE | [FLUX.1 ae.safetensors](https://huggingface.co/second-state/FLUX.1-schnell-GGUF/blob/8c45a2ba25e2d02bd34230989fb54983f39e44ec/ae.safetensors) | `afc8e28272cd15db3919bacdb6918ce9c1ed22e96cb12c4d5ed0fba823529e38` |
| 4-channel TAESD | [TAESD diffusion_pytorch_model.safetensors](https://huggingface.co/madebyollin/taesd/blob/614f76814bbe30edbe2e627ace1c2234c81a2c0e/diffusion_pytorch_model.safetensors) | `db169d69145ec4ff064e49d99c95fa05d3eb04ee453de35824a6d0f325513549` |
| Decoder-only export | [small_decoder.safetensors](https://huggingface.co/black-forest-labs/FLUX.2-small-decoder/blob/a3efc24f613ef42d9428af62fdbd6f5fd8856c4a/small_decoder.safetensors) | `ad783347747561d974f347f1b7377ebca15330621ace6a2e3f8dfaa83f5c211f` |

## Run on macOS arm64

Opt in to the `stable_diffusion` native runtime. Load the three files above
with `ImageGenerationEngine.load` and
`ImageModelParams(device: ComputeDevice.gpu, threads: 2)`. The qualification uses
512×512, seed 42, and the prompt “a red fox sitting in autumn leaves, sunlit
forest, sharp photograph”. Distilled uses 4 steps and guidance 1.0. Base uses
20 steps and guidance 4.0. Leave `sampler`, `scheduler`, and `flowShift` unset
for native Euler, the FLUX.2 schedule, and flow shift 1.0.

Run the two variants via the same local-only scenario. It verifies pinned file
hashes and starts a separate process for each variant. Use absolute paths for
all weights.

```bash
export LLAMADART_FLUX2_KLEIN_BASE=/models/flux-2-klein-base-4b-Q4_0.gguf
export LLAMADART_FLUX2_KLEIN_LLM=/models/Qwen3-4B-Q4_K_M.gguf
export LLAMADART_FLUX2_KLEIN_VAE=/models/flux2-vae.safetensors
export LLAMADART_FLUX2_KLEIN_WRONG_LLM=/models/Qwen3-1.7B-Q4_K_M.gguf
model=/models/flux-2-klein-4b-Q4_0.gguf

dart run tool/testing/run_local_e2e.dart \
  --scenario image-flux2-klein --model-path "$model" --dry-run
TMPDIR="$(mktemp -d)" /usr/bin/time -l \
  dart run tool/testing/run_local_e2e.dart \
  --scenario image-flux2-klein --model-path "$model"
```

Set `LLAMADART_FLUX2_KLEIN_OTHER_LLM`, `LLAMADART_FLUX2_KLEIN_WRONG_VAE`,
`LLAMADART_FLUX2_KLEIN_WRONG_TAESD`, and `LLAMADART_FLUX2_KLEIN_DECODER_ONLY`
to run the extra distilled refusals with the files in the probe table. Set
`LLAMADART_FLUX2_KLEIN_SMALL_DECODER` to render one extra distilled image
with the alternative full VAE. Images go to `build/image-flux2-klein` unless
`LLAMADART_IMAGE_OUTPUT_DIR` specifies a different directory.

Each variant checks automatic roles, Metal placement, varied RGB output,
byte equality on a same-seed repeat, cancellation during sampling, and
byte equality after reuse and reload. A verified encoder-width mismatch
throws `LlamaModelException` during load. Files with uninspectable widths
continue to native loading. A 520×520 request throws
`LlamaImageGenerationException` because both dimensions must be multiples
of 16. The recipe refuses SD-style image editing, hires fix, tiling,
previews, seamless textures and ControlNet, and exposes no LoRA support.
With v0.5.0-7 and the standard VAE it advertises the
[`flux2Klein` reference-editing recipe](image_reference_editing.md).
Base 4B has the same header layout as distilled 4B. Only distilled 4B was
measured for reference editing. The small-decoder VAE keeps text-to-image
support and advertises no reference-editing recipe.

## Observed runs

The test processes ran on an Apple M4 Max with 64 GiB RAM, macOS 27.2.1
(`26B131`), and Dart 3.13.1 from Flutter 3.47.1. Metal reported `MTL0`.
The published macOS arm64 archive SHA-256 was
`c55befaa6a9d686b2b8660c0d59bd102ae230eebbb6dc28cfcb2b2dc96da9b0b`, and
the extracted library SHA-256 was
`d4ce9cd5c19578fb5d59e7c39cf6193af639427244b279f894020bd74fdf6c0e`.
Dart rewrote the install name and signed the staged copy. Its Mach-O UUID
and all 24 file-backed sections matched the extracted library.

| Variant | Load | First / same seed / after cancel / reload | Stop after cancellation | Peak RSS through reload |
| --- | --- | --- | --- | --- |
| Distilled 4B | 11.227 s | 4.528 / 4.020 / 4.270 / 4.411 s | 0.784 s | 5.10 GiB |
| Base 4B | 5.376 s | 37.225 / 38.766 / 37.799 / 35.021 s | 1.674 s | 5.14 GiB |

Both processes cancelled after sampling step 1. Each variant's four PNGs
were byte-identical. Each initial PNG also matched its earlier run on the
same pin. Visual inspection showed a seated red fox in sunlit autumn
leaves for both variants. The optional full VAE with the small decoder
also produced a coherent fox image on distilled in 4.140 s and brought that
test process's peak RSS to 5.18 GiB. The scenario exited with status 0,
including the wrong-encoder load probes.

These are single-run observations. Three GPU utilization snapshots before
launch read 0%, and no other GPU compute workload was apparent. Peak RSS is
the test process's high-water mark. Load times exclude file hashing and can
benefit from filesystem cache warmth.

## Qualification scope

The qualification covers the pinned 4B distilled and Base text-to-image recipes
on macOS arm64 Metal. CPU inference, macOS x64, Linux and Windows,
Android and iOS, FP8, other transformer quantizations and both 9B variants
remain unqualified. Web image generation rejects this split recipe.
