---
name: llamadart-web
description: >-
  Use when running llamadart in a browser or Flutter Web app: adding and
  pinning the WebGPU bridge assets in web/index.html (dart run
  llamadart:web_setup), setting COOP/COEP
  cross-origin isolation headers, loading GGUF models by URL with WebGPU or
  WebAssembly CPU fallback, sizing models for memory64, browser model caching,
  running .litertlm models through @litert-lm/core, or gating web features on
  capability probes and bridge asset versions.
---

# llamadart on the web

On the web, GGUF models run through an app-loaded JavaScript bridge that wraps
llama.cpp (WebGPU, or WebAssembly CPU), and `.litertlm` models run through
`@litert-lm/core`. The web runtime is experimental. Loading and chat basics are
in the llamadart-getting-started and llamadart-chat-streaming skills.

## Check browser setup

Call `collectLlamaWebSetupReport()` on the affected page after bridge bootstrap
settles. A missing bridge global is expected before an app's lazy
`bridgeScriptUrl` loader runs.
The report lists browser observations and setup status for llama.cpp, LiteRT-LM
Web and the image bridge. Storage quota is bucketed, and URL values are private.
The Wasm and scratch blob worker probes can trigger CSP violations. An adapter request that
times out is reported as `adapter: error`. Use `jsonEncode` with
`toJson()` for schema 1. `loadedVersion` reads the bridge's static `version`
(`unknown` for a bridge older than `v0.1.97+` or a malformed value); compare it with
`expectedReleaseTag` to spot a stale deployment. Memory mode is unknown.
`OK` covers observed prerequisites. Core startup, served files and models remain unchecked.

```dart
import 'package:llamadart/llamadart.dart';

Future<void> printBrowserSetupReport() async {
  final LlamaWebSetupReport report = await collectLlamaWebSetupReport();
  print(report.toText());
}
```

## Guidelines

- Catch `LlamaArgumentException` for WebGPU request argument rejections,
  `LlamaUnsupportedException` for unavailable capabilities, and
  `LlamaInferenceException` for runtime inference failures. `scoreNextToken`
  vocabulary and int32 bounds retain `RangeError`; LoRA fetch failures remain
  `LlamaModelException`.

- Run `dart run llamadart:web_setup` from the app root: it downloads the
  bridge assets the installed llamadart pins into `web/webgpu_bridge/`,
  verifies each against the pinned release manifest, and adds a marked
  bootstrap block to `web/index.html`. Rerun it after upgrading llamadart;
  `--check` verifies without network access of its own (exit `1` lists
  problems; `dart run` may still run native build hooks that download on a
  cold pub cache) and `--no-index-html` leaves the page alone. `--image`
  also vendors and verifies the opt-in image generation files (about 47 MB,
  npm route only; `ImageGenerationEngine` uses them, with cross-origin
  isolation) and adds their URLs to the bootstrap; a plain rerun and `--check` detect an
  image bootstrap by themselves and keep it. Do not hand-edit the generated block. When switching from a hand-written loader,
  remove it first: the tool refuses a page that already imports
  `llama_webgpu_bridge.js` or assigns `LlamaWebGpuBridge` outside its block.
- llamadart never injects the bridge. Load it in `web/index.html` before
  `flutter_bootstrap.js` (or your compiled script) and assign
  `window.LlamaWebGpuBridge`. At model load llamadart waits up to 12 seconds
  for it, stopping early if `window.__llamadartBridgeLoadError` is set, then
  throws `LlamaUnsupportedException` with `Web bridge is unavailable...`.
- Serve the bridge assets from the app origin (for example
  `web/webgpu_bridge/`), pinned to one tag of
  `leehack/llama-web-bridge-assets`. A cross-origin isolated page cannot start
  the core's worker threads from a CDN URL, so hosted builds must ship the
  core `.js`/`.wasm` files locally even if the bridge module comes from a CDN.
  Do not track a moving tag in production.
- Set `window.__llamadartBridgeCoreModuleUrlMem64` to the local
  `llama_webgpu_core_mem64.js`; without it only the 32-bit core (4 GiB address
  space, shared with the KV cache) loads.
  Assets v0.1.81+ improve large known-size wasm32 model writes, but do not
  increase that address space. Continue to select memory64 for larger models.
