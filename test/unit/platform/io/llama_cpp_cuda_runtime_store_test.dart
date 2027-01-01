@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/backends/llama_cpp/cuda_windows_host.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/model_load_options.dart';
import 'package:llamadart/src/core/models/model_source.dart';
import 'package:llamadart/src/core/runtime/llama_cpp_cuda_runtime.dart';
import 'package:llamadart/src/hook/native_release_pins.dart';
import 'package:llamadart/src/platform/io/llama_cpp_cuda_runtime_store.dart';
import 'package:llamadart/src/platform/io/model_cache_entry_lock.dart';
import 'package:llamadart/src/platform/io/strict_tar_gz_reader.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../../support/cuda_runtime_fixture.dart';
import '../../../support/tar_gz_fixture.dart';

const _variant = LlamaCppCudaVariant.cuda12;
const _record = 'llamadart-runtime.json';

final _spec = llamaCppBackendSidecarSpecs.singleWhere(
  (spec) => spec.bundle == 'windows-x64' && spec.backend == 'cuda',
);

final _contents = <String, List<int>>{
  'ggml-cuda.dll': List<int>.generate(3000, (i) => i % 251),
  'cudart64_12.dll': utf8.encode('cudart'),
  'cublas64_12.dll': utf8.encode('cublas'),
  'cublaslt64_12.dll': utf8.encode('cublaslt'),
};

List<int> _archive([Map<String, List<int>>? files]) => tarGz([
  tarEntry('./', const [], type: '5'),
  for (final file in (files ?? _contents).entries)
    tarEntry('./${file.key}', file.value),
]);

LlamaCppCudaRuntimeDownload _download(Uri url, List<int> archive) =>
    LlamaCppCudaRuntimeDownload(
      variant: _variant,
      nativeTag: llamaCppTag,
      archive: _spec.archive,
      url: url,
      sha256: sha256.convert(archive).toString(),
      sizeInBytes: archive.length,
    );

LlamaCppCudaRuntimeStore _store(
  String root,
  LlamaCppCudaRuntimeDownload download, {
  String operatingSystem = 'windows',
  Abi abi = Abi.windowsX64,
  ModelCacheEntryLocker? locker,
  CudaRuntimeExtractor? extract,
  CudaDirectoryRename? rename,
  CudaDirectoryCheck? checkListable,
  CudaWindowsHost? host,
}) => createCudaRuntimeStoreForTesting(
  directory: root,
  host: host ?? FakeCudaHost(),
  operatingSystem: operatingSystem,
  abi: abi,
  describe: (_) => download,
  locker: locker,
  extract: extract,
  rename: rename,
  checkListable: checkListable,
  renameRetryDelays: const [Duration.zero, Duration.zero],
  maxRetries: 0,
);

Future<String> _installInIsolate(String root, String url, List<int> archive) =>
    Isolate.run(() async {
      final store = _store(root, _download(Uri.parse(url), archive));
      return (await store.install(_variant)).directory;
    });

Matcher _fails(LlamaCppCudaRuntimeFailure reason) => throwsA(
  isA<LlamaCppCudaRuntimeException>().having(
    (error) => error.reason,
    'reason',
    reason,
  ),
);

final Matcher _cancelled = throwsA(
  isA<LlamaStateException>().having(
    (error) => error.message,
    'message',
    contains('cancelled'),
  ),
);

