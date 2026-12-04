import 'dart:async';
import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import 'studio_test_fakes.dart';

const _model = StudioModelDescriptor(
  id: 'download-fixture',
  name: 'Download fixture',
  description: '',
  category: StudioModelCategory.chat,
  filename: 'fixture.gguf',
  sourceUri: 'https://example.test/fixture.gguf',
  sizeBytes: 10000,
  sha256: 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
);

const _socketFailure =
    'HttpException: SocketException: Failed host lookup: \'example.test\' '
    '(OS Error: No address associated with hostname, errno = 7)';

void main() {
  late Directory cache;
  late _DownloadManager manager;
  late DefaultStudioModelStorageAdapter storage;
  late List<StudioModelDownloadProgress> events;
  late DateTime now;

  setUp(() async {
    cache = await Directory.systemTemp.createTemp('studio-download-');
    manager = _DownloadManager(cache.path);
    now = DateTime.utc(2026);
    storage = DefaultStudioModelStorageAdapter(
      downloadManager: manager,
      now: () => now,
      localScanner: LocalModelScanner(defaultRoots: <String>[cache.path]),
    );
    events = <StudioModelDownloadProgress>[];
    final subscription = storage.progressStream.listen(events.add);
    addTearDown(() async {
      await subscription.cancel();
      await storage.dispose();
      await cache.delete(recursive: true);
    });
  });

  ModelHubController createHub(List<_RetryTimer> timers) {
    final inference = FakeInferencePort();
    final shell = StudioShellController(keyValueStore: InMemoryKeyValueStore());
    final hub = ModelHubController(
      deps: StudioStorageAndInferenceDeps(
        storagePort: storage,
        inferencePort: inference,
        shellController: shell,
      ),
      isWeb: false,
      isMobile: true,
      scheduleRetry: (delay, callback) {
        expect(delay, const Duration(seconds: 5));
        final timer = _RetryTimer(callback);
        timers.add(timer);
        return timer;
      },
    );
    addTearDown(() async {
      await hub.dispose();
      await shell.dispose();
      await inference.dispose();
    });
    return hub;
  }

  Future<void> startFailing(ModelHubController hub) async {
    await expectLater(
      hub.downloadModel(_model),
      throwsA(isA<LlamaException>()),
    );
    await _deliverProgress();
  }

  test(
    '10,000 callbacks in one second emit at most ten progress updates',
    () async {
      manager.download = (source, options, report) async {
        for (var i = 1; i <= _model.sizeBytes; i++) {
          now = now.add(const Duration(microseconds: 100));
          report!(
            ModelDownloadProgress(
              receivedBytes: i,
              totalBytes: _model.sizeBytes,
            ),
          );
        }
        return manager.entry(source);
      };

      await storage.ensureDownloaded(_model, isWeb: false);
      await _deliverProgress();

      expect(
        events
            .where((event) => event.stage == ModelDownloadTaskStage.downloading)
            .map((event) => event.receivedBytes),
        [for (var bytes = 1; bytes < _model.sizeBytes; bytes += 1000) bytes],
      );
      expect(
        events.where(
          (event) => event.stage == ModelDownloadTaskStage.verifying,
        ),
        hasLength(1),
      );
      expect(events.last.stage, ModelDownloadTaskStage.ready);
      expect(events.last.receivedBytes, _model.sizeBytes);
    },
  );

  test(
    'progress resumes at 100 ms and final callbacks bypass the throttle',
    () async {
      final plainModel = StudioModelDescriptor(
        id: _model.id,
        name: _model.name,
        description: _model.description,
        category: _model.category,
        filename: _model.filename,
        sourceUri: _model.sourceUri,
        sizeBytes: _model.sizeBytes,
      );
      manager.download = (source, options, report) async {
        final progress = report!;
        void receive(int bytes) => progress(
          ModelDownloadProgress(
            receivedBytes: bytes,
            totalBytes: _model.sizeBytes,
          ),
        );
        receive(1);
        now = now.add(const Duration(milliseconds: 99));
        receive(2);
        now = now.add(const Duration(milliseconds: 1));
        receive(3);
        receive(_model.sizeBytes);
        receive(_model.sizeBytes);
        return manager.entry(source);
      };

      await storage.ensureDownloaded(plainModel, isWeb: false);
      await _deliverProgress();
      expect(
        events
            .where((event) => event.stage == ModelDownloadTaskStage.downloading)
            .map((event) => event.receivedBytes),
        <int>[1, 3, _model.sizeBytes],
      );
    },
  );

  test(
    'sha-pinned file emits verifying once before the manager returns',
    () async {
      final checksum = Completer<void>();
      manager.download = (source, options, report) async {
        expect(options.sha256, _model.sha256);
        const complete = ModelDownloadProgress(
          receivedBytes: 10000,
          totalBytes: 10000,
        );
        report!(complete);
        await checksum.future;
        report(complete);
        return manager.entry(source);
      };

      final result = storage.ensureDownloaded(_model, isWeb: false);
      try {
        await _deliverProgress();
        expect(events.last.stage, ModelDownloadTaskStage.verifying);
        expect(events.last.receivedBytes, _model.sizeBytes);
      } finally {
        checksum.complete();
        await result;
      }
      await _deliverProgress();
      expect(
        events.where(
          (event) => event.stage == ModelDownloadTaskStage.verifying,
        ),
        hasLength(1),
      );
      expect(events.last.stage, ModelDownloadTaskStage.ready);
    },
  );
  test('failure before foreground resumes the saved transfer', () async {
    final timers = <_RetryTimer>[];
    final hub = createHub(timers);
    manager.download = (source, options, report) async {
      if (manager.calls == 1) {
        await manager.savePartial(source, 1024);
        throw _transportError();
      }
      return manager.entry(source);
    };

    await startFailing(hub);
    expect(events.last.interrupted, isTrue);
    expect(events.last.receivedBytes, 1024);
    expect(timers, isEmpty);
    await hub.resumeInterruptedDownloads();
    await _deliverProgress();

    expect(manager.calls, 2);
    expect(
      hub.state.downloadsByModelId[_model.id]!.stage,
      ModelDownloadTaskStage.ready,
    );
  });

  test(
    'timeout keeps the transfer running and a retry inherits its origin',
    () async {
      final timers = <_RetryTimer>[];
      final hub = createHub(timers);
      final release = Completer<void>();
      manager.download = (source, options, report) async {
        report!(
          const ModelDownloadProgress(receivedBytes: 1024, totalBytes: 10000),
        );
        if (manager.calls == 1) {
          await release.future;
          expect(options.cancelToken!.isCancelled, isFalse);
          await manager.savePartial(source, 1024);
          throw _transportError();
        }
        return manager.entry(source);
      };

      final failed = startFailing(hub);
      try {
        await _deliverProgress();
        final original = hub.state.downloadsByModelId[_model.id]!;
        expect(original.isUserTransfer, isTrue);
        expect(original.interrupted, isFalse);
        hub.markDownloadServiceTimedOut();
        final afterTimeout = hub.state.downloadsByModelId[_model.id]!;
        expect(afterTimeout.isUserTransfer, isTrue);
        expect(afterTimeout.interrupted, isTrue);
        expect(afterTimeout.receivedBytes, 1024);
        await hub.resumeInterruptedDownloads();
        expect(manager.calls, 1);
        expect(timers, isEmpty);
      } finally {
        release.complete();
        await failed;
      }

      expect(events.last.interrupted, isTrue);
      expect(events.last.userInitiated, isTrue);
      expect(timers, hasLength(1));
      await hub.resumeInterruptedDownloads();
      await _deliverProgress();
      expect(manager.calls, 2);
      expect(events.where((event) => event.isUserTransfer), hasLength(2));
      expect(hub.state.downloadsByModelId[_model.id]!.interrupted, isFalse);
      expect(
        hub.state.downloadsByModelId[_model.id]!.stage,
        ModelDownloadTaskStage.ready,
      );
    },
  );

  test(
    'implicit activation and cache checks stay outside user transfers',
    () async {
      final hub = createHub(<_RetryTimer>[]);
      manager.download = (source, options, report) async {
        report!(
          const ModelDownloadProgress(receivedBytes: 1, totalBytes: 10000),
        );
        report(
          const ModelDownloadProgress(receivedBytes: 10000, totalBytes: 10000),
        );
        return manager.entry(source);
      };

      await hub.activateChatModel(_model);
      await _deliverProgress();
      expect(events.where((event) => event.isUserTransfer), isEmpty);
      expect(
        events.where(
          (event) => event.stage == ModelDownloadTaskStage.downloading,
        ),
        hasLength(1),
      );
      events.clear();

      await hub.downloadModel(_model);
      await _deliverProgress();
      expect(
        events.map((event) => (event.stage, event.isUserTransfer)),
        <(ModelDownloadTaskStage, bool)>[
          (ModelDownloadTaskStage.checkingCache, false),
          (ModelDownloadTaskStage.downloading, true),
          (ModelDownloadTaskStage.verifying, true),
          (ModelDownloadTaskStage.ready, false),
        ],
      );
    },
  );

  test('the IO manager resumes a dropped body at its saved range', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final requests = <String?>[];
    var allowComplete = false;
    final payload = List<int>.generate(4096, (i) => i % 251);
    const savedBytes = 1024;
    final serving = server.listen((request) async {
      final range = request.headers.value(HttpHeaders.rangeHeader);
      requests.add(range);
      final offset = range == null ? 0 : savedBytes;
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket.write(
        'HTTP/1.1 ${range == null ? '200 OK' : '206 Partial Content'}\r\n'
        'Content-Length: ${payload.length - offset}\r\n'
        'ETag: "studio-fixture"\r\n'
        'Connection: close\r\n',
      );
      if (range != null) {
        socket.write(
          'Content-Range: bytes $offset-${payload.length - 1}/${payload.length}\r\n',
        );
      }
      socket.write('\r\n');
      if (allowComplete) {
        socket.add(payload.sublist(offset));
      } else if (offset == 0) {
        socket.add(payload.sublist(0, savedBytes));
      }
      await socket.flush();
      await socket.close();
    });
    addTearDown(() async {
      await server.close(force: true);
      await serving.cancel();
    });
    final model = StudioModelDescriptor(
      id: 'loopback',
      name: _model.name,
      description: _model.description,
      category: _model.category,
      filename: _model.filename,
      sourceUri: 'http://127.0.0.1:${server.port}/fixture.gguf',
      sizeBytes: payload.length,
    );
    final realStorage = DefaultStudioModelStorageAdapter(
      downloadManager: DefaultModelDownloadManager(
        defaultCacheDirectory: cache.path,
      ),
      localScanner: LocalModelScanner(defaultRoots: <String>[cache.path]),
    );
    final inference = FakeInferencePort();
    final shell = StudioShellController(keyValueStore: InMemoryKeyValueStore());
    final hub = ModelHubController(
      deps: StudioStorageAndInferenceDeps(
        storagePort: realStorage,
        inferencePort: inference,
        shellController: shell,
      ),
      isWeb: false,
      isMobile: true,
    );
    addTearDown(() async {
      await hub.dispose();
      await shell.dispose();
      await inference.dispose();
      await realStorage.dispose();
    });

    // Workspaces also request downloads directly from storage.
    await expectLater(
      realStorage.ensureDownloaded(model, isWeb: false),
      throwsA(isA<LlamaModelException>()),
    );
    await _deliverProgress();
    final interrupted = hub.state.downloadsByModelId[model.id]!;
    expect(interrupted.interrupted, isTrue, reason: interrupted.errorMessage);
    expect(interrupted.receivedBytes, savedBytes);
    expect(requests.first, isNull);

    allowComplete = true;
    await hub.resumeInterruptedDownloads();
    expect(requests.last, 'bytes=$savedBytes-');
    expect(
      hub.state.downloadsByModelId[model.id]!.stage,
      ModelDownloadTaskStage.ready,
    );
    final entry = await realStorage.downloadManager.get(
      model.primarySource(isWeb: false).cacheKey,
    );
    expect(await File(entry!.filePath).readAsBytes(), payload);
  });

  test('failure after foreground schedules one delayed retry', () async {
    final timers = <_RetryTimer>[];
    final hub = createHub(timers);
    await hub.resumeInterruptedDownloads();
    manager.download = (source, options, report) async {
      if (manager.calls == 1) throw _transportError();
      return manager.entry(source);
    };

    await startFailing(hub);
    expect(manager.calls, 1);
    final timer = timers.single;
    timer.fire();
    await _deliverProgress();

    expect(manager.calls, 2);
    expect(timers, hasLength(1));
    expect(
      hub.state.downloadsByModelId[_model.id]!.stage,
      ModelDownloadTaskStage.ready,
    );
  });

  test('leaving the foreground cancels a pending timer', () async {
    final timers = <_RetryTimer>[];
    final hub = createHub(timers);
    await hub.resumeInterruptedDownloads();
    manager.download = (source, options, report) async {
      if (manager.calls == 1) throw _transportError();
      return manager.entry(source);
    };

    await startFailing(hub);
    hub.pauseDownloadResumes();
    expect(timers.single.isActive, isFalse);
    expect(manager.calls, 1);
    await hub.resumeInterruptedDownloads();
    expect(manager.calls, 2);
  });

  for (final details in <String>[
    'HttpException: SocketException: Connection reset by peer (OS Error: Connection reset by peer, errno = 104)',
    'HttpException: HttpException: Connection closed before full body was received',
    'HttpException: HttpException: Timed out waiting for download response headers.',
  ]) {
    test('recognizes ${details.split(': ').last}', () async {
      final timers = <_RetryTimer>[];
      final hub = createHub(timers);
      manager.download = (source, options, report) async {
        if (manager.calls == 1) throw _transportError(details);
        return manager.entry(source);
      };

      await startFailing(hub);
      await hub.resumeInterruptedDownloads();
      expect(manager.calls, 2);
    });
  }

  for (final (label, exception) in <(String, LlamaModelException)>[
    (
      'checksum mismatch',
      LlamaModelException('Checksum mismatch for fixture.gguf.'),
    ),
    (
      'checksum mismatch with transport-looking diagnostic',
      LlamaModelException(
        'Checksum mismatch for fixture.gguf.',
        _socketFailure,
      ),
    ),
    (
      'TLS failure',
      LlamaModelException(
        'Failed to download fixture.gguf: the TLS handshake with the server failed.',
        'HandshakeException: Connection reset by peer',
      ),
    ),
    for (final status in <int>[403, 404, 416])
      (
        'HTTP $status',
        LlamaModelException(
          'Failed to download fixture.gguf: HTTP $status.',
          status,
        ),
      ),
    ('malformed request', _transportError('FormatException: Invalid URI')),
    (
      'unknown exception shape',
      _transportError(
        'Future transport diagnostic: Failed host lookup: example.test',
      ),
    ),
  ]) {
    test('$label is left for manual Retry', () async {
      final timers = <_RetryTimer>[];
      final hub = createHub(timers);
      await hub.resumeInterruptedDownloads();
      manager.download = (source, options, report) async => throw exception;

      await startFailing(hub);
      expect(events.last.stage, ModelDownloadTaskStage.failed);
      expect(events.last.interrupted, isFalse);
      await hub.resumeInterruptedDownloads();
      expect(manager.calls, 1);
      expect(timers, isEmpty);
    });
  }

  test(
    'cancellation stops transfer and suppresses a late transport failure',
    () async {
      final timers = <_RetryTimer>[];
      final hub = createHub(timers);
      await hub.resumeInterruptedDownloads();
      final release = Completer<void>();
      manager.download = (source, options, report) async {
        await release.future;
        expect(options.cancelToken!.isCancelled, isTrue);
        throw _transportError();
      };

      final failed = startFailing(hub);
      hub.cancelDownload(_model.id);
      release.complete();
      await failed;
      await hub.resumeInterruptedDownloads();
      expect(events.last.stage, ModelDownloadTaskStage.cancelled);
      expect(manager.calls, 1);
      expect(timers, isEmpty);
    },
  );

  test(
    'three retries without saved growth stop, and manual Retry works',
    () async {
      final timers = <_RetryTimer>[];
      final hub = createHub(timers);
      manager.download = (source, options, report) async {
        // Callback bytes can advance even when the same resume point survives.
        report!(
          ModelDownloadProgress(
            receivedBytes: manager.calls * 1000,
            totalBytes: 10000,
          ),
        );
        await manager.savePartial(source, 512);
        throw _transportError();
      };

      await startFailing(hub);
      for (var i = 0; i < 3; i++) {
        await hub.resumeInterruptedDownloads();
        await _deliverProgress();
      }
      await hub.resumeInterruptedDownloads();
      expect(manager.calls, 4);
      expect(timers.where((timer) => timer.isActive), isEmpty);
      expect(events.last.stage, ModelDownloadTaskStage.failed);

      manager.download = (source, options, report) async =>
          manager.entry(source);
      await hub.downloadModel(_model);
      await _deliverProgress();
      expect(manager.calls, 5);
      expect(events.last.stage, ModelDownloadTaskStage.ready);
    },
  );

  test('growth of the saved partial file resets the retry count', () async {
    final timers = <_RetryTimer>[];
    final hub = createHub(timers);
    manager.download = (source, options, report) async {
      await manager.savePartial(source, manager.calls < 4 ? 512 : 1024);
      throw _transportError();
    };

    await startFailing(hub);
    for (var i = 0; i < 6; i++) {
      await hub.resumeInterruptedDownloads();
      await _deliverProgress();
    }
    await hub.resumeInterruptedDownloads();
    expect(manager.calls, 7);
    expect(timers.where((timer) => timer.isActive), isEmpty);
  });
}