- Serve from a secure context (`https://`, `http://localhost` or
  `http://127.0.0.1`) and send `Cross-Origin-Opener-Policy: same-origin` with
  `Cross-Origin-Embedder-Policy: require-corp` (`credentialless` isolates only
  in Chromium-based browsers). When threads are unavailable (no cross-origin
  isolation and no usable `SharedArrayBuffer`), GGUF loads automatically use the
  single-thread core with matching v0.1.93+ assets from
  `dart run llamadart:web_setup`. The first automatic selection warns once
  about lower performance. Before the first GGUF load, set
  `window.__llamadartBridgeAllowSingleThreadCore = true` to skip the warning or
  `false` to require the threaded core. Missing or old assets and explicit
  opt-out when threads are unavailable raise `LlamaUnsupportedException`.
  For custom hosting, configure
  `__llamadartBridgeCoreModuleUrlSt` / `__llamadartBridgeWasmUrlSt` and
  `__llamadartBridgeCoreModuleUrlMem64St` / `__llamadartBridgeWasmUrlMem64St`.
  The bridge checks and initializes the core before model loading.
  Verify `core_preflight_threading:single-thread` in
  `llamadart.webgpu.runtime_notes`. A single-thread core runs streamed model
  staging and rejects forced fetch-backed loading. It can offload GPU layers
  when the adapter supports WebGPU.
