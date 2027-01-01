# SD 1.5 IP-Adapter image prompts

Load a full-VAE SD 1.5 checkpoint with a classic or Plus SD 1.5 IP-Adapter
and a CLIP ViT-H/14 vision encoder. The adapter header selects the guarded
native program, so both variants use the same model component and request.
Use `ImageModelComponent.auto` for both components. Explicit roles also
require readable, compatible headers. Classic accepts Safetensors and GGUF
adapters, and Plus requires the Safetensors adapter file.
The engine includes all three files in its memory estimate. The native
program reads the adapter and encoder weights on the first conditioned
request and can retain both until engine disposal.

Check `(await engine.capabilities).supportsIpAdapter` after load. It reports
support for the adapter loaded into that engine. Pass
`IpAdapterImageGenerationRequest` with `ImageIpAdapterCondition` and an
`ImageIpAdapterPixels.rgb` reference. Decode compressed images and composite
their alpha before supplying interleaved RGB bytes. Reference sides can be
1–4096 pixels and do not need to match the output. The runtime center-crops
references past a 4:1 aspect ratio. Output sides must be multiples of 64
from 64 through 2048. Strength ranges from 0 to 2. At zero the program still
validates the two conditioning files, and the output matches a plain request
with the same settings. Ordinary requests on the same engine generate
without reference conditioning.

Classic requires stable-diffusion-native v0.5.0-7 or later with the guarded
IP-Adapter program. Plus uses penultimate vision states and requires the
guarded Plus program in v0.5.0-9 or later. Older runtimes refuse to load a
Plus adapter with `LlamaUnsupportedException`. Both variants use the same
host admission rules. The hardware evidence in this table is for classic.

| Host | Admitted device | Hardware evidence |
| --- | --- | --- |
| macOS arm64 | CPU, Metal | CPU and Metal qualified. Metal replayed on v0.5.0-8 |
| Linux x64 | CPU, Vulkan | CPU and NVIDIA L4 Vulkan qualified on v0.5.0-8 |
| Windows x64 | CPU, Vulkan | CPU and NVIDIA RTX 2080 (8 GB) Vulkan qualified on v0.5.0-8 |
| Other native hosts and Web | Refused with `LlamaUnsupportedException` | |

The recipe requires one checkpoint with its embedded full VAE. It refuses
other model families, FaceID, alternative vision encoders,
extra components, local Diffusers directories and checkpoint sets. A
conditioned request cannot combine editing, ControlNet, LoRAs, hires fix,
VAE tiling, circular axes, custom sigmas, sampling previews or flow shift.

## Reproduce the qualification

Use the following files, with these SHA-256 digests.

| Role | Repository revision and file | Size (bytes) | Licence | SHA-256 |
| --- | --- | ---: | --- | --- |
| Checkpoint | `stable-diffusion-v1-5/stable-diffusion-v1-5@451f4fe16113bff5a5d2269ed5ad43b0592e9a14`, `v1-5-pruned-emaonly.safetensors` | 4,265,146,304 | CreativeML Open RAIL-M | `6ce0161689b3853acaa03779ec93eafe75a02f4ced659bee03f50797806fa2fa` |
| Adapter | `h94/IP-Adapter@018e402774aeeddd60609b4ecdb7e298259dc729`, `models/ip-adapter_sd15.safetensors` | 44,642,768 | Apache-2.0 | `289b45f16d043d0bf542e45831f971dcdaabe18b656f11e86d9dfba7e9ee3369` |
| Plus adapter | Same adapter revision, `models/ip-adapter-plus_sd15.safetensors` | 98,183,288 | Apache-2.0 | `a1c250be40455cc61a43da1201ec3f1edaea71214865fb47f57927e06cbe4996` |
| Vision encoder | Same adapter revision, `models/image_encoder/model.safetensors` | 2,528,373,448 | Apache-2.0 | `6ca9667da1ca9e0b0f75e46bb030f7e011f44f86cbfb8d5a36590fcd7507b030` |

The scenario requires all three model paths and the matching direct C parity
PPM. It uses 256×256 images at seed 42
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
export LLAMADART_SD15_IP_ADAPTER="$adapter" LLAMADART_SD15_CLIP_VISION="$vision"
dart run tool/testing/run_local_e2e.dart --list
dart run tool/testing/run_local_e2e.dart --scenario image-ip-adapter \
  --model-path "$checkpoint" --backend cpu --dry-run
TMPDIR="$(mktemp -d)" dart run tool/testing/run_local_e2e.dart \
  --scenario image-ip-adapter --model-path "$checkpoint" --backend cpu
