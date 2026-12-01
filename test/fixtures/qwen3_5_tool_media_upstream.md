# Qwen3.5 XML tool-result reference

`qwen3_5_tool_media_upstream.json` records byte-for-byte prompts from
`POST /apply-template` on Homebrew `llama-server` 1.0.0
(`b12359-b1b770d90`). The server ran on CPU with the Qwen3.5-0.8B Q4_K_M
GGUF and F16 projector, `--jinja`, a 4096-token context and
`LLAMA_MEDIA_MARKER='<__media__>'`. Each template entry records the source
SHA-256 and the `chat_template_caps` reported by `/props`. The requests
represent the red and blue PNG data URIs as `RED` and `BLUE`.

Both templates preserve the order and count of markers across consecutive
tool results and across user and tool turns. The Qwen3.5 template trims outer
whitespace in a tool result and joins typed text without a separator.
Qwen3-Coder takes string content, keeps the outer spaces and joins text
parts with a newline. The empty-part cases cover leading and interior empty
text around markers and in text-only results.

Native `tool-result-image-smoke` used the same Qwen3.5-0.8B artifacts with
the embedded XML template on macOS arm64 27.2.1 (26B131). CPU resolved zero
GPU layers and Metal resolved 99. The harness used two CPU threads and two
batch threads, temperature 0 and seed 1.

| Backend | Thinking | Red history response | Blue history response |
| --- | --- | --- | --- |
| CPU | Off | `**Red**` | `The main color of the photo is **blue**.` |
| CPU | On | `red` | `The main color of the photo is **blue**.` |
| Metal | Off | `The main color of the photo is **Red**.` | `The main color of the photo is **blue**.` |
| Metal | On | `The main color of the photo is **red**.` | `The main color of the photo is **blue**.` |

The separate `sendWithTools` trials used the embedded XML template of
`unsloth/Qwen3.5-2B-GGUF` revision
`f6d5376be1edb4d416d56da11e5397a961aca8ae`. The Q4_K_M model SHA-256 was
`aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223`
and the F16 projector SHA-256 was
`7035e9cb8d7c6a9681d07eef9a364783e86ea4cd73faab2eabb4f43a101830c7`.
Each color in each run finished `completed` after one handler call and one
round. The first request used `ToolChoice.required` and a camera system prompt
instructing the model to use `take_photo`.

| Backend | Thinking | Run | Red loop response | Blue loop response |
| --- | --- | --- | --- | --- |
| CPU | Off | 1 | `The main color in the photo is red.` | `Blue` |
| CPU | Off | 2 | `The main color in the photo is red.` | `Blue` |
| CPU | Off | 3 | `The main color in the photo is red.` | `Blue` |
| CPU | On | 1 | `The photo is red.` | `The photo is blue.` |
| CPU | On | 2 | `The photo is red.` | `The photo is blue.` |
| CPU | On | 3 | `The photo is red.` | `The photo is blue.` |
| Metal | Off | 1 | `The main color in the photo is red.` | `Blue` |
| Metal | Off | 2 | `The main color in the photo is red.` | `Blue` |
| Metal | Off | 3 | `The main color in the photo is red.` | `Blue` |
| Metal | On | 1 | `The photo is red.` | `The photo is blue.` |
| Metal | On | 2 | `The photo is red.` | `The photo is blue.` |
| Metal | On | 3 | `The photo is red.` | `The photo is blue.` |

In the initial thinking-off 0.8B CPU loop, both colors had zero handler calls
and ended `truncated` before any image was returned. Its history evidence
covers reading the tool image after the call and result are already in context.
