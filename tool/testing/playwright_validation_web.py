"""Capture a validation journal and its browser-attributed placement evidence."""

import argparse
import base64
import hashlib
import getpass
import json
import re
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from urllib.parse import unquote, urlsplit

LIMIT = 8 * 1024 * 1024
EVENT = "LLAMADART_VALIDATION "
BRIDGE_PATH = re.compile(
    r"/webgpu_bridge/llama_webgpu_(?:bridge_worker|core(?:_mem64)?(?:_st)?)\.js",
)
LEVELS = {"log", "info", "warning", "error", "debug"}
RUN = re.compile(r"LLAMADART_VALIDATION_RUN_(START|END) (app-[0-9]{1,20})")
ADAPTER = re.compile(
    r"ggml_webgpu: adapter_info: vendor_id: ([0-9]{1,10}) \| vendor: *(.*?) *\| "
    r"architecture: *(.*?) *\| device_id: ([0-9]{1,10}) \| name: *(.*?) *\| "
    r"device_desc: *(.*)"
)
VENDORS = {
    "nvidia", "amd", "radeon", "intel", "apple", "adreno", "mali",
    "powervr", "immortalis", "xclipse", "qualcomm",
}
SOFTWARE = re.compile(
    r"llvmpipe|lavapipe|swiftshader|microsoft basic render driver|\b(cpu|software|virtual)\b",
    re.IGNORECASE,
)
FAILURE = re.compile(
    r"WebGPU is unavailable|loading on the WebAssembly CPU runtime|"
    r"CPU fallback|falling back to CPU|gpu_unavailable:|generation_recovery_cpu_applied|"
    r"core abort|Device lost|Device error",
    re.IGNORECASE,
)
DEVICE = re.compile(
    r"llama_prepare_model_devices: using device WebGPU \(WebGPU\) "
    r"\(unknown id\) - ([0-9]{1,10}) MiB free"
)
OFFLOAD = re.compile(r"load_tensors: offloaded ([0-9]{1,6})/([0-9]{1,6}) layers to GPU")
BUFFER = re.compile(
    r"(sched_reserve|mtmd_context|reserve_compute_meta): *(WebGPU|CPU) "
    r"compute buffer size = *([0-9]{1,12}(?:\.[0-9]{1,8})?) (MiB|MB)"
)
RESERVE_END = re.compile(r"sched_reserve: reserve took [0-9]{1,12}(?:\.[0-9]{1,8})? ms(?:, .*)?")
PLACEMENT_LIKE = re.compile(
    r"LLAMADART_VALIDATION_RUN_|ggml_webgpu:.*adapter_info|"
    r"llama_prepare_model_devices:.*WebGPU|load_tensors:.*offload(?:ed|\s+layers)|"
    r"(?:WebGPU|CPU) compute buffer size|"
    r"mtmd_backends:|load_hparams:\s*projector:|sched_reserve: reserv(?:ing|e took)",
    re.IGNORECASE,
)
JOURNAL_TYPES = {"case_start", "load_start", "case", "cleanup", "run_end"}
FIXTURE_PNG_HASHES = {
    "red": "67a3791b2963b67d0d449feabd9bd556ab8fa7cbe4f5640246df264f89d8de0d",
    "blue": "1599912d72d73c6e4d3cc0e70b265bfb045513ac8e2bde155e22553d3f4d3b32",
}
FIXTURE_IMAGE_PATH = ("trials", None, "messages", None, "content", None, "image_url", "url")
SENSITIVE_KEY = re.compile(
    r"(?:.*token|.*password|.*secret|.*authorization|.*apikey|.*signature|"
    r"credentials?|cookies?|setcookie|authorizationheader|privatekey|accesskey|"
    r"passwd|tokens|auth|sig|xamz.*|xgoog.*)"
)
MODEL_TOKEN_KEYS = {"eos_token", "gemma4_eos_token", "qwen3_eos_token", "bias_token"} | {
    f"tokenizer.ggml.{name}_token"
    for name in ("add_bos", "add_eos", "add_sep", "bos", "eos")
}
SECRET_TEXT = re.compile(
    r"""\b(?:bearer|basic)\s+\S+|\b(?:[\w-]*(?:token|password|secret|authorization|"""
    r"""api[_-]?key|signature)|sig|passphrase|auth|x-amz-[\w-]+|x-goog-[\w-]+)["']?\s*[:=]|"""
    r"""^\s*token\s+\S+\s*$|\btoken\s+(?=[\w.-]*[0-9_-])[\w.-]{12,}\b|"""
    r"""\b(?:hf_|gh[pousr]_|github_pat_)[A-Za-z0-9_]+|"""
    r"""\b(?:AKIA|ASIA)[0-9A-Z]{16}\b|\beyJ[\w-]+\.[\w-]+\.[\w-]+|"""
    r"""(?:/(?:Users|home|root|Volumes|(?:private/)?tmp|(?:private/)?var/folders)(?:/|\b)|"""
    r"""[a-z]:[\\/]Users[\\/]|~[\w.-]+/)|"""
    r"""\b(?:file|data|blob|wss?|s3|ftp):|\bhttps?://[^\s"'<>]*(?:[@?#])|"""
    r"""(?:^|\s|["'(])/(?:[^\s"'<>])*\?""",
    re.IGNORECASE,
)
AUTH_LABEL = re.compile(r"(?:bearer|basic)\s*:?|authorization\s*[:=]?", re.IGNORECASE)
LOGIN = getpass.getuser().lower()


