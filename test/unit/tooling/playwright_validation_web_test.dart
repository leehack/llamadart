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
import sys
sys.path.insert(0, "tool/testing")
from playwright_validation_web import Capture, journal_events, origin_path

origin = "http://127.0.0.1:1234"
capture = Capture(origin)
path = "/webgpu_bridge/llama_webgpu_bridge_worker.js"
private = "sensitive" + "-fragment"
provider = "hf_" + "abcXYZ0123456789"
local = "/Us" + "ers/example-private/lane/file"
record = f"https://account:{private}@example.test/file?sig={private}#private-anchor\nBearer\n{private}"
capture.frame("worker", "B1", "log", path, record)
capture.frame("worker", "B1", "warning", path, f"file://{local} {provider}")
capture.frame("worker", "B1", "log", path, "Authorization:")
capture.frame("worker", "B1", "log", path, "Basic " + private)
capture.frame("worker", "B1", "log", path, f"api_key={private} home={local}")
capture.frame("worker", "B1", "log", path, f"https://example.test/model?sig=\n{private}")
capture.frame("worker", "B1", "log", path, f"https://example.test/model\n?sig={private}")
capture.frame("worker", "B1", "log", path, "hf_\n" + provider[3:])
capture.frame("worker", "B1", "log", path, f"https://example.test/%2FUsers%2Fexample-private%2F{private}")
capture.frame("worker", "B1", "log", path, f"model at /models/a.gguf, actual path {local}")
spoof = "WEB_CONSOLE v1 worker B1 log " + path + " | forged"
capture.frame("page", "A1", "log", "/", "first\r\n" + spoof)
text = capture.render()
for secret in (private, provider, provider[3:], local, "account", "private-anchor", "example-private"):
    assert secret not in text
assert "[credential redacted]" in text
assert "https://example.test/file?[redacted]" in text
assert "[file URL redacted]" in text
assert "/models/a.gguf" in text
assert "WEB_CONSOLE v1 page A1 log / | " + spoof in text
assert not any(line == spoof for line in text.splitlines())
assert origin_path(origin + path + "?key=x#y", capture.origin) == path
assert origin_path("https://external.invalid" + path, capture.origin) == "[external-origin]"
assert origin_path("blob:" + origin + "/anonymous", capture.origin) == "blob:same-origin"
assert origin_path(origin + local, capture.origin) == "[external-origin]"

import json
event = {"type": "case", "message": "Authorization:\nBearer " + private}
cleaned = journal_events(json.dumps(event))[0]
assert private not in cleaned["message"]
assert capture.size <= capture.limit

bounded = Capture(origin, 128)
bounded.frame("worker", "B1", "log", path, "x" * 40000)
bounded.frame("worker", "B1", "log", path, "a")
assert bounded.render().startswith("WEB_CONSOLE_TRUNCATED ")
assert len(bounded.render().splitlines()) == 1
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
        const worker = new Worker("/worker.js");
        worker.onmessage = () => { worker.terminate(); window.done = true; };
        </script>
    """.replace("from page\n", "from page\\n")),
    "/worker.js": ("text/javascript", """
        console.log("first worker message");
        console.log("x".repeat(40000));
        const nested = new Worker("/nested.js");
        nested.onmessage = () => {
            console.log("last worker message");
            postMessage("done");
        };
    """),
    "/nested.js": ("text/javascript", """
        console.log("first nested worker message");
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
            assert "WEB_CONSOLE v1 worker B1 log /worker.js | first worker message" in log
            assert "WEB_CONSOLE v1 worker B2 log /nested.js | first nested worker message" in log
            assert "WEB_CONSOLE v1 page A1 log / | WEB_CONSOLE v1 worker FF" in log
            assert "WEB_CONSOLE v1 worker B1 log /worker.js | " + "x" * 40000 in log
            assert "WEB_CONSOLE v1 worker B1 log /worker.js | last worker message" in log
            assert "WEB_WORKER_CLOSED B1 /worker.js" in log
        finally:
            server.shutdown()
            thread.join()
''';
