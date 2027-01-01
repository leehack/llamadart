# WebGPU Bridge Contract (Experimental)

This document owns the bridge internals: the JavaScript contract
`WebGpuLlamaBackend` expects, the chat app bootstrap, pinned asset provenance,
and hosting details. App-facing setup (requirements, adding the bridge,
memory64, fallback, troubleshooting) is on the docs site:
[WebGPU bridge](https://llamadart.leehack.com/docs/platforms/webgpu-bridge).

## Ownership

Bridge source and build CI live in `leehack/llama-web-bridge`. The build
publishes matching assets to the `llama-web-bridge` npm package and the
`leehack/llama-web-bridge-assets` GitHub repository. See
`website/docs/maintainers/runtime-ownership.md`.

## Chat app bootstrap

`example/chat_app/web/index.html` builds two bridge URLs:

- CDN: `https://cdn.jsdelivr.net/npm/llama-web-bridge@<version>/dist/llama_webgpu_bridge.js`
- Local: `./webgpu_bridge/llama_webgpu_bridge.js?v=<tag>-local-<llama.cpp tag>`

It prefers the local runtime, then falls back to the CDN, when the page is
served from `localhost` or `127.0.0.1`, or when
`window.__llamadartPreferLocalBridgeRuntime === true`. Otherwise it tries the
CDN first and falls back to local assets.

When the bridge module comes from the CDN, the bootstrap still derives the core
module, `.wasm` files and worker from the local `./webgpu_bridge/` directory.
A cross-origin isolated page cannot start the core's pthread workers from a
CDN script URL, so hosted builds must ship the local assets too.

The bootstrap then sets the globals `WebGpuLlamaBackend` reads
(`__llamadartBridgeCoreModuleUrl`, `...Mem64`, `__llamadartBridgeWasmUrl`,
`...Mem64`, `__llamadartBridgeWorkerUrl`, `__llamadartBridgePreferMemory64`,
`__llamadartBridgeAdaptiveSafariGpu`) and records the source in
`__llamadartBridgeAssetSource` (`cdn`, `local` or `mock`) and
`__llamadartBridgeModuleUrl`.

### Readiness signal

- `window.__llamadartBridgeReadyPromise` resolves once the bridge loads and
  rejects when both sources fail or after a 30 second timeout.
- `window.__llamadartBridgeReady` is `true` only after a successful load.
- `window.__llamadartBridgeLoadError` holds the failure detail.

The chat app awaits the promise before Cache Storage prefetch, so an early
**Download** tap cannot report success before `prefetchModelToCache(...)`
exists. Custom code that calls bridge methods directly should do the same.
Independently, `WebGpuLlamaBackend` polls up to 12 seconds for
`window.LlamaWebGpuBridge` at model load and stops early once
`__llamadartBridgeLoadError` is set.

### Bootstrap knobs

These are read by the chat app `index.html`, not by `llamadart`. Set them in
an earlier `<script>`:

| Global | Effect |
| --- | --- |
| `__llamadartBridgeAssetsRepo`, `__llamadartBridgeAssetsTag` | CDN source and tag. Official stable tags from v0.1.91 use npm. Earlier tags, suffixed tags, other refs and custom repositories use jsDelivr's GitHub route. |
| `__llamadartPreferLocalBridgeRuntime` | `true` loads local assets first off `localhost` |
| `__llamadartBridgeEnableMem64` | `true` sets `__llamadartBridgePreferMemory64`; default off |
| `__llamadartBridgeThreadPoolSize` | Thread hint; chat app default 1 when the page is not cross-origin isolated, else `hardwareConcurrency` clamped to 2..4 |
| `__llamadartBridgeSpeechToTextSupported` | Defaults to `true` only for the official repository at `v0.1.30` or newer |
| `__llamadartLiteRtLmModuleUrl` | `@litert-lm/core` module; the chat app and Studio default to `@litert-lm/core@0.21.0` from jsDelivr |
| `__llamadartBridgeBootstrapVerbose` | `true` enables bootstrap `console.*` logs |

A custom LiteRT-LM preload sets `window.LiteRtLmEngine = module.Engine` and
`window.LiteRtLmBackendEnum = module.Backend` from the same module. The enum
values differ between `@litert-lm/core` 0.19.0 and 0.20.x. Engine-only preloads
can use the runtime's default GPU route. CPU loads require the enum and fail
before engine creation without it.

## Pinned assets

Default pinned tag in the example is `v0.1.117`.

For the v0.1.118 update, llama.cpp v1.3.0 changes Qwen3 tokenization of
literal ` </s>`. The Web reranking regression corpus uses an updated F32
oracle for Qwen3. See [Web reranking](testing_matrix.md#web-reranking).
Vendor the pinned assets into the chat app with:

```bash
WEBGPU_BRIDGE_ASSETS_TAG=v0.1.117 ./scripts/fetch_webgpu_bridge_assets.sh
```

`WEBGPU_BRIDGE_OUT_DIR` changes the destination.
`WEBGPU_BRIDGE_CDN_BASE` overrides the download URL. Without an override, the
script uses the same tag mapping as the chat app. For official stable releases
from v0.1.91 onward, `vX.Y.Z` becomes `X.Y.Z` under the npm package's `dist/`
directory. The script verifies `sha256sums.txt` when the release provides it.

Apps use `dart run llamadart:web_setup` (`bin/web_setup.dart`). It downloads
from the pinned npm version through jsDelivr and
pins the tag and the manifest SHA-256 in
`lib/src/web_setup/web_bridge_setup.dart`, verifies every runtime file against
that manifest's `files` digests and sizes before replacing anything, and keeps
a marked bootstrap block in the app's `index.html`. Unlike the chat app
bootstrap it loads only the local assets, with no CDN fallback.
`tool/testing/check_webgpu_bridge_tag.dart` registers its tag as a pin and
reads its manifest SHA-256, so a repin cannot leave it behind. `--image`,
or a bootstrap that already names the image URLs (a plain rerun keeps them),
also vendors the image generation files (`webBridgeImageFiles`) from the npm
route only: `sd_webgpu_core.wasm` is about 46 MB and jsDelivr's GitHub route,
which `WebBridgePin.baseUri` falls back to for suffixed tags and custom
repositories, refuses files over 20 MB. To load another CDN release in
the chat app, set the bootstrap globals before the bootstrap runs:

```html
<script>
  window.__llamadartBridgeAssetsRepo = 'leehack/llama-web-bridge-assets';
  window.__llamadartBridgeAssetsTag = 'v0.1.117';
</script>
```

That release embeds llama.cpp `v1.2.0`, matching the `hook/build.dart` native pin
(`v1.2.0-8`, both built from upstream llama.cpp `v1.2.0@7b923e60af99239b876f33c192b736623ab573cf`)
even though the bridge asset tag `v0.1.117` differs from the native runtime tag
`v1.2.0-8`. Provenance for this immutable consumer artifact: release `501124725`,
tag commit `2e684ff4d2f295e6c98c86b43b968c97b03f3083`, bridge source
`0d2a0be42787c9d214d9b9c4c73f53478c40a997`, and manifest SHA-256
`4f69c03b333993f2c990ae40d7b2760f6dc079156b26e1db5b4b2c8b64d2a81a`.
They expose the API-version-1 media embedding contract. State and extraction
qualification covers wasm32 and memory64 through direct and worker runtimes. Existing decision,
scoring, sampling, LoRA, speculative decoding and speech APIs remain available.
The bridge manifest records native release `v1.2.0` as its build source.

With bridge assets `v0.1.114+`, when `flashAttention: auto` resolves to
disabled on WebGPU without subgroups, llama.cpp recreates the empty KV cache
with transposed V to avoid a transpose per layer and token during decode.
Earlier states saved on that fallback path have the old layout. A stored
`LlamaStateIdentity` from the earlier Wasm build fails `matches()` against
the new build identity, which includes the bridge source and carried patches.
Trying to load an older auto-fallback state into the corrected context throws
`LlamaStateException`.
Evaluate the original prompt again and save a new state.

With bridge assets `v0.1.111+`, the Wasm Wuffs decoder accepts BMP, GIF, JPEG,
Netpbm (PNM), PNG, and TGA. PSD, Radiance HDR, and Softimage PIC are no longer
decoded by the Wasm core.

Bridge assets `v0.1.112+` add streamed token logprobs, return the original
worker error after streaming begins, and let cancellation reach runs of
empty-byte tokens. Image model prefetch reports `STORAGE_QUOTA_EXCEEDED` for
known insufficient OPFS space and write-time quota failures.

The loaded core must report literal `thinkingBudgetMultiEnd: true` for a
template-derived XML budget. Direct and worker generation receive the ordered
`naturalEndTags` array in `CompletionOptions.thinkingBudget`. A generated
`<tool_call>` ends counting. For a paused lazy grammar with a `word`,
`pattern`, or `patternFull` trigger exactly equal to `<tool_call>`,
`grammarReplayEndIndex: 2` feeds that opener to the grammar once. A paused
eager grammar gets this index only for the `root` of the XML tool grammar
selected by the chat planner for `ToolChoice.auto` or `ToolChoice.required`.
Exhaustion forces the existing `forcedMessage + endTag` bytes. A singleton
request omits both multi-end fields. The separate `thinkingBudgetPauseGrammar`
bit controls whether a grammar can stay applied during the thought.

Published release qualification covers CPU/WASM state persistence, multimodal
input, ASR and TTS. It does not establish hardware WebGPU acceleration,
physical playback, intelligibility or speaker-reference fidelity.

### Asset capability history

- `v0.1.7+`: embedding APIs.
- `v0.1.12+`: forward native-compatible `ModelParams` load tuning:
  multi-sequence slots, KV cache type, flash attention, RoPE overrides, split
  mode and main GPU.
- `v0.1.13+`: keep control-token output for parser consumers; narrow
  multimodal CPU fallback to recovery paths.
- `v0.1.14+`: cap automatically selected threads to the compiled pthread pool,
  so BERT-style embedding models no longer abort on hosts with more cores than
  the pool.
- `v0.1.15+`: `stateSaveBytes` / `stateLoadBytes` for app-owned storage and
  `stateSaveFile` / `stateLoadFile` on WASMFS virtual paths, not
  durable across reloads.
- `v0.1.30+`: typed Qwen3-ASR whole-file transcription of encoded audio
  bytes, with a loaded projector whose audio probe is positive.
- `v0.1.32+`: recover short Qwen3-ASR speech when the model first emits only
  its end token; silence still returns an empty transcript.
- `v0.1.33+`: Qwen3-TTS capability discovery, float32 PCM generation,
  byte-backed speaker references, progress and cancellation in direct and
  worker runtimes. The pinned roughly 1.48 GB model pair needs memory64;
  wasm32 TTS is unsupported.
- `v0.1.34+`: retry a failed worker WebGPU TTS synthesis once in a CPU
  main-thread runtime with the cached model and projector; certain worker
  timeouts keep GPU offload on that retry.
- `v0.1.39+`: compatibility floor for bridge asset capabilities.
- `v0.1.47+`: decision API (apiVersion 1) for `DecisionEngine`; older assets
  report decision models as unsupported.
- `v0.1.52+`: next-token scoring (`scoreNextToken`).
- `v0.1.54+`: `presencePenalty`, `minP` and `thinkingBudget`, runtime LoRA
  adapters and speculative decoding, which llamadart gates on the bridge's
  capability probes rather than on this tag, and the bridge's
  `supportsCompletionUsage` flag for per-request usage.
- `v0.1.67+`: a state file the core cannot open rejects instead of aborting
  the runtime; media URLs resolve against `document.baseURI` before reaching
  the worker; teardown awaits the WebGPU model free and shutdown.
- `v0.1.69+`: loading a truncated or mismatched state snapshot rejects and
  keeps the current context state instead of aborting the runtime.
- `v0.1.70+`: streamed completion pieces and `detokenize` decode UTF-8 from
  the core's bytes. A character split across tokens, including at the start of
  a response, streams once complete and no longer comes out as a wrong
  character; `onToken`'s `currentText` leaves out the held-back tail. Invalid
  bytes and a tail still incomplete when generation ends become U+FFFD,
  `detokenize` keeps a leading U+FEFF (Dart's streamed text still drops it),
  and output after a NUL byte is delivered. Older assets keep the previous
  string reads
  ([llama-web-bridge#177](https://github.com/leehack/llama-web-bridge/pull/177)).
- `v0.1.71+`: in worker mode, `cancel()` right after a call starts stops it
  instead of letting it run to the end, because each cancel names the
  operation it targets; a bare `cancel()` streams the pieces generated before
  the worker yields, so they add up to the returned text. Older assets can run
  such a completion to the end
  ([llama-web-bridge#179](https://github.com/leehack/llama-web-bridge/pull/179),
  [#181](https://github.com/leehack/llama-web-bridge/pull/181)).
- `v0.1.72+`: repeat and presence penalties count a text prompt without a
  grammar, and the probe reports `penaltyPromptTokens: true`; text containing
  U+0000 is no longer truncated in tokenize, embed, score and prompts, and
  speech text containing U+0000 is rejected. Older assets count only generated
  tokens and truncate at the NUL
  ([llama-web-bridge#187](https://github.com/leehack/llama-web-bridge/pull/187),
  [#184](https://github.com/leehack/llama-web-bridge/pull/184),
  [#190](https://github.com/leehack/llama-web-bridge/pull/190)).
- `v0.1.73+`: string `embed`/`embedBatch` reject a rank-pooled model, which
  llamadart maps to `LlamaUnsupportedException`, and input that must fit one
  micro-batch but exceeds `nUbatch`, mapped to
  `LlamaEmbeddingInputTooLongException` with both counts. Older assets return
  an invalid vector built from classifier scores, embed only part of the input or abort
  the runtime
  ([llama-web-bridge#194](https://github.com/leehack/llama-web-bridge/pull/194)).
- `v0.1.74+`: on a model cache miss, load progress follows the download
  instead of arriving once the whole file is cached, and a cancelled or failed
  load leaves nothing cached
  ([llama-web-bridge#195](https://github.com/leehack/llama-web-bridge/pull/195)).
- `v0.1.75+`: a speculative draft context that cannot be allocated, such as an
  EAGLE3 draft at `nBatch`/`nUbatch` 2048 on wasm32, is freed and its
  generation throws `LlamaUnsupportedException` naming smaller batches or
  memory64, instead of leaking until the runtime aborts; a model whose context
  does not fit rejects its load instead of aborting
  ([llama-web-bridge#198](https://github.com/leehack/llama-web-bridge/pull/198)).
  The bridge also accepts `grammarLazy`, `grammarTriggers` and `grammarRoot`
  behind a `lazyGrammar` probe
  ([#199](https://github.com/leehack/llama-web-bridge/pull/199)); llamadart
  forwards them when that probe is true and reports it as `supportsLazyGrammar`.
  Image tool results also require that probe and a loaded projector that
  reports `supportsVision()`. A qualifying chat template preserves the image
  marker in the tool turn. Web accepts only non-empty image bytes in tool
  results, so an image path or URL cannot reach the bridge's fetch path.
  Tool-result images share the ordinary Web media limits. Dart passes a
  thread-dependent `mediaMaxPredict` on CPU Wasm. WebGPU uses the bridge's
  default media cap of 256 generated tokens.
- `v0.1.76+`: the projector GGUF is freed once loaded, removing the retained
  copy behind the repeated wasm32 media batch abort; wasm32 stays unqualified
  ([#1189](https://github.com/leehack/llamadart/issues/1189)) and larger
  contexts can still exhaust its heap
  ([llama-web-bridge#200](https://github.com/leehack/llama-web-bridge/pull/200)).
- `v0.1.79+`: llama.cpp `v0.8.0`. A worker `embed`/`embedBatch` with image or
  audio parts has a 10-minute budget instead of the generic two minutes, and
  `embedBatch` restarts it after each finished input, so the budget bounds one
  input rather than the batch. `workerRequestTimeoutMs` still overrides it
  ([llama-web-bridge#203](https://github.com/leehack/llama-web-bridge/pull/203)).
- `v0.1.83+`: llama.cpp `v0.9.0`. The TTS talker sampler applies the GGUF's
  suppress tokens, so Qwen3-TTS no longer fails with `code out of range` when it
  samples a codec control token
  ([llama-web-bridge#211](https://github.com/leehack/llama-web-bridge/pull/211)).
- `v0.1.96`: llama.cpp `v1.1.0`.
- `v0.1.86+`: llama.cpp `v1.0.0`. Projector workers are released between
  graphs, so a four-thread direct wasm32 image completion no longer stalls
  against the text decode threads
  ([llama-web-bridge#221](https://github.com/leehack/llama-web-bridge/pull/221)).
- `v0.1.85+`: a page without cross-origin isolation rejects the load at once
  with `CrossOriginIsolationError` (`code: 'CROSS_ORIGIN_ISOLATION_REQUIRED'`);
  `gpu_unavailable:<reason>` appears in the runtime notes when `nGpuLayers > 0`
  and the GPU is not active; at 0 GPU layers the WebGPU backend is not created.
- `v0.1.89+`: a literal `supportsModelCacheQuery: true` advertises
  format-independent cache queries and cache-aware projector loads.
- `v0.1.90+`: fetch-backed loads request the full GGUF URL and reuse the
  WasmFS fetch worker across loads on the same core.
  [Bridge #298](https://github.com/leehack/llama-web-bridge/pull/298),
  [#302](https://github.com/leehack/llama-web-bridge/pull/302).
- `v0.1.92+`: the bridge constructor and worker handshake declare
  `supportsJsBackedModelStaging`. Dart uses the flag to gate explicit
  `ModelParams.jsBackedModelStaging` opt-in. The bridge also exposes
  `MODEL_TRANSFER_LENGTH_ERROR` on direct and worker rejections without
  retrying the transfer.
- `v0.1.93+` also exposes `preflightCore()`. For automatic staging on
  Chromium, Dart requires both capabilities and a preflight that selects
  memory64. It limits the default to a positive `modelBytesHint` of at most
  4 GiB because older compatible cores can mmap a larger lazy tensor and
  clamp JS-backed WasmFS reads to 2 GiB. Preflight does not distinguish those
  cores from cores with the newer read path. Dart also accepts a staging
  candidate when preflight confirms the wasm32 single-thread core and the hint
  is above 960 MiB through 3.75 GiB. This covers selection of wasm32 and
  fallback from memory64. A hint above 3.75 GiB on the confirmed wasm32
  single-thread core fails before the bridge starts the model download.
  `modelBytesHint` is the total GGUF byte size across all shards. Sharding can
  help when it reduces per-file or tensor allocations, and the 3.75 GiB check
  still applies to the total hint. If `preferMemory64` is `false`, unset it or
  set it to `true` on a browser with memory64, or choose a smaller GGUF.
  Measurements on the released bridge below set these limits. The default
  writer staged 1 GiB without preallocation and failed at 1,025 MiB. With a usable
  Content-Length it staged 2,047 MiB. JS-backed staging loaded a
  4,294,176,864-byte Gemma 4 E2B GGUF, while the 4,501,721,184-byte variant
  exceeded the native 4 GiB tensor-payload limit.
  [Issue #2210](https://github.com/leehack/llamadart/issues/2210).
  With the pinned assets (the looped reads below), split and single-file GGUFs
  with a 4 GiB + 128 KiB tensor and a nonzero weight past 4 GiB generated the
  expected token on Chromium 141 and 160, in direct and worker runtimes.
  That held with a hint of exactly 4 GiB for a 5.5 GB file, with the accurate
  hint and with explicit staging
  (`web-memory64-staging-ceiling`, [#2246](https://github.com/leehack/llamadart/issues/2246)).
  The 4 GiB ceiling therefore guards older cores that preflight cannot tell
  apart, not a limit of the looped-read path.
  Explicit staging settings and fetch-backed loading opt-ins take precedence.
- `v0.1.95+`: model metadata carries `tokenizer.ggml.bos_token` and
  `tokenizer.ggml.eos_token` (vocabulary text, empty when the model has no
  such token) and the effective `tokenizer.ggml.add_bos_token` (`"true"` or
  `"false"`). Chat templates render the model's own BOS and EOS text, and
  llamadart strips a leading BOS only when the bridge adds one. Older assets
  omit `bos_token` and `eos_token`, so templates render the default `<s>` and
  `</s>`, and carry `add_bos_token` only when the GGUF stores it; an absent
  value is treated as `"true"`
  ([#1989](https://github.com/leehack/llamadart/issues/1989)).
- `v0.1.94+`: JS-backed staging releases exclusively owned stream buffers
  after copying them. Memory64 WasmFS downloads reserve capacity when the
  length is known and fits the heap. Both core memory modes disable lazy
  tensor reads, and large JS-backed reads copy in a loop. WebGPU weight uploads
  use bounded batches with queue waits. Apps that share a core through
  `coreModuleFactory` must serialize calls across its bridge instances.
  [Bridge #341](https://github.com/leehack/llama-web-bridge/pull/341),
  [#342](https://github.com/leehack/llama-web-bridge/pull/342),
  [#343](https://github.com/leehack/llama-web-bridge/pull/343).
- `v0.1.99+`: `supportsRemoteFetchAbort` (constructor and instance) reports
  that an aborted `signal` stops a fetch-backed WasmFS transfer at once, with
  runtime notes `model_fetch_backend_cancel_armed`, `_cancel_unavailable` and
  `_cancelled`. A multimodal tokenizer or encoder error no longer retires the
  core, a rejected GGUF header closes its file, a replacement that fails
  before native loading keeps the active projector, and the model cache
  reports `bypassed` and repairs incomplete WebKit part stores. The v0.1.99
  image core includes the full-VAE shader fix. Its JavaScript entry has no
  full-VAE capability probe
  ([llama-web-bridge#400](https://github.com/leehack/llama-web-bridge/issues/400)).
- `v0.1.100+`: `LlamaWebGpuImageBridge.supportsFullVaeDecode` and
  `capabilities.fullVaeDecode` enable full-VAE decoding. The bridge rejects a
  mismatched worker with `WORKER_FAILED` and a mismatched core with
  `MODEL_LOAD_FAILED`. The image generation API version remains `1`.
  [llama-web-bridge#402](https://github.com/leehack/llama-web-bridge/pull/402)
- `v0.1.101+`: core preflight reports `remoteFetchAbort`. The bridge-owned
  worker forwards core support and preserves the cancel-unavailable note
  when a cancelled model load settles.
- `v0.1.102+`: a projector load that overflows the bridge worker's stack on a
  CPU-loaded model rejects with `MultimodalWorkerUnsupportedError`
  (`MULTIMODAL_WORKER_UNSUPPORTED`). The bridge replaces the worker without
  retrying the projector. Dart matches the error name and code and throws
  `LlamaUnsupportedException`. Older assets without these fields still surface
  the rejection as `LlamaModelException`.
- `v0.1.103+`: `getStateIdentity()` reads the active context on every call in
  direct and worker mode. `LlamaEngine.stateIdentity()` reports the Wasm core
  build and the Web context digest. An older bridge, worker, or core that
  cannot report an identity surfaces `LlamaUnsupportedException`.
- `v0.1.97+`: `ignoreEos` suppresses end-of-generation tokens in target
  sampling on cores that report it via `getCompletionCapabilities()`
  ([llama-web-bridge#365](https://github.com/leehack/llama-web-bridge/pull/365)).
- `v0.1.104+`: typical-p, top-n-sigma, XTC, dynamic temperature, Mirostat,
  DRY and logit bias are available on cores that report them via
  `getCompletionCapabilities()` ([llama-web-bridge#432](https://github.com/leehack/llama-web-bridge/pull/432),
  [#436](https://github.com/leehack/llama-web-bridge/pull/436)).
- `v0.1.105+`: ggml-webgpu requires the WGSL `subgroup_id` language feature
  before selecting subgroup shaders. On Chromium 134–143, affected WebGPU
  generation paths can abort with assets through `v0.1.104`.
- `v0.1.84+`: `getCompletionCapabilities()` reports
  `thinkingBudgetPauseGrammar`, and `thinkingBudget.pauseGrammar: false` keeps a
  grammar applied while the model reasons
  ([llama-web-bridge#213](https://github.com/leehack/llama-web-bridge/pull/213)).
  llamadart sends it, as native does, only when `grammarLazy` is off and the
  grammar takes the thought (`ToolCallGrammarUtils.keepsAppliedThroughThought`:
  a `think-body` or `seed-thought` root, as in `responseFormat` and required
  tool calls), and throws
  `LlamaUnsupportedException` for that combination on assets without the flag.
  Every other request omits `pauseGrammar` and is unchanged.
- `v0.1.115+`: CPU Wasm reranking (API version 1), including explicit RANK
  context selection and direct/worker scoring. The Wasm tokenizer accepts
  GGUF vocabularies with unmapped characters, including Jina reranker GGUFs.
- `v0.1.116+`: The shipped core uses the Wasm heap for large inputs and keeps
  the model loaded if the input cannot be marshalled. The worker reports
  `WORKER_METHOD_UNSUPPORTED` when its file and the bridge module expose
  different APIs.
- `v0.1.117+`: DFlash2 drafts run as `draft-dflash2`, which llamadart sends for
  `draftDflash` when `loadDraftModel()` reports that strategy.
  `getCompletionCapabilities().diffusionModel` marks diffusion language models,
  which llamadart then refuses to generate or score; a missing or null value
  means unknown. Lazy-grammar string triggers over 4096 UTF-8 bytes reject with
  `CORE_INPUT_TOO_LARGE`, reported as `LlamaArgumentException`.

### Media embeddings

Assets v0.1.64+ expose `getEmbeddingCapabilities()` with `apiVersion: 1` and
boolean `text`, `image`, `audio` flags. The Dart backend probes each request,
including after projector changes and worker restoration; generation's media
flags do not enable embeddings. Unknown/missing APIs preserve legacy string embeddings and disable media with
a v0.1.64+ requirement diagnostic. Runtime probe failures, cancellation and
disposal remain typed inference errors. Present APIs explain missing loaded
model/projector modalities. The bridge's pooled `text` flag does not gate the
legacy last-token string route, including text-only content on pooling NONE.
The default pinned assets include this API.

`embedContentBatch` sends strings for text-only inputs and ordered parts arrays
for mixed/media inputs. Adjacent text is concatenated verbatim. Image/audio bytes
and mono 16 kHz Float32 PCM are forwarded without transfer/detachment; browser
filesystem paths and image URLs are rejected. The bridge validates the complete
batch before inference. Stable `EmbeddingError.code` values map to typed Dart
argument, unsupported or inference errors; arbitrary media diagnostics are never
included. Cancellation forwards to `cancel()` and disposal awaits `dispose()`;
the bridge owns settling queued/active operations before freeing its runtime.
Await cancelled embedding futures before reuse.

Media vectors were qualified against native CPU/Metal on Chrome CPU wasm memory64
and on WebGPU (Apple GPU, Chrome, Metal); other GPUs are unqualified.
`WebGpuLlamaBackend` skips its generation warmup for a projector whose
embedding capabilities report image or audio: the warmup's `mtmd` completion
leaves causal attention enabled, which the bridge reports as media embeddings
being unsupported ([#1971](https://github.com/leehack/llamadart/issues/1971)).
Repeated media batches are also qualified on wasm32 from `v0.1.76`, which
removes the projector copy behind the earlier abort (measured on the pinned assets);
memory64 stays recommended for headroom. See
[multimodal embedding qualification](multimodal_embeddings_web.md).

### Reranking

`getRerankingCapabilities()` reports API version 1, classifier labels in output
order, the maximum token count per complete pair and the allocated sequence
slots. All three reranking methods and a valid response are required. Missing
or incompatible facade, worker or core assets report the minimum bridge version.

An already rank-pooled model can be scored directly. `createRerankingContext()`
can replace the context after verifying the classifier head. This discards
the previous context and its cached state. The bridge remembers the RANK
context selection when it restores a worker model. A call to `rerank` clears
context memory and the cached prompt, so the next compatible completion
evaluates its prompt again. Use the same pooling and context settings when
saving and restoring state. The state identity omits pooling.

The shipped Web bridge supports reranking on CPU Wasm. A loaded WebGPU model
reports `GPU_DISABLED`; reload it with `gpuLayers: 0`. The request preflights
every complete pair. The cores shipped with assets v0.1.116+ use heap and
token limits. Older cores without heap marshalling also cap each query or
document at 512 KiB of UTF-8. The bridge checks cancellation between inference
passes, and Dart discards scores from a cancelled operation. Await settlement
before reuse.

### Model load cancellation

A cancel token, `cancelGeneration()` or `dispose()` aborts the load's
`AbortSignal`. Streamed loads honor it. For opt-in WasmFS loads, a bridge-owned
worker with matching bridge and threaded core assets `v0.1.99+` stops the
in-flight transfer and starts no further request.

Dart probes the opt-in WasmFS path before loading. Bridge assets `v0.1.101+`
expose `CorePreflightResult.remoteFetchAbort` for the selected core. Literal
`true` confirms support, while `false` or any other non-null value means the
core cannot be trusted to abort. An absent flag leaves the bridge's
`supportsRemoteFetchAbort()` probe and worker handshake as the fallback.
Confirmed lack of support produces a warning at cancel time. If support is
still unclear, Dart checks again after settlement. The bridge-owned worker
preserves `model_fetch_backend_cancel_unavailable` in the cancelled load's
runtime notes, so Dart can also warn when the cancel handle was unavailable.
The cancelled load throws `LlamaStateException` after the transfer settles.

llamadart running inside an application-owned worker is not covered: that
worker, and Dart with it, is blocked for the transfer, and forwarding the
bridge's `onRemoteFetchCancelHandle` would need new public API.

The `web-model-load-cancel` scenario holds a HEAD, a range body and a second
range on a local server, cancels, and checks that the bridge closes the held
connection itself, sends no later request and leaves the engine reusable on
wasm32 and memory64. It also checks the warnings from a complete `v0.1.98`
asset set and from the pinned bridge and worker paired with a `v0.1.98` core.

### Per-request cancellation

A generation subscription cancel, including `SpeechToTextTask.cancel()`, aborts
only the signal passed to that bridge completion. It must not also call the
bridge's global `cancel()`: a cancelled queued completion may not own the active
operation. TTS task cancellation follows the same rule: its controller is
claimed before the backend capability probe, which may still be queued behind
another active request. The signal prevents synthesis after that probe returns.
Engine-wide `cancelGeneration()` retains its global behavior.

The `web-speech-task-cancel` scenario exercises real typed STT/TTS cancellation
and reuse against pinned assets in direct and worker runtimes. Its CPU/Wasm
results do not establish hardware WebGPU acceleration or cancellation latency.
The TTS recipe uses explicit batch 512 and micro-batch 256; it does not qualify
the default context-sized batch profile. See [the test matrix](testing_matrix.md#web-speech-task-cancellation)
for the bounded controls and the non-isolated test harness's larger-batch
observation.

### Completion termination

With `supportsCompletionUsage`, the backend consumes `onUsage.finishReason`
in both direct and worker runtimes. Only the literal `length` reports a
runtime generation limit. Public completions end with `length` and tool loops
return `truncated`, rolling back the turn. `stop`, `cancelled`, missing or
unrecognized reasons do not establish a limit; errors, local stop sequences
and cancellation suppress limit metadata. Older bridges without the usage
probe receive no callback and retain their existing stop behavior.

The pinned bridge combines `nPredict`, context exhaustion and its
`mediaMaxPredict` cap under `length`; token counts cannot reliably identify the
cause. The backend reports `BackendGenerationLimit.runtime` rather than guessing
`maxTokens` or `contextSize`. Typed Web speech recognition raises
`LlamaSpeechTranscriptTruncatedException` with `LlamaSpeechTranscriptLimit.runtime`
and the partial transcript when this signal arrives.

## Safari compatibility

The fetch script and `example/chat_app/web/index.html` no longer patch bridge
assets for Safari; the bridge assets own the Safari gate and stream chunk
handling.

`WebGpuLlamaBackend` forces CPU on Safari when GPU layers are requested and the
assets lack the adaptive Safari probe (`__llamadartBridgeAdaptiveSafariGpu`).
Adaptive assets keep GPU enabled, run a short generation probe, and cap GPU
layers or fall back to CPU when output looks unstable.
`window.__llamadartAllowSafariWebGpu = true` bypasses the safeguard.
On Apple Safari before version 27, assets `v0.1.90+` apply the default
one-layer cap to omitted and negative `nGpuLayers` in direct JS calls as well.
The Dart backend always sends an explicit layer count, including zero for CPU.
[Bridge #307](https://github.com/leehack/llama-web-bridge/pull/307).

## Browser compatibility targets

- Chrome 128+ with the pinned assets. Chrome 144+ can use subgroup shaders
  when the WebGPU adapter supports subgroups.
- Firefox 129+
- Safari 17.4+

WebGPU availability still depends on the device and browser settings; CPU runs
through the same bridge.

## Image generation bridge

`LlamaWebGpuImageBridge` is a separate, worker-only entry (the first assets that carry it;
`web_setup --image`); `ImageGenerationEngine` is its only consumer. Dart
accepts it when the static `imageGenerationApiVersion` is `1`, all nine
methods are present and `getImageGenerationCapabilities()` reports a boolean
`supported` with its own version `1`. A probe that fails becomes
`LlamaUnsupportedException` naming the missing piece (assets, WebGPU, adapter,
`shader-f16`, cross-origin isolation, Worker, OPFS). The page creates one
bridge: a second load while a model is loaded is `MODEL_ALREADY_LOADED`, and
`dispose` terminates the worker.

Full-VAE checkpoints require bridge assets v0.1.100+ with strict boolean
`true` on both `LlamaWebGpuImageBridge.supportsFullVaeDecode` and
`capabilities.fullVaeDecode`. Dart rejects a full-VAE checkpoint on v0.1.98
or v0.1.99 with `LlamaUnsupportedException` before `loadImageModel`.
Checkpoints that decode with a tiny autoencoder can still use those assets.

The bridge keys model files by URL in OPFS. Dart prefetches each file, keeps
the returned sizes for the engine's synchronous size lookups, and reads the
header in ranges clamped to the stored size and chunked at 16 MiB. It does not
check memory before the load: weights are split across buffers, so a total
against `maxBufferSize` is the wrong rule. The local-only
`web-image-generation` scenario in `doc/testing_matrix.md` checks SDXS and
SD-Turbo with full-VAE and TAESD against native Metal pixels, and exercises
the full-VAE refusal with real v0.1.99 assets.

## Model caching

Bridge model fetches use browser Cache Storage by default (`useCache: true` in
web backend load options).

- The first load of a model URL fetches from the network and stores it in the
  cache; later loads of the same URL can come from the cache.
  Cache eligibility uses the document base on a page and the script URL in an
  application-owned worker.
- Model URLs with userinfo, a fragment or a credential-like query key (such as
  `token`, `key`, `sig`, `signature`, `expires`, `session`, or any `x-amz-*` or
  `x-goog-*` key) are treated as credential-sensitive: `llamadart` passes
  `useCache: false`, so the bridge loads them with no persistent Cache Storage
  key. Other query strings, such as Hugging Face's `?download=true`, keep the
  cache; `hasPersistentCacheSensitiveUrlParts` applies the rule.
- With assets `v0.1.89+`, the backend and chat app use
  `LlamaWebGpuBridge.supportsModelCacheQuery === true` to query committed
  records through `isModelCached`. Split models require every shard. A WebKit
  hit is advisory because the query does not read or verify the parts. A later
  load can retry from the network when a part is missing or damaged.
  With assets `v0.1.96+`, the query also recognizes models the worker stored
  in the origin private file system (OPFS). The chat app can recognize those
  entries even when Cache Storage is unavailable. If the bridge is still
  loading, the scan returns immediately and runs again once the bridge is ready.
- For the same assets, projector loads pass the original resolved URL and
  use the prefetch cache name. Only HTTP(S) URLs without credential-sensitive
  parts are eligible. Cache policy checks the URL resolved by the browser.
  Older bridges use the whole-response or blob-URL path for existing Cache
  Storage entries. An explicit chat-app download requires a confirmed cache
  hit or a successful prefetch. A failed cache query preserves saved markers.
- Prefetch only file URLs that return a non-empty model or projector. An
  endpoint that can respond with 204 is unsuitable for prefetch. The app
  rejects a prefetch that reports zero bytes and evicts the empty entry.
- Cache availability depends on browser storage quota and private-mode policy.
  Chromium keeps Cache Storage in memory in Incognito windows and other
  off-the-record profiles, including Playwright's `browser.new_context()`, and
  rejects any entry of 256 MiB or more with `Failed to execute 'put' on
  'Cache': Unexpected internal error.` The bridge then logs `Model was not
  cached`, reports `model_cache_state` `store_failed` and still loads the
  model; the next load fetches it again
  ([#1675](https://github.com/leehack/llamadart/issues/1675)).

## Hosting headers

Cross-origin isolation enables shared memory for the threaded GGUF core
(`Cross-Origin-Opener-Policy: same-origin`,
`Cross-Origin-Embedder-Policy: require-corp`; `credentialless` isolates only
in Chromium-based browsers, see
[#1025](https://github.com/leehack/llamadart/issues/1025)). Dart also uses the
threaded core on non-isolated pages that can post shared Wasm memory.

When a non-isolated page cannot post shared Wasm memory, Dart passes
`allowSingleThreadCore: true` and selects the single-thread URLs for both Wasm
widths. With the flag unset, the first successful core preflight logs a
console warning about lower performance and how to enable isolation or opt
out. Set `true` to skip that warning or `false` to require the threaded core
and throw `LlamaUnsupportedException` before dispatch when threads are
unavailable. The flag also accepts the other bridge globals' boolean aliases.

Dart requires assets v0.1.93+ and checks the constructor's
`supportsCorePreflight` flag before calling `preflightCore()`. The bridge
initializes the core before model transfer and handles memory64 fallback
and adjacent Wasm resolution. The model load reuses that core and retains
the same `modelBytesHint` selection and allocation retry policy. Missing
core assets and older bridges or workers produce `LlamaUnsupportedException`
with instructions to run `dart run llamadart:web_setup` or enable COOP/COEP.
Bridge module load failures retain their redacted bootstrap or import error.
Model download and GGUF failures retain their ordinary error types.

The preflight must report `threading: 'single-thread'`. After model load,
`llamadart.webgpu.runtime_notes` includes the preflight variant, threading
and fallback result. The bridge also reports the actual loaded
`core_variant`, the `execution` mode and the `core_single_thread` runtime note.
Fetch-backed loading requires pthreads. Dart excludes it from automatic
staging recovery on the single-thread path and rejects a forced request.

For Hugging Face Spaces with `sdk: static`, set the headers in the Space
README frontmatter; keys and values must be lowercase:

```yaml
custom_headers:
  cross-origin-embedder-policy: require-corp
  cross-origin-opener-policy: same-origin
  cross-origin-resource-policy: cross-origin
```

`.github/workflows/chat_app_hf_static_deploy.yml` injects these into the
generated Space README.

## Smoke tests

```bash
dart run tool/testing/run_local_e2e.dart --scenario chat-app-web-mock-smoke

dart run tool/testing/run_local_e2e.dart --scenario chat-app-web-real-model-smoke \
  --model-url http://127.0.0.1:7358/example/llamadart_server/models/Qwen3.5-0.8B-Q4_K_M.gguf \
  --allow-any-response
```

The runner builds the chat app with `scripts/build_chat_app_web.sh` (matching
`--base-href`, pinned bridge assets), serves the repo root with COOP/COEP
headers through `tool/testing/serve_static_with_headers.dart`, and runs the
Playwright helper. When running helpers by hand, keep `--base-href` aligned
with the URL path.

The real-model smoke also requires `getCompletionCapabilities()` to report
`penaltyPromptTokens: true` and a plain chat call to carry no
`penaltyPromptTokens` option. `chat-app-web-tool-penalty-smoke` runs a
`ToolChoice.auto` weather chat on a tool-capable `--model-url` (use
Qwen3.5-0.8B) and requires a grammar that is eager and has no
triggers, no `penaltyPromptTokens` override on the completion, a `getWeather`
call for Paris and its result in a later prompt. It conflicts with
`--allow-any-response`. `web-tool-choice-grammar` covers `ToolChoice`
enforcement on LFM2.5 through the public API; see
[the test matrix](testing_matrix.md#web-tool-choice-grammar).

On macOS headless Chromium, keep the smoke script's default
`--browser-angle auto` or pass `--browser-angle metal`. Without Metal ANGLE the
adapter can lack `shader-f16`, and llama.cpp may abort in `ggml-webgpu` even on
`gpuLayers = 0` runs.

When `nGpuLayers > 0` and the GPU is not active, assets `v0.1.85+` add
the runtime note `gpu_unavailable:<reason>` (`no_webgpu`, `no_adapter`,
`adapter_missing_shader_f16` or `unknown`), and the `ComputeDevice.gpu` error
"loaded the model without GPU layers" names it. Chrome on Linux hides
`shader-f16` from NVIDIA adapters with a driver older than 615.71. At 0 GPU
layers the bridge no longer creates the WebGPU backend: on Firefox 160 (isolated
page, CPU, stories15M, 32 tokens) that is 640 to 762 tok/s against 10 tok/s before.

The speech smokes read the loaded runtime from the bridge, not from the
request. `chat-app-web-speech-to-text-webgpu-smoke` requires `isGpuActive()` to
be `true`, `-mem64-smoke` requires `llamadart.webgpu.core_variant` to be
`wasm64` on the CPU backend, and `-webgpu-mem64-smoke` requires both. In
`getModelMetadata()`, `llamadart.webgpu.n_gpu_layers` is the requested
`nGpuLayers`, not the layers offloaded: a 99-layer request on a browser without
WebGPU still reports `99` while `isGpuActive()` is `false`. When the mem64 core
cannot load, the bridge falls back to wasm32 and reports `wasm32`.

## Expected global

```js
window.LlamaWebGpuBridge = class LlamaWebGpuBridge {
  constructor(config) {}
};
```

## Required methods

`WebGpuLlamaBackend` can use these methods if present:

- `preflightCore()` when the constructor reports `supportsCorePreflight: true`
- `supportsRemoteFetchAbort()` when the constructor reports
  `supportsRemoteFetchAbort: true`

- `loadModelFromUrl(url, { nCtx, nThreads, nThreadsBatch, nBatch, nUbatch, nGpuLayers, nSeqMax, flashAttention, cacheTypeK, cacheTypeV, kvUnified, ropeFrequencyBase, ropeFrequencyScale, splitMode, mainGpu, useCache, forceRemoteFetchBackend, remoteFetchChunkBytes, loadMtp, speculativeRollbackTokenMax, progressCallback })`
- `prefetchModelToCache(url, { useCache, force, cacheName, progressCallback })`
- `isModelCached(url, { cacheName })` when the static cache query flag is true
- `evictModelFromCache(url, { cacheName })`
- `loadMultimodalProjector(url, { useCache, cacheName })` when the cache query
  flag is true. Older bridges take `loadMultimodalProjector(url)`.
- `unloadMultimodalProjector()`
- `supportsVision()`
- `supportsAudio()`
- `createCompletion(prompt, { nPredict, temp, topK, topP, minP, penalty, presencePenalty, penaltyPromptTokens, seed, grammar, grammarLazy, grammarTriggers, grammarRoot, thinkingBudget, speculativeDecoding, onToken, parts, signal })`
- `getCompletionCapabilities()`
- `loadDraftModel(url, { useCache, signal })`
- `unloadDraftModel()`
- `getLoraAdapterCapabilities()`
- `loadLoraAdapter(url, { useCache })`
- `setLoraAdapter(handle, scale)`
- `removeLoraAdapter(handle)`
- `clearLoraAdapters()`
- `tokenize(text, addSpecial)`
- `detokenize(tokens, special)`
- `stateSaveFile(path, tokens)`
- `stateLoadFile(path, tokenCapacity)`
- `stateSaveBytes(tokens)` and `stateLoadBytes(bytes, tokenCapacity)` for byte persistence
- `getStateIdentity()` (assets v0.1.103+)
- `getRerankingCapabilities()`, `createRerankingContext()` and
  `rerank(query, documents)` (API version 1, assets v0.1.115+)
- `getEmbeddingCapabilities()` (API version 1, assets v0.1.64+)
- `embed(input, { normalize })` (string or ordered content parts)
- `embedBatch(inputs, { normalize })`
- `getModelMetadata()`
- `getContextSize()`
- `cancel()`
- `dispose()`
- `applyChatTemplate(messages, addAssistant, customTemplate)`
- `getDecisionCapabilities()`
- `loadDecisionHead(url, { configJson })`
- `runDecision(handle, sequences)`
- `freeDecisionHead(handle)`
- `isGpuActive()`
- `getBackendName()`

## Capability gates

`WebGpuLlamaBackend` gates these options on runtime probes, not on an asset
tag:

- Cancelling a fetch-backed load needs a literal `true` on both
  `LlamaWebGpuBridge.supportsRemoteFetchAbort` and the instance's
  `supportsRemoteFetchAbort()`; without them a cancelled fetch-backed load logs
  a warning and ends when the transfer settles.

- `ModelParams.jsBackedModelStaging: true` requires a literal `true` on
  `LlamaWebGpuBridge.supportsJsBackedModelStaging` before construction. A
  worker missing the ready flag or a core missing staging ABI v3 rejects
  before model or projector fetch with `MODEL_STAGING_UNSUPPORTED`. Explicit
  opt-in disables automatic fetch-backed loading and rejects a forced
  fetch-backed request.
- Outside Dart's automatic size-based policy, omitting the option uses the
  bridge's browser default, including automatic staging on supported WebKit
  cores. An explicit
  `false` reaches the bridge even when it predates the probe. Dart checks
  `model_staging_js_backed` and `mmproj_staging_js_backed` in runtime notes
  after their respective loads and rejects an explicit setting that does
  not match.
- After each model load it calls `getCompletionCapabilities()` once. It sends
  a non-zero `minP` or `presencePenalty`, or a `thinkingBudget`, only when the
  probe reports that flag `true`; otherwise `generate` throws before calling
  the bridge. A missing method, a failed probe or a non-boolean flag counts as
  unsupported. Default values are sent as `null`, which older assets ignore.
  `generationCapabilities()`, read through `LlamaEngine.capabilities`,
  reports the same flags.
  Source: [llama-web-bridge#140](https://github.com/leehack/llama-web-bridge/pull/140)
  and [#144](https://github.com/leehack/llama-web-bridge/pull/144).
- Extended sampler controls use literal `true` flags from the same probe.
  `typicalP`, `topNSigma`, `xtc`, `dynatemp`, `mirostat`, `dry` and
  `logitBias` map to the public `SamplerControl` set. Only requested controls
  and their tuning fields go on the wire. Logit bias is a JavaScript record
  keyed by decimal token ID, so a negative-infinity ban survives worker
  cloning. Missing flags reject before generation. Dynamic temperature with
  a nonempty grammar, thinking budget, `ignoreEos` or token bans, and token
  bans with grammar or thinking budget, throw `LlamaUnsupportedException`.
- The same probe gates `ignoreEos` in direct and worker mode. Dart sends
  `ignoreEos: true` only on request and refuses it with a nonempty grammar.
  The bridge suppresses end-of-generation tokens in target sampling.
- Streamed token logprobs need bridge assets v0.1.112+ with a literal `true`
  from both `LlamaWebGpuBridge.supportsTokenLogprobs` and the loaded runtime's
  `getCompletionCapabilities().topLogprobs` flag. Dart requests raw sampled
  bytes through `onTokenLogprobs` and applies the native byte-based stop
  matcher before exposing the bytes and their logprobs. With no
  `topLogprobs` request it uses the existing `onToken` text path. Speculative
  decoding and missing support throw `LlamaUnsupportedException`.
- Lazy grammars and custom grammar roots require `lazyGrammar: true` from the
  same strict per-load probe (`v0.1.75+` assets). Missing/failed probes and
  non-boolean flags mean unsupported. `supportsLazyGrammar` reports the same
  result. Explicit lazy/custom-root requests reject before bridge dispatch on
  unsupported cores. Supported cores receive `grammarLazy`, `grammarRoot` and
  string-named `word`, `token`, `pattern`, `pattern-full` triggers in both direct
  and worker modes. Dart's word/token wire integers differ from the bridge's
  core integers, so they are never forwarded directly. Token triggers accept
  `token` or a numeric `value`; invalid/missing token ids reject as arguments.
  Empty whole-output patterns become `^$`, as native does. Empty word/pattern
  values and NUL text reject through the bridge's typed validators.
  With a supported lazy template grammar, the planner keeps its grammar,
  triggers and preserved tokens and sends no penalty prompt override. Older
  cores retain generic best-effort auto parsing and the existing override.
  A post-probe core capability rejection remains `LlamaUnsupportedException`.
  `web-lazy-grammar` checks real CPU Wasm activation and recovery in both
  runtimes. It does not qualify hardware WebGPU or LFM2 auto grammar (#1715).
- A core whose probe reports `penaltyPromptTokens: true` counts a text
  prompt without a `grammar` in the `penalty` and `presencePenalty` window, as
  native does. When `ToolChoice.auto` drops a lazy tool-call grammar, the
  engine marks the request and the backend sends `penaltyPromptTokens: false`,
  because native keeps that grammar and so never counts the prompt. On cores
  without the flag it sends nothing: they never count the prompt and never
  reject. `grammar` passes through unchanged; an empty string counts as a
  grammar there, so it is never normalized to `null`. No public capability
  reports this. Source:
  [llama-web-bridge#187](https://github.com/leehack/llama-web-bridge/pull/187).
- Assets v0.1.82+ can report `penaltyPromptTokensWithGrammar: true`.
  `BackendPromptPenaltyGeneration` uses that loaded-core probe and sends the
  matching opt-in only on its explicit text-only, attached-grammar route.
  The prompt seeds the penalty sampler without activating lazy grammar or
  reasoning. Missing, false and non-boolean probes, media, absent grammar and
  conflicting prompt exclusion reject before dispatch. Ordinary generation
  omits the new option; grammar defaults stay unchanged. A subsequent core
  capability refusal remains a typed `LlamaUnsupportedException`.
- Every `setLoraAdapter`, `removeLoraAdapter` and `clearLoraAdapters` call
  first checks that all five LoRA methods exist and that
  `getLoraAdapterCapabilities()` reports `apiVersion: 1` and
  `supported: true`; otherwise it throws `UnsupportedError`, which
  `LlamaEngine` reports as `LlamaUnsupportedException`. Each path is loaded
  once per model load and mapped to its bridge handle. `contextCreate`
  applies `ModelParams.loras` through the same calls after the model loads;
  when one fails it clears the adapters and throws, and `LlamaEngine` then
  frees the model. Source:
  [llama-web-bridge#142](https://github.com/leehack/llama-web-bridge/pull/142).
- Speculative decoding reads `speculativeDecoding` from the same probe, a map
  from llama.cpp strategy name to boolean. With no n-gram strategy `true`, no
  strategy is supported. Otherwise the n-gram strategies and `draft-mtp` count
  when `true`, `backendDefault` when `ngram-mod` does, and `draft-simple`,
  `draft-eagle3`, `draft-dflash` and `draft-dspark` when present as booleans
  and `loadDraftModel` and `unloadDraftModel` exist: the bridge reports them
  `true` only while a matching draft is loaded, and generation loads it. A
  request with another strategy throws `UnsupportedError` before calling the
  bridge. Before a draft-model generation the backend loads the draft URL
  unless it is loaded and the probe still reports the strategy, then probes
  again; if the strategy is still unreported it unloads the draft and throws
  `LlamaUnsupportedException`, as it does when `loadDraftModel` rejects a
  draft for the target's hidden size. `ModelParams.loadMtp` and a positive
  `speculativeRollbackTokenMax` are sent as load options. Source:
  [llama-web-bridge#153](https://github.com/leehack/llama-web-bridge/pull/153).

`test/e2e/webgpu/generation_features_e2e_test.dart` (local-only) checks these
gates against real assets and models; its header lists the setup.
`test/e2e/webgpu/dflash2_diffusion_e2e_test.dart` (local-only) checks the
`v0.1.117+` DFlash2 drafts, diffusion model refusal and trigger limit, and the
DFlash2 refusal on older assets.
`test/e2e/webgpu/bridge_runtime_fixes_e2e_test.dart` (local-only) checks the
`v0.1.67+` state-file, relative-URL and reload behavior, the `v0.1.69+`
truncated-snapshot rejection, the `v0.1.73+` string embedding rejections,
and the `v0.1.103+` state identity across model reloads in both runtimes.
Run `web-state-bytes-reload` for actual page reloads in Chromium with IndexedDB
and OPFS. During text generation, byte saves and loads wait in the bridge's
exclusive queue. Saves capture the resulting state. Loads replace it.
Call them when idle and pass the exact token sequence evaluated into the
cache. A mismatch can produce wrong output without an error. The worker
request timeout starts at dispatch after the exclusive queue admits the call.
State snapshots contain unencrypted conversation data. WASMFS staging,
worker transfer and optional rollback copies share the browser's memory budget.
The configured Wasm linear memory maxima are 4 GiB for wasm32 and 12 GiB for
memory64.

## Notes

- GGUF URL loads use `loadModelFromUrl`. A `WebModelSource` passes its
  browser objects to `loadModelFromSource`, `loadMultimodalProjector` or
  `loadDraftModel`. The matching `preflightCore()` flag must be the
  JavaScript boolean `true`. A single target uses `callerModelSource`;
  shard lists and caller-held companions use
  `callerModelSourceListsAndCompanions`. A v0.1.105 worker behind the
  pinned facade may support a single file and refuse shards and
  companions. Capability failures surface as `LlamaUnsupportedException`
  before file dispatch. [Browser file loading](https://llamadart.leehack.com/docs/guides/model-lifecycle#load-from-browser-files)
- The bridge comes from a preloaded `window.LlamaWebGpuBridge`, or from the
  internal `WebGpuLlamaBackend(bridgeScriptUrl: ...)` constructor, which is not
  exported from `package:llamadart`.
- Large model URL loads can use a worker-thread fetch-backed path to reduce
  contiguous `ArrayBuffer` pressure, but only after an explicit opt-in.
- With media parts the bridge reads its marker `<__media__>` and the
  placeholders it rewrites to it (`<image>`, `[IMG]`, `<|image|>`, `<img>`,
  `<|img|>`, `<|vision_start|><|image_pad|><|vision_end|>` and its
  `video_pad` form, `<audio>`, `<|audio|>`, `<|image_N|>`, `<|audio_N|>`) as
  a part wherever they are in the prompt, and the pinned assets have no
  option that turns this off. For a prompt that `LlamaEngine.create` rendered,
  `WebGpuLlamaBackend` writes `<__media__>` where each part was and puts a
  zero-width space after the first character of any such string in the rest,
  so a message that quotes one is not read as media. A prompt passed to
  `generate` goes to the bridge as written. A bridge option that takes the
  marker with the request would make the zero-width space unnecessary.
- Bridge runtimes can provide `llama_webgpu_core_mem64.js/.wasm`. When the
  page sets `__llamadartBridgeCoreModuleUrlMem64` and memory64 is preferred,
  the bridge tries the wasm64 core first and falls back to wasm32.

## Runtime globals read by `llamadart`

- `window.__llamadartBridgeAllowSingleThreadCore`: unset uses the single-thread
  core when threads are unavailable and warns once. `true` accepts it without
  a warning. `false` requires the threaded core.
- `window.__llamadartBridgeCoreModuleUrlSt` and
  `window.__llamadartBridgeWasmUrlSt` supply the single-thread wasm32 core.
  `window.__llamadartBridgeCoreModuleUrlMem64St` and
  `window.__llamadartBridgeWasmUrlMem64St` supply its memory64 variant.
- `window.__llamadartBridgeAllowAutoRemoteFetchBackend`: default `false`;
  streamed staging stays the default. `true` only for a controlled origin that
  serves valid GGUF byte ranges; it also lets Dart recovery paths retry with
  fetch-backed loading after a streamed staging failure.
- `window.__llamadartBridgeForceRemoteFetchBackend`: default `false`. `true`
  forces fetch-backed loading from the first attempt, for diagnostics only.
  Use a threaded core and a model origin that serves valid byte ranges.
- `window.__llamadartBridgeRemoteFetchChunkBytes`: positive integer bytes;
  default `4 * 1024 * 1024`, clamped to 4 KiB..16 MiB. Applies to fetch-backed
  loading.
- `window.__llamadartBridgeThreadPoolSize`: positive thread-count hint used to
  avoid pthread pool exhaustion; match the bridge build's `PTHREAD_POOL_SIZE`.
- `window.__llamadartBridgePreferMemory64`: memory64 preference when neither
  `ModelParams.preferMemory64` nor `ModelParams.modelBytesHint` decides.
- `window.__llamadartBridgeSpeechToTextSupported`: `true` enables typed
  Qwen3-ASR; required even for validated `v0.1.30+` assets.
- `window.__llamadartAllowSafariWebGpu`,
  `window.__llamadartBridgeAdaptiveSafariGpu`: see
  [Safari compatibility](#safari-compatibility).

## Request errors

Reranking version skew and unsupported models, contexts or GPU execution
surface as `LlamaUnsupportedException`. Invalid input maps to
`LlamaArgumentException`, and a failed RANK context switch maps to
`LlamaContextException`. The `RERANKING_INPUT_TOO_LARGE` code becomes
`LlamaInferenceException` with the pair index, token count and capacity when
available. Older cores report their 512 KiB UTF-8 limit when exceeded.
Cancellation and inference failures also surface as `LlamaInferenceException`.

`CORE_INPUT_TOO_LARGE` and the text embedding equivalent
`EMBEDDING_INPUT_TOO_LARGE` surface as `LlamaInferenceException` with advice
to shorten the input, except an oversized lazy-grammar trigger, which surfaces
as `LlamaArgumentException`. `WORKER_METHOD_UNSUPPORTED` surfaces as
`LlamaUnsupportedException` with asset update instructions. The media
embedding probe treats it as unavailable so legacy text embedding can continue.

With assets v0.1.92+, bridge `ModelStagingError` codes `MODEL_STAGING_UNSUPPORTED` and
`MODEL_TENSOR_SIZE_LIMIT_EXCEEDED` map to `LlamaUnsupportedException`.
Allocation and mount failures map to `LlamaModelException`, as does
`ModelTransferLengthError` with code `MODEL_TRANSFER_LENGTH_ERROR`.
Older bridge assets can report the transfer-length error without a code. Dart
recognizes the legacy name and response-size diagnostic together.
These failures surface before Dart's model retry policy and remain typed on
the first explicit projector load. The worker transports the name, message
and code. Dart redacts paths and URL secrets from error details.

A remembered projector restored after a worker restart can still trigger
another restart on a transfer-length failure. See
[llama-web-bridge#329](https://github.com/leehack/llama-web-bridge/issues/329).

With assets `v0.1.89+`, a model-dependent call after direct Wasm core
retirement surfaces `LlamaModelUnloadedException` when the bridge reports
`MODEL_UNLOADED_AFTER_CORE_ABORT`. Reload the model and any required
projector, draft model or LoRA adapters. The call that triggered retirement
still reports the original failure. Worker mode normally replaces the worker
and restores the model and its active LoRA adapters on demand. With assets
`v0.1.113+`, recovery also runs when a worker fails after delivering text or
token logprobs. The interrupted request reports the original failure. If the
recovery retry fails with an untyped load error, the bridge reports
`MODEL_UNLOADED_AFTER_WORKER_FALLBACK` and Dart throws
`LlamaModelUnloadedException`. A plain error message containing "aborted"
does not trigger the Dart load retry policy.

With assets `v0.1.96+`, a model the core rejects or cannot read rejects
`loadModelFromUrl()` with `Failed to load GGUF model` and no `core_abort`
note, and the core stays usable. The Dart load retry policy treats that
rejection as final: it names no memory phrase, so it restarts nothing and does
not advance the fallback ladder. Memory-pressure phrases, staging notes and
fetch-backed aborts still drive the restarts above. Older assets abort the core
on the same input and keep the `core_abort` handling.

Invalid WebGPU request arguments surface as `LlamaArgumentException`;
capability rejections remain `LlamaUnsupportedException`. `scoreNextToken`
keeps `RangeError` for int32 bounds and vocabulary errors, matching the
engine/native contract. Generation, embedding and scoring runtime failures
remain `LlamaInferenceException`; LoRA fetch failures remain `LlamaModelException`.

JS `TypeError` and `RangeError` alone cannot identify argument failures:
network/CORS fetches reject with `TypeError`, and stack/allocation failures can
be `RangeError`. The classifier requires an anchored validator message from the
pinned bridge and a JS error name of `TypeError`, `RangeError` or `Error` on
both direct and worker paths. Unknown messages retain the operation's fallback.
The allowlist covers these TypeError/RangeError emissions in the
[original validator JavaScript](https://github.com/leehack/llama-web-bridge-assets/blob/c1665e3c9a38b78c553806f590f7948b36c8d148/llama_webgpu_bridge.js):

| Lines | Validator prefixes / fields |
| --- | --- |
| [46–81](https://github.com/leehack/llama-web-bridge-assets/blob/c1665e3c9a38b78c553806f590f7948b36c8d148/llama_webgpu_bridge.js#L46-L81) | `CompletionOptions.minP`, `presencePenalty`; `thinkingBudget` object, `maxTokens`, `startTag`, `endTag`, `forcedMessage` |
| [86–149](https://github.com/leehack/llama-web-bridge-assets/blob/c1665e3c9a38b78c553806f590f7948b36c8d148/llama_webgpu_bridge.js#L86-L149) | `CompletionOptions.speculativeDecoding` object/strategies; integer fields `draftTokenMax`, `draftTokenMin`, `ngramSizeN`, `ngramSizeM`, `ngramMinHits`, `ngramMatch`, `ngramTokenMin`, `ngramTokenMax`; probabilities `minProbability`, `draftSplitProbability`; cache source/type/empty validators `ngramCacheStatic`, `ngramCacheDynamic` |
| [180–205](https://github.com/leehack/llama-web-bridge-assets/blob/c1665e3c9a38b78c553806f590f7948b36c8d148/llama_webgpu_bridge.js#L180-L205) | `ngramTokenMin` / `draftTokenMin` must-not-exceed limits |
| [471–483](https://github.com/leehack/llama-web-bridge-assets/blob/c1665e3c9a38b78c553806f590f7948b36c8d148/llama_webgpu_bridge.js#L471-L483) | `LoRA adapter handle`, `LoRA adapter scale` finite/float32 |
| [3728](https://github.com/leehack/llama-web-bridge-assets/blob/c1665e3c9a38b78c553806f590f7948b36c8d148/llama_webgpu_bridge.js#L3728), [7052](https://github.com/leehack/llama-web-bridge-assets/blob/c1665e3c9a38b78c553806f590f7948b36c8d148/llama_webgpu_bridge.js#L7052) | `LoRA adapter source` type |
| [1001–1014](https://github.com/leehack/llama-web-bridge-assets/blob/c1665e3c9a38b78c553806f590f7948b36c8d148/llama_webgpu_bridge.js#L1001-L1014), [4389–4400](https://github.com/leehack/llama-web-bridge-assets/blob/c1665e3c9a38b78c553806f590f7948b36c8d148/llama_webgpu_bridge.js#L4389-L4400) | `Next-token candidates` shape/int32, `Next-token scoring prompt`, `Next-token topK` int32 |

Completion sampling validation happens in the facade before routing
([line 6153](https://github.com/leehack/llama-web-bridge-assets/blob/c1665e3c9a38b78c553806f590f7948b36c8d148/llama_webgpu_bridge.js#L6153));
LoRA scale validation does too
([lines 7078–7079](https://github.com/leehack/llama-web-bridge-assets/blob/c1665e3c9a38b78c553806f590f7948b36c8d148/llama_webgpu_bridge.js#L7078-L7079)).
Runtime-side validators such as next-token candidate checks can pass through
`serializeWorkerError`, which sends only `error.message`
([lines 4558–4573](https://github.com/leehack/llama-web-bridge-assets/blob/c1665e3c9a38b78c553806f590f7948b36c8d148/llama_webgpu_bridge.js#L4558-L4573));
`BridgeWorkerProxy` reconstructs an ordinary `Error`
([lines 4705–4714](https://github.com/leehack/llama-web-bridge-assets/blob/c1665e3c9a38b78c553806f590f7948b36c8d148/llama_webgpu_bridge.js#L4705-L4714)).
The shared message allowlist preserves classification across that transport;
it does not infer argument provenance from a JS error name alone.

The v0.1.104+ sampler validators in
[`completion_options.ts`](https://github.com/leehack/llama-web-bridge/blob/5c11148b2009d86471914206d3e678e1de5d1373/js/src/internal/completion_options.ts)
and the known
[core validation failures](https://github.com/leehack/llama-web-bridge/blob/5c11148b2009d86471914206d3e678e1de5d1373/src/core/generation.inc#L585-L684)
use the same allowlist. A sampler capability refusal after worker recovery
still throws `LlamaUnsupportedException` and names the bridge floor.

The classifier is separate from operation fallbacks. Media embeddings map the
pinned API's stable `EmbeddingError.code` values to argument, unsupported and
inference exceptions, preserving known codes (including `EMBEDDING_INPUT_TOO_LARGE`
and `EMBEDDING_FAILED`) and the `aborted` runtime label without copying diagnostic
payloads. Unknown codes are omitted. The string path has no stable code, so
its v0.1.73+ rank-pooling and one-pass overflow rejections are matched on the
core's exact message, prefix included; any other message stays an inference
error. Reserved mixed-input media markers are
rejected as unsupported before dispatch, matching native.

Lazy-grammar option validators in the pinned facade
(`llama_webgpu_bridge.js`, `grammarTrigger` / `grammarOptions`) use the same
anchored argument allowlist in both runtimes. The core's exact invalid-grammar
and rejected-trigger messages map to `LlamaInferenceException`, matching native
grammar initialization failures. Worker transport retains these messages and
does not retry deterministic grammar errors on the main thread.
