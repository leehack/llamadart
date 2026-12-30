@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart';
// ignore: implementation_imports
import 'package:llamadart/src/platform/io/model_cache_read_lease.dart';
// ignore: implementation_imports
import 'package:llamadart/src/platform/io/model_file_sha256.dart';
import 'package:llamadart_model_store/llamadart_model_store.dart';
import 'package:path/path.dart' as p;

import 'support/model_server.dart';

void main() {
  late Directory root;
  late ModelServer server;
  late LlamaModel pair;

  final modelBytes = List<int>.generate(4096, (i) => i % 251);
  final projectorBytes = List<int>.generate(1024, (i) => i % 13);
  final otherBytes = List<int>.generate(2048, (i) => i % 7);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('model_store_test_');
    server = await ModelServer.start(<String, List<int>>{
      '/model.gguf': modelBytes,
      '/mmproj.gguf': projectorBytes,
      '/other.gguf': otherBytes,
    });
    pair = LlamaModel(
      ModelSource.url(server.url('/model.gguf')),
      projector: ModelSource.url(server.url('/mmproj.gguf')),
    );
  });

  tearDown(() async {
    await server.close();
    await root.delete(recursive: true);
  });

  Future<ModelStore> open(String appId) =>
      ModelStore.open(directory: root.path, appId: appId);

  LlamaModel single(String path) =>
      LlamaModel(ModelSource.url(server.url(path)));

  /// The reference files of [model]'s entry.
  List<String> referenceFiles(LlamaModel model) {
    final refs = Directory(
      p.join(root.path, 'entries', ModelStore.entryIdFor(model), 'refs'),
    );
    // Leaves out the temporary files of writes in progress.
    return refs.existsSync()
        ? [
            for (final file in refs.listSync())
              if (p.extension(file.path) == '.json') p.basename(file.path),
          ]
        : <String>[];
  }

  /// The contents of the single reference file of [model]'s entry.
  String referenceContents(LlamaModel model) => File(
    p.join(
      root.path,
      'entries',
      ModelStore.entryIdFor(model),
      'refs',
      referenceFiles(model).single,
    ),
  ).readAsStringSync();

  File metadata(ModelCacheEntry file) =>
      File(p.join(p.dirname(file.filePath), 'metadata.json'));

  /// Marks [file] as last used two days ago in its cache metadata.
  Future<void> age(ModelCacheEntry file) async {
    final fileMetadata = metadata(file);
    final json = jsonDecode(await fileMetadata.readAsString()) as Map;
    json['updated_at'] = DateTime.now()
        .toUtc()
        .subtract(const Duration(days: 2))
        .toIso8601String();
    await fileMetadata.writeAsString(jsonEncode(json));
  }

  Future<List<String>> storeFileNames() async =>
      [for (final file in await (await open('inspector')).list()) file.fileName]
        ..sort();

  /// Releases the entry [id] for [appId] from another process.
  Future<void> releaseInAnotherProcess(String appId, String id) async {
    final result = await Process.run(_dartExecutable(), [
      'test/support/release_entry.dart',
      root.path,
      appId,
      id,
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
  }

  group('after the store directory moves', () {
    Future<void> moveStore() async {
      final previous = root;
      final moved = '${root.path}_moved';
      await previous.rename(moved);
      root = Directory(moved);
    }

    test('inventory and final release work before another ensure', () async {
      final a = await open('app.a');
      final entry = await a.ensure(pair);
      await (await open('app.b')).ensure(pair);
      await moveStore();
      final movedA = await open('app.a');
      final movedB = await open('app.b');
      final listed = (await movedA.entries()).single;
      final files = await movedA.list();
      expect(files, hasLength(2));
      expect(listed.id, entry.id);
      expect(listed.references.map((r) => r.appId).toSet(), {'app.a', 'app.b'});
      for (final file in [listed.model, listed.projector!]) {
        expect(p.isWithin(movedA.directory, file.filePath), isTrue);
        expect((await movedA.get(file.cacheKey))?.filePath, file.filePath);
      }
      await movedA.release(entry.id);
      expect(File(listed.model.filePath).existsSync(), isTrue);
      expect(await movedA.prune(maxBytes: 0), isEmpty);
      await movedB.release(entry.id);
      expect(File(listed.model.filePath).existsSync(), isFalse);
      expect(File(listed.projector!.filePath).existsSync(), isFalse);
      expect(await movedB.entries(), isEmpty);
      expect(server.requests['/model.gguf'], 1);
      expect(server.requests['/mmproj.gguf'], 1);
    });

    test('prune collects relocated unreferenced files before ensure', () async {
      final a = await open('app.a');
      final entry = await a.ensure(pair);
      final refs = Directory(p.join(root.path, 'entries', entry.id, 'refs'));
      await refs.delete(recursive: true);
      await moveStore();
      final moved = await open('collector');
      final files = await moved.list();
      expect((await moved.prune(maxBytes: 0)).map((e) => e.fileName).toSet(), {
        'model.gguf',
        'mmproj.gguf',
      });
      for (final file in files) {
        expect(File(file.filePath).existsSync(), isFalse);
      }
      expect(await moved.entries(), isEmpty);
      expect(server.requests['/model.gguf'], 1);
      expect(server.requests['/mmproj.gguf'], 1);
    });
  });

  group('file digests', () {
    final modelHash = sha256.convert(modelBytes).toString();
    final projectorHash = sha256.convert(projectorBytes).toString();
    final wrongHash = sha256.convert(otherBytes).toString();

    test('pins both files and records normalized digests', () async {
      final store = await open('app.a');
      final entry = await store.ensure(
        pair,
        options: ModelLoadOptions(sha256: modelHash.toUpperCase()),
        projectorSha256: projectorHash.toUpperCase(),
      );

      final listed = (await store.entries()).single;
      expect(entry.model.sha256, modelHash);
      expect(entry.projector!.sha256, projectorHash);
      expect(listed.model.sha256, modelHash);
      expect(listed.projector!.sha256, projectorHash);
      expect(
        jsonDecode(await metadata(entry.model).readAsString())['sha256'],
        modelHash,
      );
      expect(
        jsonDecode(await metadata(entry.projector!).readAsString())['sha256'],
        projectorHash,
      );
    });

    for (final pinModel in [true, false]) {
      test('pins only the ${pinModel ? 'model' : 'projector'}', () async {
        final store = await open('app.a');
        final entry = await store.ensure(
          pair,
          options: ModelLoadOptions(sha256: pinModel ? modelHash : null),
          projectorSha256: pinModel ? null : projectorHash,
        );

        expect(entry.model.sha256, pinModel ? modelHash : null);
        expect(entry.projector!.sha256, pinModel ? null : projectorHash);
      });
    }

    test(
      'rejects invalid projector arguments before touching the store',
      () async {
        final store = await open('app.a');
        for (final (model, digest) in [
          (single('/model.gguf'), projectorHash),
          (pair, 'a' * 63),
          (pair, 'g' * 64),
        ]) {
          await expectLater(
            store.ensure(model, projectorSha256: digest),
            throwsA(
              isA<LlamaArgumentException>().having(
                (e) => e.name,
                'argument',
                'projectorSha256',
              ),
            ),
          );
        }

        expect(server.requests, isEmpty);
        expect(Directory(p.join(root.path, 'entries')).listSync(), isEmpty);
      },
    );

    test('a wrong projector digest rolls back the reference', () async {
      final store = await open('app.a');

      await expectLater(
        store.ensure(pair, projectorSha256: wrongHash),
        throwsA(isA<LlamaModelException>()),
      );

      expect(server.requests, {'/model.gguf': 1, '/mmproj.gguf': 1});
      expect(referenceFiles(pair), isEmpty);
      expect(await storeFileNames(), ['model.gguf']);
      final projector = pair.projector!;
      expect(
        await File(
          p.join(
            root.path,
            'files',
            projector.cacheDirectoryName,
            projector.fileName,
          ),
        ).exists(),
        isFalse,
      );
      expect(await store.entries(), isEmpty);
    });

    test('pins an existing pair without re-downloading either file', () async {
      await (await open('app.a')).ensure(pair);
      final b = await open('app.b');
      final entry = await b.ensure(
        pair,
        options: ModelLoadOptions(sha256: modelHash),
        projectorSha256: projectorHash,
      );

      expect(entry.model.sha256, modelHash);
      expect(entry.projector!.sha256, projectorHash);
      expect(
        entry.references.map((r) => r.appId),
        unorderedEquals(['app.a', 'app.b']),
      );
      expect((await b.entries()).single.projector!.sha256, projectorHash);
      expect(server.requests, {'/model.gguf': 1, '/mmproj.gguf': 1});
    });

    for (final policy in [
      ModelCachePolicy.preferCached,
      ModelCachePolicy.cacheOnly,
    ]) {
      test(
        '${policy.name} handles a corrupt projector without other app references',
        () async {
          final store = await open('app.a');
          final entry = await store.ensure(pair);
          final projector = File(entry.projector!.filePath);
          await projector.writeAsBytes(_corrupt(projectorBytes));
          final ensured = store.ensure(
            pair,
            options: ModelLoadOptions(cachePolicy: policy, sha256: modelHash),
            projectorSha256: projectorHash,
          );

          if (policy == ModelCachePolicy.cacheOnly) {
            await expectLater(ensured, throwsA(isA<LlamaStateException>()));
            expect(await projector.exists(), isFalse);
            expect(server.requests['/mmproj.gguf'], 1);
          } else {
            expect((await ensured).projector!.sha256, projectorHash);
            expect(await projector.readAsBytes(), projectorBytes);
            expect(server.requests['/mmproj.gguf'], 2);
          }
          expect(server.requests['/model.gguf'], 1);
          expect(referenceFiles(pair), hasLength(1));
        },
      );
    }

    test(
      'rechecks a cooperating store publication with identical file stats',
      () async {
        final model = single('/model.gguf');
        final a = await open('app.a');
        final b = await open('app.b');
        final entry = await a.ensure(model);
        final file = File(entry.model.filePath);
        final before = await file.stat();
        final replacement = _corrupt(modelBytes);
        final original = modelDownloadFileSha256;
        addTearDown(() => modelDownloadFileSha256 = original);
        var hashes = 0;
        modelDownloadFileSha256 = (candidate, {cancelToken}) async {
          final digest = await original(candidate, cancelToken: cancelToken);
          expect(candidate.path, file.path);
          if (++hashes == 1) {
            server.replace('/model.gguf', replacement);
            await a.ensure(
              model,
              options: ModelLoadOptions(cachePolicy: ModelCachePolicy.refresh),
            );
            await file.setLastModified(before.modified);
          }
          return digest;
        };
        final system = IOOverrides.current ?? _SystemIO();
        await expectLater(
          IOOverrides.runZoned(
            () => b.ensure(
              model,
              options: ModelLoadOptions(
                cachePolicy: ModelCachePolicy.cacheOnly,
                sha256: modelHash,
              ),
            ),
            stat: (name) async =>
                name == file.path ? before : system.stat(name),
          ),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              contains('differs from the shared file'),
            ),
          ),
        );
        expect(await file.readAsBytes(), replacement);
        expect(hashes, 2);
        expect(server.requests['/model.gguf'], 2);
      },
      testOn: '!windows',
    );

    for (final shared in [false, true]) {
      for (final policy in [
        ModelCachePolicy.cacheOnly,
        ModelCachePolicy.preferCached,
        ModelCachePolicy.refresh,
      ]) {
        test(
          'counts cached hashes for ${policy.name} (shared: $shared)',
          () async {
            final model = single('/model.gguf');
            final owner = await open('app.a');
            final entry = await owner.ensure(
              model,
              options: ModelLoadOptions(sha256: modelHash),
            );
            final reader = shared ? await open('app.b') : owner;
            final hasher = modelDownloadFileSha256;
            addTearDown(() => modelDownloadFileSha256 = hasher);
            final paths = <String>[];
            modelDownloadFileSha256 = (file, {cancelToken}) {
              paths.add(file.path);
              return hasher(file, cancelToken: cancelToken);
            };
            final result = await reader.ensure(
              model,
              options: ModelLoadOptions(cachePolicy: policy, sha256: modelHash),
            );
            expect(result.model.sha256, modelHash);
            if (policy == ModelCachePolicy.refresh) {
              expect(paths, [
                if (shared) entry.model.filePath,
                isNot(entry.model.filePath),
              ]);
              expect(server.requests['/model.gguf'], 2);
            } else {
              expect(paths, [entry.model.filePath]);
              expect(server.requests['/model.gguf'], 1);
            }
          },
        );
      }
    }

    test(
      'a Windows publisher waits for a cached reader before replacing the file',
      () async {
        final windows = modelCacheWaitsForReaders;
        modelCacheWaitsForReaders = true;
        addTearDown(() => modelCacheWaitsForReaders = windows);
        final writer = DefaultModelDownloadManager(
          defaultCacheDirectory: p.join(root.path, 'files'),
        );
        final model = single('/model.gguf');
        final store = await open('app.a');
        final entry = await store.ensure(
          model,
          options: ModelLoadOptions(sha256: modelHash),
        );
        final beganHash = Completer<void>();
        final releaseHash = Completer<void>();
        final hasher = modelDownloadFileSha256;
        addTearDown(() => modelDownloadFileSha256 = hasher);
        modelDownloadFileSha256 = (file, {cancelToken}) async {
          if (file.path == entry.model.filePath && !beganHash.isCompleted) {
            beganHash.complete();
            await releaseHash.future;
          }
          return hasher(file, cancelToken: cancelToken);
        };
        final reading = store.ensure(
          model,
          options: ModelLoadOptions(cachePolicy: ModelCachePolicy.cacheOnly),
        );
        await beganHash.future.timeout(const Duration(seconds: 15));
        var finished = false;
        final writing = writer
            .ensureModel(
              model.source,
              options: ModelLoadOptions(
                cachePolicy: ModelCachePolicy.refresh,
                maxRetries: 0,
              ),
            )
            .whenComplete(() => finished = true);
        // Listen before checking that the writer is still pending.
        final completed = Future.wait([reading, writing]);
        try {
          final watch = Stopwatch()..start();
          while (server.requests['/model.gguf'] != 2 &&
              watch.elapsed < const Duration(seconds: 10)) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
          expect(server.requests['/model.gguf'], 2);
          await Future<void>.delayed(const Duration(milliseconds: 250));
          expect(finished, isFalse);
        } finally {
          releaseHash.complete();
          await completed.timeout(const Duration(seconds: 20));
        }
        expect(finished, isTrue);
        expect(File(entry.model.filePath).readAsBytesSync(), modelBytes);
      },
      timeout: const Timeout(Duration(seconds: 60)),
    );

    test(
      'a shared snapshot leases the file against core removal during its hash',
      () async {
        final model = single('/model.gguf');
        final owner = await open('app.a');
        final reader = await open('app.b');
        final existing = await owner.ensure(
          model,
          options: ModelLoadOptions(sha256: modelHash),
        );
        final core = DefaultModelDownloadManager(
          defaultCacheDirectory: p.join(root.path, 'files'),
        );
        final original = modelDownloadFileSha256;
        addTearDown(() => modelDownloadFileSha256 = original);
        var hashes = 0;
        modelDownloadFileSha256 = (file, {cancelToken}) async {
          expect(file.path, existing.model.filePath);
          hashes++;
          await expectLater(
            core.remove(model.source.cacheKey),
            throwsA(isA<ModelCacheEntryInUseException>()),
          );
          return original(file, cancelToken: cancelToken);
        };
        final hit = await reader.ensure(
          model,
          options: ModelLoadOptions(cachePolicy: ModelCachePolicy.cacheOnly),
        );
        expect(hit.model.sha256, modelHash);
        expect(hashes, 1);
        expect(server.requests['/model.gguf'], 1);
      },
    );

    test(
      'an active store reference protects a cached hash from peer cleanup',
      () async {
        final model = single('/model.gguf');
        final a = await open('app.a');
        final b = await open('app.b');
        final existing = await a.ensure(
          model,
          options: ModelLoadOptions(sha256: modelHash),
        );
        final hasher = modelDownloadFileSha256;
        addTearDown(() => modelDownloadFileSha256 = hasher);
        var hashes = 0;
        modelDownloadFileSha256 = (file, {cancelToken}) async {
          hashes++;
          expect(referenceFiles(model), hasLength(2));
          await expectLater(
            a.remove(model.source.cacheKey),
            throwsA(isA<ModelCacheEntryInUseException>()),
          );
          await expectLater(
            a.clear(),
            throwsA(isA<ModelCacheEntryInUseException>()),
          );
          expect(await a.prune(maxBytes: 0), isEmpty);
          expect(await file.exists(), isTrue);
          return hasher(file, cancelToken: cancelToken);
        };
        final hit = await b.ensure(
          model,
          options: ModelLoadOptions(cachePolicy: ModelCachePolicy.cacheOnly),
        );
        expect(hit.model.filePath, existing.model.filePath);
        expect(hit.references.map((r) => r.appId), ['app.b']);
        expect(hashes, 1);
        expect(server.requests['/model.gguf'], 1);
      },
    );

    for (final mutation in ['remove', 'unreadable']) {
      test(
        'a shared cached file handles $mutation during lock-free verification',
        () async {
          final model = single('/model.gguf');
          final a = await open('app.a');
          final b = await open('app.b');
          final entry = await a.ensure(
            model,
            options: ModelLoadOptions(sha256: modelHash),
          );
          final file = File(entry.model.filePath);
          final original = modelDownloadFileSha256;
          addTearDown(() => modelDownloadFileSha256 = original);
          var hashes = 0;
          modelDownloadFileSha256 = (candidate, {cancelToken}) async {
            hashes++;
            if (mutation == 'unreadable') {
              throw const FileSystemException(
                'permission denied',
                '',
                OSError('permission denied', 13),
              );
            }
            final digest = await original(candidate, cancelToken: cancelToken);
            await candidate.delete();
            return digest;
          };
          await expectLater(
            b.ensure(
              model,
              options: ModelLoadOptions(
                cachePolicy: ModelCachePolicy.cacheOnly,
              ),
            ),
            mutation == 'remove'
                ? throwsA(isA<LlamaStateException>())
                : throwsA(
                    isA<LlamaModelException>().having(
                      (error) => error.message,
                      'message',
                      contains('Cannot verify the shared file'),
                    ),
                  ),
          );
          expect(hashes, 1);
          expect(file.existsSync(), mutation == 'unreadable');
          expect(server.requests['/model.gguf'], 1);
        },
      );
    }

    for (final pinned in [true, false]) {
      test(
        'refuses a conflicting digest for a shared ${pinned ? 'pinned' : 'unpinned'} model',
        () async {
          final model = single('/model.gguf');
          final a = await open('app.a');
          final b = await open('app.b');
          final entry = await a.ensure(
            model,
            options: ModelLoadOptions(sha256: pinned ? modelHash : null),
          );
          final before = await metadata(entry.model).readAsString();

          await expectLater(
            b.ensure(model, options: ModelLoadOptions(sha256: wrongHash)),
            throwsA(
              isA<LlamaModelException>().having(
                (error) => error.message,
                'message',
                allOf(
                  contains('requested SHA-256 differs from the shared file'),
                  contains('model.gguf'),
                  pinned
                      ? isNot(contains('release the model'))
                      : contains(
                          'If it is correct, the file is corrupt or outdated: '
                          'release the model in the other apps',
                        ),
                  isNot(contains(root.path)),
                ),
              ),
            ),
          );

          expect(await File(entry.model.filePath).readAsBytes(), modelBytes);
          expect(await metadata(entry.model).readAsString(), before);
          expect((await a.entries()).single.references.map((r) => r.appId), [
            'app.a',
          ]);
          expect(server.requests['/model.gguf'], 1);
        },
      );
    }

    test(
      'keeps a corrupt shared pin and rolls back to an earlier reference',
      () async {
        final model = single('/model.gguf');
        final a = await open('app.a');
        final b = await open('app.b');
        final entry = await a.ensure(
          model,
          options: ModelLoadOptions(sha256: modelHash),
        );
        await b.ensure(model);
        final refs = Directory(p.join(root.path, 'entries', entry.id, 'refs'));
        final priorRefs = {
          for (final entity in refs.listSync())
            entity.path: File(entity.path).readAsStringSync(),
        };
        final before = await metadata(entry.model).readAsString();
        final file = File(entry.model.filePath);
        final corrupt = _corrupt(modelBytes);
        await file.writeAsBytes(corrupt);
        server.replace('/model.gguf', otherBytes);

        await expectLater(
          b.ensure(model),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('shared file "model.gguf" fails its recorded SHA-256'),
                contains('Release the model in the other apps'),
                isNot(contains(root.path)),
              ),
            ),
          ),
        );

        expect(await file.readAsBytes(), corrupt);
        expect(await metadata(entry.model).readAsString(), before);
        expect(server.requests['/model.gguf'], 1);
        expect({
          for (final entity in refs.listSync())
            entity.path: File(entity.path).readAsStringSync(),
        }, priorRefs);
      },
    );

    test('protects a pinned projector shared by different entries', () async {
      final a = await open('app.a');
      final b = await open('app.b');
      final entry = await a.ensure(pair, projectorSha256: projectorHash);
      final otherPair = LlamaModel(
        single('/other.gguf').source,
        projector: pair.projector,
      );
      final before = await metadata(entry.projector!).readAsString();

      await expectLater(
        b.ensure(otherPair, projectorSha256: wrongHash),
        throwsA(isA<LlamaModelException>()),
      );

      expect(referenceFiles(otherPair), isEmpty);
      expect(
        await File(entry.projector!.filePath).readAsBytes(),
        projectorBytes,
      );
      expect(await metadata(entry.projector!).readAsString(), before);
      expect(server.requests['/mmproj.gguf'], 1);
    });

    test('re-downloads a missing shared file with stale metadata', () async {
      final model = single('/model.gguf');
      final a = await open('app.a');
      final b = await open('app.b');
      final initial = await a.ensure(model);
      await File(initial.model.filePath).delete();
      expect(await metadata(initial.model).exists(), isTrue);

      final repaired = await b.ensure(model);

      expect(await File(repaired.model.filePath).readAsBytes(), modelBytes);
      expect(
        repaired.references.map((ref) => ref.appId),
        unorderedEquals(['app.a', 'app.b']),
      );
      expect(server.requests['/model.gguf'], 2);
    });

    for (final pin in <String?>[null, modelHash, wrongHash]) {
      test(
        'recovers shared bytes without metadata (pin: ${pin == null
            ? 'none'
            : pin == modelHash
            ? 'matching'
            : 'wrong'})',
        () async {
          final model = single('/model.gguf');
          final a = await open('app.a');
          final b = await open('app.b');
          final initial = await a.ensure(model);
          final sidecar = metadata(initial.model);
          await sidecar.delete();

          final loaded = b.ensure(
            model,
            options: ModelLoadOptions(sha256: pin),
          );
          if (pin == wrongHash) {
            await expectLater(loaded, throwsA(isA<LlamaModelException>()));
            expect(await sidecar.exists(), isFalse);
            expect(referenceFiles(model), hasLength(1));
          } else {
            expect((await loaded).model.sha256, pin);
            expect(await sidecar.exists(), isTrue);
            expect(referenceFiles(model), hasLength(2));
          }
          expect(await File(initial.model.filePath).readAsBytes(), modelBytes);
          expect(server.requests['/model.gguf'], 1);
        },
      );
    }

    for (final invalid in <Object>['invalid sha256', 123]) {
      test(
        'ignores a malformed shared digest (${invalid.runtimeType})',
        () async {
          final model = single('/model.gguf');
          final a = await open('app.a');
          final b = await open('app.b');
          final initial = await a.ensure(model);
          final sidecar = metadata(initial.model);
          final json = jsonDecode(await sidecar.readAsString()) as Map;
          await sidecar.writeAsString(jsonEncode(json..['sha256'] = invalid));

          final loaded = await b.ensure(model);

          expect(loaded.model.sha256, isNull);
          expect(await File(loaded.model.filePath).readAsBytes(), modelBytes);
          expect(jsonDecode(await sidecar.readAsString())['sha256'], isNull);
          expect(server.requests['/model.gguf'], 1);
        },
      );
    }

    test('a truncated unpinned shared file is preserved', () async {
      final model = single('/model.gguf');
      final a = await open('app.a');
      final b = await open('app.b');
      final entry = await a.ensure(model);
      final file = File(entry.model.filePath);
      final truncated = modelBytes.sublist(0, 5);
      await file.writeAsBytes(truncated);
      final before = await metadata(entry.model).readAsString();

      await expectLater(
        b.ensure(model),
        throwsA(
          isA<LlamaModelException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('Release the model in the other apps'),
              contains('model.gguf'),
              isNot(contains(root.path)),
            ),
          ),
        ),
      );

      expect(await file.readAsBytes(), truncated);
      expect(await metadata(entry.model).readAsString(), before);
      expect(referenceFiles(model), hasLength(1));
      expect(server.requests['/model.gguf'], 1);
    });

    test(
      'an unreadable referenced entry protects its file from a digest mismatch',
      () async {
        final a = await open('app.a');
        final b = await open('app.b');
        final entry = await a.ensure(pair);
        final manifest = File(
          p.join(root.path, 'entries', entry.id, 'entry.json'),
        );
        await manifest.writeAsString('invalid');
        final model = single('/model.gguf');
        final before = await metadata(entry.model).readAsString();

        await expectLater(
          b.ensure(model, options: ModelLoadOptions(sha256: wrongHash)),
          throwsA(isA<LlamaModelException>()),
        );

        expect(await File(entry.model.filePath).readAsBytes(), modelBytes);
        expect(await metadata(entry.model).readAsString(), before);
        expect(referenceFiles(pair), hasLength(1));
        expect(referenceFiles(model), isEmpty);
        expect(server.requests['/model.gguf'], 1);
      },
    );

    test('an unpinned refresh still verifies the shared model pin', () async {
      final model = single('/model.gguf');
      final a = await open('app.a');
      final b = await open('app.b');
      final entry = await a.ensure(
        model,
        options: ModelLoadOptions(sha256: modelHash),
      );
      server.replace('/model.gguf', otherBytes);
      final before = await metadata(entry.model).readAsString();

      await expectLater(
        b.ensure(
          model,
          options: ModelLoadOptions(cachePolicy: ModelCachePolicy.refresh),
        ),
        throwsA(isA<LlamaModelException>()),
      );

      expect(await File(entry.model.filePath).readAsBytes(), modelBytes);
      expect(await metadata(entry.model).readAsString(), before);
      expect(referenceFiles(model), hasLength(1));
      expect(server.requests['/model.gguf'], 2);
    });

    test('refresh replaces a shared file when neither app pins it', () async {
      final model = single('/model.gguf');
      final a = await open('app.a');
      final b = await open('app.b');
      final entry = await a.ensure(model);
      server.replace('/model.gguf', otherBytes);

      await b.ensure(
        model,
        options: ModelLoadOptions(cachePolicy: ModelCachePolicy.refresh),
      );

      expect(await File(entry.model.filePath).readAsBytes(), otherBytes);
      expect(referenceFiles(model), hasLength(2));
      expect(server.requests['/model.gguf'], 2);
    });

    for (final field in ['cache_key', 'file_name']) {
      test('keeps a shared file when metadata has a different $field', () async {
        final model = single('/model.gguf');
        final a = await open('app.a');
        final b = await open('app.b');
        final entry = await a.ensure(model);
        final sidecar = metadata(entry.model);
        final json = jsonDecode(await sidecar.readAsString()) as Map;
        json[field] = field == 'cache_key'
            ? pair.projector!.cacheKey
            : 'other.gguf';
        final before = jsonEncode(json);
        await sidecar.writeAsString(before);
        server.replace('/model.gguf', otherBytes);

        await expectLater(
          b.ensure(model),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              contains(
                'metadata for the shared file "model.gguf" identifies a different file',
              ),
            ),
          ),
        );

        expect(await File(entry.model.filePath).readAsBytes(), modelBytes);
        expect(await sidecar.readAsString(), before);
        expect(referenceFiles(model), hasLength(1));
        expect(server.requests['/model.gguf'], 1);
      });
    }

    test('keeps a shared file when its metadata is a symbolic link', () async {
      final model = single('/model.gguf');
      final a = await open('app.a');
      final b = await open('app.b');
      final entry = await a.ensure(model);
      final sidecar = metadata(entry.model);
      final target = await Directory(p.join(root.path, 'link-target')).create();
      final sentinel = await File(
        p.join(target.path, 'sentinel'),
      ).writeAsString('keep');
      await sidecar.delete();
      final link = await Link(sidecar.path).create(target.path);
      server.replace('/model.gguf', otherBytes);

      await expectLater(
        b.ensure(model),
        throwsA(
          isA<LlamaModelException>().having(
            (error) => error.message,
            'message',
            contains(
              'metadata for the shared file "model.gguf" is a symbolic link',
            ),
          ),
        ),
      );

      expect(await File(entry.model.filePath).readAsBytes(), modelBytes);
      expect(await link.exists(), isTrue);
      expect(await sentinel.readAsString(), 'keep');
      expect(referenceFiles(model), hasLength(1));
      expect(server.requests['/model.gguf'], 1);
    });

    test(
      'a new pin cannot invalidate a shared file matching only that pin',
      () async {
        final model = single('/model.gguf');
        final a = await open('app.a');
        final b = await open('app.b');
        final entry = await a.ensure(
          model,
          options: ModelLoadOptions(sha256: modelHash),
        );
        final file = File(entry.model.filePath);
        final before = await metadata(entry.model).readAsString();
        await file.writeAsBytes(_corrupt(modelBytes));
        final newPin = sha256.convert(_corrupt(modelBytes)).toString();

        await expectLater(
          b.ensure(model, options: ModelLoadOptions(sha256: newPin)),
          throwsA(
            isA<LlamaModelException>().having(
              (error) => error.message,
              'message',
              contains('Release the model in the other apps'),
            ),
          ),
        );

        expect(await file.readAsBytes(), _corrupt(modelBytes));
        expect(await metadata(entry.model).readAsString(), before);
        expect(referenceFiles(model), hasLength(1));
        expect(server.requests['/model.gguf'], 1);
      },
    );

    test(
      'overlapping conflicting pins keep the first verified model',
      () async {
        final model = single('/model.gguf');
        final a = await open('app.a');
        final b = await open('app.b');
        final gate = Completer<void>();
        server.gates['/model.gguf'] = gate.future;
        final first = a
            .ensure(model, options: ModelLoadOptions(sha256: modelHash))
            .then<Object>((entry) => entry, onError: (Object error) => error);
        Future<Object>? second;
        try {
          await _waitFor(() => server.requests['/model.gguf'] == 1);
          second = b
              .ensure(model, options: ModelLoadOptions(sha256: wrongHash))
              .then<Object>((entry) => entry, onError: (Object error) => error);
          await _waitFor(() => referenceFiles(model).length == 2);
        } finally {
          gate.complete();
          await first;
          await second;
        }

        final entry = await first as ModelStoreEntry;
        expect(await second, isA<LlamaModelException>());
        expect(await File(entry.model.filePath).readAsBytes(), modelBytes);
        expect((await a.get(entry.model.cacheKey))?.sha256, modelHash);
        expect((await a.entries()).single.references.map((r) => r.appId), [
          'app.a',
        ]);
        expect(server.requests['/model.gguf'], 1);
      },
    );
  });

  test('already cancelled ensure leaves no entry', () async {
    final store = await open('app.a');
    final cancel = ModelDownloadCancelToken()..cancel();

    await expectLater(
      store.ensure(
        single('/model.gguf'),
        options: ModelLoadOptions(cancelToken: cancel),
      ),
      throwsA(isA<LlamaStateException>()),
    );

    expect(Directory(p.join(root.path, 'entries')).listSync(), isEmpty);
    expect(server.requests, isEmpty);
  });

  test(
    'can cancel a queued ensure without letting a later caller bypass the file lock',
    () async {
      final model = single('/model.gguf');
      final a = await open('app.a');
      final b = await open('app.b');
      final c = await open('app.c');
      final correct = sha256.convert(modelBytes).toString();
      final wrong = sha256.convert(otherBytes).toString();
      final gate = Completer<void>();
      server.gates['/model.gguf'] = gate.future;
      final first = a.ensure(model, options: ModelLoadOptions(sha256: correct));
      final cancel = ModelDownloadCancelToken();
      Future<Object>? second, third;
      try {
        await _waitFor(() => server.requests['/model.gguf'] == 1);
        second = b
            .ensure(model, options: ModelLoadOptions(cancelToken: cancel))
            .then<Object>((entry) => entry, onError: (Object error) => error);
        await _waitFor(() => referenceFiles(model).length == 2);
        cancel.cancel();
        expect(
          await second.timeout(const Duration(seconds: 2)),
          isA<LlamaStateException>(),
        );
        expect(referenceFiles(model), hasLength(1));
        third = c
            .ensure(model, options: ModelLoadOptions(sha256: wrong))
            .then<Object>((entry) => entry, onError: (Object error) => error);
        await _waitFor(() => referenceFiles(model).length == 2);
      } finally {
        gate.complete();
        await first;
        await second;
        await third;
      }
      expect(await third, isA<LlamaModelException>());
      expect(
        await File((await first).model.filePath).readAsBytes(),
        modelBytes,
      );
      expect(referenceFiles(model), hasLength(1));
      expect(server.requests['/model.gguf'], 1);
    },
  );

  test('cacheOnly waits for an earlier download in the same isolate', () async {
    final model = single('/model.gguf');
    final store = await open('app.a');
    final gate = Completer<void>();
    server.gates['/model.gguf'] = gate.future;
    final download = store.ensure(model);
    final pending = Object();
    Future<Object>? cached;
    try {
      await _waitFor(() => server.requests['/model.gguf'] == 1);
      cached = store
          .ensure(
            model,
            options: ModelLoadOptions(cachePolicy: ModelCachePolicy.cacheOnly),
          )
          .then<Object>((entry) => entry, onError: (Object error) => error);
      expect(
        await cached.timeout(
          const Duration(milliseconds: 200),
          onTimeout: () => pending,
        ),
        same(pending),
      );
    } finally {
      gate.complete();
      await download;
      await cached;
    }
    final result = await cached;
    expect(result, isA<ModelStoreEntry>());
    expect(
      (result as ModelStoreEntry).model.filePath,
      (await download).model.filePath,
    );
    expect(server.requests['/model.gguf'], 1);
  });

  for (final cacheOnly in [false, true]) {
    test(
      cacheOnly
          ? 'a cacheOnly miss does not wait for another process'
          : 'can cancel while another process holds the file lock',
      () async {
        final model = single('/model.gguf');
        final store = await open('app.a');
        final process = await Process.start(_dartExecutable(), [
          'test/support/hold_store_lock.dart',
          p.join(root.path, 'file-locks', '${model.source.cacheKey}.lock'),
        ]);
        final errors = process.stderr.transform(utf8.decoder).join();
        final ready = process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .first;
        final cancel = ModelDownloadCancelToken();
        Future<Object>? result;
        try {
          expect(await ready.timeout(const Duration(seconds: 10)), 'locked');
          result = store
              .ensure(
                model,
                options: ModelLoadOptions(
                  cachePolicy: cacheOnly
                      ? ModelCachePolicy.cacheOnly
                      : ModelCachePolicy.preferCached,
                  cancelToken: cacheOnly ? null : cancel,
                ),
              )
              .then<Object>((entry) => entry, onError: (Object error) => error);
          if (!cacheOnly) {
            await _waitFor(() => referenceFiles(model).isNotEmpty);
            await Future<void>.delayed(const Duration(milliseconds: 100));
            cancel.cancel();
          }

          expect(
            await result.timeout(const Duration(seconds: 2)),
            isA<LlamaStateException>(),
          );
          expect(referenceFiles(model), isEmpty);
          expect(server.requests, isEmpty);
        } finally {
          process.stdin.writeln('release');
          await process.stdin.close();
          expect(await process.exitCode, 0, reason: await errors);
          await result;
        }
      },
    );
  }

  group('ensure', () {
    test('keeps a model and its projector as one referenced entry', () async {
      final store = await open('app.a');

      final entry = await store.ensure(pair);

      expect(entry.id, ModelStore.entryIdFor(pair));
      expect(await File(entry.model.filePath).readAsBytes(), modelBytes);
      expect(
        await File(entry.projector!.filePath).readAsBytes(),
        projectorBytes,
      );
      expect(entry.references.map((r) => r.appId), ['app.a']);
      final loadable = entry.toLlamaModel();
      expect(loadable.source.path, entry.model.filePath);
      expect(loadable.projector!.path, entry.projector!.filePath);

      final listed = await store.entries();
      expect(listed.map((e) => e.id), [entry.id]);
      expect(listed.single.projector!.cacheKey, entry.projector!.cacheKey);
    });

    test('reuses files another app downloaded and records both apps', () async {
      await (await open('app.a')).ensure(pair);
      final entry = await (await open('app.b')).ensure(pair);

      expect(server.requests['/model.gguf'], 1);
      expect(server.requests['/mmproj.gguf'], 1);
      expect(entry.references.map((r) => r.appId).toSet(), {'app.a', 'app.b'});
    });

    test('drops its reference when a download fails', () async {
      final store = await open('app.a');
      final broken = LlamaModel(
        ModelSource.url(server.url('/model.gguf')),
        projector: ModelSource.url(server.url('/missing.gguf')),
      );

      await expectLater(
        store.ensure(broken, options: ModelLoadOptions(maxRetries: 0)),
        throwsA(isA<LlamaException>()),
      );

      expect(await store.entries(), isEmpty);
      // The downloaded model stays for a retry, but nothing protects it.
      expect(await storeFileNames(), ['model.gguf']);
      await store.prune(maxBytes: 0);
      expect(await storeFileNames(), isEmpty);
    });

    test('drops its reference on a cacheOnly miss', () async {
      final store = await open('app.a');

      await expectLater(
        store.ensure(
          pair,
          options: ModelLoadOptions(cachePolicy: ModelCachePolicy.cacheOnly),
        ),
        throwsA(isA<LlamaException>()),
      );

      final refs = Directory(
        p.join(root.path, 'entries', ModelStore.entryIdFor(pair), 'refs'),
      );
      expect(refs.listSync(), isEmpty);
    });

    test('a cancelled call keeps the reference the app already held', () async {
      final a = await open('app.a');
      final model = single('/model.gguf');
      final entry = await a.ensure(model);
      final cancelled = ModelDownloadCancelToken()..cancel();

      await expectLater(
        a.ensure(model, options: ModelLoadOptions(cancelToken: cancelled)),
        throwsA(isA<LlamaStateException>()),
      );

      expect((await a.entries()).single.references.map((r) => r.appId), [
        'app.a',
      ]);
      await (await open('app.b')).prune(maxBytes: 0);
      expect(File(entry.model.filePath).existsSync(), isTrue);
    });

    test('overlapping failed calls of one app leave no reference', () async {
      final a = await open('app.a');
      final missing = single('/missing.gguf');
      final options = ModelLoadOptions(maxRetries: 0);

      final results = await Future.wait([
        a
            .ensure(missing, options: options)
            .then((_) => 'ok', onError: (_) => 'fail'),
        a
            .ensure(missing, options: options)
            .then((_) => 'ok', onError: (_) => 'fail'),
      ]);

      expect(results, ['fail', 'fail']);
      expect(referenceFiles(missing), isEmpty);
    });

    test(
      'a later failed call does not restore an earlier failed one',
      () async {
        final a = await open('app.a');
        final missing = single('/missing.gguf');
        final gate = Completer<void>();
        server.gates['/missing.gguf'] = gate.future;
        final options = ModelLoadOptions(maxRetries: 0);

        final first = a
            .ensure(missing, options: options)
            .then((_) => 'ok', onError: (_) => 'fail');
        while (server.requests['/missing.gguf'] == null) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        final firstReference = referenceContents(missing);
        final second = a
            .ensure(missing, options: options)
            .then((_) => 'ok', onError: (_) => 'fail');
        // The second call has recorded its reference and waits for the
        // first download's entry lock.
        while (referenceContents(missing) == firstReference) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        gate.complete();

        expect(await Future.wait([first, second]), ['fail', 'fail']);
        expect(referenceFiles(missing), isEmpty);
      },
    );

    test('a call after a release is not undone to before it', () async {
      final a = await open('app.a');
      final model = single('/model.gguf');
      final entry = await a.ensure(model);
      final gate = Completer<void>();
      server.gates['/model.gguf'] = gate.future;
      server.failing.add('/model.gguf');
      final refresh = ModelLoadOptions(
        cachePolicy: ModelCachePolicy.refresh,
        maxRetries: 0,
      );

      final first = a
          .ensure(model, options: refresh)
          .then((_) => 'ok', onError: (_) => 'fail');
      while (server.requests['/model.gguf'] != 2) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await expectLater(
        a.release(entry.id),
        throwsA(isA<ModelCacheEntryInUseException>()),
      );
      final second = a
          .ensure(model, options: refresh)
          .then((_) => 'ok', onError: (_) => 'fail');
      while (referenceFiles(model).isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      gate.complete();

      expect(await Future.wait([first, second]), ['fail', 'fail']);
      expect(referenceFiles(model), isEmpty);
    });

    test('a release in another process is not undone', () async {
      final a = await open('app.a');
      final model = single('/model.gguf');
      final entry = await a.ensure(model);
      final gate = Completer<void>();
      server
        ..gates['/model.gguf'] = gate.future
        ..failing.add('/model.gguf');
      final refresh = ModelLoadOptions(
        cachePolicy: ModelCachePolicy.refresh,
        maxRetries: 0,
      );

      final first = a
          .ensure(model, options: refresh)
          .then((_) => 'ok', onError: (_) => 'fail');
      while (server.requests['/model.gguf'] != 2) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await releaseInAnotherProcess('app.a', entry.id);
      expect(referenceFiles(model), isEmpty);
      final second = a
          .ensure(model, options: refresh)
          .then((_) => 'ok', onError: (_) => 'fail');
      while (referenceFiles(model).isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      gate.complete();

      expect(await Future.wait([first, second]), ['fail', 'fail']);
      expect(referenceFiles(model), isEmpty);
    });

    test('a failed call that cannot lock the store keeps its error', () async {
      final a = await open('app.a');
      final missing = single('/missing.gguf');
      final options = ModelLoadOptions(maxRetries: 0);
      final gate = Completer<void>();
      server.gates['/missing.gguf'] = gate.future;
      final lock = File(p.join(root.path, 'store.lock'));

      final failing = a.ensure(missing, options: options);
      while (server.requests['/missing.gguf'] == null) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await Process.run('chmod', ['444', lock.path]);
      addTearDown(() => Process.run('chmod', ['644', lock.path]));
      gate.complete();

      await expectLater(failing, throwsA(isA<LlamaModelException>()));
      // Unable to put the reference back, the call leaves it to a release.
      expect(referenceFiles(missing), hasLength(1));
      await Process.run('chmod', ['644', lock.path]);
      await a.release(ModelStore.entryIdFor(missing));
      await expectLater(
        a.ensure(missing, options: options),
        throwsA(isA<LlamaModelException>()),
      );
      expect(referenceFiles(missing), isEmpty);
    }, skip: Platform.isWindows ? 'POSIX permissions' : false);

    test(
      'a failed call that cannot put back the reference keeps its error',
      () async {
        final a = await open('app.a');
        final model = single('/model.gguf');
        final entry = await a.ensure(model);
        final gate = Completer<void>();
        server
          ..gates['/model.gguf'] = gate.future
          ..failing.add('/model.gguf');
        final refs = p.join(root.path, 'entries', entry.id, 'refs');
        final initial = referenceContents(model);

        final failing = a.ensure(
          model,
          options: ModelLoadOptions(
            cachePolicy: ModelCachePolicy.refresh,
            maxRetries: 0,
          ),
        );
        while (referenceContents(model) == initial) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await Process.run('chmod', ['555', refs]);
        addTearDown(() => Process.run('chmod', ['755', refs]));
        gate.complete();

        await expectLater(failing, throwsA(isA<LlamaModelException>()));
        expect(referenceFiles(model), hasLength(1));
      },
      skip: Platform.isWindows ? 'POSIX permissions' : false,
    );

    test('a reference it cannot write does not outlive the call', () async {
      final a = await open('app.a');
      final model = single('/model.gguf');
      final entry = await a.ensure(model);
      final refs = p.join(root.path, 'entries', entry.id, 'refs');
      await Process.run('chmod', ['555', refs]);
      addTearDown(() => Process.run('chmod', ['755', refs]));

      await expectLater(a.ensure(model), throwsA(isA<FileSystemException>()));
      await Process.run('chmod', ['755', refs]);
      await releaseInAnotherProcess('app.a', entry.id);
      server.failing.add('/model.gguf');
      await expectLater(
        a.ensure(model, options: ModelLoadOptions(maxRetries: 0)),
        throwsA(isA<LlamaModelException>()),
      );

      expect(referenceFiles(model), isEmpty);
    }, skip: Platform.isWindows ? 'POSIX permissions' : false);

    test('overlapping failed calls of two apps settle separately', () async {
      final a = await open('app.a');
      final b = await open('app.b');
      final model = single('/model.gguf');
      await a.ensure(model);
      final gate = Completer<void>();
      server
        ..gates['/model.gguf'] = gate.future
        ..failing.add('/model.gguf');
      final refresh = ModelLoadOptions(
        cachePolicy: ModelCachePolicy.refresh,
        maxRetries: 0,
      );

      final calls = [
        for (final store in [a, b])
          store
              .ensure(model, options: refresh)
              .then<Object>((_) => 'ok', onError: (Object error) => error),
      ];
      // References are recorded in call order, so b's is the last.
      while (referenceFiles(model).length < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      gate.complete();

      expect(await Future.wait(calls), [
        isA<LlamaModelException>(),
        isA<LlamaModelException>(),
      ]);
      expect((await a.entries()).single.references.map((r) => r.appId), [
        'app.a',
      ]);
    });

    test(
      'a success keeps the reference when an overlapping call fails later',
      () async {
        final a = await open('app.a');
        final model = single('/model.gguf');
        final firstGate = Completer<void>();
        final secondGate = Completer<void>();
        server.gates['/model.gguf'] = firstGate.future;

        final download = a.ensure(model);
        while (server.requests['/model.gguf'] == null) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        server
          ..failing.add('/model.gguf')
          ..gates['/model.gguf'] = secondGate.future;
        final initial = referenceContents(model);
        final refresh = a
            .ensure(
              model,
              options: ModelLoadOptions(
                cachePolicy: ModelCachePolicy.refresh,
                maxRetries: 0,
              ),
            )
            .then((_) => 'ok', onError: (_) => 'fail');
        while (referenceContents(model) == initial) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        firstGate.complete();
        await download;
        secondGate.complete();

        expect(await refresh, 'fail');
        expect((await a.entries()).single.references.map((r) => r.appId), [
          'app.a',
        ]);
      },
    );

    test('a success before a release does not keep a later failure', () async {
      final a = await open('app.a');
      final model = single('/model.gguf');
      final firstGate = Completer<void>();
      final secondGate = Completer<void>();
      server.gates['/model.gguf'] = firstGate.future;
      final refresh = ModelLoadOptions(
        cachePolicy: ModelCachePolicy.refresh,
        maxRetries: 0,
      );

      final download = a.ensure(model);
      while (server.requests['/model.gguf'] == null) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      server
        ..failing.add('/model.gguf')
        ..gates['/model.gguf'] = secondGate.future;
      final initial = referenceContents(model);
      final first = a
          .ensure(model, options: refresh)
          .then((_) => 'ok', onError: (_) => 'fail');
      while (referenceContents(model) == initial) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      firstGate.complete();
      final entry = await download;
      await expectLater(
        a.release(entry.id),
        throwsA(isA<ModelCacheEntryInUseException>()),
      );
      final second = a
          .ensure(model, options: refresh)
          .then((_) => 'ok', onError: (_) => 'fail');
      while (referenceFiles(model).isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      secondGate.complete();

      expect(await Future.wait([first, second]), ['fail', 'fail']);
      expect(referenceFiles(model), isEmpty);
    });

    test(
      'failed calls keep a reference another process records between them',
      () async {
        final a = await open('app.a');
        final model = single('/model.gguf');
        await DefaultModelDownloadManager(
          defaultCacheDirectory: p.join(a.directory, 'files'),
        ).ensureModel(model.source);
        final gate = Completer<void>();
        server
          ..gates['/model.gguf'] = gate.future
          ..failing.add('/model.gguf');
        final refresh = ModelLoadOptions(
          cachePolicy: ModelCachePolicy.refresh,
          maxRetries: 0,
        );

        final first = a
            .ensure(model, options: refresh)
            .then((_) => 'ok', onError: (_) => 'fail');
        while (server.requests['/model.gguf'] != 2) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        final own = referenceContents(model);
        // Records its reference, then waits for the entry lock of the first
        // call's download.
        final other = await Process.start(_dartExecutable(), [
          'test/support/ensure_entry.dart',
          root.path,
          'app.a',
          server.url('/model.gguf').toString(),
        ]);
        addTearDown(other.kill);
        final errors = other.stderr.transform(utf8.decoder).join();
        while (referenceContents(model) == own) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        final recorded = referenceContents(model);
        final second = a
            .ensure(model, options: refresh)
            .then((_) => 'ok', onError: (_) => 'fail');
        while (referenceContents(model) == recorded) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        gate.complete();

        expect(await Future.wait([first, second]), ['fail', 'fail']);
        expect(await other.exitCode, 0, reason: await errors);
        expect(referenceContents(model), recorded);
      },
    );

    test('a failed call keeps a reference another process rewrote', () async {
      final a = await open('app.a');
      final model = single('/model.gguf');
      final gate = Completer<void>();
      server.gates['/model.gguf'] = gate.future;
      server.failing.add('/model.gguf');

      final failing = a
          .ensure(model, options: ModelLoadOptions(maxRetries: 0))
          .then((_) => 'ok', onError: (_) => 'fail');
      while (server.requests['/model.gguf'] == null) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final reference = File(
        p.join(
          root.path,
          'entries',
          ModelStore.entryIdFor(model),
          'refs',
          referenceFiles(model).single,
        ),
      );
      final rewritten = jsonDecode(reference.readAsStringSync()) as Map
        ..['token'] = 'other-process';
      reference.writeAsStringSync(jsonEncode(rewritten));
      gate.complete();

      expect(await failing, 'fail');
      expect(
        jsonDecode(reference.readAsStringSync())['token'],
        'other-process',
      );
    });

    test('a release while a call is failing is not undone', () async {
      final a = await open('app.a');
      final model = single('/model.gguf');
      final entry = await a.ensure(model);
      final gate = Completer<void>();
      server.gates['/model.gguf'] = gate.future;

      final refresh = a
          .ensure(
            model,
            options: ModelLoadOptions(
              cachePolicy: ModelCachePolicy.refresh,
              maxRetries: 0,
            ),
          )
          .then((_) => 'ok', onError: (_) => 'fail');
      while (server.requests['/model.gguf'] != 2) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await expectLater(
        a.release(entry.id),
        throwsA(isA<ModelCacheEntryInUseException>()),
      );
      await server.close();
      gate.complete();

      expect(await refresh, 'fail');
      expect(referenceFiles(model), isEmpty);
    });

    test('a failed refresh keeps the reference the app already held', () async {
      final a = await open('app.a');
      final model = single('/model.gguf');
      final entry = await a.ensure(model);
      final firstUse = (await a.entries()).single.references.single.lastUsedAt;
      await server.close();

      await expectLater(
        a.ensure(
          model,
          options: ModelLoadOptions(
            cachePolicy: ModelCachePolicy.refresh,
            maxRetries: 0,
          ),
        ),
        throwsA(isA<LlamaModelException>()),
      );

      final kept = (await a.entries()).single.references.single;
      expect(kept.appId, 'app.a');
      expect(kept.lastUsedAt, firstUse);
      await (await open('app.b')).prune(maxBytes: 0);
      expect(File(entry.model.filePath).existsSync(), isTrue);
    });

    test(
      'keeps a reference a concurrent call of the same app rewrote',
      () async {
        final store = await open('app.a');

        final miss = store.ensure(
          pair,
          options: ModelLoadOptions(cachePolicy: ModelCachePolicy.cacheOnly),
        );
        final download = store.ensure(pair);

        await expectLater(miss, throwsA(isA<LlamaException>()));
        await download;
        expect((await store.entries()).single.references.map((r) => r.appId), [
          'app.a',
        ]);
      },
    );

    test('rejects what the store cannot hold', () async {
      final store = await open('app.a');
      final local = File(p.join(root.path, 'local.gguf'))
        ..writeAsBytesSync(modelBytes);

      await expectLater(
        store.ensure(LlamaModel(ModelSource.path(local.path))),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      await expectLater(
        store.ensure(
          pair,
          options: ModelLoadOptions(cachePolicy: ModelCachePolicy.noCache),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      await expectLater(
        store.ensure(
          pair,
          options: ModelLoadOptions(cacheDirectory: root.path),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
      expect(server.requests, isEmpty);
      expect(Directory(p.join(root.path, 'entries')).listSync(), isEmpty);
    });

    test('never sends credentials to a second host', () async {
      final store = await open('app.a');
      final crossHost = LlamaModel(
        ModelSource.url(server.url('/model.gguf')),
        projector: ModelSource.url(
          server.url('/mmproj.gguf').replace(host: 'localhost'),
        ),
      );

      await expectLater(
        store.ensure(
          crossHost,
          options: ModelLoadOptions(bearerToken: 'secret-token'),
        ),
        throwsA(
          isA<LlamaArgumentException>().having(
            (e) => e.message,
            'message',
            isNot(contains('secret-token')),
          ),
        ),
      );
      expect(server.requests, isEmpty);
    });

    test('treats another port on the same host as another host', () async {
      final store = await open('app.a');
      final otherPort = LlamaModel(
        ModelSource.url(server.url('/model.gguf')),
        projector: ModelSource.url(
          server.url('/mmproj.gguf').replace(port: server.url('/').port + 1),
        ),
      );

      await expectLater(
        store.ensure(
          otherPort,
          options: ModelLoadOptions(bearerToken: 'secret-token'),
        ),
        throwsA(isA<LlamaArgumentException>()),
      );
      expect(server.requests, isEmpty);
    });

    test('records the reference before the download starts', () async {
      final a = await open('app.a');
      final gate = Completer<void>();
      server.gates['/model.gguf'] = gate.future;
      final model = single('/model.gguf');

      final download = a.ensure(model);
      while (server.requests['/model.gguf'] == null) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final refs = Directory(
        p.join(root.path, 'entries', ModelStore.entryIdFor(model), 'refs'),
      );
      expect(refs.listSync().whereType<File>(), hasLength(1));
      final b = await open('app.b');
      await b.prune(maxBytes: 0);
      gate.complete();
      final entry = await download;

      await b.prune(maxBytes: 0);
      await expectLater(
        b.clear(),
        throwsA(isA<ModelCacheEntryInUseException>()),
      );
      expect(File(entry.model.filePath).existsSync(), isTrue);
    });

    test('repairs an entry file it cannot read', () async {
      final a = await open('app.a');
      final model = single('/model.gguf');
      final entry = await a.ensure(model);
      final entryFile = File(
        p.join(root.path, 'entries', entry.id, 'entry.json'),
      )..writeAsStringSync('{"id": "trunc');

      await expectLater(a.prune(maxBytes: 0), completion(isEmpty));
      expect(await a.entries(), isEmpty);
      await (await open('app.b')).ensure(model);

      expect(jsonDecode(entryFile.readAsStringSync())['cache_keys'], [
        model.source.cacheKey,
      ]);
      expect((await a.entries()).single.references, hasLength(2));
    });

    test('writes no source secrets to store metadata', () async {
      final signed = LlamaModel(
        ModelSource.url(
          server.url('/model.gguf', query: {'X-Amz-Signature': 'url-secret'}),
        ),
      );
      final store = await open('app.a');

      await store.ensure(
        signed,
        options: ModelLoadOptions(
          bearerToken: 'bearer-secret',
          headers: {'X-Api-Key': 'header-secret'},
        ),
      );

      expect(server.requestHeaders.single.value('x-api-key'), 'header-secret');
      for (final file in root.listSync(recursive: true).whereType<File>()) {
        if (p.extension(file.path) == '.gguf') {
          continue;
        }
        final text = latin1.decode(file.readAsBytesSync());
        for (final secret in ['url-secret', 'bearer-secret', 'header-secret']) {
          expect(text, isNot(contains(secret)), reason: file.path);
        }
      }
    });
  });

  for (final operation in ['prune', 'release', 'clear']) {
    test(
      '$operation still removes the projector when model read leases are unreadable',
      () async {
        final store = await open('app.a');
        final entry = await store.ensure(pair);
        final model = File(entry.model.filePath);
        final projector = File(entry.projector!.filePath);
        final leases = cachedModelReadLeases(model.parent)..createSync();
        expect(Process.runSync('chmod', ['a-r', leases.path]).exitCode, 0);
        addTearDown(() => Process.runSync('chmod', ['u+r', leases.path]));
        final typedFailure = throwsA(
          allOf(isA<FileSystemException>(), isA<LlamaModelException>()),
        );

        switch (operation) {
          case 'prune':
            File(
              p.join(
                root.path,
                'entries',
                entry.id,
                'refs',
                referenceFiles(pair).single,
              ),
            ).deleteSync();
            await age(entry.model);
            expect(
              (await store.prune(maxBytes: 0)).map((file) => file.cacheKey),
              [entry.projector!.cacheKey],
            );
          case 'release':
            await expectLater(store.release(entry.id), typedFailure);
          case 'clear':
            await expectLater(store.clear(), typedFailure);
        }
        expect(await model.exists(), isTrue);
        expect(await projector.exists(), isFalse);
      },
      skip:
          Platform.isWindows ||
              Process.runSync('id', ['-u']).stdout.toString().trim() == '0'
          ? 'requires POSIX permissions without root privileges'
          : false,
    );
  }

  group('release', () {
    test('keeps files while another app references them', () async {
      final a = await open('app.a');
      final b = await open('app.b');
      final entry = await a.ensure(pair);
      await b.ensure(pair);

      await a.release(entry.id);

      expect(File(entry.model.filePath).existsSync(), isTrue);
      expect((await b.entries()).single.references.map((r) => r.appId), [
        'app.b',
      ]);

      await b.release(entry.id);

      expect(File(entry.model.filePath).existsSync(), isFalse);
      expect(File(entry.projector!.filePath).existsSync(), isFalse);
      expect(await b.entries(), isEmpty);
    });

    test('a file the OS refuses to delete stops nothing else', () async {
      final a = await open('app.a');
      final entry = await a.ensure(pair);
      final denied = p.dirname(entry.model.filePath);
      await Process.run('chmod', ['555', denied]);
      addTearDown(() => Process.run('chmod', ['755', denied]));

      await expectLater(
        a.release(entry.id),
        throwsA(isA<FileSystemException>()),
      );

      expect(File(entry.model.filePath).existsSync(), isTrue);
      expect(File(entry.projector!.filePath).existsSync(), isFalse);
      expect(referenceFiles(pair), isEmpty);
      expect(await a.prune(maxBytes: 0), isEmpty);
      expect(await a.prune(maxAge: Duration.zero), isEmpty);

      await Process.run('chmod', ['755', denied]);
      final again = await (await open('app.b')).ensure(single('/model.gguf'));
      expect(again.model.filePath, entry.model.filePath);
      expect(server.requests['/model.gguf'], 1);
      await (await open('app.b')).release(again.id);
      expect(File(entry.model.filePath).existsSync(), isFalse);
    }, skip: Platform.isWindows ? 'POSIX permissions' : false);

    test('keeps a projector another referenced entry shares', () async {
      final a = await open('app.a');
      final b = await open('app.b');
      final first = await a.ensure(pair);
      final second = await b.ensure(
        LlamaModel(
          ModelSource.url(server.url('/other.gguf')),
          projector: pair.projector,
        ),
      );

      await a.release(first.id);

      expect(File(first.model.filePath).existsSync(), isFalse);
      expect(File(second.projector!.filePath).existsSync(), isTrue);
      expect((await b.entries()).map((e) => e.id), [second.id]);
    });

    test('rejects an id that is not an entry id', () async {
      final a = await open('app.a');
      await a.ensure(single('/model.gguf'));
      final outside = File(p.join(root.path, 'outside', 'refs', 'x.json'))
        ..createSync(recursive: true);

      for (final id in ['../outside', '', 'A' * 64, 'a' * 63]) {
        await expectLater(
          a.release(id),
          throwsA(isA<LlamaArgumentException>()),
          reason: id,
        );
      }
      expect(outside.existsSync(), isTrue);
      expect(await storeFileNames(), ['model.gguf']);
    });

    test('a symbolic link to the store shares its lock', () async {
      final link = Link(p.join(root.path, 'link'));
      final real = Directory(p.join(root.path, 'real'))..createSync();
      await link.create(real.path);
      final viaReal = await ModelStore.open(directory: real.path, appId: 'a');
      final viaLink = await ModelStore.open(directory: link.path, appId: 'b');

      expect(viaLink.directory, viaReal.directory);
      final model = single('/model.gguf');
      final entry = await viaReal.ensure(model);
      await viaLink.ensure(model);
      await viaReal.release(entry.id);
      expect(File(entry.model.filePath).existsSync(), isTrue);
    });

    test('waits for a store lock another process holds', () async {
      final a = await open('app.a');
      final entry = await a.ensure(pair);
      final child = await Process.start(_dartExecutable(), [
        'test/support/hold_store_lock.dart',
        p.join(root.path, 'store.lock'),
      ]);
      addTearDown(child.kill);
      final output = child.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .asBroadcastStream();
      await output.firstWhere((line) => line == 'locked');

      var released = false;
      final release = a.release(entry.id).then((_) => released = true);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(released, isFalse);
      expect(File(entry.model.filePath).existsSync(), isTrue);

      child.stdin.writeln('done');
      await child.stdin.flush();
      await release;
      expect(await child.exitCode, 0);
      expect(File(entry.model.filePath).existsSync(), isFalse);
    });
  });

  group('download manager contract', () {
    test('ensureModel records a single-file entry', () async {
      final store = await open('app.a');
      final model = single('/model.gguf');

      final file = await store.ensureModel(model.source);

      expect(await File(file.filePath).readAsBytes(), modelBytes);
      expect((await store.entries()).single.id, ModelStore.entryIdFor(model));
      expect(await store.get(model.source.cacheKey), isNotNull);
      expect((await store.list()).single.cacheKey, model.source.cacheKey);
    });

    test(
      'ensureModel passes local files through without a reference',
      () async {
        final store = await open('app.a');
        final local = File(p.join(root.path, 'local.gguf'))
          ..writeAsBytesSync(modelBytes);

        final file = await store.ensureModel(ModelSource.path(local.path));

        expect(file.filePath, local.path);
        expect(await store.entries(), isEmpty);
      },
    );

    test('rejects another cache directory', () async {
      final store = await open('app.a');

      final other = root.path;
      final calls = <String, Future<Object?> Function()>{
        'ensureModel': () => store.ensureModel(
          single('/model.gguf').source,
          options: ModelLoadOptions(cacheDirectory: other),
        ),
        'noCache ensureModel': () => store.ensureModel(
          single('/model.gguf').source,
          options: ModelLoadOptions(
            cachePolicy: ModelCachePolicy.noCache,
            cacheDirectory: other,
          ),
        ),
        'list': () => store.list(cacheDirectory: other),
        'get': () => store.get('key', cacheDirectory: other),
        'remove': () => store.remove('key', cacheDirectory: other),
        'clear': () => store.clear(cacheDirectory: other),
        'prune': () => store.prune(cacheDirectory: other),
      };
      for (final call in calls.entries) {
        await expectLater(
          call.value(),
          throwsA(isA<LlamaUnsupportedException>()),
          reason: call.key,
        );
      }
      expect(server.requests, isEmpty);
    });

    test('remove keeps a file another app references', () async {
      final a = await open('app.a');
      final b = await open('app.b');
      final model = single('/model.gguf');
      final file = await a.ensureModel(model.source);
      await b.ensureModel(model.source);

      await expectLater(
        a.remove(model.source.cacheKey),
        throwsA(
          isA<ModelCacheEntryInUseException>().having(
            (e) => e.entryDirectories,
            'entryDirectories',
            [p.dirname(file.filePath)],
          ),
        ),
      );
      expect(File(file.filePath).existsSync(), isTrue);
      expect((await a.entries()).single.references.map((r) => r.appId), [
        'app.b',
      ]);

      await b.remove(model.source.cacheKey);
      expect(File(file.filePath).existsSync(), isFalse);
    });

    test('clear removes only what no other app references', () async {
      final a = await open('app.a');
      final b = await open('app.b');
      await a.ensure(pair);
      final shared = await a.ensure(single('/other.gguf'));
      await b.ensure(single('/other.gguf'));

      await expectLater(
        a.clear(),
        throwsA(
          isA<ModelCacheEntryInUseException>().having(
            (e) => e.entryDirectories,
            'entryDirectories',
            [p.dirname(shared.model.filePath)],
          ),
        ),
      );

      expect(await storeFileNames(), ['other.gguf']);
      expect((await b.entries()).single.id, shared.id);
    });

    test('prune deletes only unreferenced files, oldest first', () async {
      final a = await open('app.a');
      final referenced = await a.ensure(single('/model.gguf'));
      final unreferenced = DefaultModelDownloadManager(
        defaultCacheDirectory: p.join(a.directory, 'files'),
      );
      await unreferenced.ensureModel(single('/other.gguf').source);
      await unreferenced.ensureModel(single('/mmproj.gguf').source);
      await age(referenced.model);
      await age((await a.get(single('/other.gguf').source.cacheKey))!);

      final byAge = await a.prune(maxAge: const Duration(days: 1));

      expect(byAge.map((e) => e.fileName), ['other.gguf']);
      expect(await storeFileNames(), ['mmproj.gguf', 'model.gguf']);

      final bySize = await a.prune(maxBytes: 0);

      expect(bySize.map((e) => e.fileName), ['mmproj.gguf']);
      expect(await storeFileNames(), ['model.gguf']);
    });

    group('partial downloads', () {
      const streamedPrefix = 2 * 1024 * 1024;
      final streamed = List<int>.generate(2 * streamedPrefix, (i) => i % 251);

      Directory fileDirectory(ModelSource source) =>
          Directory(p.join(root.path, 'files', source.cacheDirectoryName));

      Directory recordDirectory(LlamaModel model) =>
          Directory(p.join(root.path, 'entries', ModelStore.entryIdFor(model)));

      File partialFile(ModelSource source, {String? attempt}) => File(
        p.join(
          fileDirectory(source).path,
          '${source.fileName}${attempt == null ? '' : '.$attempt'}.part',
        ),
      );

      Future<File> seedPartial(
        ModelSource source, {
        bool keyed = true,
        String? dataAttempt,
        String? sidecarAttempt,
        String? etag,
      }) async {
        await fileDirectory(source).create(recursive: true);
        final file = await partialFile(
          source,
          attempt: dataAttempt,
        ).writeAsBytes([1, 2, 3]);
        if (keyed || etag != null) {
          await File(
            '${partialFile(source, attempt: sidecarAttempt).path}.json',
          ).writeAsString(
            jsonEncode({
              if (keyed) 'cache_key': source.cacheKey,
              if (keyed) 'file_name': source.fileName,
              'etag': ?etag,
            }),
          );
        }
        return file;
      }

      Completer<void> holdBody(String route) {
        final gate = Completer<void>();
        server.replace(route, streamed);
        server.bodyGates[route] = (streamedPrefix, gate.future);
        addTearDown(() {
          if (!gate.isCompleted) gate.complete();
        });
        return gate;
      }

      Future<File> waitForPartial(ModelSource source) async {
        final elapsed = Stopwatch()..start();
        final directory = fileDirectory(source);
        while (elapsed.elapsed < const Duration(seconds: 20)) {
          if (await directory.exists()) {
            for (final file in directory.listSync().whereType<File>()) {
              if (file.path.endsWith('.part') &&
                  await file.length() >= streamedPrefix) {
                return file;
              }
            }
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        throw StateError('Download did not write its first batch.');
      }

      Future<({Process process, Future<String> stderr})> spawnWriter(
        LlamaModel model,
      ) async {
        final process = await Process.start(_dartExecutable(), [
          'test/support/download_partial.dart',
          root.path,
          'app.a',
          model.source.url.toString(),
          if (model.projector case final projector?) projector.url.toString(),
        ]);
        final stderr = process.stderr.transform(utf8.decoder).join();
        final stdout = process.stdout.drain<void>();
        addTearDown(() async {
          process.kill(
            Platform.isWindows ? ProcessSignal.sigterm : ProcessSignal.sigkill,
          );
          await process.exitCode;
          await stdout;
          await stderr;
        });
        return (process: process, stderr: stderr);
      }

      for (final projector in [false, true]) {
        test(
          'release reclaims a killed writer’s ${projector ? 'projector' : 'model'}',
          () async {
            final route = projector ? '/mmproj.gguf' : '/model.gguf';
            holdBody(route);
            final model = projector ? pair : single(route);
            ModelStoreEntry? shared;
            if (projector) {
              shared = await (await open(
                'app.b',
              )).ensure(LlamaModel(pair.source));
            }
            final child = await spawnWriter(model);
            final source = model.projector ?? model.source;
            final partial = await waitForPartial(source);
            final sidecar = File('${partial.path}.json');
            expect(await sidecar.exists(), isTrue);
            expect(
              child.process.kill(
                Platform.isWindows
                    ? ProcessSignal.sigterm
                    : ProcessSignal.sigkill,
              ),
              isTrue,
            );
            expect(await child.process.exitCode, isNot(0));

            await (await open('app.a')).release(ModelStore.entryIdFor(model));

            expect(await partial.exists(), isFalse);
            expect(await sidecar.exists(), isFalse);
            expect(await fileDirectory(source).exists(), isFalse);
            expect(await recordDirectory(model).exists(), isFalse);
            if (shared != null) {
              expect(await File(shared.model.filePath).exists(), isTrue);
            }
          },
        );
      }

      test(
        'release, remove, clear and age prune preserve an active child',
        () async {
          const route = '/model.gguf';
          final gate = holdBody(route);
          final model = single(route);
          final child = await spawnWriter(model);
          final partial = await waitForPartial(model.source);
          final store = await open('app.a');
          final inUse = throwsA(isA<ModelCacheEntryInUseException>());
          await expectLater(store.release(ModelStore.entryIdFor(model)), inUse);
          await expectLater(store.remove(model.source.cacheKey), inUse);
          await expectLater(store.clear(), inUse);
          expect(await store.prune(maxAge: Duration.zero), isEmpty);
          expect(await partial.exists(), isTrue);

          gate.complete();
          final code = await child.process.exitCode;
          expect(code, 0, reason: await child.stderr);
          expect(server.requests[route], 1);
          expect(await store.get(model.source.cacheKey), isNotNull);
        },
      );

      test('clear leaves an active noCache download working', () async {
        const route = '/model.gguf';
        final gate = holdBody(route);
        final store = await open('app.a');
        final source = single(route).source;
        final active = store.ensureModel(
          source,
          options: ModelLoadOptions(
            cachePolicy: ModelCachePolicy.noCache,
            maxRetries: 0,
          ),
        );
        addTearDown(() async {
          if (!gate.isCompleted) gate.complete();
          await active;
        });
        final files = Directory(p.join(root.path, 'files'));
        final elapsed = Stopwatch()..start();
        File? part;
        while (part == null && elapsed.elapsed < const Duration(seconds: 20)) {
          for (final file
              in files.listSync(recursive: true).whereType<File>()) {
            if (file.path.endsWith('.part') &&
                await file.length() >= streamedPrefix) {
              part = file;
              break;
            }
          }
          if (part == null) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }
        expect(part, isNotNull);
        final sidecar = File('${part!.path}.json');
        final json = jsonDecode(await sidecar.readAsString()) as Map;
        expect(json, contains('etag'));
        expect(json, isNot(contains('cache_key')));
        expect(json, isNot(contains('file_name')));
        await (await open('app.b')).clear();
        expect(await part.exists(), isTrue);
        gate.complete();
        final entry = await active;
        expect(await File(entry.filePath).length(), streamed.length);
        expect(server.requests[route], 1);
      });

      for (final operation in ['release', 'remove', 'clear']) {
        for (final foreign in [false, true]) {
          test(
            '$operation reclaims stale metadata ${foreign ? 'beside a partial and a foreign file' : 'alone'}',
            () async {
              final store = await open('app.a');
              final model = single('/model.gguf');
              final entry = await store.ensure(model);
              await File(entry.model.filePath).delete();
              final directory = fileDirectory(model.source);
              if (foreign) {
                await seedPartial(model.source);
                await File(
                  p.join(directory.path, '.DS_Store'),
                ).writeAsString('finder metadata');
              }

              switch (operation) {
                case 'release':
                  await store.release(entry.id);
                case 'remove':
                  await store.remove(entry.model.cacheKey);
                case 'clear':
                  await store.clear();
              }

              expect(await directory.exists(), isFalse);
            },
          );
        }
      }

      test('clear discovers stale metadata with no store entry', () async {
        final store = await open('app.a');
        final source = single('/model.gguf').source;
        final entry = await DefaultModelDownloadManager(
          defaultCacheDirectory: p.join(store.directory, 'files'),
        ).ensureModel(source);
        await File(entry.filePath).delete();

        await store.clear();

        expect(await fileDirectory(source).exists(), isFalse);
      });

      test(
        'clear succeeds beside a peer entry with only stale metadata',
        () async {
          final peer = await open('app.b');
          final model = single('/model.gguf');
          final entry = await peer.ensure(model);
          await File(entry.model.filePath).delete();
          final reference = referenceContents(model);

          await (await open('app.a')).clear();

          expect(referenceContents(model), reference);
          expect(await metadata(entry.model).exists(), isTrue);
          expect(
            await File((await peer.ensure(model)).model.filePath).readAsBytes(),
            modelBytes,
          );
        },
      );

      test(
        'prune keeps entry records after an incomplete partial inventory',
        () async {
          final store = await open('app.a');
          final model = single('/model.gguf');
          server.shortBodies['/model.gguf'] = 1024;
          await expectLater(
            store.ensure(model, options: ModelLoadOptions(maxRetries: 0)),
            throwsA(isA<LlamaModelException>()),
          );
          final systemIO = _SystemIO();
          final partialDirectory = fileDirectory(model.source);
          final partialPath = await partialDirectory.resolveSymbolicLinks();
          final filesPath = p.dirname(partialPath);
          var refusals = 0;

          await IOOverrides.runZoned(
            store.prune,
            createDirectory: (candidate) {
              final directory = systemIO.createDirectory(candidate);
              if (!p.equals(candidate, filesPath)) {
                return directory;
              }
              return _AfterListDirectory(
                directory,
                onStart: () {},
                onComplete: () async {},
                onFailure: () {},
                mapEntity: (entity) {
                  if (entity is! Directory ||
                      !p.equals(entity.path, partialPath)) {
                    return entity;
                  }
                  return _AfterListDirectory(
                    entity,
                    onStart: () {
                      refusals++;
                      throw FileSystemException('listing refused', entity.path);
                    },
                    onComplete: () async {},
                    onFailure: () {},
                  );
                },
              );
            },
          );

          expect(refusals, 1);
          expect(await recordDirectory(model).exists(), isTrue);
          await store.release(ModelStore.entryIdFor(model));
          expect(await partialDirectory.exists(), isFalse);
        },
      );

      test(
        'remove deletes a completed sibling while an active partial stays',
        () async {
          const route = '/model.gguf';
          final store = await open('app.a');
          ModelSource source(String name) => ModelSource.huggingFace(
            repoId: 'fixtures/models',
            filePath: 'model.gguf',
            fileName: name,
          ).withResolvedUri(server.url(route));
          final busy = source('model.gguf');
          final sibling = source('other.gguf');
          expect(sibling.cacheKey, busy.cacheKey);
          final completed = await store.ensureModel(sibling);
          final gate = holdBody(route);
          final active = store.ensureModel(busy);
          addTearDown(() async {
            if (!gate.isCompleted) gate.complete();
            await active;
          });
          final partial = await waitForPartial(busy);
          final partialDirectory = await partial.parent.resolveSymbolicLinks();

          await expectLater(
            store.remove(busy.cacheKey),
            throwsA(
              isA<ModelCacheEntryInUseException>().having(
                (error) => error.entryDirectories.map(p.normalize),
                'entryDirectories',
                [partialDirectory],
              ),
            ),
          );
          expect(await File(completed.filePath).exists(), isFalse);
          expect(await partial.exists(), isTrue);

          gate.complete();
          expect(await File((await active).filePath).length(), streamed.length);
        },
      );

      test(
        'prune ignores transient directories when retaining entry records',
        () async {
          final store = await open('app.a');
          final model = single('/model.gguf');
          server.shortBodies['/model.gguf'] = 1024;
          await expectLater(
            store.ensure(model, options: ModelLoadOptions(maxRetries: 0)),
            throwsA(isA<LlamaModelException>()),
          );
          final directory = fileDirectory(model.source);
          final transient = await directory.rename(
            '${directory.path}-nocache-123',
          );
          expect(await recordDirectory(model).exists(), isTrue);

          expect(await store.prune(), isEmpty);
          expect(await recordDirectory(model).exists(), isFalse);
          expect(await transient.exists(), isTrue);
        },
      );

      test('a referenced retry survives all prune modes and resumes', () async {
        const route = '/model.gguf';
        final owner = await open('app.b');
        final collector = await open('app.a');
        final model = single(route);
        final old = await owner.ensure(model);
        await File(old.model.filePath).delete();
        final gate = holdBody(route);
        final token = ModelDownloadCancelToken();
        await expectLater(
          owner.ensure(
            model,
            options: ModelLoadOptions(cancelToken: token),
            onProgress: (_) {
              token.cancel();
              if (!gate.isCompleted) gate.complete();
            },
          ),
          throwsA(isA<LlamaStateException>()),
        );
        final part = partialFile(model.source);
        final bytes = await part.length();
        expect(bytes, inInclusiveRange(1, streamed.length - 1));
        expect(await collector.prune(), isEmpty);
        expect(await collector.prune(maxBytes: 0), isEmpty);
        expect(await collector.prune(maxAge: Duration.zero), isEmpty);
        expect(await part.length(), bytes);

        server.resumable.add(route);
        final resumed = await owner.ensure(model);
        expect(
          server.requestHeaders.last.value(HttpHeaders.rangeHeader),
          'bytes=$bytes-',
        );
        expect(await File(resumed.model.filePath).readAsBytes(), streamed);
        expect(resumed.references.single.appId, 'app.b');
      });

      for (final cancel in [false, true]) {
        test(
          '${cancel ? 'cancelled' : 'failed'} unreferenced partial stays resumable through prune',
          () async {
            const route = '/model.gguf';
            final model = single(route);
            final store = await open('app.a');
            if (cancel) {
              final gate = holdBody(route);
              final token = ModelDownloadCancelToken();
              await expectLater(
                store.ensure(
                  model,
                  options: ModelLoadOptions(cancelToken: token),
                  onProgress: (_) {
                    token.cancel();
                    if (!gate.isCompleted) gate.complete();
                  },
                ),
                throwsA(isA<LlamaStateException>()),
              );
            } else {
              server.shortBodies[route] = 1024;
              await expectLater(
                store.ensure(model, options: ModelLoadOptions(maxRetries: 0)),
                throwsA(isA<LlamaModelException>()),
              );
            }
            final part = partialFile(model.source);
            final bytes = await part.length();
            expect(referenceFiles(model), isEmpty);
            expect(await store.prune(), isEmpty);
            expect(await store.prune(maxBytes: 0), isEmpty);
            expect(await store.prune(maxAge: const Duration(days: 1)), isEmpty);
            expect(await recordDirectory(model).exists(), isTrue);
            expect(await part.length(), bytes);

            server.resumable.add(route);
            final resumed = await store.ensure(model);
            expect(
              server.requestHeaders.last.value(HttpHeaders.rangeHeader),
              'bytes=$bytes-',
            );
            expect(
              await File(resumed.model.filePath).readAsBytes(),
              cancel ? streamed : modelBytes,
            );
          },
        );
      }

      test('prune leaves the entry id available for later release', () async {
        final model = single('/model.gguf');
        final store = await open('app.a');
        server.shortBodies['/model.gguf'] = 1024;
        await expectLater(
          store.ensure(model, options: ModelLoadOptions(maxRetries: 0)),
          throwsA(isA<LlamaModelException>()),
        );
        expect(await store.prune(), isEmpty);
        expect(await recordDirectory(model).exists(), isTrue);
        await store.release(ModelStore.entryIdFor(model));
        expect(await fileDirectory(model.source).exists(), isFalse);
        expect(await recordDirectory(model).exists(), isFalse);
      });

      for (final release in [false, true]) {
        test(
          'an unmatched sidecar ${release ? 'proves ownership for release' : 'never supplies a validator to retry'}',
          () async {
            final model = single('/model.gguf');
            final store = await open('app.a');
            server.shortBodies['/model.gguf'] = 1024;
            await expectLater(
              store.ensure(model, options: ModelLoadOptions(maxRetries: 0)),
              throwsA(isA<LlamaModelException>()),
            );
            final part = partialFile(model.source);
            final sidecar = File('${part.path}.json');
            // State after moving the bytes, before moving the sidecar.
            await part.rename(
              partialFile(model.source, attempt: '0123456789abcdef').path,
            );
            expect(await store.prune(), isEmpty);
            expect(await sidecar.exists(), isTrue);
            expect(await recordDirectory(model).exists(), isTrue);
            if (release) {
              await store.release(ModelStore.entryIdFor(model));
              expect(await fileDirectory(model.source).exists(), isFalse);
            } else {
              server.resumable.add('/model.gguf');
              final downloaded = await store.ensure(model);
              expect(
                server.requestHeaders.last.value(HttpHeaders.rangeHeader),
                isNull,
              );
              expect(
                await File(downloaded.model.filePath).readAsBytes(),
                modelBytes,
              );
            }
          },
        );
      }

      test(
        'clear finds orphaned keyed partials, while keeping a peer’s partial',
        () async {
          holdBody('/model.gguf');
          final model = single('/model.gguf');
          final child = await spawnWriter(model);
          final partial = await waitForPartial(model.source);
          child.process.kill(
            Platform.isWindows ? ProcessSignal.sigterm : ProcessSignal.sigkill,
          );
          await child.process.exitCode;
          final orphan = await seedPartial(single('/other.gguf').source);
          final collector = await open('app.b');

          await collector.release(ModelStore.entryIdFor(model));
          expect(await partial.exists(), isTrue);
          final inUse = throwsA(
            isA<ModelCacheEntryInUseException>().having(
              (error) => error.entryDirectories.map(p.normalize).toList(),
              'entryDirectories',
              [
                p.normalize(
                  await fileDirectory(model.source).resolveSymbolicLinks(),
                ),
              ],
            ),
          );
          await expectLater(collector.remove(model.source.cacheKey), inUse);
          await expectLater(collector.clear(), inUse);
          expect(await orphan.exists(), isFalse);
          expect(await collector.prune(maxAge: Duration.zero), isEmpty);
          expect(await partial.exists(), isTrue);
        },
      );

      test(
        'legacy unkeyed partials stay even when no app holds references',
        () async {
          final model = single('/model.gguf');
          final legacy = await seedPartial(
            model.source,
            keyed: false,
            etag: '"fixture"',
          );
          final store = await open('app.a');
          await store.release(ModelStore.entryIdFor(model));
          await store.remove(model.source.cacheKey);
          await store.prune(maxBytes: 0);
          await store.prune(maxAge: Duration.zero);
          await store.clear();
          expect(await legacy.exists(), isTrue);
        },
      );

      test(
        'age prune removes aged partials and retains fresh and referenced ones',
        () async {
          final store = await open('app.a');
          final aged = single('/model.gguf');
          server.shortBodies['/model.gguf'] = 1024;
          await expectLater(
            store.ensure(aged, options: ModelLoadOptions(maxRetries: 0)),
            throwsA(isA<LlamaModelException>()),
          );
          final peer = await open('app.b');
          final referenced = single('/mmproj.gguf');
          final complete = await peer.ensure(referenced);
          await File(complete.model.filePath).delete();
          final peerPart = await seedPartial(referenced.source);
          final fresh = await seedPartial(single('/other.gguf').source);
          final staleSource = ModelSource.url(
            server.url('/other.gguf', query: {'fixture': 'stale'}),
          );
          final stale = await DefaultModelDownloadManager(
            defaultCacheDirectory: p.join(store.directory, 'files'),
          ).ensureModel(staleSource);
          await File(stale.filePath).delete();
          final stalePart = await seedPartial(
            staleSource,
            keyed: false,
            etag: '"fixture"',
          );
          final old = DateTime.now().subtract(const Duration(days: 2));
          for (final part in [partialFile(aged.source), peerPart, stalePart]) {
            await part.setLastModified(old);
            await File('${part.path}.json').setLastModified(old);
          }
          await metadata(stale).setLastModified(old);

          expect(await store.prune(maxAge: const Duration(days: 1)), isEmpty);
          expect(await fileDirectory(staleSource).exists(), isFalse);
          expect(await fileDirectory(aged.source).exists(), isFalse);
          expect(await recordDirectory(aged).exists(), isFalse);
          expect(await peerPart.exists(), isTrue);
          expect(await fresh.exists(), isTrue);
        },
      );

      test('an unreadable referenced entry protects all partials', () async {
        final store = await open('app.a');
        final peer = await open('app.b');
        final entry = await peer.ensure(single('/mmproj.gguf'));
        await File(
          p.join(root.path, 'entries', entry.id, 'entry.json'),
        ).writeAsString('{');
        final model = single('/model.gguf');
        final keyed = await seedPartial(model.source);
        final legacy = await seedPartial(
          single('/other.gguf').source,
          keyed: false,
        );
        await store.release(ModelStore.entryIdFor(model));
        await expectLater(
          store.remove(model.source.cacheKey),
          throwsA(isA<ModelCacheEntryInUseException>()),
        );
        await expectLater(
          store.clear(),
          throwsA(isA<ModelCacheEntryInUseException>()),
        );
        expect(await store.prune(maxAge: Duration.zero), isEmpty);
        expect(await keyed.exists(), isTrue);
        expect(await legacy.exists(), isTrue);
      });

      test(
        'a permanent refusal leaves other partials eligible for removal',
        () async {
          final store = await open('app.a');
          final pairEntry = await store.ensure(pair);
          await File(pairEntry.model.filePath).delete();
          final refused = await seedPartial(pair.source);
          final other = await seedPartial(single('/other.gguf').source);
          expect(
            (await Process.run('chmod', ['555', refused.parent.path])).exitCode,
            0,
          );
          try {
            await expectLater(
              store.release(pairEntry.id),
              throwsA(isA<FileSystemException>()),
            );
            expect(await File(pairEntry.projector!.filePath).exists(), isFalse);
            await expectLater(
              store.clear(),
              throwsA(isA<FileSystemException>()),
            );
            await expectLater(
              store.remove(single('/model.gguf').source.cacheKey),
              throwsA(isA<FileSystemException>()),
            );
            expect(await store.prune(maxAge: Duration.zero), isEmpty);
            expect(await refused.exists(), isTrue);
            expect(await other.exists(), isFalse);
          } finally {
            expect(
              (await Process.run('chmod', [
                '755',
                refused.parent.path,
              ])).exitCode,
              0,
            );
          }
        },
        skip: Platform.isWindows ? 'POSIX permissions' : false,
      );

      for (final ageLimit in [false, true]) {
        test(
          'evicts a completed model with a same-directory refresh partial ${ageLimit ? 'by age' : 'by size'}',
          () async {
            final store = await open('app.a');
            final model = single('/model.gguf');
            final file = await DefaultModelDownloadManager(
              defaultCacheDirectory: p.join(store.directory, 'files'),
            ).ensureModel(model.source);
            final partial = await seedPartial(model.source);
            await age(file);

            final removed = await store.prune(
              maxAge: ageLimit ? const Duration(days: 1) : null,
              maxBytes: ageLimit ? null : 0,
            );
            expect(removed.map((entry) => entry.cacheKey), [file.cacheKey]);
            expect(await partial.exists(), isFalse);
            expect(await File(file.filePath).exists(), isFalse);
          },
        );
      }

      test('an unreadable app reference protects only its keys', () async {
        final store = await open('app.a');
        final peer = await open('app.b');
        final entry = await peer.ensure(pair);
        await File(entry.model.filePath).delete();
        final partial = await seedPartial(pair.source);
        await File(
          p.join(
            recordDirectory(pair).path,
            'refs',
            referenceFiles(pair).single,
          ),
        ).writeAsString('{');
        final unrelated = await DefaultModelDownloadManager(
          defaultCacheDirectory: p.join(store.directory, 'files'),
        ).ensureModel(single('/other.gguf').source);

        final removed = await store.prune(maxBytes: 0);
        expect(removed.map((file) => file.cacheKey), [unrelated.cacheKey]);
        expect(await partial.exists(), isTrue);
        expect(await File(entry.projector!.filePath).exists(), isTrue);
      });

      test(
        'prunes empty stale metadata and the peer can recreate it',
        () async {
          final peer = await open('app.b');
          final model = single('/model.gguf');
          final entry = await peer.ensure(model);
          await File(entry.model.filePath).delete();
          final reference = referenceContents(model);
          final collector = await open('app.a');

          expect((await collector.prune()).map((file) => file.cacheKey), [
            model.source.cacheKey,
          ]);
          expect(await metadata(entry.model).exists(), isFalse);
          expect(referenceContents(model), reference);
          final reopened = await peer.ensure(model);
          expect(await File(reopened.model.filePath).readAsBytes(), modelBytes);
          expect(reopened.references.single.appId, 'app.b');
        },
      );

      test(
        'prune keeps an unreferenced model that finishes after inventory',
        () async {
          const route = '/model.gguf';
          final model = single(route);
          final store = await open('app.a');
          final entry = await store.ensure(model);
          await File(entry.model.filePath).delete();
          final files = p.join(store.directory, 'files');
          final staleMetadata =
              jsonDecode(await metadata(entry.model).readAsString())
                  as Map<String, Object?>;
          for (var i = 0; i < 500; i++) {
            final key = i.toRadixString(16).padLeft(64, '0');
            final directory = await Directory(
              p.join(files, 'stale-$i-${key.substring(0, 12)}'),
            ).create();
            await File(
              p.join(directory.path, 'metadata.json'),
            ).writeAsString(jsonEncode({...staleMetadata, 'cache_key': key}));
          }

          final gate = holdBody(route);
          final active = store.ensure(model);
          addTearDown(() async {
            if (!gate.isCompleted) gate.complete();
            await active;
          });
          await waitForPartial(model.source);
          await expectLater(
            store.release(entry.id),
            throwsA(isA<ModelCacheEntryInUseException>()),
          );
          final systemIO = _SystemIO();
          var scans = 0;
          final removed = await IOOverrides.runZoned(
            () => store.prune(),
            createDirectory: (path) {
              final directory = systemIO.createDirectory(path);
              if (!p.equals(p.normalize(p.absolute(path)), files)) {
                return directory;
              }
              return _AfterListDirectory(
                directory,
                onStart: () {},
                onFailure: () {},
                onComplete: () async {
                  if (++scans == 2) {
                    gate.complete();
                    await active;
                  }
                },
              );
            },
          );
          expect(gate.isCompleted, isTrue);
          expect(removed, hasLength(500));
          expect(
            await File((await active).model.filePath).length(),
            streamed.length,
          );
        },
      );
    });

    test('prune drops file metadata whose file is gone', () async {
      final a = await open('app.a');
      final entry = await a.ensure(single('/model.gguf'));
      await a.release(entry.id);
      final stale = DefaultModelDownloadManager(
        defaultCacheDirectory: p.join(a.directory, 'files'),
      );
      final file = await stale.ensureModel(single('/other.gguf').source);
      File(file.filePath).deleteSync();

      final removed = await a.prune();

      expect(removed.map((e) => e.fileName), ['other.gguf']);
      expect(Directory(p.dirname(file.filePath)).existsSync(), isFalse);
    });

    test('prune leaves core cleanup it cannot do for a later prune', () async {
      final a = await open('app.a');
      final files = p.join(a.directory, 'files');
      final stale = await DefaultModelDownloadManager(
        defaultCacheDirectory: files,
      ).ensureModel(single('/other.gguf').source);
      File(stale.filePath).deleteSync();
      final metadata = File(p.join(p.dirname(stale.filePath), 'metadata.json'));
      final metadataBytes = metadata.readAsBytesSync();
      final realFiles = Directory(files);
      final systemIO = _SystemIO();
      var listings = 0;
      var completedInventories = 0;
      var failedListings = 0;
      addTearDown(() => Process.run('chmod', ['755', files]));

      try {
        final removed = await IOOverrides.runZoned(
          () => a.prune(),
          createDirectory: (path) {
            final directory = systemIO.createDirectory(path);
            if (!p.equals(p.normalize(p.absolute(path)), files)) {
              return directory;
            }
            return _AfterListDirectory(
              directory,
              onStart: () => listings++,
              onFailure: () => failedListings++,
              onComplete: () async {
                if (++completedInventories != 1) {
                  return;
                }
                // Revoke listing permission after store inventory, before the
                // core cleanup pass. Metadata must remain a regular file.
                expect(
                  (await Process.run('chmod', ['333', files])).exitCode,
                  0,
                );
                await expectLater(
                  realFiles.list().toList(),
                  throwsA(isA<FileSystemException>()),
                );
              },
            );
          },
        );

        expect(removed, isEmpty);
        expect(completedInventories, 1);
        expect(listings, 2);
        expect(failedListings, 1);
        expect(metadata.readAsBytesSync(), metadataBytes);
        expect(Directory(p.dirname(stale.filePath)).existsSync(), isTrue);
      } finally {
        expect((await Process.run('chmod', ['755', files])).exitCode, 0);
      }

      expect((await a.prune()).map((e) => e.fileName), ['other.gguf']);
      expect(Directory(p.dirname(stale.filePath)).existsSync(), isFalse);
    }, skip: Platform.isWindows ? 'POSIX permissions' : false);

    test('prune deletes leftover entries without references', () async {
      final a = await open('app.a');
      final entry = await a.ensure(pair);
      File(p.join(root.path, 'entries', entry.id, 'refs')).parent
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => p.dirname(file.path).endsWith('refs'))
          .forEach((file) => file.deleteSync());

      await a.prune();

      expect(
        Directory(p.join(root.path, 'entries', entry.id)).existsSync(),
        isFalse,
      );
      expect(await storeFileNames(), ['mmproj.gguf', 'model.gguf']);
    });

    test('an unreadable referenced entry protects every file', () async {
      final a = await open('app.a');
      await a.ensure(single('/other.gguf'));
      final entry = await a.ensure(single('/model.gguf'));
      final foreign = Directory(p.join(root.path, 'entries', 'foreign'));
      File(p.join(foreign.path, 'refs', 'x.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{}');
      File(p.join(foreign.path, 'entry.json')).writeAsStringSync('{"v":9}');

      await a.release(entry.id);
      expect(await storeFileNames(), ['model.gguf', 'other.gguf']);
      expect(await a.prune(maxBytes: 0), isEmpty);
      expect(await storeFileNames(), ['model.gguf', 'other.gguf']);
      await expectLater(
        a.clear(),
        throwsA(isA<ModelCacheEntryInUseException>()),
      );
      expect(await storeFileNames(), ['model.gguf', 'other.gguf']);
    });
  });

  test('entry ids stay stable across store versions', () {
    // Every app sharing a store derives the same id; changing it orphans
    // existing entries.
    final model = LlamaModel(
      ModelSource.parse('hf://owner/repo/model.gguf'),
      projector: ModelSource.parse('hf://owner/repo/mmproj.gguf'),
    );

    expect(
      ModelStore.entryIdFor(model),
      '292ebbecf6ab9efd5fa017606e35fd223d39fdce0fa1c489c9613884f8944820',
    );
  });

  group('open', () {
    test('rejects a blank app id', () async {
      await expectLater(
        ModelStore.open(directory: root.path, appId: ' '),
        throwsA(isA<LlamaArgumentException>()),
      );
    });

    test('rejects a directory whose lock cannot be taken', () async {
      Directory(p.join(root.path, 'store.lock')).createSync();

      await expectLater(
        open('app.a'),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    });

    test('rejects a directory it cannot write', () async {
      final file = File(p.join(root.path, 'not-a-directory'))
        ..writeAsStringSync('');

      await expectLater(
        ModelStore.open(directory: p.join(file.path, 'store'), appId: 'a'),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    });
  });
}

/// The `dart` executable of the SDK running these tests.
String _dartExecutable() {
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    return p.join(flutterRoot, 'bin', Platform.isWindows ? 'dart.bat' : 'dart');
  }
  return 'dart';
}

final class _SystemIO extends IOOverrides {}

class _AfterListDirectory implements Directory {
  _AfterListDirectory(
    this.directory, {
    required this.onStart,
    required this.onComplete,
    required this.onFailure,
    this.mapEntity,
  });

  final Directory directory;
  final void Function() onStart;
  final Future<void> Function() onComplete;
  final void Function() onFailure;
  final FileSystemEntity Function(FileSystemEntity)? mapEntity;

  @override
  String get path => directory.path;
  @override
  Directory get absolute => directory.absolute;
  @override
  Future<bool> exists() => directory.exists();
  @override
  Future<String> resolveSymbolicLinks() => directory.resolveSymbolicLinks();
  @override
  String resolveSymbolicLinksSync() => directory.resolveSymbolicLinksSync();
  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) async* {
    onStart();
    try {
      await for (final entity in directory.list(
        recursive: recursive,
        followLinks: followLinks,
      )) {
        yield mapEntity?.call(entity) ?? entity;
      }
    } on FileSystemException {
      onFailure();
      rethrow;
    }
    await onComplete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

List<int> _corrupt(List<int> bytes) => [bytes.first ^ 1, ...bytes.skip(1)];

Future<void> _waitFor(bool Function() condition) async {
  final elapsed = Stopwatch()..start();
  while (!condition()) {
    if (elapsed.elapsed > const Duration(seconds: 5)) {
      throw TimeoutException(
        'The concurrent store call did not reach its gate.',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
