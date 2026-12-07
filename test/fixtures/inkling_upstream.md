# Inkling template reference for #2021

[inkling_upstream.json](inkling_upstream.json) records llama.cpp
[`v1.1.1`](https://github.com/ggml-org/llama.cpp/tree/1579b02545274244eb159d204218d8dfab37baf0)
(`1579b02545274244eb159d204218d8dfab37baf0`) from a macOS arm64 CPU build.
The fixture pins both template hashes. The upstream `test-chat` suite passed.

A C++ probe linked to the unchanged `llama-common` library, loaded each
vendored template with `common_chat_templates_init`, and recorded the prompt,
generation prefix, grammar mode and preserved tokens returned by
`common_chat_templates_apply`. Reply fixtures use
`common_chat_peg_parse` with the emitted parser and generation prefix.
The Dart stream tests replay those replies at chunk sizes 1, 2, 3, 7 and the
full reply. Dart emits completed tool calls in its final chunk.

User media rows pass typed `media_marker` parts with
`<__media_fixture__>` to llama.cpp and write that marker as `<__media__>`
in the captured prompt. `@image` identifies the input image parts.
The `media` rows with several text parts and the `typedText` rows were captured
from an unmodified `llama-server` at the same commit with
`POST /apply-template` on `LFM2-VL-450M-Q4_0.gguf` and its projector
(`typedTextCapture` pins the model hash). Text-only messages keep one block per
text part. A message with an image becomes one string, and llama.cpp joins its
text parts with a newline except beside the image.
The `referenceLiteralMedia` rows retain an upstream divergence. The broad
`<__media_...__>` scan also splits literal `<__media__>` in user text.
Dart splits only its private image sentinels. Conversion to a caller prompt
inserts a zero-width space in literal runtime placeholders when images are
present, following the shared caller-prompt contract.
`referenceToolMedia` and `reasoningNone` document upstream-only behavior.

The `secondCall*`, `nonObject*Args` and `prose*` reply rows were recorded the
same way for output the call grammar cannot produce: llama.cpp keeps only the
first call without parallel tool calls, replaces non-object `args` with `{}`
and drops text outside the blocks. Dart matches these rows. It keeps text
blocks after a call as content, which llama.cpp drops, so those cases are
unit tests in `inkling_handler_test.dart` instead.

For acceptance rows, save the emitted grammar, prepend the recorded `prefill`
to each reply, then run the same build's
`test-gbnf-validator grammar.gbnf reply.txt` and read its verdict. The upstream
sampler feeds this prefix into its grammar. Dart consumes only the generated
suffix, so the required and response-schema grammar roots account for the
prefilled Inkling 1 header. The Dart compiled checks use the same validator.

An unmodified `llama-server` also loaded each template with
`--chat-template-file` on `stories15M.gguf` with `-ngl 0 -c 512 -t 2 --jinja`.
Its `POST /apply-template` responses matched the probe for both default effort
and `reasoning_effort: none`. The model hash in the fixture is for this
template-only server check.

A ranged read of the header of
[Inkling-2-Mini-IQ4_NL.gguf](https://huggingface.co/ggml-org/Inkling-2-Mini-GGUF/blob/0bdc580634ceac4c4d921f452777bf44228de9af/Inkling-2-Mini-IQ4_NL.gguf)
found EOS and EOT token ID 200006, `<|content_model_end_sampling|>`.
