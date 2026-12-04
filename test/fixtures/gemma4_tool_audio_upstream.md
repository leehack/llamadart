# Native audio tool-result reference

[Fixture](gemma4_tool_audio_upstream.json) records `POST /apply-template`
prompts from an unmodified llama.cpp v1.1.0 source export at
`171527522610996f5f0acf12334e185156ca8f44`, the upstream revision in
llamadart-native `v1.1.0-6`. It was built with AppleClang 21.0.0.21000401 for
macOS arm64. The fixture records the binary, template, model, projector and
audio hashes. `JFK_WAV`, `LIBRI_WAV` and `RED` replace media payloads.

The server ran with `--jinja -c 4096 -t 2 -tb 2 -np 1` and
`LLAMA_MEDIA_MARKER='<__media__>'`. It placed markers for a single audio
result, two tool results, a user audio part before a tool audio part, and
image plus audio in one tool result. The Gemma 4 E2B, Qwen3-VL Hermes and
Qwen3.5 XML prompts also matched byte-for-byte at the repository's template
parity pin `b10549` (`b2e5e9b28b2484fbf94b543432ece638996a8b97`).
The older Gemma 4 31B interleaved template kept the markers on both revisions.
The template pin folded its tool responses into the model turn.
The runtime pin emitted standalone tool turns.

## Real-model qualification

The model was `unsloth/gemma-4-E2B-it-GGUF` revision
`90f9618340396838ee7ff5b0ba2da27da62953d3`, file
`gemma-4-E2B-it-Q4_K_S.gguf`, with the embedded E2B template. The vision and
audio projector was `mmproj-gemma-4-E2B-it-Q8_0.gguf` from
`ggml-org/gemma-4-E2B-it-GGUF` revision
`2a8538c2e2d4687953a86c422c7c623cfd022880`.

Server and Dart ran with temperature 0 and seed 1 on macOS arm64
27.2.1 (26B131). CPU used zero offloaded layers and the server disabled
projector offload. Metal used 99 requested GPU layers, which Dart reported
as 99 resolved layers. Each run distinguished JFK's “my fellow Americans”
recording from the LibriSpeech “Mr. Quilter” clip. Both transcripts stopped
normally. The server loop received one `record_audio({})` call. Each Dart
loop invoked its handler once and finished `completed`.

| Backend | Thinking enabled | v1.1.0 server history and loop | Dart history and loop |
| --- | --- | --- | --- |
| CPU | No | Both clips transcribed | Both clips transcribed |
| CPU | Yes | Both clips transcribed | Both clips transcribed |
| Metal | No | Both clips transcribed | Both clips transcribed |
| Metal | Yes | Both clips transcribed | Both clips transcribed |

Dart seeded history backed the JFK clip with WAV bytes and the LibriSpeech
clip with a local WAV path and with raw PCM samples in separate cases.
Handler responses used WAV bytes for both clips. The other three templates
have prompt evidence for audio.