void main() {
  late Directory temporary;
  late String root;
  late HttpServer server;
  late List<int> served;
  late bool truncate;
  late Duration delay;
  late int requests;

  Uri url() => Uri.parse(
    'http://${server.address.address}:${server.port}/cuda.tar.gz?token=secret',
  );

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('llamadart_cuda_');
    root = path.join(temporary.path, 'runtimes');
    served = _archive();
    truncate = false;
    delay = Duration.zero;
    requests = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      requests += 1;
      await Future<void>.delayed(delay);
      final response = request.response..contentLength = served.length;
      if (truncate) {
        final socket = await response.detachSocket();
        socket.add(served.sublist(0, served.length ~/ 2));
        await socket.flush();
        socket.destroy();
        return;
      }
      response.add(served);
      await response.close();
    });
    addTearDown(() async {
      await server.close(force: true);
      await temporary.delete(recursive: true);
    });
  });

  LlamaCppCudaRuntimeStore store({
    ModelCacheEntryLocker? locker,
    CudaRuntimeExtractor? extract,
    CudaDirectoryRename? rename,
    CudaDirectoryCheck? checkListable,
  }) => _store(
    root,
    _download(url(), _archive()),
    locker: locker,
    extract: extract,
    rename: rename,
    checkListable: checkListable,
  );

  Directory entry() => Directory(
    path.join(
      root,
      'llama_cpp',
      llamaCppTag,
      '${_spec.archive}-'
          '${sha256.convert(_archive()).toString().substring(0, 16)}',
    ),
  );

  List<String> directories() {
    final base = Directory(path.join(root, 'llama_cpp', llamaCppTag));
    if (!base.existsSync()) return const [];
    return [
      for (final entity in base.listSync())
        if (entity is Directory) path.basename(entity.path),
    ];
  }

  List<File> downloadedFiles() {
    final base = Directory(path.join(root, 'downloads'));
    if (!base.existsSync()) return const [];
    return base
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.contains('.tar.gz'))
        .where((file) => !file.path.endsWith('.lock'))
        .toList();
  }

  test('describes the pinned archive without any I/O', () {
    final download = LlamaCppCudaRuntimeStore(
      directory: root,
    ).describe(_variant);

    expect(download.variant, _variant);
    expect(download.nativeTag, llamaCppTag);
    expect(download.archive, _spec.archive);
    expect(download.sha256, _spec.sha256);
    expect(download.sizeInBytes, _spec.size);
    expect(
      download.url.toString(),
      'https://github.com/leehack/llamadart-native/releases/download/'
      '$llamaCppTag/llamadart-native-${_spec.archive}-$llamaCppTag.tar.gz',
    );
    expect(Directory(root).existsSync(), isFalse);
  });

  test('caches under the local, never the roaming, app data directory', () {
    String rootFor(Map<String, String> environment) => cudaRuntimeStoreRoot(
      createCudaRuntimeStoreForTesting(environment: environment),
    );

    expect(
      rootFor({'LOCALAPPDATA': temporary.path, 'APPDATA': 'roaming'}),
      path.join(temporary.path, 'llamadart', 'runtimes'),
    );
    expect(
      rootFor({'USERPROFILE': temporary.path, 'APPDATA': 'roaming'}),
      path.join(temporary.path, 'AppData', 'Local', 'llamadart', 'runtimes'),
    );
    expect(
      () => rootFor({'APPDATA': 'roaming'}),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });

  test('opens no connection to construct, describe, find or list', () async {
    final runtimes = store()..describe(_variant);

    expect(await runtimes.find(_variant), isNull);
    expect(await runtimes.list(), isEmpty);
    expect(requests, 0);
    expect(Directory(root).existsSync(), isFalse);
  });

  test('installs, finds, lists, verifies and removes the files', () async {
    final runtimes = store();
    final progress = <LlamaCppCudaRuntimeProgress>[];

    final installed = await runtimes.install(
      _variant,
      onProgress: progress.add,
    );

    expect(installed.directory, entry().path);
    expect(installed.variant, _variant);
    expect(installed.nativeTag, llamaCppTag);
    expect(installed.archiveSha256, sha256.convert(_archive()).toString());
    expect(installed.isCurrent, isTrue);
    expect(
      installed.sizeInBytes,
      _contents.values.fold<int>(0, (sum, bytes) => sum + bytes.length),
    );
    expect([
      for (final file in entry().listSync()) path.basename(file.path),
    ], unorderedEquals([..._contents.keys, _record]));
    for (final file in _contents.entries) {
      expect(
        File(path.join(installed.directory, file.key)).readAsBytesSync(),
        file.value,
      );
    }
    expect(directories(), hasLength(1));
    expect(downloadedFiles(), isEmpty);
    expect(
      progress.map((event) => event.stage).toSet(),
      LlamaCppCudaRuntimeStage.values.toSet(),
    );
    expect(progress.last.fraction, 1);

    expect((await runtimes.find(_variant))!.directory, installed.directory);
    expect((await runtimes.list()).single.isCurrent, isTrue);
    await runtimes.verify(installed);
    expect((await runtimes.install(_variant)).directory, installed.directory);
    expect(requests, 1);

    await runtimes.remove(installed);
    await runtimes.remove(installed);

    expect(await runtimes.find(_variant), isNull);
    expect(await runtimes.list(), isEmpty);
    expect(directories(), isEmpty);
  });

  test('refuses hosts other than Windows x64', () async {
    final download = _download(url(), _archive());
    final installation = LlamaCppCudaRuntimeInstallation(
      variant: _variant,
      nativeTag: llamaCppTag,
      archiveSha256: download.sha256,
      directory: entry().path,
      sizeInBytes: 0,
      isCurrent: true,
    );
    for (final runtimes in [
      _store(root, download, operatingSystem: 'linux', abi: Abi.linuxX64),
      _store(root, download, abi: Abi.windowsArm64),
    ]) {
      final unsupported = throwsA(isA<LlamaUnsupportedException>());
      await expectLater(runtimes.install(_variant), unsupported);
      await expectLater(runtimes.find(_variant), unsupported);
      await expectLater(runtimes.list(), unsupported);
      await expectLater(runtimes.verify(installation), unsupported);
      await expectLater(runtimes.remove(installation), unsupported);
    }
    expect(requests, 0);
    expect(Directory(root).existsSync(), isFalse);
  });

  test('rejects an archive with the wrong digest', () async {
    served = _archive({..._contents, 'ggml-cuda.dll': utf8.encode('other')});

    await expectLater(
      store().install(_variant),
      _fails(LlamaCppCudaRuntimeFailure.digestMismatch),
    );

    expect(directories(), isEmpty);
    expect(downloadedFiles(), isEmpty);
  });

  test('reports a body cut off mid-transfer as a network failure', () async {
    truncate = true;

    await expectLater(
      store().install(_variant),
      _fails(LlamaCppCudaRuntimeFailure.network),
    );

    expect(directories(), isEmpty);
  });

  for (final MapEntry(key: reason, value: files) in {
    'an extra file': {..._contents, 'evil.dll': utf8.encode('x')},
    'a missing file': Map.of(_contents)..remove('cudart64_12.dll'),
  }.entries) {
    test('accepts no directory from an archive with $reason', () async {
      served = _archive(files);
      final runtimes = _store(root, _download(url(), served));

      await expectLater(
        runtimes.install(_variant),
        _fails(LlamaCppCudaRuntimeFailure.invalidArchive),
      );

      expect(directories(), isEmpty);
      expect(downloadedFiles(), isEmpty);
    });
  }

  test('does not return a damaged installation, and reinstalls it', () async {
    final runtimes = store();
    final installed = await runtimes.install(_variant);
    final dll = File(path.join(installed.directory, 'cudart64_12.dll'));
    final damage = <String, void Function()>{
      'a truncated file': () => dll.writeAsStringSync('cud'),
      'a missing file': dll.deleteSync,
      'an extra file': () => File(
        path.join(installed.directory, 'extra.dll'),
      ).writeAsStringSync('x'),
      'no record': () =>
          File(path.join(installed.directory, _record)).deleteSync(),
      'a corrupt record': () =>
          File(path.join(installed.directory, _record)).writeAsStringSync('{'),
    };

    for (final MapEntry(key: reason, value: apply) in damage.entries) {
      apply();
      expect(await runtimes.find(_variant), isNull, reason: reason);
      await runtimes.install(_variant);
      expect(await runtimes.find(_variant), isNotNull, reason: reason);
    }
  });

  test('verify finds a change that keeps the size', () async {
    final runtimes = store();
    final installed = await runtimes.install(_variant);
    File(
      path.join(installed.directory, 'cudart64_12.dll'),
    ).writeAsStringSync('CUDART');

    expect(await runtimes.find(_variant), isNotNull);
    await expectLater(
      runtimes.verify(installed),
      _fails(LlamaCppCudaRuntimeFailure.digestMismatch),
    );
  });

  for (final key in ['native_tag', 'archive_sha256']) {
    test('lists an installation with another $key as not current', () async {
      final runtimes = store();
      final installed = await runtimes.install(_variant);
      final record = File(path.join(installed.directory, _record));
      final data = jsonDecode(record.readAsStringSync()) as Map;
      record.writeAsStringSync(jsonEncode({...data, key: 'f' * 64}));

      expect(await runtimes.find(_variant), isNull);
      expect((await runtimes.list()).single.isCurrent, isFalse);
    });
  }

  test('rejects a linked file', () async {
    final runtimes = store();
    final installed = await runtimes.install(_variant);
    final dll = File(path.join(installed.directory, 'cudart64_12.dll'));
    final outside = File(path.join(temporary.path, 'outside.dll'));
    dll.renameSync(outside.path);
    Link(dll.path).createSync(outside.path);

    expect(await runtimes.find(_variant), isNull);
  }, skip: Platform.isWindows ? 'Creating links needs a privilege.' : false);

  test('replaces a linked entry without touching what it points to', () async {
    final outside = await Directory(
      path.join(temporary.path, 'outside'),
    ).create();
    final keep = File(path.join(outside.path, 'keep'))
      ..writeAsStringSync('keep');
    await entry().parent.create(recursive: true);
    Link(entry().path).createSync(outside.path);

    await store().install(_variant);

    expect(await store().find(_variant), isNotNull);
    expect(FileSystemEntity.isLinkSync(entry().path), isFalse);
    expect(keep.existsSync(), isTrue);
  }, skip: Platform.isWindows ? 'Creating links needs a privilege.' : false);

  test('reports an unwritable download directory as storage', () async {
    await Directory(root).create(recursive: true);
    File(path.join(root, 'downloads')).writeAsStringSync('not a directory');

    await expectLater(
      store().install(_variant),
      _fails(LlamaCppCudaRuntimeFailure.storage),
    );
    expect(requests, 0);
  });

  test('removes no leftovers without the entry lock', () async {
    final installed = await store().install(_variant);
    final staging = await Directory('${entry().path}.staging-1-abc').create();

    await store(
      locker: (lockPath, {required throwIfCancelled}) async => null,
    ).remove(installed);

    expect(staging.existsSync(), isTrue);
  });

  test('remove reports in use while a file is open', () async {
    final runtimes = store();
    final installed = await runtimes.install(_variant);
    final open = await File(
      path.join(installed.directory, 'ggml-cuda.dll'),
    ).open();
    addTearDown(open.close);

    await expectLater(
      runtimes.remove(installed),
      _fails(LlamaCppCudaRuntimeFailure.inUse),
    );

    expect(await runtimes.find(_variant), isNotNull);
  }, testOn: 'windows');

  test('remove refuses a directory outside the store', () async {
    final runtimes = store();
    final installed = await runtimes.install(_variant);
    final outside = await Directory(
      path.join(temporary.path, 'outside'),
    ).create();
    File(path.join(outside.path, 'keep')).writeAsStringSync('keep');
    final base = path.join(root, 'llama_cpp');

    final sibling = path.join(root, 'downloads');
    File(path.join(sibling, 'keep')).writeAsStringSync('keep');

    for (final directory in [
      outside.path,
      sibling,
      root,
      base,
      path.join(base, llamaCppTag),
      path.join(base, llamaCppTag, '..', '..', '..', 'outside'),
      path.join(installed.directory, 'nested'),
    ]) {
      final forged = LlamaCppCudaRuntimeInstallation(
        variant: _variant,
        nativeTag: llamaCppTag,
        archiveSha256: installed.archiveSha256,
        directory: directory,
        sizeInBytes: 0,
        isCurrent: true,
      );
      for (final action in [runtimes.remove, runtimes.verify]) {
        await expectLater(
          action(forged),
          throwsA(isA<LlamaArgumentException>()),
          reason: directory,
        );
      }
    }

    expect(File(path.join(outside.path, 'keep')).existsSync(), isTrue);
    expect(File(path.join(sibling, 'keep')).existsSync(), isTrue);
    expect(await runtimes.find(_variant), isNotNull);
  });

  test('two isolates installing together download once', () async {
    delay = const Duration(milliseconds: 500);

    final installed = await Future.wait([
      _installInIsolate(root, '${url()}', _archive()),
      _installInIsolate(root, '${url()}', _archive()),
    ]);

    expect(installed, [entry().path, entry().path]);
    expect(requests, 1);
    expect(directories(), hasLength(1));
  });

  test('waits for the holder of the entry lock before downloading', () async {
    await entry().parent.create(recursive: true);
    final lock = await acquireModelCacheEntryLock(
      '${entry().path}.lock',
      throwIfCancelled: () {},
    );
    var done = false;
    final install = store().install(_variant).whenComplete(() => done = true);

    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(requests, 0);
    expect(done, isFalse);
    await lock!.release();

    await install;
    expect(requests, 1);
  });

  test('cancels while waiting for the entry lock', () async {
    await entry().parent.create(recursive: true);
    final lock = await acquireModelCacheEntryLock(
      '${entry().path}.lock',
      throwIfCancelled: () {},
    );
    addTearDown(lock!.release);
    final token = ModelDownloadCancelToken();
    final install = store().install(_variant, cancelToken: token);
    Timer(const Duration(milliseconds: 100), token.cancel);

    await expectLater(install, _cancelled);
    expect(requests, 0);
  });

  test('remove reports in use while the entry is being installed', () async {
    final runtimes = store();
    final installed = await runtimes.install(_variant);
    final lock = await acquireModelCacheEntryLock(
      '${entry().path}.lock',
      throwIfCancelled: () {},
    );
    addTearDown(lock!.release);

    await expectLater(
      runtimes.remove(installed),
      _fails(LlamaCppCudaRuntimeFailure.inUse),
    );
    expect(await runtimes.find(_variant), isNotNull);
  });

  for (final stage in LlamaCppCudaRuntimeStage.values) {
    test('cancels while ${stage.name} and installs afterwards', () async {
      final runtimes = store();
      final token = ModelDownloadCancelToken();
      bool? visibleBeforeComplete;

      await expectLater(
        runtimes.install(
          _variant,
          cancelToken: token,
          onProgress: (progress) {
            if (progress.stage == stage) {
              visibleBeforeComplete = entry().existsSync();
              token.cancel();
            }
          },
        ),
        _cancelled,
      );

      expect(visibleBeforeComplete, isFalse);
      expect(directories(), isEmpty);
      await runtimes.install(_variant);
      expect(await runtimes.find(_variant), isNotNull);
    });
  }

  test('a full disk fails as storage and leaves no partial files', () async {
    await expectLater(
      store(
        extract:
            ({
              required archive,
              required destination,
              required expectedNames,
              onBytes,
              throwIfCancelled,
            }) async {
              final file = File(path.join(destination.path, 'ggml-cuda.dll'))
                ..writeAsStringSync('partial');
              throw FileSystemException(
                'writeFrom failed',
                file.path,
                const OSError('No space left on device', 28),
              );
            },
      ).install(_variant),
      throwsA(
        isA<LlamaCppCudaRuntimeException>()
            .having(
              (error) => error.reason,
              'reason',
              LlamaCppCudaRuntimeFailure.storage,
            )
            .having((e) => '$e', 'text', contains('No space left on device')),
      ),
    );

    expect(directories(), isEmpty);
    // The verified archive stays, so a retry needs no second download.
    expect(downloadedFiles(), isNotEmpty);
    await store().install(_variant);
    expect(requests, 1);
  });

  test('removes what an interrupted install left behind', () async {
    final leftovers = [
      '${entry().path}.staging-1-abc',
      '${entry().path}.removing-abc',
    ];
    for (final leftover in leftovers) {
      await Directory(leftover).create(recursive: true);
      File(path.join(leftover, 'ggml-cuda.dll')).writeAsStringSync('partial');
    }
    final runtimes = store();
    expect(await runtimes.list(), isEmpty);

    await runtimes.install(_variant);

    expect(directories(), [path.basename(entry().path)]);
  });

  test('retries a rename that another process briefly refuses', () async {
    var attempts = 0;
    final installed = await store(
      rename: (directory, newPath) async {
        attempts += 1;
        if (attempts < 3) {
          throw FileSystemException(
            'rename failed',
            directory.path,
            const OSError('Access is denied.', 5),
          );
        }
        await directory.rename(newPath);
      },
    ).install(_variant);

    expect(attempts, 3);
    expect(installed.directory, entry().path);
  });

  test('gives up on a rename that stays refused', () async {
    var attempts = 0;
    await expectLater(
      store(
        rename: (directory, newPath) async {
          attempts += 1;
          throw FileSystemException(
            'rename failed',
            directory.path,
            const OSError('Sharing violation.', 32),
          );
        },
      ).install(_variant),
      _fails(LlamaCppCudaRuntimeFailure.inUse),
    );

    expect(attempts, 3);
    expect(directories(), isEmpty);
  });

  test('offline, finds the cache and fails a new install plainly', () async {
    final runtimes = store();
    final installed = await runtimes.install(_variant);
    await server.close(force: true);

    expect(await runtimes.find(_variant), isNotNull);
    expect((await runtimes.install(_variant)).directory, installed.directory);
    await runtimes.remove(installed);
    await expectLater(
      runtimes.install(_variant),
      throwsA(
        isA<LlamaCppCudaRuntimeException>()
            .having(
              (error) => error.reason,
              'reason',
              LlamaCppCudaRuntimeFailure.network,
            )
            .having((e) => '$e', 'text', isNot(contains('secret'))),
      ),
    );
  });

  /// A directory under [temporary] whose path is [length] characters long.
  String longRoot(int length) {
    var directory = path.join(temporary.path, 'Some User Ünïcødé 사용자');
    while (length - directory.length > 81) {
      directory = path.join(directory, 'a long name_' * 5);
    }
    return path.join(directory, 'x' * (length - directory.length - 1));
  }

  // NVIDIA's cublasLt does not load from a path over 250 characters.
  int longestRoot() =>
      250 - (path.join(entry().path, 'cublaslt64_12.dll').length - root.length);

  test('installs and recovers under the longest loadable root', () async {
    final long = longRoot(longestRoot());
    expect(long.length, longestRoot());
    final runtimes = _store(long, _download(url(), _archive()));

    final installed = await runtimes.install(_variant);
    await runtimes.verify(installed);

    expect(path.join(installed.directory, 'cublaslt64_12.dll').length, 250);
    expect((await runtimes.find(_variant))!.directory, installed.directory);
    expect((await runtimes.list()).single.directory, installed.directory);
    expect((await runtimes.install(_variant)).directory, installed.directory);
    expect(requests, 1);
    await runtimes.remove(installed);
    expect(await runtimes.list(), isEmpty);
  });

  for (final over in [1, 135]) {
    test(
      'refuses a root $over characters too long before downloading',
      () async {
        final long = longRoot(longestRoot() + over);

        await expectLater(
          _store(long, _download(url(), _archive())).install(_variant),
          throwsA(
            isA<LlamaCppCudaRuntimeException>()
                .having(
                  (error) => error.reason,
                  'reason',
                  LlamaCppCudaRuntimeFailure.storage,
                )
                .having(
                  (e) => e.message,
                  'message',
                  allOf(contains('limit 250'), contains('measured')),
                ),
          ),
        );

        expect(requests, 0);
        expect(Directory(long).existsSync(), isFalse);
      },
    );
  }

  Future<ModelCacheEntryLock?> unlocked(
    String lockPath, {
    required void Function() throwIfCancelled,
  }) async => null;

  for (final failure in const <Exception>[
    FileSystemException('the archive vanished'),
    FormatException('the archive ends early'),
  ]) {
    test('returns what another process installed when its own install fails '
        'with a ${failure.runtimeType}', () async {
      LlamaCppCudaRuntimeInstallation? winner;
      final loser = store(
        locker: unlocked,
        extract:
            ({
              required archive,
              required destination,
              required expectedNames,
              onBytes,
              throwIfCancelled,
            }) async {
              winner = await store(locker: unlocked).install(_variant);
              throw failure;
            },
      );

      final installed = await loser.install(_variant);

      expect(installed.directory, winner!.directory);
      expect(directories(), [path.basename(entry().path)]);
    });
  }

  test('keeps a local path out of the details of a storage failure', () async {
    await expectLater(
      store(
        rename: (directory, newPath) async => throw FileSystemException(
          "Cannot rename file to '$newPath'",
          directory.path,
          const OSError('No such file or directory', 2),
        ),
      ).install(_variant),
      throwsA(
        isA<LlamaCppCudaRuntimeException>()
            .having(
              (error) => error.reason,
              'reason',
              LlamaCppCudaRuntimeFailure.storage,
            )
            .having((e) => '${e.details}', 'details', contains('OS Error'))
            .having((e) => '$e', 'text', isNot(contains(temporary.path))),
      ),
    );
  });

  test('installs under a root with a folder ending in a dot', () async {
    final runtimes = _store(
      path.join(temporary.path, 'dotted.', 'runtimes'),
      _download(url(), _archive()),
    );

    final installed = await runtimes.install(_variant);

    expect((await runtimes.find(_variant))!.directory, installed.directory);
    expect((await runtimes.list()).single.directory, installed.directory);
  }, testOn: 'windows');

  test('refuses a download directory it cannot list', () async {
    await expectLater(
      store(
        checkListable: (directory) async => throw FileSystemException(
          'Directory listing failed',
          directory.path,
          const OSError('The system cannot find the path specified.', 3),
        ),
      ).install(_variant),
      throwsA(
        isA<LlamaCppCudaRuntimeException>()
            .having(
              (error) => error.reason,
              'reason',
              LlamaCppCudaRuntimeFailure.storage,
            )
            .having((e) => e.message, 'message', isNot(contains('shorter')))
            .having((e) => '${e.details}', 'details', isNot(contains(root))),
      ),
    );

    expect(requests, 0);
    expect(directories(), isEmpty);
  });

  Directory downloadEntry() => Directory(
    path.join(
      root,
      'downloads',
      ModelSource.url(
        url(),
        fileName:
            '${sha256.convert(_archive()).toString().substring(0, 16)}.tar.gz',
      ).cacheDirectoryName,
    ),
  );

  test('allows a DLL path of 250 characters and no more', () {
    // cublaslt64_12.dll is the longest name, 17 characters and a separator.
    String directory(int length) =>
        path.join(path.separator, 'a' * (length - 19));

    expect(path.join(directory(250), 'cublaslt64_12.dll').length, 250);
    expect(cudaRuntimePathTooLong(directory(250), _variant), isNull);
    expect(cudaRuntimePathTooLong(directory(251), _variant), contains('251'));
  });

  test('checkHost uses the pinned cache path limit', () async {
    Future<void> check(int length) {
      final prefix = path.rootPrefix(temporary.path);
      return createCudaRuntimeStoreForTesting(
        directory: '$prefix${'a' * (length - prefix.length)}',
        operatingSystem: 'windows',
        abi: Abi.windowsX64,
        host: FakeCudaHost(),
      ).checkHost(_variant);
    }

    final limit = longestRoot();
    final docs = File('website/docs/platforms/native-build-hooks.md');
    final documented = RegExp(
      r'(\d+) characters or fewer for the pinned (v[\w.-]+) release',
    ).firstMatch(docs.readAsStringSync());
    expect(documented, isNotNull, reason: 'CUDA cache path limit in docs');
    expect(int.parse(documented![1]!), limit);
    expect(documented[2], llamaCppTag);
    await check(limit);
    await expectLater(
      check(limit + 1),
      _fails(LlamaCppCudaRuntimeFailure.storage),
    );
  });

  test('checkHost refuses a cache root under a file', () async {
    final file = File(path.join(temporary.path, 'file'))..createSync();

    await expectLater(
      _store(
        path.join(file.path, 'cache'),
        _download(Uri.parse('http://127.0.0.1:9/a'), _archive()),
      ).checkHost(_variant),
      _fails(LlamaCppCudaRuntimeFailure.storage),
    );
  });

  // What Windows reports for a drive or share that is not there.
  test('checkHost refuses a cache root with no existing ancestor', () async {
    final host = FakeCudaHost();
    final store = createCudaRuntimeStoreForTesting(
      directory: root,
      operatingSystem: 'windows',
      abi: Abi.windowsX64,
      host: host,
      typeOfPath: (_) async => FileSystemEntityType.notFound,
    );

    await expectLater(
      store.checkHost(_variant),
      _fails(LlamaCppCudaRuntimeFailure.storage),
    );
    expect(host.freeBytesAsked, isEmpty);
  });

  test('checkHost refuses a drive that does not exist', () async {
    final drive = [
      for (final letter in 'ZYXWVUT'.split('')) '$letter:\\',
    ].firstWhere((drive) => !Directory(drive).existsSync());

    await expectLater(
      _store(
        '${drive}cache',
        _download(Uri.parse('http://127.0.0.1:9/a'), _archive()),
      ).checkHost(_variant),
      _fails(LlamaCppCudaRuntimeFailure.storage),
    );
  }, testOn: 'windows');

  group('checkHost', () {
    late FakeCudaHost host;

    setUp(() => host = FakeCudaHost());

    LlamaCppCudaRuntimeStore checked({
      String operatingSystem = 'windows',
      Abi abi = Abi.windowsX64,
    }) => _store(
      root,
      _download(url(), _archive()),
      host: host,
      operatingSystem: operatingSystem,
      abi: abi,
    );

    Matcher unsupported(String message) => throwsA(
      isA<LlamaUnsupportedException>().having(
        (error) => error.message,
        'message',
        contains(message),
      ),
    );

    final refusals = <String, void Function(FakeCudaHost host)>{
      'elevated': (host) => host.elevated = true,
      'NVIDIA driver': (host) => host.failing.add('nvcuda.dll'),
      '11.8': (host) => host.report = (
        driverVersion: 11080,
        computeCapabilities: [(major: 7, minor: 5)],
      ),
      'compute capability': (host) => host.report = (
        driverVersion: 13000,
        computeCapabilities: [(major: 3, minor: 5)],
      ),
    };

    test('accepts a host that can run it, without downloading', () async {
      await checked().checkHost(_variant);

      expect(host.probes, 1);
      expect(requests, 0);
      expect(Directory(root).existsSync(), isFalse);
    });

    for (final MapEntry(key: reason, value: refuse) in refusals.entries) {
      test('and install refuse a host: $reason', () async {
        refuse(host);

        await expectLater(checked().checkHost(_variant), unsupported(reason));
        await expectLater(checked().install(_variant), unsupported(reason));

        expect(requests, 0);
        expect(downloadedFiles(), isEmpty);
        expect(directories(), isEmpty);
      });
    }

    test('refuses a cache root its libraries cannot load from', () async {
      final runtimes = _store(
        longRoot(longestRoot() + 1),
        _download(url(), _archive()),
        host: host,
      );

      await expectLater(
        runtimes.checkHost(_variant),
        _fails(LlamaCppCudaRuntimeFailure.storage),
      );
      expect(requests, 0);
    });

    test('refuses every host but Windows x64 without probing', () async {
      await expectLater(
        checked(
          operatingSystem: 'linux',
          abi: Abi.linuxX64,
        ).checkHost(_variant),
        unsupported('Windows x64'),
      );
      expect(host.calls, isEmpty);
    });

    test('install returns an installation without checking again', () async {
      final installed = await checked().install(_variant);
      host.elevated = true;
      host.freeBytes = 0;

      expect(
        (await checked().install(_variant)).directory,
        installed.directory,
      );
    });

    // Installing peaks near 2.3 times the archive.
    int needed() => _archive().length * 5 ~/ 2;

    test('and install refuse a disk too small for the files', () async {
      host.freeBytes = needed() - 1;

      await expectLater(
        checked().checkHost(_variant),
        _fails(LlamaCppCudaRuntimeFailure.storage),
      );
      await expectLater(
        checked().install(_variant),
        throwsA(
          isA<LlamaCppCudaRuntimeException>()
              .having((e) => e.message, 'message', contains('free disk space'))
              .having((e) => '$e', 'text', isNot(contains(temporary.path))),
        ),
      );
      expect(requests, 0);
    });

    test('accepts a disk that may hold the files', () async {
      for (final free in [needed(), null]) {
        host.freeBytes = free;
        await checked().checkHost(_variant);
      }
      // Asked about the nearest directory that exists.
      expect(host.freeBytesAsked.toSet(), {temporary.path});
    });

    test('counts what an interrupted install already holds', () async {
      final part = File(path.join(downloadEntry().path, 'cuda.part'));
      await part.create(recursive: true);
      await part.writeAsBytes(List.filled(10, 0));
      final staging = await Directory(
        '${entry().path}.staging-1-abc',
      ).create(recursive: true);
      await File(
        path.join(staging.path, 'ggml-cuda.dll'),
      ).writeAsBytes(List.filled(20, 0));
      host.freeBytes = needed() - 30;

      await checked().checkHost(_variant);
      host.freeBytes = needed() - 31;
      await expectLater(
        checked().checkHost(_variant),
        _fails(LlamaCppCudaRuntimeFailure.storage),
      );
    });

    test('needs no free space for an installed runtime', () async {
      await checked().install(_variant);
      host.freeBytesAsked.clear();

      await checked().checkHost(_variant);

      expect(host.freeBytesAsked, isEmpty);
    });
  });

  test('reports a file at the download entry as storage', () async {
    await Directory(path.join(root, 'downloads')).create(recursive: true);
    File(downloadEntry().path).writeAsStringSync('not a directory');

    await expectLater(
      store().install(_variant),
      _fails(LlamaCppCudaRuntimeFailure.storage),
    );
    expect(requests, 0);
  });

  test(
    'reports a download it cannot write as storage, without local paths',
    () async {
      final entry = await downloadEntry().create(recursive: true);
      Process.runSync('chmod', ['500', entry.path]);
      addTearDown(() => Process.runSync('chmod', ['700', entry.path]));

      await expectLater(
        store().install(_variant),
        throwsA(
          isA<LlamaCppCudaRuntimeException>()
              .having(
                (error) => error.reason,
                'reason',
                LlamaCppCudaRuntimeFailure.storage,
              )
              .having((e) => '${e.details}', 'details', contains('OS Error'))
              .having((e) => '$e', 'text', isNot(contains(temporary.path))),
        ),
      );
    },
    skip: Platform.isWindows ? 'chmod does not apply.' : false,
  );

  for (final stage in LlamaCppCudaRuntimeStage.values) {
    test('passes through what onProgress throws while ${stage.name}', () async {
      for (final thrown in [
        const FormatException('caller'),
        const FileSystemException('caller'),
        ArgumentError('caller'),
      ]) {
        await expectLater(
          store().install(
            _variant,
            onProgress: (progress) {
              if (progress.stage == stage) throw thrown;
            },
          ),
          throwsA(same(thrown)),
        );
        expect(directories(), isEmpty);
      }
      if (stage == LlamaCppCudaRuntimeStage.extracting) {
        expect(downloadedFiles(), isNotEmpty);
        await store().install(_variant);
        expect(requests, 1);
      }
    });
  }

  test('a later install deletes the archive a kill left behind', () async {
    final keep = <String, List<int>>{};
    final installed = await store(
      extract:
          ({
            required archive,
            required destination,
            required expectedNames,
            onBytes,
            throwIfCancelled,
          }) async {
            keep[archive.path] = await archive.readAsBytes();
            return extractFlatTarGz(
              archive: archive,
              destination: destination,
              expectedNames: expectedNames,
            );
          },
    ).install(_variant);
    final left = File(keep.keys.single);
    await left.parent.create(recursive: true);
    await left.writeAsBytes(keep.values.single);

    expect((await store().install(_variant)).directory, installed.directory);

    expect(downloadedFiles(), isEmpty);
  });

  test('install deletes the leftovers of every version it can lock', () async {
    final base = path.join(root, 'llama_cpp');
    final old = path.join(base, 'v0.0.1', 'windows-x64-cuda12-0000');
    final busy = path.join(base, 'v0.0.2', 'windows-x64-cuda12-1111');
    final damaged = await Directory(old).create(recursive: true);
    for (final leftover in [
      '$old.staging-1-abc',
      '$old.removing-abc',
      '$busy.staging-2-abc',
    ]) {
      await Directory(leftover).create(recursive: true);
    }
    final lock = await acquireModelCacheEntryLock(
      '$busy.lock',
      throwIfCancelled: () {},
    );
    addTearDown(lock!.release);

    await store().install(_variant);

    expect(Directory('$old.staging-1-abc').existsSync(), isFalse);
    expect(Directory('$old.removing-abc').existsSync(), isFalse);
    expect(Directory('$busy.staging-2-abc').existsSync(), isTrue);
    expect(damaged.existsSync(), isTrue);
  });

  test('remove deletes what an interrupted removal left', () async {
    final runtimes = store();
    final installed = await runtimes.install(_variant);
    final left = '${installed.directory}.removing-abc';
    Directory(installed.directory).renameSync(left);

    await runtimes.remove(installed);

    expect(directories(), isEmpty);
  });

  test('list skips a complete leftover', () async {
    final runtimes = store();
    final installed = await runtimes.install(_variant);
    final copy = Directory('${installed.directory}.removing-abc')..createSync();
    for (final file in Directory(installed.directory).listSync()) {
      (file as File).copySync(path.join(copy.path, path.basename(file.path)));
    }

    expect((await runtimes.list()).single.directory, installed.directory);
  });

  test('install removes no leftovers without the entry lock', () async {
    final staging = await Directory(
      '${entry().path}.staging-1-abc',
    ).create(recursive: true);

    await store(
      locker: (lockPath, {required throwIfCancelled}) async => null,
    ).install(_variant);

    expect(staging.existsSync(), isTrue);
  });

  test('keeps the installation another process renamed first', () async {
    final installed = await store(
      rename: (directory, newPath) async {
        Directory(newPath).createSync();
        for (final file in directory.listSync()) {
          (file as File).copySync(path.join(newPath, path.basename(file.path)));
        }
        throw FileSystemException(
          'rename failed',
          directory.path,
          const OSError('Already exists.', 183),
        );
      },
    ).install(_variant);

    expect(installed.directory, entry().path);
    expect(directories(), [path.basename(entry().path)]);
  });

  test('cancels after extraction, before the files are published', () async {
    final token = ModelDownloadCancelToken();

    await expectLater(
      store(
        extract:
            ({
              required archive,
              required destination,
              required expectedNames,
              onBytes,
              throwIfCancelled,
            }) async {
              final files = await extractFlatTarGz(
                archive: archive,
                destination: destination,
                expectedNames: expectedNames,
              );
              token.cancel();
              return files;
            },
      ).install(_variant, cancelToken: token),
      _cancelled,
    );

    expect(directories(), isEmpty);
  });

  for (final level in ['entry', 'tag']) {
    test('remove and verify refuse a linked $level directory', () async {
      final installed = await store().install(_variant);
      final linked = level == 'entry'
          ? installed.directory
          : path.dirname(installed.directory);
      final moved = path.join(temporary.path, 'moved');
      Directory(linked).renameSync(moved);
      Link(linked).createSync(moved);

      for (final action in [store().remove, store().verify]) {
        await expectLater(
          action(installed),
          throwsA(isA<LlamaArgumentException>()),
        );
      }

      expect(
        Directory(moved)
            .listSync(recursive: true)
            .where((e) => e.path.endsWith('ggml-cuda.dll')),
        hasLength(1),
      );
    }, skip: Platform.isWindows ? 'Creating links needs a privilege.' : false);
  }

  test(
    'installs the pinned release archive',
    () async {
      final runtimes = createCudaRuntimeStoreForTesting(
        directory: root,
        host: FakeCudaHost(),
        operatingSystem: 'windows',
        abi: Abi.windowsX64,
      );

      final installed = await runtimes.install(_variant);
      await runtimes.verify(installed);

      final files = Directory(installed.directory)
          .listSync()
          .whereType<File>()
          .where((file) => path.basename(file.path) != _record)
          .toList();
      expect(
        files.map((file) => path.basename(file.path)),
        unorderedEquals(_contents.keys),
      );
      expect(files.every((file) => file.lengthSync() > 0), isTrue);
      expect(installed.archiveSha256, _spec.sha256);
      printOnFailure(installed.directory);
      // Printed for comparison with the release's published file list.
      // ignore: avoid_print
      print(File(path.join(installed.directory, _record)).readAsStringSync());
      await runtimes.remove(installed);
    },
    tags: 'local-only',
    timeout: const Timeout(Duration(minutes: 60)),
  );
}
