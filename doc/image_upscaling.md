# ESRGAN image upscaling qualification

The Preview API admits ESRGAN on macOS arm64 CPU and Metal. It requires
the five guarded upscaler exports and a bundled stable-diffusion-native
release of v0.5.0-2 or later. Linux x64 CPU requires an equivalent local
run on that platform. MoSR, Web, mobile, Windows and other accelerators
remain outside the qualified scope.

## Runtime and model

- Wrapper commit `e032324cd393ca07c8f29f85d12223600ba7d2a3` from
  [stable-diffusion-native PR #87](https://github.com/leehack/stable-diffusion-native/pull/87).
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

Run these commands from a sibling `stable-diffusion-native` checkout at
the wrapper commit above. The examples target provides the independent
`sd-cli -M upscale` reference.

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

From the llamadart checkout, set `upscale_model` to the verified model path
and run the matrix scenario with the runtime bundled in the basic example.

```bash
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-upscaling --model-path "$upscale_model" --dry-run
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-upscaling --model-path "$upscale_model"
```

The default runs both backends sequentially and saves RGB PNGs and JSON
receipts under `build/image-upscaling`. The single-device selections
`--backend cpu` and `--backend metal` omit the cross-device comparison.

## Acceptance criteria

| Check | Required result |
| --- | --- |
| 64×64 untiled and 160×120 tiled input, 4× ESRGAN | RGB bytes match same-device CLI output exactly |
| Metal against CPU | RGB mean absolute error ≤ 1.0 |
| Tiled seams on 160×120 input | Mean RGB gradient ≤ 1.5× nearby interior gradients |
| Largest supported 128×128 tile, one thread | Cold and warm untiled runs each under 10 seconds |
| 160×120 at tile size 64 | Monotonic 0/6 through 6/6 |
| Cancel and reuse | Task settles as cancelled, repeated result matches the original RGB |
| Reload and dispose | Reload reproduces RGB, tracked handle count returns to its baseline |
| Replacement and corruption | Swapped MoSR output refused, malformed model and lazy payload failures typed |
| Active process exit | Exit code 0 in under 15 seconds from the active-tile marker, no ggml assertion |

## Measurements

Provisional runtime under test is a local build of `e032324cd`.
Qualification of the published v0.5.0-2 archive is pending.

Measured on an Apple M4 Max running macOS 27.2.1. The local runtime dylib
SHA-256 was `5a4b394a4cdd6c6aa49353eb4577e0b1bb493d92dc7018292b75e6fc7efec1ef`,
the local runtime archive SHA-256 was
`1bce6201246b69fefcbadc39fcd77f8d02f1e9a4c10492544a79e9077b18c3b5`,
and the `sd-cli` executable SHA-256 was
`9a5fc9612dcdca5476caabc1e0f76dfac0cd8257150ff12c059ba8c1ab84c671`.

| Check | CPU | Metal (MTL0) |
| --- | ---: | ---: |
| Maximum supported 128×128 tile, cold / warm, one thread | 6.083 s / 6.006 s | 0.116 s / 0.060 s |
| Same-device CLI mean absolute RGB error, untiled and tiled | 0 / 0 | 0 / 0 |
| Tiled vs untiled reference, mean / maximum RGB channel error | 0.23643 / 20 | 0.23658 / 20 |
| Largest measured seam-to-interior gradient ratio | 1.074× | 1.099× |
| C exit during active upscale, from the active-tile marker | 0.767 s | 0.214 s |

The 64×64 and 160×120 inputs produced 256×256 and 640×480 RGB output.
Metal vs CPU had mean absolute RGB channel error of 0.01318 untiled
and 0.01285 tiled, with maximum channel error 1 in both cases. Visual
inspection showed no abrupt steps at the tile overlaps in either backend's
output.

Both backends reported every progress value from 0/6 through 6/6, cancelled
during the tiled run, reused the same model, and reproduced identical pixels
after reload. Both refused swapped MoSR output and direct PixelShuffle MoSR
loads. Short PyTorch and Safetensors payloads, a PyTorch CRC error, random
bytes, and synthetic diffusion and MoSR gps weights all produced typed
failures. The tracked handle count returned to its initial value after
disposal. Both active-upscale subprocesses exited with code 0.
