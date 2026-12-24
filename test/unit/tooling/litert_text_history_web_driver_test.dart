@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../../../tool/testing/litert_text_history_web_e2e.dart';
import 'support/bounded_process.dart';

void main() {
  late File model;
  setUp(() async {
    final directory = await Directory.systemTemp.createTemp(
      'litert-web-driver-',
    );
    addTearDown(() => directory.delete(recursive: true));
    model = await File.fromUri(
      directory.uri.resolve('fixture.litertlm'),
    ).writeAsString('0123456789');
  });

  test(
    'Web history driver serves model input and propagates child status',
    () async {
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      late Map<String, dynamic> manifest;
      final result = await runLiteRtWebSuite(
        model: model,
        backend: 'gpu',
        browser: 'chrome',
        suite: 'text-history',
        expectUnsupported: 'reviewed refusal',
        port: 0,
        report: (line) {
          expect(line, startsWith('LITERT_TEXT_HISTORY_INPUT '));
          manifest =
              jsonDecode(line.substring(line.indexOf(' ') + 1))
                  as Map<String, dynamic>;
        },
        runChild: (arguments) async {
          expect(arguments, [
            'test',
            '-p',
            'chrome-webgpu',
            '--run-skipped',
            '-t',
            'local-only',
            'test/e2e/backends/litert_lm_text_history_web_e2e_test.dart',
          ]);
          final url = Uri.parse(manifest['model'] as String);
          Future<HttpClientResponse> get(Uri target, [String? range]) async {
            final request = await client.getUrl(target);
            if (range != null) request.headers.set('Range', range);
            return request.close();
          }

          final manifestResponse = await get(
            url.replace(path: '/manifest.json'),
          );
          expect(manifestResponse.statusCode, 200);
          final body = await utf8.decoder.bind(manifestResponse).join();
          expect(jsonDecode(body), manifest);
          expect(manifest, {
            'model': url.toString(),
            'sha256': sha256.convert(utf8.encode('0123456789')).toString(),
            'bytes': 10,
            'backend': 'gpu',
            'expectUnsupported': 'reviewed refusal',
          });
          final modelResponse = await get(
            url.replace(query: 'cache=1'),
            'bytes=2-4',
          );
          expect(modelResponse.statusCode, 206);
          expect(modelResponse.headers.value('Content-Range'), 'bytes 2-4/10');
          expect(
            modelResponse.headers.value('Access-Control-Allow-Origin'),
            '*',
          );
          expect(
            modelResponse.headers.value('Cross-Origin-Embedder-Policy'),
            'credentialless',
          );
          expect(await utf8.decoder.bind(modelResponse).join(), '234');
          final missing = await get(url.replace(path: '/missing'));
          expect(missing.statusCode, 404);
          await missing.drain<void>();
          return 37;
        },
      );
      expect(result, 37);
    },
  );

  test('media driver serves the WAV and both encoded siblings', () async {
    final base = '${model.parent.path}/speech';
    for (final format in ['wav', 'mp3', 'flac']) {
      await File('$base.$format').writeAsString(format);
    }
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    late Map<String, dynamic> manifest;
    expect(
      await runLiteRtWebSuite(
        model: model,
        backend: 'gpu',
        browser: 'chrome',
        suite: 'media',
        audioPath: '$base.wav',
        port: 0,
        report: (line) {
          manifest =
              jsonDecode(line.substring(line.indexOf(' ') + 1))
                  as Map<String, dynamic>;
        },
        runChild: (_) async {
          final audio = manifest['audio'] as Map<String, dynamic>;
          expect(audio.keys, ['wav', 'mp3', 'flac']);
          for (final entry in audio.entries) {
            final request = await client.getUrl(
              Uri.parse(entry.value as String),
            );
            final response = await request.close();
            expect(response.statusCode, 200);
            expect(await utf8.decoder.bind(response).join(), entry.key);
          }
          return 0;
        },
      ),
      0,
    );
  });

  for (final (suite, browser, platform, file, marker) in [
    (
      'text-history',
      'safari',
      'safari',
      'text_history',
      'LITERT_TEXT_HISTORY_INPUT',
    ),
    (
      'tool-calling',
      'chrome',
      'chrome-webgpu',
      'tool_calling',
      'LITERT_TOOLS_INPUT',
    ),
    (
      'thinking',
      'chrome',
      'chrome-webgpu',
      'thinking',
      'LITERT_THINKING_INPUT',
    ),
    (
      'truncation',
      'chrome',
      'chrome-webgpu',
      'truncation',
      'LITERT_TRUNCATION_INPUT',
    ),
    (
      'speculative',
      'safari',
      'chrome-webgpu-headed',
      'speculative',
      'LITERT_SPECULATIVE_INPUT',
    ),
    ('media', 'chrome', 'chrome-webgpu-headed', 'media', 'LITERT_MEDIA_INPUT'),
  ]) {
    test('Web LiteRT driver routes $suite via $platform', () async {
      String? reported;
      expect(
        await runLiteRtWebSuite(
          model: model,
          backend: suite == 'media' ? 'gpu' : 'cpu',
          browser: browser,
          suite: suite,
          port: 0,
          report: (line) => reported = line,
          runChild: (arguments) async {
            expect(arguments, [
              'test',
              '-p',
              platform,
              if (suite == 'thinking' || suite == 'media') ...[
                '-r',
                'expanded',
              ],
              '--run-skipped',
              '-t',
              'local-only',
              'test/e2e/backends/litert_lm_${file}_web_e2e_test.dart',
            ]);
            expect(reported, startsWith('$marker '));
            expect(reported, isNot(contains('expectUnsupported')));
            return 0;
          },
        ),
        0,
      );
    });
  }

  test('CLI rejects a mistyped browser before accessing the model', () async {
    final result = await runBoundedProcess(Platform.resolvedExecutable, [
      'tool/testing/litert_text_history_web_e2e.dart',
      '--model-path',
      model.path,
      '--browser',
      'unknown',
    ], timeout: const Duration(seconds: 30));
    expect(result.exitCode, 2);
    expect(result.stdout, isEmpty);
    expect(
      result.stderr,
      contains("argument --browser: invalid choice: 'unknown'"),
    );
  });
}
