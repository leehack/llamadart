# llamadart Studio

Experimental cross-platform AI studio showcasing the [`llamadart`](../..) runtime surface across macOS, Windows, Linux, iOS, Android, and WebGPU.

Studio is under active qualification. Passing tests or a successful build does not
qualify every model, workflow, or platform for production use.

## Architecture

- **[`llamadart_studio_core`](../llamadart_studio_core)**: 100% pure-Dart domain models, ports, adapters, and reactive `StateStore` controllers (zero Flutter imports—reusable directly in Jaspr web apps or CLI hosts, and ready for `genkit_llamadart` integration via `StudioInferencePort`).
- **`llamadart_studio` (this package)**: Adaptive Material 3 Flutter desktop/mobile/web client with incremental streaming updates, keyboard Command Palette (`Cmd/Ctrl+K`), declarative workspace routing, and safe native shutdown.

## Workspaces

1. **Chat & Multimodal**: Non-destructive message branching (`< 1 / 2 >`), vision & audio attachments, expandable reasoning (`<think>`), live tool execution cards, persona/JSON Schema presets, and Markdown/JSON export/import.
2. **Model Hub & Cache Manager**: Curated GGUF & LiteRT-LM catalog, live Hugging Face Hub search with automatic `mmproj` pairing, VRAM/RAM fit badges, SHA-256 verified downloads, and guarded storage management.
3. **Speech Studio**: Neural Text-to-Speech (`Qwen3-TTS`) with speaker-reference cloning & WAV playback, plus Speech-to-Text (`Qwen3-ASR` & `LiteRT Moonshine`).
4. **Image Studio**: Local Stable Diffusion (`SDXS-512` & `SD-Turbo + TAESD`) with live step progress and seed lock.
5. **Developer Playground**: Semantic Embeddings + Cosine Similarity heatmap, Cross-Encoder Reranker, Laya System-1 Decision Head (`systemOne`), Token Inspector, and Prefill/Decode Throughput Benchmark.
6. **Notes**: Persistent notes, source indexing with embeddings, optional reranking, and source-grounded answers.
7. **Coding**: Workspace-scoped chat with file tools, desktop command execution, and explicit trust for repository MCP servers.

After you load a native Gemma 4 GGUF, Studio can prepare the active Chat system
prompt and enabled skills in the background. An early Send takes priority over
preparation. This applies to text Chat with speculative decoding and optional
workspace instructions off.

In **Session Inspector → Hardware**, **Applied configuration** shows the loaded
model’s backend, context, and GPU layer target. Native load reports add the
selected device, decode and batch threads, and any fallback reasons. LiteRT-LM
can show **Pending first generation** while it initializes. Use **Copy
configuration** to include these settings and adjustments in a bug report.

On phones, Coding keeps the draft and Send/Stop controls below Agent, Files and
Edits. File links reveal a full file detail with button/system Back to files and an explicit
Use as context toggle; setup opens separately. Local shell commands and stdio MCP
processes are unavailable on iOS/Android and Web; network MCP remains available.
On iOS/Android, **Create local workspace** makes a new, empty folder in persistent
app storage and enables file tools without an external provider grant. Ask the
agent to create files (including nested paths), browse them in Files, and use
**Copy** in file details to copy text elsewhere. The last selected root reopens
on restart, and an app-stored folder is found again after the app's storage
moves (for example, during an iOS update); **Open local workspace** in Coding
setup reopens earlier local folders. A saved root that cannot be found is never
replaced with another folder: Coding shows the error, keeps the setting and the
existing folders, and waits for you to reopen a folder through Coding setup.
App data removal or uninstall removes local workspaces. Creation
never reuses an existing workspace. Local shell and process MCP stay unavailable.
External folder selection only works for already accessible filesystem paths;
provider URI/security-scoped access and durable provider grants are unsupported.
Web local workspace files and creation are unavailable.
Completed Coding tool cards expand to show full arguments and results, including
server-reported failures. On desktop, the built-in Dart MCP registers the selected
workspace before becoming ready and restarts when the root changes, clearing old
SDK roots. Custom server roots and repository trust remain separately configured.

