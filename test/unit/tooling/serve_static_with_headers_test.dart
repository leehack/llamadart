@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../../tool/testing/serve_static_with_headers.dart';
import 'support/bounded_process.dart';

void main() {
  test(
    'cross-origin model range has CORS and app matches HF isolation',
    () async {
      final directory = await Directory.systemTemp.createTemp('coi-static-');
      addTearDown(() => directory.delete(recursive: true));
      File.fromUri(
        directory.uri.resolve('model.gguf'),
      ).writeAsStringSync('0123456789');
      final server = await bindCoiServer(
        port: 0,
        coep: 'require-corp',
        corsOrigin: 'http://127.0.0.1:7358',
        handler: (request) => serveDirectory(request, directory),
      );
      addTearDown(() => server.close(force: true));
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final url = Uri.parse('http://127.0.0.1:${server.port}/model.gguf');
      for (final (method, range, status, body, contentRange) in [
        ('GET', null, 200, '0123456789', null),
        ('GET', 'bytes=2-4', 206, '234', 'bytes 2-4/10'),
        ('GET', 'bytes=-2', 206, '89', 'bytes 8-9/10'),
        ('GET', 'bytes=50-', 416, '', 'bytes */10'),
        ('GET', 'bytes=18446744073709551616-', 416, '', 'bytes */10'),
        ('GET', 'bytes=8-18446744073709551616', 206, '89', 'bytes 8-9/10'),
        (
          'GET',
          'bytes=-18446744073709551616',
          206,
          '0123456789',
          'bytes 0-9/10',
        ),
        ('GET', 'bytes=bad-', 200, '0123456789', null),
        ('HEAD', 'bytes=2-4', 206, '', 'bytes 2-4/10'),
      ]) {
        final request = await client.openUrl(method, url);
        if (range != null) request.headers.set('Range', range);
        final response = await request.close();
        expect(await utf8.decoder.bind(response).join(), body);
        expect(response.statusCode, status);
        expect(response.headers.value('Content-Range'), contentRange);
        expect(response.headers.value('Accept-Ranges'), 'bytes');
        expect(
          response.headers.value('Cross-Origin-Opener-Policy'),
          'same-origin',
        );
        expect(
          response.headers.value('Cross-Origin-Embedder-Policy'),
          'require-corp',
        );
        expect(
          response.headers.value('Cross-Origin-Resource-Policy'),
          'cross-origin',
        );
        expect(
          response.headers.value('Access-Control-Allow-Origin'),
          'http://127.0.0.1:7358',
        );
      }
      final missing = await (await client.getUrl(
        url.replace(path: '/missing'),
      )).close();
      expect(missing.statusCode, 404);
      expect(
        await utf8.decoder.bind(missing).join(),
        contains('File not found'),
      );
    },
  );

  test('CLI reports missing directory with the usage exit status', () async {
    final result = await runBoundedProcess(Platform.resolvedExecutable, [
      'tool/testing/serve_static_with_headers.dart',
    ], timeout: const Duration(seconds: 30));
    expect(result.exitCode, 2);
    expect(result.stdout, isEmpty);
    expect(
      result.stderr,
      contains('the following arguments are required: --directory'),
    );
  });
}
