# Image upscaling qualification

The Preview API admits ESRGAN and PixelShuffle MoSR on macOS arm64 CPU and
Metal and on Windows and Linux x64 CPU and Vulkan. ESRGAN requires the five
guarded upscaler exports in stable-diffusion-native v0.5.0-2 or later. Null
`ImageUpscalerParams.tileSize` selects the host maximum of 128 pixels on
macOS arm64, 96 on Linux x64 or 80 on Windows x64. An explicit value above the host maximum
within 16–128 produces a `LlamaUnsupportedException`.
PixelShuffle MoSR requires stable-diffusion-native v0.5.0-5 or later,
including for runtime overrides. The Linux and Windows measurements used
the bundled v0.5.0-6 runtime. Older overrides with the
same commit and exports pass the runtime probe but lack the MoSR layer
validation introduced by [owner PR #98](https://github.com/leehack/stable-diffusion-native/pull/98).
Web, mobile, Linux arm64, macOS x64 and other accelerators are unavailable.
MoSR gps and dys weights fail at load with `LlamaModelException`. Some
malformed checkpoints can still abort inside the native loader. See
[owner issue #97](https://github.com/leehack/stable-diffusion-native/issues/97).

Leave the weight file in place while the engine is open. If a replacement
changes the family, native code can run before the Dart worker sees the
refreshed metadata. The worker rejects the result with
`LlamaUnsupportedException` and returns no output. The preflight estimate
uses the last accepted scale. Before copying any result, the worker computes
the expected width, height and RGB byte count from the refreshed scale and
checks them against the native tensor.

## Runtime and model

- [stable-diffusion-native v0.5.0-2](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-2),
  owner commit `464f97bd5970f5cc7dd9ad10bdf82bbc7edc8b36`.
- Upstream stable-diffusion.cpp
  `da52b0f2ccd6310d0466acc3add1402bdde4d3ed`.
- [RealESRGAN_x4plus_anime_6B.pth](https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.2.4/RealESRGAN_x4plus_anime_6B.pth),
  17,938,799 bytes, SHA-256
  `f872d837d3c90ed2e05227bed711af5671a6fd1c9f7d7e91c911a61f155e99da`.
  The [Real-ESRGAN project](https://github.com/xinntao/Real-ESRGAN/blob/master/LICENSE)
  is BSD-3-Clause.
- The owner PR's fixture helpers generate the 2× PixelShuffle MoSR replacement
  and ESRGAN PyTorch fixtures with a short payload or a failed CRC.

## Reproduce

Use a sibling `stable-diffusion-native` checkout at the v0.5.0-6 owner
commit `5f9f33a56790e610eb123e8e83a0b5646dd77cfe`. The examples target
provides the independent `sd-cli -M upscale` reference.

```bash
python3 tools/build.py build --target macos-arm64 --jobs 1
python3 tools/validate_artifacts.py macos-arm64
cmake -S . -B build/macos-arm64 -DSD_BUILD_EXAMPLES=ON
cmake --build build/macos-arm64 --target sd-cli --config Release -j 1
export LLAMADART_UPSCALE_CLI="$(find "$PWD/build/macos-arm64" -name sd-cli -type f -print -quit)"
upscale_fixtures="$(mktemp -d)"
export LLAMADART_UPSCALE_MOSR="$upscale_fixtures/mosr.safetensors"
export LLAMADART_UPSCALE_TRUNCATED="$upscale_fixtures/truncated.pth"
export LLAMADART_UPSCALE_CRC_ERROR="$upscale_fixtures/crc-error.pth"
PYTHONPATH=tests python3 - <<'PY'
import os
import struct
import zipfile
from pathlib import Path
from test_upscaler_wrapper import esrgan_shapes, mosr_shapes, write_pth, write_safetensors

mosr = Path(os.environ["LLAMADART_UPSCALE_MOSR"])
write_safetensors(mosr, mosr_shapes())
gps = mosr_shapes()
gps["upsampler.weight"] = gps.pop("upsampler.0.weight")
gps["upsampler.bias"] = gps.pop("upsampler.0.bias")
write_safetensors(mosr.parent / "mosr-gps.safetensors", gps)
dys = mosr_shapes()
del dys["upsampler.0.weight"], dys["upsampler.0.bias"]
dys.update({
    "upsampler.init_pos": (1, 32, 1, 1),
    "upsampler.end_conv.weight": (3, 4, 1, 1),
    "upsampler.end_conv.bias": (3,),
    "upsampler.offset.weight": (32, 4, 1, 1),
    "upsampler.offset.bias": (32,),
    "upsampler.scope.weight": (32, 4, 1, 1),
})
write_safetensors(mosr.parent / "mosr-dys.safetensors", dys)
write_safetensors(
    mosr.parent / "diffusion.safetensors",
    {"model.diffusion_model.input_blocks.0.0.weight": (8, 4, 3, 3)},
)
short = mosr.parent / "truncated.safetensors"
write_safetensors(short, esrgan_shapes())
short.write_bytes(short.read_bytes()[:-32])
write_pth(Path(os.environ["LLAMADART_UPSCALE_TRUNCATED"]), esrgan_shapes(), truncated=True)
crc_model = Path(os.environ["LLAMADART_UPSCALE_CRC_ERROR"])
write_pth(crc_model, esrgan_shapes(), truncated=False)
with zipfile.ZipFile(crc_model) as archive:
    entry = archive.getinfo("archive/data/0")
data = bytearray(crc_model.read_bytes())
name, extra = struct.unpack_from("<HH", data, entry.header_offset + 26)
data[entry.header_offset + 30 + name + extra] ^= 1
crc_model.write_bytes(data)
PY
```

From the llamadart checkout, let the hook download and verify the published
runtime. Put the reference
executable next to the extracted dylib so its `@rpath` resolves to the
published library. Set `upscale_model` to the verified model path.

```bash
TMPDIR="$(mktemp -d)" dart test -p vm --run-skipped -t local-only \
  test/integration/stable_diffusion_runtime_hook_test.dart
upscale_reference="$(mktemp -d)"
cp "$LLAMADART_UPSCALE_CLI" "$upscale_reference/sd-cli"
cp .dart_tool/llamadart/stable_diffusion/0.5.0-6/macos-arm64/libstable-diffusion.dylib \
  "$upscale_reference/"
export LLAMADART_UPSCALE_CLI="$upscale_reference/sd-cli"
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-upscaling --model-path "$upscale_model" --dry-run
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-upscaling --model-path "$upscale_model"
```

The macOS default runs both backends sequentially and saves RGB PNGs and
JSON receipts under `build/image-upscaling`. The single-device selections
`--backend cpu` and `--backend metal` omit the cross-device comparison.
For PixelShuffle MoSR, set `mosr_weights` to the verified 4× checkpoint and
use the ESRGAN weights for the reverse family replacement check.

```bash
export LLAMADART_UPSCALE_FAMILY=mosr
export LLAMADART_UPSCALE_ESRGAN="$upscale_model"
export LLAMADART_UPSCALE_OUTPUT="$(mktemp -d)"
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-upscaling --model-path "$mosr_weights" --dry-run
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-upscaling --model-path "$mosr_weights"
unset LLAMADART_UPSCALE_FAMILY LLAMADART_UPSCALE_ESRGAN LLAMADART_UPSCALE_OUTPUT
```

On real Linux x64 hardware use the published
`stable-diffusion-native-runtime-linux-x64-v0.5.0-6.tar.gz` CPU archive or
the default `stable-diffusion-native-runtime-linux-x64-vulkan-v0.5.0-6.tar.gz`
archive with the Vulkan loader installed. Build the CLI from the
owner release commit and upstream revision in the matching release manifest.
Use `ldd` to verify the CLI resolves the same published
`libstable-diffusion.so` as Dart. To select the CPU archive, set
`llamadart_stable_diffusion_backends: [cpu]` under
`hooks.user_defines.llamadart` in `example/basic_app/pubspec.yaml` to select
the CPU archive for Dart. The Linux scenario runs the CPU unless
`--backend vulkan` is passed, and uses the platform tile limit for the tiled checks. For an additional
23-block run, set `LLAMADART_UPSCALE_LARGE_MODEL=1` and
`LLAMADART_UPSCALE_OUTPUT` to a separate directory. It reports tile and exit
timing for that checkpoint. For Windows x64, build `sd-cli.exe` from the same
upstream revision and link the import library from the selected Windows x64
runtime archive. Place the corresponding `stable-diffusion.dll` beside
`sd-cli.exe`. Set `LLAMADART_WINDOWS_QUALIFICATION_EXPECTED_DLL` to the SHA-256
of that DLL to check the library Dart loads. Use `--backend cpu` or
`--backend vulkan` for a single row.

## Acceptance criteria

| Check | Required result |
| --- | --- |
| 64×64 untiled and 160×120 tiled input, 4× ESRGAN | RGB bytes match same-device CLI output exactly |
| Metal against CPU | RGB mean absolute error ≤ 1.0 |
| Tiled seams on 160×120 input | Mean RGB gradient ≤ 1.5× nearby interior gradients |
| Largest supported tile, 6-block checkpoint, one thread | First and subsequent untiled runs each under 10 seconds |
| 160×120 tiled progress | Monotonic 0/6 through 6/6 at 64 pixels on macOS, 0/4 through 4/4 at 96 pixels on Linux, and 0/6 through 6/6 at 80 pixels on Windows |
| Cancel and reuse | Task settles as cancelled, repeated result matches the original RGB |
| Reload and dispose | Reload reproduces RGB, tracked handle count returns to its baseline |
| Replacement and corruption | Both directions of family replacement refuse output. Malformed model and lazy payload failures are typed |
| Active process exit | Exit code 0 in under 15 seconds from the active-tile marker, no ggml assertion |

## ESRGAN measurements

Cold denotes the first upscale after engine load. The runs used the
normal OS disk cache.

Measured on an Apple M4 Max running macOS 27.2.1 using the published
macOS arm64 archive downloaded by the hook. The archive SHA-256 was
`e331bd5ad89beeb27fdcb19aa3313120f06b835967bdc503854185de8df7f156`.
The extracted dylib SHA-256 was
`421b3b53f5d73027d395dbdcef7606eb8841cbe8c5fb980073e679b39d011819`.
The reference `sd-cli` executable SHA-256 was
`9a5fc9612dcdca5476caabc1e0f76dfac0cd8257150ff12c059ba8c1ab84c671`.
It was built from the same source and loaded the published dylib.

| Check | CPU | Metal (MTL0) |
| --- | ---: | ---: |
| Maximum supported 128×128 tile, cold / warm, one thread | 6.052 s / 6.008 s | 0.176 s / 0.064 s |
| Same-device CLI mean absolute RGB error, untiled and tiled | 0 / 0 | 0 / 0 |
| Tiled vs untiled reference, mean / maximum RGB channel error | 0.23643 / 20 | 0.23658 / 20 |
| Largest measured seam-to-interior gradient ratio | 1.074× | 1.099× |
| C exit during active upscale, from the active-tile marker | 0.777 s | 0.209 s |

The 64×64 and 160×120 inputs produced 256×256 and 640×480 RGB output.
Metal vs CPU had mean absolute RGB channel error of 0.01318 untiled
and 0.01285 tiled, with maximum channel error 1 in both cases. Visual
inspection showed no abrupt steps at the tile overlaps in either backend's
output.

Both backends reported every progress value from 0/6 through 6/6, cancelled
during the tiled run, reused the same model, and reproduced identical pixels
after reload. Both refused swapped MoSR output and direct PixelShuffle MoSR
loads in the v0.5.0-2 qualification baseline. Short PyTorch and Safetensors payloads, a PyTorch CRC error, random
bytes, and synthetic diffusion and MoSR gps weights all produced typed
failures. The tracked handle count returned to its initial value after
disposal. Both active-upscale subprocesses exited with code 0.

The macOS default was also checked on the v0.5.0-4 published library against
the pre-change checkout at `1aca837ccb811fc44941ec3bc1b6185957d688d0`.
Both default paths progressed through two tiles on a 160×120 input. On
each of CPU and Metal, the 640×480 RGB bytes were identical between the
pre-change and 96-pixel Linux candidate trees.

### Linux x64 CPU 128-pixel candidate

Measured on Ubuntu 24.04 on an 8-vCPU Compute Engine C4 VM with an Intel
Xeon Platinum 8581C. The candidate enabled Linux x64 CPU only. The Dart
hook and the reference `sd-cli` both loaded the published Linux x64 CPU
library from [v0.5.0-4](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-4).
The owner commit was `7f086b6c40699969bc8cd1e6d90c97962ab65ef1`.
The CLI was built from upstream `da52b0f2ccd6310d0466acc3add1402bdde4d3ed`.
The library SHA-256 was
`a5eb3adc89e1c4c54cdc31e0913f2f69478a51d81a391fd47affe3dd9f4c2b33`.
The CLI SHA-256 was
`8dd04c15743979332e1cd32661ebb2d96f17bccbafbe922b205ff5f0e2936070`.
The qualification checkout set `llamadart_stable_diffusion_backends: [cpu]` under
`hooks.user_defines.llamadart` to select the CPU archive.
The run used base commit `28b33e08eea321870e7598175a407be18159f1c6`
with a temporary admission patch, tree `c44aaa8d36a1e8a6fb4411ed676f1fe9e602ff98`.

| Check | 6-block | 23-block |
| --- | ---: | ---: |
| 128×128 untiled, cold / warm, one thread | 10.669 s / 10.854 s | 34.811 s / 34.719 s |
| Same-device CLI RGB MAE, untiled / tiled | 0 / 0 | 0 / 0 |
| Tiled vs untiled reference, mean / maximum RGB channel error | 0.23650 / 20 | 0.86328 / 20 |
| Largest measured seam-to-interior gradient ratio | 1.06347× | 1.06305× |
| C exit during active upscale, from the active-tile marker | 0.019 s | 0.018 s |

Both checkpoints produced 256×256 and 640×480 RGB output from the 64×64
and 160×120 inputs. Visual inspection found no abrupt steps at the tile
overlaps. Both reported every progress value from 0/6 through 6/6, stopped on
cancellation, and reproduced identical pixels after reuse and reload. Both
returned to the initial tracked handle count, refused the swapped MoSR
checkpoint, and returned typed errors for malformed or corrupt fixtures.
Both exit probes returned code 0 while running with 64-pixel tiles.

The 6-block result exceeded the 10-second bound on both runs, so Linux x64
CPU does not admit 128-pixel tiles.

### Linux x64 CPU 96-pixel limit

The 96-pixel run used the same C4 machine type, CPU model, published
library and reference CLI. It was measured on base commit
`1aca837ccb811fc44941ec3bc1b6185957d688d0` with the qualification patch,
tree `8c6959e02c9c19712330f57b8699ae90adf01d3b`.

| Check | 6-block | 23-block |
| --- | ---: | ---: |
| 96×96 untiled, cold / warm, one thread | 3.979 s / 4.311 s | 12.127 s / 12.265 s |
| Same-device CLI RGB MAE, untiled / tiled | 0 / 0 | 0 / 0 |
| Tiled vs untiled reference, mean / maximum RGB channel error | 0.04129 / 8 | 0.22999 / 6 |
| Largest measured seam-to-interior gradient ratio | 1.13676× | 1.02171× |
| C exit during the second 96×96 tile, one thread | 0.024 s | 0.027 s |

Both checkpoints emitted every progress value from 0/4 through 4/4,
cancelled and reused the engine with identical output, and exited with
code 0 from the active-tile probe. The 6-block run with all engine
defaults used CPU, followed the same tile plan and produced the same
RGB bytes. Reload, replaced-model refusal and corrupt-payload handling
use the earlier Linux evidence.

The slower of the two 6-block runs with the CPU archive took 4.311 s on
the Xeon Platinum 8581C. At the same workload, a core more than about
2.3 times slower could exceed 10 s. Set a smaller `tileSize` to reduce
work per tile on slower CPUs.

### Linux x64 CPU with the default Vulkan archive

On another Ubuntu 24.04 C4 VM with an Intel Xeon Platinum 8581C, the
default v0.5.0-4 Vulkan archive returned the typed missing-loader refusal
for both `auto` and `cpu` before `libvulkan1` was installed. With the loader
and Mesa's lavapipe ICD configured, both requests selected CPU. The
runtime reported only the CPU device. Hardware GPUs were untested.

Dart and the reference `sd-cli` loaded the same published
`libstable-diffusion.so` with SHA-256
`fd1378659cd7fc057723c08fc7a3ee67e863ccf7c00042a540a02b6350fc1471`.
The 6-block 96×96 one-thread runs took 3.868 s and 4.109 s. The untiled
and tiled outputs matched the CPU CLI exactly. The largest seam ratio
was 1.13676× and progress reported 0/4 through 4/4. Cancellation, reuse,
reload, swapped-model refusal, corrupt-payload refusal and disposal
passed. Active C exit returned code 0 in 0.027 s during a 96-pixel tile
on one thread. This run used `7744273b842f4215cc04bb85bbb7757c1d154d71`
plus the Linux lifecycle scenario coverage, tree
`afc29beb4eb4563837c066c891c1d208b30dc424`.

### Linux x64 Vulkan

Measured on Ubuntu 24.04 on a `g2-standard-16` Compute Engine VM with an NVIDIA
L4, driver 580.196.07, an Intel Xeon at 2.20 GHz and the published v0.5.0-5
Vulkan archive, whose `libstable-diffusion.so` SHA-256 was
`2bf0bef69367f57f648a4c60a4725b2ce7acfff94f596015061c9e04adedd405`. Dart and
`sd-cli` loaded that library.

| Check | Vulkan, 6-block | Vulkan, 23-block | CPU, 6-block |
| --- | ---: | ---: | ---: |
| 96×96 untiled, cold / warm, one thread | 1.784 s / 0.054 s | 0.470 s / 0.149 s | 9.387 s / 9.283 s |
| Same-device CLI RGB MAE, untiled / tiled | 0 / 0 | 0 / 0 | 0 / 0 |
| Tiled vs untiled reference, mean / maximum RGB channel error | 0.08521 / 8 | 0.29729 / 7 | 0.04129 / 8 |
| Largest measured seam-to-interior gradient ratio | 1.13853× | 1.05789× | 1.13676× |
| C exit during an active 96×96 tile, one thread | 0.131 s | 0.124 s | 0.097 s |

Every run reported 0/4 through 4/4, cancelled, reused and reloaded with
identical output, and refused the swapped and corrupt checkpoints. `auto`
selects the CPU. On this slower CPU a 96-pixel tile stays only just within the
10-second bound. The memory check covers system memory, not GPU memory.

### Windows x64

Measured on Windows Server 2022 with Dart 3.13.1 and the published v0.5.0-4
archives. The CPU columns used an `n2-standard-8` Compute Engine VM with an
Intel Xeon at 2.80 GHz and the CPU-only archive, whose `stable-diffusion.dll`
SHA-256 was
`8eb938adfe9b7e82546caf9f28b41a59278b597e7ef3a0c2d2c01b8ba84f250a`.
The Vulkan columns used a `g2-standard-8` VM with an NVIDIA L4, driver 621.40,
and the Vulkan archive, whose `stable-diffusion.dll` SHA-256 was
`ee4157609d2346305dcdfc0e44e9acfd686a6bfa93d1c88ed1fc89eb06a0fb3b`.

| Check | CPU, 6-block | CPU, 23-block | Vulkan, 6-block | Vulkan, 23-block |
| --- | ---: | ---: | ---: | ---: |
| 80×80 untiled, cold / warm, one thread | 7.066 s / 7.002 s | 22.880 s / 23.948 s | 0.229 s / 0.112 s | 0.531 s / 0.217 s |
| Same-device CLI RGB MAE, untiled / tiled | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 |
| Tiled vs untiled reference, mean / maximum RGB channel error | 0.06512 / 6 | 0.39827 / 6 | 0.10660 / 6 | 0.43063 / 6 |
| Largest measured seam-to-interior gradient ratio | 1.14512× | 1.07383× | 1.11155× | 1.12481× |
| C exit during an active 80×80 tile, one thread | 0.009 s | 0.010 s | 0.062 s | 0.056 s |

A 96-pixel tile took 11.180 s and 11.459 s with the 6-block checkpoint on the
same CPU, above the 10-second bound, so Windows x64 admits 80 pixels.
An 80-pixel tile took 8.567 s and 7.394 s on a slower 2.20 GHz Xeon.
The first Vulkan tile on the new machine took 4.476 s and the next 0.236 s. Every
run reported 0/6 through 6/6, cancelled, reused and reloaded with identical
output, and refused the swapped and corrupt checkpoints. `auto` selects the
CPU. Windows reports no memory budget, so the memory preflight has no effect.

### Cancellation latency

A tile already in progress cannot be interrupted. An independent local
audit measured the 23-block `RealESRGAN_x4plus.pth` at 18.6 s on one CPU
thread, 9.8 s on two threads, 5.1 s on four threads, and 2.5 s with the
runtime default for one 128×128 tile. Cancellation and disposal can wait
for that tile. Use a smaller tile with large models on few CPU threads when
latency matters. The macOS active C-exit measurements above use the 6-block
checkpoint. A 23-block tile on one thread can outlast the native 15-second
teardown wait. The Linux wrapper retains its statics through C exit. Its
exit handler in v0.5.0-5 or later waits for guarded GPU work after driver
discovery.
The Linux x64 CPU upscaler continues to rely on cancellation and disposal,
which wait for the active tile.

The 23-block checkpoint is from the
[Real-ESRGAN v0.1.0 release](https://github.com/xinntao/Real-ESRGAN/releases/tag/v0.1.0).
Its SHA-256 is
`4fa0d38905f75ac06eb49a7951b426670021be3018265fd191d2125df9d682f1`.

### Memory preflight

The optional memory check reserves 256 MiB for runtime and allocator
overhead, three times the largest observed file size for mapped weights,
copies and transient residency, and 32 KiB per input tile pixel for
intermediates. The tile term reserves 512 MiB at the 128×128 limit. It
reserves 288 MiB at the Linux x64 96×96 limit. The estimates round up the
working-set needs observed in the one-tile CPU runs. The
request check adds 24 bytes per final output pixel, equivalent to two
float32 RGB buffers, to allow for native accumulation, staging and result
transfer. Metal on unified memory uses the lower of host RAM and the
device's recommended working-set size.

Each row ran in a fresh, AOT-compiled Dart process with a provisional local
build of `e032324cd`, memory checks enabled, one native thread, tile size
128, and a zero-filled RGB input.
The observed peak is the larger of peak RSS and peak memory footprint
from macOS `/usr/bin/time -l`. These measurements cover the listed
checkpoints and shapes.

| Checkpoint | Backend | Input → output, passes | Time | Observed peak | Request estimate |
| --- | --- | --- | ---: | ---: | ---: |
| 6-block | CPU | 128² → 512², 1 | 5.878 s | 499 MiB | 825 MiB |
| 23-block | CPU | 128² → 512², 1 | 18.241 s | 542 MiB | 966 MiB |
| 6-block | Metal | 512² → 8192², 2 | 23.151 s | 1,509 MiB | 2,355 MiB |
| 23-block | Metal | 512² → 8192², 2 | 76.157 s | 1,539 MiB | 2,496 MiB |

## PixelShuffle MoSR measurements

Measured on an Apple M4 Max running macOS 27.2.1. The 17,213,494-byte
[4xNomos2_hq_mosr.pth](https://github.com/Phhofm/models/releases/download/4xNomos2_hq_mosr/4xNomos2_hq_mosr.pth)
checkpoint by Philip Hofmann is [CC BY 4.0](https://huggingface.co/Phips/4xNomos2_hq_mosr/tree/f547232980f4a67ffb08bbf71d47f5d355c72a23).
The Hugging Face file metadata lists the same SHA-256
`c60dbfc7e6f7d27e03517d1bec3f3cbd16e8cd4288eefd1358952f73f8497ddc`.

Dart and the reference CLI used the published macOS arm64
[v0.5.0-5 archive](https://github.com/leehack/stable-diffusion-native/releases/tag/v0.5.0-5).
The hook-verified archive SHA-256 was
`baf86b7507f2a364a9b6232c96bbc375b9340f9fe7bd4381a1759313d1947053`.
The extracted dylib SHA-256 was
`3016142bc4bd598a78db488e8d89a6c8f2ddb5cd57b10079768ca5f34a5d705a`.
The CLI uses the same upstream `da52b0f` source and loaded that dylib.
Its executable SHA-256 was
`cf27004a7a4e88aa5fb55a4a823f368893e4efd5aeb9819a87efa850bcffa37c`.

| Check | CPU | Metal (MTL0) |
| --- | ---: | ---: |
| 128-pixel tile, cold / warm, one thread | 5.098 s / 5.031 s | 0.202 s / 0.122 s |
| Same-backend CLI RGB error, 64×64 untiled and 160×120 tiled inputs | 0 / 0 | 0 / 0 |
| Largest seam-to-interior gradient ratio | 1.277× | 1.276× |
| Direct C exit from intermediate 64-pixel tile progress, two threads | 0.765 s | 0.166 s |

SHA-256 of raw RGB bytes, identical between Dart and the same-backend CLI:

| Backend | 256×256 untiled output | 640×480 output with 64-pixel tiles |
| --- | --- | --- |
| CPU | `7740d3789aed9ea48f6dfad8258c6acc7c39187849a3bf9bb04e32dabff23048` | `d7b0356ece9f6b9423e486fffd789c86f1097114f1cbeeddfc415a597a9a4b87` |
| Metal | `79709e5238c9148227eafd04b1791739a09c81f4f5c4f06888daf41021b27591` | `bd3443c18021981976272fe3739023a1b73f268aa62958ef35948e91d9fbbf0a` |

Both backends reported every tile progress value from 0/6 to 6/6 and
reproduced identical output after cancellation and reuse, and after reload.
Both refused the opposite-family replacement in the ESRGAN and MoSR runs,
refused the gps and dys fixtures, and returned the tracked handle count
to baseline. Both C exit probes returned 0 after progress 1/130.

Memory runs used fresh AOT processes with checks enabled, one native thread
and a zero-filled RGB input. Peak is the larger of maximum RSS and peak
memory footprint from macOS `/usr/bin/time -l`. The preflight estimate
covered the macOS runs below.

| Backend | Tile size | Input → output, passes | Time | Observed peak | Request estimate |
| --- | ---: | --- | ---: | ---: | ---: |
| CPU | 64 | 64² → 256², 1 | 1.360 s | 208.1 MiB | 434.7 MiB |
| CPU | 96 | 96² → 384², 1 | 3.030 s | 225.8 MiB | 596.6 MiB |
| CPU | 128 | 128² → 512², 1 | 5.382 s | 249.3 MiB | 823.2 MiB |
| Metal | 64 | 64² → 256², 1 | 0.085 s | 236.0 MiB | 434.7 MiB |
| Metal | 96 | 96² → 384², 1 | 0.073 s | 238.0 MiB | 596.6 MiB |
| Metal | 128 | 128² → 512², 1 | 0.159 s | 242.0 MiB | 823.2 MiB |
| Metal | 128 | 512² → 8192², 2 | 34.573 s | 1,526.8 MiB | 2,353.2 MiB |

### Linux x64 PixelShuffle MoSR

The same 4× Nomos2 checkpoint passed on a 16-vCPU, 2.20 GHz Xeon with Ubuntu
24.04.5, Dart 3.13.1 and an NVIDIA L4 with driver 580.196.07. Dart and `sd-cli`
loaded identical library bytes from the v0.5.0-6 CPU and Vulkan archives.
The CPU library SHA-256 was
`cf8598e6644c8b3d7b59fe23368d341c29e9a356b49d4e4e04e532bd531233e8`
and the Vulkan library SHA-256 was
`1631aac12cd6555e94eaf84d1d57cc6ec4543132d5bf2088df6289b14e2acb1a`.

| Backend and archive | 96-pixel tile, cold / warm across two runs | Peak host RSS | Largest seam ratio | Active C exit |
| --- | --- | ---: | ---: | --- |
| CPU, CPU archive | 8.629 / 8.636 s, 8.661 / 8.633 s | 720.1 MiB | 0.943× | 37, 39 ms |
| CPU, Vulkan archive | 8.656 / 8.575 s, 8.624 / 8.591 s | 768.1 MiB | 0.943× | 69, 74 ms |
| Vulkan, Vulkan archive | 0.133 / 0.040 s, 0.137 / 0.041 s | 718.2 MiB | 0.955× | 105, 115 ms |

Peak host RSS includes Dart and runtime startup in a separate single-tile
process. Its slowest 96-pixel CPU tile took 8.925 s with one thread. Its
first Vulkan tile took 2.552 s, and the second took 0.040 s. L4 samples
reached 91% utilization and 290 MiB of device memory. The measured CPU times
keep the common Linux tile limit at 96 pixels.

The tiled and untiled RGB bytes matched the same-device CLI exactly on every
run. Reuse after cancellation and reload both reproduced the same output. The
Vulkan and CPU-only archives also produced the same RGB bytes in CPU mode.
AMD and Intel GPUs were untested for MoSR.

### Windows x64 PixelShuffle MoSR

The same checkpoint passed on Windows Server 2022 with a 16-vCPU, 2.20 GHz
Xeon, Dart 3.13.1 and an NVIDIA L4 with driver 621.40 in WDDM mode.
Dart and `sd-cli` used the same DLL from the published v0.5.0-6 archives.
The CPU DLL SHA-256 was
`2276bc6342f87b97a33e72d2f426705db3f9afbd71b2feec3181c240333f4ae4`
and the Vulkan DLL SHA-256 was
`4c2213b8725ce317cf9d41572ca36f8cb0be514f11e073bcfcafffdca9a753bc`.

| Backend and archive | 80-pixel tile, cold / warm across two runs | Peak host RSS | Largest seam ratio | Active C exit |
| --- | --- | ---: | ---: | --- |
| CPU, CPU archive | 6.209 / 6.149 s, 6.207 / 6.123 s | 751.9 MiB | 1.339× | 5, 5 ms |
| CPU, Vulkan archive | 6.319 / 6.233 s, 6.311 / 6.202 s | 752.2 MiB | 1.339× | 12, 9 ms |
| Vulkan, Vulkan archive | 0.152 / 0.048 s, 0.150 / 0.045 s | 800.2 MiB | 1.332× | 70, 46 ms |

Peak host RSS includes Dart and runtime startup in a separate single-tile
process. In that process the first Vulkan tile took 8.513 s and the second
took 0.135 s. The 80-pixel tile stayed below 10 s on both devices, including
the first Vulkan run in that process. Windows keeps the 80-pixel limit.

Both tiled and untiled RGB matched the same-device CLI exactly in every run.
The CPU and Vulkan archives produced identical RGB in CPU mode. Both
backends produced the same output after cancellation, reuse and reload.
AMD and Intel GPUs were untested for MoSR.
