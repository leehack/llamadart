#!/usr/bin/env python3
"""Verify a full-page Safari cache reload with origin-server GET counts."""

import argparse
import hashlib
import ipaddress
import json
import os
import platform
import re
import secrets
import shutil
import ssl
import subprocess
import tempfile
import threading
import time
from datetime import datetime, timezone
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote, urlsplit
from urllib.request import urlopen

from safari_webdriver import SafariSession

BUILD = Path("build/web_safari_cache_warm_reload")
FIXTURE = Path("test/e2e/webgpu/fixtures/safari_cache_warm_reload.html")
PHASES = ("cold", "warm-direct", "warm-worker")
ARTIFACTS = ("model", "mmproj")
REMOTE_AUTHORITY = re.compile(
    r"^https?://([A-Za-z0-9.-]+|\[[0-9A-Fa-f:.]+\])(?::([0-9]{1,5}))?(?=[/?]|$)",
    re.IGNORECASE,
)
REMOTE_URL_POLICY = (
    "public HTTP(S) URL without credentials or fragments. "
    "The only allowed query is ?download=true or ?download=1."
)


def utc_now():
    return datetime.now(timezone.utc).isoformat()


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as data:
        for chunk in iter(lambda: data.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def validate_remote_url(kind, remote_url):
    """Validate the raw URL and return its path."""
    error = f"{kind} URL must be a {REMOTE_URL_POLICY}"
    # Keep the decision on the raw text, as in run_local_e2e.dart.
    if re.search(r"[^!-~]|[@#\\]", remote_url):
        raise ValueError(error)
    authority = REMOTE_AUTHORITY.match(remote_url)
    if authority is None:
        raise ValueError(error)
    host, port = authority.groups()
    if host.startswith("["):
        if re.search(r"[0-9A-Fa-f]{5,}", host):
            raise ValueError(error)
        if "." in host and re.search(r"[:.]0[0-9]+(?=\.|\])", host):
            raise ValueError(error)
        try:
            ipaddress.IPv6Address(host[1:-1])
        except ValueError:
            raise ValueError(error) from None
    if port is not None and not 1 <= int(port) <= 65535:
        raise ValueError(error)
    path, separator, query = remote_url[authority.end():].partition("?")
    if separator and query.lower() not in ("download=true", "download=1"):
        raise ValueError(error)
    return path


def stage_artifact(kind, local_path, remote_url, staging):
    if remote_url is not None:
        name = Path(unquote(validate_remote_url(kind, remote_url))).name
        path = staging / f"{kind}.gguf"
        try:
            with urlopen(remote_url, timeout=120) as response, path.open("wb") as output:
                shutil.copyfileobj(response, output)
        except (OSError, ValueError) as error:
            raise ValueError(f"{kind} download failed ({type(error).__name__})") from None
    else:
        path = Path(local_path).resolve()
        name = path.name

    if not re.fullmatch(r"[A-Za-z0-9_.-]+\.gguf", name, re.IGNORECASE):
        raise ValueError(f"{kind} must have a plain .gguf filename")
    if re.search(r"-\d{5}-of-\d{5}\.gguf$", name, re.IGNORECASE):
        raise ValueError(f"{kind} must be a single GGUF file")
    with path.open("rb") as data:
        if data.read(4) != b"GGUF":
            raise ValueError(f"{kind} does not start with a GGUF header")
    return name, path, {"sha256": sha256(path), "size_bytes": path.stat().st_size}


def verify_receipt(report, counts, gpu):
    if error := report.get("error"):
        raise ValueError(str(error))
    for key in ("device", "os", "safari", "userAgent"):
        value = report.get(key)
        if not isinstance(value, str) or not value.strip():
            raise ValueError(f"Missing Safari provenance: {key}")
    for phase in ("cold", "cached"):
        seen = report.get(phase, {})
        if not isinstance(seen, dict) or any(seen.get(kind) is not True for kind in ARTIFACTS):
            raise ValueError(f"{phase} cache query did not find both GGUF files")
    for kind in ARTIFACTS:
        if counts["cold"][kind] < 1:
            raise ValueError(f"cold must make at least one {kind} GET")
        for phase in PHASES[1:]:
            if counts[phase][kind] != 0:
                raise ValueError(f"{phase} must make zero {kind} GETs (saw {counts[phase][kind]})")
    for mode, execution in (("direct", "main-thread"), ("worker", "worker")):
        load = report.get(mode, {})
        if not isinstance(load, dict):
            raise ValueError(f"Missing {mode} runtime report")
        if load.get("execution") != execution or load.get("worker_fallback_reason"):
            raise ValueError(f"{mode} did not use the requested execution mode")
        if load.get("mmproj_loaded") != "1":
            raise ValueError(f"{mode} did not load the projector")
        if load.get("supportsVision") is not True and load.get("supportsAudio") is not True:
            raise ValueError(f"{mode} did not expose projector media support")
        if not load.get("tokenCount"):
            raise ValueError(f"{mode} did not tokenize")
        if load.get("isGpuActive") is not gpu:
            raise ValueError(f"{mode} did not use the requested backend")


class Probe:
    def __init__(self, gpu, bridge, artifacts):
        self.gpu = gpu
        self.bridge = bridge
        self.artifacts = artifacts
        self.prefix = f"/{secrets.token_hex(12)}/"
        self.lock = threading.Lock()
        self.done = threading.Event()
        self.receipt = None
        self._pages = {}
        self._requests = []

    def start(self, phase, page):
        with self.lock:
            order = len(self._pages)
            if order >= len(PHASES) or phase != PHASES[order] or not page or self.receipt:
                raise ValueError("Unexpected phase transition. Start a fresh runner to retry.")
            if phase == "warm-direct" and page == self._pages["cold"]:
                raise ValueError("The warm phase must start in a new document.")
            if phase == "warm-worker" and page != self._pages["warm-direct"]:
                raise ValueError("The warm phases must share their reloaded document.")
            self._pages[phase] = page

    def record_get(self, kind, path, byte_range):
        with self.lock:
            phase = next(reversed(self._pages), "before-cold")
            self._requests.append({
                "time_utc": utc_now(), "phase": phase, "artifact": kind,
                "path": path, "range": byte_range,
            })

    def finish(self, report):
        with self.lock:
            if self.receipt is not None:
                return self.receipt
            counts = {
                phase: {kind: 0 for kind in ARTIFACTS}
                for phase in ("before-cold", *PHASES)
            }
            for request in self._requests:
                counts[request["phase"]][request["artifact"]] += 1
            receipt = {
                "result": "PASS",
                "finished_utc": utc_now(),
                "backend": "webgpu" if self.gpu else "cpu-wasm",
                "bridge": self.bridge,
                "artifacts": {kind: asset[2] for kind, asset in self.artifacts.items()},
                "get_counts": counts,
                "requests": self._requests.copy(),
                "browser": report,
            }
            try:
                if not report.get("error") and tuple(self._pages) != PHASES:
                    raise ValueError("The browser did not finish all phases.")
                verify_receipt(report, counts, self.gpu)
            except ValueError as error:
                receipt.update(result="FAIL", error=str(error))
            self.receipt = receipt
            return receipt


class Handler(SimpleHTTPRequestHandler):
    _range = None

    def __init__(self, *args, probe):
        self.probe = probe
        super().__init__(*args)

    def end_headers(self):
        # An HTTP-cache hit would hide a bridge-cache miss from the GET ledger.
        self.send_header("Cache-Control", "no-store")
        self.send_header("Cross-Origin-Opener-Policy", "same-origin")
        self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
        self.send_header("Cross-Origin-Resource-Policy", "cross-origin")
        super().end_headers()

    def log_message(self, *_):
        pass

    def send_json(self, result, status=200):
        body = json.dumps(result).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _relative_path(self):
        return urlsplit(self.path).path.removeprefix(self.probe.prefix)

    def _artifact_path(self, kind):
        return f"files/{kind}/{self.probe.artifacts[kind][0]}"

    def send_head(self):
        path = self._relative_path()
        if path == "config.json" and self.command == "GET":
            self.send_json({
                "gpu": self.probe.gpu,
                **{kind: self._artifact_path(kind) for kind in ARTIFACTS},
            })
            return None

        self.file_path = {
            "probe.html": FIXTURE,
            "safari_cache_warm_reload.js": BUILD / "safari_cache_warm_reload.js",
        }.get(path)
        for kind in ARTIFACTS:
            if path == self._artifact_path(kind):
                self.file_path = self.probe.artifacts[kind][1]
                if self.command == "GET":
                    self.probe.record_get(kind, urlsplit(self.path).path, self.headers.get("Range"))

        if re.fullmatch(r"webgpu_bridge/llama_webgpu_[\w]+\.(js|wasm)", path):
            self.file_path = BUILD / path
        if self.file_path is None:
            self.send_error(404)
            return None
        self._range = None
        path = str(self.file_path)
        content_type = self.guess_type(path)
        try:
            file = open(path, "rb")
        except OSError:
            self.send_error(404, "File not found")
            return None

        file_stat = os.fstat(file.fileno())
        file_size = file_stat.st_size
        range_header = self.headers.get("Range")
        byte_range = self._parse_single_byte_range(range_header, file_size)

        if byte_range == "invalid":
            file.close()
            self.send_response(416)
            self.send_header("Content-Range", f"bytes */{file_size}")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return None

        if byte_range is not None:
            start, end = byte_range
            self._range = (start, end)
            self.send_response(206)
            self.send_header("Content-type", content_type)
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Range", f"bytes {start}-{end}/{file_size}")
            self.send_header("Content-Length", str(end - start + 1))
            self.send_header("Last-Modified", self.date_time_string(file_stat.st_mtime))
            self.end_headers()
            return file

        self.send_response(200)
        self.send_header("Content-type", content_type)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(file_size))
        self.send_header("Last-Modified", self.date_time_string(file_stat.st_mtime))
        self.end_headers()
        return file

    def copyfile(self, source, outputfile):
        if self._range is None:
            return super().copyfile(source, outputfile)

        start, end = self._range
        source.seek(start)
        remaining = end - start + 1
        while remaining > 0:
            chunk = source.read(min(1024 * 1024, remaining))
            if not chunk:
                break
            outputfile.write(chunk)
            remaining -= len(chunk)

    def _parse_single_byte_range(
        self,
        range_header: str | None,
        file_size: int,
    ) -> tuple[int, int] | str | None:
        if not range_header:
            return None
        if not range_header.startswith("bytes=") or "," in range_header:
            return None

        start_text, separator, end_text = range_header[6:].partition("-")
        if separator != "-":
            return None

        try:
            if start_text == "":
                suffix_length = int(end_text)
                if suffix_length <= 0:
                    return "invalid"
                start = max(0, file_size - suffix_length)
                end = file_size - 1
            else:
                start = int(start_text)
                end = int(end_text) if end_text else file_size - 1
        except ValueError:
            return None

        if start < 0 or start >= file_size or end < start:
            return "invalid"

        return (start, min(end, file_size - 1))


    def do_POST(self):
        path = self._relative_path()
        if path not in ("phase", "receipt"):
            self.send_error(404)
            return
        try:
            length = int(self.headers.get("Content-Length", 0))
            if not 0 < length <= 64 * 1024:
                raise ValueError("Invalid probe payload length")
            payload = json.loads(self.rfile.read(length))
            if not isinstance(payload, dict):
                raise ValueError("Probe payload must be an object")
            if path == "phase":
                self.probe.start(payload.get("phase"), payload.get("page"))
                self.send_json({"phase": payload["phase"]})
            else:
                receipt = self.probe.finish(payload)
                self.send_json({key: receipt[key] for key in ("result", "error") if key in receipt})
                self.probe.done.set()
        except ValueError as error:
            self.send_error(400, str(error))