Revert checks the bounded post-edit UTF-8 bytes and refuses a file changed since
that edit. Changes without a retained snapshot require manual review.

### Model Hub filters

In **Browse** or **On device** (**Downloaded** on Web), use the **GGUF** and
**LiteRT-LM** chips to narrow results by file format. **Installed only** in
Browse includes downloaded weights and discovered local files. Open **Filters
& sort** for modality, hardware fit, capabilities, and ordering. Selecting
multiple capabilities requires a model to match all of them. The result count
updates as you change filters. **Reset** clears the search and selections and
restores **Recommended first**. Filters are kept in memory for the current app
session. Live Hugging Face repository search has its own results.

**GPU** selects models estimated to fit fully in GPU memory. It uses reported
GPU diagnostics on native hosts and Studio's browser memory limits on Web.
**CPU** estimates fit from reported system RAM on native hosts. Models with
unverified memory fit stay in unfiltered results. **NPU** uses the host's
verified Android dispatch or Hexagon eligibility for Chat models. For Hexagon
GGUF models, it also requires an estimated fit in reported system RAM.
Eligibility and memory estimates can change with the device, context, and model.

**Recommended first** keeps host recommendations ahead of catalog
recommendations, followed by other models. Installed models appear first
within each group. You can also sort by **Installed first**, **Smallest
first**, **Largest first**, or **Name A–Z**. Models with unknown sizes appear
last in either size order.

## Running Locally

Linux WAV playback needs GStreamer's runtime plugins in addition to the build
headers. On Ubuntu/Debian, install `gstreamer1.0-plugins-base` and
`gstreamer1.0-plugins-good`. Speech and Notes create their audio player only on
playback, after checking these runtime elements; a missing dependency shows an
actionable playback error while recording, inference, WAV export and note editing
remain available. See [Linux prerequisites](../../website/docs/platforms/linux-prerequisites.md).

The default Linux image runtime uses Vulkan. Studio preflights the system
loader before probing or loading images and shows an unsupported reason if a
compatible driver/ICD is unavailable, allowing the other workspaces to start.
This preflight does not qualify image inference or every driver failure. A
custom build selecting `llamadart_stable_diffusion_backends: [cpu]` should also
set `requiresLinuxVulkan: false` when constructing its `DirectLlamaImagePort`.

Use Flutter 3.50.0 (Dart 3.14.0), pinned in this package's
`.flutter-version`. Studio uses its own SDK pin independently of the root package.

Studio retains the SDK's Material library for compatibility with
`flutter_markdown`, whose theme API accepts the SDK's `ThemeData`. Flutter 3.50
deprecates that library in favor of `material_ui`, which defines distinct theme
types. Imports carry a narrow deprecation ignore until the Markdown dependency
can migrate with the UI.

Selectable outputs use static-text semantics with a selection area. This avoids
a Flutter 3.50 macOS accessibility bridge crash when read-only text changes,
while retaining selection, copying, and readable accessibility text. Native
regressions exercise the SPM engine framework used by the macOS app. The
inspector opens at full width, page fades retain semantics, and sliders have
separate semantics containers so overlay children always have attached parents.
Incomplete replies and tool round exhaustion report actionable errors while
preserving visible tool results.

```bash
cd packages/llamadart_studio
flutter pub get
flutter run -d macos
```

For Web, build with the package helper so the pinned runtime bridge assets are
included and validated:

```bash
./tool/build_web.sh
```

Serve `build/web` with `Cross-Origin-Opener-Policy: same-origin` and
`Cross-Origin-Embedder-Policy: require-corp` response headers.

Image Studio runs on the web only in a build made with
`./tool/build_web.sh --image`, which also vendors the image bridge assets
(about 47 MB) and needs a Chromium with WebGPU `shader-f16`. Without `--image`
Image Studio shows why generation is unavailable. The browser downloads the
selected checkpoint into its own storage on **Load Checkpoint**.

Web batch and micro-batch changes in Expert tuning take effect after
**Apply & Reload**. Auto keeps the runtime's model-specific defaults. If a
custom model cannot load, reduce its context or batch sizes, or try a smaller
model.

