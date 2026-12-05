@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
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
        ('GET', 'bytes=0-1,8-9', 200, '0123456789', null),
        ('GET', 'bytes=-0', 416, '', 'bytes */10'),
        ('GET', 'bytes=10-', 416, '', 'bytes */10'),
        ('GET', 'bytes=10-10', 416, '', 'bytes */10'),
        ('GET', 'bytes=1_0-2', 416, '', 'bytes */10'),
        ('GET', 'bytes=4-2', 416, '', 'bytes */10'),
        ('GET', 'bytes=8-', 206, '89', 'bytes 8-9/10'),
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

  test('serves files with the Python server MIME types', () async {
    final root = await _fixtureRoot();
    for (final name in [
      'bridge.mjs',
      'bridge.js',
      'bridge.wasm',
      'bridge.js.map',
      'favicon.ico',
      'feed.xml',
      'README.md',
    ]) {
      await File.fromUri(root.uri.resolve(name)).writeAsString(name);
    }
    final (server, client) = await _serve(
      (request) => serveDirectory(request, root),
    );
    for (final (name, mime) in [
      ('bridge.mjs', 'text/javascript'),
      ('bridge.js', 'text/javascript'),
      ('bridge.wasm', 'application/wasm'),
      ('bridge.js.map', 'application/octet-stream'),
      ('favicon.ico', 'image/x-icon'),
      ('feed.xml', 'application/xml'),
      ('README.md', 'text/markdown'),
    ]) {
      final response = await _get(server, client, '/$name');
      expect(response.statusCode, 200, reason: name);
      expect(response.headers.value('Content-Type'), mime, reason: name);
      expect(await utf8.decoder.bind(response).join(), name);
    }
  });

  test(
    'rejects encoded traversal and authority-style paths without redirecting',
    () async {
      final root = await _fixtureRoot();
      await File.fromUri(
        root.parent.uri.resolve('secret'),
      ).writeAsString('outside');
      await Directory.fromUri(root.uri.resolve('example.invalid/')).create();
      final (server, client) = await _serve(
        (request) => serveDirectory(request, root),
      );
      for (final path in ['/..%2fsecret', '//example.invalid', '/%FF']) {
        final reply = await _rawGet(server, path);
        expect(reply, startsWith('HTTP/1.1 404 '), reason: path);
        expect(reply.toLowerCase(), isNot(contains('\r\nlocation:')));
        expect(reply, isNot(contains('outside')));
      }
      await File.fromUri(
        root.uri.resolve('plain.bin'),
      ).writeAsString('no directory');
      final fileWithSlash = await _get(server, client, '/plain.bin/');
      expect(fileWithSlash.statusCode, 404);
      await fileWithSlash.drain<void>();
      final redirect = await _get(server, client, '/example.invalid?key=value');
      expect(redirect.statusCode, 301);
      expect(redirect.headers.value('Location'), '/example.invalid/?key=value');
      await redirect.drain<void>();
    },
  );

  test(
    'file deleted after stat returns 404 and leaves the server running',
    () async {
      final root = await _fixtureRoot();
      final file = await File.fromUri(
        root.uri.resolve('model.bin'),
      ).writeAsString('raced');
      final good = await File.fromUri(
        root.uri.resolve('good.bin'),
      ).writeAsString('ok');
      final deletedAfterStat = _DeletedAfterStat(file);
      final (server, client) = await _serve(
        (request) => serveStaticFile(
          request,
          request.uri.path == '/model.bin' ? deletedAfterStat : good,
        ),
      );
      final missing = await _get(server, client, '/model.bin');
      expect(missing.statusCode, 404);
      await missing.drain<void>();
      expect(await file.exists(), isFalse);
      final response = await _get(server, client, '/good.bin');
      expect(response.statusCode, 200);
      expect(await utf8.decoder.bind(response).join(), 'ok');
    },
  );

  test(
    'chmod 000 returns 404 for GET and HEAD and leaves the server running',
    () async {
      final root = await _fixtureRoot();
      final private = await File.fromUri(
        root.uri.resolve('private.bin'),
      ).writeAsString('private');
      final file = await File.fromUri(
        root.uri.resolve('public.bin'),
      ).writeAsString('ok');
      final chmod = await Process.run('chmod', ['000', private.path]);
      expect(chmod.exitCode, 0, reason: '${chmod.stderr}');
      if (await Process.run('id', ['-u']) case ProcessResult(stdout: '0\n')) {
        markTestSkipped('chmod 000 does not block a privileged test process');
        return;
      }
      final (server, client) = await _serve(
        (request) => serveDirectory(request, root),
      );
      for (final method in ['GET', 'HEAD']) {
        final response = await _get(
          server,
          client,
          '/private.bin',
          method: method,
        );
        expect(response.statusCode, 404, reason: method);
        expect(
          await utf8.decoder.bind(response).join(),
          isNot(contains('private')),
        );
      }
      final response = await _get(server, client, '/public.bin');
      expect(response.statusCode, 200);
      expect(
        await utf8.decoder.bind(response).join(),
        await file.readAsString(),
      );
    },
    skip: Platform.isWindows ? 'POSIX mode bits' : false,
  );

  test(
    'unreadable parent directory returns 404 and leaves the server running',
    () async {
      final root = await _fixtureRoot();
      final locked = await Directory.fromUri(
        root.uri.resolve('locked/inner/'),
      ).create(recursive: true);
      await File(p.join(locked.path, 'x')).writeAsString('hidden');
      final listOnly = await Directory.fromUri(
        root.uri.resolve('list-only/'),
      ).create();
      await Directory(p.join(listOnly.path, 'child')).create();
      await File.fromUri(root.uri.resolve('public.bin')).writeAsString('ok');
      for (final (mode, directory) in [
        ('000', locked.parent),
        ('444', listOnly),
      ]) {
        final chmod = await Process.run('chmod', [mode, directory.path]);
        expect(chmod.exitCode, 0, reason: '${chmod.stderr}');
        addTearDown(() => Process.run('chmod', ['755', directory.path]));
      }
      if (await Process.run('id', ['-u']) case ProcessResult(stdout: '0\n')) {
        markTestSkipped('chmod does not block a privileged test process');
        return;
      }
      final (server, client) = await _serve(
        (request) => serveDirectory(request, root),
      );
      for (final method in ['GET', 'HEAD']) {
        final response = await _get(
          server,
          client,
          '/locked/inner/x',
          method: method,
        );
        expect(response.statusCode, 404, reason: method);
        expect(
          await utf8.decoder.bind(response).join(),
          isNot(contains('hidden')),
        );
      }
      final listing = await _get(server, client, '/list-only/');
      expect(listing.statusCode, 200);
      expect(
        await utf8.decoder.bind(listing).join(),
        contains('<a href="child">child</a>'),
      );
      final response = await _get(server, client, '/public.bin');
      expect(response.statusCode, 200);
      expect(await utf8.decoder.bind(response).join(), 'ok');
    },
    skip: Platform.isWindows ? 'POSIX mode bits' : false,
  );

  test('handler file-system failure before headers returns 500 and leaves '
      'the server running', () async {
    final (server, client) = await _serve((request) async {
      if (request.uri.path == '/fail') {
        throw const FileSystemException('injected', '/private/model.bin');
      }
      await sendWebBytes(request, utf8.encode('ok'), 'text/plain');
    });
    final failed = await _get(server, client, '/fail');
    expect(failed.statusCode, 500);
    expect(
      await utf8.decoder.bind(failed).join(),
      allOf(contains('Internal Server Error'), isNot(contains('/private'))),
    );
    final response = await _get(server, client, '/ok');
    expect(response.statusCode, 200);
    expect(await utf8.decoder.bind(response).join(), 'ok');
  });

  test('file whose length fails after open returns 404 and leaves the server '
      'running', () async {
    final root = await _fixtureRoot();
    final file = await File.fromUri(
      root.uri.resolve('model.bin'),
    ).writeAsString('model');
    final (server, client) = await _serve(
      (request) => request.uri.path == '/model.bin'
          ? serveStaticFile(request, _LengthFails(file))
          : serveStaticFile(request, file),
    );
    final missing = await _get(server, client, '/model.bin');
    expect(missing.statusCode, 404);
    expect(await utf8.decoder.bind(missing).join(), contains('File not found'));
    final response = await _get(server, client, '/good.bin');
    expect(response.statusCode, 200);
    expect(await utf8.decoder.bind(response).join(), 'model');
  });

  test('path that is no longer a regular file returns 404', () async {
    final root = await _fixtureRoot();
    final file = await File.fromUri(
      root.uri.resolve('model.bin'),
    ).writeAsString('model');
    final (server, client) = await _serve(
      (request) => serveStaticFile(request, _StatAsDirectory(file, root)),
    );
    final response = await _get(server, client, '/model.bin');
    expect(response.statusCode, 404);
    expect(await utf8.decoder.bind(response).join(), isNot(contains('model')));
  });

  for (final (paths, root) in [
    (p.posix, '/local/www'),
    (p.windows, r'C:\local\www'),
  ]) {
    test('resolves only local static paths under ${paths.style}', () {
      for (final requestPath in [
        '/%5C%5Cfixture.invalid/share/x.bin',
        '/safe/name%5cpart.bin',
        '/safe/name%2fpart.bin',
        '/safe/name%3apart.bin',
        '/safe/name%00part.bin',
        '/C:%5cWindows/example.bin',
        '/..%2fsecret',
        '//fixture.invalid',
        '/%FF',
      ]) {
        expect(
          resolveStaticPath(Uri.parse(requestPath), root, paths),
          isNull,
          reason: requestPath,
        );
      }
      expect(
        resolveStaticPath(
          Uri.parse('/assets/model%20weights.bin'),
          root,
          paths,
        ),
        paths.join(root, 'assets', 'model weights.bin'),
      );
      expect(resolveStaticPath(Uri.parse('/'), root, paths), root);
    });
  }

  test(
    'Windows path resolution rejects normalized trailing dots and spaces',
    () {
      for (final requestPath in [
        '/..%20/secret',
        '/nested./secret',
        '/nested%20/secret',
      ]) {
        expect(
          resolveStaticPath(Uri.parse(requestPath), r'C:\local\www', p.windows),
          isNull,
        );
      }
    },
  );

  test('CLI refuses a hexadecimal port', () async {
    final result = await runBoundedProcess(Platform.resolvedExecutable, [
      'tool/testing/serve_static_with_headers.dart',
      '--port',
      '0x10',
    ], timeout: const Duration(seconds: 30));
    expect(result.exitCode, 2);
    expect(result.stdout, isEmpty);
    expect(
      result.stderr,
      contains("argument --port: invalid int value: '0x10'"),
    );
  });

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

