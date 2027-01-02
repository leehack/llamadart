# Qwen Image 2.1 Turbo text-to-image

The pinned Q8_0 recipe uses the eight-step custom sigma schedule, Euler
and guidance 1. Both output dimensions must be multiples of 32. The
runtime rounded a 520×528 request to 512×544. Dart now throws
`LlamaImageGenerationException` for those dimensions before sampling.

Qwen Image 2.1 uses a 4096-wide text encoder and a decoder for 64-channel
latents. Dart throws `LlamaModelException` before native load when the
headers prove a mismatch. If both a VAE and TAESD are supplied, the
runtime uses the TAESD and Dart checks that decoder.

## Weights

Use the pinned files directly. Verify them with `sha256sum`.

| Role | Pinned file | SHA-256 |
| --- | --- | --- |
| Denoiser | [Qwen-Image-2.1-Turbo-Q8_0.gguf](https://huggingface.co/Xylolabs/Qwen-Image-2.1-Turbo-GGUF/blob/058a1da03c226d2c6adb93d9b8488cc9189739fa/Qwen-Image-2.1-Turbo-Q8_0.gguf) | `756c2ff1d7646eb93969cdc19e2b7e4484b9b339b06cc63e43c50a437c353455` |
| Text encoder | [Qwen3VL-8B-Instruct-Q4_K_M.gguf](https://huggingface.co/Qwen/Qwen3-VL-8B-Instruct-GGUF/blob/f982a07559d4a2f6c8744d840bf6fccab30eea96/Qwen3VL-8B-Instruct-Q4_K_M.gguf) | `67d1659bfe71b89d50b45a4ad1a9e5b997e5bb16ce5da66a6a6167abd569e9e2` |
| Standard VAE | [qwen_image_2.1_vae_bf16.safetensors](https://huggingface.co/Comfy-Org/Qwen-Image-2.1/blob/aacf31a6d48e707f352ecba714cee0680da3479b/vae/qwen_image_2.1_vae_bf16.safetensors) | `bb21f7473051e1ac368515dd3f2e15cd44d7a11748ee8823e1ddca3e4876b7c9` |
| Alternate VAE control | [texture_fix_vae_for_qwen_image_2.1_bf16.safetensors](https://huggingface.co/madebyollin/texture-fix-vae-for-qwen-image-2.1/blob/9a10df811f183323e4e94d255c18add1924ce340/texture_fix_vae_for_qwen_image_2.1_bf16.safetensors) | `36f56608b02077a50a08ea3dbcdb88351298ceba49948f41f9f87186378e6908` |

The [Qwen Research License](https://huggingface.co/Qwen/Qwen-Image-2.1-Turbo/blob/fc13ba1986fcb905854dc8de2f52eee395f49b5b/LICENSE)
limits use of the Turbo weights and the listed VAEs to research or evaluation.
The text encoder uses Apache 2.0.

## Run on Linux Vulkan

The original measurements used Linux x64 on an NVIDIA L4 (Vulkan),
64 GiB of host RAM, and stable-diffusion-native `v0.5.0-4`. The llamadart
revision was `c71f224f938643d36a7acba58c48005995a9e8e2`. The loaded
library SHA-256 was
`fd1378659cd7fc057723c08fc7a3ee67e863ccf7c00042a540a02b6350fc1471`.

Enable the [native image runtime](https://llamadart.leehack.com/docs/guides/image-generation)
in a Dart package that depends on llamadart. Run the example with the
denoiser, text encoder and standard VAE in the working directory. The
encoder runs on CPU and the denoiser uses Vulkan. Leave the memory check
enabled so the engine can report available GPU and host memory before load.

Use the explicit eight-step schedule with Euler and guidance 1. The ordinary
eight-step scheduler produced different images on all three test prompts.
See the [pinned upstream preset](https://github.com/leejet/stable-diffusion.cpp/blob/da52b0f2ccd6310d0466acc3add1402bdde4d3ed/examples/server/recipes/qwen-image-21-turbo.json).

```dart
import 'dart:io';

import 'package:llamadart/llamadart.dart';

Future<void> main() async {
  final engine = await ImageGenerationEngine.load(
    ImageGenerationModel(
      ModelSource.path('Qwen-Image-2.1-Turbo-Q8_0.gguf'),
      components: [
        ImageModelComponent.auto(
          ModelSource.path('Qwen3VL-8B-Instruct-Q4_K_M.gguf'),
        ),
        ImageModelComponent.auto(
          ModelSource.path('qwen_image_2.1_vae_bf16.safetensors'),
        ),
      ],
    ),
    params: const ImageConditioningCacheParams(
      device: ComputeDevice.gpu,
      threads: 8,
      flashAttention: true,
      vaeDirectConvolution: true,
      capacity: 0,
    ),
    placement: const ImageModelPlacement(textEncoderOnCpu: true),
  );

  try {
    final capabilities = await engine.capabilities;
    if (!(capabilities.backendName?.toLowerCase().contains('vulkan') ??
        false)) {
      throw StateError('The recipe requires a Vulkan GPU backend.');
    }
    if (!capabilities.supportsCustomSigmas) {
      throw StateError(
        'This runtime lacks custom sigma support for the model.',
      );
    }
    final result = await engine.generateImage(
      CustomSigmaImageGenerationRequest(
        prompt:
            'A wildlife photograph of a black-and-white magpie perched '
            'on a thin branch amid dense sunlit green leaves and deep black '
            'shadows, sharply detailed high-contrast summer foliage.',
        width: 2048,
        height: 2048,
        seed: 1070,
        sampler: ImageGenerationSampler.euler,
        guidanceScale: 1,
        sigmas: [
          1.0,
          0.978453,
          0.95418,
          0.926626,
          0.89508,
          0.845148,
          0.704534,
          0.414568,
          0.0,
        ],
      ),
    );
    await File('qwen-turbo.png').writeAsBytes(result.images.single.toPng());
  } finally {
    await engine.dispose();
  }
}
```

## Observed Linux results

The same-library controls relinked the `sd-cli` frontend to the shipped
library. The clean upstream build used stable-diffusion.cpp
`da52b0f2ccd6310d0466acc3add1402bdde4d3ed` and ggml
`5db9ef67837ac4595b7d1470ef8070bf6c69b0f3`.

| Comparison | Size | Decoded RGB result |
| --- | --- | --- |
| Dart and same-library CLI, foliage | 1024×1024 | All 3,145,728 bytes matched |
| Dart and same-library CLI, foliage | 2048×2048 | All 12,582,912 bytes matched |
| Clean upstream CLI preset and explicit list, foliage | 1024×1024 | All 3,145,728 bytes matched |
| Dart and clean upstream CLI, foliage | 1024×1024 | 1,162,242 bytes differed, mean absolute difference 3.399 on a 0–255 scale |
| Dart and clean upstream CLI, six standard-VAE pairs | 2048×2048 | Mean absolute differences from 0.877 to 3.639 |

All 24 custom-schedule outputs reviewed at 2048×2048 followed their prompts.
The review covered both VAEs, three prompts and two seeds in Dart and the
clean upstream CLI. Both builds showed faint 4- and 8-pixel periodic
components with the standard VAE. The fitted 8-pixel luminance amplitude
was 0.20–0.91 horizontally and 0.06–1.10 vertically on a 0–255 scale. The alternate texture-fix VAE retained the
8-pixel component in every matched pair. The review found no obvious
frame-wide checkerboard. The source of the periodic components and the cause
of the numerical differences between builds remain open.
[Upstream artifact report](https://github.com/leejet/stable-diffusion.cpp/issues/2193).

At 2048×2048, the Dart recipe used about 19 GiB of peak GPU memory and
32.4 GiB of peak process RSS. It took about five minutes per image
(304–308 seconds), including 146–148 seconds for VAE decoding.
A 1024×1024 cancellation after the first sampling step allowed reuse of the
same engine with exact RGB replay. With most GPU and host memory
reserved, loading for a 512×512 image returned `LlamaImageMemoryException`.

One 512×512 CPU run on the same host completed in 591 seconds with eight
threads and reached 13.7 GiB peak RSS. It also showed the 8-pixel component.
Qualification covers square text-to-image on the tested Vulkan setup and
that single CPU run. Larger CPU images, editing, other quantizations,
and the unquantized Diffusers pipeline were outside the Linux comparison.

## Run on macOS Metal

The 1024×1024 recipe used the pinned Q8_0 denoiser, Qwen3-VL-8B Q4_K_M
encoder and standard BF16 VAE, totaling 12.40 GiB. Enable the native
`stable_diffusion` runtime and use `ComputeDevice.gpu`, two threads,
diffusion flash attention and disabled VAE direct convolution. Default
`ImageModelPlacement()` requests Metal for all three components. Leave the
memory check enabled. Seed 1070 and the foliage prompt in the Linux
example reproduce the Metal comparison.

To reproduce this historical qualification, use the
[llamadart revision that pins stable-diffusion-native v0.5.0-7](https://github.com/leehack/llamadart/tree/9d495169ccc142c3968d3f3a3eb9a9fb6121561c)
and run from its repository root with the pinned Flutter SDK. Set `WEIGHTS` to
the directory with the pinned files, and `SMOLLM2` to the 576-wide encoder
used for the load refusal. The Dart test checks the pinned input and
runtime hashes and writes PNGs to `build/image-qwen-turbo`. Set
`LLAMADART_IMAGE_OUTPUT_DIR` to choose another directory. The image
digests below were measured on an M4 Max. Other GPUs can produce
different pixels.

```bash
export LLAMADART_QWEN_TURBO_LLM="$WEIGHTS/Qwen3VL-8B-Instruct-Q4_K_M.gguf"
export LLAMADART_QWEN_TURBO_VAE="$WEIGHTS/qwen_image_2.1_vae_bf16.safetensors"
export LLAMADART_QWEN_TURBO_WRONG_LLM="$SMOLLM2"
export LLAMADART_QWEN_TURBO_DEVICE=gpu
DENOISER="$WEIGHTS/Qwen-Image-2.1-Turbo-Q8_0.gguf"
dart run tool/testing/run_local_e2e.dart --scenario image-qwen-turbo \
  --model-path "$DENOISER" --dry-run
TMPDIR="$(mktemp -d)" /usr/bin/time -l \
  dart run tool/testing/run_local_e2e.dart --scenario image-qwen-turbo \
  --model-path "$DENOISER"
```

The optional `LLAMADART_QWEN_TURBO_LARGE=1` adds one 2048×2048 render.
Run it only with enough available unified memory for a larger decode.
The Dart test also checks missing encoder and decoder failures. The optional
paths add pre-load probes for a 2560-wide encoder, a 32-channel VAE and a
4-channel TAESD.

| Environment variable | Pinned probe | SHA-256 |
| --- | --- | --- |
| `LLAMADART_QWEN_TURBO_WRONG_LLM` | [SmolLM2-135M-Instruct-Q2_K.gguf](https://huggingface.co/unsloth/SmolLM2-135M-Instruct-GGUF/blob/9e6855bc4be717fca1ef21360a1db4b29d5c559a/SmolLM2-135M-Instruct-Q2_K.gguf) | `c53fe6626c7165ebfd8de5db22edc3f719b813da001e662bc5cb453f2540a076` |
| `LLAMADART_QWEN_TURBO_QWEN_LLM` | [Qwen3-4B-Q4_K_M.gguf](https://huggingface.co/unsloth/Qwen3-4B-GGUF/blob/22c9fc8a8c7700b76a1789366280a6a5a1ad1120/Qwen3-4B-Q4_K_M.gguf) | `f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a` |
| `LLAMADART_QWEN_TURBO_WRONG_VAE` | [flux2-vae.safetensors](https://huggingface.co/Comfy-Org/flux2-klein-4B/blob/5b3abca5c0dc1ecd4eaf3340868d09063fc1c965/split_files/vae/flux2-vae.safetensors) | `868fe7b343cc8f3a19dbcfcafbc3d5f888802be3f89bd81b65b3621a066ce8f3` |
| `LLAMADART_QWEN_TURBO_WRONG_TAESD` | [TAESD diffusion_pytorch_model.safetensors](https://huggingface.co/madebyollin/taesd/blob/614f76814bbe30edbe2e627ace1c2234c81a2c0e/diffusion_pytorch_model.safetensors) | `db169d69145ec4ff064e49d99c95fa05d3eb04ee453de35824a6d0f325513549` |

Set `BUNDLE` to the extracted macOS arm64 archive from
[stable-diffusion-native v0.5.0-7](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-7).
Run the reference and Dart jobs separately so their memory measurements
cover one loaded model at a time.

```bash
OUT="$(mktemp -d)"
clang++ -std=c++17 -I"$BUNDLE/include" \
  example/basic_app/test/fixtures/image_qwen_turbo_native_reference.cpp \
  -L"$BUNDLE/lib" -Wl,-rpath,"$BUNDLE/lib" -lstable-diffusion -o "$OUT/reference"
/usr/bin/time -l "$OUT/reference" "$DENOISER" \
  "$LLAMADART_QWEN_TURBO_LLM" "$LLAMADART_QWEN_TURBO_VAE" "$OUT"
shasum -a 256 "$OUT"/oracle-*.rgba
for replay in repeat reuse reload; do
  cmp "$OUT/oracle-foliage.rgba" "$OUT/oracle-$replay.rgba"
done
```

Append `rounded` to the reference command to measure the native dimensions
without Dart's alignment check.

### Observed Metal results on v0.5.0-7

The Metal comparison used macOS 27.2.1 (26B131), an Apple M4 Max with
64 GiB, Dart 3.13.1 (Flutter 3.47.1) and `MTL0`.
The published dylib and Dart's re-signed copy share the same Mach-O
sections and link data. The release embeds stable-diffusion.cpp
`da52b0f2ccd6310d0466acc3add1402bdde4d3ed`.

| Artifact | SHA-256 |
| --- | --- |
| Published macOS arm64 archive | `7a635ac76c881082fe3ac876a2c3ac435b680cb6c649bcb08a7f3018498bee45` |
| Published dylib | `4350a653e6677a0f0a077aa817a2f9624b4bab0e853ff05df99a662aaea341dc` |
| Shared Mach-O payload | `4b26d88984e970a24ba03d3a2e1f340aa9a9172dde6ed2533b65997e01488270` |
| Dart-staged dylib for this run | `69abe9ffb001c01ed6015f401ffbbfc0b409a94e40bac64106b5cb10a9294833` |

| 1024×1024 render | Raw RGBA SHA-256 |
| --- | --- |
| Custom sigmas, repeat, after cancellation, after reload | `1e2f4fb375cbdda2bc8bd556c4568ff046b758b9ce71fde356154cd61668b6b3` |
| Ordinary eight-step schedule | `8da4cd078d4a662414ff24c3ba0e8be53aa6b658bcc9163429539e9afd12e48a` |

Both schedules rendered a black-and-white magpie amid sunlit leaves and
deep shadows. The ordinary schedule changed the branch angle, bird size
and feather detail. Its mean absolute RGB difference from the custom
schedule was 17.83 on a 0–255 scale. The custom frame's alpha ranged from
248 to 255, with 1,030,827 of 1,048,576 pixels fully opaque.

No frame-wide checkerboard was apparent by eye. The Hann-windowed
luminance amplitudes at 4 pixels were 0.36 horizontally and 0.10 vertically.
At 8 pixels they were 0.56 and 0.28, respectively. The faint periodic
components are consistent with the Linux observations above.
[Upstream artifact report](https://github.com/leejet/stable-diffusion.cpp/issues/2193).

| Operation | Direct C++ | Dart |
| --- | ---: | ---: |
| Load | 18.371 s | 19.890 s |
| First 1024×1024 | 57.875 s | 59.974 s |
| Same-seed repeat | 65.077 s | 63.634 s |
| Cancel after sampling step 1 | 9.001 s | 16.752 s |
| Render after cancellation | 77.531 s | 74.930 s |
| Ordinary eight-step schedule | 73.255 s | 69.941 s |
| Reload | 15.940 s | 17.946 s |
| Render after reload | 70.325 s | 65.251 s |
| Peak process RSS | 12.08 GiB | 12.18 GiB |

The Dart PNGs decoded to the same RGBA bytes as the corresponding C++
reference images. The four custom-schedule Dart PNGs matched byte for byte.
The native 520×528 probe rounded to 512×544 and returned four channels.
The native 2560-wide encoder probe loaded in 12.361 s, then failed during
generation. The native 32-channel VAE and 4-channel TAESD probes returned
ordinary load errors. Dart refused those decoders and both the 576- and
2560-wide encoders before native load. The Dart TAESD probe also passed the
correct VAE to verify which decoder the guard checks. Both missing
companions caused native load failures.

Metal qualification covers the standard BF16 VAE and the pinned Turbo
Q8_0 recipe at 1024×1024. The optional 2048×2048 render was skipped after
the host recorded swap-outs during the 1024×1024 runs. Other Metal devices,
weight variants, tiny-decoder generation and editing remain unqualified.
