@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart/llamadart.dart' as llama;
// ignore: implementation_imports
import 'package:llamadart/src/platform/io/model_file_sha256.dart' as core_hash;
import 'package:llamadart_chat_example/models/chat_settings.dart';
import 'package:llamadart_chat_example/models/downloadable_model.dart';
import 'package:llamadart_chat_example/providers/chat_provider.dart';
import 'package:llamadart_chat_example/services/chat_service.dart';
import 'package:llamadart_chat_example/services/model_download_controller_adapter.dart';
import 'package:llamadart_chat_example/services/model_service_base.dart';
import 'package:llamadart_chat_example/services/model_service_io.dart';
import 'package:llamadart_model_store/llamadart_model_store.dart';
import 'package:path/path.dart' as p;

import 'mocks.dart';

void main() {
  late Directory tempDir;
  late HttpServer server;
  late String baseUrl;
  late ModelService service;
  late List<int> testData;
  late List<int> mmprojData;
  late Map<String, int> getRequestCountByPath;
  late List<String?> modelRangeHeaders;
  late List<String?> modelIfRangeHeaders;
  late int transientModelFailuresRemaining;
  late int truncatedModelResponsesRemaining;
  late int chunkedModelResponsesRemaining;
  late Future<void>? modelGetGate;
  late Completer<void>? modelGetStarted;
  late Future<void>? projectorGetGate;
  late Completer<void>? projectorGetStarted;
  late Future<void>? modelBodyGate;
  late Future<void>? projectorBodyGate;
  late List<String?> projectorRangeHeaders;
  late bool projectorUnavailable;

  const stableEtag = '"model-v1"';

  const int testDataSize = 1024 * 1024 * 5; // 5 MB
  const int mmprojDataSize = 1024 * 1024 * 2; // 2 MB

  setUp(() async {
    // Generate random test data
    testData = List.generate(testDataSize, (i) => i % 256);
    mmprojData = List.generate(mmprojDataSize, (i) => (i * 7) % 256);
    getRequestCountByPath = <String, int>{};
    modelRangeHeaders = <String?>[];
    modelIfRangeHeaders = <String?>[];
    transientModelFailuresRemaining = 0;
    truncatedModelResponsesRemaining = 0;
    chunkedModelResponsesRemaining = 0;
    modelGetGate = null;
    modelGetStarted = null;
    projectorGetGate = null;
    projectorGetStarted = null;
    modelBodyGate = null;
    projectorBodyGate = null;
    projectorRangeHeaders = [];
    projectorUnavailable = false;
    tempDir = await Directory.systemTemp.createTemp('model_service_test');
    service = TestModelService(tempDir);

    // Start local server
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${server.address.address}:${server.port}';

    server.listen((HttpRequest request) async {
      final path = request.uri.path;
      if (path == '/model.gguf' ||
          path == '/gemma.litertlm' ||
          path == '/mmproj.gguf' ||
          path == '/other.gguf') {
        final payload = path == '/mmproj.gguf' ? mmprojData : testData;
        final payloadSize = payload.length;
        request.response.headers.set(HttpHeaders.etagHeader, stableEtag);

        if (request.method == 'HEAD') {
          request.response.headers.contentLength = payloadSize;
          request.response.statusCode = HttpStatus.ok;
          await request.response.close();
        } else if (request.method == 'GET') {
          getRequestCountByPath[path] = (getRequestCountByPath[path] ?? 0) + 1;
          final rangeHeader = request.headers.value('range');
          if (path != '/mmproj.gguf') {
            modelRangeHeaders.add(rangeHeader);
            modelIfRangeHeaders.add(request.headers.value('if-range'));
            final started = modelGetStarted;
            if (started != null && !started.isCompleted) started.complete();
            await modelGetGate;
          } else {
            projectorRangeHeaders.add(rangeHeader);
            final started = projectorGetStarted;
            if (started != null && !started.isCompleted) started.complete();
            await projectorGetGate;
            if (projectorUnavailable) {
              request.response.statusCode = HttpStatus.notFound;
              await request.response.close();
              return;
            }
          }
          if (path == '/model.gguf' && transientModelFailuresRemaining > 0) {
            transientModelFailuresRemaining--;
            request.response.statusCode = HttpStatus.serviceUnavailable;
            await request.response.close();
            return;
          }
          int start = 0;
          int end = payloadSize - 1;
          var isPartial = false;

          if (rangeHeader != null) {
            final match = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(rangeHeader);
            if (match != null) {
              start = int.parse(match.group(1)!);
              final endToken = match.group(2);
              if (endToken != null && endToken.isNotEmpty) {
                end = int.parse(endToken);
              }
              isPartial = true;
            }
          }

          if (start >= payloadSize) {
            request.response.statusCode =
                HttpStatus.requestedRangeNotSatisfiable;
            await request.response.close();
            return;
          }

          if (path == '/model.gguf' &&
              !isPartial &&
              truncatedModelResponsesRemaining > 0) {
            truncatedModelResponsesRemaining--;
            request.response.statusCode = HttpStatus.ok;
            request.response.headers.chunkedTransferEncoding = true;
            request.response.add(payload.sublist(0, payloadSize ~/ 3));
            await request.response.close();
            return;
          }

          if (path == '/model.gguf' &&
              !isPartial &&
              chunkedModelResponsesRemaining > 0) {
            chunkedModelResponsesRemaining--;
            request.response.statusCode = HttpStatus.ok;
            request.response.headers.chunkedTransferEncoding = true;
            request.response.add(payload);
            await request.response.close();
            return;
          }

          request.response.headers.contentLength = end - start + 1;
          if (isPartial) {
            request.response.headers.set(
              'Content-Range',
              'bytes $start-$end/$payloadSize',
            );
            request.response.statusCode = HttpStatus.partialContent;
          } else {
            request.response.statusCode = HttpStatus.ok;
          }

          final bodyGate = path == '/mmproj.gguf'
              ? projectorBodyGate
              : modelBodyGate;
          if (!isPartial && bodyGate != null) {
            final split = payloadSize ~/ 2;
            try {
              request.response.add(payload.sublist(0, split));
              await request.response.flush();
              await bodyGate;
              request.response.add(payload.sublist(split));
              await request.response.close();
            } on IOException {
              // The client can close this response after cancellation.
            }
            return;
          }

          // Stream the data
          final stream = Stream.fromIterable([payload.sublist(start, end + 1)]);
          await request.response.addStream(stream);
          await request.response.close();
        } else {
          request.response.statusCode = HttpStatus.methodNotAllowed;
          await request.response.close();
        }
      } else {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      }
    });
  });

  tearDown(() async {
    await server.close(force: true);
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('Full download works correctly', () async {
    final model = DownloadableModel(
      name: 'Test Model',
      description: 'Test',
      url: '$baseUrl/model.gguf',
      filename: 'model.gguf',
      sizeBytes: testDataSize,
    );

    await service.downloadModel(
      model: model,
      modelsDir: tempDir.path,
      cancelToken: CancelToken(),
      onProgress: (p) {},
      onSuccess: (path) {},
      onError: (e) => fail('Download failed: $e'),
    );

    final file = File(p.join(tempDir.path, 'model.gguf'));
    expect(file.existsSync(), isTrue);
    expect(file.lengthSync(), testDataSize);
    expect(file.readAsBytesSync(), testData);
  });

  test('shared download reuses a file and releases only this app', () async {
    final model = DownloadableModel(
      name: 'Test Model',
      description: 'Test',
      url: '$baseUrl/model.gguf',
      filename: 'model.gguf',
      sizeBytes: testDataSize,
    );
    final sharedDirectory = p.join(tempDir.path, 'shared');
    service = TestModelService(
      tempDir,
      sharedDirectory: () async => sharedDirectory,
      sharedCatalog: [model],
    );
    final peer = await ModelStore.open(
      directory: sharedDirectory,
      appId: 'com.example.other_app',
    );
    expect(await service.getDownloadedModels([model]), isEmpty);

    final manager = ChatAppModelDownloadManager(
      modelService: service,
      model: model,
      modelsDir: tempDir.path,
    );
    final controller = llama.ModelDownloadController(manager: manager);
    addTearDown(controller.dispose);
    final downloaded = await controller.start(manager.source);
    final peerEntry = await peer.ensure(
      llama.LlamaModel(llama.ModelSource.parse(model.url)),
    );
    expect(downloaded.filePath, peerEntry.model.filePath);

    final state = await service.getModelCacheState(model);
    expect(state.model.sharedPath, peerEntry.model.filePath);
    expect(
      state.model.referencingApps,
      unorderedEquals([
        'com.example.llamadart_chat_example',
        'com.example.other_app',
      ]),
    );
    expect(await service.getDownloadedModels([model]), {model.filename});
    expect(getRequestCountByPath['/model.gguf'], 1);
    expect(await File(p.join(tempDir.path, model.filename)).exists(), isFalse);

    await service.deleteModel(tempDir.path, model);

    expect(await service.getDownloadedModels([model]), isEmpty);
    expect(await File(peerEntry.model.filePath).exists(), isTrue);
    expect((await peer.entries()).single.references.single.appId, peer.appId);

    expect(
      (await controller.start(manager.source)).filePath,
      downloaded.filePath,
    );
    expect(getRequestCountByPath['/model.gguf'], 1);
  });

  test(
    'deleteModel removes the local copy before releasing a shared entry',
    () async {
      final model = DownloadableModel(
        name: 'Test Model',
        description: 'Test',
        url: '$baseUrl/model.gguf',
        filename: 'model.gguf',
        sizeBytes: testDataSize,
      );
      final sharedDirectory = p.join(tempDir.path, 'shared');
      service = TestModelService(
        tempDir,
        sharedDirectory: () async => sharedDirectory,
        sharedCatalog: [model],
      );
      final store = await ModelStore.open(
        directory: sharedDirectory,
        appId: 'com.example.llamadart_chat_example',
      );
      final sharedEntry = await store.ensure(
        llama.LlamaModel(llama.ModelSource.parse(model.url)),
      );
      final localFile = await File(
        p.join(tempDir.path, model.filename),
      ).writeAsBytes([1, 2, 3]);
      expect(
        (await service.getModelCacheState(model)).model.sharedPath,
        isNull,
      );

      await service.deleteModel(tempDir.path, model);

      expect(
        [
          await localFile.exists(),
          ...(await store.entries()).map((entry) => entry.id),
        ],
        [false, sharedEntry.id],
      );
    },
  );

  const chatAppId = 'com.example.llamadart_chat_example';

  DownloadableModel sharedPair() => DownloadableModel(
    name: 'Test VLM',
    description: 'Test',
    url: '$baseUrl/model.gguf',
    filename: 'model.gguf',
    mmprojUrl: '$baseUrl/mmproj.gguf',
    mmprojFilename: 'test-vlm-mmproj.gguf',
    sizeBytes: testDataSize + mmprojDataSize,
    supportsVision: true,
  );

  DownloadableModel pinnedPair() => DownloadableModel.fromSources(
    name: 'Pinned VLM',
    description: 'Test',
    modelSource: RemoteModelAssetSource(
      url: '$baseUrl/model.gguf',
      filename: 'model.gguf',
      sizeBytes: testDataSize,
      sha256: sha256.convert(testData).toString(),
    ),
    multimodalProjectorSource: RemoteModelAssetSource(
      url: '$baseUrl/mmproj.gguf',
      filename: 'test-vlm-mmproj.gguf',
      sizeBytes: mmprojDataSize,
      sha256: sha256.convert(mmprojData).toString(),
    ),
    sizeBytes: testDataSize + mmprojDataSize,
    supportsVision: true,
  );

  DownloadableModel liteRtLmModel({
    bool pinned = true,
    bool paired = false,
    String filename = 'gemma.litertlm',
    String urlPath = 'gemma.litertlm',
  }) => DownloadableModel.fromSources(
    name: 'LiteRT-LM fixture',
    description: 'Test',
    modelSource: RemoteModelAssetSource(
      url: '$baseUrl/$urlPath',
      filename: filename,
      sizeBytes: testDataSize,
      sha256: pinned ? sha256.convert(testData).toString() : null,
    ),
    multimodalProjectorSource: paired
        ? pinnedPair().multimodalProjectorSource
        : null,
    sizeBytes: testDataSize,
  );

  String getSharedDirectory() => p.join(tempDir.path, 'shared');

  Directory privateIntegrityDirectory() =>
      Directory(p.join(tempDir.path, 'private'));

  void enableSharedCatalog(
    DownloadableModel model, {
    String? directory,
    String hfToken = '',
  }) {
    service = TestModelService(
      tempDir,
      sharedDirectory: () async => directory ?? getSharedDirectory(),
      sharedIntegrityDirectory: () async => privateIntegrityDirectory(),
      sharedCatalog: [model],
      hfToken: hfToken,
    );
  }

  llama.LlamaModel storeModel(DownloadableModel model) => llama.LlamaModel(
    llama.ModelSource.parse(model.url),
    projector: model.mmprojUrl == null
        ? null
        : llama.ModelSource.parse(model.mmprojUrl!),
  );

  Future<ModelStore> openStore([String appId = chatAppId]) =>
      ModelStore.open(directory: getSharedDirectory(), appId: appId);

  test(
    'shared routing covers all eleven public native catalog presets',
    () async {
      service = TestModelService(
        tempDir,
        sharedDirectory: () async => getSharedDirectory(),
      );
      final shared = <String>[];
      for (final model in DownloadableModel.defaultModels) {
        final state = await service.getModelCacheState(model);
        if (state.model.downloadsToSharedStore) shared.add(model.name);
        if (state.multimodalProjector case final projector?) {
          expect(
            projector.downloadsToSharedStore,
            state.model.downloadsToSharedStore,
            reason: model.name,
          );
        }
      }
      expect(
        shared,
        unorderedEquals([
          'FunctionGemma 270M',
          'Qwen3.5 0.8B Instruct',
          'Qwen3-ASR 0.6B',
          'Qwen3-TTS 1.7B Base',
          'Gemma 4 E2B it',
          'Gemma 4 E2B LiteRT-LM',
          'Gemma 4 E4B it',
          'Gemma 4 12B it',
          'Gemma 4 26B A4B it',
          'Gemma 4 31B it',
          'Qwen3.6 35B A3B',
        ]),
      );
      expect(getRequestCountByPath, isEmpty);
    },
  );

  Future<Object?> download(
    DownloadableModel model, {
    CancelToken? cancelToken,
    void Function(ModelDownloadProgress)? onDetail,
  }) async {
    Object? error;
    await service.downloadModel(
      model: model,
      modelsDir: tempDir.path,
      cancelToken: cancelToken ?? CancelToken(),
      onProgress: (_) {},
      onProgressDetail: onDetail,
      onSuccess: (_) {},
      onError: (failure) => error = failure,
    );
    return error;
  }

  test(
    'LiteRT-LM sharing requires a pinned, single-file catalog model',
    () async {
      final eligible = liteRtLmModel();
      for (final unsupported in [
        liteRtLmModel(pinned: false),
        liteRtLmModel(paired: true),
        liteRtLmModel(urlPath: 'model.gguf'),
        liteRtLmModel(filename: 'gemma-other.litertlm'),
      ]) {
        enableSharedCatalog(unsupported);
        final state = await service.getModelCacheState(unsupported);
        expect(
          state.model.downloadsToSharedStore,
          isFalse,
          reason: unsupported.url,
        );
      }
      enableSharedCatalog(pinnedPair());
      expect(
        (await service.getModelCacheState(
          eligible,
        )).model.downloadsToSharedStore,
        isFalse,
      );
    },
  );

  test(
    'LiteRT-LM local copy takes precedence and deletion preserves peers',
    () async {
      final model = liteRtLmModel();
      enableSharedCatalog(model);
      final peer = await openStore('com.example.peer');
      final entry = await peer.ensure(storeModel(model));
      await File(
        entry.model.filePath,
      ).copy(p.join(tempDir.path, model.filename));
      expect(await download(model), isNull);
      final local = await service.getModelCacheState(model);
      expect(local.model.isAvailable, isTrue);
      expect(local.model.sharedPath, isNull);
      expect((await peer.entries()).single.references.single.appId, peer.appId);

      await service.deleteModel(tempDir.path, model);
      expect(
        await File(p.join(tempDir.path, model.filename)).exists(),
        isFalse,
      );
      expect(await download(model), isNull);
      expect(
        (await service.getModelCacheState(model)).model.sharedPath,
        entry.model.filePath,
      );
      await service.deleteModel(tempDir.path, model);
      expect(await File(entry.model.filePath).exists(), isTrue);
      expect((await peer.entries()).single.references.single.appId, peer.appId);
      expect(getRequestCountByPath, {'/gemma.litertlm': 1});
      await peer.release(entry.id);
      expect(await File(entry.model.filePath).exists(), isFalse);
    },
  );

  test('LiteRT-LM with an HF token downloads into the local cache', () async {
    final model = liteRtLmModel();
    enableSharedCatalog(model, hfToken: 'fixture-token');
    expect(await download(model), isNull);
    expect(
      await File(p.join(tempDir.path, model.filename)).readAsBytes(),
      testData,
    );
    expect(await Directory(getSharedDirectory()).exists(), isFalse);
    expect(getRequestCountByPath, {'/gemma.litertlm': 1});
  });

  test(
    'LiteRT-LM uses the private runtime cache only for shared loads',
    () async {
      final model = liteRtLmModel();
      final cache = Directory(p.join(tempDir.path, 'app-cache'));
      service = TestModelService(
        tempDir,
        sharedDirectory: () async => getSharedDirectory(),
        sharedIntegrityDirectory: () async => privateIntegrityDirectory(),
        applicationCacheDirectory: () async => cache,
        sharedCatalog: [model],
      );
      expect(await download(model), isNull);
      final store = await openStore();
      final entry = (await store.entries()).single;
      final source = storeModel(model).source;
      expect(
        entry.model.sha256,
        (model.modelSource as RemoteModelAssetSource).sha256,
      );
      expect(entry.projector, isNull);
      final engine = MockLlamaEngine();
      final provider = ChatProvider(
        chatService: ChatService(engine: engine),
        settingsService: MockSettingsService(),
        modelService: service,
        initialSettings: ChatSettings(modelPath: entry.model.filePath),
      );
      addTearDown(provider.dispose);

      expect(await provider.loadModel(), ModelLoadResult.loaded);
      expect(
        engine.lastModelParams?.liteRtLmCacheDir,
        p.join(cache.path, 'litert-lm', source.cacheKey),
      );
      final peer = await openStore('com.example.peer');
      await peer.ensure(
        storeModel(model),
        options: llama.ModelLoadOptions(sha256: entry.model.sha256),
      );
      await peer.release(entry.id);
      await peer.prune(maxAge: Duration.zero);
      expect(await File(entry.model.filePath).exists(), isTrue);
      expect(engine.isReady, isTrue);

      final local = p.join(tempDir.path, model.filename);
      await File(entry.model.filePath).copy(local);
      provider.updateModelPath(local);
      expect(await provider.loadModel(), ModelLoadResult.loaded);
      expect(engine.lastModelParams?.liteRtLmCacheDir, isNull);
      expect(getRequestCountByPath, {'/gemma.litertlm': 1});
    },
  );

  test(
    'LiteRT-LM reports an unavailable app cache without exposing paths',
    () async {
      final model = liteRtLmModel();
      final modelService = TestModelService(
        tempDir,
        sharedDirectory: () async => getSharedDirectory(),
        sharedIntegrityDirectory: () async => privateIntegrityDirectory(),
        applicationCacheDirectory: () async =>
            throw FileSystemException('Permission denied', tempDir.path),
        sharedCatalog: [model],
      );
      service = modelService;
      expect(await download(model), isNull);
      final entry = (await (await openStore()).entries()).single;

      await expectLater(
        modelService.verifySharedPinnedAssets(modelPath: entry.model.filePath),
        throwsA(
          isA<llama.LlamaStateException>().having(
            (error) => error.message,
            'message',
            allOf(
              contains('The app cache is unavailable for LiteRT-LM'),
              isNot(contains(tempDir.path)),
            ),
          ),
        ),
      );
    },
  );

  test(
    'LiteRT-LM refuses a corrupt shared bundle before engine load',
    () async {
      final model = liteRtLmModel();
      enableSharedCatalog(model);
      final source = model.modelSource as RemoteModelAssetSource;
      final peer = await openStore('com.example.peer');
      final entry = await peer.ensure(
        storeModel(model),
        options: llama.ModelLoadOptions(sha256: source.sha256),
      );
      expect(await download(model), isNull);
      final file = File(entry.model.filePath);
      final corrupt = [testData.first ^ 1, ...testData.skip(1)];
      await file.writeAsBytes(corrupt, flush: true);
      await file.setLastModified(DateTime.utc(2000));
      final engine = MockLlamaEngine();
      final provider = ChatProvider(
        chatService: ChatService(engine: engine),
        settingsService: MockSettingsService(),
        modelService: service,
        initialSettings: ChatSettings(modelPath: file.path),
      );
      addTearDown(provider.dispose);

      expect(await provider.loadModel(), ModelLoadResult.failed);
      expect(
        provider.sharedModelIntegrityError,
        contains('fails its recorded SHA-256 check'),
      );
      expect(provider.error, isNot(contains(tempDir.path)));
      expect(engine.lastLoadedModelPath, isNull);
      expect(await file.readAsBytes(), corrupt);
      expect(getRequestCountByPath, {'/gemma.litertlm': 1});
    },
  );

  test(
    'pinned shared download adopts a peer pair without another transfer',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      final peer = await openStore('com.example.peer');
      final pair = storeModel(model);
      final unpinned = await peer.ensure(pair);
      expect(unpinned.model.sha256, isNull);
      expect(await download(model), isNull);

      final adopted = (await peer.entries()).single;
      expect(
        adopted.model.sha256,
        (model.modelSource as RemoteModelAssetSource).sha256,
      );
      expect(
        adopted.projector?.sha256,
        (model.multimodalProjectorSource! as RemoteModelAssetSource).sha256,
      );
      expect(adopted.model.filePath, unpinned.model.filePath);
      expect(adopted.projector?.filePath, unpinned.projector?.filePath);
      expect((await service.getModelCacheState(model)).isReady, isTrue);
      final stamps = Directory(
        p.join(privateIntegrityDirectory().path, 'shared-model-integrity'),
      );
      expect(await stamps.list().length, 2);
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
    },
  );

  test('shared pinned inventory requires both recorded digests', () async {
    final model = pinnedPair();
    enableSharedCatalog(model);
    final store = await openStore();
    await store.ensure(
      storeModel(model),
      options: llama.ModelLoadOptions(
        sha256: (model.modelSource as RemoteModelAssetSource).sha256,
      ),
    );

    final state = await service.getModelCacheState(model);
    expect(state.model.isAvailable, isTrue);
    expect(state.multimodalProjector?.isAvailable, isFalse);
    expect(await service.getDownloadedModels([model]), isEmpty);
    expect((await store.entries()).single.projector?.sha256, isNull);
    expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
  });

  test(
    'pinned shared conflict protects the peer copy and never downloads locally',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      final peer = await openStore('com.example.peer');
      final pair = storeModel(model);
      final entry = await peer.ensure(pair);
      final corrupt = [testData.first ^ 1, ...testData.skip(1)];
      await File(entry.model.filePath).writeAsBytes(corrupt, flush: true);

      final error = await download(model);
      expect(
        error,
        isA<SharedModelIntegrityException>().having(
          (error) => error.message,
          'store message',
          contains('has no recorded digest'),
        ),
      );
      expect(await File(entry.model.filePath).readAsBytes(), corrupt);
      expect(
        await File(p.join(tempDir.path, model.filename)).exists(),
        isFalse,
      );
      expect(
        await File(p.join(tempDir.path, model.mmprojFilename!)).exists(),
        isFalse,
      );
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
    },
  );

  test(
    'pinned shared verification reuses private stamps and notices a changed file',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      expect(await download(model), isNull);
      final store = await openStore();
      final entry = (await store.entries()).single;
      final mainPath = entry.model.filePath;
      final projectorPath = entry.projector!.filePath;
      final metadata = File(p.join(p.dirname(mainPath), 'metadata.json'));
      final stampDirectory = Directory(
        p.join(privateIntegrityDirectory().path, 'shared-model-integrity'),
      );
      expect((await service.getModelCacheState(model)).isReady, isTrue);
      expect(await stampDirectory.list().length, 1);

      Future<void> verify() =>
          (service as SharedPinnedModelVerifier).verifySharedPinnedAssets(
            modelPath: mainPath,
            projectorPath: projectorPath,
          );

      await verify();
      final stamps = (await stampDirectory.list().toList())
          .whereType<File>()
          .toList();
      expect(stamps, hasLength(2));
      final mainPin = (model.modelSource as RemoteModelAssetSource).sha256;
      final modelStamp = stamps.singleWhere(
        (file) =>
            (jsonDecode(file.readAsStringSync()) as Map)['sha256'] == mainPin,
      );
      final originalStamp = await modelStamp.readAsString();
      final originalMetadata = await metadata.readAsString();
      expect(
        await File('$mainPath.llamadart-integrity.json').exists(),
        isFalse,
      );
      expect(
        await File('$projectorPath.llamadart-integrity.json').exists(),
        isFalse,
      );
      expect(await File('$mainPath.verified.json').exists(), isFalse);
      expect(await File('$projectorPath.verified.json').exists(), isFalse);

      enableSharedCatalog(model);
      await verify();
      expect(await metadata.readAsString(), originalMetadata);
      expect(await modelStamp.readAsString(), originalStamp);

      await File(mainPath).setLastModified(DateTime.utc(2001));
      enableSharedCatalog(model);
      await verify();
      expect(await metadata.readAsString(), isNot(originalMetadata));
      expect(
        (jsonDecode(await modelStamp.readAsString()) as Map)['modifiedMicros'],
        (await File(mainPath).lastModified()).microsecondsSinceEpoch,
      );
      final lastModelMetadata = await metadata.readAsString();
      await File(projectorPath).setLastModified(DateTime.utc(2002));
      enableSharedCatalog(model);
      await verify();
      expect(await metadata.readAsString(), lastModelMetadata);
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
    },
  );

  test(
    'shared pinned listing stays metadata-only and a failed load refreshes readiness',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      final source = model.modelSource as RemoteModelAssetSource;
      final projector =
          model.multimodalProjectorSource! as RemoteModelAssetSource;
      final pair = storeModel(model);
      final peer = await openStore('com.example.peer');
      final entry = await peer.ensure(
        pair,
        options: llama.ModelLoadOptions(sha256: source.sha256),
        projectorSha256: projector.sha256,
      );
      expect(await download(model), isNull);
      final file = File(entry.model.filePath);
      final corrupt = [testData.first ^ 1, ...testData.skip(1)];
      await file.writeAsBytes(corrupt, flush: true);

      expect(await service.getDownloadedModels([model]), {model.filename});
      final engine = MockLlamaEngine();
      final provider = ChatProvider(
        chatService: MockChatService(engine: engine),
        settingsService: MockSettingsService(),
        modelService: service,
        initialSettings: ChatSettings(
          modelPath: file.path,
          mmprojPath: entry.projector!.filePath,
        ),
      );
      addTearDown(provider.dispose);
      await provider.loadModel();

      expect(
        provider.sharedModelIntegrityError,
        contains('fails its recorded SHA-256 check'),
      );
      expect(provider.error, isNot(contains(tempDir.path)));
      expect(engine.lastLoadedModelPath, isNull);
      expect(await service.getDownloadedModels([model]), isEmpty);
      expect(await file.readAsBytes(), corrupt);
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
    },
  );

  test(
    'cache-only shared load never repairs a corrupt sole-owner model by downloading',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      expect(await download(model), isNull);
      final entry = (await (await openStore()).entries()).single;
      final file = File(entry.model.filePath);
      await file.writeAsBytes([
        testData.first ^ 1,
        ...testData.skip(1),
      ], flush: true);
      await expectLater(
        (service as SharedPinnedModelVerifier).verifySharedPinnedAssets(
          modelPath: file.path,
          projectorPath: entry.projector!.filePath,
        ),
        throwsA(isA<SharedModelIntegrityException>()),
      );
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
      expect(await service.getDownloadedModels([model]), isEmpty);
    },
  );

  test(
    'old shared catalog paths require current pins without affecting a custom file',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      final store = await openStore();
      final previous = await Directory(
        p.join(store.directory, 'files', 'older-revision'),
      ).create(recursive: true);
      final oldModel = await File(
        p.join(previous.path, model.filename),
      ).writeAsBytes([9]);
      final oldProjector = await File(
        p.join(previous.path, 'mmproj.gguf'),
      ).writeAsBytes([9]);
      final custom = await File(
        p.join(tempDir.path, model.filename),
      ).writeAsBytes([9]);
      final verifier = service as SharedPinnedModelVerifier;
      await verifier.verifySharedPinnedAssets(modelPath: custom.path);
      await expectLater(
        verifier.verifySharedPinnedAssets(modelPath: oldModel.path),
        throwsA(isA<SharedModelIntegrityException>()),
      );
      await expectLater(
        verifier.verifySharedPinnedAssets(projectorPath: oldProjector.path),
        throwsA(isA<SharedModelIntegrityException>()),
      );
      expect(getRequestCountByPath, isEmpty);
    },
  );

  test(
    'shared verification follows a configured path alias to its pinned file',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      expect(await download(model), isNull);
      final peer = await openStore('com.example.peer');
      final entry = await peer.ensure(storeModel(model));
      final alias = await Link(
        p.join(tempDir.path, 'alias'),
      ).create(peer.directory);
      final path = p.join(
        alias.path,
        p.relative(entry.model.filePath, from: peer.directory),
      );
      await File(
        entry.model.filePath,
      ).writeAsBytes([testData.first ^ 1, ...testData.skip(1)]);
      for (final directory in [peer.directory, alias.path]) {
        enableSharedCatalog(model, directory: directory);
        await expectLater(
          (service as SharedPinnedModelVerifier).verifySharedPinnedAssets(
            modelPath: path,
          ),
          throwsA(
            isA<SharedModelIntegrityException>().having(
              (e) => e.message,
              'message',
              contains('fails its recorded SHA-256 check'),
            ),
          ),
        );
      }
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
    },
    skip: Platform.isWindows,
  );

  test(
    'shared verification rejects a pinned path redirected outside the store',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      expect(await download(model), isNull);
      final entry = (await (await openStore()).entries()).single;
      final outside = await File(
        p.join(tempDir.path, 'outside.gguf'),
      ).writeAsBytes([testData.first ^ 1, ...testData.skip(1)]);
      await File(entry.model.filePath).delete();
      await Link(entry.model.filePath).create(outside.path);

      await expectLater(
        (service as SharedPinnedModelVerifier).verifySharedPinnedAssets(
          modelPath: entry.model.filePath,
        ),
        throwsA(isA<SharedModelIntegrityException>()),
      );
      expect(await outside.exists(), isTrue);
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
    },
    skip: Platform.isWindows,
  );

  test('shared load checks the catalog size separately from the pin', () async {
    final model = pinnedPair();
    final asset = model.modelSource as RemoteModelAssetSource;
    final store = await openStore();
    final cached = await store.ensure(
      llama.LlamaModel(llama.ModelSource.parse(model.url)),
      options: llama.ModelLoadOptions(sha256: asset.sha256),
    );
    final wrongSize = DownloadableModel.fromSources(
      name: model.name,
      description: model.description,
      modelSource: RemoteModelAssetSource(
        url: asset.url,
        filename: asset.filename,
        sizeBytes: asset.sizeBytes! + 1,
        sha256: asset.sha256,
      ),
    );
    enableSharedCatalog(wrongSize);
    await expectLater(
      (service as SharedPinnedModelVerifier).verifySharedPinnedAssets(
        modelPath: cached.model.filePath,
      ),
      throwsA(isA<SharedModelIntegrityException>()),
    );
    expect(getRequestCountByPath, {'/model.gguf': 1});
  });

  test(
    'a warm shared stamp cannot authorize a redirected payload directory',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      expect(await download(model), isNull);
      final store = await openStore();
      final entry = (await store.entries()).single;
      final files = Directory(p.join(store.directory, 'files'));
      final outside = await files.rename(p.join(tempDir.path, 'outside-cache'));
      await Link(files.path).create(outside.path);

      await expectLater(
        (service as SharedPinnedModelVerifier).verifySharedPinnedAssets(
          modelPath: entry.model.filePath,
        ),
        throwsA(isA<SharedModelIntegrityException>()),
      );
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
    },
    skip: Platform.isWindows,
  );

  test(
    'cache-only verification rejects a file changed after the initial observation',
    () async {
      final model = pinnedPair();
      final asset = model.modelSource as RemoteModelAssetSource;
      final store = await openStore();
      final cached = await store.ensure(
        llama.LlamaModel(llama.ModelSource.parse(model.url)),
        options: llama.ModelLoadOptions(sha256: asset.sha256),
      );
      service = TestModelService(
        tempDir,
        sharedDirectory: () async => getSharedDirectory(),
        sharedCatalog: [model],
        sharedIntegrityDirectory: () async {
          await File(cached.model.filePath).setLastModified(DateTime.utc(2001));
          return privateIntegrityDirectory();
        },
      );
      await expectLater(
        (service as SharedPinnedModelVerifier).verifySharedPinnedAssets(
          modelPath: cached.model.filePath,
        ),
        throwsA(isA<SharedModelIntegrityException>()),
      );
      expect(await privateIntegrityDirectory().exists(), isFalse);
      expect(getRequestCountByPath, {'/model.gguf': 1});
    },
  );

  test('a verified download still requires recorded pin metadata', () async {
    final model = pinnedPair();
    enableSharedCatalog(model);
    final peer = await openStore('com.example.peer');
    final entry = await peer.ensure(storeModel(model));
    final metadata = File(
      p.join(p.dirname(entry.model.filePath), 'metadata.json'),
    );
    final backup = await metadata.rename('${metadata.path}.backup');
    final blocker = await Directory(metadata.path).create();
    try {
      expect(
        await download(model),
        isA<SharedModelIntegrityException>().having(
          (e) => e.message,
          'message',
          contains('could not record'),
        ),
      );
      expect(await File(entry.model.filePath).exists(), isTrue);
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
    } finally {
      await blocker.delete();
      await backup.rename(metadata.path);
    }
  });

  test('a verified download rejects a different recorded digest', () async {
    final model = pinnedPair();
    enableSharedCatalog(model);
    final source = storeModel(model).source;
    final store = await openStore();
    final cacheDir = p.join(
      store.directory,
      'files',
      source.cacheDirectoryName,
    );
    final failure = await IOOverrides.runWithIOOverrides(
      () => download(model),
      _WrongDigestOverrides(cacheDir),
    );
    expect((await store.get(source.cacheKey))?.sha256, '0' * 64);
    expect(failure, isA<SharedModelIntegrityException>());
    expect(getRequestCountByPath, {'/model.gguf': 1});
  });

  test(
    'a download cannot stamp the model if its state changes during hashing',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      var touched = false;
      final originalHash = core_hash.modelDownloadFileSha256;
      core_hash.modelDownloadFileSha256 = (input, {cancelToken}) async {
        final digest = await originalHash(input, cancelToken: cancelToken);
        if (p.basename(input.path) == 'model.gguf' && !touched) {
          touched = true;
          await input.setLastModified(DateTime.utc(2000));
        }
        return digest;
      };
      addTearDown(() => core_hash.modelDownloadFileSha256 = originalHash);

      expect(await download(model), isNull);
      expect(touched, isTrue);
      expect(await privateIntegrityDirectory().exists(), isFalse);
    },
  );

  test('projector verification releases its standalone claim', () async {
    final model = pinnedPair();
    enableSharedCatalog(model);
    expect(await download(model), isNull);
    final store = await openStore();
    final pair = (await store.entries()).single;
    await (service as SharedPinnedModelVerifier).verifySharedPinnedAssets(
      projectorPath: pair.projector!.filePath,
    );
    final standalone = ModelStore.entryIdFor(
      llama.LlamaModel(storeModel(model).projector!),
    );
    expect(
      await Directory(p.join(store.directory, 'entries', standalone)).exists(),
      isFalse,
    );
    expect((await store.entries()).single.id, pair.id);
  });

  test(
    'existing pinned shared files are verified in an HF_TOKEN build',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model, hfToken: 'fixture-token');
      final asset = model.modelSource as RemoteModelAssetSource;
      final source = llama.LlamaModel(llama.ModelSource.parse(model.url));
      final store = await openStore();
      final peer = await openStore('com.example.peer');
      final entry = await store.ensure(
        source,
        options: llama.ModelLoadOptions(sha256: asset.sha256),
      );
      await peer.ensure(source);
      await File(
        entry.model.filePath,
      ).writeAsBytes([testData.first ^ 1, ...testData.skip(1)]);
      await expectLater(
        (service as SharedPinnedModelVerifier).verifySharedPinnedAssets(
          modelPath: entry.model.filePath,
        ),
        throwsA(isA<SharedModelIntegrityException>()),
      );
      expect(getRequestCountByPath, {'/model.gguf': 1});
    },
  );

  for (final field in ['sha256', 'modifiedMicros']) {
    test('a private stamp with mismatched $field must be replaced', () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      final asset = model.modelSource as RemoteModelAssetSource;
      final store = await openStore();
      final cached = await store.ensure(
        llama.LlamaModel(llama.ModelSource.parse(model.url)),
        options: llama.ModelLoadOptions(sha256: asset.sha256),
      );
      final path = cached.model.filePath;
      Future<void> verify() => (service as SharedPinnedModelVerifier)
          .verifySharedPinnedAssets(modelPath: path);
      await verify();
      final stamps = Directory(
        p.join(privateIntegrityDirectory().path, 'shared-model-integrity'),
      );
      final stamp = (await stamps.list().toList()).whereType<File>().single;
      final original =
          jsonDecode(await stamp.readAsString()) as Map<String, dynamic>;
      await stamp.writeAsString(
        jsonEncode({...original, field: field == 'sha256' ? '0' * 64 : 0}),
      );
      enableSharedCatalog(model);
      await verify();
      expect(
        (jsonDecode(await stamp.readAsString()) as Map)[field],
        original[field],
      );
    });
  }

  test(
    'change time invalidates a stamp after a same-size rewrite with restored mtime',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      final asset = model.modelSource as RemoteModelAssetSource;
      final source = llama.LlamaModel(llama.ModelSource.parse(model.url));
      final store = await openStore();
      final entry = await store.ensure(
        source,
        options: llama.ModelLoadOptions(sha256: asset.sha256),
      );
      final peer = await openStore('com.example.peer');
      await peer.ensure(source);
      final file = File(entry.model.filePath);
      final mtime = DateTime.utc(2002);
      await file.setLastModified(mtime);
      final verifier = service as SharedPinnedModelVerifier;
      await verifier.verifySharedPinnedAssets(modelPath: file.path);
      final before = await file.stat();
      await file.writeAsBytes([
        testData.first ^ 1,
        ...testData.skip(1),
      ], flush: true);
      await file.setLastModified(mtime);
      final after = await file.stat();
      expect(after.size, before.size);
      expect(after.modified, before.modified);
      expect(after.changed, isNot(before.changed));
      await expectLater(
        verifier.verifySharedPinnedAssets(modelPath: file.path),
        throwsA(isA<SharedModelIntegrityException>()),
      );
    },
    skip: !Platform.isLinux && !Platform.isMacOS,
  );

  test(
    'on-demand shared projector rejects changed bytes without fetching a replacement',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      expect(await download(model), isNull);
      final peer = await openStore('com.example.peer');
      final entry = await peer.ensure(storeModel(model));
      final engine = MockLlamaEngine();
      final provider = ChatProvider(
        chatService: MockChatService(engine: engine),
        settingsService: MockSettingsService(),
        modelService: service,
        initialSettings: ChatSettings(modelPath: entry.model.filePath),
      );
      addTearDown(provider.dispose);
      await provider.loadModel();
      expect(provider.isLoaded, isTrue);
      expect(engine.lastLoadedModelPath, entry.model.filePath);
      expect((await peer.entries()).single.id, entry.id);

      final projector = File(entry.projector!.filePath);
      final corrupt = [mmprojData.first ^ 1, ...mmprojData.skip(1)];
      await projector.writeAsBytes(corrupt, flush: true);
      provider.updateMmprojPath(projector.path);

      expect(await provider.loadConfiguredMmproj(), isFalse);
      expect(
        provider.sharedModelIntegrityError,
        contains('fails its recorded SHA-256 check'),
      );
      expect(engine.loadMultimodalProjectorCalls, 0);
      final state = await service.getModelCacheState(model);
      expect(state.model.isAvailable, isTrue);
      expect(state.multimodalProjector?.isAvailable, isFalse);
      expect(await projector.readAsBytes(), corrupt);
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
    },
  );

  for (final stamped in [false, true]) {
    test(
      'shared load completes during an unrelated download (stamped: $stamped)',
      () async {
        final model = pinnedPair();
        final other = DownloadableModel(
          name: 'Other model',
          description: 'Test',
          url: '$baseUrl/other.gguf',
          filename: 'other.gguf',
          sizeBytes: testDataSize,
        );
        service = TestModelService(
          tempDir,
          sharedDirectory: () async => getSharedDirectory(),
          sharedCatalog: [model, other],
          sharedIntegrityDirectory: () async => privateIntegrityDirectory(),
        );
        final store = await openStore();
        final source = model.modelSource as RemoteModelAssetSource;
        final entry = await store.ensure(
          llama.LlamaModel(llama.ModelSource.parse(source.url)),
          options: llama.ModelLoadOptions(sha256: source.sha256),
        );
        if (stamped) {
          await (service as SharedPinnedModelVerifier).verifySharedPinnedAssets(
            modelPath: entry.model.filePath,
          );
        }

        final engine = MockLlamaEngine();
        final provider = ChatProvider(
          chatService: MockChatService(engine: engine),
          settingsService: MockSettingsService(),
          modelService: service,
          initialSettings: ChatSettings(modelPath: entry.model.filePath),
        );
        addTearDown(provider.dispose);
        final started = modelGetStarted = Completer<void>();
        final gate = Completer<void>();
        modelGetGate = gate.future;
        final transfer = download(other);
        Future<void>? loading;
        try {
          await started.future.timeout(const Duration(seconds: 5));
          loading = provider.loadModel();
          await loading.timeout(const Duration(seconds: 2));
          expect(gate.isCompleted, isFalse);
          expect(provider.isLoaded, isTrue);
          expect(engine.lastLoadedModelPath, entry.model.filePath);
        } finally {
          gate.complete();
          expect(await transfer, isNull);
          await loading;
        }
      },
    );
  }

  test(
    'first model load completes during its own projector download',
    () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      final source = model.modelSource as RemoteModelAssetSource;
      final entry = await (await openStore()).ensure(
        llama.LlamaModel(llama.ModelSource.parse(source.url)),
        options: llama.ModelLoadOptions(sha256: source.sha256),
      );
      final engine = MockLlamaEngine();
      final provider = ChatProvider(
        chatService: MockChatService(engine: engine),
        settingsService: MockSettingsService(),
        modelService: service,
        initialSettings: ChatSettings(modelPath: entry.model.filePath),
      );
      addTearDown(provider.dispose);
      final started = projectorGetStarted = Completer<void>();
      final gate = Completer<void>();
      projectorGetGate = gate.future;
      final transfer = download(model);
      Future<void>? loading;
      try {
        await started.future.timeout(const Duration(seconds: 5));
        loading = provider.loadModel();
        await loading.timeout(const Duration(seconds: 2));
        expect(gate.isCompleted, isFalse);
        expect(provider.isLoaded, isTrue);
        expect(engine.lastLoadedModelPath, entry.model.filePath);
      } finally {
        gate.complete();
        expect(await transfer, isNull);
        await loading;
      }
    },
  );

  for (final action in [
    'temperature',
    'replace path',
    'release',
    'reload',
    'conversation switch',
  ]) {
    test('shared load respects $action during verification', () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      expect(await download(model), isNull);
      final entry = (await (await openStore()).entries()).single;
      final ready = Completer<void>();
      final gate = Completer<void>();
      service = TestModelService(
        tempDir,
        sharedDirectory: () async => getSharedDirectory(),
        sharedCatalog: [model],
        sharedIntegrityDirectory: () async => privateIntegrityDirectory(),
        afterVerification: (modelPath, projectorPath) async {
          if (modelPath != entry.model.filePath || ready.isCompleted) return;
          ready.complete();
          await gate.future;
          if (action == 'reload' || action == 'conversation switch') {
            throw SharedModelIntegrityException('Obsolete integrity result.');
          }
        },
      );
      final engine = MockLlamaEngine();
      final provider = ChatProvider(
        chatService: MockChatService(engine: engine),
        settingsService: MockSettingsService(),
        modelService: service,
      );
      addTearDown(provider.dispose);
      final emptyConversation = provider.activeConversationId;
      provider.createConversation();
      provider.updateModelPath(entry.model.filePath);
      final replacement = p.join(tempDir.path, 'replacement.gguf');
      final loading = provider.loadModel();
      try {
        await ready.future.timeout(const Duration(seconds: 5));
        switch (action) {
          case 'temperature':
            provider.updateTemperature(0.4);
          case 'replace path':
            provider.updateModelPath(replacement);
          case 'conversation switch':
            await provider.switchConversation(emptyConversation);
          case 'release' || 'reload':
            await provider.unloadModel();
            provider.updateModelPath('');
            await service.deleteModel(tempDir.path, model);
            expect(await File(entry.model.filePath).exists(), isFalse);
            if (action == 'reload') {
              provider.updateModelPath(replacement);
              await provider.loadModel();
            }
        }
      } finally {
        gate.complete();
        await loading;
      }
      expect(provider.isInitializing, isFalse);
      expect(provider.error, isNull);
      expect(provider.sharedModelIntegrityError, isNull);
      final expectedPath = switch (action) {
        'temperature' => entry.model.filePath,
        'reload' => replacement,
        _ => null,
      };
      expect(provider.isLoaded, expectedPath != null);
      expect(engine.lastLoadedModelPath, expectedPath);
      if (expectedPath == null) expect(provider.activeBackend, 'Unloaded');
    });
  }

  for (final switchConversation in [false, true]) {
    final scenario = switchConversation
        ? 'ignores an error after switching conversations'
        : 'never attaches to a newer model';
    test('a pending shared projector $scenario', () async {
      final model = pinnedPair();
      enableSharedCatalog(model);
      expect(await download(model), isNull);
      final entry = (await (await openStore()).entries()).single;
      final projectorPath = entry.projector!.filePath;
      final ready = Completer<void>();
      final gate = Completer<void>();
      service = TestModelService(
        tempDir,
        sharedDirectory: () async => getSharedDirectory(),
        sharedCatalog: [model],
        sharedIntegrityDirectory: () async => privateIntegrityDirectory(),
        afterVerification: (_, projector) async {
          if (projector != projectorPath || ready.isCompleted) return;
          ready.complete();
          await gate.future;
          if (switchConversation) {
            throw SharedModelIntegrityException('Obsolete projector result.');
          }
        },
      );
      final engine = MockLlamaEngine();
      final provider = ChatProvider(
        chatService: MockChatService(engine: engine),
        settingsService: MockSettingsService(),
        modelService: service,
      );
      addTearDown(provider.dispose);
      final emptyConversation = provider.activeConversationId;
      provider.createConversation();
      provider.updateModelPath(entry.model.filePath);
      await provider.loadModel();
      provider.updateMmprojPath(projectorPath);

      final attaching = provider.loadConfiguredMmproj();
      final replacement = p.join(tempDir.path, 'replacement.gguf');
      try {
        await ready.future.timeout(const Duration(seconds: 5));
        if (switchConversation) {
          await provider.switchConversation(emptyConversation);
        } else {
          provider.updateModelPath(replacement);
          provider.updateMmprojPath('');
          await provider.loadModel();
        }
        expect(provider.isLoaded, !switchConversation);
      } finally {
        gate.complete();
      }

      expect(await attaching, isFalse);
      expect(
        engine.lastLoadedModelPath,
        switchConversation ? entry.model.filePath : replacement,
      );
      expect(engine.loadMultimodalProjectorCalls, 0);
      expect(provider.isMmprojLoaded, isFalse);
      expect(provider.error, isNull);
      expect(provider.sharedModelIntegrityError, isNull);
    });
  }

  test(
    'pinned projects with local files keep their projector in the app cache',
    () async {
      final model = pinnedPair();
      final local = await File(
        p.join(tempDir.path, model.filename),
      ).writeAsBytes(testData);
      enableSharedCatalog(model);
      expect(await download(model), isNull);
      expect(await local.readAsBytes(), testData);
      expect(
        await File(p.join(tempDir.path, model.mmprojFilename!)).readAsBytes(),
        mmprojData,
      );
      expect(await (await openStore()).entries(), isEmpty);
      expect(getRequestCountByPath, {'/mmproj.gguf': 1});
    },
  );

  test(
    'shared multimodal download stages both files and reuses peer files',
    () async {
      final model = sharedPair();
      enableSharedCatalog(model);
      final peer = await openStore('com.example.peer');
      final progress = <ModelDownloadProgress>[];

      expect(await download(model, onDetail: progress.add), isNull);
      final entry = await peer.ensure(storeModel(model));
      final state = await service.getModelCacheState(model);
      expect(state.isReady, isTrue);
      expect(state.model.sharedPath, entry.model.filePath);
      expect(state.multimodalProjector?.sharedPath, entry.projector?.filePath);
      expect(
        state.model.referencingApps,
        unorderedEquals([chatAppId, peer.appId]),
      );
      expect(
        state.multimodalProjector?.referencingApps,
        unorderedEquals([chatAppId, peer.appId]),
      );
      expect(p.basename(entry.projector!.filePath), 'mmproj.gguf');
      expect(
        await File(p.join(tempDir.path, model.filename)).exists(),
        isFalse,
      );
      expect(
        await File(p.join(tempDir.path, model.mmprojFilename!)).exists(),
        isFalse,
      );
      expect(await File(entry.model.filePath).readAsBytes(), testData);
      expect(await File(entry.projector!.filePath).readAsBytes(), mmprojData);
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});

      final modelSteps = progress.where(
        (step) => step.stage == ModelDownloadStage.model,
      );
      final projectorSteps = progress.where(
        (step) => step.stage == ModelDownloadStage.multimodalProjector,
      );
      expect(modelSteps, isNotEmpty);
      expect(
        modelSteps.every(
          (step) => step.stageIndex == 1 && step.stageCount == 2,
        ),
        isTrue,
      );
      expect(projectorSteps, isNotEmpty);
      expect(
        projectorSteps.every(
          (step) =>
              step.stageIndex == 2 &&
              step.stageCount == 2 &&
              step.stageTotalBytes == mmprojDataSize,
        ),
        isTrue,
      );
      expect(progress.last.downloadedBytes, testDataSize + mmprojDataSize);

      await service.deleteModel(tempDir.path, model);
      expect((await peer.entries()).single.references.single.appId, peer.appId);
      expect(await File(entry.model.filePath).exists(), isTrue);
      expect(await File(entry.projector!.filePath).exists(), isTrue);
      expect(await download(model), isNull);
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
    },
  );

  test(
    'text-only shared download upgrades without keeping its old reference',
    () async {
      final model = sharedPair();
      enableSharedCatalog(model);
      final store = await openStore();
      final textOnly = ChatAppModelDownloadManager(
        modelService: service,
        model: model,
        modelsDir: tempDir.path,
        includeProjector: false,
      );
      final textEntry = await textOnly.ensureModel(textOnly.source);
      expect((await store.entries()).single.projector, isNull);
      final state = await service.getModelCacheState(model);
      expect(state.model.sharedPath, textEntry.filePath);
      expect(state.multimodalProjector?.isAvailable, isFalse);
      expect(getRequestCountByPath, {'/model.gguf': 1});

      final progress = <ModelDownloadProgress>[];
      expect(await download(model, onDetail: progress.add), isNull);
      final paired = (await store.entries()).single;
      expect(paired.model.filePath, textEntry.filePath);
      expect(paired.projector, isNotNull);
      expect(progress, isNotEmpty);
      expect(
        progress.every(
          (step) =>
              step.stage == ModelDownloadStage.multimodalProjector &&
              step.stageCount == 1,
        ),
        isTrue,
      );
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});

      await service.deleteModel(tempDir.path, model);
      expect(await store.entries(), isEmpty);
      expect(await File(textEntry.filePath).exists(), isFalse);
      expect(await File(paired.projector!.filePath).exists(), isFalse);
    },
  );

  for (final partial in [false, true]) {
    test(
      'text-only download stays local with a projector ${partial ? 'partial' : 'file'}',
      () async {
        final model = sharedPair();
        enableSharedCatalog(model);
        final store = await openStore();
        final localProjector = await File(
          p.join(
            tempDir.path,
            '${model.mmprojFilename}${partial ? '.download' : ''}',
          ),
        ).writeAsBytes([1, 2, 3]);
        if (partial) {
          final source =
              model.multimodalProjectorSource! as RemoteModelAssetSource;
          await File('${localProjector.path}.source.json').writeAsString(
            jsonEncode({
              'version': 2,
              'sourceCacheKey': source.cacheKey,
              'expectedSha256': null,
              'expectedSizeBytes': source.sizeBytes,
              'validator': {'kind': 'strongEtag', 'value': stableEtag},
              'totalBytes': mmprojDataSize,
            }),
          );
        }
        final textOnly = ChatAppModelDownloadManager(
          modelService: service,
          model: model,
          modelsDir: tempDir.path,
          includeProjector: false,
        );

        final textEntry = await textOnly.ensureModel(
          textOnly.source,
          options: llama.ModelLoadOptions(
            cachePolicy: llama.ModelCachePolicy.refresh,
          ),
        );
        expect(textEntry.filePath, p.join(tempDir.path, model.filename));
        expect(await File(textEntry.filePath).exists(), isTrue);
        expect(await store.list(), isEmpty);
        expect(getRequestCountByPath, {'/model.gguf': 1});
        expect(await localProjector.readAsBytes(), [1, 2, 3]);
      },
    );
  }

  test(
    'cache state preserves local routing when availability discards a partial',
    () async {
      final model = sharedPair();
      enableSharedCatalog(model);
      final store = await openStore();
      final sharedEntry = await store.ensure(storeModel(model));
      final partial = await File(
        p.join(tempDir.path, '${model.filename}.download'),
      ).writeAsBytes([1, 2, 3]);

      final state = await service.getModelCacheState(model);
      expect(await partial.exists(), isFalse);
      expect(state.model.sharedPath, isNull);
      expect(state.multimodalProjector?.sharedPath, isNull);
      expect(state.model.downloadsToSharedStore, isFalse);
      expect(state.multimodalProjector?.downloadsToSharedStore, isFalse);
      expect(
        (await service.getModelCacheState(model)).model.sharedPath,
        sharedEntry.model.filePath,
      );

      await File(
        p.join(tempDir.path, '${model.mmprojFilename}.download'),
      ).writeAsBytes([1, 2, 3]);
      expect(await download(model), isNull);
      expect(getRequestCountByPath, {'/model.gguf': 2, '/mmproj.gguf': 2});
      expect(
        (await service.getModelCacheState(model)).model.sharedPath,
        isNull,
      );
      await service.deleteModel(tempDir.path, model);
      expect((await store.entries()).single.id, sharedEntry.id);
    },
  );

  test('existing local model downloads only its missing projector', () async {
    final model = sharedPair();
    enableSharedCatalog(model);
    final localModel = await File(
      p.join(tempDir.path, model.filename),
    ).writeAsBytes([1, 2, 3]);

    expect(await download(model), isNull);
    expect(getRequestCountByPath, {'/mmproj.gguf': 1});
    expect(await localModel.readAsBytes(), [1, 2, 3]);
    expect(await (await openStore()).list(), isEmpty);
    final state = await service.getModelCacheState(model);
    expect(state.isReady, isTrue);
    expect(state.multimodalProjector?.sharedPath, isNull);
  });

  test(
    'bulk removal deletes local copies and releases shared copies',
    () async {
      final model = sharedPair();
      enableSharedCatalog(model);
      final store = await openStore();
      final shared = await store.ensure(storeModel(model));
      final localModel = await File(
        p.join(tempDir.path, model.filename),
      ).writeAsBytes([1, 2, 3]);
      final localProjector = await File(
        p.join(tempDir.path, model.mmprojFilename!),
      ).writeAsBytes([4, 5, 6]);

      await service.deleteModel(tempDir.path, model, removeAllCopies: true);

      expect(await localModel.exists(), isFalse);
      expect(await localProjector.exists(), isFalse);
      expect(await store.entries(), isEmpty);
      expect(await File(shared.model.filePath).exists(), isFalse);
      expect(await File(shared.projector!.filePath).exists(), isFalse);
    },
  );

  test(
    'failed projector download leaves the shared model visible and releasable',
    () async {
      final model = sharedPair();
      enableSharedCatalog(model);
      final store = await openStore();
      projectorUnavailable = true;
      expect(await download(model), isA<llama.LlamaModelException>());
      final text = (await store.entries()).single;
      final state = await service.getModelCacheState(model);
      expect(state.model.sharedPath, text.model.filePath);
      expect(state.hasPartialAssets, isTrue);
      expect(state.multimodalProjector!.isAvailable, isFalse);
      await service.deleteModel(tempDir.path, model);
      expect(await store.entries(), isEmpty);
      expect(await File(text.model.filePath).exists(), isFalse);
    },
  );

  test(
    'deleting a model after restart also removes its interrupted projector',
    () async {
      final model = sharedPair();
      enableSharedCatalog(model);
      final store = await openStore();
      final pair = storeModel(model);
      final pairDir = Directory(
        p.join(store.directory, 'entries', ModelStore.entryIdFor(pair)),
      );
      final interrupted = Completer<void>();
      final cancel = CancelToken();
      projectorBodyGate = cancel.whenCancel;
      final transfer = download(
        model,
        cancelToken: cancel,
        onDetail: (step) {
          if (step.stage == ModelDownloadStage.multimodalProjector &&
              step.stageDownloadedBytes > 0 &&
              !interrupted.isCompleted) {
            interrupted.complete();
          }
        },
      );
      late Map<String, List<int>> persisted;
      try {
        await interrupted.future.timeout(const Duration(seconds: 5));
        // Preserve exactly the entry and reference files a killed process leaves.
        persisted = {
          for (final file
              in (await pairDir.list(recursive: true).toList())
                  .whereType<File>())
            file.path: await file.readAsBytes(),
        };
        expect(persisted, hasLength(2));
      } finally {
        cancel.cancel();
        expect(await transfer, isA<llama.LlamaException>());
      }
      for (final entry in persisted.entries) {
        final file = File(entry.key);
        await file.parent.create(recursive: true);
        await file.writeAsBytes(entry.value);
      }
      projectorBodyGate = null;
      enableSharedCatalog(model);
      final text = (await store.entries()).single;
      final textDir = Directory(p.join(store.directory, 'entries', text.id));
      final state = await service.getModelCacheState(model);
      expect(state.model.sharedPath, text.model.filePath);
      expect(state.hasPartialAssets, isTrue);
      final payloadRoot = Directory(p.join(store.directory, 'files'));
      final partialBeforeDelete =
          (await payloadRoot.list(recursive: true).toList())
              .whereType<File>()
              .singleWhere(
                (file) => p.basename(file.path) == 'mmproj.gguf.part',
              );
      expect(
        await partialBeforeDelete.length(),
        inInclusiveRange(1, mmprojDataSize ~/ 2),
      );

      await service.deleteModel(tempDir.path, model);

      expect(await pairDir.exists(), isFalse);
      expect(await textDir.exists(), isFalse);
      expect(await store.entries(), isEmpty);
      expect(await File(text.model.filePath).exists(), isFalse);
      final payloads =
          (await Directory(
            p.join(store.directory, 'files'),
          ).list(recursive: true).toList()).whereType<File>().where(
            (file) =>
                p.basename(file.path).endsWith('.gguf') ||
                p.basename(file.path).endsWith('.part'),
          );
      expect(payloads, isEmpty);
      expect(await download(model), isNull);
      expect(projectorRangeHeaders, [null, null]);
      final completed = (await store.entries()).single;
      expect(
        await File(completed.projector!.filePath).readAsBytes(),
        mmprojData,
      );
    },
  );

  for (final (label, createModel) in [
    ('GGUF', sharedPair),
    ('LiteRT-LM', liteRtLmModel),
  ]) {
    test(
      'interrupted shared $label download drops its reference and resumes with Range',
      () async {
        final model = createModel();
        enableSharedCatalog(model);
        final store = await openStore();
        final cancelToken = CancelToken();
        modelBodyGate = cancelToken.whenCancel;
        final error = await download(
          model,
          cancelToken: cancelToken,
          onDetail: (step) {
            if (step.stageDownloadedBytes > 0 &&
                step.stageDownloadedBytes < testDataSize) {
              cancelToken.cancel();
            }
          },
        );
        modelBodyGate = null;
        expect(error, isA<llama.LlamaException>());
        final entryDirectory = Directory(
          p.join(
            getSharedDirectory(),
            'entries',
            ModelStore.entryIdFor(llama.LlamaModel(storeModel(model).source)),
          ),
        );
        final refs = Directory(p.join(entryDirectory.path, 'refs'));
        expect(await refs.exists() ? await refs.list().toList() : [], isEmpty);
        expect(await store.entries(), isEmpty);
        expect(
          await File(
            p.join(tempDir.path, '${model.filename}.download'),
          ).exists(),
          isFalse,
        );

        expect(await download(model), isNull);
        expect(modelRangeHeaders, [
          null,
          matches(RegExp(r'^bytes=[1-9]\d*-$')),
        ]);
        final completed = (await store.entries()).single;
        expect(await File(completed.model.filePath).readAsBytes(), testData);
      },
    );
  }

  test('concurrent apps download one copy of each file', () async {
    final model = sharedPair();
    enableSharedCatalog(model);
    final peer = await openStore('com.example.peer');
    final results = await Future.wait<Object?>([
      download(model),
      peer.ensure(storeModel(model)),
    ]);
    expect(results.first, isNull);
    expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
    final entry = (await peer.entries()).single;
    expect(
      entry.references.map((ref) => ref.appId),
      unorderedEquals([chatAppId, peer.appId]),
    );
    await service.deleteModel(tempDir.path, model);
    expect((await peer.entries()).single.references.single.appId, peer.appId);
    expect(await File(entry.projector!.filePath).exists(), isTrue);
  });

  test(
    'a peer already transferring the model does not mislabel projector progress',
    () async {
      final model = sharedPair();
      enableSharedCatalog(model);
      final peer = await openStore('com.example.peer');
      final pair = storeModel(model);
      final text = llama.LlamaModel(pair.source);
      final gate = Completer<void>();
      modelGetGate = gate.future;
      final started = modelGetStarted = Completer<void>();
      final peerTransfer = peer.ensure(text);
      final progress = <ModelDownloadProgress>[];
      Future<Object?>? chatTransfer;
      try {
        await started.future.timeout(const Duration(seconds: 5));
        chatTransfer = download(model, onDetail: progress.add);
        final entries = Directory(p.join(peer.directory, 'entries'));
        var appReferenceWritten = false;
        final timeout = Stopwatch()..start();
        while (!appReferenceWritten &&
            timeout.elapsed < const Duration(seconds: 5)) {
          final references = (await entries.list(recursive: true).toList())
              .whereType<File>()
              .where(
                (file) =>
                    p.basename(file.parent.path) == 'refs' &&
                    file.path.endsWith('.json'),
              );
          for (final ref in references) {
            if ((await ref.readAsString()).contains(chatAppId)) {
              appReferenceWritten = true;
              break;
            }
          }
          if (!appReferenceWritten) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
        }
        expect(appReferenceWritten, isTrue);
      } finally {
        gate.complete();
        await peerTransfer;
        expect(await chatTransfer, isNull);
      }
      expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
      expect(progress.length, greaterThan(1));
      expect(
        progress.every(
          (step) =>
              step.stage == ModelDownloadStage.multimodalProjector &&
              step.stageIndex == 1 &&
              step.stageCount == 1,
        ),
        isTrue,
      );
    },
  );

  test(
    'shared release reports a busy file after dropping the app reference',
    () async {
      final model = sharedPair();
      enableSharedCatalog(model);
      final store = await openStore();
      final pair = storeModel(model);
      final entry = await store.ensure(pair);
      await store.ensure(llama.LlamaModel(pair.source));
      final gate = Completer<void>();
      final started = Completer<void>();
      modelGetStarted = started;
      modelGetGate = gate.future;
      final fileManager = llama.DefaultModelDownloadManager(
        defaultCacheDirectory: p.join(store.directory, 'files'),
      );
      final refresh = fileManager.ensureModel(
        pair.source,
        options: llama.ModelLoadOptions(
          cachePolicy: llama.ModelCachePolicy.refresh,
        ),
      );
      try {
        await started.future.timeout(const Duration(seconds: 5));
        await expectLater(
          service.deleteModel(tempDir.path, model),
          throwsA(isA<llama.ModelCacheEntryInUseException>()),
        );
        expect(await store.entries(), isEmpty);
        expect(await File(entry.model.filePath).exists(), isTrue);
        expect(await File(entry.projector!.filePath).exists(), isFalse);
      } finally {
        gate.complete();
        await refresh;
      }
    },
  );

  for (final (peerHoldsFile, removeAllCopies) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    test(
      'release waits for a shared hash (peer: $peerHoldsFile, all: $removeAllCopies)',
      () async {
        final model = pinnedPair();
        enableSharedCatalog(model);
        expect(await download(model), isNull);
        final store = await openStore();
        final entry = (await store.entries()).single;
        final file = File(entry.model.filePath);
        final peer = peerHoldsFile ? await openStore('com.example.peer') : null;
        await peer?.ensure(storeModel(model));
        await file.setLastModified(DateTime.utc(2000));

        final hashStarted = Completer<void>();
        final finishHash = Completer<void>();
        final originalHash = core_hash.modelDownloadFileSha256;
        core_hash.modelDownloadFileSha256 = (input, {cancelToken}) async {
          if (p.equals(input.path, file.path) && !hashStarted.isCompleted) {
            hashStarted.complete();
            await finishHash.future;
          }
          return originalHash(input, cancelToken: cancelToken);
        };
        addTearDown(() => core_hash.modelDownloadFileSha256 = originalHash);

        final verification = (service as SharedPinnedModelVerifier)
            .verifySharedPinnedAssets(modelPath: file.path)
            .then<Object?>((_) => null, onError: (Object error) => error);
        Future<Object?>? release;
        try {
          await hashStarted.future.timeout(const Duration(seconds: 5));
          release = service
              .deleteModel(
                tempDir.path,
                model,
                removeAllCopies: removeAllCopies,
              )
              .then<Object?>((_) => null, onError: (Object error) => error);
          await Future.any<Object?>([
            release,
            Future<void>.delayed(const Duration(milliseconds: 200)),
          ]);
        } finally {
          finishHash.complete();
          await verification;
          await release;
        }

        final references = (await store.entries())
            .expand((entry) => entry.references)
            .map((reference) => reference.appId);
        if (peer == null) {
          expect(await release, isNull);
          expect(await file.exists(), isFalse);
          expect(await File(entry.projector!.filePath).exists(), isFalse);
          expect(await store.entries(), isEmpty);
        } else {
          expect(await verification, isNull);
          expect(await release, isNull);
          expect(await file.exists(), isTrue);
          expect(references, [peer.appId]);
        }
      },
    );
  }

  test('redownload waits for verification of its projector', () async {
    final model = pinnedPair();
    enableSharedCatalog(model);
    expect(await download(model), isNull);
    final pair = (await (await openStore()).entries()).single;
    final projector = File(pair.projector!.filePath);
    await projector.setLastModified(DateTime.utc(2000));
    final hashingProjector = Completer<void>();
    final hashingModel = Completer<void>();
    final finishHash = Completer<void>();
    final originalHash = core_hash.modelDownloadFileSha256;
    core_hash.modelDownloadFileSha256 = (input, {cancelToken}) async {
      if (p.equals(input.path, projector.path) &&
          !hashingProjector.isCompleted) {
        hashingProjector.complete();
        await finishHash.future;
      }
      if (p.equals(input.path, pair.model.filePath) &&
          !hashingModel.isCompleted) {
        hashingModel.complete();
      }
      return originalHash(input, cancelToken: cancelToken);
    };
    addTearDown(() => core_hash.modelDownloadFileSha256 = originalHash);

    final verification = (service as SharedPinnedModelVerifier)
        .verifySharedPinnedAssets(projectorPath: projector.path);
    Future<Object?>? redownload;
    try {
      await hashingProjector.future.timeout(const Duration(seconds: 5));
      redownload = download(model);
      await Future.any<void>([
        hashingModel.future,
        Future<void>.delayed(const Duration(milliseconds: 200)),
      ]);
      expect(hashingModel.isCompleted, isFalse);
    } finally {
      finishHash.complete();
      await verification;
      expect(await redownload, isNull);
    }
    expect(hashingModel.isCompleted, isTrue);
    expect(getRequestCountByPath, {'/model.gguf': 1, '/mmproj.gguf': 1});
  });

  test('an unusable shared store falls back for both files', () async {
    final model = sharedPair();
    final blocker = await File(getSharedDirectory()).create();
    enableSharedCatalog(model, directory: blocker.path);
    expect(await download(model), isNull);
    expect(await File(p.join(tempDir.path, model.filename)).exists(), isTrue);
    expect(
      await File(p.join(tempDir.path, model.mmprojFilename!)).exists(),
      isTrue,
    );
    final state = await service.getModelCacheState(model);
    expect(state.isReady, isTrue);
    expect(state.model.downloadsToSharedStore, isFalse);
    expect(state.multimodalProjector?.downloadsToSharedStore, isFalse);
  });

  Future<void> chmod(String mode, String path) async {
    final result = await Process.run('chmod', [mode, path]);
    expect(result.exitCode, 0, reason: result.stderr.toString());
  }

  test(
    'post-upgrade cleanup failure keeps the completed pair usable',
    () async {
      final model = sharedPair();
      enableSharedCatalog(model);
      final store = await openStore();
      final pair = storeModel(model);
      final text = await store.ensure(llama.LlamaModel(pair.source));
      final refs = p.join(store.directory, 'entries', text.id, 'refs');
      var denied = false;
      try {
        final error = await download(
          model,
          onDetail: (step) {
            if (step.stage != ModelDownloadStage.multimodalProjector ||
                denied) {
              return;
            }
            final result = Process.runSync('chmod', ['555', refs]);
            expect(result.exitCode, 0, reason: result.stderr.toString());
            denied = true;
          },
        );
        expect(denied, isTrue);
        expect(error, isNull);
        expect((await service.getModelCacheState(model)).isReady, isTrue);
        expect(await store.entries(), hasLength(2));
      } finally {
        if (denied) await chmod('755', refs);
      }
    },
    skip: Platform.isWindows,
  );

  test(
    'release attempts the text-only reference after the pair release fails',
    () async {
      final model = sharedPair();
      enableSharedCatalog(model);
      final store = await openStore();
      final pair = storeModel(model);
      final entry = await store.ensure(pair);
      final text = await store.ensure(llama.LlamaModel(pair.source));
      final refs = p.join(store.directory, 'entries', entry.id, 'refs');
      await chmod('555', refs);
      try {
        await expectLater(
          service.deleteModel(tempDir.path, model),
          throwsA(isA<FileSystemException>()),
        );
        expect((await store.entries()).single.id, entry.id);
        expect(
          await Directory(p.join(store.directory, 'entries', text.id)).exists(),
          isFalse,
        );
      } finally {
        await chmod('755', refs);
      }
    },
    skip: Platform.isWindows,
  );

  test(
    'shared directory permission refusal at open falls back locally',
    () async {
      final model = sharedPair();
      final parent = await Directory(
        p.join(tempDir.path, 'read-only'),
      ).create();
      enableSharedCatalog(model, directory: p.join(parent.path, 'store'));
      await chmod('555', parent.path);
      try {
        expect(await download(model), isNull);
        expect(
          await File(p.join(tempDir.path, model.filename)).exists(),
          isTrue,
        );
        expect(
          await File(p.join(tempDir.path, model.mmprojFilename!)).exists(),
          isTrue,
        );
      } finally {
        await chmod('755', parent.path);
      }
    },
    skip: Platform.isWindows,
  );

  test(
    'permission refusal after store open fails without duplicating files',
    () async {
      final model = sharedPair();
      enableSharedCatalog(model);
      final store = await openStore();
      expect(
        (await service.getModelCacheState(model)).model.downloadsToSharedStore,
        isTrue,
      );
      final files = p.join(store.directory, 'files');
      await chmod('555', files);
      try {
        final error = await download(model);
        expect(
          error,
          anyOf(isA<FileSystemException>(), isA<llama.LlamaModelException>()),
        );
        final refs = Directory(
          p.join(
            store.directory,
            'entries',
            ModelStore.entryIdFor(storeModel(model)),
            'refs',
          ),
        );
        expect(await refs.exists() ? await refs.list().toList() : [], isEmpty);
        expect(
          await File(p.join(tempDir.path, model.filename)).exists(),
          isFalse,
        );
        expect(getRequestCountByPath, isEmpty);
      } finally {
        await chmod('755', files);
      }
    },
    skip: Platform.isWindows,
  );

  test('unusable shared directory falls back to the existing cache', () async {
    final model = DownloadableModel(
      name: 'Test Model',
      description: 'Test',
      url: '$baseUrl/model.gguf',
      filename: 'model.gguf',
      sizeBytes: testDataSize,
    );
    final unusableDirectory = await File(
      p.join(tempDir.path, 'shared'),
    ).create();
    service = TestModelService(
      tempDir,
      sharedDirectory: () async => unusableDirectory.path,
      sharedCatalog: [model],
    );

    await service.downloadModel(
      model: model,
      modelsDir: tempDir.path,
      cancelToken: CancelToken(),
      onProgress: (_) {},
      onSuccess: (_) {},
      onError: (error) => fail('Fallback download failed: $error'),
    );

    final state = await service.getModelCacheState(model);
    expect(state.model.isAvailable, isTrue);
    expect(state.model.sharedPath, isNull);
    expect(state.model.referencingApps, isEmpty);
    expect(
      await File(p.join(tempDir.path, model.filename)).readAsBytes(),
      testData,
    );
  });

  test('transient server failure retries automatically', () async {
    transientModelFailuresRemaining = 1;
    service = TestModelService(
      tempDir,
      retryDelays: const <Duration>[Duration.zero],
    );
    final model = DownloadableModel(
      name: 'Retry Model',
      description: 'Test',
      url: '$baseUrl/model.gguf',
      filename: 'retry-model.gguf',
      sizeBytes: testDataSize,
    );

    await service.downloadModel(
      model: model,
      modelsDir: tempDir.path,
      cancelToken: CancelToken(),
      onProgress: (_) {},
      onSuccess: (_) {},
      onError: (error) => fail('Automatic retry failed: $error'),
    );

    expect(getRequestCountByPath['/model.gguf'], 2);
    expect(
      File(p.join(tempDir.path, model.filename)).readAsBytesSync(),
      testData,
    );
  });

  test('transient server failures stop after configured retries', () async {
    transientModelFailuresRemaining = 10;
    service = TestModelService(
      tempDir,
      retryDelays: const <Duration>[Duration.zero, Duration.zero],
    );
    final model = DownloadableModel(
      name: 'Retry Exhaustion Model',
      description: 'Test',
      url: '$baseUrl/model.gguf',
      filename: 'retry-exhaustion-model.gguf',
      sizeBytes: testDataSize,
    );
    Object? failure;

    await service.downloadModel(
      model: model,
      modelsDir: tempDir.path,
      cancelToken: CancelToken(),
      onProgress: (_) {},
      onSuccess: (_) => fail('Exhausted retry unexpectedly completed.'),
      onError: (error) => failure = error,
    );

    expect(failure, isA<DioException>());
    expect((failure! as DioException).response?.statusCode, 503);
    expect(getRequestCountByPath['/model.gguf'], 3);
    expect(File(p.join(tempDir.path, model.filename)).existsSync(), isFalse);
  });

  test(
    'unknown-size chunked response completes without false truncation',
    () async {
      chunkedModelResponsesRemaining = 1;
      final model = DownloadableModel(
        name: 'Unknown Size Model',
        description: 'Test',
        url: '$baseUrl/model.gguf',
        filename: 'unknown-size-model.gguf',
        sizeBytes: 0,
      );

      await service.downloadModel(
        model: model,
        modelsDir: tempDir.path,
        cancelToken: CancelToken(),
        onProgress: (_) {},
        onSuccess: (_) {},
        onError: (error) => fail('Chunked download failed: $error'),
      );

      expect(getRequestCountByPath['/model.gguf'], 1);
      expect(
        File(p.join(tempDir.path, model.filename)).readAsBytesSync(),
        testData,
      );
    },
  );

  test('cancellation interrupts transient retry backoff', () async {
    transientModelFailuresRemaining = 10;
    service = TestModelService(
      tempDir,
      retryDelays: const <Duration>[Duration(seconds: 30)],
    );
    final model = DownloadableModel(
      name: 'Cancelled Retry Model',
      description: 'Test',
      url: '$baseUrl/model.gguf',
      filename: 'cancelled-retry-model.gguf',
      sizeBytes: testDataSize,
    );
    final cancelToken = CancelToken();
    Object? failure;

    final download = service.downloadModel(
      model: model,
      modelsDir: tempDir.path,
      cancelToken: cancelToken,
      onProgress: (_) {},
      onSuccess: (_) => fail('Cancelled retry unexpectedly completed.'),
      onError: (error) => failure = error,
    );
    while ((getRequestCountByPath['/model.gguf'] ?? 0) == 0) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    cancelToken.cancel('test cancellation');
    await download.timeout(const Duration(seconds: 1));

    expect(failure, isA<DioException>());
    expect((failure! as DioException).type, DioExceptionType.cancel);
    expect(getRequestCountByPath['/model.gguf'], 1);
  });

  test(
    'truncated stream keeps its partial and resumes automatically',
    () async {
      truncatedModelResponsesRemaining = 1;
      service = TestModelService(
        tempDir,
        retryDelays: const <Duration>[Duration.zero],
      );
      final model = DownloadableModel(
        name: 'Truncated Model',
        description: 'Test',
        url: '$baseUrl/model.gguf',
        filename: 'truncated-model.gguf',
        sizeBytes: testDataSize,
      );

      await service.downloadModel(
        model: model,
        modelsDir: tempDir.path,
        cancelToken: CancelToken(),
        onProgress: (_) {},
        onSuccess: (_) {},
        onError: (error) => fail('Truncated-stream retry failed: $error'),
      );

      expect(getRequestCountByPath['/model.gguf'], 2);
      expect(modelRangeHeaders.first, isNull);
      expect(modelRangeHeaders.last, startsWith('bytes='));
      expect(modelIfRangeHeaders.last, stableEtag);
      expect(
        File(p.join(tempDir.path, model.filename)).readAsBytesSync(),
        testData,
      );
      expect(
        File(p.join(tempDir.path, '${model.filename}.download')).existsSync(),
        isFalse,
      );
    },
  );

  test('verified remote download enforces the catalog SHA-256', () async {
    final model = DownloadableModel.fromSources(
      name: 'Verified model',
      description: 'Test',
      modelSource: RemoteModelAssetSource(
        url: '$baseUrl/model.gguf',
        filename: 'verified-model.gguf',
        sizeBytes: testDataSize,
        sha256: sha256.convert(testData).toString(),
      ),
      sizeBytes: testDataSize,
    );

    Object? failure;
    await service.downloadModel(
      model: model,
      modelsDir: tempDir.path,
      cancelToken: CancelToken(),
      onProgress: (_) {},
      onSuccess: (_) {},
      onError: (error) => failure = error,
    );

    expect(failure, isNull);
    expect((await service.getModelCacheState(model)).isReady, isTrue);
  });

  test(
    'managed tokenizer asset reuses verified download infrastructure',
    () async {
      final ioService = TestModelService(tempDir);
      final source = RemoteModelAssetSource(
        url: '$baseUrl/mmproj.gguf',
        filename: 'tokenizer.json',
        sizeBytes: mmprojDataSize,
        sha256: sha256.convert(mmprojData).toString(),
      );
      final progress = <int>[];
      var verificationStarted = false;

      await ioService.downloadManagedAsset(
        modelsDir: tempDir.path,
        source: source,
        role: ModelAssetRole.tokenizer,
        cancelToken: CancelToken(),
        onProgress: (downloadedBytes, _, _) => progress.add(downloadedBytes),
        onVerifying: () => verificationStarted = true,
      );

      expect(progress, isNotEmpty);
      expect(progress.last, mmprojDataSize);
      expect(verificationStarted, isTrue);
      expect(
        await ioService.isManagedAssetAvailable(
          tempDir.path,
          source,
          role: ModelAssetRole.tokenizer,
        ),
        isTrue,
      );
      expect(
        File(
          ioService.resolveManagedAssetPath(tempDir.path, source),
        ).readAsBytesSync(),
        mmprojData,
      );
    },
  );

  test('cancellation interrupts integrity verification', () async {
    // Keep bulk-transfer throughput out of the verification-start deadline.
    testData = List.generate(64 * 1024, (i) => i % 256);
    final verificationStarted = Completer<void>();
    service = TestModelService(
      tempDir,
      fileSha256: (file, cancelToken) async {
        if (!verificationStarted.isCompleted) {
          verificationStarted.complete();
        }
        await cancelToken!.whenCancel;
        return sha256.convert(await file.readAsBytes()).toString();
      },
    );
    final model = DownloadableModel.fromSources(
      name: 'Cancelled Verification Model',
      description: 'Test',
      modelSource: RemoteModelAssetSource(
        url: '$baseUrl/model.gguf',
        filename: 'cancelled-verification-model.gguf',
        sizeBytes: testData.length,
        sha256: sha256.convert(testData).toString(),
      ),
      sizeBytes: testData.length,
    );
    final cancelToken = CancelToken();
    Object? failure;

    final download = service.downloadModel(
      model: model,
      modelsDir: tempDir.path,
      cancelToken: cancelToken,
      onProgress: (_) {},
      onSuccess: (_) => fail('Cancelled verification unexpectedly completed.'),
      onError: (error) => failure = error,
    );
    addTearDown(() async {
      cancelToken.cancel('test cleanup');
      await download.timeout(const Duration(seconds: 1));
    });
    await verificationStarted.future.timeout(const Duration(seconds: 2));
    cancelToken.cancel('test verification cancellation');
    await download.timeout(const Duration(seconds: 1));

    expect(failure, isA<DioException>());
    expect((failure! as DioException).type, DioExceptionType.cancel);
    expect(
      File(p.join(tempDir.path, model.filename)).readAsBytesSync(),
      testData,
    );

    final resumedService = TestModelService(tempDir);
    await resumedService.downloadModel(
      model: model,
      modelsDir: tempDir.path,
      cancelToken: CancelToken(),
      onProgress: (_) {},
      onSuccess: (_) {},
      onError: (error) => fail('Verification resume failed: $error'),
    );
    expect(getRequestCountByPath['/model.gguf'], 1);
  });

  test(
    'persisted integrity stamp avoids rehashing unchanged catalog assets',
    () async {
      final source = RemoteModelAssetSource(
        url: '$baseUrl/model.gguf?revision=one',
        filename: 'persisted-verification.gguf',
        sizeBytes: testDataSize,
        sha256: sha256.convert(testData).toString(),
      );
      final model = DownloadableModel.fromSources(
        name: 'Persisted verification',
        description: 'Test',
        modelSource: source,
        sizeBytes: testDataSize,
      );
      final file = File(p.join(tempDir.path, source.filename));
      await file.writeAsBytes(testData);

      var digestCalls = 0;
      Future<String> countDigest(File input, CancelToken? cancelToken) async {
        digestCalls += 1;
        return (await sha256.bind(input.openRead()).first).toString();
      }

      final first = TestModelService(tempDir, fileSha256: countDigest);
      expect((await first.getModelCacheState(model)).isReady, isTrue);
      expect(digestCalls, 1);

      final restarted = TestModelService(tempDir, fileSha256: countDigest);
      expect((await restarted.getModelCacheState(model)).isReady, isTrue);
      expect(digestCalls, 1);

      final revisedSource = RemoteModelAssetSource(
        url: '$baseUrl/model.gguf?revision=two',
        filename: source.filename,
        sizeBytes: source.sizeBytes,
        sha256: source.sha256,
      );
      final revisedModel = DownloadableModel.fromSources(
        name: model.name,
        description: model.description,
        modelSource: revisedSource,
        sizeBytes: model.sizeBytes,
      );
      final revisedService = TestModelService(tempDir, fileSha256: countDigest);
      expect(
        (await revisedService.getModelCacheState(revisedModel)).isReady,
        isTrue,
      );
      expect(digestCalls, 2);

      final corrupted = List<int>.from(testData)..[0] ^= 0xff;
      await file.writeAsBytes(corrupted);
      await file.setLastModified(
        DateTime.now().add(const Duration(seconds: 2)),
      );
      final changedService = TestModelService(tempDir, fileSha256: countDigest);
      expect(
        (await changedService.getModelCacheState(revisedModel)).isReady,
        isFalse,
      );
      expect(digestCalls, 3);
    },
  );

  test('failed catalog checksum discards the downloaded asset', () async {
    final model = DownloadableModel.fromSources(
      name: 'Invalid verified model',
      description: 'Test',
      modelSource: RemoteModelAssetSource(
        url: '$baseUrl/model.gguf',
        filename: 'invalid-verified-model.gguf',
        sizeBytes: testDataSize,
        sha256: List<String>.filled(64, '0').join(),
      ),
      sizeBytes: testDataSize,
    );

    Object? failure;
    await service.downloadModel(
      model: model,
      modelsDir: tempDir.path,
      cancelToken: CancelToken(),
      onProgress: (_) {},
      onSuccess: (_) {},
      onError: (error) => failure = error,
    );

    expect(failure, isA<StateError>());
    expect(
      File(p.join(tempDir.path, 'invalid-verified-model.gguf')).existsSync(),
      isFalse,
    );
  });

  test('Multimodal download reports staged combined progress', () async {
    final model = DownloadableModel(
      name: 'Test VLM',
      description: 'Test',
      url: '$baseUrl/model.gguf',
      filename: 'vlm-model.gguf',
      mmprojUrl: '$baseUrl/mmproj.gguf',
      mmprojFilename: 'vlm-mmproj.gguf',
      sizeBytes: testDataSize + mmprojDataSize,
      supportsVision: true,
    );

    final updates = <ModelDownloadProgress>[];

    await service.downloadModel(
      model: model,
      modelsDir: tempDir.path,
      cancelToken: CancelToken(),
      onProgress: (_) {},
      onProgressDetail: updates.add,
      onSuccess: (_) {},
      onError: (e) => fail('Download failed: $e'),
    );

    final modelFile = File(p.join(tempDir.path, 'vlm-model.gguf'));
    final mmprojFile = File(p.join(tempDir.path, 'vlm-mmproj.gguf'));
    expect(modelFile.existsSync(), isTrue);
    expect(mmprojFile.existsSync(), isTrue);
    expect(modelFile.lengthSync(), testDataSize);
    expect(mmprojFile.lengthSync(), mmprojDataSize);

    expect(updates, isNotEmpty);
    expect(updates.any((u) => u.stage == ModelDownloadStage.model), isTrue);
    expect(
      updates.any((u) => u.stage == ModelDownloadStage.multimodalProjector),
      isTrue,
    );
    expect(updates.last.stageCount, 2);
    expect(updates.last.overallProgress, closeTo(1.0, 0.0001));
  });

  test(
    'Multimodal download skips cached model when mmproj is missing',
    () async {
      final model = DownloadableModel(
        name: 'Partially cached VLM',
        description: 'Test',
        url: '$baseUrl/model.gguf',
        filename: 'cached-vlm-model.gguf',
        mmprojUrl: '$baseUrl/mmproj.gguf',
        mmprojFilename: 'cached-vlm-mmproj.gguf',
        sizeBytes: testDataSize + mmprojDataSize,
        supportsVision: true,
      );
      await File(p.join(tempDir.path, model.filename)).writeAsBytes(testData);

      final before = await service.getModelCacheState(model);
      expect(before.model.isAvailable, isTrue);
      expect(before.multimodalProjector?.isAvailable, isFalse);
      expect(before.hasPartialAssets, isTrue);

      final updates = <ModelDownloadProgress>[];

      await service.downloadModel(
        model: model,
        modelsDir: tempDir.path,
        cancelToken: CancelToken(),
        onProgress: (_) {},
        onProgressDetail: updates.add,
        onSuccess: (_) {},
        onError: (e) => fail('Download failed: $e'),
      );

      expect(getRequestCountByPath['/model.gguf'] ?? 0, 0);
      expect(getRequestCountByPath['/mmproj.gguf'] ?? 0, 1);
      expect(
        updates.where((u) => u.stage == ModelDownloadStage.model),
        isEmpty,
      );
      expect(
        updates.every(
          (u) =>
              u.stage == ModelDownloadStage.multimodalProjector &&
              u.stageIndex == 1 &&
              u.stageCount == 1,
        ),
        isTrue,
      );

      final after = await service.getModelCacheState(model);
      expect(after.isReady, isTrue);
      expect(
        await service.getDownloadedModels([model]),
        contains(model.filename),
      );
    },
  );

  test(
    'Local model with remote mmproj reports a single projector stage',
    () async {
      final localModel = File(p.join(tempDir.path, 'local-model.gguf'));
      await localModel.writeAsBytes(testData);
      final model = DownloadableModel.fromSources(
        name: 'Local model remote projector',
        description: 'Test',
        modelSource: LocalModelAssetSource(localModel.path),
        multimodalProjectorSource: RemoteModelAssetSource(
          url: '$baseUrl/mmproj.gguf',
          filename: 'remote-mmproj.gguf',
          sizeBytes: mmprojDataSize,
        ),
        supportsVision: true,
      );

      final updates = <ModelDownloadProgress>[];

      await service.downloadModel(
        model: model,
        modelsDir: tempDir.path,
        cancelToken: CancelToken(),
        onProgress: (_) {},
        onProgressDetail: updates.add,
        onSuccess: (_) {},
        onError: (e) => fail('Download failed: $e'),
      );

      expect(
        updates.where((u) => u.stage == ModelDownloadStage.model),
        isEmpty,
      );
      final projectorUpdates = updates
          .where((u) => u.stage == ModelDownloadStage.multimodalProjector)
          .toList();
      expect(projectorUpdates, isNotEmpty);
      expect(projectorUpdates.every((u) => u.stageIndex == 1), isTrue);
      expect(projectorUpdates.every((u) => u.stageCount == 1), isTrue);
      expect(updates.last.overallProgress, closeTo(1.0, 0.0001));
    },
  );

  test('Resume functionality works', () async {
    final model = DownloadableModel(
      name: 'Test Model',
      description: 'Test',
      url: '$baseUrl/model.gguf',
      filename: 'model.gguf',
      sizeBytes: testDataSize, // 5MB
    );

    // 1. Start download but cancel it halfway
    // We simulate this by throwing an error inside onProgress or interrupting
    // Since we can't easily interrupt the Future from outside without cancellation token support (which we didn't implement fully exposed),
    // we will rely on a trick: we will close the server or similar? No, ModelService catches errors.
    // Actually, we can hack the service to accept a cancellation token or just rely on the fact that if we throw in onProgress, it might propagate?
    // Wait, onProgress is a callback. If we throw there, `_downloadFileParallel` calls `onProgress`. It might not catch it if it's sync.
    // Let's modify ModelService to panic in onProgress if we want to simulate crash.

    bool simulatedCrash = false;
    try {
      await service.downloadModel(
        model: model,
        modelsDir: tempDir.path,
        cancelToken: CancelToken(),
        onProgress: (val) {
          if (val > 0.3 && !simulatedCrash) {
            simulatedCrash = true;
            throw Exception("Simulated Crash");
          }
        },
        onSuccess: (_) {},
        onError: (e) {
          // Expected to fail here
        },
      );
    } catch (_) {}

    // Verify partial state uses the temp file.
    final file = File(p.join(tempDir.path, 'model.gguf'));
    final tempFile = File(p.join(tempDir.path, 'model.gguf.download'));
    final provenanceFile = File(
      p.join(tempDir.path, 'model.gguf.download.source.json'),
    );

    expect(tempFile.existsSync(), isTrue);
    expect(tempFile.lengthSync(), greaterThan(0));
    expect(provenanceFile.existsSync(), isTrue);
    expect(simulatedCrash, isTrue);

    // 2. Resume download
    await service.downloadModel(
      model: model,
      modelsDir: tempDir.path,
      cancelToken: CancelToken(),
      onProgress: (p) {},
      onSuccess: (path) {},
      onError: (e) => fail('Resume failed: $e'),
    );

    // Verify final state
    expect(file.existsSync(), isTrue);
    expect(file.lengthSync(), testDataSize);
    expect(file.readAsBytesSync(), testData);
    expect(tempFile.existsSync(), isFalse); // Should be cleaned up
    expect(provenanceFile.existsSync(), isFalse);
    expect(modelRangeHeaders.whereType<String>(), isNotEmpty);
    expect(modelIfRangeHeaders.whereType<String>(), contains(stableEtag));
  });

  test('resume rejects a partial created for a different source', () async {
    final oldModel = DownloadableModel(
      name: 'Old source',
      description: 'Test',
      url: '$baseUrl/model.gguf?revision=old',
      filename: 'revision-bound.gguf',
      sizeBytes: testDataSize,
    );

    var simulatedCrash = false;
    await service.downloadModel(
      model: oldModel,
      modelsDir: tempDir.path,
      cancelToken: CancelToken(),
      onProgress: (progress) {
        if (progress > 0.3 && !simulatedCrash) {
          simulatedCrash = true;
          throw Exception('Simulated crash');
        }
      },
      onSuccess: (_) {},
      onError: (_) {},
    );

    final tempFile = File(p.join(tempDir.path, 'revision-bound.gguf.download'));
    final provenanceFile = File(
      p.join(tempDir.path, 'revision-bound.gguf.download.source.json'),
    );
    expect(simulatedCrash, isTrue);
    expect(tempFile.existsSync(), isTrue);
    expect(provenanceFile.existsSync(), isTrue);

    final newModel = DownloadableModel(
      name: 'New source',
      description: 'Test',
      url: '$baseUrl/model.gguf?revision=new',
      filename: oldModel.filename,
      sizeBytes: testDataSize,
    );
    await service.downloadModel(
      model: newModel,
      modelsDir: tempDir.path,
      cancelToken: CancelToken(),
      onProgress: (_) {},
      onSuccess: (_) {},
      onError: (error) => fail('Fresh download failed: $error'),
    );

    expect(modelRangeHeaders.last, isNull);
    expect(
      File(p.join(tempDir.path, newModel.filename)).readAsBytesSync(),
      testData,
    );
    expect(tempFile.existsSync(), isFalse);
    expect(provenanceFile.existsSync(), isFalse);
  });

  test(
    'same URL changed ETag restarts instead of mixing representations',
    () async {
      final mutableData = List<int>.generate(64 * 1024, (i) => i % 251);
      final replacementData = List<int>.generate(
        mutableData.length,
        (i) => (i * 17) % 251,
      );
      var currentData = mutableData;
      var currentEtag = '"mutable-v1"';
      final rangeHeaders = <String?>[];
      final ifRangeHeaders = <String?>[];
      final mutableServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => mutableServer.close(force: true));
      mutableServer.listen((request) async {
        final range = request.headers.value(HttpHeaders.rangeHeader);
        final ifRange = request.headers.value('if-range');
        rangeHeaders.add(range);
        ifRangeHeaders.add(ifRange);
        request.response.headers.set(HttpHeaders.etagHeader, currentEtag);

        var start = 0;
        final validatorMatches = ifRange == null || ifRange == currentEtag;
        if (range != null && validatorMatches) {
          start = int.parse(
            RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!,
          );
          request.response.statusCode = HttpStatus.partialContent;
          request.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-${currentData.length - 1}/${currentData.length}',
          );
        } else {
          request.response.statusCode = HttpStatus.ok;
        }
        request.response.headers.contentLength = currentData.length - start;
        await request.response.addStream(
          Stream<List<int>>.fromIterable([currentData.sublist(start)]),
        );
        await request.response.close();
      });
      final mutableUrl =
          'http://${mutableServer.address.address}:${mutableServer.port}/model.gguf';
      final model = DownloadableModel(
        name: 'Mutable model',
        description: 'Test',
        url: mutableUrl,
        filename: 'same-url-changed-etag.gguf',
        sizeBytes: mutableData.length,
      );

      var crashed = false;
      await service.downloadModel(
        model: model,
        modelsDir: tempDir.path,
        cancelToken: CancelToken(),
        onProgress: (progress) {
          if (progress > 0.25 && !crashed) {
            crashed = true;
            throw Exception('Simulated crash');
          }
        },
        onSuccess: (_) {},
        onError: (_) {},
      );
      expect(crashed, isTrue);

      currentData = replacementData;
      currentEtag = '"mutable-v2"';
      await service.downloadModel(
        model: model,
        modelsDir: tempDir.path,
        cancelToken: CancelToken(),
        onProgress: (_) {},
        onSuccess: (_) {},
        onError: (error) => fail('Replacement download failed: $error'),
      );

      expect(rangeHeaders.whereType<String>(), isNotEmpty);
      expect(ifRangeHeaders.whereType<String>(), contains('"mutable-v1"'));
      expect(
        File(p.join(tempDir.path, model.filename)).readAsBytesSync(),
        replacementData,
      );
    },
  );

  test(
    'mutable source without validator restarts without a Range request',
    () async {
      final unsafeData = List<int>.generate(32 * 1024, (i) => i % 239);
      final rangeHeaders = <String?>[];
      final unsafeServer = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => unsafeServer.close(force: true));
      unsafeServer.listen((request) async {
        rangeHeaders.add(request.headers.value(HttpHeaders.rangeHeader));
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentLength = unsafeData.length;
        await request.response.addStream(
          Stream<List<int>>.fromIterable([unsafeData]),
        );
        await request.response.close();
      });
      final unsafeUrl =
          'http://${unsafeServer.address.address}:${unsafeServer.port}/model.gguf';
      final model = DownloadableModel(
        name: 'Unsafe mutable model',
        description: 'Test',
        url: unsafeUrl,
        filename: 'unsafe-mutable.gguf',
        sizeBytes: unsafeData.length,
      );

      var crashed = false;
      await service.downloadModel(
        model: model,
        modelsDir: tempDir.path,
        cancelToken: CancelToken(),
        onProgress: (progress) {
          if (progress > 0.25 && !crashed) {
            crashed = true;
            throw Exception('Simulated crash');
          }
        },
        onSuccess: (_) {},
        onError: (_) {},
      );
      await service.downloadModel(
        model: model,
        modelsDir: tempDir.path,
        cancelToken: CancelToken(),
        onProgress: (_) {},
        onSuccess: (_) {},
        onError: (error) => fail('Restart failed: $error'),
      );

      expect(rangeHeaders.whereType<String>(), isEmpty);
      expect(
        File(p.join(tempDir.path, model.filename)).readAsBytesSync(),
        unsafeData,
      );
    },
  );

  test('unsafe 416 never promotes an arbitrary partial', () async {
    final fullData = List<int>.generate(16 * 1024, (i) => i % 227);
    var requestCount = 0;
    final rangeHeaders = <String?>[];
    final rangeServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => rangeServer.close(force: true));
    rangeServer.listen((request) async {
      requestCount += 1;
      final range = request.headers.value(HttpHeaders.rangeHeader);
      rangeHeaders.add(range);
      if (range != null && requestCount == 1) {
        request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */${fullData.length}',
        );
        await request.response.close();
        return;
      }
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.contentLength = fullData.length;
      await request.response.addStream(
        Stream<List<int>>.fromIterable([fullData]),
      );
      await request.response.close();
    });
    final revision = List<String>.filled(40, 'a').join();
    final rangeUrl =
        'http://${rangeServer.address.address}:${rangeServer.port}/resolve/$revision/model.gguf';
    final model = DownloadableModel(
      name: 'Unsafe 416 model',
      description: 'Test',
      url: rangeUrl,
      filename: 'unsafe-416.gguf',
      sizeBytes: fullData.length,
    );
    final partial = File(p.join(tempDir.path, '${model.filename}.download'));
    await partial.writeAsBytes(List<int>.filled(fullData.length, 0x7f));
    final source = model.modelSource as RemoteModelAssetSource;
    await File(
      p.join(tempDir.path, '${model.filename}.download.source.json'),
    ).writeAsString(
      jsonEncode({
        'version': 2,
        'sourceCacheKey': source.cacheKey,
        'expectedSha256': null,
        'expectedSizeBytes': fullData.length,
        'validator': null,
        'totalBytes': fullData.length,
      }),
    );

    await service.downloadModel(
      model: model,
      modelsDir: tempDir.path,
      cancelToken: CancelToken(),
      onProgress: (_) {},
      onSuccess: (_) {},
      onError: (error) => fail('416 recovery failed: $error'),
    );

    expect(rangeHeaders.first, isNotNull);
    expect(rangeHeaders.last, isNull);
    expect(
      File(p.join(tempDir.path, model.filename)).readAsBytesSync(),
      fullData,
    );
  });

  test('Remote model can depend on local mmproj availability', () async {
    final localMmproj = File(p.join(tempDir.path, 'local-mmproj.gguf'));
    final model = DownloadableModel.fromSources(
      name: 'Mixed Source VLM',
      description: 'Test',
      modelSource: RemoteModelAssetSource(
        url: '$baseUrl/model.gguf',
        filename: 'mixed-model.gguf',
        sizeBytes: testDataSize,
      ),
      multimodalProjectorSource: LocalModelAssetSource(localMmproj.path),
      sizeBytes: testDataSize,
      supportsVision: true,
    );

    await File(p.join(tempDir.path, 'mixed-model.gguf')).writeAsBytes(testData);

    var downloaded = await service.getDownloadedModels([model]);
    expect(downloaded, isNot(contains(model.filename)));

    await localMmproj.writeAsBytes(mmprojData);
    downloaded = await service.getDownloadedModels([model]);
    expect(downloaded, contains(model.filename));

    await service.deleteModel(tempDir.path, model);
    expect(
      File(p.join(tempDir.path, 'mixed-model.gguf')).existsSync(),
      isFalse,
    );
    expect(localMmproj.existsSync(), isTrue);
  });

  test('Incomplete download is not marked as downloaded', () async {
    final model = DownloadableModel(
      name: 'Existing Model',
      description: 'Test',
      url: '$baseUrl/model.gguf',
      filename: 'existing.gguf',
      sizeBytes: testDataSize,
    );

    // Create fake complete file with legacy/incomplete markers.
    final file = File(p.join(tempDir.path, 'existing.gguf'));
    final meta = File(p.join(tempDir.path, 'existing.gguf.meta'));
    final tempFile = File(p.join(tempDir.path, 'existing.gguf.download'));
    await file.create();
    await file.writeAsBytes(testData); // Full size
    await meta.create(); // Legacy partial marker
    await tempFile.writeAsBytes(
      testData.sublist(0, 1024),
    ); // Active partial marker

    var downloaded = await service.getDownloadedModels([model]);
    expect(downloaded, isNot(contains(model.filename)));

    // An unbound legacy partial is discarded rather than resumed.
    expect(tempFile.existsSync(), isFalse);
    await meta.delete();
    downloaded = await service.getDownloadedModels([model]);
    expect(downloaded, contains(model.filename));
  });
}

