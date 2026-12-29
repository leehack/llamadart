---
title: Chat app example
sidebar_label: Chat app
description: A Flutter chat app with a model library, queued downloads, runtime controls, multimodal input, speech, image generation and streaming chat.
---

Path: `example/chat_app` · Platforms: Android, iOS 16.4+, macOS 14.0+,
Windows, Linux, Web

A Flutter chat app that downloads models from a built-in library and streams
on-device chat, with runtime controls and diagnostics. Live demo:
https://leehack-llamadart.static.hf.space

## Run

Run this example from a repository checkout. The chat app and its private
validation harness are excluded together from the core pub archive:

```bash
git clone https://github.com/leehack/llamadart.git
cd llamadart
```

```bash
cd example/chat_app
flutter pub get
flutter run
```

Building on Linux also needs the GStreamer headers that `audioplayers_linux`
links against, plus the [runtime libraries](../platforms/linux-prerequisites)
for the backend modules you select:

```bash
sudo apt-get install -y libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev
```

Variants:

```bash
# Native downloads authenticated with a Hugging Face token
flutter run --dart-define=HF_TOKEN=<your_token>

# Web, from the repository root: build with the bridge assets, then serve
# with cross-origin isolation headers
./scripts/build_chat_app_web.sh
dart tool/testing/serve_static_with_headers.dart \
  --directory example/chat_app/build/web --port 8080
```

For a separate experimental app, see [Studio](https://github.com/leehack/llamadart/tree/main/packages/llamadart_studio).

## What it demonstrates

- Streaming chat with per-model sampling presets, thinking output, and copy
  and regenerate actions
  ([Generation and streaming](../guides/generation-and-streaming)).
- Tool-calling toggles and editable tool declarations
  ([Tool calling](../guides/tool-calling)).
- A model library with queued, cancellable downloads through
  `ModelDownloadController`, cached across launches
  ([Downloads and cache](../guides/model-downloads)).
- Image and audio attachments, including clipboard paste, enabled only when
  the loaded projector or bundle reports the capability
  ([Multimodal](../guides/multimodal)).
- GGUF and `.litertlm` models through one engine API; the app enables both
  native runtime families, which an app that ships only GGUF does not need
  ([Backend selection](../guides/backend-selection)).
- Backend, GPU layer, context and batch controls, Auto memory planning, and
  runtime diagnostics
  ([Performance tuning](../guides/performance-tuning)).

## CUDA runtime on Windows x64

Go to **Model parameters** and look under **Preferred backend** for the CUDA
runtime card. It reports any host requirements your system does not meet.
**Download CUDA runtime** shows the download size and NVIDIA licence notice
before you confirm. The card shows download and extraction progress, with
options to cancel and retry.

After installation, choose **CUDA** and load or reload a GGUF model. Your
current model stays on its active backend until you reload it. A bundled CUDA
module takes precedence. When no CUDA runtime is usable, the chat explains why
it uses Auto for that load and keeps the saved CUDA preference. The card shows
the size of current and older downloads and lets you remove them from the shared
cache. If Windows is still using the files, close the apps using the runtime
and restart the chat app before removing it. See the shared cache and driver
requirements in [Download CUDA after install](../platforms/native-build-hooks#download-cuda-after-install-windows-x64).

## Speech and voice

With a Qwen3-ASR model loaded, the composer transcribes a selected file or a
microphone recording of up to 30 seconds. On Android, iOS, macOS and Windows,
native chat models can add live English dictation through a separately
installed LiteRT model: Moonshine Tiny
(54 MB) or Parakeet TDT 0.6B (615 MB). Native Gemma 4 E2B answers a spoken
question through **Ask with voice**, and the Qwen3-TTS preset switches the
composer to speech synthesis; when the runtime streams PCM, the app requests
it and shows the buffered audio duration while synthesizing. See [Speech to text](../guides/speech-to-text) and
[Text to speech](../guides/text-to-speech).

## Image generation

**Image generation** in the sidebar opens a Preview text-to-image
screen on the opt-in `stable_diffusion` runtime, which the app bundles. It
downloads SDXS-512 (683 MB) or SD-Turbo with TAESD (2.0 GB), then generates
at 256 or 512 px with phase progress, cancellation, a reusable seed and PNG
save. A model that does not fit in memory shows the engine's refusal, with an
offer to unload the chat model. Targets without the runtime show why generation
is unavailable.

Open the live demo directly in Chromium with WebGPU `shader-f16` and choose
**Image generation**. The hosted build includes the image bridge and serves it
with cross-origin isolation. The browser downloads each model into its own
storage on the first **Generate**, with a progress bar and **Cancel**, and
reuses it afterwards. To self-host, run
`./scripts/build_chat_app_web.sh --image` (about 47 MB of additional assets from
npm) and serve with cross-origin isolation. The screen explains when browser
requirements or image bridge assets are missing. See [Image generation](../guides/image-generation)
and the [model licenses](./basic-app#model-licenses).

## Test

```bash
cd example/chat_app
flutter test test test_vm
flutter test --platform chrome test/audio_recording_service_web_test.dart \
  test/chat_generation_service_test.dart \
  test/image_generation_screen_test.dart test/unit_test.dart \
  test/conversation_state_service_test.dart
```

On a Mac with a WebGPU adapter and the SDXS GGUF,
`dart run tool/testing/run_local_e2e.dart --scenario chat-app-web-image-generation --model-path <sdxs.gguf>`
builds the app with `--image` and generates through the screen.

`test_vm/` holds VM-only tests that cannot compile for the Web, so a Chrome
run covers `test/` only. The second command covers Web-only paths.

For Firebase device qualification, see the
[native qualification runbook](https://github.com/leehack/llamadart/blob/main/doc/chat_app_native_qualification.md).

Full options: the model catalog, download behavior, settings, platform and
validation status, Web and Android notes, and troubleshooting are in the
[example README](https://github.com/leehack/llamadart/tree/main/example/chat_app).
