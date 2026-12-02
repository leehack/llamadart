import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'studio_test_fakes.dart';

const int _assetBytes = 2 * 1024 * 1024;
const String _e2bId = 'gemma-4-e2b-it-q4-k-s';
const String _e4bId = 'gemma-4-e4b-it-q4-k-s';

void main() {
  late Directory root;
  late LocalModelScanner scanner;
  final e2b = CuratedModelCatalog.byId(_e2bId)!;
  final e4b = CuratedModelCatalog.byId(_e4bId)!;

  Future<String> cache(
    String repoId,
    String filename, {
    String revision = 'main',
  }) async {
    final manager = DefaultModelDownloadManager.appPrivate(
      cacheDirectory: root.path,
    );
    final source = ModelSource.url(
      Uri.parse(
        'https://huggingface.co/$repoId/resolve/$revision/$filename?download=true',
      ),
    );
    final file = await _writeCacheFile(root, source);
    await manager.ensureModel(
      source,
      options: ModelLoadOptions(cachePolicy: ModelCachePolicy.cacheOnly),
    );
    return file.path;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('studio_downloader_layout_');
    scanner = LocalModelScanner(defaultRoots: <String>[root.path]);
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  test(
    'pairs generic projectors only within their repository and revision',
    () async {
      final alpha = await cache('example/alpha', 'Alpha-Q4_K_M.gguf');
      final alphaProjector = await cache('example/alpha', 'mmproj-F16.gguf');
      final beta = await cache('example/beta', 'Beta-Q4_K_M.gguf');
      final betaProjector = await cache('example/beta', 'mmproj-F16.gguf');
      final weightsOnly = await cache(
        'example/weights-only',
        'Third-Q4_K_M.gguf',
      );
      final pinned = await cache(
        'example/alpha',
        'Pinned-Q4_K_M.gguf',
        revision: 'v1',
      );

      final result = await scanner.scan();
      final models = {
        for (final model in result.standaloneModels) model.sourceUri: model,
      };
      expect(models.keys, unorderedEquals([alpha, beta, weightsOnly, pinned]));
      expect(models[alpha]!.projectorCompanion?.sourceUri, alphaProjector);
      expect(models[beta]!.projectorCompanion?.sourceUri, betaProjector);
      expect(models[alpha]!.supportsVision, isTrue);
      expect(models[beta]!.supportsVision, isTrue);
      expect(models[weightsOnly]!.projectorCompanion, isNull);
      expect(models[pinned]!.projectorCompanion, isNull);
      expect(models[weightsOnly]!.supportsVision, isFalse);
      expect(models[pinned]!.supportsVision, isFalse);
    },
  );

  for (final (otherRepo, otherRevision) in [
    ('b/Foo-VL', 'main'),
    ('a/Foo-VL', 'v1'),
  ]) {
    test('prefers the named projector from its own source over '
        '$otherRepo@$otherRevision', () async {
      const filename = 'mmproj-Foo-VL-7B-f16.gguf';
      final weights = await cache('a/Foo-VL', 'Foo-VL-7B-Q4_K_M.gguf');
      final ownProjector = await cache('a/Foo-VL', filename);
      final otherProjector = await cache(
        otherRepo,
        filename,
        revision: otherRevision,
      );
      final handle = await File(otherProjector).open(mode: FileMode.append);
      try {
        await handle.truncate(_assetBytes + 1);
      } finally {
        await handle.close();
      }

      final model = (await scanner.scan()).standaloneModels.single;
      expect(model.sourceUri, weights);
      expect(model.projectorCompanion?.sourceUri, ownProjector);
    });
  }

  test('keeps the scan-wide name match ahead of a generic projector', () async {
    await cache('a/Foo-VL', 'Foo-VL-7B-Q4_K_M.gguf');
    await cache('a/Foo-VL', 'mmproj-F16.gguf');
    final named = await cache('b/Foo-VL', 'mmproj-Foo-VL-7B-f16.gguf');

    final model = (await scanner.scan()).standaloneModels.single;
    expect(model.projectorCompanion?.sourceUri, named);
  });

  for (final (description, projectorRepo, revision) in [
    ('another repository', 'b/Foo-VL', 'main'),
    ('another revision', 'a/Foo-VL', 'v1'),
  ]) {
    test('keeps a family-named projector from $description', () async {
      final weights = await cache('a/Foo-VL', 'Foo-VL-7B-Q4_K_M.gguf');
      final projector = await cache(
        projectorRepo,
        'mmproj-Foo-VL-7B-f16.gguf',
        revision: revision,
      );

      final model = (await scanner.scan()).standaloneModels.single;
      expect(model.sourceUri, weights);
      expect(model.projectorCompanion?.sourceUri, projector);
    });
  }

  test('orders scan-wide projector matches deterministically', () async {
    await cache('a/Foo-VL', 'Foo-VL-7B-Q4_K_M.gguf');
    final earlier = Directory(p.join(root.path, 'a'));
    final later = Directory(p.join(root.path, 'z'));
    await earlier.create();
    await later.create();

    final older = DateTime.utc(2024, 1, 1);
    final newer = DateTime.utc(2024, 1, 2);
    final first = File(p.join(earlier.path, 'mmproj-Foo-VL-7B-f16.gguf'));
    final second = File(p.join(later.path, 'MMPROJ-FOO-VL-7B-F16.GGUF'));

    Future<void> writeProjector(File file, int size, DateTime modified) async {
      final handle = await file.open(mode: FileMode.write);
      try {
        await handle.truncate(size);
      } finally {
        await handle.close();
      }
      await file.setLastModified(modified);
    }

    Future<String?> selectedProjector() async {
      final result = await scanner.scan(
        extraDirectories: <String>[later.path, earlier.path, root.path],
      );
      return result.standaloneModels.single.projectorCompanion?.sourceUri;
    }

    scanner = LocalModelScanner();
    await writeProjector(second, _assetBytes, newer);
    await writeProjector(first, _assetBytes + 1, older);
    expect(await selectedProjector(), first.path, reason: 'larger file');

    await writeProjector(first, _assetBytes, older);
    expect(await selectedProjector(), second.path, reason: 'newer file');

    await second.setLastModified(older);
    expect(await selectedProjector(), first.path, reason: 'earlier path');

    final otherName = File(p.join(later.path, 'MMPROJ-FOO-VL-7B-Q8_0.GGUF'));
    await writeProjector(otherName, _assetBytes + 1, newer);
    expect(await selectedProjector(), first.path, reason: 'earlier filename');
  });

  for (final model in CuratedModelCatalog.models) {
    final primary = model.primarySource(isWeb: false);
    if (!primary.isRemote) continue;

    test('claims ${model.id} in the download manager layout', () async {
      final primaryFile = await _writeCacheFile(root, primary);
      if (StudioAndroidNpu.isTensorModel(model)) {
        final wrongSize = await scanner.scan();
        expect(wrongSize.curatedAssetsById, isEmpty);
        expect(wrongSize.standaloneModels, isEmpty);
        final fixture = await primaryFile.open(mode: FileMode.append);
        try {
          await fixture.truncate(model.sizeBytes);
        } finally {
          await fixture.close();
        }
      }
      final companionPaths = <String, String>{
        for (final companion in model.companions)
          companion.role: (await _writeCacheFile(
            root,
            companion.toModelSource(isWeb: false),
          )).path,
      };

      final result = await scanner.scan();

      expect(result.curatedAssetsById.keys, <String>[model.id]);
      expect(result.standaloneModels, isEmpty);
      final assets = result.curatedAssetsById[model.id]!;
      expect(assets.primarySource.path, primaryFile.path);
      expect(
        assets.companionSources.map(
          (role, source) => MapEntry(role, source.path),
        ),
        companionPaths,
      );
    });
  }

  test('Gemma 4 E2B and E4B claim their own cached projectors', () async {
    final projectorPaths = <String, String>{};
    for (final model in <StudioModelDescriptor>[e2b, e4b]) {
      await _writeCacheFile(root, model.primarySource(isWeb: false));
      final projector = model.companions.single.toModelSource(isWeb: false);
      projectorPaths[model.id] = (await _writeCacheFile(root, projector)).path;
    }

    final result = await scanner.scan();

    expect(
      result.curatedAssetsById.keys,
      unorderedEquals(<String>[_e2bId, _e4bId]),
    );
    expect(result.standaloneModels, isEmpty);
    expect(
      result.curatedAssetsById.map(
        (id, assets) =>
            MapEntry(id, assets.companionSources['projector']?.path),
      ),
      projectorPaths,
    );
  });

  test('Gemma 4 E2B stays standalone with only the E4B projector', () async {
    await _writeCacheFile(root, e2b.primarySource(isWeb: false));
    await _writeCacheFile(
      root,
      e4b.companions.single.toModelSource(isWeb: false),
    );

    final result = await scanner.scan();

    expect(result.curatedAssetsById, isEmpty);
    final standalone = result.standaloneModels.single;
    expect(standalone.id, 'local:gemma-4-e2b-it-q4_k_s.gguf');
    expect(standalone.companions, isEmpty);
  });

  test(
    'Model Hub keeps only the curated card for a managed Gemma 4 E2B download',
    () async {
      final manager = DefaultModelDownloadManager.appPrivate(
        cacheDirectory: root.path,
      );
      for (final source in <ModelSource>[
        e2b.primarySource(isWeb: false),
        e2b.companions.single.toModelSource(isWeb: false),
      ]) {
        await _writeCacheFile(root, source);
        await manager.ensureModel(
          source,
          options: ModelLoadOptions(cachePolicy: ModelCachePolicy.cacheOnly),
        );
      }
      final storage = DefaultStudioModelStorageAdapter(
        downloadManager: manager,
        localScanner: scanner,
      );
      addTearDown(storage.dispose);
      final shell = StudioShellController(
        keyValueStore: InMemoryKeyValueStore(),
      );
      addTearDown(shell.dispose);
      await shell.initialize();
      final inference = FakeInferencePort();
      addTearDown(inference.dispose);
      final hub = ModelHubController(
        deps: StudioStorageAndInferenceDeps(
          storagePort: storage,
          inferencePort: inference,
          shellController: shell,
        ),
        isWeb: false,
        isMobile: false,
      );
      addTearDown(hub.dispose);

      await hub.refreshCacheInventory();

      expect(hub.state.cachedModelIds, contains(_e2bId));
      expect(hub.state.cacheEntries, hasLength(2));
      expect(hub.installedChatModels().single.id, _e2bId);
      expect(hub.state.localModels, isEmpty);
    },
  );
}

Future<File> _writeCacheFile(Directory root, ModelSource source) async {
  final file = File(
    p.join(root.path, source.cacheDirectoryName, source.fileName),
  );
  await file.parent.create(recursive: true);
  final handle = await file.open(mode: FileMode.write);
  try {
    await handle.truncate(_assetBytes);
  } finally {
    await handle.close();
  }
  return file;
}
