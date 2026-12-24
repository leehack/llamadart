"""Capture a validation journal and its browser-attributed placement evidence."""

import argparse
import getpass
import json
import re
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.parse import unquote, urlsplit

LIMIT = 8 * 1024 * 1024
EVENT = "LLAMADART_VALIDATION "
URL = re.compile(r"""https?://[^\s<>"'\x60]+""", re.IGNORECASE)
FILE_URL = re.compile(r"""file://[^\s<>"'\x60]+""", re.IGNORECASE)
AUTH_SCHEME = re.compile(r"""\b(?:bearer|basic)\s+[^\s"'<>;,]+""", re.IGNORECASE)
CREDENTIAL = re.compile(
    r"""\b(?:api[_-]?key|access[_-]?token|token|password|secret|authorization)"""
    r"""["']?\s*[:=]\s*(?:"[^"]*"|'[^']*'|[^\s"'<>;,]+)""",
    re.IGNORECASE,
)
TOKEN = re.compile(r"\b(?:hf_\s*[A-Za-z0-9]{10,}|gh[pousr]_\s*[A-Za-z0-9_]{10,})")
HOST_PATH = re.compile(
    r"""(?:/(?:Users|home|(?:private/)?tmp|(?:private/)?var/folders)/|"""
    r"""[a-z]:[\\/]Users[\\/])[^\s"'<>)]*""",
    re.IGNORECASE,
)
SPLIT_SECRET = re.compile(
    r"""(?:\b(?:Bearer|Basic)|\b(?:api[_-]?key|access[_-]?token|token|"""
    r"""password|secret|authorization)\s*[:=]|https?://\S*[?#&=]|"""
    r"""hf_|gh[pousr]_)\s*$""",
    re.IGNORECASE,
)
SIGNED_CONTINUATION = re.compile(
    r"(https?://[^\s<>\x22\x27]+)[ \t]*[\r\n]+[ \t]*[?#].*|"
    r"(https?://[^\s<>\x22\x27]*[?#][^\r\n]*)[\r\n]+.+",
    re.DOTALL,
)
LOGIN = re.compile(
    r"(?<![\w.])" + re.escape(getpass.getuser()) + r"(?![\w.])",
    re.IGNORECASE,
)


def redact(text):
    def safe_url(match):
        try:
            uri = urlsplit(match[0])
            host = uri.netloc.rsplit("@", 1)[-1]
            decoded_path = unquote(uri.path)
            path = (
                "/[path redacted]"
                if any(rule.search(decoded_path) for rule in (HOST_PATH, TOKEN, LOGIN))
                else uri.path
            )
            return f"{uri.scheme}://{host}{path}" + (
                "?[redacted]" if "?" in match[0].split("#", 1)[0] else ""
            )
        except ValueError:
            return "[URL redacted]"

    text = SIGNED_CONTINUATION.sub(
        lambda match: (match[1] or match[2]) + " [continuation redacted]", text
    )
    text = URL.sub(safe_url, text)
    text = FILE_URL.sub("[file URL redacted]", text)
    text = AUTH_SCHEME.sub("[credential redacted]", text)
    text = CREDENTIAL.sub("[credential redacted]", text)
    text = TOKEN.sub("[token redacted]", text)
    text = HOST_PATH.sub("[path redacted]", text)
    return LOGIN.sub("[user redacted]", text)


def redact_json(data):
    if isinstance(data, str):
        return redact(data)
    if isinstance(data, list):
        return [redact_json(item) for item in data]
    if isinstance(data, dict):
        return {redact(key): redact_json(value) for key, value in data.items()}
    return data


def encode(data):
    return json.dumps(data, separators=(",", ":"), ensure_ascii=True)


def journal_events(journal):
    return [redact_json(json.loads(line)) for line in journal.splitlines() if line]


def origin_path(url, origin):
    try:
        blob = url.startswith("blob:")
        uri = urlsplit(url[5:] if blob else url)
        if (uri.scheme, uri.hostname, uri.port) != origin:
            return "[external-origin]"
        if blob:
            return "blob:same-origin"
        path = uri.path or "/"
        if re.fullmatch(r"/[a-zA-Z0-9_./-]*", path) and redact(path) == path:
            return path
    except ValueError:
        pass
    return "[external-origin]"


