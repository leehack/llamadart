# ERNIE-Image-Turbo text-to-image

The qualified recipe uses ERNIE-Image-Turbo Q4_K_M, Ministral-3-3B-Instruct-2512
Q4_K_M and the 32-channel FLUX.2 VAE on macOS arm64 Metal. Give the files to
`ImageGenerationModel` in any order and select `ComputeDevice.gpu`. The
runtime reports `Ernie Image`.

## Runtime and weights

The [stable-diffusion-native v0.5.0-9](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-9)
macOS arm64 bundle uses owner commit `d49497fad07b5628255e768f831ec84e5874db47`
and stable-diffusion.cpp `da52b0f2ccd6310d0466acc3add1402bdde4d3ed`.
All three weight files are Apache 2.0.

| Role | File and pinned source | SHA-256 |
| --- | --- | --- |
| `diffusionModel` | `ernie-image-turbo-Q4_K_M.gguf` from [unsloth/ERNIE-Image-Turbo-GGUF](https://huggingface.co/unsloth/ERNIE-Image-Turbo-GGUF/tree/a38270280633a5d318a9f51c18ef95eefb07c423) | `ed3e035b631da47b0469b314dcce0afc3618fc9386f1af3d3e28710181e21d93` |
| `llm` | `Ministral-3-3B-Instruct-2512-Q4_K_M.gguf` from [unsloth/Ministral-3-3B-Instruct-2512-GGUF](https://huggingface.co/unsloth/Ministral-3-3B-Instruct-2512-GGUF/tree/7564922f37fa5bbb62b87f09a55c12f1f91d7a6a) | `fd46fc371ff0509bfa8657ac956b7de8534d7d9baaa4947975c0648c3aa397f4` |
| `vae` | `split_files/vae/flux2-vae.safetensors` from [Comfy-Org/flux2-klein-4B](https://huggingface.co/Comfy-Org/flux2-klein-4B/tree/5b3abca5c0dc1ecd4eaf3340868d09063fc1c965) | `868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3` |

The weights total 6.99 GiB. Dart's load check estimates 9.23 GiB for resident
weights and 2.25 GiB when disk streaming is available. These are load
estimates. Metal compute buffers contribute to actual memory use.

## Request settings

Use 8 steps and `guidanceScale: 1.0`. Leave `sampler`, `scheduler` and
`flowShift` unset for Euler, the discrete schedule and flow shift 4.0.
Width and height must be multiples of 16. A 520×512 request throws
`LlamaImageGenerationException` because the runtime would round it up.

The header check refuses a verified encoder-width mismatch before loading
the native model. This recipe needs a 3072-wide encoder and a decoder for
32-channel latents. When both VAE and TAESD paths are present, the runtime
uses the TAESD and Dart checks that decoder's verified width.

## Repeat the check

Run from the repository root with the pinned Flutter SDK on `PATH`. Set
`WEIGHTS` to the directory containing the local files. The Dart scenario
checks the pinned weights and native payload, compares raw RGB with the
recorded C++ digests, and writes PNGs under `build/image-ernie`. Set
`LLAMADART_IMAGE_OUTPUT_DIR` to choose a different directory.
The reference digests come from an M4 Max. Another GPU can render different
pixels.

```bash
export LLAMADART_ERNIE_LLM="$WEIGHTS/Ministral-3-3B-Instruct-2512-Q4_K_M.gguf"
export LLAMADART_ERNIE_VAE="$WEIGHTS/flux2-vae.safetensors"
export LLAMADART_ERNIE_WRONG_LLM="$WEIGHTS/SmolLM2-135M-Instruct-Q2_K.gguf"
dart run tool/testing/run_local_e2e.dart --scenario image-ernie --backend metal \
  --model-path "$WEIGHTS/ernie-image-turbo-Q4_K_M.gguf" --dry-run
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart --scenario image-ernie --backend metal \
  --model-path "$WEIGHTS/ernie-image-turbo-Q4_K_M.gguf"
```

The tests always verify missing encoder and missing VAE diagnostics and
require SmolLM2 for a real encoder mismatch. Set another path below to
extend the refusals. These inputs are used only with an expectation of
`LlamaModelException` before native context creation.

| Environment variable | Pinned input | SHA-256 | Expected mismatch |
| --- | --- | --- | --- |
| `LLAMADART_ERNIE_WRONG_LLM` | `SmolLM2-135M-Instruct-Q2_K.gguf` from [unsloth/SmolLM2-135M-Instruct-GGUF](https://huggingface.co/unsloth/SmolLM2-135M-Instruct-GGUF/tree/9e6855bc4be717fca1ef21360a1db4b29d5c559a) | `c53fe6626c7165ebfd8de5db22edc3f719b813da001e662bc5cb453f2540a076` | Width 576 vs 3072 |
| `LLAMADART_ERNIE_QWEN_LLM` | `Qwen3-4B-Q4_K_M.gguf` from [unsloth/Qwen3-4B-GGUF](https://huggingface.co/unsloth/Qwen3-4B-GGUF/tree/22c9fc8a8c7700b76a1789366280a6a5a1ad1120) | `f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a` | Width 2560 vs 3072 |
| `LLAMADART_ERNIE_WRONG_VAE` | `ae.safetensors` from [second-state/FLUX.1-schnell-GGUF](https://huggingface.co/second-state/FLUX.1-schnell-GGUF/tree/8c45a2ba25e2d02bd34230989fb54983f39e44ec) | `afc8e28272cd15db3919bacdb6918ce9c1ed22e96cb12c4d5ed0fba823529e38` | 16 vs 32 channels |
| `LLAMADART_ERNIE_WRONG_TAESD` | `diffusion_pytorch_model.safetensors` from [madebyollin/taesd](https://huggingface.co/madebyollin/taesd/tree/614f76814bbe30edbe2e627ace1c2234c81a2c0e) | `db169d69145ec4ff064e49d99c95fa05d3eb04ee453de35824a6d0f325513549` | 4 vs 32 channels |

To repeat the direct C++ run, set `BUNDLE` to the extracted published
macOS arm64 bundle with its `include/` and `lib/` directories. Run the
reference and Dart processes one at a time.

```bash
OUT="$(mktemp -d)"
clang++ -std=c++17 -I"$BUNDLE/include" \
  example/basic_app/test/fixtures/image_ernie_native_reference.cpp \
  -L"$BUNDLE/lib" -Wl,-rpath,"$BUNDLE/lib" -lstable-diffusion -o "$OUT/reference"
/usr/bin/time -l "$OUT/reference" "$WEIGHTS/ernie-image-turbo-Q4_K_M.gguf" \
  "$LLAMADART_ERNIE_LLM" "$LLAMADART_ERNIE_VAE" "$OUT"
shasum -a 256 "$OUT"/oracle-*.rgb
for replay in repeat reuse reload; do
  cmp "$OUT/oracle-fox.rgb" "$OUT/oracle-$replay.rgb"
done
```

## Observed Metal run on v0.5.0-7

Apple M4 Max with 64 GiB, macOS 27.2.1 (26B131), Dart 3.13.1 from Flutter
3.47.1, and Metal `MTL0`. Both runs used two threads and seed 42. The
reference used the published dylib. Dart's staged dylib had the same
Mach-O section and link data payload after the SDK rewrote and signed it.

| Runtime input | Identity |
| --- | --- |
| macOS arm64 archive SHA-256 | `7a635ac76c881082fe3ac876a2c3ac435b680cb6c649bcb08a7f3018498bee45` |
| Published dylib SHA-256 | `4350a653e6677a0f0a077aa817a2f9624b4bab0e853ff05df99a662aaea341dc` |
| Published dylib Mach-O UUID | `7540CADD-DD30-32AC-AE93-D50DCE0D1700` |
| Dart-staged dylib SHA-256 (this run only; re-signing changes it) | `67fab86c68a39f333db125c4d12e5ff691e3b7036d784ca88d8d04243d101bf1` |
| Matching Mach-O payload SHA-256 | `4b26d88984e970a24ba03d3a2e1f340aa9a9172dde6ed2533b65997e01488270` |

| Size | Prompt | Direct C++ and Dart RGB SHA-256 |
| --- | --- | --- |
| 512×512 | a red fox sitting in autumn leaves, sunlit forest, sharp photograph | `3d65c0ab2584583148cbe93e716ea664854264b244643456e873f4ed0abbbc1e` |
| 1024×1024 | a lovely cat holding a sign that says 'ernie.cpp', bright studio photo | `8c8c90893b5e7e002c739307dca612752a732cd73e27aab8192758a0026749bf` |

The 512×512 image shows a seated red fox in a golden autumn forest. The
1024×1024 image shows an orange and white tabby in a studio holding a
cardboard sign with `ernie.` and `cpp` on separate lines.

| Operation | Direct C++ | Dart |
| --- | ---: | ---: |
| Load | 11.794 s | 12.663 s |
| First 512×512 | 15.048 s | 14.331 s |
| First 1024×1024 | 70.787 s | 68.202 s |
| Same-seed 512×512 repeat | 16.505 s | 15.217 s |
| Cancel after step 1 | 2.051 s | 3.951 s |
| 512×512 after cancellation | 19.177 s | 16.042 s |
| Reload | 10.460 s | 9.678 s |
| 512×512 after reload | 19.923 s | 15.568 s |
| Peak process RSS | 7.24 GiB | 7.28 GiB |

The Dart PNGs decoded to the same RGB bytes as the C++ reference at both
sizes. The four 512×512 Dart PNGs also matched byte for byte. Both processes
exited successfully. Dart refused SmolLM2 and Qwen3 before native load.
Missing LLM and VAE roles produced their respective diagnostic hints.
Decoder mismatch coverage used unit fixtures. The optional real VAE and
TAESD probes were unavailable.

The v0.5.0-9 Dart replay on the same M4 Max reproduced both RGB hashes and
the byte-identical 512×512 repeat, reuse and reload.

## Linux and Windows x64 Vulkan

Use [v0.5.0-9](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-9)
and the same weights and default model options. Select `[vulkan]` via
`hooks.user_defines.llamadart.llamadart_stable_diffusion_backends` in
`example/basic_app/pubspec.yaml`. Use the same release archive for
the direct C++ program and Dart. Pick the Vulkan slot reported for the
GPU, such as `Vulkan0`. On NVIDIA, Dart enables diffusion flash attention
and direct VAE convolution by default.

Build the reference from the repository root. Set `runtime` to the
extracted archive, `scratch` to a scratch directory and `fixtures` to
`example/basic_app/test/fixtures`.

```sh
c++ -std=c++17 -O2 -I"$runtime/include" -L"$runtime/lib" \
  -Wl,-rpath,"$runtime/lib" "$fixtures/image_ernie_native_reference.cpp" \
  -lstable-diffusion -o "$scratch/ernie-reference"
```

In Windows x64 Developer PowerShell:

```powershell
cl.exe /nologo /std:c++17 /O2 /EHsc /DSD_BUILD_SHARED_LIB "/I$runtime\include" `
  "/Fo$scratch\ernie-reference.obj" "/Fe$runtime\lib\ernie-reference.exe" `
  "$fixtures/image_ernie_native_reference.cpp" "$runtime/lib/stable-diffusion.lib" `
  /link /MACHINE:X64
```

Run the program with `DIFFUSION LLM VAE OUTPUT_DIR Vulkan0 on on 1024`.
Set `LLAMADART_ERNIE_NATIVE_DIR` to the output directory and substitute
`--backend vulkan` in the Dart command above. The runner requires the
512×512 fox and 1024×1024 cat RGB files. Dart compares the default renders
and the 512×512 flash-attention-off control with the C++ outputs. Initial
Vulkan limits are RGB MAE below 12 overall and below 48 in every 32×32
tile. Keep the default 512×512 repeats byte-identical.

### Observed Vulkan runs

Both sizes passed on stable-diffusion-native v0.5.0-8 at
`2a858e82272ec3594d9c69d379366632c34a5a5e` ([PR #3512](https://github.com/leehack/llamadart/pull/3512)).
Default Dart and direct C++ RGB matched exactly at 512×512 and 1024×1024
on each host. The flash-off MAE is measured at 512×512.

The Vulkan image results carry forward to v0.5.0-9 without a Vulkan rerun.
The Metal replay verified that the new backend-independent header check
accepts the same hash-pinned VAE, the mapping change copies the same
tensor bytes, and this recipe does not use the IP-Adapter program.

| Host and driver | C++ / Dart wall time | Flash-off MAE, overall / worst tile | Peak VRAM |
| --- | ---: | ---: | ---: |
| Linux x64 NVIDIA L4, 23,034 MiB, 580.196.11 | 82 / 306 s | 2.9651 / 16.5394 | 9,698 MiB |
| Windows x64 NVIDIA RTX 2080, 8 GB, 621.47 | 126 / 290 s | 3.9122 / 23.0977 | 7,633 MiB total |

| Host | Fox 512×512 RGB SHA-256 | Cat sign 1024×1024 RGB SHA-256 |
| --- | --- | --- |
| Linux L4 | `89548a6205c3260671ed2f57cfa99340d6118d9a3a0f4216fe67cc8a7bbf0894` | `04c45a94c51b525ee0c5199ea6a4e0db2791dddde4f9d0461053eb8fc77eefe1` |
| Windows RTX 2080 | `4e5bf7dec2ca5df7bdc6ad319035bede44bc7e1e4a2419343c208e36458f89f1` | `9ec6bbc55a2ebf6950aba5ec06b8cc581f42932916bda36c31294af95a80f455` |

ERNIE needed nearly all the available VRAM on the 8 GB RTX 2080. The
7,633 MiB peak includes about 840 MiB used by other programs. The
1024×1024 render fit, so the OOM fallback and same-engine recovery after
OOM were untested. Windows recorded no Event 4101 or `nvlddmkm`
events. MSVC 19.44.35223 built the reference without warnings.
Both runs skipped the optional wrong-VAE and wrong-TAESD refusals because
those files were unavailable.

Start with both sizes. If the 8 GB run runs out of memory at 1024×1024,
regenerate the C++ oracle with final argument `512` and run Dart with
`LLAMADART_ERNIE_SKIP_1024=1`. This skips 1024×1024 RGB parity and still
requires an allocation failure at that size and an identical 512×512 render
on the same engine. The test accepts `LlamaImageOutOfMemoryException` or
the generic `LlamaInferenceException`, each only with an explicit Vulkan
allocation failure in the native log of that request. See [#3498](https://github.com/leehack/llamadart/issues/3498).
Record the GPU and VRAM.
Timeouts, device loss and driver resets fail the run.

## Qualification limits

Qualification covers only the pinned Turbo Q4_K_M text-to-image recipe
on macOS arm64 Metal, Linux x64 NVIDIA L4 Vulkan and Windows x64 NVIDIA
RTX 2080 Vulkan. Base, other quantizations, BF16 and FP8 transformers,
TAESD, CPU, other GPU backends and Web are unqualified. The Web image
runtime refuses this split recipe.
Image editing, reference editing, ControlNet, IP-Adapter, hires fix, VAE
tiling, seamless textures, sampling previews, LoRA and AYS are unavailable.