final class _WrongDigestOverrides extends IOOverrides {
  _WrongDigestOverrides(this.cacheDir);

  final String cacheDir;

  @override
  File createFile(String path) {
    final file = super.createFile(path);
    final name = p.basename(path);
    return p.equals(p.dirname(path), cacheDir) &&
            name.startsWith('metadata.json.') &&
            name.endsWith('.tmp')
        ? _WrongDigestFile(file)
        : file;
  }
}

class _WrongDigestFile implements File {
  _WrongDigestFile(this.file);

  final File file;

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) {
    final metadata = jsonDecode(contents) as Map<String, dynamic>;
    metadata['sha256'] = '0' * 64;
    return file.writeAsString(
      jsonEncode(metadata),
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
  }

  @override
  Future<File> rename(String newPath) => file.rename(newPath);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class TestModelService extends ModelServiceIO {
  final Directory testDir;
  final Future<void> Function(String?, String?)? afterVerification;
  TestModelService(
    this.testDir, {
    super.fileSha256,
    super.retryDelays,
    super.sharedDirectory,
    super.sharedIntegrityDirectory,
    super.applicationCacheDirectory,
    super.sharedCatalog,
    super.hfToken,
    this.afterVerification,
  });

  @override
  Future<String?> verifySharedPinnedAssets({
    String? modelPath,
    String? projectorPath,
    CancelToken? cancelToken,
  }) async {
    final cacheDir = await super.verifySharedPinnedAssets(
      modelPath: modelPath,
      projectorPath: projectorPath,
      cancelToken: cancelToken,
    );
    await afterVerification?.call(modelPath, projectorPath);
    return cacheDir;
  }

  @override
  Future<String> getModelsDirectory() async {
    return testDir.path;
  }
}
