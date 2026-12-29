---
title: WebGPU bridge for browser inference
sidebar_label: WebGPU bridge
description: Add the llamadart WebGPU bridge to a Flutter Web app, check browser readiness, size models for memory64, and read fallback and troubleshooting behavior.
---

On the web, `llamadart` runs GGUF models through an external JavaScript
bridge that wraps llama.cpp. The bridge uses WebGPU when the browser and device
support it and runs on the WebAssembly CPU path otherwise. `.litertlm` models
use `@litert-lm/core` instead; see
[Support matrix](./support-matrix#features-by-runtime).

:::warning Experimental web runtime
Treat WebGPU as a runtime capability, not a compile-time promise: a browser can
load the app and still lack an adapter, device features, memory headroom or
compatible bridge assets for a given model.
:::

Invalid WebGPU request arguments throw `LlamaArgumentException`;
`scoreNextToken` vocabulary and int32 bounds retain `RangeError`. Unsupported
capabilities throw `LlamaUnsupportedException`. Runtime generation, embedding
and scoring failures throw `LlamaInferenceException`; LoRA fetch failures remain
`LlamaModelException`.

`device: ComputeDevice.gpu` requires a WebGPU adapter and active GPU layers
after load. The bridge ignores negative `mainGpu` values, including with
`splitMode: ModelSplitMode.none`, and keeps the default GPU index; use
`device: ComputeDevice.cpu` to request the WebAssembly CPU runtime.

## Requirements

| Browser | Minimum | Notes |
| --- | --- | --- |
| Chrome, Chromium, Edge | 128 | Assets `v0.1.105+` fix a WebGPU shader abort on Chromium 134–143. Chromium 144+ can use subgroup shaders on supported adapters. |
| Firefox | 129 | WebGPU can depend on browser configuration. |
| Safari | 17.4 | GPU generation can be unstable with older bridge assets. |

- **Secure context**: serve from `https://`, `http://localhost` or
  `http://127.0.0.1`. WebGPU is unavailable on other insecure origins.
- **Cross-origin isolation**: send these headers from the app origin so the
  bridge can run worker threads:

  ```http
  Cross-Origin-Opener-Policy: same-origin
  Cross-Origin-Embedder-Policy: require-corp
  ```

  `require-corp` is the portable choice. `Cross-Origin-Embedder-Policy:
  credentialless` isolates the page in Chromium-based browsers only: Safari 27
  reports `crossOriginIsolated === false` with it and `true` with
  `require-corp` ([#1025](https://github.com/leehack/llamadart/issues/1025)).
  Pages with neither cross-origin isolation nor usable `SharedArrayBuffer` use the
  [single-thread GGUF core](#single-threaded-gguf-without-isolation)
  with matching bridge assets v0.1.93+.

A supported browser version does not guarantee that a GGUF loads with WebGPU
offload; the GPU, driver, OS, flags and memory pressure all matter.

Which GGUF core a page gets depends on whether it can share Wasm memory with
workers:

```mermaid
flowchart TD
    Load["GGUF load"] --> Shared["Can the page post shared Wasm memory to workers?<br/>Cross-origin isolation or a usable SharedArrayBuffer"]
    Shared -->|"Yes"| Threaded["Threaded core"]
    Shared -->|"No"| Policy["__llamadartBridgeAllowSingleThreadCore"]
    Policy -->|"Unset"| Single["Single-thread core, one console warning"]
    Policy -->|"true"| Quiet["Single-thread core, no warning"]
    Policy -->|"false"| Fail["LlamaUnsupportedException naming the COOP/COEP headers"]
```

## Add the bridge to your app

`llamadart` does not inject the bridge script. The app must load it in
`web/index.html` before the first model load. Serve the bridge assets from the
app origin: the bridge core starts its worker threads from its own URL, and a
cross-origin isolated page cannot start workers from a CDN URL.

From the app root, run:

```bash
dart run llamadart:web_setup
```

It downloads the bridge assets your `llamadart` version pins from
the `llama-web-bridge` npm package through jsDelivr
([Pinned bridge assets](#pinned-bridge-assets)) into `web/webgpu_bridge/`,
checks every file against the release manifest whose SHA-256 the package pins,
and adds a marked bootstrap block to `web/index.html` before
`flutter_bootstrap.js`. Files that already match are kept and an up-to-date
`index.html` is left alone, so rerun it after each `llamadart` upgrade; a page
set up with `--image` keeps its image files on that plain rerun. Nothing is
replaced unless it verifies.

| Option | Effect |
| --- | --- |
| `--web-dir <dir>` | Web directory of the app; default `web` |
| `--no-index-html` | Fetch the assets but leave `index.html` unchanged |
| `--image` | Also vendor and verify the opt-in image generation files ([below](#image-generation-assets)) |
| `--check` | Verify the assets and bootstrap offline and change nothing; exits `1` with each problem, for CI before `flutter build web`. A bootstrap that names the image URLs is checked with the image files, and its repair command then includes `--image` |

Switching from a hand-written loader such as the
[manual setup](#manual-setup) snippet: remove that `<script>` block first. The
tool refuses a page with a `<script>` whose `src` or inline `import` names
`llama_webgpu_bridge.js`, or that assigns `LlamaWebGpuBridge` (also as
`window.LlamaWebGpuBridge` or `window["LlamaWebGpuBridge"]`) outside its own
block, and quotes the line, because a second loader loads the bridge twice and
a failing one makes model loads fail. A `<link rel="modulepreload">` or plain
text mention is not a loader. It cannot see a loader inside an external
JavaScript file, so remove such a loader yourself. To keep your own loader,
pass `--no-index-html`.

The tool itself makes no network requests for `--check`, but `dart run` may
first run llamadart's native build hooks, which download the native runtimes
for the host into the pub cache when it is cold.

It exits `64` for a usage error, `66` when the web directory or `index.html`
is missing, and `1` for a failed download, a checksum mismatch, a page that
already loads the bridge, or a page with neither a `flutter_bootstrap.js`
script outside a comment nor `</head>`. Nothing is downloaded when
`index.html` cannot be patched. If the bridge module
then fails to load in the browser, the generated bootstrap sets
`__llamadartBridgeLoadError`, so the first model load throws
`LlamaUnsupportedException` at once instead of waiting.

### Image generation assets

The pinned bridge assets include a separate worker-only image generation
entry. `dart run llamadart:web_setup --image` vendors it next to the chat
assets, with the same manifest check: `llama_webgpu_image_bridge.js`, its
worker and `.d.ts`, and the stable-diffusion.cpp core `sd_webgpu_core.js` and
`sd_webgpu_core.wasm` (about 46 MB). It adds
`window.__llamadartImageBridgeModuleUrl`, `...WorkerUrl`, `...CoreModuleUrl`
and `...WasmUrl` to the bootstrap block and loads nothing at startup. On a page
that never used `--image`, no image file is downloaded or advertised. Once the
bootstrap names the image URLs, a plain `web_setup` run keeps vendoring,
verifying and advertising the image files, so the rerun after an upgrade needs
no flag; delete the marked block from `index.html` to drop image generation.

The core is too large for jsDelivr's GitHub route (20 MB per file), so these
files come only from the `llama-web-bridge` npm package of an official stable
release. The tool refuses a custom asset repository or a preview tag, a
manifest that lists no image files, and a manifest that does not advertise
worker image generation, before it writes anything.

`ImageGenerationEngine` loads the files on the web, through the bridge's
worker-only `LlamaWebGpuImageBridge`, which a page needs cross-origin
isolation to start; see [Web image generation](../guides/image-generation#web).
The image bridge is separate from the chat bridge, so a page can use both.

### Single-threaded GGUF without isolation

Run `dart run llamadart:web_setup` to install the matching wasm32 and memory64
single-thread assets (v0.1.93+). When a non-isolated page cannot post shared
Wasm memory to workers, GGUF loads automatically use the single-thread core
and warn once in the console about lower performance. A non-isolated page
with usable `SharedArrayBuffer` uses the threaded core.

Set `window.__llamadartBridgeAllowSingleThreadCore = true` before the first
model load to accept the single-thread core without a warning. Set it to
`false` to require the threaded core. If threads are unavailable, the load
throws `LlamaUnsupportedException` with the COOP/COEP headers to serve.
The flag also accepts boolean aliases such as `'false'`, `'0'`, and `0`.

The bridge initializes the selected core before fetching the GGUF. Missing
core assets or an older bridge or worker produce `LlamaUnsupportedException`
with instructions to refresh the assets or enable COOP/COEP. In
`getMetadata()`, check `llamadart.webgpu.runtime_notes` for the
`core_preflight_variant`, `core_preflight_threading` and
`core_preflight_fallback` entries. The bridge reports the loaded width in
`llamadart.webgpu.core_variant` and the execution mode in
`llamadart.webgpu.execution`.

The core uses one CPU thread. GPU layers can still be offloaded on a browser
with a suitable WebGPU adapter. Fetch-backed loading requires pthreads and
a browser worker. Automatic loading uses streamed staging on this core, and
forcing fetch-backed loading throws `LlamaUnsupportedException`. Model size
limits depend on the address space, context, GPU memory and browser. Select
memory64 when available for larger files. Safari uses wasm32.

See the [DartPad GGUF example](../examples/dartpad-gguf) for a Dart bootstrap
that imports the bridge and sets absolute asset URLs in the preview.dartpad.dev
iframe.

### Manual setup

Without the tool, download the assets into `web/webgpu_bridge/`, with `TAG`
set to the tag in [Pinned bridge assets](#pinned-bridge-assets):

```bash
TAG=vX.Y.Z
mkdir -p web/webgpu_bridge
for f in llama_webgpu_bridge.js llama_webgpu_bridge_worker.js \
         llama_webgpu_core.js llama_webgpu_core.wasm \
         llama_webgpu_core_mem64.js llama_webgpu_core_mem64.wasm; do
  curl -fL -o "web/webgpu_bridge/$f" \
    "https://cdn.jsdelivr.net/npm/llama-web-bridge@${TAG#v}/dist/$f"
done
```

This loop does not verify checksums. In a llamadart checkout,
`scripts/fetch_webgpu_bridge_assets.sh` with
`WEBGPU_BRIDGE_OUT_DIR=<app>/web/webgpu_bridge` does the same and verifies
them. Set `WEBGPU_BRIDGE_CDN_BASE` to use a custom download base URL.

For pages without usable shared memory, also download
`llama_webgpu_core_st.js/.wasm` and `llama_webgpu_core_mem64_st.js/.wasm` from
the same tag. Set
`__llamadartBridgeCoreModuleUrlSt` to the wasm32 loader URL. Configure the
matching Wasm and memory64 URLs as needed.

Then load the bridge in `web/index.html`, before `flutter_bootstrap.js`:

```html
<script type="module">
  try {
    const base = new URL('webgpu_bridge/', document.baseURI);
    window.__llamadartBridgeCoreModuleUrlMem64 =
      new URL('llama_webgpu_core_mem64.js', base).href;
    // Supply these URLs for pages without usable shared memory.
    window.__llamadartBridgeCoreModuleUrlSt =
      new URL('llama_webgpu_core_st.js', base).href;
    window.__llamadartBridgeWasmUrlSt =
      new URL('llama_webgpu_core_st.wasm', base).href;
    window.__llamadartBridgeCoreModuleUrlMem64St =
      new URL('llama_webgpu_core_mem64_st.js', base).href;
    window.__llamadartBridgeWasmUrlMem64St =
      new URL('llama_webgpu_core_mem64_st.wasm', base).href;
    window.__llamadartBridgeSpeechToTextSupported = true;
    const mod = await import(new URL('llama_webgpu_bridge.js', base).href);
    window.__llamadartBridgeAdaptiveSafariGpu =
      mod.LlamaWebGpuBridge.supportsSafariAdaptiveGpu === true;
    window.LlamaWebGpuBridge = mod.LlamaWebGpuBridge;
  } catch (error) {
    window.__llamadartBridgeLoadError = String(error);
  }
</script>
<script src="flutter_bootstrap.js" async></script>
```

- `__llamadartBridgeCoreModuleUrlMem64` enables the memory64 core; without it
  only the 32-bit core loads.
- `__llamadartBridgeSpeechToTextSupported` opts into Qwen3-ASR; set it only
  for assets that include Qwen3-ASR, such as the pinned ones.
- `__llamadartBridgeAdaptiveSafariGpu` lets Safari keep GPU layers when the
  assets support the adaptive probe.

At model load, `llamadart` waits up to 12 seconds for
`window.LlamaWebGpuBridge`, and stops early once `__llamadartBridgeLoadError`
is set. If the bridge never appears, the load throws `LlamaUnsupportedException`
whose message contains
`Web bridge is unavailable. Ensure LlamaWebGpuBridge assets are loaded and reachable.`
or `Web bridge is unavailable: <load error>`.

`example/chat_app/web/index.html` is a fuller bootstrap: CDN-first loading with
local fallback and a readiness promise. A cross-origin isolated page cannot
start bridge workers from a CDN, so serve the assets from your app origin; see
[`doc/webgpu_bridge.md`](https://github.com/leehack/llamadart/blob/main/doc/webgpu_bridge.md).

## Check readiness

Run the [browser setup report](./diagnose-setup#browser--webgpu-setup-report)
from the affected app after bridge bootstrap settles:

```dart
import 'package:llamadart/llamadart.dart';

Future<void> checkWebSetup() async {
  final report = await collectLlamaWebSetupReport();
  print(report.toText());
}
```

The llama.cpp row describes the observed GPU and threading prerequisites and
lists relevant fixes. Use `toJson()` for issue reports. An `OK` row
covers browser setup. Core startup, served files and models need separate
verification.

For a first load, use a small quantized GGUF, `contextSize` of `2048` or less,
and `gpuLayers: 0` to prove CPU loading before raising GPU offload.

## Model size and memory64

The 32-bit core has a 4 GiB address space, which must also hold the KV cache
and intermediate buffers. `llamadart` selects the 64-bit (memory64) core when
`ModelParams.preferMemory64` is `true`, or when it is `null` and
`ModelParams.modelBytesHint` is at least 2 GiB. `false` selects the 32-bit
core, though a load that aborts or runs out of memory on it is retried on
memory64. Otherwise, the pinned bridge starts on memory64 whenever
`__llamadartBridgeCoreModuleUrlMem64` is set, as in the snippet above; set
`window.__llamadartBridgePreferMemory64 = false` to start on the 32-bit core
instead. Pass the total GGUF size in bytes when you know it. For a split
GGUF, add the sizes of all shards.

```dart
await engine.setModel(
  LlamaModel(ModelSource.parse(modelUrl)),
  params: const ModelParams(
    modelBytesHint: 3043927168,
    contextSize: 2048,
  ),
);
```

Pass the size up front: the retry from wasm32 to wasm64 after an out-of-memory
failure is slower and best-effort. Both fields apply only on the web and need
the memory64 core URL from
[Add the bridge to your app](#add-the-bridge-to-your-app). Qwen3-TTS needs
memory64.

The core choice for a GGUF load, from the first rule that applies:

```mermaid
flowchart TD
    Explicit["ModelParams.preferMemory64"] -->|"true"| Mem64["memory64 core"]
    Explicit -->|"false"| W32["32-bit core"]
    Explicit -->|"null"| Hint["modelBytesHint of at least 2 GiB?"]
    Hint -->|"Yes"| Mem64
    Hint -->|"No or unset"| Bridge["Bridge default"]
    Bridge -->|"memory64 core URL set and __llamadartBridgePreferMemory64 not false"| Mem64
    Bridge -->|"Otherwise"| W32
    W32 -->|"Aborts or runs out of memory"| Mem64
```

## JS-backed model and projector staging

Use `ModelParams.jsBackedModelStaging` or `LlamaCppModelParams.jsBackedModelStaging`:

- Omit it or pass `null` to use JavaScript-backed staging on Chromium when
  v0.1.93+ assets confirm a memory64 core and you supply a positive
  `modelBytesHint` of at most 4 GiB. Both single-thread and threaded cores
  support this default with or without Cache Storage. On a confirmed wasm32
  single-thread core with staging-capable assets, hints above 960 MiB through
  3.75 GiB also enable JavaScript-backed staging. A larger hint on that core raises
  `LlamaUnsupportedException` before downloading. Use a browser with memory64
  or choose a smaller GGUF. If `preferMemory64` is `false`, unset it or set it
  to `true` on a browser with memory64. Sharding can help when it reduces
  per-file or tensor allocations, and the 3.75 GiB check still applies to the
  total hint. Actual load capacity also depends on tensor sizes, memory and
  context settings.
  The 4 GiB limit on automatic staging guards cores from before bridge
  v0.1.94, which preflight cannot tell apart. Maintainer runs with the pinned
  assets on Chromium 141 and 160 loaded a 5.5 GB GGUF whose 4 GiB + 128 KiB
  tensor holds a weight past 4 GiB, with an under-reported hint, an accurate
  hint and `jsBackedModelStaging: true`. Larger hints still opt out of automatic
  staging.
  Other loads use the bridge's browser policy, including automatic staging on
  supported WebKit cores.
- Pass `true` to require JavaScript-backed staging for the GGUF and projector.
  This needs matching v0.1.92+ bridge and worker scripts and a core with
  staging ABI v3 or later.
  Forced fetch-backed loading is incompatible, and automatic fetch-backed
  loading is disabled.
- Pass `false` to disable JavaScript-backed staging, including on WebKit.
  Dart accepts this setting on older bridges and verifies the reported mode.

JavaScript-backed staging moves the download buffer out of Wasm linear memory.
Split GGUFs and projectors stage data in 64 MiB JavaScript chunks and release the
staged files after load. An eligible single-file GGUF on a staging ABI v4 core
can keep weights in one mapped Wasm heap block when mmap is enabled, mlock is
off, and at most one GPU layer is effective. With `v0.1.104+` assets, a load
that finds no WebGPU device has no effective GPU layers. The download and native
tensor load still require memory. Budget for both JavaScript and Wasm memory,
plus GPU allocations when offloading. The wasm32 path still enforces a 4 GiB
tensor payload limit.

An explicit projector load stops on a typed transfer-length failure. Restoring
a previously loaded projector after a worker restart can still trigger another
restart. See [llama-web-bridge#329](https://github.com/leehack/llama-web-bridge/issues/329).

## Cancel a streamed GGUF load

Pass a `ModelDownloadCancelToken` in `ModelLoadOptions` to
`LlamaEngine.load` or `setModel`. Cancelling aborts the streamed download
or staging, releases the partial load, and settles with `LlamaStateException`.
Wait for the load to settle before reusing the engine. Disposing the engine
also aborts a streamed transfer and waits for its cleanup.

For the opt-in WasmFS fetch backend, a bridge-owned worker with matching
bridge and threaded core assets `v0.1.99+` stops the in-flight transfer on a
cancel token, `cancelGeneration()` or disposal. With bridge assets
`v0.1.101+`, llamadart checks the selected core and warns at cancel time if an
older core cannot stop the transfer. The load waits for the transfer to
settle, then throws `LlamaStateException` without retrying. Run
`dart run llamadart:web_setup` to install matching assets. Use streamed
staging on a single-thread page. An application-owned worker is blocked
during the transfer and cannot interrupt it.

## What differs from native

The feature-by-runtime table is in the
[support matrix](./support-matrix#features-by-runtime). On WebGPU:

- Bridge assets with `supportsCompletionUsage` report `length`
  when generation reaches a token, context or media cap. `create` preserves
  that finish reason, and `sendWithTools` returns `truncated` and rolls back
  the turn. Cancellation and normal stops retain their existing outcomes.
  Older assets or a missing termination signal cannot establish truncation.
  The bridge does not distinguish which cap was reached.
- Text-to-speech returns complete PCM only: `TextToSpeechRequest.streamAudio`
  throws `LlamaUnsupportedException`
  ([Streaming audio](../guides/text-to-speech#streaming-audio)).
- Lazy grammars and custom `grammarRoot` require the loaded core's
  `lazyGrammar` probe (`v0.1.75+` assets). Supported runtimes forward
  `grammarLazy`, word/pattern/pattern-full/token triggers and the root.
  Otherwise explicit lazy/custom-root requests throw `LlamaUnsupportedException`,
  and ordinary `ToolChoice.auto` retains best-effort parsing without its lazy
  grammar ([Tool calling](../guides/tool-calling#tool-choice-semantics)).
- Diffusion language models (LLaDA, Dream) support embeddings. With `v0.1.117+`
  assets, text generation and next-token scoring throw
  `LlamaUnsupportedException`. Older assets cannot identify these models and
  return meaningless text.
- With `v0.1.117+` assets, a lazy-grammar string trigger is limited to 4096
  UTF-8 bytes. A longer one throws `LlamaArgumentException` and the model stays
  loaded. Older assets accept some longer triggers (direct mode, and worker
  mode just above the limit). Built-in chat handlers are unaffected.
- Speculative decoding needs bridge assets whose
  `getCompletionCapabilities()` reports `speculativeDecoding` strategies:
  [llama-web-bridge#153](https://github.com/leehack/llama-web-bridge/pull/153).
  A strategy the loaded assets do not report throws
  `LlamaUnsupportedException`. With such assets:
  - Each strategy runs llama.cpp's `--spec-type` of the same name, validated
    as on native. `backendDefault` and `speculativeDecoding: true` run
    `ngram-mod`, as on native.
  - `draftModel` accepts a URL or a [caller-held file](../guides/model-lifecycle#load-from-browser-files).
    A `ModelSource.path` is a URL relative to the document, or a `blob:` URL.
    The bridge holds one draft
    model: the first generation that needs it loads it. URL loads can use
    Cache Storage. A draft stays loaded until another draft replaces it
    or a model loads. Cancelling the generation cancels the load. A draft
    that cannot run the requested strategy, or an EAGLE3 or DFlash draft
    built for another hidden size, is not kept and throws
    `LlamaUnsupportedException`; one the bridge cannot fetch or load throws
    `LlamaModelException`. A draft context that does not fit, such as an
    EAGLE3 draft at `nBatch`/`nUbatch` 2048 on wasm32, throws
    `LlamaUnsupportedException` naming smaller batches or memory64, and the
    target model stays usable
    ([llama-web-bridge#198](https://github.com/leehack/llama-web-bridge/pull/198)).
  - `draftDflash` also runs a DFlash2 draft, as native does, with `v0.1.117+`
    assets. Older assets throw `LlamaUnsupportedException`. LiliCorr drafts
    throw `LlamaUnsupportedException`. In our Web tests DFlash2 was slower than
    no drafting on both CPU and WebGPU (WebGPU on an M4 Max with LFM3-1.7B:
    about 1.5 times at `draftTokenMax: 3`, 4 to 4.5 times at 15), so measure
    before enabling it.
  - `mtp` runs the model's own MTP layers, so load the model with
    `ModelParams(loadMtp: true)`; an MTP `draftModel` throws
    `LlamaUnsupportedException`.
  - The n-gram cache paths are URLs, sent only with `ngram-cache`, as native
    uses them only there. The bridge never writes the dynamic cache back.
  - A model with recurrent state, such as Qwen3.5, needs
    `ModelParams.speculativeRollbackTokenMax` of at least the draft length for
    `mtp` and the draft-model strategies. N-gram strategies need none: the
    bridge replays accepted tokens after a rejection.
  - N-gram sizes above 65535 throw `LlamaArgumentException`.
  - The draft and acceptance counts are not reported:
    `LlamaEngine.getPerformanceContext()` returns null on WebGPU.
- `presencePenalty`, `minP` and `thinkingBudget` need bridge assets whose
  `getCompletionCapabilities()` reports them; runtime LoRA (`setLoraSource`,
  `removeLoraSource`, `clearLoras`) and `ModelParams.loras` need assets whose
  `getLoraAdapterCapabilities()` reports support. Where the probes do not report
  them, a non-zero `presencePenalty` or `minP`, any `thinkingBudget`,
  every LoRA call and a load with `ModelParams.loras` throw
  `LlamaUnsupportedException`.
  `LlamaEngine.capabilities` reports the completion capabilities of the
  loaded assets. The capabilities come from
  [llama-web-bridge#140](https://github.com/leehack/llama-web-bridge/pull/140),
  [#144](https://github.com/leehack/llama-web-bridge/pull/144) and
  [#142](https://github.com/leehack/llama-web-bridge/pull/142).
- Typical-p, top-n-sigma, XTC, dynamic temperature, Mirostat, DRY and logit
  bias require the matching loaded-core flags on bridge assets v0.1.104+.
  Check `(await engine.capabilities).samplerControls` after loading. A missing
  flag throws `LlamaUnsupportedException`. Dynamic temperature is unavailable
  with grammar, thinking budget, `ignoreEos` or token bans. The Web text sampler
  does not apply native llama.cpp's model-suppressed token list.
  [Sampler options](../configuration/runtime-parameters#sampler-controls).
- `GenerationParams(ignoreEos: true)` needs bridge assets v0.1.97+ whose
  loaded core reports `ignoreEos`. Check
  `(await engine.capabilities).supportsIgnoreEos` after loading. A missing
  flag or a nonempty grammar throws `LlamaUnsupportedException`.
- Repeat and presence penalties count a text prompt without a grammar (the
  probe reports `penaltyPromptTokens`), as native llama.cpp does. `ToolChoice.auto` requests that skip the lazy tool-call
  grammar keep the prompt out, as native does under that grammar
  ([llama-web-bridge#187](https://github.com/leehack/llama-web-bridge/pull/187)).
  A thinking budget is text-only. As on native llama.cpp, a thinking budget keeps an
  eager grammar applied through the thought when its root takes it (`think-body`
  or `seed-thought`, as in `responseFormat` and required tool calls) and pauses
  every lazy and every other grammar until reasoning ends; the former needs assets whose probe reports
  `thinkingBudgetPauseGrammar` (`v0.1.84+`) and throws `LlamaUnsupportedException`
  without it. An implicit thinking budget end on thinking-capable
  Qwen3-Coder XML requires a core reporting `thinkingBudgetMultiEnd`
  (`v0.1.87+`). The tool opener ends the budget while generation
  continues into the call. Supply an explicit `endTag` for a single end
  on older cores. A LoRA adapter is a `ModelSource` whose URL the bridge downloads once
  per model load (a `ModelSource.path` is a URL relative to the document, or a `blob:` URL), through Cache Storage unless the URL carries credentials; reload
  adapters after loading another model. An aLoRA adapter throws
  `LlamaUnsupportedException`, and an adapter the bridge cannot load, such as
  one made for another base model, throws `LlamaModelException`.
- A stop sequence equal to a `preservedTokens` entry is ignored, as on native
  llama.cpp.
- State files live in the bridge's WASMFS virtual filesystem and do not
  survive a page reload. Loading a missing state file throws
  `LlamaStateException` and the runtime stays usable; a truncated state
  snapshot rejects too and the current context state is kept. With `v0.1.103+` assets,
  `stateIdentity()` reports the loaded Wasm core build and context digest in
  both direct and worker mode.
- Bridge assets `v0.1.114+` use transposed V when `flashAttention: auto`
  falls back to disabled on WebGPU without subgroups, avoiding a transpose
  per layer and token during decode. States saved under that fallback on
  older assets have the old layout. A stored `LlamaStateIdentity` from the
  earlier build fails `matches()` against the new Wasm build identity.
  Trying to load an older auto-fallback state into the corrected context
  throws `LlamaStateException`. Evaluate the original prompt again and save
  a new state.
- A character split across tokens, including at the start of a response,
  streams once complete instead of as a wrong character, and `detokenize`
  returns U+FFFD for invalid bytes or an incomplete tail instead of wrong
  characters. A tail still incomplete when generation ends becomes U+FFFD,
  `detokenize` keeps a leading U+FEFF, and output after a NUL byte is
  delivered
  ([llama-web-bridge#177](https://github.com/leehack/llama-web-bridge/pull/177)).
- In worker mode, `cancel()` right after a call starts stops it instead of
  letting it run to the end, and a bare `cancel()` streams the pieces generated
  before the worker yields, so they add up to the returned text
  ([llama-web-bridge#179](https://github.com/leehack/llama-web-bridge/pull/179),
  [#181](https://github.com/leehack/llama-web-bridge/pull/181)).
- Text containing U+0000 is not truncated at the NUL in tokenize, embed,
  score and prompts, and speech text containing U+0000 is rejected
  ([llama-web-bridge#184](https://github.com/leehack/llama-web-bridge/pull/184),
  [#190](https://github.com/leehack/llama-web-bridge/pull/190)).
- Use [`LlamaReranker`](../guides/reranking) with `gpuLayers: 0` and bridge
  assets v0.1.115+. CPU Wasm reranking works in direct and worker
  runtimes. A WebGPU-loaded reranker throws `LlamaUnsupportedException`.
- `embed` and `embedBatch` on a rank-pooled reranker throw
  `LlamaUnsupportedException`, and input that exceeds the micro-batch where it
  must fit one pass throws `LlamaEmbeddingInputTooLongException`, as on native
  ([llama-web-bridge#194](https://github.com/leehack/llama-web-bridge/pull/194)).
- The runtime fetches the model and projector itself. `ModelSource.parse`
  takes a remote `https://` URL; a `ModelSource.path` is a URL relative to the
  document, or a `blob:` URL. `download` must stay at its defaults, and
  `onProgress` reports a fraction from 0 to 1: with a projector, the model
  fetch fills the first half and progress reaches 1 once the projector has
  loaded. An uncached model's progress follows its download, and a
  cancelled or failed load leaves nothing in Cache Storage
  ([llama-web-bridge#195](https://github.com/leehack/llama-web-bridge/pull/195)).
  Chromium Incognito windows and other off-the-record profiles keep Cache
  Storage in memory and reject entries of 256 MiB or more, so a larger model
  still loads but logs `Model was not cached` and is fetched again on every
  load.
- `LlamaEngine.scoreNextToken(...)` needs assets that support it; others
  report `supportsNextTokenScoring == false`.

## Fallback behavior

Before failing a load, the web backend retries with safer settings:

- If GPU layers were requested, it retries on CPU (`nGpuLayers = 0`), first at
  the same context size, then at smaller ones.
- It steps the context size down through bounded candidates when the browser
  cannot fit the requested context.
- Qwen3.5-0.8B WebGPU loads are capped to a small GPU-layer count unless CPU is
  requested.
- With older Safari bridge assets, it forces CPU unless the assets support the
  adaptive Safari GPU probe or `window.__llamadartAllowSafariWebGpu = true`.
- It retries on the other core (wasm32 or wasm64) when bridge metadata points
  to an interop or memory-pressure failure. A large wasm32 staging abort is
  treated as memory pressure and retried on wasm64 when available.
- Fetch-backed loading is off by default and never used for retries unless the
  page opts in (see [Advanced overrides](#advanced-overrides)).
- Qwen3-TTS retries a failed worker WebGPU
  synthesis once on the main thread with the cached model and projector bytes.
  Eligible WebGPU errors and generic worker timeouts retry with CPU-only
  settings; the exact `worker request timeout` and `worker init timeout`
  errors keep the original GPU offload. Models already on CPU are not retried,
  cancellation wins over recovery, and other errors propagate unchanged. The
  retry is slower, does not loop, and does not make up for too little browser
  memory; see the
  [bridge recovery contract](https://github.com/leehack/llama-web-bridge/blob/fe1b70c86eb96f2932a50606e50583dff1222128/docs/api.md#synthesizespeechoptions).

Worker requests have a two-minute budget by default. An
`embed` or `embedBatch` with image or audio parts gets 10 minutes per input
instead, and `embedBatch` restarts the budget after each finished input.
`workerRequestTimeoutMs` overrides both.

When retries run out, the load throws an error with runtime hints such as
`core`, `source`, `nThreads`, `nGpuLayers`, `cache` and bridge `notes`.

## Troubleshooting map

| Symptom | Likely class | Next check |
| --- | --- | --- |
| `Web bridge is unavailable` | Bridge not loaded | Run `dart run llamadart:web_setup --check`, then [Add the bridge to your app](#add-the-bridge-to-your-app); check `window.__llamadartBridgeLoadError` and asset URLs. |
| `navigator.gpu` missing or no adapter | Browser or device | Use a secure context, update browser and drivers, or run CPU or native. |
| `thread constructor failed`, `error 138`, or `Browser runtime blocked worker thread creation` | Cross-origin isolation | Send COOP/COEP headers and check `window.crossOriginIsolated`, or install the single-thread assets for streamed staging. |
| Memory, OOM, `bad_alloc` or abort during load | Model or config pressure | Reduce model size, context, threads or GPU layers; use memory64. |
| Safari forces CPU | Safari safeguard | Set `__llamadartBridgeAdaptiveSafariGpu` from the loaded assets, or `__llamadartAllowSafariWebGpu` for testing. |
| Works on `localhost` but not hosted | Deployment | Check base href, asset paths, COOP/COEP headers and service-worker cache. |
| `MODEL_STAGING_UNSUPPORTED` | Missing staging capability in the bridge, worker or core | Run `dart run llamadart:web_setup` with matching v0.1.92+ assets. |
| `MODEL_TENSOR_SIZE_LIMIT_EXCEEDED` | An individual tensor or the combined tensor data exceeds the wasm32 4 GiB limit | Use `preferMemory64: true` on a browser with memory64 support. |
| `MODEL_STAGING_ALLOCATION_FAILED` | JavaScript staging allocation failed | Close other memory-intensive pages or use a smaller model. |
| `MODEL_STAGING_MOUNT_FAILED` | The staging filesystem could not be mounted or retained | Reload the page and check that the bridge, worker and core assets match. |
| `MODEL_TRANSFER_LENGTH_ERROR` | The response body length differs from its declared size | Check the model or projector origin and its range responses. |
| `CrossOriginIsolationError` or "needs cross-origin isolation" | The threaded core cannot share memory with workers | Send `Cross-Origin-Opener-Policy: same-origin` and `Cross-Origin-Embedder-Policy: require-corp`; `credentialless` does not isolate Safari. See the [single-thread setup](#single-threaded-gguf-without-isolation) for hosts that cannot set the headers. |
| `ComputeDevice.gpu` fails with "without GPU layers" and `gpu_unavailable:adapter_missing_shader_f16` | Adapter lacks `shader-f16` | WebGPU needs `shader-f16`. On Linux with an NVIDIA GPU, Chrome exposes it only with driver 615.71 or newer; older drivers run on the CPU. |
| GPU output unstable, CPU fine | Adapter, feature or driver | Check adapter features such as `shader-f16`; lower GPU layers. |

More cases: [Troubleshooting](../troubleshooting/common-issues#web).

## Advanced overrides

`llamadart` reads these globals when it creates the bridge. Set them before the
first model load, for diagnosis or controlled deployments:

| Global | Effect |
| --- | --- |
| `__llamadartBridgeCoreModuleUrl`, `__llamadartBridgeWasmUrl` | wasm32 core module and `.wasm` URLs; default next to the bridge module |
| `__llamadartBridgeCoreModuleUrlMem64`, `__llamadartBridgeWasmUrlMem64` | memory64 core module and `.wasm` URLs |
| `__llamadartBridgeAllowSingleThreadCore` | Unset selects the single-thread core when threads are unavailable and warns once. `true` skips the warning. `false` requires the threaded core. |
| `__llamadartBridgeCoreModuleUrlSt`, `__llamadartBridgeWasmUrlSt` | Single-thread wasm32 core and binary |
| `__llamadartBridgeCoreModuleUrlMem64St`, `__llamadartBridgeWasmUrlMem64St` | Single-thread memory64 core and binary |
| `__llamadartBridgeWorkerUrl` | Dedicated worker module URL |
| `__llamadartBridgePreferMemory64` | memory64 preference when neither `preferMemory64` nor `modelBytesHint` decides |
| `__llamadartBridgeThreadPoolSize` | Thread-count hint; match the bridge build's pthread pool |
| `__llamadartBridgeAllowAutoRemoteFetchBackend` | `true` enables fetch-backed loading and its retries, for an origin that serves valid GGUF byte ranges |
| `__llamadartBridgeForceRemoteFetchBackend` | `true` forces fetch-backed loading from the first attempt; diagnostics only |
| `__llamadartBridgeRemoteFetchChunkBytes` | Fetch-backed chunk size; default 4 MiB, clamped to 4 KiB to 16 MiB |
| `__llamadartAllowSafariWebGpu` | `true` bypasses the Safari CPU safeguard |

## Browser cache and core recovery

With assets `v0.1.89+`, the Web backend and chat app check the bridge cache
for every model shard and reuse prefetched projectors by URL. WebKit cache
hits indicate a committed manifest. The bridge checks the parts during load
and may fetch the asset again when one is missing or damaged. Use non-empty
HTTP(S) file endpoints for prefetch, and keep URLs containing credentials out
of persistent browser storage.

With assets `v0.1.96+`, the cache query also finds worker-cached models in
the origin private file system (OPFS). The chat app can recognize those models
when Cache Storage is unavailable.

After a direct Wasm core abort, further model calls can throw
`LlamaModelUnloadedException`. Reload the model and any required projector,
draft model, or LoRA adapters. The worker runtime normally replaces the
worker and restores the model on the next call.

## Pinned bridge assets

This llamadart version pins bridge assets `v0.1.117`, which include the
staging capability flag, API-version-1 media embedding and CPU Wasm
reranking contracts, and `thinkingBudgetMultiEnd`.

- The pinned `v0.1.117` bridge assets embed llama.cpp `v1.2.0`, matching the native runtime `v1.2.0-6`.
- They run DFlash2 drafts, refuse text generation on diffusion language models,
  and reject lazy-grammar triggers over 4096 UTF-8 bytes.
- Large requests use the Wasm heap. Inputs the runtime cannot marshal throw
  `LlamaInferenceException` while the model stays loaded. If a mismatched
  worker lacks a required method, update the module, worker and core together.
- The Wasm tokenizer accepts GGUF vocabularies with unmapped characters,
  including Jina reranker GGUFs.
- The Wasm Wuffs decoder accepts BMP, GIF, JPEG, Netpbm (PNM), PNG, and TGA.
  It no longer decodes PSD, Radiance HDR, or Softimage PIC.
- Bridge assets v0.1.112+ stream generated-token logprobs when the loaded
  runtime reports support. Worker failures after streamed output surface the
  original error, and cancellation can reach empty-byte generation steps.
- With bridge assets v0.1.113+, the bridge restores the model for the next
  request after a worker fails following output delivery. Reload the model
  if recovery surfaces `LlamaModelUnloadedException`.
- Image model prefetch reports `STORAGE_QUOTA_EXCEEDED` for insufficient OPFS
  space and write-time quota failures.
- A model that generation recovery moved to CPU is reloaded on CPU when a
  replacement worker or the main-thread fallback replays it.
- The assets also carry the opt-in image generation files
  ([Image generation assets](#image-generation-assets)); only
  `ImageGenerationEngine` loads them. The image bridge reports full-VAE
  decode support through `supportsFullVaeDecode` on the constructor and
  `fullVaeDecode` in its capability probe.
- The bridge releases temporary buffers during JS-backed staging and batches
  WebGPU weight uploads to reduce memory use while loading GGUF models.
- The four llama.cpp Wasm cores are about 9% smaller than in `v0.1.103`.
- Model metadata reports the vocabulary's BOS and EOS text and the effective
  add-BOS setting, so chat templates render the model's own tokens. See
  [BOS and EOS in llama.cpp templates](../guides/chat-template-and-parsing#bos-and-eos-in-llamacpp-templates).
- Opt-in fetch-backed loads use the full GGUF URL and reuse the same WasmFS
  fetch worker across model loads. The model origin must serve valid HTTP
  byte ranges. Cancelling such a load stops its in-flight requests.
- A multimodal tokenizer or encoder error no longer retires the Web runtime, a
  rejected GGUF header no longer leaks a file handle, and incomplete WebKit
  model caches are repaired on prefetch.
- Loading a multimodal projector for a CPU-loaded model can overflow the Web
  worker stack, as seen on iOS 18.3.2 WebKit. Dart surfaces the bridge's
  `MultimodalWorkerUnsupportedError` as `LlamaUnsupportedException`. Use a
  compatible browser or a native build for media, or load the model without a
  projector for text-only use. A Dart worker opt-out is tracked in
  [#3072](https://github.com/leehack/llamadart/issues/3072).

Provenance and the pinned manifest digest are in
[`doc/webgpu_bridge.md`](https://github.com/leehack/llamadart/blob/main/doc/webgpu_bridge.md).

In a llamadart checkout, vendor the pinned assets into the chat app with:

```bash
WEBGPU_BRIDGE_ASSETS_TAG=v0.1.117 ./scripts/fetch_webgpu_bridge_assets.sh
```

The chat app bootstrap takes its CDN source from these globals:

```html
<script>
  window.__llamadartBridgeAssetsRepo = 'leehack/llama-web-bridge-assets';
  window.__llamadartBridgeAssetsTag = 'v0.1.117';
</script>
```

Pin a known bridge asset tag in production and check the loaded module URL
before reporting runtime behavior. The bridge JavaScript contract, the chat
app's bootstrap knobs and hosting headers for Hugging Face Spaces are in
[`doc/webgpu_bridge.md`](https://github.com/leehack/llamadart/blob/main/doc/webgpu_bridge.md).
Which repository owns bridge changes:
[Runtime ownership](../maintainers/runtime-ownership).

### State across reloads

WASMFS paths are lost on reload. Use [app-managed byte storage](../guides/model-lifecycle#persist-state-across-browser-reloads)
to keep prompt state across reloads. The bytes contain unencrypted
conversation data. Call the byte methods when idle. During text generation,
a save waits and captures the resulting state, and a load waits and replaces
it. Pass the exact evaluated token sequence to save. A mismatch can produce
wrong output without an error. The bridge stages snapshots in WasmFS and can allocate
extra transfer and rollback buffers during restore. The configured Wasm
linear memory maxima are 4 GiB for wasm32 and 12 GiB for memory64. Browser
memory and storage limits still apply. The `web-state-bytes-reload` smoke
checks Chromium direct and worker restores.

## Older bridge assets

Use this table to check which assets introduced each behavior.
Where a feature has a capability probe, `llamadart` checks the probe.

| Assets | Behavior from this tag | Older assets |
| --- | --- | --- |
| `v0.1.7` | Text embedding APIs | Embedding calls can fail with a missing-API error |
| `v0.1.15` | State save and load on WASMFS paths, plus byte export and import | State persistence reports unsupported |
| `v0.1.30` | Qwen3-ASR whole-file transcription (`LlamaCppLiveAsrAdapter` and `Qwen3WindowedAsrAdapter` live PCM remain native-only and unsupported on Web) | No speech-to-text on Web |
| `v0.1.33` | Qwen3-TTS (memory64 only) | No text-to-speech on Web |
| `v0.1.34` | A failed worker WebGPU synthesis retries once on the main thread | No retry |
| `v0.1.47` | Decision models (API version 1) | Decision models report unsupported |
| `v0.1.52` | `scoreNextToken` | `supportsNextTokenScoring` is false |
| `v0.1.54` | `presencePenalty`, `minP`, `thinkingBudget`, runtime LoRA, speculative decoding and per-request usage, each behind its probe | Those requests throw `LlamaUnsupportedException`; no `length` finish reason or usage |
| `v0.1.64` | Media (image and audio) embeddings | Legacy string embeddings only |
| `v0.1.67` | A missing state file rejects with `LlamaStateException`; media URLs resolve against `document.baseURI` | The runtime aborts |
| `v0.1.69` | A truncated state snapshot rejects and keeps the current state | The runtime aborts |
| `v0.1.70` | A character split across tokens streams once complete; `detokenize` returns U+FFFD for invalid bytes | Wrong characters |
| `v0.1.71` | Worker `cancel()` right after a call starts stops it | The completion can run to the end |
| `v0.1.72` | Repeat and presence penalties count a text prompt (`penaltyPromptTokens`), so seeded output differs at the default `penalty` of 1.1; U+0000 is not truncated | Only generated tokens count; text is cut at the NUL |
| `v0.1.73` | `embed` on a rank-pooled reranker and over-long one-pass input throw typed errors | An invalid vector, partial embedding or runtime abort |
| `v0.1.74` | Load progress follows the download; a cancelled load caches nothing | Progress arrives once the file is cached |
| `v0.1.75` | A draft context that does not fit throws `LlamaUnsupportedException` and the target stays usable | The draft leaks until the runtime aborts |
| `v0.1.76` | The projector copy behind the repeated wasm32 media batch abort is freed (repeated batches qualified on wasm32, measured on the pinned assets; memory64 recommended for headroom) | Repeated media batches can abort on wasm32 |
| `v0.1.79+` | A worker image or audio `embed` gets 10 minutes per input | Two minutes per request |
| `v0.1.84+` | A thinking budget keeps a grammar that takes the thought applied (`thinkingBudgetPauseGrammar`) | That combination throws `LlamaUnsupportedException` |
| `v0.1.85+` | A page without cross-origin isolation rejects the load at once (`CrossOriginIsolationError`); `gpu_unavailable:<reason>` runtime note; 0 GPU layers skip the WebGPU backend | Minutes of init timeout, then a generic error; no reason note; the WebGPU backend is created anyway |
| `v0.1.89+` | Format-independent model cache queries and cache-aware projector loads | Whole-response Cache Storage lookup and blob URLs for cached projectors |
| `v0.1.97+` | Loaded cores can report `ignoreEos` for target sampling in direct and worker mode | `GenerationParams(ignoreEos: true)` throws `LlamaUnsupportedException` |
| `v0.1.99+` | Cancelling an opt-in WasmFS (fetch-backed) load stops its in-flight requests (`supportsRemoteFetchAbort`) | A warning is logged and the load ends when the transfer settles |
| `v0.1.100+` | Full-VAE image decoding when both `supportsFullVaeDecode` and `capabilities.fullVaeDecode` are boolean `true` | Full-VAE checkpoints throw `LlamaUnsupportedException` |
| `v0.1.101+` | Core preflight reports WasmFS cancellation support, so a cancelled load can warn about an older core | The bridge probe can report support even with an older core |
| `v0.1.103+` | `stateIdentity()` queries the active Wasm core in direct and worker mode | `LlamaUnsupportedException` when the bridge, worker or core cannot report an identity |
| `v0.1.104+` | Loaded cores can report `typicalP`, `topNSigma`, `xtc`, `dynatemp`, `mirostat`, `dry` and `logitBias` | Explicit extended sampler requests throw `LlamaUnsupportedException` |
| `v0.1.115+` | CPU Wasm reranking (API version 1) and loading of GGUF vocabularies with unmapped characters | `LlamaReranker` throws `LlamaUnsupportedException` naming the required assets |
| `v0.1.116+` | Wasm heap transport for large inputs, reranking bounded by heap and token limits, and typed errors for missing worker methods | Reranking on older cores also caps each query or document at 512 KiB of UTF-8. Older bridges can abort on large inputs or give a generic error for a missing worker method. |
| `v0.1.117+` | DFlash2 drafts under `draftDflash` and the diffusion language model probe | DFlash2 drafts throw `LlamaUnsupportedException`; diffusion models generate meaningless text |
