# Apertus v1.5 template parity

`apertus15_upstream.json` records synthetic chat cases from unchanged llama.cpp
v1.1.1 at `1579b02545274244eb159d204218d8dfab37baf0`, using the vendored
`models/templates/swiss-ai-Apertus-v1.5.jinja` bytes. Template SHA-256 is
`d23af2850029e9df88bb017e06e0c14a0462604588f1dbe4f519cdfac3e260e0`.

The emitter initializes the template with `common_chat_templates_init(nullptr,
source)`, supplies the fixture's messages and tools through the OAI adapters,
and records the prompt, generation prompt, trigger metadata, and preserved
tokens from `common_chat_templates_apply`. It passes each output to
`common_chat_peg_parse` with the requested partial flag. The recorded requests
use `reasoning_format: auto`. Required requests reject malformed calls while
auto requests can return the original envelope as text.

Each grammar case was run through `test-gbnf-validator` built at the same
revision. The upstream eager grammar receives its generation prompt before the
reply. The lazy grammar and the Dart grammar receive only reply bytes.

An independent on/off check sent all four combinations of `enable_thinking`
and `reasoning_format: auto|none` through `llama-server /apply-template` built
at the same revision. All four prompts matched the direct emitter byte for
byte. Compiled GBNF and PEG both accepted a thought followed by valid JSON in
`auto` with either thinking setting, and rejected it in `none` with either
setting. The Dart response grammar follows `auto`. The local stories15M model
served only as a template host. Apertus weight conversion and runtime
qualification are tracked in [#2581](https://github.com/leehack/llamadart/issues/2581).
