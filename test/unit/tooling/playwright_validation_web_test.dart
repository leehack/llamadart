@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

import 'support/bounded_process.dart';

void main() {
  test(
    'redacts, bounds and frames the browser capture before persistence',
    () async {
      final result = await runBoundedProcess(
        Platform.isWindows ? 'python' : 'python3',
        ['-B', '-c', _redaction],
        timeout: const Duration(seconds: 30),
      );
      expect(result.exitCode, 0, reason: result.stderr);
    },
  );

  test(
    'Chrome preserves browser worker identities and console boundaries',
    () async {
      final result = await runBoundedProcess(
        Platform.isWindows
            ? '.dart_tool/playwright-python/Scripts/python.exe'
            : '.dart_tool/playwright-python/bin/python',
        ['-B', '-c', _browser],
        timeout: const Duration(seconds: 45),
      );
      expect(result.exitCode, 0, reason: result.stderr);
    },
    tags: ['local-only'],
  );
}

const _redaction = r'''
import base64
import getpass
import hashlib
import json
import re
import sys
from pathlib import Path
from urllib.parse import quote
from unittest.mock import patch
sys.path.insert(0, "tool/testing")
import playwright_validation_web as capture_module
from playwright_validation_web import Capture, capture_journal, encode, origin_path, redact_json

origin = "http://127.0.0.1:1234"
path = "/webgpu_bridge/llama_webgpu_bridge_worker.js"
secret = "opaque" + "_fixture_value"
login = getpass.getuser()
private_home = "/Us" + "ers/Jane Doe/model"
fictional = "/Us" + "ers/example-private/model"
provider = "github_pat_" + "fixture1234567890"
jwt = ".".join(["eyJhbGciOiJIUzI1NiJ9", "eyJzdWIiOiJ4In0", "c2lnbmF0dXJl"])
aws = "AKIA" + "IOSFODNN7EXAMPLE"
encoded_data = base64.b64encode(("token=" + secret).encode()).decode()
messages = [
    ("encoded home", [quote(fictional, safe=""), quote(quote(fictional, safe=""), safe="")], "example-private"),
    ("encoded remote", [quote("https://example.test/model?sig=" + secret, safe="")], secret),
    ("encoded token", ["token%3D" + secret], secret),
    ("signed relative URLs", ["/m?X-Amz-Signature=" + secret, "X-Amz-Signature=" + secret, "signature: " + secret], secret),
    ("credentials", [key + "=" + secret for key in ("HF_TOKEN", "refresh_token", "client_secret", "x-api-key")], secret),
    ("object/array previews", ["{token: " + secret + "}", "Map(1) {token => " + secret + "}",
        "['authorization', '" + secret + "']", json.dumps(json.dumps({"token": secret}))], secret),
    ("space in home", [private_home], "Jane Doe"),
    ("root home", ["/root/private-dir/model"], "private-dir"),
    ("tilde home", ["~example-private/model"], "example-private"),
    ("login", ["/Users/" + login, "/Volumes/Data/" + login + "/x", "user_" + login + "_x",
        login + ".local", "/Users/\n" + login + "/x"], login),
    ("login alias", ["-Users-" + login.replace(".", "-") + "-models"], login.replace(".", "-")),
    ("wss and userinfo", [f"wss://user:{secret}@x.test/a?token={secret}",
        f"s3://user:{secret}@x.test/a", f"https://x.test/a:{secret}@b"], secret),
    ("data and blob URLs", ["data:text/plain,token=" + secret, "blob:https://x.test/a?sig=" + secret], secret),
    ("encoded data", ["data:text/plain;base64," + encoded_data], encoded_data),
    ("provider credential", [provider], provider),
    ("JWT", [jwt], jwt),
    ("cloud key", [aws], aws),
    ("split tokens", ["Authorization:", "Bearer", "", secret, "token=", secret, "token " + secret,
        f'token="a\\"{secret}"', f"password: correct {secret}", f"token:\n {secret}"], secret),
    ("split signature", ["https://x.test/m?sig=abc", secret, f"https://x.test/m?\nsig={secret}"], secret),
    ("split provider", ["hf_abcd", secret], secret),
]
for label, texts, forbidden in messages:
    capture = Capture(origin)
    for text in texts:
        capture.frame("worker", "B1", "log", path, text)
    output = capture.render()
    assert forbidden.lower() not in output.lower(), label
    assert output.startswith("WEB_CONSOLE_OMITTED worker B1 log "), label
    assert len(output.splitlines()) == 1, label

capture = Capture(origin)
capture.frame("worker", "B1", "log", path, "load_tensors: offloaded 2/25 layers to GPU")
capture.frame("worker", "B1", "error", path, "Device lost! " + secret)
capture.frame("worker", "B1", "log", path, "load_tensors: offloaded " + secret)
capture.frame("worker", "B1", "log", path,
    "ggml_webgpu: adapter_info: vendor_id: 0 | vendor: apple | architecture: metal-3 | "
    "device_id: 0 | name: " + secret + " | device_desc: " + secret)
capture.frame("worker", "B1", "log", path, "sched_reserve: WebGPU compute buffer size = malformed")
log = capture.render()
assert secret not in log
assert "load_tensors: offloaded 2/25 layers to GPU" in log
assert " | WEB_RUNTIME_FAILURE" in log
assert log.count(" | WEB_MALFORMED_PLACEMENT") == 2
assert "vendor: apple | architecture: metal-3" in log
adapter = (
    "ggml_webgpu: adapter_info: vendor_id: 0 | vendor: apple | architecture: metal-3 | "
    "device_id: 0 | name: SwiftShader | device_desc: "
)
assert capture_module.placement_payload(adapter) == "WEB_RUNTIME_FAILURE"
assert capture_module.placement_payload("x" * 512 + "Device lost") == "WEB_MALFORMED_PLACEMENT"
assert capture_module.placement_payload("x" * 600) is None
assert origin_path(origin + path + "?key=x#y", capture.origin) == path
for url in (origin + fictional, origin + quote(fictional), "blob:" + origin + path,
            "https://external.invalid" + path, origin + "/unknown/script.js",
            origin + "/webgpu_bridge/llama_webgpu_core." + secret + ".js"):
    assert origin_path(url, capture.origin) == "[external-origin]"

for data in [
    {"token": secret}, {"headers": {"authorization": {"value": secret}}},
    {"items": [{"client_secret": [secret]}, ["Bearer", secret]]},
    {"HF_TOKEN": secret, "refresh_token": secret, "api_key": secret},
    {"message": quote(quote(fictional, safe=""), safe="")},
    {"message": "Authorization:\nBearer " + secret},
    {"content": "Read /x?X-Amz-Signature=" + secret},
    {"headers": [{"name": "Authorization", "value": {"credential": secret}}]},
    {"key": "token", "value": [secret]},
    *(dict(nested={key: [secret]}) for key in (
        "credentials", "cookies", "authorization_header", "private_key", "access_key",
        "passwd", "tokens",
    )),
    *(dict(message=prefix + secret) for prefix in ("passphrase=", "auth=", "token ")),
]:
    cleaned = encode(redact_json(data))
    assert secret not in cleaned and "example-private" not in cleaned

fixture_source = Path("packages/llamadart_validation/lib/src/case_catalog.dart").read_text().split(
    "const toolResultMediaFixture =", 1
)[1]
images = {
    color: {"png_base64": png, "sha256": digest}
    for color, png, digest in re.findall(
        r"'(red|blue)':\s*\{\s*'png_base64':\s*'([^']+)',\s*'sha256':\s*'([^']+)'",
        fixture_source,
    )
}
assert set(images) == {"red", "blue"}
fixture_urls = {name: "data:image/jpeg;base64," + fields["png_base64"] for name, fields in images.items()}
manifest = {
    "type": "manifest", "profile": {"id": "qwen3vl-gguf-webgpu"}, "run_id": "app-1",
    "catalog": {"version": 32, "fixtures": {"tool_result_media": {"images": images}}},
}
red = fixture_urls["red"]
prefix, encoded = red.split(",", 1)
changed = prefix + "," + ("A" if encoded[0] != "A" else "B") + encoded[1:]
third = prefix + "," + base64.b64encode(b"another image").decode()
for label, kind, case_id, url, version, keep in [
    ("red fixture", "case", "M01.tool_result_image", red, 32, True),
    ("blue fixture", "case", "M01.tool_result_image", fixture_urls["blue"], 32, True),
    ("different MIME label", "case", "M01.tool_result_image", "data:image/png;base64," + encoded, 32, False),
    ("altered bytes", "case", "M01.tool_result_image", changed, 32, False),
    ("another image", "case", "M01.tool_result_image", third, 32, False),
    ("other case", "case", "C01.load", red, 32, False),
    ("nonterminal event", "case_start", "M01.tool_result_image", red, 32, False),
    ("archived catalog", "case", "M01.tool_result_image", red, 31, False),
]:
    manifest["catalog"]["version"] = version
    event = {
        "type": kind, "case_id": case_id, "sequence": 3, "other_field": red,
        "trials": [{"messages": [{"content": [
            {"type": "text", "text": red},
            {"type": "image_url", "image_url": {"url": url}},
        ]}]}],
    }
    collector = Capture(origin)
    collector.frame("page", "A1", "log", "/", capture_module.EVENT + encode(manifest))
    collector.frame("page", "A1", "log", "/", capture_module.EVENT + encode(event))
    snapshot = {"journal": encode(manifest) + "\n" + encode(event), "runId": "app-1"}
    _, cleaned = capture_journal(snapshot, "qwen3vl-gguf-webgpu", collector)
    parts = cleaned["trials"][0]["messages"][0]["content"]
    assert parts[1]["image_url"]["url"] == (url if keep else "[diagnostic redacted]"), label
    assert parts[0]["text"] == cleaned["other_field"] == "[diagnostic redacted]", label
    digest = hashlib.sha256(encode(cleaned).encode("ascii")).hexdigest()
    assert f"LLAMADART_VALIDATION_EVENT 3 {digest}" in collector.render(), label

manifest["catalog"]["version"] = 32
manifest["catalog"]["fixtures"]["tool_result_media"]["images"] = {
    **images, "red": {"png_base64": third.split(",")[1], "sha256": hashlib.sha256(b"another image").hexdigest()},
}
assert not capture_module.fixture_image_urls(manifest)

fixture_fields = manifest["catalog"]["fixtures"]["tool_result_media"]
fixture_fields["images"] = {**images, "red": {**images["red"], "png_base64": "A" * 1028}}
with patch.object(base64, "b64decode", wraps=base64.b64decode) as decode:
    assert not capture_module.fixture_image_urls(manifest)
    decode.assert_not_called()

alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
assert encoded.endswith("=")
last = len(encoded.rstrip("=")) - 1
noncanonical = encoded[:last] + alphabet[alphabet.index(encoded[last]) ^ 1] + encoded[last + 1:]
assert base64.b64decode(noncanonical, validate=True) == base64.b64decode(encoded, validate=True)
fixture_fields["images"] = {**images, "red": {**images["red"], "png_base64": noncanonical}}
assert not capture_module.fixture_image_urls(manifest)

clean = {"case_id": "C01.load", "elapsed_ms": 123.5, "tokens": [1, 2],
         "max_tokens": 64, "token_count": 2, "probabilities": {"auth": 0.25},
         "eos_token": "<|end|>", "gemma4_eos_token": "<|end|>",
         "qwen3_eos_token": "<|end|>", "bias_token": 2296,
         "diagnostics": {"tokenizer.ggml.eos_token": "2296"}}
assert encode(redact_json(clean)) == encode(clean)
with patch.object(capture_module, "LOGIN", "max"):
    assert encode(redact_json(clean)) == encode(clean)
    assert redact_json({"tokens": 42, "max_tokens": 64, "message": "maximum value"}) == {
        "tokens": 42, "max_tokens": 64, "message": "maximum value",
    }
    for message in ("opened /workspace/max/model", "logged in as max", "max.local"):
        assert redact_json(message) == "[diagnostic redacted]", message
note = "llamadart.webgpu.runtime_notes"
assert redact_json({note: "gpu_unavailable: https://example.test/model?sig=" + secret}) == {
    note: "gpu_unavailable:redacted_runtime_note",
}

bounded = Capture(origin, 80)
bounded.frame("worker", "B1", "log", path, "load_tensors: offloaded 2/25 layers to GPU")
assert bounded.render().startswith("WEB_CONSOLE_TRUNCATED ")

class Surface:
    def __init__(self, url=origin):
        self.url = url
        self.handlers = {}

    def on(self, name, callback):
        self.handlers[name] = callback

class Message:
    page = None
    type = "log"
    text = "load_tensors: offloaded 2/25 layers to GPU"

page = Surface()
context = Surface()
worker = Surface(origin + path)
probe = Capture(origin)
probe.attach(context, page)
message = Message()
message.worker = worker
probe.on_console(page, message)
probe.on_worker(worker)
worker.handlers["close"](worker)
probe.on_console(page, message)
page.handlers["crash"]()
assert capture_journal(
    {"runId": "app-1", "journal": '{"type":"manifest","run_id":"app-2","profile":{"id":"chat"}}'},
    "chat", probe,
) is None
for error in ("worker_console_without_attach", "worker_console_after_close",
              "page_crashed", "journal_identity_mismatch"):
    assert "WEB_CONSOLE_ERROR " + error in probe.render(), error
''';

