import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_model_store/llamadart_model_store.dart';
import 'package:llamadart_model_store/platform_transfers.dart';

const String _records = '/data/data/com.leehack.e2e.model_store_e2e/no_backup';

/// A file server with ranges, an ETag and the faults the tests ask for.
final class _Server {
  _Server._(this.server, this.bytes);

  static Future<_Server> start(List<int> bytes) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fixture = _Server._(server, bytes);
    server.listen(fixture._handle);
    return fixture;
  }

  final HttpServer server;
  final List<int> bytes;
  final List<HttpHeaders> requests = <HttpHeaders>[];

  /// Cuts the next response off after this many bytes.
  int? truncate;

  /// Sends requests to this URL instead.
  Uri? redirect;

  /// Waits between 64 KiB chunks.
  Duration pace = Duration.zero;

  Uri url(String name) => Uri.parse('http://127.0.0.1:${server.port}/$name');

  Future<void> _handle(HttpRequest request) async {
    requests.add(request.headers);
    final response = request.response;
    if (redirect case final target?) {
      response
        ..statusCode = HttpStatus.found
        ..headers.set(HttpHeaders.locationHeader, '$target');
      return response.close();
    }
    final range = RegExp(
      r'^bytes=(\d+)-$',
    ).firstMatch(request.headers.value(HttpHeaders.rangeHeader) ?? '');
    final start = range == null ? 0 : int.parse(range[1]!);
    if (range != null) {
      response
        ..statusCode = HttpStatus.partialContent
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${bytes.length - 1}/${bytes.length}',
        );
    }
    response
      ..bufferOutput = false
      ..contentLength = bytes.length - start
      ..headers.set(HttpHeaders.etagHeader, '"fixture"');
    final end = truncate;
    truncate = null;
    try {
      // Only a detached socket can close short of the declared length.
      final IOSink body = end == null
          ? response
          : await response.detachSocket();
      for (var at = start; at < (end ?? bytes.length); at += 65536) {
        final next = at + 65536;
        body.add(bytes.sublist(at, next < bytes.length ? next : bytes.length));
        await body.flush();
        await Future<void>.delayed(pace);
      }
      await body.close();
    } on Object {
      // The client went away.
    }
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final bytes = List<int>.generate(4 << 20, (i) => i % 251);
  late _Server server;
  late Directory root;
  late PlatformBackgroundTransferExecutor executor;
  var count = 0;

  setUp(() async {
    server = await _Server.start(bytes);
    root = await Directory.systemTemp.createTemp('store_e2e_');
    executor = await PlatformBackgroundTransferExecutor.create();
  });

  tearDown(() async {
    for (final transfer in await executor.statuses()) {
      await executor.discard(transfer.id);
    }
    await server.server.close(force: true);
    await root.delete(recursive: true);
  });

  Future<ModelStore> open() => ModelStore.open(
    directory: root.path,
    appId: 'e2e',
    backgroundDownloads: executor,
    allowCredentials: true,
  );

  // A fresh name keeps each test's transfer apart.
  LlamaModel model([String? name]) =>
      LlamaModel(ModelSource.url(server.url(name ?? 'model${count++}.gguf')));

  testWidgets('a job downloads the file into the store', (_) async {
    expect(executor.isSupported, isTrue, reason: 'needs Android 14');
    final progress = <int>[];
    server.pace = const Duration(milliseconds: 40);
    final entry = await (await open()).ensure(
      model(),
      onProgress: (p) => progress.add(p.receivedBytes),
    );
    expect(await File(entry.model.filePath).readAsBytes(), bytes);
    expect(progress.length, greaterThan(1));
    expect(await executor.statuses(), isEmpty);
  });

  testWidgets('a model and its projector download together', (_) async {
    server.pace = const Duration(milliseconds: 20);
    final pair = LlamaModel(
      ModelSource.url(server.url('pair.gguf')),
      projector: ModelSource.url(server.url('mmproj.gguf')),
    );
    final call = (await open()).ensure(pair);
    var together = false;
    for (var i = 0; i < 100 && !together; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      together = (await executor.statuses()).length == 2;
    }
    final entry = await call;
    expect(together, isTrue);
    expect(await File(entry.projector!.filePath).length(), bytes.length);
  });

  testWidgets('stores with their own executors both finish', (_) async {
    server.pace = const Duration(milliseconds: 40);
    final second = await ModelStore.open(
      directory: '${root.path}/second',
      appId: 'e2e',
      backgroundDownloads: await PlatformBackgroundTransferExecutor.create(),
    );
    final entries = await Future.wait([
      (await open()).ensure(model()),
      second.ensure(model()),
    ]).timeout(const Duration(seconds: 60));
    expect(entries, hasLength(2));
  });

  testWidgets('a cut connection resumes with Range and If-Range', (_) async {
    server.truncate = 1 << 20;
    final entry = await (await open()).ensure(model());
    expect(await File(entry.model.filePath).readAsBytes(), bytes);
    expect(server.requests, hasLength(2));
    expect(
      server.requests.last.value(HttpHeaders.rangeHeader),
      startsWith('bytes='),
    );
    expect(server.requests.last.value(HttpHeaders.ifRangeHeader), '"fixture"');
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('credentials stay off disk and off another origin', (_) async {
    final other = await _Server.start(bytes);
    addTearDown(() => other.server.close(force: true));
    other.pace = const Duration(milliseconds: 40);
    server.redirect = other.url('cdn.gguf');
    final call = (await open()).ensure(
      model('gated.gguf?sig=hunter2'),
      options: ModelLoadOptions(bearerToken: 'tok3n'),
    );
    while (other.requests.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    var kept = 0;
    for (final file in Directory(_records).listSync(recursive: true)) {
      if (file is File) {
        kept++;
        final text = latin1.decode(file.readAsBytesSync());
        expect(text, isNot(contains('tok3n')), reason: file.path);
        expect(text, isNot(contains('hunter2')), reason: file.path);
      }
    }
    expect(kept, greaterThan(0));
    await call;
    expect(
      server.requests.single.value(HttpHeaders.authorizationHeader),
      'Bearer tok3n',
    );
    expect(
      other.requests.single.value(HttpHeaders.authorizationHeader),
      isNull,
    );
  });

  testWidgets('the cancel token stops the job', (_) async {
    server.pace = const Duration(milliseconds: 200);
    final token = ModelDownloadCancelToken();
    final call = expectLater(
      (await open()).ensure(
        model(),
        options: ModelLoadOptions(cancelToken: token),
        onProgress: (p) {
          if (p.receivedBytes > 0) token.cancel();
        },
      ),
      throwsA(isA<LlamaStateException>()),
    );
    await call;
    expect(await executor.statuses(), isEmpty);
  });

  testWidgets('cleartext needs the app to permit the host', (_) async {
    final refused = LlamaModel(
      ModelSource.url(server.url('m.gguf').replace(host: 'localhost')),
    );
    await expectLater(
      (await open()).ensure(refused),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    expect(server.requests, isEmpty);
  });

  testWidgets('a rejected request fails the call', (_) async {
    server.redirect = server.url('loop.gguf');
    await expectLater(
      (await open()).ensure(model()),
      throwsA(isA<LlamaModelException>()),
    );
    expect(await executor.statuses(), isEmpty);
  });
}