- When the host controls `index.html` (for example preview.dartpad.dev), set
  absolute single-thread core, Wasm, and worker URLs in Dart before the first
  load. With llamadart 0.20.7 or newer the bridge can select the single-thread
  core automatically using those URLs. Import the pinned CDN bridge with
  `dart:js_interop` and assign its constructor to
  `globalThis.LlamaWebGpuBridge`. See the
  [DartPad GGUF example](https://github.com/leehack/llamadart/tree/main/example/dartpad_gguf).
- Treat WebGPU as a runtime capability. A supported browser (Chrome/Edge 128+,
  Firefox 129+, Safari 17.4+) can still lack an adapter, features or memory.
  Prove a first load with a small quantized GGUF, `contextSize: 2048` or less
  and `gpuLayers: 0`, then raise GPU offload.
- `device: ComputeDevice.gpu` requires a WebGPU adapter and active GPU layers
  after load; with assets `v0.1.85+` the error names the bridge's
  `gpu_unavailable:*` reason (for example `adapter_missing_shader_f16`: Chrome
  on Linux with NVIDIA needs driver 615.71 or newer). The bridge ignores negative `mainGpu` values, including with
  `splitMode: ModelSplitMode.none`; use `device: ComputeDevice.cpu` to select
  WebAssembly CPU execution.
- Expect automatic fallback: a failed GPU load retries on CPU, then at smaller
  context sizes, then on the other core (wasm32/wasm64) for memory-pressure
  failures. Safari with assets that lack the adaptive GPU probe is forced to
  CPU. Log `engine.getBackendName()` after load; do not assume GPU ran.
- With bridge assets v0.1.102+, a CPU projector load that overflows the Web
  worker stack throws `LlamaUnsupportedException`. This was seen on iOS 18.3.2
  WebKit. Use a compatible browser or native build for media, or load without a
  projector for text-only use.
- For browser-held GGUF files, use `WebModelSource.file(blobOrHandle)` for
  a Blob, File or FileSystemFileHandle, or `WebModelSource.shards(files)` for
  a target split in zero-based GGUF order. It plugs into `LlamaModel`,
  `LlamaModel.projector`, `loadMultimodalProjectorSource`, and
  `SpeculativeDecodingConfig.draftModel`. Install matching v0.1.106+
  bridge assets and expect `LlamaUnsupportedException` if the selected
  runtime lacks the appropriate probe. Keep the sources readable and
  unchanged until unload, and close any OPFS writers before load.
  Include `ModelSourceKind.webFile` in exhaustive switches on `ModelSource.kind`.
- `SpeculativeDecodingConfig.draftDflash` also runs a DFlash2 draft with bridge
  assets v0.1.117+; older assets and LiliCorr drafts throw
  `LlamaUnsupportedException`. It was slower than no drafting on CPU and WebGPU
  in our tests, so measure before enabling it. With v0.1.117+ assets, diffusion
  language models (LLaDA, Dream) refuse text generation and scoring but still
  embed.
- The runtime fetches model, projector, draft, LoRA and n-gram URLs. Use
  `ModelSource.parse('https://...')` for a remote model or projector; a
  `ModelSource.path` for one is a URL relative to the document, or a `blob:`
  URL. For streamed GGUF loads, pass
  `ModelLoadOptions(cancelToken: token)` to `LlamaEngine.load` or `setModel`.
  The cancelled load throws `LlamaStateException` and the engine can be
  reused after it settles. Disposal also aborts staging. Opt-in WasmFS transfers
  stop in a bridge-owned worker with matching bridge and threaded core assets
  v0.1.99+. Bridge assets v0.1.101+ detect an older core at cancellation. An
  application-owned worker cannot interrupt a transfer in flight because
  llamadart does not forward the bridge's cancel handle. LiteRT-LM Web
  rejects cancel tokens. Native download options (bearer tokens or headers,
  `sha256`, `cacheDirectory`, `resume: false`, or a cache policy other than
  `preferCached`) throw `LlamaUnsupportedException`. `onProgress`
  reports only the model's fetch; with a projector that fetch fills the first
  half, and progress reaches 1 once the projector has loaded. The model URL must be fetchable from the page (CORS).
- Models are cached in browser Cache Storage keyed by URL, subject to quota and
  private-mode policy. URLs with userinfo, a fragment, or credential-like query
  keys (`token`, `sig`, `key`, `X-Amz-*`, ...) are loaded without a persistent
  cache entry. Projector loads do not use the model cache.
- Pass `ModelParams.modelBytesHint` (web-only) as the total GGUF size in bytes
  across all shards. At 2 GiB or more llamadart picks the memory64 core up
  front. `preferMemory64: true`/`false` forces the choice.
  Both are GGUF-on-Web only: native and LiteRT-LM loads throw
  `LlamaUnsupportedException` when either is set, so set them only under
  `kIsWeb` for a GGUF model.
- On Web llama.cpp, omit `ModelParams.jsBackedModelStaging` to use staging
  on Chromium with a confirmed memory64 core (v0.1.93+ assets and a positive
  `modelBytesHint` up to 4 GiB). On a confirmed wasm32 single-thread core,
  hints above 960 MiB through 3.75 GiB use staging with capable assets.
  Larger total hints on that core fail before download. Sharding can reduce
  per-file or tensor allocations, and the 3.75 GiB check still applies to the
  total hint. If `preferMemory64` is `false`, unset it or set it to `true` on
  a browser with memory64, or choose a smaller GGUF. Other loads follow the
  bridge policy, including staging on supported WebKit cores. Set
  `true` to require it with matching v0.1.92+ assets or `false` to opt out.
  Staging reduces Wasm memory pressure by holding downloads in JavaScript
  memory during load. Account for both heaps. Explicit opt-in excludes
  fetch-backed loading. Native llama.cpp and LiteRT-LM reject either value.
- Gate optional features on probes, not on the browser or the asset tag
  (the tag floors below are for diagnosing old assets only):
  - `await engine.capabilities` for `supportsPresencePenalty`,
    `supportsMinP`, `supportsThinkingBudget` and
    `speculativeDecodingStrategies` (WebGPU rejects
    `SpeculativeDecodingConfig.draftMicroBatchSize`), and for what
    LiteRT-LM web lacks: `supportsPenalty` and `supportsGrammar` are false
    there, and `supportsMultiTurnChat` and `supportsToolCalling` are false
    unless `withTextHistory()` is used and the loaded runtime supports them. Unreported
    controls throw `LlamaUnsupportedException`; `engine.runtime` names the
    runtime, so never sniff the `.litertlm` extension after loading.
  - Check `supportsIgnoreEos` before requesting
    `GenerationParams(ignoreEos: true)`. Bridge assets v0.1.97+ can report
    `ignoreEos` on the loaded core in direct and worker mode. A missing flag
    or a nonempty grammar throws `LlamaUnsupportedException`. LiteRT-LM
    Web rejects it.
  - Check `samplerControls` after loading. Bridge assets v0.1.104+ can report
    `SamplerControl.typicalP`, `topNSigma`, `xtc`, `dynamicTemperature`,
    `mirostat`, `dry` and `logitBias`. Dynamic temperature excludes a grammar,
    thinking budget, `ignoreEos` and token bans. Negative-infinity logit biases also
    exclude a grammar and thinking budget.
  - A `ThinkingBudget` with an eager `think-body` or `seed-thought` root needs
    assets that report `thinkingBudgetPauseGrammar`. This includes Granite
    required calls with a forced-open thought. Ling 3 required calls and all
    lazy grammars pause until the thought ends. Older assets reject the
    kept-applied combination with `LlamaUnsupportedException`.
  - K2 Horizon budgets use the tags for the prompt's reasoning effort. A
    default budget can end at `<ifm|tool_calls>` for K2 Horizon or
    `<tool_call>` for Ling 3 and replay it into the paused tool grammar.
    K2 Horizon required-call and response grammars stay active through the
    thought and use only the closers. Ling 3 response schemas and explicit
    `endTag` also use one end. Multiple ends require assets with
    `thinkingBudgetMultiEnd`; older assets throw `LlamaUnsupportedException`.
  - `engine.supportsNextTokenScoring` and
    `engine.supportsStatePersistence`.
    For reloads, gate on `engine.supportsStateBytesPersistence` and use
    `stateSaveBytes` / `stateLoadBytes` with app-owned storage. Call when idle.
    A save waits for text generation and captures the resulting state. A load
    waits and replaces it. Pass the exact evaluated token sequence to save.
    A mismatch can produce wrong output without an error. Compare
    `stateIdentity()` and a model, adapter and projector digest before loading.
    The bytes contain the conversation and are not encrypted. Store them only
    with opt-in, provide a clear control and re-evaluate the prompt if storage
    is full or restore fails. Verify payload integrity in the app.
  - When the Web runtime reports an oversized input, shorten or split the
    request. When it reports a missing worker method, update the module,
    worker and Wasm core together and reload the page.
  - Runtime LoRA calls, and loads with `ModelParams.loras`, throw
    `LlamaUnsupportedException` unless the assets report LoRA support.
  - Cross-encoder reranking uses `LlamaReranker.load` with
    `LlamaModel(ModelSource.url(modelUrl))` and
    `LlamaCppModelParams(gpuLayers: 0)`. It needs bridge assets v0.1.115+
    exposing reranking API version 1. Use a separate engine if you also keep
    chat context. Older assets and WebGPU execution throw
    `LlamaUnsupportedException`.
  - Media embeddings need assets with an API-version-1 embedding
    capability probe and a compatible embedding model/projector. Use encoded
    image/audio bytes or mono 16 kHz Float32 audio PCM; paths and image URLs
    throw `LlamaUnsupportedException`. EmbeddingGemma-2 is qualified on Chrome
    CPU wasm memory64 and on WebGPU (Apple GPU, Chrome, Metal) against native
    CPU/Metal; other GPUs are unqualified. Repeated media batches are also
    qualified on wasm32 from assets v0.1.76; memory64 stays recommended for
    headroom. Default assets include
    the API. Text content preserves legacy unpooled support. Image bytes are
    encoded; embedding calls ignore width/height. Cancelled content calls discard
    late successful bridge results with `LlamaInferenceException`; await the
    future before reuse because synchronous WASM cancellation is cooperative.
  - LFM3-Audio-2B Q4_K_M chat with its Q8_0 projector accepts short encoded
    WAV bytes via `LlamaAudioContent` in a user message. Verified in headless
    desktop Chrome 159 on Apple M4 Max, direct and worker, wasm32 and memory64,
    CPU Wasm and WebGPU. Check `engine.capabilities` for
    `supportsAudio` before sending audio. This uses ordinary chat generation.
  - Qwen3-ASR also needs `window.__llamadartBridgeSpeechToTextSupported =
    true`; `LlamaCppLiveAsrAdapter` and `Qwen3WindowedAsrAdapter` (live PCM)
    are native-only and throw `LlamaUnsupportedException` on Web before any
    model fetch. Qwen3-TTS needs memory64.
  - For diagnosing old assets, the tag floors are listed once in the docs'
    WebGPU bridge page, "Older bridge assets".
- With the bridge's `supportsCompletionUsage` probe, a runtime
  `length` signal becomes `LlamaFinishReason.length`; `sendWithTools` returns
  `truncated` and rolls back the turn. Normal stop, cancellation and missing
  reasons do not imply a limit. A Web speech transcript that reaches a cap
  throws `LlamaSpeechTranscriptTruncatedException` with
  `LlamaSpeechTranscriptLimit.runtime`: the bridge cannot distinguish output,
  context and media caps. Older bridges cannot report this truncation.
- LFM2 automatic Python tool grammar needs v0.1.82+ loaded-core
  `lazyGrammar` and `penaltyPromptTokensWithGrammar` probes. This route is
  text-only; missing/false capabilities reject before inference. Required/none
  and existing generic auto routing retain their separate behavior.
- WebGPU lazy grammars and custom `grammarRoot` need the loaded core to report
  `lazyGrammar` (`llama-web-bridge-assets` v0.1.75+). Check
  `(await engine.capabilities).supportsLazyGrammar`; an unsupported explicit
  request throws `LlamaUnsupportedException`. Older cores retain best-effort
  auto tool parsing without a lazy grammar. State files live in
  the bridge's WASMFS and are lost on reload; loading a
  missing one throws `LlamaStateException` and the runtime stays usable.
  `stateIdentity()` requires bridge assets `v0.1.103+` and identifies the active
  Wasm core and context. Compare it only with another Web identity.
  Bridge assets `v0.1.114+` change the KV layout when `flashAttention: auto`
  resolves to disabled on WebGPU without subgroups. A stored identity from
  the earlier build fails `matches()`. Loading an older state from that
  fallback into the corrected context throws `LlamaStateException`. Evaluate
  the prompt again and save a new state.
  `getPerformanceContext()` returns null.
- LiteRT-LM on the web: preload `@litert-lm/core` and set
  `window.LiteRtLmEngine = module.Engine` and
  `window.LiteRtLmBackendEnum = module.Backend` from the same import, or set
  `window.__llamadartLiteRtLmModuleUrl` to its module URL. A preloaded Engine
  without a valid CPU enum entry refuses CPU inference. Without the runtime the load
  throws `LlamaModelException` whose details say `LiteRT-LM web runtime is not
  loaded`. It needs a `.litertlm` URL and supports CPU or GPU (NPU is
  rejected); any other `ModelParams` field, such as `batchSize`, throws
  `LlamaUnsupportedException`. GPU loads keep the runtime's default backend,
  so `@litert-lm/core@0.21.0` runs `-web.litertlm` bundles and can load
  standard bundles on WebGPU; Gemma 4 bundles do not load on CPU.
- Use `@litert-lm/core@0.21.0` or later for runtime message errors. If `0.20.0`
  drops an error before prefill, a zero-token empty turn throws
  `LlamaInferenceException`.
- LiteRT-LM web is single-turn text by default: it sends only the last
  message's text, so `ChatSession` history, system prompts and tools are not
  forwarded. `LlamaBackend.withTextHistory()` (or
  `LiteRtLmBackend.withTextHistory()`) opts into ordered system/user/assistant
  text and manual tool calling: `create` returns the runtime's tool calls, and
  you add a tool result message per call before the next `create`.
  `supportsMultiTurnChat` and `supportsToolCalling` report what the loaded
  runtime forwards. A reply cut off at `maxTokens` or the context ends with
  `length` (inferred from the runtime's token counts, after a load probe), so
  `sendWithTools` runs and returns `truncated` for a cut-off reply; a reply
  ending exactly at `maxTokens` also counts as cut off. `ToolChoice.required`
  and `parallelToolCalls` still throw.
  With either text-history factory, pass `enableThinking: false` to a chat
  request to disable thinking on templates that honor `enable_thinking`.
  Omitted or true uses the bundle default. This requires
  `@litert-lm/core@0.21.0` or later and throws `LlamaUnsupportedException`
  if the loaded runtime ignores the config. Legacy LiteRT-LM Web chat also
  throws for `enableThinking: false`. Use a text-history factory to send it.
  Image and audio input require WebGPU, `@litert-lm/core@0.21.0` or later,
  a text-history factory and a bundle with the requested encoder. Set
  `LiteRtLmModelParams.enableVision` for images (PNG or JPEG) and
  `enableAudio` for audio (WAV, MP3 or FLAC). Check `await engine.supportsVision`
  or `await engine.supportsAudio`, then send encoded bytes in user messages.
  Enable both for mixed turns. The optional `maxNumImages` and
  `maxVisionTokensPerImage` need positive values. `ChatSession` estimates text
  without counting media tokens. Web CPU, `loadMtp`, older runtimes and
  bundles without the requested GPU encoder refuse the opt-in. Headed Chrome
  159 on macOS arm64 with 0.21.0 was exercised on GPU Gemma 4 E2B.
  Video, paths, URLs, raw pixels or PCM, media in raw generation and tool
  results, and dedicated LiteRT-LM Web speech recognition are unsupported.
  LiteRT-LM Web rejects grammar, `penalty`, `minP`, `presencePenalty`,
  `thinkingBudget` and `ignoreEos`. The Web runtime exposes no bundle
  channel markers to admit a thinking budget. Ordinary generation honors
  `maxTokens`, `temp`, `topK`, `topP`, `seed` and `stopSequences`. It has no
  embeddings, tokenizer, LoRA, state or usage. Use GGUF for anything more.
- Both WebGPU and LiteRT-LM Web reject non-default `frequencyPenalty`,
  `penaltyLastN`, `logitBias`, `typicalP`, `topNSigma`, XTC, dynamic
  temperature, Mirostat and DRY (`dryMultiplier`) settings with
  `LlamaUnsupportedException`. If XTC, dynamic temperature or Mirostat is
  disabled, reset the tuning fields named in the error to their defaults.
- WebGPU bridge assets v0.1.112+ can stream raw-distribution
  `GenerationParams.topLogprobs` in direct and worker mode. Check
  `supportsTokenLogprobs` after model load. A missing capability, speculative
  decoding, or LiteRT-LM Web throws `LlamaUnsupportedException`. WebGPU matches
  stop sequences against raw sampled bytes for this opt-in stream. Use
  `scoreNextToken` to read probabilities for a single position.
- With bridge assets v0.1.113+, a worker failure after delivering text or
  token logprobs surfaces the original error and the bridge recovers for the
  next request. Reload the model if the next request reports
  `LlamaModelUnloadedException`.
- Web has no `scoreNextTokenFromTokens` or `tokenize(parseSpecial: false)`;
  both throw `LlamaUnsupportedException`.
- For LiteRT-LM MTP, use WebGPU with `@litert-lm/core` 0.20.0+ and a
  drafter-bearing bundle (standard Gemma 4 E2B; Artisan `-gpu` and `-web`
  bundles have no drafter). Set `loadMtp: true` on load, then check
  `(await engine.capabilities).speculativeDecodingStrategies`. Opt in per
  turn with `speculativeDecoding: true` or an untuned `backendDefault` or
  `mtp` config. Output can differ from plain decoding. For preloaded Engine,
  expose `window.LiteRtLmSpeculativeDecodingMode = module.SpeculativeDecodingMode`
  and `window.LiteRtLmBackendEnum = module.Backend` from the same module.
- `flutter build web` only copies what is in `web/`: run the setup tool (or
  commit `web/webgpu_bridge/`) before building, and set the COOP/COEP headers on the
  production host for threaded GGUF.

## Examples

Set up a Flutter Web app (assets plus `index.html` bootstrap):

```bash
dart run llamadart:web_setup
dart run llamadart:web_setup --check  # in CI, before flutter build web
```

Or fetch the pinned npm assets by hand, without checksum verification:

```bash
TAG=vX.Y.Z # the tag pinned in the WebGPU bridge docs for your llamadart version
mkdir -p web/webgpu_bridge
for f in llama_webgpu_bridge.js llama_webgpu_bridge_worker.js \
         llama_webgpu_core.js llama_webgpu_core.wasm \
         llama_webgpu_core_mem64.js llama_webgpu_core_mem64.wasm; do
  curl -fL -o "web/webgpu_bridge/$f" \
    "https://cdn.jsdelivr.net/npm/llama-web-bridge@${TAG#v}/dist/$f"
done
```

Without the tool, load the bridge (and optionally LiteRT-LM) in
`web/index.html`:

```html
<script type="module">
  try {
    const base = new URL('webgpu_bridge/', document.baseURI);
    window.__llamadartBridgeCoreModuleUrlMem64 =
      new URL('llama_webgpu_core_mem64.js', base).href;
    const mod = await import(new URL('llama_webgpu_bridge.js', base).href);
    window.__llamadartBridgeAdaptiveSafariGpu =
      mod.LlamaWebGpuBridge.supportsSafariAdaptiveGpu === true;
    window.LlamaWebGpuBridge = mod.LlamaWebGpuBridge;
  } catch (error) {
    window.__llamadartBridgeLoadError = String(error);
  }
  window.__llamadartLiteRtLmModuleUrl =
    'https://cdn.jsdelivr.net/npm/@litert-lm/core@0.21.0/+esm';
</script>
<script src="flutter_bootstrap.js" async></script>
```

The snippet covers text generation. Qwen3-ASR also needs
`window.__llamadartBridgeSpeechToTextSupported = true`.

Load a GGUF by URL and pick sampling options from the capability probe:

```dart
import 'package:llamadart/llamadart.dart';

Future<LlamaEngine> loadWebModel(String modelUrl, int modelBytes) async {
  final LlamaEngine engine;
  try {
    engine = await LlamaEngine.load(
      LlamaModel(ModelSource.parse(modelUrl)),
      params: ModelParams(contextSize: 2048, modelBytesHint: modelBytes),
      onProgress: (ModelDownloadProgress progress) {
        final double? fraction = progress.fraction;
        if (fraction != null) print('Loading ${(fraction * 100).round()}%');
      },
    );
  } on LlamaUnsupportedException catch (error) {
    // A failed LlamaEngine.load has already disposed its engine.
    print('Web runtime unavailable: ${error.message}');
    rethrow;
  }
  print('Runtime: ${await engine.getBackendName()}');
  return engine;
}

Future<GenerationParams> webSamplingParams(LlamaEngine engine) async {
  final LlamaEngineCapabilities caps = await engine.capabilities;
  return GenerationParams(
    maxTokens: 256,
    minP: caps.supportsMinP ? 0.05 : 0.0,
    presencePenalty: caps.supportsPresencePenalty ? 0.5 : 0.0,
    penalty: caps.supportsPenalty ? 1.1 : const GenerationParams().penalty,
    typicalP: caps.samplerControls.contains(SamplerControl.typicalP) ? 0.95 : 1.0,
  );
}
```

Single-turn prompt on LiteRT-LM web with only supported parameters:

```dart
import 'package:llamadart/llamadart.dart';

Future<String> askLiteRtLmWeb(LlamaEngine engine, String prompt) async {
  return engine.create(
    [LlamaChatMessage.fromText(role: LlamaChatRole.user, text: prompt)],
    params: const GenerationParams(maxTokens: 256, temp: 0.7, topK: 40),
  ).text();
}
```

## More

- WebGPU bridge: https://llamadart.leehack.com/docs/platforms/webgpu-bridge
- Support matrix: https://llamadart.leehack.com/docs/platforms/support-matrix
- llama.cpp or LiteRT-LM: https://llamadart.leehack.com/docs/guides/backend-selection
- Troubleshooting (web): https://llamadart.leehack.com/docs/troubleshooting/common-issues
