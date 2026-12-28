@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_model_store/llamadart_model_store.dart';
import 'package:path/path.dart' as p;

import 'support/fake_transfer_executor.dart';
import 'support/model_server.dart';

void main() {
  late Directory root;
  late Directory staging;
  late FakeTransferExecutor executor;

  final bytes = List<int>.generate(4096, (i) => i % 251);
  final wrongBytes = List<int>.generate(4096, (i) => i % 7);
  final model = LlamaModel(ModelSource.parse('https://models.test/model.gguf'));
  final id = model.source.cacheKey;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('model_store_bg_');
    staging = await Directory.systemTemp.createTemp('model_store_staging_');
    executor = FakeTransferExecutor(staging);
  });

  tearDown(() async {
    await executor.close();
    await pumpEventQueue();
    await root.delete(recursive: true);
    await staging.delete(recursive: true);
  });

  Future<ModelStore> open({
    String appId = 'app.a',
    BackgroundTransferExecutor? using,
    bool allowCredentials = false,
    String? directory,
  }) => ModelStore.open(
    directory: directory ?? root.path,
    appId: appId,
    backgroundDownloads: using ?? executor,
    allowCredentials: allowCredentials,
  );

  Future<void> expectNoReference(ModelStore store) async {
    expect(await store.entries(), isEmpty);
    final refs = Directory(
      p.join(root.path, 'entries', ModelStore.entryIdFor(model), 'refs'),
    );
    expect(refs.existsSync() ? refs.listSync() : const [], isEmpty);
  }

  /// Fails a test that would otherwise hang on a transfer nothing completes.
  Future<T> soon<T>(Future<T> future) =>
      future.timeout(const Duration(seconds: 10));

  Matcher throwsState() => throwsA(isA<LlamaStateException>());
  Matcher throwsModel([String? text]) => throwsA(
    isA<LlamaModelException>().having(
      (e) => e.toString(),
      'message',
      contains(text ?? ''),
    ),
  );

  test('downloads through the executor and imports the file', () async {
    final store = await open();
    final progress = <int>[];
    final call = store.ensure(
      model,
      onProgress: (p) => progress.add(p.receivedBytes),
    );
    await soon(executor.startedCount(1));
    final request = executor.started.single;
    expect(request.id, id);
    expect(request.url, model.source.resolvedUri);
    expect(request.fileName, 'model.gguf');
    executor.report(
      BackgroundTransferStatus(
        id: id,
        state: BackgroundTransferState.running,
        receivedBytes: 100,
        totalBytes: bytes.length,
      ),
    );
    executor.complete(id, bytes);

    final entry = await soon(call);
    expect(await File(entry.model.filePath).readAsBytes(), bytes);
    expect(p.isWithin(store.directory, entry.model.filePath), isTrue);
    expect(entry.references.map((r) => r.appId), ['app.a']);
    expect(progress, [100, bytes.length]);
    expect(executor.discarded, [id]);
    expect(staging.listSync(), isEmpty);
  });

  test('adopts a finished transfer after the store is reopened', () async {
    executor.stage(id, bytes);
    final entry = await soon((await open()).ensure(model));
    expect(await File(entry.model.filePath).readAsBytes(), bytes);
    expect(executor.started, isEmpty);
    expect(executor.discarded, [id]);
  });

  test('attaches to a running transfer without starting another', () async {
    executor.transfers[id] = BackgroundTransferStatus(
      id: id,
      state: BackgroundTransferState.running,
      receivedBytes: 7,
    );
    final attached = Completer<void>();
    final call = (await open()).ensure(
      model,
      onProgress: (_) {
        if (!attached.isCompleted) attached.complete();
      },
    );
    await soon(attached.future);
    executor.complete(id, bytes);
    await soon(call);
    expect(executor.started, isEmpty);
  });

  for (final state in <BackgroundTransferState>[
    BackgroundTransferState.failed,
    BackgroundTransferState.cancelled,
    BackgroundTransferState.unknown,
  ]) {
    test('replaces a leftover ${state.name} transfer', () async {
      executor.transfers[id] = BackgroundTransferStatus(id: id, state: state);
      final call = (await open()).ensure(model);
      await soon(executor.startedCount(1));
      expect(executor.discarded, [id]);
      expect(
        executor.cancelled,
        state == BackgroundTransferState.unknown ? [id] : isEmpty,
      );
      executor.complete(id, bytes);
      await soon(call);
    });
  }

  test('starts over when a finished transfer lost its staged file', () async {
    final staged = executor.stage(id, bytes);
    File(staged.filePath!).deleteSync();
    final call = (await open()).ensure(model);
    await soon(executor.startedCount(1));
    expect(executor.discarded, [id]);
    executor.complete(id, bytes);
    await soon(call);
  });

  test('fails when a new transfer completes without a file', () async {
    final store = await open();
    final call = expectLater(store.ensure(model), throwsModel('staged file'));
    await soon(executor.startedCount(1));
    executor.report(
      BackgroundTransferStatus(
        id: id,
        state: BackgroundTransferState.completed,
        filePath: p.join(staging.path, 'gone'),
      ),
    );
    await soon(call);
    expect(executor.discarded, [id]);
    expect(executor.started, hasLength(1));
    await expectNoReference(store);
  });

  test('fails and discards on a failed transfer', () async {
    final store = await open();
    final call = expectLater(store.ensure(model), throwsModel('HTTP 401'));
    await soon(executor.startedCount(1));
    executor.report(
      BackgroundTransferStatus(
        id: id,
        state: BackgroundTransferState.failed,
        httpStatusCode: 401,
      ),
    );
    await soon(call);
    expect(executor.discarded, [id]);
    await expectNoReference(store);
  });

  test('fails when the platform cancels the transfer', () async {
    final store = await open();
    final call = expectLater(store.ensure(model), throwsState());
    await soon(executor.startedCount(1));
    executor.report(
      BackgroundTransferStatus(
        id: id,
        state: BackgroundTransferState.cancelled,
      ),
    );
    await soon(call);
    expect(executor.discarded, [id]);
    await expectNoReference(store);
  });

  test('cancels and fails on an unknown state', () async {
    final store = await open();
    final call = expectLater(store.ensure(model), throwsModel('unknown state'));
    await soon(executor.startedCount(1));
    executor.report(
      BackgroundTransferStatus(id: id, state: BackgroundTransferState.unknown),
    );
    await soon(call);
    expect(executor.cancelled, [id]);
    expect(executor.discarded, [id]);
    await expectNoReference(store);
  });

  test('wraps what a throwing start says', () async {
    final store = await open();
    executor.startError = StateError('https://secret.test/?token=hunter2');
    await expectLater(
      soon(store.ensure(model)),
      throwsA(
        isA<LlamaModelException>().having(
          (e) => e.toString(),
          'message',
          allOf(contains('StateError'), isNot(contains('hunter2'))),
        ),
      ),
    );
    await expectNoReference(store);
    executor.startError = null;
    final retry = store.ensure(model);
    await soon(executor.startedCount(2));
    executor.complete(id, bytes);
    await soon(retry);
  });

  test('passes through a request the executor cannot carry', () async {
    executor.startError = LlamaUnsupportedException('no custom headers');
    final store = await open(allowCredentials: true);
    await expectLater(
      soon(
        store.ensure(model, options: ModelLoadOptions(headers: {'x-a': 'b'})),
      ),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    await expectNoReference(store);
  });

  test('wraps a throwing statuses', () async {
    final store = await open();
    executor.statusesError = StateError('channel');
    await expectLater(soon(store.ensure(model)), throwsModel('StateError'));
    await expectLater(store.backgroundTransfers(), throwsModel('StateError'));
    expect(executor.discarded, isEmpty);
    await expectNoReference(store);
  });

  test('keeps a running transfer that refuses its credentials', () async {
    executor.transfers[id] = BackgroundTransferStatus(
      id: id,
      state: BackgroundTransferState.running,
    );
    executor.startError = LlamaUnsupportedException('no');
    await expectLater(
      soon(
        (await open(
          allowCredentials: true,
        )).ensure(model, options: ModelLoadOptions(bearerToken: 'tok3n')),
      ),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    expect(executor.discarded, isEmpty);
  });

  test('keeps the transfer when the updates stream errors', () async {
    final store = await open();
    final call = expectLater(store.ensure(model), throwsModel());
    await soon(executor.startedCount(1));
    executor.fail(StateError('channel'));
    await soon(call);
    expect(executor.discarded, isEmpty);
    await expectNoReference(store);
  });

  test('discards a file whose digest is wrong', () async {
    final store = await open();
    final call = expectLater(
      store.ensure(
        model,
        options: ModelLoadOptions(sha256: '${sha256.convert(bytes)}'),
      ),
      throwsModel('Checksum'),
    );
    await soon(executor.startedCount(1));
    executor.complete(id, wrongBytes);
    await soon(call);
    expect(await store.get(id), isNull);
    expect(executor.discarded, [id]);
    await expectNoReference(store);
  });

  test('holds no file lock while a transfer runs', () async {
    final call = (await open()).ensure(model);
    await soon(executor.startedCount(1));
    final other = await soon(
      Process.run(_dartExecutable(), [
        'test/support/try_file_lock.dart',
        p.join(root.path, 'file-locks', '$id.lock'),
      ]),
    );
    expect(other.stdout, contains('locked'), reason: '${other.stderr}');
    // A foreground store of this process must not wait either.
    final foreground = await ModelStore.open(
      directory: root.path,
      appId: 'app.b',
    );
    await expectLater(
      soon(
        foreground.ensure(
          model,
          options: ModelLoadOptions(cachePolicy: ModelCachePolicy.cacheOnly),
        ),
      ),
      throwsState(),
    );
    executor.complete(id, bytes);
    await soon(call);
  });

  test('two calls of one store share one transfer', () async {
    final store = await open();
    final calls = [store.ensure(model), store.ensure(model)];
    await soon(executor.startedCount(1));
    await pumpEventQueue(times: 200);
    executor.complete(id, bytes);
    final entries = await soon(Future.wait(calls));
    expect(entries[0].model.filePath, entries[1].model.filePath);
    expect(executor.started, hasLength(1));
  });

  test('two store instances share one transfer', () async {
    final first = (await open()).ensure(model);
    final second = (await open(appId: 'app.b')).ensure(model);
    await soon(executor.startedCount(1));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    executor.complete(id, bytes);
    final entries = await soon(Future.wait([first, second]));
    expect(await File(entries[1].model.filePath).readAsBytes(), bytes);
    expect(executor.started, hasLength(1));
  });

  test('two calls that both refresh import once', () async {
    final store = await open();
    final options = ModelLoadOptions(cachePolicy: ModelCachePolicy.refresh);
    final calls = [
      store.ensure(model, options: options),
      store.ensure(model, options: options),
    ];
    await soon(executor.startedCount(1));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    executor.complete(id, bytes);
    await soon(Future.wait(calls));
    expect(executor.started, hasLength(1));
  });

  test('two stores in different directories each get the file', () async {
    final elsewhere = p.join(staging.path, 'other-store');
    final first = (await open()).ensure(model);
    final second = (await open(directory: elsewhere)).ensure(model);
    await soon(executor.startedCount(1));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    executor.complete(id, bytes);
    await soon(executor.startedCount(2));
    executor.complete(id, bytes);
    final entries = await soon(Future.wait([first, second]));
    for (final entry in entries) {
      expect(await File(entry.model.filePath).readAsBytes(), bytes);
    }
  });

  test('cancelling one of two callers keeps the transfer', () async {
    final store = await open();
    final token = ModelDownloadCancelToken();
    final cancelled = expectLater(
      store.ensure(model, options: ModelLoadOptions(cancelToken: token)),
      throwsState(),
    );
    final kept = store.ensure(model);
    await soon(executor.startedCount(1));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    token.cancel();
    await soon(cancelled);
    expect(executor.cancelled, isEmpty);
    executor.complete(id, bytes);
    final entry = await soon(kept);
    expect(entry.references.map((r) => r.appId), ['app.a']);
  });

  test('the cancel token cancels and discards the transfer', () async {
    final store = await open();
    final token = ModelDownloadCancelToken();
    final call = expectLater(
      store.ensure(model, options: ModelLoadOptions(cancelToken: token)),
      throwsState(),
    );
    await soon(executor.startedCount(1));
    token.cancel();
    await soon(call);
    expect(executor.cancelled, [id]);
    expect(executor.discarded, [id]);
    await expectNoReference(store);
  });

  test('a cancellation that races completion discards the file', () async {
    final store = await open();
    final token = ModelDownloadCancelToken();
    final call = expectLater(
      store.ensure(model, options: ModelLoadOptions(cancelToken: token)),
      throwsState(),
    );
    await soon(executor.startedCount(1));
    executor.complete(id, bytes);
    token.cancel();
    await soon(call);
    expect(await store.get(id), isNull);
    expect(staging.listSync(), isEmpty);
    await expectNoReference(store);
  });

  test('a cancellation during start cancels after it returns', () async {
    final gate = Completer<void>();
    executor.startGate = gate.future;
    final token = ModelDownloadCancelToken();
    final store = await open();
    final call = expectLater(
      store.ensure(model, options: ModelLoadOptions(cancelToken: token)),
      throwsState(),
    );
    await soon(executor.startedCount(1));
    token.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(executor.cancelled, isEmpty);
    gate.complete();
    await soon(call);
    expect(executor.cancelled, [id]);
    expect(executor.transfers, isEmpty);
  });

  test('a call made while a transfer is cancelled starts its own', () async {
    final gate = Completer<void>();
    executor.cancelGate = gate.future;
    final token = ModelDownloadCancelToken();
    final store = await open();
    final cancelled = expectLater(
      store.ensure(model, options: ModelLoadOptions(cancelToken: token)),
      throwsState(),
    );
    await soon(executor.startedCount(1));
    token.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final next = store.ensure(model);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(executor.started, hasLength(1));
    gate.complete();
    await soon(cancelled);
    await soon(executor.startedCount(2));
    executor.complete(id, bytes);
    await soon(next);
  });

  test('a throwing cancel does not hide the cancellation', () async {
    executor.cancelError = StateError('channel');
    final token = ModelDownloadCancelToken();
    final store = await open();
    final call = expectLater(
      store.ensure(model, options: ModelLoadOptions(cancelToken: token)),
      throwsState(),
    );
    await soon(executor.startedCount(1));
    token.cancel();
    await soon(call);
    expect(executor.discarded, [id]);
  });

  for (final (name, stop) in <(String, Future<void> Function(ModelStore))>[
    ('release', (s) => s.release(ModelStore.entryIdFor(model))),
    ('remove', (s) => s.remove(id)),
    ('clear', (s) => s.clear()),
  ]) {
    test('$name cancels a running transfer', () async {
      final store = await open();
      final call = expectLater(store.ensure(model), throwsState());
      await soon(executor.startedCount(1));
      await soon(stop(store));
      await soon(call);
      expect(executor.cancelled, [id]);
      expect(executor.discarded, [id]);
      await expectNoReference(store);
    });

    test('$name cancels a transfer of an earlier run', () async {
      final first = await open();
      final call = first.ensure(model);
      await soon(executor.startedCount(1));
      executor.complete(id, bytes);
      await soon(call);
      executor.cancelled.clear();
      executor.stage(id, bytes);
      await soon(stop(await open()));
      expect(executor.cancelled, [id]);
      expect(executor.transfers, isEmpty);
    });
  }

  test('release keeps a transfer another entry of this app needs', () async {
    final pair = LlamaModel(
      model.source,
      projector: ModelSource.parse('https://models.test/mmproj.gguf'),
    );
    final store = await open();
    final alone = store.ensure(model);
    await soon(executor.startedCount(1));
    final both = expectLater(store.ensure(pair), completes);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await soon(store.release(ModelStore.entryIdFor(pair)));
    expect(executor.cancelled, isNot(contains(id)));
    executor.complete(id, bytes);
    await soon(alone);
    await soon(executor.startedCount(2));
    executor.complete(pair.projector!.cacheKey, bytes);
    await soon(both);
  });

  test('release reports a cancel that throws', () async {
    final store = await open();
    final call = store.ensure(model);
    await soon(executor.startedCount(1));
    executor.complete(id, bytes);
    final entry = await soon(call);
    executor.cancelError = StateError('channel');
    await expectLater(soon(store.release(entry.id)), throwsModel('StateError'));
    await expectNoReference(store);
  });

  group('credentials', () {
    final withQuery = LlamaModel(
      ModelSource.parse('https://models.test/model.gguf?sig=hunter2'),
    );
    final cases = <String, (LlamaModel, ModelLoadOptions)>{
      'a bearer token': (model, ModelLoadOptions(bearerToken: 'hunter2')),
      'headers': (model, ModelLoadOptions(headers: {'x-key': 'hunter2'})),
      'a query': (withQuery, ModelLoadOptions.defaults),
      'userinfo': (
        LlamaModel(
          ModelSource.parse('https://u:hunter2@models.test/model.gguf'),
        ),
        ModelLoadOptions.defaults,
      ),
      'a fragment': (
        LlamaModel(ModelSource.parse('https://models.test/model.gguf#key')),
        ModelLoadOptions.defaults,
      ),
    };
    for (final MapEntry(key: name, value: (gated, options)) in cases.entries) {
      test('$name needs the opt-in', () async {
        final store = await open();
        await expectLater(
          soon(store.ensure(gated, options: options)),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (e) => e.toString(),
              'message',
              allOf(contains('allowCredentials'), isNot(contains('hunter2'))),
            ),
          ),
        );
        expect(executor.started, isEmpty);
        await expectNoReference(store);
      });
    }

    test('download=true is not a credential', () async {
      final source = ModelSource.parse('hf://owner/repo/model.gguf');
      final call = (await open()).ensure(LlamaModel(source));
      await soon(executor.startedCount(1));
      executor.complete(source.cacheKey, bytes);
      await soon(call);
    });

    test('reach the executor with the opt-in and are not stored', () async {
      final call = (await open(allowCredentials: true)).ensure(
        withQuery,
        options: ModelLoadOptions(bearerToken: 'tok3n', headers: {'x': 'h3ad'}),
      );
      await soon(executor.startedCount(1));
      final request = executor.started.single;
      expect(request.bearerToken, 'tok3n');
      expect(request.headers, {'x': 'h3ad'});
      expect(request.url.query, 'sig=hunter2');
      executor.complete(request.id, bytes);
      await soon(call);
      for (final file in root.listSync(recursive: true).whereType<File>()) {
        final text = utf8.decode(file.readAsBytesSync(), allowMalformed: true);
        for (final secret in ['tok3n', 'h3ad', 'hunter2']) {
          expect(text, isNot(contains(secret)), reason: file.path);
        }
      }
    });

    test('are supplied again to a running transfer', () async {
      executor.transfers[id] = BackgroundTransferStatus(
        id: id,
        state: BackgroundTransferState.running,
      );
      final call = (await open(
        allowCredentials: true,
      )).ensure(model, options: ModelLoadOptions(bearerToken: 'tok3n'));
      await soon(executor.startedCount(1));
      executor.complete(id, bytes);
      await soon(call);
      expect(executor.started.single.bearerToken, 'tok3n');
    });

    test('are not needed for a cached file', () async {
      final store = await open();
      final call = store.ensure(model);
      await soon(executor.startedCount(1));
      executor.complete(id, bytes);
      await soon(call);
      await soon(
        store.ensure(model, options: ModelLoadOptions(bearerToken: 'tok3n')),
      );
    });
  });

  group("another app's file", () {
    Future<void> otherAppDownloads(List<int> served) async {
      final server = await ModelServer.start({'/model.gguf': served});
      addTearDown(server.close);
      final other = DefaultModelDownloadManager(
        defaultCacheDirectory: p.join(root.path, 'files'),
      );
      // The same cache identity, fetched from a local server.
      await other.ensureModel(
        model.source.withResolvedUri(server.url('/model.gguf')),
      );
    }

    test('wins over this transfer', () async {
      final call = (await open()).ensure(model);
      await soon(executor.startedCount(1));
      await otherAppDownloads(bytes);
      executor.complete(id, wrongBytes);
      final entry = await soon(call);
      expect(await File(entry.model.filePath).readAsBytes(), bytes);
      expect(executor.discarded, [id]);
    });

    test('keeps its digest rules', () async {
      final other = await ModelStore.open(directory: root.path, appId: 'app.b');
      final call = expectLater(
        (await open()).ensure(
          model,
          options: ModelLoadOptions(sha256: '${sha256.convert(wrongBytes)}'),
        ),
        throwsModel('differs from the shared file'),
      );
      await soon(executor.startedCount(1));
      await otherAppDownloads(bytes);
      final server = await ModelServer.start({'/model.gguf': bytes});
      addTearDown(server.close);
      await other.ensure(
        LlamaModel(model.source.withResolvedUri(server.url('/model.gguf'))),
      );
      executor.complete(id, wrongBytes);
      await soon(call);
      expect(await File((await other.get(id))!.filePath).readAsBytes(), bytes);
      expect(executor.discarded, [id]);
    });

    test('is not replaced by a refresh that differs', () async {
      final other = await ModelStore.open(directory: root.path, appId: 'app.b');
      final server = await ModelServer.start({'/model.gguf': bytes});
      addTearDown(server.close);
      await other.ensure(
        LlamaModel(model.source.withResolvedUri(server.url('/model.gguf'))),
        options: ModelLoadOptions(sha256: '${sha256.convert(bytes)}'),
      );
      final call = expectLater(
        (await open()).ensure(
          model,
          options: ModelLoadOptions(cachePolicy: ModelCachePolicy.refresh),
        ),
        throwsModel('Checksum'),
      );
      await soon(executor.startedCount(1));
      executor.complete(id, wrongBytes);
      await soon(call);
      expect(await File((await other.get(id))!.filePath).readAsBytes(), bytes);
    });
  });

  test('an unsupported executor uses the foreground download', () async {
    final server = await ModelServer.start({'/model.gguf': bytes});
    addTearDown(server.close);
    executor.isSupported = false;
    final store = await open();
    final served = LlamaModel(ModelSource.url(server.url('/model.gguf')));
    final entry = await soon(store.ensure(served));
    expect(await File(entry.model.filePath).readAsBytes(), bytes);
    expect(await store.backgroundTransfers(), isEmpty);
    await soon(store.release(entry.id));
    expect(executor.started, isEmpty);
    expect(executor.cancelled, isEmpty);
  });

  test('a cacheOnly miss starts no transfer', () async {
    await expectLater(
      soon(
        (await open()).ensure(
          model,
          options: ModelLoadOptions(cachePolicy: ModelCachePolicy.cacheOnly),
        ),
      ),
      throwsState(),
    );
    expect(executor.started, isEmpty);
  });

  test('backgroundTransfers lists the executor transfers', () async {
    executor.stage(id, bytes);
    final transfers = await (await open()).backgroundTransfers();
    expect(transfers.single.id, id);
    expect(transfers.single.state, BackgroundTransferState.completed);
  });
}

String _dartExecutable() {
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    return p.join(flutterRoot, 'bin', Platform.isWindows ? 'dart.bat' : 'dart');
  }
  return 'dart';
}