def contains_login(text):
    aliases = {LOGIN, *(LOGIN.replace(".", separator) for separator in "-_ ")}
    return any(
        re.search(r"(?<!\w)" + re.escape(alias) + r"(?!\w)", text, re.IGNORECASE)
        for alias in aliases if alias
    )


def redact(text):
    decoded = text
    while True:
        expanded = unquote(decoded)
        if expanded == decoded:
            break
        decoded = expanded
    if SECRET_TEXT.search(decoded) or contains_login(decoded):
        return "[diagnostic redacted]"
    return text


def sensitive_key(key):
    normalized = re.sub(r"[^a-z0-9]", "", key.lower())
    return key not in MODEL_TOKEN_KEYS and SENSITIVE_KEY.fullmatch(normalized) is not None


def sensitive_value(key, value):
    # The journal also uses these names for token IDs/counts and a decision label.
    if key.lower() == "tokens" and (
        type(value) is int or isinstance(value, list) and all(type(item) is int for item in value)
    ):
        return False
    if key.lower() == "auth" and type(value) in {int, float}:
        return False
    return sensitive_key(key)


def fixture_image_urls(manifest):
    try:
        catalog = manifest["catalog"]
        if type(catalog["version"]) is not int or catalog["version"] < 32:
            return frozenset()
        images = catalog["fixtures"]["tool_result_media"]["images"]
        urls = set()
        for color, digest in FIXTURE_PNG_HASHES.items():
            encoded = images[color]["png_base64"]
            if not isinstance(encoded, str) or len(encoded) > 1024:
                return frozenset()
            png = base64.b64decode(encoded, validate=True)
            if (hashlib.sha256(png).hexdigest() != digest or
                    base64.b64encode(png).decode("ascii") != encoded):
                return frozenset()
            # LlamaImageContent.toJson labels byte-backed images as JPEG.
            urls.add("data:image/jpeg;base64," + encoded)
        return frozenset(urls)
    except (KeyError, TypeError, ValueError):
        return frozenset()


def redact_event(event, image_urls):
    if (isinstance(event, dict) and event.get("case_id") == "M01.tool_result_image"
            and event.get("type") == "case"):
        return redact_json(event, image_urls)
    return redact_json(event)


