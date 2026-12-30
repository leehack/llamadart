@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/platform/io/model_cache_entry_lock.dart';
import 'package:llamadart/src/platform/io/model_cache_read_lease.dart';
import 'package:llamadart/src/platform/io/model_file_sha256.dart';
import 'package:llamadart/src/platform/io/model_import_staging.dart';
import 'package:llamadart/src/platform/io/windows_delete_refusal.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late Directory root;
  late DefaultModelDownloadManager manager;
  final source = ModelSource.url(
    Uri.parse('https://example.com/m/tiny.gguf?token=SECRET'),
    fileName: 'tiny.gguf',
  );
  final payload = utf8.encode('downloaded-by-a-platform-executor');
  final digest = sha256.convert(payload).toString();

  setUp(() {
    temp = Directory.systemTemp.createTempSync('llamadart_import_');
    addTearDown(() {
      if (!Platform.isWindows) {
        Process.runSync('chmod', ['-R', 'u+w', temp.path]);
      }
      temp.deleteSync(recursive: true);
    });
    root = Directory(path.join(temp.path, 'cache'));
    manager = DefaultModelDownloadManager(defaultCacheDirectory: root.path);
  });

  File download([List<int>? bytes, String dir = 'incoming']) {
    return File(path.join(temp.path, dir, 'CFNetworkDownload_x.tmp'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes ?? payload);
  }

  List<String> entryFiles(ModelCacheEntry entry) => Directory(
    path.dirname(entry.filePath),
  ).listSync().map((entity) => path.basename(entity.path)).toList()..sort();

  final modelError = throwsA(isA<LlamaModelException>());
  final stateError = throwsA(isA<LlamaStateException>());

  Future<PreparedModelImport> prepare(
    File file, {
    ModelDownloadCancelToken? token,
  }) => manager.prepareDownloadedFile(
    source,
    file.path,
    options: ModelLoadOptions(sha256: digest, cancelToken: token),
  );

  Directory staging() => Directory(path.join(root.path, '.staging'));

  File abandonedImport() =>
      File(path.join(staging().path, '0000000000000000.import'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(payload)
        ..setLastModifiedSync(DateTime.now().subtract(const Duration(days: 7)));

  for (final operation in ['import', 'ensure', 'cacheOnly']) {
    test('$operation staging cleanup respects the cache policy', () async {
      final file = download();
      if (operation != 'import') {
        await manager.importDownloadedFile(source, file.path);
      }
      final abandoned = abandonedImport();
      if (operation != 'import') {
        await manager.ensureModel(
          source,
          options: ModelLoadOptions(
            cachePolicy: operation == 'cacheOnly'
                ? ModelCachePolicy.cacheOnly
                : ModelCachePolicy.preferCached,
          ),
        );
      } else {
        await manager.importDownloadedFile(source, file.path);
      }
      expect(abandoned.existsSync(), operation == 'cacheOnly');
    });
  }

  for (final operation in ['clear', 'prune', 'vanished']) {
    test(
      'a prepared staging copy survives $operation or can be restaged',
      () async {
        final file = download();
        final prepared = await prepare(file);
        addTearDown(prepared.dispose);
        await prepared.stageCopy();
        final copy = staging().listSync().single as File;
        final peer = DefaultModelDownloadManager(
          defaultCacheDirectory: root.path,
        );
        if (operation == 'vanished') {
          await copy.delete();
          expect(await manager.commitDownloadedFile(prepared), isNull);
          await prepared.stageCopy();
        } else {
          if (operation == 'clear') {
            await peer.clear();
          } else {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await peer.prune(maxAge: Duration.zero);
          }
          expect(copy.existsSync(), isTrue);
        }
        final entry = await manager.commitDownloadedFile(prepared);
        expect(entry, isNotNull);
        expect(await File(entry!.filePath).readAsBytes(), payload);
      },
    );
  }

  for (final pinned in [false, true]) {
    test('accepts chmod alone during preparation (pinned: $pinned)', () async {
      final file = download();
      final before = await file.stat();
      final hasher = modelDownloadFileSha256;
      final system = IOOverrides.current ?? _SystemIO();
      var hashCalls = 0;
      var changed = false;
      addTearDown(() => modelDownloadFileSha256 = hasher);
      Future<void> chmod() async {
        if (changed) return;
        changed = true;
        expect((await Process.run('chmod', ['u-w', file.path])).exitCode, 0);
        final after = await file.stat();
        expect(after.modified, before.modified);
        expect(after.changed, isNot(before.changed));
      }

      modelDownloadFileSha256 = (target, {cancelToken}) async {
        final result = await hasher(target, cancelToken: cancelToken);
        if (++hashCalls == 1) await chmod();
        return result;
      };
      final entry = await IOOverrides.runZoned(
        () => manager.importDownloadedFile(
          source,
          file.path,
          options: ModelLoadOptions(sha256: pinned ? digest : null),
        ),
        createFile: (name) => name == file.path && !pinned
            ? _ObservedDownload(file, () async {}, onStat: chmod)
            : system.createFile(name),
      );
      expect(await File(entry.filePath).readAsBytes(), payload);
      expect(hashCalls, pinned ? greaterThanOrEqualTo(2) : 0);
    }, testOn: '!windows');
  }

  test('rehashes same-size bytes rewritten with their old mtime', () async {
    final file = download();
    final originalMtime = DateTime.utc(2026, 1, 1);
    await file.setLastModified(originalMtime);
    final hasher = modelDownloadFileSha256;
    addTearDown(() => modelDownloadFileSha256 = hasher);
    var passes = 0;
    final changed = List.filled(payload.length, 0);
    modelDownloadFileSha256 = (target, {cancelToken}) async {
      final actual = await hasher(target, cancelToken: cancelToken);
      if (++passes == 1) {
        await file.writeAsBytes(changed);
        await file.setLastModified(originalMtime);
      }
      return actual;
    };

    await expectLater(
      manager.importDownloadedFile(
        source,
        file.path,
        options: ModelLoadOptions(sha256: digest),
      ),
      throwsA(
        isA<LlamaModelException>().having(
          (error) => error.message,
          'message',
          contains('Checksum mismatch for staged'),
        ),
      ),
    );
    expect(passes, 2);
    expect(await file.readAsBytes(), changed);
    expect(await manager.list(), isEmpty);
  }, testOn: '!windows');

  test(
    'a Windows import waits for readers before replacing the cached model',
    () async {
      final windows = modelCacheWaitsForReaders;
      modelCacheWaitsForReaders = true;
      addTearDown(() => modelCacheWaitsForReaders = windows);
      final old = await manager.importDownloadedFile(
        source,
        download([1, 2], 'old').path,
      );
      final destination = File(old.filePath);
      final incoming = download();
      final prepared = await prepare(incoming);
      addTearDown(prepared.dispose);
      final lease = (await CachedModelReadLease.create(destination.parent))!;
      addTearDown(lease.dispose);
      final acquired = Completer<void>();
      final locker = modelCacheEntryLocker;
      addTearDown(() => modelCacheEntryLocker = locker);
      modelCacheEntryLocker = (name, {required throwIfCancelled}) async {
        final lock = await locker(name, throwIfCancelled: throwIfCancelled);
        if (lock != null && !acquired.isCompleted) acquired.complete();
        return lock;
      };
      var finished = false;
      final committing = manager
          .commitDownloadedFile(prepared)
          .whenComplete(() => finished = true);
      try {
        await acquired.future.timeout(const Duration(seconds: 10));
        await Future<void>.delayed(const Duration(milliseconds: 250));
        expect(finished, isFalse);
        expect(await destination.readAsBytes(), [1, 2]);
      } finally {
        await lease.dispose();
        await committing.timeout(const Duration(seconds: 10));
      }
      expect((await committing)!.sha256, digest);
      expect(await destination.readAsBytes(), payload);
    },
  );

  for (final changed in [false, true]) {
    test(
      'staging commit only consumes unchanged sources (changed: $changed)',
      () async {
        final file = download();
        final prepared = await prepare(file);
        addTearDown(prepared.dispose);
        await prepared.stageCopy();
        if (changed) await file.writeAsBytes([1, 2, 3]);
        final entry = await manager.commitDownloadedFile(prepared);
        expect(await File(entry!.filePath).readAsBytes(), payload);
        expect(file.existsSync(), changed);
        if (changed) expect(await file.readAsBytes(), [1, 2, 3]);
      },
    );
  }

  test(
    'import rejects a permanent direct rename error without staging',
    () async {
      final file = download();
      final system = IOOverrides.current ?? _SystemIO();
      var copied = false;
      await IOOverrides.runZoned(
        () => expectLater(
          manager.importDownloadedFile(source, file.path),
          modelError,
        ),
        createFile: (name) => name == file.path
            ? _ObservedDownload(
                file,
                () async => copied = true,
                onRename: (_) async => throw _renameError(999),
              )
            : system.createFile(name),
      );
      expect(copied, isFalse);
      expect(file.existsSync(), isTrue);
    },
  );

  for (final scenario in [
    'source sharing',
    'loaded destination',
    'busy destination',
    'rollback',
  ]) {
    test('Windows import handles $scenario', () async {
      final originalPlatform = modelImportUsesWindowsRename;
      modelImportUsesWindowsRename = true;
      addTearDown(() => modelImportUsesWindowsRename = originalPlatform);
      final system = IOOverrides.current ?? _SystemIO();
      final destination = File(
        path.join(root.path, source.cacheDirectoryName, source.fileName),
      );
      if (scenario != 'source sharing') {
        await manager.importDownloadedFile(source, download([1, 2]).path);
      }
      final file = download();
      var copied = false;
      Future<File> rename(String newPath) async {
        if (scenario == 'source sharing') throw _renameError(32);
        if (destination.existsSync()) throw _renameError(1224);
        if (scenario == 'rollback') throw _renameError(1117);
        return file.rename(newPath);
      }

      await IOOverrides.runZoned(
        () async {
          final result = manager.importDownloadedFile(source, file.path);
          if (scenario == 'busy destination' || scenario == 'rollback') {
            await expectLater(result, modelError);
            expect(await destination.readAsBytes(), [1, 2]);
            expect(file.existsSync(), isTrue);
          } else {
            final entry = await result;
            expect(await File(entry.filePath).readAsBytes(), payload);
          }
        },
        createFile: (name) {
          if (name == file.path) {
            return _ObservedDownload(
              file,
              () async => copied = true,
              onRename: rename,
            );
          }
          if (name == destination.path && scenario == 'busy destination') {
            return _ObservedDownload(
              destination,
              () async {},
              onRename: (_) async => throw _renameError(32),
            );
          }
          return system.createFile(name);
        },
      );
      expect(copied, scenario == 'source sharing');
      expect(
        destination.parent.listSync().map((file) => file.path),
        everyElement(isNot(endsWith('.bak'))),
      );
    });
  }

  test(
    'cancellation after moving the previous file aside restores it',
    () async {
      final originalPlatform = modelImportUsesWindowsRename;
      modelImportUsesWindowsRename = true;
      addTearDown(() => modelImportUsesWindowsRename = originalPlatform);
      final existing = await manager.importDownloadedFile(
        source,
        download([1, 2]).path,
      );
      final destination = File(existing.filePath);
      final incoming = download();
      final token = ModelDownloadCancelToken();
      final system = IOOverrides.current ?? _SystemIO();
      var movedAside = false;
      await IOOverrides.runZoned(
        () async {
          final prepared = await prepare(incoming);
          try {
            await expectLater(
              manager.commitDownloadedFile(prepared, cancelToken: token),
              stateError,
            );
          } finally {
            await prepared.dispose();
          }
        },
        createFile: (name) {
          if (name == incoming.path) {
            return _ObservedDownload(
              incoming,
              () async {},
              onRename: (_) async => throw _renameError(32),
            );
          }
          if (name == destination.path) {
            return _ObservedDownload(
              destination,
              () async {},
              onRename: (backup) async {
                final moved = await destination.rename(backup);
                movedAside = true;
                token.cancel();
                return moved;
              },
            );
          }
          return system.createFile(name);
        },
      );
      expect(movedAside, isTrue);
      expect(await destination.readAsBytes(), [1, 2]);
      expect(await incoming.readAsBytes(), payload);
      expect(entryFiles(existing), everyElement(isNot(endsWith('.bak'))));
    },
  );

  test(
    'a slow-volume staged copy survives a peer sweep and commits once',
    () async {
      final slowNow = DateTime.now().subtract(const Duration(days: 2));
      final clock = modelImportStagingVolumeClock;
      addTearDown(() => modelImportStagingVolumeClock = clock);
      modelImportStagingVolumeClock = (_) async => slowNow;
      final incoming = download();
      final prepared = await prepare(incoming);
      addTearDown(prepared.dispose);
      final abandoned = abandonedImport();
      final hasher = modelDownloadFileSha256;
      addTearDown(() => modelDownloadFileSha256 = hasher);
      var copies = 0;
      modelDownloadFileSha256 = (file, {cancelToken}) async {
        if (file.path.endsWith('.import')) {
          copies++;
          await sweepAbandonedModelImports(root);
        }
        return hasher(file, cancelToken: cancelToken);
      };
      final system = IOOverrides.current ?? _SystemIO();
      final adjusted = <String>{};
      await IOOverrides.runZoned(
        prepared.stageCopy,
        stat: (name) async {
          if (name.endsWith('.import') &&
              name != abandoned.path &&
              adjusted.add(name)) {
            await system.createFile(name).setLastModified(slowNow);
          }
          return system.stat(name);
        },
      );
      expect(adjusted, hasLength(1));
      expect(abandoned.existsSync(), isFalse);
      final entry = await manager.commitDownloadedFile(prepared);
      expect(await File(entry!.filePath).readAsBytes(), payload);
      expect(copies, 1);
    },
  );

  for (final cancelDuringReplacement in [false, true]) {
    test(
      'replacement invalidates the old marker (cancel under lock: $cancelDuringReplacement)',
      () async {
        manager = DefaultModelDownloadManager.appPrivate(
          cacheDirectory: root.path,
        );
        final first = await manager.importDownloadedFile(
          source,
          download().path,
          options: ModelLoadOptions(sha256: digest),
        );
        final marker = File('${first.filePath}.verified.json');
        expect(marker.existsSync(), isTrue);
        final token = ModelDownloadCancelToken();
        final file = download([8, 9]);
        final system = IOOverrides.current ?? _SystemIO();
        await IOOverrides.runZoned(
          () async {
            final outcome = manager.importDownloadedFile(
              source,
              file.path,
              options: ModelLoadOptions(cancelToken: token),
            );
            if (cancelDuringReplacement) {
              await expectLater(outcome, stateError);
              expect(file.existsSync(), isTrue);
              expect(await File(first.filePath).readAsBytes(), payload);
            } else {
              await outcome;
            }
          },
          createFile: (name) => name == marker.path && cancelDuringReplacement
              ? _ObservedDownload(marker, () async {}, onDelete: token.cancel)
              : system.createFile(name),
        );
        expect(marker.existsSync(), isFalse);
      },
    );
  }

  test('prepared imports are tied to their manager and single-use', () async {
    final file = download();
    final prepared = await prepare(file);
    addTearDown(prepared.dispose);
    expect(prepared.source, source);
    expect(prepared.bytes, payload.length);
    expect(prepared.sha256, digest);
    expect(root.existsSync(), isFalse);
    await expectLater(
      DefaultModelDownloadManager(
        defaultCacheDirectory: root.path,
      ).commitDownloadedFile(prepared),
      throwsA(isA<LlamaArgumentException>()),
    );
    final entry = (await manager.commitDownloadedFile(prepared))!;
    expect(await File(entry.filePath).readAsBytes(), payload);
    await expectLater(manager.commitDownloadedFile(prepared), stateError);

    final unused = await prepare(download());
    await unused.dispose();
    await unused.dispose();
    await expectLater(manager.commitDownloadedFile(unused), stateError);
    await expectLater(unused.stageCopy(), stateError);
  });

  test('rejects changes made while hashing without taking the lock', () async {
    final file = download();
    final hasher = modelDownloadFileSha256;
    final locker = modelCacheEntryLocker;
    addTearDown(() {
      modelDownloadFileSha256 = hasher;
      modelCacheEntryLocker = locker;
    });
    modelCacheEntryLocker = (_, {required throwIfCancelled}) =>
        throw StateError('Verification must not take the entry lock.');
    modelDownloadFileSha256 = (file, {cancelToken}) async {
      final verified = await hasher(file, cancelToken: cancelToken);
      await file.writeAsBytes([0, 1]);
      return verified;
    };
    await expectLater(prepare(file), modelError);
    expect(root.existsSync(), isFalse);
  });

  test('can cancel while verification is in flight', () async {
    final file = download();
    final token = ModelDownloadCancelToken();
    final hasher = modelDownloadFileSha256;
    addTearDown(() => modelDownloadFileSha256 = hasher);
    final started = Completer<void>();
    final resume = Completer<void>();
    modelDownloadFileSha256 = (file, {cancelToken}) async {
      started.complete();
      await resume.future;
      return digest;
    };
    final outcome = expectLater(prepare(file, token: token), stateError);
    await started.future;
    token.cancel();
    resume.complete();
    await outcome;
    expect(root.existsSync(), isFalse);
  });

  test('cancelled commit leaves the original and cache untouched', () async {
    final file = download();
    final prepared = await prepare(file);
    addTearDown(prepared.dispose);
    final cancel = ModelDownloadCancelToken()..cancel();
    await expectLater(
      manager.commitDownloadedFile(prepared, cancelToken: cancel),
      stateError,
    );
    expect(await file.readAsBytes(), payload);
    expect(root.existsSync(), isFalse);
  });

  for (final change in ['modification time', 'deletion', 'symbolic link']) {
    test(
      'rejects $change between preparation and commit',
      () async {
        final file = download();
        final before = await file.stat();
        final prepared = await prepare(file);
        addTearDown(prepared.dispose);
        switch (change) {
          case 'modification time':
            await file.setLastModified(
              before.modified.add(const Duration(seconds: 5)),
            );
          case 'deletion':
            await file.delete();
          case 'symbolic link':
            final moved = await file.parent.rename(
              path.join(temp.path, 'moved'),
            );
            await file.parent.create();
            await Link(
              file.path,
            ).create(path.join(moved.path, path.basename(file.path)));
            // The original inode retains the verified stat behind the link.
            final followed = await file.stat();
            expect(followed.changed, before.changed);
            expect(followed.modified, before.modified);
        }
        await expectLater(manager.commitDownloadedFile(prepared), modelError);
        expect(await manager.list(), isEmpty);
      },
      skip: change == 'symbolic link' && Platform.isWindows
          ? 'Requires POSIX links.'
          : false,
    );
  }

  for (final change in ['source changed', 'copy corrupted', 'cancelled']) {
    test('removes the staging copy when $change while copying', () async {
      final file = download();
      final system = IOOverrides.current ?? _SystemIO();
      final token = ModelDownloadCancelToken();
      await IOOverrides.runZoned(
        () async {
          final prepared = await prepare(file);
          addTearDown(prepared.dispose);
          await expectLater(
            prepared.stageCopy(cancelToken: token),
            change == 'cancelled' ? stateError : modelError,
          );
          expect(staging().existsSync(), isFalse);
          expect(await manager.list(), isEmpty);
          expect(file.existsSync(), isTrue);
        },
        createFile: (name) {
          if (name != file.path) return system.createFile(name);
          return _ObservedDownload(
            file,
            () async {
              if (change == 'source changed') await file.writeAsBytes([1, 2]);
              if (change == 'cancelled') token.cancel();
            },
            replacement: change == 'copy corrupted'
                ? List.filled(payload.length, 0)
                : null,
          );
        },
      );
    });
  }

  test('dispose removes a staged copy and preserves the original', () async {
    final file = download();
    final prepared = await prepare(file);
    await prepared.stageCopy();
    expect(staging().listSync(), hasLength(1));
    await prepared.dispose();
    expect(staging().existsSync(), isFalse);
    expect(await file.readAsBytes(), payload);
  });

  test('prune and clear sweep abandoned staging files', () async {
    final dir = staging()..createSync(recursive: true);
    final old = File(path.join(dir.path, '0000000000000000.import'))
      ..writeAsBytesSync(payload)
      ..setLastModifiedSync(DateTime.now().subtract(const Duration(days: 2)));
    final recent = File(path.join(dir.path, '0000000000000001.import'))
      ..writeAsBytesSync(payload);
    expect(await manager.prune(maxAge: const Duration(days: 1)), isEmpty);
    expect(old.existsSync(), isFalse);
    expect(recent.existsSync(), isTrue);
    recent.setLastModifiedSync(
      DateTime.now().subtract(const Duration(days: 7)),
    );
    await manager.clear();
    expect(dir.existsSync(), isFalse);
    expect(root.listSync(), isEmpty);
  });

  test(
    'clear reports a staging deletion the platform refuses',
    () async {
      final file = abandonedImport();
      final directory = file.parent;
      expect(Process.runSync('chmod', ['a-w', directory.path]).exitCode, 0);

      await expectLater(manager.clear(), throwsA(isA<FileSystemException>()));
      expect(file.existsSync(), isTrue);
      expect(Directory(path.join(root.path, '.locks')).existsSync(), isFalse);
    },
    testOn: '!windows',
    skip: _isRoot() ? 'Directory permissions do not bind this user.' : false,
  );

  test('moves a verified file into place as a cacheOnly hit', () async {
    final file = download();

    final entry = await manager.importDownloadedFile(
      source,
      file.path,
      options: ModelLoadOptions(sha256: digest, bearerToken: 'hf_SECRET'),
      expectedBytes: payload.length,
      etag: '"abc"',
      lastModified: 'Wed, 21 Oct 2026 07:28:00 GMT',
    );

    expect(file.existsSync(), isFalse);
    expect(File(entry.filePath).readAsBytesSync(), payload);
    expect(entry.sha256, digest);
    expect(entry.etag, '"abc"');
    final hit = await manager.ensureModel(
      source,
      options: ModelLoadOptions(
        cachePolicy: ModelCachePolicy.cacheOnly,
        sha256: digest,
      ),
    );
    expect(hit.filePath, entry.filePath);
    expect(hit.etag, '"abc"');
    expect(hit.lastModified, 'Wed, 21 Oct 2026 07:28:00 GMT');
    final metadata = File(
      path.join(path.dirname(entry.filePath), 'metadata.json'),
    ).readAsStringSync();
    expect(metadata, isNot(contains('SECRET')));
    expect((await manager.list()).single.cacheKey, source.cacheKey);
  });

  test('a checksum mismatch leaves the cache and the file untouched', () async {
    final bytes = utf8.encode('an HTML error page');
    final file = download(bytes);

    await expectLater(
      manager.importDownloadedFile(
        source,
        file.path,
        options: ModelLoadOptions(sha256: digest),
      ),
      throwsA(isA<LlamaModelException>()),
    );

    expect(file.readAsBytesSync(), bytes);
    expect(await manager.list(), isEmpty);
    expect(root.existsSync(), isFalse);
  });

  test(
    'imports after the cache entry directory disappears before its lock',
    () async {
      final previous = await manager.importDownloadedFile(
        source,
        download([1, 2], 'old').path,
      );
      final directory = File(previous.filePath).parent;
      final incoming = download();
      final locker = modelCacheEntryLocker;
      addTearDown(() => modelCacheEntryLocker = locker);
      var deleted = false;
      modelCacheEntryLocker = (lockPath, {required throwIfCancelled}) async {
        expect(path.basename(lockPath), '${source.cacheDirectoryName}.lock');
        await directory.delete(recursive: true);
        deleted = true;
        return locker(lockPath, throwIfCancelled: throwIfCancelled);
      };

      final entry = await manager.importDownloadedFile(source, incoming.path);
      expect(deleted, isTrue);
      expect(await File(entry.filePath).readAsBytes(), payload);
      expect(await incoming.exists(), isFalse);
      expect((await manager.list()).single.cacheKey, source.cacheKey);
    },
  );

  test(
    'rejects bytes changed after verification while taking the lock',
    () async {
      final file = download();
      final locker = modelCacheEntryLocker;
      addTearDown(() => modelCacheEntryLocker = locker);
      modelCacheEntryLocker = (lockPath, {required throwIfCancelled}) async {
        await file.writeAsBytes([0, 1]);
        return locker(lockPath, throwIfCancelled: throwIfCancelled);
      };

      await expectLater(
        manager.importDownloadedFile(
          source,
          file.path,
          options: ModelLoadOptions(sha256: digest),
        ),
        throwsA(isA<LlamaModelException>()),
      );
      expect(await file.readAsBytes(), [0, 1]);
      expect(await manager.list(), isEmpty);
    },
  );

  test(
    'copies without holding the cache entry lock',
    () async {
      final file = download();
      expect(Process.runSync('chmod', ['a-w', file.parent.path]).exitCode, 0);
      final system = IOOverrides.current ?? _SystemIO();
      var read = false;
      final entry = await IOOverrides.runZoned(
        () => manager.importDownloadedFile(source, file.path),
        createFile: (name) => name == file.path
            ? _ObservedDownload(file, () async {
                read = true;
                final lock = await acquireModelCacheEntryLock(
                  path.join(
                    root.path,
                    '.locks',
                    '${source.cacheDirectoryName}.lock',
                  ),
                  throwIfCancelled: _failOnSecondLockAttempt(),
                );
                expect(lock, isNotNull);
                await lock?.release();
              })
            : system.createFile(name),
      );
      expect(read, isTrue);
      expect(await File(entry.filePath).readAsBytes(), payload);
    },
    testOn: '!windows',
    skip: _isRoot() ? 'Directory permissions do not bind this user.' : false,
  );

  test('a size mismatch and an empty file are rejected', () async {
    final file = download();
    await expectLater(
      manager.importDownloadedFile(
        source,
        file.path,
        expectedBytes: payload.length + 1,
      ),
      throwsA(isA<LlamaModelException>()),
    );
    final empty = download(<int>[], 'empty');
    await expectLater(
      manager.importDownloadedFile(source, empty.path),
      throwsA(isA<LlamaModelException>()),
    );

    expect(file.existsSync(), isTrue);
    expect(await manager.list(), isEmpty);
  });

  test('a missing path and a directory are rejected', () async {
    final directory = Directory(path.join(temp.path, 'incoming'))..createSync();

    for (final target in [
      path.join(temp.path, 'missing.tmp'),
      directory.path,
    ]) {
      await expectLater(
        manager.importDownloadedFile(source, target),
        throwsA(isA<LlamaModelException>()),
      );
    }
    expect(await manager.list(), isEmpty);
  });

  test('a symbolic link is rejected', () async {
    final file = download();
    final link = Link(path.join(temp.path, 'link.tmp'))..createSync(file.path);

    await expectLater(
      manager.importDownloadedFile(source, link.path),
      throwsA(isA<LlamaModelException>()),
    );

    expect(file.existsSync(), isTrue);
    expect(await manager.list(), isEmpty);
  }, testOn: '!windows');

  test('rejects local sources, noCache and cacheOnly', () async {
    final file = download();
    await expectLater(
      manager.importDownloadedFile(ModelSource.path(file.path), file.path),
      throwsA(
        isA<LlamaArgumentException>().having(
          (error) => error.name,
          'name',
          'source',
        ),
      ),
    );
    for (final policy in [
      ModelCachePolicy.noCache,
      ModelCachePolicy.cacheOnly,
    ]) {
      await expectLater(
        manager.importDownloadedFile(
          source,
          file.path,
          options: ModelLoadOptions(cachePolicy: policy),
        ),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    }

    expect(file.existsSync(), isTrue);
    expect(root.existsSync(), isFalse);
  });

  test('replaces a completed entry and drops the part file', () async {
    final first = await manager.importDownloadedFile(
      source,
      download(utf8.encode('old')).path,
    );
    final part = File('${first.filePath}.part')..writeAsStringSync('partial');
    File('${part.path}.json').writeAsStringSync('{}');

    final entry = await manager.importDownloadedFile(
      source,
      download().path,
      options: ModelLoadOptions(sha256: digest),
    );

    expect(File(entry.filePath).readAsBytesSync(), payload);
    expect(entryFiles(entry), ['metadata.json', 'tiny.gguf']);
    expect((await manager.get(source.cacheKey))?.sha256, digest);
  });

  test('removes orphaned import copies and attempt parts', () async {
    final first = await manager.importDownloadedFile(source, download().path);
    final orphans = [
      '${first.filePath}.0123456789abcdef.import',
      '${first.filePath}.0123456789abcdef.part',
    ];
    for (final orphan in orphans) {
      File(orphan).writeAsStringSync('orphan');
    }

    final entry = await manager.importDownloadedFile(source, download().path);

    expect(entryFiles(entry), ['metadata.json', 'tiny.gguf']);
  });

  test('copies when the file cannot be renamed out of its directory', () async {
    final file = download();
    expect(Process.runSync('chmod', ['a-w', file.parent.path]).exitCode, 0);

    final entry = await manager.importDownloadedFile(
      source,
      file.path,
      options: ModelLoadOptions(sha256: digest),
    );

    expect(File(entry.filePath).readAsBytesSync(), payload);
    expect(entryFiles(entry), ['metadata.json', 'tiny.gguf']);
    expect((await manager.get(source.cacheKey))?.bytes, payload.length);
  }, testOn: '!windows');

  test('a cache entry path that is not a directory is rejected', () async {
    final file = download();
    Directory(root.path).createSync(recursive: true);
    File(path.join(root.path, source.cacheDirectoryName)).writeAsStringSync('');

    await expectLater(
      manager.importDownloadedFile(source, file.path),
      throwsA(isA<LlamaStateException>()),
    );

    expect(file.existsSync(), isTrue);
  });

  test(
    'reports a failed move and leaves the file in place',
    () async {
      final file = download();
      final entry = Directory(path.join(root.path, source.cacheDirectoryName))
        ..createSync(recursive: true);
      expect(Process.runSync('chmod', ['a-w', entry.path]).exitCode, 0);

      await expectLater(
        manager.importDownloadedFile(source, file.path),
        throwsA(isA<LlamaModelException>()),
      );

      expect(file.readAsBytesSync(), payload);
      expect(entry.listSync(), isEmpty);
    },
    testOn: '!windows',
    skip: Platform.isWindows || _isRoot()
        ? 'Directory permissions do not bind this user.'
        : false,
  );

  test('honors cancellation before touching the file', () async {
    final file = download();
    final token = ModelDownloadCancelToken()..cancel();

    await expectLater(
      manager.importDownloadedFile(
        source,
        file.path,
        options: ModelLoadOptions(cancelToken: token),
      ),
      throwsA(isA<LlamaStateException>()),
    );

    expect(file.existsSync(), isTrue);
    expect(root.existsSync(), isFalse);
  });
}

bool _isRoot() =>
    !Platform.isWindows &&
    Process.runSync('id', ['-u']).stdout.toString().trim() == '0';

FileSystemException _renameError(int code) => FileSystemException(
  'injected rename refusal',
  null,
  OSError('refused', code),
);

void Function() _failOnSecondLockAttempt() {
  var attempts = 0;
  return () {
    if (++attempts > 1) fail('The cache entry lock is held during the copy.');
  };
}

final class _SystemIO extends IOOverrides {}

final class _ObservedDownload implements File {
  _ObservedDownload(
    this._file,
    this._read, {
    this.replacement,
    this.onRename,
    this.onStat,
    this.onDelete,
  });

  final File _file;
  final Future<void> Function() _read;
  final List<int>? replacement;
  final Future<File> Function(String)? onRename;
  final Future<void> Function()? onStat;
  final void Function()? onDelete;

  @override
  String get path => _file.path;

  @override
  Future<FileStat> stat() async {
    final result = await _file.stat();
    await onStat?.call();
    return result;
  }

  @override
  Future<int> length() => _file.length();

  @override
  Future<bool> exists() => _file.exists();

  @override
  Future<File> rename(String newPath) =>
      onRename?.call(newPath) ?? _file.rename(newPath);

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      _file.open(mode: mode);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) {
    onDelete?.call();
    return _file.delete(recursive: recursive);
  }

  @override
  Future<File> copy(String newPath) async {
    await _read();
    return _file.copy(newPath);
  }

  @override
  Stream<List<int>> openRead([int? start, int? end]) async* {
    await _read();
    if (replacement case final bytes?) {
      yield bytes;
    } else {
      yield* _file.openRead(start, end);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
