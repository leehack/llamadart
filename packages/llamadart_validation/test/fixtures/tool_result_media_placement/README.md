# Native tool-result media placement excerpts

`metal.txt` keeps the pre-llama.cpp-`a591cbe17` projector shape (per-encoder
`clip_ctx` and `reserve_compute_meta` records), added in #1483.

`metal-mtmd.txt` and `cpu-mtmd.txt` are excerpts of the #2868 macOS run of
`qwen3vl-gguf-metal` and `qwen3vl-gguf-cpu` (Apple M4 Max, macOS 27.2.1,
`source_commit` `ab5a180b7a`, 2026-12-07), published native `v1.1.1-1`
(llama.cpp `1579b025`). They keep whole, unedited lines in order: offload,
llama-context construction, `sched_reserve`, `load_hparams: projector:`,
`mtmd_backends` and `mtmd_context` records. Model paths and other metadata are
omitted. Source log SHA-256: Metal
`78650720c1a15d70108991ff4e93f3c16e569ef77c786faa7fe4ef4e78693d4e`, CPU
`bed37c39ce573a2603fa17d13361ed32057a56f75e087eee317cc59bc193bb22`.

The Metal excerpt has three loads, each with one llama reservation and one
`qwen3vl_merger` projector context (`mtmd_backends: using MTL0 backend`), and 12
compute records (6 `MTL0`). The CPU excerpt is a fallback-shaped negative: 0/29
offload, CPU projector backend and CPU-only buffers.

Upstream, `tools/mtmd/mtmd-subcontext.cpp` (`mtmd_backends::mtmd_backends`) logs
the backend and `tools/mtmd/mtmd.cpp` (`mtmd_context` constructor) logs the one
compute buffer shared by the projector's encoders (llama.cpp `a591cbe17`).
Tests derive single-fault controls from these excerpts; they are not additional
hardware runs.
