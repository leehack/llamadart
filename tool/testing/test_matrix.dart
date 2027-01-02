#!/usr/bin/env dart

import 'dart:io';

import '../../test/support/speech_to_text_smoke_fixture.dart';

/// A test matrix row that contributors can cite in pull request evidence.
class TestMatrixRow {
  const TestMatrixRow({
    required this.id,
    required this.tier,
    required this.mode,
    required this.covers,
    required this.command,
    required this.useWhen,
  });

  /// Stable row identifier used in PR evidence.
  final String id;

  /// One of `essential`, `targeted`, `high-risk`, `platform`, or `release`.
  final String tier;

  /// Free-form descriptor for where the row normally runs.
  final String mode;

  /// Runtime, model, feature, or platform coverage represented by this row.
  final String covers;

  /// Command, workflow, or checklist entry point.
  final String command;

  /// Selection rule for contributors and agents.
  final String useWhen;
}

/// The canonical contributor-facing validation matrix.
const List<TestMatrixRow> testMatrixRows = <TestMatrixRow>[
  TestMatrixRow(
    id: 'android-studio-gemma4-ttft',
    tier: 'platform',
    mode: 'local release APKs; physical Android DDP',
    covers:
        'Studio Chat CPU time to first text, default skill cost, and prefix preparation after load or MTP fallback',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario android-studio-gemma4-ttft --dry-run',
    useWhen:
        'Qualifying changes to the Studio Chat prompt, prewarm, or MTP fallback with Gemma 4 E2B Q4_K_S on Android.',
  ),
  TestMatrixRow(
    id: 'genkit-contracts',
    tier: 'targeted',
    mode: 'CI + local; model-free',
    covers:
        'independent published/local-core resolution, minimum Dart and lower bounds, docs snippets and browser guards',
    command:
        'CI job genkit in .github/workflows/ci.yml; package commands in packages/genkit_llamadart/CONTRIBUTING.md',
    useWhen:
        'Genkit adapter, core API or integration quickstart changes. Browser guards do not qualify a full Genkit Web deployment.',
  ),
  TestMatrixRow(
    id: 'genkit-native-cpu',
    tier: 'platform',
    mode: 'local + tiny-model CI; CPU',
    covers:
        'adapter native capability guards, embeddings, cancellation, disposal and owner isolation',
    command:
        'From packages/genkit_llamadart: supply LLAMADART_INTEGRATION_MODEL_PATH and LLAMADART_INTEGRATION_EMBED_MODEL_PATH, then dart test -t real-model -j 1; optional-family fixtures are documented in CONTRIBUTING.md',
    useWhen:
        'Adapter runtime or core integration changes; reuse local fixtures and record skipped families explicitly.',
  ),
  TestMatrixRow(
    id: 'genkit-release',
    tier: 'release',
    mode: 'CI + local; no publication',
    covers:
        'core/adapter release isolation, two-file prep scope, tag/version guards, HTTP failure handling and standalone staging',
    command:
        'dart test -p vm test/unit/tooling/genkit_release_routing_test.dart test/unit/tooling/genkit_package_staging_test.dart',
    useWhen:
        'Independent adapter release routing or archives change; owner handoff checklist: website/docs/maintainers/genkit-package.md.',
  ),
  TestMatrixRow(
    id: 'model-store-contracts',
    tier: 'targeted',
    mode: 'CI + local; model-free',
    covers:
        'shared model store references, deletes, prune, metadata redaction, cross-process store lock and the browser refusal against checkout core',
    command:
        'Model Store steps in CI job Linux Package and Runtime Checks; from packages/llamadart_model_store: TMPDIR="\$(mktemp -d)" flutter test, then dart test -p chrome test/model_store_web_test.dart',
    useWhen:
        'llamadart_model_store, its guide, or core download manager changes. Foreground only: no device backgrounding or sleep evidence.',
  ),
  TestMatrixRow(
    id: 'android-model-store-transfers',
    tier: 'platform',
    mode: 'opt-in; owned Android 14+ emulator or device; model-free',
    covers:
        'model store user-initiated transfer jobs: completion, resume, redirects, cleartext refusal, cancellation, credentials off disk and the Kotlin unit tests',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario android-model-store-transfers --device <adb-serial>',
    useWhen:
        'llamadart_model_store Android code or its background executor contract changes. Process death and user or system stops are manual; see the model store package guide.',
  ),
  TestMatrixRow(
    id: 'ci-selection',
    tier: 'targeted',
    mode: 'CI + local; no models',
    covers:
        'dependency-aware job/target selection, complete Git inventory and truthful aggregation',
    command: 'dart run tool/testing/run_local_e2e.dart --scenario ci-selection',
    useWhen:
        'CI workflow or impact selection changes; see doc/ci_selection.md.',
  ),
  TestMatrixRow(
    id: 'validation-harness',
    tier: 'targeted',
    mode: 'CI + local; model-free',
    covers:
        'private runner, planned model/backend coverage, result integrity, provider lifecycle, artifact and NPU input checks',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario validation-harness',
    useWhen:
        'Validation harness, report, bundle or cloud orchestration changes.',
  ),
  TestMatrixRow(
    id: 'android-litert-npu-tensor-g6',
    tier: 'platform',
    mode: 'dry-run recipe; physical execution separately authorized',
    covers:
        'Tensor G6 APK pair, app-private model staging and terminal LiteRT-LM NPU placement',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario android-litert-npu-tensor-g6 --dry-run',
    useWhen:
        'Tensor G6 kit, Android validation model delivery or NPU placement evidence changes.',
  ),
  TestMatrixRow(
    id: 'android-llama-cpp-hexagon',
    tier: 'platform',
    mode: 'opt-in; physical DDP Snapdragon and Tensor control',
    covers:
        'installed Hexagon sidecar SHA-256, explicit HTP0 generation versus CPU, and typed refusal',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario android-llama-cpp-hexagon --dry-run; see doc/testing_matrix.md for DDP execution',
    useWhen:
        'Android Hexagon sidecar, NPU routing or llama.cpp native pin changes.',
  ),
  TestMatrixRow(
    id: 'validation-model-core',
    tier: 'platform',
    mode: 'opt-in; owned hardware or explicit remote run',
    covers:
        'public package load, tokenizer, inference, cancellation, reload, limits and TPS',
    command:
        'dart run tool/testing/validation.dart local --profile tiny-gguf-cpu',
    useWhen:
        'Real-model qualification; see doc/cross_platform_validation.md for bundles and cloud lifecycle.',
  ),
  TestMatrixRow(
    id: 'desktop-video-smoke',
    tier: 'platform',
    mode: 'opt-in; local model-backed',
    covers: 'Gemma 4 video file/byte parity on macOS, Linux or Windows',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario desktop-video-smoke '
        '--model-path <gemma4.gguf> --mmproj-path <projector.gguf>',
    useWhen: 'Desktop video ingestion or its native runtime changes.',
  ),
  TestMatrixRow(
    id: 'validation-multimodal-chat',
    tier: 'platform',
    mode: 'opt-in; local model-backed',
    covers:
        'Gemma 4 CPU image and audio chat, text-only controls, and typed projector refusals and recovery',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario validation-multimodal-chat',
    useWhen:
        'Public native chat media, projector lifecycle or multimodal journal grading changes.',
  ),
  TestMatrixRow(
    id: 'validation-speech',
    tier: 'platform',
    mode: 'opt-in; local model-backed',
    covers:
        'Locked Qwen3-ASR/Qwen3-TTS and dedicated LiteRT CPU ASR, cancellation, '
        'reload, typed guards, WER, audio timing, Qwen3-ASR edge fixtures, and '
        'cancel-latency and peak-memory bounds',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario validation-speech-stt; '
        'dart run tool/testing/run_local_e2e.dart --scenario validation-speech-tts; '
        'dart run tool/testing/run_local_e2e.dart --scenario validation-voice-round-trip',
    useWhen:
        'Speech model/backend validation; diagnostic results do not qualify GPU placement or listening quality.',
  ),
  TestMatrixRow(
    id: 'validation-whole-file-asr',
    tier: 'platform',
    mode: 'opt-in; local model-backed',
    covers:
        'Locked Voxtral Mini, Granite Speech and Nemotron Omni native whole-file adapters, '
        'projector admission, WAV file and bytes, reference WER and lifecycle',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario validation-speech-voxtral-stt; '
        'dart run tool/testing/run_local_e2e.dart --scenario validation-speech-granite-speech-stt; '
        'dart run tool/testing/run_local_e2e.dart --scenario validation-speech-nemotron-omni-stt '
        '--model-path <model.gguf> --mmproj-path <mmproj.gguf> --backend metal',
    useWhen:
        'Whole-file Voxtral, Granite Speech or Nemotron Omni changes. Run one model at a time.',
  ),
  TestMatrixRow(
    id: 'rpc-offload-smoke',
    tier: 'targeted',
    mode: 'local-only; macOS or Linux',
    covers:
        'Loopback llama.cpp RPC enumeration, single/split offload and CPU parity',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'rpc-offload-smoke --model-path <stories15M.gguf>',
    useWhen:
        'Native RPC selection, memory queries or multi-worker placement change.',
  ),
  TestMatrixRow(
    id: 'gguf-stop-sequences',
    tier: 'targeted',
    mode: 'local-only',
    covers: 'public GGUF caller stop suppression, batching, and recovery',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'gguf-stop-sequences --model-path <chat.gguf> --backend cpu',
    useWhen:
        'Native GGUF streaming or stop-sequence changes. Use a compliant '
        'Gemma 4 or Qwen3.5 chat model; pair with the deterministic ordinary/'
        'speculative test/integration/stop_sequences_test.dart suite.',
  ),
  TestMatrixRow(
    id: 'linux-backend-preflight',
    tier: 'platform',
    mode: 'manual local-only; Linux, existing GGUF and Flutter library',
    covers:
        'Linux unavailable-Vulkan AUTO CPU/CUDA preservation, healthy explicit '
        'Vulkan and explicit CPU, with native offload and source/runtime hashes',
    command:
        'dart test -p vm -j 1 --run-skipped -t local-only '
        'test/e2e/backends/linux_backend_preflight_e2e_test.dart; '
        'set LLAMADART_LINUX_BACKEND_* and process-scoped loader variables '
        'per doc/testing_matrix.md',
    useWhen:
        'Linux llama.cpp module preparation or Vulkan preflight changes. '
        'Run one process per profile; CPU success does not qualify CUDA/Vulkan, '
        'other GPU families or an ordinary Flutter app.',
  ),
  TestMatrixRow(
    id: 'native-prompt-cancel',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'native GGUF cancel during a ~1,600-token prompt: cancelGeneration and '
        'generate/create subscription-cancel latency, no events after a '
        'subscription cancel, and a generation right after the cancel',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'native-prompt-cancel --model-path <chat.gguf> --backend cpu',
    useWhen:
        'Native llama.cpp prompt evaluation, generation cancel or engine '
        'stream-forwarding changes. Repeat with --backend metal on macOS.',
  ),
  TestMatrixRow(
    id: 'native-parallel-generation',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'native GGUF ModelParams.maxParallelGenerations: the split context '
        'size, concurrent create calls that finish with their own usage, '
        'cancel isolation, the overflow refusal, cancelGeneration and the '
        'aggregate-over-solo token rate',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'native-parallel-generation --model-path <chat.gguf> --backend cpu',
    useWhen:
        'Parallel generation, sequence scheduler or backend admission '
        'changes. Repeat with --backend metal on macOS, and with vulkan or '
        'cuda on Linux.',
  ),
  TestMatrixRow(
    id: 'native-exit-teardown',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Linux cooperative load/generation/idle shutdown awaits disposal and '
        'the model-owning isolate exit before C exit; raw C exit during '
        'generation on Linux Vulkan/CUDA hardware from llamadart-native '
        'v1.2.0-4; macOS Metal process '
        'ends with llama.cpp objects alive: C exit '
        'through FFI with a model idle, generating or loading and optionally '
        'with a projector or a decision head, three parallel generations, an '
        'unhandled error while '
        'generating or loading, an isolate killed inside a load, an '
        'isolate that ends without freeing, and teardown during the guarded '
        'end-of-generation read; not a Flutter quit and not an exit during '
        'an unguarded call',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'native-exit-teardown --model-path <chat.gguf>',
    useWhen:
        'llama.cpp native pin, exit-teardown call sites, object creation or '
        'free paths, or isolate shutdown changes. Linux uses the requested '
        'backend; macOS needs a GPU that loads the model.',
  ),
  TestMatrixRow(
    id: 'static-format-analyze',
    tier: 'essential',
    mode: 'CI + local',
    covers: 'format, analyzer, web/native import boundaries',
    command:
        'dart run tool/prepare_workspace.dart && '
        'dart format --output=none --set-exit-if-changed . && dart analyze && '
        'dart run tool/testing/check_platform_boundaries.dart',
    useWhen: 'Every non-trivial PR.',
  ),
  TestMatrixRow(
    id: 'root-vm',
    tier: 'essential',
    mode: 'CI + local',
    covers: 'native-safe unit/integration coverage on the Dart VM',
    command: 'dart test -p vm -j 1 --exclude-tags local-only',
    useWhen: 'Every code PR unless the change is docs-only.',
  ),
  TestMatrixRow(
    id: 'root-chrome',
    tier: 'essential',
    mode: 'CI + local',
    covers: 'browser-compatible unit/integration coverage',
    command: 'dart test -p chrome --exclude-tags local-only',
    useWhen: 'Every shared, web, template, or public API change.',
  ),
  TestMatrixRow(
    id: 'coverage-lib',
    tier: 'essential',
    mode: 'CI + local',
    covers:
        '>=70% line coverage for maintainable lib/ code; CI enforces it '
        'after merge only',
    command:
        'dart test -p vm -j 1 --exclude-tags local-only --coverage=coverage; '
        'dart run tool/testing/format_lcov.dart --lcov '
        '--in=coverage/test --out=coverage/lcov.info --report-on=lib '
        '--check-ignore; '
        'dart run tool/testing/check_lcov_threshold.dart coverage/lcov.info 70',
    useWhen:
        'Before merge when lib/ behavior changes or coverage is in doubt; PR '
        'CI does not check it.',
  ),
  TestMatrixRow(
    id: 'mobile-runtime-setup',
    tier: 'platform',
    mode: 'Flutter integration test on a simulator or physical device',
    covers:
        'model-free Android and iOS setup report, with an optional CPU '
        'fixture after the report and a separate no-report control process',
    command:
        'cd example/chat_app && flutter test '
        'integration_test/mobile_diagnostics_test.dart -d <device>',
    useWhen:
        'When changing mobile runtime reporting or loader admission. '
        'Run with MOBILE_SETUP_CPU_ASSET and again with MOBILE_SETUP_CONTROL=true '
        'in a fresh app process to compare CPU output and context placement.',
  ),
  TestMatrixRow(
    id: 'high-risk-exact-head-independent-qa',
    tier: 'high-risk',
    mode: 'pre-mark-ready review',
    covers:
        'independent blocking-only review of exact head/current base, live '
        'threads, production call sites, adversarial negatives, and tests '
        'sensitive to production-branch deletion, bypass, or miswiring',
    command:
        'Complete the PR high-risk regression review block from a task '
        'independent of implementation; record exact head/base, affected-family '
        'evidence or precise N/A, zero known PR-caused P1 regressions, and zero '
        'unresolved threads.',
    useWhen:
        'Parser/grammar/streaming, backend/runtime routing, public capability '
        'probe, artifact consumer, release automation, or regression-policy '
        'changes. Required before mark-ready, not after merge.',
  ),
  TestMatrixRow(
    id: 'release-metadata-verification',
    tier: 'high-risk',
    mode: 'local exact-head release evidence',
    covers:
        'bounded core-patch metadata diff and unchanged release regression suite',
    command:
        'dart run tool/testing/verify_release_docs_versions.dart --release-prep && '
        'dart test -p vm -j 1 test/unit/tooling/verify_release_docs_companion_pins_test.dart',
    useWhen:
        'Only the evaluator-verified core-patch metadata release route; '
        'never a substitute for relevant causal tests on production or policy changes.',
  ),
  TestMatrixRow(
    id: 'structured-output-adversarial',
    tier: 'high-risk',
    mode: 'CI + local + primary upstream fixtures',
    covers:
        'applicable v2 impact axes: input rendering/history, compiled grammar acceptance/rejection, schema-directed scalar and '
        'container types including empty values, partial/final streaming and '
        'rollback, auto/required/none tool choice with thinking prefixes, and '
        'pinned/current upstream template/parser parity',
    command:
        'Select applicable tests using doc/high_risk_pre_merge_readiness.md; '
        'for mixed changes run ./tool/testing/run_template_parity_suites.sh '
        'plus issue-specific VM and Chrome production-path tests.',
    useWhen:
        'Chat-template parser, grammar, streaming, thinking, or tool-call '
        'changes. Exact affected-family evidence is preferred; when weights '
        'are unavailable, name each family and use primary upstream emissions '
        'plus durable fixtures. An unrelated model is pipeline-only.',
  ),
  TestMatrixRow(
    id: 'docs-site',
    tier: 'targeted',
    mode: 'CI + local',
    covers: 'website build, docs metadata, generated docs routes',
    command: './tool/docs/build_site.sh',
    useWhen: 'Docs, README, website, migration, or changelog changes.',
  ),
  TestMatrixRow(
    id: 'release-doc-version-consistency',
    tier: 'targeted',
    mode: 'CI + local',
    covers:
        'current README/website install snippets, companion README versions, '
        'and each companion SwiftPM pin against its own released CHANGELOG '
        'section',
    command:
        'dart run tool/testing/verify_release_docs_versions.dart '
        '(add --release-prep during release prep)',
    useWhen:
        'Release prep, companion package version bumps, or current install docs.',
  ),
  TestMatrixRow(
    id: 'webgpu-bridge-tag-consistency',
    tier: 'targeted',
    mode: 'CI + local',
    covers:
        'every site pinning the WebGPU bridge asset tag matches the fetch '
        'script default, and the bridge assets\' llama.cpp build matches the '
        'native pin unless a divergence is recorded',
    command:
        'dart run tool/testing/check_webgpu_bridge_tag.dart '
        '(add --verify-manifest to check the published release, tag commit '
        'and manifest)',
    useWhen:
        'Bridge asset tag bumps, native llama.cpp pin bumps, or edits to the '
        'docs that pin either.',
  ),
  TestMatrixRow(
    id: 'native-release-digests',
    tier: 'targeted',
    mode: 'CI + local (network)',
    covers:
        'every llama.cpp, stable_diffusion and LiteRT-LM archive digest pin '
        'matches what its pinned release publishes',
    command:
        'CI workflow "Native Release Digests", or dart run '
        'tool/testing/check_native_release_digests.dart',
    useWhen: 'Any edit to lib/src/hook/native_release_pins.dart.',
  ),
  TestMatrixRow(
    id: 'native-sync-python-suites',
    tier: 'targeted',
    mode: 'CI + local',
    covers:
        'native release pin policy, header archive, native header/binding '
        'sync and stable-diffusion binding sync Python suites that CI runs '
        'only in Analyze & Lint',
    command:
        'python3 tool/native/test_sync_native_release_pins.py && '
        'python3 tool/native/test_native_header_archive.py && '
        'python3 tool/native/test_sync_native_headers_and_bindings.py && '
        'python3 tool/native/test_sync_stable_diffusion_bindings.py '
        '(needs Python 3.10+; macOS system python3 3.9 fails transport '
        'tests with KeyError \'file\')',
    useWhen:
        'Any edit under tool/native/, lib/src/hook/native_release_pins.dart, '
        '.github/workflows/sync_native_bindings.yml, an Apple companion '
        'Package.swift, or a runtime pin constant (pubspec.yaml, LiteRT-LM '
        'runtime or prepare script).',
  ),
  TestMatrixRow(
    id: 'examples-tests',
    tier: 'targeted',
    mode: 'CI + local',
    covers: 'example package unit tests and Flutter app regressions',
    command:
        'CI jobs "Example Package Tests" and "Web Chat Contract", or run '
        'tests in each touched example package, for example '
        '(cd example/chat_app && flutter test test test_vm).',
    useWhen: 'Any example app, CLI, or server package change.',
  ),
  TestMatrixRow(
    id: 'native-hook-bundles',
    tier: 'targeted',
    mode: 'CI + local',
    covers: 'native-assets hook, bundle selection, runtime companions',
    command: 'dart test -p vm -j 1 test/unit/hook --exclude-tags local-only',
    useWhen:
        'hook/build.dart, native bundle config, runtime selection, or pins.',
  ),
  TestMatrixRow(
    id: 'native-prompt-reuse-parity',
    tier: 'targeted',
    mode: 'CI + local',
    covers: 'real GGUF native prompt reuse parity with deterministic prompts',
    command:
        'Run native prompt reuse parity in CI job Linux Package and Runtime Checks, or dart run '
        'tool/testing/native_prompt_reuse_parity.dart --model <model.gguf> '
        '--prompt-file tool/testing/prompts/native_prompt_reuse_ci_prompts.txt '
        '--max-prompts 4 --runs 1 --max-tokens 64 --gpu-layers 0 '
        '--fail-on-mismatch',
    useWhen:
        'Native prompt reuse, context reuse, generation stability changes.',
  ),
  TestMatrixRow(
    id: 'native-default-consumer-aot',
    tier: 'platform',
    mode: 'manual local-only macOS and Windows',
    covers:
        'Ordinary default-hook consumer inference, actual provider identity and distributed AOT with exact core/native/model provenance',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario native-default-consumer-aot',
    useWhen:
        'Native pin or consumer/AOT qualification. Run explicitly on each host. The expected tag must match source. v0.8.0-2 is pipeline-only. Each exact pin requires independent acceptance.',
  ),
  TestMatrixRow(
    id: 'native-inference-benchmark',
    tier: 'targeted',
    mode: 'local-only',
    covers: 'real GGUF native generate/create TTFT and throughput metrics',
    command:
        'dart run tool/testing/native_inference_benchmark.dart '
        '--model <model.gguf> --gpu-layers 0 --mode all --runs 3 '
        '--max-tokens 128',
    useWhen:
        'Generation latency, streaming, batching, prompt reuse, or performance changes.',
  ),
  TestMatrixRow(
    id: 'web-multimodal-embeddings',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Direct/worker Web text/image/audio/mixed vectors against local native references, normalization, order and adjacent text',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario web-multimodal-embeddings',
    useWhen:
        'Web embedding bridge changes; requires local assets v0.1.64+, EmbeddingGemma-2/projector and reference vectors per doc/multimodal_embeddings_web.md. Numerically unqualified until run.',
  ),
  TestMatrixRow(
    id: 'web-multimodal-embeddings-webgpu',
    tier: 'targeted',
    mode: 'local-only, WebGPU browser',
    covers:
        'Direct/worker Web text/image/audio/mixed vectors on a WebGPU runtime (gpuLayers above 0) against local native references, including the projector load that must keep media embedding capabilities',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario web-multimodal-embeddings-webgpu',
    useWhen:
        'WebGPU multimodal projector load, warmup or embedding changes; same local assets as web-multimodal-embeddings with gpuLayers above 0 in config.json and a WebGPU-capable Chrome per doc/multimodal_embeddings_web.md.',
  ),
  TestMatrixRow(
    id: 'native-multimodal-embeddings',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'EmbeddingGemma-2 text/image/audio/interleaved vectors versus pinned upstream, raw/normalized outputs, adjacent-text parity, batch order, capacity, cancellation and reuse on CPU/Metal',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario native-multimodal-embeddings',
    useWhen:
        'Native multimodal embedding or mixed-batch changes; set local model/reference paths per doc/multimodal_embeddings_native.md. No downloads.',
  ),
  TestMatrixRow(
    id: 'openvino-npu-smoke',
    tier: 'platform',
    mode: 'local-only; Linux x64 Intel NPU',
    covers:
        'Explicit NPU admission and refusal, greedy token parity and '
        'cold and warm OpenVINO cache passes in fresh processes',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'openvino-npu-smoke --model-path <local.gguf>',
    useWhen:
        'Qualifying the Intel NPU sidecar on Lunar Lake or Panther Lake. '
        'Requires the opt-in bundle, Intel drivers and pinned upstream tokens.',
  ),
  TestMatrixRow(
    id: 'native-reranking',
    tier: 'targeted',
    mode: 'local-only',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario native-reranking',
    covers:
        'Qwen3 named-template/multiclass and Jina fallback/single-score parity against pinned upstream; batching, overflow, cancellation and lifecycle',
    useWhen:
        'Native reranker APIs, classifier output or pair framing changes. Requires local weights and exact oracle paths per doc/native_reranking.md; no downloads.',
  ),
  TestMatrixRow(
    id: 'text-embedding-retrieval',
    tier: 'targeted',
    mode: 'local-only; pinned official EG2 weights and reference',
    covers:
        'text task/document/prepared helpers, title formatting, Matryoshka dimensions and real production retrieval against official float32 CPU vectors',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario text-embedding-retrieval',
    useWhen:
        'Embedding text profiles, task formatting or output dimensions change. Follow doc/embedding_text_helpers.md; no GPU, quantized or media qualification.',
  ),
  TestMatrixRow(
    id: 'native-embedding-benchmark',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'real GGUF sequential embedding calls versus embedBatch throughput, '
        'including n_seq_max parallelism',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'native-embedding-benchmark --model-path <model.gguf> '
        '--benchmark-runs 3 --benchmark-warmups 1 --benchmark-gpu-layers 0',
    useWhen:
        'Embedding API, embedBatch, pooling, or embedding throughput changes. '
        'Not run in CI.',
  ),
  TestMatrixRow(
    id: 'native-embedding-sweep',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'real GGUF embedding speedup across a max-seq sweep, emitted as a CSV '
        'report for plotting',
    command:
        'dart run tool/testing/native_embedding_benchmark.dart '
        '--model <model.gguf> --max-seq-sweep --runs 3 --warmup 1 '
        '--gpu-layers 0 --csv-out build/embedding_speedup_sweep.csv',
    useWhen:
        'Choosing or defending a default maxParallelSequences, or when an '
        'embedding batching change needs a speedup curve rather than a single '
        'data point. Writes build/embedding_speedup_sweep.csv. Not run in CI.',
  ),
  TestMatrixRow(
    id: 'llama-cpp-speculative-benchmark',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'real GGUF llama.cpp speculative decoding baseline, n-gram, external '
        'draft-model including DSpark, and cache throughput/acceptance metrics',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'llama-cpp-speculative-benchmark --model-path <model.gguf> '
        '--draft-model-path <draft.gguf> --backend cpu '
        '--speculative-cases baseline,draft-dspark,ngram-simple,'
        'ngram-map-k,ngram-map-k4v,ngram-mod,ngram-cache,mixed-ngram '
        '--benchmark-gpu-layers 0 --benchmark-max-tokens 128 '
        '--benchmark-runs 3 --draft-token-max 1,2 '
        '--ngram-size-m 8,16 --benchmark-warmups 1 '
        '--ngram-cache-build-static-path '
        '/tmp/llamadart-ngram-cache.bin',
    useWhen:
        'llama.cpp speculative decoding strategy, wrapper, rollback, or '
        'performance changes. External draft-model strategies require '
        '--draft-model-path in the local E2E scenario; bundled MTP omits it '
        'and enables ModelParams.loadMtp; ngram-cache can use '
        'an existing cache path or --ngram-cache-build-static-path.',
  ),
  TestMatrixRow(
    id: 'gemma4-grammar-sampling',
    tier: 'targeted',
    mode: 'local-only; native CPU',
    covers:
        'Seeded token and EOG parity against raw grammar for strict JSON and '
        'lazy tool calls, with paired CPU sampling latency on Gemma 4 and Qwen3',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'gemma4-grammar-sampling --model-path <model.gguf>',
    useWhen:
        'Strict or lazy grammar wrapper routing, grammar interactions with thinking '
        'budgets or token logprobs, or native grammar sampler pin changes.',
  ),
  TestMatrixRow(
    id: 'gemma4-mtp-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Plain and MTP output with an external drafter or embedded MTP '
        'on a Metal-preferred native backend',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario gemma4-mtp-smoke '
        '--model-path <gemma4.gguf> --draft-model-path <draft.gguf> '
        '--benchmark-max-tokens 32 --draft-token-max 1',
    useWhen:
        'Omit --draft-model-path for a target with embedded MTP. The smoke '
        'exits nonzero and reports a typed JSON error if the MTP turn fails '
        'or the drafter runs and proposes zero tokens. '
        'Run locally before the llama-cpp-speculative-benchmark row.',
  ),
  TestMatrixRow(
    id: 'gguf-chat-features-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'real GGUF llama.cpp chat, thinking-budget/suppression, streaming '
        'tool calls, and optional image input',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'gguf-chat-features-smoke --model-path <model.gguf> --backend auto '
        '--mmproj-path <mmproj.gguf> --image-path <image>',
    useWhen:
        'Chat rendering, parser, tool calling, thinking, or llama.cpp image '
        'input work.',
  ),
  TestMatrixRow(
    id: 'tool-result-image-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'native llama.cpp image tool results on a Hermes-format vision model: '
        'tool-turn photos read back by the model, and a handler '
        'LlamaToolOutput image reaching the next sendWithTools round',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'tool-result-image-smoke --model-path <qwen3-vl.gguf> '
        '--mmproj-path <mmproj.gguf> --backend cpu',
    useWhen:
        'LlamaToolResultContent.content, LlamaToolOutput or tool-result '
        'media routing work. Use Qwen3-VL; for a closest-family model set '
        'LLAMADART_TOOL_MEDIA_CHAT_TEMPLATE to '
        'test/fixtures/templates/Qwen3-VL-2B-Instruct.jinja.',
  ),
  TestMatrixRow(
    id: 'tool-result-audio-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'native llama.cpp audio tool results on Gemma 4 E2B: WAV bytes, '
        'local paths, PCM samples, and a sendWithTools follow-up',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'tool-result-audio-smoke --model-path <gemma-4-e2b.gguf> '
        '--mmproj-path <audio-mmproj.gguf> --backend cpu',
    useWhen:
        'Audio tool-result support, marker order or attachment handling '
        'changes. Run CPU and Metal with thinking enabled and disabled.',
  ),
  TestMatrixRow(
    id: 'gguf-audio-chat-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'experimental native llama.cpp byte-backed audio question answering '
        'with an exact expected answer and path-free fixture identity',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'gguf-audio-chat-smoke --model-path <model.gguf> --backend auto '
        '--mmproj-path <mmproj.gguf> --audio-path <question.wav> '
        '--expect <expected-answer>',
    useWhen:
        'llama.cpp audio input or Ask-with-voice work. This engine-level row '
        'does not establish microphone UI or mobile-platform validation.',
  ),
  TestMatrixRow(
    id: 'speech-to-text-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'real native Qwen3-ASR file/encoded-bytes parity, bounded rendered text, '
        'context overflow, malformed-byte rejection, cancellation and recovery. '
        'Default: $defaultSpeechSmokeAudioPath (SHA-256 $defaultSpeechSmokeAudioSha256). '
        'Transcript: "$defaultSpeechSmokeExpectedText"',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'speech-to-text-smoke --model-path <model.gguf> '
        '--mmproj-path <mmproj.gguf> '
        '[--audio-path <fixture.wav|.mp3|.flac> '
        '--expect "<expected transcript>"]',
    useWhen:
        'Speech API, native audio routing, transcript normalization, or chat-app transcription changes.',
  ),
  TestMatrixRow(
    id: 'speech-to-text-stream-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'real native llama.cpp live PCM streaming via LlamaCppLiveAsrAdapter '
        '(Voxtral Realtime, LFM3-Audio 2048 floor restart, chunking parity, '
        'truncation, cancellation/reuse, Qwen3-ASR refusal, 300s bounded run '
        'with per-profile RSS ceilings in fresh processes; set '
        'LLAMADART_STT_STREAM_VOXTRAL_MODEL_PATH, '
        'LLAMADART_STT_STREAM_VOXTRAL_MMPROJ_PATH, '
        'LLAMADART_STT_STREAM_LFM3_MODEL_PATH, '
        'LLAMADART_STT_STREAM_LFM3_MMPROJ_PATH, '
        'LLAMADART_STT_STREAM_QWEN_MODEL_PATH, '
        'LLAMADART_STT_STREAM_QWEN_MMPROJ_PATH, optional '
        'LLAMADART_STT_STREAM_AUDIO_PATH, LLAMADART_STT_LIVE_PACED=1, and '
        'LLAMADART_STT_STREAM_QUALIFY=1 with --backend cpu|cuda)',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'speech-to-text-stream-smoke --backend cpu',
    useWhen:
        'LlamaCppLiveAsrAdapter, llama.cpp live ASR stream service/worker, '
        'public streaming speech API, or native pins change.',
  ),
  TestMatrixRow(
    id: 'speech-to-text-windowed-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'opt-in Qwen3-ASR windowed live PCM streaming via '
        'Qwen3WindowedAsrAdapter (44s JFK repetition, chunking parity, '
        'boundaries, absolute WER on bundled LibriSpeech dev-clean '
        '1272-128104-0000, quiet-noise tails, reduced-gain speech, and 300s '
        'sustained run; requires '
        'LLAMADART_STT_STREAM_QWEN_MODEL_PATH, '
        'LLAMADART_STT_STREAM_QWEN_MMPROJ_PATH; optionally set '
        'LLAMADART_STT_LIVE_PACED=1)',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'speech-to-text-windowed-smoke',
    useWhen:
        'Qwen3WindowedAsrAdapter, windowed ring/cut/stitching logic, or '
        'Qwen3-ASR prompt speech routing changes.',
  ),
  TestMatrixRow(
    id: 'macos-mic-asr',
    tier: 'platform',
    mode: 'manual local-only',
    covers:
        'named macOS AVFoundation input and one CPU ASR model per receipt '
        '(Voxtral Realtime, LFM3-Audio, or Qwen3-ASR windowed), live partial, '
        'timed stop, cancellation, and recapture',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario macos-mic-asr '
        '--model-preset <voxtral|lfm3|qwen> --model-path <model.gguf> '
        '--mmproj-path <mmproj.gguf>',
    useWhen:
        'Qualifying a physical macOS microphone through the public Dart '
        'speech SDK. Use paced file replay to verify the pipeline.',
  ),
  TestMatrixRow(
    id: 'litert-lm-asr-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'public dedicated LiteRT-LM SpeechToTextEngine discovery, worker-isolated '
        'bounded PCM streaming, partial events, finalization, and expected '
        'real-model transcript',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'litert-lm-asr-smoke --model-path <model.tflite> '
        '--tokenizer-path <tokenizer.json> --audio-path <fixture.wav> '
        '--model-preset moonshine-tiny --expect "<expected transcript>"',
    useWhen:
        'LiteRT-LM ASR bridge, public speech API, native pins, or streaming '
        'speech work. This CPU-only engine row does not establish microphone UI.',
  ),
  TestMatrixRow(
    id: 'litert-lm-asr-preservation',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'hash-bound public Whisper Tiny CPU transcript/partials, empty silence, '
        'stream/task cancellation, same-engine reuse and fresh reload',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'litert-lm-asr-preservation --model-path <whisper-tiny.tflite> '
        '--tokenizer-path <tokenizer.json> --audio-path <jfk.wav> --backend cpu',
    useWhen:
        'Dedicated LiteRT-LM ASR preservation after runtime or speech changes. '
        'CPU subset only; no GPU, microphone, latency or device qualification.',
  ),
  TestMatrixRow(
    id: 'text-to-speech-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'real native Qwen3-TTS capability discovery, progress, complete 24 kHz '
        'PCM output, streamed PCM chunks equal to the non-stream result with '
        'a cancel after the first chunk, cancellation boundary, and playable '
        'WAV encoding',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'text-to-speech-smoke --model-path <model.gguf> '
        '--mmproj-path <mmproj.gguf>',
    useWhen:
        'Text-to-speech API, native audio generation, Qwen3-TTS projector, or '
        'chat-app synthesis changes.',
  ),
  TestMatrixRow(
    id: 'text-to-speech-models-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'real native LFM3-Audio, Soprano, Chatterbox Turbo/Multilingual, '
        'Pocket TTS, Gradium Phonon, Kokoro and VoxCPM2 capabilities, '
        'listed voices, default-voice identity, '
        'speaker cloning, Multilingual language and guidance-sequence '
        'refusal, voice/language/speaker-reference refusals, seed repeat '
        'after a cancel, streamed PCM for LFM3-Audio, Pocket TTS and Gradium '
        'Phonon with Soprano, Chatterbox, Kokoro and VoxCPM2 refusing it, and a '
        'Qwen3-ASR round trip of the synthesized speech',
    command:
        'LLAMADART_TTS_LFM3_MODEL_PATH=<model.gguf> '
        'LLAMADART_TTS_LFM3_MMPROJ_PATH=<mmproj.gguf> '
        'LLAMADART_STT_MODEL_PATH=<asr.gguf> '
        'LLAMADART_STT_MMPROJ_PATH=<asr-mmproj.gguf> '
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'text-to-speech-models-smoke',
    useWhen:
        'Text-to-speech model-type opt-in, voices, any adapter other than '
        'Qwen3-TTS, or llama.cpp pin changes. Set the other models\' '
        'variables (doc/testing_matrix.md) too.',
  ),
  TestMatrixRow(
    id: 'image-generation-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'real opt-in stable_diffusion runtime bundled by the example hook, '
        'a runtime probe that leaves the calling isolate responsive, a first '
        'image after warmUp about as fast as a warm one, '
        'SDXS load and 256x256 one-step generation with labelled progress, '
        'same-seed determinism; disabled/default/one-entry conditioning-cache '
        'pixel parity, native hits, prompt changes, eviction, cancel/reuse '
        'and dispose/reload on CPU and the automatic device for SDXS and '
        'SD-Turbo; pre-start and mid-run cancellation, the '
        'one-generation guard, dispose during generation, and PNG output; '
        'the runtime\'s reason in the error of a truncated file, a missing '
        'file and a file in the wrong role, without paths; runtime messages '
        'through the log handler by level and none at the default levels; on '
        'macOS the runtime\'s GPU memory total against the Metal working set '
        'the memory check reads; '
        'SD-Turbo with TAESD, and its full VAE decoded untiled and with '
        'VAE tiling on the default device and the CPU, when '
        'LLAMADART_SD_TURBO_MODEL is set, '
        'SDXL-Lightning warm-up and 1024x1024 generation (with TAESDXL when '
        'LLAMADART_TAESDXL is set) when LLAMADART_SDXL_LIGHTNING_MODEL is '
        'set, and the SDXS from its pinned Hugging Face file through the '
        'model cache when LLAMADART_IMAGE_HF_CACHE is set, and header-based role '
        'detection of a split model when LLAMADART_IMAGE_SPLIT_MODEL lists '
        'its files',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'image-generation-smoke --model-path <sdxs.gguf>',
    useWhen:
        'Image generation API, stable_diffusion runtime pins, bindings, '
        'probe or hook changes.',
  ),
  TestMatrixRow(
    id: 'image-sampling-selectors',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Pinned SDXS, SD Turbo and SD 1.5 RGB parity against sd-cli on '
        'macOS arm64 CPU and Metal, AYS refusal and worker reuse',
    command:
        'LLAMADART_IMAGE_SELECTOR_CLI=<sd-cli> '
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'image-sampling-selectors --model-path <checkpoint>',
    useWhen: 'Image samplers, schedulers or their native admission changes.',
  ),
  TestMatrixRow(
    id: 'image-custom-sigmas',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Pinned SDXS, SD Turbo and SD 1.5 RGB parity against sd-cli on '
        'macOS arm64 CPU and Metal, same-step default comparison, progress, '
        'cancellation and reuse',
    command:
        'LLAMADART_IMAGE_CUSTOM_SIGMAS_CLI=<sd-cli> '
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'image-custom-sigmas --model-path <checkpoint>',
    useWhen:
        'Custom sigma validation, model admission or native mapping changes.',
  ),
  TestMatrixRow(
    id: 'image-sampling-previews',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'SDXS and SD Turbo sampling projection delivery, intervals, '
        'same-seed final RGB parity, cancellation and reuse on CPU and '
        'Metal or Vulkan, including SD Turbo plus TAESD on macOS arm64, '
        'with repeated alternating timing pairs on demand',
    command:
        'LLAMADART_SD_TURBO_MODEL=<sd-turbo.gguf> '
        'LLAMADART_TAESD=<taesd.safetensors> '
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'image-sampling-previews --model-path <sdxs.gguf>',
    useWhen:
        'Sampling previews, stable_diffusion bindings or the runtime pin change.',
  ),
  TestMatrixRow(
    id: 'image-container-formats',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Complete byte-equivalent SD-Turbo F16 GGUF/Safetensors and restricted '
        'PyTorch ZIP/nested ZIP/legacy containers, '
        'automatic and explicit public checkpoint roles, per-input hashes, '
        'CPU generation/disposal and exact independent direct-C RGB parity; '
        'not arbitrary checkpoint, architecture, PyTorch object or GPU support',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'image-container-formats --model-path <manifest.json>',
    useWhen:
        'Image checkpoint format classification, explicit role transport '
        'or restricted native container reader changes.',
  ),
  TestMatrixRow(
    id: 'image-original-containers',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Original SD24 Safetensors/flat/nested CPU4 external-TAESD native/public '
        'RGB parity with cache4 and diffusion flash; PR41 or published v0.5.0 original-mode diagnostic',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'image-original-containers --model-path <admitted-plan.json>',
    useWhen:
        'After independent source/artifact/plan admission for the original '
        'ZIP load-time investigation; never an ordinary CI/model download gate.',
  ),
  TestMatrixRow(
    id: 'image-seamless-textures',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'SDXS embedded tiny decoder 512-square circular X/Y quality on CPU '
        'and actual Metal, exact native settings parity when references are '
        'provided, repeat-tile PNGs, off-after-on and cancellation/reuse; '
        'no generic VAE-tiling or other-family qualification',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'image-seamless-textures --model-path <sdxs.gguf>',
    useWhen:
        'SeamlessImageGenerationRequest, circular ABI wiring or decoder routing changes.',
  ),
  TestMatrixRow(
    id: 'image-local-checkpoint-sets',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Bounded complete SD-Turbo F16/F32 Safetensors index/directory CPU recipe; immutable per-file identities, owned snapshots, aggregate bytes, source-removal lifetime, cache reuse, cancellation cleanup and native-reference parity; no Diffusers or editing/tiling/seamless qualification',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario image-local-checkpoint-sets --model-path <complete-sd-turbo.safetensors>',
    useWhen:
        'Local image-set resolution, cache/snapshot lifetime, model-set factory, aggregate accounting or checkpoint-set native mapping changes.',
  ),
  TestMatrixRow(
    id: 'image-local-diffusers',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Local SDXS 512-DS and SD 1.5 Diffusers directory loading on macOS arm64 (CPU, Metal), Linux x64 and Windows x64 (CPU, Vulkan), with per-file identity verification, direct-C RGB parity and single-file comparisons',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers --model-path <model-pair-root>',
    useWhen:
        'Local Diffusers validation, runtime classification, aggregate memory accounting or native directory forwarding changes.',
  ),
  TestMatrixRow(
    id: 'image-local-diffusers-sd2',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'SD 2.x epsilon and v-prediction local Diffusers on macOS arm64 (CPU, Metal), Linux x64 and Windows x64 (CPU, Vulkan), five-file identity verification and direct-C RGB parity',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers-sd2 --model-path <sd-turbo-directory>',
    useWhen:
        'SD 2.x directory validation, declared prediction, or native context option forwarding changes.',
  ),
  TestMatrixRow(
    id: 'image-local-diffusers-sdxl',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Canonical SDXL Base Diffusers on macOS arm64 (CPU, Metal), Linux x64 and Windows x64 (CPU, Vulkan), six-file identity verification and direct-C RGB parity',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers-sdxl --model-path <animagine-directory>',
    useWhen:
        'SDXL directory validation, runtime admission or native model path forwarding changes.',
  ),
  TestMatrixRow(
    id: 'image-local-diffusers-fp16',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Unsharded fp16 and mixed Diffusers layouts on macOS arm64 CPU/Metal and Linux/Windows x64 CPU/Vulkan, with digests, signed weight margins and Dart/direct-C RGB parity',
    command:
        'LLAMADART_DIFFUSERS_FP16_RECIPE=<sd15|sdxs|sd2|sdxl> LLAMADART_DIFFUSERS_FP16_MANIFEST=<digests.json> LLAMADART_DIFFUSERS_NATIVE_RUNTIME=<runtime> dart run tool/testing/run_local_e2e.dart --scenario image-local-diffusers-fp16 --model-path <directory>',
    useWhen:
        'Diffusers variant precedence, active-file identities, filename-dependent checks or native fp16 release admission changes.',
  ),
  TestMatrixRow(
    id: 'image-editing',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'SD 1.5 and SD-Turbo embedded full-VAE image editing on macOS CPU and Metal, and Windows x64 and Linux x64 CPU and Vulkan: sd-cli parity, mask polarity, cancellation, reuse and reload',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario image-editing --model-path <sd15-or-sd-turbo>',
    useWhen:
        'ImageEditingRequest, image-editing capability, worker transport or init/mask/strength native mapping changes.',
  ),
  TestMatrixRow(
    id: 'image-upscaling',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'ESRGAN and PixelShuffle MoSR on macOS arm64 CPU/Metal and Linux or Windows x64 CPU/Vulkan: sd-cli pixel parity, tile limits, cancellation, reuse and active process exit',
    command:
        'LLAMADART_UPSCALE_FAMILY=<esrgan-or-mosr> dart run tool/testing/run_local_e2e.dart --scenario image-upscaling --model-path <weights.pth>',
    useWhen:
        'ImageUpscalerEngine, guarded upscaler ABI, supported upscaler family or lifecycle changes.',
  ),
  TestMatrixRow(
    id: 'image-controlnet',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'SD 1.x checkpoint plus original-layout SD 1.x ControlNet on macOS CPU: control image and strength effects, strength-0 and ordinary reset equivalence, direct-C reference parity, cancellation/reuse and reload',
    command:
        'LLAMADART_SD15_CONTROLNET=<controlnet.safetensors> dart run tool/testing/run_local_e2e.dart --scenario image-controlnet --model-path <sd15.safetensors>',
    useWhen:
        'ControlNetImageGenerationRequest, ImageModelRole.controlNet admission, supportsControlNet, worker ControlNet probe/failure detection or control_net_path/control_image/control_strength native mapping changes.',
  ),
  TestMatrixRow(
    id: 'image-controlnet-sdxl-union',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'SDXL Base plus six-type Union on macOS arm64: sd-cli parity, Canny and wrong-type steering, zero strength, cancellation, reload and Metal exit.',
    command:
        'LLAMADART_SDXL_CONTROLNET_UNION=<union.safetensors> LLAMADART_CONTROLNET_UNION_CLI=<sd-cli> dart run tool/testing/run_local_e2e.dart --scenario image-controlnet-sdxl-union --model-path <sdxl-base.safetensors>',
    useWhen:
        'SDXL ControlNet Union recipe, type capability or control_type native mapping changes.',
  ),
  TestMatrixRow(
    id: 'image-ip-adapter',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Classic SD 1.5 IP-Adapter on macOS arm64 CPU/Metal and Linux or Windows '
        'x64 CPU/Vulkan: reference and strength sensitivity, zero-strength RGB '
        'equality, cancellation and reuse, direct C parity, and Vulkan defaults.',
    command:
        'LLAMADART_SD15_IP_ADAPTER=<adapter> LLAMADART_SD15_CLIP_VISION=<encoder> '
        'LLAMADART_IP_ADAPTER_NATIVE_RGB=<reference.ppm> '
        'dart run tool/testing/run_local_e2e.dart --scenario image-ip-adapter '
        '--model-path <sd15-checkpoint> --backend <cpu|metal|vulkan>',
    useWhen:
        'IP-Adapter host or role admission, request validation, sampler defaults or native program mapping change.',
  ),
  TestMatrixRow(
    id: 'image-ip-adapter-plus',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'SD 1.5 IP-Adapter Plus: required direct C RGB parity, zero-strength '
        'equality, repeat, cancellation, reload and switching with classic.',
    command:
        'LLAMADART_SD15_IP_ADAPTER_PLUS=<plus-adapter> '
        'LLAMADART_SD15_IP_ADAPTER=<adapter> LLAMADART_SD15_CLIP_VISION=<encoder> '
        'LLAMADART_IP_ADAPTER_NATIVE_RGB=<plus-reference.ppm> '
        'dart run tool/testing/run_local_e2e.dart --scenario image-ip-adapter-plus '
        '--model-path <sd15-checkpoint> --backend <cpu|metal|vulkan>',
    useWhen:
        'SD 1.5 Plus recipe admission, worker program selection or native image-program runtime changes.',
  ),
  TestMatrixRow(
    id: 'image-lora',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'SD 1.x full-VAE LoRA on macOS arm64 CPU/Metal and Linux or Windows x64 CPU/Vulkan: effect, scale, reset, typed refusal, cancellation, reload, sd-cli RGB parity and active exit on Linux Vulkan and Windows',
    command:
        'LLAMADART_SD15_LORA=<lora.safetensors> LLAMADART_LORA_DEVICE=<cpu|gpu> LLAMADART_LORA_CLI=<sd-cli> dart run tool/testing/run_local_e2e.dart --scenario image-lora --model-path <sd15.safetensors>',
    useWhen:
        'ImageLoraAdapter, LoraImageGenerationRequest, supportsLoras, LoRA load admission, the worker refusal or sd_lora_t native mapping changes.',
  ),
  TestMatrixRow(
    id: 'image-hires-fix',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Two-pass latent hires fix with an SD 1.x or SD 2.x full-VAE checkpoint on macOS CPU or Metal: final size, direct-C reference parity, one-pass reset, composition kept, second-pass cancellation/reuse and reload; other families, decoders, hosts and devices refused',
    command:
        'LLAMADART_HIRES_RECIPE=<sd15|turbo> LLAMADART_HIRES_DEVICE=<cpu|gpu> dart run tool/testing/run_local_e2e.dart --scenario image-hires-fix --model-path <checkpoint>',
    useWhen:
        'HiresFixImageGenerationRequest, ImageHiresFix limits, supportsHiresFix, two-pass progress or sd_hires_params_t native mapping changes.',
  ),
  TestMatrixRow(
    id: 'image-chroma',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Chroma1-HD Q4_K_M text-to-image on macOS arm64 Metal: automatic roles, exact dimensions, byte-identical repeat, cancellation and reload, unsupported requests and split-weight diagnostics',
    command:
        'LLAMADART_CHROMA_T5XXL=<t5xxl.gguf> LLAMADART_CHROMA_VAE=<ae.safetensors> LLAMADART_CHROMA_DEVICE=gpu dart run tool/testing/run_local_e2e.dart --scenario image-chroma --model-path <Chroma1-HD-Q4_K_M.gguf>',
    useWhen:
        'Chroma text conditioning, split-model diagnostics or stable-diffusion-native changes affecting the recipe. See doc/image_chroma.md.',
  ),
  TestMatrixRow(
    id: 'image-pixart',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'PixArt-Sigma XL 2 1024-MS text-to-image on macOS arm64 Metal: automatic roles, exact dimensions, byte-identical repeat, cancellation and reload, unsupported requests and split-weight diagnostics',
    command:
        'LLAMADART_PIXART_T5XXL=<t5xxl.gguf> LLAMADART_PIXART_VAE=<vae.safetensors> LLAMADART_PIXART_DEVICE=gpu dart run tool/testing/run_local_e2e.dart --scenario image-pixart --model-path <transformer.safetensors>',
    useWhen:
        'PixArt text conditioning, size alignment, split-model diagnostics or stable-diffusion-native changes affecting the recipe. See doc/image_pixart.md.',
  ),
  TestMatrixRow(
    id: 'image-ernie',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'ERNIE-Image-Turbo Q4_K_M on macOS arm64 Metal and Linux/Windows x64 Vulkan: '
        '512×512 and 1024×1024 direct-C RGB parity, Vulkan regular attention, '
        'repeat, cancellation, reuse, reload and typed refusals',
    command:
        'LLAMADART_ERNIE_LLM=<ministral.gguf> LLAMADART_ERNIE_VAE=<flux2-vae.safetensors> '
        'LLAMADART_ERNIE_WRONG_LLM=<smollm2.gguf> '
        'dart run tool/testing/run_local_e2e.dart --scenario image-ernie --model-path <turbo.gguf> --backend metal',
    useWhen:
        'ERNIE-Image conditioning, decoder validation, size alignment or '
        'stable-diffusion-native changes affecting the recipe. See doc/image_ernie.md '
        'for --backend vulkan, LLAMADART_ERNIE_NATIVE_DIR and the 8 GiB OOM check.',
  ),
  TestMatrixRow(
    id: 'image-qwen-turbo',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Qwen Image 2.1 Turbo Q8_0 on macOS arm64 Metal: 1024×1024 direct-C RGBA parity, '
        'custom versus ordinary schedule, repeat, cancellation, reuse, reload and typed refusals',
    command:
        'LLAMADART_QWEN_TURBO_LLM=<qwen3vl.gguf> LLAMADART_QWEN_TURBO_VAE=<vae.safetensors> '
        'LLAMADART_QWEN_TURBO_WRONG_LLM=<smollm2.gguf> LLAMADART_QWEN_TURBO_DEVICE=gpu '
        'dart run tool/testing/run_local_e2e.dart --scenario image-qwen-turbo --model-path <turbo.gguf>',
    useWhen:
        'Qwen Image 2.1 encoder or decoder admission, size alignment, custom sigmas or '
        'stable-diffusion-native changes affecting the recipe. See doc/image_qwen_turbo.md.',
  ),
  TestMatrixRow(
    id: 'image-nucleus',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Nucleus-Image split text-to-image on macOS CPU or Metal: automatic roles, real RGB output, cancellation and reuse, reload, editing refusals and missing or incompatible components',
    command:
        'LLAMADART_NUCLEUS_LLM=<encoder.gguf> LLAMADART_NUCLEUS_VAE=<vae.safetensors> LLAMADART_NUCLEUS_DEVICE=<cpu|gpu> dart run tool/testing/run_local_e2e.dart --scenario image-nucleus --model-path <Nucleus-Image-Q5_1.gguf>',
    useWhen:
        'Nucleus-Image admission, split-model load diagnostics or stable-diffusion-native changes affecting the recipe.',
  ),
  TestMatrixRow(
    id: 'image-flux2-klein',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'FLUX.2 klein 4B distilled and Base on macOS arm64 Metal: same-seed RGB/PNG equality, sampling cancellation and reuse, reload, unsupported requests and incompatible split weights',
    command:
        'LLAMADART_FLUX2_KLEIN_BASE=<base.gguf> LLAMADART_FLUX2_KLEIN_LLM=<qwen3-4b.gguf> LLAMADART_FLUX2_KLEIN_VAE=<flux2-vae.safetensors> LLAMADART_FLUX2_KLEIN_WRONG_LLM=<qwen3-1.7b.gguf> dart run tool/testing/run_local_e2e.dart --scenario image-flux2-klein --model-path <distilled.gguf>',
    useWhen:
        'FLUX.2 klein component admission, dimension validation or stable-diffusion-native changes affecting the recipe.',
  ),
  TestMatrixRow(
    id: 'image-flux2-klein-reference-editing',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'FLUX.2 klein distilled 4B on macOS arm64 Metal and Linux/Windows x64 Vulkan: '
        'direct C RGB parity, Vulkan regular attention, composition and order, four-reference limit, '
        'determinism, cancellation and reuse, reload and typed refusals',
    command:
        'LLAMADART_FLUX2_KLEIN_LLM=<qwen3-4b.gguf> '
        'LLAMADART_FLUX2_KLEIN_VAE=<flux2-vae.safetensors> '
        'LLAMADART_FLUX2_KLEIN_REFERENCE_BUNDLE=<macos-arm64-bundle> '
        'dart run tool/testing/run_local_e2e.dart --scenario image-flux2-klein-reference-editing '
        '--model-path <distilled.gguf> --backend metal',
    useWhen:
        'FLUX.2 klein reference admission, order, request validation or native transport changes. '
        'See doc/image_reference_editing.md for --backend vulkan and LLAMADART_FLUX2_KLEIN_REFERENCE_NATIVE_DIR.',
  ),
  TestMatrixRow(
    id: 'image-reference-editing',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Typed refusal of the historical FLUX.1 Kontext [dev] reference edit after the model loads on macOS Metal with v0.4.0.',
    command:
        'LLAMADART_REFERENCE_EDIT_VAE=<ae> LLAMADART_REFERENCE_EDIT_CLIP_L=<clip_l> LLAMADART_REFERENCE_EDIT_T5XXL=<t5xxl> dart run tool/testing/run_local_e2e.dart --scenario image-reference-editing --model-path <flux1-kontext-dev>',
    useWhen:
        'ReferenceImageEditingRequest, supportsReferenceImageEditing, FLUX.1 Kontext header admission or the runtime recipe gate changes.',
  ),
  TestMatrixRow(
    id: 'image-exit-teardown',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Linux cooperative load/generation/idle and both-runtime shutdown '
        'awaits disposal and isolate exit before C exit; macOS Metal '
        'process ends with an image model alive: C exit through '
        'FFI with the model idle, generating, loading, disposed and '
        'optionally with a llama.cpp model loaded too, an unhandled error '
        'while generating or loading, and an isolate killed inside a load; '
        'the idle, generating and loading exits again with the runtime log '
        'forwarded at debug level; nothing on stderr at the default log '
        'levels; the exports the required and the optional sd_dart_ calls '
        'resolve to; and the progress events of batches of two and three '
        'images; not a Flutter quit',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'image-exit-teardown --model-path <sdxs.gguf>',
    useWhen:
        'stable_diffusion runtime pin, image worker call sites, progress '
        'polling, or isolate shutdown changes. Linux uses the requested '
        'backend; macOS needs a GPU that loads the model.',
  ),
  TestMatrixRow(
    id: 'decision-model-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'real native ModernBERT GGUF plus Laya decision head: exact fixture '
        'token ids and markers from the engine tokenizer, raw marker and '
        'action logits and DecisionEngine answers within the tolerances of '
        'doc/testing_matrix.md against the Laya 0.3.5 reference, CPU head '
        'placement without offloaded layers, and a clean exit after engine '
        'dispose with a head loaded',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'decision-model-smoke --model-path <laya.gguf> '
        '--head-path <laya-head.safetensors> '
        '[--config-path <rl_agent_config.json>] [--backend metal]',
    useWhen:
        'Decision engine, decision sequence or decoder, native decision head, '
        'safetensors reader, or llama.cpp encoder changes.',
  ),
  TestMatrixRow(
    id: 'lfm3-d1-decision-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'LFM3 d1 text decision GGUFs on macOS CPU and Metal: exact input '
        'tokens, chosen answers and scores, probability error at most 1e-5 '
        'against the same llama.cpp backend, and one pass per question',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'lfm3-d1-decision-smoke --model-path <d1.gguf> --backend <cpu|metal>',
    useWhen:
        'Single-GGUF decision loading, prompts, answer calibration or native '
        'decision logits change.',
  ),
  TestMatrixRow(
    id: 'nemotron-decision-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Tiny and 8B Nemotron decision GGUFs on macOS arm64 Metal: exact prompt '
        'usage and chosen labels, scores and probabilities within 1e-5 of '
        'pinned llama-server, and invalid-request rejection',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'nemotron-decision-smoke --model-path <nemotron.gguf> --backend metal',
    useWhen:
        'Nemotron prompt framing, GGUF decision labels, or guarded '
        'single-GGUF logits change.',
  ),
  TestMatrixRow(
    id: 'clef-decision-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Tiny Clef and Clef-Flash Q4_K_M GGUFs on macOS arm64 Metal: exact '
        'joint prompt usage, all option probabilities within 1e-5 of pinned '
        'llama-server, and invalid-request rejection',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'clef-decision-smoke --model-path <clef.gguf> --backend metal',
    useWhen:
        'Clef prompts, joint decision context creation or pool-span scoring changes.',
  ),
  TestMatrixRow(
    id: 'letter-code-decision-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'vLLM d3 and pplx-decider decision GGUFs on macOS arm64 CPU and Metal: '
        'exact usage, chosen labels and legends, scores and probabilities within '
        '1e-5 of backend-matched llama-server, and memory reuse across questions',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'letter-code-decision-smoke --model-path <decision.gguf> --backend <cpu|metal>',
    useWhen:
        'Letter-code prompts, score calibration, or guarded single-GGUF '
        'decision context handling changes.',
  ),
  TestMatrixRow(
    id: 'decision-model-web-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'LlamaEngine(LlamaBackend()) through WebAutoBackend and '
        'WebGpuLlamaBackend in the pinned bridge worker, in Chrome with '
        'WebGPU: the Laya Q8_0 encoder and head from Hugging Face, exact '
        'fixture token ids and markers, raw logits and DecisionEngine answers '
        'within the decision-model-smoke tolerances, and model and head on '
        'WebGPU',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'decision-model-web-smoke',
    useWhen:
        'Web decision head (webgpu_decision.dart), WebAutoBackend decision '
        'routing, decision engine, or WebGPU bridge pin changes.',
  ),
  TestMatrixRow(
    id: 'web-reranking',
    tier: 'targeted',
    mode: 'local-only, Chromium',
    covers:
        'Qwen3, BGE and Jina CPU Wasm raw-logit parity against the pinned F32 '
        'oracle on wasm32 and memory64, direct and worker, with one and four '
        'sequence slots; overflow, cancellation and reuse; active WebGPU and '
        'legacy assets refuse reranking',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario web-reranking',
    useWhen: 'Web reranking or bridge pin changes.',
  ),
  TestMatrixRow(
    id: 'web-lazy-grammar',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'lazy word/pattern/pattern-full/token activation after visible text, '
        'custom roots, grammar prompt penalties and typed rejection/reuse through '
        'pinned assets in direct and worker CPU Wasm runtimes; prompt penalties '
        'cover wasm32 and memory64; a Qwen3.5 response-format grammar stays '
        'applied through a budgeted thought, and assets without '
        'thinkingBudgetPauseGrammar reject it; app-owned workers store and '
        'reuse absolute and relative model URLs and complete six forced '
        'fetch-backed loads on one core; no tool accuracy or GPU claim',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario web-lazy-grammar',
    useWhen:
        'Web grammar capability, trigger transport, worker cache or bridge pin changes. '
        'Stage build/web_lazy_grammar/config.json as doc/testing_matrix.md describes.',
  ),
  TestMatrixRow(
    id: 'web-sampler-controls',
    tier: 'targeted',
    mode: 'local-only, Chromium',
    covers:
        'Public sampler capability probes and generated output effects on '
        'pinned direct and worker CPU Wasm, with legacy refusals and '
        'recovery after invalid sampler requests',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario web-sampler-controls',
    useWhen:
        'Web sampler capability or option transport changes. Stage '
        'build/web_sampler_controls/config.json as doc/testing_matrix.md describes.',
  ),
  TestMatrixRow(
    id: 'web-caller-model-source',
    tier: 'targeted',
    mode: 'local-only, Chromium',
    covers:
        'Browser-held Blob, File, OPFS handle, ordered GGUF shards, projector '
        'and draft on direct and worker CPU Wasm; v0.1.105 worker skew',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario web-caller-model-source',
    useWhen:
        'Caller-file capability, bridge wire routing or bridge pin changes. '
        'Stage build/web_caller_model_source/config.json as doc/testing_matrix.md describes.',
  ),
  TestMatrixRow(
    id: 'web-state-bytes-reload',
    tier: 'targeted',
    mode: 'local-only, Chromium',
    covers:
        'GGUF state through real reload with IndexedDB and OPFS, matching '
        'continuation and reused tokens on direct and worker CPU Wasm.',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'web-state-bytes-reload --model-path <stories15M.gguf>',
    useWhen: 'Web GGUF state persistence or bridge compatibility changes.',
  ),
  TestMatrixRow(
    id: 'web-single-thread-core',
    tier: 'targeted',
    mode: 'local-only, Chromium',
    covers:
        'Automatic single-thread wasm32 and memory64 generation in direct and '
        'worker modes, one console warning, opt-out and old-asset refusals, and isolated '
        'threaded controls including forced fetch-backed loading.',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario web-single-thread-core',
    useWhen: 'Web bridge core selection or single-thread loading changes.',
  ),
  TestMatrixRow(
    id: 'web-js-backed-model-staging',
    tier: 'targeted',
    mode: 'local-only, Chromium',
    covers:
        'Direct and worker JS-backed staging in wasm32 and memory64, '
        'with default and opt-out controls, version skew, forced fetch '
        'refusal, output parity and reload.',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario web-js-backed-model-staging',
    useWhen: 'JS-backed staging, its capability gates or bridge assets change.',
  ),
  TestMatrixRow(
    id: 'web-memory64-staging-ceiling',
    tier: 'targeted',
    mode: 'local-only, Chromium',
    covers:
        'Chromium memory64 loads of split and single-file GGUFs with a '
        '4 GiB + 128 KiB tensor and a nonzero weight past 4 GiB, with accurate '
        'and underreported size hints and with explicit staging in direct and '
        'worker modes.',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario web-memory64-staging-ceiling',
    useWhen: 'The automatic staging size ceiling or the pinned bridge changes.',
  ),
  TestMatrixRow(
    id: 'web-image-generation',
    tier: 'targeted',
    mode: 'local-only, WebGPU Chromium',
    covers:
        'SDXS through ImageGenerationEngine on pinned-asset WebGPU in an '
        'isolated Chromium page on Apple silicon: at least 40 dB PSNR '
        'against native Metal, an all-white output check, repeat, cancel and '
        'reload from OPFS with one model download, and a non-isolated '
        'refusal. LLAMADART_SD_TURBO_MODEL adds full-VAE parity and a real '
        'v0.1.99 refusal; LLAMADART_TAESD adds TAESD parity.',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'web-image-generation --model-path <sdxs.gguf>',
    useWhen:
        'Web ImageGenerationDriver, the image bridge pin or web_setup --image '
        'changes.',
  ),
  TestMatrixRow(
    id: 'web-chat-app-image-generation',
    tier: 'targeted',
    mode: 'local-only, WebGPU Chromium',
    covers:
        'the chat app image screen on a build made with --image: SDXS is '
        'fetched once into browser storage on the first Generate, two images '
        'generate on WebGPU in a cross-origin isolated page and the models '
        'show no install or delete controls; the default build never vendors '
        'the image assets; Chromium on Apple silicon only',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-web-image-generation --model-path <sdxs.gguf>',
    useWhen:
        'The chat app or Studio image screen, scripts/build_chat_app_web.sh '
        '--image or the web image driver changes.',
  ),
  TestMatrixRow(
    id: 'web-safari-cache-warm-reload',
    tier: 'targeted',
    mode: 'local-only, macOS or iOS Safari',
    covers:
        'Pinned-asset model and projector cache hits after a full page reload '
        'with zero origin GETs in direct and worker modes. CPU Wasm and WebGPU '
        'use separate runs.',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'web-safari-cache-warm-reload --model-path <model.gguf> '
        '--mmproj-path <mmproj.gguf>',
    useWhen:
        'Web model cache queries, cached projector loading or Safari bridge '
        'storage behavior changes.',
  ),
  TestMatrixRow(
    id: 'web-webgpu-generation',
    tier: 'targeted',
    mode: 'local-only, WebGPU browser',
    covers:
        'pinned-asset text generation at full WebGPU offload (99 layers) '
        'against the CPU Wasm runtime in direct and worker runtimes: the '
        'WebGPU backend and layer count are reported, the first eight greedy '
        'tokens equal the CPU text and no output holds a replacement '
        'character; later divergence is recorded, not failed; Chrome only',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'web-webgpu-generation',
    useWhen:
        'WebGPU generation, layer offload or bridge pin changes on a machine '
        'with a WebGPU adapter. Stage build/webgpu_generation_e2e/config.json '
        'as doc/testing_matrix.md describes.',
  ),
  TestMatrixRow(
    id: 'web-bos-eos-prompt-tokens',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'pinned-asset BOS and EOS metadata text and chat-template prompt '
        'tokens equal to the ids an unmodified llama-server returns '
        '(test/fixtures/bos_eos_prompt_tokens_upstream.json), in direct and '
        'worker runtimes on CPU Wasm; fails on bridge assets that omit the '
        'tokenizer BOS/EOS metadata',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'web-bos-eos-prompt-tokens',
    useWhen:
        'Web BOS/EOS metadata, chat-template prompt normalization or bridge '
        'pin changes. Stage build/web_bos_eos_prompt_tokens/config.json as '
        'doc/testing_matrix.md describes.',
  ),
  TestMatrixRow(
    id: 'web-tool-choice-grammar',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'LFM2.5 ToolChoice text, none, required (no-call prompt with a '
        'grammar-strip control, Paris, incomplete and malformed output) and '
        'auto (tool prompt, text prompt, tool-result follow-up) through the '
        'pinned bridge direct and worker routes and the default '
        'LlamaBackend() route; legacy v0.1.81 assets '
        'refuse auto with zero bridge calls and still enforce required; '
        'parsed calls and the loose raw shape, never grammar text; a '
        'receipt per route; missing inputs, hash mismatches, worker fallback '
        'and an indecisive control stay NOT_RUN; CPU Wasm, no GPU claim',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'web-tool-choice-grammar',
    useWhen:
        'Tool-choice grammar, LFM2 tool-call parsing, Web grammar transport '
        'or bridge pin changes. Stage '
        'build/web_tool_choice_grammar/config.json as doc/testing_matrix.md '
        'describes.',
  ),
  TestMatrixRow(
    id: 'web-lfm3-audio-chat',
    tier: 'platform',
    mode: 'local-only; desktop Chrome and native CPU',
    covers:
        'LFM3-Audio encoded WAV chat matching native CPU through direct and '
        'worker, wasm32 and memory64, CPU Wasm and hardware WebGPU. Checks '
        'reuse, cancellation, disposal, text follow-up and typed refusals.',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario web-lfm3-audio-chat',
    useWhen: 'Changing GGUF audio chat, placement or lifecycle on the Web.',
  ),
  TestMatrixRow(
    id: 'web-tool-result-image',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Qwen3-VL red/blue tool-result history and handler loops through '
        'pinned-asset direct and worker, WebGPU and CPU Wasm, wasm32 and '
        'memory64; media limits, runtime placement and a v0.1.74 typed refusal',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario web-tool-result-image',
    useWhen:
        'Web tool-result media, multimodal completion transport or bridge '
        'capability changes. Stage the pinned model and projector as '
        'doc/testing_matrix.md describes.',
  ),
  TestMatrixRow(
    id: 'web-speech-task-cancel',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'real Qwen3-ASR and Qwen3-TTS task cancellation through the pinned '
        'bridge direct and worker paths: another request remains intact, '
        'cancelled tasks emit no final event, and the engine remains reusable; '
        'CPU placement by default; TTS batch 512/micro-batch 256 with bounded '
        'one/eight-frame controls; WebGPU qualification only with positive '
        'gpuLayers and verified WebGPU execution',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'web-speech-task-cancel',
    useWhen:
        'Speech task cancellation, WebGPU request ownership, direct/worker '
        'dispatch, or bridge pin changes. Stage the real input config in '
        'build/web_speech_task_cancel/config.json; see doc/testing_matrix.md.',
  ),
  TestMatrixRow(
    id: 'web-model-load-cancel',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'cancelling an opt-in WasmFS (fetch-backed) GGUF load through the '
        'pinned bridge worker on wasm32 and memory64 while a HEAD, range body '
        'or second range is held: the held connection closes before any '
        'release, no model request follows the cancel, the load throws '
        'LlamaStateException and the engine reloads; v0.1.98 assets keep the '
        'transfer open and log the version-skew warning',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'web-model-load-cancel --model-path <stories15M.gguf>',
    useWhen:
        'Web model-load cancellation, WasmFS fetch-backed loading, '
        'supportsRemoteFetchAbort probing or bridge pin changes.',
  ),
  TestMatrixRow(
    id: 'web-text-to-speech-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'published WebGPU bridge, public typed TTS API, Qwen3-TTS catalog, '
        'optional byte-backed speaker reference, progress, complete 24 kHz '
        'PCM, chat-app autoplay, and downloaded WAV validation',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-web-text-to-speech-smoke '
        '[--audio-path <speaker-reference.wav>]',
    useWhen:
        'Web bridge pins, Qwen3-TTS Web, typed speech synthesis, browser '
        'playback, or WAV export changes.',
  ),
  TestMatrixRow(
    id: 'chat-app-microphone-transcription-smoke',
    tier: 'targeted',
    mode: 'manual/device',
    covers:
        'microphone permission, nonempty finalized WAV capture, whole-file '
        'transcription, discard/background cancellation, and temporary-file '
        'cleanup',
    command:
        'Run example/chat_app on a microphone-equipped native device with the '
        'Qwen3-ASR model/projector, record known speech, use Stop & transcribe, '
        'then repeat with Discard and an app-background transition. Record '
        'platform/device, permission result, transcript, and cleanup evidence.',
    useWhen:
        'Chat-app microphone capture, recording permissions, lifecycle, or '
        'temporary-audio handling changes.',
  ),
  TestMatrixRow(
    id: 'physical-ios-speech-e2e',
    tier: 'targeted',
    mode: 'manual/device',
    covers:
        'physical iOS real microphone WAV capture, llama.cpp Qwen3-ASR with '
        'cancellation and reload, LiteRT-LM streaming ASR with partials and '
        'cancellation, llama.cpp Qwen3-TTS with 24 kHz WAV export, non-audible '
        'ASR round-trip intelligibility, and LiteRT-LM TTS unsupported '
        'classification across immutable local artifacts with no audio playback',
    command:
        r'cd example/chat_app && flutter drive --no-pub '
        r'--publish-port --no-start-paused '
        r'--device-vmservice-port="$IOS_SPEECH_DEVICE_VM_PORT" '
        r'--host-vmservice-port="$IOS_SPEECH_HOST_VM_PORT" '
        r'--driver=test_driver/integration_test.dart '
        r'--target=integration_test/physical_ios_speech_e2e_test.dart '
        r'--timeout=21600 -d "$PHYSICAL_IOS_DEVICE_ID" '
        r'--dart-define=IOS_SPEECH_QWEN3_ASR_MODEL_PATH="$IOS_SPEECH_QWEN3_ASR_MODEL_PATH" '
        r'--dart-define=IOS_SPEECH_QWEN3_ASR_MODEL_SHA256="$IOS_SPEECH_QWEN3_ASR_MODEL_SHA256" '
        r'--dart-define=IOS_SPEECH_QWEN3_ASR_MMPROJ_PATH="$IOS_SPEECH_QWEN3_ASR_MMPROJ_PATH" '
        r'--dart-define=IOS_SPEECH_QWEN3_ASR_MMPROJ_SHA256="$IOS_SPEECH_QWEN3_ASR_MMPROJ_SHA256" '
        r'--dart-define=IOS_SPEECH_ASR_AUDIO_PATH="$IOS_SPEECH_ASR_AUDIO_PATH" '
        r'--dart-define=IOS_SPEECH_ASR_AUDIO_SHA256="$IOS_SPEECH_ASR_AUDIO_SHA256" '
        r'--dart-define=IOS_SPEECH_ASR_EXPECTED_TRANSCRIPT="$IOS_SPEECH_ASR_EXPECTED_TRANSCRIPT" '
        r'--dart-define=IOS_SPEECH_MIC_DURATION_SECONDS="$IOS_SPEECH_MIC_DURATION_SECONDS" '
        r'--dart-define=IOS_SPEECH_MIC_EXPECTED_TRANSCRIPT="$IOS_SPEECH_MIC_EXPECTED_TRANSCRIPT" '
        r'--dart-define=IOS_SPEECH_LITERT_ASR_MODEL_PATH="$IOS_SPEECH_LITERT_ASR_MODEL_PATH" '
        r'--dart-define=IOS_SPEECH_LITERT_ASR_MODEL_SHA256="$IOS_SPEECH_LITERT_ASR_MODEL_SHA256" '
        r'--dart-define=IOS_SPEECH_LITERT_ASR_TOKENIZER_PATH="$IOS_SPEECH_LITERT_ASR_TOKENIZER_PATH" '
        r'--dart-define=IOS_SPEECH_LITERT_ASR_TOKENIZER_SHA256="$IOS_SPEECH_LITERT_ASR_TOKENIZER_SHA256" '
        r'--dart-define=IOS_SPEECH_LITERT_ASR_PRESET="$IOS_SPEECH_LITERT_ASR_PRESET" '
        r'--dart-define=IOS_SPEECH_LITERT_ASR_AUDIO_PATH="$IOS_SPEECH_LITERT_ASR_AUDIO_PATH" '
        r'--dart-define=IOS_SPEECH_LITERT_ASR_AUDIO_SHA256="$IOS_SPEECH_LITERT_ASR_AUDIO_SHA256" '
        r'--dart-define=IOS_SPEECH_LITERT_ASR_EXPECTED_TRANSCRIPT="$IOS_SPEECH_LITERT_ASR_EXPECTED_TRANSCRIPT" '
        r'--dart-define=IOS_SPEECH_QWEN3_TTS_MODEL_PATH="$IOS_SPEECH_QWEN3_TTS_MODEL_PATH" '
        r'--dart-define=IOS_SPEECH_QWEN3_TTS_MODEL_SHA256="$IOS_SPEECH_QWEN3_TTS_MODEL_SHA256" '
        r'--dart-define=IOS_SPEECH_QWEN3_TTS_MMPROJ_PATH="$IOS_SPEECH_QWEN3_TTS_MMPROJ_PATH" '
        r'--dart-define=IOS_SPEECH_QWEN3_TTS_MMPROJ_SHA256="$IOS_SPEECH_QWEN3_TTS_MMPROJ_SHA256" '
        r'--dart-define=IOS_SPEECH_TTS_TEXT="$IOS_SPEECH_TTS_TEXT" '
        r'--dart-define=IOS_SPEECH_TTS_OUTPUT_PATH="$IOS_SPEECH_TTS_OUTPUT_PATH" '
        r'--dart-define=IOS_SPEECH_TTS_EXPECTED_TRANSCRIPT="$IOS_SPEECH_TTS_EXPECTED_TRANSCRIPT" '
        r'--dart-define=IOS_SPEECH_LITERT_LM_MODEL_PATH="$IOS_SPEECH_LITERT_LM_MODEL_PATH" '
        r'--dart-define=IOS_SPEECH_LITERT_LM_MODEL_SHA256="$IOS_SPEECH_LITERT_LM_MODEL_SHA256"',
    useWhen:
        'Physical iOS speech validation across Qwen3-ASR, LiteRT-LM streaming '
        'ASR, Qwen3-TTS, microphone capture, and typed speech API contracts. '
        'Each _PATH define takes a safe absolute device path or an '
        '@appcache/ relative reference; prefer @appcache/ because installing '
        'rotates the app data-container UUID and invalidates absolute '
        'pre-install container paths.',
  ),
  TestMatrixRow(
    id: 'chat-app-live-speech-smoke',
    tier: 'targeted',
    mode: 'manual/device',
    covers:
        'selectable live-ASR sidecar download integrity/progress/cancellation, '
        'PCM16 microphone streaming, confirmed/pending updates, editable '
        'draft finalization, bounded session lifecycle, and cancellation',
    command:
        'Run example/chat_app on a microphone-equipped Android, iOS, macOS, '
        'or Windows device with a native chat model loaded. Install Moonshine, '
        'verify determinate progress, dictate for at least two five-second '
        'windows, verify confirmed/pending text, choose Use text, edit the '
        'draft, and send it. Repeat with Parakeet TDT where device storage/RAM '
        'permit, then test download cancellation and an app-background '
        'transition. Record device, runtime version, selected model, exact '
        'asset hashes, transcript, update/finalization latency, peak memory, '
        'and cleanup.',
    useWhen:
        'LiteRT-LM live ASR, worker isolation, PCM streaming, sidecar model '
        'downloads, chat composer dictation, or microphone lifecycle changes.',
  ),
  TestMatrixRow(
    id: 'chat-app-image-generation-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'chat-app image screen on a device with the bundled stable_diffusion '
        'runtime: a runtime probe that leaves the UI isolate responsive, SDXS '
        'download through the screen when not '
        'installed, seeded 512x512 generation with the used seed shown, and '
        'verified PNG plus screen-capture receipt in app external files on '
        'Android, or the app temporary directory elsewhere',
    command:
        'cd example/chat_app && flutter test --run-skipped -t local-only '
        'integration_test/image_generation_e2e_test.dart -d <device>',
    useWhen:
        'Chat-app image screen, image model catalog or download, or device '
        'QA of the stable_diffusion runtime on Android, iOS, macOS, Linux or '
        'Windows (#779). Record device, backend, timing and memory.',
  ),
  TestMatrixRow(
    id: 'firebase-image-generation-e2e',
    tier: 'platform',
    mode: 'opt-in; explicit Firebase Test Lab run with budget evidence',
    covers:
        'the chat-app image test on one physical Firebase device through the '
        'maintained validation flow: exact clean source commit compiled in, '
        'Android evidence pull or iOS XCTest attachments, and grading by the '
        'maintained image verifier (commit, clean source, backend, runtime '
        'tag, model lock, seed, dimensions, PNG structure)',
    command:
        'dart run tool/testing/validation.dart build --target android '
        '--profile image-sdxs-cpu --out <bundle>, then plan --target '
        'firebase-android, run and collect; image-sdxs-metal with ios and '
        'firebase-ios',
    useWhen:
        'Physical-device image evidence for a release or a change to the '
        'image screen, the stable_diffusion runtime or image validation '
        'tooling; see doc/cross_platform_validation.md.',
  ),
  TestMatrixRow(
    id: 'chat-app-voice-question-smoke',
    tier: 'targeted',
    mode: 'manual/device',
    covers:
        'native Gemma 4 E2B LiteRT-LM direct-media and experimental llama.cpp '
        'GGUF + projector microphone input, the 30-second cap, '
        'answer-not-transcript behavior, conversation reuse, and '
        'temporary-WAV cleanup',
    command:
        'Run example/chat_app on a microphone-equipped native device with the '
        'Gemma 4 E2B LiteRT-LM preset, then repeat with the pinned E2B GGUF + '
        'audio-capable projector. Record a known spoken instruction, use Stop '
        '& ask, verify the assistant answers it rather than automatically '
        'transcribing it, then send a text follow-up and regenerate the answer '
        'to verify audio context reuse. Repeat with the automatic 30-second '
        'limit and Discard, and confirm temporary-WAV cleanup. Record the '
        'platform/device, exact model and projector artifact hashes, backend, '
        'permission result, answer, cold/warm latency, memory, and cleanup '
        'evidence. The current packaged microphone evidence is LiteRT-LM on '
        'macOS; llama.cpp only has an engine-level Metal smoke. Do not '
        'generalize either result to Android, iOS, or Windows without '
        'device-level evidence.',
    useWhen:
        'Chat-app Ask with voice, native LiteRT-LM or llama.cpp audio input, '
        'microphone lifecycle, or byte-backed audio-history behavior changes.',
  ),
  TestMatrixRow(
    id: 'llama-cpp-chat-template-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'real GGUF llama.cpp direct backend chat-template rendering, custom '
        'template override, LlamaEngine ModelParams.chatTemplate rendering, '
        'generation and tool-call parsing, and unsupported multimodal '
        'template diagnostics',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'llama-cpp-chat-template-smoke --model-path <model.gguf>',
    useWhen:
        'llama.cpp backend applyChatTemplate, ModelParams.chatTemplate, '
        'speculative benchmark prompt wrapping, or raw-vs-template parity '
        'changes.',
  ),
  TestMatrixRow(
    id: 'template-parity',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'vendored llama.cpp chat-template detection/render/parse parity and '
        'compiled structured-output GBNF schema and collision acceptance/rejection',
    command: 'tool/testing/run_template_parity_suites.sh',
    useWhen: 'Template engine, handlers, grammar, or parser changes.',
  ),
  TestMatrixRow(
    id: 'litert-lm-engine-smoke',
    tier: 'targeted',
    mode: 'CI + local',
    covers:
        'LiteRT-LM native library load in CI, plus real .litertlm '
        'load/generate path when the smoke model is available',
    command:
        'CI workflow "LiteRT-LM Smoke", or dart run '
        'tool/litert_lm_engine_smoke.dart <model.litertlm> cpu '
        '"What is 2+2? Answer only with the number." 16 1024',
    useWhen: 'LiteRT-LM backend, hook companion libraries, or runtime pins.',
  ),
  TestMatrixRow(
    id: 'litert-lm-multimodal-embedding',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'LiteRT-LM embedding-only load, text/image/audio/interleaved, normalization, batch order, limits and cancellation',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario litert-lm-multimodal-embedding --model-path <model.litertlm> --backend cpu',
    useWhen:
        'LiteRT-LM embeddings or embedding-engine loading. Chrome/reference procedure: doc/multimodal_embeddings_litert.md.',
  ),
  TestMatrixRow(
    id: 'litert-lm-utility-preservation',
    tier: 'targeted',
    mode: 'local-only; Qwen3 CPU only',
    covers:
        'Hash-pinned public runtime-client tokenizer, Unicode round trips, special-token prefix, native run metrics and reuse',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario litert-lm-utility-preservation --model-path <Qwen3-0.6B.litertlm> --backend cpu',
    useWhen:
        'LiteRT-LM runtime-client tokenizer, run loop or metrics changes. CPU and canonical minLogLevel 3 only; fixture and procedure: doc/testing_matrix.md.',
  ),
  TestMatrixRow(
    id: 'litert-lm-media-preservation',
    tier: 'targeted',
    mode: 'local-only; Qwen3.5 VL CPU only',
    covers:
        'Hash-pinned Qwen3.5 generative image path/bytes parity, vision probe, image history, cancellation reuse and dispose/reload',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario litert-lm-media-preservation --model-path <Qwen3.5-0.8B-VL_int8.litertlm> --backend cpu',
    useWhen:
        'LiteRT-LM image wiring, conversation history or lifecycle changes. No audio, thinking, GPU or general perceptual-quality qualification; fixture identity and procedure: doc/testing_matrix.md.',
  ),
  TestMatrixRow(
    id: 'litert-lm-lifecycle',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Real-model unload/reload, missing-model recovery, and timed-out native initialization cleanup with outer process deadlines',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario litert-lm-lifecycle --model-path <model.litertlm> --backend cpu',
    useWhen:
        'LiteRT-LM worker lifecycle, request settlement, or native teardown changes. Repeat with the affected requested backend; placement remains unverified.',
  ),
  TestMatrixRow(
    id: 'litert-lm-v1-public-direct',
    tier: 'high-risk',
    mode:
        'local-only; public defaults, CPU; requires admitted production selection',
    covers:
        'Exact full runtime manifest/model/config hashes, public direct dispatch without runtime factory or speech driver overrides, raw observations before oracles, owned deadline and lifecycle',
    command:
        'LITERT_LM_V1_LIBRARY=<lib> LITERT_LM_V1_LIBRARY_SHA256=<sha256> LITERT_LM_V1_MODEL_SHA256=<sha256> LITERT_LM_V1_RUNTIME_MANIFEST=<json> LITERT_LM_V1_RUNTIME_MANIFEST_SHA256=<sha256> LITERT_LM_V1_PUBLIC_CONFIG=<profile-or-speech-json> LITERT_LM_V1_PUBLIC_CONFIG_SHA256=<sha256> dart run tool/testing/run_local_e2e.dart --scenario litert-lm-v1-public-direct --model-path <model> --backend cpu',
    useWhen:
        'Final public C API1 adoption. Run --dry-run first, then schedule only with exact artifact/model admission. Flag-off refusal and staged status9 fixture controls are model-free evidence, not successful v1, GPU or physical-device qualification.',
  ),
  TestMatrixRow(
    id: 'litert-lm-v1-public-service',
    tier: 'high-risk',
    mode:
        'local-only; public defaults, CPU; requires admitted production selection',
    covers:
        'Exact full runtime manifest/model/config hashes, public service dispatch without runtime factory or speech driver overrides, raw observations before oracles, owned deadline and lifecycle',
    command:
        'LITERT_LM_V1_LIBRARY=<lib> LITERT_LM_V1_LIBRARY_SHA256=<sha256> LITERT_LM_V1_MODEL_SHA256=<sha256> LITERT_LM_V1_RUNTIME_MANIFEST=<json> LITERT_LM_V1_RUNTIME_MANIFEST_SHA256=<sha256> LITERT_LM_V1_PUBLIC_CONFIG=<profile-or-speech-json> LITERT_LM_V1_PUBLIC_CONFIG_SHA256=<sha256> dart run tool/testing/run_local_e2e.dart --scenario litert-lm-v1-public-service --model-path <model> --backend cpu',
    useWhen:
        'Final public C API1 adoption. Run --dry-run first, then schedule only with exact artifact/model admission. Flag-off refusal and staged status9 fixture controls are model-free evidence, not successful v1, GPU or physical-device qualification.',
  ),
  TestMatrixRow(
    id: 'litert-lm-v1-public-speech',
    tier: 'high-risk',
    mode:
        'local-only; public defaults, CPU; requires admitted production selection',
    covers:
        'Exact full runtime manifest/model/config hashes, public speech dispatch without runtime factory or speech driver overrides, raw observations before oracles, owned deadline and lifecycle',
    command:
        'LITERT_LM_V1_LIBRARY=<lib> LITERT_LM_V1_LIBRARY_SHA256=<sha256> LITERT_LM_V1_MODEL_SHA256=<sha256> LITERT_LM_V1_RUNTIME_MANIFEST=<json> LITERT_LM_V1_RUNTIME_MANIFEST_SHA256=<sha256> LITERT_LM_V1_PUBLIC_CONFIG=<profile-or-speech-json> LITERT_LM_V1_PUBLIC_CONFIG_SHA256=<sha256> dart run tool/testing/run_local_e2e.dart --scenario litert-lm-v1-public-speech --model-path <model> --backend cpu',
    useWhen:
        'Final public C API1 adoption. Run --dry-run first, then schedule only with exact artifact/model admission. Flag-off refusal and staged status9 fixture controls are model-free evidence, not successful v1, GPU or physical-device qualification.',
  ),
  TestMatrixRow(
    id: 'qwen3-litert-cpu-unicode',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Known Qwen3-0.6B artifact exact split-token emoji decode, Unicode '
        'and literal byte-level text round trips, followed by CPU chat features',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'qwen3-litert-cpu-unicode --model-path <Qwen3-0.6B.litertlm> --backend cpu',
    useWhen:
        'Changing the Qwen3 LiteRT-LM CPU smoke artifact or tokenizer fidelity. '
        'The original artifact is an expected failing negative control. '
        'No GPU, device, or Web qualification.',
  ),
  TestMatrixRow(
    id: 'qwen3-litert-gpu-unicode',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Known Qwen3-0.6B artifacts on native LiteRT-LM GPU: exact split-token '
        'decode, Unicode and literal text round trips, and exact C02 Unicode '
        'generation on the first request',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'qwen3-litert-gpu-unicode --model-path <Qwen3-0.6B.litertlm> --backend gpu',
    useWhen:
        'Changing the Qwen3 LiteRT-LM GPU artifact or tokenizer fidelity. '
        'Run the corrected and legacy bundles under the same GPU backend '
        'and retain native placement logs. The legacy bundle must fail decoded equality.',
  ),
  TestMatrixRow(
    id: 'litert-lm-web-text-history',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Ordered system/user/assistant Web text history, matching pinned JS reference, no-history/no-system bypass controls, reset and cancellation/reuse',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario litert-lm-web-text-history --model-path <existing-model.litertlm> --backend cpu',
    useWhen:
        'LiteRT-LM Web conversation serialization, runtime capability probe, ChatSession history or system prompts. Repeat with the affected model/backend; no other browser/backend or tool/media/template support is implied.',
  ),
  TestMatrixRow(
    id: 'litert-lm-web-thinking',
    tier: 'targeted',
    mode: 'local-only; Chrome WebGPU or WASM CPU',
    covers:
        'Default reasoning and enableThinking: false with the pinned LiteRT-LM Web runtime on a Qwen3 bundle whose template supports the switch',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario litert-lm-web-thinking --model-path <Qwen3-0.6B.litertlm> --backend gpu',
    useWhen:
        'Changing Web thinking configuration, the option-consumption probe, '
        'or the LiteRT-LM Web runtime pin.',
  ),
  TestMatrixRow(
    id: 'litert-lm-web-tool-calling',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Web manual tool calls from the runtime tool_calls, tool results used in the answer, matching pinned JS reference, no-tools control, cancellation/reuse and reset',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario litert-lm-web-tool-calling --model-path <existing-model.litertlm> --backend cpu',
    useWhen:
        'LiteRT-LM Web tool declarations, tool-call/result serialization, the preface.tools probe or tool-call parsing. Repeat with the affected model/backend; litert-lm-web-truncation covers automatic tool loops.',
  ),
  TestMatrixRow(
    id: 'litert-lm-web-truncation',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Web finish reason length at and below the maxTokens boundary and for a filled context, including a requested context above a fixed KV cache, matching pinned JS runtime token counts; stop above the boundary; automatic tool loop completed and truncated without running the tool',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario litert-lm-web-truncation --model-path <existing-model.litertlm> --backend cpu',
    useWhen:
        'LiteRT-LM Web generation-limit reporting, the token-count load probe, automatic tool loops or a @litert-lm/core pin change. Repeat with the affected model/backend.',
  ),
  TestMatrixRow(
    id: 'litert-lm-web-media',
    tier: 'targeted',
    mode: 'local-only; headed Chrome WebGPU',
    covers:
        'Encoded image, audio and mixed turns, media history, cancellation, '
        'decode-error reuse, disposal and typed load refusals',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario litert-lm-web-media --model-path <vision-model.litertlm> --backend gpu',
    useWhen:
        'LiteRT-LM WebGPU media admission or serialization changes. For audio, '
        'pass --audio-path with a WAV saying "The secret word is pineapple" '
        'and matching .mp3 and .flac siblings. Run --expect controls for '
        'text-only bundles, 0.18.0, 0.20.0 and CPU-only audio.',
  ),
  TestMatrixRow(
    id: 'litert-lm-web-speculative',
    tier: 'targeted',
    mode: 'local-only; headed Chrome WebGPU',
    covers:
        'Bundled MTP modes, pinned JS round counts, greedy repeats, '
        'cancellation/reuse, tool calls, token limits and typed load refusals',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario litert-lm-web-speculative --model-path <drafter-bearing-model.litertlm> --backend gpu',
    useWhen:
        'LiteRT-LM Web drafter admission, speculation settings, token-limit '
        'reporting or a Web runtime pin changes. Pass --expect with a refusal '
        'substring for an existing drafter-free bundle.',
  ),
  TestMatrixRow(
    id: 'litert-lm-json-schema',
    tier: 'high-risk',
    mode: 'local-only; native host CPU or GPU',
    covers:
        'Adversarial native JSON Schema enforcement, separate GBNF capability, nested/array/ref/pattern/Unicode contract, typed contract refusal, Gemma 4 thinking or Qwen3 thinking refusal, per-request reset, history/system, cancellation and a length cutoff inside a constrained string',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario litert-lm-json-schema --model-path <Qwen3-0.6B-or-gemma-4-E2B-it.litertlm> --backend cpu',
    useWhen:
        'Changing native schema constraints, the schema contract, provider admission or request transport. Run once per fixed model (Qwen3-0.6B, Gemma 4 E2B) and per qualified backend (cpu, gpu); no Web qualification.',
  ),
  TestMatrixRow(
    id: 'litert-lm-tool-constraints',
    tier: 'high-risk',
    mode: 'local-only; native host CPU or GPU',
    covers:
        'Probe-gated LiteRT-LM native tool-call constraints on Gemma 4 E2B (required enum with thinking on/off, auto plain text, required refusal for invalid tool and parameter names, fromJsonSchema refusal) and Qwen3-0.6B (capability false, auto unconstrained, required refusal)',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario litert-lm-tool-constraints --model-path <Qwen3-0.6B-or-gemma-4-E2B-it.litertlm> --backend cpu',
    useWhen:
        'Changing LiteRT-LM native tool-call constraint probing, v0.21.0-3+ runtime pins, supportsConstrainedToolCalling, or ToolChoice.required routing.',
  ),
  TestMatrixRow(
    id: 'litert-lm-chat-features-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'real .litertlm chat, stop and maxTokens length finish reasons, an '
        'automatic tool loop cut off at maxTokens, thinking channel '
        'reassembly (reported not_applicable with a reason when the bundle '
        'template always closes the think block, as for the Qwen3.5 int8 '
        'bundles), streaming tool calls, and optional byte-backed audio '
        'question answering with an exact expected answer',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'litert-lm-chat-features-smoke --model-path <model.litertlm> '
        '--backend auto --audio-path <audio.wav> '
        '--expect <expected-answer>',
    useWhen:
        'LiteRT-LM chat templates, finish reasons, thinking, tool calling, '
        'audio input, or ChatSession work. Omit --audio-path and --expect for the base '
        'chat-only smoke.',
  ),
  TestMatrixRow(
    id: 'chat-app-device-cache',
    tier: 'targeted',
    mode: 'local-only',
    covers: 'Flutter device model/mmproj download-cache-load flow',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-model-cache --device <macos|ios|android>',
    useWhen:
        'Chat app model lifecycle, cache, projector, or device UI changes.',
  ),
  TestMatrixRow(
    id: 'chat-app-litert-json-schema',
    tier: 'high-risk',
    mode: 'local-only; device',
    covers:
        'Native JSON Schema enforcement on a device: adversarial control, '
        'nested/array/ref/anyOf/pattern contract, typed contract refusal, '
        'Gemma 4 thinking or Qwen3 thinking refusal and a length cutoff '
        'inside a constrained string',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-litert-json-schema --device <android|ios|macos> '
        '--model-path <device-path-or-http-url> --backend cpu',
    useWhen:
        'Qualifying native schema output on Android or iOS, or changing the '
        'platform gate. Run per fixed model (Qwen3-0.6B, Gemma 4 E2B) and '
        'per backend (cpu, gpu).',
  ),
  TestMatrixRow(
    id: 'chat-app-litert-usage',
    tier: 'targeted',
    mode: 'local-only; device',
    covers:
        'LiteRT-LM native usage ABI with Gemma 4 E2B on CPU and GPU: '
        'exact counts, history prefill, output cap, cancellation before '
        'dispatch and after first text, and reset after each',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-litert-usage --device <android> '
        '--model-path <device-path-to-model.litertlm>',
    useWhen:
        'Changing native LiteRT-LM per-request usage or qualifying a pin. '
        'Confirm OpenCL in the native log. getBackendName() reports only '
        'the selected backend.',
  ),
  TestMatrixRow(
    id: 'chat-app-litert-reload-memory',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'LiteRT-LM engine create/generate/delete loops on CPU and GPU with '
        'per-step process memory, including dumpsys graphics memory under '
        'Android instrumentation',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-litert-reload-memory --device <macos|android>',
    useWhen:
        'LiteRT-LM runtime pin, engine lifecycle or Android GPU memory '
        'changes. Downloads the locked model unless --model-path names a '
        'copy on the target device. Graphics memory needs the Test Lab '
        'arguments at '
        'https://github.com/leehack/llamadart/blob/main/doc/chat_app_native_qualification.md'
        '#litert-lm-reload-memory',
  ),
  TestMatrixRow(
    id: 'chat-app-litert-read-only-bundle',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'LiteRT-LM bundle in a mode-555 directory on a device with no cache '
        'directory configured: named with and without .litertlm it must '
        'generate on CPU and GPU, and nothing may be written to the '
        'directory or beside the original model file',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-litert-read-only-bundle --device <macos|ios|android>',
    useWhen:
        'LiteRT-LM runtime pin, cache directory defaults, the read-only '
        'directory probe or the .litertlm link for bundles named without '
        'that extension change. Downloads '
        'the locked model unless --model-path names a copy on the target '
        'device. macOS and Android default to a temp cache directory, so '
        'of the POSIX targets only iOS and Linux run uncached through the '
        'public API; '
        'see the Test Lab build at '
        'https://github.com/leehack/llamadart/blob/main/doc/chat_app_native_qualification.md'
        '#litert-lm-bundle-in-a-read-only-directory',
  ),
  TestMatrixRow(
    id: 'chat-app-text-image-coexistence',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'llama.cpp text generation and stable_diffusion image generation in '
        'one process on a device: a greedy seeded chat reply before the '
        'image runtime is used must be repeated exactly with the image '
        'engine loaded, and a seeded 512x512 SDXS image must be repeated '
        'byte for byte with the text engine still loaded; resident memory '
        'is logged per step',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-text-image-coexistence --device <macos|android|ios>',
    useWhen:
        'llama.cpp or stable_diffusion runtime pin, native bundle packaging, '
        'or image engine load and memory check changes (#779). Downloads '
        'the locked chat-gguf-cpu model and SDXS (1.2 GB together); the '
        'Test Lab build is documented at '
        'https://github.com/leehack/llamadart/blob/main/doc/chat_app_native_qualification.md'
        '#llamacpp-text-and-stable_diffusion-images-in-one-process',
  ),
  TestMatrixRow(
    id: 'chat-app-image-settings-comparison',
    tier: 'targeted',
    mode: 'local-only; Firebase through the image-settings-* profiles',
    covers:
        'the automatic image attention and VAE settings against '
        'flashAttention: false and vaeDirectConvolution: false (and the '
        'VAE setting alone for the full SD-Turbo VAE) for SDXS and SD-Turbo '
        'with and without TAESD, in one process at seed 42 and 512x512: warm '
        'time '
        'per image, sampling and decode split, per-load peak memory, '
        'backend and image hash per arm, with a verified receipt',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-image-settings-comparison --device <macos|android|ios>; '
        'on Firebase build --profile image-settings-cpu and '
        'image-settings-cpu-vae (android), or image-settings-metal, '
        'image-settings-metal-taesd and image-settings-metal-vae (ios), then '
        'plan, run and collect',
    useWhen:
        'Changing the automatic flashAttention or vaeDirectConvolution '
        'defaults, the stable_diffusion runtime pin, or re-measuring them on '
        'a device (#805). Downloads SDXS, SD-Turbo and TAESD (2.7 GB); see '
        'doc/cross_platform_validation.md.',
  ),
  TestMatrixRow(
    id: 'chat-app-micro-batch-sweep',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'llama.cpp history, long-history and grammar-constrained tool '
        'prompts at the default micro-batch and at explicit sizes in one '
        'process on a device, with a flushed verdict per attempt, the '
        'Android Vulkan prompt cap state (capped, not capped, or capped '
        'without a Vulkan device), the Vulkan device name, API version and '
        'subgroup size, and a typed load refusal recorded; the default size '
        'must answer correctly, explicit sizes are controls',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-micro-batch-sweep --device <macos|android>',
    useWhen:
        'llama.cpp native pin, Android Vulkan prompt cap, Vulkan device '
        'facts or the Vulkan 1.2 load refusal changes. Downloads the locked '
        'chat-gguf-vulkan model unless --model-path names a copy on the '
        'target device. Only an Android Vulkan device exercises the cap; '
        'see the Test Lab arguments at '
        'https://github.com/leehack/llamadart/blob/main/doc/chat_app_native_qualification.md'
        '#micro-batch-sweep-and-the-android-vulkan-prompt-cap',
  ),
  TestMatrixRow(
    id: 'chat-app-macos-quit',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Flutter macOS quit of debug and release builds with a llama.cpp '
        'model and optionally an image model and a decision head loaded on '
        'Metal and nothing disposed: Quit Apple event, the Quit menu action, '
        'last-window close and exitApplication (required and cancelable), '
        'plus a hot restart then quit; exit status 0 and no crash report, '
        'with a model nothing frees aborting each path; not the Cmd-Q '
        'keystroke and not a quit during a load or a generation',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-macos-quit --model-path <chat.gguf>',
    useWhen:
        'Isolate shutdown releases, llama.cpp or stable_diffusion exit '
        'teardown, a Flutter pin bump, or app-exit guidance changes. Needs '
        'a Mac whose GPU loads the model.',
  ),
  TestMatrixRow(
    id: 'chat-app-flutter-active-shutdown',
    tier: 'platform',
    mode: 'local-only',
    covers:
        'Flutter native-call shutdown plus awaiting high-level startup/disposal, '
        'native call completion, ordinary C host callbacks and buffered output',
    command:
        'FLUTTER_SHUTDOWN_HEADERS=<extracted-native-headers> dart run '
        'tool/testing/run_local_e2e.dart --scenario '
        'chat-app-flutter-active-shutdown --model-path <chat.gguf>',
    useWhen:
        'Host shutdown, native worker lifecycle, exit teardown or Flutter pin changes.',
  ),
  TestMatrixRow(
    id: 'chat-app-flutter-image-shutdown',
    tier: 'platform',
    mode: 'local-only',
    covers:
        'Actual Flutter engine shutdown after pending image loading or active sampling, '
        'native call completion, ordinary C host callbacks and buffered output',
    command:
        'FLUTTER_SHUTDOWN_HEADERS=<extracted-native-headers> dart run '
        'tool/testing/run_local_e2e.dart --scenario '
        'chat-app-flutter-image-shutdown --model-path <image.gguf>',
    useWhen:
        'Image worker shutdown, stable-diffusion runtime or Flutter host changes.',
  ),
  TestMatrixRow(
    id: 'web-production-artifact-smoke',
    tier: 'targeted',
    mode: 'CI + local',
    covers:
        'one production-root build tested by mock and real worker/GGUF smokes',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario chat-app-web-production-smoke',
    useWhen:
        'Web build, CI artifact promotion or static deployment changes. Requires the cached stories15M model or --model-url.',
  ),
  TestMatrixRow(
    id: 'web-mock-chat-smoke',
    tier: 'targeted',
    mode: 'CI + local',
    covers: 'built Flutter web chat app with deterministic mock bridge',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-web-mock-smoke',
    useWhen:
        'Web chat app UI, prompt wiring, settings, or bridge integration changes.',
  ),
  TestMatrixRow(
    id: 'web-real-model-smoke',
    tier: 'targeted',
    mode: 'CI + local',
    covers:
        'built Flutter web chat app with real worker/WASM and GGUF model URL',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-web-real-model-smoke --model-url <model-url> '
        '--allow-any-response',
    useWhen:
        'Web chat app, web model loading, or WebGPU bridge runtime changes.',
  ),
  TestMatrixRow(
    id: 'web-real-model-smoke-safari',
    tier: 'targeted',
    mode: 'local-only, macOS Safari',
    covers:
        'built Flutter web chat app with a real GGUF in Safari through '
        'safaridriver, served cross-origin isolated (require-corp); plain '
        'chat, CPU Wasm or WebGPU (--backend webgpu requests 99 layers and '
        'requires isGpuActive(); models llamadart caps, such as Qwen3.5-0.8B at '
        '2 layers, are partial offload); needs an '
        'unlocked screen and Allow Remote Automation; no tool, speech or '
        'mmproj coverage',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-web-real-model-smoke --browser safari --model-url '
        '<model-url> [--backend webgpu]',
    useWhen:
        'Safari support claims, WebGPU bridge pin or web model loading '
        'changes. Run CPU and WebGPU separately and record the Safari version.',
  ),
  TestMatrixRow(
    id: 'web-real-model-smoke-firefox',
    tier: 'targeted',
    mode: 'local-only, Firefox',
    covers:
        'built Flutter web chat app with a real GGUF in Firefox through '
        'geckodriver (binary from FIREFOX_EXECUTABLE), served cross-origin '
        'isolated (require-corp); plain chat, CPU Wasm or WebGPU '
        '(--backend webgpu requests 99 layers and requires isGpuActive()); no '
        'tool, speech or mmproj coverage. Qwen3.5-0.8B Q4_K_M: CPU passed '
        'in Firefox 160 with bridge 0.1.85; WebGPU passed in Firefox 162.0.1 '
        'on Apple M4 Max with bridge 0.1.111 and the two-layer GPU cap.',
    command:
        'FIREFOX_EXECUTABLE=<firefox> dart run tool/testing/run_local_e2e.dart '
        '--scenario chat-app-web-real-model-smoke --browser firefox '
        '--model-url <model-url> [--backend webgpu]',
    useWhen:
        'Firefox support claims, WebGPU bridge pin or web model loading '
        'changes. geckodriver must be on PATH or in GECKODRIVER.',
  ),
  TestMatrixRow(
    id: 'web-tool-penalty-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'built Flutter web chat app weather chat on a tool-capable GGUF: the '
        'app calls getWeather for Paris, the tool result reaches the model '
        'and the final reply names it, ToolChoice.auto sends an eager grammar '
        'with no triggers and no penaltyPromptTokens option; a missing tool call fails',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-web-tool-penalty-smoke --model-url <tool-capable-gguf-url>',
    useWhen:
        'Web penalty, tool-call grammar, or bridge completion option changes. '
        'Use Qwen3.5-0.8B.',
  ),
  TestMatrixRow(
    id: 'web-speech-to-text-smoke',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'published WebGPU bridge, public typed STT API, Qwen3-ASR catalog, '
        'browser-selected WAV, MP3 or FLAC transcription, fake-device '
        'microphone transcription for a WAV scored by word error rate '
        '(at most 0.1, ignoring case and punctuation) against the expected '
        'transcript, rendered transcripts, and on the WebGPU and mem64 '
        'variants the bridge-reported isGpuActive() and core variant',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-web-speech-to-text-smoke '
        '--audio-path <speech.wav|.mp3|.flac> '
        '--expect <full-transcript>; add -webgpu-smoke, -mem64-smoke or '
        '-webgpu-mem64-smoke to the scenario name for the WebGPU, wasm64 or '
        'combined runtime',
    useWhen:
        'Web bridge pins, prompt speech capability gating, Qwen3-ASR Web, '
        'WebGPU or mem64 core selection, or browser transcription UI changes.',
  ),
  TestMatrixRow(
    id: 'web-microphone-lifecycle',
    tier: 'targeted',
    mode: 'local-only',
    covers:
        'Web chat-app microphone recorder failure paths in Chromium: denied '
        'permission, discard, a too-short take and a track the browser ends '
        'mid-capture (warning plus a transcript of the partial take); each '
        'must show its message and leave no live track, open AudioContext '
        'or unrevoked recording blob',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-web-microphone-lifecycle --audio-path <speech.wav> '
        '--expect <full-transcript>',
    useWhen:
        'Chat-app Web recording service, the record package, microphone '
        'permission or interruption handling changes.',
  ),
  TestMatrixRow(
    id: 'chat-app-web-microphone-device-smoke',
    tier: 'targeted',
    mode: 'manual/device',
    covers:
        'real microphone hardware in desktop Chrome: clear-speech '
        'transcription, input unplugged or Bluetooth disconnected mid-take, '
        'permission revoked from the site settings mid-take, a blocked '
        'permission, and microphone release in the browser tab indicator',
    command:
        'Serve a built example/chat_app with '
        'tool/testing/serve_static_with_headers.dart, load Qwen3-ASR with its '
        'projector in Chrome, then: (1) Record, read a full sentence aloud, '
        'Stop & transcribe, and compare the transcript; (2) Record, unplug '
        'or disconnect the microphone after a few seconds, expect the '
        'interruption warning and a transcript of the audio so far; (3) '
        'Record, revoke microphone access from the site settings, expect the '
        'same; (4) Block the permission, press Record, expect the denial '
        'message; (5) after each, confirm the tab no longer shows the '
        'recording indicator. Record browser version, OS, input device, '
        'WebGPU/CPU backend, transcript and each result.',
    useWhen:
        'Web microphone capture, record package bumps, or browser '
        'interruption handling changes that need real-hardware evidence.',
  ),
  TestMatrixRow(
    id: 'gemma4-webgpu-mem64',
    tier: 'targeted',
    mode: 'local-only',
    covers: 'Gemma 4 E2B GGUF through web llama.cpp mem64 core',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-web-gemma4-webgpu-smoke',
    useWhen: 'Large WebGPU models, mem64 selection, or Gemma 4 web GGUF work.',
  ),
  TestMatrixRow(
    id: 'gemma4-litert-web',
    tier: 'targeted',
    mode: 'local-only',
    covers: 'Gemma 4 web .litertlm through LiteRT-LM JS backend',
    command:
        'dart run tool/testing/run_local_e2e.dart --scenario '
        'chat-app-web-litert-gemma4-smoke',
    useWhen: 'LiteRT-LM web backend, web chat app, or Gemma 4 web bundle work.',
  ),
  TestMatrixRow(
    id: 'linux-x64-ci-runtime',
    tier: 'platform',
    mode: 'CI + local',
    covers:
        'Linux x64 root VM tests, real GGUF prompt reuse, LiteRT-LM native '
        'library smoke, and opportunistic LiteRT-LM CPU engine smoke',
    command:
        'CI jobs "Test Linux & Web (with Coverage)", '
        '"Linux Package and Runtime Checks" (prompt reuse parity), and '
        '"LiteRT-LM Smoke / Native smoke (ubuntu-latest)".',
    useWhen: 'Any native runtime or release change affecting Linux x64.',
  ),
  TestMatrixRow(
    id: 'linux-arm64-runtime-smoke',
    tier: 'platform',
    mode: 'local/self-hosted',
    covers: 'Linux arm64 native hook bundle plus llama.cpp/LiteRT-LM runtime',
    command:
        'On a Linux arm64 host: dart test -p vm -j 1 --exclude-tags '
        'local-only; dart run tool/gguf_chat_features_smoke.dart '
        '<model.gguf> cpu; dart run tool/litert_lm_engine_smoke.dart '
        '<model.litertlm> cpu',
    useWhen: 'Linux arm64 bundle, release, or runtime changes.',
  ),
  TestMatrixRow(
    id: 'windows-x64-ci-runtime',
    tier: 'platform',
    mode: 'CI + local',
    covers:
        'Windows x64 host VM tests, hook bundle validation, LiteRT-LM native '
        'library smoke, and opportunistic LiteRT-LM CPU engine smoke',
    command:
        'CI jobs "Test Native (windows-tooling, <shard>/<shards>)", '
        '"Test Native (windows-runtime, <shard>/<shards>)" and '
        '"LiteRT-LM Smoke / Native smoke (windows-latest)".',
    useWhen: 'Any native runtime or release change affecting Windows x64.',
  ),
  TestMatrixRow(
    id: 'windows-arm64-hook-coverage',
    tier: 'platform',
    mode: 'hook-only + manual/runtime',
    covers:
        'Windows arm64 bundle selection; runtime smoke requires Windows arm64 hardware',
    command:
        'dart test -p vm -j 1 test/unit/hook --exclude-tags local-only; '
        'for runtime proof, run the GGUF local smoke on Windows arm64 hardware.',
    useWhen: 'Windows arm64 bundle, hook, or release changes.',
  ),
  TestMatrixRow(
    id: 'macos-arm64-runtime-smoke',
    tier: 'platform',
    mode: 'local/device',
    covers: 'macOS arm64 llama.cpp CPU/Metal and LiteRT-LM CPU/GPU runtime',
    command:
        'On Apple Silicon: dart test -p vm -j 1 --exclude-tags local-only; '
        'dart run tool/gguf_chat_features_smoke.dart <model.gguf> metal; '
        'dart run tool/litert_lm_chat_features_smoke.dart '
        '<model.litertlm> gpu',
    useWhen: 'Apple Metal, macOS runtime, LiteRT-LM GPU, or release changes.',
  ),
  TestMatrixRow(
    id: 'macos-x64-runtime-smoke',
    tier: 'platform',
    mode: 'local/device',
    covers:
        'macOS x64 llama.cpp CPU/Metal runtime; LiteRT-LM has no x64 runtime '
        'and must throw LlamaUnsupportedException',
    command:
        'On Intel macOS or under Rosetta: dart test -p vm -j 1 '
        '--exclude-tags local-only; '
        'dart run tool/gguf_chat_features_smoke.dart <model.gguf> metal; '
        'launch a universal Flutter macOS build with arch -x86_64 and select '
        'LiteRT-LM',
    useWhen: 'macOS x64 native runtime, bundle, or release changes.',
  ),
  TestMatrixRow(
    id: 'ios-arm64-device-smoke',
    tier: 'platform',
    mode: 'manual/device',
    covers: 'iOS arm64 device bundle, app launch, model load, first tokens',
    command:
        'Run example/chat_app on an iOS device, load a known small model, '
        'generate a short deterministic response, and record device/iOS/model.',
    useWhen: 'iOS runtime, bundle, framework staging, or release changes.',
  ),
  TestMatrixRow(
    id: 'ios-simulator-smoke',
    tier: 'platform',
    mode: 'manual/simulator',
    covers:
        'iOS arm64 and x86_64 simulator bundle/framework staging; LiteRT-LM '
        'is arm64-only',
    command:
        'Run example/chat_app on available iOS simulators; record the '
        'architecture, model, backend, and whether model load/generation '
        'passed. LiteRT-LM runs only on arm64 Simulator.',
    useWhen: 'iOS simulator hook, framework staging, or release changes.',
  ),
  TestMatrixRow(
    id: 'android-arm64-device-smoke',
    tier: 'platform',
    mode: 'manual/device',
    covers:
        'Android arm64 app build/install, CPU model load, and token generation',
    command:
        'cd example/chat_app && flutter test integration_test/smoke_test.dart '
        '-d <serial> --dart-define=LLAMADART_GGUF_BACKEND=cpu',
    useWhen:
        'Android arm64 runtime selection, CPU variants, native bundle changes, '
        'or release candidates.',
  ),
  TestMatrixRow(
    id: 'android-x64-emulator-smoke',
    tier: 'platform',
    mode: 'manual/emulator',
    covers: 'Android x64 emulator bundle, app launch, model load/generate',
    command:
        'Run example/chat_app on an Android x64 emulator and record emulator '
        'image, model, backend, and generation result.',
    useWhen: 'Android x64 bundle, hook, or emulator-targeted changes.',
  ),
  TestMatrixRow(
    id: 'web-chrome-runtime-smoke',
    tier: 'platform',
    mode: 'CI + local',
    covers: 'Chrome browser-safe tests plus local WebGPU/LiteRT-LM web smokes',
    command:
        'dart test -p chrome --exclude-tags local-only; choose relevant web '
        'rows: web-mock-chat-smoke, web-real-model-smoke, '
        'gemma4-webgpu-mem64, or gemma4-litert-web.',
    useWhen: 'Web backend, browser interop, WebGPU, or LiteRT-LM web changes.',
  ),
  TestMatrixRow(
    id: 'android-release-device-pool',
    tier: 'release',
    mode: 'manual/device',
    covers:
        'Android old/modern arm64 app launch, manual runtime load/generate, '
        'CPU profiles, crash signatures',
    command:
        'Run the full/compact consumer release smoke on old and modern arm64 '
        'devices; see packages/llamadart_validation/native/android_qualification/README.md.',
    useWhen:
        'Android runtime selection, CPU variants, release candidates, or '
        'native bundle changes affecting Android.',
  ),
  TestMatrixRow(
    id: 'release-companion-pub-gate',
    tier: 'release',
    mode: 'manual/release',
    covers:
        'Flutter Apple SPM companion package pub.dev availability and core '
        'constraints around the post-merge core tag',
    command:
        'Before merging the release-prep PR, verify each referenced companion '
        'version with '
        'https://pub.dev/api/packages/<package>/versions/<version>. If a '
        'changed version is missing, keep the PR scoped to release prep; after '
        'merge, release_on_prep_merge.yml pushes the core release tag, waits '
        'for it on pub.dev, then pushes the missing companion tag, waits for '
        'publish_companion_pubdev.yml, and verifies pub.dev.',
    useWhen:
        'Any release that changes companion packages or documents companion '
        'package versions.',
  ),
  TestMatrixRow(
    id: 'release-representative-smokes',
    tier: 'release',
    mode: 'manual/local',
    covers: 'representative examples before publishing a package release',
    command: 'Follow website/docs/maintainers/release-workflow.md.',
    useWhen: 'Before publishing a release.',
  ),
];

