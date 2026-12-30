@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/platform/io/model_cache_entry_lock.dart';
import 'package:llamadart/src/platform/io/model_file_sha256.dart';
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
    await manager.clear();
    expect(dir.existsSync(), isFalse);
    expect(root.listSync(), isEmpty);
  });

  test(
    'clear reports a staging deletion the platform refuses',
    () async {
      final directory = staging()..createSync(recursive: true);
      final file = File(path.join(directory.path, '0000000000000000.import'))
        ..writeAsBytesSync(payload);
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

void Function() _failOnSecondLockAttempt() {
  var attempts = 0;
  return () {
    if (++attempts > 1) fail('The cache entry lock is held during the copy.');
  };
}

final class _SystemIO extends IOOverrides {}

final class _ObservedDownload implements File {
  _ObservedDownload(this._file, this._read, {this.replacement});

  final File _file;
  final Future<void> Function() _read;
  final List<int>? replacement;

  @override
  String get path => _file.path;

  @override
  Future<FileStat> stat() => _file.stat();

  @override
  Future<int> length() => _file.length();

  @override
  Future<bool> exists() => _file.exists();

  @override
  Future<File> rename(String newPath) => _file.rename(newPath);

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) =>
      _file.open(mode: mode);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _file.delete(recursive: recursive);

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