def redact_json(data, image_urls=frozenset(), path=()):
    if isinstance(data, str):
        if path == FIXTURE_IMAGE_PATH and data in image_urls:
            return data
        return redact(data)
    if isinstance(data, list):
        return [
            "[redacted]" if index and isinstance(data[index - 1], str) and (
                AUTH_LABEL.fullmatch(data[index - 1]) or sensitive_key(data[index - 1])
            ) else redact_json(item, image_urls, (*path, None))
            for index, item in enumerate(data)
        ]
    if isinstance(data, dict):
        sensitive_pair = any(
            isinstance(label, str) and sensitive_key(label.strip())
            for label in (data.get("name"), data.get("key"))
        )
        return {
            redact(key): (
                "gpu_unavailable:redacted_runtime_note"
                if key == "llamadart.webgpu.runtime_notes"
                and isinstance(value, str) and FAILURE.search(value)
                else "[redacted]"
                if sensitive_value(key, value) or (key == "value" and sensitive_pair)
                else redact_json(value, image_urls, (*path, key))
            )
            for key, value in data.items()
        }
    return data


def encode(data):
    return json.dumps(data, separators=(",", ":"), ensure_ascii=True, allow_nan=False)


def journal_events(journal):
    events = [json.loads(line) for line in journal.splitlines() if line]
    manifest = events[0] if events and isinstance(events[0], dict) else {}
    images = fixture_image_urls(manifest) if manifest.get("type") == "manifest" else frozenset()
    return [redact_event(event, images) for event in events]


def origin_path(url, origin):
    try:
        uri = urlsplit(url)
        if (uri.scheme, uri.hostname, uri.port) == origin and not uri.username:
            if uri.path in {"", "/"}:
                return "/"
            if BRIDGE_PATH.fullmatch(uri.path):
                return uri.path
    except ValueError:
        pass
    return "[external-origin]"


def placement_payload(line):
    """Rebuild placement records from a closed set of bounded fields."""
    if len(line) > 512:
        if FAILURE.search(line) or PLACEMENT_LIKE.search(line):
            return "WEB_MALFORMED_PLACEMENT"
        return None
    if match := RUN.fullmatch(line):
        return f"LLAMADART_VALIDATION_RUN_{match[1]} {match[2]}"
    if FAILURE.search(line) or (ADAPTER.fullmatch(line) and SOFTWARE.search(line)):
        return "WEB_RUNTIME_FAILURE"
    if match := ADAPTER.fullmatch(line):
        vendor = match[2].lower()
        if vendor not in VENDORS:
            return "WEB_MALFORMED_PLACEMENT"
        architecture = match[3].lower()
        if not re.fullmatch(r"(?:metal|gen|rdna|gfx|sm)-?[0-9]{1,5}", architecture):
            architecture = "unspecified"
        return (
            f"ggml_webgpu: adapter_info: vendor_id: {match[1]} | vendor: {vendor} | "
            f"architecture: {architecture} | device_id: {match[4]} | name: | device_desc:"
        )
    if match := DEVICE.fullmatch(line):
        return (
            "llama_prepare_model_devices: using device WebGPU (WebGPU) "
            f"(unknown id) - {match[1]} MiB free"
        )
    if match := OFFLOAD.fullmatch(line):
        return f"load_tensors: offloaded {match[1]}/{match[2]} layers to GPU"
    if match := BUFFER.fullmatch(line):
        return f"{match[1]}: {match[2]} compute buffer size = {match[3]} {match[4]}"
    if RESERVE_END.fullmatch(line):
        return "sched_reserve: reserve took"
    if line in {
        "llama_context: constructing llama_context",
        "sched_reserve: reserving ...",
        "mtmd_backends: using WebGPU: WebGPU backend",
        "mtmd_backends: using CPU backend",
    }:
        return line
    if re.fullmatch(r"load_hparams: projector: +qwen3vl_merger", line):
        return "load_hparams: projector: qwen3vl_merger"
    if PLACEMENT_LIKE.search(line):
        return "WEB_MALFORMED_PLACEMENT"
    return None