String formatTestMatrix({String tier = 'all'}) {
  final rows = _filterRows(tier);
  final buffer = StringBuffer()
    ..writeln('| ID | Tier | Mode | Covers | Use when | Command |')
    ..writeln('| --- | --- | --- | --- | --- | --- |');
  for (final row in rows) {
    buffer.writeln(
      '| ${_cell(row.id)} | ${_cell(row.tier)} | ${_cell(row.mode)} | '
      '${_cell(row.covers)} | ${_cell(row.useWhen)} | '
      '`${_cell(row.command)}` |',
    );
  }
  return buffer.toString();
}

String formatPrEvidenceTemplate({String tier = 'all'}) {
  final rows = _filterRows(tier);
  final buffer = StringBuffer()
    ..writeln(
      '| Matrix row | Scope covered | Platform / model / backend | Result | Evidence / notes |',
    )
    ..writeln('| --- | --- | --- | --- | --- |');
  for (final row in rows) {
    buffer.writeln(
      '| `${_cell(row.id)}` | ${_cell(row.covers)} |  | PASS / FAIL / N/A |  |',
    );
  }
  return buffer.toString();
}

List<TestMatrixRow> _filterRows(String tier) {
  final normalized = tier.trim().toLowerCase();
  if (normalized == 'all') {
    return testMatrixRows;
  }
  final rows = testMatrixRows
      .where((row) => row.tier == normalized)
      .toList(growable: false);
  if (rows.isEmpty) {
    throw ArgumentError.value(
      tier,
      'tier',
      'Expected all, essential, targeted, high-risk, platform, or release.',
    );
  }
  return rows;
}

