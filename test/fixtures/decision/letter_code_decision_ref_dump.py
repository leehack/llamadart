#!/usr/bin/env python3
"""Replay the decision fixture requests on backend-matched llama-server builds."""

import argparse
import hashlib
import json
import socket
import subprocess
import time
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.request import Request, urlopen


def post(port, route, body):
    request = Request(
        f"http://127.0.0.1:{port}{route}",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    try:
        with urlopen(request, timeout=120) as response:
            return response.status, json.load(response)
    except HTTPError as error:
        return error.code, json.load(error)


def wait_ready(port, process):
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError(f"llama-server exited with {process.returncode}")
        try:
            with urlopen(f"http://127.0.0.1:{port}/health", timeout=2):
                return
        except (URLError, TimeoutError):
            time.sleep(0.2)
    raise RuntimeError("llama-server did not become ready")


def capture(model, backend, fixture, server, path):
    port = free_port()
    args = [
        str(server), "-m", str(path), "--host", "127.0.0.1", "--port", str(port),
        *fixture["base_flags"], *fixture["backend_flags"][backend],
    ]
    with subprocess.Popen(args, stdout=subprocess.DEVNULL) as process:
        try:
            wait_ready(port, process)
            return capture_cases(model, backend, port)
        finally:
            process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()


def free_port():
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        return listener.getsockname()[1]


def capture_cases(model, backend, port):
    alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    codes = [*alphabet, *(a + b for a in alphabet for b in alphabet)]
    labels = []
    for code in codes:
        status, result = post(
            port, "/tokenize",
            {"content": code, "add_special": False, "parse_special": False},
        )
        if status != 200:
            raise RuntimeError(f"Tokenizing {code}: HTTP {status} {result}")
        if len(result["tokens"]) == 1:
            labels.append({"code": code, "token_id": result["tokens"][0]})
            if len(labels) == 255:
                break

    cases = {}
    for name, case in model["cases"].items():
        request = case["request"]
        status, response = post(port, "/v1/systemone", request)
        if status != case.get("status", 200):
            raise RuntimeError(f'{model["id"]}/{backend}/{name}: HTTP {status} {response}')
        response.pop("model", None)
        cases[name] = {"request": request, "response": response}
        if status != 200:
            cases[name]["status"] = status

    negative_checks = {}
    if model["family"] == "pplx-decider":
        status, _ = post(port, "/v1/systemone", {
            "state": None, "questions": {"q": {"type": "noul", "instructions": "Ready?"}},
        })
        negative_checks["null_state_status"] = status
    for count in (1, 11):
        status, _ = post(port, "/v1/systemone", {
            "state": "state",
            "questions": {"s": {"type": "score", "instructions": "Rate",
                                "criteria": [f"L{i}" for i in range(count)]}},
        })
        negative_checks[f"score_{count}_status"] = status
    if any(status != 400 for status in negative_checks.values()):
        raise RuntimeError(f"Expected HTTP 400 for invalid requests, got {negative_checks}")

    return {
        **model, "backend": backend, "valid_label_count": len(labels),
        "first_35_labels": labels[:35], "cases": cases,
        "negative_checks": negative_checks,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cpu-server", type=Path, help="7b923e60 with the recorded ARM64 FP16 patches")
    parser.add_argument("--metal-server", type=Path, help="unmodified 7b923e60")
    parser.add_argument("--models", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--model", action="append", help="update only the given fixture model IDs")
    parser.add_argument(
        "--seed", type=Path, default=Path(__file__).with_name(
            "letter_code_decision_llama_cpp_7b923e60_reference.json"
        ),
    )
    args = parser.parse_args()
    if args.cpu_server is None and args.metal_server is None:
        parser.error("provide --cpu-server, --metal-server or both")

    fixture = json.loads(args.seed.read_text())
    runs = {(run["id"], run["backend"]): run for run in fixture["runs"]}
    models = {run["id"]: run for run in fixture["runs"]}
    for model_id in args.model or models:
        model = models[model_id]
        path = args.models / model["file"]
        with path.open("rb") as source:
            digest = hashlib.file_digest(source, "sha256").hexdigest()
        if digest != model["sha256"]:
            raise RuntimeError(f"{model_id}: unexpected SHA-256 {digest}")
        for backend, server in (("cpu", args.cpu_server), ("metal", args.metal_server)):
            if server is not None:
                print(f"{model_id}: capturing {backend}", flush=True)
                seed = runs.get((model_id, backend), model)
                runs[(model_id, backend)] = capture(seed, backend, fixture, server, path)

    fixture["runs"] = sorted(
        runs.values(), key=lambda run: (run["family"] != "vllm-d3",
                                       run["id"].startswith("tiny"), run["backend"]),
    )
    args.output.write_text(json.dumps(fixture, ensure_ascii=False, indent=2) + "\n")


if __name__ == "__main__":
    main()
