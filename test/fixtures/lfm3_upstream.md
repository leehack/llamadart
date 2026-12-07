# LFM3 template reference for #2736 and #2739

[lfm3_upstream.json](lfm3_upstream.json) records llama.cpp
[`v1.1.1`](https://github.com/ggml-org/llama.cpp/tree/1579b02545274244eb159d204218d8dfab37baf0)
(`1579b02545274244eb159d204218d8dfab37baf0`) from a macOS arm64 CPU build for
[LFM3.jinja](llama_cpp_templates/LFM3.jinja). The fixture pins the template's
SHA-256.

## Capabilities

`chat_template_caps` is what a C++ probe linked to the unchanged `llama-common`
library returns from `common_chat_templates_get_caps` for the template. An
unmodified `llama-server` reports the same seven shared capabilities in
`/props` for the embedded template of
[LFM3-1.7B-Q4_K_M.gguf](https://huggingface.co/LiquidAI/LFM3-1.7B-GGUF/blob/cd0c74c5/LFM3-1.7B-Q4_K_M.gguf)
(SHA-256 `3793e1e6e2266919d6e015287221b41100175a98eddaba92e111aed3b05c93c4`),
whose template equals the file here except for one trailing newline.

`template_caps_cache_fixtures_test.dart` compares `TemplateCaps.detect` with
the seven keys Dart also reports. It differs on one:

- `supports_typed_content` is `true` upstream and `false` in Dart.
  llama.cpp `eb7818c0b` (in `v1.1.1`) probes it with one text part holding a
  marker, because LFM3 tests `message.get("content")` for truth before it
  reads the parts. `JinjaAnalyzer` still renders an empty part list, as
  llama.cpp `7fe450e19` did. Aligning it moves media requests of several
  template families, so it is tracked in
  [#2846](https://github.com/leehack/llamadart/issues/2846). LFM3 prompts do
  not change: the typed-content requests render the same prompt before and
  after.

`supports_thinking` is Dart-only. `supports_preserve_reasoning` and
`supports_reasoning_effort` have no Dart counterpart.

## JSON Schema tools

`schema_tools` records 15 JSON Schema shapes, each as a `tool_choice: auto` and
a `required` row. A row holds the request and, for each recorded reply, the
reply text, whether the emitted grammar accepts it, and the call
`common_chat_peg_parse` returns. The prompts are omitted. llama.cpp builds an
eager grammar and takes all 30 requests, including `$ref`, `pattern`, bounds,
`oneOf` and `allOf`.

For acceptance rows, save the emitted grammar, prepend the recorded generation
prompt to each reply, then run the same build's
`test-gbnf-validator grammar.gbnf reply.txt` and read its verdict.

llama-server does not admit every valid schema. On the pinned build, a required
tool with an array property using `prefixItems` for an integer and a boolean,
then `items: false`, returned HTTP 500 (`JSON schema error at
#/properties/x/items: false schema is not supported`). The matrix above is the
tested set, not a general guarantee.

Dart refuses a `ToolDefinition.fromJsonSchema` tool on LFM3 at render under
`ToolChoice.auto` and `required`: the Qwen XML format does not qualify canonical
JSON Schema tools. Under `ToolChoice.none` a tool the factory accepts renders
in the prompt as llama-server renders it, with no grammar
([qwen_xml_none_tools_upstream.md](qwen_xml_none_tools_upstream.md)). The factory
rejects five shapes (`$defs`, `pattern`, numeric bounds, `oneOf`, `allOf`)
under every choice. The refusal is intentional and tested in
`lfm3_template_upstream_test.dart`.
The same closed-scalar tool declared with `ToolParam` is admitted, and its
grammar and parse give the recorded results.
