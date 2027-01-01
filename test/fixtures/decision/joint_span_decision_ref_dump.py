#!/usr/bin/env python3
"""Capture Clef System One responses from the pinned upstream Metal server."""

import argparse
import hashlib
import json
import subprocess
from pathlib import Path

from letter_code_decision_ref_dump import free_port, post, wait_ready


COMMIT = "7b923e60af99239b876f33c192b736623ab573cf"
FLAGS = ["-c", "4096", "-b", "4096", "-ub", "4096", "-ngl", "99", "-np", "1", "-t", "2", "--no-warmup"]
MODELS = {
    "tiny": "c921ae512ff384e4cb5fcef8d2c0017ef0c01b38fbec5ddcf01ba078e7b20012",
    "flash-q4_k_m": "eef2968c238a80d49d340430f22410ea3db9934ad1c6fdb233a503cbf9a9b54e",
}


def question(kind, instructions, criteria=None):
    return {"type": kind, "instructions": instructions, "criteria": criteria}


def requests():
    yield "noul_default", "A refund was requested.", {
        "refund": question("noul", "Was a refund requested?"),
    }, 200
    yield "noul_described", {"ready": True}, {
        "ready": question("noul", "Ready?", {"false": "wait", "true": "proceed"}),
    }, 200
    for n in (1, 2, 3, 33):
        yield f"choice_{n}", {"sku": 1, "case": "refund"}, {
            "route": question("choice", ["Choose the best queue."],
                              {f"queue-{i}": {"order": i} for i in reversed(range(n))}),
        }, 200
    for n in (2, 4, 5, 10, 12):
        yield f"score_{n}", "Réponse rapide, mais incomplète.", {
            "quality": question("score", {"aspect": "helpfulness"},
                                [{"level": i} for i in range(n)]),
        }, 200 if n <= 10 else 400
    yield "joint_json", {"é": ["雪", {"z": 1e-5, "a": True}], "name": "café"}, {
        "route": question("choice", "Quel groupe ?", {"🧪": "test", "é": "autre", "a": None}),
        "ready": question("noul", {"predicate": ["prêt", True]}),
        "quality": question("score", ["Qualité ?"], [None, "bonne", {"z": 2, "a": "bien"}]),
    }, 200
    yield "marker_text", {"literal": "<<clef:question>>"}, {
        "one<<clef:option>>": question("noul", "Literal <<clef:sep>>?", {
            "true": "« <<clef:option>> »", "false": "ordinary",
        }),
        "two": question("choice", "Which marker?", {"<<clef:question>>": "<<clef:sep>>", "none": None}),
    }, 200
    transcript = ('<think>Plan</think> <tool_call>{"action":"lookup"}</tool_call> '
                  '<tool_response>Found</tool_response>')
    yield "transcript_state", {"transcript": transcript}, {
        "ready": question("noul", "Did the lookup return a result?"),
    }, 200
    yield "transcript_instructions", "The lookup succeeded.", {
        "ready": question("noul", [transcript, "Did the lookup return a result?"]),
    }, 200
    yield "transcript_options", "Classify the final event from the transcript.", {
        "event": question("choice", "Which option describes completion?", {
            "<tool_response>": transcript,
            "</tool_response>": "The tool result ended.",
            "<think>": "Thinking </think>",
            "</think>": "Planning ended.",
            "<tool_call>": "Calling </tool_call>",
            "</tool_call>": "The request ended.",
        }),
    }, 200
    yield "missing_state", None, {"q": question("noul", "Ready?")}, 400
    yield "missing_instructions", "test", {"q": question("noul", None)}, 400
    yield "empty_instructions", "test", {"q": question("noul", "")}, 400
    yield "empty_choice", "test", {"q": question("choice", "Pick.", {})}, 400
    yield "one_level", "test", {"q": question("score", "Rate.", ["one"])}, 400


def capture(server, model_id, model):
    with model.open("rb") as source:
        digest = hashlib.file_digest(source, "sha256").hexdigest()
    if digest != MODELS[model_id]:
        raise RuntimeError(f"{model_id}: unexpected SHA-256 {digest}")
    port = free_port()
    args = [str(server), "-m", str(model), "--host", "127.0.0.1", "--port", str(port), *FLAGS]
    cases = {}
    with subprocess.Popen(args, stdout=subprocess.DEVNULL) as process:
        try:
            wait_ready(port, process)
            for name, state, questions, expected in requests():
                request = {"state": state, "questions": questions}
                status, response = post(port, "/v1/systemone", request)
                if status != expected:
                    raise RuntimeError(f"{model_id}/{name}: HTTP {status} {response}")
                response.pop("model", None)
                cases[name] = {"request": request, "status": status, "response": response}
        finally:
            process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
    return {"id": model_id, "sha256": digest, "cases": cases}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--metal-server", required=True, type=Path)
    parser.add_argument("--tiny", required=True, type=Path)
    parser.add_argument("--flash", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    version = subprocess.check_output([str(args.metal_server), "--version"], stderr=subprocess.STDOUT)
    if COMMIT[:9].encode() not in version:
        raise RuntimeError(version.decode())
    runs = [capture(args.metal_server, model_id, model) for model_id, model in
            (("tiny", args.tiny), ("flash-q4_k_m", args.flash))]
    fixture = {"commit": COMMIT, "backend": "metal", "flags": FLAGS, "runs": runs}
    args.output.write_text(json.dumps(fixture, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
