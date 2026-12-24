"""Persist a Dart GGUF session across a real Chromium page reload."""

import argparse
import hashlib
import json
import shutil
from tempfile import TemporaryDirectory
from pathlib import Path

from playwright.sync_api import sync_playwright


PAGE = """
<script src="state_bytes_reload.js"></script>
<script type="module">
import { LlamaWebGpuBridge } from './bridge/llama_webgpu_bridge.js';
const options = new URLSearchParams(location.search);
const asset = (name) => new URL('bridge/' + name, location.href).href;
window.LlamaWebGpuBridge = class extends LlamaWebGpuBridge {
  constructor(config) {
    super({...config, disableWorker: !options.has('worker')});
    if (options.has('legacy')) {
      this.stateSaveBytes = undefined;
      this.stateLoadBytes = undefined;
    }
  }
};
window.__llamadartBridgeWorkerUrl = asset('llama_webgpu_bridge_worker.js');
window.__llamadartBridgeCoreModuleUrl = asset('llama_webgpu_core.js');
window.__llamadartBridgeWasmUrl = asset('llama_webgpu_core.wasm');

const name = 'state-bytes-reload';
const key = 'snapshot';
async function withStore(mode, operation) {
  const db = await new Promise((resolve, reject) => {
    const request = indexedDB.open(name, 1);
    request.onupgradeneeded = () => request.result.createObjectStore(name);
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
  try {
    return await new Promise((resolve, reject) => {
      const tx = db.transaction(name, mode);
      const request = operation(tx.objectStore(name));
      tx.oncomplete = () => resolve(request.result);
      tx.onabort = () => reject(tx.error);
    });
  } finally {
    db.close();
  }
}
const idb = {
  put: (snapshot) => withStore('readwrite', (store) => store.put(snapshot, key)),
  get: () => withStore('readonly', (store) => store.get(key)),
  remove: () => withStore('readwrite', (store) => store.delete(key)),
};

const opfs = {
  async put({bytes, ...metadata}) {
    const root = await navigator.storage.getDirectory();
    const header = new TextEncoder().encode(JSON.stringify(metadata));
    const file = await root.getFileHandle(name, {create: true});
    const writer = await file.createWritable();
    await writer.write(new Blob([new Uint32Array([header.length]), header, bytes]));
    await writer.close();
  },
  async get() {
    const root = await navigator.storage.getDirectory();
    try {
      const file = await (await root.getFileHandle(name)).getFile();
      const buffer = await file.arrayBuffer();
      const length = new Uint32Array(buffer, 0, 1)[0];
      const json = new TextDecoder().decode(new Uint8Array(buffer, 4, length));
      return {...JSON.parse(json), bytes: new Uint8Array(buffer, 4 + length)};
    } catch (error) {
      if (error.name !== 'NotFoundError') throw error;
      return undefined;
    }
  },
  async remove() {
    await (await navigator.storage.getDirectory()).removeEntry(name);
  },
};

const store = options.has('opfs') ? opfs : idb;
const dart = async (future) => {
  try {
    return await future;
  } catch (error) {
    throw new Error(String(error.error ?? error));
  }
};
window.saveSnapshot = async (url) => {
  const snapshot = await dart(saveState(url));
  await store.put(snapshot);
  const {bytes, ...metadata} = snapshot;
  return {...metadata, size: bytes.byteLength};
};
window.restoreSnapshot = async (url) => {
  const snapshot = await store.get();
  if (!snapshot) throw new Error('Snapshot missing after reload');
  const result = await dart(restoreState(url, snapshot));
  await store.remove();
  return {...result, deleted: (await store.get()) === undefined};
};
window.fixtureReady = true;
</script>
"""


def run_case(browser, fixture, model_url, *, worker, storage):
    context = browser.new_context()
    page = context.new_page()
    errors = []
    page.on("pageerror", lambda error: errors.append(str(error)))
    page.on("console", lambda message: errors.append(message.text)
            if message.type == "error" else None)

    html_url = f"{fixture}/reload.html"
    context.route(f"{html_url}*", lambda route: route.fulfill(
        content_type="text/html",
        body=PAGE,
        headers={
            "Cross-Origin-Opener-Policy": "same-origin",
            "Cross-Origin-Embedder-Policy": "require-corp",
        },
    ))
    mode = "worker" if worker else "main-thread"
    flags = f"?{storage}" + ("&worker" if worker else "")
    try:
        page.goto(f"{html_url}{flags}")
        page.wait_for_function("window.fixtureReady && crossOriginIsolated")
        saved = page.evaluate("url => saveSnapshot(url)", model_url)
        assert saved["execution"] == mode and saved["size"] > 64, saved
        assert saved["baseline"].strip(), saved

        page.reload()
        page.wait_for_function("window.fixtureReady && crossOriginIsolated")
        restored = page.evaluate("url => restoreSnapshot(url)", model_url)
        assert restored["execution"] == mode, restored
        assert restored["output"] == saved["baseline"], (saved, restored)
        assert restored["tokens"] == saved["tokens"], (saved, restored)
        assert restored["cachedTokens"] == len(saved["tokens"]), restored
        assert restored["callerBufferIntact"] and restored["deleted"], restored
        assert not errors, errors

        if storage == "idb":
            page.goto(f"{html_url}{flags}&legacy")
            page.wait_for_function("window.fixtureReady")
            assert page.evaluate("url => checkOldBridge(url)", model_url)
            assert not errors, errors

        print(json.dumps({
            "execution": mode, "storage": storage, "snapshotBytes": saved["size"],
            "cachedTokens": restored["cachedTokens"], "identity": saved["identity"],
            "legacyFacade": storage == "idb", "result": "PASS",
        }), flush=True)
    finally:
        if browser.is_connected():
            context.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("origin")
    parser.add_argument("--model-path", type=Path, default=Path("models/stories15M.gguf"))
    args = parser.parse_args()
    if not args.model_path.is_file():
        parser.error("pass --model-path with a local GGUF")
    fixture = f"{args.origin.rstrip('/')}/build/web_state_bytes_reload"
    manifest = json.loads(Path("build/web_state_bytes_reload/bridge/manifest.json").read_text())
    with TemporaryDirectory(dir="build/web_state_bytes_reload", prefix="model-") as staging:
        staged = Path(staging) / "fixture.gguf"
        try:
            staged.symlink_to(args.model_path.resolve())
        except OSError:
            shutil.copyfile(args.model_path, staged)
        model_url = f"{fixture}/{staged.parent.name}/{staged.name}"
        with sync_playwright() as playwright:
            browser = playwright.chromium.launch(channel="chromium")
            try:
                with args.model_path.open("rb") as model_file:
                    digest = hashlib.file_digest(model_file, "sha256").hexdigest()
                print(json.dumps({
                    "chromium": browser.version, "bridge": manifest["release_tag"],
                    "modelBytes": args.model_path.stat().st_size, "modelSha256": digest,
                }), flush=True)
                for worker in (False, True):
                    for storage in ("idb", "opfs"):
                        run_case(browser, fixture, model_url, worker=worker, storage=storage)
            finally:
                browser.close()



if __name__ == "__main__":
    main()