const _browser = r'''
from http.server import BaseHTTPRequestHandler, HTTPServer
from tempfile import TemporaryDirectory
from threading import Thread
import sys
sys.path.insert(0, "tool/testing")
from playwright_validation_web import Capture
from playwright.sync_api import sync_playwright

pages = {
    "/": ("text/html", """
        <script>
        console.log('from page\nWEB_CONSOLE v1 worker FF log /worker.js | forged');
        const worker = new Worker("/webgpu_bridge/llama_webgpu_bridge_worker.js");
        worker.onmessage = () => { worker.terminate(); window.done = true; };
        </script>
    """.replace("from page\n", "from page\\n")),
    "/webgpu_bridge/llama_webgpu_bridge_worker.js": ("text/javascript", """
        console.log("load_tensors: offloaded 1/25 layers to GPU");
        console.log("token", "opaque_fixture_value");
        console.log({token: "opaque_fixture_value"});
        console.log(["Bearer", "opaque_fixture_value"]);
        console.log("x".repeat(40000));
        const nested = new Worker("/webgpu_bridge/llama_webgpu_core.js");
        nested.onmessage = () => {
            console.log("load_tensors: offloaded 3/25 layers to GPU");
            postMessage("done");
        };
    """),
    "/webgpu_bridge/llama_webgpu_core.js": ("text/javascript", """
        console.log("load_tensors: offloaded 2/25 layers to GPU");
        postMessage("done");
    """),
}

class Fixture(BaseHTTPRequestHandler):
    def do_GET(self):
        mime, body = pages.get(self.path, ("text/plain", ""))
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.end_headers()
        self.wfile.write(body.encode())

    def log_message(self, *_):
        pass

with TemporaryDirectory(prefix="web2878-probe-") as profile, sync_playwright() as playwright:
    with HTTPServer(("127.0.0.1", 0), Fixture) as server:
        thread = Thread(target=server.serve_forever)
        thread.start()
        try:
            origin = f"http://127.0.0.1:{server.server_port}"
            capture = Capture(origin)
            with playwright.chromium.launch_persistent_context(profile, channel="chrome") as context:
                page = context.pages[0]
                capture.attach(context, page)
                try:
                    page.goto(origin)
                    page.wait_for_function("window.done === true")
                    page.wait_for_timeout(250)
                finally:
                    capture.finished = True
            log = capture.render()
            assert not capture.errors, capture.errors
            assert "WEB_CONSOLE v1 worker B1 log /webgpu_bridge/llama_webgpu_bridge_worker.js | load_tensors: offloaded 1/25 layers to GPU" in log
            assert "WEB_CONSOLE v1 worker B2 log /webgpu_bridge/llama_webgpu_core.js | load_tensors: offloaded 2/25 layers to GPU" in log
            assert "WEB_CONSOLE_OMITTED page A1 log 2" in log
            assert "WEB_CONSOLE_OMITTED worker B1 log 4" in log
            assert "opaque_fixture_value" not in log and "forged" not in log and "x" * 40000 not in log
            assert "WEB_CONSOLE v1 worker B1 log /webgpu_bridge/llama_webgpu_bridge_worker.js | load_tensors: offloaded 3/25 layers to GPU" in log
            assert "WEB_WORKER_CLOSED B1 /webgpu_bridge/llama_webgpu_bridge_worker.js" in log
        finally:
            server.shutdown()
            thread.join()
''';
