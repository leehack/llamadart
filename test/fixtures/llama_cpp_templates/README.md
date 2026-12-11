# Vendored llama.cpp chat templates

Copied verbatim from `models/templates` in [ggml-org/llama.cpp](https://github.com/ggml-org/llama.cpp)
at the ref pinned in `tool/testing/llama_cpp_templates.ref`. Only the templates
that `test/unit/core/template/handlers/firefunction_v2_handler_test.dart`,
`test/unit/core/template/handlers/gemma4_handler_test.dart`,
`test/unit/core/template/handlers/qwen3_coder_xml_handler_test.dart`,
`test/unit/core/template/template_message_json_parity_test.dart`,
`test/unit/core/template/tool_result_user_turn_render_test.dart`,
`test/unit/core/template/command_r_render_failure_test.dart`,
`test/unit/core/template/enable_thinking_render_parity_test.dart`,
`test/unit/core/template/thinking_template_kwargs_parity_test.dart`,
`test/unit/core/template/forced_open_grammar_test.dart`,
`test/unit/core/template/cohere_control_markers_test.dart`,
`test/unit/core/template/bos_eos_render_parity_test.dart`,
`test/e2e/template/specialized_tool_grammar_validation_e2e_test.dart`,
`test/integration/core/engine/forced_open_thought_upstream_test.dart`,
`test/integration/core/engine/closed_thought_upstream_test.dart`,
`test/integration/core/engine/ling3_tool_call_upstream_test.dart`,
`test/integration/core/template/ling3_call_grammar_test.dart`,
`test/integration/core/template/llm_jp_harmony_call_grammar_test.dart`,
`test/unit/core/template/handlers/llm_jp_harmony_handler_test.dart` and
`test/integration/core/engine/xml_parallel_tool_calls_upstream_test.dart` read live
here, so those tests run on a clean checkout with no network.

`IFM-K2-Horizon.jinja` is copied verbatim from llama.cpp v1.1.1
(`1579b025`). `k2_horizon_handler_test.dart` uses it for detection and rendering,
and `k2_horizon_call_grammar_test.dart` and the compiled grammar suite use it
for parser, streaming, and grammar checks.

`OVHaiLLM-Olala-v1.0-mini.jinja` is copied verbatim from llama.cpp v1.1.1
(`1579b025`) for Olala detection, rendering, and framing tests.

`muse-spark.jinja` is copied verbatim from llama.cpp v1.1.1
(`1579b025`) and used by `muse_spark_handler_test.dart` and
`muse_spark_framing_test.dart`.

`GigaChat3-10B-A1.8B.jinja` is copied verbatim from llama.cpp v1.1.1
(`1579b025`) and read by `gigachat_v3_handler_test.dart`.

`swiss-ai-Apertus-v1.5.jinja` is copied verbatim from llama.cpp v1.1.1
(`1579b02545274244eb159d204218d8dfab37baf0`). Its prompt, parser, and grammar
fixtures are documented in [Apertus v1.5 upstream evidence](../apertus15_upstream.md).

`inclusionai-ling-3.0-flash.jinja` is copied from llama.cpp `v0.9.0`
(`cd959bae9`), the native pin, because the ref above predates it; it is not in
the release tarball the detection test downloads.

`llama-cpp-deepseek-r1.jinja` and `NVIDIA-Nemotron-Nano-v2.jinja` are copied from
llama.cpp `v0.9.0` (`cd959bae9`) too, for `closed_thought_upstream_test.dart`:
both open the thought whatever the thinking flag.

`LFM3.jinja` is copied from llama.cpp `v1.1.1` (`1579b025`), and is
identical at the admitted native revision `17152752`. Its upstream MIT
notice is in `LFM3.LICENSE`. Its upstream capabilities are recorded in
[`../lfm3_upstream.md`](../lfm3_upstream.md).

`Qwen4-35B-A3B.jinja` is copied verbatim from llama.cpp `v1.1.1`
(`1579b025`). The [Qwen4 template](https://huggingface.co/Qwen/Qwen4-35B-A3B/blob/419177e/tokenizer-compat/chat_template.jinja)
is licensed under Apache-2.0. Its license is in `Qwen4-35B-A3B.LICENSE`.

`llm-jp-llm-jp-4.1-8b-thinking.jinja` is copied verbatim from llama.cpp `v1.1.1`
(`1579b025`), which the ref above predates. Its llama-server replies are in
[`../llm_jp_harmony_upstream.json`](../llm_jp_harmony_upstream.json).

`thinkingmachines-Inkling.jinja` and `thinkingmachines-Inkling-2-Small.jinja`
are copied verbatim from [llama.cpp v1.1.1](https://github.com/ggml-org/llama.cpp/tree/1579b02545274244eb159d204218d8dfab37baf0/models/templates).
Their [Inkling prompt and reply fixtures](../inkling_upstream.md) use that version.

`test/integration/core/template/llama_cpp_template_detection_integration_test.dart`
needs the full set and only reads it from `LLAMA_CPP_TEMPLATES_DIR`, defaulting to
`.dart_tool/llama_cpp/models/templates`. Nothing in the test provisions that
directory: CI downloads the release tarball at the pinned ref, and locally
`tool/testing/prepare_llama_cpp_source.sh` clones the source tree there.

To refresh, at a newer llama.cpp tag:

1. Update `tool/testing/llama_cpp_templates.ref`.
2. Re-run `tool/testing/prepare_llama_cpp_source.sh` and copy the files here.
3. Reconcile the expectation map and `unclassifiedTemplates` in the detection test.
