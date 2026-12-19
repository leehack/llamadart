@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support/bounded_process.dart';
import 'support/silent_wav.dart';

const _script = 'tool/testing/playwright_chat_app_real_model_smoke.py';
const _playwrightReached = 'fake playwright reached';

// Well above any run here: `python` stays under 4 s even on GitHub's Windows
// runners.
const _processTimeout = Duration(seconds: 60);

Future<ProcessResult> _runProcess(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
}) => runBoundedProcess(
  executable,
  arguments,
  timeout: _processTimeout,
  environment: environment,
);

// Stands in for a browser: the page answers from a scenario and records the
// scripts the helper hands it.
const _scriptedPlaywright = r'''
import json
import os

_SCENARIO = json.loads(os.environ["LLAMADART_FAKE_PLAYWRIGHT_SCENARIO"])
_CAPTURE = {"initScript": None, "evaluateScripts": [], "launchArgs": []}


def _save():
    with open(_SCENARIO["capturePath"], "w", encoding="utf-8") as capture:
        json.dump(_CAPTURE, capture)


class TimeoutError(Exception):
    pass


class _Anything:
    def __getattr__(self, name):
        return _Anything()

    def __call__(self, *args, **kwargs):
        return _Anything()

    def __getitem__(self, key):
        return 1

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False


class _Request:
    method = "GET"
    failure = None

    def __init__(self, url):
        self.url = url


class _Body(_Anything):
    def inner_text(self, **kwargs):
        return _SCENARIO["body"]


class _Page(_Anything):
    def __init__(self):
        self._handlers = {}

    def add_init_script(self, script):
        _CAPTURE["initScript"] = script
        _save()

    def on(self, event, handler):
        self._handlers.setdefault(event, []).append(handler)

    def goto(self, url, **kwargs):
        for requested in _SCENARIO["requests"]:
            for handler in self._handlers.get("request", []):
                handler(_Request(requested))

    def locator(self, selector):
        return _Body() if selector == "body" else _Anything()

    def evaluate(self, script, *args):
        _CAPTURE["evaluateScripts"].append(script)
        _save()
        if "window.__llamadartRealLiteRtLmLastError = null" in script:
            _SCENARIO["pageState"].pop("liteRtLmError", None)
        for marker, result in _SCENARIO.get("scriptResults", {}).items():
            if marker in script:
                if isinstance(result, dict) and "sequence" in result:
                    sequence = result["sequence"]
                    return sequence.pop(0) if len(sequence) > 1 else sequence[0]
                return result
        return _SCENARIO["pageState"]


class _Context(_Anything):
    def new_page(self):
        return _Page()


class _Browser(_Anything):
    def new_context(self, **kwargs):
        return _Context()


class _Chromium:
    def launch(self, **kwargs):
        _CAPTURE["launchArgs"] = kwargs.get("args", [])
        _save()
        return _Browser()


class _Playwright(_Anything):
    chromium = _Chromium()


def sync_playwright():
    return _Playwright()
''';

// Stands in for safaridriver: answers W3C WebDriver commands for one scripted
// chat-app page and logs each command for the test to inspect.
const _fakeSafariDriver = r'''#!/usr/bin/env python3
import json
import os
import re
import socketserver
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

SCENARIO = json.loads(os.environ['LLAMADART_FAKE_SAFARI_SCENARIO'])
ELEMENT = {'element-6066-11e4-a52e-4f735466cecf': 'node-1'}


if SCENARIO.get('stderrBytes'):
    sys.stderr.write('x' * SCENARIO['stderrBytes'])
    sys.stderr.flush()

with open(SCENARIO['logPath'] + '.pid', 'w', encoding='utf-8') as out:
    out.write(str(os.getpid()))


def log(entry):
    with open(SCENARIO['logPath'], 'a', encoding='utf-8') as out:
        out.write(json.dumps(entry) + '\n')


EVALS = {}


def execute(script, args):
    if "createElement('script')" in script:
        match = re.search(r'data-llamadart-eval-[0-9a-f]+', args[0])
        if match:
            EVALS[match.group(0)] = json.dumps({'value': execute(args[0], [])})
        return None
    if 'getAttribute(arguments[0])' in script:
        return EVALS.get(args[0])
    if 'isGpuActive' in script and '__llamadartRealBridge' in script:
        return SCENARIO.get('probe')
    if 'requestAnimationFrame(tick)' in script:
        return {'visibility': SCENARIO['visibility'], 'frames': SCENARIO['frames']}
    if 'querySelectorAll(selector)' in script:
        return ELEMENT
    if 'document.body.innerText' in script:
        return 'Model loaded successfully! Ready to chat.'
    if 'liteRtLmResponse:' in script:
        return {'liteRtLmResponse': '4'}
    if "getEntriesByType('resource')" in script:
        return ['https://cdn.jsdelivr.net/npm/@litert-lm/core@0.21.0/+esm']
    return None


class Handler(BaseHTTPRequestHandler):
    def _reply(self, value):
        data = json.dumps({'value': value}).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self._reply({'ready': True})

    def do_DELETE(self):
        log({'method': 'DELETE', 'path': self.path})
        self._reply(None)

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])) or b'{}')
        command = self.path.split('/')[-1]
        log({'method': 'POST', 'command': command, 'body': body})
        if self.path == '/session':
            self._reply({'sessionId': 's1', 'capabilities': {'browserVersion': '27.0'}})
        elif command == 'sync':
            self._reply(execute(body['script'], body['args']))
        else:
            self._reply(None)

    def log_message(self, *_):
        pass


class LoopbackHTTPServer(HTTPServer):
    def server_bind(self):
        # The loopback fixture needs no hostname lookup before listening.
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


LoopbackHTTPServer(('127.0.0.1', int(sys.argv[sys.argv.index('-p') + 1])), Handler).serve_forever()
''';

// Runs the smoke helper with safari_webdriver pointed at the fake driver.
const _safariSmokeLauncher = r'''
import runpy
import sys

sys.path.insert(0, 'tool/testing')
import safari_webdriver

safari_webdriver.SAFARIDRIVER = sys.argv.pop(1)
sys.argv[0] = 'tool/testing/playwright_chat_app_real_model_smoke.py'
runpy.run_path(sys.argv[0], run_name='__main__')
''';

const _safariStartFailureProbe = r'''
import sys
import tempfile

sys.path.insert(0, 'tool/testing')
import safari_webdriver

opened = []
real = tempfile.TemporaryFile
safari_webdriver.tempfile.TemporaryFile = lambda *a, **k: opened.append(real(*a, **k)) or opened[-1]
safari_webdriver.SAFARIDRIVER = sys.argv[1]
try:
    safari_webdriver.SafariSession()
except OSError:
    pass
print(f'closed={opened[0].closed}')
''';

const _safariStartTimeoutProbe = r'''
import sys

sys.path.insert(0, 'tool/testing')
import safari_webdriver

safari_webdriver.SAFARIDRIVER = sys.argv[1]
safari_webdriver._DRIVER_START_TIMEOUT_S = 1
try:
    safari_webdriver.SafariSession()
except safari_webdriver.WebDriverError as error:
    print(error)
''';

