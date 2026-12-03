@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

import 'support/bounded_process.dart';

final _timeout = Platform.isWindows
    ? const Duration(seconds: 120)
    : const Duration(seconds: 30);

void main() {
  test(
    'chat app benchmark retries detached input and preserves result shapes',
    () async {
      final result = await runBoundedProcess(
        Platform.isWindows ? 'python' : 'python3',
        ['-B', '-c', _driver],
        timeout: _timeout,
      );
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect(result.stdout, contains('BENCHMARK_CONTRACT_PASSED'));
    },
    timeout: Timeout(_timeout + const Duration(seconds: 10)),
  );
}

const _driver = r'''
import argparse
import itertools
import sys
import types

for name in ("playwright", "playwright.sync_api"):
    sys.modules[name] = types.ModuleType(name)
sync_api = sys.modules["playwright.sync_api"]
sync_api.TimeoutError = type("TimeoutError", (Exception,), {})
sync_api.sync_playwright = lambda: None
sys.path.insert(0, "tool/testing")
import playwright_chat_app_benchmark as bench


class Textbox:
    def __init__(self, page):
        self.page = page

    @property
    def last(self):
        return self

    def click(self):
        if not self.page.textbox_focused:
            self.page.editing_attached = True
        self.page.textbox_focused = True

    def input_value(self, timeout):
        return self.page.draft


class Keyboard:
    def __init__(self, page):
        self.page = page

    def press(self, key):
        if key == "Tab":
            self.page.textbox_focused = False
        elif key == "Backspace":
            self.page.draft = ""

    def type(self, text):
        self.page.draft += text


class Button:
    def __init__(self, page, name):
        self.page, self.name = page, name

    def click(self):
        self.page.clicks.append(self.name)
        if self.name == "Send message":
            assert self.is_enabled(timeout=250)
            self.page.prompts.append(self.page.draft)
            self.page.draft = ""
            # Flutter can leave a focused textarea detached from text editing.
            self.page.editing_attached = False
            self.page.sent += 1
            self.page.pending = "r" * self.page.sent
            self.page.body = "avg %d.0 tok/s total %d00.0ms" % (
                self.page.sent,
                self.page.sent,
            )
        if self.name == "New conversation":
            self.page.conversations += 1

    def is_enabled(self, timeout):
        return self.page.editing_attached and bool(self.page.draft)

    def wait_for(self, timeout=None):
        pass

    def count(self):
        return 1

    @property
    def first(self):
        return self


class Page:
    def __init__(self):
        self.clicks, self.prompts = [], []
        self.sent = self.conversations = 0
        self.response, self.body, self.pending = None, "", None
        self.draft = ""
        self.textbox_focused = self.editing_attached = False
        self.keyboard = Keyboard(self)

    def goto(self, *a, **k):
        pass

    def get_by_role(self, role, name=None):
        if role == "textbox":
            return Textbox(self)
        return Button(self, getattr(name, "pattern", name))

    def evaluate(self, script):
        if "__llamadartRealBridgeLastResponse = null" in script:
            self.response = None
        return {}


page = Page()
bench.enable_flutter_semantics = lambda p: None
bench.wait_for_text = lambda *a, **k: ""
bench.safe_body_text = lambda p: p.body
def extract_state(p):
    state = {"bridgeResponse": p.response}
    if p.pending is not None:
        p.response, p.pending = p.pending, None
    return state


bench.extract_response_state = extract_state
bench.time.sleep = lambda s: None
_clock = itertools.count(step=50)
bench.time.monotonic = lambda: next(_clock) / 1000


def make_args(**overrides):
    values = dict(
        app_url="u", label="l", model_url="m.gguf", prompt="first",
        second_prompt="second", turns=1, warmups=1, runs=2,
        load_timeout_ms=1000, response_timeout_ms=10**9,
    )
    values.update(overrides)
    return argparse.Namespace(**values)


_, runs = bench.run_chat_benchmark(page, make_args(), "bridge", 0.0)
assert page.prompts == ["first"] * 3, page.prompts
assert "New conversation" not in page.clicks
assert all("turns" not in run for run in runs), runs
assert set(runs[0]) == {
    "index", "measured", "elapsedMilliseconds", "responseChars",
    "averageTokensPerSecond", "totalMilliseconds",
}, runs[0]

page = Page()
_, runs = bench.run_chat_benchmark(
    page, make_args(turns=2, warmups=0, runs=2), "bridge", 0.0
)
assert page.prompts == ["first", "second"] * 2, page.prompts
assert page.conversations == 1, page.conversations
for run in runs:
    assert [t["turn"] for t in run["turns"]] == [1, 2], run
    assert all(t["elapsedMilliseconds"] > 0 for t in run["turns"])
    assert run["elapsedMilliseconds"] == sum(
        t["elapsedMilliseconds"] for t in run["turns"]
    )
assert [t["responseChars"] for t in runs[0]["turns"]] == [1, 2]
assert [t["averageTokensPerSecond"] for t in runs[0]["turns"]] == [1.0, 2.0]

result = bench.build_success_result(
    types.SimpleNamespace(
        evaluate=lambda s: {}
    ),
    make_args(turns=2, warmups=0, runs=2, context_size=1, max_tokens=1,
              browser_angle="auto", mem64=False),
    "bridge", 5, runs, [], [], [],
)
assert result["turns"] == 2
assert len(result["measuredTurns"]) == 2
assert result["measuredTurns"][0]["averageTokensPerSecond"]["min"] == 1.0
assert result["measuredTurns"][1]["averageTokensPerSecond"]["min"] == 2.0
print("BENCHMARK_CONTRACT_PASSED")
''';
