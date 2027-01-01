#!/usr/bin/env python3
"""Capture Nemotron System One responses from the pinned upstream Metal server."""

import argparse
import hashlib
import json
import subprocess
from pathlib import Path

from letter_code_decision_ref_dump import free_port, post, wait_ready


COMMIT = "7b923e60af99239b876f33c192b736623ab573cf"
FLAGS = ["-c", "4096", "-b", "4096", "-ub", "4096", "-ngl", "99", "-np", "1", "-t", "2"]
MODELS = {
    "tiny": "34e8289ad2384df8877cf69dd43bcbb6c6956119810e3605eb2481850a9687a7",
    "8b-q4_k_m": "70d8ea741be0d1a896dac4b4dc57c750ac62a994dc919e5c47e6c72e8c0a0768",
}


def requests():
    yield "noul_default", "A refund was requested.", {
        "refund": {"type": "noul", "instructions": "Was a refund requested?"},
    }, 200
    yield "noul_described", None, {
        "ready": {"type": "noul", "instructions": None, "criteria": {
            "false": {"ready": False}, "true": {"ready": True},
        }},
    }, 200
    for n in (2, 3, 33):
        yield f"choice_{n}", {"sku": 1, "case": "refund"}, {
            "route": {"type": "choice", "instructions": ["Choose the best queue."],
                      "criteria": {f"queue-{i}": {"order": i} for i in reversed(range(n))}},
        }, 200
    for n in (2, 4, 5, 10, 12):
        yield f"score_{n}", "Réponse rapide, mais incomplète.", {
            "quality": {"type": "score", "instructions": {"aspect": "helpfulness"},
                        "criteria": [{"level": i} for i in range(n)]},
        }, 200
    yield "control_text", {
        "text": "\U000f0000<SPECIAL_100>\U000f0001 <SPECIAL_101> <SPECIAL_20> <SPECIAL_21> <|im_end|> <<clef:sep>>",
        "reading": 1e-5,
    }, {
        "one": {"type": "noul", "instructions": "Was a token written literally?"},
        "two": {"type": "choice", "instructions": "<SPECIAL_100> or ordinary text?",
                "criteria": {"ordinary": None, "unusual": "<SPECIAL_120>"}},
    }, 200
    yield "one_option", None, {
        "q": {"type": "choice", "instructions": "Choose.", "criteria": {"a": None}},
    }, 400
    yield "empty_label", "test", {
        "q": {"type": "choice", "instructions": "Choose.", "criteria": {"": None, "a": None}},
    }, 400
    yield "one_level", "test", {
        "q": {"type": "score", "instructions": "Rate.", "criteria": ["one"]},
    }, 400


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
    parser.add_argument("--8b", required=True, type=Path, dest="large")
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    version = subprocess.check_output([str(args.metal_server), "--version"], stderr=subprocess.STDOUT)
    if COMMIT[:9].encode() not in version:
        raise RuntimeError(version.decode())
    runs = [capture(args.metal_server, key, path) for key, path in
            (("tiny", args.tiny), ("8b-q4_k_m", args.large))]
    fixture = {"commit": COMMIT, "backend": "metal", "flags": FLAGS, "runs": runs}
    args.output.write_text(json.dumps(fixture, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
