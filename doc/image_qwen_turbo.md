# Qwen Image 2.1 Turbo text-to-image

This recipe was measured on Linux x64 with an NVIDIA L4 (Vulkan), 64 GiB
of host RAM and stable-diffusion-native `v0.5.0-4`. The llamadart
revision was `c71f224f938643d36a7acba58c48005995a9e8e2`. The loaded
library SHA-256 was
`fd1378659cd7fc057723c08fc7a3ee67e863ccf7c00042a540a02b6350fc1471`.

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

## Observed results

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
that single CPU run. Other GPUs and operating systems, larger CPU images,
nonsquare images, editing, alpha fidelity, other quantizations and the
unquantized Diffusers pipeline remain unmeasured.
