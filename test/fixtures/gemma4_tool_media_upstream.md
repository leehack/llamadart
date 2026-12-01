# Gemma 4 image tool-result reference

`gemma4_tool_media_upstream.json` records `POST /apply-template` prompts
from llama.cpp `171527522610996f5f0acf12334e185156ca8f44`, the upstream
commit in llamadart-native `v1.1.0-4`. The unmodified server reported
`b1811-171527522`. It ran with `LLAMA_MEDIA_MARKER='<__media__>'` and
a 4096-token context. The fixture gives both template hashes and the
`chat_template_caps` returned by `/props`. The request uses `RED` and
`BLUE` in place of the 128×128 PNG data URIs.

The E2B template receives the tool-result image marker within string content.
The standalone tool turn in the older interleaved template also keeps the marker.

```text
<|tool_response>response:take_photo{value:<|"|>{"ok":true}<__media__><|"|>}<tool_response|>
```

```text
<|turn>tool
{"ok":true}<__media__><turn|>
```

Both templates render the typed text parts `a` and `b` as `ab`. The
previous upstream `v0.5.0` conversion folded tool messages into
`tool_responses`. Dart retains that behavior for legacy requests with only
ordinary results and follows the pinned standalone turns for requests with
typed tool-result content.

The model was `unsloth/gemma-4-E2B-it-GGUF` revision
`90f9618340396838ee7ff5b0ba2da27da62953d3`, file
`gemma-4-E2B-it-Q4_K_S.gguf`, SHA-256
`0a2fac16f388b4839f075dedb681357aec3e73a96bd66b413e462b6853550c99`.
The `ggml-org/gemma-4-E2B-it-GGUF` Q8_0 projector at revision
`2a8538c2e2d4687953a86c422c7c623cfd022880` had SHA-256
`042cc2561806cd3b5cb5efb25cab76911e3100c43cc09d854904f921924b1429`.
The embedded template's SHA-256 matches `gemma-4-E2B-it.jinja`.

Pinned llama-server completions and Dart `tool-result-image-smoke` used the
embedded template with two CPU and two batch threads, temperature 0 and
seed 1 on macOS arm64 27.2.1 (26B131). Dart reported CPU with zero GPU
layers and Metal with 99 resolved GPU layers. Each Dart loop made one
handler call and finished `completed` after one round. For the server loop,
one `take_photo` call received the matching image in a tool message, and
the follow-up stopped normally.

| Backend | Thinking | Server history / loop | Dart history / loop |
| --- | --- | --- | --- |
| CPU | Off | `Red`, `Blue` / `Red`, `Blue` | `Red`, `Blue` / `Red`, `Blue` |
| CPU | On | `Red`, `Blue` / `Red`, `Blue` | `Red`, `Blue` / `Red`, `Blue` |
| Metal | Off | `Red`, `Blue` / `Red`, `Blue` | `Red`, `Blue` / `Red`, `Blue` |
| Metal | On | `Red`, `Blue` / `Red`, `Blue` | `Red`, `Blue` / `Red`, `Blue` |

The interleaved 31B template is covered by the upstream prompt fixtures.
The real-model runs used the E2B weights.