class Capture:
    def __init__(self, url, limit=LIMIT):
        uri = urlsplit(url)
        self.origin = (uri.scheme, uri.hostname, uri.port)
        self.limit = limit
        self.size = 0
        self.lines = []
        self.truncated = False
        self.errors = set()
        self.pending_secret = set()
        self.workers = {}
        self.closed = set()
        self.finished = False

    def append(self, line):
        if self.truncated:
            return
        self.size += len(line.encode("utf-8")) + 1
        if self.size > self.limit:
            self.truncated = True
        else:
            self.lines.append(line)

    def error(self, reason):
        if reason not in self.errors:
            self.errors.add(reason)
            self.append(f"WEB_CONSOLE_ERROR {reason}")

    def frame(self, source, identity, level, path, message):
        if self.truncated:
            return
        if identity in self.pending_secret:
            self.pending_secret.remove(identity)
            message = "[credential continuation redacted]"
        elif source == "page" and message.startswith(EVENT):
            try:
                message = EVENT + encode(redact_json(json.loads(message[len(EVENT):])))
            except (TypeError, ValueError):
                self.error("invalid_journal_console_event")
                return
        else:
            if SPLIT_SECRET.search(message):
                self.pending_secret.add(identity)
            message = redact(message)
        if level not in {"log", "info", "warning", "error", "debug"}:
            level = "log"
        for line in message.splitlines() or [""]:
            self.append(f"WEB_CONSOLE v1 {source} {identity} {level} {path} | {line}")

    def attach(self, context, page):
        context.on("console", lambda message: self.on_console(page, message))
        page.on("worker", self.on_worker)
        page.on("crash", lambda: self.error("page_crashed"))
        page.on("close", lambda: self.error("page_closed") if not self.finished else None)
        context.on("close", lambda: self.error("browser_disconnected") if not self.finished else None)

    def on_worker(self, worker):
        if worker in self.workers:
            return
        identity = f"B{len(self.workers) + 1:X}"
        path = origin_path(worker.url, self.origin)
        self.workers[worker] = (identity, path)
        self.append(f"WEB_WORKER_OPENED {identity} {path}")
        worker.on("close", lambda _: self.on_worker_closed(identity, path))

    def on_worker_closed(self, identity, path):
        self.closed.add(identity)
        self.append(f"WEB_WORKER_CLOSED {identity} {path}")

    def on_console(self, page, message):
        if self.finished:
            return
        if message.worker is not None:
            worker = message.worker
            if worker not in self.workers:
                self.error("worker_console_without_attach")
                return
            identity, path = self.workers[worker]
            if identity in self.closed:
                self.error("worker_console_after_close")
                return
            self.frame("worker", identity, message.type, path, message.text)
        elif message.page is page:
            self.frame("page", "A1", message.type, origin_path(page.url, self.origin), message.text)
        else:
            self.error("unknown_console_target")

    def render(self):
        lines = self.lines.copy()
        if self.truncated:
            lines.append(f"WEB_CONSOLE_TRUNCATED {self.size}")
        return "".join(f"{line}\n" for line in lines)


def run(args, capture):
    from playwright.sync_api import sync_playwright
    from playwright_chat_app_utils import browser_args, enable_flutter_semantics

    with TemporaryDirectory(prefix="web2878-chrome-") as profile, sync_playwright() as playwright:
        with playwright.chromium.launch_persistent_context(
            profile, channel="chrome", headless=not args.headed,
            args=browser_args("auto"), service_workers="block",
        ) as context:
            page = context.pages[0]
            capture.attach(context, page)
            phase = "setup"
            try:
                if args.model_url:
                    uri = urlsplit(args.url)
                    origin = f"{uri.scheme}://{uri.netloc}"
                    name = urlsplit(args.model_url).path.rsplit("/", 1)[-1]
                    context.route(
                        args.model_url,
                        lambda route: route.fulfill(status=307, headers={
                            "location": f"{origin}/_validation_model/{name}",
                            "access-control-allow-origin": origin,
                        }),
                    )
                phase = "navigation"
                page.goto(args.url, wait_until="domcontentloaded")
                enable_flutter_semantics(page)
                phase = "run"
                page.get_by_role("button", name="Run tests", exact=True).click()
                page.wait_for_function(
                    "window.__llamadartValidationLastRun?.finished === true",
                    timeout=900_000,
                )
                phase = "journal"
                snapshot = page.evaluate("window.__llamadartValidationLastRun")
                events = journal_events(snapshot["journal"])
                if not events or events[0].get("type") != "manifest":
                    capture.error("missing_manifest")
                elif (
                    events[0]["profile"]["id"] != args.profile
                    or events[0]["run_id"] != snapshot["runId"]
                ):
                    capture.error("journal_identity_mismatch")
                    return
                (args.out / "events.jsonl").write_text(
                    "".join(f"{encode(event)}\n" for event in events), encoding="utf-8",
                )
                # A round trip lets Playwright deliver queued worker and page events.
                phase = "flush"
                version = context.new_cdp_session(page).send("Browser.getVersion")
                product = version.get("product", "")
                if re.fullmatch(r"(?:Chrome|HeadlessChrome)/[0-9.]+", product):
                    print(product)
            except Exception:
                capture.error(f"browser_capture_failed_{phase}")
            finally:
                capture.finished = True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--url", required=True)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--profile", required=True)
    parser.add_argument("--model-url")
    parser.add_argument("--headed", action="store_true")
    args = parser.parse_args()
    capture = Capture(args.url)
    try:
        run(args, capture)
    except Exception:
        capture.error("browser_setup_failed")
    (args.out / "console.log").write_text(capture.render(), encoding="utf-8")
    return int(bool(capture.errors or capture.truncated))


if __name__ == "__main__":
    sys.exit(main())
