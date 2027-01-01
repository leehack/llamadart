# llamadart validation

Private maintainer package (`publish_to: none`). It exercises the exported
llamadart API through the same core on desktop, Flutter mobile, and Web.
It is independent of the public package's implementation and exports.

## Public capability coverage

`assets/capability_coverage.json` maps source-derived public engine APIs,
exported top-level functions, capability report members, and the support
matrix's runtime-feature rows to an existing feature/case/profile binding or an
explicit exemption. From the root:

```sh
dart test -p vm test/unit/tooling/validation_coverage_test.dart
```

CI rejects missing/stale/duplicate mappings, invented cases, missing profiles
and cases that no declared profile selects. Exemptions need a concrete reason
and a GitHub issue. The test prints the current gap inventory; do not maintain
a second copied list.
The speech and image capability members bind to the `speech_capabilities` and
`image_capabilities` packs, whose catalogs are versioned apart from the text
catalog ([speech and image capability packs](#speech-and-image-capability-packs)).

A mapping is not a test run or qualification result. It does not waive
unsupported-path negatives, physical-device evidence, provenance or release
gates. Review new exemptions; do not hide a missing pack behind a generic
reason. The registry authorizes no Firebase/GCE runs.

This private harness and the chat app that imports it are both excluded from
the core pub archive. Run them from a repository checkout.

## Tool-stream replay regressions

`test/public_tool_streaming_test.dart` feeds the #740 GPT-OSS text-first frame
and #741 Gemma 4 post-call answer through the real public `LlamaEngine.create`
path and `PublicValidationEngine`. It asserts exact content, tool arguments,
completion order, native GPT-OSS header continuations, hidden reasoning with
`none`, literal thought markers and `auto`/`required`/`none`
controls under split UTF-8 delivery.
Run it from this package with `dart test -p vm test/public_tool_streaming_test.dart`;
the validation-harness CI lane runs it too.

These are deterministic adapter regressions supporting the existing tools pack,
not inference or grammar-enforcement evidence. They do not qualify a model,
backend or physical device. The other family cases under #740 and #741 remain
open.

Catalog 6 also tests native cancellation and overlap independently of visible
output, including EOF-gated GPT-OSS streams. A measured control calibrates the
trigger; native token reduction or an actual overlap rejection proves the
in-flight condition. A missed condition stays NOT_RUN, and older journals keep
their original results. See [the case contract](../../doc/cross_platform_validation.md#catalog-6-in-flight-cancellation-and-overlap).

Catalog 7 runs `C08.cancel.restart` and `C08.overlap` on LiteRT profiles too;
LiteRT journals from older catalogs keep both omitted. See
[the catalog 7 notes](../../doc/cross_platform_validation.md#catalog-7-litert-lm-restart-and-overlap).

## Structured-output pack

Catalog 8 adds `S01`–`S08`, selected by `structured_output` focus or release
selection. `structured-gguf-cpu` and `structured-gguf-metal` lock Qwen3-0.6B
Q8_0, whose Hermes tool format accepts canonical JSON Schema tools. The cases
use only public API: capability flags, `json_object` and `json_schema`
`responseFormat`, `createStructuredJson`, a strict GBNF grammar, a word-triggered
lazy grammar, typed rejection of malformed, mismatched and unsupported output,
streamed partial/final parsing and a JSON Schema tool. Each constrained request
asks for output an unconstrained model would not produce; an unconstrained
control that already conforms leaves the case NOT_RUN. The importer rechecks
passing evidence with an independent schema check. LiteRT profiles run only
`S01` (catalogs 8–9 retain their all-false expectation) and WebGPU omits the lazy-grammar case. Older journals
keep their catalogs. See
[the runbook](../../doc/cross_platform_validation.md#catalog-8-structured-output-pack).

## Catalog 10 native schema capability

`S01.capabilities` version 2 keeps grammar/lazy flags false for LiteRT-LM and
computes the structured-output expectation from the locked corrected Qwen3
CPU profile, verified macOS arm64/runtime payload identity and actual CPU
delegate diagnostics. Provider admission is supplemental, never the oracle.
Known excluded hosts/delegates expect false; unprofiled model bytes or missing
provenance remain NOT_RUN/incomplete, not evidence of unsupported behavior.
An unexpected refusal on the known-supported profile fails. The importer
recomputes the expectation and binds diagnostics to the load case. Catalogs
1–9 and their fixture hashes retain their original contracts.

S01 is capability evidence only. Native enforcement and lifecycle coverage is
the `litert-lm-json-schema` local scenario; no broader schema, Web, GPU or
other-model qualification follows from a capability flag.

## Tokenization pack

Catalog 9 adds `T01.roundtrip` and `T02.count`, selected by `tokenization`
focus or release selection. `tokenization-gguf-cpu` locks the existing tiny
Stories15M GGUF. Both cases call the public engine without injected special
tokens over a fixed corpus: empty input, ASCII, repeated/edge whitespace,
newlines/tabs, accented text, emoji, Korean, combining marks, Chinese and Arabic.
The first requires repeated IDs and exact decoded text; a locked model prefix
is permitted only for nonempty input. The second calls public `getTokenCount`
and compares it with `tokenize(addSpecial: false).length`. The importer checks
all rows independently. A reference adapter without public token count records
that case NOT_RUN; direct native-reference profiles omit this public API pack.

Catalogs 1–8 retain their inventories. Model-free tests exercise the production
engine/adapter and reject corrupted evidence; they qualify no tokenizer, model,
backend or device. Exact upstream token IDs, `addSpecial: true`, special-token
rendering and normalization-specific model families need separate evidence.
See [the case contract](../../doc/cross_platform_validation.md#catalog-9-tokenization-pack).

## Sampler controls pack

`sampler-gguf-cpu` locks Stories15M on native CPU. Catalog 16 uses recorded
token IDs to detect ignored frequency penalties, history windows and logit
bias. Both the runner and importer check the default control, changed
request and repeat. The pack also checks generated tokens, ranked alternatives
and their log-probabilities against a recorded baseline.
Catalog 18 adds typical-P, top-n-sigma, XTC, dynamic temperature, Mirostat v2
and DRY. The greedy cases use locked token sequences, and the seeded cases
check output changes and repeatability on the same host. See the
[Catalog 18 case contract](../../doc/cross_platform_validation.md#catalog-18-extended-native-sampler-and-dry-baselines)
and the [local run command](../../doc/cross_platform_validation.md#catalog-15-sampler-controls).

Catalog 19 adds two cases to the same locked profile. `G16.mirostat_v1`
requires a repeat for every seed and a difference from both Mirostat off and
Mirostat v2 across the fixed seeds. `G17.dry_sequence_breakers` keeps DRY
enabled and changes only the breaker list to `['with']`. The default breakers
must reproduce the Catalog 18 DRY sequence. The custom breaker must restore
the locked greedy sequence on both trials. Catalog 18 journals retain their
original cases and hashes.

Catalog 20 raises G16's Mirostat tau to 3.0 for both modes and keeps eta at
0.1 and seeds 1–4. G16 records the locked greedy baseline and requires
Mirostat v1 to differ from it on at least two seeds. The other comparisons
and repeat checks still apply on the same host. Catalog 19 journals retain
their original G16 oracle and fixture hash.

Catalog 21 gives G17 a 16-token limit and a custom breaker list of `['to']`.
The default breakers, custom breakers, and DRY off must produce three
distinct locked sequences. The custom sequence must repeat exactly. G17 in
Catalogs 19–20 retains its original 12-token oracle.

Catalog 22 upgrades G02–G05 to case version 2. G02 requires seeded Min-P 0.2
to differ from both the greedy and unfiltered outputs for the same seed,
with an exact repeat for each seed. G03 and G04 check separate locked token
sequences for repeat and presence penalties. G05 checks the exact greedy
prefix and the single space before the forced message at each budget.
Catalogs 15–21 retain their original case contracts. See the
[Catalog 22 case contract](../../doc/cross_platform_validation.md#catalog-22-sampler-control-discrimination).

Catalog 23 upgrades G02 to case version 3. Min-P 0.2 must also differ from
Min-P 0.4 for at least one seed, so a request applied at the higher threshold
fails. Catalog 22 receipts keep their version 2 contract.

Catalog 24 adds three focused packs: `diagnostics` (O01–O04) and
`speculative_decoding` (F01–F04) on Stories15M CPU, with a LiteRT-LM CPU
profile that runs only the F01 refusal, and `session_clock` (K01) on
Qwen3.5 0.8B CPU with a locked `strftime_now` template. Each runs only on the
profile that focuses it. See the
[Catalog 24 case contracts](../../doc/cross_platform_validation.md#catalog-24-diagnostics-template-clock-and-speculative-decoding).

Catalog 25 upgrades `C06.history` and its public system wire, no-system, and
combined controls to case version 2. All four compare the entire trimmed reply
to the expected token, ignoring capitalization. Earlier catalogs retain case
version 1 for declared history cases and preserve their recorded verdicts.

## LoRA and text embedding profiles

Catalog 26 adds focused CPU profiles for LoRA and projector-free text
embeddings. The Stories15M MoE profile verifies the locked adapter before use
and checks output and next-token scores across scale changes, removal and
clearing. The LiteRT-LM CPU profile checks that runtime refusal preserves the
loaded model and load-time refusal requires a plain reload. The EmbeddingGemma-2
BF16 profile checks task formatting, raw and batch parity, normalization,
retrieval at four Matryoshka widths and typed guards. All three use two CPU
threads. See the
[Catalog 26 runbook](../../doc/cross_platform_validation.md#catalog-26-lora-and-text-embedding-profiles).

## LiteRT-LM routing profiles

Catalog 27 adds two focused native CPU profiles. A host-created temporary
directory holds symbolic links with the locked filenames and an isolated
LiteRT-LM cache, and it is removed after each case; the verified bundle stays in
place. The Qwen3-0.6B profile loads the bundle as `download.litertlm` with no
template and with `liteRtLmQwen3ChatTemplate` for thinking off and on, and as
`gemma-4-conflict.litertlm` to check that its declared Qwen3 family wins. Each
trial records the family the engine reports as selected. The
Gemma 4 E2B profile loads it as `download.litertlm` and as
`Qwen3-0.6B-conflict.litertlm`.

Catalog 30 adds an undeclared legacy Qwen3 bundle whose renamed control
returns no answer at the token limit until the public override selects Qwen3.
The routing case adds Gemma 2, 3 and 3n filename conflicts and checks strict
`responseFormat` admission after the chat turn. Gemma 4 produces
schema-conforming JSON, while Qwen3 admits the schema with thinking disabled
and gives a typed refusal with thinking enabled. All three profiles use two
CPU threads and refuse LiteRT-LM Web, where only filenames select a family.
See the [Catalog 30 runbook](../../doc/cross_platform_validation.md#catalog-30-legacy-qwen3-thinking-switch-and-gemma-233n-strict-schema-routing).

## Web history, tool and tool-result media profiles

Catalog 28 adds no case; earlier catalogs reject its two Web profiles.
`chat-litert-web-cpu` runs Qwen3-0.6B on LiteRT-LM Web CPU through
`LlamaBackend.withTextHistory()` for `C06.history`, `C07.tools` and
`C07.tools.auto_text`. `qwen3vl-gguf-webgpu` runs Qwen3-VL-2B with its
projector on the WebGPU bridge for `M01.tool_result_image`. Every load case on
these profiles records the engine's public capability report next to its
diagnostics, and the importer compares both with pinned values. See the
[Catalog 28 runbook](../../doc/cross_platform_validation.md#catalog-28-web-history-tool-and-tool-result-media-profiles).

Catalog 32 adds Gemma 4 E2B browser profiles. `gemma4-gguf-webgpu` supplies
the locked GGUF size to select memory64 and checks hardware placement from
the bridge worker. `gemma4-litert-web-gpu` covers history and tools with
thinking disabled. Its report leaves placement unverified because the
LiteRT-LM browser API exposes no native placement log. See the
[Catalog 32 runbook](../../doc/cross_platform_validation.md#catalog-32-gemma-4-browser-profiles)
for the locked artifacts and Chrome measurements.

Catalog 33 gives `C08.cancel.early` case version 2. For Web GGUF WebGPU,
the reply after cancellation must match the earlier passing `C04.hello`
in the same run, including its finish and public completion-token count.
Other backends keep the existing recovery assertion. Catalog 32 and earlier
retain their original grading and hashes.

## LiteRT-LM NPU restart grading

Catalog 29 adds placement grading for the two turns in the existing
`C08.cancel.restart` case when a placement ABI 1 journal records turn IDs.
Catalogs 28 and earlier retain their original placement results. See the
[Catalog 29 runbook](../../doc/cross_platform_validation.md#catalog-29-litert-lm-npu-restart-placement).

## Speech and image capability packs

Speech capability catalog 1 runs `A01.stt_capabilities` in the `stt`,
`voxtral-stt`, `granite-speech-stt`, `nemotron-omni-stt` and `litert-asr` packs, and
`A02.tts_capabilities` in `tts`. Right after the
model loads, the check records every `SpeechToTextCapabilities` or
`TextToSpeechCapabilities` member for a fresh unloaded `LlamaEngine` (GGUF
packs), the loaded model and the disposed speech engine, and compares each with
the pinned snapshot in `lib/src/speech_catalog.dart`. The speech CLIs re-read
the written `speech-results.json` against the pack's `assets/speech/` lock and
exit 1 when the case is missing or does not verify again.

Run the Voxtral, Granite Speech and Nemotron Omni packs one at a time from
this package. Each locks its model and projector by revision, size and
SHA-256 and requires a zero word error rate on the JFK WAV with both file
and byte inputs.

```sh
TMPDIR="$(mktemp -d)" dart run bin/speech.dart --pack voxtral-stt --backend cpu --out /tmp/voxtral-stt-report
TMPDIR="$(mktemp -d)" dart run bin/speech.dart --pack granite-speech-stt --backend cpu --out /tmp/granite-speech-stt-report
TMPDIR="$(mktemp -d)" dart run bin/speech.dart --pack nemotron-omni-stt --backend metal --model <model.gguf> --projector <mmproj.gguf> --out /tmp/nemotron-omni-stt-report
```

Each output directory must be new. Use `--model` and `--projector` to reuse
local GGUF files. The pack verifies their bytes against the lock.
The Nemotron Omni pack requires Metal. The pair needs 24.2 GB of storage
and additional memory for inference. It is covered by the
[NVIDIA Open Model Agreement](https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-agreement/).

Image capability catalog 1 runs the locked SDXS `image-sdxs-cpu` and
`image-sdxs-metal` profiles on the host with `bin/image.dart`.
`I01.capabilities` records `ImageGenerationEngine.checkRuntime` before load,
the loaded engine and the disposed engine against the pinned values in
`lib/src/image_catalog.dart`; the device list and runtime version are pinned
for macOS arm64 only, so other hosts fail it until their values are recorded.
`I02.generate` generates 512x512 images with seeds 42, 42 and 7, records the
seed each result reports, and requires each written PNG to decode to the
recorded pixels, identical for the repeated seed and different for the other. The
package bundles the opt-in `stable_diffusion` runtime for this runner. See the
[speech and image capability runbook](../../doc/cross_platform_validation.md#speech-and-image-capability-packs).

## Running validation

Start from the repository root:

```sh
dart run tool/testing/run_local_e2e.dart --scenario validation-harness
dart run tool/testing/validation.dart local --profile tiny-gguf-cpu
dart run tool/testing/validation.dart local --profile tiny-gguf-lifecycle
dart run tool/testing/validation.dart build --target desktop --out .dart_tool/validation/bundles/desktop
```

See [the runbook](../../doc/cross_platform_validation.md) for models, bundles,
Firebase/GCE setup, run/recovery commands, evidence and cost boundaries.
See [the full plan](../../doc/cross_platform_validation_plan.md) for subsequent
platform and feature qualification. A quick run does not qualify a release.

`assets/profiles/` locks each model URL/revision/SHA256/size and inference
configuration. The standard `chat-litert-cpu`, `chat-litert-gpu` and
`chat-litert-auto` profiles lock the corrected Qwen3-0.6B bundle, checked by the
`qwen3-litert-cpu-unicode` and `qwen3-litert-gpu-unicode` root scenarios. The
GPU scenario checks exact public split-token decoding and the `C02.generate`
fixture as the first request on a fresh engine. Qualification follows the
executed platform, backend and request sequence.

Use `chat-litert-cpu-unicode` or `chat-litert-gpu-unicode` to add
`C02.generate` to the usual native validation sequence. Both focused profiles
lock the corrected bundle. The Flutter QA app discovers them from the package
assets, and the native bundle builder accepts either ID as `--profile`.
See [the Unicode runbook](../../doc/cross_platform_validation.md#qwen3-litert-lm-unicode-554)
for Android staging, iOS signing and the browser result.

The S24 negative control retains its original GPU profile outside the standard
inventory. See [the S24 staging instructions](native/android_litert/README.md).

If you supplied a legacy `Qwen3-0.6B.litertlm` with `--model`, download the
corrected file from the revision-locked URL in the profile. Verify its
613,722,264-byte size and SHA-256
`c5f39b4191926786c3e6668b62af4d6eb15248dfc7a5348252a9b406f33f2108`,
then replace the old file or point `--model` at the verified copy. Both
revisions use the same filename. Managed validation downloads use a
digest-specific cache directory.

A LiteRT profile with `backend: auto` passes `ComputeDevice.auto` and
`GpuBackend.auto`, allowing the runtime's platform default and GPU-to-CPU
fallback. It does not force CPU placement or prove accelerator execution;
explicit `cpu`, `gpu` and `npu` profiles retain their device requests.
`chat-litert-auto` can exercise the Galaxy S24 GPU engine failure and CPU
retry. Record the observed placement in each run. [#1458](https://github.com/leehack/llamadart/issues/1458)

`lib/llamadart_validation.dart` is the platform-neutral suite; conditional native
adapters and `lib/io.dart` handle filesystem/runtime checks. `bin/run.dart` and `bin/report.dart` are the
CLI entrypoints. Flutter uses the package's profile assets and shared runner.
Native wrappers persist JSONL per event; reports always derive from that journal.
`assets/image_profiles/` holds the Firebase image-generation device checks, which
run the chat app's image test (or, for `image-settings-*`, its image settings
comparison) and are graded by its image evidence verifier
([image-generation profiles](../../doc/cross_platform_validation.md#image-generation-profiles)). The two SDXS profiles also
drive the local image capability pack.

Inspect the locked Tensor G5, Tensor G6, SM8650 and MT6989 profiles with
`validation.dart npu-preflight`. They use local Android instrumentation to
stage a verified model sidecar in app-private storage and record terminal
placement ABI 1 through the public API on LiteRT-LM `0.21.0-5`. Preview the
Tensor G6 workflow with
`run_local_e2e.dart --scenario android-litert-npu-tensor-g6 --dry-run`.
At `0.20.1-5`, the DDP Pixel 11 Pro harness passed all 17 Tensor G6 cases,
and G5, SM8650 and MT6989 passed direct owner C ABI probes. At `0.21.0-4`, the
Tensor G6 and SM8650 profiles passed all 17 functional cases through the public
API, from builds with modified source, so neither run counts as qualified.
Tensor G5 and MT6989 at `0.21.0-4` and MT6991/MT6993 remain `NOT_RUN`.
The four current `0.21.0-5` profile locks are pending device qualification.
See the [NPU input runbook](../../doc/cross_platform_validation.md#npu-input-preparation).

Exit 0 means this selected run qualified, 1 means failed/incomplete.
Unknown/dirty source provenance, missing execution proof, unknown backend placement, skipped mandatory cases and missing
records remain incomplete. Imported model preparation must prove the locked
SHA256 and byte size. Desktop qualification additionally requires the portable
CLI's verified runtime inventory and bundle manifest hash; JIT remains diagnostic.
The CLI rejects runtime overrides, validates its environment and runtime payload,
and anchors native discovery to the bundle. Older desktop journals without this
proof preserve assertions but no longer qualify when reimported. `release` selection deliberately records unimplemented
feature packs as NOT_RUN until their fixtures and wrappers are qualified.
The reporter derives mandatory cases, effective settings and accelerator-proof
requirements from the validated profile. Self-declared inventory, rehashed
conflicting settings and per-record unsupported exemptions cannot waive them.

Reports expose independent `summary.qualification_gaps`: assertion failures,
execution errors, unexecuted cases, missing accelerator evidence, incomplete
provenance, and journal/lifecycle problems. Multiple gaps can coexist. An
unverified accelerator does not establish model or platform incompatibility;
successful inference also does not prove GPU/NPU execution. Execution errors
require diagnosis against the retained native logs and host setup. The HTML
report shows these distinctions and the placement verifier's reason. These
diagnostics do not relax qualification requirements or replace case results.

`C01.load` measures public load/readiness, which can precede native engine
initialization. In LiteRT, the first `C02.unicode` tokenization call can include
deferred engine creation. Its `tokenize_call_ms` is therefore not isolated
tokenizer latency. The runner records this timing scope, separate detokenization
latency, and the active public operation on errors/timeouts. A first-use timeout
does not establish a tokenizer defect. Case deadlines remain 60s unless the embedding pack locks its 300s deadline or a LiteRT
CPU or GPU profile sets `engine_create_case_timeout_ms` for engine-create
cases (a LiteRT GPU profile may also set `cleanup_timeout_ms`, 10000–60000 ms,
to replace the 10 s disposal bound), or a LiteRT CPU or GGUF Vulkan profile sets `inflight_case_timeout_ms`
(60000–180000 ms) for `C08.cancel` and `C08.overlap`. A `C08.cancel` timeout
journals `cancel_control`, `cancel_inflight` or `cancel_recovery` and keeps the
completed `uncancelled_control` and `cancelled` evidence when available.
Provider process deadlines can also include model preparation and host startup.

Profiles select `quick`, `focused` or `release`. Focused profiles require a
nonempty, unique `focus_features` list; `tiny-gguf-lifecycle` adds the second
dispose/load/generate cycle to the quick CPU run. Core feature IDs are `text`,
`unicode`, `thinking`, `history`, `tools`, `streaming`, `batching`, `lifecycle`, `guards`, `performance` and,
from catalog 8, `structured_output`. Unimplemented selected cases stay NOT_RUN.

Journal schema 3 adds nullable `device_memory_bytes` and `page_size_bytes` to
the manifest environment. They report host-visible physical memory and the
base page size. Browser runs and unavailable native counters record null.

Text capture records `ttfa_ms` for the first visible text and
`first_thinking_ms` for the first exposed reasoning delta. The harness marks
the first generation after load (C03) as `cold_first_response_ms`. This is the
generation call's latency. Model preparation, load and any preceding
tokenization have separate timings. Native `native_ttft_ms` uses per-request
backend generation usage where available. The direct LiteRT C reference uses
its own benchmark counter. Browser and missing native timings stay null.
Reports continue to import schemas 1 and 2 without backfilling measurements.

Journal schema 2 includes the versioned case/feature catalog, resolved synthetic
fixtures, explicit omissions and a catalog hash. Each terminal case carries its
case version and fixture hash. Defaults live in `lib/src/case_catalog.dart` and
compile into every host; model overrides remain in the locked JSON profiles, such as
the numeric history secret `7391` of `qwen35-litert-{cpu,gpu}`
([#2897](https://github.com/leehack/llamadart/issues/2897)).
The reporter validates metadata against the executable catalog and still imports
schema-1 journals with their original inventory. It does not invent missing
catalog provenance for those older runs.

`tiny-gguf-batching` adds C11 text/thinking parity across default, 1-piece/1-byte,
and recovered default worker settings. Trial outputs/configuration/finish order
and metrics are retained; chunk counts may differ. LiteRT Web checks each native
option's typed rejection instead. NPU deterministic parity, GGUF Web controls and
tool-bearing fixtures remain unqualified. Catalog version 2 preserves imports of
version-1 journals against their original case/fixture definitions.

Catalog 4 adds executable C02 Unicode generation (exact output, no trimming),
C05 thinking enabled/disabled (512 output-token bound, separated nonempty thinking
when enabled and none when disabled), and C07 tool choice (`auto`, `required`,
`none`, 128 output-token bound). C07 checks one weather call with exact city
arguments, public completion semantics, synthetic tool-result consumption and
default recovery. The actual tools, choices, prompts, messages and per-call
settings are logged; tool schemas are produced by the public ToolDefinition API.
Failures are strict model/runtime observations, not automatic diagnoses.
Thinking-budget controls and tool-bearing batching remain separate planned work.
Native C API controls do not execute these public feature cases. Catalogs 1–3
retain their original fixtures and unimplemented obligations on import. No
existing device/model run is upgraded by this implementation.

For portable GGUF GPU runs, pass `--native-log <captured-stderr-path>` to the
validation launcher and redirect stderr to that path before starting it. The
launcher uses those bytes for the same placement checks as the standalone
reporter. Missing or invalid UTF-8 captures fail; supplying a log never waives
failed cases, missing records or runtime identity requirements.

For Chrome GGUF WebGPU, run
`dart run tool/testing/validation.dart web --bundle <web-bundle> --out <new-directory>`
from the root. Keep the redacted `console.log` beside `events.jsonl`. The same
reporter verifies framed browser console records against the journal's run
and case boundaries. Each expected load must name one bundle worker with a
hardware WebGPU adapter, positive layer offload and the expected GPU compute
buffers. A normal worker close is recorded as lifecycle evidence. Missing
records, software, fallback and capture errors leave placement unverified.
LiteRT-LM Web GPU has no native placement evidence in this capture. See the
[Chrome commands and results](../../doc/cross_platform_validation.md#chrome-webgpu-placement).

The Android validation app does this itself for GGUF Vulkan profiles, and the
iOS app for GGUF Metal profiles: it writes the run's native stderr to a
group-readable `stderr.log` beside the journal and grades it. Android and iOS
LiteRT GPU profiles export redacted native stderr to the same artifact when
the app finalizes the run. That file preserves load diagnostics and does not
serve as placement evidence.

For Firebase Android LiteRT GPU runs, remote collection binds the device
`logcat` to the journal and the reporter verifies N GPU delegate
initializations on one hardware Vulkan adapter for the N expected load cases.
The placement is reported as
`gpu_delegate_initialized_per_load_execution_unobserved`: it is not
per-request execution proof, its delegate-kernel count is a consistency check
on top of the upstream compile rule, and its failure-marker list is not
exhaustive. `--native-log` for such a journal must name logcat `threadtime`
records; evidence counts only under the `native` and `litert` tags.

Android LiteRT-LM `0.20.1-1` and `0.20.1-2` select OpenCL instead of WebGPU on
devices with a GPU-type OpenCL device. The reporter verifies the same placement
label from one `OpenCL device: name=…, vendor=…, type=GPU` record per load (a hardware
name and vendor, identical across loads) and the same positive number of
delegate-kernel and initialization records in every load. Earlier `0.20.x`
tags log no device name and stay unqualified.

It does not observe CPU engines created elsewhere in the process, the
accelerator mask (inferred from the requested backend and the self-reported
LiteRT-LM tag), subgraphs LiteRT lets delegation skip, the ML Drift
delegate internals, or the identity of the shipped binary, and the embedding
and other side models run on the XNNPACK CPU delegate, not the GPU. The
predicate and its limits are in `doc/cross_platform_validation.md`.

## Multimodal chat pack

Catalog 17 adds user-image and user-audio requests through the public engine.
The native CPU profile verifies the matched Gemma 4 E2B model and projector.
Each modality uses two fixed inputs and a text-only control with the same
prompt. The projector case exercises both reload APIs and requires typed
refusal for each modality after unload. The reporter rechecks the input
digests, completion and answer predicates, capabilities, and refusal evidence.

Run the opt-in `validation-multimodal-chat` scenario with the portable runner.
The [runbook](../../doc/cross_platform_validation.md#catalog-17-multimodal-chat)
documents the profile and scope. The [fixture notes](assets/multimodal_chat/README.md)
record how the synthetic audio was made.

## Desktop video input

The `video-gemma4-cpu` profile locks Gemma 4 E2B IT Q4_K_S and its F16
projector. It runs on macOS arm64, Linux x64/arm64 and Windows x64. Install
FFmpeg on the run host and make both `ffmpeg` and `ffprobe` executable on
PATH. Missing or unusable tools produce a preparation error.

`Y01.video_parity` sends the same [synthetic clip](assets/desktop_video/README.md)
by file and bytes at 1 fps. Both requests must identify the later color and
have equal prompt token counts. The text-only control answers MISSING.
`Y02.video_sampling` checks the prompt token budget at each rate, confirms the
later color at 4 fps, and requires the typed error from a one-frame cap.

Reversed frame order, a clip made entirely of copies of the last frame, and
damage confined to the final frame can all pass these checks.

The later-frame pack qualified with sealed, real-model runs on macOS arm64,
Linux x64, Linux arm64 and Windows x64 at `c3c7db24c`. See the receipt
fingerprints in [PR #3357](https://github.com/leehack/llamadart/pull/3357)
and the acceptance criteria in [#3350](https://github.com/leehack/llamadart/issues/3350).

The earlier
[`desktop-video-smoke` qualification](https://github.com/leehack/llamadart/pull/3349)
passed on macOS arm64, Linux arm64 and Windows x64.

Build and run on a supported host from a clean checkout with the pinned SDK.
The runner downloads the locked models if you omit `--model` and `--projector`.

```sh
dart run tool/testing/validation.dart build --target desktop --profile video-gemma4-cpu --out .dart_tool/validation/video-bundle
./.dart_tool/validation/video-bundle/bin/llamadart-validate --profile video-gemma4-cpu --out .dart_tool/validation/video-results
```

On Windows PowerShell use `llamadart-validate.exe` in the same command. Check
`results.json` in the output directory for assertions, qualification and
provenance. For a local diagnostic use
`dart run tool/testing/validation.dart local --profile video-gemma4-cpu`.

Android, iOS and Web have no video qualification profile. The native test
[`requires vision, a desktop build, and both native PATH tools`](../../test/unit/backends/llama_cpp/video_input_test.dart)
covers typed Android, iOS and missing-tool refusals. The WebGPU test
[`rejects video parts instead of silently dropping them`](../../test/unit/backends/webgpu/webgpu_backend_test.dart)
and the LiteRT-LM Web test
[`engine video refusal suggests switching off LiteRT-LM Web`](../../test/unit/backends/litert_lm/litert_lm_backend_web_test.dart)
cover typed browser refusals. The native test
[`cancel during step ends generation and frees the session`](../../test/unit/backends/llama_cpp/video_input_test.dart)
and the [host-specific qualification](https://github.com/leehack/llamadart/pull/3349)
cover cancellation during decoding. Missing-tool refusals and in-decode
cancellation are outside the portable pack.

## Multimodal embeddings

`embedding-gguf-cpu` (native desktop/Android/iOS) and `embedding-gguf-metal`
(macOS/iOS) lock EmbeddingGemma-2 BF16 plus its matching projector. They select
load plus ten embedding cases: capabilities, text/image/audio, image→audio and
audio→image across the mixed and batch cases, repeated/reordered batch items,
audio normalization, typed unsupported/marker
errors, cancellation before/after backend SPI dispatch and text/media reuse.
They produce no token-throughput samples.

```sh
dart run tool/testing/validation.dart local --profile embedding-gguf-cpu \
  --model /path/to/embeddinggemma-2-BF16.gguf \
  --projector /path/to/mmproj-embeddinggemma-2-BF16.gguf \
  --out .dart_tool/validation/runs/embedding-cpu
```

The [fixture README](assets/embeddings/README.md) records deterministic PNG/WAV
regeneration, upstream-only native CPU reference generation and measured
CPU/Metal kernel spread and negative controls. Separate CPU and Metal entries
both require cosine ≥ 0.999 and max-abs ≤ 0.01, allowing about 10x/6x headroom
over the measured errors while rejecting wrong pooling, missing normalization
and swapped media order. Wrong-projector cohort hashes fail before inference.
CPU one/four-thread vectors reproduced the reference exactly; Metal default and
concurrency-disabled audio had cosine 0.999900635/max-abs 0.001568219, while
fusion-disabled and both-disabled had 0.999906460/0.001644426.
The published archive and contained dylib hashes identify the reference runtime;
a hook-processed local dylib hash does not.

Metal placement requires one full positive tensor-offload record and one
`llama_context` per expected load, plus the projector contexts of the pinned
llama.cpp shape. Before llama.cpp `a591cbe17`, that is two MTL0 CLIP contexts
(`gemma4v`, then `gemma4a`), each with its own reservation. From it (native
`v1.0.0`), each load has one projector context declaring `gemma4v` then
`gemma4a` with one shared MTL0 buffer, attributed to the load that owns it. Each
complete llama graph reservation and each projector buffer must contain exactly
one positive MTL0 compute allocation; CPU scratch allocations may accompany it.
Every compute record must belong to one of those reservations, and the two log
shapes never mix. Pooled embedding toggles can reserve the same llama context
repeatedly, so reservation count has no fixed ceiling; context count stays
exact. CPU-only, partial/zero/missing offload, wrong-device, zero-size,
unattributed or incomplete records remain unverified. Other profiles keep their
exact buffer count and reject projector-owned compute records; effective-config
hashes are unchanged.

Both profiles lock `embedding.case_timeout_ms: 300000`, included in their
effective-config hashes. E05/E06 each encode one image, and E07 uses audio;
both mixed orders and the batch's repeated item remain checked. The 224×224
fixture encodes at 432×432; the logged 768×768 is projector warmup allocation.
CPU peak footprint is about 1.4 GB (max RSS about 1.9 GB); the projector is not
mmapped. Use ≥6 GB devices for Firebase runs.
Every case verifies all fixture hashes; a missing or changed reference errors
rather than skips. The journal binds `feature_id: embeddings`, case/fixture and
catalog hashes; report import rechecks successful numerical and contract
metrics and projector SHA256/size evidence. Existing catalogs are preserved.

The [runbook](../../doc/cross_platform_validation.md#multimodal-embedding-pack)
has the mobile/Firebase commands and qualification limits. Web and LiteRT-LM
pack coverage remains NOT_RUN until locked inputs and adapters are qualified;
the Web builder rejects these native profiles before downloading. Local JIT
runs cannot supply portable runtime evidence. This private pack changes no
public core API or release changelog.

## Tool-result media pack

Catalog 12 adds `tool_result_media` and `M01.tool_result_image`.
`qwen3vl-gguf-cpu` and `qwen3vl-gguf-metal` lock Qwen3-VL-2B-Instruct Q8_0
and its projector. The case checks the public `toolResultMedia` capability,
has the model call a tool, then sends a tool result that carries a red and a
blue PNG in turn: each answer must name its own color only. A profile without a
locked projector omits the case. See
[the runbook](../../doc/cross_platform_validation.md#catalog-12-tool-result-media).

## State persistence pack

Catalog 11 adds `state_persistence` and P01–P04. `state-gguf-cpu` locks
Stories15M, CPU, context 256 and batch/micro-batch 8. The exported API saves
prompt-only KV, disposes its source, and restores on fresh engines. Tolerant
next-token score comparisons and context sensitivity prove retained history;
observer usage and native prompt-evaluation counters prove reduced work.
Scoring and generation use separate engine lifetimes. Full-work controls
run without a snapshot and with reuse disabled.

Missing storage/counters, unknown model configuration and unqualified host
identity stay NOT_RUN. Known unsupported runtimes run typed rejection and
recovery under P01; positive storage cases are scoped to native GGUF CPU.
IO hosts supply a temporary workspace; browser/common imports stay IO-free.
Each invalid load is followed by fresh score and generation recovery engines,
because corrupt loads need not preserve their context. Negative cases cover
missing, garbage, short and incompatible headers, zero/oversized capacity and
capacity below the saved token count. The importer reconstructs raw score,
usage, counter, artifact recipe, identity and lifetime checks.

Run the [CPU procedure](../../doc/cross_platform_validation.md#catalog-11-state-persistence-pack).
This proves KV persistence only: no RNG/sampler/logit checkpoint, exact greedy
continuation, cross-build compatibility or arbitrary different-model refusal.
A journal is evidence within the harness trust model, not binary attestation;
artifact hashes/recipes do not authenticate bytes without an external resolver.
Catalogs 1–10 retain their existing inventories, hashes and contracts.

## Offline evidence reassessment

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

## State identity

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

## Prospective S24 LiteRT native/public qualifier

The [fixed S24 case graph](native/android_litert/README.md) prepares one reviewed
SC-51E/API36 run against the eventual final 0.19 artifact. It keeps legacy GPU
refusal/fallback evidence separate from corrected CPU correctness, isolates the
corrected GPU attempt in an owned native child, and gates corrected public auto
on that control. Corrected public auto must then retain GPU placement and
fresh native initialization across both lifetimes; CPU fallback fails this
GPU gate while remaining normal product behavior. Source/model-free checks establish no device result and do not
authorize an APK, cloud run or additional budget reservation.

## Original SD24 diagnostic

The maintained `image-original-containers` local E2E scenario uses the private
[original-mode operator](native/sd_original_mode/README.md) for six bounded
native/public same-weight RGB cases. It preserves the original external TAESD,
cache4/flash-attention settings and failed-history evidence. PR41 artifact,
consumer bindings/build receipts and exact plan need independent admission;
model-free source tests are not generation or final-published qualification.

## Android consumer CPU release profiles

The [full/compact release smoke](native/android_qualification/README.md#android-fullcompact-consumer-release-smoke)
uses separately bound consumer configurations and release instrumentation APKs
for old/modern arm64 public CPU load, deterministic generation and full reload.
It reuses raw capture, installed runtime verification and the independent Java
watchdog. Source checks do not qualify any device/profile combination or replace
the existing native/public issue controls.