// Runs the recorded page scripts against a stand-in `@litert-lm/core` module,
// loading the wrapped module the way `LiteRtLmBackend` does on the Web.
const _pageScriptHarness = r'''
import { readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const [failureCapturePath, successCapturePath, workDir] = process.argv.slice(2);
const failure = JSON.parse(readFileSync(failureCapturePath, 'utf8'));
const success = JSON.parse(readFileSync(successCapturePath, 'utf8'));
const evaluate = (script) => (0, eval)(`(${script})`)();
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const runtimePath = join(workDir, 'fake_litert_lm.mjs');
writeFileSync(
  runtimePath,
  `export const Backend = {};
export class Engine {
  static calls = 0;
  static async create(settings) {
    Engine.calls += 1;
    if (settings.model === 'broken') {
      throw new Error('fake engine create failed');
    }
    return {
      async createConversation() {
        return {
          sendMessageStreaming() {
            return new ReadableStream({
              start(controller) {
                controller.enqueue({ content: [{ text: '4' }] });
                controller.enqueue({ role: 'assistant', finish_reason: 'stop', executor_stats: null });
                controller.close();
              },
            });
          },
        };
      },
    };
  }
}
`,
);
const runtimeUrl = pathToFileURL(runtimePath).href;

globalThis.window = globalThis;
Object.defineProperty(globalThis, 'localStorage', {
  configurable: true,
  value: { setItem() {}, removeItem() {} },
});
// Node cannot import a blob: URL, so the wrapper module goes through a file.
let wrapperSource;
URL.createObjectURL = (blob) => {
  wrapperSource = blob.text();
  return 'blob:llamadart-test';
};
window.__llamadartLiteRtLmModuleUrl = runtimeUrl;
(0, eval)(success.initScript);
// The init script polls for a WebGPU bridge that never loads here. Left
// running, its interval turns any stalled await below into a hang instead of
// node's unsettled top-level await error.
clearInterval(window.__llamadartRealBridgePatchTimer);

const wrapperPath = join(workDir, 'wrapped_litert_lm.mjs');
writeFileSync(wrapperPath, await wrapperSource);
const wrapper = await import(pathToFileURL(wrapperPath).href);
const runtime = await import(runtimeUrl);
const runtimeCreate = runtime.Engine.create;
window.LiteRtLmEngine = wrapper.Engine;
// Longer than any timer the init script could install before the app calls
// Engine.create.
await sleep(200);

const report = {
  runtimeUrl,
  runtimeCreateReplaced: runtime.Engine.create !== runtimeCreate,
};
try {
  const engine = await window.LiteRtLmEngine.create({ model: 'ok' });
  const conversation = await engine.createConversation({});
  const reader = conversation.sendMessageStreaming('2+2?').getReader();
  while (!(await reader.read()).done) {}
  for (let i = 0; i < 100 && !window.__llamadartRealLiteRtLmLastResponse; i++) {
    await sleep(20);
  }
  await window.LiteRtLmEngine.create({ model: 'ok' });
  report.runtimeCreateCalls = runtime.Engine.calls;
  report.response = window.__llamadartRealLiteRtLmLastResponse;
  report.prompt = window.__llamadartRealLiteRtLmLastPrompt;
  report.settingsModel = window.__llamadartRealLiteRtLmLastSettings.model;
  report.resultGlobals = evaluate(success.evaluateScripts.at(-1));
} catch (error) {
  report.createError = String(error);
}
try {
  await window.LiteRtLmEngine.create({ model: 'broken' });
} catch (error) {
  report.brokenCreateError = String(error);
}
report.loadFailureStates = failure.evaluateScripts.map(evaluate);
console.log(JSON.stringify(report));
process.exit(0);
''';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('llamadart-smoke-args-');
    final package = Directory(p.join(tempDir.path, 'playwright'));
    await package.create();
    await File(p.join(package.path, '__init__.py')).writeAsString('');
    await File(p.join(package.path, 'sync_api.py')).writeAsString(
      'class TimeoutError(Exception):\n'
      '    pass\n'
      '\n'
      'def sync_playwright():\n'
      '    raise SystemExit("$_playwrightReached")\n',
    );
  });

  tearDown(() => tempDir.delete(recursive: true));

  Future<ProcessResult> runSmoke(String audioName, {bool microphone = false}) {
    final audio = File(p.join(tempDir.path, audioName))
      ..writeAsBytesSync(const <int>[0]);
    return _runProcess(
      Platform.isWindows ? 'python' : 'python3',
      [
        _script,
        'http://127.0.0.1:1/',
        '--model-url',
        'http://127.0.0.1:1/model.gguf',
        '--mmproj-url',
        'http://127.0.0.1:1/mmproj.gguf',
        '--speech-audio-path',
        audio.path,
        if (microphone) '--speech-microphone',
        '--expect',
        'Known transcript.',
      ],
      environment: {'PYTHONPATH': tempDir.path},
    );
  }

  for (final name in ['speech.wav', 'speech.mp3', 'speech.FLAC']) {
    test('accepts a $name selected-file fixture', () async {
      final result = await runSmoke(name);

      expect(result.stderr, contains(_playwrightReached));
    });
  }

  test('rejects other selected-file encodings', () async {
    final result = await runSmoke('speech.ogg');

    expect(result.exitCode, 2);
    expect(
      result.stderr,
      contains('--speech-audio-path must be a WAV, MP3 or FLAC file'),
    );
  });

  test('requires a WAV for the fake microphone', () async {
    final result = await runSmoke('speech.mp3', microphone: true);

    expect(result.exitCode, 2);
    expect(
      result.stderr,
      contains('--speech-microphone requires a WAV --speech-audio-path'),
    );
  });

  test('rejects tool-call expectations in Safari', () async {
    final result = await _runProcess(
      Platform.isWindows ? 'python' : 'python3',
      [
        _script,
        'http://127.0.0.1:1/',
        '--model-url',
        'http://127.0.0.1:1/model.gguf',
        '--expect-tool-call',
        'getWeather',
        '--browser',
        'safari',
      ],
      environment: {'PYTHONPATH': tempDir.path},
    );

    expect(result.exitCode, 2);
    expect(
      result.stderr,
      contains('--browser safari does not record tool-call completions'),
    );
  });

  test('rejects tool-call expectations in Firefox', () async {
    final result = await _runProcess(
      Platform.isWindows ? 'python' : 'python3',
      [
        _script,
        'http://127.0.0.1:1/',
        '--model-url',
        'http://127.0.0.1:1/model.gguf',
        '--expect-tool-call',
        'getWeather',
        '--browser',
        'firefox',
      ],
      environment: {'PYTHONPATH': tempDir.path},
    );

    expect(result.exitCode, 2);
    expect(
      result.stderr,
      contains('--browser firefox does not record tool-call completions'),
    );
  });

  test('rejects speech input and mmproj prefetch in Firefox', () async {
    final audio = File(p.join(tempDir.path, 'speech.wav'))
      ..writeAsBytesSync(const <int>[0]);
    for (final extra in [
      [
        '--mmproj-url',
        'http://127.0.0.1:1/mmproj.gguf',
        '--speech-audio-path',
        audio.path,
      ],
      ['--prefetch-mmproj-cache'],
    ]) {
      final result = await _runProcess(
        Platform.isWindows ? 'python' : 'python3',
        [
          _script,
          'http://127.0.0.1:1/',
          '--model-url',
          'http://127.0.0.1:1/model.gguf',
          ...extra,
          '--browser',
          'firefox',
        ],
        environment: {'PYTHONPATH': tempDir.path},
      );

      expect(result.exitCode, 2, reason: '$extra');
      expect(
        result.stderr,
        contains('--browser firefox supports plain chat only'),
      );
    }
  });

  test('rejects speech input in Safari', () async {
    final audio = File(p.join(tempDir.path, 'speech.wav'))
      ..writeAsBytesSync(const <int>[0]);
    final result = await _runProcess(
      Platform.isWindows ? 'python' : 'python3',
      [
        _script,
        'http://127.0.0.1:1/',
        '--model-url',
        'http://127.0.0.1:1/model.gguf',
        '--mmproj-url',
        'http://127.0.0.1:1/mmproj.gguf',
        '--speech-audio-path',
        audio.path,
        '--browser',
        'safari',
      ],
      environment: {'PYTHONPATH': tempDir.path},
    );

    expect(result.exitCode, 2);
    expect(
      result.stderr,
      contains('--browser safari supports plain chat only'),
    );
  });

  group(
    'Safari chat run against a scripted safaridriver',
    testOn: '!windows',
    // Two cold Python processes: the helper and the stand-in driver it starts.
    timeout: Timeout(_processTimeout * 2 + const Duration(seconds: 10)),
    () {
      Future<({ProcessResult result, List<Map<String, dynamic>> commands})>
      runSafari({
        required String visibility,
        required int frames,
        int stderrBytes = 0,
        String browser = 'safari',
        List<String> extraArguments = const [],
        Map<String, Object?>? probe,
      }) async {
        final driver = File(p.join(tempDir.path, 'fake_safaridriver'))
          ..writeAsStringSync(_fakeSafariDriver);
        await Process.run('chmod', ['+x', driver.path]);
        final logPath = p.join(tempDir.path, 'safari_commands.jsonl');
        final result = await runBoundedProcess(
          'python3',
          [
            '-c',
            _safariSmokeLauncher,
            driver.path,
            'http://127.0.0.1:1/app/',
            '--model-url',
            'http://127.0.0.1:1/model.litertlm',
            '--prompt',
            '2+2?',
            '--response-source',
            'litert',
            '--load-timeout-ms',
            '4000',
            '--response-timeout-ms',
            '4000',
            '--browser',
            browser,
            ...extraArguments,
          ],
          environment: {
            'PYTHONPATH': tempDir.path,
            'GECKODRIVER': driver.path,
            'FIREFOX_EXECUTABLE': '/fake/Firefox.app/Contents/MacOS/firefox',
            'LLAMADART_FAKE_SAFARI_SCENARIO': jsonEncode({
              'logPath': logPath,
              'visibility': visibility,
              'frames': frames,
              'stderrBytes': stderrBytes,
              'probe': probe,
            }),
          },
          timeout: _processTimeout * 2,
        );
        final log = File(logPath);
        return (
          result: result,
          commands: log.existsSync()
              ? [
                  for (final line in log.readAsLinesSync())
                    jsonDecode(line) as Map<String, dynamic>,
                ]
              : <Map<String, dynamic>>[],
        );
      }

      test('starts without waiting for hostname resolution', () async {
        File(p.join(tempDir.path, 'sitecustomize.py')).writeAsStringSync(r'''
import socket
import time

def slow_getfqdn(name=''):
    time.sleep(15)
    return name

socket.getfqdn = slow_getfqdn
''');

        final stopwatch = Stopwatch()..start();
        final run = await runSafari(visibility: 'visible', frames: 60);
        stopwatch.stop();

        expect(run.result.exitCode, 0, reason: '${run.result.stderr}');
        expect(stopwatch.elapsed, lessThan(const Duration(seconds: 10)));
      });

      test('loads, sends the prompt and reports the LiteRT-LM reply', () async {
        final run = await runSafari(visibility: 'visible', frames: 60);

        expect(run.result.exitCode, 0, reason: '${run.result.stderr}');
        final events = [
          for (final line in (run.result.stdout as String).split('\n'))
            if (line.startsWith('{')) jsonDecode(line) as Map<String, dynamic>,
        ];
        final result = events.singleWhere(
          (event) => event['event'] == 'result',
        );
        expect(result['ok'], isTrue);
        expect(result['bridgeResponse'], '4');
        expect(result['liteRtLmRuntimeRequests'], [
          'https://cdn.jsdelivr.net/npm/@litert-lm/core@0.21.0/+esm',
        ]);
        final scripts = run.commands
            .where((command) => command['command'] == 'sync')
            .map((command) => command['body']['script'] as String)
            .join('\n');
        expect(
          scripts,
          contains(
            'prop === "sendMessageStream" || prop === "sendMessageStreaming"',
          ),
        );
        expect(scripts, contains('Reflect.apply(value, target, args)'));
        expect(scripts, contains('maxNumTokens: settings?.maxNumTokens'));
        expect(scripts, contains('modelCache: settings?.modelCache'));
        final commands = run.commands.map((c) => c['command']).toList();
        expect(commands.where((c) => c == 'url'), hasLength(2));
        expect(commands.where((c) => c == 'click'), hasLength(3));
        final typed = run.commands
            .where((c) => c['command'] == 'actions')
            .expand(
              (c) => (c['body']['actions'] as List).single['actions'] as List,
            )
            .where((a) => a['type'] == 'keyDown')
            .map((a) => a['value'])
            .join();
        expect(typed, '2+2?');
        expect(run.commands.last['method'], 'DELETE');
      });

      test(
        'Firefox starts geckodriver and injects scripts as page elements',
        () async {
          final run = await runSafari(
            visibility: 'visible',
            frames: 60,
            browser: 'firefox',
          );

          expect(run.result.exitCode, 0, reason: '${run.result.stderr}');
          final session = run.commands.firstWhere(
            (c) => c['command'] == 'session',
          );
          expect(session['body']['capabilities']['alwaysMatch'], {
            'browserName': 'firefox',
            'moz:firefoxOptions': {
              'binary': '/fake/Firefox.app/Contents/MacOS/firefox',
            },
          });
          final scripts = [
            for (final c in run.commands)
              if (c['command'] == 'sync') c['body'] as Map<String, dynamic>,
          ];
          final injections = scripts
              .where(
                (b) =>
                    (b['script'] as String).contains(
                      "createElement('script')",
                    ) &&
                    ((b['args'] as List).single as String).contains(
                      '__llamadartRealBridgePatchTimer',
                    ),
              )
              .toList();
          expect(injections, hasLength(2));
          for (final injection in injections) {
            expect(
              (injection['args'] as List).single,
              contains('__llamadartRealBridgePatchTimer'),
            );
          }
          expect(
            scripts.where(
              (b) => (b['script'] as String).contains(
                '__llamadartRealBridgePatchTimer',
              ),
            ),
            isEmpty,
            reason: 'the init script must not run in the driver sandbox',
          );
          expect(run.commands.last['method'], 'DELETE');
        },
      );

      test('Firefox reads page state through page-world evaluation', () async {
        final run = await runSafari(
          visibility: 'visible',
          frames: 60,
          browser: 'firefox',
        );

        expect(run.result.exitCode, 0, reason: '${run.result.stderr}');
        final sandboxed = [
          for (final c in run.commands)
            if (c['command'] == 'sync') (c['body'] as Map)['script'] as String,
        ];
        expect(
          sandboxed.where((s) => s.contains('liteRtLmResponse:')),
          isEmpty,
          reason: 'page objects must not be read in the driver sandbox',
        );
        expect(
          run.commands.where(
            (c) =>
                c['command'] == 'sync' &&
                ((c['body'] as Map)['args'] as List).any(
                  (a) => '$a'.contains('data-llamadart-eval-'),
                ),
          ),
          isNotEmpty,
        );
      });

      for (final browser in ['safari', 'firefox']) {
        test('$browser fails a CPU run that expected the GPU', () async {
          const gpuArguments = ['--expect-gpu-active', 'true'];
          final cpu = await runSafari(
            visibility: 'visible',
            frames: 60,
            browser: browser,
            extraArguments: gpuArguments,
            probe: {
              'available': true,
              'isGpuActive': false,
              'backendName': 'WASM',
            },
          );
          expect(cpu.result.exitCode, isNot(0));
          expect(cpu.result.stderr, contains('isGpuActive() was False'));
          expect(cpu.commands.last['method'], 'DELETE');

          final gpu = await runSafari(
            visibility: 'visible',
            frames: 60,
            browser: browser,
            extraArguments: gpuArguments,
            probe: {
              'available': true,
              'isGpuActive': true,
              'backendName': 'WebGPU',
            },
          );
          expect(gpu.result.exitCode, 0, reason: '${gpu.result.stderr}');
        });
      }

      test('Safari executes the init script directly', () async {
        final run = await runSafari(visibility: 'visible', frames: 60);

        final scripts = [
          for (final c in run.commands)
            if (c['command'] == 'sync') (c['body'] as Map)['script'] as String,
        ];
        expect(
          scripts.where((s) => s.contains('__llamadartRealBridgePatchTimer')),
          hasLength(2),
        );
        expect(
          scripts.where((s) => s.contains("createElement('script')")),
          isEmpty,
        );
      });

      for (final (name, visibility, frames) in [
        ('is hidden', 'hidden', 60),
        ('renders no frames', 'visible', 0),
      ]) {
        test('fails before loading when the page $name', () async {
          final run = await runSafari(visibility: visibility, frames: frames);

          expect(run.result.exitCode, isNot(0));
          expect(run.result.stderr, contains('Safari page is not visible'));
          expect(run.commands.where((c) => c['command'] == 'click'), isEmpty);
          expect(run.commands.last['method'], 'DELETE');
        });
      }

      test('stops the driver process on close', () async {
        await runSafari(visibility: 'visible', frames: 60);

        final pid = File(
          p.join(tempDir.path, 'safari_commands.jsonl.pid'),
        ).readAsStringSync();
        final probe = await Process.run('kill', ['-0', pid]);
        if (probe.exitCode == 0) {
          await Process.run('kill', ['-9', pid]);
        }
        expect(probe.exitCode, isNot(0), reason: 'driver $pid still running');
      });

      test('does not stall on a driver that fills its stderr', () async {
        final run = await runSafari(
          visibility: 'visible',
          frames: 60,
          stderrBytes: 1 << 20,
        );

        expect(run.result.exitCode, 0, reason: '${run.result.stderr}');
      });

      test('closes the stderr file when the driver cannot start', () async {
        final result = await runBoundedProcess('python3', [
          '-c',
          _safariStartFailureProbe,
          p.join(tempDir.path, 'missing'),
        ], timeout: _processTimeout);

        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect(result.stdout, contains('closed=True'));
      });

      test('shows driver stderr when it never answers', () async {
        final driver = File(p.join(tempDir.path, 'silent_safaridriver'))
          ..writeAsStringSync(
            '#!/usr/bin/env python3\n'
            'import sys, time\n'
            'sys.stderr.write("driver says no\\n"); sys.stderr.flush()\n'
            'time.sleep(30)\n',
          );
        await Process.run('chmod', ['+x', driver.path]);
        final result = await runBoundedProcess('python3', [
          '-c',
          _safariStartTimeoutProbe,
          driver.path,
        ], timeout: _processTimeout);

        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect(result.stdout, contains('did not start within'));
        expect(result.stdout, contains('driver says no'));
      });
    },
  );

  group(
    'LiteRT-LM chat run against a scripted page',
    // A test here runs up to three processes, so a stalled one reports through
    // _processTimeout instead of the default 30 s test timeout.
    timeout: Timeout(_processTimeout * 3),
    () {
      const moduleUrl =
          'https://cdn.jsdelivr.net/npm/@litert-lm/core@9.9.9/+esm';
      const wasmLoaderUrl =
          'https://cdn.jsdelivr.net/npm/@litert-lm/core@9.9.9/wasm/litertlm_wasm_internal.js';
      const wasmUrl =
          'https://cdn.jsdelivr.net/npm/@litert-lm/core@9.9.9/wasm/litertlm_wasm_internal.wasm';
      const modelUrl = 'http://127.0.0.1:1/model.litertlm';
      const createErrorStack =
          'RangeError: Maximum call stack size exceeded\n    at Proxy.<anonymous>';

      setUp(() async {
        await File(
          p.join(tempDir.path, 'playwright', 'sync_api.py'),
        ).writeAsString(_scriptedPlaywright);
      });

      Future<({ProcessResult result, Map<String, dynamic> capture})> runChat(
        String name, {
        required String body,
        required Map<String, Object?> pageState,
      }) async {
        final capturePath = p.join(tempDir.path, '$name.json');
        final result = await _runProcess(
          Platform.isWindows ? 'python' : 'python3',
          [
            _script,
            'http://127.0.0.1:1/',
            '--model-url',
            modelUrl,
            '--response-source',
            'litert',
            '--load-timeout-ms',
            '4000',
          ],
          environment: {
            'PYTHONPATH': tempDir.path,
            'LLAMADART_FAKE_PLAYWRIGHT_SCENARIO': jsonEncode({
              'capturePath': capturePath,
              'body': body,
              'pageState': pageState,
              'requests': [
                modelUrl,
                moduleUrl,
                wasmLoaderUrl,
                wasmUrl,
                moduleUrl,
              ],
            }),
          },
        );
        return (
          result: result,
          capture:
              jsonDecode(File(capturePath).readAsStringSync())
                  as Map<String, dynamic>,
        );
      }

      Future<({ProcessResult result, Map<String, dynamic> capture})>
      runFailedLoad() => runChat(
        'failed_load',
        body: 'Model failed to load\nRangeError\nRetry\nChange model',
        pageState: {'liteRtLmCreateErrorStack': createErrorStack},
      );

      Future<({ProcessResult result, Map<String, dynamic> capture})>
      runLoadedChat() => runChat(
        'loaded_chat',
        body: 'Model loaded successfully! Ready to chat.',
        pageState: {
          'liteRtLmResponse': '4',
          'liteRtLmError':
              'Error: Input token ids are too long. '
              'Exceeding the maximum number of tokens allowed: 4168 >= 1024',
        },
      );

      Future<({ProcessResult result, Map<String, dynamic> capture})>
      runPenaltyCheck(
        String name,
        List<String> flags, {
        required Object? capabilities,
        required Object? options,
        Object? completions,
        bool allowAnyResponse = true,
      }) async {
        final capturePath = p.join(tempDir.path, '$name.json');
        final result = await _runProcess(
          Platform.isWindows ? 'python' : 'python3',
          [
            _script,
            'http://127.0.0.1:1/',
            '--model-url',
            modelUrl,
            if (allowAnyResponse)
              '--allow-any-response'
            else ...[
              '--expect',
              'ok',
            ],
            '--load-timeout-ms',
            '4000',
            ...flags,
          ],
          environment: {
            'PYTHONPATH': tempDir.path,
            'LLAMADART_FAKE_PLAYWRIGHT_SCENARIO': jsonEncode({
              'capturePath': capturePath,
              'body': 'Model loaded successfully! Ready to chat.',
              'pageState': {
                'bridgeResponse': 'ok',
                'capabilities': capabilities,
                'options': options,
                'completions': completions,
              },
              'requests': [modelUrl],
            }),
          },
        );
        return (
          result: result,
          capture: File(capturePath).existsSync()
              ? jsonDecode(File(capturePath).readAsStringSync())
                    as Map<String, dynamic>
              : <String, dynamic>{},
        );
      }

      test(
        'lazy grammar smoke requires both probe and applied options',
        () async {
          const validOptions = {
            'hasGrammar': true,
            'grammarLazy': true,
            'grammarTriggerCount': 1,
          };
          final passed = await runPenaltyCheck(
            'lazy_valid',
            ['--expect-lazy-grammar'],
            capabilities: {'lazyGrammar': true},
            options: validOptions,
          );
          expect(passed.result.exitCode, 0, reason: '${passed.result.stderr}');
          for (final options in [
            {...validOptions, 'hasGrammar': false},
            {...validOptions, 'grammarLazy': false},
            {...validOptions, 'grammarTriggerCount': 0},
          ]) {
            final failed = await runPenaltyCheck(
              'lazy_missing_option',
              ['--expect-lazy-grammar'],
              capabilities: {'lazyGrammar': true},
              options: options,
            );
            expect(failed.result.exitCode, isNot(0));
            expect(
              failed.result.stderr,
              contains('lazy grammar with triggers'),
            );
          }
          final unsupported = await runPenaltyCheck(
            'lazy_false_probe',
            ['--expect-lazy-grammar'],
            capabilities: {'lazyGrammar': 'true'},
            options: validOptions,
          );
          expect(unsupported.result.exitCode, isNot(0));
          expect(
            unsupported.result.stderr,
            contains('did not report lazyGrammar'),
          );
        },
      );

      test(
        'eager grammar smoke requires a grammar with no lazy mode',
        () async {
          const validOptions = {
            'hasGrammar': true,
            'grammarLazy': false,
            'grammarTriggerCount': 0,
          };
          final passed = await runPenaltyCheck(
            'eager_valid',
            ['--expect-eager-grammar'],
            capabilities: const {},
            options: validOptions,
          );
          expect(passed.result.exitCode, 0, reason: '${passed.result.stderr}');
          for (final options in [
            {...validOptions, 'hasGrammar': false},
            {...validOptions, 'grammarLazy': true},
            {...validOptions, 'grammarTriggerCount': 1},
          ]) {
            final failed = await runPenaltyCheck(
              'eager_bad_option',
              ['--expect-eager-grammar'],
              capabilities: const {},
              options: options,
            );
            expect(failed.result.exitCode, isNot(0));
            expect(failed.result.stderr, contains('eager grammar with no'));
          }
        },
      );

      group('tool call checks', () {
        const toolFlags = [
          '--expect-tool-call',
          'getWeather',
          '--expect-tool-argument',
          'city=Paris',
          '--expect-tool-result',
          'thunderstorms',
        ];
        const call = {
          'prompt': 'What is the weather in Paris right now?',
          'response':
              '<tool_call>\n<function=getWeather>\n<parameter=city>\nParis\n'
              '</parameter>\n</function>\n</tool_call>',
        };
        const followUp = {
          'prompt':
              '<tool_response>{"condition":"thunderstorms"}</tool_response>',
          'response': 'It is 12 degrees.',
        };

        Future<({ProcessResult result, Map<String, dynamic> capture})> run(
          String name,
          List<String> flags,
          Object? completions,
        ) => runPenaltyCheck(
          name,
          flags,
          capabilities: null,
          options: {},
          completions: completions,
          allowAnyResponse: false,
        );

        test(
          'pass when the call, argument and result are all recorded',
          () async {
            final passed = await run('tool_ok', toolFlags, [call, followUp]);
            expect(
              passed.result.exitCode,
              0,
              reason: '${passed.result.stderr}',
            );
            final recorded = passed.capture['evaluateScripts'] as List;
            expect(
              recorded.join('\n'),
              contains('__llamadartRealBridgeCompletions'),
            );
          },
        );

        for (final scenario in <(String, List<Object?>, String)>[
          ('no completion', [], 'No completion called getWeather'),
          (
            'a prose answer',
            [
              {'prompt': 'p', 'response': 'It is sunny in Paris.'},
              followUp,
            ],
            'No completion called getWeather',
          ),
          (
            'the wrong argument',
            [
              {
                ...call,
                'response': '<function=getWeather><parameter=city>Rome',
              },
              followUp,
            ],
            'city=Paris',
          ),
          (
            'the value under another key',
            [
              {
                ...call,
                'response': '<function=getWeather><parameter=town>Paris',
              },
              followUp,
            ],
            'city=Paris',
          ),
          (
            'a result that never reached the model',
            [
              call,
              {'prompt': 'no result here', 'response': 'x'},
            ],
            'thunderstorms',
          ),
          (
            'a result only the call completion carries',
            [
              {...call, 'prompt': 'thunderstorms'},
            ],
            'thunderstorms',
          ),
        ]) {
          test('fail on ${scenario.$1}', () async {
            final failed = await run('tool_fail', toolFlags, scenario.$2);
            expect(
              failed.result.exitCode,
              1,
              reason: '${failed.result.stderr}',
            );
            expect(failed.result.stderr, contains(scenario.$3));
          });
        }

        test('fail when the page records no completions', () async {
          final failed = await run('tool_missing', toolFlags, null);
          expect(failed.result.exitCode, 1, reason: '${failed.result.stderr}');
          expect(failed.result.stderr, contains('No completion called'));
        });

        test('conflict with --allow-any-response and need a call', () async {
          for (final flags in [
            const ['--expect-tool-call', 'getWeather', '--allow-any-response'],
            const ['--expect-tool-argument', 'city=Paris'],
            const ['--expect-tool-result', 'thunderstorms'],
          ]) {
            final failed = await run('tool_conflict', flags, [call, followUp]);
            expect(failed.result.exitCode, 2, reason: '$flags');
          }
        });
      });

      group('penaltyPromptTokens checks', () {
        const probe = '--expect-penalty-prompt-tokens-probe';
        const option = '--expect-penalty-prompt-tokens-option';

        test('the probe flag passes when the probe reports true', () async {
          final run = await runPenaltyCheck(
            'probe_pass',
            [probe],
            capabilities: {'penaltyPromptTokens': true},
            options: {},
          );
          expect(run.result.exitCode, 0, reason: '${run.result.stderr}');
        });

        for (final capabilities in <Object?>[
          {'penaltyPromptTokens': false},
          <String, Object?>{},
          null,
        ]) {
          test('the probe flag fails on $capabilities', () async {
            final run = await runPenaltyCheck(
              'probe_fail',
              [probe],
              capabilities: capabilities,
              options: {},
            );
            expect(run.result.exitCode, isNot(0));
            expect(
              run.result.stderr,
              contains('did not report penaltyPromptTokens: true'),
            );
          });
        }

        test('the absent option passes and fails', () async {
          final pass = await runPenaltyCheck(
            'absent_pass',
            [option, 'absent'],
            capabilities: null,
            options: {'penaltyPromptTokens': '<absent>'},
          );
          expect(pass.result.exitCode, 0, reason: '${pass.result.stderr}');

          final fail = await runPenaltyCheck(
            'absent_fail',
            [option, 'absent'],
            capabilities: null,
            options: {'penaltyPromptTokens': false},
          );
          expect(fail.result.exitCode, isNot(0));
          expect(
            fail.result.stderr,
            contains('Completion call carried penaltyPromptTokens'),
          );
        });

        test('the false option passes and fails', () async {
          final pass = await runPenaltyCheck(
            'false_pass',
            [option, 'false'],
            capabilities: null,
            options: {'penaltyPromptTokens': false},
          );
          expect(pass.result.exitCode, 0, reason: '${pass.result.stderr}');

          for (final carried in <Object?>['<absent>', true]) {
            final fail = await runPenaltyCheck(
              'false_fail',
              [option, 'false'],
              capabilities: null,
              options: {'penaltyPromptTokens': carried},
            );
            expect(fail.result.exitCode, isNot(0), reason: '$carried');
          }
        });

        test('the init script records the option and the probe', () async {
          final initScript =
              (await runPenaltyCheck(
                    'init',
                    const [],
                    capabilities: null,
                    options: {},
                  )).capture['initScript']
                  as String;
          expect(initScript, contains("'penaltyPromptTokens' in options"));
          expect(initScript, contains('getCompletionCapabilities'));
          expect(initScript, contains("'<absent>'"));
        });

        test(
          'the patched bridge records the option, its absence and the probe',
          testOn: '!windows',
          () async {
            final initScript =
                (await runPenaltyCheck(
                      'node_init',
                      const [],
                      capabilities: null,
                      options: {},
                    )).capture['initScript']
                    as String;
            final scriptFile = File(p.join(tempDir.path, 'init.js'))
              ..writeAsStringSync(initScript);
            final harness = File(p.join(tempDir.path, 'penalty_harness.mjs'))
              ..writeAsStringSync(r"""
import fs from 'node:fs';
globalThis.window = globalThis;
globalThis.localStorage = { setItem() {}, removeItem() {} };
class LlamaWebGpuBridge {
  async createCompletion() { return 'ok'; }
  getCompletionCapabilities() {
    return Promise.resolve({ penaltyPromptTokens: true });
  }
}
globalThis.LlamaWebGpuBridge = LlamaWebGpuBridge;
(0, eval)(fs.readFileSync(process.argv[2], 'utf8'));
await new Promise(resolve => setTimeout(resolve, 100));
const bridge = new LlamaWebGpuBridge();
await bridge.createCompletion('p', { penalty: 1.1 });
const absent = window.__llamadartRealBridgeLastOptions.penaltyPromptTokens;
await bridge.createCompletion('p', { penaltyPromptTokens: false });
const falseValue = window.__llamadartRealBridgeLastOptions.penaltyPromptTokens;
await bridge.createCompletion('p', { penaltyPromptTokens: true });
const trueValue = window.__llamadartRealBridgeLastOptions.penaltyPromptTokens;
await bridge.getCompletionCapabilities();
await new Promise(resolve => setTimeout(resolve, 20));
console.log(JSON.stringify({
  absent, falseValue, trueValue,
  capabilities: window.__llamadartRealBridgeCompletionCapabilities,
}));
process.exit(0);
""");
            final node = await _runProcess('node', [
              harness.path,
              scriptFile.path,
            ]);

            expect(node.exitCode, 0, reason: '${node.stderr}');
            expect(jsonDecode((node.stdout as String).trim()), {
              'absent': '<absent>',
              'falseValue': false,
              'trueValue': true,
              'capabilities': {'penaltyPromptTokens': true},
            });
          },
        );

        test(
          'the patched bridge records each prompt, response and failure',
          testOn: '!windows',
          () async {
            final initScript =
                (await runPenaltyCheck(
                      'node_completions',
                      const [],
                      capabilities: null,
                      options: {},
                    )).capture['initScript']
                    as String;
            final scriptFile = File(p.join(tempDir.path, 'completions.js'))
              ..writeAsStringSync(initScript);
            final harness = File(p.join(tempDir.path, 'completions.mjs'))
              ..writeAsStringSync(r"""
import fs from 'node:fs';
globalThis.window = globalThis;
globalThis.localStorage = { setItem() {}, removeItem() {} };
class LlamaWebGpuBridge {
  async createCompletion(prompt) {
    if (prompt === 'bad') throw new Error('boom');
    return `reply to ${prompt}`;
  }
}
globalThis.LlamaWebGpuBridge = LlamaWebGpuBridge;
(0, eval)(fs.readFileSync(process.argv[2], 'utf8'));
await new Promise(resolve => setTimeout(resolve, 100));
const bridge = new LlamaWebGpuBridge();
await bridge.createCompletion('first');
await bridge.createCompletion('bad').catch(() => {});
console.log(JSON.stringify(window.__llamadartRealBridgeCompletions));
process.exit(0);
""");
            final node = await _runProcess('node', [
              harness.path,
              scriptFile.path,
            ]);

            expect(node.exitCode, 0, reason: '${node.stderr}');
            expect(jsonDecode((node.stdout as String).trim()), [
              {'prompt': 'first', 'response': 'reply to first', 'error': null},
              {'prompt': 'bad', 'response': null, 'error': 'Error: boom'},
            ]);
          },
        );

        test('--tools seeds the tools setting and a declaration', () async {
          const emptyDeclarations = r'"flutter.tool_declarations": "\"[]\""';
          final off =
              (await runPenaltyCheck(
                    'tools_off',
                    const [],
                    capabilities: null,
                    options: {},
                  )).capture['initScript']
                  as String;
          expect(off, contains('"flutter.tools_enabled": "false"'));
          expect(off, contains(emptyDeclarations));

          final on =
              (await runPenaltyCheck(
                    'tools_on',
                    const ['--tools'],
                    capabilities: null,
                    options: {},
                  )).capture['initScript']
                  as String;
          expect(on, contains('"flutter.tools_enabled": "true"'));
          expect(on, contains(r'getWeather'));
          expect(on, isNot(contains(emptyDeclarations)));
        });
      });

      List<Map<String, dynamic>> events(ProcessResult result) => [
        for (final line in const LineSplitter().convert(
          result.stdout as String,
        ))
          jsonDecode(line) as Map<String, dynamic>,
      ];

      test(
        'a failed model load ends the run with the page error state',
        () async {
          final run = await runFailedLoad();

          expect(run.result.exitCode, 1);
          expect(
            run.result.stderr,
            allOf(
              contains('App entered error state while waiting for model load'),
              contains(jsonEncode(createErrorStack)),
              isNot(contains('Timed out waiting for model load')),
            ),
          );
        },
      );

      test('the smoke ignores the load-probe error and names the LiteRT-LM '
          'runtime files requested', () async {
        final run = await runLoadedChat();

        expect(run.result.exitCode, 0, reason: '${run.result.stderr}');
        final emitted = events(run.result);
        expect(
          [
            for (final event in emitted)
              if (event['event'] == 'litert_lm_runtime_request') event['url'],
          ],
          [moduleUrl, wasmLoaderUrl, wasmUrl],
        );
        final result = emitted.singleWhere(
          (event) => event['event'] == 'result',
        );
        expect(result['liteRtLmRuntimeRequests'], [
          moduleUrl,
          wasmLoaderUrl,
          wasmUrl,
        ]);
      });

      test('the init script wraps Engine.create once and leaves '
          'window.LiteRtLmEngine alone', () async {
        final initScript =
            (await runLoadedChat()).capture['initScript'] as String;

        expect('new Proxy(mod.Engine'.allMatches(initScript), hasLength(1));
        expect(initScript.contains('LiteRtLmEngine'), isFalse);
        expect(initScript.contains('.create ='), isFalse);
      });

      // The page scripts target a browser, so node on Linux and macOS covers
      // them. The first `node` start of a GitHub Windows job takes 3-42 s
      // (later ones under 1 s) and has stalled past two minutes.
      const nodeTestOn = '!windows';

      Future<Map<String, dynamic>> runPageScripts() async {
        await runFailedLoad();
        await runLoadedChat();
        final harness = File(p.join(tempDir.path, 'page_script_harness.mjs'))
          ..writeAsStringSync(_pageScriptHarness);
        final node = await _runProcess('node', [
          harness.path,
          p.join(tempDir.path, 'failed_load.json'),
          p.join(tempDir.path, 'loaded_chat.json'),
          tempDir.path,
        ]);

        expect(node.exitCode, 0, reason: '${node.stderr}');
        return jsonDecode((node.stdout as String).trim())
            as Map<String, dynamic>;
      }

      // Issue 970: a second wrapper assigned through the module's Proxy made
      // Engine.create call itself until the stack overflowed.
      test(
        'wrapped Engine.create reaches the runtime once per call',
        testOn: nodeTestOn,
        () async {
          final report = await runPageScripts();

          expect(report['createError'], isNull);
          expect(report['runtimeCreateReplaced'], isFalse);
          expect(report['runtimeCreateCalls'], 2);
          expect(report['settingsModel'], 'ok');
          expect(report['prompt'], '2+2?');
          expect(report['response'], '4');
          expect(
            (report['resultGlobals']
                as Map<String, dynamic>)['liteRtLmOriginalModuleUrl'],
            report['runtimeUrl'],
          );
        },
      );

      test(
        'a rejected Engine.create leaves its stack for the load-failure '
        'report',
        testOn: nodeTestOn,
        () async {
          final report = await runPageScripts();

          expect(
            report['brokenCreateError'],
            'Error: fake engine create failed',
          );
          final state =
              (report['loadFailureStates'] as List<dynamic>).single
                  as Map<String, dynamic>;
          expect(state['liteRtLmError'], 'Error: fake engine create failed');
          expect(
            state['liteRtLmCreateErrorStack'],
            allOf(
              startsWith('Error: fake engine create failed\n'),
              contains('fake_litert_lm.mjs'),
            ),
          );
        },
      );
    },
  );

  group('speech runtime checks against a scripted page', () {
    const reference =
        'And so my fellow Americans ask not what your country can do for you '
        'ask what you can do for your country';
    const transcript =
        'And so, my fellow Americans, ask not what your country can do for '
        'you; ask what you can do for your country.';

    setUp(() async {
      await File(
        p.join(tempDir.path, 'playwright', 'sync_api.py'),
      ).writeAsString(_scriptedPlaywright);
    });

    Future<({ProcessResult result, Map<String, dynamic> capture})> run(
      String name,
      List<String> flags, {
      String clipboard = transcript,
      String? microphoneClipboard,
      Object? runtimeProbe,
    }) async {
      final audio = File(p.join(tempDir.path, '$name.wav'))
        ..writeAsBytesSync(silentWav());
      final capturePath = p.join(tempDir.path, '$name.json');
      final result = await _runProcess(
        Platform.isWindows ? 'python' : 'python3',
        [
          _script,
          'http://127.0.0.1:1/',
          '--model-url',
          'http://127.0.0.1:1/model.gguf',
          '--mmproj-url',
          'http://127.0.0.1:1/mmproj.gguf',
          '--speech-audio-path',
          audio.path,
          '--load-timeout-ms',
          '4000',
          '--response-timeout-ms',
          '4000',
          ...flags,
        ],
        environment: {
          'PYTHONPATH': tempDir.path,
          'LLAMADART_FAKE_PLAYWRIGHT_SCENARIO': jsonEncode({
            'capturePath': capturePath,
            'body': 'Model loaded successfully! Ready to chat.',
            'pageState': {'bridgeResponse': transcript},
            'scriptResults': {
              'readText': {
                'sequence': [clipboard, microphoneClipboard ?? clipboard],
              },
              'getModelMetadata': ?runtimeProbe,
            },
            'requests': <String>[],
          }),
        },
      );
      return (
        result: result,
        capture: File(capturePath).existsSync()
            ? jsonDecode(File(capturePath).readAsStringSync())
                  as Map<String, dynamic>
            : <String, dynamic>{},
      );
    }

    Map<String, Object?> probe({
      bool isGpuActive = false,
      String variant = 'wasm32',
    }) => {
      'available': true,
      'isGpuActive': isGpuActive,
      'backendName': isGpuActive ? 'WebGPU, CPU' : 'CPU',
      'metadata': {
        'llamadart.webgpu.core_variant': variant,
        'llamadart.webgpu.n_gpu_layers': '99',
      },
    };

    List<String> micFlags(double maxWer) => [
      '--speech-microphone',
      '--expect',
      reference,
      '--microphone-max-wer',
      '$maxWer',
    ];

    test('accepts a transcript that differs only in punctuation', () async {
      final passed = await run('mic_punctuation', micFlags(0));

      expect(passed.result.exitCode, 0, reason: '${passed.result.stderr}');
    });

    test('rejects a truncated microphone transcript', () async {
      final failed = await run(
        'mic_truncated',
        micFlags(0.1),
        microphoneClipboard: 'And so, my fellow Americans, ask.',
      );

      expect(failed.result.exitCode, isNot(0));
      expect(failed.result.stderr, contains('word error rate'));
    });

    test('scores the microphone against its own reference', () async {
      final passed = await run('mic_reference', [
        '--speech-microphone',
        '--expect',
        'ask not what your country',
        '--microphone-reference',
        reference,
        '--microphone-max-wer',
        '0',
      ]);

      expect(passed.result.exitCode, 0, reason: '${passed.result.stderr}');
    });

    test('keeps requiring --expect without a WER threshold', () async {
      final failed = await run('mic_substring', [
        '--speech-microphone',
        '--expect',
        reference,
      ], microphoneClipboard: 'And so, my fellow Americans, ask.');

      expect(failed.result.exitCode, isNot(0));
      expect(
        failed.result.stderr,
        contains('Copied microphone transcript did not contain expected text'),
      );
    });

    test('the threshold separates two wrong words from three', () async {
      // 21 reference words: 2 errors is 0.095, 3 errors is 0.143.
      const twoWrong =
          'And so my fellow Americans ask not what your country can do for '
          'you ask what you can do for my house';
      const threeWrong =
          'And so my fellow Americans ask not what your country can do for '
          'you ask what you can pay for my house';
      final passed = await run(
        'wer_two',
        micFlags(0.1),
        microphoneClipboard: twoWrong,
      );
      expect(passed.result.exitCode, 0, reason: '${passed.result.stderr}');

      final failed = await run(
        'wer_three',
        micFlags(0.1),
        microphoneClipboard: threeWrong,
      );
      expect(failed.result.exitCode, isNot(0));
      expect(failed.result.stderr, contains('word error rate'));
    });

    for (final emptyReference in ['', ' ', '...']) {
      test(
        'rejects the empty microphone reference "$emptyReference"',
        () async {
          final result = await run('empty_ref', [
            '--speech-microphone',
            '--expect',
            reference,
            '--microphone-reference',
            emptyReference,
            '--microphone-max-wer',
            '0.1',
          ]);

          expect(result.result.exitCode, 2);
          expect(result.result.stderr, contains('at least one word'));
        },
      );
    }

    test(
      'the runtime probe gives up on a bridge that never answers',
      testOn: '!windows',
      () async {
        final passed = await run('probe_timeout', const [
          '--expect',
          'fellow Americans',
        ]);
        final probe = (passed.capture['evaluateScripts'] as List<dynamic>)
            .cast<String>()
            .singleWhere((script) => script.contains('getModelMetadata'));
        final limit = RegExp(
          r'setTimeout\([^;]*?,\s*(\d+)\)',
        ).firstMatch(probe)?.group(1);
        expect(limit, isNotNull, reason: 'the probe must set a timeout');
        expect(int.parse(limit!), lessThanOrEqualTo(60000));

        // Runs the recorded script against a bridge whose metadata call never
        // settles, with the real limit shortened so the test stays fast.
        final harness = File(p.join(tempDir.path, 'probe_harness.mjs'))
          ..writeAsStringSync(r"""
import { readFileSync } from 'node:fs';
const [path, limit] = process.argv.slice(2);
const source = readFileSync(path, 'utf8').replace(limit, '200');
globalThis.window = globalThis;
window.__llamadartRealBridge = {
  getModelMetadata: () => new Promise(() => {}),
  isGpuActive: () => true,
  getBackendName: () => 'WebGPU',
};
const hung = Symbol('hung');
const result = await Promise.race([
  (0, eval)(`(${source})`)(),
  new Promise((resolve) => setTimeout(() => resolve(hung), 5000)),
]);
console.log(JSON.stringify(result === hung ? 'hung' : result));
process.exit(0);
""");
        final script = File(p.join(tempDir.path, 'probe_script.js'))
          ..writeAsStringSync(probe);
        final node = await _runProcess('node', [
          harness.path,
          script.path,
          limit,
        ]);

        expect(node.exitCode, 0, reason: '${node.stderr}');
        expect(jsonDecode((node.stdout as String).trim()), {
          'available': false,
          'error': 'probe timed out',
        });
      },
    );

    test('no longer accepts any microphone response', () async {
      final result = await run('mic_allow_any', [
        '--speech-microphone',
        '--expect',
        reference,
        '--microphone-allow-any-response',
      ]);

      expect(result.result.exitCode, 2);
      expect(result.result.stderr, contains('unrecognized arguments'));
    });

    test('rejects a WER threshold without the microphone', () async {
      final result = await run('wer_without_mic', [
        '--expect',
        reference,
        '--microphone-max-wer',
        '0.1',
      ]);

      expect(result.result.exitCode, 2);
      expect(
        result.result.stderr,
        contains('--microphone-max-wer requires --speech-microphone'),
      );
    });

    test('plays the fake microphone clip once', () async {
      final passed = await run('mic_noloop', micFlags(0));

      final args = (passed.capture['launchArgs'] as List<dynamic>)
          .cast<String>();
      expect(
        args.where((a) => a.startsWith('--use-file-for-fake-audio-capture=')),
        everyElement(endsWith('.wav%noloop')),
      );
      expect(
        args.where((a) => a.startsWith('--use-file-for-fake-audio-capture=')),
        isNotEmpty,
      );
    });

    test('captures the bridge for the runtime probe', () async {
      final passed = await run('probe_hook', const [
        '--expect',
        'fellow Americans',
      ]);

      expect(
        passed.capture['initScript'],
        contains('window.__llamadartRealBridge = this;'),
      );
    });

    group('runtime expectations', () {
      test('require the GPU state the bridge reports', () async {
        final active = await run(
          'gpu_active',
          const ['--expect', 'fellow Americans', '--expect-gpu-active', 'true'],
          clipboard: 'fellow Americans',
          runtimeProbe: probe(isGpuActive: true),
        );
        expect(active.result.exitCode, 0, reason: '${active.result.stderr}');
        expect(active.result.stdout, contains('"runtimeProbe"'));

        final inactive = await run(
          'gpu_inactive',
          const ['--expect', 'fellow Americans', '--expect-gpu-active', 'true'],
          clipboard: 'fellow Americans',
          runtimeProbe: probe(),
        );
        expect(inactive.result.exitCode, isNot(0));
        expect(inactive.result.stderr, contains('isGpuActive() was False'));

        final cpuOnly = await run(
          'gpu_false',
          const [
            '--expect',
            'fellow Americans',
            '--expect-gpu-active',
            'false',
          ],
          clipboard: 'fellow Americans',
          runtimeProbe: probe(),
        );
        expect(cpuOnly.result.exitCode, 0, reason: '${cpuOnly.result.stderr}');
      });

      test('require the core variant in the model metadata', () async {
        final matching = await run(
          'variant_match',
          const [
            '--expect',
            'fellow Americans',
            '--expect-core-variant',
            'wasm64',
          ],
          clipboard: 'fellow Americans',
          runtimeProbe: probe(variant: 'wasm64'),
        );
        expect(
          matching.result.exitCode,
          0,
          reason: '${matching.result.stderr}',
        );

        final fallback = await run(
          'variant_fallback',
          const [
            '--expect',
            'fellow Americans',
            '--expect-core-variant',
            'wasm64',
          ],
          clipboard: 'fellow Americans',
          runtimeProbe: probe(),
        );
        expect(fallback.result.exitCode, isNot(0));
        expect(
          fallback.result.stderr,
          contains("core_variant was 'wasm32', expected 'wasm64'"),
        );
      });

      test('fail when the bridge was never captured', () async {
        final missing = await run(
          'probe_missing',
          const ['--expect', 'fellow Americans', '--expect-gpu-active', 'true'],
          clipboard: 'fellow Americans',
          runtimeProbe: {'available': false},
        );

        expect(missing.result.exitCode, isNot(0));
        expect(
          missing.result.stderr,
          contains('runtime probe was unavailable'),
        );
      });
    });
  });
}
