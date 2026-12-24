import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/core/decision/python_json.dart';

import 'serve_static_with_headers.dart';

const _usage = '''
usage: litert_text_history_web_e2e.dart [-h] --model-path MODEL_PATH
                                        [--backend {cpu,gpu}]
                                        [--browser {chrome,safari}]
                                        [--suite {media,speculative,text-history,thinking,tool-calling,truncation}]
                                        [--audio-path WAV_PATH]
                                        [--expect-unsupported EXPECT_UNSUPPORTED]''';

const _suites = {
  'media': ('media', 'LITERT_MEDIA_INPUT'),
  'text-history': ('text_history', 'LITERT_TEXT_HISTORY_INPUT'),
  'thinking': ('thinking', 'LITERT_THINKING_INPUT'),
  'tool-calling': ('tool_calling', 'LITERT_TOOLS_INPUT'),
  'truncation': ('truncation', 'LITERT_TRUNCATION_INPUT'),
  'speculative': ('speculative', 'LITERT_SPECULATIVE_INPUT'),
};

Future<void> main(List<String> args) async {
  final options = readWebOptions(
    args,
    'litert_text_history_web_e2e.dart',
    _usage,
    '''
Run a local-only LiteRT Web suite against matching published-runtime controls.

options:
  -h, --help            show this help message and exit
  --model-path MODEL_PATH
  --backend {cpu,gpu}
  --browser {chrome,safari}
  --suite {media,speculative,text-history,thinking,tool-calling,truncation}
  --audio-path WAV_PATH  For media, WAV with matching .mp3 and .flac siblings
  --expect-unsupported EXPECT_UNSUPPORTED''',
    names: [
      'model-path',
      'backend',
      'browser',
      'suite',
      'audio-path',
      'expect-unsupported',
    ],
    required: ['model-path'],
    choices: {
      'backend': ['cpu', 'gpu'],
      'browser': ['chrome', 'safari'],
      'suite': _suites.keys.toList()..sort(),
    },
  );
  if (options == null) return;
  try {
    final audioPath = options['audio-path'];
    if (audioPath != null &&
        (options['suite'] != 'media' ||
            !audioPath.endsWith('.wav') ||
            options['expect-unsupported'] != null)) {
      stderr.writeln(
        '--audio-path requires a .wav file and --suite media without --expect-unsupported.',
      );
      exitCode = 64;
      return;
    }
    exitCode = await runLiteRtWebSuite(
      model: File(options['model-path']!),
      backend: options['backend'] ?? 'cpu',
      browser: options['browser'] ?? 'chrome',
      suite: options['suite'] ?? 'text-history',
      audioPath: audioPath,
      expectUnsupported: options['expect-unsupported'],
      report: stdout.writeln,
      runChild: (arguments) async {
        await stdout.flush();
        final child = await Process.start(
          'dart',
          arguments,
          mode: ProcessStartMode.inheritStdio,
        );
        final code = await child.exitCode;
        return code < 0 ? code & 0xff : code;
      },
    );
  } on FileSystemException catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  } on SocketException catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  } on ProcessException catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  }
}

/// Serves one exact model to the local browser test and returns its exit code.
Future<int> runLiteRtWebSuite({
  required File model,
  required String backend,
  required String browser,
  required String suite,
  String? audioPath,
  String? expectUnsupported,
  int port = 5198,
  required void Function(String) report,
  required Future<int> Function(List<String>) runChild,
}) async {
  model = File(await model.resolveSymbolicLinks());
  final digest = await sha256.bind(model.openRead()).first;
  final size = await model.length();
  final audio = <String, File>{};
  if (audioPath != null) {
    final stem = audioPath.substring(0, audioPath.length - '.wav'.length);
    for (final format in ['wav', 'mp3', 'flac']) {
      audio[format] = File(await File('$stem.$format').resolveSymbolicLinks());
    }
  }
  final audioRoutes = {
    for (final entry in audio.entries) '/audio.${entry.key}': entry.value,
  };
  late final String manifest;
  final server = await bindCoiServer(
    port: port,
    corsOrigin: '*',
    handler: (request) async {
      if (request.method == 'GET' &&
          request.uri.toString() == '/manifest.json') {
        await sendWebBytes(request, utf8.encode(manifest), 'application/json');
      } else if (request.uri.path == '/model.litertlm') {
        await serveStaticFile(request, model);
      } else if (audioRoutes[request.uri.path] case final fixture?) {
        await serveStaticFile(request, fixture);
      } else {
        await sendWebError(request, 404, 'Not Found');
      }
    },
  );
  try {
    manifest = pythonJsonDumps({
      'model': 'http://127.0.0.1:${server.port}/model.litertlm',
      'sha256': digest.toString(),
      'bytes': size,
      'backend': backend,
      'expectUnsupported': ?expectUnsupported,
      if (audio.isNotEmpty)
        'audio': {
          for (final format in audio.keys)
            format: 'http://127.0.0.1:${server.port}/audio.$format',
        },
    }, ensureAscii: true);
    final (file, marker) = _suites[suite]!;
    final platform = suite == 'speculative' || suite == 'media'
        ? 'chrome-webgpu-headed'
        : browser == 'safari'
        ? 'safari'
        : 'chrome-webgpu';
    report('$marker $manifest');
    return await runChild([
      'test',
      '-p',
      platform,
      if (suite == 'thinking' || suite == 'media') ...['-r', 'expanded'],
      '--run-skipped',
      '-t',
      'local-only',
      'test/e2e/backends/litert_lm_${file}_web_e2e_test.dart',
    ]);
  } finally {
    await server.close(force: true);
  }
}