class Capture:
    def __init__(self, url, limit=LIMIT):
        uri = urlsplit(url)
        self.origin = (uri.scheme, uri.hostname, uri.port)
        self.limit = limit
        self.size = 0
        self.lines = []
        self.truncated = False
        self.errors = set()
        self.fixture_images = frozenset()
        self.omitted = None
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
        self.flush_omitted()
        if reason not in self.errors:
            self.errors.add(reason)
            self.append(f"WEB_CONSOLE_ERROR {reason}")

    def flush_omitted(self):
        if self.omitted is not None:
            source, identity, level, count = self.omitted
            self.append(f"WEB_CONSOLE_OMITTED {source} {identity} {level} {count}")
            self.omitted = None

    def frame(self, source, identity, level, path, message):
        if self.truncated:
            return
        level = level if level in LEVELS else "log"
        path = path if path == "/" or BRIDGE_PATH.fullmatch(path) else "[external-origin]"
        if source == "page" and message.startswith(EVENT):
            try:
                event = json.loads(message[len(EVENT):])
                if not isinstance(event, dict):
                    raise ValueError()
                if event.get("type") == "manifest":
                    self.fixture_images = fixture_image_urls(event)
                    return
                if event.get("type") == "preparation_error":
                    return
                event = redact_event(event, self.fixture_images)
                sequence = event.get("sequence")
                if event.get("type") not in JOURNAL_TYPES or type(sequence) is not int or not 0 <= sequence < 1_000_000:
                    raise ValueError()
                digest = hashlib.sha256(encode(event).encode("ascii")).hexdigest()
                payloads = [f"LLAMADART_VALIDATION_EVENT {sequence} {digest}"]
            except (TypeError, ValueError):
                self.error("invalid_journal_console_event")
                return
        else:
            payloads = (placement_payload(line.strip()) for line in message.splitlines() or [""])
        for payload in payloads:
            if payload is None:
                origin = (source, identity, level)
                if self.omitted is None or self.omitted[:3] != origin:
                    self.flush_omitted()
                    self.omitted = (*origin, 0)
                self.omitted = (*origin, self.omitted[3] + 1)
            else:
                self.flush_omitted()
                self.append(f"WEB_CONSOLE v1 {source} {identity} {level} {path} | {payload}")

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
        self.flush_omitted()
        self.append(f"WEB_WORKER_OPENED {identity} {path}")
        worker.on("close", lambda _: self.on_worker_closed(identity, path))

    def on_worker_closed(self, identity, path):
        self.closed.add(identity)
        self.flush_omitted()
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
        self.flush_omitted()
        lines = self.lines.copy()
        if self.truncated:
            lines.append(f"WEB_CONSOLE_TRUNCATED {self.size}")
        return "".join(f"{line}\n" for line in lines)


def capture_journal(snapshot, profile, capture):
    events = journal_events(snapshot["journal"])
    if not events or events[0].get("type") != "manifest":
        capture.error("missing_manifest")
    elif (
        events[0]["profile"]["id"] != profile
        or events[0]["run_id"] != snapshot["runId"]
    ):
        capture.error("journal_identity_mismatch")
        return None
    return events


class DependencyError(Exception):
    def __init__(self, code):
        self.code = code


def run(args, capture):
    try:
        from playwright.sync_api import ConsoleMessage, Error, sync_playwright
        from playwright_chat_app_utils import browser_args, enable_flutter_semantics
    except ImportError as error:
        raise DependencyError(2) from error
    if not hasattr(ConsoleMessage, "worker"):
        raise DependencyError(2)

    with TemporaryDirectory(prefix="web2878-chrome-") as profile, sync_playwright() as playwright:
        try:
            context = playwright.chromium.launch_persistent_context(
                profile, channel="chrome", headless=not args.headed,
                args=browser_args("auto"), service_workers="block",
            )
        except Error as error:
            if re.search(r"distribution .* is not found|executable doesn't exist", str(error), re.IGNORECASE):
                raise DependencyError(3) from error
            raise
        with context:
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
                events = capture_journal(snapshot, args.profile, capture)
                if events is None:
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
    dependency_error = 0
    try:
        run(args, capture)
    except DependencyError as error:
        dependency_error = error.code
        capture.error("playwright_unavailable" if error.code == 2 else "chrome_unavailable")
    except Exception:
        capture.error("browser_setup_failed")
    (args.out / "console.log").write_text(capture.render(), encoding="utf-8")
    return dependency_error or int(bool(capture.errors or capture.truncated))


if __name__ == "__main__":
    sys.exit(main())
