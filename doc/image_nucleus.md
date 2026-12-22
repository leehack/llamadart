# Nucleus-Image text-to-image

The split recipe uses stable-diffusion-native `v0.5.0` (owner `fa19a7f98e26`)
and stable-diffusion.cpp `da52b0f2ccd6`. The macOS arm64 archive SHA-256 is
`0a3a157cdc65f6b900f5c3052ee985445f91e36d9c4a9d1692b7a2e36140f061`.
Use the Q5_1 transformer, the Qwen3-VL text encoder and the Qwen-Image full
VAE. The guarded built-in image path reads these published files directly.
The runtime defaults are Euler, a discrete schedule and flow shift 1.0.

## Weights

| Role | Pinned file | SHA-256 |
| --- | --- | --- |
| `diffusionModel` | [Nucleus-Image-Q5_1.gguf](https://huggingface.co/stduhpf/Nucleus-Image-sdcpp/blob/932ebda8391a1a6829407c34bd9637ea018e12f3/Nucleus-Image-Q5_1.gguf) | `ae1a3c955f441120fe017c46622b54352f8667257fd2c1d694bf52b2ec938163` |
| `llm` | [Qwen3VL-8B-Instruct-Q4_K_M.gguf](https://huggingface.co/Qwen/Qwen3-VL-8B-Instruct-GGUF/blob/f982a07559d4a2f6c8744d840bf6fccab30eea96/Qwen3VL-8B-Instruct-Q4_K_M.gguf) | `67d1659bfe71b89d50b45a4ad1a9e5b997e5bb16ce5da66a6a6167abd569e9e2` |
| `vae` | [qwen_image_vae.safetensors](https://huggingface.co/Comfy-Org/Qwen-Image/blob/1f12b17be14c89b026c51a91d67c32f84bb047bc/split_files/vae/qwen_image_vae.safetensors) | `a70580f0213e67967ee9c95f05bb400e8fb08307e017a924bf3441223e023d1f` |
| 4-channel negative probe | [TAESD diffusion_pytorch_model.safetensors](https://huggingface.co/madebyollin/taesd/blob/614f76814bbe30edbe2e627ace1c2234c81a2c0e/diffusion_pytorch_model.safetensors) | `db169d69145ec4ff064e49d99c95fa05d3eb04ee453de35824a6d0f325513549` |
| Same-width negative probe | [FLUX.1-schnell ae.safetensors](https://huggingface.co/second-state/FLUX.1-schnell-GGUF/blob/8c45a2ba25e2d02bd34230989fb54983f39e44ec/ae.safetensors) | `afc8e28272cd15db3919bacdb6918ce9c1ed22e96cb12c4d5ed0fba823529e38` |

Verify the file hashes with `shasum -a 256`. The three generation weights
total 17,974,243,782 bytes (16.7 GiB). The CPU memory check adds one quarter
of the weight bytes plus 512 MiB. This gives 23,004,675,639 bytes (about
21.4 GiB), so the default CPU check refuses a 16 GB Mac. Q5_1 is qualified.
The available Q8_0 GGUF and FP8 safetensors weights remain unqualified.

## Run on macOS

Set absolute paths. Run Metal and CPU in separate processes, one at a time.
The two probe paths are optional for a smoke run and required for the full
qualification. The test uses four threads and seed 42.

```bash
export LLAMADART_NUCLEUS_LLM=/models/Qwen3VL-8B-Instruct-Q4_K_M.gguf
export LLAMADART_NUCLEUS_VAE=/models/qwen_image_vae.safetensors
export LLAMADART_NUCLEUS_MISMATCHED_DECODER=/models/taesd.safetensors
export LLAMADART_NUCLEUS_WRONG_VAE=/models/flux-ae.safetensors
export LLAMADART_NUCLEUS_DEVICE=gpu  # Set cpu for the CPU leg.
model=/models/Nucleus-Image-Q5_1.gguf

dart run tool/testing/run_local_e2e.dart \
  --scenario image-nucleus --model-path "$model" --dry-run
TMPDIR="$(mktemp -d)" /usr/bin/time -l \
  dart run tool/testing/run_local_e2e.dart \
  --scenario image-nucleus --model-path "$model"
```

Use guidance 4.5 on both devices. The Metal run uses 768x768 and 24 steps.
The CPU run uses 512x512 and 8 steps to bound its runtime. Both request a cat
holding a sign that says `nucleus.cpp`. PNGs go to `build/image-nucleus`
unless `LLAMADART_IMAGE_OUTPUT_DIR` points to another directory. The log
records the runtime, backend, reported devices, load and image times, and
peak process RSS. Save the `time -l` peak memory footprint, exit status,
weight checksums and visual observations with the images and log.

The full run checks automatic roles with the text encoder passed first, the
runtime family, the selected backend, non-flat RGB output, cancellation after
a sampling step, reuse and reload. It expects typed refusals for image editing,
reference image editing, missing split components, a 4-channel decoder and a
16-channel VAE from the wrong architecture. Inspect the PNGs for the prompt on
Metal and image coherence on CPU. A valid run finishes with exit status 0.

## Observed runs

Both legs ran on an Apple M4 Max with 64 GiB RAM, macOS 27.2.1 (`26B131`),
and Dart 3.13.1 from Flutter 3.47.1. The family was `Nucleus-Image` and the
runtime enumerated `MTL0`, `BLAS` and `CPU`. The runtime version string was
`unknown`. The hook's pinned archive hash and the loaded macOS arm64 dylib
identified the runtime.

| Selection | Backend | Load (ms) | Initial / after cancel / reload (ms) | `ProcessInfo.maxRss` (bytes) | `time -l` launcher peak memory footprint (bytes) |
| --- | --- | --- | --- | --- | --- |
| `gpu` | `MTL0` | 38823 | 140629 / 149690 / 133734 | 18020827136 | 362365912 |
| `cpu` | `CPU` | 32078 | 464374 / 963867 / 507510 | 17723277312 | 362234840 |

These are individual observations on a shared host. The launcher footprint
and the Dart test process's peak RSS measure different processes.

Both runs exited 0 after cancellation, reuse, reload, typed editing refusals
and all five negative load probes. The missing and same-width wrong VAE were
refused by native VAE tensor validation. Dart refused the 4-channel TAESD
before native load. The three Metal PNGs show a tabby with a legible
`nucleus.cpp` sign. The three CPU PNGs show an orange tabby with a blank sign.
Linux, Windows, Vulkan, CUDA, Q8_0, FP8 safetensors, tiny autoencoders and
direct-C pixel parity remain unqualified for this recipe.
