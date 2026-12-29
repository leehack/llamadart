# Cross-platform validation runbook

The first implementation supplies the quick core, shared reports, portable
builds, and explicit Firebase/GCE orchestration. It uses the current checkout's
runtime pins. It does not replace the release matrix, qualify unrun platforms,
or schedule paid work. The broader [validation plan](cross_platform_validation_plan.md)
retains the later feature and device milestones.

The Developer Device Platform (DDP, `gcloud alpha device-run`) is the primary
physical Android/iOS qualification route, through the `ddp-android` and
`ddp-ios` targets of the [remote runner](#developer-device-platform-setup-submission-and-collection).
Firebase Test Lab is the legacy route: it is deprecated, shuts down on
2027-09-30, and its iOS catalog is down to two models. The personal
Pixel and iPad are optional debugging devices; the Mac remains the local build,
iOS signing and desktop/browser test host. The Android NPU profiles stage a
verified model sidecar in app-private storage and record terminal placement
through the public API. A DDP Pixel 11 Pro qualified the Tensor G6 harness on
LiteRT-LM `0.20.1-5`. The remaining public-API runs are listed under
[NPU input preparation](#npu-input-preparation).

## Current readiness

The quick diagnostic core is usable; the full platform/release suite is incomplete.
Model-backed Mac, browser and Firebase runs have exposed actual product failures,
and the reports retain failed assertions alongside useful timing and device evidence.
Catalog 4 added the critical feature packs, and the 2026-12-07 desktop and
Android runs recorded below ran at current pins. Merged
[PR #515](https://github.com/leehack/llamadart/pull/515) builds Linux x64,
Windows x64 and macOS arm64 desktop bundles plus Android, Web and iOS inputs;
build success and extracted CLI startup are not model execution or complete
device qualification. Native GGUF Unicode corruption was fixed in merged
[PR #516](https://github.com/leehack/llamadart/pull/516). Earlier failed
journals remain historical evidence; reruns must identify the fixed source
commit. Remaining work is tracked per issue in the
[validation plan](cross_platform_validation_plan.md#13-remaining-work).

| Area | Current evidence | Remaining qualification |
| --- | --- | --- |
| Quick public API core | Load, Unicode round-trip, raw/chat, history, cancellation/recovery, reload, token bound and short TPS sampling | Catalog 4 adds separate Unicode generation; catalog 5 adds early cancel, GGUF restart/overlap and invalid grammar; retain model/backend failures |
| Report integrity | Canonical profile-derived cases/configuration/proof requirements; missing, contradictory, duplicate and interrupted records fail closed | Paired native/public/reference aggregation and optional trend views |
| Portable apps | Local macOS bundle and Android/iOS/Web paths exercised | Refresh exact-head CI and real portable execution evidence; primary-model/device qualification and iOS signing remain separate |
| Cloud lifecycle | Firebase lifecycle exercised; Linux/Windows bootstrap runs collected and resources deleted; provider failure controls tested locally | Bootstrap execution is not end-to-end qualification of the maintained GCE adapter and custom image |
| Accelerators | GGUF native-log proof, Tensor G6 NPU placement harness and Android LiteRT GPU per-load delegate-initialization evidence | Public-API NPU runs for Tensor G5, SM8650 and MT6989, remaining device rotation, LiteRT GPU per-request execution and iOS/desktop/Web LiteRT GPU proof |
| Critical feature packs | Catalog 4 executes Unicode generation, thinking on/off, tool choice/result roundtrips, stop markers, unloaded-engine guards and batching/lifecycle controls; native embeddings have a separate locked pack; catalog 8 adds the structured-output pack | Exact-model/device feature qualification, thinking budgets, tool-bearing batching, broader guards, multimodal and speech qualification |

Do not weaken semantic predicates to obtain a green run. The Gemma original-model
control below passes the strict history predicate; the LiteRT results remain failed.
Three benchmark samples support diagnosis, not a performance regression threshold
or a device ranking. First qualify the portable build workflow, then expand the
critical feature packs with representative locked models before broadening devices.

## LiteRT-LM GPU qualification history

Linux x64 and Windows x64 keep CPU for automatic LiteRT-LM selection; explicit
GPU uses the LiteRT-LM GPU backend, not CUDA.

- Desktop, `v0.17.0-5`: passed on NVIDIA L4 with Qwen3 0.6B (repaired
  tokenizer) and Gemma 4 E2B, on CPU and GPU. Windows used Direct3D 12 with
  driver 582.53; Linux used Vulkan with driver 580.173.02. Checks covered text
  answers, cancellation and reuse without runtime library search-path
  workarounds. This does not establish support for every GPU, driver or model.
  Linux arm64 remains CPU-only.
- Windows x64 GPU, `v0.17.0-5` vs `v0.17.0-6`: `v0.17.0-6` bundles `dxil.dll`
  and `dxcompiler.dll`, which Dawn's D3D12 backend loads at GPU engine
  creation. The published `v0.17.0-5` Windows archive omits them and fails GPU
  engine creation on a clean host. `v0.17.0-6` passed on NVIDIA L4 (driver
  582.53) with Qwen3 0.6B and Gemma 4 E2B: GPU answers matched CPU, and
  cancellation and reuse passed with the runtime directory off `PATH`.
- Linux x64 GPU, `v0.17.0-6`, Mesa llvmpipe only (`Selected adapter: llvmpipe
  ... adapterType=CPU / Software`): loads and answers the first prompts, then
  segfaults in `libvulkan_lvp.so`
  ([#572](https://github.com/leehack/llamadart/issues/572)).
- Pixel 9 Pro: the `v0.17.0-3` Android Dawn correction targets the Mali/Vulkan
  device-loss regression seen with Qwen3 0.6B and Gemma 4 E2B. Qwen3.5 0.8B
  int8 GPU initialization ran out of memory on those Vulkan builds. The
  December 7 OpenCL run with `v0.20.1-2` also aborted in Scudo on API 35.
  Native `v0.20.1-3` refuses this exact model before GPU engine creation
  ([#2946](https://github.com/leehack/llamadart/issues/2946),
  [upstream report](https://github.com/google-ai-edge/LiteRT-LM/issues/4178#issuecomment-7498182879)).
  `v0.18.0` keeps that Dawn build: in the owner's candidate
  runs, upstream's `v0.18` Dawn lost the Vulkan device during Qwen3 0.6B
  inference on a Pixel 9 Pro (API 35, Mali-G715), and Qwen3 0.6B and Gemma 4
  E2B passed with the kept one
  ([owner record](https://github.com/leehack/litert-lm-native/blob/v0.18.0/docs/android_gpu_qualification.md)).
  llamadart at this pin passed both models on that GPU with no Dawn
  validation error ([2026-10-08 runs](#litert-lm-v0180-device-and-gpu-host-runs-2026-10-08)).
- Galaxy S24 (Adreno 750, WebGPU over Vulkan): Qwen3 0.6B cannot run on this
  GPU. One of its weight buffers is 155582464 bytes and the adapter's storage
  buffer binding limit is 134217728 (128 MiB). CPU on the same device is
  correct. `ComputeDevice.auto` selects the GPU for LiteRT-LM on Android, so
  the default load of this model on this GPU is affected. From 0.17.0,
  `auto` retries a GPU engine that fails to start on the CPU and logs a
  warning ([#1034](https://github.com/leehack/llamadart/issues/1034)), which
  covers the `v0.18.0` failure below but not the earlier wrong-text runtimes;
  `ComputeDevice.cpu` skips the GPU attempt
  ([#553](https://github.com/leehack/llamadart/issues/553),
  [litert-lm-native#51](https://github.com/leehack/litert-lm-native/issues/51),
  upstream
  [LiteRT-LM#3866](https://github.com/google-ai-edge/LiteRT-LM/issues/3866)).
  - `v0.17.0-6` through `v0.17.0-8`: Dawn logs `Binding size (155582464) ...
    is larger than the maximum storage buffer binding size (134217728)`, the
    engine is created anyway, and generation returns wrong text (one token
    repeated up to the output limit in the `v0.17.0-8` run).
  - `v0.18.0`: GPU engine creation fails on the same buffer, with the same
    Dawn line, in the owner's Test Lab run of the `v0.18` candidate
    ([owner record](https://github.com/leehack/litert-lm-native/blob/v0.18.0/docs/android_gpu_qualification.md))
    and with llamadart at this pin on the device
    ([2026-10-08 runs](#litert-lm-v0180-device-and-gpu-host-runs-2026-10-08)).
    The model load returns, because llamadart creates the engine at first use,
    and every later case throws: `LlamaUnsupportedException` when
    `ComputeDevice.gpu` was requested, and, before 0.17.0,
    `LlamaModelException` under `auto`. The run ends normally, with no crash
    or process death in logcat.
    `test/integration/backends/litert_lm/engine_create_failure_test.dart`
    pins the `gpu` failure and the 0.17.0 `auto` CPU retry with a runtime
    client that returns no engine. Qwen3 0.6B on the
    CPU and Gemma 4 E2B on this GPU pass on the same device.
  - `v0.19.1-2`: the runtime refuses the GPU engine for this exact model
    file on this driver with `FAILED_PRECONDITION` ("Android GPU safety
    restriction ... Use CPU"), and `auto` retries it on the CPU
    ([2026-11-10 run](#litert-lm-auto-cpu-retry-on-galaxy-s24-2026-11-10)).
  - The runtime keeps its own Android Dawn build: upstream's `v0.17`
    `libwebgpu_dawn.so` is reported to crash in the Qualcomm shader compiler
    on this device
    ([LiteRT-LM#3867](https://github.com/google-ai-edge/LiteRT-LM/issues/3867)),
    and replacing Dawn alone does not change the `v0.18` result.
- Galaxy S24, GPU engine reloads: with `v0.17.0-6` and `v0.17.0-7`, deleting
  a GPU engine kept its graphics memory (`v0.17.0-7`: `dumpsys meminfo`
  Graphics 55 MB before the first engine, 2058 MB after its delete) and lmkd
  killed the app during the second or third engine. `v0.17.0-8` records the WebGPU destroy callback when OpenCL cannot
  load: with its android-arm64 `libLiteRtLm.so`, Graphics returned to 55 MB
  after each of four Qwen3 0.6B GPU engine deletes and open descriptors did
  not grow ([litert-lm-native#59](https://github.com/leehack/litert-lm-native/issues/59),
  [litert-lm-native#67](https://github.com/leehack/litert-lm-native/pull/67)).
  Measured with the `chat-app-litert-reload-memory` scenario under Test Lab
  instrumentation. No other Android GPU, Mali included, and no Android x64
  device has run it. Upstream `v0.18` has the same ordering fix, so `v0.18.0`
  builds without the owner patch; the Qwen3 0.6B row cannot be repeated on
  this device with `v0.18.0`, which creates no GPU engine for that model.
- ARM64 iOS simulator, `v0.17.0-2`: Qwen3 and Qwen3.5 CPU/GPU tests passed;
  Gemma 4 E2B GPU hit a Metal texture-binding limit also present in the
  previous runtime. Simulator evidence does not establish physical iOS GPU
  coverage.

These rows are not claims that every model works on every backend.

## Source and generated artifacts

- `packages/llamadart_validation/`: private Dart suite, locked profiles, desktop
  runner/reporter, JSONL validation and JSON/JUnit/CSV/HTML rendering.
- `example/chat_app/lib/validation_main.dart`: interactive QA app. Run with
  `flutter run -t lib/validation_main.dart` from `example/chat_app`. It lists
  every bundled profile except `npu-*`; an NPU build lists only its own.
- `example/chat_app/integration_test/validation_test.dart`: unattended entrypoint;
  Android instrumentation and iOS XCTest invoke the same controller.
- `tool/testing/validation.dart`: build, local, report, npu-preflight, plan, run, status, collect,
  reconcile, cleanup. Provider helpers live beside it under `tool/testing/validation/`.
- `.github/workflows/validation_bundles.yml`: build-only workflow on relevant PR
  changes and `main` pushes (tiny CPU profile) or explicit manual selection.
  PRs defer Windows and macOS desktop builds and the Android build to `main`
  unless they change those builds' inputs (`doc/ci_selection.md`). No cloud
  credentials, model runs, VM creation or Firebase submission in CI.
  Desktop jobs extract the transport archive outside the checkout and verify
  command startup and bundled profile discovery without loading a model.
- `.dart_tool/validation/`: ignored local models, bundles and journals. Do not
  commit weights, signing files, account configs, results or credentials.

Use Flutter **3.47.1**, its Dart executable, and Python 3.10+ (Windows: `python`,
other hosts: `python3`). On macOS, Python before 3.13 has no `os.waitid`, so the
command host cannot hold a finished child unreaped while it retires the child's
process group and falls back to signalling that group directly. Android uses the
installed Android SDK/JDK; XCTest needs Xcode, configured local signing and the
owned Mac. gcloud is needed only for provider operations. Normal chat-app behavior is unchanged.
The `local` command records source/runtime pins for diagnostics. Desktop JIT and
Flutter desktop runs cannot qualify without verified portable payload evidence;
use the built CLI bundle for desktop qualification. Plain `flutter run` without
the builder's identity defines also remains diagnostic. Dirty builds retain all
assertion results and metrics; qualification requires clean committed source,
known runtime identities, and verified model hash/size evidence matching the lock.

Desktop launch verifies the bundle inventory, runtime files and environment,
rejects runtime overrides and unlisted loader sidecars, then anchors native cache
discovery to the bundle directory. Caller model/cache/output paths retain their
original meaning. `runtime_payload_verified` and `runtime_bundle_sha256` record
this check separately from accelerator placement. The builder rejects local pub
overrides; explicit native library overrides are rejected by the public adapter.
Dart tooling's JIT library search paths remain usable only for diagnostics.
This is payload integrity verification, not code signing or a signature over an
untrusted producer's report.

## Quick model profiles and cases

| Profiles | Locked fixture | Use |
| --- | --- | --- |
| `tiny-gguf-{cpu,metal,vulkan,cuda}` | stories15M, 98,357,920 bytes | Packaging, native loading, lifecycle; throughput is a tiny-model diagnostic |
| `tiny-gguf-lifecycle` | Same stories15M lock / CPU | Quick core plus the second dispose/load/generate cycle |
| `tiny-gguf-batching` | Same stories15M lock / CPU | Quick core plus C11 default/adjusted/default batching parity |
| `chat-gguf-{cpu,metal,vulkan,cuda,webgpu}` | Qwen3.5 0.8B Q4_0, 563,036,064 bytes | GGUF chat, history, instruction and C07 tool checks |
| `chat-litert-{cpu,gpu}` | Qwen3 0.6B LiteRT-LM, 614,236,160 bytes | Native LiteRT public path; explicit GPU proof remains incomplete |
| `gemma3-litert-cpu` | Gemma3 1B IT q4 LiteRT-LM, 584,417,280 bytes | CPU semantic counterpart to the S24 NPU fixture; gated, supply a local authorized model |
| `decision-gguf-{cpu,metal,vulkan,cuda,webgpu}` | Laya ModernBERT F16, 791,461,088 bytes (`webgpu`: Q8_0, 421,407,968 bytes), plus head, 106,052,840 bytes | `DecisionEngine` parity with Laya 0.3.5; see [Decision profiles](#decision-profiles) |

`qwen35-litert-{cpu,gpu}` override the `C06.history` secret with `7391`: Qwen3.5
0.8B shortens a word-plus-digits code such as `cedar17` to `17` when told to
reply with only the code, unless a repetition penalty that covers the prompt
pushes it off the digits. llama.cpp's covers it and native LiteRT-LM's never
does, so the GGUF reference with `penalty: 1.0` gives the same `17`; `7391` is
returned by the reference and by LiteRT CPU and GPU
([#2897](https://github.com/leehack/llamadart/issues/2897)).

Full revisions and SHA256 values live in profile JSON. The instruction GGUF is
[ggml-org's Q4_0 artifact](https://huggingface.co/ggml-org/Qwen3.5-0.8B-GGUF/blob/8fea620810c4afa23dd6443f999a48574c1611a3/Qwen3.5-0.8B-Q4_0.gguf),
so its results are a distinct cohort from the Q4_K_M candidate in the original plan.
Native LiteRT profiles cannot qualify LiteRT Web; a Web profile must be locked
for it, such as `chat-litert-web-cpu` (see
[Catalog 28](#catalog-28-web-history-tool-and-tool-result-media-profiles)). The
app reports this explicitly before downloading a native LiteRT fixture in Web.

The Gemma CPU profile uses the same pinned model repository revision as the NPU
profile, with a distinct CPU artifact hash and conversion. It aligns context
1280, four threads, 32 output tokens and thinking enabled. CPU uses the requested
greedy sampler; NPU uses unknown compiled defaults. These are semantic controls,
not an identical-artifact speed comparison. The CPU profile adds the same four
strict history variants as the native NPU diagnostic, producing 17 cases:
canonical, the original literal-system representation, no system and a combined
user prompt. `enable_thinking` is an explicit boolean profile override;
`history_controls` opts LiteRT CPU chat profiles into the extra diagnostic cases.
Other core profiles retain their original inventory and settings.

```bash
dart run tool/testing/validation.dart local --profile gemma3-litert-cpu \
  --model /path/to/gemma3-1b-it-int4.litertlm \
  --out .dart_tool/validation/runs/gemma-cpu-control-1
```

Use fresh output directories for repetitions. The CPU artifact has native context
capacity 4096 but is loaded with the matched 1280 limit. A Mac result is a desktop
semantic control; it does not fill the separate S24 CPU device obligation.
The builder rejects this gated profile for mobile/Web, and remote submission
rejects it before spending quota. Desktop bundles remain usable with `--model`;
private mobile model transfer must be implemented before enabling that lane.

The quick inventory is C01 load/diagnostics, C02 Unicode tokenize/detokenize,
C03 raw generation, C04 hello/arithmetic and C06 multi-turn history for chat
fixtures, C08 cancellation/control/recovery and early cancel, C09 dispose/new
engine/reload, C10 one-token limit, C12 missing-model rejection/recovery, and
B01 one warmup plus three measured generations. GGUF profiles also run C08
restart/overlap and C12 invalid grammar
([catalog 5](#catalog-5-cancellation-grammar-and-tool-cases)). Independent
assertion failures do not suppress later metrics; load failure or timeout
prevents unsafe later inference.

Sampling is temperature 0, seed 1, top-k 40, top-p .9, repeat penalty 1.1,
context 1024, four threads, 32 generated tokens, thinking disabled, prompt reuse
disabled. Case overrides (one-token limit and 256-token cancellation) are recorded.
C08 compares the same prompt against an uncancelled control; the pinned WASM
delegate's explicit cancellation AbortError is also recorded as interruption evidence. Merely calling cancel
is not a pass; missing interruption evidence is NOT_RUN. Case timeouts are 60s;
disposal has a 10s bound (a LiteRT GPU profile may override it) and unresolved work cannot report successful cleanup.
A LiteRT CPU or GPU profile may set `engine_create_case_timeout_ms`
(60000 to 300000), which replaces the 60s bound only for the cases that include an engine create:
the first case executed after C01.load (LiteRT defers creation to first use) and
C09.reload, C09.reload.second, C12.guards and C12.recovery. A timeout there still
records `case_timeout` with the applied `timeout_ms`. `qwen35-litert-gpu` sets
it to 300000: on macOS arm64 (M4 Max, LiteRT-LM 0.17.0-6) those cases took
48.7 to 51.9 s, about 32 s of it WebGPU shader initialization for the one engine
create (#521), but on Linux x64 g2-standard-4 with an L4 (2 cores, LiteRT-LM
0.20.1, driver 580.196.07) one engine create took 122.8 to 132.4 s (164.5 s with
both cores busy), because the ML Drift kernel compile runs on one CPU thread and
the program cache is not read back
([#552](https://github.com/leehack/llamadart/issues/552)). 300 s is 2.3 times
the slowest uncontended create
([#2895](https://github.com/leehack/llamadart/issues/2895)).
`qwen35-litert-cpu` sets it to 180000: on Linux arm64 t2a-standard-8
(Neoverse-N1, LiteRT-LM 0.18.1-2) those cases took 75.4 to 80.5 s over eight runs
with cold and warm page cache, against 21.2 to 22.9 s on c4a-standard-8, so 180 s
is 2.2 times the slowest (#760). On t2a, `gemma4-litert-cpu` engine creates took
at most 20.8 s and the first `chat-litert-cpu` one 2.6 s, so both keep 60 s; the
gated `gemma3-litert-cpu` was not measured.
The field is part of the profile hash.
A LiteRT GPU profile may set `cleanup_timeout_ms` (10000 to 60000), which
replaces the 10s disposal bound; the `cleanup` event records `elapsed_ms` (and
`timeout_ms` on a timeout). `qwen35-litert-gpu` sets it to 30000: its 12 compiled
ML Drift inference contexts take 9.28 to 10.77 s to delete on Windows D3D12 (L4)
and 10.73 to 10.88 s on Galaxy S24 OpenCL, against 0.2 to 2.1 s for the other
LiteRT GPU profiles, so 30 s is 2.8 times the slowest
([#2942](https://github.com/leehack/llamadart/issues/2942)).
A LiteRT CPU or GGUF Vulkan profile may also set `inflight_case_timeout_ms` (60000 to 180000)
for the cases that run the uncancelled 256-token control (`C08.cancel` and
`C08.overlap`, found from the case catalog's `inflight` fixture); every other
case keeps its bound, and a case in both groups gets the longer one.
`chat-litert-cpu` and its Unicode twin set 120000: on Linux x64 g2-standard-4 (2
cores, LiteRT-LM 0.20.1) Qwen3 0.6B decodes at 5.7 to 6.0 tok/s, the control takes
44.6 to 46.4 s and `C08.overlap` 58.96 s to just over 60 s, so 120 s is 2.0 times
the slowest complete case ([#2896](https://github.com/leehack/llamadart/issues/2896)).
`gemma4-gguf-vulkan` sets 180000. On Pixel 9 Pro (`caiman-35`), Mali-G715 Vulkan
decoded Gemma 4 E2B at 3.99–5.66 tokens/s. The measured throughput and prompt
timings put the estimated case durations at 63–69 s for `C08.cancel` and
65–75 s for `C08.overlap` ([#2939](https://github.com/leehack/llamadart/issues/2939)).
The field is part of the profile hash.
On `C08.cancel` timeout the journal records `cancel_control`, `cancel_inflight`
or `cancel_recovery` and retains timings from any completed stages.
Native Flutter model acquisition has a ten-minute deadline within the
18-minute integration test and 20-minute Test Lab execution limits. CLI downloads
retain their five-minute default. Download deadline failures report received and
expected bytes, remove partial weights and never become inference/TPS samples.

Prompts, regex expectations, exact output/thinking, ordered terminal case IDs,
configuration hashes, model hashes, source/runtime pins and environment all appear
in the journal. The raw tiny fixture does not claim chat capability.

### Decision profiles

`decision-gguf-{cpu,metal,vulkan,cuda}` lock the `fr0stbit3/laya-gguf`
`laya-F16.gguf` encoder and `decision-gguf-webgpu` its `laya-Q8_0.gguf`, both
model kind `decision`, and, under `decision.head`, the `laya-head.safetensors`
head. An optional `decision.config` lock takes the
same fields for heads without embedded config. They load with context 512 and
four threads, run `C01.load`, then:

| Case | Public API | Passes when |
| --- | --- | --- |
| `D01.head` | `DecisionEngine.capabilitiesFor`, `DecisionEngine.attach` | Supported; head device `CPU` for the CPU profile, otherwise not `CPU` and the backend name contains the profile backend |
| `D02.tokenizer` | `LlamaEngine.tokenize(addSpecial: false)` | Exact ids for all 97 reference texts |
| `D03.logits` | `LlamaEngineBackendHooks.loadDecisionHeadBackend`, `runDecisionBackend` (`package:llamadart/backend.dart`) | The 24 reference sequences, run in one call, give every marker logit within 0.25 |
| `D04.answers` | `systemOne`, one call per reference case (15 calls, 24 questions) | Answers match, as below |
| `D05.batch` | `systemOneBatch` with the 15 requests | Answers match, as below |
| `D06.reload` | `dispose`, `attach`, `unloadModel`, `setModel`, `attach` | `LlamaStateException` after the dispose and after the unload; the first case's answers match after each reload |
| `D07.guards` | `attach` with a missing head, `systemOne` with U+0000 in the state | `LlamaModelException`, `LlamaDecisionException`, then the first case's answers match |

Answers match when the type, probability key order, model `laya-rl-agent`
and `usage.input_tokens` are exact; confidence, act probability, each
probability and noul are within 0.05; the score is within 0.1; and the choice
is the reference's unless the reference top-2 gap is within 0.05. These are the
`decision-model-smoke` defaults. Q8_0 rounding alone can use most of them, so
native profiles use F16, whose drift stayed within a quarter of each tolerance
in the runs below. The reference is
`packages/llamadart_validation/assets/decision/laya_0_3_5_reference.json`, the
decision E2E fixture, pinned by SHA256: a missing or altered copy makes every
decision case ERROR. Chat cases are unselected with
`decision_model_has_no_text_generation`. Decision catalogs require the current
catalog version and journal schema 2 or later; chat catalogs are unchanged.

GGUF accelerator proof for these profiles expects two model loads (`C01.load`,
`D06.reload`) and six compute buffers: one per model load plus one encoder
context per successful head load (`D01`, `D03`, two in `D06`). Every head
device must name the backend, such as `MTL0`. Reports also require the verified
head hash and size. For `decision-gguf-webgpu`, the
[Chrome validation command](#chrome-webgpu-placement) captures the worker
records and checks that the worker serving each load is still open when its
case ends.

Desktop, Android and iOS hosts download and verify the head beside the model,
each file within the host's download deadline. The Web host verifies both in
the page and passes the head URL to the bridge. Backend `webgpu` loads with
every layer on WebGPU and runs only on the Web host and in Web bundles. It
keeps Q8_0 because each F16 model load in the browser takes 45 to 51 s, which
leaves `D06.reload` no margin under the 60 s case deadline. The Web host and
Web bundles reject every other decision profile: decision cases on the WASM
CPU exceed the case deadline. GCE accepts `decision-gguf-cuda`.
`validation.dart coverage --use-case decision` lists the rows; Web WASM is
`UNSUPPORTED`.

Observed on an Apple Silicon Mac shared with other work. With `laya-F16.gguf`
at load averages of 10 to 14, `local` CPU and Metal runs passed all eight
cases, and Metal verified placement. Worst logit/probability/score differences
were 0.052/0.011/0.010 on the CPU and 0.012/0.003/0.003 on Metal, against
0.142/0.036/0.061 and 0.164/0.044/0.025 with `laya-Q8_0.gguf` (load averages
15 to 210). No `local` run qualifies, since it is not a portable bundle.

In headless Chromium with WebGPU on Metal and the bridge assets from
[#665](https://github.com/leehack/llamadart/pull/665), every
`decision-gguf-webgpu` run kept the head on `WebGPU: WebGPU`. With Q8_0, two
runs at load averages of 6 to 28 passed with worst differences of
0.164/0.044/0.025 and `D06.reload` at 25 and 32 s; a third, at 33 to 40,
passed with model loads of 33 and 36 s and `D06.reload` at 49 s. With F16, at
14 to 17, worst differences were 0.017/0.005/0.001, but model loads took 45 to
51 s: `D06.reload` passed at 57 s in one run and hit the 60 s case deadline in
the other. On the WASM CPU, in builds without the Web host's rejection, F16 (at
33 to 75) and Q8_0 both stopped at `D03.logits` on the 60 s deadline. With a
20-minute timeout, Q8_0 took 77 to 86 s for each of `D03` to `D06`, and `D04`
and `D05` failed on `plain_text/urgency5` (probability 0.0628, score 0.1224).

```bash
dart run tool/testing/validation.dart local --profile decision-gguf-metal
```

### Multimodal embedding pack

[Issue #1194](https://github.com/leehack/llamadart/issues/1194) adds a separate
embedding-only inventory under catalog 5. `embedding-gguf-cpu` runs on native
desktops, Android CPU and iOS CPU. `embedding-gguf-metal` is the macOS/iOS Metal
counterpart, following the existing backend-specific profile convention. Both
use context/batch/microbatch 2048, four threads, no generation or benchmark cases,
and the same immutable model/projector pair:

| Artifact | Bytes | SHA256 |
| --- | ---: | --- |
| `embeddinggemma-2-BF16.gguf` | 557,950,176 | `68bae29d62fb8c7d23e98d21fd4662753ddd636e6b62b8a70dfe059a9844f216` |
| `mmproj-embeddinggemma-2-BF16.gguf` | 982,074,784 | `d2033b3cd0223cfb2e7a2b50dc80a664c78c816d375f5b017ec3ef80ee0bc766` |

The profile URLs pin
`ggml-org/embeddinggemma-2-GGUF@bfcd298762cc34d0357ece5ebdd31791a3a374d8`.
Hugging Face API/LFS metadata was inspected without downloading weights. A
matched Q8_0 pair exists (864,676,480 bytes total); BF16 was chosen to generate
independent CPU references from the available local files without downloading
weights. Q8_0 needs its own reference cohort; it must not reuse BF16 vectors.

| Case | Contract |
| --- | --- |
| `C01.load` | Public model/projector load and diagnostics |
| `E01.capabilities` | `embeddingCapabilities` advertises text/image/audio and `mediaUnsupportedReason` is null |
| `E02.text`, `E03.image`, `E04.audio` | One normalized vector matches its native CPU reference |
| `E05.mixed` | Text/image/audio interleaving matches its reference (one image encode) |
| `E06.batch` | `embedContentBatch` returns audio/text/reversed-mixed/audio, checking the other media order and a repeated item (one image encode) |
| `E07.normalization` | Unit normalized audio output; non-unit raw audio output normalizes to the reference |
| `E08.guards` | Video input, an image without a source and reserved `<__media__>` with media throw `LlamaUnsupportedException`; text reuse succeeds |
| `E09.cancel.before` | Immediate `cancelGeneration` before backend SPI dispatch; typed cancellation and text/media reuse |
| `E10.cancel.after` | Cancellation after backend SPI dispatch while pending; typed cancellation and text/media reuse |

Cancellation uses a forwarding backend at the exported SPI to observe dispatch;
it does not claim that the worker has started native encoding. The latter is
synchronous and cannot be forcibly interrupted. Both cases await settlement,
require a `LlamaInferenceException` containing cancellation, cap latency at 5 s,
and compare subsequent text/image calls with the CPU references. If work already
completed or the dispatch precondition was missed, the case is NOT_RUN and the
run cannot qualify.

The deterministic PNG checkerboard, PCM WAV square tone, native C++ reference
program, generation procedure and measured spread are in
[the version-one fixture README](../packages/llamadart_validation/assets/embeddings/README.md).
The five 768-dimensional CPU vectors use pinned upstream headers and the
published v0.7.0-1 macOS arm64 archive/dylib, independently of Dart. The fixture
README records their reproducible hashes; hook-processed dylib bytes are not
portable runtime identities. Separate CPU and Metal threshold entries both
require cosine ≥ **0.999**, max-abs ≤ **0.01**, allowing roughly 10x/6x headroom
over measured kernel-path error. The original Metal audio cosine was 0.999900635;
fusion/concurrency and CPU thread-count measurements and negative controls are
recorded in that README. CPU one/four-thread vectors reproduced the reference
exactly; Metal default and concurrency-disabled audio had cosine
0.999900635/max-abs 0.001568219, while fusion-disabled and both-disabled had
0.999906460/0.001644426. LAST pooling (cosine 0.867617), missing normalization
(max-abs 490.59) and swapped media order (cosine 0.988408, max-abs 0.018698)
fail these gates; a mismatched projector hash errors before inference.

Embedding Metal placement counts real contexts rather than compute-log lines:
one llama context and one full positive offload record per expected load, plus
the projector contexts of the pinned llama.cpp shape. Before llama.cpp
`a591cbe17`, that is two MTL0 CLIP contexts (`gemma4v`, `gemma4a`), each with
its own `reserve_compute_meta` block. From it (native `v1.0.0`), each load has
one projector context declaring `gemma4v` then `gemma4a` (`mtmd_backends`) with
one shared `mtmd_context` MTL0 buffer, attributed to the load that owns it. The
two shapes never mix. Every complete `sched_reserve` and projector buffer needs
exactly one positive MTL0 allocation; positive CPU scratch buffers may
accompany it. All compute records must be attributed to those blocks. Pooled
embedding toggles change the graph shape and reserve the same context again, so
the number of complete reservations is request-dependent, with no fixed
ceiling. Unknown, extra or missing contexts, malformed/unattributed records,
CPU-only blocks, wrong devices, zero sizes and partial/zero/missing offload
remain unverified. Other profiles keep their exact buffer count and reject
projector-owned compute records; effective-config hashes are unchanged.

Both embedding profiles lock `embedding.case_timeout_ms: 300000`, bound into
their effective configuration hashes and applied to every selected case,
including load. Existing non-embedding profile hashes/deadlines are unchanged.
Each of E05/E06 encodes one image; E07 uses audio. The 224×224 PNG actually
encodes at 432×432; 768×768 is the projector's warmup allocation. CPU peak
footprint is approximately **1.4 GB**, with **1.9 GB max RSS**; the projector
is not mmapped. Choose **≥6 GB RAM** devices for Firebase runs. The 300-second
deadline accommodates slower CPUs but does not prove a particular phone passes.
The prior Web audit's floor is not transferred to an unrun pack.

All three fixture files have compiled hashes in `case_catalog.dart`. They are
verified before every embedding case, bound through each case's fixture hash and
`feature_id: embeddings`, and included in the canonical catalog hash. Missing or
changed inputs/references cause ERROR; the reporter independently rechecks PASS
metrics, capability/error/cancel evidence and verified projector preparation.
Historical and other model catalogs keep their original inventories.

```sh
# Existing files are streamed and SHA256/size-verified; no copy or download.
dart run tool/testing/validation.dart local --profile embedding-gguf-cpu \
  --model /path/to/embeddinggemma-2-BF16.gguf \
  --projector /path/to/mmproj-embeddinggemma-2-BF16.gguf \
  --out .dart_tool/validation/runs/embedding-cpu
# Omit supplied paths only when explicitly allowing the two locked downloads.

# Build without submitting; Flutter assets include the reference and media.
dart run tool/testing/validation.dart build --target android \
  --profile embedding-gguf-cpu --out .dart_tool/validation/bundles/android-embedding
dart run tool/testing/validation.dart build --target ios \
  --profile embedding-gguf-metal --out .dart_tool/validation/bundles/ios-embedding
```

Use the normal Firebase plan/run/collect/cleanup procedure below, with one
explicit device and the existing quota/budget receipts. For example, `plan
--target firebase-android --config <receipt-config> --bundle
.dart_tool/validation/bundles/android-embedding --out <new-plan>`; only a separately
authorized `run --plan <new-plan>` submits. A device downloads and verifies both
locked files under the existing ten-minute per-artifact deadline. iOS CPU uses
`embedding-gguf-cpu`; Metal requires the usual bound native offload log. No
Firebase device, Windows/Linux host or portable bundle is qualified by the Mac
JIT smoke. LiteRT-LM has no pack profile/reference adapter, and Web builds reject
this native pack before preparation; their pack coverage remains **NOT_RUN**
with those explicit reasons. A directly invoked shared runner on Web journals
all pack cases as NOT_RUN without loading a model.

Release 0.15.0 runs passed 11/11 on macOS CPU and Metal, Linux x64 CPU and
Windows x64 CPU (GCE), Galaxy S24 CPU and iPhone 16 Pro CPU.

### Focused selections and replay metadata

The shared runner accepts three profile selections:

- `quick`: the original short core and one three-sample benchmark series.
- `focused`: the quick core plus cases matching the profile's nonempty, unique
  `focus_features` list. Valid IDs are `text`, `unicode`, `thinking`, `history`,
  `tools`, `streaming`, `batching`, `lifecycle`, `guards`, `performance` and,
  from catalog 8, `structured_output`, and from catalog 9, `tokenization`.
  Text/history/performance are already
  covered by the applicable quick cases.
- `release`: every current extended core obligation, including unfinished cases.

For example, `"selection": "focused", "focus_features": ["streaming", "tools"]`
adds C07 tools, C10 stop markers and C11 batching. Catalog 4 executes C07;
catalog 3 executes C10 control/stop/recovery, and C11 executes the parity or
rejection contracts below.
`tiny-gguf-lifecycle` is a runnable focused CPU profile: it adds
`C09.reload.second` after the first reload, invalid-input recovery and benchmark.
It is available in the QA app, portable bundles and manual build workflow:

```bash
dart run tool/testing/validation.dart local --profile tiny-gguf-lifecycle \
  --out .dart_tool/validation/runs/tiny-lifecycle
```

`tiny-gguf-batching` selects C11 without also selecting the separate stop-marker
case. It runs the same short prompt with default worker thresholds (8 pieces /
512 bytes), then 1 piece / 1 byte, then defaults again. Content, thinking and
finish reasons must match, every stream must complete in order, and the recorded
options must match each trial. Chunk counts may differ. All three requests retain
output, effective batching thresholds and timing/TPS; they are parity trials,
not extra benchmark samples.

LiteRT Web separately checks that each nondefault option produces a named
`LlamaUnsupportedException` before inference, then verifies default-request
recovery. This is negative-contract coverage, not native batching qualification.
GGUF Web, direct-native controls and NPU runtime-default sampling remain NOT_RUN
for C11. Tool-bearing parity requires the qualified C07 fixture; unexpected tool
emissions remain visible and cannot pass the text/thinking case.

Journal/report schema 2 exports catalog version 2, per-feature and per-case
versions, resolved synthetic prompts/tool schemas/predicates, selected cases and
omission reasons. The runner reads the same compiled fixture definitions that it
exports; model-specific text/predicate overrides are explicit hashed profile
fields. Each terminal record binds its case version and fixture hash. Reports
reject missing or rehashed conflicting catalog data, and HTML shows selection
and unselected cases separately from verdicts. Future media/model packs still
need their own fixture locks and reference qualification.

Schema-1 journals remain readable with their original case inventory; missing
catalog metadata stays unavailable. Catalog-version-1 schema-2 reports are also imported against their original
definitions, with C11 still unimplemented. Unknown versions or new batching
selections claiming the old catalog fail closed. A legacy report is not evidence that the
newer extended selection ran. Focused selection requires schema 2.

Thinking budgets, tool-bearing batching, expanded unsupported guards,
multimodal/speech packs, embedding device qualification and full browser/device
rotation remain subsequent work. The native embedding pack above now supplies
its locked fixtures and executable cases. NPU requires the verified Android packaging
described below; selecting `npu` alone cannot supply vendor libraries or evidence.
Catalog 4 executes all currently selected core release cases. This does not
qualify the broader planned feature packs or historical runs: existing journals
retain their original catalog and NOT_RUN results. Direct-native controls keep
public-only feature cases NOT_RUN.

## NPU input preparation

The four Android NPU profiles use LiteRT-LM `0.21.0-2`, stock LiteRT 2.4.1
vendor dispatch, `placement_abi_1` evidence and `app_private_stage` delivery.
They require arm64-v8a and a locally supplied model that matches the profile's
locked size and SHA-256. Obtain the model under its access terms. Keep model
files, vendor kits and built bundles private. The preflight reads local files
and exports their identities without local paths or credentials.

| Profile | Model | Context | Minimum Android API |
| --- | --- | --- | --- |
| `npu-tensor-g6` | Gemma 4 E2B IT Tensor G6, 3,453,960,202 bytes | 4096 | 37 |
| `npu-tensor-g5` | Gemma 3 1B IT q8 Tensor G5, 1,678,542,365 bytes | 1280 | 31 |
| `npu-qualcomm-sm8650` | Gemma 3 1B IT q4 SM8650, 690,094,080 bytes | 1280 | 31 |
| `npu-mediatek-mt6989` | Gemma 3 1B IT q4 MT6989, 1,032,830,976 bytes | 1280 | 31 |

Prepare the kit using the selected profile in
[`packages/llamadart_validation/assets/profiles/`](../packages/llamadart_validation/assets/profiles/).

1. Verify the vendor AAR's size and SHA-256 against `npu_target.kit_lock`.
   Extract the named dispatcher from `jni/arm64-v8a/` into the kit directory.
   Tensor G5 and G6 share the Google Tensor dispatch AAR. SM8650 also requires
   QAIRT `com.qualcomm.qti:qnn-runtime:2.52.0`. Extract only the named QNN
   libraries from that AAR, including the V75 stub and skeleton. The V75
   skeleton is Hexagon ELF32. The other locked libraries are AArch64 ELF64.
2. Verify each library against `npu_target.libraries`. Keep the files flat and
   include applicable license and notice files with `license-` basenames.
3. Write `npu-kit.json` with `schema_version: 1`, `target` set to
   `npu_target.soc`, the four `kit_lock` fields, and a `libraries` map from
   each locked basename to its `sha256` and `bytes`.

```sh
dart run tool/testing/validation.dart npu-preflight \
  --profile npu-qualcomm-sm8650 \
  --model /path/to/Gemma3-1B-IT_q4_ekv1280_sm8650.litertlm \
  --kit /path/to/qualcomm-kit \
  --out .dart_tool/validation/npu-preflight.json
```

Omit `--model` or `--kit` for the missing-input inventory. `--out` must be a
new file. Expect exit 1 and `status: NOT_RUN` even with `inputs_verified: true`.
The check verifies file integrity without executing native code.

### Local placement validation

Build from clean committed source after preflight reports
`inputs_verified: true`. All four profiles require local Android
instrumentation and the `public_api` execution path. The bundle has a matched
`app.apk` and `test.apk`, vendor libraries and profile metadata in the APK,
and the verified model in `staged-model.litertlm`. The installed host checks
`Build.SOC_MODEL`, API and ABI before native load and verifies the installed
libraries. Instrumentation copies the sidecar into
`Context.filesDir/validation/models/<sha256>/<pid>/<filename>` and verifies its
size and digest before inference. Firebase planning and submission refuse
these bundles. The bundle builder refuses `native_c_api`.

The journal records terminal `npu_placement` and, when available, ABI 1
`npu_resolved_settings`. The importer recomputes participation from
`compatible`, `admitted` and `participated`. Schema 2 binds evidence to a
fresh turn ID where a native send occurs. It checks requested aborts and
cancellations before a send separately. A passing report proves NPU
participation. CPU partition coverage remains unknown.

#### Tensor G6 placement validation

```sh
dart run tool/testing/run_local_e2e.dart --scenario android-litert-npu-tensor-g6 \
  --dry-run --device <adb-serial> --model-path <locked-model> --kit <audited-kit>
```

For G5, SM8650 or MT6989, use the printed commands with the selected profile,
its locked model filename, digest and size, and a fresh bundle directory.
Pull the run journal and clean up both staging copies even after a failed run.

The staged-model integrity control in [#2451](https://github.com/leehack/llamadart/issues/2451)
uses a disposable copy with one altered byte and the original size and expected
digest. Expect `NPU model integrity failed` before inference. Clean up the
staging copies between the control and the positive run.

### DDP evidence on LiteRT-LM 0.20.1-5 (2026-12-09)

The public-API `npu-tensor-g6` harness qualified on a DDP Pixel 11 Pro at
llamadart `e3af6a2d8`. All 17 cases passed, 15 generations proved NPU
participation, provenance was complete and the importer exited 0. The session
was `session-773066df-0d10-49e1-bec1-4de516b60480`.

Direct owner C ABI probes passed on Tensor G5 with Gemma 3 1B q8, on SM8550,
SM8650, SM8750 and SM8850 with matching Gemma 3 bundles and QAIRT 2.52.0,
and on MT6989 with the pinned Gemma 3 MT6989 bytes. The Gemma 4 E2B G5 bundle
failed on the DDP Pixel 10 because its graph version exceeded the driver
limit. The llamadart public-API harness is `NOT_RUN` for G5, SM8650 and MT6989
at this pin. MT6991 and MT6993 hardware execution is `NOT_RUN`.
[Owner qualification](https://github.com/leehack/litert-lm-native/issues/137)

LiteRT-LM `0.21.0-2` embeds LiteRT at `e12b78b3`. The four profile locks retain
the 2.4.1 vendor dispatch inputs. The owner demonstrated placement with the
Google Tensor dispatcher on a `0.21.0` release candidate. The llamadart
public-API runs for all four profiles at `0.21.0-2` remain `NOT_RUN`.
[Owner hardware receipts](https://github.com/leehack/litert-lm-native/blob/main/docs/v0210_device_evidence.md).

### Legacy 0.17.0-x dispatch-probe receipts

The archived S24 and Tensor G5 flow used `dispatch_probe`, a matching
vendor proxy and a model APK asset. Its new-build lock at the time was
LiteRT-LM `0.17.0-6`, and historical imports compare the kit to the runtime
recorded in each receipt. The Qualcomm kit used QAIRT 2.47.0.260601. The
inspected S24 stub needed device `libcdsprpc.so`, and its DSP skeleton needed
Hexagon `libc++.so.1` and `libc++abi.so.1`. The 2026-09-17 installed S24 pilot
initialized and executed the NPU through both adapters. See the dated S24
results below for the semantic outcomes from that flow.

For runtimes `0.17.0-3`, `0.17.0-5` and `0.17.0-6`, the actual LiteRT dependency is
`9fe5be45564c868408e6514c8aabb83e211a0911`. Its dispatch header adds `get_hooks`
to the nested interface relative to LiteRT v2.2.0 while retaining the same API
version. The version string alone cannot establish table-layout compatibility.
The native owner repository's diagnostic proxy is built against the exact
headers and accepts only the audited same-source vendor binaries. It preserves
vendor calls and exports lifetime counters for synchronous completions/failures,
async submissions/failures and synchronous calls in flight. Async submission is
not completion; positive counts establish some NPU work, never all-NPU placement.

The legacy direct native control bypasses `LlamaEngine` and its backend/worker bindings,
calling the pinned C API on a dedicated isolate. It ran twelve cases: load,
hello, arithmetic, four history controls, reload, warmup and three throughput
repetitions. The history controls use the exact, case-sensitive `K7Q2` oracle
(see the 2026-09-23 quantization control) and compare
canonical native system/history seeding, the former public path's literal JSON system
content, history without a system message, and one combined user prompt. Each
records the JSON bytes supplied to the C API, response, timing and dispatch
counters. The native system setter receives JSON content, not a complete message
object; the literal-JSON variant deliberately preserves the original incorrect
public serialization for regression diagnosis. Setup timing and its dispatch snapshot are separate
from send/decode timing; total dispatch proof includes preface initialization.
It uses the
same Gemma artifact, dispatch kit, context 1280, four threads and per-request
output cap 32 as the public LiteRT service. The public NPU runtime skips session
sampler overrides, so both paths retain compiled model/runtime defaults. Requested
seed/temperature/top-k/top-p remain recorded, but effective NPU sampling is
explicitly unknown; these runs cannot claim seeded deterministic sampling.
Gemma keeps the native conversation default for thinking; the Qwen pilot's
explicit thinking-disable setting is not reused. The legacy public NPU path ran the
14-case quick chat inventory, including Unicode tokenization, raw/history,
cancel/control/recovery, one-token limit and missing-model recovery.

The legacy `dispatch_probe` mode records before/after probe counters for each generation. The reporter recomputes
deltas and rejects absent, reset, failed, in-flight or async-only proof. Positive
proof means **NPU participation; CPU partition coverage unknown**, never all-NPU.
Native controls are labelled separately and do not qualify the public Dart path.
Native decode TPS/token counts and native TTFT are separate from wall throughput;
the blocking native control cannot observe visible-answer TTFA, so that field
is null. Warmup is retained but excluded from the three-sample charts.

## Build and run

```sh
# Model-free safety and report regression tests.
dart run tool/testing/run_local_e2e.dart --scenario validation-harness

# Uses a shared verified model cache; creates a fresh output directory.
dart run tool/testing/validation.dart local --profile chat-litert-cpu

# Build on each native OS/architecture; weights are downloaded when running.
dart run tool/testing/validation.dart build --target desktop --profile tiny-gguf-cpu --out .dart_tool/validation/bundles/desktop
dart run tool/testing/validation.dart build --target android --profile tiny-gguf-vulkan --out .dart_tool/validation/bundles/android
dart run tool/testing/validation.dart build --target web --out .dart_tool/validation/bundles/web
dart run tool/testing/validation.dart build --target ios-inputs --out .dart_tool/validation/bundles/ios-inputs
# On the owned Mac with existing local Xcode signing configured:
dart run tool/testing/validation.dart build --target ios --profile tiny-gguf-cpu --out .dart_tool/validation/bundles/ios
```

Android bundles run Gradle (`./gradlew`, or `gradlew.bat` on Windows) with
`JAVA_HOME` set to the JDK Flutter builds with: `flutter config --jdk-dir`,
else the `Java binary at:` JDK that `flutter doctor -v` reports (such as the
Android Studio JBR), else `JAVA_HOME`. Like Flutter, this replaces a different
`JAVA_HOME`. The build fails before compiling when none is a JDK.

Desktop bundles include `bin/llamadart-validate`, `bin/llamadart-report`, native
code assets, profiles and remote wrappers.
Add `--dry-run` to a desktop build command to check its inputs and see the
profile, build host and destination without building the bundle.
The hidden `.dart_tool/llamadart/litert_lm/` directory inside desktop bundles
contains the pinned LiteRT runtime, re-extracted from its SHA256-verified archive.
Preserve it when copying or extracting a bundle; the public runtime discovers it
relative to the executable. This avoids depending on the build machine's cache.
Windows arm64 bundles retain GGUF only; the manifest records LiteRT unavailable,
and an explicitly selected LiteRT build profile is rejected on that ABI.
Run outside the repository:

```sh
bin/llamadart-validate --profile tiny-gguf-cpu --environment-file environment.json --out results
bin/llamadart-report results
# Give the launcher its redirected native stderr so its exit code includes
# the same required accelerator proof as the subsequent reporter:
bin/llamadart-validate --profile tiny-gguf-cuda --environment-file environment.json --out results --native-log native.stderr.log 2>native.stderr.log
# Explicit GGUF accelerator evidence can also be derived after execution:
bin/llamadart-report results --native-log results/stderr.log
```

Windows executables have `.exe`. Keep the complete bundle layout. GitHub artifacts
contain `bundle.tar.gz` so executable permissions survive download; extract it
before use. Bundle manifests enumerate every shipped byte and record build OS/ABI,
SDKs, source commit/dirty state, native pins and the compiled mobile profile.
Resolved suite/app dependency locks are included as provenance too.
Remote dispatch rejects changed, dirty, wrong-OS or wrong-profile bundles.

Android produces `qa-app.apk` for interactive installation and a matched
`app.apk`/`test.apk` instrumentation pair. These are Debug builds, explicitly
labelled; do not compare their TPS to Release builds. Both native runtimes are
bundled, making APKs larger than a single-runtime deployment.

`ios-inputs` contains committed source, no signing credentials. `ios` invokes
`build-for-testing` and packages `tests.zip`; signing must already be configured. The unique existing project team is applied
to the test target too; use `--team TEAMID` when selecting another configured team.
Building the iOS bundle does not submit a test; use the explicit Firebase
`plan`/`run` steps below. Web builds use the maintained bridge-staging script. Serve with isolation
headers, for example:

```sh
dart tool/testing/serve_static_with_headers.dart --directory .dart_tool/validation/bundles/web --port 7367
```

The Web host hashes each locked model and decision file as it streams. A
status other than 200, a size or SHA256 mismatch, or an interrupted stream
fails preparation. The bridge can fetch the URL again. Both
`chat-gguf-webgpu` and `decision-gguf-webgpu` run in Web bundles. Other
bundle targets, Firebase and GCE reject them before build or submission.

### Chrome WebGPU placement

Use a local Google Chrome installation and Playwright with public worker
console attribution (verified with Playwright 1.66.1). From the root:

```sh
python3 -m venv .dart_tool/playwright-python
.dart_tool/playwright-python/bin/pip install playwright
dart run tool/testing/validation.dart build --target web --profile decision-gguf-webgpu --out .dart_tool/validation/bundles/web-decision
dart run tool/testing/validation.dart web --bundle .dart_tool/validation/bundles/web-decision --out .dart_tool/validation/runs/web-decision
```

The driver serves the verified bundle over loopback with isolation headers
and uses a fresh persistent Chrome profile. `--headed` displays that browser,
`--profile` selects a profile present in the bundle, and `--port` fixes the
loopback port. By default the command uses the bundle's compiled profile and
a free port. `--local-model <file>` serves bytes over loopback after comparing
their size and SHA256 to the profile's immutable model lock. Companion
artifacts still use their locked URLs.

Keep `events.jsonl` and the redacted `console.log` together. The reporter binds
the browser run and case windows to the journal and checks hardware adapter,
device, positive tensor offload and compute allocation on the bundle's
bridge worker for every required load. It records the offloaded and total
layer counts. Decision runs also require four GPU decision-head reservations
and matching head diagnostics. Each successful load has one bridge worker
that stays open through its case end. The recovery case marks the successful
load separately from the preceding missing-model probe, which may report
adapter discovery before the retry. Missing records, capture errors,
truncation, software adapters and CPU fallback leave placement unverified.
An interactive **Export JSONL** download
contains the journal. The host-side console capture supplies WebGPU evidence.
It records only parsed placement fields and journal event digests and counts
other messages without retaining their text.
LiteRT-LM Web GPU remains unverified because its browser API exposes backend
selection and settings without a native placement log.

On 2026-12-24, Google Chrome 159.0.8154.113 on macOS arm64 reported the
`apple` / `metal-3` adapter with the [pinned bridge](webgpu_bridge.md#pinned-assets)
and llama.cpp `v1.2.0`.
The clean bundles were built from
`24872165bfc6b299c023c03f57cbca11684e6876` and started with empty Chrome
profiles. Decision fetched its locked artifacts from Hugging Face. Chat
served its SHA256-verified model over loopback. The initial model loads
populated the bridge cache and the subsequent loads hit it.

| Profile | One-minute host load before / after | Load case elapsed time | WebGPU placement | Functional result |
| --- | --- | --- | --- | --- |
| `decision-gguf-webgpu` | 6.26 / 5.13 | `C01.load` 13.58 s, `D06.reload` 14.41 s | 29/29 layers on both loads, six positive GPU buffers | 8 PASS, qualified |
| `chat-gguf-webgpu` | 5.13 / 14.13 | `C01.load` 10.03 s, `C09.reload` 10.23 s, `C12.recovery` 10.35 s | 2/25 layers on all three loads, three positive GPU buffers | Catalog 31, 2026-12-24. 16 PASS, 4 NOT_RUN, unqualified |

Chat left `C08.cancel`, `C08.cancel.restart`, `C08.overlap` and `C10.limit`
NOT_RUN. The bridge's positive partial offload met the same layer-count rule
as native non-embedding GGUF validation.
On 2026-12-24 a catalog 32 Qwen run at `8ce1d8df9` qualified with 20 PASS
and verified partial WebGPU placement at 2/25 layers on every load.
Varying host load and cold network preparation make the timing observations
unsuitable for calibrating a load deadline.

Observed on an Apple Silicon Mac in headless Chromium with WebGPU on Metal and
the pinned bridge assets, at load averages of 7 to 57, with catalog 4 and
`quick` selection (before this profile selected `tools`): a clean
`chat-gguf-webgpu` bundle passed 12 cases; `C06.history` failed (`17` for `cedar17`) and
`C10.limit` was NOT_RUN. The bridge capped Qwen3.5 0.8B at 2 WebGPU layers.
A `gemma4-gguf-webgpu` draft (those settings with the Gemma 4 GGUF) verified
its 3,043,932,288-byte model in 70 to 71 s, but `C01.load` hit the 60 s case
timeout. A dirty build with a 10-minute case timeout passed 13 cases with
36/36 layers on WebGPU; its three loads took 218 to 264 s each, and the
bridge reported `model_cache_store_failed`.

### Catalog 32 Gemma 4 browser profiles

`gemma4-gguf-webgpu` passes the locked model size to the bridge to select
the memory64 core before loading. `gemma4-litert-web-gpu` uses
`LlamaBackend.withTextHistory()` to request the Web GPU backend and exercises
loads, history and tools with thinking disabled. Catalogs 1–31 keep their
original grading and reject both Gemma 4 browser profiles.

| Profile | Locked artifact | Bytes | SHA256 |
| --- | --- | ---: | --- |
| `gemma4-gguf-webgpu` | [Gemma 4 E2B IT Q4_K_S GGUF](https://huggingface.co/api/models/unsloth/gemma-4-E2B-it-GGUF/tree/90f9618340396838ee7ff5b0ba2da27da62953d3) | 3,043,932,288 | `0a2fac16f388b4839f075dedb681357aec3e73a96bd66b413e462b6853550c99` |
| `gemma4-litert-web-gpu` | [Gemma 4 E2B IT Web LiteRT-LM](https://huggingface.co/api/models/litert-community/gemma-4-E2B-it-litert-lm/tree/6b78abd019e61a1ca4cbe3b212d2c9ce8ff38a94) | 2,008,432,640 | `3a08e8d94e23b814ae5414469c370c503813949acb8ceaa17e4ebf8a35af35b5` |

On 2026-12-24, Chrome 159.0.8154.113 on macOS arm64 ran both profiles
from clean release bundles at `a17a0622a90b7c6661c6ed2d443b88b3e7b2ff2d`
with provisional 300 s load bounds. Every run started with an empty Chrome
profile and used `validation.dart web --local-model` with SHA256-verified
bytes served over loopback. Preparation covers the first read and hash.
The case clocks include the engine loads. The cached GGUF needed no WAN
download. The initial LiteRT-LM download wrote the cache file over about
50 s, measured from file creation to last write.

| Profile / run | 1/5/15-minute host load before → after | Preparation (ms) | C01.load (ms) | C09.reload (ms) | C12.recovery (ms) |
| --- | --- | ---: | ---: | ---: | ---: |
| GGUF 1 | 6.33/5.86/5.68 → 7.10/6.60/6.03¹ | 13,738 | 4,226 | 1,582 | 2,025 |
| GGUF 2 | 7.81/6.81/6.12 → 9.49/7.52/6.43 | 13,747 | 3,368 | 1,462 | 1,738 |
| GGUF 3 | 7.92/8.75/7.29 → 7.52/8.40/7.25 | 13,630 | 3,077 | 1,299 | 1,617 |
| LiteRT-LM 1 | 7.52/8.40/7.25 → 7.47/8.24/7.25 | 8,920 | 2,639 | 2,007 | 1,949 |
| LiteRT-LM 2 | 7.47/8.24/7.25 → 6.44/7.85/7.15 | 9,011 | 2,761 | 2,040 | 2,025 |
| LiteRT-LM 3 | 6.44/7.85/7.15 → 7.46/8.00/7.24 | 8,917 | 2,606 | 2,055 | 2,008 |

¹ Sampled after collecting the first report.

Every GGUF load reported `core_variant=wasm64`, direct startup and JS-backed
staging in its diagnostics, with no wasm32 retry recorded. The first load
stored the model in OPFS and both later loads reported cache hits. All three
runs verified the `apple` / `metal-3` adapter, 36/36 layers offloaded and a
545.53 MiB WebGPU compute buffer on each load. The full reports were
unqualified (16 PASS, 4 NOT_RUN each). The harness looked only at native
performance counters for `C08.cancel` and `C10.limit`, skipped Web restart,
and expected native overlap rejection. Catalog 32 grades WebGPU cancellation
and limits with the public `usage.completionTokens` count. It also checks
that a second generation completes after cancellation or waits behind an
uncancelled generation. The recovery reply, both queued hello replies and
their solo controls must match the passing `C04.hello` reply from before
the first cancellation.
For cancellation and restart, the cancelled output must be a non-empty strict
prefix of a control that reaches its token budget. The request must save at
least one quarter of the control tokens and at least two tokens. This separates
an early stop from a request that ended near its limit. Public usage may differ
from the visible text's retokenized estimate by one token because token
boundaries can shift. Cancellation ignores one incomplete final character
at a multibyte boundary and allows one extra generated token at that
boundary. A control that reaches its budget may retokenize to two fewer
tokens. A control that ends naturally before the budget is a failed
control, since it cannot establish the required full-length comparison.
An available native counter must agree with public usage. The visible
token-limit output must fit its budget and match the prefix of the hello
baseline.
Overlap requires a first-stream delta after the second request is issued and
before the first stream ends. HTML, CSV and JUnit include verified layer
counts beside the verdict and label partial offload. Chrome capture preserves
the two locked tool-result PNGs in `M01.tool_result_image`'s image URL fields
so the importer can verify the inline bytes.

Catalog 33 also checks `C08.cancel.early` recovery against the earlier
passing `C04.hello` for Web GGUF WebGPU. The request, visible reply, finish
and public completion-token count must match. Native and Web CPU continue
to require a completed, non-empty recovery. Catalog 32 and earlier keep
their original grading.

LiteRT-LM reported `LiteRT-LM web gpu` and a browser model-cache miss on
each load. All six cases passed with thinking off in each run, including
history and all tool trials. The reports stayed unqualified because
LiteRT-LM exposes no native WebGPU placement log.

The load bound is twice the slowest measured case or 60 s, whichever is
larger, rounded up to a multiple of 30 s. The GGUF maximum of 4,226 ms
sets a 60 s bound for load, reload and recovery. The LiteRT-LM maximum
of 2,761 ms fits the default 60 s bound. A separate run with the selected
bound took 6,521 ms for its initial load, still within the default.

## Developer Device Platform setup, submission and collection

`ddp-android` and `ddp-ios` use the same `plan`, `run`, `status`, `collect`,
`cleanup` and `reconcile` commands and the same run journal as the other
targets. Copy `tool/testing/validation/ddp.example.json` to an ignored local
path and fill the account, project, exact device ID from
`gcloud alpha device-run devices list`, the timeout (1-30 minutes) and the
per-minute rate. By default, preflight requires a physical automation device
whose platform matches the target. Use the `android` bundle for `ddp-android`
and the signed `ios` bundle for `ddp-ios`. For Android packaging checks on
emulators, set `"allow_virtual_device": true` inside the `ddp-android` config's
`settings` and use the current emulator rate in the budget receipt.

```sh
dart run tool/testing/validation.dart plan --target ddp-android --config .dart_tool/validation/ddp.json --bundle .dart_tool/validation/bundles/android --out .dart_tool/validation/plan.json
dart run tool/testing/validation.dart run --plan .dart_tool/validation/plan.json
```

- **Budget.** The reservation is the per-minute rate times the timeout, rounded
  up to a cent and recorded as `reserved_usd_cents`. The dated `budget`
  receipt (checked within 15 minutes, a fixed window of at most 24 hours) must
  cover it per run, and every earlier DDP reservation in the window counts
  against `maximum_total_usd`. It is a gross-cost guard, not a billing
  guarantee; the physical rate recorded on 2026-12-05 is USD 0.083 per minute.
- **Resources.** Each run creates one private bucket named `ddp-<run-id>`
  (uniform access, public access prevented, no soft delete, labelled
  `llamadart-validation=<run-id>`), uploads the APKs or `tests.zip` to it, and
  submits one asynchronous session with the same label and no flaky retries.
  Android pulls its journal directory or image profile directory. Non-image
  iOS sessions pull the hosted app's journal with
  `--paths-to-pull=com.example.llamaDartChatExample:/Documents/validation/runs`.
  Intent is journaled before each step and the session ID as soon as it is known.
- **Ownership.** Every status, collection and cleanup call re-reads the session
  and requires the project, session name, run label, device and output bucket
  to match, and cleanup requires the bucket label to match. A submission that
  returns no session ID is `UNKNOWN`: it is never repeated, it blocks later
  runs, and cleanup keeps the bucket until `reconcile --remote-id session-...`
  proves the session the console shows for the run label.
- **Collection.** `collect` needs a terminal session and copies
  `automation/sessions/<id>/` into `remote-results/`, which must hold exactly
  `job-000/execution-000/`. The DDP iOS XCTest output includes `junit.xml`
  and `system.log`. The journal is in the pulled `artifacts/` directory
  because DDP iOS does not upload `.xcresult` or `xcodebuild_output.log`.
  Android also returns `logcat.txt` and `instrument.log`. The collector
  uses Android logcat to bind a LiteRT GPU journal to its native records.
- **Cleanup.** A running session is cancelled first. The bucket is deleted only
  after its results were collected (or the session was cancelled), and cleanup
  is `VERIFIED` only when a bucket listing no longer shows it. Collect before
  cleanup if either step failed.
- **Verdict.** `remote-summary.json` is `qualified` only when the session
  result is `PASSED`, the shared report validates the collected journal and
  provenance, and cleanup is verified on a physical device. The provider
  catalog supplies `device_hardware_type` in the orchestration and summary
  receipts. A passing virtual run records `device_hardware_type: VIRTUAL`,
  `packaging_passed: true` and `qualified: false`. Its on-device page size is in
  `manifest.environment.page_size_bytes` in the report's `results.json`.
  For staged models, DDP uploads the sidecar to
  `gs://ddp-<run-id>/inputs/` and pushes it with `--other-files-to-push`.
  See [Android staging](#private-model-staging-for-android-instrumentation)
  and [iOS staging](#private-model-staging-for-ios-xctest-ddp).

### Android full and compact consumer release smoke

Build the two release pairs in separate committed checkouts. Follow the
[consumer smoke runbook](../packages/llamadart_validation/native/android_qualification/README.md#android-fullcompact-consumer-release-smoke)
for the locked model, static verification and local release launch. Admit each
pair with its own preparer output, APKs and launch receipt.

```sh
dart run tool/testing/validation.dart admit-android-consumer --profile full \
  --app-apk /path/to/app-release.apk --test-apk /path/to/app-release-androidTest.apk \
  --prepared /path/to/preparer-output --launch /path/to/launch.json \
  --launch-log /path/to/launch-instrument.log --model /path/to/LFM2.5-230M-Q4_K_M.gguf \
  --apkanalyzer /path/to/android-sdk/cmdline-tools/latest/bin/apkanalyzer \
  --out .dart_tool/validation/bundles/consumer-full
```

Set `settings.android_consumer_device` in the DDP config to the exact Android
`Build.MODEL`, integer API and admitted class. For example,
`{"model":"EXACT_BUILD_MODEL","api":35,"class":"old"}`. Retain the Android build
fingerprint and CPU ISA evidence with the device admission. The provider's
catalog display name is insufficient for the Java device check.

```sh
dart run tool/testing/validation.dart plan --target ddp-android \
  --config .dart_tool/validation/ddp.json --bundle .dart_tool/validation/bundles/consumer-full \
  --out .dart_tool/validation/consumer-full-plan.json
dart run tool/testing/validation.dart run --plan .dart_tool/validation/consumer-full-plan.json --dry-run
dart run tool/testing/validation.dart run --plan .dart_tool/validation/consumer-full-plan.json
```

Repeat with `compact` and its own inputs and output paths. These profiles require
physical DDP Android. The runner pushes the locked GGUF to the consumer smoke's
shell path, selects `MainActivityTest` explicitly and collects
`android_qualification/<nonce>` alongside `instrument.log`, `logcat.txt` and
the provider session receipt. The run directory also retains the source/runtime
binding, APK hashes and local launch evidence. Assessment checks both public
CPU cases, decodes the raw export and requires the process log to show the
same PID launching and finishing without a crash. The remote verdict also
requires a passing terminal provider result and verified cleanup.

## Firebase setup, submission and collection

Firebase Test Lab is the legacy physical route; prefer the DDP targets above.
The [device rotation and NPU cases](cross_platform_validation_plan.md#8-device-selection-developer-device-platform-and-firebase-rotation)
include S24, Tab P12, iPhone 16 Pro, iPhone SE 3, Pixel 10 and iPad 10. The planned
initial selection is 16 CPU/GPU core executions, six NPU reference/public-Dart/CPU
control executions and two targeted iPad GPU/lifecycle executions: **24 across
at least seven Spark quota days**, with at most four planned physical executions/day.
NPU submissions require the verified APK packaging and preflight first. iOS cases
cover CPU/Metal/LiteRT GPU; Apple NPU is not exposed by the current backend.
Native XCTest coverage does not qualify Safari/iPadOS browser execution.

By default, use an explicitly selected **unbilled Spark project** and account. Preflight checks
billing is disabled and the selected physical model/OS exists in the live catalog.
Pick one row per submission; never use an implicit device matrix. Check available
physical quota in Firebase before creating a receipt. Receipt evidence expires
after 15 minutes. The local journal permits at most four physical submissions in
a rolling 24 hours; other clients still share the provider's quota.

Copy `tool/testing/validation/firebase.example.json` to an ignored local path and
fill account, project, exact device/OS and a freshly checked quota receipt.

```sh
dart run tool/testing/validation.dart plan --target firebase-android --config .dart_tool/validation/firebase.json --bundle .dart_tool/validation/bundles/android --out .dart_tool/validation/plan.json
dart run tool/testing/validation.dart run --plan .dart_tool/validation/plan.json
```

Use `firebase-ios` with the signed `ios` bundle. Plan creation is local/read-only;
`run` rechecks identity, budget evidence and live provider state before submission.
The CLI uses explicit `--project` and `--account`, one execution capped at 20 minutes, no
flaky retries and no video. It records the matrix ID, polls terminal state, copies
the default Test Lab results, then verifies completion or cancellation. It does
not enable billing or create a custom result bucket.

### Private model staging for Android instrumentation

Use `--model` on an Android LiteRT chat validation bundle, or a GGUF chat
bundle with a CPU or Vulkan backend and no projector, to supply a local copy of
the profile's locked model. Keep the bundle under an ignored local directory.
The bundle includes a separate model file (`staged-model.litertlm` or
`staged-model.gguf`) with its SHA-256 and size in the inventory. Both APKs
remain model-free.

```sh
dart run tool/testing/validation.dart build --target android \
  --profile gemma4-litert-gpu --model /path/to/gemma-4-E2B-it.litertlm \
  --out .dart_tool/validation/bundles/android-gemma4-staged
```

Create the `firebase-android` or `ddp-android` plan with the staged bundle and
the usual quota and budget receipts. The Firebase adapter sends the verified
model as a Test Lab `--other-files` upload via the project's default results
bucket, which retains it according to its retention policy. The DDP adapter
uploads it to the run's own `ddp-<run-id>` bucket (deleted by cleanup) and
pushes it with `--other-files-to-push`; set a 25-minute plan timeout, because
the app-private copy of a 2.6–3 GB model takes minutes. The device needs
space for the shell transfer and an app-private copy, plus APKs and runtime
cache. For Gemma 4 E2B the two model copies require about 5.2 GB.

Instrumentation copies the file into app-private persistent storage before
Flutter starts. The validation host verifies its size and SHA-256 against
the compiled profile before passing the original model filename to inference.
Missing or altered staged bytes fail preparation. The journal records
`preparation.source: android_staged`, which the collector requires for the
staged plan. To test a local install, pass the same staging arguments as the
adapter and push the file to
`/data/local/tmp/llamadart-validation-model.litertlm` (or `.gguf`) before
starting instrumentation. The interactive APK and bundles built without
`--model` use the locked download path. NPU bundles use their own kit flow.

### Private model staging for iOS XCTest (DDP)

From a Mac with iOS signing configured, supply the exact locked model file to
build a signed XCTest bundle:

```sh
dart run tool/testing/validation.dart build --target ios --profile chat-gguf-cpu \
  --model /path/to/Qwen3.5-0.8B-Q4_0.gguf \
  --out .dart_tool/validation/bundles/ios-chat-staged
```

Supported single-file chat profiles are GGUF CPU and Metal without a projector
or LoRA, and LiteRT CPU, GPU and auto. The builder verifies the locked byte count
and SHA-256 and seals the weights as a separate `staged-model.gguf` or
`staged-model.litertlm` payload. The `tests.zip` archive stays model-free.

Create a `ddp-ios` plan with this bundle. The provider pushes the weights to
`com.example.llamaDartChatExample:/Documents/llamadart-staged/<sha256>/<filename>`.
DDP-created directories can be read-only to the app, so a LiteRT CPU engine
caches in the temp directory instead of beside the model; without that cache
the engine runs out of memory at the 3376 MB limit of the iPhone 16 Pro and
17 Pro (2098 MB on the iPhone SE 3). The sibling path lets
the app create its own `Documents/validation/runs` directory. Both the XCTest
attachments and the DDP pull are limited to journal and report files under
`Documents/validation/runs`.

In Wave 5, `qwen35-litert-gpu` passed `C01.load` and reached GPU engine creation
on `C02.unicode` before Jetsam killed Runner on both iPhones. The iPhone 16 Pro
system log records a high-water kill at 4,915,541 KB and the iPhone 17 Pro log
records a fatal `ActiveHard 3376 MB` limit and a kill at 3,457,028 KB. The
earlier Jetsam reports captured daemon kills and the result's
`runner_jetsam_events` was empty. Check the system log for Runner's kill.

The [#3015](https://github.com/leehack/llamadart/issues/3015) change selects
the smallest numbered prefill step plus `decode` and any other keys when the
text-only iOS GPU engine loads a bundle with three or more numbered prefill
signatures and `decode`, with speculation off. Long prompts prefill at the
smallest step. On PR head `65a8d19`, the Qwen3.5 0.8B int8 bundle logged
`prefill_1, decode` from 12 signatures. All 17 functional cases passed on
iPhone 16 Pro (`qa-1796825682522809`), 17 Pro (`qa-1796825693267865`), and
SE 3 (`qa-1796825704424554`), with no Runner memorystatus kills. The only
qualification gap was `accelerator_evidence_missing` ([#1019](https://github.com/leehack/llamadart/issues/1019)).

The app requires the exact locked filename, size and SHA-256. Missing or
altered staged bytes fail preparation. Collection requires
`preparation.source: ios_staged` and the locked filename, byte count and
SHA-256. Firebase Test Lab iOS has no model push option, so a staged bundle
requires `ddp-ios`.

### Explicit Blaze runs

Blaze is an opt-in mode for separately authorized runs. Copy
`tool/testing/validation/firebase_blaze.example.json` to an ignored local path.
The operator links billing separately; the runner never upgrades a project.
Preflight requires `billing_mode: "blaze"`, an enabled billing link to the exact
`billing_account`, and current physical execution quota. Spark plans still reject
billed projects. A quota receipt proves execution capacity, not free minutes.

Supply a fresh `budget` receipt with an authorization/pricing evidence reference,
fixed `window_start`, `expires_at` no more than 24 hours later, and positive
`maximum_run_usd` and `maximum_total_usd`. At least one hour must remain before
dispatch. Refresh `verified_at` within 15 minutes of each run, without moving
the authorized window or increasing its cap. All amounts are USD: record any
conservative conversion, tax and auxiliary-cost allowance in the evidence.
Do not copy a CAD credit balance into `available_usd`. Decimal USD reservations
round fractional cents up and the batch cap rounds them down; exact cent values
stay exact (two $1.10 reservations fit a $2.20 cap). Existing journal reservations
remain unchanged when a later run checks the cap.

`funding: "credit"` also requires a fresh credit receipt that verifies Test Lab
eligibility, at least twice the entire batch budget available, and two hours
before credit expiry. A balance alone or a scope of "certain usage" does not
establish eligibility. `funding: "approved_charges"` is only for an explicit
user authorization covering out-of-pocket charges; it is not implied by having
a payment method or requesting a credit-funded upgrade.

For free execution on Blaze, select `funding: "free_allowance"` and supply a fresh
`free_allowance` receipt (`verified_at`, `evidence`, `remaining_physical_minutes`).
Verify the full project inventory, including other clients and pre-upgrade use;
round each physical test's **test-process duration** up to whole minutes. Queue,
installation and result-collection durations are not the billable test duration.
Subtract this usage from the published 30-minute daily physical allowance. Unknown
or active executions prevent relying on that calculation. The receipt must be
within the budget window. This mode needs no assumed credit eligibility or paid
authorization; gross USD reservations remain for traceability.

Set `test_timeout_minutes` to an integer from 1 to 20 (default 20). Verified free
minutes must cover that timeout plus a one-minute rounding reserve. The journal
also reserves minutes for submissions made after the receipt was checked, so
reusing a receipt cannot spend those minutes twice. Refresh the full project
inventory after each completed execution before reclaiming unused reserved time;
do not simply update its timestamp. These controls cannot exclude submissions
from another client after the check, so keep this dedicated project serialized.

The journal reserves the full per-run estimate before any submission, rounding
up to cents, and rejects runs exceeding the batch cap. Earlier Blaze submissions
for the same project within that window consume the cap even when failed or
cancelled; preflight failures do not. An uncertain submission still blocks all
new remote work until reconciled. Keep one shared run journal for the batch;
do not delete it or move the window to reset the allowance.

Each run remains one physical device, at most a 20-minute provider timeout and zero
flaky retries. The estimate must cover at least the full timeout at the current
[$5/device-hour rate](https://firebase.google.com/docs/test-lab/usage-quotas-pricing),
before deducting any free minutes or credits. For example, a $2/run reservation
and $6 batch cap permit three runs. Check current prices and add other costs
where applicable. This is a local submission guard, not a Cloud Billing hard
cap: it cannot control other clients, determine promotional eligibility, or
reconcile the provider invoice. Actual usage, applied credits and charged cost
remain separate evidence. Budget alerts also do not cap charges.

The gcloud asynchronous response contains a console URL, not a matrix object.
The adapter reads the matrix creation receipt and verifies its project and unique
run label through the Testing API before using it. If submission is interrupted,
recover the existing matrix with `reconcile`; never repeat `run` to find out
whether a submission succeeded. An unverified candidate ID is diagnostic only.

Android pulls external app result files. The first live S24 run recovered a
complete journal through this path, but its collected console log contained no
validation JSONL; console-only recovery is not yet qualified on Flutter devices.
iOS attaches bounded result files, and the run's `stderr.log`, to XCTest;
collection exports `.xcresult` attachments on macOS. Missing, truncated or
conflicting evidence remains incomplete.
The iOS validation app writes `stderr.log` into the run directory for GGUF
Metal profiles, as Android does for Vulkan. DDP pulls it with the journal, and
the collected file is the native log. Firebase attaches it beside the journal,
so its `xcodebuild_output.log` no longer carries the native lines.
Collection keeps the lines between that log's first and last
`LLAMADART_VALIDATION` records, only if those records are exactly the
collected journal, writes them to `report/native.log` and passes that to the
reporter. When the run has a `stderr.log`, the log wins. Firebase iOS accepts
an exported one (XCTest names the file by UUID and keeps `stderr.log` in the
export's `manifest.json`) only when it is the only `stderr.log` of the run, sits
in the same test entry as exactly the collected journal, and no
`xcodebuild_output.log` offload or compute-buffer lines compete with it.
With no such log, or more than one native log source, GGUF reports
keep `accelerator_evidence_missing`. Trimmed iPhone 16 Pro Firebase logs in
`packages/llamadart_validation/test/fixtures/ios_xctest/` pin the console path
(their `bridge_tag` reads `fixture-bridge`); the `decision-gguf-metal` log
yields both 29/29-layer `MTL0` loads and verifies placement.

The Android validation app writes `stderr.log` into the run directory for
GGUF Vulkan profiles: it redirects the process's stderr, where llama.cpp
logs placement and which Android otherwise discards, from `prepare` until
`finish`, and grades the same text in its own `results.json`. The file is created
group-readable because the device provider's pull skips a file its shell user
cannot read (a 0600 capture returned only `events.jsonl`). On Android and iOS,
LiteRT GPU profiles capture stderr privately and export a redacted
`stderr.log` of up to 8 MiB when the app finalizes the run, including normal
finalization after a failed model load. This file contains diagnostics only.
For LiteRT GPU placement on Android, collection still uses the bound device
`logcat` when the run has no `xcodebuild_output.log`. Collection streams the
single `logcat` under `remote-results` (at most 128 MiB) and writes the app
process's lines from its test start record onward (at most 8 MiB, dropped
lines included) to `report/native.log`, replacing any earlier one. A Dart VM service announcement,
whose URL carries an auth code, is dropped wherever the process logs it, unless
it also carries a GPU failure marker, which leaves the log unbound. The
log is bound to the journal only if all of these hold:

- exactly one `flutter` record `00:00 +0: shared validation: <profile id>`
  exists, and every other mention of a shared validation test is that process
  naming that profile;
- every `Model ... loaded from` record of that process names
  `validation/models/<profile model sha256>/`, and there is at least one;
- every native epoch timestamp of that process is at or after the manifest's
  `started_at`, and there is at least one. The manifest is written before the
  first load on the same device clock, so no skew is allowed;
- the first of those timestamps is at most 10 seconds after `started_at`. It
  followed by 0.14 and 0.17 seconds in the collected runs;
- the manifest's `run_id` is `app-<epoch microseconds>`, is not after
  `started_at`, and is at most 10 seconds after the test start record, with
  0.1 seconds of slack before it. It followed by 0.38 and 0.34 seconds in the
  collected runs.

The device log never prints the run id, so the run id is bound by the time it
encodes, not by a match. Device-log times have no year or zone, so the start
record is placed on the epoch clock from the log alone: the first native epoch
timestamp less the device-log time elapsed between the two records. The log
cannot show a daylight saving change between them, so the run id may instead
fall in the window moved by half an hour or an hour either way. Ten
seconds leaves a slow cold start room and is far shorter than a run, whose
cases alone took 68 and 48 seconds after `started_at`, so the device log of a
later run cannot fall inside it.

Two device logs, a second start record, another model directory, an earlier
timestamp, the device log of a later run or of another device's run, a journal
of another day, a run id outside its window, any other line of the process
with a Dart VM service or DevTools URL or a URL whose host is `localhost` or an
IP literal in any spelling, or an Android journal for any other runtime or
backend leave no native log, and the report keeps
`accelerator_evidence_missing`. A journal of another run whose run id and start
time both fall inside those windows is not told apart. Trimmed Pixel 9 Pro and
Galaxy S24 Firebase logs in
`packages/llamadart_validation/test/fixtures/android_logcat/` pin this.
Physical device export/crash behavior is an explicit live-qualification step;
a build and fake-provider tests alone do not prove it.

A model-preparation error can occur before the suite manifest exists. The current
collector retains those raw device files under `remote-results`, but cannot
produce a validated suite report from them. Record preparation as ERROR and
inference as NOT_RUN, with TPS unavailable. Zero cases and successful artifact
collection are not a passing run; a structured preparation-error envelope remains
a follow-up. Do not insert requested bundle metadata as observed runtime evidence.

### Image-generation profiles

`packages/llamadart_validation/assets/image_profiles/` holds the image device
checks: `image-sdxs-cpu` (Android, CPU) and `image-sdxs-metal` (iOS, Metal).
The stable-diffusion-native `v0.3.0-2` pin provides the intrinsic tiny-decoder
v1 context policy required by the iOS Metal SDXS profile. Its physical-device
qualification must still use this exact runtime and consumer build. The
`v0.3.0-4` graph split lifts the full-VAE refusal on iOS Metal (see
[iOS full-VAE graph split](#ios-full-vae-graph-split-1047-2026-11-13)); a
runtime without it still refuses, and needs CPU VAE placement
([#1047](https://github.com/leehack/llamadart/issues/1047)).

They run the chat-app test `integration_test/image_generation_e2e_test.dart`
(SDXS download through the image screen, one seeded 512x512 image, and a
verified receipt with both PNGs), not the shared text suite. The
`image-settings-cpu`, `image-settings-cpu-vae` (Android), `image-settings-metal`,
`image-settings-metal-taesd` and `image-settings-metal-vae` (iOS) profiles
(`suite` `settings-comparison`) run
`integration_test/image_settings_comparison_e2e_test.dart` instead: the
automatic attention and VAE settings against explicit overrides for SDXS and
SD-Turbo with and without TAESD, with time per image and peak memory per arm
([#805](https://github.com/leehack/llamadart/issues/805); see the chat app
README). Their `variants` list is compiled in as `IMAGE_SETTINGS_VARIANTS`
and must match the receipt, as must the optional `rounds` and
`measured_per_load`. The optional `expected_refusals` lists the variants its
devices may see refused by the load-time memory check
(`IMAGE_SETTINGS_EXPECTED_REFUSALS`), for a device-specific profile whose
expected outcome is a refusal. The SE3 profiles isolate two SD-Turbo conditions.
`image-settings-se3-turbo` turns the load-time memory estimate off for the
iOS harness and measures two images per load.
`image-settings-se3-default-refusal` keeps it on, verifies the typed SD-Turbo
refusal, and measures SDXS as the positive control. The variants are split
across runs to fit the Android Test Lab timeout and the iOS XCTest startup
timeout (see the chat app README). They live outside
`assets/profiles/` because that directory is bundled into the QA app and every
file in it must parse as a text profile; an ID names one file in either
directory. Each profile locks exactly the chat app's SDXS model (a settings profile
locks its SDXS, SD-Turbo and TAESD files, in that order); the builder
and the upload check reject any other lock, an unknown backend, and a target
the backend is not routed on (CPU is Android only, Metal iOS only; desktop,
Web and `ios-inputs` are rejected).

```sh
dart run tool/testing/validation.dart build --target android --profile image-sdxs-cpu --out .dart_tool/validation/bundles/android-image
dart run tool/testing/validation.dart plan --target firebase-android --config .dart_tool/validation/firebase.json --bundle .dart_tool/validation/bundles/android-image --out .dart_tool/validation/plan-android-image.json
dart run tool/testing/validation.dart run --plan .dart_tool/validation/plan-android-image.json
# iOS, on a Mac with signing configured:
dart run tool/testing/validation.dart build --target ios --profile image-sdxs-metal --out .dart_tool/validation/bundles/ios-image
```

The build compiles the image test into `app.apk` (or `tests.zip`) with the
same `VALIDATION_COMMIT` and `VALIDATION_SOURCE_DIRTY` defines as text bundles,
passed to both the `flutter build apk` step and the Gradle `-Pdart-defines`
step; `test.apk` only carries the Java instrumentation runner. It records
`test_target` and the pinned
`stable_diffusion_tag` in the bundle manifest. There is no `qa-app.apk`.
The test reads the commit and clean flag from those defines, so only a clean
committed build can produce evidence that verifies.

Android pulls `files/image_generation_e2e` (`files/image_settings` for a
settings profile) instead of `files/validation`.
iOS Test Lab does not collect the app cache directory the test writes to, so
the XCTest runner attaches the latest `image_generation_e2e/run-*` and
`image_settings/run-*` receipts, journals and PNGs (each at most 16 MiB) to
the result. Collection exports them on macOS. For DDP iOS, XCTest logs the
receipt only after the Dart harness has verified its PNG files on the phone.
The collector reads the single execution's `system.log` and checks the
ordered `LLAMADART_IMAGE_V1` receipt chunks, the SHA-256 of the reassembled
receipt, one indexed SHA-256 per measured image (plus the screenshot for the
image screen profile), positive process-footprint samples, and a final
`ALL_STEPS_DONE` record. It rejects a missing, duplicate, partial or
inconsistent transcript. The report identifies this transport as
`ddp-ios-system-log`. The host verifies the logged digests against the
receipt; the PNG byte checks for this transport run on the phone.

Collection writes `report/image-verdict.json` after checking that exactly one
run's evidence was collected and that the receipt matches its exact clean source
commit, the profile's backend device (`CPU` or `MTL0`), the bundle's
`stable_diffusion_tag`, the profile's model lock, seed 42 and 512x512. On
Android and iOS Test Lab the collector also rereads the PNG bytes and checks
their structure, sizes, and SHA-256 against the receipt.
A settings receipt is graded against the
same identity and the profile's three model locks: its summary must be the one
its per-load records give, every variant must have loaded each arm once per
round with `measured_per_load` images per load, or been refused once by the
load-time memory check (a `LlamaImageMemoryException`, or legacy
`LlamaModelException` in pre-typed schema v1 receipts, naming
`ImageModelParams.checkMemory`) when the profile's `expected_refusals` lists
it, at least one arm must have measured, every measured arm must be
deterministic, and each generating arm's 512x512 PNG must match the arm's
image hash. `report/image-verdict.json` then carries
the summary table (`kind` `image_settings_comparison`).
As for text profiles, the run qualifies only if the provider outcome is also
SUCCESS and cleanup is verified. PNG checks are structural; they do not judge
image quality, and the backend is the device the runtime reported, not proof
of per-step GPU execution.

## GCE setup and teardown

Run the GCE controller from the owned Mac or Linux. Windows is supported as a
test guest. Windows-hosted GCE orchestration is not yet qualified.

Set a named image (`projects/PROJECT/global/images/IMAGE`), zone, machine type,
existing network and tagged IAP TCP/22 rule in an ignored config. Linux images
need Python 3, `timeout`, `sha256sum` and the runtime's system libraries.
Windows needs Google-supported SSH, PowerShell and the Scheduled Tasks cmdlets.
Prepare the networking and image before dispatch.

| Target | Bundle OS and ABI | Profiles | Image and machine settings |
| --- | --- | --- | --- |
| `gce-linux-cuda` | Linux x64 | GGUF CPU, CUDA, Vulkan. LiteRT CPU, GPU. | GPU-ready image and exact NVIDIA driver. Disk defaults to 40 GB (20–100 GB). |
| `gce-windows-cuda` | Windows x64 | GGUF CPU, CUDA, Vulkan. LiteRT CPU, GPU. | GPU-ready image and exact NVIDIA driver. Disk defaults to 60 GB (50–100 GB). |
| `gce-linux-arm64-cpu` | Linux arm64 | GGUF CPU and LiteRT CPU. | `t2a-standard-8`, arm64 image, omit `accelerator`, `driver_version`, and `gpu_ready_image`. Disk defaults to 40 GB (20–100 GB). |

The x64 targets check the NVIDIA driver even for CPU profiles. The arm64
target neither probes NVIDIA nor requires GPU tools. Build its desktop bundle
on Linux arm64 with the pinned Flutter SDK and retain the complete bundle layout.
Bake the image with Bash, Python 3, `jq` and `gcloud`. Select `linux-x64`,
`linux-arm64` or `windows-x64`. Use a new evidence directory outside the
checkout, and review the plan with `--dry-run` before running it.

```sh
bash tool/testing/validation/gce_images/bake_gce_image.sh \
  --target windows-x64 --project "$GCE_PROJECT" --configuration "$GCE_CONFIGURATION" \
  --zone "$GCE_ZONE" --image-name "$GCE_IMAGE" --evidence-dir "$GCE_EVIDENCE" --dry-run
```

The bake keeps the source disk identity, serial output, resulting image ID and
cleanup inventories. The Linux x64 image uses NVIDIA 580, Vulkan and CUDA 12
runtime libraries. The arm64 image uses Ubuntu and runs on CPU. The Windows
image uses the latest Server 2022 Datacenter base from the `windows-2022` family.
It installs the SHA-256-pinned NVIDIA GRID 621.40 driver on an L4, verifies the
driver after reboot, imports Windows Update root certificates and runs
`GCESysprep` before capture. Verify the resulting image on the intended guest
and backend before using it for qualification.

| Image | Numeric ID | Guest prerequisites |
| --- | --- | --- |
| `llamadart-validation-linux-x64-nvidia580-20261219` | `5501030850617847095` | NVIDIA L4, driver 580.196.07, CUDA 12 and Vulkan |
| `llamadart-validation-linux-arm64-20261219` | `4828434277664992622` | Tau T2A, Ubuntu 24.04 and CPU runtime libraries |

Set `iap_tag` to the rule's target tag. For example, to create the rule on the
configured network with the chosen project and account:

```sh
gcloud compute firewall-rules create llamadart-validation-iap --project "$GCE_PROJECT" --account "$GCE_ACCOUNT" --network "$GCE_NETWORK" --direction INGRESS --allow tcp:22 --source-ranges 35.235.240.0/20 --target-tags llamadart-validation-iap
```

Use `tool/testing/validation/gce.example.json` for legacy credit-only runs.
Verify that promotional credit applies to **all** expected costs, covers at
least twice the estimated run cost and remains valid for at least two hours.

Use `tool/testing/validation/gce_approved_charges.example.json` for explicit
out-of-pocket spend authorization. Record the authorization and current gross
pricing as evidence, and set the exact `billing_account` linked to the project.
The adapter checks that link before provisioning. Under `funding: "credit"`,
the same bounded budget can be used with a credit receipt that covers at least
twice the full batch estimate.

Verify the budget receipt within 15 minutes of dispatch. Set a fixed
`window_start` and `expires_at` at most 24 hours apart, with at least one hour
remaining. The journal reserves `maximum_run_usd` in rounded-up cents before
dispatch and rejects submissions exceeding `maximum_total_usd`, rounded down
to cents. Earlier budget-mode dispatches in the same project and window count
across all GCE targets, including failures and cancellations. Keep a shared run
journal for the batch. Budget reservations are a local submission control.
Include VM, disk, Windows licensing, IP and network costs in the estimate.

```sh
dart run tool/testing/validation.dart plan --target gce-linux-cuda --profile tiny-gguf-cuda --config .dart_tool/validation/gce.json --bundle .dart_tool/validation/bundles/linux --out .dart_tool/validation/plan.json
dart run tool/testing/validation.dart run --plan .dart_tool/validation/plan.json
```

The adapter records intent before creating one VM, requires provider-confirmed deletion
after 60 minutes, persists instance/disk IDs before setup, checks guest prerequisites,
uploads/checks the bundle over IAP, runs under a 20-minute watchdog, collects
results, deletes the owned VM/boot disk, and reads the inventories back.
On Windows the adapter starts a one-shot SYSTEM Scheduled Task so the wrapper
survives SSH disconnect. The task has a 25-minute limit, and a completed task
without the wrapper's exit-code file fails the run.
It creates no reusable volumes, static IPs or service accounts. An ephemeral
public IP provides outbound model download access and belongs in the cost estimate.
For a manual Linux arm64 guest run, use `sh run-remote.sh PROFILE cpu` from the
extracted bundle directory. Use a fresh extraction per profile.

Deletion is the default cleanup. **Stopped VMs can retain charged disks**; stopping
also clears the runtime deadline. Provider deletion deadlines and local finally
cleanup are complementary, not a zero-cost guarantee. If identity is uncertain,
cleanup refuses to delete a potentially unrelated resource, records UNKNOWN and
blocks another run. Credit-funded runs require independently verified credit
eligibility. An approved-charges run requires explicit spend authorization.

- The GCE `ubuntu-accelerator-2404-amd64-with-nvidia-580` image ships the
  NVIDIA driver but not the CUDA 12 runtime libraries (`libcudart.so.12`,
  `libcublas.so.12`) that `libggml-cuda.so` links; without them the CUDA module
  fails to load and llama.cpp runs on CPU. The stock image also lacks
  `libgomp1`, which every llama.cpp load needs.
- On the same image (g2-standard-4, L4), the NVIDIA Vulkan driver
  (`libnvidia-gl-580-server`) also needs `libglvnd0 libgl1 libegl1 libglx0`.
  Without them `vulkaninfo` finds no NVIDIA device and llama.cpp silently runs
  on CPU.
- A LiteRT GPU run that times out during the engine create can end with a
  SIGSEGV in the NVIDIA driver at process exit (exit 134), after the journal is
  complete. The journal's `case_timeout` and `cleanup ERROR` rows are the
  finding; the crash is tracked in
  [#2911](https://github.com/leehack/llamadart/issues/2911). With litert-lm-native
  `v0.20.1-2` and later, the engine whose creation outlived the timed-out
  dispose is freed when that creation returns, before the process exits; the L4
  result is recorded on that issue.
- Each `qwen35-litert-gpu` engine create appends about 0.5 GB of program cache
  beside the model on Linux, because the cache cannot be read back
  ([#552](https://github.com/leehack/llamadart/issues/552)); nine creates
  reached 4.8 GB. Size the disk for repeated runs or clear
  `*_mldrift_program_cache.bin`.
- Manual bootstrap used for the 2026-12-06 Linux L4 matrix (`g2-standard-4`,
  `ubuntu-accelerator-2404-amd64-with-nvidia-580-v20261205`):
  `apt-get install -y libgomp1 libglvnd0 libgl1 libegl1 libglx0 libnvidia-gl-580-server vulkan-tools`,
  then install NVIDIA's `cuda-keyring` package for `ubuntu2404`
  (`https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2404/x86_64/cuda-keyring_1.1-1_all.deb`)
  and `apt-get install -y cuda-cudart-12-6 libcublas-12-6; ldconfig`.
  `libnvidia-gl-580-server` is not on the stock image: `vulkaninfo` lists only
  `llvmpipe` without it.
- Zones: `us-central1-a` and `-c` were out of L4 capacity on that date; `-b`
  worked. `us-central1-f` has no `g2` shape.
- Container link checks for the CUDA and HIP modules:
  `docker/validation/Dockerfile.cuda-linkcheck` and
  `docker/validation/Dockerfile.hip-linkcheck`.

## Recovery and evidence

Offline reassessment of a saved remote run uses the prepared dependency graph:

```sh
# Prepare while online, before replay (root preparation is also required):
(cd packages/llamadart_validation && dart pub get)
# Invoke the source directly: `dart run` can implicitly resolve dependencies.
dart --packages=.dart_tool/package_config.json tool/testing/validation.dart reassess \
  --run-id qa-EXACT-ID --out /path/to/new-reassessment
```

`reassess` verifies the saved plan and complete bundle inventory, then copies raw
collections and previously extracted XCTest attachments into a new directory.
It uses the same journal normalization, runtime/profile binding, Android log
window and report policy as collection. It never calls a provider, resolves
packages, downloads inputs or invokes `xcrun`; xcresult attachments must already
be extracted. Missing package configuration fails with a preparation prerequisite.
The destination must be new and outside the saved run and bundle; original
journals, reports and lifecycle records remain unchanged. Old derived
`report/native.log` files are excluded and native evidence is rebound from raw logs.

`reassessment.json` separates replayed `assertions_passed` from `historical`
provider, collection, cleanup and error observations. Its combined `qualified`
requires both the replay and successful saved provider/completed collection/
verified cleanup without saved errors. This is no provider refresh or new device
run. An old catalog remains historical; Android LiteRT GPU proof remains
load-time delegate initialization, with no per-request GPU execution attribution.
This implements only #1019's offline entry point.


```sh
dart run tool/testing/validation.dart status --run-id qa-EXACT-ID
dart run tool/testing/validation.dart collect --run-id qa-EXACT-ID
dart run tool/testing/validation.dart cleanup --run-id qa-EXACT-ID
# Only after finding the exact ID in the provider console:
dart run tool/testing/validation.dart reconcile --run-id qa-EXACT-ID --remote-id EXACT-PROVIDER-ID
```

Use the ID printed in the saved plan (the placeholder above is not a valid ID).
OS locks serialize provider operations and release if the controlling process dies.
SIGINT requests cancellation; cleanup still runs after the current bounded provider
operation. Reusing a run ID cannot submit twice. A missing creation/submission
response is UNKNOWN, never permission to retry. If no remote ID was received,
inspect the provider console using the exact project/run label, preserve the
journal, and use `reconcile` before recovery; do not delete the journal to bypass
the blocker. Reconciliation checks the Firebase project/matrix/run label, the DDP
session name, run label, device and output bucket, or the
GCE numeric instance ID, zone, label and owned automatic boot disk. It cannot
replace an established identity and does not erase the original failure. Then
run `status`, `collect` and `cleanup`. Recovery commands never submit a replacement.

`orchestration.json` stores phase, exact IDs, provider state and collection state;
`cleanup.json` stores verified/unknown cleanup. `remote-summary.json` is the
combined verdict: provider success **and** validated Dart assertions/provenance
**and** complete retrieval **and** verified cleanup. Test-only report success
cannot override provider failure or unresolved infrastructure. Collection also
matches the source commit, cleanliness, hook hash and all runtime pins against
the uploaded bundle; desktop evidence must match its bundle manifest hash.

Each run exports `events.jsonl`, `manifest.json`, `results.json`, `junit.xml`,
`samples.csv`, and `summary.html`. HTML has case status/output, native decode TPS,
estimated visible-output TPS, TTFA, and median/min/max for three measured samples.
Warmup is retained but excluded from these comparisons. Missing counters are null;
chunks are never called tokens. Backend-native decode timing and retokenized
wall-time estimates stay in separate series. Three samples are informational,
not a performance regression gate or a cross-device ranking.

The reporter validates the embedded profile, derives its canonical mandatory case
inventory and effective configuration, and checks the journal against both. Hash
consistency alone is insufficient. Accelerator proof is derived from the backend;
an event flag cannot waive it. The current catalog grants no expected-unsupported
exemptions, so a producer cannot qualify a skipped case by setting
`expected_unsupported: true`. Old reports are evidence snapshots; revalidation
with a newer catalog must preserve the original and write a separate result.
Reimport requires `preparation.verified == true` and the exact model SHA256/byte
size from the profile. Historical desktop journals without runtime payload proof
retain their assertion results but are incomplete under the current qualification
gate; do not copy new verification flags into old journals.

A Vulkan device record prints a PCI bus id after the description when the
driver reports one and `(unknown id)` when it does not, as on Android; both
identify the device, and an `(unknown id)` record still needs a hardware name.

Explicit CPU rows reject contradictory GPU diagnostics. GGUF accelerator reports
require matching backend diagnostics plus positive native tensor offload and
compute allocations for all three successful loads. Device presence or requested
GPU layers alone does not qualify execution. LiteRT NPU uses the checked per-generation dispatch adapter described above.

LiteRT GPU on Android has load-time evidence only. Given a bound device log,
the reporter verifies placement as
`gpu_delegate_initialized_per_load_execution_unobserved` when the journal's
environment is Android and states `web: false`, its LiteRT-LM tag is
source-qualified (`0.18.0`, `0.18.0-1`, `0.18.0-2`, `0.18.0-3`, `0.18.1`, `0.18.1-1`, `0.18.1-2`, `0.18.1-3` or `0.18.1-4`), every
expected load case passes exactly once reporting a GPU backend, and the log holds N GPU
delegate initializations for the N expected load cases. Each of them has:

- one `Selected adapter` record, identical across loads, naming a recognized
  hardware vendor with `backend=Vulkan` and an `Integrated GPU` or
  `Discrete GPU` adapter type, and no software, CPU or basic-render name;
- one `Created a WebGPU environment.` record;
- as many delegate-kernel records (`Total N external tensors are used for
  delegate inputs and outputs`) as the `num_signatures` of that load's
  main-model `Loaded:` record. That record is the last one before the adapter
  selection and must declare more signatures than any other `Loaded:` record
  in the log; the embedding models' single-signature records follow it.

The log must be logcat `threadtime` records (`MM-DD HH:MM:SS.mmm PID TID L
tag: message`), which is what collection retains and what `--native-log` must
name for such a journal. Adapter and delegate-kernel records count only under
the `native` tag and `Loaded:` and environment records only under `litert`, as
LiteRT-LM 0.18.0 logs them on both devices. The same text under another tag,
such as a Dart `print` under `flutter`, a record without that prefix, or a
signature count that cannot be parsed leaves placement unverified.

Any of `GPU accelerator could not be loaded and registered`, `Some ops are not
accelerated`, `Failed to modify graph with delegate`, `VK_ERROR_`, `Validation
error` or `Falling back to CPU` anywhere in the log, under any tag, leaves
placement unverified. The list is not exhaustive: a failed load or generation
is expected to surface as a failed case. Accelerator registration and XNNPACK
records are ignored in both directions: a CPU run logs the same GPU
registration.

The evidence rests on two source rules read at LiteRT-LM
`b2f686e2ed4718fb84ec398a61dd59ca0f0aff27` and LiteRT
`26895c9fbcc25c43faa8c1a98cd1fd28951602c3`: the GPU executor requests the GPU
accelerator alone (`runtime/executor/llm_executor_settings_utils.cc`), and
LiteRT refuses to compile a model that leaves a node undelegated unless the CPU
accelerator was requested (`litert/runtime/compiled_model.cc`). Both were
re-read for `0.18.1` at LiteRT-LM `bda624851d74be34d4e1f7fac1fc4155939539c7` and
LiteRT `ca21dc99de51c76bdcc572afeea1dd937d3c9e5c`: the LiteRT-LM file is
unchanged, and LiteRT now counts every node that is neither a delegate nor a
dispatch op as undelegated, which can only fail more compilations. The
`0.18.1` Android WebGPU accelerator and Dawn libraries are byte-identical to
`0.18.0-3`; `0.18.1-1` and `0.18.1-2` add only XNNPACK CPU kernel patches;
`0.18.1-3` changes only the Windows runtime, and `0.18.1-4` patches only
LiteRT's CPU options identifier, which the compile rule reads only when the CPU
accelerator is requested. Re-read both rules before qualifying another LiteRT-LM tag. It
therefore shows that the main model
was fully delegated to that adapter at every expected load. The delegate-kernel
count is a consistency check on top of that compile rule, not proof by itself:
a `Loaded:` record does not name its model, so the main model is recognized by
its position and by declaring the most signatures.

The residual limits are:

- no generation request or sampler is observed; a device lost after load is
  visible only through failed cases or a logged marker;
- only the delegate initializations of the expected load cases are counted. A
  CPU engine the process creates elsewhere logs none of these records and is
  not observed;
- the accelerator mask is not logged. It is inferred from the requested
  backend and from the LiteRT-LM tag the journal reports about itself;
- LiteRT's undelegated-node check does not count subgraphs that delegation may
  skip;
- the ML Drift delegate is closed source, so what a delegate kernel executes
  on the adapter is not read;
- the shipped binary is not attested against the sources that were read;
- the embedding and end-of-audio/end-of-image models LiteRT-LM loads beside
  the main model are not covered: the fixture logs show an XNNPACK CPU
  delegate and no GPU delegate for them. Audio and vision encoders, which
  these runs did not load, are outside this evidence too.

LiteRT-LM `0.20.1-1` and `0.20.1-2` on Android prefer OpenCL whenever the
device has a GPU-type OpenCL device, and log no adapter. For those tags the reporter verifies the same placement label
from the OpenCL records instead, when the environment, the load cases, the log
format and the failure markers above hold, and every expected load has:

- one `OpenCL device: name=<name>, vendor=<vendor>, type=<type>` record under
  `litert` (added by the owner runtime in `0.20.1-1`, once per engine load),
  identical across loads, with `type=GPU`, a recognized hardware vendor in the
  name or vendor (a revision suffix such as `Mali-G715 r0p0` is accepted) and
  no software, CPU or virtual name;
- the load's delegate-kernel records and `Initializing OpenCL-based API from
  serialized data.` (or `from graph.`) records under `native`, as many
  initializations as kernels, and the same positive kernel count in every
  load. Each device record opens its load's window; a record before the first
  window leaves placement unverified. The count is a consistency check: the
  Qwen models log no `Loaded:` record to compare it with, and the Pixel 9 Pro
  and Galaxy S24 captures show two kernels per load.

`Selected adapter:` and `Created a WebGPU environment.` anywhere in the log,
or `Delegate kernel initialization failed`, `Failed to get or create delegate
OpenCL environment` or `OpenCL is not supported on this platform`, leave
placement unverified. The result also carries `gpu_api: OpenCL`, `device`,
`device_records`, `delegates_per_load` and `delegate_records`.

Three source rules, read at LiteRT-LM `12e5b654`, LiteRT `28e1e805` and ML
Drift `1b18771f` (the `v0.20.1` pins, unchanged at `0.20.1-2`, whose owner diff
adds only the engine slot), connect those records to the device:
the executor still requests the GPU accelerator alone and LiteRT still refuses
an undelegated node unless the CPU accelerator was requested
(`llm_executor_settings_utils.cc`, `compiled_model.cc`); LiteRT's unified GPU
accelerator selects OpenCL when a GPU-type OpenCL device exists and WebGPU
otherwise (`ml_drift_gpu_accelerator.cc`); and ML Drift's default device is the
first GPU of the first OpenCL platform, which nothing in LiteRT-LM overrides
(`cl_device.cc`, `delegate_opencl.cc`). The `0.20.1` tag and the wrapper
rebuilds before `0.20.1-1` log no device name at any level and stay
unqualified, as does WebGPU on Android at `0.20.x`. The residual limits above
apply, with ML Drift's delegate now open source in the LiteRT archive. A model
whose vision or audio encoders initialize GPU delegates outside the load
windows fails closed.

iOS (Metal, no adapter record), desktop and Web LiteRT GPU and browser
accelerator proof, and per-request execution proof on any LiteRT GPU path,
still require qualified evidence adapters; they remain incomplete
([#1019](https://github.com/leehack/llamadart/issues/1019)).

Normal model runs are opt-in. Model-free suite/provider tests run in CI. Before
claiming another platform qualified, attach the exact commit, model/backend,
command, provider/device identity, combined verdict, cleanup and native evidence.

LiteRT-LM interrupted cleanup: a Dart timeout or killed isolate does not forcibly interrupt a blocking native
call. CLI validation should use an outer process deadline and retain the timeout
and cleanup error in its results. Closing response ports must not be counted as
successful native cleanup. Requested GPU selection remains separate from verified
accelerator placement.

## Initial owned-machine observations (2026-09-17)

The portable macOS arm64 bundle ran outside the repository. Tiny GGUF CPU/Metal
completed inference/lifecycle/TPS, while native Unicode corruption remains tracked
in [#511](https://github.com/leehack/llamadart/issues/511). The tiny model's expected
SentencePiece leading space is an explicit fixture normalization; corrupted
Unicode is still a failure. A Web/WASM UI run preserved Unicode and proved
cancellation through the pinned delegate's explicit AbortError and successful
recovery. The CPU identity check recognizes the pinned WASM name only with zero
GPU layers and its CPU core metadata.
Web native-token counters were unavailable, so C10 stayed NOT_RUN.

Qwen3.5 GGUF also exposed native Unicode corruption and returned `Cedar17` for the
case-sensitive `cedar17` history oracle. LiteRT CPU ran 13/14 cases successfully
but answered `2` for `2 + 2`; retain the semantic failure and relate it to
[#509](https://github.com/leehack/llamadart/issues/509), without inferring the same
cause before a native reference comparison. These runs are diagnostics, not
release qualification or stable performance baselines.

## Maintained Firebase CPU pilot (2026-09-17)

Four physical executions used the unbilled Spark project. All reached terminal
provider states, artifacts were collected, and completion was verified. No GCE
VM was created. Android file pulls and iOS XCTest attachment export both recovered
complete quick-core journals when model preparation succeeded.

| Device / profile | Outcome | Median native decode TPS |
| --- | --- | ---: |
| Galaxy S24 / tiny GGUF CPU | 10 PASS, 1 FAIL: C02 Unicode corruption | 538.5 |
| iPhone 16 Pro / tiny GGUF CPU | 10 PASS, 1 FAIL: C02 Unicode corruption | 708.3 |
| Galaxy S24 / Qwen3 LiteRT CPU | Preparation ERROR; inference NOT_RUN | Unavailable |
| iPhone 16 Pro / Qwen3 LiteRT CPU | 13 PASS, 1 FAIL: C04 arithmetic returned `2` | 8.9 |

GGUF used native `v0.4.0`; LiteRT used `0.17.0-3`. Unicode matches
[#511](https://github.com/leehack/llamadart/issues/511); the arithmetic observation
matches [#509](https://github.com/leehack/llamadart/issues/509) and does not by
itself establish a Dart-layer defect. The three benchmark samples after warmup
remain available despite those independent assertion failures. Android is Debug
and iOS is Release; the tiny GGUF model is a packaging fixture, so these numbers
are not a device ranking or a comparison of backend performance.

The Android LiteRT attempt ended after 302 seconds during model download, before
any suite manifest or inference. Its old diagnostic recorded a closed connection
without partial byte progress. The corrected mobile host now has a ten-minute
download deadline and reports byte counts on timeout. The final iOS bundle used
that host, downloaded and verified the 614 MB fixture in about 65 seconds, then
ran the suite. The original failed Android attempt remains in the evidence;
the separately selected retry below establishes download recovery for one run.

The remaining mobile milestones are reliable preparation-error envelopes,
semantic-failure investigation, and the planned accelerator qualification packs.
These CPU observations do not qualify accelerator paths or a release.

### Android LiteRT CPU retry after Blaze upgrade

Run `qa-1789668430755373` / `matrix-2thou79z4k2ud` used the corrected clean
`b860bfe6c13958bede6df7088d1f53e05eac8f7c` Debug bundle on S24/API 36. It
downloaded the 614,236,160-byte Qwen3 model in 169.332 seconds, verified its locked
SHA256, and finished preparation in 175.961 seconds within the ten-minute
download deadline. This is one successful retry, not a network reliability rate.

The result was **13 PASS, 1 FAIL**: C04 arithmetic again returned `2` for `2 + 2`,
matching [#509](https://github.com/leehack/llamadart/issues/509). Median native
decode throughput was 12.34 TPS, estimated wall throughput 8.53 TPS, and visible
TTFA 2,054.97 ms across three measured samples after warmup. The provider recorded
232 seconds of test process time (four rounded free minutes), and collection and
completion were verified. The scheduled September 18 retry was paused to prevent
a duplicate. Qwen CPU is not the matched Gemma CPU control for the NPU pack.

## Galaxy S24 NPU pilot (2026-09-17)

Both installed apps used clean bundle source `2288eed19c482e7774df2c93b1e7d9a96e6e9c4e`,
Flutter 3.47.1, Debug mode, LiteRT-LM `0.17.0-3`, QAIRT `2.47.0.260601`, and the
locked `Gemma3-1B-IT_q4_ekv1280_sm8650.litertlm` model. The device reported
`SC-51E`, `SM8650`, arm64-v8a and API 36. Model and kit hashes were verified on
installation and per-generation synchronous vendor-call completions established
**NPU participation; CPU partition coverage unknown**.

| Execution path | Result | Native decode TPS, median | Estimated wall TPS, median | Collection/completion |
| --- | --- | ---: | ---: | --- |
| Direct native C API control | 8 PASS; NPU proof in 7 generations | 80.08 | 72.45 | COMPLETE / VERIFIED |
| Public llamadart API | 13 PASS, 1 FAIL; NPU proof in 14 generations | 82.27 | 72.24 | COMPLETE / VERIFIED |

These are three short 32-token measured generations after warmup, not a sustained
benchmark or evidence that one adapter is faster. Both use compiled NPU sampling
defaults: requested temperature/seed overrides are not applied, and effective
sampler values remain unknown. Native-control TTFT median was 36.37 ms; public
visible-answer TTFA median was 135.56 ms. They measure different boundaries and
must not be substituted for each other.

The public history case expected `cedar17` and returned 32 repeated `7` characters.
It remains FAIL and blocks public NPU qualification. Load, Unicode tokenizer
round-trip, raw generation, hello, arithmetic, cancellation/recovery, reload,
one-token output limit and invalid-path recovery passed. Track the exact inputs
and controls in [history investigation #513](https://github.com/leehack/llamadart/issues/513).
The native control does not yet test this history input, so its success does not
establish whether the failure belongs to Dart, the runtime, or the compiled model.

Native run `qa-1789667329901788` / `matrix-pt34kzd9mgxsa` used six seconds of test
process time; public run `qa-1789667821365130` / `matrix-21m98jmyipzo2` used 45 seconds.
Both were capped at ten minutes after a fresh project-wide free-minute check.
Each consumes one rounded free physical minute. All raw outputs, configuration,
provenance, timing samples and dispatch counters are retained with the run reports.
The matched Gemma CPU control, separate Unicode generation fixture and aggregate
NPU pack qualification remain outstanding; the Qwen CPU retry is independent.

The final project-wide inventory at 18:15 UTC found all seven September 17
physical executions complete, with no unresolved executions. Individually
rounded test times totalled **17 of the 30 free physical minutes**: 11 from the
earlier Spark runs and six from this three-run batch. The gross USD 6 journal
reservation is a dispatch guard, not a charge. No VM or custom storage bucket was
created. The default Test Lab result bucket is
[provided at no charge](https://docs.cloud.google.com/sdk/gcloud/reference/firebase/test/android/run#description),
and complete copies of the reports are retained locally.

### Native history replay on current main / LiteRT-LM 0.17.0-5

The follow-up control used clean source
`fb8d2beb4db65f1b8987d69022049b4d0ae4fbda`, including main
`21135e37dadf60882ea427db6078ccc90f84a28a`, with the same Gemma model, QAIRT kit
and S24/API 36. Runtime `0.17.0-5` was verified from the release archive through
the APK: its core SHA256 `502d017d8375c0796adf5f720da29fb1915b2a70103e3cf8f6e8e8880ac0f614`
becomes `5424262e8a396b1cc32813a5d3f061c0ccba06cdff2ddc61d5bfdc40a249d2c4`
after the reproduced Android NDK symbol-stripping operation.

Run `qa-1789670325547288` / `matrix-1serhazjregr5` completed **8 PASS, 4 FAIL**,
with no ERROR/NOT_RUN and NPU participation verified in all eleven generations.
Every history variant retained the exact, case-sensitive `cedar17` oracle:

| Direct native history control | Output | Verdict |
| --- | --- | --- |
| Normal system content plus prior messages | `Cedar17` | FAIL: capitalization |
| Public path's literal-JSON system content, same prior messages | 32 repeated `7` characters | FAIL |
| Prior messages without system content | `Cedar17` | FAIL: capitalization |
| Four text contents joined into one user prompt | `7777\n` | FAIL |

This reproduces degeneration without the public worker/streaming adapter on the
new runtime. The literal-system input conflicts with the C API's system-content
contract; normal content removed degeneration in this observed comparison, but
strict recall still failed. One generation per variant and unknown compiled
sampling do not establish a failure rate or isolate every cause. The native
conversation-creation snapshots showed no vendor calls for these controls, so
this result does not establish a separate initialization-prefill defect.
[#513](https://github.com/leehack/llamadart/issues/513) retains the exact setter
JSON and next controls: correct the serialization boundary, replay public Dart,
and compare a compatible Gemma CPU/model reference. No public `0.17.0-5` rerun
or production serialization change is claimed by this control.

The independent short benchmarks had median native decode 80.58 TPS, estimated
wall 71.71 TPS and native TTFT 37.05 ms. Collection was COMPLETE and terminal
cleanup VERIFIED. The provider recorded 46 seconds, consuming one rounded free
minute. The final 18:52 UTC project inventory found eight completed physical
executions, **18 of 30 free minutes used**, twelve remaining and no unresolved
executions. No VM was created or additional run scheduled.

### Public history replay after the system-content fix

Clean source `d0bd029b07e31649ab5760756dcc1841ba487282` corrects the service's
system-message boundary: pass plain joined text to the runtime, which JSON-encodes
it once for the C API. Literal JSON, quotes, newlines, Unicode, multiple and
empty system messages are covered; the existing history-order and unsupported
system-media assertions remain. Three regression assertions failed against the
old service. All 161 LiteRT VM tests, full repository analysis and changed-file
format checks pass, with every executable history-seeding line covered.

The one public API retest used the same S24, model hash, QAIRT kit and audited
`0.17.0-5` core as the preceding native control. Run `qa-1789672372212252`,
matrix `matrix-23gzng6la12qr`, completed **13 PASS, 1 FAIL**, with no ERROR/NOT_RUN,
complete provenance and NPU participation verified across fourteen generations.
`C06.history` now returns **`Cedar17`**, matching the canonical native control,
instead of the original repeated `7` output. The exact lowercase `cedar17`
oracle remains unchanged and failed; the NPU profile remains unqualified and
[#513](https://github.com/leehack/llamadart/issues/513) stays open. The history
request recorded 52 prompt tokens, four decoded tokens, two public chunks and
five completed vendor calls; CPU partition coverage is still unknown.

This fixes the demonstrated serialization contract mismatch and removes the
degeneration in this single public observation. It does not establish a failure
rate or attribute the remaining capitalization and combined-prompt failures to
model behavior, model conversion or the NPU runtime. A compatible Gemma CPU/model
reference and repeated controlled comparison remain the next diagnostic steps.
Compiled NPU sampling defaults are unknown; requested temperature/seed are not
applied by this path.

Three measured short benchmark samples after warmup gave median native decode
**77.84 TPS**, estimated wall **66.13 TPS** and time to first public output
**152.17 ms**. Native TTFT is unavailable on this public path. These benchmarks
assert bounded nonempty output, not number-list semantics, and the earlier
82.27 TPS sample is not a statistically controlled performance baseline.

Collection is COMPLETE and terminal cleanup VERIFIED. The test process took
46 seconds, consuming **one rounded free minute**. The 19:22 UTC project audit
found nine completed physical executions, **19 of 30 free minutes used**, eleven
remaining and zero unresolved executions. No paid test minutes were needed, no
VM was created and no further run was scheduled. The interactive report, exact
JSON, immutable usage receipt and runtime audit are retained under
`.dart_tool/validation/system-fix-20260917/` and the run's `report/` directory.

### Repeated Gemma CPU controls on macOS

The local CPU comparison uses clean source
`2b604775ac49f0532e2a0a9f34024c93d3998c10`, Apple M4 Max/macOS 26.6.2 arm64,
and LiteRT-LM `0.17.0-5`. The CPU artifact from the same pinned model repository
is `gemma3-1b-it-int4.litertlm`, 584,417,280 bytes, SHA256
`1325ae366d31950f137c9c357b9fa89448b176d76998180c08ceaca78bba98be`.
The core library SHA256 is
`42a1fa7cc0666ceda1bb00f864065e7b6bcae041234bd501ecc1c56de54b7530`, matching
the cached release archive and published release manifest's macOS smoke record.

Three fresh public-API processes each completed **13 PASS, 4 FAIL**, with no
ERROR/NOT_RUN and complete provenance. A separate local Python/ctypes diagnostic
used the upstream C API directly, without Dart, and repeated all four history
inputs three times with fresh engines. Its exact setter JSON matches the prior
NPU controls; its outputs match the public CPU path in all twelve comparisons.

| Input | Public CPU, each of three runs | Direct-native CPU, each of three repetitions |
| --- | --- | --- |
| Canonical system and prior history | `Cedar17` | `Cedar17` |
| Former public literal-JSON system content | 32 repeated `7` characters | 32 repeated `7` characters |
| History without system content | `Cedar17` | `Cedar17` |
| Combined user prompt | 32 repeated `7` characters | 32 repeated `7` characters |

Every row still fails exact `cedar17`. These failures therefore occur without
Qualcomm/NPU execution and without the Dart service, worker or streaming adapter.
This narrowed attribution but did not distinguish the converted model/tokenizer,
shared LiteRT runtime, and original model behavior. The subsequent original-model
and prompt comparison below narrows that boundary further; keep
[#513](https://github.com/leehack/llamadart/issues/513) open.

Both CPU paths use context 1280, four threads, max output 32, thinking enabled
and greedy decoding. The public requested top-k 40/temperature zero resolves to
top-k 1 in the service; the direct C API used TopP sampler type 2, top-k 1,
top-p 0.9, temperature zero and seed 1. NPU still has unknown compiled sampling.
Platform, artifact/conversion, maximum native context capacity, and sampling
differ between CPU and NPU. Do not treat their TPS ratio as accelerator speedup
or fill the S24 CPU row with this Mac evidence.

Across nine short public benchmark samples (three per run after separate
warmups), median native decode was **74.06 TPS**, estimated wall **67.46 TPS**,
and time to first public output **137.33 ms**. This is diagnostic throughput,
not semantic qualification. No Firebase run, VM or paid resource was created;
no cloud test minutes were consumed. The three run directories are
`.dart_tool/validation/runs/gemma-cpu-20260917-{1,2,3}`; comparison JSON,
direct-native script/results/logs and runtime/model audit are under
`.dart_tool/validation/gemma-cpu-20260917/`.

### Original Gemma and tokenizer reference (2026-09-17)

The original `google/gemma-3-1b-it` model at revision
`dcc83ea841ab6100d6b47a070329e1ba4cf78752` was acquired through existing authorized
access and verified against repository Git blobs/LFS hashes. Its safetensors file
is 1,999,811,208 bytes, SHA256
`3d4ef8d71c14db7e448a09ebe891cfb6bf32c57a9b44499ae0d1c098e48516b6`.
The local reference used Transformers 5.17.0, PyTorch 2.14.0, Tokenizers 0.23.2,
CPU float32, four threads, eager attention, greedy decoding, seed 1 and at most
32 new tokens. It used the model's original chat template and the exact four
role/content inputs from the prior direct-native control.

All four variants returned `cedar17\n` in each of three repetitions: **12/12 PASS**
under the existing trimmed, case-sensitive predicate. No assertion was relaxed.
This is a semantic reference, not a comparable speed or quantization benchmark.

The CPU LiteRT model embeds a SentencePiece tokenizer byte-identical to the
original: SHA256
`1299c11d7cf632ef3b4e11937501358ada021bbdf7c47638d13c0ee982f2e79c`.
For every input, the native conversation render exactly matches the original
prompt after accounting for BOS. The native tokenizer IDs plus metadata BOS ID 2
match the original Transformers input IDs. The pinned upstream session code adds
that BOS separately on the first turn; this comparison checks rendering and the
tokenizer API, not a trace of tensors passed to the executor.

The NPU tokenizer differs in IDs 256000–262143 (6,144 vocabulary entries), with
the same normalizer and core special-token IDs. None of the observed input IDs
uses those changed entries. That difference is not evidence of the cause; actual
NPU prompt tokenization was not captured in this local comparison. Both LiteRT
files use non-Jinja role affixes with BOS ID 2; the NPU metadata additionally
specifies the 1280-token limit.

These results rule out an impossible oracle and a mismatched CPU tokenizer file
for these inputs. They do not separate quantization/conversion effects from
LiteRT executor/runtime behavior. Continue #513 with a controlled alternative
conversion or upstream execution comparison; keep the strict failures and S24 CPU
gap open. No Firebase execution, VM or paid resource was used. Hash audits,
original inputs/token IDs/outputs, native rendered prompts, extracted tokenizer
metadata, dependency versions and comparison JSON are retained privately under
`.dart_tool/validation/gemma-reference-20260917/`.

The report validator was also tightened after five regression tests demonstrated
false qualifications from omitted obligations, conflicting rehashed settings,
invalid profiles, waived accelerator flags and self-granted unsupported status.
All 43 harness tests and 44 provider/input tests pass. Revalidating copies of the
three CPU journals and latest public/native S24 journals preserves their exact
verdicts and counts, with no new integrity problems; originals remain unchanged.

### Gemma3 quantization control and history fixture (2026-09-23)

Upstream `litert-lm-api==0.17.0` (macOS arm64 wheel, no llamadart code) ran the
four history variants on two files from the same repository revision, with a
greedy sampler, thinking enabled, context 1280 and 32 output tokens. The int4
`gemma3-1b-it-int4.litertlm` failed 12/12 exactly as above; the q8
`Gemma3-1B-IT_multi-prefill-seq_q8_ekv4096.task` (SHA256
`9fc939cf525890ea060a815c5cd4395a1496161e3930c3891891be9e255ac09f`) returned
`cedar17\n` 12/12, like the original model. The failures come from the int4
artifact, not the LiteRT executor. q8 ships only as `.task`, so this compares
published artifacts rather than one conversion varied by bit width.

The int4 artifact capitalizes lowercase word codes and degenerates on `cedar17`;
it recalls non-word codes exactly. `gemma3-litert-cpu` and `npu-qualcomm-sm8650`
therefore use code `K7Q2` with the same system, acknowledgement and question.
The original model and the int4 artifact each return `K7Q2` for all four
variants in three repetitions, and the public `gemma3-litert-cpu` run passes all
17 cases. The q4 SM8650 NPU artifact has not run this fixture.

## LiteRT-LM v0.18.0 device and GPU-host runs (2026-10-08)

Source `c385ef656`, LiteRT-LM `v0.18.0`, 15 validation cases per row. The
phones ran under Firebase Test Lab (Android Debug, iOS Release); the Windows
host was a GCE Windows Server 2022 x64 VM with an NVIDIA L4.

| Device / profile | Outcome |
| --- | --- |
| Galaxy S24 (API 36, Adreno 750) / Qwen3 0.6B LiteRT GPU | 1 PASS (load), 14 ERROR: `LlamaUnsupportedException`; cleanup PASS |
| Galaxy S24 / Qwen3 0.6B LiteRT `auto` (resolved GPU) | 1 PASS (load), 14 ERROR: `LlamaModelException`; cleanup PASS |
| Galaxy S24 / Qwen3 0.6B LiteRT CPU | 15 PASS |
| Galaxy S24 / Gemma 4 E2B LiteRT GPU | 15 PASS on the third attempt |
| Pixel 9 Pro (API 35, Mali-G715) / Qwen3 0.6B LiteRT GPU | 15 PASS |
| Pixel 9 Pro / Gemma 4 E2B LiteRT GPU | 15 PASS |
| iPhone 16 Pro (iOS 18.3) / Qwen3 0.6B LiteRT GPU | 15 PASS |
| iPhone 16 Pro / Gemma 4 E2B LiteRT GPU | 15 PASS |
| Windows x64, NVIDIA L4 (Direct3D 12) / Qwen3 0.6B LiteRT GPU, `dart run` | 15 PASS |
| Windows x64, NVIDIA L4 / Qwen3 0.6B LiteRT GPU, `dart build cli` bundle | 15 PASS |
| Windows x64 / Qwen3 0.6B LiteRT CPU | 15 PASS |

Both Galaxy S24 Qwen3 GPU failures log `Validation error: Binding size
(155582464) ... is larger than the maximum storage buffer binding size
(134217728)` and end the run normally, with no crash or process death in
logcat. The `auto` row used a local harness profile, so its journal records a
modified source tree. The first two Galaxy S24 Gemma 4 attempts stopped at the
harness's 10-minute deadline for the 2.6 GB model download, before any case.

No GPU row was harness-qualified when collected: none carried native placement
evidence the harness could consume, and the `dart run` Windows rows have no
portable-bundle payload verification. An Android run collected with a bound device log can now
carry the load-time delegate evidence described under Recovery and evidence;
these rows were not re-graded, and the iPhone and Windows rows have no such
evidence. The adapter is read from the native log on Android (`Adreno (TM)
750` and `Mali-G715`, both Vulkan) and Windows (`NVIDIA L4 ... Direct3D 12 ...
Discrete GPU`); the iPhone logs name no adapter. On Windows the GPU
accelerator and sampler import `webgpu_dawn.dll`, the packaged process mapped
it, and the native log has no Dawn validation error and the event log no
application crash.

Not run: a Flutter Windows desktop app, Linux GPU, Linux without a Vulkan ICD
([#572](https://github.com/leehack/llamadart/issues/572)), Android x64 and
iOS 16.

## LiteRT-LM `auto` CPU retry on Galaxy S24 (2026-11-10)

`chat-litert-auto` on a Galaxy S24 (`SC-51E`, API 36, Adreno 750) under
Firebase Test Lab: source `3f6338b50` (clean), LiteRT-LM `0.19.1-2`, Android
Debug, legacy Qwen3 0.6B artifact `555579ff…`, matrix `matrix-1da3zj25gmeu1`
([#1458](https://github.com/leehack/llamadart/issues/1458)).

- Each of the three engine creations (first use, `C09.reload`,
  `C12.recovery`) tried the GPU first. The runtime refused it with
  `FAILED_PRECONDITION`: an "Android GPU safety restriction" naming this
  driver's 134217728-byte `maxStorageBufferRange` and the model's
  155582464-byte constant. llamadart logged one
  `LiteRT-LM could not create a GPU engine under ComputeDevice.auto; retrying
  on the CPU` warning per engine and created a CPU engine. The warning came
  0.5-0.9 s after the load.
- `C01.load` reports `LiteRT-LM gpu` because engine creation is deferred; after
  the retry the model reports `LiteRT-LM cpu` with 0 GPU layers.
- 16 PASS and 1 NOT_RUN of 17 cases, with no crash or process death in logcat.
  Throughput about 8 tokens/s wall for 32-token outputs. `C08.cancel` is NOT_RUN because the cancelled request has no
  native counters; macOS CPU at this pin shows the same, so the CPU retry does
  not cause it ([#1903](https://github.com/leehack/llamadart/issues/1903)).
- An earlier attempt (`matrix-1tcmnx5y9bnqv`) stopped at the 10-minute model
  download deadline with 260777210 of 614236160 bytes, before any case.

## Android arm64 strict JSON Schema on CPU and GPU (2026-11-13)

`chat-app-litert-json-schema` (`integration_test/litert_lm_json_schema_e2e_test.dart`)
on Firebase Test Lab physical devices: Galaxy S24 (`SC-51E`, API 36, Adreno 750)
and Pixel 9 Pro (`caiman`, API 35, Mali-G715), Android Debug, LiteRT-LM
`v0.19.1-4`, Qwen3-0.6B (`c5f39b41…`) and Gemma 4 E2B (`18193810…`)
([#174](https://github.com/leehack/llamadart/issues/174)). Every run is graded
by the placement-aware verifier `plan-174-verify-run-v2.py` (kept with the
lane's evidence, not in this repository): adversarial control, sentinel, wide contract,
thinking (Gemma 4 reasons then returns the schema reply; Qwen3 is refused),
`length` cutoff, and a placement rule. A matrix SUCCESS is not a verdict.

CPU (Set A), built from clean `8b02e858` on LiteRT-LM `v0.19.1-4`; these
runs were not repeated on `v0.19.1-5` (six runtime library hashes equal across
bundles). Every verdict passes, and a CPU run logs no GPU placement record:

| Run | Device | Model | Matrix | Verdict |
| --- | --- | --- | --- | --- |
| Q1 | S24 | Gemma 4 E2B | `matrix-4cw1locmczjwa` | pass |
| Q2 | Pixel 9 Pro | Gemma 4 E2B | `matrix-3reobpfs0m0kb` | pass |
| Q3 | S24 | Qwen3-0.6B | `matrix-2nx5z8imv2k0n` | pass |
| Q4 | Pixel 9 Pro | Qwen3-0.6B | `matrix-2zvjhqdr0de42` | pass |
| Q5 | Pixel 9 Pro | Qwen3-0.6B, GPU | `matrix-31tdpnpwt4e1v` | pass (expected refusal) |

Q5 pinned the gate this change lifts: `ComputeDevice.gpu` on `android_arm64`
threw `Native JSON Schema chat is not qualified for the LiteRT-LM gpu backend
on android_arm64; load with ComputeDevice.cpu.` and created no engine.

GPU, through OpenCL (the chat app declares `libOpenCL.so`), from a diagnostic
export of `e9e9b7ec` with only that gate lifted. The proof of GPU execution is
the process's `Loaded OpenCL library with dlopen.` record, written by the
OpenCL top-k sampler on the first sampled step (absent on CPU runs), with no
GPU failure marker. The runtime has no CPU fallback for an explicit GPU load.

| Run | Device | Model | Matrix | Verdict |
| --- | --- | --- | --- | --- |
| P1 | S24 | Gemma 4 E2B | `matrix-2ookix0pxweon` | pass |
| P2 | Pixel 9 Pro | Gemma 4 E2B | `matrix-268m3krw5mqvq` | pass |
| P3 | Pixel 9 Pro | Qwen3-0.6B | `matrix-1sr0irhj7bn7z` | pass |
| P5 | S24 | Qwen3-0.6B | `matrix-37dakitvwn7l2` | pass |

P4 (S24, Gemma 4 CPU, `matrix-17qqq5s25xjpv`) passed with no GPU record. The
earlier S24 refusal of a Qwen3-0.6B GPU engine was measured on the WebGPU
route (Dawn's 128 MiB storage binding); on the OpenCL route P5 passed.

WebGPU route (app without the `libOpenCL.so` declaration), S24 with Gemma 4:
one hardware `Selected adapter:` Vulkan record, no OpenCL record, passed with
the `v0.19.1-5` Android runtime prepared in
[#1998](https://github.com/leehack/llamadart/issues/1998). Before `v0.19.1-5`
that route created the engine and failed the first generation.

Set B, on the PR head `a9c83d50` ([#2006](https://github.com/leehack/llamadart/pull/2006),
clean bundles for G1–G4, LiteRT-LM `v0.19.1-5`, `libLiteRtLm.so` `9926197b…`), graded with
the same verifier. Each OpenCL run logs one `Loaded OpenCL library with dlopen.`
record in the test process; W2c's app omits the `libOpenCL.so` declaration (a
diagnostic build with two local patches) and logs one Mali-G715 Vulkan
`Selected adapter:` record and no OpenCL record:

| Run | Device | Model | Route | Matrix | Verdict |
| --- | --- | --- | --- | --- | --- |
| G1 | S24 | Gemma 4 E2B | OpenCL | `matrix-1pazpgoveixfn` | pass |
| G2 | Pixel 9 Pro | Gemma 4 E2B | OpenCL | `matrix-3s1bjvwl8zpab` | pass |
| G3 | Pixel 9 Pro | Qwen3-0.6B | OpenCL | `matrix-156uu35j2hqqq` | pass |
| G4 | S24 | Qwen3-0.6B | OpenCL | `matrix-2lsagjnnx8p85` | pass |
| W2c | Pixel 9 Pro | Gemma 4 E2B | WebGPU | `matrix-1jad235n0mlpa` | pass |

Limits: the OpenCL record appears once per process, so it proves one sampled
step rather than each request; the shipped binary is not attested against the
sources read; the Pixel has no system-side GPU telemetry; Set B ran on a Debug app and the
CPU runs on `v0.19.1-4`. The runs cover one schema contract and two models, not every model or driver.

## Galaxy S24 LiteRT-LM CPU and OpenCL requalification

The fixed native and public service graph ran on Galaxy S24 SC-51E, API 36,
SM8650, from source `c35bd5ded9ba18dd31dd854ecb0087386d44d309`.
Test Lab matrix `5478981892550641608` (`matrix-3335g4hz2ur71`, run
`pr2133-litert0191-6-s24-20261121`) used the published LiteRT-LM `v0.19.1-6`
Android arm64 archive SHA-256
`2c1d9dfb62b02ef2a2c73f7bb4089f84a8c10363d8f2e36560263f62aa984fcb`.
The packaged `libLiteRtLm.so` matched the release digest
`c0ead005d1fda4dd9859bd5d3af5c179d30851c1319b7516f63bcac3a10a3d4e`.

The result matched the `v0.19.1-5` matrix `8700956042671373601`. All 20 cases
passed, six engine lifetimes closed, and all 12 corrected Qwen3-0.6B hello and
arithmetic replies matched byte for byte. Native GPU and public auto used
OpenCL with full `LITERT_CL` delegation (1306/1306 decode and 1358/1358 prefill);
corrected auto stayed on GPU in both lifetimes. Legacy auto fell back to CPU as
expected and had the same four hello and arithmetic semantic failures.

Both provider journal aliases matched SHA-256
`38a49f4103d9bc59eba9bd1af7e66afc9886eda4e5a96c72181e8d04a42f8d5b`
with final completion. As in the predecessor, standalone sidecars were absent
from the provider export. Replay verified 259 embedded captures and extracted
15 sidecars from the journal. Provider logcat corroborated the OpenCL graph
counts. The graph covers corrected Qwen3 C04, while Qwen3.5 fresh-engine parity
and the exact `Montréal 👋` fixture require separate device scenarios.

The same graph requalified the published LiteRT-LM `v0.19.1-7` bundle on
Galaxy S24 SC-51E, API 36, SM8650, from source
`19131ea459b2103283b262375c8c255be82554b1`.
[Test Lab matrix `5637049545946379077`](https://console.firebase.google.com/project/llamadart-cuda-qa-20260916/testlab/histories/bh.192ffd589740b368/matrices/5637049545946379077) (`matrix-2e8zwu0og6bi7`, run
`w2134a-litert0191-7-s24-20261121`) used Android arm64 archive
SHA-256 `ad437e55e0c2c56b0d76c4711923eca71b027bcdffee293b2b48ffe6de3a7d3a` and
`libLiteRtLm.so` SHA-256 `c55e4b66008f96b7775281302ddab46e6a68ef808c866d76ceb23fec76407b3e`.
It passed in one attempt.

All 20 cases passed and six engine lifetimes closed. The 12 corrected
Qwen3-0.6B hello and arithmetic replies matched the `v0.19.1-6` run byte for
byte, with the same four legacy semantic failures. Native GPU and corrected
auto used OpenCL with full `LITERT_CL` delegation, 1306/1306 decode and
1358/1358 prefill. The corrected auto route stayed on GPU across both
lifetimes.

The two provider journal aliases matched SHA-256
`2dcd81526363b3571a5f5dce29e886a5b029e21ce5b2146e6ec74db2daa238ea` and
included final completion. The export omitted standalone sidecars. Replay
verified 259 embedded captures and reconstructed 15 sidecars from the
journal. Provider logcat independently confirmed the OpenCL graph counts.

The `v0.20.0` Android arm64 candidate from owner `d73bca7c` passed the same
graph on Galaxy S24 SC-51E, API 36. [Test Lab matrix `5127024656427413663`](https://console.firebase.google.com/project/llamadart-cuda-qa-20260916/testlab/histories/bh.192ffd589740b368/matrices/5127024656427413663)
(`matrix-2emjwj2q3ld4o`, run `core021-litert020-s24-20261125`) used consumer
`c33f1cdc` and archive SHA-256
`93e00094fb080f4355ca3a385f71844e44376807fb2771600e1d6e0ad1b316e2`, which
matches the published asset. All 20 cases passed, and the 12 corrected
replies matched `v0.19.1-7` byte for byte. Corrected GPU and auto used
fully delegated OpenCL (1306/1306 decode and 1358/1358 prefill).

The same archive passed all 18 focused Qwen3-0.6B cases on a Pixel 9 Pro,
API 35, with the retained Dawn/Vulkan path. The test APK omitted the vendor
OpenCL library declaration to exercise Vulkan. The run reported neither
a Vulkan device loss nor a Dawn validation error.
[Test Lab matrix `6720190835810639683`](https://console.firebase.google.com/project/llamadart-cuda-qa-20260916/testlab/histories/bh.192ffd589740b368/matrices/6720190835810639683)

The published LiteRT-LM `v0.20.0-1` Android arm64 rebuild from owner
`fe03d1ea` passed the fixed graph on Galaxy S24 SC-51E, API 36.
[Test Lab matrix `5977616256567740191`](https://console.firebase.google.com/project/llamadart-cuda-qa-20260916/testlab/histories/bh.192ffd589740b368/matrices/5977616256567740191)
(`matrix-ffubswrw5wp7a`, run `core023-litert020-1-s24-20261201`) used consumer
`edef664a` and archive SHA-256
`ad2422846d3673a3c61fa8a5bd5093be0c38c8853ded2e1bf8fcdd23bb9552a2`.
All 20 cases passed, six engine lifetimes closed, and the 12 corrected
replies matched the `v0.19.1-7` baseline byte for byte. Provider logcat
corroborated full OpenCL delegation for native GPU and both corrected auto
lifetimes (1306/1306 decode and 1358/1358 prefill). Legacy auto fell back to
CPU and reproduced the four expected semantic failures.

Both provider journal aliases contained final completion and matched SHA-256
`e954739e0911cd9203b793d9a673fbe46d6d2032a65ea342d9a8a1aac7a8812f`.
The decoder verified 259 embedded captures and replayed the 15 sidecars
omitted by the provider export.

The published LiteRT-LM `v0.20.0-2` Android arm64 rebuild from owner
`c30a2423` passed the fixed graph on Galaxy S24 SC-51E, API 36.
[Test Lab matrix `9092458827520723184`](https://console.firebase.google.com/project/llamadart-cuda-qa-20260916/testlab/histories/bh.192ffd589740b368/matrices/9092458827520723184)
(`matrix-3ry1svkd8vg8g`, run `pr2612-litert020-2-s24-20261203`) used consumer
`2ecbb44d` and archive SHA-256
`65ce08ee4054d3ed2f59a5c7d446d44bc15aff815d3ee5da6846fec57e4df58e`.
All 20 cases passed, six engine lifetimes closed, and the 12 corrected
replies matched the `v0.19.1-7` baseline byte for byte. Provider logcat
corroborated full OpenCL delegation for native GPU and both corrected auto
lifetimes (1306/1306 decode and 1358/1358 prefill). Legacy auto fell back to
CPU and reproduced the four expected semantic failures.

Both provider journal aliases contained final completion and matched SHA-256
`2620142dae76a9e9e46ce4f6fa71f81b549a3e9424afa09ac8f962d8ae7d0e16`.
The decoder verified 259 embedded captures and replayed the 15 sidecars
omitted by the provider export.

## Android LiteRT-LM OpenCL placement on Pixel 9 Pro and Galaxy S24 (2026-12-07)

[#2864](https://github.com/leehack/llamadart/issues/2864): Developer Device
Platform runs of `chat-litert-gpu` at source `a3d7af88` (clean tree, LiteRT-LM
`0.20.1-1`, native `v1.1.1-1`), with the staged Qwen3-0.6B bundle
(`c5f39b41…`, 613,722,264 bytes) and the personal Device Platform project,
graded by the reporter with the device `logcat` as `--native-log`:

| Device | Session | Run | Result | OpenCL device record, three loads |
| --- | --- | --- | --- | --- |
| Pixel 9 Pro (`caiman-35`, API 35) | `session-f95b2528-d520-4702-9d62-2412cf635937` | `app-1796632050122021` | `qualified: true`, `accelerator_verified: true`, no gaps | `name=Mali-G715 r0p0, vendor=ARM, type=GPU` |
| Galaxy S24 (`e1q-36`, API 36) | `session-161a5c7c-e6a3-4aaa-ac1f-b1a186ef1f88` | `app-1796632070441276` | `qualified: true`, `accelerator_verified: true`, no gaps | `name=QUALCOMM Adreno(TM) 750, vendor=QUALCOMM, type=GPU` |

Each load logged two delegate-kernel and two OpenCL initialization records.
The trimmed logs and journals are
`packages/llamadart_validation/test/fixtures/android_logcat/{pixel9pro,galaxys24}-chat-litert-gpu-0.20.1-1.*`,
with the `0.20.1` Pixel run (no device record) as the unqualified control. A
diagnostic `gemma4-litert-gpu` run on the Pixel 9 Pro
(`session-7227bb22-4972-434c-97c7-edb4d4bd92bd`) also verified, with four
kernel records per load and no GPU delegate outside the load windows. The
fixtures replay binding and reporting; they do not qualify a new device run.

## Android LiteRT-LM OpenCL placement at 0.20.1-2 (2026-12-07)

[#2930](https://github.com/leehack/llamadart/issues/2930): the owner diff from
`v0.20.1-1` to `v0.20.1-2` adds only the engine slot (`native/bridge/engine_slot.*`,
its tests and symbol checks) and no OpenCL, delegate or pin change. Developer
Device Platform runs of `chat-litert-gpu` at source `17bc646f` (clean tree,
LiteRT-LM `0.20.1-2`, native `v1.1.1-1`), with the same staged Qwen3-0.6B bundle
and personal Device Platform project, graded with the device `logcat` as
`--native-log`:

| Device | Session | Run | Result | OpenCL device record, three loads |
| --- | --- | --- | --- | --- |
| Pixel 9 Pro (`caiman-35`, API 35) | `session-d843d3cc-0f4a-41ee-8924-70952e5e41f5` | `app-1796664808071780` | `qualified: true`, `accelerator_verified: true`, no gaps | `name=Mali-G715 r0p0, vendor=ARM, type=GPU` |
| Galaxy S24 (`e1q-36`, API 36) | `session-6260a102-f0ba-4053-9a4b-112c61678b0e` | `app-1796664816325360` | `qualified: true`, `accelerator_verified: true`, no gaps | `name=QUALCOMM Adreno(TM) 750, vendor=QUALCOMM, type=GPU` |

Each load logged two delegate-kernel and two OpenCL initialization records, as
at `0.20.1-1`. The trimmed logs and journals are
`packages/llamadart_validation/test/fixtures/android_logcat/{pixel9pro,galaxys24}-chat-litert-gpu-0.20.1-2.*`.
The fixtures replay binding and reporting; they do not qualify a new device run.

## Qwen3 LiteRT-LM Unicode (#554)

The native `chat-litert-cpu-unicode` and `chat-litert-gpu-unicode` profiles add
`C02.generate` to the quick sequence. The case requires exactly `Montréal 👋`,
thinking disabled with no thinking output, and a complete, ordered stream.
Both profiles lock the corrected 613,722,264-byte bundle with SHA-256
`c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108`.

On macOS arm64 with Apple M4 Max Metal and LiteRT-LM `v0.20.0`, the
`qwen3-litert-gpu-unicode` scenario returned `Hello! 😊` for the fixed token
IDs and `Montréal 👋` on the first chat request. The admitted 614,236,160-byte
legacy bundle (`555579ff2f4fd13379abe69c1c3ab5200f7338bc92471557f1d6614a6e5ab0b4`)
returned `Hello!ĠðŁĺĬ` for the fixed token IDs and failed the exact C02 reply
assertion.
The corrected bundle also passed all 18 focused-runner assertions, including
`C02.generate` after the quick sequence. That JIT run lacked portable-bundle
provenance and remained unqualified.

For a new physical-device run, build one bundle per backend. On Android arm64,
use [private model staging](#private-model-staging-for-android-instrumentation)
with `build --target android --profile <id> --model <verified-bundle>` and plan
`firebase-android`. For a physical iPhone, use `build --target ios --profile
<id>` with configured signing and plan `firebase-ios`. The app downloads and
verifies the same locked bundle on iOS. Collect the exact `C02.generate`
result, profile and runtime provenance, and adapter/delegate evidence for
each GPU run. Runs of the new profiles on both physical platforms are pending.

The Chrome 158 WebGPU text-history probe on Apple Metal loaded the corrected
bundle in direct JS and in the Dart adapter with `@litert-lm/core@0.20.0`.
Selected fields from the probe log:

```text
LITERT_TEXT_HISTORY_LOAD: directError=null, adapterError=null, execution=WebGPU, backendId=3
LITERT_TEXT_HISTORY_RESULT: directHistory="\n\nCEDAR", adapterHistory="CEDAR", adapterSystem="ORCHID"
Later session recall: Expected: contains 'CEDAR'; Actual: ''
```

Exact `C02.generate` is N/A on this browser path. After loading the same
bundle, the Web adapter rejects `enableThinking: false` before generation
with [`LlamaUnsupportedException`](../lib/src/backends/litert_lm/litert_lm_backend_web.dart):

```text
LiteRT-LM Web @litert-lm/core@0.20.0 chat does not expose thinking, template kwargs, language or template-clock controls. Use the model defaults.
```

The text-history probe establishes load and generation on this bundle and
backend. The Flutter Web validation host continues to reject native LiteRT
profiles. [#554](https://github.com/leehack/llamadart/issues/554)

## Linux x64 strict JSON Schema on CPU and GPU (2026-11-14)

`run_local_e2e.dart --scenario litert-lm-json-schema` on a GCE g2-standard-8
(Ubuntu 24.04, glibc 2.39, NVIDIA L4, driver 615.71.09, Vulkan 1.4.351,
`vulkaninfo` reports a discrete GPU), LiteRT-LM `v0.19.1-5`, source `ff6e028b`
with only `Abi.linuxX64: {'cpu', 'gpu'}` admitted
([#174](https://github.com/leehack/llamadart/issues/174#issuecomment-6877420141)):

| Model | Backend | Cases | GPU memory peak | Result |
| --- | --- | --- | --- | --- |
| Qwen3-0.6B (`c5f39b41…`) | CPU | 12 | 0 | pass |
| Qwen3-0.6B | GPU | 12 | 1744 MiB | pass |
| Gemma 4 E2B | CPU | 13 | 0 | pass |
| Gemma 4 E2B | GPU | 13 | 1127 MiB | pass |

The GPU rows match the CPU control on sentinels, scalar types, the wide
contract, unicode, history, cancel and reuse, and a `length` cut inside a
constrained string. Only driver 615.71 was tested (Dawn hides `shader-f16` on
NVIDIA Vulkan drivers older than 615.71). Linux arm64 and Windows x64 (D3D12)
GPUs remain unqualified.

## Windows x64 strict JSON Schema on CPU and GPU (2026-11-14)

`run_local_e2e.dart --scenario litert-lm-json-schema` on a GCE g2-standard-8
(Windows Server 2022, NVIDIA L4, NVIDIA GRID 596.86 WDDM), LiteRT-LM
`v0.19.1-5`, source `bf366a20` with only `Abi.windowsX64: {'cpu', 'gpu'}`
admitted (diff SHA-256 `721ba23c…7c077`)
([#174](https://github.com/leehack/llamadart/issues/174#issuecomment-6881250581)).
An extra probe loaded each family with debug logging: both logged `Selected
adapter: NVIDIA L4, arch=lovelace, vendor=nvidia, backend=Direct3D 12,
adapterType=Discrete GPU` and answered the unconstrained prompt.

| Model | Backend | Cases | GPU memory delta | Result |
| --- | --- | --- | --- | --- |
| Qwen3-0.6B (`c5f39b41…`) | CPU | 12 | 0 | pass |
| Qwen3-0.6B | GPU | 12 | 1766 MiB | pass |
| Gemma 4 E2B | CPU | 13 | 0 | pass |
| Gemma 4 E2B | GPU | 13 | 1169 MiB | pass |

Results tarball SHA-256: `40130115b0f3ad44cb7cc8d8b89d8da151ec24aaad5324b539811314c9de93b0`.
Only driver 596.86 was tested. `ComputeDevice.auto` on Windows runs on the CPU;
an explicit `ComputeDevice.gpu` that fails engine creation throws. The Linux
arm64 GPU remains unqualified.

## Android GGUF Vulkan native log (#2864, 2026-12-06)

`tiny-gguf-vulkan` on a Pixel 9 Pro (`caiman-35`, Mali-G715) through Google's
device provider, source `e47216d3` (clean), `llamadart-native` `v1.1.1-1`,
session `session-10edaccc-f737-4af1-872c-6ec98b8d3613`: PASSED, 15 of 15
cases. The pulled run directory held `events.jsonl`, `manifest.json`,
`preparation.jsonl`, `results.json`, `junit.xml`, `samples.csv`,
`summary.html` and the 21,690-byte `stderr.log`, which has three loads on
`Vulkan0 (Mali-G715) (unknown id)`, `offloaded 7/7 layers to GPU` and a
64.76 MiB `Vulkan0` compute buffer each, and no URL. The on-device
`results.json` and the host reporter (`report.dart --native-log`, exit 0)
both report `qualified` and `accelerator_verified` with no qualification
gap. Two earlier probe sessions showed why the file is group-readable: a
0600 capture was not pulled at all. No Adreno Vulkan capture exists yet. The
earlier probe's journal and log are replayed from
`packages/llamadart_validation/test/fixtures/android_stderr/`.

## iOS GGUF Metal native log (#3007, 2026-12-11)

`tiny-gguf-metal` on an iPhone 17 Pro (`iphone17pro-26-5`, Apple A19 Pro GPU)
through Google's device provider, source `433b2c60` (clean), `llamadart-native`
`v1.1.1-4`, session `session-adf22e51-c066-4348-a8ff-1a889ab1e64c`: PASSED,
15 of 15 cases. The pulled run directory held `events.jsonl`, `manifest.json`,
`preparation.jsonl`, `results.json`, `junit.xml`, `samples.csv`,
`summary.html` and the 167,187-byte `stderr.log`, which has three loads on
`MTL0 (Apple A19 Pro GPU) (unknown id)`, `offloaded 7/7 layers to GPU` and a
65.77 MiB `MTL0` compute buffer each, and no URL. The on-device
`results.json` and the host reporter both report `qualified` and
`accelerator_verified` with no qualification gap. The first
[#2871](https://github.com/leehack/llamadart/issues/2871) Metal rows had
reported `accelerator_evidence_missing` without this file. The run's journal
and log are replayed from
`packages/llamadart_validation/test/fixtures/ios_stderr/`.

## iOS device rotation (#2871, 2026-12-11)

Physical Device Run XCTest from clean `origin/main` `8e9765d4e` (Flutter 3.47.1,
Xcode 27.2, `llamadart-native` `v1.1.1-4`, LiteRT-LM `0.20.1-5`), one signed
bundle per profile reused across devices. Counts are PASS / FAIL / ERROR /
NOT_RUN. Every run in this rotation passed. The GGUF Metal rows qualified.
The pulled `stderr.log` has three loads on `MTL0` with
`offloaded N/N layers to GPU` and a compute buffer each
([#3007](https://github.com/leehack/llamadart/issues/3007)).

Cells without a prefix ran in this rotation. Prefixed cells are earlier runs
with their own pin and OS build. Phones are `iphone16pro-18-3` (installed iOS
18.3.2 where the receipt records it), `iphone17pro-26-5` (26.5.1 in this
rotation) and `iphonese3-26-3` (26.3.1).

| Profile | iPhone 16 Pro | iPhone 17 Pro | iPhone SE 3 |
| --- | --- | --- | --- |
| `tiny-gguf-metal` | 15/0/0/0, A18 Pro GPU | 15/0/0/0, A19 Pro GPU | 15/0/0/0, A15 GPU |
| `chat-gguf-cpu` (Qwen3.5 0.8B Q4_0) | wave 5, `v1.1.1-1`: 20/0/0/0 | wave 5, `v1.1.1-1`: 20/0/0/0 | 20/0/0/0 |
| `chat-gguf-metal` | 20/0/0/0, iOS 18.3.2 | 20/0/0/0, iOS 26.5.1 | 20/0/0/0 |
| `gemma4-gguf-metal` (Gemma 4 E2B Q4_K_S) | 20/0/0/0, iOS 18.3.2 | 20/0/0/0, iOS 26.5.1 | not run: 2,098 MB app limit |
| `qwen35-litert-cpu` | #3016, `0.20.1-3`, iOS patch unrecorded: 17/0/0/0 | #3016, `0.20.1-3`, iOS 26.5.2: 17/0/0/0 | 17/0/0/0 (iOS 18.4 at `0.20.1-3`: 17/0/0/0) |
| `qwen35-litert-gpu` | #3015, `0.20.1-4`, iOS patch unrecorded: 17/0/0/0, placement unverified | #3015, `0.20.1-4`, iOS 26.5.1: 17/0/0/0, placement unverified | 17/0/0/0, `accelerator_evidence_missing` ([#1019](https://github.com/leehack/llamadart/issues/1019)) (iOS 18.4 at `0.20.1-4`: 17/0/0/0, placement unverified) |
| `gemma4-litert-cpu` | wave 5, `0.20.1-3`, iOS 18.3.2: 17/0/0/0 | wave 5, `0.20.1-3`, iOS 26.5.2: 17/0/0/0 | not run: 2,098 MB app limit |
| `gemma4-litert-gpu` | not run: waits for litert-lm-native `v0.20.2`; wave 5, `0.20.1-3`: engine creation failed | not run, same | not run |

The iPhone SE 3 on iOS 18.4 (`iphonese3-18-4`) had `AVAILABILITY_NONE` for this
rotation, so `iphonese3-26-3` stands in; its Metal and `chat-gguf` rows are not
run there. Its earlier CPU and LiteRT rows stay as recorded in
[#2871](https://github.com/leehack/llamadart/issues/2871). The `tiny-gguf-cpu`
rows from earlier waves (`v1.1.1-1`) were not repeated. The longest provider
session was 372 s, for the staged 3 GB Gemma 4 push and run. The eleven sessions
cost about USD 4.08. No iOS 16.4 or iPad device is in the lab
([#2882](https://github.com/leehack/llamadart/issues/2882)).

## macOS arm64 matrix (#2868, 2026-12-07)

Apple M4 Max, 64 GB, macOS 27.2.1, Flutter 3.47.1, Dart 3.13.1. GGUF and
speech rows ran at `ab5a180b7a` (`llamadart-native` `v1.1.1-1`, LiteRT-LM
`0.20.1-1`); the LiteRT rows were rebuilt and rerun at
`17bc646f57` (LiteRT-LM `0.20.1-2`, after
[#2929](https://github.com/leehack/llamadart/pull/2929)). Each profile ran
serially from a desktop bundle with a fresh `--out`, a shared model cache with
SHA-256 equal to the locks, and no other heavy work on the host. The first
`gemma4-gguf`, `embedding-gguf` and `qwen3vl-gguf` attempts hit the 5-minute
model-download deadline on a slow link; the models were pre-fetched into the
cache and those rows rerun clean.

GGUF: 26 profiles, 24 qualified, 2 with a named gap. Every case of every
profile passed.

| Profile group | Backends | Result |
| --- | --- | --- |
| `tiny-gguf` (`cpu`, `metal`, `lifecycle`, `batching`), `chat-gguf`, `gemma4-gguf`, `decision-gguf`, `structured-gguf` | CPU and Metal where the profile has both | all qualified |
| `qwen3vl-gguf-cpu`, `embedding-gguf-cpu`, `multimodal-chat-gemma4-cpu` | CPU | qualified |
| `clock`, `diagnostics`, `lora`, `sampler`, `scoring`, `speculative`, `state`, `text-embedder`, `tokenization` (`-gguf-cpu`) | CPU | qualified; `sampler-gguf-cpu` passed 32/32, so no capability-gate failure |
| `embedding-gguf-metal` | Metal | 11/11 PASS, **not qualified**: `accelerator_evidence_missing` |
| `qwen3vl-gguf-metal` | Metal | 19/19 PASS, **not qualified**: `accelerator_evidence_missing` |

Both gaps log real Metal offload (`offloaded 25/25` and `29/29` layers), but
the verifier counts the extra `MTL0` and projector (`mtmd_context`) compute
buffers as additional loads and finds the records contradictory. Predicates
were not loosened. Tracked in
[#2934](https://github.com/leehack/llamadart/issues/2934).

LiteRT-LM: 11 profiles, 8 CPU rows qualified, 3 GPU rows functional only.

| Profile | Backend | Result |
| --- | --- | --- |
| `chat-litert-cpu`, `qwen35-litert-cpu`, `gemma4-litert-cpu`, `scoring-litert-cpu`, `speculative-litert-cpu`, `lora-litert-cpu`, `litert-qwen3-routing-cpu`, `litert-gemma4-routing-cpu` | CPU | all cases PASS, qualified |
| `chat-litert-gpu`, `qwen35-litert-gpu`, `gemma4-litert-gpu` | GPU | 17/17 PASS each, **not qualified**: `accelerator_evidence_missing` (LiteRT GPU placement evidence has no macOS shape, [#1019](https://github.com/leehack/llamadart/issues/1019)) |

Speech (diagnostic, never `qualified`):

| Pack | Backend | Result |
| --- | --- | --- |
| `stt` | CPU, Metal | `functional_pass`, 29 checks each |
| `tts` | CPU, Metal | `functional_pass`, 26 checks each |
| voice round trip (STT, Gemma 4 CPU, TTS) | CPU | `functional_pass`; microphone, playback and listening are `NOT_RUN` by design |
| `litert-asr` | CPU | `functional_pass=false`: 20 of 22 checks pass; `peak_memory_bound` (1.27 against a 1.1 budget) and `leak_slope_bound` (15.3 MB per cycle against 7.34) fail, reproduced on a rerun and at `312cbde8` |

The `litert-asr` footprint grew because libmalloc cached freed blocks. With
`MallocLargeCache=0`, all 22 checks passed
([#2937](https://github.com/leehack/llamadart/issues/2937)). The packaged
`validation-voice-round-trip` scenario timed out downloading its chat model;
the same `validation.dart voice` command with the cached Gemma 4 file passed.

## Windows x64 NVIDIA L4 matrix (#2869, 2026-12-07)

Commit `e7aa02581ed4` (`origin/main`, #2928), `llamadart-native` `v1.1.1-1`,
LiteRT-LM `0.20.1-1`, Dart 3.13.1. Bundle: the
`validation-desktop-Windows-X64-e7aa02581ed4…` artifact of the `Validation
bundles` run [47861573072](https://github.com/leehack/llamadart/actions/runs/47861573072),
`bundle.tar.gz` SHA-256
`a375696e45e61ba443627fa6c24f12a1909f7627cb9c46178a817d7c334aaec3`. The
bundle ships `cudart64_12.dll`, `cublas64_12.dll` and `cublaslt64_12.dll`, so
the VM needs no CUDA toolkit and the `tiny-gguf-cuda` negative control does not
apply on Windows.

VM: `g2-standard-8` with one `nvidia-l4` in `us-central1-b`, Windows Server
2022 Datacenter build 20348, 150 GB `pd-balanced`,
`--maintenance-policy=TERMINATE --max-run-duration=5h
--instance-termination-action=DELETE`, 2.45 h, about $3.3 at list price. The
instance, its disk and the temporary SSH firewall rule were deleted and the
instance, disk, address, image and snapshot lists re-read empty. Driver:
NVIDIA GRID/vGPU 21.1 `621.40` (`nvidia-smi`: `NVIDIA L4`, WDDM; `dxdiag`:
card `NVIDIA L4`, DDI 12, feature level 12_2). The project has no
`NVIDIA_L4_VWS_GPUS` quota, so the plain `nvidia-l4` accelerator is used.

Result: 15 of 18 profiles qualified (12 of 12 GGUF, 3 of 3 LiteRT CPU). Each
GGUF GPU row logs `offloaded N/N layers`, a positive `CUDA0` or `Vulkan0`
compute buffer on every load and `NVIDIA L4`, and verifies placement.

| Profile | CPU | CUDA | Vulkan | Cases |
| --- | --- | --- | --- | --- |
| `tiny-gguf` | qualified | qualified (7/7 layers) | qualified (7/7) | 15 PASS each |
| `chat-gguf` | qualified | qualified (25/25) | qualified (25/25) | 20 PASS each |
| `decision-gguf` | qualified | qualified (29/29) | qualified (29/29) | 8 PASS each |
| `gemma4-gguf` | qualified | qualified (36/36) | qualified (36/36) | 20 PASS each |

| Profile | Backend | Result |
| --- | --- | --- |
| `chat-litert-cpu`, `qwen35-litert-cpu`, `gemma4-litert-cpu` | CPU | 17/17 PASS, qualified |
| `chat-litert-gpu`, `gemma4-litert-gpu` | GPU (Direct3D 12) | 17/17 PASS, **not qualified**: `accelerator_evidence_missing` ([#1019](https://github.com/leehack/llamadart/issues/1019)) |
| `qwen35-litert-gpu` | GPU (Direct3D 12) | 17/17 PASS, **not qualified**: `accelerator_evidence_missing` and `journal_or_lifecycle_incomplete` (engine cleanup timeout, [#2942](https://github.com/leehack/llamadart/issues/2942)) |

Speech, functional only: `stt` passed on CPU, CUDA and Vulkan; `tts` passed on
CPU and CUDA; `tts --backend vulkan` failed `leak_slope_bound` once (14.1 MB
per cycle against 7.34) and passed two reruns ([#2943](https://github.com/leehack/llamadart/issues/2943));
`litert-asr` passed on CPU.

Findings: a second process failing to map a cold LiteRT-LM weight cache
([#2940](https://github.com/leehack/llamadart/issues/2940)) and
`run-remote.ps1` reporting success for unqualified profiles
([#2941](https://github.com/leehack/llamadart/issues/2941)); the verdicts
above come from `results.json`, not exit codes. The other two are linked in
the rows above.

### Windows L4 bootstrap

1. Create the instance with metadata `enable-windows-ssh=TRUE` and
   `sysprep-specialize-script-cmd=googet -noconfirm=true install
   google-compute-engine-ssh`, plus a `windows-startup-script-ps1` that
   downloads and installs the driver. Open tcp:22 from the operator address
   only, and delete the rule afterwards. Stock-outs are common: retry across
   `us-central1-a`, `-b` and `-c`. `gcloud compute ssh` lands in `cmd.exe`;
   `gcloud compute scp` needs `--scp-flag=-O`.
2. Download the driver with `curl.exe -L`, not `Invoke-WebRequest`, whose
   progress bar slowed the 817 MB installer to about 1 MB per minute:

   ```powershell
   $ver = '621.40'
   $uri = "https://storage.googleapis.com/nvidia-drivers-us-public/GRID/vGPU21.1/${ver}_grid_win10_win11_server2022_server_2025_dch_64bit_international.exe"
   curl.exe -sS -L -o C:\w\nvidia-grid.exe $uri
   Start-Process C:\w\nvidia-grid.exe -ArgumentList '-s','-noreboot' -Wait
   Restart-Computer -Force
   ```

   List `gs://nvidia-drivers-us-public/GRID/` for the current Server 2022
   installer, compare its SHA-256 with the bucket's `.sha256` file, and record
   the version installed. After the reboot check `nvidia-smi` and
   `dxdiag /t`.
3. Import the Windows Update root certificates before any model download. The
   stock image fails every Dart download with `CERTIFICATE_VERIFY_FAILED`:

   ```powershell
   certutil -generateSSTFromWU C:\w\roots.sst
   Import-Certificate -FilePath C:\w\roots.sst -CertStoreLocation Cert:\LocalMachine\Root
   ```
4. Copy the bundle with `gcloud compute scp --scp-flag=-O` and extract it with
   `tar xzf bundle.tar.gz --strip-components=1`. Run each profile from a fresh
   copy of the extracted bundle, with `mklink /J model-cache` pointing at one
   shared directory, through the bundle's `run-remote.ps1 <profile>`. A process
   started with `Start-Process` over SSH dies with the session, so run the
   matrix as one long-lived `gcloud compute ssh --command`, skipping profiles
   that already have results.
5. Speech needs a Dart SDK, a checkout of the commit (a source zip works; the
   VM has no git), `dart pub get` in `packages/llamadart_validation`, and
   Python on `PATH`: `validation.dart speech` runs
   `tool/testing/validation/process_host.py`. The embeddable Python 3.12 zip is
   enough. Preparation takes about 10 minutes.

### LiteRT-LM cache-lease recipe on Windows

The recipe moved from [#514](https://github.com/leehack/llamadart/issues/514)
and covers the lease and prune code in
`lib/src/backends/litert_lm/litert_lm_cache.dart`
([#552](https://github.com/leehack/llamadart/issues/552)). Start two processes
that share one cache directory, the second about 20 seconds after the first,
and snapshot the directory (`Get-ChildItem` names, sizes, times) every 5
seconds while they run.

- Two copies of the validation bundle sharing `model-cache`, both running
  `chat-litert-gpu`, never take a lease: on Windows the validation profiles set
  no `liteRtLmCacheDir`, so the effective cache directory is `null` and the
  lease and prune are skipped. Both runs completed with no sharing error. Pass
  an explicit `LiteRtLmModelParams(cacheDir: ...)` from a small Dart program
  that holds the model for a fixed time to exercise the lease.
- Qwen3 0.6B (`chat-litert` model), cold shared cache: each process held its
  own `.llamadart_litert_lm_lease_<pid>_<token>` and `.lock`, both were gone 10
  seconds after exit, and the directory ended at 602,869,272 bytes.
- Qwen3.5 0.8B, cold shared cache, run twice: the second process failed both
  times with `Could not map file ... weight_cache.bin: Access is denied` after
  the first process was still writing the cache. The lease only protects
  against pruning. Tracked in
  [#2940](https://github.com/leehack/llamadart/issues/2940).
- Prune with a lease held, using a 256 MiB cap because the default 1 GiB cap
  was not reached (largest program cache 1.02 GB): a process holding a 540 MB
  Qwen3.5 program cache was not pruned by a second process loading Qwen3 under
  the cap, and a third process deleted that cache once the first had exited.

## Galaxy S24 and Pixel 9 Pro on Developer Device Platform (#2870, 2026-12-11)

Pixel 9 Pro `caiman-35` (API 35, ARM Mali-G715) and Galaxy S24 `sc-51e-36`
(API 36, Qualcomm Adreno 750), one profile per session, debug APKs. The
`sc-51e-36` S24 was allocated every time, so no `e1q-36` substitution was
needed. Every session finished with collection `COMPLETE` and cleanup
`VERIFIED`. Spend is estimated from provider session wall time at $0.083 per
minute: about $20.77 across the Android waves, including $3.76 for the
December 11 refresh. Sources: wave 1 `ab5a180b7a`, wave 2 `f7766c1917`, wave 3
`cee9754555`, #2939 confirmations `24f772d513` and `b0a05f5a93`, wave 4b
`4b058fe697`, wave 4c `e19eaa6db0`, wave 5 `70356565b1` and wave 6 `226e7c5986`.
Waves 1 to 3 and the #2939 confirmations ran llama.cpp native `v1.1.1-1`; waves
4b to 5 ran LiteRT-LM `v0.20.1-3`; wave 6 ran the current pins, llama.cpp native
`v1.1.1-4` and LiteRT-LM `v0.20.1-5`.

| Profile | Pixel 9 Pro | Galaxy S24 |
| --- | --- | --- |
| `chat-gguf-cpu` | 20/20 PASS, qualified | 20/20 PASS, qualified |
| `chat-gguf-vulkan` | 20/20 PASS, qualified (`offloaded 25/25 layers`, 497.02 MiB `Vulkan0` compute buffer on three loads) | 20/20 PASS, **not qualified**: `offloaded 0/25 layers`, `accelerator_evidence_missing` |
| `gemma4-gguf-cpu` | 20/20 PASS, qualified | wave 6 at `v1.1.1-4`: 20/20 PASS, qualified (`C08.cancel` 16.2 s, `C08.overlap` 17.5 s) |
| `gemma4-gguf-vulkan` | wave 6 at `v1.1.1-4`: 20/20 PASS, qualified (`Vulkan0 (Mali-G715)`, `offloaded 36/36 layers`, 524.01 MiB compute buffer on three loads; `C08.cancel` 70.8 s, `C08.overlap` 90.7 s) | 20/20 PASS, **not qualified**: `offloaded 0/36 layers`, `accelerator_evidence_missing` |
| `qwen35-litert-cpu` | `v0.20.1-3`: 17/17 PASS, qualified | `v0.20.1-3`: 17/17 PASS, qualified |
| `qwen35-litert-gpu` | `v0.20.1-3`: typed `LlamaUnsupportedException` refusal, 1 PASS, 15 ERROR, 1 `NOT_RUN`, no abort ([#2946](https://github.com/leehack/llamadart/issues/2946)) | wave 6 at `v0.20.1-5`: 17/17 PASS, qualified (Adreno 750 OpenCL on three loads, cleanup `PASS` in 10.5 s) |
| `gemma4-litert-cpu` | `v0.20.1-3`: 17/17 PASS, qualified | `v0.20.1-3`: 17/17 PASS, qualified |
| `gemma4-litert-gpu` | wave 6 at `v0.20.1-5`: 17/17 PASS, qualified (Mali-G715 OpenCL on three loads) | wave 6 at `v0.20.1-5`: 17/17 PASS, qualified (Adreno 750 OpenCL on three loads) |

Qualified OpenCL rows verify delegate initialization per load, not per-request
execution. The Pixel `qwen35-litert-gpu` refusal is a named gap, not a
regression: the locked Qwen3.5 0.8B int8 model cannot create an OpenCL engine
on the Mali-G715 until [LiteRT-LM #4178](https://github.com/google-ai-edge/LiteRT-LM/issues/4178)
is fixed, and the row was not rerun at `v0.20.1-5`. The Galaxy Vulkan gap is
the Qualcomm proprietary-driver refusal
([#2348](https://github.com/leehack/llamadart/issues/2348)), also a named gap,
and the Mali GPU layer offload flags stay in
[#2413](https://github.com/leehack/llamadart/issues/2413).

Wave 6 builds came from clean `226e7c5986`. Each APK's arm64 libraries matched
the published `llamadart-native-android-arm64-v1.1.1-4.tar.gz` (SHA-256
`c6df9ce6a559a34e0063f0864ba93e306c639f390dd7c391c7d2de87be02b00a`) and
`litert-lm-native-runtime-android-arm64-v0.20.1-5.tar.gz` (SHA-256
`75c10423638c7e52806ce31e338ebbaf9752e8c8c8eea5620491dd9d3ea94d20`) byte for
byte after the NDK `llvm-strip --strip-unneeded` that Android packaging applies.
The sessions were `session-51478a8c-f49f-46be-8579-b2c2035b22da`
(`gemma4-gguf-vulkan`, Pixel), `session-9d0bb44f-22d6-47ca-bb76-df16445ed154`
(`gemma4-gguf-cpu`, Galaxy), `session-71a658ca-e349-4ec4-8066-77838d4bd8b4`
(`gemma4-litert-gpu`, Pixel), `session-81a4c766-7987-4ef9-80b8-8daa1aa7d038`
(`gemma4-litert-gpu`, Galaxy) and `session-f44aa198-4785-4250-8a66-4531fe48c22a`
(`qwen35-litert-gpu`, Galaxy). A first Galaxy `qwen35-litert-gpu` submission,
`session-4f386a49-c9f5-4757-bb48-225caeb107c0`, failed before any case ran:
the on-device Hugging Face download received 601,852,596 of 963,184,864 bytes
before its fixed 10-minute deadline. The rerun staged the verified model
(SHA-256 `684d4d34adf7176eb47f6026ff65c33d42584737254e5524a8d1ad62edc21b98`)
instead. The Gemma 4 GGUF cancel timeouts
([#2939](https://github.com/leehack/llamadart/issues/2939)), the Galaxy
`gemma4-gguf-cpu` polling `TimeoutException`
([#2948](https://github.com/leehack/llamadart/issues/2948)), the Qwen3.5 GPU
cleanup timeout ([#2942](https://github.com/leehack/llamadart/issues/2942)) and
the Pixel abort ([#2946](https://github.com/leehack/llamadart/issues/2946)) seen
in earlier waves are all closed. The Pixel refusal receipt is
`session-60337575-ee42-404e-8915-3f8027e5cf4c`: zero Scudo errors, aborts or
tombstones, and the run reached `run_end` with cleanup `PASS`.

Rows without a pin ran llama.cpp native `v1.1.1-1`. Every primary profile now
has a qualified result or a named gap on both devices; the rows still on an
earlier pin are the four `chat-gguf-*` rows, the Pixel `gemma4-gguf-cpu` row, the
four LiteRT CPU rows and the Pixel `qwen35-litert-gpu` refusal.

## Planned platform/backend coverage

Inspect the model/use-case coverage catalog without downloading models or
starting cloud resources:

```bash
dart run tool/testing/validation.dart coverage
dart run tool/testing/validation.dart coverage --platform android-arm64 --backend npu
dart run tool/testing/validation.dart coverage --use-case stt
dart run tool/testing/validation.dart coverage --use-case tts
```

This JSON is a planning inventory, not a qualification report. `NOT_RUN` means
execution evidence is still required; `UNVERIFIED` identifies an artifact or
compatibility gap; `UNSUPPORTED` identifies a current runtime/API boundary.
Actual results remain in collected run reports. The catalog never emits PASS.

Generate a local heatmap from retained run reports:

```bash
dart run tool/testing/validation.dart aggregate \
  --runs .dart_tool/validation/runs --out .dart_tool/validation/coverage
```

The input is a directory containing one subdirectory per run. The command
reads `report/results.json` and the lifecycle receipt from collected remote
runs, or `results.json` from local and portable runs. It writes
`coverage.json` and `coverage.html` to a new directory outside the inputs.
The `coverage` platform, backend and use-case filters also apply to `aggregate`.

Each cell shows the strongest saved verdict for the exact planned profile and
platform. Expand it to see every matching run, including failures and named
gaps. Remote qualification requires successful collection, assessment, provider
result and verified cleanup. Rows without matching evidence retain their
planning reason. An explicit issue-backed exemption is marked exempt.
Unmatched reports are listed separately. Standalone speech and image reports
currently have no matching text-journal profile binding. Reported qualification
is historical and belongs to the recorded configuration, artifact and runtime.
Aggregation runs offline and applies no performance thresholds.

Gemma 4 E2B and Qwen3.5 0.8B are primary chat families. Gemma 4 Tensor G5 and
Qualcomm SM8750 NPU rows require immutable artifacts and matched vendor kits
before executable profiles can be added. SM8750 does not qualify S24 SM8650.
Existing Gemma 3 NPU profiles remain separate legacy controls. No Qwen3.5 NPU
combination is established; Apple, desktop and Web NPU paths are unsupported.

Dedicated STT/TTS models are required exceptions to the primary chat families.
GGUF Qwen3-ASR and Qwen3-TTS need separate platform/backend execution evidence.
Typed LiteRT ASR is native CPU-only; LiteRT TTS and NPU speech are unsupported.
Current TTS produces complete audio, not playable streaming chunks. Speech
quality, real-time factor and app microphone/playback checks remain separate
from chat token throughput and accelerator availability.

The catalog regressions run in the existing `validation-harness` local E2E
scenario and private package tests. Candidate rows cannot be passed to the
builder as runnable profiles; existing model-lock and NPU preflight requirements
remain mandatory. Browser/delegate and device-specific model memory checks are
still required for every actual run.

### Native video input

On macOS, Linux and Windows, llama.cpp accepts `LlamaVideoContent` as encoded
bytes or a local file with a vision projector, `llamadart-native` `v1.2.0-3`
or later with the desktop video API, and `ffmpeg` and `ffprobe` on PATH.
Check `await engine.supportsVideo` after loading the projector. The
`desktop-video-smoke` local E2E scenario checks file and byte parity with
Gemma 4 using a generated clip. The sealed [Catalog 31 desktop video pack](#catalog-31-desktop-video-input)
also checks sampling rates, the frame cap, and an answer from the later frames.

The built-in Android, iOS and Web paths and native LiteRT-LM refuse video.
Native LiteRT-LM bundles can accept images and audio when the bundle supports
them. On Web, use the llama.cpp WebGPU bridge with a vision projector for
extracted frames.

### Primary model profiles and runnable speech packs

Gemma 4 E2B now has immutable `gemma4-gguf-{cpu,metal,vulkan,cuda}` and
`gemma4-litert-{cpu,gpu}` text profiles. Qwen3.5 0.8B retains the existing
`chat-gguf-*` Q4_0 profiles and adds `qwen35-litert-{cpu,gpu}` INT8 profiles.
The new profiles disable thinking, retain strict core predicates, and record
resolved sampling and TPS with the existing reporter. The GGUF chat profiles
select `focused` with `tools`, adding C07.tools and C07.tools.auto_text. Native
LiteRT profiles are not Web or NPU artifacts. Multimodal/projector profiles
remain separate work.

```bash
dart run tool/testing/validation.dart local --profile gemma4-gguf-cpu --model /models/gemma-4-E2B-it-Q4_K_S.gguf
dart run tool/testing/validation.dart speech --pack stt --backend cpu --out /tmp/new-stt-run
dart run tool/testing/validation.dart speech --pack tts --backend cpu --out /tmp/new-tts-run
dart run tool/testing/validation.dart speech --pack litert-asr --backend cpu --model /models/moonshine_tiny_5s_i8.tflite --tokenizer /models/moonshine_tokenizer.json --out /tmp/new-litert-asr-run
dart run tool/testing/validation.dart voice --chat-profile gemma4-gguf-cpu --chat-model /models/gemma-4-E2B-it-Q4_K_S.gguf --out /tmp/new-voice-run
```

GGUF speech downloads or verifies the locked Qwen3-ASR/Qwen3-TTS model and
projector. Dedicated LiteRT ASR requires supplied files matching the checked-in
Moonshine model/tokenizer hashes; immutable source URLs are in
`packages/llamadart_validation/assets/speech/litert-asr.json`.
Every entry point runs under the existing subprocess host's 15-minute deadline.
The `validation-speech-stt`, `validation-speech-tts`,
`validation-speech-litert-asr` and `validation-voice-round-trip` scenarios are
registered in the local E2E runner; use `--model-path`, `--mmproj-path`, or
`--tokenizer-path` to reuse local inputs. The voice scenario uses Gemma 4 CPU;
the direct command also accepts the other primary CPU chat profiles.

Speech reports contain per-case PASS/FAIL/SKIP/NOT_RUN, exact locks and fixture identity,
raw/reference transcript, WER, processing time, first partial/first playable
audio timing where available, real-time factor, and generated WAV artifacts.
Cases cover generation, cancellation, subsequent request, invalid
input/recovery, independent reload and cleanup. Eight further
cancel/dispose/load/generate cycles then run, and a `bounds` block records the
measured cancellation latency, peak memory footprint and the least-squares
footprint slope over cleanup cycles 1-8 against the budgets described in
`packages/llamadart_validation/assets/speech/README.md`. The footprint is
`phys_footprint` on macOS and iOS. The macOS launcher starts the pack with
`MallocLargeCache=0`. On Linux and Android, the footprint is
`RssAnon + RssShmem + VmSwap`, read after `malloc_trim(0)` where the C library
provides it (glibc). Windows uses `PrivateUsage + SharedCommitUsage`, or
`PrivateUsage` alone on builds without `PROCESS_MEMORY_COUNTERS_EX2`. None counts
file-backed pages, such as the mmapped weights, so evicting them under memory
pressure does not shrink it
([#633](https://github.com/leehack/llamadart/issues/633)); the speech README
lists what each counter includes and misses. The peak ratio is
not applied on Linux CUDA, whose host memory excludes the weights; the slope
bound applies on every backend but misses a leak of 7 MiB or less per cycle, so
a leak that small passes on Linux CUDA
([#686](https://github.com/leehack/llamadart/issues/686)). The
single-shot checks and every cycle each cancel twice: once as soon as the task
is handed back, the window in which `tts` cancellations were dropped until
[#596](https://github.com/leehack/llamadart/pull/596), and once after a wait.
The second must report `cancel_in_flight`, which is true only if the adapter
had not seen the task finish when it cancelled; it cannot show that the
generation had begun; `tts` also records where it landed (see the speech README, [#627](https://github.com/leehack/llamadart/issues/627)). A
generation that ends before the wait is not a cancellation, as when a cold first
generation outlasts the next one: its duration becomes the reference for one
retry and the row records `stale_reference_generation_ms`
([#2898](https://github.com/leehack/llamadart/issues/2898)). Exceeding any budget fails the run; if the footprint
cannot be sampled, the memory bounds record `SKIP` with a reason, and they
are the only checks a passing run may leave unmeasured or unapplied.
GGUF STT additionally compares file and bytes inputs and runs four generated
edge fixtures: digital silence must fail with the typed empty-transcript
`LlamaSpeechException`, a truncated RIFF must yield an inexact non-empty
transcript or `LlamaAudioFormatException`, a 44.1 kHz stereo copy of
`jfk.wav` must yield the reference, and three concatenated copies (33 s) must
yield it three times. Two truncation checks follow: `jfk.wav` with
`maxOutputTokens` at half the reference's token count, and the 33 s input on a
512-token context, must each fail with
`LlamaSpeechTranscriptTruncatedException` at that limit and a partial
transcript that is a strict prefix of the expected one, and the next
recognition on the same engine must pass.
In-flight cancellation allows 1,500 ms for CPU `tts` to account for large
waveform-decoder compute nodes. Other in-flight and all immediate
cancellations allow 500 ms.

GGUF TTS adds three interrupt checks after `leak_slope_bound`, then
`interrupt_memory_bound`. `unload_during_synthesis` and
`dispose_during_synthesis` call `unloadModel()` or `dispose()` once a progress
event reports a frame; the task must end cancelled within the 500 ms budget,
and a synthesis after the reload must pass. After one untimed warm-up,
`decode_cancel` times the audio decode of eight uncancelled 12-frame
syntheses, four before and four after a ninth that it cancels a tenth of the
shortest earlier decode time after its twelfth frame is reported. Timed from
that report, the cancelled synthesis must end sooner than the shortest
reference by more than a margin: 0.9 times the spread of the eight decode
times, or a tenth of that decode if larger. With eight references, that
margin lets a cancellation that saves nothing pass no more often than twice
the spread of four did ([#759](https://github.com/leehack/llamadart/issues/759)). If the
decode left after the cancel, less the largest latency of three syntheses
cancelled on hand-back, is within that margin, even an immediate cancellation
could not pass, so the check records `NOT_RUN`, as it does for any unmet
precondition, with the reason and measured numbers; `NOT_RUN` fails the run.
It targets the chunk-boundary decode cancellation of native `v0.4.1-1`
([#322](https://github.com/leehack/llamadart/issues/322)).
`interrupt_memory_bound` holds the footprint after the three checks to
1.10x the sample taken after `leak_slope_bound`. Running them after the
lifecycle bounds keeps their reloads out of the lifecycle baselines and peak,
and puts the lifecycle's own reload overhead in their baseline. Like the peak
ratio, it records `SKIP` on Linux CUDA, where the interrupt checks then have
no memory bound. With the capability check, a run executes 29 checks for
`stt`, 26 for `tts` and 22 for `litert-asr`, and eight more when the second
leak window runs.
TTS rejects silent, nonfinite or truncated output; playability is not a
listening-quality assertion. Its first playable audio is
the final buffer, never a progress callback. The voice report preserves the
transcript and chat response and writes the synthesized response WAV.

The desktop commands and DDP mobile speech profiles produce diagnostic
evidence. A successful exit means that the selected functional assertions
passed. Full microphone/playback, noise/language/voice fixtures, Web speech
packaging, and historical speech dashboards remain open. Android Vulkan TTS
([#322](https://github.com/leehack/llamadart/issues/322)) and the remote scope
tracked in [#327](https://github.com/leehack/llamadart/issues/327) are separate.

### Mobile speech profiles (DDP Android and iOS)

The chat app's speech integration test uses the existing speech locks and
bundled JFK fixture. Build from a clean commit with the pinned Flutter SDK and
an Xcode signing team for iOS. Stage the exact two files named in each lock.
Both payloads stay outside the APKs and XCTest archive. A staged run fails
if either file is missing or has the wrong bytes.

| Profile | DDP target | Staged inputs |
| --- | --- | --- |
| `speech-litert-asr-cpu` | Android and iOS | `--model` Moonshine TFLite and `--tokenizer` JSON |
| `speech-stt-cpu` | Android | `--model` Qwen3-ASR GGUF and `--projector` GGUF |
| `speech-tts-cpu` | Android | `--model` Qwen3-TTS GGUF and `--projector` GGUF |
| `speech-stt-metal` | iOS | `--model` Qwen3-ASR GGUF and `--projector` GGUF |
| `speech-tts-metal` | iOS | `--model` Qwen3-TTS GGUF and `--projector` GGUF |

For a staged ASR canary, put the locked files in the local model cache and
select `platform=android` or `platform=ios`. Use the matching DDP configuration
with a physical device, timeout and current budget receipt. Run one session
at a time, starting with ASR on each platform.

```sh
platform=android
models=.dart_tool/validation/model-cache
bundle=".dart_tool/validation/bundles/${platform}-speech-litert-asr"
plan=".dart_tool/validation/${platform}-speech-litert-asr-plan.json"

dart run tool/testing/validation.dart build --target "$platform" \
  --profile speech-litert-asr-cpu --out "$bundle" \
  --model "$models/moonshine_tiny_5s_i8.tflite" \
  --tokenizer "$models/moonshine_tokenizer.json"
dart run tool/testing/validation.dart plan --target "ddp-$platform" \
  --config ".dart_tool/validation/ddp-$platform.json" \
  --bundle "$bundle" --out "$plan"
run_id="$(jq -er '.run_id' "$plan")"
dart run tool/testing/validation.dart run --plan "$plan" --dry-run
dart run tool/testing/validation.dart run --plan "$plan"
dart run tool/testing/validation.dart reassess --run-id "$run_id" \
  --out "/tmp/reassess-$run_id"
```

The app deadline is two minutes before the DDP limit for each profile. Set
`test_timeout_minutes` to at least 10 for ASR on either platform, 25 for Android
STT, 30 for Android TTS, 20 for iOS STT, and 25 for iOS TTS. The app flushes a
line in `speech-progress.jsonl` and logs each completed check. A run with
progress but no final report is incomplete.

The collector checks one `speech-results.json` against the planned profile, backend, clean
source and native pins, model lock, and staging provenance. It saves the raw
report and writes `report/speech-verdict.json` with a reason for each skipped
memory check. Offline reassessment rechecks the saved evidence. A DDP run
with passing assertions, successful collection and verified cleanup records
`speech_functional_passed: true`. Speech results always record
`qualified: false`.

### Mobile speech validation on DDP (2026-12-28)

The six fixture sessions for [#2877](https://github.com/leehack/llamadart/issues/2877)
ran from clean source `b02c76aed18410b9edb617b4461d1a0e349af421`, with
llamadart-native `v1.2.0-3` and LiteRT-LM `0.21.0-4`. Each session staged both
files from the pack lock. The locked models were Moonshine Tiny int8 with its
JSON tokenizer, Qwen3-ASR 0.6B Q8_0 with its projector, and Qwen3-TTS 1.7B
Q4_K_M with its Q8_0 projector. The devices were a Pixel 9 Pro with Android 15
(`caiman-35`) and an iPhone 16 Pro from the iOS 18.3 catalog entry
(`iphone16pro-18-3`), whose TTS log shows iOS 18.3.2. The Android bundles were
debug builds and the iOS bundles release builds, so the timings do not compare
the two platforms.

| Physical device | Pack | Backend | Functional result | Generation (s / real-time factor) | DDP session |
| --- | --- | --- | --- | ---: | --- |
| Pixel 9 Pro | `litert-asr` | CPU | PASS, 22/22 | 0.607 / 0.055 | `session-b7c82ca3-35a1-4cd2-8260-8c0949e2794d` |
| iPhone 16 Pro | `litert-asr` | CPU | PASS, 22/22 | 0.630 / 0.057 | `session-866e1927-13d6-4ac8-b24e-d14b6ead7c34` |
| Pixel 9 Pro | `stt` | CPU | PASS, 29/29 | 3.973 / 0.361 | `session-c0985adc-99ec-4754-910a-de55288bacf2` |
| iPhone 16 Pro | `stt` | Metal | PASS, 29/29 | 2.007 / 0.182 | `session-6d486daa-03f0-4cc5-812e-48e9c60b4910` |
| Pixel 9 Pro | `tts` | CPU | FAIL, 25/26 | 17.999 / 7.500 | `session-a8aa46e8-1a83-4bd8-adbe-c2c7e7e27c69` |
| iPhone 16 Pro | `tts` | Metal | PASS, 26/26 | 6.542 / 2.478 | `session-fe17c33f-87b2-4c2c-b1d6-3973708eb542` |

All four ASR rows returned zero word error rate on the locked JFK clip.
The GGUF CPU reports recorded zero resolved GPU layers. The two Metal
reports recorded 99. Generation time and real-time factor are from the
initial generation check.

| Physical device | Pack | Worst in-flight / immediate cancellation (ms) | Peak footprint (MiB / growth ratio) | Leak slope (MiB/cycle) |
| --- | --- | ---: | ---: | ---: |
| Pixel 9 Pro | `litert-asr` | 17.788 / 19.230 | 250.7 / 1.020 | 0.24 |
| iPhone 16 Pro | `litert-asr` | 2.391 / 2.187 | 165.5 / 1.058 | -0.06 |
| Pixel 9 Pro | `stt` | 4.692 / 37.334 | 1705.2 / 1.021 | -1.39 |
| iPhone 16 Pro | `stt` | 0.137 / 0.667 | 885.3 / 1.011 | 0.25 |
| Pixel 9 Pro | `tts` | **2266.769** / 7.739 | 3004.5 / 1.014 | 1.92 |
| iPhone 16 Pro | `tts` | 154.508 / 0.618 | 1202.2 / 1.075 | -0.15 |

The cancellation bounds were 500 ms each. Android CPU TTS exceeded the
in-flight bound in five of nine samples after the last reference progress
event. llamadart-native `v1.2.0-5` reduced it
([llamadart-native#379](https://github.com/leehack/llamadart-native/issues/379)); the rerun is below.
Its immediate cancellation and memory checks passed. The footprint limits were 1.10× growth and 7 MiB/cycle. Android
sampled anonymous and shared RSS plus swap without `malloc_trim`. iOS
reported `phys_footprint` including freed blocks retained by libmalloc.

The six runs produced complete progress streams and final reports. Offline
reassessment reproduced each functional verdict, and cleanup verified all
six run-owned buckets were removed. Every report records `qualified: false`.
The fixture evidence covers the specific devices and locked models above.
Perceptual TTS, microphone and speaker checks remain outside these runs.

The Android CPU TTS row was rerun on the same Pixel 9 Pro (`caiman-35`) and
locked model from clean source `7d171567ea52b4147d631d88a64c1770cb2ebd9c`, with
llamadart-native `v1.2.0-5`. Session
`session-a9eda216-c812-408a-aa62-550f9f2566fd` passed 26/26. Offline
reassessment reproduced the verdict, cleanup was verified and the report
records `qualified: false`.

| Measure | `v1.2.0-3` | `v1.2.0-5` | Current bound |
| --- | ---: | ---: | ---: |
| Worst in-flight cancellation (ms) | 2266.769 | 565.656 | 1500 |
| Worst immediate cancellation (ms) | 7.739 | 12.595 | 500 |
| Generation (s / real-time factor) | 17.999 / 7.500 | 17.123 / 7.135 | none |
| Peak footprint (MiB / growth ratio) | 3004.5 / 1.014 | 3001.3 / 1.010 | 1.10× growth |
| Leak slope (MiB/cycle) | 1.92 | 3.57 | 7 |

The CPU TTS in-flight bound rose from 500 ms to 1500 ms in
[#3444](https://github.com/leehack/llamadart/pull/3444), between the two runs.
Two of the nine new samples (510.542 and 565.656 ms) exceed the old bound. An
earlier 26/26 run of this pack on `v1.2.0-5` and the same phone model had a worst
in-flight cancellation of 1088 ms
([#3456](https://github.com/leehack/llamadart/pull/3456)).

### Speech to text: validated behavior

The `validation-speech-stt` pack
(`dart run tool/testing/run_local_e2e.dart --scenario validation-speech-stt`)
runs the checksum-locked Qwen3-ASR 0.6B Q8_0 model and projector on `jfk.wav`,
an 11-second English WAV, as a file and as bytes. It scores each transcript
against the reference by word error rate, after lowercasing both and replacing
`.,!?:;"—–` with spaces. It also sends four generated WAV inputs as bytes:

| Input | Required outcome |
| --- | --- |
| 3 s of digital silence | `LlamaSpeechException` with the message `Speech recognition produced an empty transcript.` |
| The first 20,044 bytes of `jfk.wav`, whose RIFF header declares more audio than the bytes carry | A non-empty transcript that is not the reference, or `LlamaAudioFormatException`. Every recorded run returned a short transcript and no error. |
| `jfk.wav` resampled to 44.1 kHz stereo | The reference transcript |
| `jfk.wav` three times (33 s) | The reference three times |

It then sends `jfk.wav` with `maxOutputTokens` at half the reference's token
count, and the 33 s input on a 512-token context. Each must fail with
`LlamaSpeechTranscriptTruncatedException` at that limit, with a partial
transcript that starts the expected one, and the next recognition on the same
engine must return the reference.

Each run then repeats eight cancel/dispose/load/generate cycles, and eight more
if the footprint slope of the first eight exceeds the growth budget. It fails
if any budget is exceeded:

- **Cancellation, 500 ms**: from `cancel()` to the task's terminal state, for
  every cancel issued as soon as `transcribe` returns and every cancel issued
  after half the duration of the most recent completed generation (refreshed
  once when that generation was slower than the next). This bounds
  when the task ends for its caller, not when native work stops.
- **Memory, 1.10x**: the largest whole-process memory footprint sampled after
  the checks that follow the first generation, as a multiple of the one sampled
  right after that generation. Not applied on Linux CUDA, where the weights
  stay in device memory
  ([#686](https://github.com/leehack/llamadart/issues/686)).
- **Memory growth, 7 MiB per cycle**: the run fails if the least-squares
  footprint slope exceeds 7 MiB per cycle over cycles 1-8 and again over
  cycles 9-16. A plateau passes; a steady leak fails. Slower growth passes this
  check.

With native `v0.4.1-1` (before the `v0.5.0` pin), the pack has passed
on macOS arm64 with CPU and with Metal, and on Linux x64 with CPU (AMD EPYC
7B12). The Metal runs report the Metal backend; the pack does not verify GPU
execution.

### Preparation progress on interrupted runs

Native desktop and Flutter validation write a separate `preparation.jsonl` with `preparation_progress`
records before inference: download started/finished, checksum started/verified
(or rejected), and ready only after size and SHA256 verification. Active byte
processing emits at most one progress update per ten seconds per stage; a stalled
network does not emit a heartbeat. Records contain profile ID, locked model hash,
processed/expected bytes and elapsed preparation milliseconds, never a URL or
local model path. Subtract stage timestamps to separate transfer from verification
cost. Existing completed-run `download_ms` and `checksum_ms` remain available.

These flushed JSONL records also appear in provider logs with the
`LLAMADART_PREPARATION` prefix. They leave the manifest-first suite protocol
unchanged and survive a provider timeout where no suite
manifest was written, but cannot qualify a run or replace missing test results.
The eight-minute S24 Gemma 4 attempt reached model loading only after about 7m44s;
its old logs do not distinguish transfer and checksum cost. Use these records
before choosing a longer timeout or another model delivery strategy, and recheck
free allowance before any device dispatch.

### Desktop CUDA payloads

Linux x64 and Windows x64 validation bundles explicitly include CPU, Vulkan and
CUDA modules through the private harness hook configuration. Bundling fails if
any is missing; selecting a CUDA profile alone does not override Dart build-hook
defaults. The GPU driver remains a host prerequisite, and a shipped CUDA module
is not execution or placement evidence. On Linux the CUDA 12 runtime
(`libcudart.so.12`, `libcublas.so.12`) is a host prerequisite too, and the
portable bundle refuses `LD_LIBRARY_PATH`, so the runtime must resolve through
the default loader path (an `/etc/ld.so.conf.d` entry, then `ldconfig`).
Without it the CUDA module fails to load, the cases run on CPU, and the run
reports `accelerator_evidence_missing`. Earlier 31867c10c CI bundles use the
CPU/Vulkan defaults and must not be used for CUDA qualification.

### Terminal Firebase recovery and release catalog 3

Firebase polling retains safe failure categories and HTTP status codes without
response bodies, authentication values or request URLs. Transient read failures
retry at most three consecutive attempts under the original run deadline; the
controller never retries submission. Interrupted runs stay unqualified. Failed
Firebase runs cancel/verify terminal state before collecting final artifacts;
pre-terminal snapshots cannot be labelled complete. GCE still collects before
VM/disk deletion. An unknown cleanup state continues to block new submissions.
Manual Firebase cleanup invalidates earlier collections and refreshes provider
status. Follow it with `collect`, which refreshes terminal status again before
retrieval. A failed recovery persists an incomplete, unqualified assessment;
cancelled preparation-only runs cannot qualify from old artifacts.

Windows compiled CLI bundles resolve native backends from their verified
`bin/../lib` layout, before unrelated working-directory or hook caches.
Explicit native overrides and executable-adjacent bundles retain precedence.

Windows VM uploads and result collection explicitly use legacy SCP (`-O`),
because the Google Windows SSH image used in live validation closed the default
SFTP-based transfer. Linux retains the default protocol. Both remain IAP-tunneled.

Vulkan offload and compute-buffer records do not establish physical GPU use when
the log identifies a software device such as llvmpipe, lavapipe or SwiftShader.
Those runs remain unverified, including mixed software/hardware inventories.
Each Vulkan compute-buffer device also needs matching, unambiguous native
discovery or selected-model evidence identifying recognized GPU hardware.
Both sources must agree when present. Discovery capability columns are stripped
only after checking the original device text for software identities; absent,
conflicting or unknown device names fail closed. CUDA-ready VM images need a Vulkan
loader and a hardware ICD before they can qualify Vulkan or LiteRT WebGPU lanes.

Catalog 3 executes C10 stop-marker comparison and C12 unloaded-engine readiness
rejection/reload recovery. Stop tests retain an unrestricted control, exact
pre-marker output, forwarded stop configuration and subsequent-request recovery;
a model that does not emit the control marker fails the oracle. Readiness tests
require the public `LlamaContextException` contract. Direct native reference
controls do not stand in for either public API case. Catalogs 1 and 2 retain
these cases as unimplemented and cannot claim their execution. Catalog 4 adds
Unicode generation, thinking on/off and tool choice/result controls. Thinking
budgets, tool-bearing batching and model-specific qualification remain separate.


### Catalog 8 structured-output pack

Catalog 8 adds the `structured_output` feature and cases `S01`–`S08`
([#1196](https://github.com/leehack/llamadart/issues/1196)). Focused
`structured_output` or release selection picks them. Every request goes
through public API with thinking off and a 256-token cap.

| Case | Request | Passes when |
| --- | --- | --- |
| `S01.capabilities` | `LlamaEngine.capabilities` | `supportsGrammar`, `supportsLazyGrammar` and `supportsStructuredOutput` match the runtime: all true on native llama.cpp, lazy false on WebGPU, all false on LiteRT-LM |
| `S02.json_object` | Prose prompt, then `{'type': 'json_object'}` | The constrained reply is a JSON object that `parseStructuredJson` returns |
| `S03.json_schema` | Prose prompt, then a `json_schema` with scalars, `null`, enum, nested object and array, required and optional properties, a pattern and forced-empty array, string and object; then `createStructuredJson` | Both replies satisfy the schema |
| `S04.grammar` | Prose prompt, then GBNF `root ::= "cedar-" [0-9] [0-9] [0-9]` | The reply is exactly `cedar-` and three digits |
| `S05.grammar.lazy` | Prompt that asks for a sentence then `ANSWER:` and a color, with a lazy grammar triggered by the word `ANSWER:` | Free text precedes the trigger, and the reply ends `ANSWER: alpha` or `ANSWER: omega` |
| `S06.reject` | Unconstrained prose parsed as JSON; a `{city}` schema reply parsed against a `{zip_code}` schema; a `multipleOf` schema; `responseFormat` type `yaml`; then the hello prompt | `LlamaInferenceException` `Malformed structured JSON output.` and `Structured JSON output did not match the requested schema.`, `LlamaUnsupportedException` for both unsupported requests before any chunk, then a completed reply |
| `S07.stream` | The `S03` schema, streamed | At least two content deltas; every accumulated partial is rejected by `parse` with `LlamaInferenceException`; the final value satisfies the schema |
| `S08.tools.schema` | `ToolDefinition.fromJsonSchema` with an enum unit and enum days, `ToolChoice.required`, asking for fahrenheit and 30 days | One `tool_calls` call whose arguments satisfy the schema |

`S02`–`S05` first send the same prompt unconstrained; if that control
already satisfies the predicate, the case is NOT_RUN. Other constrained
prompts ask for output the constraint forbids. A harness-side schema check
independent of the library's validator decides conformance, and the journal
importer reruns it on every passing record. LiteRT profiles select only `S01`
(`litert_grammar_unsupported`), WebGPU omits `S05`
(`webgpu_lazy_grammar_unsupported`) and direct-native controls omit the pack.
Catalog 1–7 journals keep their inventories, features and fixtures; a
structured-output selection cannot claim an older catalog.

`structured-gguf-cpu` and `structured-gguf-metal` lock Qwen3-0.6B Q8_0.
Qwen3.5-0.8B renders tools as `qwen3CoderXml`, which rejects canonical JSON
Schema tools, so it cannot run `S08`.

```bash
dart run tool/testing/validation.dart local --profile structured-gguf-metal \
  --out .dart_tool/validation/runs/structured-metal
```

The profiles use the `3 + 4` arithmetic fixture of the LiteRT Qwen3-0.6B
profiles: with thinking off, Qwen3-0.6B answers `2` for `2 + 2`
([#509](https://github.com/leehack/llamadart/issues/509)).

Local macOS arm64 (M4 Max) JIT runs on 2026-10-24 with clean source
(diagnostic, not qualification): `structured-gguf-metal` and
`structured-gguf-cpu` each passed 26/26. The grammar reply was `cedar-201`, the
lazy reply ended `ANSWER: omega` after free text, the stream had 16 content
deltas with 14 rejected partials, and the tool call was
`{"city":"Montréal","unit":"celsius","days":3}`. Each unconstrained control
answered in prose (or `ANSWER: BLUE`). With the native grammar setup in
`LlamaCppService` skipped (no grammar sampler is created, so an invalid grammar
is not rejected either), `S02`–`S08` and `C12.grammar` fail and `S01` still
passes.

### Catalog 7 LiteRT-LM restart and overlap

Catalog 7 selects `C08.cancel.restart` and `C08.overlap` for LiteRT profiles
([#1115](https://github.com/leehack/llamadart/issues/1115)). Since
[#656](https://github.com/leehack/llamadart/issues/656), a LiteRT-LM generation
requested after a cancel waits for the cancelled run to end, and one requested
during an uncancelled run throws `LlamaStateException`, on native and Web. Case
versions, fixtures and predicates are unchanged. LiteRT journals from catalogs
5 and 6 keep both cases omitted as `litert_restart_contract_undefined`. No
LiteRT Web profile runs them yet: the Web host rejects native LiteRT profiles,
and `chat-litert-web-cpu` selects only history and tool cases.

Local macOS arm64 (M4 Max) JIT runs on 2026-10-24 with Qwen3-0.6B, clean
source and LiteRT-LM `0.18.1-2` (diagnostic, not qualification):
`chat-litert-cpu` and `chat-litert-gpu` each passed 17/17. In
`C08.cancel.restart` the second request, issued right after the cancel, began
streaming after the cancelled stream ended (CPU 656 ms after 336 ms; GPU 159 ms
after 86 ms). In `C08.overlap` the timed second request was rejected with
`LlamaStateException` within 4 ms, and the first stream delivered two more
deltas and ended cleanly. The GPU run's placement stayed unverified. When the
native backend starts a post-cancel request without waiting, GPU
`C08.cancel.restart` fails with the wrapped `generation is already in
progress` error; when it queues an uncancelled overlap instead of rejecting it,
`C08.overlap` stays NOT_RUN and the run does not qualify.

### Catalog 6 in-flight cancellation and overlap

Catalog 6 versions `C08.cancel` and `C08.overlap` to 2. Native GGUF runs
measure an uncancelled control and arm a timer, after listening, at one quarter
of its wall duration. This lets the harness exercise native work while a chat
parser withholds protocol-framed output until EOF ([#1217](https://github.com/leehack/llamadart/issues/1217)).
Timers are disarmed when their stream ends; a missed window stays NOT_RUN.

Cancellation still needs fewer native decoded tokens than the same seeded
control, with a positive cancelled token count, matching visible prefix,
ordered completion, recovery and the 5 s deadline. Empty visible output is
valid only with that native interruption proof. Merely firing the timer,
shorter wall time, zero decoded tokens or unchanged native counters cannot
qualify. Web GGUF and LiteRT retain the first-content trigger; the pinned
WASM delegate's explicit cancellation abort remains Web-only evidence.

Overlap must reject the second request with `LlamaStateException` before the
first stream ends, deliver at least one later first-stream delta, preserve
completion order and recover. A successful second request fails the case.
The journal importer rechecks both version-2 success predicates. Catalogs 1–5
keep their original fixture hashes, case versions and classifications;
decision and embedding journals from catalog 5 remain readable.

`C08.cancel.restart` keeps its version-1 contract below: it proves queueing
and completion after cancelling a still-open public stream. With EOF-gated
output it does not separately prove native decoding was interrupted.

### Catalog 5 cancellation, grammar and tool cases

Catalog 5 adds these cases. Each records the precondition it needs and its
timings; a missed precondition is NOT_RUN, never PASS.

| Case | Request | Passes when | Runs on |
| --- | --- | --- | --- |
| `C08.cancel.early` | `cancelGeneration()` right after listening to the short request, before any delta ([#602](https://github.com/leehack/llamadart/issues/602)) | The stream ends without content, thinking or tool calls within the 5 s cancel deadline; the same request then completes with output | Every public-API profile |
| `C08.cancel.restart` | At the first delta of the 256-token cancel request, `cancelGeneration()`, then the short request without waiting ([#655](https://github.com/leehack/llamadart/issues/655)) | The short request, issued before the cancelled stream ended, completes with output and its first delta follows that end | GGUF quick core; LiteRT quick core from catalog 7 |
| `C08.overlap` | The short request at the first delta of the uncancelled 256-token request | It fails with `LlamaStateException` before the first ends, the first streams at least one more delta and ends cleanly after the harness cancels it, and a later request completes | GGUF quick core; LiteRT quick core from catalog 7 |
| `C12.grammar` | Raw request with GBNF `root ::= "unterminated` | Native: `LlamaInferenceException` `llama.cpp failed to initialize the requested grammar sampler.`; Web: `LlamaInferenceException` whose details contain `(invalid grammar)`; then a request completes | GGUF quick core |
| `C07.tools.auto_text` | `ToolChoice.auto` with `get_weather` on the hello prompt ([#654](https://github.com/leehack/llamadart/issues/654)) | Text finish matching the hello regex, no tool call | `tools` selection |

Of the GGUF runtimes, only native llama.cpp defines restart and overlap, so
GGUF Web records both as NOT_RUN. LiteRT profiles run both from catalog 7 and
omit them in catalogs 5 and 6 (`litert_restart_contract_undefined`). LiteRT
profiles also omit `C12.grammar` (`litert_grammar_unsupported`: LiteRT-LM
rejects every grammar). C07.tools version 3 also binds the hello fixture its recovery uses.
On Web, a required trial rejected with the documented
`LlamaUnsupportedException` for a lazy required-tool grammar counts as that
trial's result; elsewhere the rejection stays ERROR. Catalog 1 to 4 reports
keep their inventories, C07.tools version 2 and fixtures; a catalog 5 case in
them fails the report.

The `chat-gguf-*` and `gemma4-gguf-*` profiles select `focused` with `tools`.
Their C07 fixtures are reference-qualified against unmodified upstream
`llama-server` at native v0.5.0's llama.cpp commit
`7fe450e19305b828c199d602c23a8337aaa1f03b` (CPU build, same sampler, thinking
off). For both locked models it calls `get_weather` with `{"city":"Montréal"}`
under `auto` and `required`, answers `17` after the tool result, emits no tool
call under `none`, and answers the hello prompt in text under `auto`. The LiteRT
chat profiles do not select tools: LiteRT-LM rejects `ToolChoice.required` for
Qwen tool calling, and no LiteRT reference emission exists.

Local macOS arm64 JIT runs (2026-09-24, dirty source, not qualification):
`tiny-gguf-cpu` 15/15 PASS; `chat-gguf-cpu` 19 PASS with the known C06 failure;
`gemma4-gguf-cpu` 19 PASS with C07.tools FAIL, because llamadart renders the
Gemma 4 tool result as `response:None{value:}` and the model answers `null`
where upstream renders the result and answers `17`; `chat-litert-cpu` 15/15
PASS. Every catalog 5 case passed on every profile that selects it. With the
native backend reverted to its pre-#657 source, C08.cancel.restart and
C08.overlap fail with the wrapped `generation is already in progress` error;
with the engine-level cancel record disabled, C08.cancel.early fails with full
output.

### Current Qwen tool and history reference (2026-09-19)

The unchanged catalog-4 Qwen CPU profile from suite `b13c545f`, run in an
isolated setup against main `699969b0` after PRs #531 and #529, records
**16 PASS, 1 FAIL, 0 ERROR**. C07 auto/required/none, exact tool arguments,
typed-Map result follow-ups and recovery pass. C06 still returns `Cedar17`
instead of the strict expected `cedar17`; no predicate was relaxed. This is JIT
diagnostic evidence, not a sealed current-PR portable qualification report.

For the locked Qwen3.5-0.8B-Q4_0 model (SHA256
`57d1997790d1744fba5b40a7317df71ea5e2acee28c47e78f0cce39c0703f8cf`),
unmodified upstream `llama-server` at native v0.4.1's exact upstream commit
`b29c606e28a01b1bc8c1351026a0fa6e616bf6c4` matches all 11 diagnostic trials:
rendered prompts, input token IDs and public/raw Dart outputs. The original
history remains intact. Three baseline repetitions return `Cedar17`; disabling
the repetition penalty returns `17`, while changing the stored code to `maple42`
returns `maple42` and removing history produces a different output. The same
explicit-case instruction still returns `Cedar17` on both paths.

This does not demonstrate a Dart history-loss or parser defect, and it does not
distinguish original model behavior, quantization or upstream numerical execution.
Keep the exact conformance failure and `qualified=false`. A separate multi-secret
history-transport diagnostic, if added, must not replace this obligation.
The [tracking diagnosis](https://github.com/leehack/llamadart/issues/514#issuecomment-5738623925)
records source/model/settings and attribution limits. Gemma3 LiteRT issue #513
remains a distinct investigation; this CPU GGUF control does not qualify other
models, runtime backends or devices.

## Android native diagnostics

The private [A35/Pixel native-public diagnostic harness](../packages/llamadart_validation/native/android_qualification/README.md)
retains exact #1092 generation and #1304 EG2 Q8 controls, owned native deadlines,
raw capture and correctness gates. Its diagnostic envelopes never grant portable
suite or release qualification; Android launch, placement and provider cleanup
remain separate admission and evidence requirements.

### Android internal diagnostic reports

The maintained Android builder can opt into a fixed app-private report directory:

```sh
dart run tool/testing/validation.dart build --target android --profile tiny-gguf-cpu --out /tmp/validation-android --internal-diagnostic-run-id attempt-one
```

Use a new run ID of 1–80 ASCII letters, digits, underscores or hyphens, starting
with a letter or digit. This option requires clean committed source and the
public API execution path. The builder supplies the exact executable profile,
model hash and size, ordered case IDs, commit, tracked-source inventory hash,
hook hash and LiteRT tag to both APKs. It checks source identity again before
sealing the bundle. `environment.json` records the complete binding. Ordinary
builds retain their existing report location.

The opt-in report directory is `files/validation/runs/<run-id>` relative to the
app-private `run-as` directory. Collect only that exact admitted ID. It contains
`events.jsonl`, `manifest.json`, `results.json`, `junit.xml`, `samples.csv`,
`summary.html`, optional `preparation.jsonl`, and `diagnostic-seal.json`. The
seal binds source/profile/model/cases and each payload's byte size and SHA256.
Limits are 8 MiB total including the seal, 2 MiB per file, 256 KiB preparation,
and 64 KiB per event. Existing runs, links and unexpected entries are rejected.
The app-private directory must have no concurrent independent writer; Dart
filesystem checks do not provide atomic protection against a same-UID racer.

Failed tests still produce diagnostics where possible. `complete` describes
report structure; `assertions_passed` describes functional checks. Neither ADB
transport exit zero nor a partial seal establishes passing instrumentation or
model qualification. A collector must validate the full binding, fixed inventory,
checksums and maintained report, and retain failed or incomplete evidence.
This option requires newly built, separately reviewed app/test APKs; it cannot
recover reports from historical APKs or authorize another device attempt.

### Catalog 9 tokenization pack

Catalog 9 adds public-engine `tokenization` focus and release cases. The
locked `tokenization-gguf-cpu` profile reuses the tiny Stories15M model and its
known decoder space prefix. The fixed corpus contains empty input, ASCII,
repeated and edge spaces, newlines/tabs, accented text, emoji, Korean,
combining marks, Chinese and Arabic. Fixture identity is hashed with each case.

| Case | Public path | Passing evidence |
| --- | --- | --- |
| `T01.roundtrip` | `tokenize(addSpecial: false)` twice, then `detokenize(special: false)` | Nonnegative integer IDs, nonempty encoding of nonempty text, identical repeated IDs and exact decoded text; only the locked prefix may precede nonempty input, while empty input decodes to empty text |
| `T02.count` | `tokenize(addSpecial: false)` and `getTokenCount` | Integer count equals the encoded list length for every input, including empty input |

The importer rechecks the complete ordered corpus and options against the
locked profile; missing rows, changed inputs, invalid IDs, unstable results,
lost whitespace and incorrect counts invalidate a claimed PASS. A reference
adapter without public `getTokenCount` records T02 NOT_RUN. Direct native-C
reference profiles omit both cases because they bypass the public API.
Catalogs 1–8 retain their original inventories, features and fixture hashes;
a tokenization focus or prefix override cannot claim an older catalog.

```sh
dart run tool/testing/validation.dart local --profile tokenization-gguf-cpu \
  --model /path/to/stories15M.gguf --out /tmp/tokenization-cpu-run
```

Model-free byte-tokenizer tests verify the production engine/adapter wiring and
journal checks only. Exact upstream token IDs, special-token insertion/rendering,
normalization-specific tokenizers, other model families, Web, LiteRT-LM and
physical devices require their own runs and any needed model-specific oracles.
The pack adds no blanket platform qualification or device campaign.

## Catalog 10: native JSON Schema capability

S01.capabilities version 2 adds a fixed, versioned predicate for the corrected
Qwen3-0.6B CPU profile on macOS arm64 with the verified v0.18.1-4 payload and
actual LiteRT-LM CPU diagnostics. It expects structured output true with GBNF
and lazy grammar false. Provider admission cannot waive that expectation.
Known excluded hosts/delegates expect false; unprofiled models or insufficient
provenance produce NOT_RUN/incomplete. The importer reconstructs this predicate
from the journal identity and load diagnostics; altered identities or a forced
capability/admission cannot establish PASS. Catalogs 1–9 remain unchanged.

This case checks capability reporting, not schema enforcement. The maintained
`litert-lm-json-schema` local scenario separately qualifies native schema
enforcement per model and CPU/GPU backend: adversarial control, the shared
GBNF/LLGuidance contract, Gemma 4 thinking, request reset, system/history,
cancellation/reuse and length cutoff. See [the matrix](testing_matrix.md).


## Catalog 11: state persistence pack

Catalog 11 adds the bounded public `state_persistence` pack for
[#1196](https://github.com/leehack/llamadart/issues/1196). It depends on the
catalog-10 schema capability contract and the typed state-capacity error fix;
older catalogs retain their exact fixture and case contracts.

| Case | Required proof |
| --- | --- |
| `P01.capability` | Independently expected capability; known unsupported runtimes reject both operations with `LlamaUnsupportedException` and still generate |
| `P02.roundtrip` | Prompt-only save returns true and has a nontrivial payload; disposed source and fresh target return the exact IDs |
| `P03.restore_reuse` | Cold exact/suffix score vectors match full references within 0.01 natural-log probability; full vs suffix-only separation is at least 0.10; generation counters prove KV reuse against full-work controls |
| `P04.invalid_recovery` | Missing, garbage, seven-byte header, incompatible version, zero/oversized capacity and below-token-count capacity reject with typed errors; fresh score and generation engines restore correctly after each |

The fixed Stories15M profile uses CPU, context 256, four threads and batch and
micro-batch 8. Source top-K16 IDs define all scored candidates. Save occurs
after prefix scoring with special-token-aware IDs and before any generation.
Every target has its own disposed engine lifetime. Exact reuse evaluates one
token; suffix reuse evaluates the uncached suffix after the token arrays'
common prefix. A no-load control and a loaded reuse-disabled control evaluate
the full prompt. Public generation observers supply usage; immediate
`getPerformanceContext` supplies native prompt work. Scoring disables those
counters for its lifetime, so scoring engines never supply generation proof.

```sh
dart run tool/testing/validation.dart local --profile state-gguf-cpu \
  --model /path/to/stories15M.gguf --out /tmp/state-cpu-run
```

The locked model SHA256 is
`61b50d457809a5194818fd22e6724b456cd7bb9a6264c52c8110684c53f3704a`.
Host preparation verifies model bytes. The importer binds CPU diagnostics,
model/configuration identity, snapshot hashes, ordered distinct lifetimes,
raw finite score vectors, public usage and native work. Corrupt loads may
mutate their context, so recovery uses fresh engines. File format/version
negatives establish header rejection; they do not prove payload rollback.
Same-model/build remains a caller constraint. Arbitrary same-architecture
weights are not guaranteed to be rejected by the native session format.

A missing host workspace or public counter is NOT_RUN/incomplete. The initial
positive profile does not qualify Web, LiteRT, accelerators, other models or
physical devices. KV persistence does not restore sampler/RNG/live logits or
promise exact continuations. Pure journal checks reject inconsistent evidence;
a self-consistent fabricated transcript cannot be disproved without trusted
external artifacts or runtime attestation. The original pre-fix pilot remains
UNQUALIFIED because its typed capacity-error assertion failed; this pack does
not rewrite that result.


Catalog 14 adds `P05.identity` to `state-gguf-cpu`. It calls exported
`stateIdentity()` on the loaded source before saving and on a separately loaded
target before and after restoring. The journal retains runtime build, session
format version, allocated context size and context configuration digest. Import
rechecks the four raw fields, their equality, and the model/configuration/snapshot
bindings; a producer's `matches: true` cannot establish equality. Catalogs 1–13
retain their original definitions and inventories.

Web bridge assets `v0.1.103+` can report a state identity. The harness
ships no Web identity oracle, so a browser run records `P05.identity` as `NOT_RUN`
with `state_profile_or_host_unqualified`. For a known unsupported route the
identity case checks `LlamaUnsupportedException` and generation recovery. Only
the maintained native CPU profile has model-backed qualification here. Older
native runtimes without a build identity remain unsupported.
Old P01–P04 receipts do not qualify P05; it requires a fresh run. Identity equality
does not identify model weights, guarantee exact continuation or establish
cross-build, sampler/RNG, GPU or device compatibility.

## Catalog 12: tool-result media

Catalog 12 adds `M01.tool_result_image` (feature `tool_result_media`) to the
tools coverage for [#1008](https://github.com/leehack/llamadart/issues/1008).
A profile selects it by locking a vision projector next to its chat model and
focusing `tool_result_media`; a profile without a projector omits it as
`no_vision_projector_locked`. Catalogs 1-11 keep their inventories and hashes.

| Step | Required proof |
| --- | --- |
| Capability | `LlamaEngineCapabilities.toolResultMedia` contains `image` |
| Call | With `ToolChoice.required` the model emits one `take_photo` call (`tool_calls` finish) |
| Red, then blue | A history of that call and a `LlamaToolResultContent` carrying a solid-color PNG makes the next turn name that color and not the other |

The two 128x128 PNGs are embedded in the catalog fixture and checked against
their SHA-256. The importer rechecks that the recorded request holds the
fixture image as the only image part of the tool message, so a text-only
answer or a constant guess cannot pass.

```sh
dart run tool/testing/validation.dart local --profile qwen3vl-gguf-cpu \
  --model /path/to/Qwen3-VL-2B-Instruct-Q8_0.gguf \
  --projector /path/to/mmproj-Qwen3-VL-2B-Instruct-Q8_0.gguf \
  --out /tmp/qwen3vl-cpu-run
```

`qwen3vl-gguf-cpu` and `qwen3vl-gguf-metal` lock `ggml-org/Qwen3-VL-2B-Instruct-GGUF`
at `ea6a11058182570be6436b9a2e4ee7f7b49f908d`: `Q8_0` model SHA-256
`b7802e29f71a9e5b5e3f83f613df898a2204342dcea71a231ea501d481813c39` and `Q8_0`
projector `69066c8f279ec85ff48ab4059f6ebba0d2932ca57667f2bbdac7d9805bca9e7b`,
context 4096, with the model's own chat template. Host preparation verifies both
files and the importer requires the projector's hash and size. Only the native
desktop runner prepares the projector; the Web builder and the Flutter app
host reject these profiles before loading with `LlamaUnsupportedException`.
On Metal the placement check requires each load to own one llama reservation
buffer and one projector buffer on the same Metal device, in either log shape. Audio, video, URL media, other chat formats,
backends and devices are not qualified by this pack.

## Catalog 13: next-token scoring

Catalog 13 adds the bounded public `next_token_scoring` pack for
[#1196](https://github.com/leehack/llamadart/issues/1196). Catalogs 1-12 keep
their inventories and hashes.

| Case | Required proof |
| --- | --- |
| `N01.capability` | Independently expected capability; LiteRT-LM rejects `scoreNextToken` with `LlamaUnsupportedException` and still generates |
| `N02.top_k` | Two fixed prompts return exactly eight distinct finite log-probabilities, most probable first, with total probability at most 1.001, a `promptTokens` equal to the special-token-aware tokenization and the same result on repeat |
| `N03.candidates` | Candidates (top ranks 0, 2, 5 and the smallest ID outside the top eight) return in request order; each matches its top entry within 0.01, the outsider is no likelier than the least likely top token, and candidates alone return an empty top list; the combined candidates/top-K request preserves the baseline top IDs and scores within 0.01 and the same mass bound |
| `N04.reuse` | After scoring a prefix with prefix reuse on, the extended prompt scores within 0.01 of a no-reuse run, with at least 8 shared and 2 new tokens |
| `N05.guards` | An empty prompt, a negative candidate, a negative `topK` and neither candidates nor `topK` throw `ArgumentError`, and the next score equals the baseline |

```sh
dart run tool/testing/validation.dart local --profile scoring-gguf-cpu \
  --model /path/to/stories15M.gguf --out /tmp/scoring-cpu-run
dart run tool/testing/validation.dart local --profile scoring-litert-cpu \
  --model /path/to/Qwen3-0.6B.litertlm --out /tmp/scoring-litert-cpu-run
```

The profile locks Stories15M (SHA256
`61b50d457809a5194818fd22e6724b456cd7bb9a6264c52c8110684c53f3704a`) on CPU,
context 256 and four threads; other runtimes are `NOT_RUN` until they have an
independent oracle, and non-CPU or non-GGUF profiles omit `N02`-`N05` as
`outside_initial_native_cpu_scoring_scope`.
`scoring-litert-cpu` (Qwen3-0.6B on LiteRT-LM CPU) runs only `N01`, as an
expected-unsupported profile: the importer requires the typed
`LlamaUnsupportedException` plus a working generation afterwards. LiteRT-LM
next-token scoring has an unresolved API/semantic contract
([#1158](https://github.com/leehack/llamadart/issues/1158)); the runtime upgrade
is tracked separately in [litert-lm-native#75](https://github.com/leehack/litert-lm-native/issues/75)
and does not establish scoring support. Until the contract is implemented and
qualified, no LiteRT profile may claim `N02`-`N05`. Among passing records, the
importer also requires N02 trial 0, the N03 baseline and the N05 baseline,
which score the same fresh prompt, to agree on tokens, top IDs and scores
within 0.01. Non-PASS records do not enter that comparison. N04 shows reuse does not change
scores; it does not prove the cache was used (see P03 for counters). Scores
are raw logits, so no sampler setting is covered. The pack does not qualify
Web, accelerators, other models or physical devices.

## Catalog 15: sampler controls

Catalog 15 adds the bounded public `sampler_controls` pack for
[#1196](https://github.com/leehack/llamadart/issues/1196). Catalogs 1-14 keep
their inventories and hashes. Every case decodes raw text with top-K and top-P
disabled, so only the control under test differs from the greedy baseline.

| Case | Required proof |
| --- | --- |
| `G01.capability` | Reported `supportsPenalty`, `supportsPresencePenalty`, `supportsMinP` and `supportsThinkingBudget` match the independent expectation; an expected-unsupported control (LiteRT-LM Min-P) throws `LlamaUnsupportedException` and the engine still generates |
| `G02.min_p` | At temperature 1.5, Min-P 1.0 returns the greedy text for seeds 1-4, and at least one seed without Min-P does not |
| `G03.repeat_penalty` | Repetition penalty 1.5 is reproducible, differs from the greedy baseline and repeats fewer word trigrams |
| `G04.presence_penalty` | Presence penalty 2.0, under the same rules as G03 |
| `G05.thinking_budget` | After a prompt ending in `<think>`, budgets 0 and 4 keep exactly the first 0 or 4 greedy tokens, then force `Time is up.</think>`; the unbudgeted text never closes the block, a budget without tags is rejected, and a rerun matches |

```sh
dart run tool/testing/validation.dart local --profile sampler-gguf-cpu \
  --model /path/to/stories15M.gguf --out /tmp/sampler-cpu-run
```

The profile locks Stories15M (SHA256
`61b50d457809a5194818fd22e6724b456cd7bb9a6264c52c8110684c53f3704a`) on CPU,
context 256 and two threads. Non-CPU or non-GGUF profiles omit `G02`-`G05` as
`outside_initial_native_cpu_sampler_scope`; Web and unsealed hosts are
`NOT_RUN`. On LiteRT-LM, `G01` asserts only that Min-P is unsupported, because
its penalty and budget support depend on the runtime and bundle. Among passing
records, the importer requires the G02, G03 and G04 greedy baselines to agree.
G05 passes explicit tags to raw generation; tags derived from a chat template,
WebGPU bridge capability skew and the LiteRT-LM Qwen3 thinking switch remain
unqualified, as do accelerators, other models and physical devices.

## Catalog 16: native sampler token baselines

Catalog 16 extends the `sampler-gguf-cpu` profile with fixed token-ID baselines
for [#2307](https://github.com/leehack/llamadart/issues/2307) and generated-token
log-probabilities for [#2317](https://github.com/leehack/llamadart/issues/2317).
Catalog 15 keeps its original case inventory and fixtures. The new cases use the locked
Stories15M model, context 256, two threads, the raw Lily prompt and greedy
generation without prompt reuse. The fixture records the control and changed
token sequences. The runner and importer both check the control, the changed
request and a repeat against the fixture.

| Case | Control | Changed request |
| --- | --- | --- |
| `G06.frequency_penalty` | Frequency penalty 0 | Frequency penalty 2 changes the sixth token from ` to` to ` outside`. |
| `G07.penalty_last_n` | Frequency penalty 2 and default history 64 | History 8 changes the sixth token to ` to` and the ninth token from the unpenalized default's ` to` to ` with`. |
| `G08.logit_bias` | Empty bias map | Bias +8 for token 2296 changes the first token from ` One` to ` She`. |
| `G09.token_logprobs` | Recorded raw-distribution baseline | Request three alternatives and check the first three sampled tokens and their ordered alternatives, including IDs, UTF-8 bytes and log-probabilities within 0.01, on two runs. |

G09 reads `rawTokenLogprobs` from the original generation stream after it
closes. Its scores describe the raw distribution before sampling controls.

The token baselines were measured on macOS arm64 with llama.cpp runtime
`v1.1.0-3`. Run the profile locally as shown above. For portable qualification,
build and run a desktop bundle with `--profile sampler-gguf-cpu`. Keep the
generated journal, report, and bundle manifest together. Only this profile
selects these cases.

## Catalog 18: extended native sampler and DRY baselines

Catalog 18 adds six native cases for [#2295](https://github.com/leehack/llamadart/issues/2295)
to `sampler-gguf-cpu`. Catalogs 15–17 keep their inventories, fixtures and
hashes. The new cases reuse the Catalog 16 Stories15M model, CPU context 256,
two threads, raw Lily prompt, and 12-token limit with prompt reuse disabled.
Each case requires the reported sampler capability and records generated token
IDs using `topLogprobs: 0`.

| Case | Control and expected observation |
| --- | --- |
| `G10.typical_p` | Typical-P 0.2 changes the locked greedy token sequence. |
| `G11.top_n_sigma` | At temperature 1.5, sigma 0.001 matches the greedy token sequence for seeds 1–4. At least one seed differs with sigma disabled. |
| `G12.xtc` | XTC probability 1 and threshold 0.15 change the locked greedy token sequence. Probability 1 always enables the filter when eligible candidates exist. |
| `G13.dynamic_temperature` | At base temperature 1.5, range 1.4 and exponent 100 change the fixed-temperature output for at least one of seeds 1–4. |
| `G14.mirostat` | At temperature 1.5, Mirostat v2 with tau 0.5 and eta 0.1 changes the output for at least one of seeds 1–4 versus Mirostat off. |
| `G15.dry` | DRY multiplier 2, base 1.75, allowed length 2 and history 64 change the locked greedy token sequence with the default sequence breakers. |

The runner and importer check an exact enabled repeat for every case. Seeded
cases compare token IDs from the same host and seed. The sampled sequences can
vary with the C++ standard library. The new cases are omitted outside the
locked native CPU profile. Use the
[Catalog 15 local command](#catalog-15-sampler-controls) to run all cases and
reimport the resulting journal.

## Catalog 22: sampler control discrimination

Catalog 22 upgrades G02–G05 to case version 2 on the locked Stories15M CPU
profile. Catalogs 15–21 retain their original case evidence and fixture hashes.

| Case | Required proof |
| --- | --- |
| `G02.min_p` | At temperature 1.5, Min-P 0.2 repeats for seeds 1–4 and differs from both Min-P 1.0 (greedy) and unfiltered sampling for at least one of those same seeds. |
| `G03.repeat_penalty` | Repeat penalty 1.5 produces the locked 12-token sequence twice. The unpenalized request matches the G06 greedy baseline. |
| `G04.presence_penalty` | Presence penalty 2.0 produces a separate locked 12-token sequence twice. The unpenalized request matches the G06 greedy baseline, and the presence and frequency sequences differ at token 12. |
| `G05.thinking_budget` | Budgets 0 and 4 preserve their locked greedy prefixes. Each prefix is followed immediately by one ASCII space and `Time is up.</think>`. |

The G03 and G04 token IDs match upstream `llama-server` at
`171527522610996f5f0acf12334e185156ca8f44` with the same raw prompt and sampler
settings. Use the [local command](#catalog-15-sampler-controls) for Stories15M
CPU and keep the journal with the report. Seeded comparisons apply within a
single host. G05 covers explicit raw-prompt tags. Template-derived tags,
accelerators and other models require separate evidence.

The locked sequences still hold on native `v1.1.1-1`
([#2754](https://github.com/leehack/llamadart/issues/2754)), so nothing was
re-locked. On macOS arm64, an unsealed Catalog 22 local run at `1702e157fd`
passed all 32 assertions. A sealed Catalog 23 desktop bundle built from
`a45c4c9173` qualified 32/32 with the same G03/G04 token sequences and G05
prefixes (catalog hash
`b128f46d873dac14283f693257e1bd1a56243c7d6080b610a8f482bde742e70c`, journal
SHA-256 `0fcca8cc72e84115e278730db7d4d1806acd66b9a85624bf4aa1ad9fc571a0c6`).

## Catalog 23: Min-P threshold discrimination

Catalog 23 upgrades `G02.min_p` to case version 3
([#2714](https://github.com/leehack/llamadart/issues/2714)). In addition to the
Catalog 22 proof, the runner samples seeds 1–4 at Min-P 0.4, and the Min-P 0.2
output must differ from it for at least one seed. A runtime that applies the
requested 0.2 as 0.4 therefore fails G02. Catalog 22 receipts import under
their version 2 contract. G03–G05 are unchanged.

## Catalog 24: diagnostics, template clock and speculative decoding

Catalog 24 adds three packs for [#1196](https://github.com/leehack/llamadart/issues/1196).
Each case runs only on the profile that focuses its feature; other profiles
omit it as `outside_locked_<feature>_profile`. Catalogs 1–23 neither declare
the cases nor accept the new selections and fixtures.

| Case | Profile | Required proof |
| --- | --- | --- |
| `O01.load_report` | `diagnostics-gguf-cpu` | `getLoadReport` reports llama.cpp on CPU with 0 GPU layers, context 256, 2 threads and 2 batch threads, and agrees with `getBackendName`, `getContextSize`, `getResolvedGpuLayers`, `runtime`, and `getAvailableBackends`. `getModelFileType` returns the locked file's `1024` / `(guessed) all F32`, and the VRAM, GPU device and metadata getters return well-formed values; `chatTemplate` renders the fixed message with a token count. |
| `O02.observers_and_usage` | `diagnostics-gguf-cpu` | A raw stream (`rawGenerationUsage`), a `generateTask` (`TextGenerationCompletion.usage`) and a recovery stream report the same prompt and 8 completion tokens, with `total == prompt + completion`. A `create` reports chat usage. Each request produces exactly one observer record whose usage matches. A cancelled task ends cancelled with no completed usage; an invalid grammar fails with a typed `LlamaException`, null usage and the same error type on its observer record. |
| `O03.perf_counters` | `diagnostics-gguf-cpu` | Two bounded requests with different prompt lengths report `getPerformanceContext` prompt and eval counters equal to their own usage. A cancelled request reports at least 1 and fewer than 128 eval tokens. Timings are finite and non-negative. |
| `O04.capabilities_and_metadata` | `diagnostics-gguf-cpu` | Before unload and after reload, `capabilities` is supported on llama.cpp under the diagnosed backend name, with the same speculative strategies as the deprecated `backendGenerationCapabilities`. While unloaded it is unsupported with a reason, no backend name or runtime, and no strategies. A request completes after reload. |
| `K01.template_clock` | `clock-gguf-cpu` | The locked ChatML template renders `strftime_now('%Y-%m-%d')`. A `TemplateTimeChatSession` created at 2026-07-04 UTC is set to 2024-02-29 after `create` and before the stream is listened to, and back to 2026-07-04 at the context-size read that starts context preparation; it answers `2024-02-29`, and every journal entry of that request, recorded from the session's own `chatTemplate` budget renders and its one `create` call, uses 2024-02-29: exactly one budget render, then `create`. A second budget in a turn, such as one an earlier turn's callback queued for it, fails K01. The journal proves session delegation (one public `create` per turn); it does not prove how many times the engine rendered or decoded inside that call. Work started after the first send must stay attributable to a request: a `chatTemplate` or `create` call made outside every request, such as from a callback registered before the send, is recorded as unattributed and fails K01. The unattributed count is read after the clock engine has closed, so calls made during teardown count. K01 instruments only the clock engine the harness constructs; public calls on another engine instance or in another isolate are outside its accounting. `reset()` clears the history and keeps 2026-07-04, and the next turn renders and answers `2026-07-04`. A session without `templateNow` renders without one and answers the current local or UTC date. |
| `F01.capability` | both speculative profiles | Native CPU reports `ngramSimple` and `draftSimple`. LiteRT-LM Qwen3-0.6B reports no strategy, refuses `ngramSimple` with `LlamaUnsupportedException`, then completes a plain request. |
| `F02.ngram` | `speculative-gguf-cpu` | Greedy output with `ngramSimple(ngramSizeN: 2, ngramSizeM: 4)` matches the greedy baseline, drafts and accepts tokens, and the baseline drafts none. Upstream's default sizes draft nothing for this prompt. |
| `F03.draft_model` | `speculative-gguf-cpu` | `draftSimple` with the target model as its own draft (`draftTokenMax: 2`) matches the baseline and drafts and accepts tokens. |
| `F04.guards` | `speculative-gguf-cpu` | MTP without `loadMtp` throws `LlamaUnsupportedException` and a missing draft model throws `LlamaModelException`; the next request matches the baseline. |

K01 loads the model again in a separate engine with the fixture template as
`LlamaCppModelParams.chatTemplate` and disposes it after the case, so the
profile's other chat cases keep the model's own template. The diagnostics,
clock and speculative requests use their own greedy sampler (temperature 0,
seed 1, top-K 1, repeat penalty 1) rather than the profile's.

```sh
dart run tool/testing/validation.dart local --profile diagnostics-gguf-cpu
dart run tool/testing/validation.dart local --profile clock-gguf-cpu
dart run tool/testing/validation.dart local --profile speculative-gguf-cpu
dart run tool/testing/validation.dart local --profile speculative-litert-cpu
```

On macOS arm64 CPU, unsealed `dart run` diagnostic runs passed every O, K and
F case. The other selected cases passed too, except quick-core `C06.history`
on `clock-gguf-cpu`, which answers `Cedar17` for `cedar17`; the unchanged
`chat-gguf-cpu` profile fails it the same way. These runs are diagnostic, not
qualification.

## Catalog 26: LoRA and text embedding profiles

The focused CPU profiles select their pack and the standard public load check.
Earlier catalogs retain their existing fixtures and case inventory.

| Case | Profile | Required observation |
| --- | --- | --- |
| `L01.apply_and_scale` | `lora-gguf-cpu` | On locked Stories15M MoE Q8_0, the adapter at scale 1 changes the greedy continuation and top-eight next-token scores. Scale 0 restores both exactly, and scale 1 repeats the adapted result. |
| `L02.remove_and_clear` | `lora-gguf-cpu` | Each of `removeLoraSource`, deprecated `removeLora` and `clearLoras` restores the baseline after a verified adapted continuation. The deprecated removal follows deprecated `setLora`. |
| `L03.guards` | Both LoRA profiles | GGUF rejects a missing file and a corrupt GGUF adapter with `LlamaModelException` and repeats the baseline. LiteRT-LM rejects both runtime requests with `LlamaUnsupportedException` and repeats `hello` without reloading. The load-time refusal leaves the engine unloaded, and a plain reload restores `hello`. |
| `X01.raw_and_profile` | `text-embedder-gguf-cpu` | On locked EmbeddingGemma-2 BF16, the raw helper exposes its default getters and matches public engine embeddings within 1e-6 for both single and batch requests. A search-task query matches explicitly prefixed prepared text and differs from the unprefixed output. |
| `X02.matryoshka` | `text-embedder-gguf-cpu` | Single and batch vectors agree within 1e-6 at 768, 512, 256 and 128 dimensions. Each unnormalized vector matches the full vector's leading slice. Normalized vectors have unit norm within 1e-5 and retrieve all four reference documents at every width. The fixed corpus case has a 300-second deadline. |
| `X03.guards` | `text-embedder-gguf-cpu` | Invalid dimensions, raw-profile dimension selection and raw-profile task/document inputs throw `LlamaUnsupportedException`. A valid query repeats after the refusals. |

```sh
dart run tool/testing/validation.dart local --profile lora-gguf-cpu
dart run tool/testing/validation.dart local --profile lora-litert-cpu
dart run tool/testing/validation.dart local --profile text-embedder-gguf-cpu
```

The CLI verifies the LoRA adapter's SHA-256 and byte size before copying
its preparation evidence into the manifest. To reuse verified local adapter
bytes, invoke the package CLI with `--lora <path>` and the appropriate profile.
File journals retain the vectors used by the importer to recompute the text
embedding assertions. The projector-backed multimodal embedding profiles keep
their existing cases.

These local runs exercise the locked artifacts and CPU path. LiteRT-LM LoRA
support is tracked in [#99](https://github.com/leehack/litert-lm-native/issues/99)
and [#264](https://github.com/leehack/litert-lm-native/issues/264). GPU, Web,
other adapter pairs, media and quantized embedding models require separate
qualification.

## Catalog 27: LiteRT-LM routing profiles

The focused native CPU profiles select their packs and the standard public load
check. Earlier catalogs retain their existing fixtures and case inventory. Each
trial loads the locked bundle in a fresh engine under a staged symbolic-link
filename, with an isolated LiteRT-LM cache, records the family the engine
reports as selected (end-of-turn token and chat template from
`LlamaEngine.getMetadata`) and disposes it. The staged
directory is removed after each case without touching the verified bundle.

| Case | Profile | Required observation |
| --- | --- | --- |
| `R01.renamed_qwen3_thinking` | `litert-qwen3-routing-cpu` | The locked Qwen3-0.6B bundle loaded as `download.litertlm` answers `What is 3 + 4?` with `7` and no reasoning when thinking is off, both with no template and with `liteRtLmQwen3ChatTemplate`. With the template and thinking on, it returns separated reasoning and `7`. Both override trials record the hash of `liteRtLmQwen3ChatTemplate`, every trial reports the Qwen3 token `<|im_end|>` and that template as selected, and every trial finishes with `stop`. |
| `R02.bundle_model_type_routing` | `litert-gemma4-routing-cpu` | The Gemma 4 E2B bundle as `download.litertlm` reports Gemma 4 (`<turn|>`) as selected and separates reasoning from the answer `4`. As `Qwen3-0.6B-conflict.litertlm` it keeps the filename-matched Qwen3 route: Qwen3 (`<|im_end|>` and its template) is reported as selected, the answer is `4` and there is no separated reasoning. |
| `R02.bundle_model_type_routing` | `litert-qwen3-routing-cpu` | The Qwen3-0.6B bundle as `gemma-4-conflict.litertlm` follows its declared Qwen3 family: it reports Qwen3 (`<|im_end|>` and its template) as selected, not Gemma 4, and separates reasoning from the answer `7`. |

The locked Qwen3-0.6B revision declares Qwen3 in its bundle metadata, so native
routing selects the Qwen3 template without the override. `R01` therefore checks
the thinking-off and thinking-on behavior of the public override on a declared
bundle. The Catalog 27 trials pass with the override removed and fail when
native routing stops recognizing the declared Qwen3 bundle. Catalog 30 adds
the legacy case tracked in [#1196](https://github.com/leehack/llamadart/issues/1196).
The local-only `litert_lm_renamed_qwen3_e2e_test.dart` also uses the legacy bundle.

`R02` observes the selected family, so it fails when the Gemma 4 filename veto
(#2647) is removed, when the declared Gemma 4 fallback (#2613) is removed, or
when a declared Gemma 4 bundle takes precedence over a Qwen3 filename.
Catalog 30 adds the older Gemma filename conflicts and strict `responseFormat`
checks. The profiles refuse LiteRT-LM Web, whose family detection uses the
filename only and which cannot set the Qwen3 template.

```sh
dart run tool/testing/validation.dart local --profile litert-qwen3-routing-cpu
dart run tool/testing/validation.dart local --profile litert-gemma4-routing-cpu
```

Use an isolated `TMPDIR` so the engines do not prune a shared LiteRT-LM cache.
These local runs exercise the locked artifacts and CPU path. GPU, NPU, other
bundles and non-macOS hosts require separate qualification.

## Catalog 28: Web history, tool and tool-result media profiles

Catalog 28 adds no case. It admits two focused Web profiles that run existing
cases in the Chrome validation host; earlier catalogs reject both profiles and
keep their fixtures, inventories and hashes. Every load case on these profiles
records the engine's public capability report next to its diagnostics, and
the importer compares both with pinned values: the backend name, the runtime
metadata that names the route the loaded engine took, and the runtime, chat,
tool and media capabilities.

| Profile | Selected cases | Required observation |
| --- | --- | --- |
| `chat-litert-web-cpu` | `C01.load`, `C06.history`, `C07.tools`, `C07.tools.auto_text`, `C09.reload`, `C12.recovery` | Qwen3-0.6B LiteRT-LM on the Web CPU runtime (`@litert-lm/core@0.20.1`) loaded through `LlamaBackend.withTextHistory()`: backend `LiteRT-LM web cpu`, chat scope `system-user-assistant-text-and-tools`, structured chat, and `supportsMultiTurnChat` and `supportsToolCalling` true. `C06.history` recalls `cedar17` from the ordered system, user and assistant messages. `C07.tools` returns a parsed `get_weather` call for `auto`, answers `17` from its tool result, answers in text for `none`, and gets the typed refusal `LiteRT-LM Web @litert-lm/core@0.20.1 exposes neither ToolChoice.required enforcement nor a parallel tool-call switch.` for `required`. |
| `qwen3vl-gguf-webgpu` | GGUF quick core and `M01.tool_result_image` | Qwen3-VL-2B Q8_0 with its Q8_0 projector on the pinned WebGPU bridge: backend `WebGPU, CPU`, `n_gpu_layers` 999, the locked model size, a loaded projector and vision, and `toolResultMedia` `image`. The Web host verifies the projector's SHA-256 and size and forwards its URL. `M01.tool_result_image` names the red and blue tool-result images. |

The LiteRT-LM Web 0.20.1 route rejects thinking controls and hides generated
reasoning, so `chat-litert-web-cpu` keeps the model default
(`enable_thinking: true`) and its `hello`, `history` and `tools` prompts end
with Qwen3's `/no_think` switch; without it, the 32-token budget ends inside
hidden reasoning with no visible answer. The runtime exposes no tokenizer or
native token counters, so the profile omits `C02.unicode`
(`litert_web_tokenize_unsupported`) and the raw, single-turn text, cancellation,
limit and benchmark cases (`outside_litert_web_history_tools_scope`).
`qwen3vl-gguf-webgpu` sets `engine_create_case_timeout_ms` to 180000: the
bridge fetches both files again inside `C01.load`, which took about 70 s from
a warm browser cache. A `qwen3vl-gguf-webgpu` interactive run has no worker
console capture and leaves WebGPU placement unverified.
`chat-litert-web-cpu` needs no placement proof, like the native CPU profiles; a
clean bundle run that passes every case qualifies that profile in that browser
only.

```sh
dart run tool/testing/validation.dart build --target web --profile chat-litert-web-cpu --out <new-directory>
dart run tool/testing/validation.dart build --target web --profile qwen3vl-gguf-webgpu --out <new-directory>
dart tool/testing/serve_static_with_headers.dart --directory <bundle> --port 7367
```

Open the served page in Chrome, select the profile, run the tests and use
**Export JSON** or **Export JSONL**. The page re-verifies the journal when
the run ends. The exported journal carries the manifest even when the
manifest exceeds the 32 KiB limit for its console copy.
Safari, Firefox, LiteRT-LM WebGPU, Web tool-result audio and other models
require separate qualification.

### LiteRT-LM Web `0.20.1` qualification (2026-12-11)

The runtime candidate `30e474bb5` ran on an Apple M4 Max with macOS 27.2.1
and Chrome 158.0.8127.108. The Flutter chat smoke used Chrome Headless Shell
160.0.8195.19. Both browsers loaded `@litert-lm/core@0.20.1` from jsDelivr.

| Model and backend | SHA-256 | Result |
| --- | --- | --- |
| Qwen3-0.6B, WebAssembly CPU | `c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108` | `chat-litert-web-cpu` passed all six cases and re-imported with no problems. The truncation scenario verified the 4,096-token executor clamp, output and context limits, and rollback without executing a truncated tool call. |
| Gemma 4 E2B IT Web, `GPU_ARTISAN` | `3a08e8d94e23b814ae5414469c370c503813949acb8ceaa17e4ebf8a35af35b5` | Direct Web history and truncation passed. The 65,536-token context stayed available and the 8,192-token output cap reported `maxTokens`. Headed Chrome verified the typed MTP refusal for this drafter-free bundle and a plain reload. The Flutter chat smoke returned `4` and recorded the 0.20.1 module and Wasm requests. |

The direct Qwen3 context-fill control decoded 994 tokens in all three runs.
The 0.20.0 default reported 1,024 context tokens without terminal metadata.
The 0.20.1 default reported `max_tokens` and 526 context tokens after its
channel-filter rewind. With `filterChannelContentFromKvCache: false`, 0.20.1
reported the same `max_tokens` finish and preserved all 1,024 context tokens.

### LiteRT-LM Web `0.21.0` qualification

Use the same Qwen3-0.6B CPU and Gemma 4 E2B IT Web bundles and SHA-256 values
as the 0.20.1 qualification above. Compare the `chat-litert-web-cpu` journal,
direct JS and Dart history and tool turns, output and context truncation,
and the Gemma 4 drafter refusal and chat app reply. The direct controls pass
flat `maxNumTokens` and `modelCache: false` and use `sendMessageStream()` and
`close()`. The chat smoke records the actual module and Wasm URLs, context
setting, and cache opt-out.

The WebAssembly CPU empty-assistant history case uses a 512-step output cap.
The direct JS and Dart paths must recall `PINE` and stop. The scenario records
the finish reasons and direct decode count, which must be below the cap
because JS also reports `stop` at the output limit. The separate
`chat-litert-web-cpu` journal covers populated assistant history.

With Qwen3-0.6B, both versions think by default. On this prompt, 0.20.1
emitted 243 thought-channel fragments and returned `PINE` in 250 decode steps.
Version 0.21.0 emitted 431 thought fragments and returned `PINE` in 438
steps. At a 256-step cap, 0.21.0 emitted 254 thought fragments and no visible
text. Dart reported `length`. Three runs per pin on each of Chrome 159 and
Chrome for Testing 158 reproduced the 256-step difference in direct JS
and Dart. Callers using a small `maxTokens` with thinking models may see
`length` before visible text. Web thinking controls are tracked in
[#3233](https://github.com/leehack/llamadart/issues/3233).

Both versions passed the same preface and final message to Wasm. The 0.21.0
rendered prompt retains the empty assistant role marker. The bundle template
enables thinking by default, and explicitly setting the 0.21.0 thinking
budget to unlimited reproduced the cutoff. A 243-token thinking budget
forced the thought phase to end and recovered `PINE` in 251 decode steps.
Disabling thinking recovered `PINE` in three decode steps with no thought
fragments. With the same preface and an alternate prompt that asks the model
to quote the earlier user turn twice, unmodified 0.21.0 returned both quotes
in 253 steps. The 243-token thinking budget exposed a literal `</think>` in
the response and reached the 256-step limit.

The Web bundles available for this run have no speculative drafter. MedGemma
2 Web weights were unavailable. Safari 27 qualification stays with
[#2248](https://github.com/leehack/llamadart/issues/2248).

## Catalog 29: LiteRT-LM NPU restart placement

Catalog 29 keeps the catalog 28 case inventory and fixtures. For LiteRT-LM NPU
journals with placement ABI 1 and schema-2 placement records, the importer
also checks placement for both `C08.cancel.restart` requests. Each needs its own
fresh, advancing turn ID. The first needs consistent terminal placement,
including a requested abort. The uncancelled restart must show NPU
participation. Catalogs 28 and earlier retain their existing placement grades.
`C08.overlap` remains outside placement grading.

## Catalog 30: Legacy Qwen3 thinking switch and Gemma 2/3/3n strict schema routing

Catalog 30 adds a two-thread native LiteRT-LM CPU profile for the locked Qwen3
bundle with no family declaration. It versions both routing cases while
preserving the Catalog 27–29 trials and journal import.

| Case and profile | Required observation |
| --- | --- |
| `R01.renamed_qwen3_thinking`, `litert-qwen3-legacy-routing-cpu` | The renamed `download.litertlm` control has no selected EOS or template, no visible answer, and finishes with `length` at 32 tokens. The canonical override selects Qwen3. Thinking off returns `7` or `3 + 4 = 7` without reasoning at the same budget. Thinking on returns `7` with separated reasoning within 512 tokens. Both overrides finish with `stop`. |
| `R02.bundle_model_type_routing`, `litert-gemma4-routing-cpu` | Generic and conflicting Gemma 2, 3 and 3n filenames select declared Gemma 4. The strict probe reports structured output support and returns JSON conforming to the `verdict: OK` schema. The generic probe enables thinking. The Qwen3 filename keeps its route and refuses strict schema with thinking via `LlamaUnsupportedException`. |
| `R02.bundle_model_type_routing`, `litert-qwen3-routing-cpu` | Under `gemma-4-conflict.litertlm`, declared Qwen3 reports structured output support, returns schema-conforming JSON with thinking off, and refuses strict schema with thinking on via `LlamaUnsupportedException`. |

Each trial uses the same engine for its chat turn and strict probe. The re-import
checks the capability, requested thinking mode, admission, finish reason,
decoded schema result and exception type against the locked trial.

```sh
TMPDIR="$(mktemp -d)" dart run tool/testing/validation.dart local \
  --profile litert-qwen3-legacy-routing-cpu --model /models/legacy/Qwen3-0.6B.litertlm \
  --out /receipts/litert-qwen3-legacy-routing-cpu
TMPDIR="$(mktemp -d)" dart run tool/testing/validation.dart local \
  --profile litert-qwen3-routing-cpu --model /models/declared/Qwen3-0.6B.litertlm \
  --out /receipts/litert-qwen3-routing-cpu
TMPDIR="$(mktemp -d)" dart run tool/testing/validation.dart local \
  --profile litert-gemma4-routing-cpu --model /models/gemma-4-E2B-it.litertlm \
  --out /receipts/litert-gemma4-routing-cpu
dart run tool/testing/validation.dart report --out /receipts/litert-qwen3-legacy-routing-cpu
dart run tool/testing/validation.dart report --out /receipts/litert-qwen3-routing-cpu
dart run tool/testing/validation.dart report --out /receipts/litert-gemma4-routing-cpu
```

Check `summary.problems` in each `results.json`. The source-local runs can
pass every case and still report unverified portable-bundle provenance.
LiteRT-LM Web uses filename matching and these profiles refuse it. Other
bundles, accelerators and hosts need separate qualification.

## Catalog 31: Desktop video input

The `video-gemma4-cpu` profile uses Gemma 4 E2B IT Q4_K_S and the locked F16
projector on macOS arm64, Linux x64/arm64 and Windows x64. Install FFmpeg
and put both `ffmpeg` and `ffprobe` on PATH before running the
[sealed desktop bundle](../packages/llamadart_validation/README.md#desktop-video-input).
An unavailable tool blocks model preparation.

| Case | Required observation |
| --- | --- |
| `Y01.video_parity` | At 1 fps, file and byte input identify the color at 00:01 with equal prompt token counts. The text-only control answers MISSING. |
| `Y02.video_sampling` | Prompt count above the text-only control must be within two tokens of 183 at 1 fps and 699 at 4 fps. The 4 fps answer identifies the later color. A one-frame cap at 4 fps raises a typed inference error naming that cap. |

The fixture contains two seconds of synthetic video. Two and eight sampled
frames account for the respective token budgets. A missing frame costs 86
tokens at the locked dimensions, so a tolerance of two tokens cannot hide it.
Reversed frame order, a clip made entirely of copies of the last frame, and
damage confined to the final frame can all pass these checks.

Each case has a 180-second deadline. [#3350](https://github.com/leehack/llamadart/issues/3350)
tracks host receipts. Missing-tool refusals and in-decode cancellation use
the [native video qualification](https://github.com/leehack/llamadart/pull/3349).

## Speech and image capability packs

The speech and image packs have their own catalogs (`speech_catalog.dart` and
`image_catalog.dart`, both version 1), so text and embedding catalogs and
journals are unchanged. Each case records every bound capability member through
the public API and compares it exactly with a pinned snapshot; a missing,
extra, malformed or different value fails the case.

| Case | Profile | Required observation |
| --- | --- | --- |
| `A01.stt_capabilities` | `assets/speech/stt.json` | `SpeechToTextEngine.attach` with `Qwen3AsrAdapter` reports the pinned snapshot on a fresh unloaded `LlamaEngine`, on the loaded Qwen3-ASR model (complete encoded input, `streamingInputUnsupportedReason` naming the windowed and live adapters, backend `CPU` or `Metal`, matching `LlamaEngine.getBackendName`) and after the recognizer is disposed. |
| `A01.stt_capabilities` | `assets/speech/voxtral-stt.json`, `assets/speech/granite-speech-stt.json`, `assets/speech/nemotron-omni-stt.json` | The matching whole-file adapter reports the unloaded, loaded and disposed snapshots. Both file and byte inputs must transcribe the locked reference with zero word errors. |
| `A01.stt_capabilities` | `assets/speech/litert-asr.json` | The dedicated Moonshine Tiny recognizer reports `LiteRT-LM ASR CPU` with float PCM streaming input, partial results, input backpressure and cancellation; a second recognizer reports the disposed snapshot. |
| `A02.tts_capabilities` | `assets/speech/tts.json` | `TextToSpeechEngine.attach` with `Qwen3TtsAdapter` reports the pinned snapshot on a fresh unloaded `LlamaEngine` (backend `Native auto`), on the loaded Qwen3-TTS model (24 kHz mono, ten languages, speaker reference, incremental audio, no predefined voices) and after the synthesizer is disposed. |
| `I01.capabilities` | `image-sdxs-cpu`, `image-sdxs-metal` | `ImageGenerationEngine.checkRuntime` before load (`MTL0`, devices `MTL0`, `BLAS`, `CPU`, runtime version `unknown`), the loaded engine (`CPU` or `MTL0`, model `SDXS (512-DS)`) and the disposed engine match the macOS arm64 pins. |
| `I02.generate` | `image-sdxs-cpu`, `image-sdxs-metal` | One-step 512x512 euler/discrete generations on the engine that reports the profile's loaded backend, with `ImageGenerationResult.seed` 42, 42 and 7, each return one image whose PNG decodes to 512x512 8-bit RGB with at least 4,096 colors; the repeated seed gives identical decoded pixels and the other seed different pixels. |

```sh
dart run tool/testing/validation.dart speech --pack stt --backend cpu --out <new-directory>
dart run tool/testing/validation.dart speech --pack voxtral-stt --backend cpu --out <new-directory>
dart run tool/testing/validation.dart speech --pack granite-speech-stt --backend cpu --out <new-directory>
dart run tool/testing/validation.dart speech --pack nemotron-omni-stt --backend cpu --model <model.gguf> --projector <mmproj.gguf> --out <new-directory>
dart run tool/testing/validation.dart speech --pack tts --backend cpu --out <new-directory>
dart run tool/testing/validation.dart speech --pack litert-asr --backend cpu --model <moonshine_tiny_5s_i8.tflite> --tokenizer <moonshine_tokenizer.json> --out <new-directory>
(cd packages/llamadart_validation && dart run bin/image.dart --profile image-sdxs-cpu --out <new-directory>)
(cd packages/llamadart_validation && dart run bin/image.dart --profile image-sdxs-metal --out <new-directory>)
```

For Nemotron Omni, allow space for the 24.2 GB locked model and projector.
Run CPU and Metal separately with a new output directory for each.

`bin/image.dart` verifies the locked checkpoint (`--model`, or a cached or
downloaded copy) and writes `image-results.json` and the three PNGs. Both CLIs
re-read the written report and exit 1 when a capability case is missing or does
not verify again. Re-verification takes the backend from the profile ID
(`image-sdxs-cpu` loads `CPU`, `image-sdxs-metal` loads `MTL0`) and decodes the
written PNGs. A speech report must carry its pack's lock, digest and verified
artifact preparation, a backend the pack admits (`litert-asr` is CPU only) and,
for GGUF packs, a runtime observation naming the backend the engine reported. Recorded runs are JIT diagnostics on macOS arm64, not
qualification: no locked model reports timestamps, confidence, diarization,
language detection or hints, output backpressure, predefined voices or an
incremental-audio refusal, so those members are checked only at their pinned
false, empty or null values. Web, mobile, Linux, Windows, other accelerators
and image quality need their own evidence.

## Android Vulkan embedding performance (#1304)

| Evidence | Device | Runtime | Model | Result |
| --- | --- | --- | --- | --- |
| Firebase Test Lab `matrix-301ijrtnk21g2` | Pixel 8a (Tensor G3, Mali-G715, Android 14) | native v0.9.0, llama.cpp `cd959bae9` | EmbeddingGemma 2 Q8_0 | Verdict UPSTREAM: warm medians for 9 / 46 tokens were CPU 50.8 / 145.7 ms, llamadart policy 1251 / 1571 ms, llama.cpp defaults 903 / 1119 ms (at least 7.7x CPU); Q8_0 `MUL_MAT` took 89.9% of attributed GPU time; vectors matched the CPU. |

This covers one device, model and quantization and qualifies no other GPU.
See [Known platform issues](../website/docs/platforms/known-platform-issues.md).

## iOS full-VAE graph split (#1047, 2026-11-13)

stable-diffusion-native `v0.3.0-4` (native commit `4a84ac24`, manifest SHA-256
`86c674911194b5b59f2e78f1906052af2df899ca60de56881690efcf0a6833a1`) splits
Metal graphs on iOS through upstream's eval callback at 2^26 elements and
exports `sd_dart_graph_split_set_threshold`, `sd_dart_graph_split_threshold`
and `sd_dart_graph_split_cuts`. The core lifts its full-VAE iOS Metal refusal
when the threshold getter exists and returns above 0.

DDP ran the XCFramework (zip SHA-256 `0d022638f54be80aa75fd8e73a94d139ad8887f4f3c73084501369ca5e7ac354`)
with the SD-Turbo full-VAE harness:

| Run | Devices | Result |
| --- | --- | --- |
| C1, split arms | iPhone 16 Pro, iOS 18.3 | every arm passed 3 of 3 decodes |
| C1, split off | iPhone 16 Pro, iOS 18.3 | third decode failed with the GPU command-buffer error (watchdog) |
| C2b soak | iPhone 16 Pro, iPhone 17 Pro | 30 of 30 decodes passed, one image hash, flat footprint |

On the iPhone 17 Pro (iOS 26.5.1) the second engine dispose kept about 2 GB
resident and later loads failed the memory check; the iPhone 16 Pro returned to
its baseline ([#2004](https://github.com/leehack/llamadart/issues/2004)).
Runtime `v0.3.0-5` carries the ggml `vm_allocate` host-buffer fix for it.

The `v0.3.0-6` pin adds Apple model-loader scratch release; its
qualification is recorded below, separately from these historical v5 measurements.

Repin soak of runtime `v0.3.0-5` (source `f7dcae3bb`): DDP session
`session-790c4db5-300b-4c86-aeb0-2e74585a34a2`, record `R1047`, SD-Turbo q8_0 with its embedded full VAE,
4 load/dispose cycles per device. The preserved harness calls
`profile.buildModel(modelPath: modelFile)` without `taesdPath`; the original
v5 soak and the v4/v5 A/B therefore both used full VAE. Both jobs passed with no `load_failed`
and stable decode hashes.

| Device | Peak per load | After dispose |
| --- | --- | --- |
| iPhone 17 Pro, iOS 26.5.1 | about 2.4 GB | 163 to 190 MB (148 MB baseline); the old runtime kept about 2 GB |
| iPhone 16 Pro, iOS 18.3.2 | about 2.4 GB | about 370 MB, flat across cycles (125 MB first-cycle baseline; earlier v3/v4 measured about 150 MB on this device/model) |

#### v0.3.0-6 full-VAE disposal qualification (2026-11-15)

Tested source: `6b191b28b0f39eae1368fc76ea37f8051c5d2cb8`, session
`session-5511bf15-6626-4b14-b920-70836728c503`, test ZIP SHA-256
`a7af0af3d97606d2e93d0eacb84f4307d521ca6120a6ae50bbbb601f255881a8`.
Both devices completed four loads/disposals and eight successful decodes with
no failures on Metal (`MTL0`). The preserved harness used the same SD-Turbo
q8_0 model with its embedded full VAE, no `taesdPath`, at 512x512, one step,
guidance 1 and seed 42. Per-device PNG hashes were unchanged across v4/v5/v6.

| Device / OS | v4 end residual (MiB) | v5 end residual (MiB) | v6 end residual (MiB) |
| --- | --- | --- | --- |
| iPhone 16 Pro / iOS 18.3.2 | 21.38–25.56 | 239.66–240.56 | 37.91–40.05 |
| iPhone 17 Pro / iOS 26.5.1 | about 1.9 GiB retained after the first cycle | 28.23–43.63 | 32.36–43.95 |

Residuals are relative to each run's first baseline, before epilogue heap
churn. V6 substantially reduces the v5 iOS 18 residual and keeps iOS 26 near
v5; small nonzero residuals remain. These are single-session observations,
not proof of zero leaks. The historical v4 iOS 26 provider result was PASS,
but its raw log has one `load_failed` and five disposal records; it was not a
clean functional pass.

Raw configs report `runtime_version: unknown`. Independent binary provenance
verified the published v6 XCFramework SHA-256
`7e5a79218d731ce7fb6b54020190a79630bd843d9a1dbafb24e5f0442ab95cb8`,
matching UUID `7C8D9AC4-524A-309E-A24B-FF6FF5A7B673` and byte equality after
signature removal and normalization of `__LINKEDIT.vmsize`. The evidence bundle
retains `results/ab-v6/evidence-report.md`, `comparison.json`,
`bundles/ab-v6/state.json` and `artifact-verification.json` under
`llamadart-evidence/issue-2004`. Original logs remain unchanged. This follow-up
changes documentation only; tested source and v6 native binary are unchanged.

#### v0.3.0-4 public API qualification

Final qualification of the public API at PR head `6109c8d1e` with the published
`v0.3.0-4` pin: DDP session `session-954952c8-39c6-4878-9f17-ca2c6efed56b`,
bundle SHA-256 `d102c07aac8577e1ca730438650829d34644450fa501cd6af2c51be88ab0ff9c`.
Both devices loaded SD-Turbo with its embedded full VAE on `MTL0` at 512x512
through `ImageGenerationEngine`, with no bypass.

| Device | Result |
| --- | --- |
| iPhone 16 Pro, iOS 18.3.2 | 6 of 6 decodes, one image hash, about 7.0 to 8.3 s each |
| iPhone 17 Pro, iOS 26.5.1 | 6 of 6 decodes, one image hash, about 4.4 to 4.7 s each |

Only that recipe is device-qualified. External VAE/TAESD components, SDXL-size
VAEs, larger resolutions and SDXS through `sd_dart_new_sd_ctx` are admitted but
not qualified on iOS Metal.


## Catalog 17 multimodal chat

The `multimodal-chat-gemma4-cpu` profile locks the Gemma 4 E2B Q4_K_S model and
its F16 projector from the same immutable revision. The dedicated profile runs
the load case and three public user-media cases.

| Case | Passing evidence |
| --- | --- |
| `V01.image` | With the same prompt, red and blue PNGs yield their respective color. The text-only request returns `MISSING`. |
| `V02.audio` | The same prompt gives both choices for each synthetic WAV. The model selects the word carried by that clip, `banana` or `penguin`. The text-only request returns `MISSING`. |
| `V03.projector` | The public flags and capability report agree before and after unloading. Both media requests throw `LlamaUnsupportedException` identifying the missing projector. The structured-source and path reload APIs each restore advertised media support, and the final image request recovers. |

The media cases allow three minutes each on CPU. The runner checks the synthetic file bytes against the fixture digests. The
journal keeps a digest and part type from each recorded user request alongside
its raw answer and completion. The importer independently rechecks the
locked prompts, digests, answers, capability transitions and typed refusal
records. Both answers must finish normally. Earlier catalogs retain their
case inventory, fixtures and hashes.

```sh
dart run tool/testing/run_local_e2e.dart --scenario validation-multimodal-chat \
  --model-path /path/to/gemma-4-E2B-it-Q4_K_S.gguf \
  --mmproj-path /path/to/mmproj-F16.gguf --dry-run
```

Remove `--dry-run` to build the portable desktop runner and execute the pack.
When local model files are omitted, the runner downloads the profile's locked
artifacts. The run directory printed by the scenario contains the bundle and
the evidence journal. Qualification applies to the recorded native CPU host
and artifacts. Web, mobile, GPU, LiteRT-LM, and other models need their own
evidence.
