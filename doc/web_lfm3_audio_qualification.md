# LFM3-Audio Web qualification receipt

The [Web LFM3-Audio chat scenario](testing_matrix.md#web-lfm3-audio-chat)
used LFM3-Audio-2B Q4_K_M and its Q8_0 audio projector on macOS 27.2.1 arm64,
Apple M4 Max with 64 GB unified memory, and headless desktop Chrome
159.0.8154.113. The model and projector matched the pinned Liquid AI file
hashes. The GPU runs reported a non-fallback Apple Metal 3 adapter and
99 effective GPU layers. The CPU runs reported zero GPU layers.

- Bridge assets tag `v0.1.116` points to [`46a0a10baa979f6514eaecc61f4b97c393fd90b3`](https://github.com/leehack/llama-web-bridge-assets/commit/46a0a10baa979f6514eaecc61f4b97c393fd90b3).
- The manifest identifies llama-web-bridge source [`72d7b1c5724dd5784ff272ef5f9664405a0ae6aa`](https://github.com/leehack/llama-web-bridge/commit/72d7b1c5724dd5784ff272ef5f9664405a0ae6aa)
  and llama.cpp `7b923e60af99239b876f33c192b736623ab573cf`.
- Manifest SHA-256
  `e36d7dcb60ca17fb6c2916342a1e932ea8bab5af85349ce656a0cc283dcb5c35`.
- wasm32 core SHA-256
  `3ebea29af0471832870a27ea2c1584de19eb833012bf04834e0fdba66d6039dd`, and
  memory64 core SHA-256
  `e40788a7de82b759105e8e93a51909553732f10bf2f599e7be1b185df0d65237`.
- WAV SHA-256
  `114f12bf76ff749352bdd09c53ae3642bd254e279feff2288c7fa4e29746014e`.
- Both runtimes used context 2048, batch 256, microbatch 128, two decode and two
  batch threads, and greedy decoding. All routes set `modelBytesHint` to
  1,403,437,856 bytes, the total GGUF and projector size. The wasm32 routes
  set `jsBackedModelStaging: true`. The memory64 routes left it unset, so
  Chromium selected JS-backed staging from the size hint.

The native CPU run through `llamadart-native v1.2.0-3` returned
`The red bicycle is beside the blue door.` from the public Dart chat API.
The model loaded in 1029 ms and the projector in 79 ms. Peak Dart process RSS
was 2.79 GiB.

Every route produced that exact text on the first request, repeat request,
and after cancelling a separate request at its first partial text. Each
returned `four` to the grammar-constrained text-only request after the
negative audio cases and disposed its engine. Model and projector loads
are timed independently with JS-backed staging on every route. In a separate
wasm32 audit run without JS-backed staging, the model load took 18.9 s. Later
routes can reuse cached files in the shared test session. Peak Chrome RSS is
the largest sampled sum of browser and helper process RSS during each route.
It can count shared pages more than once.

| Runtime | Core | Placement | Result | Model ms | Projector ms | Peak Chrome RSS GiB |
| --- | --- | --- | --- | ---: | ---: | ---: |
| direct | wasm32 | CPU Wasm | PASS | 956 | 357 | 3.34 |
| direct | wasm32 | WebGPU | PASS | 1197 | 409 | 2.23 |
| direct | memory64 | CPU Wasm | PASS | 1253 | 340 | 3.34 |
| direct | memory64 | WebGPU | PASS | 1500 | 403 | 2.28 |
| worker | wasm32 | CPU Wasm | PASS | 1287 | 1107 | 4.10 |
| worker | wasm32 | WebGPU | PASS | 591 | 443 | 4.38 |
| worker | memory64 | CPU Wasm | PASS | 745 | 435 | 4.84 |
| worker | memory64 | WebGPU | PASS | 914 | 418 | 2.25 |

All routes refused audio before projector load and Web tool-result audio
with `LlamaUnsupportedException`. They reported `LlamaModelException` for a
404 projector URL and `LlamaInferenceException` for malformed audio bytes.
The initial unconstrained text control reached the length limit while emitting
reasoning on the Web CPU path. The lifecycle control used a grammar to make the
text decode assertion independent of reasoning length.

[#1671](https://github.com/leehack/llamadart/issues/1671) traced the historical
wasm32 smoke failure to a 1 GiB model filesystem write. Its owner fix shipped
in bridge assets v0.1.81. On v0.1.116, the original LFM3 Audio
`bridge_runtime_fixes_e2e_test.dart` row passed on wasm32 CPU in direct and
worker modes using its default staging configuration. The audio scenario also
passed on wasm32 in both execution modes and both placements.
The original smoke rerun used normal host load.