```

For Metal, regenerate the reference with `MTL0` and run the Dart scenario
with `--backend metal`. The test compares exact RGB bytes.

### Reproduce Plus parity

Build the same reference with `-DLLAMADART_IP_ADAPTER_PLUS_REFERENCE` (or
`/DLLAMADART_IP_ADAPTER_PLUS_REFERENCE` for MSVC) against a runtime with the
Plus program. Pass the Plus adapter to the reference executable. Set
`LLAMADART_SD15_IP_ADAPTER_PLUS` to that adapter and
`LLAMADART_IP_ADAPTER_NATIVE_RGB` to the resulting Plus PPM. Keep
`LLAMADART_SD15_IP_ADAPTER` set to the classic adapter for the switch check.
Run the same command with `--scenario image-ip-adapter-plus`. This repeats
the classic checks with Plus, then loads classic and Plus successively and
compares the Plus output before and after both reloads. The Vulkan
default-options run also requires RGB MAE below 6.

### Plus parity on Apple Silicon

On an Apple M4 Max, the full Plus scenario passed on CPU and Metal using
a local build of stable-diffusion-native commit
`d49497fad07b5628255e768f831ec84e5874db47`. Both runs matched the direct
native RGB output at 512×512 and 12 steps. Both also passed reload and
adapter-switching checks.

| Backend | Exact RGB SHA-256 |
| --- | --- |
| CPU | `b074a38322a8081f84c1547796ef7526341b18d4118968298e2c2293719cfe1a` |
| Metal | `d477eb3f8432504717cd8762b371bc0b44ce5569dc7d835d7687898b4d5f1f90` |

### Plus parity on Linux and Windows

The tests used llamadart `fa0a8c069` with prepared stable-diffusion-native
v0.5.0-9 library bytes matched to the release. Both adapters passed native
RGB parity and lifecycle checks on CPU and Vulkan. The Windows Plus CPU
run took 27 min 57 s. Active exit during Plus was checked on Mac only.

| Host and backend | Plus RGB SHA-256 | Classic RGB SHA-256 | Default MAE (Plus / classic) |
| --- | --- | --- | --- |
| Linux x64 CPU | `34f0260b3d1446c97a01b71cac3a7cfaf136d903e915a20cea8ae2a14edb638d` | `3f3fe9dcfc37801404daf9f6bcca5dd204c315c04e6bb2533d934fa1b82c24b2` | — |
| Linux x64 NVIDIA L4 Vulkan, driver 580.196.11 | `271e5e3ef9288fb689676f96ac1f915025cbe853bd92e68c15317425b98e3dfb` | `db1480b8824c8ca82f41a4e4e89326f8fb3c195b0b6c556a213ca937feec93ed` | 0.344 / 3.115 |
| Windows x64 CPU | `7de6e81543edd3552d330418814c239c2ff108ebc1a4f98546df76f6e45c573d` | `2bbcbd3adfdd9257639143d9284b5ccc1988a94bfc9a641f07d92a58f0dc242c` | — |
| Windows x64 NVIDIA RTX 2080 (8 GB) Vulkan, driver 621.47 | `7f71b80c55b2374d13402fd81984a9fa14f86e72832129e06b607ff6c94de740` | `19459942a53262a52c0b7ac32b4b33389fcd46677008c0f4d77fdb5e18eb7d5a` | 1.066 / 3.412 |

The later Dart changes reject GGUF Plus adapters before native load and
correct the FaceID refusal. The merge tightens the Vulkan default-options
comparison to an MAE below 6, and this update raises the local test
timeout to 60 minutes. Those validation and test changes leave the
qualified Safetensors recipe's program ID, inputs and selected backend
the same.

### Linux and Windows x64 reproduction

For classic qualification, use the published `v0.5.0-8` runtime archive for the host and backend. Select
the same CPU or Vulkan build via
`hooks.user_defines.llamadart.llamadart_stable_diffusion_backends` in
`example/basic_app/pubspec.yaml`. Use the same archive for the reference and
the Dart test. For CPU, build a scratch copy of the fixture with output sides
of 64 and two Euler steps. For Vulkan, build the checked-in fixture.

On Linux, build from the repository root with GCC or Clang. Set `$runtime`
to the extracted archive directory, `$scratch` to a scratch directory and
`$backend` to `cpu` or `vulkan`.

```sh
fixtures=example/basic_app/test/fixtures
source="$fixtures/image_ip_adapter_native_reference.cpp"
if [ "$backend" = cpu ]; then
  sed -e 's/nullptr, 512,/nullptr, 64,/g' -e 's/nullptr, 12,/nullptr, 2,/' \
    -e 's/ != 512/ != 64/g' "$source" > "$scratch/ip-adapter-compact.cpp"
  source="$scratch/ip-adapter-compact.cpp"
