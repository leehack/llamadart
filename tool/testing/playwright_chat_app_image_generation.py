#!/usr/bin/env python3
"""Generate an image through the chat app's Web image screen on WebGPU."""

import argparse
import json
import re
import time
from pathlib import Path
from urllib.parse import urlsplit

from playwright.sync_api import sync_playwright

from playwright_chat_app_utils import (
    browser_args,
    emit,
    enable_flutter_semantics,
    safe_body_text,
)

SDXS_FILE = "sdxs-512-tinySDdistilled_Q8_0.gguf"


def wait_for_body(page, pattern: str, timeout_ms: int, label: str) -> str:
    deadline = time.monotonic() + timeout_ms / 1000
    last_status = 0.0
    while time.monotonic() < deadline:
        body = safe_body_text(page)
        if re.search(pattern, body):
            return body
        if re.search(r"could not|failed|unsupported", body, re.IGNORECASE):
            raise RuntimeError(f"{label} failed: {body[-1200:]}")
        if time.monotonic() - last_status >= 15:
            last_status = time.monotonic()
            emit("waiting", label=label, body_tail=body[-300:])
        time.sleep(1)
    raise TimeoutError(f"Timed out waiting for {label}: {pattern}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("app_url")
    parser.add_argument(
        "--model-path",
        help="Serve this SDXS GGUF in place of the profile's Hugging Face URL",
    )
    parser.add_argument("--evidence-dir", default="build/chat_app_web_image")
    parser.add_argument("--timeout-ms", type=int, default=20 * 60 * 1000)
    parser.add_argument("--headed", action="store_true")
    args = parser.parse_args()

    evidence = Path(args.evidence_dir)
    evidence.mkdir(parents=True, exist_ok=True)
    model_requests: list[str] = []

    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(
            headless=not args.headed,
            args=browser_args("auto"),
        )
        context = browser.new_context(viewport={"width": 1440, "height": 2400})
        page = context.new_page()
        page_errors: list[str] = []
        page.on("pageerror", lambda error: page_errors.append(str(error)))
        page.on(
            "console",
            lambda message: emit("console", type=message.type, text=message.text[:500])
            if message.type in ("warning", "error")
            else None,
        )

        origin = "{0.scheme}://{0.netloc}".format(urlsplit(args.app_url))
        link = evidence / "sdxs.gguf"

        def serve_model(route) -> None:
            # Redirecting to the static server streams the 683 MB file; fulfilling
            # it through Playwright would load it all into the driver.
            model_requests.append(route.request.url)
            route.fulfill(
                status=302,
                headers={
                    "Location": f"{origin}/{link.as_posix()}",
                    "Access-Control-Allow-Origin": "*",
                    "Cross-Origin-Resource-Policy": "cross-origin",
                },
            )

        if args.model_path:
            if link.is_symlink() or link.exists():
                link.unlink()
            link.symlink_to(Path(args.model_path).resolve())
            context.route(f"**/{SDXS_FILE}*", serve_model)
        else:
            context.on(
                "request",
                lambda request: model_requests.append(request.url)
                if SDXS_FILE in request.url
                else None,
            )

        page.goto(args.app_url)
        page.set_default_timeout(args.timeout_ms)
        emit("isolated", value=page.evaluate("crossOriginIsolated"))
        enable_flutter_semantics(page)
        page.get_by_role("button", name="Image generation").first.click()
        wait_for_body(page, r"Runtime: WebGPU|Downloads on first use", 120000, "runtime")
        body = safe_body_text(page)
        assert "Downloads on first use" in body, body[-800:]
        emit("screen_ready")

        blank = page.screenshot()
        page.get_by_role("button", name="Generate", exact=True).first.click()
        started = time.monotonic()
        try:
            wait_for_body(page, r"Reuse seed", args.timeout_ms, "generated image")
        except Exception:
            page.screenshot(path=str(evidence / "failure.png"))
            (evidence / "failure.txt").write_text(safe_body_text(page))
            raise
        page.wait_for_timeout(1000)
        first = page.screenshot(path=str(evidence / "generated.png"))
        assert len(first) > len(blank) + 100_000, (len(blank), len(first))
        emit(
            "generated",
            totalSeconds=round(time.monotonic() - started, 1),
            modelRequests=len(model_requests),
            screenshot=str(evidence / "generated.png"),
        )

        # A second generation reuses the loaded model and the stored file; its
        # random seed gives another image.
        page.get_by_role("button", name="Generate", exact=True).first.click()
        deadline = time.monotonic() + args.timeout_ms / 1000
        while time.monotonic() < deadline:
            page.wait_for_timeout(1000)
            second = page.screenshot(path=str(evidence / "second.png"))
            if second != first and "Cancel" not in safe_body_text(page):
                break
        else:
            raise TimeoutError("Timed out waiting for the second image")
        assert len(model_requests) == 1, model_requests
        assert not page_errors, page_errors
        (evidence / "report.json").write_text(
            json.dumps(
                dict(
                    modelRequests=len(model_requests),
                    pageErrors=page_errors,
                ),
                indent=2,
            )
        )
        browser.close()
    emit("passed")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
