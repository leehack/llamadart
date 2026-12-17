"""Load a GGUF with a 4 GiB + 128 KiB tensor in Chromium memory64."""

import argparse
import json
import os
import platform
import struct
from pathlib import Path
from tempfile import TemporaryDirectory

from playwright.sync_api import sync_playwright

from playwright_web_js_backed_model_staging import (
    BUILD,
    run_case,
    setup_measurement_loaders,
    sha256,
)


GIB = 1 << 30
EMBEDDING = 1024
TOKENS = ("<unk>", "<s>", "</s>", "▁", "x", "y", "<0x0A>")
F32 = 0
Q4_0 = 2


def gguf_string(value):
    encoded = value.encode()
    return struct.pack("<Q", len(encoded)) + encoded


def gguf_array(element_type, elements):
    return struct.pack("<IQ", element_type, len(elements)) + b"".join(elements)


def model_metadata(width):
    return {
        "general.architecture": (8, gguf_string("llama")),
        **{
            key: (4, struct.pack("<I", value))
            for key, value in {
                "llama.context_length": 512,
                "llama.embedding_length": EMBEDDING,
                "llama.block_count": 1,
                "llama.feed_forward_length": width,
                "llama.attention.head_count": 1,
                "llama.rope.dimension_count": EMBEDDING,
            }.items()
        },
        "llama.attention.layer_norm_rms_epsilon": (6, struct.pack("<f", 1e-5)),
        "tokenizer.ggml.model": (8, gguf_string("llama")),
        "tokenizer.ggml.tokens": (9, gguf_array(8, list(map(gguf_string, TOKENS)))),
        "tokenizer.ggml.scores": (9, gguf_array(6, [bytes(4)] * len(TOKENS))),
        "tokenizer.ggml.token_type": (
            9, gguf_array(5, [struct.pack("<i", kind) for kind in (2, 3, 3, 1, 1, 1, 6)])
        ),
    }


def write_shard(path, index, tensors, tensor_count, metadata):
    fields = dict(metadata)
    if index is not None:
        fields |= {
            "split.no": (2, struct.pack("<H", index)),
            "split.count": (2, struct.pack("<H", 2)),
            "split.tensors.count": (5, struct.pack("<i", tensor_count)),
        }
    with path.open("wb") as stream:
        stream.write(struct.pack("<4sIQQ", b"GGUF", 3, len(tensors), len(fields)))
        for key, (value_type, value) in fields.items():
            stream.write(gguf_string(key))
            stream.write(struct.pack("<I", value_type))
            stream.write(value)
        offset = 0
        for name, dims, kind, size, _ in tensors:
            stream.write(gguf_string(name))
            stream.write(struct.pack("<I", len(dims)))
            stream.write(struct.pack(f"<{len(dims)}QIQ", *dims, kind, offset))
            offset += (size + 31) // 32 * 32
        data_start = (stream.tell() + 31) // 32 * 32
        for _, _, _, size, payload in tensors:
            # Only the suffix holds nonzero data for the large tensors.
            stream.seek(data_start + size - len(payload))
            stream.write(payload or b"\0")
            data_start += (size + 31) // 32 * 32
        stream.truncate(data_start)


def vector(**values):
    floats = [0.0] * EMBEDDING
    for index, value in values.items():
        floats[int(index[1:])] = value
    return struct.pack(f"<{EMBEDDING}f", *floats)


