# LFM3 deferred tools reference for #2694

[lfm3_deferred_tools_upstream.json](lfm3_deferred_tools_upstream.json)
records llama.cpp
[`v1.1.1`](https://github.com/ggml-org/llama.cpp/tree/1579b02545274244eb159d204218d8dfab37baf0)
(`1579b025`) from a macOS arm64 CPU build. A C++ probe linked to the
unchanged `llama-common` library loaded
[`LFM3.jinja`](llama_cpp_templates/LFM3.jinja) with
`common_chat_templates_init` and recorded the prompt and grammar mode that
`common_chat_templates_apply` returned for each request. Each reply's
`grammar_accepts` is the same build's `test-gbnf-validator` verdict with the
generation prompt prepended, and its calls are `common_chat_peg_parse` output.

Rows use `tool_search` plus `buy` (and `sell`) with `defer_loading: true`.
`tool_reference` parts sit in the `content` of a `tool` message. `thinking`
defaults to `false` and `tool_choice` to `auto`. `error` rows are template
raises. The upstream probe also ran requests the Dart API cannot express, so
they are not in the fixture:

- text between or around references (`[text, reference, text]`), because
  `LlamaToolResultContent.toolReferences` renders after the result and its
  `content`;
- `defer_loading` beside `type` rather than inside `function`, which renders
  the same as `d01`;
- a non-boolean `defer_loading`, which the template rejects;
- a `tool_reference` part in a user message, which the template writes as
  JSON text.

`tool_use_variant` records the same build with LFM3 as a model's
`tokenizer.chat_template.tool_use` and `{{ 'DEFAULT' }}` as its
`tokenizer.chat_template`: a C++ probe copied the metadata of
`LFM3-1.7B-Q4_K_M.gguf` (below) with those two keys into a GGUF, loaded it
with `vocab_only`, and recorded what `common_chat_templates_apply` returned
for the `d14` request under `none` and `auto`. llama.cpp selects the
`tool_use` template for any request with tools, so `none` still renders the
reference; the prompt starts with the model's BOS text, `<|startoftext|>`.

`media_references` records the same build and probe for `tool` messages
whose content has a `media_marker` part, the `<__media__>` text part
llama.cpp's server puts where an image was, with `tool_reference` parts
after it. llama.cpp then joins the text and markers
into one string, logs `Ignoring content part type: tool_reference` for each
reference, and reveals no tool; under `none` the request tools stay in the
system turn. `m05` is the same request without the marker. In the Dart test
each marker is an image in the result's `content`, rendered with the
`<__media__>` marker.

[lfm3_deferred_tools_real_model_upstream.json](lfm3_deferred_tools_real_model_upstream.json)
records an unmodified `llama-server` from the same build serving
`LiquidAI/LFM3-1.7B-GGUF` (`cd0c74c5`, `LFM3-1.7B-Q4_K_M.gguf`) on CPU with
two threads: `/apply-template` prompts and greedy `/v1/chat/completions`
replies (`temperature: 0`, `seed: 1`, `cache_prompt: false`, thinking off).
After the reference reveals `buy`, the model calls `tool_search` again rather
than `buy`; the test asserts that parity, not a `buy` call.

[lfm3_audio_2b_gguf.jinja](lfm3_audio_2b_gguf.jinja) is the
`tokenizer.chat_template` of `LFM3-Audio-2B-Q4_K_M.gguf` (local model
`lfm3-audio-2b-02355c1a`; SHA-256 of the template
`8769fc2a…7e448099`). It leaves `defer_loading` tools out of the prompt but
predates `tool_reference`, so the deferred-tool probe refuses it.
