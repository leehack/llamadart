"""Exercise Web image generation through the public Dart API in Chromium."""

import argparse
import base64
import json
import math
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
    context.on("request", lambda request: requests.append(request.url)
               if request.method == "GET" else None)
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


def stage_model(origin, source, name):
    model = BUILD / "models" / name
    model.parent.mkdir(parents=True, exist_ok=True)
    model.unlink(missing_ok=True)
    model.symlink_to(Path(source).resolve(strict=True))
    return f"{origin}/{model}"


def run_generation(browser, origin, label, model_url, reference_path, *,
                   taesd_url=None, output="first.ppm"):
    requests = []
    context, page, page_errors = open_page(browser, origin, True, requests)
    try:
        if label == "SDXS":
            report = json.loads(page.evaluate("url => runImageGeneration(url)", model_url))
        else:
            report = json.loads(page.evaluate(
                "([url, taesd]) => runImageGenerationModel(url, taesd, 4)",
                [model_url, taesd_url],
            ))
    finally:
        context.close()
    assert "error" not in report, (label, report)
    runtime = report["runtime"]
    assert runtime["supported"] and runtime["backend"] == "WebGPU", (label, runtime)
    assert not page_errors, (label, page_errors)

    first = base64.b64decode(report["first"]["pixels"])
    assert report["first"]["width"] == report["first"]["height"] == 512, label
    assert len(first) == 512 * 512 * 3, label
    mean_pixel = sum(first) / len(first)
    assert (len(set(first)) > 64 and not all(b >= 250 for b in first)
            and mean_pixel < 245.0), (label, mean_pixel)
    for key in ("warm", "afterCancel", "reloaded"):
        assert base64.b64decode(report[key]["pixels"]) == first, (label, f"{key} differs")
    cancel = report["cancel"]
    sampled_steps = cancel["sampledSteps"]
    assert sampled_steps, (label, "cancel reported no sampling steps", cancel)
    assert cancel["state"] == "cancelled" and 1 <= max(sampled_steps) < 4, (
        label, cancel)
    model_gets = requests.count(model_url)
    assert model_gets == 1, (label, f"model fetched {model_gets} times")
    assert any("sd_webgpu_core.wasm" in url for url in requests), label

    evidence = dict(
        model=label,
        runtime=runtime,
        firstLoadMs=report["firstLoadMs"],
        reloadMs=report["reloadMs"],
        firstMs=report["first"]["elapsedMs"],
        warmMs=report["warm"]["elapsedMs"],
        afterCancelMs=report["afterCancel"]["elapsedMs"],
        reloadedMs=report["reloaded"]["elapsedMs"],
        cancel=cancel,
        modelGets=model_gets,
        meanPixel=mean_pixel,
    )
    if taesd_url is not None:
        taesd_gets = requests.count(taesd_url)
        assert taesd_gets == 1, (label, f"TAESD fetched {taesd_gets} times")
        evidence["taesdGets"] = taesd_gets
    if reference_path:
        width, height, reference = read_ppm(Path(reference_path))
        assert (width, height) == (512, 512), label
        db = psnr(first, reference)
        evidence["psnrDb"] = db if math.isfinite(db) else "Infinity"
        evidence["maxAbsDiff"] = max(abs(a - b) for a, b in zip(first, reference))
    (BUILD / output).write_bytes(b"P6\n512 512\n255\n" + first)
    print(json.dumps(evidence), flush=True)
    if reference_path:
        assert db >= PSNR_GATE_DB, f"{label} PSNR {db:.2f} dB is under {PSNR_GATE_DB} dB"


def check_stale_bridge(browser, origin, stale_dir, model_url):
    stale_path = Path(stale_dir).resolve(strict=True).relative_to(Path.cwd())
    stale_base = f"{origin}/{stale_path}"
    image_bridge_url = f"{stale_base}/llama_webgpu_image_bridge.js"
    requests = []
    context, page, page_errors = open_page(browser, origin, True, requests)
    try:
        page.evaluate("""base => {
            window.__llamadartImageBridgeModuleUrl = base + '/llama_webgpu_image_bridge.js';
            window.__llamadartImageBridgeWorkerUrl = base + '/llama_webgpu_image_bridge_worker.js';
            window.__llamadartImageBridgeCoreModuleUrl = base + '/sd_webgpu_core.js';
            window.__llamadartImageBridgeWasmUrl = base + '/sd_webgpu_core.wasm';
        }""", stale_base)
        refused = json.loads(page.evaluate(
            "url => runImageGenerationUnsupported(url)", model_url))
    finally:
        context.close()
    core_gets = [url for url in requests if "sd_webgpu_core" in url]
    print(json.dumps(dict(staleBridge=refused, bridgeUrl=image_bridge_url,
                          imageCoreGets=len(core_gets))), flush=True)
    assert refused.get("supported") is True, refused
    assert "loaded" not in refused and "error" not in refused, refused
    assert "v0.1.100+" in refused.get("unsupportedLoad", ""), refused
    assert "web_setup --image" in refused.get("unsupportedLoad", ""), refused
    assert not page_errors, page_errors
    assert image_bridge_url in requests, requests
    assert not core_gets, core_gets


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("origin")
    parser.add_argument("--model-path", required=True)
    parser.add_argument("--reference")
    parser.add_argument("--sd-turbo-path")
    parser.add_argument("--sd-turbo-reference")
    parser.add_argument("--taesd-path")
    parser.add_argument("--sd-turbo-taesd-reference")
    parser.add_argument("--stale-bridge-dir")
    args = parser.parse_args()
    if not args.sd_turbo_path and any((
        args.sd_turbo_reference, args.taesd_path,
        args.sd_turbo_taesd_reference, args.stale_bridge_dir,
    )):
        parser.error("SD-Turbo checks require --sd-turbo-path")
    if args.sd_turbo_taesd_reference and not args.taesd_path:
        parser.error("--sd-turbo-taesd-reference requires --taesd-path")
    origin = args.origin.rstrip("/")
    model_url = stage_model(origin, args.model_path, "sdxs.gguf")
    turbo_url = (stage_model(origin, args.sd_turbo_path, "sd_turbo.gguf")
                 if args.sd_turbo_path else None)
    taesd_url = (stage_model(origin, args.taesd_path, "taesd.safetensors")
                 if args.taesd_path else None)

    launch_args = ["--enable-unsafe-webgpu", "--disable-dev-shm-usage",
                   "--enable-features=SharedArrayBuffer"]
    if platform.system() == "Darwin":
        launch_args.append("--use-angle=metal")
    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(channel="chromium", args=launch_args)
        try:
            print(json.dumps(dict(browser=browser.version, model=args.model_path)), flush=True)
            run_generation(browser, origin, "SDXS", model_url, args.reference)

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

            if turbo_url:
                run_generation(
                    browser, origin, "SD-Turbo full-VAE", turbo_url,
                    args.sd_turbo_reference, output="sd_turbo_full_vae.ppm",
                )
                if taesd_url:
                    run_generation(
                        browser, origin, "SD-Turbo + TAESD", turbo_url,
                        args.sd_turbo_taesd_reference, taesd_url=taesd_url,
                        output="sd_turbo_taesd.ppm",
                    )
                if args.stale_bridge_dir:
                    check_stale_bridge(browser, origin, args.stale_bridge_dir, turbo_url)
        finally:
            browser.close()


if __name__ == "__main__":
    main()