def fixture(directory, name, width, split=True):
    def f32(name, dims, values):
        return name, dims, F32, 4 * dims[0] * (dims[1] if len(dims) == 2 else 1), values

    ones = struct.pack(f"<{EMBEDDING}f", *[1.0] * EMBEDDING)
    # The token embedding feeds the last gate/up block through its final input.
    embedding = vector(i0=1, i1023=1)
    # Without the last down weight the output stays on embedding and x wins.
    output = (
        bytes(4 * EMBEDDING * 4)
        + vector(i0=1.5)
        + vector(i1023=1)
        + bytes(4 * EMBEDDING)
    )
    # Last Q4_0 element: scale 1 and nibble 9 in the final high nibble.
    q4_last = struct.pack("<e", 1) + b"\x88" * 15 + b"\x98"
    down = f32("blk.0.ffn_down.weight", (width, EMBEDDING), struct.pack("<f", 1))
    other = [
        f32("token_embd.weight", (EMBEDDING, len(TOKENS)), embedding * len(TOKENS)),
        f32("output_norm.weight", (EMBEDDING,), ones),
        f32("output.weight", (EMBEDDING, len(TOKENS)), output),
        f32("blk.0.attn_norm.weight", (EMBEDDING,), ones),
        *[
            f32(f"blk.0.attn_{part}.weight", (EMBEDDING, EMBEDDING), bytes(1))
            for part in ("q", "k", "v", "output")
        ],
        f32("blk.0.ffn_norm.weight", (EMBEDDING,), ones),
        *[
            (
                f"blk.0.ffn_{part}.weight",
                (EMBEDDING, width),
                Q4_0,
                18 * EMBEDDING // 32 * width,
                q4_last,
            )
            for part in ("gate", "up")
        ],
    ]
    if not split:
        path = directory / f"{name}.gguf"
        write_shard(path, None, [down, *other], len(other) + 1, model_metadata(width))
        return [path], down[3]
    shards = [directory / f"{name}-{index:05d}-of-00002.gguf" for index in (1, 2)]
    write_shard(shards[0], 0, [down], len(other) + 1, model_metadata(width))
    write_shard(shards[1], 1, other, len(other) + 1, {})
    return shards, down[3]


def run(origin, directory):
    width = 4 * GIB // (4 * EMBEDDING) + 32
    small, _ = fixture(directory, "staging-control", 32)
    split, tensor_bytes = fixture(directory, "staging-oversized", width)
    single, _ = fixture(directory, "staging-oversized-single", width, split=False)
    split_bytes = sum(path.stat().st_size for path in split)
    single_bytes = single[0].stat().st_size

    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(
            channel="chromium",
            executable_path=os.environ.get("LLAMADART_CHROMIUM_EXECUTABLE"),
            args=["--enable-precise-memory-info"],
        )
        try:
            print(json.dumps({
                "browser": browser.version,
                "host": platform.platform(),
                "manifest_sha256": sha256(BUILD / "bridge" / "manifest.json"),
                "tensor_bytes": tensor_bytes,
                "files": [
                    {"bytes": path.stat().st_size, "sha256": sha256(path)}
                    for path in (*split, *single)
                ],
            }), flush=True)
            for worker in (False, True):
                for name, model, hint, stage in (
                    ("small-control", small, sum(p.stat().st_size for p in small), None),
                    ("underreported-at-ceiling", split, 4 * GIB, None),
                    ("accurate-above-ceiling", split, split_bytes, None),
                    ("explicit-staging", split, split_bytes, True),
                    ("single-file-underreported", single, 4 * GIB, None),
                    ("single-file-accurate", single, single_bytes, None),
                    ("single-file-explicit", single, single_bytes, True),
                ):
                    result = run_case(
                        browser, origin, f"{origin}/{model[0].as_posix()}",
                        name=name, worker=worker, stage=stage, mem64=True,
                        model_bytes_hint=hint, prompt="x",
                    )
                    assert result["output"].strip() == "y", result
                    notes = result["runtime_notes"].split(";")
                    heap_resident = (
                        name.startswith("single-file")
                        and "model_staging_js_backed" in notes
                    )
                    assert ("model_staging_heap_resident" in notes) == heap_resident, result
        finally:
            browser.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin")
    args = parser.parse_args()
    setup_measurement_loaders()
    with TemporaryDirectory(dir=BUILD, prefix="memory64-") as directory:
        run(args.origin, BUILD / Path(directory).name)


if __name__ == "__main__":
    main()
