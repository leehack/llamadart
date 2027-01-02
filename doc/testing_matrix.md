# Contributor Test Matrix

This repository uses a layered test matrix so contributors can validate the
essential runtime, model, feature, and platform paths without forcing every pull
request to run large local models or device-only checks.

The proposed [cross-platform validation plan](cross_platform_validation_plan.md)
details reusable test apps, model/backend cases, metrics, a free Firebase
physical-device rotation, and VM/Firebase upload, execution and cleanup. It is
planning work; implementation is deferred until
the current release additions are complete, and its proposed rows are not yet
implemented by the runners below.

Use the matrix for every non-trivial PR:

```bash
dart run tool/testing/test_matrix.dart --list
dart run tool/testing/test_matrix.dart --pr-template
dart run tool/testing/test_matrix.dart --tier platform
dart run tool/testing/run_local_e2e.dart --list
```

Copy the PR evidence table into the pull request, keep the rows that apply to
the change, and mark skipped rows as `N/A` with a concrete reason.

## Matrix Tiers

| Tier | Meaning | Expected use |
| --- | --- | --- |
| `essential` | Cheap baseline package health checks. | Run for most code PRs and expect CI to cover them. |
| `targeted` | Runtime/model/feature checks selected by touched code. | Run locally or cite the matching CI workflow when the PR touches that path. |
| `high-risk` | Exact-head independent QA and adversarial production-path evidence. | Required before mark-ready for parser/grammar/streaming, backend/runtime, capability, artifact-consumer, release-automation, or regression-policy changes. |
| `platform` | Supported platform or architecture validation rows. | Use when a PR affects runtime packaging, native pins, backend selection, app launch, or release confidence for a platform. |
| `release` | Device or representative smoke checks that are too heavy for every PR. | Run for release candidates, native bundle changes, or high-risk runtime changes. |

## Evidence Standard

Each PR should answer four questions:

| Question | Evidence to include |
| --- | --- |
| What changed? | User-facing scope and touched runtime or feature path. |
| Which rows apply? | Matrix row IDs from `tool/testing/test_matrix.dart`. |
| What ran? | Exact command, CI workflow/check name, device, model, and backend. |
| What happened? | PASS/FAIL/N/A plus failure logs, artifact links, or a reason for N/A. |

Prefer exact model names and backend selections over broad phrases. For example:
`Gemma 4 E2B GGUF, WebGPU/llama.cpp, mem64, gpuLayers=0, contextSize=2048`.

## Essential Baseline

The baseline rows are:

```bash
dart run tool/testing/test_matrix.dart --tier essential
```

For a typical code PR, include:

- `static-format-analyze`
- `root-vm`
- `root-chrome` when shared, web, template, or public API code changed
- `coverage-lib` when `lib/` behavior changed or coverage is in doubt: PR CI
  runs no coverage, and `main` enforces the 70% threshold after merge
  (`doc/ci_selection.md`)

On macOS, run `root-vm` and other local VM rows with an isolated temp directory
(`TMPDIR="$(mktemp -d)"`). LiteRT-LM engines without `liteRtLmCacheDir` prune
the shared program caches in `$TMPDIR/llamadart_litert_lm`; local-only
LiteRT-LM E2E rows prune that real cache like any 0.13 app. CI runs the VM
lanes against a scratch temp directory and fails when a test deletes the
oversized canary cache seeded there (`tool/ci/litert_lm_temp_canary.sh`).

Docs-only PRs can mark runtime rows `N/A`, but should run `docs-site` when docs
or website files changed.

## High-Risk Pre-Merge Review

Discover the high-risk rows with:

```bash
# Replace upstream/main with the remote/ref for the current PR base.
PR_BASE_REF=upstream/main
git diff --name-only --no-renames "$PR_BASE_REF"...HEAD | \
  dart run tool/testing/classify_high_risk_changes.dart
dart run tool/testing/test_matrix.dart --tier high-risk
```

Before mark-ready, assign an independent blocking-only adversarial review pass:
an operator, or a fresh agent session that took no part in the
implementation, never the PR author or the retired `qa` identity. It must
review the exact head against the current base, inspect the actual production
call sites, and verify positive and negative tests that fail if the relevant
branch is deleted, bypassed, or miswired.
Validate the evidence payload with `tool/testing/high_risk_readiness.dart`,
supplying repository, PR, author, exact head, and exact base values from an
independent source as documented in `doc/high_risk_pre_merge_readiness.md`.
The evaluator derives the rename-aware changed-file inventory from Git and
rejects deleted, renamed-old, non-test, and phantom evidence paths. Existing
tests are accepted with independently reviewed production reachability and causal
before-fix or mutation evidence; changed filenames alone are insufficient.
Fill the PR template's high-risk block with the task identities, exact head/base,
affected-family evidence or precise N/A, zero known PR-caused P1 regressions,
and the live unresolved-thread count. A known PR-caused P1 or any unresolved
thread blocks readiness.

For structured output, use evidence v2 and review three behavioral impacts:

- Input rendering/history: byte, role, content, typed tool-result and history
  preservation plus affected-family upstream comparison.
- Output parsing/streaming: scalar/container schema reconstruction, partial
  suppression, malformed-final rollback, tool choice/thinking, and upstream parity.
- Grammar/schema enforcement: compiled acceptance/rejection, reconstruction,
  tool choice/thinking, and upstream parity.

The independent exact-head/base audit records source-grounded exclusions for
unaffected impacts. Shared handlers and unknown/mixed changes require all axes.
See `doc/high_risk_pre_merge_readiness.md` for the evidence contract. Do not edit
unrelated grammar tests just to satisfy a rendering-only change.

Use the closest affected-family real model or artifact. When it is unavailable,
name every unavailable family and substitute primary upstream emissions plus
durable fixtures. An unrelated representative model can validate the shared
pipeline only; it cannot be reported as affected-family evidence.

The readiness evaluator validates the repository-local portion of these rules;
it never emits operational readiness. External auditor authentication, GitHub
App status publication, protected-environment provenance, and conditional
ruleset enforcement remain unavailable and fail closed. The default-branch
workflow is a non-required advisory that warns on high-risk paths instead of
failing. See
`doc/high_risk_pre_merge_readiness.md`.