LlamaModelException _transportError([String details = _socketFailure]) =>
    LlamaModelException('Failed to download fixture.gguf.', details);

class _RetryTimer implements Timer {
  _RetryTimer(this.callback);
  final void Function() callback;

  @override
  bool isActive = true;

  @override
  int tick = 0;

  @override
  void cancel() => isActive = false;

  void fire() {
    if (!isActive) return;
    isActive = false;
    tick++;
    callback();
  }
}

Future<void> _deliverProgress() => Future<void>.delayed(Duration.zero);

class _DownloadManager extends DefaultModelDownloadManager {
  _DownloadManager(String cacheDirectory)
    : super(defaultCacheDirectory: cacheDirectory);

  int calls = 0;
  late Future<ModelCacheEntry> Function(
    ModelSource,
    ModelLoadOptions,
    ModelDownloadProgressCallback?,
  )
  download;

  @override
  Future<ModelCacheEntry> ensureModel(
    ModelSource source, {
    ModelLoadOptions options = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) {
    calls++;
    return download(source, options, onProgress);
  }

  Future<void> savePartial(ModelSource source, int bytes) async {
    final partial = File(
      path.join(
        defaultCacheDirectory,
        source.cacheDirectoryName,
        '${source.fileName}.part',
      ),
    );
    await partial.parent.create(recursive: true);
    await partial.writeAsBytes(List<int>.filled(bytes, 0));
  }

  ModelCacheEntry entry(ModelSource source) => ModelCacheEntry(
    sourceCanonicalKey: source.canonicalKey,
    cacheKey: source.cacheKey,
    fileName: source.fileName,
    filePath: '$defaultCacheDirectory/${source.fileName}',
    bytes: _model.sizeBytes,
    createdAt: DateTime.utc(2026),
    updatedAt: DateTime.utc(2026),
  );
}
