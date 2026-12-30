@TestOn('vm')
@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/model_load_options.dart';
import 'package:llamadart/src/core/models/model_source.dart';
import 'package:llamadart/src/platform/io/model_cache_entry_lock.dart';
import 'package:llamadart/src/platform/io/model_cache_read_lease.dart';
import 'package:llamadart/src/platform/io/model_download_manager_io.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../../support/dart_script_snapshot.dart';
import '../../../support/windows_directory_handle.dart';

void main() {
  late String childSnapshot;
  late Directory root;
  late HttpServer server;
  late DefaultModelDownloadManager manager;

  setUpAll(() async {
    childSnapshot = await compileDartScript(
      'test/support/model_cache_clear_child.dart',
    );
  });

  setUp(() async {
    root = await Directory.systemTemp.createTemp('llamadart_cache_removal_');
    addTearDown(() => root.delete(recursive: true));
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      request.response.headers.contentLength = 1024;
      request.response.add(List<int>.filled(1024, 7));
      await request.response.close();
    });
    addTearDown(() => server.close(force: true));
    manager = DefaultModelDownloadManager(defaultCacheDirectory: root.path);
  });

  Future<void> populate(int count) async {
    for (var i = 0; i < count; i += 1) {
      await manager.ensureModel(
        ModelSource.url(
          Uri.parse('http://127.0.0.1:${server.port}/model$i.gguf'),
          fileName: 'model$i.gguf',
        ),
      );
    }
  }

  for (final clear in [false, true]) {
    final operation = clear ? 'clear' : 'remove';

    group('$operation with an unlistable read lease directory', () {
      late String cacheKey;
      late File model;
      late Directory leases;

      setUp(() async {
        await populate(1);
        final entry = (await manager.list()).single;
        cacheKey = entry.cacheKey;
        model = File(entry.filePath);
        final directory = Directory(await model.parent.resolveSymbolicLinks());
        final lease = (await CachedModelReadLease.create(directory))!;
        addTearDown(lease.dispose);
        leases = cachedModelReadLeases(directory);
      });

      Future<void> remove() =>
          clear ? manager.clear() : manager.remove(cacheKey);

      Matcher typedError() => throwsA(
        isA<LlamaModelException>()
            .having((error) => error.message, 'message', contains('read lease'))
            .having(
              (error) => error.toString(),
              'description',
              allOf(
                isNot(contains(leases.path)),
                isNot(contains('private-cache-path')),
              ),
            ),
      );

      test(
        'reports a permission failure and leaves the model',
        () async {
          expect(Process.runSync('chmod', ['a-r', leases.path]).exitCode, 0);
          addTearDown(() => Process.runSync('chmod', ['u+r', leases.path]));
          await expectLater(remove(), typedError());
          expect(await model.exists(), isTrue);
        },
        testOn: '!windows',
        skip: _isRoot() ? 'root can list the directory' : null,
      );

      test(
        'reports an injected listing failure and leaves the model',
        () async {
          final system = IOOverrides.current ?? _SystemIO();
          await expectLater(
            IOOverrides.runZoned(
              remove,
              createDirectory: (candidate) {
                final directory = system.createDirectory(candidate);
                if (!path.equals(candidate, leases.path)) return directory;
                return _BeforeListDirectory(directory, () async {
                  throw const FileSystemException(
                    'permission denied',
                    'private-cache-path',
                  );
                });
              },
            ),
            typedError(),
          );
          expect(await model.exists(), isTrue);
        },
      );
    });
  }

  for (final operation in ['remove', 'clear', 'prune']) {
    test(
      '$operation still deletes completed entries with an unsearchable lock directory',
      () async {
        await populate(1);
        final entry = (await manager.list()).single;
        final file = File(entry.filePath);
        final leases = cachedModelReadLeases(file.parent)..createSync();
        final locks = leases.parent;
        expect(Process.runSync('chmod', ['000', locks.path]).exitCode, 0);
        addTearDown(() => Process.runSync('chmod', ['700', locks.path]));

        switch (operation) {
          case 'remove':
            await manager.remove(entry.cacheKey);
          case 'clear':
            await manager.clear();
          case 'prune':
            expect(
              (await manager.prune(maxBytes: 0)).single.cacheKey,
              entry.cacheKey,
            );
        }
        expect(await file.exists(), isFalse);
      },
      testOn: '!windows',
      skip: _isRoot() ? 'root can search the directory' : null,
    );
  }

  test(
    'remove tries a later noCache copy after a lease listing failure',
    () async {
      final source = ModelSource.url(
        Uri.parse('http://127.0.0.1:${server.port}/model.gguf'),
        fileName: 'model.gguf',
      );
      final entry = await manager.ensureModel(source);
      final copy = await manager.ensureModel(
        source,
        options: ModelLoadOptions(cachePolicy: ModelCachePolicy.noCache),
      );
      final file = File(entry.filePath);
      final copyFile = File(copy.filePath);
      final rootPath = await root.resolveSymbolicLinks();
      final directory = Directory(await file.parent.resolveSymbolicLinks());
      final copyDirectory = Directory(
        await copyFile.parent.resolveSymbolicLinks(),
      );
      final leases = cachedModelReadLeases(directory)..createSync();
      expect(copy.cacheKey, entry.cacheKey);
      final system = IOOverrides.current ?? _SystemIO();
      const osError = OSError('permission denied', 13);

      Object? failure;
      try {
        await IOOverrides.runZoned(
          () => manager.remove(entry.cacheKey),
          createDirectory: (candidate) {
            final real = system.createDirectory(candidate);
            if (path.equals(candidate, rootPath)) {
              return _BeforeListDirectory(
                real,
                () async {},
                entries: [directory, copyDirectory],
              );
            }
            if (path.equals(candidate, leases.path)) {
              return _BeforeListDirectory(real, () async {
                throw const FileSystemException(
                  'permission denied',
                  'private-cache-path',
                  osError,
                );
              });
            }
            return real;
          },
        );
      } catch (error) {
        failure = error;
      }
      expect(await file.exists(), isTrue);
      expect(await copyFile.exists(), isFalse);
      expect(
        failure,
        allOf(
          isA<LlamaModelException>().having(
            (error) => error.toString(),
            'description',
            contains('$osError'),
          ),
          isA<FileSystemException>()
              .having((error) => error.path, 'path', isNull)
              .having((error) => error.osError, 'osError', same(osError)),
        ),
      );
    },
  );

  test('publisher retries after a transient lease listing failure', () async {
    final windows = modelCacheWaitsForReaders;
    modelCacheWaitsForReaders = true;
    addTearDown(() => modelCacheWaitsForReaders = windows);
    final source = ModelSource.url(
      Uri.parse('http://127.0.0.1:${server.port}/model.gguf'),
      fileName: 'model.gguf',
    );
    final entry = Directory(path.join(root.path, source.cacheDirectoryName));
    final leases = cachedModelReadLeases(entry)..createSync(recursive: true);
    final system = IOOverrides.current ?? _SystemIO();
    var scans = 0;
    final published = await IOOverrides.runZoned(
      () =>
          manager.ensureModel(source, options: ModelLoadOptions(maxRetries: 1)),
      createDirectory: (candidate) {
        final real = system.createDirectory(candidate);
        if (!path.equals(candidate, leases.path)) return real;
        return _BeforeListDirectory(real, () async {
          if (++scans == 1) {
            throw const FileSystemException('temporary listing failure');
          }
        });
      },
    );
    expect(scans, 2);
    expect(
      await File(published.filePath).readAsBytes(),
      List<int>.filled(1024, 7),
    );
  });

  for (final clear in [true, false]) {
    test(
      'bulk removal sweeps aged cache temps and keeps fresh ones (clear: $clear)',
      () async {
        final locks = Directory(path.join(root.path, '.locks'))..createSync();
        final old = DateTime.now().subtract(const Duration(days: 2));
        final publication =
            File(
                path.join(
                  locks.path,
                  '${'a' * 64}.publication.0123456789abcdef.tmp',
                ),
              )
              ..createSync()
              ..setLastModifiedSync(old);
        final clock = File(path.join(locks.path, '.clock-0123456789abcdef.tmp'))
          ..createSync()
          ..setLastModifiedSync(old);
        final recent = File(
          path.join(locks.path, '${'a' * 64}.publication.1111111111111111.tmp'),
        )..createSync();
        final unrelated = File(path.join(locks.path, 'unrelated.tmp'))
          ..createSync()
          ..setLastModifiedSync(old);
        if (clear) {
          await manager.clear();
        } else {
          await manager.prune();
        }
        expect(publication.existsSync(), isFalse);
        expect(clock.existsSync(), isFalse);
        expect(recent.existsSync(), isTrue);
        expect(unrelated.existsSync(), isTrue);
      },
    );
  }

  group('removing abandoned partials', () {
    late ModelSource source;
    late Directory directory;
    late File part;
    late File sidecar;

    setUp(() {
      source = ModelSource.url(
        Uri.parse('http://127.0.0.1:${server.port}/partial.gguf'),
      );
      directory = Directory(path.join(root.path, source.cacheDirectoryName));
      part = File(path.join(directory.path, '${source.fileName}.part'));
      sidecar = File('${part.path}.json');
    });

    Future<void> seed({String? key, bool validatorOnly = false}) async {
      await directory.create(recursive: true);
      await part.writeAsBytes([1, 2, 3]);
      await sidecar.writeAsString(
        jsonEncode({
          if (!validatorOnly) 'cache_key': key ?? source.cacheKey,
          if (!validatorOnly) 'file_name': source.fileName,
          'etag': '"fixture"',
        }),
      );
    }

    test(
      'a fresh read lease blocks removing a partial after the completed file disappears',
      () async {
        await seed();
        await Directory(path.join(root.path, '.locks')).create();
        final lease = (await CachedModelReadLease.create(directory))!;
        addTearDown(lease.dispose);
        await expectLater(
          manager.removePartialDownload(source.cacheKey),
          throwsA(isA<ModelCacheEntryInUseException>()),
        );
        expect(await part.exists(), isTrue);
        await lease.dispose();
        expect(await manager.removePartialDownload(source.cacheKey), isTrue);
      },
    );

    test('removes an exact owner with an orphaned sidecar name', () async {
      await seed();
      await sidecar.rename(
        path.join(
          directory.path,
          '${source.fileName}.0123456789abcdef.part.json',
        ),
      );
      expect(await manager.removePartialDownload(source.cacheKey), isTrue);
      expect(await directory.exists(), isFalse);
      expect(await manager.removePartialDownload(source.cacheKey), isFalse);
    });

    test(
      'ordinary remove does not match a legacy partial by key prefix',
      () async {
        final completed = await manager.ensureModel(source);
        final legacy = await Directory(
          path.join(root.path, 'legacy-${source.cacheKey.substring(0, 12)}'),
        ).create();
        final legacyPart = await File(
          path.join(legacy.path, 'legacy.gguf.part'),
        ).writeAsBytes([1, 2, 3]);

        await manager.remove(source.cacheKey);
        expect(await File(completed.filePath).exists(), isFalse);
        expect(await legacyPart.readAsBytes(), [1, 2, 3]);
      },
    );

    test('ordinary prune keeps a partial alongside stale metadata', () async {
      final completed = await manager.ensureModel(source);
      await File(completed.filePath).delete();
      await seed(validatorOnly: true);

      expect(await manager.prune(), isEmpty);
      expect(await part.exists(), isTrue);
      expect(await manager.removePartialDownload(source.cacheKey), isTrue);
      expect(await directory.exists(), isFalse);
    });

    test(
      'ordinary prune rechecks for a partial under the entry lock',
      () async {
        final completed = await manager.ensureModel(source);
        await File(completed.filePath).delete();
        final original = modelCacheEntryLocker;
        addTearDown(() => modelCacheEntryLocker = original);
        modelCacheEntryLocker = (lockPath, {required throwIfCancelled}) async {
          final lock = await original(
            lockPath,
            throwIfCancelled: throwIfCancelled,
          );
          if (path.basename(lockPath) == '${source.cacheDirectoryName}.lock') {
            await seed();
          }
          return lock;
        };

        expect(await manager.prune(), isEmpty);
        expect(await part.exists(), isTrue);
        expect(await sidecar.exists(), isTrue);
      },
    );

    test(
      'accepts an orphaned short sidecar temp beside an owned partial',
      () async {
        await seed();
        await File(
          path.join(directory.path, '.part-metadata-0123456789abcdef.tmp'),
        ).writeAsString('{');

        expect(await manager.removePartialDownload(source.cacheKey), isTrue);
        expect(await directory.exists(), isFalse);
      },
    );

    for (final kind in [
      'legacy',
      'wrong key',
      'conflicting metadata',
      'malformed metadata',
      'malformed sidecar',
      'completed file',
      'unexpected file',
      'unrelated sidecar-shaped temp file',
      'nested directory',
      'link',
      'transient directory',
    ]) {
      test(
        'keeps $kind',
        () async {
          if (kind == 'conflicting metadata') {
            final completed = await manager.ensureModel(source);
            await File(completed.filePath).delete();
            final metadata = File(path.join(directory.path, 'metadata.json'));
            final json =
                jsonDecode(await metadata.readAsString())
                    as Map<String, Object?>;
            json['cache_key'] =
                '${source.cacheKey.substring(0, 63)}'
                '${source.cacheKey.endsWith('0') ? '1' : '0'}';
            await metadata.writeAsString(jsonEncode(json));
          }
          await seed(
            validatorOnly: kind == 'legacy',
            key: kind == 'wrong key'
                ? '${source.cacheKey.substring(0, 63)}'
                      '${source.cacheKey.endsWith('0') ? '1' : '0'}'
                : null,
          );
          switch (kind) {
            case 'malformed metadata':
              await File(
                path.join(directory.path, 'metadata.json'),
              ).writeAsString('{');
            case 'malformed sidecar':
              await sidecar.writeAsString('{');
            case 'completed file':
              await File(
                path.join(directory.path, source.fileName),
              ).writeAsBytes([7]);
            case 'unexpected file':
              await File(
                path.join(directory.path, 'notes.txt'),
              ).writeAsString('keep');
            case 'unrelated sidecar-shaped temp file':
              await File(
                path.join(
                  directory.path,
                  '${source.fileName}.0123456789abcdef.part.json.0123456789abcdef.tmp',
                ),
              ).writeAsString('keep');
            case 'nested directory':
              await Directory(path.join(directory.path, 'nested')).create();
            case 'link':
              await Link(path.join(directory.path, 'link')).create(part.path);
            case 'transient directory':
              directory = await directory.rename(
                '${directory.path}-nocache-123',
              );
          }
          expect(await manager.removePartialDownload(source.cacheKey), isFalse);
          expect(await directory.exists(), isTrue);
        },
        skip: kind == 'link' && Platform.isWindows
            ? 'Symbolic links need privileges'
            : false,
      );
    }

    test('age compares every file rather than the directory mtime', () async {
      await seed();
      const age = Duration(days: 1);
      final old = DateTime.now().subtract(const Duration(days: 2));
      await sidecar.setLastModified(old);
      expect(
        await manager.removePartialDownload(source.cacheKey, maxAge: age),
        isFalse,
      );
      await part.setLastModified(old);
      expect(
        await manager.removePartialDownload(source.cacheKey, maxAge: age),
        isTrue,
      );
    });

    for (final finishDownload in [false, true]) {
      test(
        'rechecks ${finishDownload ? 'completion' : 'age'} under the entry lock',
        () async {
          await seed();
          const age = Duration(days: 1);
          final old = DateTime.now().subtract(const Duration(days: 2));
          await part.setLastModified(old);
          await sidecar.setLastModified(old);
          final original = modelCacheEntryLocker;
          addTearDown(() => modelCacheEntryLocker = original);
          modelCacheEntryLocker =
              (lockPath, {required throwIfCancelled}) async {
                final lock = await original(
                  lockPath,
                  throwIfCancelled: throwIfCancelled,
                );
                if (path.basename(lockPath) ==
                    '${source.cacheDirectoryName}.lock') {
                  if (finishDownload) {
                    await File(
                      path.join(directory.path, source.fileName),
                    ).writeAsBytes([7]);
                  } else {
                    await part.setLastModified(DateTime.now());
                  }
                }
                return lock;
              };

          expect(
            await manager.removePartialDownload(source.cacheKey, maxAge: age),
            isFalse,
          );
          expect(await part.exists(), isTrue);
        },
      );
    }

    test(
      'lockless removal keeps a partial and names the missing lock',
      () async {
        await manager.ensureModel(source);
        await seed();
        final original = modelCacheEntryLocker;
        modelCacheEntryLocker = (lockPath, {required throwIfCancelled}) async =>
            null;
        addTearDown(() => modelCacheEntryLocker = original);
        final unavailable = throwsA(
          isA<ModelCacheEntryInUseException>().having(
            (error) => error.message,
            'message',
            contains('cross-process lock'),
          ),
        );

        await expectLater(manager.remove(source.cacheKey), unavailable);
        await expectLater(manager.clear(), unavailable);
        expect(await part.exists(), isTrue);
        await part.delete();
        await sidecar.delete();
        await manager.remove(source.cacheKey);
        expect(await directory.exists(), isFalse);
      },
    );

    test(
      'Windows keeps the sidecar when an open partial cannot be deleted',
      () async {
        await seed();
        final handle = await part.open(mode: FileMode.append);
        try {
          final inUse = throwsA(isA<ModelCacheEntryInUseException>());
          await expectLater(
            manager.removePartialDownload(source.cacheKey),
            inUse,
          );
          await expectLater(manager.clear(), inUse);
          expect(await part.exists(), isTrue);
          expect(await sidecar.exists(), isTrue);
          expect(await manager.prune(maxAge: Duration.zero), isEmpty);
        } finally {
          await handle.close();
        }
      },
      testOn: 'windows',
    );
  });

  test('clears in several processes and this one report no entry in use, '
      'since each takes the removal lock until it finishes deleting', () async {
    for (var round = 0; round < 3; round += 1) {
      await populate(60);
      final goDirectory = await Directory.systemTemp.createTemp(
        'llamadart_cache_removal_go_',
      );
      addTearDown(() => goDirectory.delete(recursive: true));
      final go = path.join(goDirectory.path, 'go');
      final children = <Process>[];
      final lines = <StreamIterator<String>>[];
      for (var i = 0; i < 3; i += 1) {
        final child = await Process.start(Platform.resolvedExecutable, <String>[
          childSnapshot,
          root.path,
          go,
        ]);
        addTearDown(() async {
          child.kill();
          await child.exitCode;
        });
        children.add(child);
        lines.add(
          StreamIterator(
            child.stdout
                .transform(utf8.decoder)
                .transform(const LineSplitter()),
          ),
        );
      }
      Future<Map<String, Object?>> nextEvent(
        StreamIterator<String> lines,
      ) async {
        expect(
          await lines.moveNext().timeout(const Duration(seconds: 60)),
          isTrue,
        );
        return jsonDecode(lines.current) as Map<String, Object?>;
      }

      for (final childLines in lines) {
        expect((await nextEvent(childLines))['event'], 'ready');
      }
      File(go).writeAsStringSync('go');

      await manager.clear();
      for (final childLines in lines) {
        final done = await nextEvent(childLines);
        expect(done['errors'], isEmpty);
        expect(done['inUse'], 0);
      }
      for (final child in children) {
        await child.exitCode;
      }
      for (final childLines in lines) {
        await childLines.cancel();
      }
      expect(await manager.list(), isEmpty);
    }
  });

  group('on Windows, an entry another remover is deleting', () {
    late Directory entry;
    late _EntryTypeOverrides overrides;

    setUp(() async {
      await populate(1);
      entry = root.listSync().whereType<Directory>().singleWhere(
        (directory) => path.basename(directory.path) != '.locks',
      );
      overrides = _EntryTypeOverrides(entry.path);
    });

    /// Empties the entry and holds it pending delete until the returned
    /// function finishes deleting it.
    void Function() markPendingDelete() {
      for (final file in entry.listSync().whereType<File>()) {
        file.deleteSync();
      }
      final finishDelete = markWindowsDirectoryDeletePending(entry.path);
      addTearDown(finishDelete);
      return finishDelete;
    }

    Future<T> withOverrides<T>(Future<T> Function() body) =>
        IOOverrides.runWithIOOverrides(body, overrides);

    Future<void> clear() => withOverrides(manager.clear);

    /// Starts [operation] and holds it at the removal lock, after it has
    /// checked the entry, until the returned function runs.
    Future<({Future<void> clearing, void Function() proceed})>
    heldAtRemovalLock(Future<void> Function() operation) async {
      final waiting = Completer<void>();
      final proceed = Completer<void>();
      modelCacheEntryLocker = (lockPath, {required throwIfCancelled}) async {
        if (path.basename(lockPath) == '.removal.lock' &&
            !waiting.isCompleted) {
          waiting.complete();
          await proceed.future;
        }
        return acquireModelCacheEntryLock(
          lockPath,
          throwIfCancelled: throwIfCancelled,
        );
      };
      addTearDown(() => modelCacheEntryLocker = acquireModelCacheEntryLock);
      void release() {
        if (!proceed.isCompleted) {
          proceed.complete();
        }
      }

      final clearing = withOverrides(operation);
      addTearDown(() async {
        release();
        await clearing.then<void>((_) {}, onError: (Object _) {});
      });
      await waiting.future.timeout(
        const Duration(seconds: 10),
        onTimeout: () => throw StateError(
          'The operation never reached the .removal.lock: it no longer takes '
          'the lock this test holds it at.',
        ),
      );
      return (clearing: clearing, proceed: release);
    }

    Future<({Future<void> clearing, void Function() proceed})>
    clearHeldAtRemovalLock() => heldAtRemovalLock(manager.clear);

    void expectOnlyLocksLeftOnceDeleted(void Function() finishDelete) {
      finishDelete();
      expect(
        root.listSync().map((entity) => path.basename(entity.path)),
        <String>['.locks'],
      );
    }

    test('reads as missing and fails to open with access denied', () {
      markPendingDelete();

      expect(
        FileSystemEntity.typeSync(entry.path, followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(entry.resolveSymbolicLinksSync, throwsA(_accessDenied));
    });

    test('is skipped when the deletion starts after clear finds the entry '
        'and before it resolves it', () async {
      void Function()? finishDelete;
      overrides.afterFirstCheck = () async =>
          finishDelete = markPendingDelete();

      await clear();

      expect(finishDelete, isNotNull);
      expectOnlyLocksLeftOnceDeleted(finishDelete!);
    });

    test('is skipped when the deletion happens while clear waits for the '
        'removal lock', () async {
      final held = await clearHeldAtRemovalLock();
      final finishDelete = markPendingDelete();
      held.proceed();

      await held.clearing;
      expectOnlyLocksLeftOnceDeleted(finishDelete);
    });

    test('is skipped by remove when the deletion happens while it waits for '
        'the removal lock', () async {
      final cacheKey = (await manager.list()).single.cacheKey;
      final held = await heldAtRemovalLock(() => manager.remove(cacheKey));
      final finishDelete = markPendingDelete();
      held.proceed();

      await held.clearing;
      expectOnlyLocksLeftOnceDeleted(finishDelete);
    });

    test('is skipped by prune when the deletion happens while it waits for '
        'the removal lock', () async {
      final held = await heldAtRemovalLock(
        () => manager.prune(maxAge: Duration.zero),
      );
      final finishDelete = markPendingDelete();
      held.proceed();

      await held.clearing;
      expectOnlyLocksLeftOnceDeleted(finishDelete);
    });

    test('is not skipped when the entry still reads as a directory: clear '
        'reports the access denial', () async {
      markPendingDelete();
      overrides.reportAsDirectory = true;

      await expectLater(clear(), throwsA(_accessDenied));
    });

    test('is not skipped when the entry still reads as a directory under the '
        'removal lock: clear cannot lock it', () async {
      final held = await clearHeldAtRemovalLock();
      markPendingDelete();
      overrides.reportAsDirectory = true;
      held.proceed();

      await expectLater(held.clearing, throwsA(isA<LlamaStateException>()));
    });
  }, testOn: 'windows');

  test('clear removes a stray .removal directory instead of reporting it in '
      'use', () async {
    await populate(1);
    Directory(path.join(root.path, '.removal')).createSync();

    await manager.clear().timeout(const Duration(seconds: 10));

    expect(
      root.listSync().map((entity) => path.basename(entity.path)),
      <String>['.locks'],
    );
  });

  for (final name in <String>['.REMOVAL', '.Removal']) {
    test('clear removes a stray $name directory instead of reporting it in '
        'use', () async {
      await populate(1);
      Directory(path.join(root.path, name)).createSync();

      await manager.clear().timeout(const Duration(seconds: 10));

      expect(
        root.listSync().map((entity) => path.basename(entity.path)),
        <String>['.locks'],
      );
    });
  }

  test('overlapping clears take turns removing stray and transient '
      'directories', () async {
    for (var round = 0; round < 30; round += 1) {
      for (var i = 0; i < 20; i += 1) {
        final directory = Directory(
          path.join(root.path, 'model$i-0123456789ab-nocache-$i'),
        )..createSync();
        File(path.join(directory.path, 'model.part')).writeAsStringSync('x');
      }
      Directory(path.join(root.path, '.removal')).createSync();

      await Future.wait(<Future<void>>[
        manager.clear(),
        manager.clear(),
        manager.clear(),
      ]);

      expect(
        root.listSync().whereType<Directory>().map(
          (directory) => path.basename(directory.path),
        ),
        everyElement('.locks'),
      );
    }
  });

  test('overlapping prunes by size remove only what the limit needs', () async {
    await populate(3);

    final results = await Future.wait(<Future<Object?>>[
      manager.prune(maxBytes: 2048),
      manager.prune(maxBytes: 2048),
    ]);

    final removed = [
      for (final result in results) ...(result as List<Object?>),
    ];
    expect(removed, hasLength(1));
    expect(await manager.list(), hasLength(2));
  });

  test('ordinary remove tries later directories after a refusal', () async {
    ModelSource source(String name) => ModelSource.huggingFace(
      repoId: 'fixtures/models',
      filePath: 'model.gguf',
      fileName: name,
    ).withResolvedUri(Uri.parse('http://127.0.0.1:${server.port}/model.gguf'));
    final first = await manager.ensureModel(source('one.gguf'));
    final second = await manager.ensureModel(source('two.gguf'));
    expect(first.cacheKey, second.cacheKey);
    final paths = <String>[
      for (final entry in [first, second])
        await File(entry.filePath).parent.resolveSymbolicLinks(),
    ];
    final overrides = _SystemIO();
    final visited = <String>[];

    await expectLater(
      IOOverrides.runZoned(
        () => manager.remove(first.cacheKey),
        createDirectory: (candidate) {
          final directory = overrides.createDirectory(candidate);
          if (!paths.any(
            (directoryPath) => path.equals(candidate, directoryPath),
          )) {
            return directory;
          }
          return _BeforeListDirectory(directory, () async {
            visited.add(candidate);
            if (visited.length == 1) {
              throw FileSystemException('delete refused', candidate);
            }
          });
        },
      ),
      throwsA(
        isA<FileSystemException>().having(
          (error) => error.message,
          'message',
          'delete refused',
        ),
      ),
    );
    expect(visited, hasLength(2));
    expect(await Directory(visited.first).exists(), isTrue);
    expect(await Directory(visited.last).exists(), isFalse);
  });

  test(
    'ordinary remove tolerates a directory vanishing before deletion',
    () async {
      await populate(1);
      final entry = (await manager.list()).single;
      final directoryPath = await File(
        entry.filePath,
      ).parent.resolveSymbolicLinks();
      final overrides = _SystemIO();
      var vanished = false;
      await IOOverrides.runZoned(
        () => manager.remove(entry.cacheKey),
        createDirectory: (candidate) {
          final directory = overrides.createDirectory(candidate);
          if (!path.equals(candidate, directoryPath)) return directory;
          return _BeforeListDirectory(directory, () async {
            await directory.delete(recursive: true);
            vanished = true;
          });
        },
      );
      expect(vanished, isTrue);
      expect(await Directory(directoryPath).exists(), isFalse);
    },
  );
}

bool _isRoot() =>
    !Platform.isWindows &&
    Process.runSync('id', ['-u']).stdout.toString().trim() == '0';

final class _SystemIO extends IOOverrides {}

final class _BeforeListDirectory implements Directory {
  _BeforeListDirectory(this.directory, this.beforeList, {this.entries});

  final Directory directory;
  final Future<void> Function() beforeList;
  final List<Directory>? entries;

  @override
  Directory get absolute => directory.absolute;

  @override
  Future<bool> exists() => directory.exists();

  @override
  String get path => directory.path;

  @override
  Directory get parent => directory.parent;

  @override
  Future<String> resolveSymbolicLinks() => directory.resolveSymbolicLinks();

  @override
  String resolveSymbolicLinksSync() => directory.resolveSymbolicLinksSync();

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      directory.delete(recursive: recursive);

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) async* {
    await beforeList();
    final ordered = entries;
    if (ordered != null) {
      yield* Stream.fromIterable(ordered);
    } else {
      yield* directory.list(recursive: recursive, followLinks: followLinks);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final Matcher _accessDenied = isA<FileSystemException>().having(
  (error) => error.osError?.errorCode,
  'errorCode',
  5,
);

/// Reports [entryPath]'s type as the file system does, but can run
/// [afterFirstCheck] once right after its first check, or report it as a
/// directory.
final class _EntryTypeOverrides extends IOOverrides {
  _EntryTypeOverrides(this.entryPath);

  final String entryPath;
  Future<void> Function()? afterFirstCheck;
  bool reportAsDirectory = false;

  bool _isEntry(String candidate) => path.equals(
    path.normalize(path.absolute(candidate)),
    path.normalize(path.absolute(entryPath)),
  );

  @override
  Future<FileSystemEntityType> fseGetType(
    String candidate,
    bool followLinks,
  ) async {
    final type = await super.fseGetType(candidate, followLinks);
    if (!_isEntry(candidate)) {
      return type;
    }
    final hook = afterFirstCheck;
    afterFirstCheck = null;
    await hook?.call();
    return reportAsDirectory ? FileSystemEntityType.directory : type;
  }

  @override
  FileSystemEntityType fseGetTypeSync(String candidate, bool followLinks) {
    final type = super.fseGetTypeSync(candidate, followLinks);
    return reportAsDirectory && _isEntry(candidate)
        ? FileSystemEntityType.directory
        : type;
  }
}