fi
c++ -std=c++17 -O2 -I"$runtime/include" -I"$fixtures" -L"$runtime/lib" \
  -Wl,-rpath,"$runtime/lib" "$source" -lstable-diffusion -o "$scratch/ip-adapter-reference"
```

On Windows, build from the repository root in the x64 Developer PowerShell
for Visual Studio, with `$runtime` set to the extracted archive directory
and `$backend` set to `cpu` or `vulkan`.

```powershell
$fixtures = 'example/basic_app/test/fixtures'
$fixture = "$fixtures/image_ip_adapter_native_reference.cpp"
if ($backend -eq 'cpu') {
  $source = [IO.File]::ReadAllText((Resolve-Path $fixture).Path)
  $source = $source.Replace('nullptr, 512,', 'nullptr, 64,').Replace('nullptr, 12,', 'nullptr, 2,').Replace(' != 512', ' != 64')
  $fixture = "$runtime/ip-adapter-compact.cpp"
  [IO.File]::WriteAllText($fixture, $source)
}
cl.exe /nologo /std:c++17 /O2 /EHsc /DSD_BUILD_SHARED_LIB "/I$runtime\include" "/I$fixtures" `
  "/Fo$runtime\reference.obj" "/Fe$runtime\lib\ip-adapter-reference.exe" `
  $fixture "$runtime\lib\stable-diffusion.lib" /link /MACHINE:X64
```

For CPU, pass `cpu orange.ppm` after the three model files and run the Dart
scenario with `--backend cpu`. For Vulkan, pass the same discrete GPU slot
that Dart selects, such as `Vulkan0`, followed by `orange.ppm`, and run with
`--backend vulkan`. The slot depends on device enumeration. The direct
comparison uses 512×512 at 12 steps. Set `LLAMADART_IP_ADAPTER_NATIVE_RGB`
to the matching PPM. Vulkan also compares a 512×512/12-step default-kernel
render with the reference and reports its mean absolute RGB error as
`vulkanDefaultMae`. The error must be below 6 RGB levels and below half
the distance from the reference to the same-backend unconditioned render.
The Metal calibration measured 0.38 levels with default kernels and 81.38
without conditioning. This leaves room for backend drift while requiring
the output to stay closer to the reference than an unsteered render.

The engine admits AMD, Intel and integrated Vulkan GPUs. These devices are
untested with IP-Adapter. On a slow machine the first load can outlast the
native exit wait. Let the load finish and dispose the engine before exiting.

### Measured replay

On Apple M4 Max Metal with `v0.5.0-8`, the 512×512 and 12-step direct C RGB
comparison matched exactly at SHA-256
`fcbee53f377b60cbd9524bc2801035a80cc6aa5d634b97b3cb117ab14e7b495c`.
Steering, zero-strength parity across all three sampler cases, cancellation
and reuse also passed. The runtime archive SHA-256 was
`75a9f9f463a6ea7925722de7505c511b703bb3017c887b6fc91ee35ab4a0f55f`.

### Linux and Windows qualification

All four desktop runs used the pinned model files above and
stable-diffusion-native `v0.5.0-8`. The Dart output matched the direct C
reference byte for byte. All runs passed steering, zero-strength parity
across the three sampler cases, cancellation, reuse and disposal.

| Host and backend | Tested commit | Exact RGB SHA-256 | Default-kernel RGB MAE | Elapsed run time |
| --- | --- | --- | ---: | ---: |
| Linux x64 CPU | `7eb8409b0` | `3f3fe9dcfc37801404daf9f6bcca5dd204c315c04e6bb2533d934fa1b82c24b2` | — | 22 min 16 s |
| Linux x64 Vulkan, NVIDIA L4, driver 580.196.11 | `8258b21e7` | `db1480b8824c8ca82f41a4e4e89326f8fb3c195b0b6c556a213ca937feec93ed` | 3.115 | 54 s |
| Windows x64 CPU | `7eb8409b0` | `2bbcbd3adfdd9257639143d9284b5ccc1988a94bfc9a641f07d92a58f0dc242c` | — | 19 min 38 s |
| Windows x64 Vulkan, NVIDIA RTX 2080 (8 GB), driver 621.47 | `8258b21e7` | `19459942a53262a52c0b7ac32b4b33389fcd46677008c0f4d77fdb5e18eb7d5a` | 3.412 | 58 s |

CPU generation is slow. Allow around 20 minutes for the full qualification
scenario on CPU. It took about one minute on each tested Vulkan GPU. The
Linux times include runner setup, and the Linux CPU time also includes the
C reference render. The Windows Vulkan run recorded zero display-driver
resets.
