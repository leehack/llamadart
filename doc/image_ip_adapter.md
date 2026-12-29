# SD 1.5 IP-Adapter image prompts

Load a full-VAE SD 1.5 checkpoint with a classic SD 1.5 IP-Adapter and a
CLIP ViT-H/14 vision encoder. Use `ImageModelComponent.auto` for both
components. Explicit roles also require readable, compatible headers.
The engine includes all three files in its memory estimate. The native
program reads the adapter and encoder weights on the first conditioned
request and can retain both until engine disposal.

Check `(await engine.capabilities).supportsIpAdapter` after load. Pass
`IpAdapterImageGenerationRequest` with `ImageIpAdapterCondition` and an
`ImageIpAdapterPixels.rgb` reference. Decode compressed images and composite
their alpha before supplying interleaved RGB bytes. Reference sides can be
1–4096 pixels and do not need to match the output. The runtime center-crops
references past a 4:1 aspect ratio. Output sides must be multiples of 64
from 64 through 2048. Strength ranges from 0 to 2. At zero the program still
validates the two conditioning files, and the output matches a plain request
with the same settings. Ordinary requests on the same engine generate
without reference conditioning.

| Host | Device | Runtime |
| --- | --- | --- |
| macOS arm64 | CPU, Metal | stable-diffusion-native v0.5.0-7 or later with the guarded IP-Adapter program |
| Other native hosts and Web | Unqualified | `LlamaUnsupportedException` |

The recipe requires one checkpoint with its embedded full VAE. It refuses
other model families, IP-Adapter Plus, FaceID, alternative vision encoders,
extra components, local Diffusers directories and checkpoint sets. A
conditioned request cannot combine editing, ControlNet, LoRAs, hires fix,
VAE tiling, circular axes, custom sigmas, sampling previews or flow shift.

## Reproduce the qualification

Use the following files, with these SHA-256 digests.

| Role | Repository revision and file | Size (bytes) | Licence | SHA-256 |
| --- | --- | ---: | --- | --- |
| Checkpoint | `stable-diffusion-v1-5/stable-diffusion-v1-5@451f4fe16113bff5a5d2269ed5ad43b0592e9a14`, `v1-5-pruned-emaonly.safetensors` | 4,265,146,304 | CreativeML Open RAIL-M | `6ce0161689b3853acaa03779ec93eafe75a02f4ced659bee03f50797806fa2fa` |
| Adapter | `h94/IP-Adapter@018e402774aeeddd60609b4ecdb7e298259dc729`, `models/ip-adapter_sd15.safetensors` | 44,642,768 | Apache-2.0 | `289b45f16d043d0bf542e45831f971dcdaabe18b656f11e86d9dfba7e9ee3369` |
| Vision encoder | Same adapter revision, `models/image_encoder/model.safetensors` | 2,528,373,448 | Apache-2.0 | `6ca9667da1ca9e0b0f75e46bb030f7e011f44f86cbfb8d5a36590fcd7507b030` |

```sh
dart run tool/testing/run_local_e2e.dart --list
export LLAMADART_SD15_IP_ADAPTER="$adapter" LLAMADART_SD15_CLIP_VISION="$vision"
dart run tool/testing/run_local_e2e.dart --scenario image-ip-adapter \
  --model-path "$checkpoint" --backend cpu --dry-run
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-ip-adapter --model-path "$checkpoint" --backend cpu
```

Repeat with `--backend metal`. The scenario uses 256×256 images at seed 42
to check steering, two references, two strengths, deterministic replay,
ordinary requests after conditioning, extreme aspect ratio, and cancellation
and reuse. Zero strength must match ordinary generation for Euler/discrete,
omitted selectors, and LCM with its default schedule.

For direct C parity, build the reference against the published macOS arm64
archive's headers and dylib. The reference uses the same procedural image,
512×512 output, 12 steps, CFG 7 and seed 7 as the upstream program test. It
sets the kernel modes explicitly to match the Dart scenario, which disables
flash attention and direct VAE convolution.

```sh
clang++ -std=c++17 -O2 -I"$runtime/include" -L"$runtime/lib" \
  -Wl,-rpath,"$runtime/lib" \
  example/basic_app/test/fixtures/image_ip_adapter_native_reference.cpp \
  -lstable-diffusion -o "$scratch/ip-adapter-reference"
"$scratch/ip-adapter-reference" "$checkpoint" "$adapter" "$vision" \
  cpu "$scratch/orange.ppm"
export LLAMADART_IP_ADAPTER_NATIVE_RGB="$scratch/orange.ppm"
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-ip-adapter --model-path "$checkpoint" --backend cpu
```

For Metal, regenerate the reference with `MTL0` and run the Dart scenario
with `--backend metal`. The test compares exact RGB bytes.