A successful Web build verifies packaging, not model inference or browser GPU
compatibility. Local model acceptance tests are opt-in and require explicit model
paths; see the `local_*_acceptance_test.dart` files under `test/` and
`integration_test/` in the two Studio packages for their inputs.

On Android, a download you start in Studio can keep receiving model data with
the screen off or while you use another app. Allow notifications to see
progress and cancel from the notification shade. Swiping Studio out of Recents
ends the transfer. See the [Android download checks](../../website/docs/maintainers/feature-validation.md#studio-android-model-downloads)
for the service timeout and recovery behavior.

### Android NPU preview

Studio probes the Android host before enabling NPU for a compatible model.

- **Google Tensor G6, API 37+**. In Model Hub, select **Gemma 4 E2B for Tensor
  G6** under **Recommended · Tensor G6 NPU** and choose **Download & Load** to
  fetch the pinned 3.45 GB model.
- **MediaTek MT6989, API 31+**. Use a Studio build with the MediaTek runtime
  feature installed. Obtain `Gemma3-1B-IT_q4_ekv1280_mt6989.litertlm` from the
  publisher after accepting its access terms. In Model Hub, choose **Import
  MT6989 model** and browse to the local file. Studio verifies the pinned size
  and SHA-256 in private app storage. Device tests confirmed NPU participation,
  and semantic qualification remains open in
  [#2455](https://github.com/leehack/llamadart/issues/2455).
- **Qualcomm Hexagon HTP, Android arm64**. On a host that passes the HTP
  probe, Model Hub puts **Qwen3 0.6B (Q4_0)** first with the badge
  **Recommended · Hexagon NPU**. Loading that recommendation selects NPU.
  To change the target for a loaded GGUF, choose **NPU**, **CPU**, **GPU**, or
  **Auto** in **Inspector → Hardware → Compute Target**, then select
  **Apply & Reload**. A successful HTP load reports **NPU · Hexagon (HTP0)**
  under **Applied configuration**. **Hexagon notices** in the sidebar and
  Inspector opens the sidecar attribution when installed. Close the model
  through Studio before shutdown. Forced native process exit can still
  produce fatal signals.

For Tensor and MediaTek, Studio verifies the dispatcher, system firmware
libraries, and LiteRT-LM placement ABI. The Inspector shows **TPU participated**
or **NPU participated** after the runtime confirms work on that turn. CPU
partition coverage remains unknown. For CPU, GPU, or Auto, load a compatible
generic model. The sidebar shows the installed kit's license and attribution.

The [Android build and verification procedure](doc/android-tensor-g6.md)
covers the standalone APK, the Hexagon sidecar, and the opt-in arm64 app
bundle with device-targeted LiteRT-LM features. The [support matrix](../../website/docs/platforms/support-matrix.md#android-npu-tested-devices)
tracks the tested models and firmware. Studio's Intel OpenVINO NPU support
awaits hardware qualification and Windows sidecar publication in
[#2554](https://github.com/leehack/llamadart/issues/2554).

## Qualification scope

The [production acceptance matrix](doc/production-readiness.md) defines the
workflow, platform, lifecycle and evidence gates for a production candidate.
Completed results belong to the exact revision recorded in the PR.

The [macOS Notes and Coding procedure](doc/notes-coding-qualification.md) defines
real-model workflow, grounding, and process-recovery gates with explicit defaults
and evidence requirements. Consult the PR for completed runs and exact revisions.

Acceptance evidence covers macOS model-backed workflows, Chrome UI tests and
release-browser startup/persistence, and Android emulator/iOS simulator smoke
checks. A physical Pixel 8a (Android 15) passed Qwen3.5 0.8B CPU Chat inference
and Unicode Notes persistence through a fresh native file store.

Linux passed core/UI tests, a release build, and startup on a host without a
Vulkan driver, with Image reported unsupported. Windows passed core/UI tests,
a release build, and real Qwen3.5 0.8B CPU Chat and Coding tool execution.
Windows tests ran in a service session and do not qualify interactive desktop
input or media playback.

WebGPU inference, large-model browser storage, physical iOS inference,
microphone/camera workflows, long-session memory pressure, Linux image inference,
and the full model catalog remain unqualified. Keep these limits separate from
analyzer and unit-test results.