def drive_safari(probe, url):
    with SafariSession(command_timeout_s=60) as session:
        identity = {
            "device": subprocess.check_output(
                ["/usr/sbin/sysctl", "-n", "hw.model"], text=True
            ).strip(),
            "os": f"macOS {platform.mac_ver()[0]}",
            "safari": session.capabilities["browserVersion"],
        }
        session.navigate(url)
        deadline = time.monotonic() + 60
        while not probe.done.is_set():
            if session.execute(
                "if (!window.startSafariCacheProbe) return false;"
                "window.startSafariCacheProbe(arguments[0]); return true;",
                identity,
            ):
                return probe.done.wait(timeout=600)
            if time.monotonic() >= deadline:
                raise RuntimeError("Safari loaded the page but the cache fixture did not start.")
            probe.done.wait(timeout=0.2)
        return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for kind in ARTIFACTS:
        options = parser.add_mutually_exclusive_group(required=True)
        options.add_argument(f"--{kind}-path")
        options.add_argument(f"--{kind}-url", help=f"Use a {REMOTE_URL_POLICY}")
    parser.add_argument("--backend", choices=("cpu", "webgpu"), default="cpu")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", default=7358, type=int)
    parser.add_argument("--serve-only", action="store_true")
    parser.add_argument("--tls-cert")
    parser.add_argument("--tls-key")
    parser.add_argument("--bridge-tag", required=True)
    parser.add_argument("--manifest-sha256", required=True)
    args = parser.parse_args()
    if bool(args.tls_cert) != bool(args.tls_key):
        parser.error("--tls-cert and --tls-key must be supplied together")

    try:
        for kind in ARTIFACTS:
            if (remote_url := getattr(args, f"{kind}_url")) is not None:
                validate_remote_url(kind, remote_url)
    except ValueError as error:
        parser.exit(1, f"Safari cache probe: {error}\n")

    with tempfile.TemporaryDirectory(prefix="safari-cache-") as temporary:
        try:
            manifest = BUILD / "webgpu_bridge/manifest.json"
            manifest_hash = sha256(manifest)
            if manifest_hash != args.manifest_sha256:
                raise ValueError("The bridge manifest does not match the pinned SHA-256.")

            artifacts = {
                kind: stage_artifact(
                    kind, getattr(args, f"{kind}_path"), getattr(args, f"{kind}_url"),
                    Path(temporary),
                )
                for kind in ARTIFACTS
            }
            probe = Probe(
                args.backend == "webgpu",
                {"tag": args.bridge_tag, "manifest_sha256": manifest_hash},
                artifacts,
            )
            with ThreadingHTTPServer((args.host, args.port), partial(Handler, probe=probe)) as server:
                scheme = "http"
                if args.tls_cert:
                    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
                    tls.load_cert_chain(args.tls_cert, args.tls_key)
                    server.socket = tls.wrap_socket(server.socket, server_side=True)
                    scheme = "https"
                url = f"{scheme}://{args.host}:{server.server_port}{probe.prefix}probe.html"
                thread = threading.Thread(target=server.serve_forever, daemon=True)
                thread.start()
                try:
                    print(f"Safari cache probe: {url}", flush=True)
                    if args.serve_only:
                        completed = probe.done.wait(timeout=1200)
                    else:
                        completed = drive_safari(probe, url)
                    if not completed:
                        probe.finish({"error": "Timed out waiting for the Safari probe."})
                finally:
                    server.shutdown()
                    thread.join()

            receipt = probe.receipt
            receipt_path = BUILD / f"receipt-{probe.prefix.strip('/')}.json"
            receipt_path.write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")
            print(receipt_path.read_text(encoding="utf-8"), end="")
            print(f"Receipt: {receipt_path}")
            return 0 if receipt["result"] == "PASS" else 1
        except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
            parser.exit(1, f"Safari cache probe: {error}\n")


if __name__ == "__main__":
    raise SystemExit(main())