The structured-output requirements encode the regression classes found after
the broad parser rollout: envelope/name escaping and quoting (#394/#399),
schema exactness and wrong-type rejection (#395/#396/#407), partial-protocol
leakage and malformed-final content loss (#397/#398), thinking/tool-choice
prefix handling (#402/#406), and empty/schema-directed value reconstruction
(#408/#410). The compiled production-path coverage added separately to `main`
is the durable execution proof; this policy slice does not duplicate it.

## Targeted Runtime and Model Rows

Pick targeted rows based on the touched surface:

| Change area | Matrix rows to consider |
| --- | --- |
| Genkit adapter, its gateway docs, or independent publication | `genkit-contracts`, `genkit-native-cpu`, `genkit-release`; see [package maintenance](../website/docs/maintainers/genkit-package.md) |
| Shared model store package or its guide | `model-store-contracts` |
| Model store Android transfer jobs | `android-model-store-transfers` |
| Native sync tooling under `tool/native/`, `lib/src/hook/native_release_pins.dart`, `sync_native_bindings.yml`, an Apple companion `Package.swift`, or a runtime pin constant | `native-sync-python-suites`, `native-release-digests` |
| Native-assets hook, runtime pin, bundle layout | `native-hook-bundles`, `litert-lm-engine-smoke`, and relevant `platform` rows such as `android-arm64-device-smoke` |
| Android llama.cpp Hexagon sidecar or HTP routing | [`android-llama-cpp-hexagon`](#android-llamacpp-hexagon) |
| Studio Chat TTFT, default skill cost, and Gemma 4 prefix reuse | [`android-studio-gemma4-ttft`](#android-studio-gemma-4-ttft) |
| Ordinary default llama.cpp consumer and distributed AOT | `native-default-consumer-aot` (explicit local/manual macOS arm64 and Windows x64 with independent acceptance for each exact native pin) |
| Windows llama.cpp registry or native-module override loading | `root-vm`, including `test/integration/windows_ggml_registry_test.dart`; model-free regression for the registry fallback |
| llama.cpp / GGUF generation, prompt reuse, context reuse | `native-prompt-reuse-parity`, `native-inference-benchmark`, `gguf-chat-features-smoke`, `native-prompt-cancel` |
| Generation cancel or engine stream forwarding | `native-prompt-cancel`, plus `web-speech-task-cancel` for browser speech task isolation |
| Parallel generation (`maxParallelGenerations`), the sequence scheduler or backend admission | `native-parallel-generation`, `native-exit-teardown` |
| llama.cpp native pin, object creation and free paths, exit or isolate shutdown | `native-exit-teardown` |
| Strict and lazy grammar routing, grammar interactions with DRY, thinking budgets or token logprobs, or native grammar sampler pin changes | `gemma4-grammar-sampling` |
| Speculative decoding, MTP, or n-gram drafting | `llama-cpp-speculative-benchmark`; `gemma4-mtp-smoke` for Gemma 4 with an external drafter |
| Embedding API, `embedBatch`, or embedding throughput | `native-embedding-benchmark`, `native-embedding-sweep` |
| Text embedding profiles, task/document titles or output dimensions | `text-embedding-retrieval` |
| Chat template, parser, tools, thinking extraction | `template-parity`, `llama-cpp-chat-template-smoke`, `gguf-chat-features-smoke`, `litert-lm-chat-features-smoke`, `web-tool-choice-grammar` (Web LFM2), `web-tool-result-image` (Web Qwen3-VL), `web-bos-eos-prompt-tokens` (Web BOS/EOS prompts) |
| Tool-result media (`LlamaToolResultContent.content`, `LlamaToolOutput`) | `root-vm`, `tool-result-image-smoke`, `tool-result-audio-smoke`, validation `qwen3vl-gguf-cpu` / `-metal` (`M01`) |
| LiteRT-LM embedding engine | `litert-lm-multimodal-embedding`; includes the documented local-only upstream Web CPU and WebGPU parity diagnostic |
| LiteRT-LM native backend | `litert-lm-lifecycle`, `litert-lm-engine-smoke`, `litert-lm-chat-features-smoke`, `litert-lm-json-schema`, `litert-lm-asr-smoke`, `litert-lm-asr-preservation`, `litert-lm-media-preservation`, `litert-lm-utility-preservation` |
| Web bridge bootstrap or interop | `web-mock-chat-smoke`, `web-real-model-smoke`, `web-real-model-smoke-safari`, `web-safari-cache-warm-reload`, `web-real-model-smoke-firefox`, `web-tool-penalty-smoke`, `web-lazy-grammar`, `web-webgpu-generation`, `web-bos-eos-prompt-tokens`, `web-tool-choice-grammar`, `web-tool-result-image` |
| GGUF state bytes | `web-state-bytes-reload` with Stories15M, IndexedDB and OPFS on direct and worker Chromium |
| Web model-load cancellation or WasmFS fetch-backed loading | `web-model-load-cancel` |
| WebGPU multimodal | `web-speech-task-cancel`, plus `web-speech-to-text-smoke` for typed Qwen3-ASR and `web-text-to-speech-smoke` for typed Qwen3-TTS |
| Web microphone recorder (`record` bump, permission or interruption handling) | `web-microphone-lifecycle`, `chat-app-web-microphone-device-smoke` for real hardware |
| Large WebGPU GGUF / wasm64 selection | `gemma4-webgpu-mem64` |
| LiteRT-LM web / Gemma 4 web bundle | `gemma4-litert-web` |
| Chat app model cache/download/projector | `chat-app-device-cache` |
| LiteRT-LM native JSON Schema on a device | `chat-app-litert-json-schema` |
| LiteRT-LM engine reload memory on a device | `chat-app-litert-reload-memory` |
| LiteRT-LM bundle in a read-only directory on a device | `chat-app-litert-read-only-bundle` |
| Android Vulkan prompt cap, Vulkan device facts or the Vulkan 1.2 load refusal on a device | `chat-app-micro-batch-sweep` |
| Isolate shutdown releases, exit teardown, a Flutter pin bump, or app-exit guidance | `chat-app-macos-quit` |
| Speech-to-text API or adapter | `speech-to-text-smoke`, `speech-to-text-stream-smoke`, `web-speech-to-text-smoke`, plus `litert-lm-asr-smoke` and `litert-lm-asr-preservation` for the dedicated LiteRT-LM streaming engine |
| Opt-in Qwen3-ASR windowed live PCM | `speech-to-text-windowed-smoke`, including quiet-noise tails, reduced-gain speech, a 300 s sustained stream, and absolute WER against the vendored [LibriSpeech dev-clean `1272-128104-0000` clip and official transcript](../test/fixtures/librispeech_dev_clean/README.md) |
| Physical macOS microphone through the Dart speech SDK | [`macos-mic-asr`](#macos-physical-microphone-asr) |
| Text-to-speech API or adapter | `text-to-speech-smoke`, `text-to-speech-models-smoke` for LFM3-Audio, Soprano, Chatterbox, Pocket TTS, Gradium Phonon, Kokoro and VoxCPM2, plus `web-text-to-speech-smoke` for browser synthesis/playback/export |
| Decision engine, decision head, or safetensors reader | `decision-model-smoke`, plus `decision-model-web-smoke` for the Web decision head or bridge pin |
| Sampling preview API or native preview ABI | `image-sampling-previews` |
| IP-Adapter role admission, sampler defaults, or native program arguments | `image-ip-adapter`, `image-ip-adapter-plus` |
| Reference-image model admission, request validation, order or lifecycle | `image-flux2-klein-reference-editing`, `image-reference-editing` |
| ControlNet load admission, request validation, type transport or lifecycle | `image-controlnet`, `image-controlnet-sdxl-union` |
| Image upscaling API, family admission or native upscaler lifecycle | `image-upscaling`, `image-exit-teardown` |
| Custom sigma validation, admission or native transport | `image-custom-sigmas`, `image-qwen-turbo` |
| Qwen Image 2.1 split-model admission or size alignment | `image-qwen-turbo` |
| Image generation API or `stable_diffusion` runtime | `image-generation-smoke`, `native-hook-bundles` |
| Web image generation driver, the image bridge pin or `web_setup --image` | `web-image-generation` (WebGPU, SDXS GGUF, optional SD-Turbo GGUF and TAESD) |
| Chat-app or Studio Web image screen, or `build_chat_app_web.sh --image` | `chat-app-web-image-generation` (needs a WebGPU adapter and the SDXS GGUF; never part of the required `Web Chat Contract` job) |
| Complete image checkpoint formats or explicit role transport | `image-container-formats` (local hashed inputs and independent CPU references) |
| `stable_diffusion` runtime pin, image worker native calls, progress polling, exit or isolate shutdown | `image-exit-teardown`, `image-generation-smoke` |
| Chat-app image screen or image model downloads | `chat-app-image-generation-smoke` |
| Physical-device image evidence on Firebase, or image evidence grading | `firebase-image-generation-e2e`, `validation-harness` |
| llama.cpp and `stable_diffusion` loaded in one process on a device | `chat-app-text-image-coexistence` |
| Automatic image `flashAttention` or `vaeDirectConvolution` defaults, or re-measuring them on a device | `chat-app-image-settings-comparison` |
| Chat-app microphone transcription flow | `chat-app-microphone-transcription-smoke` |
| Chat-app live LiteRT-LM dictation | `litert-lm-asr-smoke`, `chat-app-live-speech-smoke` |
| Desktop video clips or the native video runtime | [Portable `video-gemma4-cpu` pack](cross_platform_validation.md#catalog-31-desktop-video-input) for file/byte parity, later-frame answers and sampling. Run `desktop-video-smoke` on the published pin and `native-exit-teardown` for runtime changes. Both video checks require `ffmpeg` and `ffprobe` on PATH. |
| Chat-app Ask with voice | `gguf-audio-chat-smoke`, `litert-lm-chat-features-smoke`, `chat-app-voice-question-smoke` |
| Example app, CLI, or server package | `examples-tests` |

For the Qwen spoken-instruction control, set
`LLAMADART_STT_WINDOWED_PORTUGUESE_AUDIO_PATH` to a mono 16 kHz PCM16 WAV of
“Transcreva este áudio com precisão.” The test reduces its RMS to 0.00125.
The macOS control uses `say -v Luciana` and FFmpeg to produce that WAV.
The scenario also checks deterministic 0.008 DC offset and 100 ms and 300 ms
thump cases, and replays a 110 ms thump with low-gain “gospel” against the
isolated word. It checks all partials, finals and typed empty completion.
Set `LLAMADART_STT_WINDOWED_ECHO_FIXTURES` to the directory of hashed mono
16 kHz PCM16 WAVs for the above-gate brown-noise tail (`i2088-brown.wav`) and
the four dictated controls. Each dictated control runs at RMS 0.00125 and
0.04. The test pins the hashes and expected outputs for
`i2088-en.wav`, `i2088-pt-short.wav`, `i2088-pt-alt.wav`, and
`i2088-pt-long.wav`, covering the English instruction, the short Portuguese
form, the less common Portuguese translation, and a longer sentence.
Put the audit's mono 16 kHz float32 little-endian fixtures in the same
directory to check exact partial and final text in the
`speech-to-text-windowed-smoke` scenario.

| File | SHA-256 | Control |
| --- | --- | --- |
| `i2088b-samantha-afterlibri.f32le` | `9bf017575f81c8b412f08b9b25f84214de7f7f58e109363538293f5ce87032e8` | Samantha dictating after LibriSpeech |
| `i2088b-eddy-0.04.f32le` | `a188fe010cacefb9198d40e6fcfb4526a71dfebdcf09a2fb12b6ca883b22f356` | Eddy dictating in Portuguese at RMS 0.04 |
| `i2088b-joana-0.00125.f32le` | `64ba1331ab712c2f10b743e1dd955f26dbd8b83135f8b6b5687b74b5a24f4be2` | Quiet dictation with a one-word reference mismatch |
| `i2088b-jfk-floportu.f32le` | `1820cfb3a22fa52b3f3d520bd895ae53b4a49bf4295e4bdd5aadc2455716ee93` | FloPortu dictating after JFK with an unrelated audio-only reference |

For the known whispered-dictation limitation, set
`LLAMADART_STT_WINDOWED_WHISPER_PCM_PATH` to the PR #2093 audit fixture
`a2093c-repro-au-en-full-Whisper-0.04.f32le` (mono 16 kHz float32 little-endian,
SHA-256 `89e7a073a8d37057f12bcda69a26538ddd2de1fc9c5bf17e0b183cd9ccb9ad5c`).
The local-only replay expects no final and a typed empty-transcript error.

The scenario also checks a faint tone and loud tone and filtered-noise bursts
against three empty partials, zero finals, and a typed empty completion.
Set `LLAMADART_STT_LIVE_PACED=1` for the 300 s run at the input audio rate.
Set `LLAMADART_STT_WINDOWED_SUSTAINED_QUIET_TAILS=1` to repeat the LibriSpeech
clip with seeded quiet-noise tails in the 300 s run.
For the 23 audit speech controls, set
`LLAMADART_STT_WINDOWED_QUIET_SPEECH_MANIFEST` to the replay JSON. Each entry has
a relative `file` with mono 16 kHz float32 little-endian samples, its `sha256`,
and the expected final `text` and distinct `partials` in order.

`litert-lm-asr-preservation` is a local-only CPU campaign using the public
`SpeechToTextEngine` and normal published native assets, with Whisper Tiny
(`92f194600d98e1d94b1ff6f636d109c0f4ac66f3f6a1803f7a665e93daf78012`), its
tokenizer (`27fc476bfe7f17299480be2273fc0608e4d5a99aba2ab5dec5374b4482d1a566`)
and the JFK mono 16 kHz PCM16 WAV
(`59dfb9a4acb36fe2a2affc14bacbee2920ff435cb13cc314a08c13f66ba7860e`).
Pass those files with `--model-path`, `--tokenizer-path` and `--audio-path`;
the scenario fixes the preset and expected transcript. It checks streaming
partials and final text, three seconds of empty silence through stream and task,
active stream/task cancellation, same-engine reuse and fresh recognizer reload.
Each case is bounded to 30 seconds and the suite to three minutes. JSON evidence
includes fixture hashes, completion states, text and event counts. This row does
not qualify GPU placement, microphone UI, latency or other model families.

Apple companion hook changes also require
`dart test -p vm --run-skipped test/integration/apple_companion_flutter_cache_test.dart` on
macOS with the pinned Flutter SDK. This explicit `local-only` test runs in a
temporary clone and exercises fresh/warm Flutter tests, rejects a newly added
local `Artifacts` override, then verifies recovery after removal without
clearing caches. The macOS `Companion Packages` CI job runs it explicitly, on the
same selection as `Test Native`.

The required `Web Chat Contract` check runs the chat app tests on VM and
Chrome, validates the final Flutter Web artifact, exercises deterministic UI
behavior, and loads a tiny real GGUF through the packaged worker and WASM core.
Large Gemma 4 GGUF and LiteRT-LM downloads remain targeted rows so transient
model-host availability does not make every pull request flaky.
`Example Package Tests` runs model-free VM tests for example packages outside
`example/chat_app`, plus Chrome tests for the DartPad GGUF example. Non-Markdown
changes in `example/dartpad_gguf/` select this job alongside root static checks
and Markdown Tests. See [CI impact selection](ci_selection.md) for the full
selection rules.

## Coverage Map

Public capability obligations live in
[`capability_coverage.json`](../packages/llamadart_validation/assets/capability_coverage.json).
Run `dart test -p vm test/unit/tooling/validation_coverage_test.dart` for the
source-derived engine API/capability/runtime-row inventory and its current
exemptions. A mapping is not evidence of execution or qualification; use the
affected runtime/model/platform rows for that evidence.

The matrix is designed to cover these essential axes:

| Axis | Covered by |
| --- | --- |
| llama.cpp native GGUF | `root-vm`, `native-prompt-reuse-parity`, `native-inference-benchmark`, `gguf-chat-features-smoke`, `gguf-audio-chat-smoke`, `decision-model-smoke` |
| llama.cpp WebGPU GGUF | `web-mock-chat-smoke`, `web-real-model-smoke`, `web-real-model-smoke-safari`, `web-real-model-smoke-firefox`, `web-tool-penalty-smoke`, `web-lazy-grammar`, `web-webgpu-generation`, `web-bos-eos-prompt-tokens`, `web-tool-choice-grammar`, `web-speech-to-text-smoke`, `web-microphone-lifecycle`, `web-text-to-speech-smoke`, `web-speech-task-cancel`, `gemma4-webgpu-mem64`, `decision-model-web-smoke` |
| LiteRT-LM native `.litertlm` | `litert-lm-engine-smoke`, `litert-lm-chat-features-smoke`, `native-hook-bundles` |
| LiteRT-LM web `.litertlm` | `gemma4-litert-web` |
| Model families | Qwen 2.5 prompt reuse, Qwen 3/3.5 chat/multimodal, Gemma 4 tool/thinking/mem64/LiteRT-LM/audio, Laya ModernBERT decision encoder and head |
| Feature paths | load/generate, prompt reuse, chat templates, streaming, tool calls, thinking, multimodal image/audio, model cache, native hook packaging |
| Platforms | See `dart run tool/testing/test_matrix.dart --tier platform`; each supported family/architecture is marked as CI, local, manual/device, or hook-only. |

## Web Speech Task Cancellation

`web-speech-task-cancel` runs real Qwen3-ASR and Qwen3-TTS cancellation
isolation and subsequent engine reuse through both direct and worker bridge
paths. It fetches the pinned bridge into
`build/web_speech_task_cancel/bridge/`. Stage compatible model/projector pairs
and a WAV with a known exact transcript under `build/web_speech_task_cancel/`,
then create `config.json` there (all paths are relative to that config):

```json
{
  "assets": "bridge/",
  "asrModel": "asr.gguf",
  "asrProjector": "asr-projector.gguf",
  "audio": "speech.wav",
  "expectedText": "The exact transcript of speech.wav",
  "ttsModel": "tts.gguf",
  "ttsProjector": "tts-projector.gguf",
  "manifestSha256": "<SHA-256 of bridge/manifest.json>",
  "ttsBatchSize": 512,
  "ttsMicroBatchSize": 256,
  "sha256": {
    "asrModel": "<SHA-256>",
    "asrProjector": "<SHA-256>",
    "audio": "<SHA-256>",
    "ttsModel": "<SHA-256>",
    "ttsProjector": "<SHA-256>"
  }
}
```

Verify the staged files outside the browser and put their digests in `sha256`:

```bash
cd build/web_speech_task_cancel
shasum -a 256 asr.gguf asr-projector.gguf speech.wav tts.gguf tts-projector.gguf
```

Use the file names in your config. The suite checks the bridge manifest and WAV
digests; the model/projector digests are externally verified provenance, printed
from the config, rather than browser-verified multi-gigabyte copies. No models
are downloaded by this scenario. Run `--list`, then
`--scenario web-speech-task-cancel --dry-run` before the real run:

```bash
dart run tool/testing/run_local_e2e.dart --scenario web-speech-task-cancel
```

The default `gpuLayers` is zero: this qualifies browser CPU execution, including
worker isolation, rather than GPU inference. Add a positive `gpuLayers` value
only on a WebGPU-capable machine; GPU qualification requires the test's WebGPU
backend assertion to pass. A worker fallback cannot qualify the worker path.

The Qwen3-TTS profile uses context 4096, batch 512 and micro-batch 256, matching
the batch settings in the pinned bridge owner's speech smoke. The optional
`ttsBatchSize` and `ttsMicroBatchSize` config values change only this test recipe, not public
`ModelParams` defaults. TTS controls synthesize one and eight frames without
cancellation, then check a first-progress cancellation with one-frame reuse
and a cancellation after the first generated frame with eight-frame reuse.
A separate startup control holds delivery of a real TTS capability result until
another raw generation owns the bridge, cancels the pending typed task, and
compares that generation with its exact baseline before reusing TTS.
These bounded controls do not qualify every output length or load setting.

The `chrome-webgpu` test pages enable SharedArrayBuffer with browser flags but
remain non-isolated (`crossOriginIsolated == false`), so assets without the `v0.1.85+` isolation check
capped native threads at one. In the [#1371 controls recorded in PR #1418](https://github.com/leehack/llamadart/pull/1418),
with that run's staged Qwen3-TTS fixture and bridge manifest, the 4096/4096 batch
profile aborted even on fresh one- and eight-frame synthesis, before
cancellation. The 512/256 fresh controls succeeded. This historical diagnostic
does not establish the behavior of other artifacts, an ordinary isolated
production page or the native cause of the abort. To repeat it, use the recorded
artifacts, set both optional batch values to 4096 and run the maintained
`TTS 1-frame baseline without cancellation` test.

## Web Model Load Cancellation

`web-model-load-cancel` cancels opt-in WasmFS (fetch-backed) GGUF loads
through the bridge-owned worker on wasm32 and memory64 (CPU Wasm, no GPU). It
fetches the pinned assets into `build/web_model_load_cancel/bridge/` and the
`v0.1.98` assets into `build/web_model_load_cancel/bridge_legacy/`, and needs a
small GGUF such as Stories15M. A hybrid-isolate server holds one model
response (`HEAD`, a range body or the second range) per case; cancelling must
close the held connection before the server releases it, send no later model
request, throw `LlamaStateException`, log no unsupported warning and leave the
engine able to load again from the network. With a complete `v0.1.98` asset
set or the pinned bridge and worker paired with a `v0.1.98` core, the connection
stays open until released and exactly one warning is logged at cancel time.
The mixed-version warning names the core. Dry-run first:

```bash
dart run tool/testing/run_local_e2e.dart --scenario web-model-load-cancel \
  --model-path <stories15M.gguf> --dry-run
```

## Qwen3 LiteRT-LM native Unicode fixtures

List and dry-run before executing the scenario:

```bash
dart run tool/testing/run_local_e2e.dart --list
dart run tool/testing/run_local_e2e.dart --scenario qwen3-litert-cpu-unicode \
  --model-path <Qwen3-0.6B.litertlm> --backend cpu --dry-run
dart run tool/testing/run_local_e2e.dart --scenario qwen3-litert-gpu-unicode \
  --model-path <Qwen3-0.6B.litertlm> --backend gpu --dry-run
```

Remove `--dry-run` to execute with an isolated `TMPDIR`. Both scenarios verify
the model SHA-256, check public `detokenize([9707, 0, 26525, 232])` against
`Hello! 😊`, and round-trip Unicode and literal `ĠðŁĺĬ`. The CPU scenario also
runs the chat/thinking/tool/cutoff campaign. The GPU scenario sends the
`C02.generate` fixture as the first request on a fresh engine and expects
exactly `Montréal 👋`. The full focused runner separately checks the same
fixture after other requests. Use `chat-litert-cpu-unicode` or
`chat-litert-gpu-unicode` with `validation.dart local --profile <id> --model
<Qwen3-0.6B.litertlm>` or the native bundle builder to select it. Retain the
native adapter and delegate logs to verify actual GPU placement.

The updated artifact has revision `e6687177e00897731e7716267eebd4eba0dde7c2`
and SHA-256 `c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108`.
If you already downloaded the legacy file, verify the replacement before
switching paths because both files are named `Qwen3-0.6B.litertlm`. Repeat the
GPU command with the legacy `8414150f` file as a negative control. Its digest
must be admitted and its decoded text must fail the exact assertion. Unknown
artifacts are rejected before applying Qwen token IDs.

Generic `litert-lm-chat-features-smoke` remains available for other models.
The hosted smoke workflow runs the CPU scenario on Linux and Windows. See the
[Unicode runbook](cross_platform_validation.md#qwen3-litert-lm-unicode-554) for
the Metal results, physical-device runs and browser applicability.

## Platform Rows

The platform tier is intentionally explicit about what is runtime-tested versus
only hook/package-tested:

```bash
dart run tool/testing/test_matrix.dart --tier platform
```

| Platform target | Matrix row | Current evidence level |
| --- | --- | --- |
| Linux x64 | `linux-x64-ci-runtime` | CI runtime plus real-model smoke. |
| Linux arm64 | `linux-arm64-runtime-smoke` | Local/self-hosted runtime row; hook coverage in `native-hook-bundles`. |
| Windows x64 | `windows-x64-ci-runtime` | CI runtime plus LiteRT-LM smoke. |
| Windows arm64 | `windows-arm64-hook-coverage` | Hook coverage; runtime proof needs Windows arm64 hardware. |
| macOS arm64 | `macos-arm64-runtime-smoke` | Local/device runtime row. |
| macOS x64 | `macos-x64-runtime-smoke` | Local/device runtime row; LiteRT-LM is arm64-only and must fail with `LlamaUnsupportedException`. |
| iOS arm64 device | `ios-arm64-device-smoke` | Manual/device runtime row. |
| iOS arm64/x86_64 simulator | `ios-simulator-smoke` | Manual/simulator runtime row; LiteRT-LM is arm64-only. |
| Android arm64 | `android-arm64-device-smoke` | Device CPU inference smoke and [full/compact release qualification](../packages/llamadart_validation/native/android_qualification/README.md#android-fullcompact-consumer-release-smoke). |
| Android x64 | `android-x64-emulator-smoke` | Manual/emulator runtime row. |
| Web browser | `web-chrome-runtime-smoke` | Chrome CI plus the required real-GGUF `Web Chat Contract`; large WebGPU/LiteRT-LM smokes remain targeted. |

Rows that say `hook-only` must not be used as full runtime proof. They only show
that package/bundle selection is covered; PR evidence still needs a hardware or
emulator run when the runtime behavior itself is at risk.

## Release Rows

Release candidates should include the release tier:

```bash
dart run tool/testing/test_matrix.dart --tier release
```

For releases that change or newly document Flutter Apple SwiftPM companion
package versions, include `release-companion-pub-gate` in the release evidence.
That row requires checking each referenced companion version on pub.dev before
the release-prep PR is merged. If a companion version is missing, keep the PR
scoped to release prep; after merge, `release_on_prep_merge.yml` pushes the
core release tag, waits for the core on pub.dev, then publishes missing
companion versions, waits for `publish_companion_pubdev.yml`, and verifies the
pub.dev listing. Companions publish after the core because each constrains the
core version it pairs with.

## macOS physical microphone ASR

Run from an interactive terminal on the maintainer's Mac with the pinned Flutter
SDK and FFmpeg with [AVFoundation input support](https://ffmpeg.org/ffmpeg-devices.html#avfoundation).
Run once per model/projector pair, using `voxtral` for Voxtral Mini 4B Realtime,
`lfm3` for LFM3-Audio 2B, and `qwen` for Qwen3-ASR windowed. The harness
uses the public Dart speech engine on CPU.

```sh
dart run tool/testing/run_local_e2e.dart --list
dart run tool/testing/run_local_e2e.dart --scenario macos-mic-asr \
  --model-preset "$profile" --model-path "$model" --mmproj-path "$projector" \
  --dry-run
dart run tool/testing/run_local_e2e.dart --scenario macos-mic-asr \
  --model-preset "$profile" --model-path "$model" --mmproj-path "$projector"
```

1. Select the physical microphone by its displayed AVFoundation index. Exclude
   virtual, loopback, and remote audio devices. The FFmpeg executable on
   `PATH` opens the input. Allow microphone access when macOS prompts for the
   terminal app that launched FFmpeg, or for FFmpeg if that is what macOS
   identifies. Check **System Settings → Privacy & Security → Microphone** if
   capture is denied. Dart only reads the PCM pipe.
2. When the harness prints **Speak now**, read the phrase with short pauses
   between sentences. Take about 15–18 seconds. Capture ends automatically
   after 20 seconds. On the next **Speak now**, begin the phrase again and
   keep reading through the automatic 8-second cancellation. On the third
   prompt, repeat the complete phrase from the beginning.
3. Review the receipt under `build/macos-mic-asr/`. Check each completed
   recording for a partial during capture, a final after stop, phrase order
   and terminal words. Check the cancelled recording for zero final events.
   Review WER, timing, sample counts and FFmpeg diagnostics. Record each
   named device/model result separately on [#327](https://github.com/leehack/llamadart/issues/327).
   When practicable, run an additional permission-denied or disconnect
   attempt and record the observed failure separately.

> The red bicycle is beside the station. After the rain stops, we will take
> the long road past the river. At the end of the trail, look for the yellow
> lantern by the wooden gate.

Allow about 1–2 minutes per model after files are available. The three
recording stages total 48 seconds. A first launch or a slow inference pass can
take longer.

Receipts include the model and projector hashes, capture input format reported
by FFmpeg, converted sample rate and counts, transcript, WER and lifecycle
errors. First-partial latency starts at the first PCM read. Final latency
starts at the finish request. A process success code and PCM sample count
cannot establish that AVFoundation delivered every hardware frame. Confirm
the backend/artifact provenance when publishing a hardware result. The
receipt's runtime setup report records package pin policy and override presence.
The harness saves JSON only. Windows and Linux physical microphone rows stay
open on #327.

For an automated replay, use a known audio file at least 20 seconds long, with
the reference for the first 20 seconds. Append `--audio-path "$wav" --expect
"$reference"` to the command. FFmpeg paces the fixture through the same PCM
pipe and the harness labels its receipt `simulated_file`.

## Local Model Scenarios

Real model checks are intentionally local-only and can use the unified runner.

The local-only `rpc-offload-smoke` row builds the RPC module and two CPU workers
from the pinned llama.cpp source with CMake and Ninja. On macOS or a Linux
container, set
`LLAMADART_LLAMA_CPP_SRC` to the clean source checkout at
`f1abd29bce8675f9c57a8d970e8a520b37f87b2a`. Optionally set
`LLAMADART_RPC_BUILD_DIR` for the build output.

```bash
dart run tool/testing/run_local_e2e.dart --scenario rpc-offload-smoke \
  --model-path /path/to/stories15M.gguf --dry-run
dart run tool/testing/run_local_e2e.dart --scenario rpc-offload-smoke \
  --model-path /path/to/stories15M.gguf
```

The workers bind to loopback. The test checks missing-worker refusal, listing
and memory opt-in, single-worker and two-worker layer split, CPU greedy output
parity, worker tensor transfers, graph execution and buffer release.

`speech-to-text-smoke` defaults to the 5.855-second CC BY 4.0
[LibriSpeech fixture](../test/fixtures/librispeech_dev_clean/README.md) at
`test/fixtures/librispeech_dev_clean/1272-128104-0000.wav`. It verifies SHA-256
`799f78ed4beb4de7ceae3a809262d4ce242394342ccd1d58cef7d49dbc2def46`.
The expected transcript is “Mr. Quilter is the apostle of the middle classes,
and we are glad to welcome his gospel.” Qwen3-ASR emits “Mr.” where the corpus
transcript spells out “MISTER.”

Pass `--audio-path <fixture.wav|.mp3|.flac> --expect "<transcript>"` together
to use a custom clip. The smoke matches the expected words in order, ignoring
case, punctuation and whitespace differences. Repeated transcriptions within
a run must match exactly, including after cancellation and malformed byte
rejection. The rendered text has a separate token bound to catch audio bytes
inlined in the prompt. The overflow cases measure the single-copy prompt and
repeat the clip enough to exceed a 256-token context. Routes with chunk-level
evaluation must identify the failed audio chunk.

```bash
dart run tool/testing/run_local_e2e.dart --scenario gguf-chat-features-smoke \
  --model-path models/Qwen3.5-0.8B-Q4_K_M.gguf \
  --backend auto

dart run tool/testing/run_local_e2e.dart --scenario gguf-chat-features-smoke \
  --model-path models/Qwen3.5-0.8B-Q4_K_M.gguf \
  --backend cpu \
  --mmproj-path models/Qwen3.5-0.8B-mmproj-F16.gguf \
  --image-path example/chat_app/web/icons/Icon-192.png

dart run tool/testing/run_local_e2e.dart --scenario tool-result-image-smoke \
  --model-path /path/to/Qwen3VL-2B-Instruct-Q4_K_M.gguf \
  --mmproj-path /path/to/mmproj-Qwen3VL-2B-Instruct-F16.gguf \
  --backend cpu

dart run tool/testing/run_local_e2e.dart --scenario tool-result-audio-smoke \
  --model-path /path/to/gemma-4-E2B-it-Q4_K_S.gguf \
  --mmproj-path /path/to/mmproj-gemma-4-E2B-it-Q8_0.gguf \
  --backend metal

dart run tool/testing/run_local_e2e.dart --scenario gguf-audio-chat-smoke \
  --model-path /path/to/gemma-4-E2B-it-Q4_K_S.gguf \
  --backend metal \
  --mmproj-path /path/to/gemma-4-E2B-it-mmproj-F16.gguf \
  --audio-path /path/to/known-question.wav \
  --expect 4

dart run tool/testing/run_local_e2e.dart --scenario litert-lm-chat-features-smoke \
  --model-path /path/to/gemma-4-E2B-it.litertlm \
  --backend auto \
  --audio-path /path/to/known-question.wav \
  --expect 4

dart run tool/testing/run_local_e2e.dart --scenario speech-to-text-smoke \
  --model-path /path/to/Qwen3-ASR-0.6B-Q8_0.gguf \
  --mmproj-path /path/to/mmproj-Qwen3-ASR-0.6B-Q8_0.gguf

# Live PCM streaming ASR (`speech-to-text-stream-smoke`) runs each family and
# pacing leg in a fresh process at 4096 context and 2 threads (`--backend cpu`
# or `--backend cuda`), warming up with the 11s JFK clip before sampling
# baseline RSS and feeding 4,800,000 samples (300s) via a reusable <=5120 slab.
# Calibrated RSS growth ceilings (max(64 MiB, ceil_32MiB(1.25 * max_observed))):
#   - macOS arm64 CPU, fast and paced: Voxtral 416 MiB, LFM3 64 MiB
#   - Linux x64 CPU, fast and paced: Voxtral 416 MiB, LFM3 64 MiB
#   - Windows x64 CPU, fast and paced: Voxtral 384 MiB, LFM3 64 MiB
# Each ceiling uses three independent runs. Other profiles, including Windows
# L4 CUDA, remain `unbounded / qualification pending`.
# On Linux and Windows x64 CPU with 2 threads, Voxtral took about 4 times
# the audio duration (RTF 3.7–4.3), so it cannot keep up with a live mic.
# LFM3 kept up (RTF about 0.72–0.75 fast and 1.00 paced).
# Strict mode (`LLAMADART_STT_STREAM_QUALIFY=1`) checks all model, projector,
# and WAV SHA-256 digests. It runs both fast and paced legs and fails on any
# skip, wrong placement, truncation, or uncalibrated/exceeded memory ceiling.
dart run tool/testing/run_local_e2e.dart --scenario speech-to-text-stream-smoke \
  --backend cpu

dart run tool/testing/run_local_e2e.dart \
  --scenario chat-app-web-speech-to-text-smoke \
  --audio-path /path/to/known-speech.wav \
  --expect "The full transcript of the clip."

# The Web scenario validates file selection and, for a WAV fixture, Chromium's
# fake microphone path with the same file, played once behind a second of
# silence. An MP3 or FLAC fixture runs file selection only. Both transcripts are
# compared with --expect ignoring case and punctuation: the selected file must
# contain it, and the microphone take must be within a word error rate of 0.1
# of it, so pass the whole transcript, not a phrase. Add -webgpu-smoke,
# -mem64-smoke or -webgpu-mem64-smoke to the scenario name to also require
# isGpuActive() and the wasm32/wasm64 core the bridge reports.

dart run tool/testing/run_local_e2e.dart \
  --scenario chat-app-web-microphone-lifecycle \
  --audio-path /path/to/known-speech.wav \
  --expect "The full transcript of the clip."

# Runs a denied permission, discard, a too-short take and a track the browser
# ends mid-capture (permission revoked); each must show the app's message and
# leave no live track, open AudioContext or unrevoked recording blob.

dart run tool/testing/run_local_e2e.dart --scenario text-to-speech-smoke \
  --model-path /path/to/Qwen3-TTS-12Hz-1.7B-Base-Q4_K_M.gguf \
  --mmproj-path /path/to/mmproj-Qwen3-TTS-12Hz-1.7B-Base-Q8_0.gguf

dart run tool/testing/run_local_e2e.dart \
  --scenario chat-app-web-text-to-speech-smoke \
  [--audio-path /path/to/speaker-reference.wav]

# Each model whose two variables are set runs; the Qwen3-ASR pair checks that
# the speech transcribes back to its text. Soprano has no published GGUF:
# convert it as the text-to-speech guide describes. WAVs go to
# build/text-to-speech-models.
LLAMADART_TTS_LFM3_MODEL_PATH=/path/to/LFM3-Audio-2B-Q4_K_M.gguf \
LLAMADART_TTS_LFM3_MMPROJ_PATH=/path/to/mmproj-LFM3-Audio-2B-Q8_0.gguf \
LLAMADART_TTS_SOPRANO_MODEL_PATH=/path/to/soprano.gguf \
LLAMADART_TTS_SOPRANO_MMPROJ_PATH=/path/to/mmproj-soprano.gguf \
LLAMADART_TTS_CHATTERBOX_TURBO_MODEL_PATH=/path/to/chatterbox-turbo-Q8_0.gguf \
LLAMADART_TTS_CHATTERBOX_TURBO_MMPROJ_PATH=/path/to/mmproj-chatterbox-turbo-F16.gguf \
LLAMADART_TTS_CHATTERBOX_MULTILINGUAL_MODEL_PATH=/path/to/chatterbox-Q8_0.gguf \
LLAMADART_TTS_CHATTERBOX_MULTILINGUAL_MMPROJ_PATH=/path/to/mmproj-chatterbox-F16.gguf \
LLAMADART_TTS_POCKET_MODEL_PATH=/path/to/pocket-tts-english.gguf \
LLAMADART_TTS_POCKET_MMPROJ_PATH=/path/to/mmproj-pocket-tts-english.gguf \
LLAMADART_TTS_PHONON_MODEL_PATH=/path/to/phonon-31m-en-Q8_0.gguf \
LLAMADART_TTS_PHONON_MMPROJ_PATH=/path/to/mmproj-phonon-31m-en-F32.gguf \
LLAMADART_TTS_KOKORO_MODEL_PATH=/path/to/Kokoro-82M-F32.gguf \
LLAMADART_TTS_KOKORO_MMPROJ_PATH=/path/to/mmproj-Kokoro-82M-F16.gguf \
LLAMADART_TTS_VOXCPM2_MODEL_PATH=/path/to/VoxCPM2-Q8_0.gguf \
LLAMADART_TTS_VOXCPM2_MMPROJ_PATH=/path/to/mmproj-VoxCPM2-BF16.gguf \
LLAMADART_TTS_SPEAKER_REFERENCE_PATH=/path/to/ten-second-speech.wav \
LLAMADART_STT_MODEL_PATH=/path/to/Qwen3-ASR-0.6B-Q8_0.gguf \
LLAMADART_STT_MMPROJ_PATH=/path/to/mmproj-Qwen3-ASR-0.6B-Q8_0.gguf \
dart run tool/testing/run_local_e2e.dart --scenario text-to-speech-models-smoke

# Runs in example/basic_app, which opts into the stable_diffusion runtime, and
# writes PNGs to build/image-generation-smoke. Export LLAMADART_SD_TURBO_MODEL
# (and optionally LLAMADART_TAESD) first to add the SD-Turbo cases, including
# its full VAE decoded untiled and with VAE tiling on the default device and
# the CPU, and on a GPU where ImageModelPlacement puts each module's weights
# and which placements change pixels, LLAMADART_SDXL_LIGHTNING_MODEL (and optionally LLAMADART_TAESDXL) to
# add the SDXL-Lightning warm-up and 1024x1024 case, and LLAMADART_IMAGE_HF_CACHE
# (a model cache directory) to load SDXS from its pinned Hugging Face file
# through the resolver, 683 MB on the first run, and
# LLAMADART_IMAGE_SPLIT_MODEL (a split model's files, comma separated in any
# order) to check role detection on a real split model. It also checks the
# disabled/default/one-entry conditioning-cache pixel parity, hits, eviction,
# cancellation/reuse and reload on CPU and the automatic device; the
# runtime's reason in the error of a rejected load, the runtime's messages in
# the log handler, one-step Karras on SDXS, and on macOS the runtime's GPU
# memory figure.
dart run tool/testing/run_local_e2e.dart --scenario image-generation-smoke \
  --model-path /path/to/sdxs-512-tinySDdistilled_Q8_0.gguf


# Runs the 24 Laya 0.3.5 fixture rows: exact token ids and markers, raw
# marker logits within LLAMADART_DECISION_LOGIT_TOLERANCE (default 0.25), and
# probabilities, confidence, act probability and noul within
# LLAMADART_DECISION_PROB_TOLERANCE (default 0.05). Scores may differ by twice
# that tolerance, and a choice may differ from Laya's when Laya's top two
# probabilities are within the tolerance. Raw action logits must be within
# LLAMADART_DECISION_ACT_LOGIT_TOLERANCE (default 0.05) of each row's largest
# reference action logit, since act_probability saturates. It also checks that the head runs on
# the CPU when the model offloads no layers, and disposes an engine with a head
# still loaded; a leaked Metal buffer then aborts the exit and fails the run.
# The E2E uses CPU unless --backend is given. For the official checkpoint, pass
# its model.safetensors as --head-path and rl_agent_config.json as
# --config-path.
dart run tool/testing/run_local_e2e.dart --scenario decision-model-smoke \
  --model-path /path/to/laya-Q8_0.gguf \
  --head-path /path/to/laya-head.safetensors

# Runs the same rows and default tolerances in Chrome through
# LlamaEngine(LlamaBackend()) and the pinned bridge worker, and requires the
# model and head on WebGPU. It fetches the pinned bridge assets into
# build/decision_web_e2e/bridge/, and the bridge downloads the
# decision-gguf-webgpu profile's laya-Q8_0.gguf and laya-head.safetensors
# (527 MB) from Hugging Face on every run. The `chrome-webgpu` platform in
# dart_test.yaml starts Chrome headless without --disable-gpu and with
# SharedArrayBuffer enabled; a machine without a WebGPU adapter fails the load.
dart run tool/testing/run_local_e2e.dart --scenario decision-model-web-smoke

# Match the pinned vLLM d3 and pplx-decider fixtures on macOS arm64. CPU
# references include the runtime's ARM64 FP16 accumulation patches, and Metal
# references use unmodified llama.cpp. The scenario checks the artifact hash,
# input token usage, answer labels, and scores and probabilities within 1e-5.
dart run tool/testing/run_local_e2e.dart --scenario letter-code-decision-smoke \
  --model-path /path/to/decision.gguf --backend cpu

# Match the pinned tiny or 8B Nemotron GGUF on macOS arm64 Metal.
# Checks model SHA-256, token usage, answers and invalid requests.
dart run tool/testing/run_local_e2e.dart --scenario nemotron-decision-smoke \
  --model-path /path/to/nemotron.gguf --backend metal

# Match the pinned tiny Clef or Clef-Flash Q4_K_M GGUF on macOS arm64 Metal.
# Checks model SHA-256, joint token usage, option probabilities and invalid requests.
dart run tool/testing/run_local_e2e.dart --scenario clef-decision-smoke \
  --model-path /path/to/clef.gguf --backend metal

dart run tool/testing/run_local_e2e.dart --scenario chat-app-web-mock-smoke

dart run tool/testing/native_inference_benchmark.dart \
  --model models/Qwen3.5-0.8B-Q4_K_M.gguf \
  --gpu-layers 0 \
  --mode all \
  --runs 3 \
  --max-tokens 128

dart run tool/testing/run_local_e2e.dart \
  --scenario llama-cpp-speculative-benchmark \
  --model-path models/non-recurrent-target.gguf \
  --draft-model-path path/to/dspark-draft.gguf \
  --speculative-cases baseline,draft-dspark,ngram-simple,ngram-map-k,ngram-map-k4v,ngram-mod,ngram-cache,mixed-ngram \
  --backend cpu \
  --benchmark-gpu-layers 0 \
  --benchmark-max-tokens 128 \
  --benchmark-runs 3 \
  --draft-token-max 1,2 \
  --ngram-size-m 8,16 \
  --benchmark-warmups 1 \
  --ngram-cache-build-static-path /tmp/llamadart-ngram-cache.bin

dart run tool/testing/run_local_e2e.dart \
  --scenario gemma4-grammar-sampling \
  --model-path models/gemma-4-E2B-it-Q4_K_S.gguf

dart run tool/testing/run_local_e2e.dart \
  --scenario gemma4-mtp-smoke \
  --model-path models/gemma-4-E2B-it-Q4_K_S.gguf \
  --draft-model-path models/mtp-gemma-4-E2B-it.gguf \
  --benchmark-max-tokens 32 \
  --draft-token-max 1

dart run tool/testing/run_local_e2e.dart \
  --scenario native-embedding-benchmark \
  --model-path models/embedding-model.gguf \
  --benchmark-runs 3 \
  --benchmark-warmups 1 \
  --benchmark-gpu-layers 0

dart run tool/testing/native_embedding_benchmark.dart \
  --model models/embedding-model.gguf \
  --max-seq-sweep \
  --runs 3 \
  --warmup 1 \
  --gpu-layers 0 \
  --csv-out build/embedding_speedup_sweep.csv
```

The image scenario selects its dedicated test configuration instead of
`--run-skipped`: it admits the `local-only` suite while preserving platform and
unavailable-model skips. The default test configuration continues to skip
heavy local checks.

The first-image warm-up comparison applies to the loaded GPU backend. It uses
two distinct short SDXS/CLIP prompts with the same padded encoder shape and
identical sampling, dimensions and seed, so both measured requests miss the
conditioning cache. Repeating one prompt would compare uncached conditioning
with a cache hit; see the pinned stable-diffusion.cpp
[conditioning cache](https://github.com/leejet/stable-diffusion.cpp/blob/0518b34374761cb82aeda5ad3c2f0686fdad2cec/src/conditioning/conditioning_cache.h).
The original `first < second * 2 + 250ms` budget is unchanged. CPU/BLAS warm-up
validates state and performs no GPU compile, so it has no GPU latency assertion;
other image-generation smoke checks still run on those backends. Durable fake
pipeline/cache controls run in the normal VM suite; real weight/device timings
remain this opt-in scenario and do not imply physical-device qualification.

Use a non-recurrent target for speculative benchmark cases that reserve
rollback slots. Native recurrent/hybrid models reject nonzero
`speculativeRollbackTokenMax`; a baseline-only run reserves no rollback slots
and can still validate ordinary generation on those models.

Speech evidence outside the `validation-speech-stt` pack
(`doc/cross_platform_validation.md`):

- Chat-app microphone transcription on CPU has passed on a physical Pixel and
  in the iOS Simulator ([#328](https://github.com/leehack/llamadart/pull/328)),
  and CPU file transcription plus chat-app microphone transcription have passed
  on a physical iPad ([#462](https://github.com/leehack/llamadart/pull/462)).
  No Qwen3-ASR run covers Android x64, Linux arm64, Windows arm64 or x64, macOS
  x86_64, or a physical iPhone, nor the Vulkan, CUDA, HIP, OpenCL, or BLAS
  backends.
- `web-speech-to-text-smoke` verifies browser file selection of a WAV, MP3 or
  FLAC fixture and, for a WAV, Chromium fake-device microphone capture with the
  same file, played once. File selection returns a transcript containing the
  expected text (ignoring case and punctuation); the microphone take must be
  within a word error rate of 0.1 of it, without raw `<asr_text>` markers. The
  `-webgpu-smoke`, `-mem64-smoke` and `-webgpu-mem64-smoke` scenarios also
  assert the bridge's `isGpuActive()` and `llamadart.webgpu.core_variant`.
  `web-microphone-lifecycle` covers the recorder's failure paths and microphone
  release in Chromium. Real microphone hardware and browser/device combinations
  remain checks in `chat-app-web-microphone-device-smoke`.
- **Ask with voice**: the experimental llama.cpp GGUF voice path has
  engine-level Metal evidence on macOS, while current packaged microphone UI
  evidence is LiteRT-LM on macOS. Android, iOS, and Windows still require
  real-model/device evidence through the `chat-app-voice-question-smoke` row
  before making a platform validation claim.

`native-embedding-benchmark` compares sequential embedding calls against
`embedBatch(...)` at a fixed `--max-seq`, while `native-embedding-sweep` runs the
same benchmark with `--max-seq-sweep` across `1,2,4,8` and writes
`build/embedding_speedup_sweep.csv` for plotting. Use the sweep when choosing or
defending a default `maxParallelSequences`, and the single benchmark when one
data point is enough. Both are `local-only` and need a real embedding-capable
GGUF model. The [benchmark guide](../website/docs/guides/backend-benchmarks.md#embedding-throughput)
documents ad hoc runs.

`tool-result-image-smoke` checks that a photo in a tool result reaches the
model: the model names the color of a red and a blue tool-turn photo, and a
`sendWithTools` handler's `LlamaToolOutput` photo reaches the next round.
Set `LLAMADART_TOOL_MEDIA_CASES=history` or `loop` to run either check
independently. Set `LLAMADART_TOOL_MEDIA_ENABLE_THINKING=false` to run with
thinking disabled. For
a closest-family model without Qwen3-VL weights, set
`LLAMADART_TOOL_MEDIA_CHAT_TEMPLATE=test/fixtures/templates/Qwen3-VL-2B-Instruct.jinja`
so the Qwen3-VL template is used. Its prompts match llama-server
(`test/fixtures/qwen3_vl_tool_media_upstream.md`).

`tool-result-audio-smoke` checks transcription of two recordings from seeded
tool results and `sendWithTools` handler output. It uses the same thinking and
case switches as the image smoke. The history cases cover encoded WAV bytes,
a local WAV path and raw PCM samples. The qualifying run used Gemma 4 E2B and
its Q8_0 audio projector on macOS CPU and Metal with thinking enabled and
disabled (`test/fixtures/gemma4_tool_audio_upstream.md`).
The history cases also compare projected prompt tokens against dispatch usage
at the `ChatSession` budget boundary, with a user image when the projector
supports vision.

The dedicated `gguf-audio-chat-smoke` scenario validates byte-backed audio
question answering against `--expect` after model and projector initialization.
Run `gguf-chat-features-smoke` separately for chat, tool-call, thinking, and
optional image checks. Both GGUF and LiteRT-LM audio results report the encoded
byte length and a stable SHA-256 fixture ID, but not the fixture path or raw
audio bytes.

`gemma4-grammar-sampling` runs the local-only CPU benchmark with an existing
GGUF. Use Gemma 4 for the full regression control. To run with a different
model, pass its GGUF with `--model-path` and set
`LLAMADART_GRAMMAR_BENCH_THINKING=0` to skip the case that needs Gemma 4 thinking
tags. The benchmark compares sampled tokens, including EOG, against raw grammar,
validates JSON, and requires faster median sampling after warmup and
alternating full-first and fast-first pairs. A repeating-prompt case also
checks that DRY ahead of the grammar changes the output. Set
`LLAMADART_GRAMMAR_BENCH_JSON` to a new file for the strict baseline's JSONL
records with pair and token counts, medians, speedup, parity and the model basename.
The logprob parity field is null for cases without logprob comparison.

The extended cases compare raw and routed min-p-only, top-k 200, and adaptive-p
chains. The default Gemma 4 run applies an explicit lazy grammar to a weather
tool call in Gemma 4's native format. With Qwen3-0.6B Q4_K_M, set
`LLAMADART_GRAMMAR_BENCH_QWEN3=1` to use the Qwen3 tool format. The extended
cases require the pinned runtime’s lazy export, check exact tokens through EOG,
and report median and minimum sampling times over four alternating pairs.
The lazy case also reports times before and after its trigger.

`gemma4-mtp-smoke` takes the Gemma 4 GGUF and its external drafter via
`--draft-model-path`. Inspect the JSON for plain output and either MTP output
or an MTP error. Omit the drafter path for a target with embedded MTP.
The smoke exits nonzero with a typed JSON error when the MTP turn fails
or the drafter runs and proposes zero tokens. For MTP and n-gram performance
numbers, use `llama-cpp-speculative-benchmark` with
`--speculative-cases draft-mtp,ngram-simple`, which supersedes the older
env-var-driven benchmark script. Like every `local-only` row, neither runs in CI.

In the local E2E scenario, external draft-model strategies require
`--draft-model-path`; select `draft-dspark` to validate DSpark against the same
target baseline. Bundled MTP uses `draft-mtp` without that option; the runner
then loads the target with `ModelParams.loadMtp` automatically. The n-gram
cache strategy can use existing cache paths or build a static cache with
`--ngram-cache-build-static-path`.
For `ngram-simple`, `ngram-map-k`, and `ngram-map-k4v`, `--ngram-size-m`
sweeps the effective n-gram draft length; `--draft-token-max` is still useful
for draft-model, ngram-cache, and mixed draft-model cases. Use
`--ngram-token-max` to cap ngram-mod when it should differ from
`--draft-token-max`.
Speculative benchmark prompts use the loaded model's chat template by default;
use raw-prompt options only for intentional raw-vs-template comparisons.
When investigating output-hash mismatches for n-gram speculation, compare the
same prompt and sampling settings against upstream `llama-server` before
classifying the mismatch as a Dart-only regression; upstream `ngram-map-k` can
diverge from baseline once repeat penalties and accepted drafts are involved.
Use `--include-output` when the exact divergence text is needed in the JSON
report.
When a speculative performance issue is being closed, include the matching
upstream `llama-cli` or `llama-server` command where a comparable tool binary is
available. If the exact packaged native tag does not publish standalone tools,
state the closest upstream build used and keep any remaining artifact-parity gap
linked as a follow-up.

```bash
dart run tool/testing/run_local_e2e.dart \
  --scenario llama-cpp-chat-template-smoke \
  --model-path models/Qwen3.5-0.8B-Q4_K_M.gguf
```

Use `--dry-run` first when a scenario starts servers, builds Flutter web, or
requires local model URLs.

## PR Evidence Template

Generate the current template instead of hand-copying from this doc:

```bash
dart run tool/testing/test_matrix.dart --pr-template
```

Example filled row:

| Matrix row | Scope covered | Platform / model / backend | Result | Evidence / notes |
| --- | --- | --- | --- | --- |
| `gguf-chat-features-smoke` | base GGUF chat/tool/thinking | macOS arm64, Qwen3.5-0.8B-Q4_K_M.gguf, llama.cpp auto/cpu | PASS | Base `RESULT gguf_chat_features ...`, no thinking marker leak, and one `get_weather` tool call. |
| `gguf-audio-chat-smoke` | byte-backed exact audio answer | macOS arm64, Gemma 4 E2B GGUF + projector, llama.cpp Metal | PASS | Audio-only result with `variant: audioAnswer`, exact expected text, and fixture SHA-256. Experimental engine evidence is not microphone UI or mobile validation. |

## Agentic Workflow

When an agent creates or updates a PR:

1. Run `dart run tool/testing/test_matrix.dart --list` and choose rows from the
   touched surfaces.
2. Run essential rows first, then targeted local-only rows with `--dry-run`
   before heavy execution.
3. If a row cannot run locally, record why and whether CI, device availability,
   or a follow-up issue covers it.
4. Paste or update the PR matrix evidence table before asking for review.
5. Do not leave one-off repro scripts behind. Promote durable checks into
   `test/unit/`, `test/integration/`, or `test/e2e/`; wire heavyweight manual
   checks through `tool/testing/run_local_e2e.dart` and
   `tool/testing/test_matrix.dart`.
6. When updating an open PR branch, enforce expected-head CAS and fast-forward
   ancestry with `tool/git/safe_pr_head_update.dart` to prevent stale head
   rewinds. Consult `doc/pr_branch_writer_inventory.md` for writer scope and the
   remaining GitHub-managed governance boundary.

The executable quick suite and provider commands are documented in the
[cross-platform validation runbook](cross_platform_validation.md). Discover the
model-free `validation-harness` and opt-in `validation-model-core` matrix rows.
The `android-litert-npu-tensor-g6` row prints the local APK pair, verified model
sidecar, instrumentation, journal collection and cleanup commands with
`--dry-run`. It uses the private chat-app harness. The device pass and
staged-model integrity control are tracked in the [Tensor G6
runbook](cross_platform_validation.md#tensor-g6-placement-validation).
Use `validation-multimodal-chat` for the locked native CPU Gemma 4 image/audio
pack. The [runbook](cross_platform_validation.md#catalog-17-multimodal-chat)
records the scenario arguments and evidence scope.


### LiteRT-LM public utility preservation

```bash
dart run tool/testing/run_local_e2e.dart --scenario litert-lm-utility-preservation \
  --model-path /path/to/Qwen3-0.6B.litertlm --backend cpu --dry-run
```

Remove `--dry-run` to run this local-only, download-free row. Use the corrected
Qwen3-0.6B bundle (613,722,264 bytes, SHA-256
`c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108`);
direct execution uses `LITERT_LM_UTILITY_MODEL`. The test uses the public
`LiteRtLmRuntimeClient()` with default runtime discovery, CPU, context 1024,
output limit 32, native speculation disabled, and canonical `minLogLevel: 3`.

The tokenizer checks the established split-token `Hello! 😊` fixture, four
Unicode round trips, and the configured start-token prefix with `addSpecial`.
It records that prefix and both token sequences, allowing an empty configured
prefix without claiming a nonempty BOS token. A real `run` performs one warmup and two measured runs, followed by a second
call with zero warmups and one measured run on the same client. Both calls
require nonempty raw output, native settlement, positive token counts and
positive finite TTFT, prefill throughput and decode throughput. The oracle
does not require a semantic greeting from a short thinking-enabled response.
Async operations have 30-second bounds and the test a three-minute limit;
the suite owns its temporary cache and disposes the client.

Record source revision, runtime artifact identity and device with the result.
This row covers tokenizer and benchmark utility preservation on Qwen3 CPU; it
does not establish other logging levels, devices, model families or media.

### LiteRT-LM generative image preservation

```bash
dart run tool/testing/run_local_e2e.dart --scenario litert-lm-media-preservation \
  --model-path /path/to/Qwen3.5-0.8B-VL_int8.litertlm --backend cpu --dry-run
```

Remove `--dry-run` to run this local-only row; it downloads nothing. Use
`litert-community/Qwen3.5-0.8B` revision
`10243c0a01d24e6b122a0e814f8c4d984c9c92d6`, file
`Qwen3.5-0.8B-VL_int8.litertlm` (1,302,262,448 bytes, SHA-256
`e3360b658c929ff35ab740a21f5e4b688096a72e351b8d347e26ccda314121b7`).
The test verifies these bytes before loading through public runtime discovery
with CPU, context 2048 and native speculation disabled. Direct execution uses
`LITERT_LM_VISION_MODEL`.

The shared deterministic 32-pixel checker PNG is 117 bytes, SHA-256
`608559c1cef09a7d4669ea459ee1e8825771634f543fb1a93a6e768a48da9b09`.
The row requires the supported vision probe, visible `checkerboard` output,
greedy path/bytes parity, image/assistant/follow-up history, same-engine reuse
after first-chunk cancellation, and dispose/reload reproduction. Operations
have 30-second bounds and the test a three-minute limit; caches and fixture
files stay in its suite-owned temporary directory.

Record source revision, runtime artifact identity and device with the result.
This row qualifies image wiring, history and lifecycle for this model and CPU;
it does not qualify audio, thinking, GPU or perceptual quality generally. The
independent `litert-lm-chat-features-smoke` retains its thinking oracle. It
records the thinking row as `not_applicable` (with the reason) when the loaded
bundle's chat template never reads `enable_thinking` and always closes the
think block, as the Qwen3.5 `_int8`, `-VL_int8` and `_int8_gpu_composite_v0190`
bundles do.

### LiteRT-LM lifecycle regression

```bash
dart run tool/testing/run_local_e2e.dart --scenario litert-lm-lifecycle \
  --model-path /path/to/Qwen3.5-0.8B_int8.litertlm --backend gpu
```

This local-only row runs public engine reload/recovery and forced initialization
timeout in separate child processes. Recovery retains a 60-second generation
budget and requires the hello fixture after each reload; the parent enforces
240-second recovery and 120-second timeout-process deadlines. The timeout case
requires the abandoned request to settle within one second of `dispose`: either
`dispose` succeeds and the request completes or fails, or `dispose` reports an
explicit cleanup error and the request fails. Outer deadline expiry kills only the owned child and fails the test.
Logs and process results go to `.dart_tool/litert_lm_lifecycle`, or
`LITERT_LM_LIFECYCLE_LOG_DIR`. Record source commit, model hash/revision, runtime
artifact identity, requested backend, and device with these logs. A GPU request
alone does not prove accelerator placement.

### Native GGUF stop sequences

`dart test -p vm test/integration/stop_sequences_test.dart` uses the small test
GGUF to cover ordinary and speculative stop handling, Unicode, token boundaries,
completion, cancellation, and subsequent generation. Ordinary tests constrain
output with grammar; speculative tests use deterministic unrestricted controls
because grammar sampling is unsupported there, and assert actual draft acceptance.

Use a compliant chat model (Gemma 4 E2B or Qwen3.5 0.8B) for the unforced public
chat fixture; the control must emit `alpha cedar17 omega` and caller stop
`cedar17` must leave exactly `alpha `, under single-piece and default batching:

```bash
dart run tool/testing/run_local_e2e.dart --scenario gguf-stop-sequences \
  --model-path /path/to/chat.gguf --backend cpu
```

Repeat with `--backend metal` on macOS when available. Record the source commit,
native runtime tag, printed model SHA-256, and native offload logs with results.

### Model lifecycle cancellation and projector ownership

```bash
LLAMADART_LOAD_MODEL_PATH=/path/to/chat.gguf \
LLAMADART_LOAD_MMPROJ_PATH=/path/to/mmproj.gguf \
dart test -p vm -j 1 --run-skipped \
  test/e2e/backends/llama_engine_load_e2e_test.dart \
  --name 'cancels a real GGUF'
```

These local-only tests unload, dispose, and replace the model after a real
tool-loop answer starts on the default device and CPU. They require a
`cancelled` result, preserve the partial reply, and verify another request
after reload or replacement. Pair them with
`test/unit/core/engine/engine_lifecycle_cancellation_test.dart`, which controls
pre-output stops, buffered tool calls, running handlers, projector creation
and teardown races, and speech parameter validation before file resolution.

### Image above the context micro-batch

```bash
MULTIMODAL_MICRO_BATCH_MODEL=/path/to/gemma-4-12B-it.gguf \
MULTIMODAL_MICRO_BATCH_MMPROJ=/path/to/mmproj.gguf \
MULTIMODAL_MICRO_BATCH_BACKEND=cpu \
dart test -p vm -j 1 --run-skipped \
  test/e2e/backends/multimodal_micro_batch_e2e_test.dart
```

These local-only tests need a model whose projector decodes an image with
non-causal attention: Gemma 3, or Gemma 4 other than E2B and E4B. They answer
a small image at the default batch sizes; require a typed error and a working
engine for an image above a micro-batch that is below the batch, explicit or
default, and answer the large image with the micro-batch the error names; and
require an answer and one warning per request where the batch equals the
micro-batch (32/32, batch 32 alone, 256/256, 512/512, and a text turn after
an image turn). Repeat with `MULTIMODAL_MICRO_BATCH_BACKEND=metal` on macOS.
Without the check the first group aborts the process on llama.cpp's
`non-causal attention requires n_ubatch >= n_tokens` assertion. `test/unit/backends/llama_cpp/llama_cpp_service_media_micro_batch_test.dart`
covers the same paths in default CI with a stand-in projector on the real
runtime.

### Native exit teardown

```bash
dart run tool/testing/run_local_e2e.dart --scenario native-exit-teardown \
  --model-path /path/to/chat.gguf
```

On Linux, this local-only row requires `host-shutdown-loaded`,
`host-shutdown-generating`, `host-shutdown-parallel-generating` (three
generations decoding in one batch) and `host-shutdown-loading` to pass. A model-owning
isolate disposes its engine; the control isolate waits for its actual VM exit
notification before calling C `exit`. A shutdown requested during load waits
for the pending load before disposal. Select `--backend cpu` for the CPU lane,
or `--backend vulkan` or `--backend cuda` with the corresponding runtime build.
Every run must report its requested backend and `EXIT_PROBE_HOST_SHUTDOWN_COMPLETE`.

Linux Vulkan and CUDA hardware builds with llamadart-native `v1.2.0-4` or
later also require a clean `quit-linux-gpu-generating` raw C exit. The probe
resolves a v1.2.0-4 export from the loaded library, selects a hardware GPU,
requires offloaded layers and calls C `exit` during streaming generation.
A run without a hardware GPU skips that case. The suite uses the repository
pin by default. Set `EXIT_TEARDOWN_NATIVE_TAG` to the actual release tag
when running against an override. With older releases, use `quit-generating`
directly as a diagnostic. The subprocess checks exercise native exit behavior
outside a Flutter engine.

`quit-linux-gpu-generating` can also fail through a Dart VM abort, which is
outside the supported contract
([llamadart-native #384](https://github.com/leehack/llamadart-native/issues/384)):
exit code 134 from a shell, or `-6` in the test's output, with
`runtime/vm/handles_impl.h: 39: error: unreachable code` after
`EXIT_PROBE_REACHED` and no ggml assert. A ggml assert or a crash inside the
GPU driver is a teardown fault.

On macOS, `EXIT_TEARDOWN_TTS_MODEL`, `EXIT_TEARDOWN_TTS_MMPROJ` and
`EXIT_TEARDOWN_TTS_ADAPTER` (`qwen3-tts`, `lfm3-audio`, `soprano`,
`chatterbox` or `pocket-tts`) add
`quit-speaking`, which calls C `exit` once synthesis has generated a frame.

On macOS, the row runs `test/fixtures/llama_cpp_exit_probe.dart` as a
child process and ends it while llama.cpp objects are alive on Metal: C `exit`
through FFI from the main isolate with a model idle, generating (one
generation, or three in one parallel batch) or loading;
an unhandled error while generating or loading; an isolate killed inside the
native load; and an isolate that ends without freeing anything. The C `exit`
scenarios model a native host that exits without shutting Dart down, while
the owning isolate is idle or inside a guarded call. They do not model a
Flutter macOS quit, which shuts the isolates down first, and they do not
cover an exit during an unguarded call or a guarded call longer than two
seconds ([llama.cpp exit teardown](llama_cpp_exit_teardown.md)). Each run
must reach its exit point, print no `GGML_ASSERT`, and end
with exit code 0, or 255 for the unhandled errors. The engine scenarios also
require the Metal backend, so use a model the GPU loads. `EXIT_TEARDOWN_RUNS`
sets the runs of each scenario (default 3). A run fails when the process is
still alive after three minutes. Four of the thirteen scenarios are reported as
skipped unless their files are set in the environment: `quit-speaking` (see
above), `EXIT_TEARDOWN_MMPROJ`,
the model's projector, enables `quit-projector` (a C `exit` with the projector
loaded) and `quit-disposing` (one while its service disposes,
`EXIT_PROBE_DISPOSE_DELAY_US` microseconds after the dispose starts, default
1000), and `EXIT_TEARDOWN_DECISION_MODEL` with `EXIT_TEARDOWN_DECISION_HEAD`
enables `quit-decision` (one with a decision head loaded).

`quit-eog-read` reads the model's end-of-generation tokens through
`LlamaCppObjectCalls` in a loop and runs `llama_dart_exit_teardown`, the
function C `exit` runs first, while a read is in flight. It then requires
that no read ends in the next 500 ms before calling C `exit`. A guarded read
that begins after teardown never returns. A read off the guarded path
continues on the freed model, prints `EXIT_PROBE_RACED` or crashes.

`dart:io`'s `exit` is not one of the scenarios: it does not run the static
destructors that make ggml-metal abort.

### Image model exit teardown

```bash
dart run tool/testing/run_local_e2e.dart --scenario image-exit-teardown \
  --model-path /path/to/sdxs-512-tinySDdistilled_Q8_0.gguf
```

On Linux, this local-only row requires cooperative idle, generation and
pending-load shutdown, with logging enabled and disabled, and optionally both
runtimes loaded. It waits for engine disposal and the owning isolate's actual
exit before C `exit`, requiring `IMAGE_PROBE_HOST_SHUTDOWN_COMPLETE` and zero
tracked image contexts. Generation uses two steps at 256×256 so shutdown is
bounded on the CPU. Use `--backend cpu` or `--backend vulkan`; both-runtime
coverage additionally needs `IMAGE_EXIT_GGUF`. Raw live-isolate exits remain
diagnostic. The Linux Vulkan exit fix in v0.5.0-5 and later and the
first-discovery limit are recorded in [image exit teardown](llama_cpp_exit_teardown.md#which-exits-are-covered-for-image-models).
Batch progress checks still run on both platforms.

On macOS, this row runs in `example/basic_app`, which opts into the
stable_diffusion runtime. It runs
`example/basic_app/test/fixtures/image_exit_probe.dart` as a child process and
ends it while an image model is alive on Metal: C `exit` through FFI from the
main isolate with the model idle, generating, loading, or already disposed;
an unhandled error while generating or loading; and an isolate killed inside
the native load. The idle, generating and loading exits run a second time
with the runtime's log forwarded at debug level (`-logging`), so the worker
reads the log around the exit, and `quiet` loads, generates and disposes at
the default log levels and must leave no `ggml_` line on stderr. Each run
must reach its exit point, print neither
`GGML_ASSERT` nor `GetFfiCallbackMetadata`, and end with exit code 0, or 255
for the unhandled errors. The loading scenarios time a second load of the
model and exit halfway through a third, because the first load of a process
also sets up Metal. As in the llama.cpp row, the C `exit` scenarios model a
native host that exits without shutting Dart down, not a Flutter quit
([exit teardown](llama_cpp_exit_teardown.md#image-models)).

The row also checks that each `sd_dart_` function `StableDiffusionCalls`
looks up, including the optional log, GPU memory and GPU loss queries, resolves to
the runtime's own export of that name, which default CI
cannot (the root package does not bundle the runtime), and that batches of
two and three images report every sampling step in order and end with the
`decoding` event.

`IMAGE_EXIT_RUNS` sets the runs of each exit scenario (default 3). A run fails
when the process is still alive after two minutes. `quit-both-loaded`, a C
`exit` with a llama.cpp model loaded as well, is reported as skipped unless
`IMAGE_EXIT_GGUF` names a GGUF chat model the GPU loads.

### Flutter macOS quit

```bash
dart run tool/testing/run_local_e2e.dart --scenario chat-app-macos-quit \
  --model-path /path/to/chat.gguf
```

This local-only macOS row is the Flutter counterpart of the two rows above:
it quits a real Flutter macOS app instead of calling C `exit`.
`example/chat_app/test/macos_quit_e2e_test.dart` builds
`integration_test/macos_quit_probe.dart` into the chat app's Runner, debug
and release, and starts the built executable itself, so it reads the app's
exit status. The probe loads a llama.cpp model on Metal and generates a few
tokens, disposes nothing, registers no `onExitRequested` listener, and quits
through one path:

| Path | How it is driven |
| --- | --- |
| `apple-event` | `osascript` sends the Quit Apple event to the app's process id |
| `terminate` | the probe sends `terminate:` to `NSApp`, the action of the Quit menu item |
| `close-window` | the probe sends `performClose:` to its window; the Runner quits when its last window closes |
| `exit-required`, `exit-cancelable` | `ServicesBinding.exitApplication` |

Each path runs `MACOS_QUIT_RUNS` times (default 3) and must end with exit
status 0, no `GGML_ASSERT`, and no crash report of that process in
`~/Library/Logs/DiagnosticReports`, with the runtimes' tracked-object counts
above zero before the quit. In the debug build, one more case attaches
`flutter attach`, hot restarts the app, waits for the models to load again
and quits: the tracked counts after the restart must equal the ones before
it, which is what shows that the discarded isolates freed their models.

Every path also runs once with a model loaded through the upstream loader,
which no isolate holds and no runtime tracks. That run must abort
(`SIGABRT` with `GGML_ASSERT`); without it a path that skipped the static
destructors would pass with nothing freed. An abort can leave a crash report
of `llamadart_chat_example`, up to ten for one run of the row, and the test
logs whether it found one (`"crashReport"`) instead of requiring it: macOS
may stop writing crash reports, or write only some, for a process that
aborts repeatedly. The check that a clean quit left no crash report is
therefore supporting evidence, and the exit status carries the row.

`MACOS_QUIT_IMAGE_MODEL` (an image checkpoint such as SDXS) loads an image
model too, and `MACOS_QUIT_DECISION_MODEL` with `MACOS_QUIT_DECISION_HEAD`
a decision engine; both must report a Metal device. `MACOS_QUIT_BUILD_MODES`
picks the builds (default `debug,release`).

Limits:

- The Cmd-Q keystroke is not sent: a synthetic keystroke needs the
  Accessibility permission and goes to whichever app is frontmost, which
  the probe need not be. `terminate` is the action that keystroke triggers.
- The models are idle when the app quits. A quit during a load or a
  generation is not part of the row; the measurements are in
  [exit teardown](llama_cpp_exit_teardown.md).
- The test signs the probe with the Runner's entitlements plus read access
  to the model files (the sandbox refuses paths outside the container), and
  the build replaces `example/chat_app/build/macos`. The app's window opens
  for each run.

### Flutter shutdown during active native work

```bash
FLUTTER_SHUTDOWN_HEADERS=/path/to/extracted/native/headers \
  dart run tool/testing/run_local_e2e.dart \
  --scenario chat-app-flutter-active-shutdown --model-path /path/to/chat.gguf
```

This local-only macOS/Linux row builds the actual Flutter Runner in debug and
release. macOS drives the five quit paths above; Linux drives required and
cancelable `ServicesBinding.exitApplication`. Each path runs three times
(`MACOS_QUIT_RUNS`), once a generation has delivered a token and separately
while the real tracked native loader is inside a two-second native progress
callback. That callback never enters Dart. Load cleanup stays inside the same
native call so killing its isolate cannot skip cleanup after the call returns.

An ordinary native host `atexit` observer requires the native load to have
returned and the tracked-object registry to be empty, and writes buffered C
stdout that normal process exit must flush. The row requires exit zero and
rejects native/Dart VM assertions and generation errors. It uses the exact
runtime's header bundle to compile the observer. The generation must still
be active at the quit request; completion before that point fails the test.

The `startup` case instead forwards the native loader through a test-only
C shim while the production service and worker own its returned model. A
shutdown request during native progress awaits the real `LlamaEngine.load`
future, starts disposal, and awaits it from a second caller before quitting.
That cooperative host ordering is distinct from the raw `loading` case, which
keeps cleanup in one C call. `FLUTTER_SHUTDOWN_WORK_STATES` selects a nonempty
comma-separated subset of `loading,generating,startup`; all run by default.
This does not qualify arbitrary embeddings or production SwiftPM linkage
when the test app uses a native-assets override.

The Linux Runner explicitly disposes its engines during `GApplication`
shutdown. Destroying the detached windows alone is insufficient when plugins
retain engine references. Keep the zero-tracked-object and completed-native-call
assertions; an exit code of zero alone does not satisfy this row.

### Linux backend preflight under Flutter

`linux-backend-preflight` uses an existing chat GGUF and the production Flutter
Linux library; it downloads nothing and runs one profile per Dart process.
Prepare the root native assets before setting `LD_PRELOAD`; build-hook processes
are outside this qualification. Use a fresh combined log for each invocation:

```bash
LLAMADART_LINUX_BACKEND_PROFILE=auto-no-vulkan-cuda \
LLAMADART_LINUX_BACKEND_MODEL=/path/to/chat.gguf \
LLAMADART_LINUX_BACKEND_MODEL_SHA256=YOUR_VERIFIED_MODEL_SHA256 \
LLAMADART_LINUX_BACKEND_NATIVE_LOG=/path/to/profile.log \
VK_ICD_FILENAMES=/nonexistent/disabled-vulkan.json \
LD_PRELOAD=/path/to/production/libflutter_linux_gtk.so \
TMPDIR="$(mktemp -d)" \
dart test -p vm -j 1 --run-skipped -t local-only \
  test/e2e/backends/linux_backend_preflight_e2e_test.dart \
  > /path/to/profile.log 2>&1
```

Run these profiles separately, with the native modules and hardware each needs:

| Profile | Vulkan configuration | Required result |
| --- | --- | --- |
| `auto-no-vulkan-cpu` | Invalid process-scoped ICD path; CPU bundle/host | AUTO reports CPU and no positive native offload |
| `auto-no-vulkan-cuda` | Invalid process-scoped ICD path; CUDA module and NVIDIA GPU | AUTO reports CUDA and native offload greater than zero |
| `vulkan` | Remove the invalid ICD override; working Vulkan device/module | Explicit Vulkan reports Vulkan and native offload greater than zero |
| `cpu-no-vulkan` | Invalid process-scoped ICD path | Explicit CPU reports zero resolved layers and no positive native offload |

The test uses two threads, a 2048-token context and at most 32 generated tokens,
with thinking disabled; the chat model must answer the arithmetic prompt with
`4`. The JSON receipt records source and loaded native module hashes, native
build identity, model SHA256, loader probe reason, requested/resolved layers,
actual backend, native offload records and the answer. The fresh log must be the
same file receiving this process's stdout/stderr: an earlier offload record is
rejected. GPU profiles require both the matching loaded module and positive
native `offloaded N/M layers to GPU` evidence; requested/resolved layers alone
are insufficient. The loaded module inventory must include the Flutter library.

A CPU receipt does not qualify CUDA, Vulkan, OpenCL or HIP. These Dart profiles
do not qualify ordinary Flutter app startup, Studio packaging, Web or Metal;
run the ordinary Flutter release path separately with its unchanged package
configuration. A successful Vulkan loader probe establishes device enumeration,
not complete driver health.

### Native prompt-evaluation cancel

```bash
dart run tool/testing/run_local_e2e.dart --scenario native-prompt-cancel \
  --model-path /path/to/qwen2.5-0.5b-instruct-q4_k_m.gguf --backend cpu
```

This local-only row builds a prompt of at least 1,600 tokens and times an
uncancelled run's first token. It then cancels four runs at 20% of that time.
`cancelGeneration()` and awaited subscription cancels of `generate()` and
`create()` must each end in under 60% of it, the subscription cancels must
deliver no events after the cancel is called, and the run after each cancel
must produce the uncancelled output.
It prints each latency as JSON. `PROMPT_CANCEL_THREADS` sets the CPU threads
(default 4). Repeat with `--backend metal` on macOS. The timings depend on
machine load, so record `uptime` with the results and rerun a timing failure
once before treating it as a regression.

### Native parallel generation

```bash
dart run tool/testing/run_local_e2e.dart --scenario native-parallel-generation \
  --model-path /path/to/qwen3-1.7b-q4_k_m.gguf --backend metal
```

This local-only row loads the model with `maxParallelGenerations: 3` and a
context of three times 2,048 tokens, and requires the per-generation context
to report 2,048. Three concurrent `create` calls must each finish with
`length` and their own token count, a cancelled subscription must leave the
other two and its replacement finishing in full, a fourth request must throw
`LlamaStateException` naming the limit, and `cancelGeneration()` must end all
three. The co-batched run must reach `PARALLEL_GENERATION_MIN_SPEEDUP` (default
1.2) times the solo token rate. It does not compare text: GPU co-batched
output is not bit-equal to a solo run, and the model-backed Dart VM tests pin
CPU equality. `PARALLEL_GENERATION_SLOTS` (default 3) and
`PARALLEL_GENERATION_THREADS` (default 4) tune it. Each case prints its
numbers as JSON; record `uptime` with the rates and rerun a timing failure once.

### Flutter image startup and sampling shutdown

```bash
FLUTTER_SHUTDOWN_HEADERS=/path/to/extracted/native/headers \
  dart run tool/testing/run_local_e2e.dart \
  --scenario chat-app-flutter-image-shutdown --model-path /path/to/image.gguf
```

Run workspace and chat app dependency preparation first: this scenario uses
`--no-pub` so launching an already prepared test cannot change dependencies.
This local-only row drives the same five macOS and two Linux quit paths in
debug/release, three times each. The probe reads a model-family record for its
checkpoint from inside native context creation. At the quit request, startup
must still be pending and the native registry must still have zero contexts.
The runtime registers a successful context before returning from create. Sampling
requests follow an intermediate native sampling event while generation is
still pending. The host awaits startup and repeated disposal before quitting;
disposal cancels sampling and joins the worker. Native C observers require
both registries to be empty and buffered C output to flush at actual host exit.
The native progress recorder never calls Dart. Completion before the request
fails the check. `FLUTTER_SHUTDOWN_WORK_STATES` may select `image-loading` or
`image-generating`, with both enabled by default. This is cooperative host
shutdown evidence, not direct C exit with live isolates or arbitrary forced
Flutter engine termination. Source-built runtime checks do not qualify
published artifacts. Physical devices, other image families and production
SwiftPM linkage require their own evidence.

The image row also launches a standalone Dart fixture for pending loading and
sampling. It awaits repeated disposal and worker exit, returns naturally from
`main`, and requires empty native registries and C output at process shutdown.
Each state runs three times per platform. The before-create negative control
must reject a shutdown request before the loader starts. The evidence covers
cooperative natural VM termination. Fatal errors with pending startup and
forced termination that skips disposal need separate checks.

## OpenVINO NPU on Linux x64

On Ubuntu 24.04 x64 with Lunar Lake or Panther Lake, configure the root
consumer with the `linux-x64: [cpu, openvino]` hook opt-in and its matching
`llamadart-native` sidecar. Install the Intel kernel and user-mode drivers,
firmware and Level Zero loader. Test Qwen3-0.6B Q4_K_M, Q4_0 and Llama 3.2 1B
Q4_K_M separately with the exact local GGUF and a fresh, empty absolute cache
directory. Set `LLAMADART_OPENVINO_CACHE` to that directory.

Generate an independent greedy oracle with upstream llama.cpp
`f1abd29bce8675f9c57a8d970e8a520b37f87b2a` using the same GGUF, CPU, two threads,
context size 512, seed 1, temperature zero and a completion budget of 16
tokens. Use an exact token prompt and retain the generated IDs, for example
from the raw completion endpoint of a pinned `llama-server`. Set
`LLAMADART_OPENVINO_ORACLE` to the JSON file with `model_sha256`,
`prompt_tokens` and the 16 `completion_tokens`. Run the dry run first.

```bash
dart run tool/testing/run_local_e2e.dart --scenario openvino-npu-smoke --model-path /path/to/model.gguf --dry-run
dart run tool/testing/run_local_e2e.dart --scenario openvino-npu-smoke --model-path /path/to/model.gguf
```

Capture the output for the invalid setting, cold and warm processes.
Record the platform, kernel, driver/firmware versions, pinned native tag and
sidecar SHA, actual offload and token parity, separate prefill/decode rates,
compile latency and peak RSS. Repeat diagnostic controls for missing drivers,
denied device access, and a non-Intel accelerator. Record driver library
origins with `LD_DEBUG=files`, cooperative shutdown and the Gated DeltaNet
outcome. Keep Intel NPU and Windows qualification under
[#2554](https://github.com/leehack/llamadart/issues/2554).

For CPU pipeline evidence on Linux x64, set
`LLAMADART_OPENVINO_CPU_PLUGIN_SIDECAR_DIR` to the verified sidecar with the
matching Intel SDK CPU plugin added as a regular file. Run
`dart test -p vm --run-skipped -t local-only test/integration/backends/llama_cpp/llama_cpp_openvino_cpu_overlay_integration_test.dart`.
This checks the Dart owner ABI, model load, decode and cleanup with the CPU
plugin. The Intel NPU scenario supplies hardware evidence.

## Native multimodal embeddings

For text task/profile or Matryoshka changes, use the distinct
`text-embedding-retrieval` row. It compares all four EG2 dimensions with the
pinned official float32 CPU reference through production helper calls, using
BF16 GGUF CPU output. Follow [text helper qualification](embedding_text_helpers.md).
This establishes no media, GPU, Web, LiteRT-bundle or quantized retrieval claim.

The `native-multimodal-embeddings` local-only row qualifies EmbeddingGemma-2
BF16 with the matching vision/audio projector on macOS CPU and Metal. It
compares six ordered vectors with a pinned upstream-only C reference, checks
raw/normalized output, adjacent-text parity, ordering, expanded capacity,
cancellation and reuse. It never downloads weights. Set the environment and
follow [the native embedding procedure](multimodal_embeddings_native.md), then
run `run_local_e2e.dart --scenario native-multimodal-embeddings --dry-run`
before the real scenario.

### Native reranking

Run `dart run tool/testing/run_local_e2e.dart --scenario native-reranking`
after its `--dry-run`, with the exact local model and oracle paths described
in [Native reranking qualification](native_reranking.md). This local-only row
compares Qwen3 named-template/multiclass and Jina fallback/single-output scoring
with upstream, including batching, overflow, cancellation, reuse and disposal.
Record CPU and Metal receipts separately; other platforms remain unqualified
until their model-backed runs pass.

### Web reranking

Stage the exact local model files under `build/web_reranking/models/`:

| File | Weights |
| --- | --- |
| `bge.gguf` | `gpustack/bge-reranker-v2-m3-GGUF` BGE-Reranker-v2-m3 Q8_0 |
| `jina.gguf` | `ggml-org/models` Jina-Reranker-v1-Tiny-EN F16 |
| `qwen3.gguf` | `ggml-org/Qwen3-Reranker-0.6B-Q8_0-GGUF` Qwen3-Reranker-0.6B Q8_0 |

The test checks each file against the SHA-256 in
[`reference.json`](../test/fixtures/web_reranking/reference.json). Qwen3 uses
the F32 CPU oracle from llama.cpp v1.3.0, which changed how Qwen tokenizes
literal ` </s>`. BGE and Jina retain their v1.2.0 oracle results.
The runner fetches the default pinned bridge and a separate
[legacy asset set](../test/fixtures/web_reranking/legacy_assets_tag.txt) for
the old-asset and mixed-worker controls. To qualify a local bridge before
publication, stage its assets under `build/web_reranking/bridge/` and set
`LLAMADART_WEB_RERANK_LOCAL_BRIDGE=1`.

```bash
dart run tool/testing/run_local_e2e.dart --scenario web-reranking --dry-run
dart run tool/testing/run_local_e2e.dart --scenario web-reranking
```

Chromium compares BGE, Jina and Qwen3 CPU Wasm results with an F32 CPU oracle
using one pair per reference pass. The Web rows use default flash attention,
one or four sequence slots, wasm32 or memory64, and direct or worker execution.
The raw-logit gates are 0.166 for BGE, 2.8192996978759766e-5 for Jina and
0.393 for Qwen3. For Qwen3 the logit is `ln(p_yes / p_no)`. No ranking
inversion may occur where the reference logit gap exceeds the model's gate.
Run on a Chromium host with a working WebGPU adapter to verify the separate
GPU refusal. That check requires active WebGPU and makes no GPU scoring claim.

To regenerate a reference, build stock llama.cpp at its fixture commit
(`oracle_llama_cpp_commit` if set on the model, otherwise `llama_cpp_commit`)
with `GGML_NATIVE=OFF`, `GGML_METAL=OFF`, `GGML_BLAS=OFF`, and
`GGML_ACCELERATE=ON` on macOS. Use the
[pinned bridge oracle](https://github.com/leehack/llama-web-bridge/blob/6d4b7a7acaad828261d52a922b0fce7d4ddc8ad1/scripts/smoke/reranking_reference.cpp).
Set `BRIDGE_SRC`, `LLAMA_SRC`, and `LLAMA_BUILD` to the pinned source and
build directories, and `MODEL` to one of the checksum-verified files above.
Run from the llamadart checkout:

```bash
cmake --build "$LLAMA_BUILD" --target llama-quantize -j 4
c++ -std=c++17 "$BRIDGE_SRC/scripts/smoke/reranking_reference.cpp" \
  -I "$LLAMA_SRC/include" -I "$LLAMA_SRC/ggml/include" \
  -I "$LLAMA_SRC/common" -I "$LLAMA_SRC/vendor" \
  -L "$LLAMA_BUILD/bin" -lllama-common -lllama \
  -Wl,-rpath,"$LLAMA_BUILD/bin" -o reranking-reference
"$LLAMA_BUILD/bin/llama-quantize" --allow-requantize "$MODEL" model-f32.gguf F32
./reranking-reference model-f32.gguf test/fixtures/web_reranking/cases.json > reference-model.json
```

Verify the F32 file hash against the fixture. Copy the output labels and
`single` vectors by case ID into the fixture's model entry. The separate Web
corpus preserves the exact inputs used for these gates.

## Seamless texture qualification

`image-seamless-textures` runs the maintained local-only SDXS recipe through
`example/basic_app/test/image_seamless_textures_e2e_test.dart`. See
[the recipe and native-reference procedure](image_seamless_textures.md).
Set `LLAMADART_TEXTURE_DEVICES=cpu` on a host without Metal; this qualifies
CPU only. The default `cpu,metal` requires an actual `MTL` backend for Metal.

## Android llama.cpp Hexagon

Run `android-llama-cpp-hexagon` on a physical Galaxy S24 (`e1q-34`,
SM8650/v75) or S25 Ultra (`pa3q-35`, SM8750/v79), and on a Pixel 9 Pro
(`caiman-35`, Tensor G4) as the refusal control. Use the same APK pair and
[publisher-pinned Qwen3-0.6B Q4_0 GGUF][hexagon-qwen] for both jobs.

With the repo Flutter pin and Android SDK, set `JAVA_HOME` to the JDK used by
Flutter. Download the pinned `llamadart-native-android-arm64-hexagon-<tag>.tar.gz`
from the [owner release][hexagon-release] to a local kit directory. The scenario
replaces its staging directory (`.dart_tool/android-llama-cpp-hexagon`) after
verifying the archive.

```sh
dart run tool/testing/run_local_e2e.dart --scenario android-llama-cpp-hexagon \
  --kit /path/to/kit --dry-run
dart run tool/testing/run_local_e2e.dart --scenario android-llama-cpp-hexagon \
  --kit /path/to/kit
```

The build checks the archive against the checkout's release SHA-256 pin before
staging the sidecar and DSP assets. The debug instrumentation APK uses the
published release JNI libraries. The fixture checks both installed host-library
digests against the owner manifest before probing. It runs the same greedy
prompt on CPU and explicit `ComputeDevice.npu`, requires `Hexagon (HTP0)` in
the real load report, and compares the normalized answer (`paris`). The Tensor
control requires CPU generation, `missingFastRpc`, and
`LlamaUnsupportedException` from the explicit NPU load.

Use the [DDP submission and cleanup procedure](cross_platform_validation.md#developer-device-platform-setup-submission-and-collection)
for the private bucket and terminal results. Upload
`example/chat_app/build/app/outputs/flutter-apk/app-debug.apk` and
`example/chat_app/build/app/outputs/apk/androidTest/debug/app-debug-androidTest.apk`
under `inputs/app.apk` and `inputs/test.apk`. Upload the GGUF to
`inputs/Qwen3-0.6B-Q4_0.gguf`. Set `DDP_PROJECT`, `DDP_BUCKET`,
`DDP_DEVICE` (full device ID, e.g. `e1q-34`) and `ANDROID_DEVICE` (codename
only, e.g. `e1q`) for each submission.

```sh
gcloud --configuration=personal --project="$DDP_PROJECT" alpha device-run sessions submit instrumentation \
  --async --device="$DDP_DEVICE" --bucket-name="$DDP_BUCKET" \
  --target-app="gs://$DDP_BUCKET/inputs/app.apk" --test="gs://$DDP_BUCKET/inputs/test.apk" \
  --test-targets=class=com.example.llamadart_chat_example.MainActivityTest \
  --test-runner-class=androidx.test.runner.AndroidJUnitRunner \
  --instrumentation-timeout=6m --flaky-test-attempts=1 \
  --other-files-to-push="gs://$DDP_BUCKET/inputs/Qwen3-0.6B-Q4_0.gguf=/data/local/tmp/llamadart-smoke.gguf" \
  --additional-test-options="stageModel=true,stageModelName=Qwen3-0.6B-Q4_0.gguf,hexagonQualificationDevice=$ANDROID_DEVICE"
```

Collect each session's instrumentation result and `logcat.txt`. Require the
`HEXAGON_QUALIFICATION` pass record for each job and match the recorded APK
and model hashes to the upload. Record the device fingerprint, native
digests, CPU/NPU answer or refusal, and the DDP session IDs. Check the
Snapdragon FastRPC log for the matching skeleton opened on CDSP. The scenario
covers generation and cooperative engine disposal. Forced process exit is tracked in
[#2553](https://github.com/leehack/llamadart/issues/2553).

[hexagon-qwen]: https://huggingface.co/unsloth/Qwen3-0.6B-GGUF/resolve/50968a4468ef4233ed78cd7c3de230dd1d61a56b/Qwen3-0.6B-Q4_0.gguf
[hexagon-release]: https://github.com/leehack/llamadart-native/releases

## Android Studio Gemma 4 TTFT

This local-only benchmark uses Studio's release Chat view and native llama.cpp
with Gemma 4 E2B IT Q4_K_S GGUF on CPU, zero GPU layers, 4/4 threads, context
8192, temperature 0, a 128-token cap, and thinking and tools disabled.
It compares three fresh load-and-prewarm trials with the default skill enabled
and three with it disabled, six alternating cold trials, and an MTP fallback
turn followed by three fresh-chat prewarm trials. Each MTP Send records its
prefill dispatch count, which must be zero. If a later fresh chat does not
dispatch prefill, the benchmark records it and re-establishes fallback.

Prepare the workspace on a clean checkout with the root Flutter pin. Commit the
source, export `STUDIO_FLUTTER_SDK` for Studio's separate pinned SDK and
`ANDROID_HOME` and `JAVA_HOME` for Android build tools, then preview and run:

```sh
dart run tool/testing/run_local_e2e.dart --scenario android-studio-gemma4-ttft --dry-run
dart run tool/testing/run_local_e2e.dart --scenario android-studio-gemma4-ttft
```

Keep the build receipt and the generated `app.apk` and `test.apk` under
`.dart_tool/android-studio-gemma4-ttft/`. The target uses debug-signed
qualification APKs. Verify the staged model is 3,043,932,288 bytes with SHA-256
`0a2fac16f388b4839f075dedb681357aec3e73a96bd66b413e462b6853550c99`.

For the approved DDP run, use `kodiak-37` (Pixel 11 Pro XL, API 37), or
`grizzly-37` (Pixel 11 Pro, API 37) if the XL is unavailable. Record the
actual device. Set `DDP_PROJECT`, `DDP_BUCKET`, `DDP_DEVICE`, and `MODEL` to
the approved project, scratch bucket, device, and verified GGUF path. Use a
unique prefix for each submission:

```sh
APK_DIR=.dart_tool/android-studio-gemma4-ttft
PREFIX="gs://$DDP_BUCKET/s2452-ttft-$(date -u +%Y%m%dT%H%M%SZ)"
gcloud --configuration=personal --project="$DDP_PROJECT" storage cp \
  "$APK_DIR/app.apk" "$APK_DIR/test.apk" "$MODEL" "$PREFIX/"
gcloud --configuration=personal --project="$DDP_PROJECT" alpha device-run sessions submit instrumentation \
  --location=global --device="$DDP_DEVICE" --bucket-name="$DDP_BUCKET" \
  --target-app="$PREFIX/app.apk" --test="$PREFIX/test.apk" \
  --test-targets=class=dev.llamadart.studio.MainActivityTest \
  --test-runner-class=androidx.test.runner.AndroidJUnitRunner \
  --instrumentation-timeout=15m --flaky-test-attempts=1 \
  --other-files-to-push="$PREFIX/$(basename "$MODEL")=/data/local/tmp/llamadart-smoke.gguf" \
  --additional-test-options=stageModel=true \
  --paths-to-pull=/sdcard/Android/data/dev.llamadart.studio/files/studio-acceptance \
  --labels=issue=llamadart-2452,model=gemma4-e2b-q4ks --async
```

Save the session JSON and copy the session's result prefixes to local evidence
with `gcloud storage cp --recursive`. Preserve the session outcome, JUnit XML,
logcat, and the pulled `studio-acceptance/*-gemma4-ttft/` directory. Match the
recorded source commit and model digest to the APK receipt. A complete run
contains three samples per warm arm, six cold samples, and the initial MTP
fallback plus three confirmed post-fallback warm samples. Compare
`send_to_first_text_ms`, `send_to_first_render_ms`, and `prewarm_ms` separately.
`send_to_first_render_ms` observes the first Flutter frame with the streaming
assistant Markdown widget. Use `perf_context.promptEvalTokens` to grade
prefix reuse and `load_report` to confirm the effective CPU profile.

After verifying the local copies, delete the unique input prefix and the
session-owned result prefixes reported by DDP with `gcloud storage rm
--recursive`. Use `gcloud storage ls --recursive` on each exact prefix to
confirm removal. Keep the build artifacts, session and cost receipts, raw
timing data, and the cleanup verification together.

## Test timing and shards

Every root test lane (Linux VM, Chrome, macOS and Windows `Test Native`) also
writes a JSON file reporter; the ordinary reporter and test exit status are
unchanged. `test-timing-<lane>-<shard>-<attempt>` artifacts
contain sanitized suite paths, source lines, test IDs, intervals, hidden/skip
flags and results. Test names, printed messages and errors stay out of the
uploaded summary. Hidden intervals include suite loading and group setup or
teardown; they are not separately classified as build-hook time.

To summarize a local run, use an isolated system temp directory on macOS and run:

```bash
dart test -p vm -j 1 --exclude-tags local-only --file-reporter=json:.dart_tool/test_events.jsonl
dart tool/ci/native_test_timing.dart .dart_tool/test_events.jsonl .dart_tool/test_timing.json
```

The summary marks missing terminal results or unfinished tests incomplete.
Malformed/truncated JSON produces no report. Intervals can overlap, and the
reporter excludes startup before its initialization. Compare them with the
test step's hosted timestamps; neither their sum nor the difference
isolates build-hook cost, CPU time, billing or a causal speedup. This advances
[#532's measurement work](https://github.com/leehack/llamadart/issues/532);
the full-gate median targets and integration policy remain separate.

`tool/ci/test_shards.dart` splits each lane's files across its jobs by the
suite times in `tool/ci/test_shard_weights.json`. macOS and Windows run only
the host tests (`doc/ci_selection.md`, "Host OS lanes"); `dart
tool/ci/test_shards.dart hosts <file>` shows where a test runs and why.
Rebalance a lane from complete timing artifacts for every shard of that lane.
For `linux-vm`, use a pull request run so the timings exclude coverage.
For multiple comparable runs, pass all their reports together so each suite
uses its mean time. Windows tooling and runtime share a weight source, so
include both sets of reports even when changing only the runtime shard count:

```bash
gh run download <run-id> -p 'test-timing-macos-*' -D /tmp/timing
dart tool/ci/test_shards.dart weights macos /tmp/timing/*/test_timing.json
gh run download <run-id> -p 'test-timing-windows-*' -D /tmp/windows-timing
dart tool/ci/test_shards.dart weights windows /tmp/windows-timing/*/test_timing.json
```

A full CI plan uses two macOS native shards, one Windows tooling shard and
one Windows runtime shard. When qualifying a host shard-count reduction,
measure job duration after runner assignment. Both macOS shards must finish
within 10 minutes, and each host shard may take up to two minutes longer than
the longest Linux VM shard.

## LiteRT-LM Android per-request usage

`chat-app-litert-usage` exercises the published Android arm64 usage ABI with
`gemma-4-E2B-it.litertlm` (2,588,147,712 bytes, SHA-256
`181938105e0eefd105961417e8da75903eacda102c4fce9ce90f50b97139a63c`). It runs
CPU on macOS and explicit CPU and GPU cases on Android. The test checks usage
on a completed turn, prompt counts with zero, one and two history pairs, a
128-token output cap against visible retokenization, and cancellation before
dispatch and after first text. The first case counts emitted chunks and checks
that they carry no text or usage and that native counters are unavailable. The
second checks the cancelled operation and its measured usage against the same
prompt's uncancelled turn. Each case resets the session and checks usage on a
new turn with empty history.

```sh
dart run tool/testing/run_local_e2e.dart --scenario chat-app-litert-usage \
  --device <android> --model-path <device-path-to-model.litertlm> --dry-run
```

For exact-artifact qualification, follow the
[DDP procedure](cross_platform_validation.md#developer-device-platform-setup-submission-and-collection).
Build debug instrumentation for `integration_test/litert_lm_usage_e2e_test.dart`
from `example/chat_app`. Use `LLAMADART_ANDROID_QUALIFICATION_STAGE` with an
empty staging directory to preserve the shipped native libraries in the app
APK. Compare the APK's arm64 `libLiteRtLm.so` and `libwebgpu_dawn.so` digests
with the published archive before submitting. Omit the `LITERT_LM_MODEL`
define for DDP and submit the matched APK pair using `MainActivityTest`.
Push the model to `/data/local/tmp/llamadart-validation-model.litertlm` and
pass `validationStageModelName`, `validationStageModelSha256` and
`validationStageModelBytes` as instrumentation options. Instrumentation
copies the model to the app's files directory and the Dart test checks its
digest before opening it.

Retain the APK and library digests, the DDP session and the raw Android logs.
Grade the `LITERT_USAGE` records for each requested backend and confirm OpenCL
in the native log. `getBackendName()` reports only the selected backend.

The `v0.21.0-3` Device Run session passed on Pixel 9 Pro (`caiman-35`),
Galaxy S24 (`e1q-36`) and Pixel 11 Pro (`grizzly-37`) on CPU and hardware
OpenCL. The native logs confirmed OpenCL on all three phones. Across six
device/backend pairs, 42 of 48 records reported native usage. The six
pre-dispatch cancellations each emitted one empty terminal chunk with no usage
or native performance counters. After first text, each cancelled turn
reported 25 prompt tokens, 4 sampled completion tokens, 1 visible token and
positive time to first text. Both resets returned to 23 prompt tokens and one
completion token. The APK used llamadart source
`707362118e6708dd42262cb6d7de4ec5dfb82eb6` and matched the
published Android arm64 archive (SHA-256
`4c19d39846d246237ed86fd4407b283076d444d48d56f5bd66a95203c28a1af2`) for both
`libLiteRtLm.so` and `libwebgpu_dawn.so`.
[Google Device Run receipt](https://console.cloud.google.com/storage/browser/llamadart-cuda-qa-20260916-devicerun/automation/sessions/session-89faade6-d425-43f4-877f-7d70af3b67cc/).

## LiteRT-LM Web text history

`litert-lm-web-text-history` serves an existing local model on loopback port
5198 and runs Chrome with the `chrome-webgpu` test configuration. It downloads
no model. `--browser safari` runs the same test in the Safari app through
`dart test -p safari` (safaridriver), and runs
`chat-app-web-litert-gemma4-smoke` through `tool/testing/safari_webdriver.py`.
Enable Settings > Developer > Allow Remote Automation first, and run with the
screen unlocked: a locked screen hides the page, which then renders no Flutter
frames and can be terminated while a large model loads. The chat-app smoke
checks this and fails early. List scenarios and dry-run before execution:

```bash
dart run tool/testing/run_local_e2e.dart --scenario litert-lm-web-text-history \
  --model-path /path/to/gemma-4-E2B-it-web.litertlm --backend gpu --dry-run
```

Remove `--dry-run` for the real run. The model must match the requested JS
backend; native bundles are not automatically Web-compatible. The test records
the model SHA-256/size, pinned JS module URL, browser and (when requested) WebGPU
adapter. Direct JS and Dart wrapper engines run serially with matching settings.
Ordered recall and system forwarding require positive results and no-history /
no-system controls that fail if the preface is bypassed. Session reset and
cancel/reuse must pass. A load failure on either route leaves semantic paths
unqualified; a browser adapter alone establishes no model GPU execution.
The model-free Chrome suite separately checks routing, API skew and typed
unsupported roles/options.

### LiteRT-LM Web tool calling

`litert-lm-web-tool-calling` runs the same local server and Chrome
configuration with `test/e2e/backends/litert_lm_tool_calling_web_e2e_test.dart`.
It downloads no model. The published runtime alone must parse a `get_weather`
call into `tool_calls`, emit none without tools, and answer from a tool
message; the adapter must then return that call from `ChatSession.create`,
answer from the `LlamaToolResultContent`, and pass cancel-after-first-chunk,
reset and reuse. Dry-run before execution:

```bash
dart run tool/testing/run_local_e2e.dart --scenario litert-lm-web-tool-calling \
  --model-path /path/to/Qwen3-0.6B.litertlm --backend cpu --dry-run
```

Use `--backend gpu` with a `-web.litertlm` bundle for WebGPU.

### LiteRT-LM Web truncation

`litert-lm-web-truncation` runs the same local server and Chrome
configuration with `test/e2e/backends/litert_lm_truncation_web_e2e_test.dart`
([#919](https://github.com/leehack/llamadart/issues/919)). It downloads no
model. The published runtime alone, with `benchmarkEnabled`, measures a
natural reply's decode steps `n` and replays it at budgets `n + 1`, `n`,
`n - 1` and `n - 2`, then fills a 1024-token context. The adapter must report
`stop` above `n`, `length`/`maxTokens` at and below it, `length`/`contextSize`
for the filled context, complete an automatic `get_weather` loop, and stop a
3-token loop as `truncated` without running the tool. A last phase requests a
65536-token context, above a fixed KV cache such as Qwen3 0.6B's 4096 on WASM
CPU: the runtime's own over-long-prompt rejection names the executor's limit,
and the adapter must report the long reply as `length` at that limit or at
`maxTokens` 8192. Dry-run before
execution:

```bash
dart run tool/testing/run_local_e2e.dart --scenario litert-lm-web-truncation \
  --model-path /path/to/Qwen3-0.6B.litertlm --backend cpu --dry-run
```

Use `--backend gpu` with a `-web.litertlm` bundle for WebGPU. Rerun it when
the `@litert-lm/core` pin changes.

### LiteRT-LM Web thinking switch

`litert-lm-web-thinking` uses a local Web-compatible Qwen3-0.6B bundle
and `@litert-lm/core@0.21.0` in Chrome. It downloads no model and records
the artifact identity, module URL, browser and WebGPU adapter. Under the
same 16-token cap, the default turn uses the full budget without visible
text. The text-history turn with `enableThinking: false` must answer the
arithmetic question and finish with `stop`. The Chrome adapter suite checks
typed refusals on the legacy path and older preloads, plus budget errors.

```bash
dart run tool/testing/run_local_e2e.dart --scenario litert-lm-web-thinking \
  --model-path /path/to/Qwen3-0.6B-web.litertlm --backend gpu --dry-run
```

### Native LiteRT-LM JSON Schema

`litert-lm-json-schema` runs the public native path with `--backend cpu` or
`--backend gpu` against a fixed Qwen3-0.6B (SHA-256 `c5f39b41…`) or Gemma 4
E2B (SHA-256 `18193810…`) bundle. It compares adversarial
unconstrained/constrained output, sentinel and scalar schemas, a nested
object/array/`$ref`/`anyOf`/pattern/format/tuple schema checked by the Dart
validator, a Unicode enum and length, a typed contract refusal (`oneOf`) and
recovery, thinking (Gemma 4 reasons and still returns the constrained reply;
Qwen3 is refused), system/history, before/after-content cancellation and a
`length` finish cut off inside a constrained string. Run it per model and
backend; `--list` and `--dry-run` first. Each host platform needs its own run.
`chat-app-litert-json-schema` runs the same checks in the chat app on an
Android or iOS device, simulator or emulator. `--model-path` is a path the app
can read (a host path works on the iOS simulator; the sandboxed macOS app
reads only its own container,
`~/Library/Containers/com.example.llamaDartChatExample/Data/...`; a model
under `/opt` fails with EPERM, so copy it into the container first) or a plain
`http(s)` URL the app downloads into its support directory; for an Android
emulator, serve the bundle on the host and use
`http://10.0.2.2:<port>/<bundle>`. URLs with credentials, a query or a
fragment are refused, since the URL is printed and compiled into the app.


### Complete image checkpoint containers

`image-container-formats` strengthens the existing checkpoint-container case
with hashed complete local inputs, automatic/explicit roles and mandatory
independent direct-C CPU references. It generates no downloads and executes no
Python checkpoint objects. The selected SD-Turbo F16 GGUF/Safetensors and
restricted PyTorch layouts are macOS arm64 CPU evidence; the historical ZIP
timeout cause stays unresolved. See [Image weight formats](image_weight_formats.md)
for the exact recipe, fixture producers, identities and reproduction steps.


### Local complete image checkpoint sets

`image-local-checkpoint-sets` exercises the bounded complete SD-Turbo F16/F32
local index/directory recipe on macOS CPU. It builds owned two-shard fixtures,
checks public/native-reference pixels, aggregate accounting, source-removal
lifetime, cache reuse and cancellation cleanup/recovery. See
[the fixed recipe and cache contract](local_image_sets.md). No generic Diffusers,
new-family, editing/tiling/seamless, GPU or device qualification is inferred.

### Local Diffusers directories

These scenarios run on macOS arm64 (CPU, Metal), Linux x64 and Windows x64
(CPU, Vulkan). Linux and Windows were measured on NVIDIA L4 hosts.
`image-local-diffusers` runs SD 1.5 and SDXS 512-DS. It checks exact RGB parity with independent direct-C runs for each
directory and corresponding single-file checkpoint, and verifies all input
digests. See [local Diffusers directories](local_diffusers_directories.md) for
the model layout, reference commands, and the SD 1.5 schedule control.
`image-local-diffusers-sd2` checks the five input digests and Dart/direct-C
RGB parity for SD-Turbo epsilon and SD 2.1 v-prediction. It includes a GGUF
comparison, a CPU/GPU control, and a
wrong-prediction control.
`image-local-diffusers-sdxl` verifies the six-file Animagine XL 3.1 export
and compares public Dart RGB with direct C.
It requires stable-diffusion-native v0.5.0-3 or later.
`image-local-diffusers-fp16` verifies active-file digests and compares public
Dart RGB and signed weight margins with direct C for fp16 and mixed layouts.
It runs on macOS arm64 CPU/Metal and Linux/Windows x64 CPU/Vulkan. It requires
stable-diffusion-native v0.5.0-4 or later. Set
`LLAMADART_DIFFUSERS_FP16_CANONICAL` to compare the same weights at
canonical filenames through Dart.

### Bounded image editing

`image-editing` runs SD 1.5 or SD-Turbo with its embedded full VAE on macOS
CPU and Metal, or Windows x64 or Linux x64 CPU and Vulkan. It checks RGB inputs, binary masks,
strength, cancellation, reuse and reload, and calls C exit during a masked
edit on Windows and Linux. Set `LLAMADART_IMAGE_EDITING_CLI` for parity with the
pinned reference. See [the fixture, gates and provenance](image_editing.md).

### Image upscaling

The `image-upscaling` row checks ESRGAN and PixelShuffle MoSR on macOS arm64
CPU and Metal and on Windows and Linux x64 CPU and Vulkan. Set
`LLAMADART_UPSCALE_FAMILY=mosr` for the 4× PixelShuffle MoSR checkpoint.
It compares tiled and untiled output with the matching `sd-cli`, checks
progress, cancellation, reuse and reload, and calls C exit during a native
upscale. It also checks typed refusals for swapped or corrupt weights. See
[Image upscaling](image_upscaling.md) for the models, fixtures and measurements.

### Bounded ControlNet

`image-controlnet` runs the maintained local-only SD 1.x checkpoint plus
original-layout SD 1.x ControlNet macOS CPU recipe: control image and strength
effects, strength-0 and ordinary reset equivalence, cancellation/reuse and
reload, with optional exact direct-C references. See
[the SD 1.x fixture, gates and provenance](image_controlnet.md).

`image-controlnet-sdxl-union` uses Animagine XL 3.1 and the six-type xinsir
Union Safetensors. Use `--backend cpu` or `--backend metal` for one lane.
It compares ordinary, Canny and wrong-type control output to the pinned
runtime's `sd-cli`, checks zero strength and reset, and exercises cancellation,
reload and Metal C exit. See [the Union qualification](image_controlnet.md)
for required inputs and measured scope.

### SD 1.5 IP-Adapter

`image-ip-adapter` accepts `--backend cpu|metal|vulkan`. It exercises classic
SD 1.5 and CLIP ViT-H/14 on macOS arm64 CPU or Metal and on Linux and Windows
x64 CPU or Vulkan. It checks steering, strength, zero-strength RGB equality
across sampler defaults, cancellation and reuse. Supply the matching native
`orange.ppm` for the seed-7 direct C comparison. The Vulkan run also compares
default kernels against the reference.

Linux x64 passed on CPU and NVIDIA L4 Vulkan. Windows x64 passed on CPU and
NVIDIA RTX 2080 (8 GB) Vulkan. AMD, Intel and integrated Vulkan GPUs are
admitted and untested. CPU runs took around 20 minutes and Vulkan runs about
one minute. See [IP-Adapter qualification](image_ip_adapter.md) for model
digests, measured parity, driver versions and reproduction commands.

`image-ip-adapter-plus` uses the same backend options and checks with a
Plus adapter and its direct native PPM. Set `LLAMADART_SD15_IP_ADAPTER_PLUS`
alongside the classic adapter path so the test can verify switching across
engine reloads. Use stable-diffusion-native v0.5.0-9 or later. The local
IP-Adapter test allows up to 60 minutes for CPU runs. The
[Plus qualification results](image_ip_adapter.md#plus-parity-on-linux-and-windows)
record the tested revision, devices and drivers. Active exit during Plus
was checked on Mac only.

### Bounded LoRA adapters

`image-lora` checks an SD 1.x full-VAE checkpoint plus LoRA on macOS arm64
CPU or Metal and Linux or Windows x64 CPU or Vulkan. It covers effect and
scale, reset, two adapters, refusal by adapter id, cancellation, reuse and reload. Set
`LLAMADART_LORA_DEVICE=cpu` or `gpu`, and pass `LLAMADART_LORA_CLI` for five RGB
comparisons. The Linux Vulkan and both Windows rows call C `exit()` while an
adapter request samples. A synthetic integer-weight adapter also checks the
typed refusal and reuse with only `LLAMADART_SD15_MODEL` set. For a runtime
pin that changes LoRA retention, also
sample process footprint after distinct scales, a repeated scale and a request without
adapters. See [the recipe and measurements](image_lora.md).

### Bounded hires fix

`image-hires-fix` runs the maintained local-only two-pass latent hires fix
with an SD 1.x (`LLAMADART_HIRES_RECIPE=sd15`) or SD 2.x (`turbo`) full-VAE
checkpoint on macOS CPU or Metal (`LLAMADART_HIRES_DEVICE=cpu` or `gpu`):
final size, size/scale agreement, one-pass reset, composition kept,
second-pass cancellation/reuse and reload, with optional exact direct-C
references. See [the fixture, gates and provenance](image_hires_fix.md). No
other family, decoder, host, device or upscaler qualification is inferred.

### Chroma1-HD text-to-image

`image-chroma` qualifies Chroma1-HD Q4_K_M with a T5-XXL Q4_K_M encoder and
FLUX.1 VAE on macOS arm64 Metal. It checks automatic roles, exact 520×512
output, byte-identical output on repeat, after cancellation, and after
reload, plus typed refusals. See [the pinned files and run command](image_chroma.md).

### PixArt-Σ text-to-image

`image-pixart` qualifies PixArt-Σ XL-2 1024-MS with a T5-XXL Q4_K_M encoder
and the repository VAE on macOS arm64 Metal. It checks automatic roles, exact
1040×1024 output, byte-identical output on repeat, after cancellation, and
after reload, plus typed refusals. See [the pinned files and run command](image_pixart.md).

### ERNIE-Image-Turbo text-to-image

`image-ernie` checks the Turbo Q4_K_M transformer, Ministral-3-3B Q4_K_M
encoder and FLUX.2 VAE on macOS arm64 Metal or Linux and Windows x64
Vulkan. It checks direct C++ RGB at 512×512 and 1024×1024, repeat,
cancellation, reuse, reload and typed refusals. Vulkan also compares a
512×512 flash-attention-off control with direct C++. The 512-only parity
run requires explicit 1024×1024 OOM evidence and same-engine 512×512
recovery on a GPU with at most 8 GiB. Both sizes passed on the Linux L4
and Windows RTX 2080. ERNIE needed nearly all available VRAM on the 8 GB
card, and the OOM fallback was untested.
See [the pinned files and run command](image_ernie.md).

### Qwen Image 2.1 Turbo text-to-image

`image-qwen-turbo` checks the Q8_0 checkpoint, Qwen3-VL-8B Q4_K_M encoder
and BF16 VAE on macOS arm64 Metal with stable-diffusion-native v0.5.0-7.
It compares 1024×1024 RGBA with direct
C++, including the ordinary eight-step schedule as a control. It checks
same-seed replay, step-one cancellation, reuse and reload, along with typed
refusals for incompatible components, dimensions and unsupported requests.
See [the pinned files and run command](image_qwen_turbo.md#run-on-macos-metal).

### Nucleus-Image text-to-image

`image-nucleus` loads the Q5_1 transformer, Qwen3-VL text encoder and
Qwen-Image VAE on macOS CPU or Metal. It checks automatic role assignment,
RGB output, sampling cancellation, same-engine reuse, reload and refusals for
editing and incomplete split weights. Supply the two negative-probe decoders
for the full run. See [the pinned weights and run procedure](image_nucleus.md).

### Reference image editing

`image-flux2-klein-reference-editing` qualifies one to four references on
FLUX.2 klein distilled 4B on macOS arm64 Metal or Linux and Windows x64
Vulkan. It compares one- and two-reference 512×512 renders against
independent C++ and checks composition, order, cancellation, reuse, reload
and typed refusals. Vulkan also compares a one-reference flash-attention-off
render with direct C++. Both Vulkan hosts passed the 512×512 suite. The
separate optional L4 run measured a 16.209 s one-reference render at
1024×1024. See [the run procedure](image_reference_editing.md#reproduce-the-flux2-qualification).

`image-reference-editing` loads FLUX.1 Kontext [dev] on macOS Metal with
v0.4.0 and checks that the capability is disabled and the fixed reference
request throws `LlamaUnsupportedException` before generation. The
[historical qualification](image_reference_editing.md) records the positive
v0.3.0-1 fixture, its direct-C parity and how to reproduce it.

## Windows native override registry

For [#1649](https://github.com/leehack/llamadart/issues/1649), the default Windows
VM suite includes `test/integration/windows_ggml_registry_test.dart`. It copies
registry DLLs to a separate module directory, resolves through the production
fallback, checks the hook registry count, and passively checks that the alternate
`ggml.dll` was not loaded. It requires no model or GPU.

## Default native consumer and distributed AOT

`native-default-consumer-aot` exercises the ordinary checkout consumer, default
native hooks and distributed AOT on macOS arm64 and Windows x64. It is heavy and
runs only through explicit local execution or the dedicated
[`native_default_consumer_qualification.yml`](../.github/workflows/native_default_consumer_qualification.yml)
manual workflow. Default CI runs only model-free fixture controls and source/dispatcher/YAML
contracts; it does not fetch the model or execute inference/AOT. The maintained
Dart wrapper discovers `test_*.py` under
`test/fixtures/native_default_consumer_qualification` with bytecode writes
disabled; its synthetic controls require no SDK, native runtime or model.

Inspect first, without executing the driver or reading a model:

```sh
dart run tool/testing/run_local_e2e.dart --list
dart run tool/testing/run_local_e2e.dart --scenario native-default-consumer-aot --dry-run
```

The outer dry-run prints the command with placeholders when inputs are absent;
it produces no qualification result. Before real local execution set all four:

- `LLAMADART_DEFAULT_AOT_EXPECTED_SHA`: reviewed full lowercase checkout commit.
- `LLAMADART_DEFAULT_AOT_EXPECTED_NATIVE_TAG` must match the source pin. The
  supported values are `v0.8.0-2`, `v0.8.0-3`, `v0.9.0`, `v1.0.0`,
  `v1.0.0-1`, `v1.0.0-2`, `v1.0.0-3`, `v1.0.0-4`, `v1.1.0`, `v1.1.0-1`,
  `v1.1.0-2`, `v1.1.0-3`, `v1.1.0-4`, `v1.1.0-5`, `v1.1.0-6`, `v1.1.1`, `v1.1.1-1`,
  `v1.1.1-2`, `v1.1.1-3`, `v1.1.1-4`, `v1.1.1-5`, `v1.1.1-6`, `v1.2.0`, `v1.2.0-1`, `v1.2.0-2`, `v1.2.0-3`, `v1.2.0-5`, `v1.2.0-6`, `v1.2.0-7`, `v1.2.0-8` and `v1.3.0`.
- `LLAMADART_DEFAULT_AOT_MODEL_PATH`: the admitted local Qwen2.5-1.5B Instruct
  Q4_K_M fixture; local execution downloads nothing through the dispatcher.
- `LLAMADART_DEFAULT_AOT_OUTPUT_ROOT`: a fresh owned evidence directory.

Then remove `--dry-run` to invoke the maintained driver. The manual workflow
accepts a reviewed unmerged branch, requires its exact SHA, and checks both the
source pin and actual host architecture. Its fixed model revision is
`91cad51170dc346986eccefdc2dd33a9da36ead9`, 1,117,320,736 bytes, SHA-256
`6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e`.
It downloads once with streaming size/digest verification, offers no URL input,
and retains per-platform/SHA/run/attempt artifacts for seven days, including
failures. Transport errors never print redirect locations or signed URLs.

Before the dedicated workflow first lands on the default branch, use the
already registered `ci.yml` manual bridge at the reviewed branch commit.
[GitHub requires the dispatch workflow to exist on the default branch](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow).
The bridge calls the new workflow from the same commit with read-only
permissions and no secrets:

```sh
gh workflow run ci.yml --ref REVIEWED_BRANCH \
  -f native_default_qualification=true \
  -f native_default_expected_sha=REVIEWED_FULL_SHA \
  -f native_default_expected_native_tag=v0.8.0-2
```

This explicit mode skips normal CI selection/fanout, its aggregate, the older
Windows registry campaign and deployment. The flag defaults to false, retaining
ordinary push, PR and manual CI behavior. The reusable entry accepts only the
same required SHA/tag strings; it adds no automatic model trigger. Direct
`workflow_dispatch` on the dedicated workflow remains available after its
default-branch registration. Reruns are refused by the attempt-1 guard.

Native `v0.8.0-2` is **pipeline baseline only**; it provides no native3 acceptance.
Native3 acceptance remains [#1762](https://github.com/leehack/llamadart/issues/1762).
Each exact pin requires its own source/artifact/provenance gates, actual provider
identity, model inference and distributed AOT results, plus independent
acceptance. A `--help`, list, build or source-check pass supplies no inference or
AOT evidence. Historical Windows 16-case evidence belongs to native
`v0.8.0-1`; it does not qualify native2 or native3. No GPU/device-family or core
publication claim follows from this bounded consumer campaign.

## Web single-thread core

Stage the existing Stories15M GGUF at
`build/web_single_thread_core/model.gguf` and install Playwright Chromium.
Run `dart run tool/testing/run_local_e2e.dart --scenario web-single-thread-core --dry-run`
first, then omit `--dry-run`. Use `--python` to select a Python environment
with Playwright. The scenario uses the pinned bridge through Dart on
Chromium, verifies actual isolation and shared-memory availability, and
compares automatic selection and repeated generation in direct and worker
execution for both Wasm widths. The console warns once per page when the flag
is unset and stays quiet with explicit `true`. The scenario also exercises the
explicit `false` COOP/COEP refusal, a forced-fetch refusal and an isolated threaded
worker that successfully loads through the fetch backend. Non-isolated Chromium
pages launched with `--enable-features=SharedArrayBuffer` use the threaded core
without a warning in both modes, with the flag unset or set to `false`. The
shipped chat bootstrap refuses legacy v0.1.92 before core or worker requests, and reports
typed unsupported errors for missing loaders and explicit or adjacent Wasm
files. In both execution modes a GGUF download 404 or invalid GGUF retains
its model error. Invalid GGUF on memory64 leaves the unused wasm32 binary
unrequested.

Add `--backend webgpu` to require GPU offload for non-isolated Stories15M
generation. Pass `--model-url` to measure another GGUF in a single-thread
CPU worker, starting once on wasm32 and once on memory64. If the wasm32
attempt retries on memory64, the smoke verifies requests for both matching
single-thread binaries. The run reports the loaded core, execution mode,
model size, loader and thread count. Other models, browsers and
hardware require their own measurements.

## Web image generation

Needs Apple-silicon Chromium with a WebGPU adapter, Playwright (select its
Python with `--python`), the SDXS GGUF as `--model-path`, and the native
`stable_diffusion` runtime that `example/basic_app` bundles. Run
`dart run tool/testing/run_local_e2e.dart --scenario web-image-generation --model-path /path/to/sdxs-512-tinySDdistilled_Q8_0.gguf --dry-run`
first, then omit `--dry-run`.

The scenario starts a page from `test/e2e/webgpu/fixtures/image_generation_index.html`,
runs `dart run llamadart:web_setup --image` on it (downloads about 47 MB from
the npm package, verified against the pinned manifest) and writes the native
pixels of the same prompt, seed and one step to `build/web_image_generation/reference.ppm`
through the public `ImageGenerationEngine` on Metal. Chromium then loads the
compiled `ImageGenerationEngine` fixture in a cross-origin isolated page and
checks:

- the first image reaches at least 40 dB PSNR against the native reference,
  has more than 64 distinct byte values, and has mean pixel intensity below
  245. A repeat, an image after a cancel, and an image after a dispose and
  reload are byte-identical to it;
- a four-step generation cancelled at its first sampling event ends
  `cancelled` before its last step;
- the SDXS file is requested over the network once: the reload reads OPFS;
- a page that is not cross-origin isolated reports image generation
  unsupported, its `load` throws `LlamaUnsupportedException`, and neither the
  model nor `sd_webgpu_core.*` nor the image worker is requested.

Set `LLAMADART_SD_TURBO_MODEL` to add a four-step SD-Turbo full-VAE run, and
`LLAMADART_TAESD` to also compare SD-Turbo with that tiny autoencoder:

```bash
LLAMADART_SD_TURBO_MODEL=/path/to/sd_turbo.gguf \
LLAMADART_TAESD=/path/to/taesd.safetensors \
dart run tool/testing/run_local_e2e.dart --scenario web-image-generation \
  --model-path /path/to/sdxs-512-tinySDdistilled_Q8_0.gguf --dry-run
```

Omit `--dry-run` to run the checks. Both SD-Turbo runs use the same quality,
non-white, repeat, cancellation and OPFS checks as SDXS and require one GET
per model file. The full-VAE run also loads real v0.1.99 bridge assets in an
isolated page and requires `LlamaUnsupportedException` naming `v0.1.100+`
and `web_setup --image`, with zero requests for `sd_webgpu_core.*`.

Hosted CI runners have no hardware WebGPU adapter, so only the model-free Chrome
unit tests run there. The result covers Chromium on Apple silicon; other
browsers and GPUs are unqualified.

## Chat app Web image generation

Needs the same Apple-silicon Chromium, Playwright and SDXS GGUF as
[Web image generation](#web-image-generation). Run
`dart run tool/testing/run_local_e2e.dart --scenario chat-app-web-image-generation --model-path /path/to/sdxs-512-tinySDdistilled_Q8_0.gguf --dry-run`
first, then omit `--dry-run`.

The scenario builds the chat app with `scripts/build_chat_app_web.sh --image`
(about 47 MB of additional assets from the npm package, verified against
`sha256sums.txt`), serves it cross-origin isolated
and drives the image screen in Chromium. `--model-path` is served in place of
the profile's Hugging Face URL. It checks that the tile offers **Downloads on
first use** without install or delete buttons, that **Generate** produces
`Seed N · 512×512 · … s · SDXS-512`, that a second image generates, and that
the SDXS file is requested once. The required `Web Chat Contract` job uses
the default build without the image assets. Production and PR preview builds
include the image assets. Image-model inference remains a local check.

## Web JS-backed model staging

Stage a checksum-verified Stories15M GGUF at
`build/web_js_backed_model_staging/model.gguf` and install Playwright Chromium.
Run
`dart run tool/testing/run_local_e2e.dart --scenario web-js-backed-model-staging --dry-run`
first, then omit `--dry-run`; the scenario fetches the pinned bridge assets
automatically.
The scenario compares omitted, enabled and disabled settings in direct and
worker runtimes, with both Wasm widths and a WebKit user-agent control. It
checks that the omitted setting enables staging on Chromium memory64 for a
reported GGUF size up to 4 GiB and on supported WebKit cores. It checks
unload and reload, and records generation output and runtime notes.
It also checks pre-download refusals for
old bridge, worker and core assets and for forced fetch-backed loading.

Use `--model-url` for a larger GGUF. Pair it with `--mmproj-url` for a
compatible projector. Record the SHA-256 of each staged file with the run.
Use `--backend webgpu` to require GPU offload. Record the browser and device,
execution mode, core, model bytes and the available JavaScript and Wasm
memory measurements. A WebKit user-agent override tests the default policy on
Chromium. CPU and software-adapter runs do not establish hardware qualification.

## Web memory64 staging ceiling

Install Playwright Chromium and run
`dart run tool/testing/run_local_e2e.dart --scenario web-memory64-staging-ceiling --dry-run`
first, then omit `--dry-run`. Set `LLAMADART_CHROMIUM_EXECUTABLE` to run a
specific Chromium build; record its version with the run. The scenario fetches
the pinned bridge assets and writes sparse split and single-file GGUFs under
`build/web_js_backed_model_staging/`. Each oversized GGUF holds a
4 GiB + 128 KiB tensor whose only nonzero weight sits in its last bytes, so
a short read changes the generated token. The files total about 10.3 GiB
apparent size. The largest case needs about 12 GiB of free memory, and the run
takes several minutes.
For each file and for direct and worker runtimes, it loads with a hint of
exactly 4 GiB (under-reporting the file), the accurate total size and
explicit staging, and requires the same output as a small control. It does not
cover hardware qualification or WebGPU offload. The driver removes the
GGUFs it generated when it finishes, including on errors.

## Web sampler controls

Stage the pinned bridge and v0.1.103 assets under
`build/web_sampler_controls/bridge/` and `build/web_sampler_controls/legacy/`.
Use the bridge module, worker, and threaded wasm32 loader and Wasm from each
release. Stage `llama-2-tiny-random.gguf` from
`aladar/llama-2-tiny-random-GGUF` with SHA-256
`81f226c62d28ed4a1a9b9fa080fcd9f0cc40e0f9d5680036583ff98fbcd035cb`.
Write `build/web_sampler_controls/config.json`:

```json
{"assets":"bridge/","legacyAssets":"legacy/","model":"llama-2-tiny-random.gguf"}
```

Run `dart run tool/testing/run_local_e2e.dart --scenario web-sampler-controls`.
On the pinned bridge, the test biases EOS to verify that `ignoreEos`
suppresses it in both execution modes.
It also verifies streamed logprobs against `scoreNextToken`, grammar steering,
stop trimming and recovery after cancellation, with typed refusals on older
assets and a mixed legacy core. A worker fixture fails after delivering text.
The interrupted stream reports the worker error, and the same engine must
complete the next request without an explicit reload.
The test checks visible sampler effects, token bans and DRY breakers, typed
argument and combination errors, and version-skew refusals through the public
engine. It also loads the older core behind the pinned facade and worker.
Each configuration runs in direct and worker modes on CPU Wasm.

## Web caller-held model files

Stage a small single-file GGUF (Stories15M), an ordered two-shard GGUF
fixture, and a matched GGUF vision model and projector (LFM2-VL-450M).
Under `build/web_caller_model_source/`, write `config.json` with the
following paths relative to that directory.

```json
{
  "model": "models/stories15M.gguf",
  "shards": ["models/shard1.gguf", "models/shard2.gguf"],
  "visionModel": "models/vision.gguf",
  "projector": "models/mmproj.gguf"
}
```

Run `dart run tool/testing/run_local_e2e.dart --scenario web-caller-model-source --dry-run`,
then omit `--dry-run`. The runner downloads and verifies the pinned bridge
and v0.1.105 worker assets. Chromium checks the actual caller readers, both
worker and direct CPU Wasm, a reversed shard list, projector capability,
greedy draft parity with a second Blob of the same model, and typed refusals
with the older worker.

## Web lazy grammar

Stage existing read-only weights under `build/web_lazy_grammar/models/` and write
`build/web_lazy_grammar/config.json`:

```json
{"assets":"bridge/","model":"models/stories15M.gguf"}
```

Run `dart run tool/testing/run_local_e2e.dart --scenario web-lazy-grammar --dry-run`
first, then omit `--dry-run`. The runner fetches pinned assets into `bridge/` and
uses `chrome-webgpu` for SharedArrayBuffer support. The suite loads CPU Wasm
(`gpuLayers: 0`) in direct and worker modes. Greedy output supplies a visible
prefix and unique two-token trigger; the constrained suffix must match the
requested grammar for word, pattern and pattern-full triggers. A scored token
checks token activation. Custom-root, missing-trigger, invalid-grammar and replay
rejection controls must preserve the runtime and subsequent plain output.

The runner also compiles an app-owned worker. It checks that the first model
load stores a cache entry and a fresh engine reuses it for both absolute and
worker-relative references to the staged model. A separate control forces six
fetch-backed loads of the full model URL on one threaded wasm32 core and
checks that each load uses the fetch backend and can tokenize.

The prompt-penalty control also runs wasm32 and memory64 in both direct and
worker modes, checking actual runtime metadata. It finds a decisive scored
prompt token, verifies unchanged ordinary grammar defaults, and verifies that
explicit prompt penalties change the pick without activating a prompt-matching
lazy trigger. Keep both memory64 assets beside the wasm32 files.

The thinking-budget control adds `"reasoningModel"` (Qwen3.5-0.8B Q4_K_M) and,
for the version-skew control, `"legacyAssets"` (an earlier bridge directory
without `thinkingBudgetPauseGrammar`, such as `v0.1.83`) to the config. Qwen3.5
`responseFormat` with a `ThinkingBudget` of 0, 1 and 16 tokens must still return
the schema's JSON in both modes, and the legacy assets must throw
`LlamaUnsupportedException` for a budget.

This qualifies the Web grammar plumbing on the selected weights, not hardware
WebGPU or LFM2 auto accuracy/enforcement (#1715). The latter still needs its
separate template contract and false-probe restriction.

## Safari and Firefox chat-app smoke

`web-real-model-smoke-safari` and `web-real-model-smoke-firefox` run
`chat-app-web-real-model-smoke --browser safari|firefox` through
`tool/testing/safari_webdriver.py`. The runner serves the repo with
`--coep require-corp`, because both browsers expose `SharedArrayBuffer` only to
cross-origin isolated pages. `--backend webgpu` adds `--backend-index 0
--gpu-layers 99 --expect-gpu-active true`, so a silent CPU fallback fails; the
default stays CPU Wasm. It requests 99 layers, but llamadart caps some models
(Qwen3.5-0.8B at 2 layers): use an uncapped model such as stories15M with
`--allow-any-response` to claim full offload. Run each with `--dry-run` first.

- Safari needs Settings > Developer > Allow Remote Automation and an unlocked
  screen; a hidden page fails before the model loads.
- Firefox runs the binary in `FIREFOX_EXECUTABLE` through the geckodriver in
  `GECKODRIVER` (default: `PATH`). geckodriver's script sandbox sees page
  objects through wrappers, so the helper installs its capture hooks and runs
  its page-state reads as page `<script>` elements. With Qwen3.5-0.8B Q4_K_M,
  Firefox 160 passed on Wasm CPU with bridge 0.1.85
  ([#1025](https://github.com/leehack/llamadart/issues/1025#issuecomment-6878095487)).
  Firefox 162.0.1 with geckodriver 0.37.1 passed with WebGPU active on macOS
  27.2.1 (Apple M4 Max), bridge 0.1.111, and the model's two-layer GPU cap
  ([#2010](https://github.com/leehack/llamadart/issues/2010)).
- Both cover plain chat only: no tool-call, speech or mmproj checks.
- The Dart web scenarios (`web-lazy-grammar`, `web-webgpu-generation` and the
  other `dart test -p chrome*` scenarios) reject `--browser safari|firefox`:
  `package:test` pages are never cross-origin isolated.

## Safari model and projector cache reload

`web-safari-cache-warm-reload` checks a matching pair of single-file GGUFs.
The runner fetches and verifies the pinned bridge and serves both GGUFs
from the probe origin. It counts GETs (including range requests) and disables
the HTTP cache. The browser prefetches both files through the bridge, reloads
the page and checks both cache entries before loading the pair through
`LlamaEngine.setModel` in direct and worker modes.

With an unlocked macOS session and **Safari > Develop > Allow Remote
Automation** enabled, run:

```bash
dart run tool/testing/run_local_e2e.dart --scenario web-safari-cache-warm-reload \
  --model-path model.gguf --mmproj-path mmproj.gguf --backend cpu --dry-run
dart run tool/testing/run_local_e2e.dart --scenario web-safari-cache-warm-reload \
  --model-path model.gguf --mmproj-path mmproj.gguf --backend cpu
```

Alternatively, pass public `--model-url` and `--mmproj-url`. The runner stages
the files locally so that all browser GETs still reach its counting server.
Run `--backend webgpu` separately on a device with a WebGPU adapter. This run
requires active WebGPU in both modes and records the actual GPU layer count.

For physical iOS Safari, bind the server to a LAN address. Use a certificate
trusted by the device and valid for the address in the URL.

```bash
dart run tool/testing/run_local_e2e.dart --scenario web-safari-cache-warm-reload \
  --model-path model.gguf --mmproj-path mmproj.gguf --backend cpu \
  --serve-only --host 192.0.2.1 --tls-cert cert.pem --tls-key key.pem
```

Replace the example address with the host's LAN address. Open the printed
probe URL in Safari on the device, enter the exact device model, iOS version
and Safari version, and tap **Run cache reload**. The page reloads and runs
both warm modes automatically. The runner prints and saves a JSON receipt
under `build/web_safari_cache_warm_reload/`. A passing receipt records cold
GETs for both files, zero warm GETs for each file in each mode, a loaded
projector with vision or audio support, and the device, browser, backend,
bridge manifest and model SHA-256s. CPU Wasm evidence qualifies the CPU path.

## Web WebGPU generation

`web-webgpu-generation` loads one GGUF at `gpuLayers: 99` and at `gpuLayers: 0`
through the pinned bridge in direct and worker runtimes, and requires the first
eight greedy tokens to match with no replacement characters. Later divergence is
printed as `WEBGPU_GENERATION_MATCH`, not failed. Both CPU Wasm runs also
tokenize 1.1 MB of text and verify that the same model can still tokenize
and generate afterward. Use a small model that
llamadart does not cap on WebGPU (not Qwen3.5-0.8B). Stage
`build/webgpu_generation_e2e/config.json`:

```json
{"assets":"bridge/","model":"models/stories15M.gguf"}
```

Copy the model beside it; the runner fetches the pinned assets into `bridge/`
and uses `chrome-webgpu`. Without a WebGPU adapter the suite fails.

## Web BOS/EOS prompt tokens

`web-bos-eos-prompt-tokens` ([#1989](https://github.com/leehack/llamadart/issues/1989))
checks that the pinned bridge reports the model's `tokenizer.ggml.bos_token`
and `tokenizer.ggml.eos_token` text and that a chat-template prompt tokenizes to
the ids an unmodified `llama-server` returns
(`test/fixtures/bos_eos_prompt_tokens_upstream.json`), in direct and worker
runtimes on CPU Wasm. The same fixture backs the native
`gguf_bos_eos_prompt_tokens_e2e_test.dart`. Older bridge assets omit the
metadata, so this scenario fails on them. Stage
`build/web_bos_eos_prompt_tokens/config.json`:

```json
{"assets":"bridge/","models":["models/LFM2-VL-450M-Q4_0.gguf","models/gemma-3-1b-it-Q4_K_M.gguf"]}
```

Copy the models beside it. Each must be a fixture model whose SHA-256 matches
(OLMoE and TranslateGemma exceed what the Wasm core loads comfortably). The
runner fetches the pinned assets into `bridge/` and uses `chrome-webgpu`.

## Web LFM3-Audio chat

The local-only `web-lfm3-audio-chat` scenario first records the native
llama.cpp CPU reference, then tests each Chrome route with the same encoded
WAV via `LlamaAudioContent(bytes: ...)`. It tests repeat requests, cancellation
after partial text and subsequent reuse, malformed WAV, Web audio tool-result
refusal, a missing projector, a grammar-constrained text-only follow-up,
and disposal. The runner
checks the model and projector bytes before starting.

Stage these files in `build/web_lfm3_audio/` from [Liquid AI revision
`02355c1a`](https://huggingface.co/LiquidAI/LFM3-Audio-2B-GGUF/tree/02355c1a141e464a064f2ab2c276638dbcb7f38a),
under the [LFM Open License v1.0](https://huggingface.co/LiquidAI/LFM3-Audio-2B-GGUF/blob/02355c1a141e464a064f2ab2c276638dbcb7f38a/LICENSE).
The model contains the LFM3 chat template and GPT-2 BPE tokenizer with the
`lfm2` pre-tokenizer. Its template supplies `<|startoftext|>` because the
vocabulary does not add a BOS automatically.

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `LFM3-Audio-2B-Q4_K_M.gguf` | 1,099,626,016 | `9a773289bd321ed879cd3a76545f6aca506e403851a45fb315420aee45625be2` |
| `mmproj-LFM3-Audio-2B-Q8_0.gguf` | 303,811,840 | `2b6648b1fd48af16aa0877b0592b144d15070783673e038a379fdbc51d40e365` |

Generate `fixture.wav` with the words below, or record the same sentence.
The macOS receipt used the locally generated Samantha voice at 155 words per
minute. The file was 2.264 seconds of mono 16 kHz PCM16.

```sh
say -v Samantha -r 155 -o build/web_lfm3_audio/fixture.aiff \
  'The red bicycle is beside the blue door.'
ffmpeg -i build/web_lfm3_audio/fixture.aiff -map_metadata -1 \
  -ac 1 -ar 16000 -c:a pcm_s16le build/web_lfm3_audio/fixture.wav

dart run tool/testing/run_local_e2e.dart --scenario web-lfm3-audio-chat --dry-run
dart run tool/testing/run_local_e2e.dart --scenario web-lfm3-audio-chat
```

The Chrome lane requests a real WebGPU adapter. It fails if an offload,
worker or memory64 route falls back, so a passing CPU route cannot qualify GPU.
Use the pinned Flutter SDK and the local Chrome installation. The
[qualification receipt](web_lfm3_audio_qualification.md) records the tested
bridge revision and per-route measurements.

## Web image tool results

`web-tool-result-image` checks a red and a blue image in existing tool
history and through `ChatSession.sendWithTools`. It checks direct and worker
execution, WebGPU and CPU Wasm, and wasm32 and memory64. The v0.1.74 control
loads the vision projector and requires typed refusal before any completion.

Stage `Qwen3-VL-2B-Instruct-Q8_0.gguf` and
`mmproj-Qwen3-VL-2B-Instruct-Q8_0.gguf` under
`build/web_tool_result_image/models/`. The runner checks both against the
size and SHA-256 in `packages/llamadart_validation/assets/profiles/qwen3vl-gguf-cpu.json`
before fetching the pinned and legacy bridge assets. It uses
`chrome-webgpu`; WebGPU rows require a working adapter. On macOS, a
`CHROME_EXECUTABLE` wrapper can pass `--use-angle=metal` to Chrome.

```bash
dart run tool/testing/run_local_e2e.dart --list
dart run tool/testing/run_local_e2e.dart --scenario web-tool-result-image --dry-run
dart run tool/testing/run_local_e2e.dart --scenario web-tool-result-image
```

The suite checks actual runtime placement and logs the assets, model, browser,
answers and media limits. The wasm32 rows use JavaScript-backed staging for the
1.83 GB model and 445 MB projector. The CPU Wasm rows select CPU explicitly
with zero GPU layers and use its thread-dependent cap. WebGPU uses the pinned
bridge's 256-token cap. A fallback to another runtime or memory mode fails the
requested matrix row.

## Web tool-choice grammar

`web-tool-choice-grammar` ([#1673](https://github.com/leehack/llamadart/issues/1673))
proves that `ToolChoice` reaches and shapes the bridge on LFM2.5 with real
weights. Stage the existing read-only model under
`build/web_tool_choice_grammar/models/` and write
`build/web_tool_choice_grammar/config.json`:

```json
{"assets":"bridge/","legacyAssets":"bridge_legacy/","model":"models/LFM2.5-1.2B-Instruct-Q4_K_M.gguf"}
```

The model must match the pinned LFM2.5 Q4_K_M digest (`b1b3de11...`). Run `dart run tool/testing/run_local_e2e.dart --scenario
web-tool-choice-grammar --dry-run` first, then omit `--dry-run`. The runner
fetches the pinned assets into `bridge/` and `v0.1.81` into `bridge_legacy/`,
then runs the suite on `chrome-webgpu` with CPU Wasm (`gpuLayers: 0`).

Routes: a bridge factory in direct and worker mode, and the default
`LlamaEngine(LlamaBackend())`. Every route runs these cases:

| Case | Proves |
| --- | --- |
| text, no tools | no grammar reaches the bridge |
| `none`, tool prompt | no call, no grammar |
| `required`, no-call prompt | a parsed `get_weather` call, plus a causal control: stripping the grammar in transit yields no call |
| `required`, Paris | the parsed `city` is `Paris` |
| `required`, `maxTokens: 6` | `length` finish, no parsed call, no end marker |
| `required`, forced malformed call | no parsed call |
| `auto`: tool prompt, text prompt, tool-result follow-up | a call, plain text, and a text reply |

The `v0.1.81` group expects the typed `LlamaUnsupportedException` for `auto` with
zero bridge calls, and `required` still enforcing with its own control.

Assertions use parsed calls and the loose raw shape (the `<|tool_call_start|>`
marker and the tool name), never grammar text, because the LFM2 grammar text
changes with the template contract. Each route prints one
`WEB_TOOL_CHOICE_RECEIPT` JSON line with the asset tag, bridge commit, bridge
JS SHA-256, the SHA-256 of the Wasm core the route used (`wasm32` or `wasm64`;
both cores are verified against `manifest.json`), model SHA-256, execution mode, core variant, browser and
per-case results.

A case that cannot prove its claim fails with `NOT_RUN: <reason>`, so the
scenario exits non-zero: a missing config or model, a model digest differing
from the pin, a bridge file whose digest differs from `manifest.json`, a worker
request that fell back to the main thread, a control that errored or produced
no output, and a control where the model called the tool even without the
grammar.

The chat-app side is `chat-app-web-tool-penalty-smoke`: it asks for the weather
in Paris and requires `--expect-tool-call getWeather`, `--expect-tool-argument
city=Paris` and `--expect-tool-result thunderstorms` (the app's simulated
result must reach a later completion prompt), so a plain-text reply fails. It
conflicts with `--allow-any-response`. Run it with Qwen3.5-0.8B.

This is CPU Wasm on the staged weights: no GPU claim, and no accuracy claim
beyond the fixed prompts.

### Web state bytes

```sh
dart run tool/testing/run_local_e2e.dart --scenario web-state-bytes-reload \
  --model-path models/stories15M.gguf
```

The smoke checks the pinned bridge in direct and worker CPU Wasm. It reloads
the page between save and restore, checks IndexedDB and OPFS separately, and
requires matching continuation and restored prefix reuse. It also checks
volatile WASMFS loss, truncated rejection, identity changes and an old facade.

### Sampling selectors

Run `image-sampling-selectors` with one pinned checkpoint at a time and
`LLAMADART_IMAGE_SELECTOR_CLI` pointing to the patched upstream `sd-cli`.
The macOS arm64 row checks CPU and Metal RGB parity, selector effect and
SD Turbo AYS refusal followed by a valid generation. See the
[checkpoint hashes and commands](image_sampling_selectors.md).

### Custom sigma schedules

Run `image-custom-sigmas` with one pinned checkpoint at a time and
`LLAMADART_IMAGE_CUSTOM_SIGMAS_CLI` pointing to the patched upstream `sd-cli`.
The macOS arm64 run checks CPU and Metal RGB parity, schedule effect,
progress, cancellation and reuse. See [qualification](image_custom_sigmas.md).

### Sampling previews

Run `image-sampling-previews` with the two local checkpoints as shown in
[Sampling preview qualification](./image_sampling_previews.md). This checks
final RGB parity and cancellation on the loaded devices. On macOS arm64, set
`LLAMADART_TAESD` to a local TAESD file to include SD Turbo with that decoder.
Set `LLAMADART_IMAGE_PREVIEW_PAIRS=20` to collect paired cost measurements.
