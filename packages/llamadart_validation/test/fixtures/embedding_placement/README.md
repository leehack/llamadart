# Native embedding placement excerpts

`metal.txt` and `cpu.txt` (the pre-`a591cbe17` projector shape) retain only offload, llama-context construction,
projector selection/type, and compute-reservation lines from the 015-X2 local
EmbeddingGemma-2 BF16 runs on Apple M4 Max, published native v0.7.0-1
(llama.cpp `620d2225cc436ab0b001e3200e590e3b286ef9ab`). No line is edited;
model paths and unrelated metadata are omitted.

The Metal log has one 25/25 offload, one llama context, sixteen
`sched_reserve` allocations (one initial and fifteen after embedding-mode graph
changes), and two `reserve_compute_meta` allocations from the vision/audio
CLIP contexts. CPU scratch allocations also appear in the successful Metal log.
The CPU log is an actual fallback-shaped negative: 0/25 offload, CPU-only
compute, and CPU projector selections.

Pinned upstream `src/llama-context.cpp`, `llama_context::set_embeddings`, marks
a pooled context for reservation when its embeddings flag changes;
`sched_reserve` logs backend compute sizes. `tools/mtmd/clip.cpp`,
`clip_ctx::reserve_compute_meta`, logs the two projector allocations.

Tests also derive single-fault controls from these real excerpts (zero/partial
or removed offload, wrong device, zero/malformed/removed buffer, missing/extra
context, and incomplete/unattributed reservation). These altered controls are
not represented as additional hardware runs.

## Shared projector context (llama.cpp `a591cbe17`)

`metal-mtmd.txt` and `cpu-mtmd.txt` are excerpts of the #2868 macOS run of
`embedding-gguf-metal` and `embedding-gguf-cpu` (Apple M4 Max, macOS 27.2.1,
`source_commit` `ab5a180b7a`, 2026-12-07), published native `v1.1.1-1`
(llama.cpp `1579b025`). They keep whole, unedited lines in order: offload,
llama-context construction, `sched_reserve`, `load_hparams: projector:`,
`mtmd_backends` and `mtmd_context` records. Model paths and other metadata are
omitted. Source log SHA-256: Metal
`f9e6600c08b1b46a8da512bb3335f3502354a3abc4c78d5de04fc3343c54b77a`, CPU
`e4c988448c4b4803527770e7a01542554915c2c3b53681acb30e1e4c7a6b28ee`.

The Metal excerpt has one 25/25 offload, one llama context, sixteen
`sched_reserve` reservations, one projector context (`gemma4v`, `gemma4a`, then
`mtmd_backends: using MTL0 backend`) and 34 compute records (17 `MTL0`, 17
`CPU`). The CPU excerpt is a fallback-shaped negative: 0/25 offload, CPU
projector backend and CPU-only buffers.

Upstream, `tools/mtmd/mtmd-subcontext.cpp` (`mtmd_backends::mtmd_backends`) logs
the backend and `tools/mtmd/mtmd.cpp` (`mtmd_context` constructor) logs the one
compute buffer shared by the projector's encoders (llama.cpp `a591cbe17`, "mtmd:
share compute buffer among subcontext"). Tests derive single-fault controls from
these excerpts; they are not additional hardware runs.
