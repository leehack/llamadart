# Sampling preview qualification

The v1 recipe uses the denoised latent-to-RGB projection on the SD Turbo
`sd_turbo-f16-q8_0.gguf` and SDXS `sdxs-512-tinySDdistilled_Q8_0.gguf`
checkpoints. It admits macOS arm64 CPU and Metal and Linux x64 CPU and Vulkan.
Check the runtime capability after load before sending a preview request.

```bash
LLAMADART_SD_TURBO_MODEL=/path/to/sd_turbo-f16-q8_0.gguf \
LLAMADART_IMAGE_PREVIEW_PAIRS=20 \
LLAMADART_IMAGE_PREVIEW_TURBO_PAIRS=4 \
dart run tool/testing/run_local_e2e.dart --scenario image-sampling-previews \
  --model-path /path/to/sdxs-512-tinySDdistilled_Q8_0.gguf
```

The test uses four steps at 512×512 with a fixed seed and checks 64×64 RGB
projections at intervals 1 and 2. It compares final RGB bytes before and
after opting in, measures paired on/off differences in alternating order,
and checks cancellation followed by an ordinary generation. Set
`LLAMADART_IMAGE_PREVIEW_DEVICE` to `cpu` or `gpu` to isolate a backend.
On an older runtime, set `LLAMADART_IMAGE_PREVIEWS_EXPECT_ABSENT=1` to check
the typed refusal and ordinary generation through the same entry point.

Native preview ABI source for this integration is
[stable-diffusion-native commit 9c950df8](https://github.com/leehack/stable-diffusion-native/commit/9c950df85b00eb4f2904bf46325dfa2694712d47).
The release pin step must regenerate the bindings from the verified
v0.5.0-1 archive and check byte-for-byte equality.

## macOS verification

On Apple M4 Max with macOS 27.2.1, both checkpoints produced byte-identical
final RGB pixels with previews enabled and disabled on CPU and Metal. The
table reports paired preview-on minus preview-off wall time. Each pair
swapped order relative to the previous pair.

| Model | Backend | Pairs | Median delta | Min to max |
| --- | --- | ---: | ---: | ---: |
| SDXS | CPU | 20 | +12.424 ms | −454.009 to +2153.566 ms |
| SDXS | Metal | 20 | +1.347 ms | −10.267 to +9.385 ms |
| SD Turbo | CPU | 4 | −39.818 ms | −868.401 to +1611.730 ms |
| SD Turbo | Metal | 4 | −2.622 ms | −9.943 to +6.411 ms |

A two-image SDXS Metal batch retained the final pixels and attributed frames
to the correct image. Two concurrent Metal workers emitted separate 32×32
and 64×64 previews. The Metal process exit probe returned successfully
during preview sampling. Published v0.5.0 refused the preview request and
generated an ordinary SDXS image. The Dart real-model runs in this phase
covered macOS.
