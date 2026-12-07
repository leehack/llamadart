"""Exercise Web image generation through the public Dart API in Chromium."""

import argparse
import base64
import json
import math
import os
import platform
from pathlib import Path

from playwright.sync_api import sync_playwright

BUILD = Path("build/web_image_generation")
PSNR_GATE_DB = 40.0


def psnr(actual: bytes, reference: bytes) -> float:
    assert len(actual) == len(reference), (len(actual), len(reference))
    squares = sum((a - b) ** 2 for a, b in zip(actual, reference))
    if squares == 0:
        return math.inf
    return 10 * math.log10(255 * 255 / (squares / len(actual)))


def read_ppm(path: Path):
    data = path.read_bytes()
    magic, size, depth, rest = data.split(b"\n", 3)
    assert magic == b"P6" and depth == b"255", path
    width, height = (int(part) for part in size.split())
    assert len(rest) == width * height * 3, path
    return width, height, rest


def open_page(browser, origin, isolated, requests):
    context = browser.new_context()
    page = context.new_page()
    context.on("request", lambda request: requests.append(request.url))
    page_errors = []
    page.on("pageerror", lambda error: page_errors.append(str(error)))
    html = (BUILD / "index.html").read_text()
    headers = {
        "Cross-Origin-Opener-Policy": "same-origin",
        "Cross-Origin-Embedder-Policy": "require-corp",
    } if isolated else {}
    # The static server isolates every response; only the document differs.
    page.route(
        f"{origin}/{BUILD}/index.html",
        lambda route: route.fulfill(content_type="text/html", headers=headers, body=html),
    )
    page.goto(f"{origin}/{BUILD}/index.html")
    assert page.evaluate("crossOriginIsolated") == isolated
    page.wait_for_function("typeof window.__llamadartImageBridgeModuleUrl === 'string'")
    return context, page, page_errors


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("origin")
    parser.add_argument("--model-path", required=True)
    parser.add_argument("--reference")
    args = parser.parse_args()
    origin = args.origin.rstrip("/")

    model = BUILD / "models" / "sdxs.gguf"
    model.parent.mkdir(parents=True, exist_ok=True)
    if model.is_symlink() or model.exists():
        model.unlink()
    os.symlink(Path(args.model_path).resolve(), model)
    model_url = f"{origin}/{model}"

    launch_args = ["--enable-unsafe-webgpu", "--disable-dev-shm-usage",
                   "--enable-features=SharedArrayBuffer"]
    if platform.system() == "Darwin":
        launch_args.append("--use-angle=metal")
    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(channel="chromium", args=launch_args)
        try:
            print(json.dumps(dict(browser=browser.version, model=str(model.resolve()))), flush=True)

            requests = []
            context, page, page_errors = open_page(browser, origin, True, requests)
            report = json.loads(page.evaluate("url => runImageGeneration(url)", model_url))
            context.close()
            assert "error" not in report, report
            runtime = report["runtime"]
            assert runtime["supported"] and runtime["backend"] == "WebGPU", runtime
            assert not page_errors, page_errors

            first = base64.b64decode(report["first"]["pixels"])
            assert report["first"]["width"] == report["first"]["height"] == 512
            assert len(first) == 512 * 512 * 3 and len(set(first)) > 64
            for key in ("warm", "afterCancel", "reloaded"):
                assert base64.b64decode(report[key]["pixels"]) == first, f"{key} differs"
            cancel = report["cancel"]
            assert cancel["state"] == "cancelled" and max(cancel["sampledSteps"]) < 4, cancel
            model_gets = [url for url in requests if url == model_url]
            assert len(model_gets) == 1, f"model fetched {len(model_gets)} times"
            assert any("sd_webgpu_core.wasm" in url for url in requests)

            evidence = dict(
                runtime=runtime,
                firstLoadMs=report["firstLoadMs"],
                reloadMs=report["reloadMs"],
                firstMs=report["first"]["elapsedMs"],
                warmMs=report["warm"]["elapsedMs"],
                cancel=cancel,
                modelGets=len(model_gets),
            )
            if args.reference:
                width, height, reference = read_ppm(Path(args.reference))
                assert (width, height) == (512, 512)
                db = psnr(first, reference)
                evidence["psnrDb"] = db
                evidence["maxAbsDiff"] = max(abs(a - b) for a, b in zip(first, reference))
                assert db >= PSNR_GATE_DB, f"PSNR {db:.2f} dB is under {PSNR_GATE_DB} dB"
            (BUILD / "first.ppm").write_bytes(b"P6\n512 512\n255\n" + first)
            print(json.dumps(evidence), flush=True)

            requests = []
            context, page, page_errors = open_page(browser, origin, False, requests)
            refused = json.loads(page.evaluate(
                "url => runImageGenerationUnsupported(url)", model_url))
            context.close()
            assert refused.get("supported") is False, refused
            assert "cross-origin isolated" in refused["reason"], refused
            assert "cross-origin isolated" in refused.get("unsupportedLoad", ""), refused
            assert not page_errors, page_errors
            forbidden = [url for url in requests
                         if "sd_webgpu_core" in url or url == model_url
                         or "image_bridge_worker" in url]
            assert not forbidden, forbidden
            print(json.dumps(dict(unsupportedLaunch=refused)), flush=True)
        finally:
            browser.close()


if __name__ == "__main__":
    main()
