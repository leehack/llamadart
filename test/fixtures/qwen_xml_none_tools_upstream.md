# Qwen XML tools under ToolChoice.none, reference for #2853

[qwen_xml_none_tools_upstream.json](qwen_xml_none_tools_upstream.json)
records the prompts that an unmodified `llama-server` from llama.cpp
[`v1.1.1`](https://github.com/ggml-org/llama.cpp/tree/1579b02545274244eb159d204218d8dfab37baf0)
(`1579b025`, macOS arm64 CPU build) returned from `/apply-template` for
`"tool_choice": "none"` requests with tools. The server loaded
`LiquidAI/LFM3-1.7B-GGUF` (`cd0c74c5`, `LFM3-1.7B-Q4_K_M.gguf`, BOS
`<|startoftext|>`) with `--jinja`. Each template group sets the vendored
template with `--chat-template-file`; the file's SHA-256 is in the group.
`chat_template_kwargs.enable_thinking` carries each row's `thinking`.

llama.cpp passes the request's tools to the template under every
`tool_choice` (`common_chat_templates_apply_jinja`, `common/chat.cpp`), so
the prompt lists them under `none` as it does under `auto`; only the grammar
differs, and `none` builds none. Dart now renders these templates the same
way, byte for byte, and builds no grammar.

Groups: LFM3 (16 rows: ten JSON Schema shapes the factory accepts, two
`ToolParam` tools with a user, thinking, system and tool-turn history, and
the `d01` deferred tool without references), and the other Qwen XML templates
in the fixtures, each with `ToolParam` and JSON Schema tools: the LFM3-Audio
GGUF template, Qwen3-Coder, Qwen3.5, Nemotron-3-Nano and StepFun3.5.

- A schema row's `tools` is the declaration `ToolDefinition.fromJsonSchema`
  returns, which the server was sent. For `s06-open-default` and
  `s15-empty-open` the factory completes the schema (`additionalProperties:
  true`, empty `properties`), so the declaration differs from the schema in
  `lfm3_upstream.json`; `upstream_tools` and `upstream_prompt` hold that
  schema and the server's prompt for it. This difference is intentional
  (canonical schemas) and pinned by the test.
- StepFun3.5's template ignores `enable_thinking`. llamadart closes the
  thought for thinking off in every Qwen XML prompt, so those rows are
  recorded with thinking on only. The difference is the end of the
  generation prompt, not the tools, and predates this fixture.

`tool_use_variant` records the same build loading the model with
`tokenizer.chat_template` set to `{{ 'DEFAULT' }}` and the LFM3 template as
`tokenizer.chat_template.tool_use` (written with llama.cpp's
`gguf_new_metadata.py`). Any request with tools, including `none`, renders the
`tool_use` template, and a request without tools renders `DEFAULT`.

[qwen_xml_none_tools_real_model_upstream.json](qwen_xml_none_tools_real_model_upstream.json)
records the same `llama-server` serving `LFM3-1.7B-Q4_K_M.gguf` on CPU with
two threads: `/apply-template` prompts and greedy `/v1/chat/completions`
replies (`temperature: 0`, `seed: 1`, `cache_prompt: false`, thinking off)
under `none` and `auto` for the same two tools. Under `none` the server returns
the model's call as content text; the local-only
`qwen_xml_none_tools_e2e_test.dart` asserts llamadart's prompts and replies
equal it.
