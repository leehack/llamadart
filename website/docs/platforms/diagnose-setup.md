---
title: Diagnose setup
description: Collect model-free desktop, mobile and browser setup reports, or verify local native runtime loading with llamadart:doctor --check.
---

These model-free desktop commands run on macOS, Linux and Windows.

| Command | Reports | Exit codes |
| --- | --- | --- |
| `dart run llamadart:doctor` | [Setup snapshot](#desktop-setup-report) | `0` report produced (or `--help`), `1` no report could be produced, `64` invalid arguments |
| `dart run llamadart:doctor --check` | [Setup snapshot plus isolated runtime checks](#isolated-native-check) | `0` checks passed, `2` report produced with a failed check, `1` no report, `64` invalid arguments |
| `dart run llamadart:doctor --check --devices` | [Desktop backend and GPU check](#desktop-backend-and-gpu-check) | Same as `--check`. CPU selection and unavailable GPU information alone exit `0`. |
| `dart run llamadart:doctor_native` | [Setup snapshot plus one runtime probe](#isolated-native-check) | `0` report produced (or `--help`), including a failed check; `1` no report; `64` invalid arguments |

## Desktop setup report

On macOS, Linux or Windows, collect a bounded setup snapshot before loading a
model:

```bash
dart run llamadart:doctor
dart run llamadart:doctor --json
dart run llamadart:doctor --help
```

The JSON command writes one schema-versioned document to stdout. Exit 0 means
a report was produced, **not** that a runtime works; exit 1 means no report
could be produced; invalid arguments exit 64.
The collector itself performs bounded local package-metadata reads and no
network, subprocess, native initialization, native-asset resolution, GPU probe
or model load. `dart run` can run the package build hook **before main**: it may
prepare/download native assets, print build output, or fail before a report is
produced. Capture/parse the CLI's report stdout only after a successful launch.

The public API is usable from a desktop Dart IO process, including a desktop
Flutter process:

```dart
import 'package:llamadart/llamadart.dart';

Future<void> main() async {
  final LlamaRuntimeSetupReport report =
      await collectLlamaRuntimeSetupReport();
  print(report.toText());
}
```

Schema 1 contains normalized OS/version/ABI architecture, Dart version,
llamadart's **own** package version (unknown if source metadata is unavailable),
and expected native release tags with published-bundle policy from the hook's
selectors. Unrecognized metadata becomes `unknown`; Flutter version is unknown
and is not inferred from the Dart CLI. macOS x64 LiteRT-LM and Windows arm64
LiteRT-LM/stable_diffusion are marked unavailable under current publication
policy. Unknown OS/ABI combinations stay unknown. Policy is separate from
observed native loading: custom bundles, hook settings and Apple companions can
differ. No report field proves which assets were emitted or loaded. Actual
loaded versions/backend/GPU, model capabilities and inference remain
`unknown`/`not_checked`.

The OS version is numeric when recognized. On Linux it is the kernel release
without the suffix or build text (for example, `7.0.0`). On Windows it includes
the build number (for example, `10.0.26100`). On macOS it is the product version
without the build identifier (for example, `26.0`).

Only the names `LLAMADART_NATIVE_LIB_DIR`, `LLAMADART_BACKEND_MODULE_DIR`, and
`LLAMADART_LITERT_LM_LIB_DIR` are reported as `set`/`unset` (an empty value counts
as set). Values, paths, arbitrary environment variables, exception text and
logs are excluded. Remediation uses fixed codes and hints.

A desktop CLI report describes its own process. For pre-load model policy,
see [Check a load before it runs](../guides/backend-selection#check-a-load-before-it-runs).

## Mobile setup report

Call `collectLlamaRuntimeSetupReport()` inside the Android or iOS app whose
setup you want to inspect. This call now returns a native report on Android
and iOS, where earlier versions threw `LlamaUnsupportedException`. Run it before
creating an engine or loading a model.

```dart
import 'package:flutter/foundation.dart';
import 'package:llamadart/llamadart.dart';

Future<void> reportNativeSetup() async {
  final report = await collectLlamaRuntimeSetupReport();
  debugPrint(report.toText());
}
```

For a support export, encode `report.toJson()` as JSON. The schema 1
`mobile_app_setup` report adds `runtime_checks`, an Android API level when
known, and a device or simulator label on iOS. Each runtime lists its core
load and ABI result, observed packaging, default backend policy when known,
and fixed findings with remediation. It excludes library paths, raw loader
messages and device identifiers.

- On Android, the report opens a bundled core only when its ELF dependency
  closure is safe to unload. LiteRT-LM is inspected only if already loaded.
  An unloaded LiteRT-LM can still be identified from app packaging.
  `NOT_INSTALLED` means the runtime was neither loaded nor found in a complete
  app inventory. `NOT_CHECKED` can mean the inventory was incomplete or a temporary
  load was unsafe. An installed Stable Diffusion runtime goes through the
  Arm CPU feature check before any load.
  The report observes bundled llama.cpp sidecars in APKs and extracted native
  libraries. The list contains only modules it could find. It reports the CPU
  variant as `unknown` when a CPU module may be present but its score cannot be
  read, including APK-backed builds. llama.cpp defaults to CPU, and the pinned
  Android Stable Diffusion build is CPU-only.
- On iOS, the report inspects already linked or loaded runtime images. An
  embedded framework that has not loaded remains unchecked. llama.cpp uses
  CPU on the simulator and prefers Metal on physical iOS devices.
- LiteRT-LM prefers GPU by policy and may fall back to CPU. The report covers
  visible Android NPU dispatch prerequisites. Dispatcher loadability and GPU
  usability remain unknown.

A `ready` row means the core load and ABI checks passed. The default call
starts no GPU driver. On Web use [the browser setup report](#browser--webgpu-setup-report).

### Opt-in mobile device probe

For GPU troubleshooting, call `collectLlamaRuntimeSetupReport(probeDevices: true)`
before model loading. The probe may initialize a GPU driver in the app process.
A native driver error can terminate the app. Reserve the probe for a deliberate
diagnostic action. It opens no model and performs no inference.

- **Android llama.cpp:** the wrapper reports selected Vulkan adapter facts,
  API and loader versions, and known driver or GPU policy refusals. An empty
  result means no Vulkan device usable by llama.cpp was found. It cannot tell
  whether driver support is missing, Vulkan is software-only, or the probe
  excluded a device. The runtime's GPU usability remains unknown if OpenCL may
  still be available. The per-device `usable` field describes Vulkan only.
  Supported Adreno GPUs can opt into OpenCL. The OpenCL route excludes Adreno
  750, Mali and PowerVR. The probe leaves ggml Vulkan, OpenCL, Hexagon and RPC
  sidecars untouched.
- **Physical iOS llama.cpp and Stable Diffusion:** each resident runtime
  reports Metal slots and memory where available. llama.cpp requires the
  guarded device exports from `llamadart-native` v1.2.0-4 or later. A resident
  wrapper without them reports `DEVICE_PROBE_UNSUPPORTED` with unknown GPU
  usability. `METAL_BACKEND_UNAVAILABLE` means llama.cpp found no registered
  Metal backend. `METAL_NO_DEVICES` means the runtime reported no Metal GPU.
  The simulator skips both queries. The llama.cpp probe reported a usable
  Metal GPU on iPhone 16 Pro (iOS 18.3.2), iPhone 17 Pro (iOS 26.5.1),
  and iPhone SE 3 (iOS 26.3.1) with `llamadart-native` v1.2.0-6.
- **LiteRT-LM:** GPU usability remains unknown. The report creates no LiteRT-LM
  engine. Android Stable Diffusion remains CPU-only.

The `mobile_app_device_setup` scope adds a `devices` list under each
`runtime_checks` entry. Each entry includes a probe-local slot, a sanitized
name when allowed, backend, device type, and known eligibility. A usable device
has passed the observed setup checks. Test actual GPU startup and model fit
separately. Desktop callers receive `LlamaUnsupportedException` for this
option. Use `dart run llamadart:doctor --check --devices` on desktop.

Further device diagnostics are tracked in [#124](https://github.com/leehack/llamadart/issues/124).

## Browser / WebGPU setup report

Call `collectLlamaWebSetupReport()` from the page running your Dart Web or
Flutter Web app. Run it after your bridge bootstrap settles to inspect the
static capabilities of the loaded bridge. `BRIDGE_NOT_LOADED` means the bridge
global was absent when sampled. The llama.cpp row lists it only when the page
advertises setup; otherwise the row shows `NOT SET`.
`WebGpuLlamaBackend(bridgeScriptUrl: ...)` and `LiteRtLmBackend(moduleUrl: ...)`
can load their modules on demand. When those URLs are supplied only as
constructor arguments and no preload or page configuration is visible, the
corresponding row shows `NOT SET`.

```dart
import 'dart:convert';

import 'package:llamadart/llamadart.dart';

Future<void> printBrowserSetupReport() async {
  final LlamaWebSetupReport report = await collectLlamaWebSetupReport();
  print(report.toText());
  print(jsonEncode(report.toJson()));
}
```

Schema 1 reports the secure context, cross-origin isolation and whether the
page can post shared Wasm memory. It also checks minimal Wasm compilation,
memory64 validation and browser worker startup. It probes the browser's default
WebGPU adapter, `shader-f16`, the fallback adapter flag and four bounded adapter
limits. The coarse limits status compares the buffer and storage binding limits
with 256 MiB. Check actual model fit separately. The adapter request has
a two-second deadline. On timeout, the report records `adapter: error` and
includes the other observations. Missing limits are `null` in JSON. The bridge
section shows the expected release tag, the loaded bridge version, static
capability flags and whether bootstrap recorded an error. The loaded version
comes from the `LlamaWebGpuBridge.version` static (bridge `v0.1.97+`)
and identifies only the JavaScript wrapper. It is `unknown` when the bridge is
absent, predates the static, was built without release metadata, or reports a
value other than `vMAJOR.MINOR.PATCH` or `bNNNN`. A loaded version that differs
from the expected release tag means the page serves a different bridge release
than this package pins.

The fallback posture describes browser prerequisites. An unavailable adapter
or missing `shader-f16` indicates WebAssembly CPU fallback under automatic
device selection. Shared Wasm memory enables the threaded path. If posting
shared memory fails on a non-isolated page, the report indicates single-thread
fallback or an explicit opt-out. If the same probe fails on an isolated page,
threading is `unknown`. The selected Wasm memory mode is always `unknown`
because it depends on the core and model load.

Override fields contain allowlisted URL setting names as `set` or `unset`
and the normalized single-thread policy. JSON and text omit URL values, raw
browser errors and device identity. The storage section reports Cache Storage
exposure, OPFS access with Web Locks, existing persistence and an estimated
headroom bucket. Storage checks write no entries and request no persistence.

When Worker is available, a call starts and immediately terminates one tiny
`blob:` module worker. A CSP that forbids it logs one policy violation and sends
it to the page's CSP reporting endpoint if configured. The minimal Wasm
compile can also log a CSP violation and send it to that endpoint. The report
records `blocked_csp` for Wasm only when the browser delivers a matching
violation event. In WebKit 26.6 testing, CSP blocked Wasm compilation without
delivering that event, so the result was `unknown`. The worker
result is an environment observation. It matters when bridge assets come from
another origin or a direct worker start fails. A worker timeout is `unknown`.

The text report has a status and any problem and fix for llama.cpp, LiteRT-LM
Web and the Web image bridge. `OK` means the observed setup prerequisites
are satisfied. `DEGRADED` indicates a known limitation, such as a
single-thread or CPU route. `BLOCKED` names a prerequisite the runtime
requires. `NOT SET` means the page does not expose configuration for that
runtime. A URL-only lazy configuration or unread prerequisite is `UNKNOWN`.
For a lazy image bridge, the report also lists any known browser gate. Collect
again after preloading the module or first using image generation.

The collector inspects preloaded LiteRT-LM Engine and Backend exports and the
image bridge's static API and full-VAE flags. It checks module URL presence
without reading the values. It makes no asset requests or engine calls. Core
startup, served files, model capabilities and inference remain unchecked. Run
`dart run llamadart:web_setup --check` on desktop to verify local assets and
test the target model separately. The Web collector throws
`LlamaUnsupportedException` on native platforms. Probe results depend on the
actual page headers and browser. Local Chrome tests use real APIs for the
permissive case and simulate restricted storage and worker failures. Safari,
Firefox and device-specific WebGPU behavior need separate verification.

## Isolated native check

Check local desktop runtime loading from the consuming Dart package:

```bash
dart run llamadart:doctor --check
dart run llamadart:doctor --check --runtime llama_cpp --json
```

By default the command checks `llama_cpp`, `litert_lm` and `stable_diffusion`
in that order. Use `--runtime` to check one. An undeclared optional image
runtime or an undeclared runtime that publication policy marks unavailable
is informational in the all-runtime check. Requesting either explicitly makes
its absence a failed check. A missing declaration for another published
runtime remains a failure. The asset list cannot distinguish an intentionally
excluded runtime from an incomplete build. Text reports linked SwiftPM runtimes as `IN APP`
and absent runtimes as `NOT INCLUDED`. A failure includes its code and a fix.

```text
llamadart 0.38.0 native check: Linux 6.14.0 x64, Dart 3.13.1
Result: 1 of 3 runtimes failed to load.

llama.cpp         OK      v1.2.0-7 expected; backends: cpu, vulkan

LiteRT-LM         OK      v0.21.0-4 expected; C API 1.2.0

stable-diffusion  FAILED  VULKAN_LOADER_MISSING
    The Vulkan loader (libvulkan.so.1) could not be found.
    Fix: Install a Vulkan GPU driver or the libvulkan1 package on Debian or Ubuntu, or set llamadart_stable_diffusion_backends to [cpu] and rebuild.

This checks that the native libraries load. It does not test a GPU, a model or your app.
```

JSON keeps schema version 1 and the setup fields, with scope
`desktop_native_check` and a `native_checks` array. Each check includes its
code, phase, source, local asset inventory, available identity fields and a
hint. `publication_policy[].native_loading` is `checked` for runtimes with
a check result, including failures. The top-level remediation list has one
entry per code. `loaded_release` remains `unknown` because the runtime exports its
upstream identity or C ABI instead of the owner's exact release tag.
`observations.emitted_libraries` describes the local manifest. GPU, backend,
model and inference observations remain unchecked.

The existing `dart run llamadart:doctor_native --runtime llama_cpp --json`
command checks one runtime and preserves the setup snapshot under `setup`
with its result under `native_probe`. It exits 0 when it writes a report,
including when the check fails.

It reads only the current ABI's supported absolute-file entries
from the local native-assets descriptor next to the active package config.
Those are local declarations, which can be stale; they do not prove the assets
compiled into a consuming app. It never guesses a release from file paths,
hashes or expected publication policy, or searches neighboring caches after a
declared target fails. Check text lists overrides only when set. JSON records
presence as `set` or `unset`. The checked declaration can differ from an override.

On macOS the build hook does not declare LiteRT-LM as code assets: it keeps the
runtime in its own cache under the `llamadart` package root, and the runtime
loads it from there. When the descriptor declares no LiteRT-LM runtime, the
command finds that cache with the runtime's own cache lookup, without
`LLAMADART_LITERT_LM_LIB_DIR`, and checks it like a declaration, reporting
`target_source: build_hook_cache` and `loader_strategy: direct_hook_cache_files`
instead of `local_manifest_declaration` and `direct_declared_files`. It searches
only from the `llamadart` root in the active package config, where the hook
writes. An app searches its working directory, script directory and executable
directory (and their ancestors) first, so a stray cache there can win at run
time. The cache can also outlive the runtime selection: after `litert_lm` is
deselected, an earlier cache still reports `SURFACE_OBSERVED`, and the runtime
would load it too.

Each runtime opens in its own bounded process. The process checks selected
symbols, compile-time identities and ABI markers, and runs the applicable
x64 CPU preflight before opening the image runtime. Native constructors can
run at load time. The check starts no engine, GPU/device probe, model or
inference. It runs no shell command, hook or network request. The outer
`dart run` can still prepare assets before the check starts.

`doctor --check` gives each helper 90 seconds to start, including Dart
compilation, then 15 seconds for the check (20 seconds with `--devices`).
`doctor_native` gives its helper
the same startup limit and 30 seconds for the check. Both reserve up to
three extra seconds for termination and cleanup. On macOS and Linux,
Ctrl-C or SIGTERM delivered to the doctor process stops the active child
and removes its private diagnostic files. On Windows, the deadlines trigger
cleanup. A crashed or timed-out process is reported separately from the
other runtimes. If the helper did not start in time, the report suggests
retrying when the computer is less busy.
Manifest content is read inside the timed child, so a concurrent replacement
cannot strand a parent file open. Non-regular files and manifest/IPC symlinks
are refused before opening. Parent IPC reads happen only after confirmed child
exit, using its small private files with no other writer. This assumes responsive
local filesystem operations; it does not promise interruption of arbitrary
kernel/network-filesystem stalls or protection against hostile same-user path
replacement. This is not a sandbox for malicious native code.

`OK` in text and `SURFACE_OBSERVED` in the check JSON mean the declared files opened and the selected symbols/ABI
markers were observed in that child. It does not prove all bindings, production
loader resolution, a loaded owner release, usable hardware or model execution.
On Windows the child preloads declared app-local dependencies in import
order. For llama.cpp this includes the x64 OpenMP DLL (`vcomp140.dll`) before
`ggml-base.dll`, and `llama.dll` before the wrapper's `llama-common.dll` and
`mtmd.dll` dependencies. The check inventories ggml backend modules without
opening them, so a llama.cpp core failure does not implicate the Vulkan loader.
The image runtime checks for the Vulkan loader if opening
`stable-diffusion.dll` returns Windows error 126. Its advice is conditional
because the CPU and Vulkan builds share that filename.

`production_loader`, `emitted_app_libraries`, GPU, model and inference remain
unchecked, and `loaded_release` remains unknown.

`ASSET_NOT_DECLARED` means the local descriptor and applicable hook cache have
no target. The report distinguishes configuration and file failures, loader
failures, missing symbols, rejected identities, child failures and timeouts.
Recognised loader reasons may identify a missing dependency (see [Linux prerequisites](./linux-prerequisites) for libgomp), incompatible
binary, C/C++ library version, permissions, or macOS signing policy.
`LOADER_FAILED` indicates an unrecognised reason. The report omits loader
messages, child output and paths, and exposes only fixed loader facts such
as an OS error number or an allowlisted dependency name. Full app loader
errors can contain private paths. Desktop llama.cpp and LiteRT-LM exceptions
keep the full loader message and include a doctor code when the loader
identifies a matching failure. A LiteRT-LM app can report missing libraries
without a code if the loader cannot tell whether the build excluded the
runtime or the app is missing files. On macOS, Gatekeeper can delay the load
of a quarantined library. Let the check finish or replace that library with
a trusted signed copy before retrying.

The default `doctor` report and `collectLlamaRuntimeSetupReport()` remain
metadata-only. Broader diagnostics remain in
[#124](https://github.com/leehack/llamadart/issues/124).

## Desktop backend and GPU check

```sh
dart run llamadart:doctor --check --devices
dart run llamadart:doctor --check --devices --runtime llama_cpp --json
```

Add `--devices` to inspect registered backends, GPU slots, available memory
readings, and what the default settings select. The check also explains
CPU selection, such as a missing GPU module, software-only Vulkan, a GPU
that fails backend requirements, or a runtime that defaults to CPU.
`unknown` means the probe could not settle the answer. LiteRT-LM can report
its backend policy on macOS and Windows, where listing GPUs would require
loading a model. For LiteRT-LM, the JSON `available_backends` list is the
build's backend policy. Read `gpu_usability` for host availability. The text
marks a policy backend when GPU use is unavailable on that host.

With multiple image GPUs, stable-diffusion.cpp resolves placement at model
load using available memory and runtime settings. A single visible image GPU
remains the default even when free memory is at or below the planner's
reserve. An explicit visibility filter can hide GPUs or expose a software
Vulkan adapter; the report lists filter names only.

The JSON scope is `desktop_native_device_check`. Read each runtime's
`device_probe`. When a scalar selection is `multiple`, read both ordered
lists in `device_probe.default_selection`. A device whose name is withheld
still has a slot. The report omits PCI identifiers, UUIDs, paths, raw loader
output, and environment values. RPC and NPU backends are outside this check.

Each runtime gets a fresh child process with up to 90 seconds to start,
then 20 seconds for the check and three seconds for termination and
cleanup. When stderr is a terminal, the command announces each runtime
as its check begins. The child flushes its report
and uses Dart's process exit to skip native static destructors. A crash
or timeout during device initialization fails that runtime's check and
exits `2` after the other runtimes finish. A clean probe exits `0` even
with CPU selection or unknown GPU usability. Model loading, VRAM fit,
inference, and the application's own loader require separate checks.