String _cell(String value) => value.replaceAll('|', r'\|');

String _usage() {
  return '''Usage: dart run tool/testing/test_matrix.dart [options]

Options:
  --list                 Print the canonical test matrix (default).
  --pr-template          Print a PR evidence table.
  --tier <tier>          Filter by all, essential, targeted, high-risk, platform, or release.
  -h, --help             Show this help.
''';
}

void main(List<String> args) {
  var list = true;
  var prTemplate = false;
  var tier = 'all';

  try {
    for (var index = 0; index < args.length; index++) {
      final arg = args[index];
      switch (arg) {
        case '--list':
          list = true;
          prTemplate = false;
        case '--pr-template':
          prTemplate = true;
          list = false;
        case '--tier':
          index++;
          if (index >= args.length) {
            throw ArgumentError('Missing value for --tier');
          }
          tier = args[index];
        case '--help' || '-h':
          stdout.write(_usage());
          return;
        default:
          throw ArgumentError('Unknown option: $arg');
      }
    }

    if (prTemplate) {
      stdout.write(formatPrEvidenceTemplate(tier: tier));
    } else if (list) {
      stdout.write(formatTestMatrix(tier: tier));
    }
  } on Object catch (error) {
    stderr.writeln(error);
    stderr.write(_usage());
    exitCode = 64;
  }
}
