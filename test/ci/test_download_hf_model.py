import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[2] / "tool/ci/download_hf_model.sh"
MODEL = b"verified model fixture\n"
TOKEN = "fixture-token-must-not-be-printed"


@unittest.skipUnless(sys.platform != "win32" and shutil.which("bash"),
                     "requires Bash and the POSIX CI download tools")
class DownloadHfModelTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.target = Path(self.temp.name) / "model.gguf"
        self.requests = []
        self.finish_stall = threading.Event()

        class Handler(BaseHTTPRequestHandler):
            def do_GET(handler):
                self.requests.append(handler.headers.get("Authorization"))
                first = len(self.requests) == 1
                if handler.path == "/gateway" and first:
                    handler.send_error(504)
                    return
                payload = MODEL
                if handler.path == "/bad" or (handler.path == "/rehash" and first):
                    payload = b"bad model"
                handler.send_response(200)
                handler.send_header("Content-Length", str(len(payload)))
                handler.end_headers()
                if handler.path == "/truncated" and first:
                    handler.wfile.write(payload[:1])
                    return
                if handler.path == "/stall" and first:
                    handler.wfile.write(payload[:1])
                    handler.wfile.flush()
                    self.finish_stall.wait(10)
                    return
                handler.wfile.write(payload)

            def log_message(handler, *_args):
                pass

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{server.server_port}"
        worker = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05})
        worker.start()
        self.addCleanup(server.server_close)
        self.addCleanup(worker.join)
        self.addCleanup(server.shutdown)
        self.addCleanup(self.finish_stall.set)

    def download(self, route, code=0):
        result = subprocess.run(
            ["bash", str(SCRIPT), self.url + route, str(self.target),
             hashlib.sha256(MODEL).hexdigest()],
            env={**os.environ, "HF_TOKEN": TOKEN, "HF_DOWNLOAD_SPEED_TIME": "1",
                 "HF_DOWNLOAD_RETRY_DELAY": "1", "LC_ALL": "C"},
            capture_output=True, text=True, timeout=10,
        )
        self.assertNotIn(TOKEN, result.stdout + result.stderr)
        self.assertEqual(code, result.returncode, result.stderr)
        self.assertEqual(self.requests, [f"Bearer {TOKEN}"] * 2)
        return result.stderr

    def test_retries_http_504(self):
        self.assertIn("504", self.download("/gateway"))
        self.assertEqual(MODEL, self.target.read_bytes())

    def test_retries_stalled_transfer(self):
        self.assertIn("Operation too slow", self.download("/stall"))
        self.assertEqual(MODEL, self.target.read_bytes())

    def test_retries_truncated_response(self):
        self.assertIn("curl: (18)", self.download("/truncated"))
        self.assertEqual(MODEL, self.target.read_bytes())

    def test_redownloads_after_checksum_mismatch(self):
        self.assertIn("downloading again", self.download("/rehash"))
        self.assertEqual(MODEL, self.target.read_bytes())

    def test_repeated_checksum_mismatch_leaves_no_target(self):
        self.assertIn("after a fresh download", self.download("/bad", code=1))
        self.assertFalse(self.target.exists())

    def test_repeated_checksum_mismatch_preserves_existing_target(self):
        self.target.write_bytes(b"previous model")
        self.assertIn("after a fresh download", self.download("/bad", code=1))
        self.assertEqual(b"previous model", self.target.read_bytes())
