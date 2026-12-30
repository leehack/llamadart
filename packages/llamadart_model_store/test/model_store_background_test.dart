@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
// ignore: implementation_imports
import 'package:llamadart/src/platform/io/model_cache_entry_lock.dart';
// ignore: implementation_imports
import 'package:llamadart/src/platform/io/model_cache_read_lease.dart';
// ignore: implementation_imports
import 'package:llamadart/src/platform/io/model_file_sha256.dart';
import 'package:llamadart_model_store/llamadart_model_store.dart';
import 'package:llamadart_model_store/src/store_lock.dart';
import 'package:llamadart_model_store/src/transfer_job.dart';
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
  final prepareImport = TransferJob.prepareImport;
  final stageImport = TransferJob.stageImport;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('model_store_bg_');
    staging = await Directory.systemTemp.createTemp('model_store_staging_');
    executor = FakeTransferExecutor(staging);
  });

  tearDown(() async {
    TransferJob.cleanupTimeout = const Duration(seconds: 30);
    TransferJob.prepareImport = prepareImport;
    TransferJob.stageImport = stageImport;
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

  Matcher throwsModel([String? text]) => throwsA(
    isA<LlamaModelException>().having(
      (e) => e.toString(),
      'message',
      contains(text ?? ''),
    ),
  );

  Matcher throwsState() => throwsA(isA<LlamaStateException>());

  Future<void> waitForDiscard() async {
    final elapsed = Stopwatch()..start();
    while (executor.discarded.isEmpty &&
        elapsed.elapsed < const Duration(seconds: 5)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(executor.discarded, contains(id));
  }

  String fileLock(ModelStore store) =>
      p.join(store.directory, 'file-locks', '$id.lock');

  Future<void> expectStoreLocksFree(ModelStore store) async {
    for (final lock in [
      p.join(store.directory, 'store.lock'),
      fileLock(store),
    ]) {
      final probe = await Process.run(_dartExecutable(), [
        'test/support/try_file_lock.dart',
        lock,
      ]).timeout(const Duration(seconds: 25));
      expect(probe.exitCode, 0, reason: '${probe.stderr}');
      expect('${probe.stdout}'.trim(), 'locked', reason: p.basename(lock));
    }
  }

  File cachedFile() => File(
    p.join(
      root.path,
      'files',
      model.source.cacheDirectoryName,
      model.source.fileName,
    ),
  );

  Directory cacheStaging() => Directory(p.join(root.path, 'files', '.staging'));

  for (final operation in ['clear', 'prune']) {
    test('$operation sweeps only inactive import copies', () async {
      final store = await open();
      final stage = cacheStaging()..createSync();
      final abandoned = File(p.join(stage.path, '0000000000000000.import'))
        ..writeAsBytesSync(bytes)
        ..setLastModifiedSync(DateTime.now().subtract(const Duration(days: 7)));
      final active = File(p.join(stage.path, '0000000000000001.import'))
        ..writeAsBytesSync(bytes);
      if (operation == 'clear') {
        await store.clear();
      } else {
        await store.prune(maxAge: Duration.zero);
      }
      expect(abandoned.existsSync(), isFalse);
      expect(active.existsSync(), isTrue);
    });
  }

  for (final removed in [false, true]) {
    test(
      'fallback keeps the verified original through a staging failure (removed: $removed)',
      () async {
        final store = await open();
        var copies = 0;
        TransferJob.stageImport = (copy) async {
          await copy();
          if (++copies != 1) return;
          await Process.run('chmod', ['u+w', staging.path]);
          if (removed) {
            await cacheStaging().listSync().single.delete();
          } else {
            throw LlamaModelException('Checksum mismatch for staged download.');
          }
        };
        final call = store.ensure(
          model,
          options: ModelLoadOptions(sha256: '${sha256.convert(bytes)}'),
        );
        final outcome = expectLater(
          call,
          removed ? completes : throwsModel('Checksum mismatch'),
        );
        await soon(executor.startedCount(1));
        final status = executor.stage(id, bytes);
        final original = File(status.filePath!);
        expect((await Process.run('chmod', ['a-w', staging.path])).exitCode, 0);
        try {
          executor.report(status);
          await soon(outcome);
        } finally {
          await Process.run('chmod', ['u+w', staging.path]);
        }
        expect(executor.started, hasLength(1));
        if (removed) {
          expect(copies, 2);
          expect(await cachedFile().readAsBytes(), bytes);
        } else {
          expect(executor.discarded, isEmpty);
          expect(executor.transfers[id], status);
          expect(await original.readAsBytes(), bytes);
          expect(cachedFile().existsSync(), isFalse);
        }
      },
      skip:
          Platform.isWindows ||
              Process.runSync('id', ['-u']).stdout.toString().trim() == '0'
          ? 'Requires POSIX directory permissions.'
          : false,
    );
  }

  Future<void> installPeer({bool pinned = false}) async {
    final server = await ModelServer.start({'/model.gguf': bytes});
    addTearDown(server.close);
    final peer = await ModelStore.open(directory: root.path, appId: 'app.b');
    await peer.ensure(
      LlamaModel(model.source.withResolvedUri(server.url('/model.gguf'))),
      options: ModelLoadOptions(
        sha256: pinned ? '${sha256.convert(bytes)}' : null,
      ),
    );
  }

  List<String> peerImportArguments(
    Directory peerStaging,
    List<int> data, {
    String pin = '',
    bool pauseStaging = false,
  }) => [
    'test/support/import_background_file.dart',
    root.path,
    'app.b',
    model.source.resolvedUri!.toString(),
    peerStaging.path,
    base64Encode(data),
    pin,
    pauseStaging ? 'pause-staging' : '',
  ];

  Future<String> peerLine(StreamIterator<String> output) async {
    expect(await soon(output.moveNext()), isTrue);
    return output.current;
  }

  Future<T> withPeerImport<T>(
    List<String> arguments,
    Future<T> Function(Process, StreamIterator<String>) action,
  ) async {
    final child = await Process.start(_dartExecutable(), arguments);
    final output = StreamIterator(
      child.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    final errors = child.stderr.transform(utf8.decoder).join();
    var exited = false;
    try {
      expect(
        await output.moveNext().timeout(const Duration(seconds: 90)),
        isTrue,
      );
      expect(output.current, 'ready');
      final result = await action(child, output);
      final code = await soon(child.exitCode);
      exited = true;
      expect(code, 0, reason: await errors);
      return result;
    } finally {
      await child.stdin.close();
      if (!exited) child.kill();
      await output.cancel();
      await child.exitCode;
    }
  }

  test('rejects a wrong checksum before taking the file lock', () async {
    final store = await open();
    final outcome = expectLater(
      store.ensure(
        model,
        options: ModelLoadOptions(sha256: '${sha256.convert(bytes)}'),
      ),
      throwsModel('Checksum'),
    );
    await soon(executor.startedCount(1));
    final child = await Process.start(_dartExecutable(), [
      'test/support/hold_store_lock.dart',
      fileLock(store),
    ]);
    final errors = child.stderr.transform(utf8.decoder).join();
    try {
      final ready = child.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first;
      expect(await soon(ready), 'locked');
      executor.complete(id, wrongBytes);
      await outcome.timeout(const Duration(seconds: 2));
    } finally {
      child.stdin.writeln();
      await child.stdin.close();
      expect(await soon(child.exitCode), 0, reason: await errors);
      await soon(outcome);
    }
    await expectNoReference(store);
  });

  for (final phase in [
    'commit',
    'cache hit',
    'checksum rejection',
    'shared pin conflict',
  ]) {
    test('executor discard after $phase runs without store locks', () async {
      final store = await open();
      final gate = Completer<void>();
      executor.discardGate = gate.future;
      final digestBytes = phase == 'shared pin conflict' ? wrongBytes : bytes;
      final call = store.ensure(
        model,
        options: ModelLoadOptions(
          sha256: phase == 'cache hit'
              ? null
              : '${sha256.convert(digestBytes)}',
        ),
      );
      final outcome = switch (phase) {
        'shared pin conflict' => expectLater(
          call,
          throwsModel('differs from the shared file'),
        ),
        'checksum rejection' => expectLater(call, throwsModel('Checksum')),
        _ => expectLater(call, completes),
      };
      try {
        await soon(executor.startedCount(1));
        if (phase == 'cache hit' || phase == 'shared pin conflict') {
          final server = await ModelServer.start({'/model.gguf': bytes});
          addTearDown(server.close);
          final other = await ModelStore.open(
            directory: root.path,
            appId: 'app.b',
          );
          await other.ensure(
            LlamaModel(model.source.withResolvedUri(server.url('/model.gguf'))),
            options: ModelLoadOptions(sha256: '${sha256.convert(bytes)}'),
          );
        }
        executor.complete(
          id,
          phase == 'checksum rejection' ? wrongBytes : digestBytes,
        );
        await waitForDiscard();
        if (phase == 'commit') {
          final file = File(
            p.join(
              root.path,
              'files',
              model.source.cacheDirectoryName,
              model.source.fileName,
            ),
          );
          expect(await file.readAsBytes(), bytes);
        }
        await expectStoreLocksFree(store);
      } finally {
        gate.complete();
        await soon(outcome);
      }
    });
  }

  test(
    'a shared pinned cache hit hashes exactly once outside all locks',
    () async {
      final a = await open();
      final pin = sha256.convert(bytes).toString();
      final first = a.ensure(model, options: ModelLoadOptions(sha256: pin));
      await soon(executor.startedCount(1));
      executor.complete(id, bytes);
      await soon(first);
      final b = await open(appId: 'app.b');

      final hasher = modelDownloadFileSha256;
      addTearDown(() => modelDownloadFileSha256 = hasher);
      final locks = <String>[];
      var hashes = 0;
      modelDownloadFileSha256 = (file, {cancelToken}) async {
        hashes++;
        for (final lock in [p.join(root.path, 'store.lock'), fileLock(b)]) {
          final child = await Process.run(_dartExecutable(), [
            'test/support/try_file_lock.dart',
            lock,
          ]).timeout(const Duration(seconds: 25));
          expect(child.exitCode, 0, reason: '${child.stderr}');
          locks.add('${child.stdout}'.trim());
        }
        final cacheLockBusy = StateError('busy');
        try {
          final lock = await acquireModelCacheEntryLock(
            p.join(
              root.path,
              'files',
              '.locks',
              '${model.source.cacheDirectoryName}.lock',
            ),
            throwIfCancelled: () => throw cacheLockBusy,
          );
          locks.add(lock == null ? 'unavailable' : 'locked');
          await lock?.release();
        } on StateError catch (error) {
          if (!identical(error, cacheLockBusy)) rethrow;
          locks.add('busy');
        }
        return hasher(file, cancelToken: cancelToken);
      };
      final cached = await b.ensure(
        model,
        options: ModelLoadOptions(
          sha256: pin,
          cachePolicy: ModelCachePolicy.cacheOnly,
        ),
      );
      expect(cached.model.sha256, pin);
      expect(locks, ['locked', 'locked', 'locked']);
      expect(hashes, 1);
      expect(executor.started, hasLength(1));
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test('verifies a completed transfer without either store lock', () async {
    final store = await open();
    final started = Completer<void>();
    final resume = Completer<void>();
    TransferJob.prepareImport = (_, prepare) async {
      started.complete();
      await resume.future;
      return prepare();
    };
    final call = store.ensure(
      model,
      options: ModelLoadOptions(sha256: '${sha256.convert(bytes)}'),
    );
    await soon(executor.startedCount(1));
    executor.complete(id, bytes);
    try {
      await soon(started.future);
      await expectStoreLocksFree(store);
    } finally {
      resume.complete();
      await soon(call);
    }
    expect(cachedFile().readAsBytesSync(), bytes);
  });

  for (final removed in [false, true]) {
    test(
      removed
          ? 'a staged file deleted before commit starts a fresh transfer'
          : 'a staged file changed before commit is rejected without a retry',
      () async {
        final store = await open();
        var first = true;
        TransferJob.prepareImport = (filePath, prepare) async {
          final prepared = await prepare();
          if (first) {
            first = false;
            if (removed) {
              await File(filePath).delete();
            } else {
              await File(filePath).writeAsBytes([0, 1]);
            }
          }
          return prepared;
        };
        final call = store.ensure(model);
        final outcome = removed
            ? expectLater(call, completes)
            : expectLater(call, throwsModel('changed after verification'));
        final cleanup = Completer<void>();
        if (!removed) executor.discardGate = cleanup.future;
        await soon(executor.startedCount(1));
        executor.complete(id, bytes);
        if (removed) {
          await soon(executor.startedCount(2));
          expect(cachedFile().existsSync(), isFalse);
          executor.complete(id, bytes);
        } else {
          try {
            await waitForDiscard();
            await expectStoreLocksFree(store);
          } finally {
            cleanup.complete();
          }
        }
        await soon(outcome);
        expect(executor.started, hasLength(removed ? 2 : 1));
        expect(cachedFile().existsSync(), removed);
        if (!removed) {
          expect(executor.discarded, [id]);
          await expectNoReference(store);
        }
      },
    );
  }

  test('cancelling during verification leaves no file or reference', () async {
    final store = await open();
    final token = ModelDownloadCancelToken();
    TransferJob.prepareImport = (_, prepare) async {
      final prepared = await prepare();
      token.cancel();
      return prepared;
    };
    final outcome = expectLater(
      store.ensure(model, options: ModelLoadOptions(cancelToken: token)),
      throwsState(),
    );
    await soon(executor.startedCount(1));
    executor.complete(id, bytes);
    await soon(outcome);
    expect(cachedFile().existsSync(), isFalse);
    await expectNoReference(store);
  });

  for (final peerWins in [false, true]) {
    test(
      peerWins
          ? 'a cache hit during staging preserves the winner and removes the copy'
          : 'stages a rename fallback without either store lock',
      () async {
        final store = await open();
        final paused = Completer<void>();
        final resume = Completer<void>();
        TransferJob.stageImport = (copy) async {
          await copy();
          paused.complete();
          await resume.future;
        };
        final call = store.ensure(model);
        await soon(executor.startedCount(1));
        final status = executor.stage(id, wrongBytes);
        await Process.run('chmod', ['a-w', staging.path]);
        try {
          executor.report(status);
          await soon(paused.future);
          await expectStoreLocksFree(store);
          if (peerWins) await installPeer();
        } finally {
          await Process.run('chmod', ['u+w', staging.path]);
          resume.complete();
          await soon(call);
        }
        expect(cachedFile().readAsBytesSync(), peerWins ? bytes : wrongBytes);
        expect(
          Directory(p.join(root.path, 'files', '.staging')).existsSync(),
          isFalse,
        );
      },
      skip:
          Platform.isWindows ||
              Process.runSync('id', ['-u']).stdout.toString().trim() == '0'
          ? 'Requires POSIX directory permissions.'
          : false,
    );
  }

  for (final (refresh, matches) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    test(
      refresh
          ? 'refresh re-verifies outside the lock when a shared pin appears (matches: $matches)'
          : 'a file installed by a peer during verification wins',
      () async {
        final store = await open();
        final prepared = Completer<void>();
        final resume = Completer<void>();
        final digests = <String?>[];
        var passes = 0;
        TransferJob.prepareImport = (_, prepare) async {
          if (++passes == 1) {
            final verified = await prepare();
            digests.add(verified.sha256);
            prepared.complete();
            await resume.future;
            return verified;
          }
          await expectStoreLocksFree(store);
          final verified = await prepare();
          digests.add(verified.sha256);
          return verified;
        };
        final call = store.ensure(
          model,
          options: ModelLoadOptions(
            cachePolicy: refresh
                ? ModelCachePolicy.refresh
                : ModelCachePolicy.preferCached,
          ),
        );
        final outcome = refresh && !matches
            ? expectLater(call, throwsModel('Checksum'))
            : expectLater(call, completes);
        await soon(executor.startedCount(1));
        executor.complete(id, matches ? bytes : wrongBytes);
        try {
          await soon(prepared.future);
          await installPeer(pinned: refresh);
        } finally {
          resume.complete();
          await soon(outcome);
        }
        expect(cachedFile().readAsBytesSync(), bytes);
        expect(passes, refresh ? 2 : 1);
        if (refresh && matches) {
          expect(digests, [null, '${sha256.convert(bytes)}']);
        }
      },
    );
  }

  test(
    'a peer reads the committed file while executor discard is paused',
    () async {
      final store = await open();
      final peer = await open(appId: 'app.b');
      final cleanup = Completer<void>();
      executor.discardGate = cleanup.future;
      final call = store.ensure(model);
      await soon(executor.startedCount(1));
      executor.complete(id, bytes);
      try {
        await waitForDiscard();
        final entry = await soon(peer.ensure(model));
        expect(await File(entry.model.filePath).readAsBytes(), bytes);
      } finally {
        cleanup.complete();
        await soon(call);
      }
      expect(executor.started, hasLength(1));
    },
  );

  test(
    'a separate process with its own executor respects a shared pin during discard',
    () async {
      TransferJob.cleanupTimeout = const Duration(minutes: 4);
      final store = await open();
      final pin = '${sha256.convert(bytes)}';
      final cleanup = Completer<void>();
      executor.discardGate = cleanup.future;
      var settled = false;
      final call = store
          .ensure(model, options: ModelLoadOptions(sha256: pin))
          .whenComplete(() => settled = true);
      await soon(executor.startedCount(1));
      executor.complete(id, bytes);
      try {
        await waitForDiscard();
        final other = Directory(p.join(staging.path, 'peer'))..createSync();
        final rejected = await withPeerImport(
          peerImportArguments(other, wrongBytes, pin: pin),
          (_, output) => peerLine(output),
        );
        expect(settled, isFalse);
        expect(jsonDecode(rejected), {
          'rejected': contains('Checksum mismatch'),
        });
        expect(cachedFile().readAsBytesSync(), bytes);

        final installed = await withPeerImport(
          peerImportArguments(other, bytes, pin: pin),
          (_, output) => peerLine(output),
        );
        expect(settled, isFalse);
        expect(jsonDecode(installed), {'bytes': bytes.length, 'sha256': pin});
        expect(cachedFile().readAsBytesSync(), bytes);
      } finally {
        cleanup.complete();
        await soon(call);
      }
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );

  test(
    'a separate process publishes a staged copy only at commit',
    () async {
      final store = await open();
      final first = store.ensure(model);
      await soon(executor.startedCount(1));
      executor.complete(id, wrongBytes);
      await soon(first);

      final other = Directory(p.join(staging.path, 'peer'))..createSync();
      await withPeerImport(
        peerImportArguments(other, bytes, pauseStaging: true),
        (child, output) async {
          expect(await peerLine(output), 'staged');
          expect(cachedFile().readAsBytesSync(), wrongBytes);
          expect(await store.prune(maxAge: Duration.zero), isEmpty);
          final stage = cacheStaging().listSync().single as File;
          expect(stage.readAsBytesSync(), bytes);
          child.stdin.writeln();
          expect(jsonDecode(await peerLine(output)), {
            'bytes': bytes.length,
            'sha256': null,
          });
          expect(cachedFile().readAsBytesSync(), bytes);
          expect(stage.existsSync(), isFalse);
        },
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
    skip:
        Platform.isWindows ||
            Process.runSync('id', ['-u']).stdout.toString().trim() == '0'
        ? 'Requires POSIX directory permissions.'
        : false,
  );

  test(
    'a refresh waits for discard reserved before file unlock returns',
    () async {
      final store = await open();
      final other = await open(directory: p.join(root.path, 'second-store'));
      final unlockWindow = Completer<void>();
      final returnFromUnlock = Completer<void>();
      final cleanup = Completer<void>();
      executor.discardGate = cleanup.future;
      final system = IOOverrides.current ?? _SystemIO();
      final first = IOOverrides.runZoned(
        () => store.ensure(model),
        createFile: (name) {
          final file = system.createFile(name);
          return name == fileLock(store)
              ? _AfterUnlockFile(file, () async {
                  if (!unlockWindow.isCompleted && cachedFile().existsSync()) {
                    unlockWindow.complete();
                    await returnFromUnlock.future;
                  }
                })
              : file;
        },
      );
      await soon(executor.startedCount(1));
      executor.complete(id, bytes);
      await soon(unlockWindow.future);
      final refresh = other.ensure(
        model,
        options: ModelLoadOptions(cachePolicy: ModelCachePolicy.refresh),
      );
      try {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(executor.discarded, isEmpty);
        expect(executor.started, hasLength(1));
        returnFromUnlock.complete();
        await waitForDiscard();
        expect(executor.started, hasLength(1));
      } finally {
        if (!returnFromUnlock.isCompleted) returnFromUnlock.complete();
        cleanup.complete();
        await soon(executor.startedCount(2));
        executor.complete(id, wrongBytes);
        await soon(Future.wait([first, refresh]));
      }
      expect(
        await File((await refresh).model.filePath).readAsBytes(),
        wrongBytes,
      );
    },
  );

  test(
    'release during executor discard removes the new file and reference',
    () async {
      final store = await open();
      final cleanup = Completer<void>();
      executor.discardGate = cleanup.future;
      final outcome = expectLater(store.ensure(model), throwsState());
      await soon(executor.startedCount(1));
      executor.complete(id, bytes);
      await waitForDiscard();
      final released = store.release(ModelStore.entryIdFor(model));
      try {
        final elapsed = Stopwatch()..start();
        while (cachedFile().existsSync() &&
            elapsed.elapsed < const Duration(seconds: 5)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(cachedFile().existsSync(), isFalse);
        expect(executor.cancelled, isEmpty);
      } finally {
        cleanup.complete();
        await soon(released);
        await soon(outcome);
      }
      expect(executor.cancelled, [id]);
      await expectNoReference(store);
    },
  );

  for (final hangs in [false, true]) {
    test(
      'a discard that ${hangs ? 'times out' : 'throws'} keeps the committed reference',
      () async {
        final store = await open();
        final cleanup = Completer<void>();
        if (hangs) {
          TransferJob.cleanupTimeout = const Duration(milliseconds: 500);
          executor.discardGate = cleanup.future;
        } else {
          executor.discardError = StateError('cleanup failure');
        }
        final call = store.ensure(model);
        await soon(executor.startedCount(1));
        executor.complete(id, bytes);
        try {
          final entry = await soon(call);
          await expectStoreLocksFree(store);
          expect(await File(entry.model.filePath).readAsBytes(), bytes);
          expect(entry.references.single.appId, 'app.a');
        } finally {
          cleanup.complete();
        }
      },
    );
  }

  /// Calls [ensure] with a progress callback, and a future that completes
  /// once the call has joined a transfer that [reportRunning] described.
  (Future<ModelStoreEntry>, Future<void>) joining(
    ModelStore store, {
    ModelLoadOptions options = ModelLoadOptions.defaults,
  }) {
    final joined = Completer<void>();
    final call = store.ensure(
      model,
      options: options,
      onProgress: (_) {
        if (!joined.isCompleted) joined.complete();
      },
    );
    return (call, joined.future);
  }

  void reportRunning() => executor.report(
    BackgroundTransferStatus(id: id, state: BackgroundTransferState.running),
  );

  for (final stagedStillExists in [false, true]) {
    test(
      'a rejection beats another directory importing the same pin (source exists: $stagedStillExists)',
      () async {
        final firstStore = await open();
        final secondStore = await open(directory: p.join(root.path, 'second'));
        final secondReady = Completer<void>();
        final continueSecond = Completer<void>();
        final discardGate = Completer<void>();
        if (stagedStillExists) executor.discardGate = discardGate.future;
        var entrants = 0;
        TransferJob.prepareImport = (_, prepare) async {
          if (++entrants == 1) {
            await secondReady.future;
            throw LlamaModelException('Injected checksum rejection.');
          }
          if (entrants > 2) return prepare();
          if (stagedStillExists) {
            final verified = await prepare();
            secondReady.complete();
            await continueSecond.future;
            return verified;
          }
          secondReady.complete();
          await continueSecond.future;
          return prepare();
        };
        final options = ModelLoadOptions(sha256: '${sha256.convert(bytes)}');
        final (first, firstJoined) = joining(firstStore, options: options);
        final firstResult = expectLater(
          first,
          throwsModel('Injected checksum rejection'),
        );
        await soon(executor.startedCount(1));
        final (second, secondJoined) = joining(secondStore, options: options);
        final secondResult = expectLater(
          second,
          throwsModel('Injected checksum rejection'),
        );
        // Either store can verify first, and the first one is rejected.
        final anyResult = Future.any([firstResult, secondResult]);
        final bothResults = Future.wait([firstResult, secondResult]);
        reportRunning();
        await soon(Future.wait([firstJoined, secondJoined]));
        executor.complete(id, bytes);
        try {
          if (stagedStillExists) {
            await waitForDiscard();
          } else {
            await soon(anyResult);
          }
          continueSecond.complete();
          await Future.any([
            stagedStillExists ? anyResult : bothResults,
            executor.startedCount(2).then((_) {
              executor.complete(id, bytes);
              fail('Retried a rejected download.');
            }),
          ]).timeout(const Duration(seconds: 3));
        } finally {
          if (!continueSecond.isCompleted) continueSecond.complete();
          discardGate.complete();
          await soon(bothResults);
        }
        expect(executor.started, hasLength(1));
      },
    );
  }

  test(
    'returns a valid file that appeared during failed transfer verification',
    () async {
      final store = await open();
      final paused = Completer<void>();
      final resume = Completer<void>();
      TransferJob.prepareImport = (_, prepare) async {
        paused.complete();
        await resume.future;
        return prepare();
      };
      final pin = sha256.convert(bytes).toString();
      final pending = store.ensure(
        model,
        options: ModelLoadOptions(sha256: pin),
      );
      await soon(executor.startedCount(1));
      executor.complete(id, wrongBytes);
      await soon(paused.future);

      final server = await ModelServer.start({'/model.gguf': bytes});
      addTearDown(server.close);
      final peer = await ModelStore.open(directory: root.path, appId: 'app.b');
      final installed = (await peer.ensure(
        LlamaModel(model.source.withResolvedUri(server.url('/model.gguf'))),
        options: ModelLoadOptions(sha256: pin),
      )).model;
      final original = modelDownloadFileSha256;
      addTearDown(() => modelDownloadFileSha256 = original);
      var cachedHashes = 0;
      modelDownloadFileSha256 = (file, {cancelToken}) async {
        if (file.path == installed.filePath) {
          cachedHashes++;
          await expectStoreLocksFree(store);
        }
        return original(file, cancelToken: cancelToken);
      };
      resume.complete();
      final winner = await pending.timeout(const Duration(seconds: 60));
      expect(winner.model.filePath, installed.filePath);
      expect(winner.model.sha256, pin);
      expect(await cachedFile().readAsBytes(), bytes);
      expect(cachedHashes, 1);
      expect(executor.started, hasLength(1));
      expect(executor.discarded, [id]);
    },
    timeout: const Timeout(Duration(seconds: 90)),
  );

  test(
    'background preferCached replaces an unshared cached checksum mismatch',
    () async {
      final store = await open();
      final manager = DefaultModelDownloadManager(
        defaultCacheDirectory: p.join(root.path, 'files'),
      );
      final incoming = File(p.join(root.path, 'incoming.gguf'))
        ..writeAsBytesSync(bytes);
      final pin = sha256.convert(bytes).toString();
      await manager.importDownloadedFile(
        model.source,
        incoming.path,
        options: ModelLoadOptions(sha256: pin),
      );
      await cachedFile().writeAsBytes(wrongBytes);

      final result = store.ensure(
        model,
        options: ModelLoadOptions(sha256: pin),
      );
      final started = await soon(
        Future.any([
          executor.startedCount(1).then((_) => true),
          result.then((_) => false),
        ]),
      );
      expect(started, isTrue);
      executor.complete(id, bytes);
      expect((await soon(result)).model.sha256, pin);
      expect(await cachedFile().readAsBytes(), bytes);
      expect(executor.started, hasLength(1));
    },
  );

  test(
    'reports a stage copy checksum mismatch even when the original disappears',
    () async {
      final store = await open();
      late File original;
      TransferJob.stageImport = (copy) async {
        await copy();
        await Process.run('chmod', ['u+w', staging.path]);
        await original.delete();
        throw LlamaModelException('Checksum mismatch for staged download.');
      };
      final result = expectLater(
        store.ensure(
          model,
          options: ModelLoadOptions(sha256: sha256.convert(bytes).toString()),
        ),
        throwsModel('Checksum mismatch'),
      );
      await soon(executor.startedCount(1));
      final status = executor.stage(id, bytes);
      original = File(status.filePath!);
      expect((await Process.run('chmod', ['a-w', staging.path])).exitCode, 0);
      try {
        executor.report(status);
        await soon(
          Future.any([
            result,
            executor.startedCount(2).then((_) {
              executor.complete(id, wrongBytes);
              fail(
                'Retried a transfer after the staging copy failed its checksum.',
              );
            }),
          ]),
        );
      } finally {
        await Process.run('chmod', ['u+w', staging.path]);
      }
      expect(executor.started, hasLength(1));
      expect(cachedFile().existsSync(), isFalse);
    },
    skip:
        Platform.isWindows ||
        Process.runSync('id', ['-u']).stdout.toString().trim() == '0',
  );

  test(
    'reports a checksum mismatch when another directory consumes the transfer',
    () async {
      final firstStore = await open();
      final peerStore = await open(directory: p.join(root.path, 'peer'));
      final rejected = Completer<void>();
      final resume = Completer<void>();
      TransferJob.prepareImport = (_, prepare) async {
        try {
          return await prepare();
        } on LlamaModelException {
          rejected.complete();
          await resume.future;
          rethrow;
        }
      };
      final pin = sha256.convert(bytes).toString();
      final (first, firstJoined) = joining(
        firstStore,
        options: ModelLoadOptions(sha256: pin),
      );
      final firstOutcome = expectLater(first, throwsModel('Checksum mismatch'));
      await soon(executor.startedCount(1));
      final (peer, peerJoined) = joining(peerStore);
      reportRunning();
      await soon(Future.wait([firstJoined, peerJoined]));
      executor.complete(id, wrongBytes);
      try {
        await soon(rejected.future);
        expect((await soon(peer)).model.bytes, wrongBytes.length);
        expect(cachedFile().existsSync(), isFalse);
      } finally {
        resume.complete();
      }
      await soon(
        Future.any([
          firstOutcome,
          executor.startedCount(2).then((_) {
            executor.complete(id, wrongBytes);
            fail('Retried a transfer after a checksum mismatch.');
          }),
        ]),
      );
      expect(executor.started, hasLength(1));
    },
  );

  Future<void> pause() =>
      Future<void>.delayed(const Duration(milliseconds: 200));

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

  test('attaches to a running transfer, making sure it is scheduled', () async {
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
    expect(executor.started.single.id, id);
    expect(executor.cancelled, isEmpty);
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
    final (first, firstJoined) = joining(store);
    final (second, secondJoined) = joining(store);
    final calls = [first, second];
    await soon(executor.startedCount(1));
    reportRunning();
    await soon(Future.wait([firstJoined, secondJoined]));
    executor.complete(id, bytes);
    final entries = await soon(Future.wait(calls));
    expect(entries[0].model.filePath, entries[1].model.filePath);
    expect(executor.started, hasLength(1));
  });

  test('two store instances share one transfer', () async {
    final (first, firstJoined) = joining(await open());
    final (second, secondJoined) = joining(await open(appId: 'app.b'));
    await soon(executor.startedCount(1));
    reportRunning();
    await soon(Future.wait([firstJoined, secondJoined]));
    executor.complete(id, bytes);
    final entries = await soon(Future.wait([first, second]));
    expect(await File(entries[1].model.filePath).readAsBytes(), bytes);
    expect(executor.started, hasLength(1));
  });

  test('two calls that both refresh import once', () async {
    final store = await open();
    final options = ModelLoadOptions(cachePolicy: ModelCachePolicy.refresh);
    final (first, firstJoined) = joining(store, options: options);
    final (second, secondJoined) = joining(store, options: options);
    await soon(executor.startedCount(1));
    reportRunning();
    await soon(Future.wait([firstJoined, secondJoined]));
    executor.complete(id, bytes);
    await soon(Future.wait([first, second]));
    expect(executor.started, hasLength(1));
  });

  test(
    'same-directory callers serialize verification of one completion',
    () async {
      final store = await open();
      final preparing = Completer<void>();
      final resume = Completer<void>();
      var attempts = 0;
      TransferJob.prepareImport = (_, prepare) async {
        if (++attempts == 1) preparing.complete();
        await resume.future;
        return prepare();
      };
      final (first, firstJoined) = joining(store);
      final (second, secondJoined) = joining(store);
      await soon(executor.startedCount(1));
      reportRunning();
      await soon(Future.wait([firstJoined, secondJoined]));
      executor.complete(id, bytes);
      try {
        await soon(preparing.future);
        await pause();
        expect(attempts, 1);
      } finally {
        resume.complete();
        await soon(Future.wait([first, second]));
      }
      expect(attempts, 1);
    },
  );

  test('two stores in different directories each get the file', () async {
    final elsewhere = p.join(staging.path, 'other-store');
    final (first, firstJoined) = joining(await open());
    final (second, secondJoined) = joining(await open(directory: elsewhere));
    await soon(executor.startedCount(1));
    reportRunning();
    await soon(Future.wait([firstJoined, secondJoined]));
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
    final (first, firstJoined) = joining(
      store,
      options: ModelLoadOptions(cancelToken: token),
    );
    final cancelled = expectLater(first, throwsState());
    final (kept, keptJoined) = joining(store);
    await soon(executor.startedCount(1));
    reportRunning();
    await soon(Future.wait([firstJoined, keptJoined]));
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
    final both = expectLater(store.ensure(pair), throwsState());
    await soon(executor.startedCount(2));
    await soon(store.release(ModelStore.entryIdFor(pair)));
    expect(executor.cancelled, [pair.projector!.cacheKey]);
    executor.complete(id, bytes);
    await soon(alone);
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

  group('a model with a projector', () {
    final pair = LlamaModel(
      model.source,
      projector: ModelSource.parse('https://models.test/mmproj.gguf'),
    );
    final projectorId = pair.projector!.cacheKey;

    test('schedules both transfers before either completes', () async {
      final call = (await open()).ensure(pair);
      await soon(executor.startedCount(2));
      expect(executor.started.map((r) => r.id), [id, projectorId]);
      executor.complete(projectorId, wrongBytes);
      executor.complete(id, bytes);
      final entry = await soon(call);
      expect(await File(entry.model.filePath).readAsBytes(), bytes);
      expect(await File(entry.projector!.filePath).readAsBytes(), wrongBytes);
      expect(executor.started, hasLength(2));
    });

    test("reports the model's progress, then the projector's", () async {
      final progress = <int>[];
      final call = (await open()).ensure(
        pair,
        onProgress: (p) => progress.add(p.receivedBytes),
      );
      await soon(executor.startedCount(2));
      for (final (transfer, received) in [(projectorId, 2), (id, 1)]) {
        executor.report(
          BackgroundTransferStatus(
            id: transfer,
            state: BackgroundTransferState.running,
            receivedBytes: received,
          ),
        );
      }
      executor.complete(id, bytes);
      await pause();
      executor.complete(projectorId, wrongBytes);
      await soon(call);
      expect(progress, [1, bytes.length, 2, wrongBytes.length]);
    });

    test('cancels the projector transfer when the model fails', () async {
      final store = await open();
      final call = expectLater(store.ensure(pair), throwsModel('HTTP 404'));
      await soon(executor.startedCount(2));
      executor.report(
        BackgroundTransferStatus(
          id: id,
          state: BackgroundTransferState.failed,
          httpStatusCode: 404,
        ),
      );
      await soon(call);
      expect(executor.cancelled, [projectorId]);
      expect(executor.transfers, isEmpty);
      await expectNoReference(store);
    });

    test('keeps both adopted transfers when neither can start', () async {
      final store = await open();
      for (final transfer in [id, projectorId]) {
        executor.transfers[transfer] = BackgroundTransferStatus(
          id: transfer,
          state: BackgroundTransferState.running,
        );
      }
      executor.startError = LlamaStateException('The app is not visible.');
      // The model's refusal arrives first.
      final gate = Completer<void>();
      executor.startGates[projectorId] = gate.future;
      final call = expectLater(store.ensure(pair), throwsState());
      await soon(executor.startedCount(2));
      await pause();
      gate.complete();
      await soon(call);
      expect(executor.cancelled, isEmpty);
      expect(executor.discarded, isEmpty);
      expect(executor.transfers.keys, unorderedEquals([id, projectorId]));
    });

    test('keeps an adopted projector when the model cannot start', () async {
      final store = await open();
      executor.transfers[projectorId] = BackgroundTransferStatus(
        id: projectorId,
        state: BackgroundTransferState.running,
      );
      executor.startErrors[id] = LlamaStateException('The app is not visible.');
      await soon(expectLater(store.ensure(pair), throwsState()));
      expect(executor.cancelled, isEmpty);
      expect(executor.discarded, isNot(contains(projectorId)));
      expect(executor.transfers.keys, [projectorId]);
    });

    test('cancels both when cancelled while waiting for an answer', () async {
      final store = await open();
      for (final transfer in [id, projectorId]) {
        executor.transfers[transfer] = BackgroundTransferStatus(
          id: transfer,
          state: BackgroundTransferState.running,
        );
      }
      executor.startError = LlamaStateException('The app is not visible.');
      final gate = Completer<void>();
      executor.startGates[projectorId] = gate.future;
      final token = ModelDownloadCancelToken();
      final call = expectLater(
        store.ensure(pair, options: ModelLoadOptions(cancelToken: token)),
        throwsState(),
      );
      await soon(executor.startedCount(2));
      await pause();
      token.cancel();
      gate.complete();
      await soon(call);
      expect(executor.cancelled, unorderedEquals([id, projectorId]));
      expect(executor.transfers, isEmpty);
    });

    test('keeps a finished projector when the model cannot move', () async {
      final store = await open();
      Directory(
        p.join(
          store.directory,
          'files',
          model.source.cacheDirectoryName,
          'model.gguf',
          'occupied',
        ),
      ).createSync(recursive: true);
      final call = expectLater(store.ensure(pair), throwsModel('Cannot move'));
      await soon(executor.startedCount(2));
      executor.complete(projectorId, wrongBytes);
      executor.complete(id, bytes);
      await soon(call);
      expect(executor.transfers.keys, containsAll([id, projectorId]));
      expect(executor.cancelled, isEmpty);
    });

    test('cancels both transfers with the cancel token', () async {
      final store = await open();
      final token = ModelDownloadCancelToken();
      final call = expectLater(
        store.ensure(pair, options: ModelLoadOptions(cancelToken: token)),
        throwsState(),
      );
      await soon(executor.startedCount(2));
      token.cancel();
      await soon(call);
      expect(executor.cancelled, unorderedEquals([id, projectorId]));
      expect(executor.transfers, isEmpty);
      await expectNoReference(store);
    });

    test('checks credentials for both files before starting one', () async {
      final gated = LlamaModel(
        model.source,
        projector: ModelSource.parse('https://models.test/m.gguf?sig=hunter2'),
      );
      await expectLater(
        soon((await open()).ensure(gated)),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(executor.started, isEmpty);
    });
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

  /// Holds the lock an import into [store] waits for, until the returned
  /// function is called.
  Future<Future<void> Function()> holdImport(ModelStore store) async {
    final held = Completer<void>();
    final release = Completer<void>();
    final done = StoreLock(p.join(store.directory, 'file-locks', '$id.lock'))
        .run(() async {
          held.complete();
          await release.future;
        });
    await held.future;
    return () {
      release.complete();
      return done;
    };
  }

  test(
    'a locked directory does not queue imports to other directories',
    () async {
      final store = await open();
      final other = await open(directory: p.join(staging.path, 'other-store'));
      final (first, firstJoined) = joining(store);
      await soon(executor.startedCount(1));
      reportRunning();
      await soon(firstJoined);
      final (second, secondJoined) = joining(other);
      await soon(secondJoined);
      final unlock = await holdImport(store);
      executor.complete(id, bytes);
      try {
        await second.timeout(const Duration(seconds: 3));
      } finally {
        await unlock();
        await soon(executor.startedCount(2));
        executor.complete(id, bytes);
        await soon(Future.wait([first, second]));
      }
    },
  );

  group('a slow cancel', () {
    test('after release does not kill the next transfer', () async {
      final store = await open();
      final first = store.ensure(model);
      await soon(executor.startedCount(1));
      executor.complete(id, bytes);
      final entry = await soon(first);
      final gate = Completer<void>();
      executor.cancelGate = gate.future;
      final released = store.release(entry.id);
      await pause();
      final next = store.ensure(model);
      await pause();
      expect(executor.started, hasLength(1));
      gate.complete();
      await soon(released);
      await soon(executor.startedCount(2));
      executor.complete(id, bytes);
      await soon(next);
    });

    test('of an import does not kill the retry', () async {
      final store = await open();
      final token = ModelDownloadCancelToken();
      final cancelled = expectLater(
        store.ensure(model, options: ModelLoadOptions(cancelToken: token)),
        throwsState(),
      );
      await soon(executor.startedCount(1));
      final unlock = await holdImport(store);
      final gate = Completer<void>();
      executor.cancelGate = gate.future;
      executor.complete(id, bytes);
      await pause();
      token.cancel();
      await pause();
      executor.transfers.remove(id);
      await unlock();
      final retry = store.ensure(model);
      await pause();
      expect(executor.started, hasLength(1));
      gate.complete();
      await soon(cancelled);
      await soon(executor.startedCount(2));
      executor.complete(id, bytes);
      await soon(retry);
    });

    test('overlapping a failure does not kill the next transfer', () async {
      final store = await open();
      final token = ModelDownloadCancelToken();
      final failed = expectLater(
        store.ensure(model, options: ModelLoadOptions(cancelToken: token)),
        throwsState(),
      );
      await soon(executor.startedCount(1));
      final discard = Completer<void>();
      final cancel = Completer<void>();
      executor.discardGate = discard.future;
      executor.cancelGate = cancel.future;
      executor.report(
        BackgroundTransferStatus(id: id, state: BackgroundTransferState.failed),
      );
      token.cancel();
      await pause();
      discard.complete();
      await pause();
      final next = store.ensure(model);
      await pause();
      expect(executor.started, hasLength(1));
      cancel.complete();
      await soon(failed);
      await soon(executor.startedCount(2));
      executor.complete(id, bytes);
      await soon(next);
    });

    test('that never answers fails the calls instead of hanging', () async {
      TransferJob.cleanupTimeout = const Duration(milliseconds: 100);
      final store = await open();
      final first = store.ensure(model);
      await soon(executor.startedCount(1));
      executor.complete(id, bytes);
      final entry = await soon(first);
      final gate = Completer<void>();
      executor.cancelGate = gate.future;
      await expectLater(soon(store.release(entry.id)), throwsState());
      await expectLater(soon(store.ensure(model)), throwsState());
      expect(executor.started, hasLength(1));
      await expectNoReference(store);
      gate.complete();
      await pause();
      executor.cancelGate = null;
      final next = store.ensure(model);
      await soon(executor.startedCount(2));
      executor.complete(id, bytes);
      await soon(next);
    });

    test('that throws leaves no dead job', () async {
      final store = await open();
      final first = expectLater(store.ensure(model), throwsState());
      await soon(executor.startedCount(1));
      executor.cancelError = StateError('channel');
      await expectLater(
        soon(store.release(ModelStore.entryIdFor(model))),
        throwsModel('StateError'),
      );
      await soon(first);
      final next = store.ensure(model);
      await soon(executor.startedCount(2));
      executor.complete(id, bytes);
      await soon(next);
    });

    test('of a finished job spares a newer transfer', () async {
      final store = await open();
      final token = ModelDownloadCancelToken();
      final cancelled = expectLater(
        store.ensure(model, options: ModelLoadOptions(cancelToken: token)),
        throwsState(),
      );
      await soon(executor.startedCount(1));
      final unlock = await holdImport(store);
      executor.complete(id, bytes);
      executor.transfers.remove(id);
      final other = (await open(
        directory: p.join(staging.path, 'other-store'),
      )).ensure(model);
      await soon(executor.startedCount(2));
      token.cancel();
      await pause();
      await unlock();
      await soon(cancelled);
      expect(executor.cancelled, isEmpty);
      executor.complete(id, bytes);
      await soon(other);
    });
  });

  for (final background in <bool>[false, true]) {
    test('release drops the reference when another entry is unreadable, '
        '${background ? 'with' : 'without'} an executor', () async {
      final store = await ModelStore.open(
        directory: root.path,
        appId: 'app.a',
        backgroundDownloads: background ? executor : null,
      );
      final server = await ModelServer.start({
        '/model.gguf': bytes,
        '/other.gguf': wrongBytes,
      });
      addTearDown(server.close);
      executor.isSupported = false;
      final entry = await store.ensure(
        LlamaModel(ModelSource.url(server.url('/model.gguf'))),
      );
      final other = await store.ensure(
        LlamaModel(ModelSource.url(server.url('/other.gguf'))),
      );
      executor.isSupported = true;
      final refs = p.join(root.path, 'entries', other.id, 'refs');
      await Process.run('chmod', ['000', refs]);
      addTearDown(() => Process.run('chmod', ['755', refs]));
      await expectLater(
        store.release(entry.id),
        throwsA(isA<FileSystemException>()),
      );
      final own = Directory(p.join(root.path, 'entries', entry.id, 'refs'));
      expect(own.listSync(), isEmpty);
      await Process.run('chmod', ['755', refs]);
    }, skip: Platform.isWindows ? 'needs POSIX permissions' : null);
  }

  for (final (name, other) in <(String, Future<ModelStore> Function())>[
    ('another app', () => open(appId: 'app.b')),
    (
      'another directory',
      () => open(directory: p.join(staging.path, 'other-store')),
    ),
  ]) {
    test('release keeps a transfer $name waits for', () async {
      final store = await open();
      final (mine, mineJoined) = joining(store);
      await soon(executor.startedCount(1));
      final otherStore = await other();
      final (theirs, theirsJoined) = joining(otherStore);
      reportRunning();
      await soon(Future.wait([mineJoined, theirsJoined]));
      await soon(store.release(ModelStore.entryIdFor(model)));
      expect(executor.cancelled, isEmpty);
      // The first directory to import moves the file. The released one must be
      // first: it does not transfer again.
      final unlock = name == 'another directory'
          ? await holdImport(otherStore)
          : null;
      executor.complete(id, bytes);
      final entry = await soon(mine);
      expect(entry.references.map((r) => r.appId), contains('app.a'));
      if (unlock != null) {
        await unlock();
        await soon(executor.startedCount(2));
        executor.complete(id, bytes);
      }
      await soon(theirs);
    });
  }

  test('a throwing onProgress leaves no transfer behind', () async {
    final store = await open();
    final call = expectLater(
      store.ensure(model, onProgress: (_) => throw const FormatException()),
      throwsFormatException,
    );
    await soon(executor.startedCount(1));
    executor.report(
      BackgroundTransferStatus(
        id: id,
        state: BackgroundTransferState.running,
        receivedBytes: 1,
      ),
    );
    await soon(call);
    expect(executor.cancelled, [id]);
    expect(executor.transfers, isEmpty);
    await expectNoReference(store);
  });

  test('a throwing onProgress keeps the transfer others wait for', () async {
    final store = await open();
    final (kept, keptJoined) = joining(store);
    await soon(executor.startedCount(1));
    reportRunning();
    await soon(keptJoined);
    await soon(
      expectLater(
        store.ensure(model, onProgress: (_) => throw const FormatException()),
        throwsFormatException,
      ),
    );
    executor.complete(id, bytes);
    await soon(kept);
    expect(executor.cancelled, isEmpty);
  });

  test('two throwing onProgress calls leave no transfer behind', () async {
    final store = await open();
    final calls = [
      for (var i = 0; i < 2; i++)
        expectLater(
          store.ensure(model, onProgress: (_) => throw const FormatException()),
          throwsFormatException,
        ),
    ];
    await soon(executor.startedCount(1));
    await pause();
    reportRunning();
    await soon(Future.wait(calls));
    expect(executor.cancelled, [id]);
    expect(executor.transfers, isEmpty);
  });

  test('a later cleanup waits for the one still running', () async {
    final store = await open();
    final first = store.ensure(model);
    await soon(executor.startedCount(1));
    executor.complete(id, bytes);
    final entry = await soon(first);
    final gate = Completer<void>();
    executor.cancelGate = gate.future;
    final released = store.release(entry.id);
    await pause();
    executor.cancelGate = null;
    final removed = store.remove(id);
    await pause();
    final next = store.ensure(model);
    await pause();
    expect(executor.started, hasLength(1));
    gate.complete();
    await soon(released);
    await soon(removed);
    await soon(executor.startedCount(2));
    executor.complete(id, bytes);
    await soon(next);
  });

  test('says why a transfer failed when the executor knows', () async {
    final call = expectLater(
      (await open()).ensure(model),
      throwsModel('failed: the server gave up.'),
    );
    await soon(executor.startedCount(1));
    executor.report(
      BackgroundTransferStatus(
        id: id,
        state: BackgroundTransferState.failed,
        failureReason: 'the server gave up',
      ),
    );
    await soon(call);
  });

  test(
    'a release during a refresh that then fails leaves no reference',
    () async {
      final store = await open();
      executor.stage(id, bytes);
      final entry = await soon(store.ensure(model));
      final call = expectLater(
        store.ensure(
          model,
          options: ModelLoadOptions(cachePolicy: ModelCachePolicy.refresh),
        ),
        throwsState(),
      );
      await soon(executor.startedCount(1));
      await soon(store.release(entry.id));
      await soon(call);
      await expectNoReference(store);
    },
  );

  test('an older job does not discard the transfer of a newer one', () async {
    final store = await open();
    final mine = store.ensure(model);
    await soon(executor.startedCount(1));
    final unlock = await holdImport(store);
    executor.complete(id, bytes);
    executor.transfers.remove(id);
    final other = (await open(
      directory: p.join(staging.path, 'other-store'),
    )).ensure(model);
    await soon(executor.startedCount(2));
    executor.discarded.clear();
    await unlock();
    await soon(mine);
    expect(executor.discarded, isEmpty);
    executor.complete(id, bytes);
    await soon(other);
  });

  test('fails when a leftover transfer cannot be discarded', () async {
    executor.transfers[id] = BackgroundTransferStatus(
      id: id,
      state: BackgroundTransferState.failed,
    );
    executor.discardError = StateError('channel');
    await expectLater(
      soon((await open()).ensure(model)),
      throwsModel('StateError'),
    );
    expect(executor.started, isEmpty);
  });

  test('a rejected digest does not reject another caller', () async {
    final store = await open();
    final (wrong, wrongJoined) = joining(
      store,
      options: ModelLoadOptions(sha256: '${sha256.convert(wrongBytes)}'),
    );
    final rejected = expectLater(wrong, throwsModel('Checksum'));
    final (right, rightJoined) = joining(
      store,
      options: ModelLoadOptions(sha256: '${sha256.convert(bytes)}'),
    );
    await soon(executor.startedCount(1));
    reportRunning();
    await soon(Future.wait([wrongJoined, rightJoined]));
    executor.complete(id, bytes);
    await soon(rejected);
    await soon(executor.startedCount(2));
    executor.complete(id, bytes);
    await soon(right);
  });

  for (final releasedFirstFile in <bool>[false, true]) {
    test('a foreground ensure released while downloading '
        '${releasedFirstFile ? 'fails when a file is gone' : 'keeps its '
                  'reference'}', () async {
      final server = await ModelServer.start({
        '/model.gguf': bytes,
        '/mmproj.gguf': wrongBytes,
      });
      addTearDown(server.close);
      final gate = Completer<void>();
      final held = releasedFirstFile ? '/mmproj.gguf' : '/model.gguf';
      server.gates[held] = gate.future;
      final store = await ModelStore.open(directory: root.path, appId: 'app.a');
      final served = LlamaModel(
        ModelSource.url(server.url('/model.gguf')),
        projector: releasedFirstFile
            ? ModelSource.url(server.url('/mmproj.gguf'))
            : null,
      );
      final call = store.ensure(served);
      final outcome = releasedFirstFile
          ? expectLater(call, throwsState())
          : expectLater(call, completes);
      while (server.requests[held] == null) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      // Throws once the download has a partial file to keep.
      await store
          .release(ModelStore.entryIdFor(served))
          .onError<ModelCacheEntryInUseException>((_, _) {});
      gate.complete();
      await soon(outcome);
      final entries = await store.entries();
      expect([
        for (final entry in entries) ...entry.references.map((r) => r.appId),
      ], releasedFirstFile ? isEmpty : ['app.a']);
    });
  }

  test('two calls with one wrong digest download once', () async {
    final store = await open();
    final options = ModelLoadOptions(sha256: '${sha256.convert(bytes)}');
    final waiting = [joining(store, options: options)];
    waiting.add(joining(store, options: options));
    final calls = [
      for (final (call, _) in waiting)
        expectLater(call, throwsModel('Checksum')),
    ];
    await soon(executor.startedCount(1));
    reportRunning();
    await soon(Future.wait([for (final (_, joined) in waiting) joined]));
    executor.complete(id, wrongBytes);
    await soon(Future.wait(calls));
    expect(executor.started, hasLength(1));
  });

  test('keeps a completion reported while statuses is read', () async {
    executor.transfers[id] = BackgroundTransferStatus(
      id: id,
      state: BackgroundTransferState.running,
    );
    final gate = Completer<void>();
    executor.statusesGate = gate.future;
    final call = (await open(
      allowCredentials: true,
    )).ensure(model, options: ModelLoadOptions(bearerToken: 'tok3n'));
    await soon(executor.statusesRead);
    executor.complete(id, bytes);
    gate.complete();
    await soon(call);
    expect(executor.started, isEmpty);
  });

  test('ignores what is reported about another transfer', () async {
    final call = (await open()).ensure(model);
    var settled = false;
    unawaited(call.then((_) => settled = true, onError: (_) => settled = true));
    await soon(executor.startedCount(1));
    executor.report(
      const BackgroundTransferStatus(
        id: 'another',
        state: BackgroundTransferState.failed,
      ),
    );
    await pause();
    expect(settled, isFalse);
    executor.complete(id, bytes);
    await soon(call);
  });

  test('rejects a file shorter than the reported size', () async {
    final call = expectLater(
      (await open()).ensure(model),
      throwsModel('expected'),
    );
    await soon(executor.startedCount(1));
    final staged = executor.stage(id, bytes);
    executor.report(
      BackgroundTransferStatus(
        id: id,
        state: BackgroundTransferState.completed,
        filePath: staged.filePath,
        totalBytes: bytes.length + 1,
      ),
    );
    await soon(call);
    expect(executor.discarded, [id]);
  });

  test('records the validators the transfer reports', () async {
    final call = (await open()).ensure(model);
    await soon(executor.startedCount(1));
    final staged = executor.stage(id, bytes);
    executor.report(
      BackgroundTransferStatus(
        id: id,
        state: BackgroundTransferState.completed,
        filePath: staged.filePath,
        etag: '"v1"',
        lastModified: 'Mon, 28 Dec 2026 00:00:00 GMT',
      ),
    );
    final entry = await soon(call);
    expect(entry.model.etag, '"v1"');
    expect(entry.model.lastModified, 'Mon, 28 Dec 2026 00:00:00 GMT');
  });

  test(
    'keeps the staged file when reading the cache leases fails',
    () async {
      final windows = modelCacheWaitsForReaders;
      modelCacheWaitsForReaders = true;
      addTearDown(() => modelCacheWaitsForReaders = windows);
      final store = await open();
      final leases = cachedModelReadLeases(cachedFile().parent)
        ..createSync(recursive: true);
      expect(Process.runSync('chmod', ['a-r', leases.path]).exitCode, 0);
      addTearDown(() => Process.runSync('chmod', ['u+r', leases.path]));

      final outcome = expectLater(
        store.ensure(model),
        throwsModel('read lease'),
      );
      await soon(executor.startedCount(1));
      executor.complete(id, bytes);
      await soon(outcome);
      expect(executor.discarded, isEmpty);

      expect(Process.runSync('chmod', ['u+r', leases.path]).exitCode, 0);
      final entry = await soon(store.ensure(model));
      expect(await File(entry.model.filePath).readAsBytes(), bytes);
      expect(executor.started, hasLength(1));
    },
    skip:
        Platform.isWindows ||
            Process.runSync('id', ['-u']).stdout.toString().trim() == '0'
        ? 'requires POSIX permissions without root privileges'
        : false,
  );

  test('keeps the staged file when it cannot be moved', () async {
    final store = await open();
    final blocked = Directory(
      p.join(
        store.directory,
        'files',
        model.source.cacheDirectoryName,
        'model.gguf',
        'occupied',
      ),
    )..createSync(recursive: true);
    final call = expectLater(store.ensure(model), throwsModel('Cannot move'));
    await soon(executor.startedCount(1));
    executor.complete(id, bytes);
    await soon(call);
    expect(executor.discarded, isEmpty);
    blocked.parent.deleteSync(recursive: true);
    await soon(store.ensure(model));
    expect(executor.started, hasLength(1));
  });

  test('does not restart a transfer released before its import', () async {
    final store = await open();
    final call = expectLater(store.ensure(model), throwsState());
    await soon(executor.startedCount(1));
    final unlock = await holdImport(store);
    executor.complete(id, bytes);
    await pause();
    await soon(store.release(ModelStore.entryIdFor(model)));
    await unlock();
    await soon(call);
    expect(executor.started, hasLength(1));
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

final class _SystemIO extends IOOverrides {}

final class _AfterUnlockFile implements File {
  _AfterUnlockFile(this._file, this._afterUnlock);

  final File _file;
  final Future<void> Function() _afterUnlock;

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      _AfterUnlockHandle(await _file.open(mode: mode), _afterUnlock);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _AfterUnlockHandle implements RandomAccessFile {
  _AfterUnlockHandle(this._handle, this._afterUnlock);

  final RandomAccessFile _handle;
  final Future<void> Function() _afterUnlock;

  @override
  Future<RandomAccessFile> lock([
    FileLock mode = FileLock.exclusive,
    int start = 0,
    int end = -1,
  ]) => _handle.lock(mode, start, end);

  @override
  Future<RandomAccessFile> unlock([int start = 0, int end = -1]) async {
    await _handle.unlock(start, end);
    await _afterUnlock();
    return this;
  }

  @override
  Future<void> close() => _handle.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String _dartExecutable() {
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    return p.join(flutterRoot, 'bin', Platform.isWindows ? 'dart.bat' : 'dart');
  }
  return 'dart';
}