Future<Directory> _fixtureRoot() async {
  final scratch = await Directory.systemTemp.createTemp('coi-static-');
  addTearDown(() => scratch.delete(recursive: true));
  return Directory.fromUri(scratch.uri.resolve('www/')).create();
}

Future<(HttpServer, HttpClient)> _serve(
  Future<void> Function(HttpRequest) handler,
) async {
  final server = await bindCoiServer(port: 0, handler: handler);
  addTearDown(() => server.close(force: true));
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  addTearDown(() => client.close(force: true));
  return (server, client);
}

Future<HttpClientResponse> _get(
  HttpServer server,
  HttpClient client,
  String path, {
  String method = 'GET',
}) async {
  final request = await client.openUrl(
    method,
    Uri.parse('http://127.0.0.1:${server.port}$path'),
  );
  request.followRedirects = false;
  return request.close().timeout(const Duration(seconds: 5));
}

Future<String> _rawGet(HttpServer server, String path) async {
  final socket = await Socket.connect(
    InternetAddress.loopbackIPv4,
    server.port,
  );
  try {
    socket.write(
      'GET $path HTTP/1.1\r\nHost: 127.0.0.1:${server.port}\r\n'
      'Connection: close\r\n\r\n',
    );
    await socket.flush();
    return await utf8.decoder
        .bind(socket)
        .join()
        .timeout(const Duration(seconds: 5));
  } finally {
    socket.destroy();
  }
}

class _DeletedAfterStat implements File {
  _DeletedAfterStat(this.file);

  final File file;

  @override
  String get path => file.path;

  @override
  Future<FileStat> stat() async {
    final result = await file.stat();
    await file.delete();
    return result;
  }

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      file.open(mode: mode);

  @override
  Stream<List<int>> openRead([int? start, int? end]) =>
      file.openRead(start, end);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LengthFails implements File {
  _LengthFails(this.file);

  final File file;

  @override
  String get path => file.path;

  @override
  Future<FileStat> stat() => file.stat();

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      _LengthFailsInput(await file.open(mode: mode));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _LengthFailsInput implements RandomAccessFile {
  _LengthFailsInput(this.input);

  final RandomAccessFile input;

  @override
  String get path => input.path;

  @override
  Future<int> length() async =>
      throw FileSystemException('injected', input.path);

  @override
  Future<void> close() => input.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StatAsDirectory implements File {
  _StatAsDirectory(this.file, this.directory);

  final File file;
  final Directory directory;

  @override
  String get path => file.path;

  @override
  Future<FileStat> stat() => directory.stat();

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      file.open(mode: mode);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
