# Sampling preview qualification

The v1 recipe uses the denoised latent-to-RGB projection on the SD Turbo
`sd_turbo-f16-q8_0.gguf` and SDXS `sdxs-512-tinySDdistilled_Q8_0.gguf`
checkpoints. It admits macOS arm64 CPU and Metal and Linux x64 CPU and Vulkan.
On macOS arm64, SD Turbo also supports a separately loaded four-channel TAESD
decoder. Preview requests refuse loaded LoRA adapters and other added components.
Check the runtime capability after load before sending a preview request.

```bash
LLAMADART_SD_TURBO_MODEL=/path/to/sd_turbo-f16-q8_0.gguf \
LLAMADART_TAESD=/path/to/taesd.safetensors \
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

## Published runtime qualification

The [v0.5.0-1 release](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-1)
matches the qualified [prepared artifacts](https://github.com/leehack/stable-diffusion-native/actions/runs/51306261053/artifacts/17672997894),
at native source `8a842c0de44cab49a168d2b7446acc5072c8d264`. The manifest passed
SHA-256 verification (`6a5bd6fbf5ca5115ee6d7badb54ca762905c7449505c6859bad4f74521436dda`).
The packaged header regenerated the checked-in Dart bindings byte for byte
after formatting.

| Platform and backend | SDXS | SD Turbo | SD Turbo + TAESD |
| --- | --- | --- | --- |
| macOS arm64 CPU | Pass | Pass | Pass |
| macOS arm64 Metal | Pass | Pass | Pass |
| Linux x64 CPU | Pass | Pass | Pass with typed preview refusal |
| Linux x64 Vulkan (NVIDIA L4) | Pass | Pass | Pass with typed preview refusal |

Each run verified the SHA-256 of the library loaded by Dart. Ordinary final
RGB pixels matched v0.5.0 on the same backend. Every supported preview case
delivered projections at intervals 1 and 2, matched those same pixels,
cancelled and reused the worker, and disposed during sampling. Linux SD
Turbo with TAESD reported previews unavailable, refused the preview request
with `LlamaUnsupportedException`, and generated identical ordinary pixels.
One supplemental single-step SDXS Metal run finished without a preview.

With previews off, median times differed by at most 1.1% except SD Turbo
with TAESD on Linux CPU, which measured 105.4 s on v0.5.0 and 116.8 s on
v0.5.0-1 across two samples per release. Candidate samples ranged from
106.5 s to 127.1 s. Sampled peak GPU memory was identical for all three
Vulkan recipes. CPU peak process RSS was 1816–3347 MiB on v0.5.0 and
1896–3399 MiB on v0.5.0-1. Vulkan peak process RSS was 921–958 MiB on
v0.5.0 and 896–948 MiB on v0.5.0-1.

## macOS verification

On Apple M4 Max with macOS 27.2.1, both checkpoints produced byte-identical
final RGB pixels with previews enabled and disabled on CPU and Metal. SD
Turbo with a separate TAESD decoder also produced evolving previews and
byte-identical final pixels on both devices. The paired Metal timing
differences were within run-to-run noise. The CPU runs were too variable to
estimate preview cost.

A two-image SDXS Metal batch retained the final pixels and attributed frames
to the correct image. Two concurrent Metal workers emitted separate 32×32
and 64×64 previews. The Metal process exit probe returned successfully
during preview sampling. Published v0.5.0 refused the preview request and
generated an ordinary SDXS image. The Dart real-model runs in this phase
covered macOS.
