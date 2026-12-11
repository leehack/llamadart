import 'dart:async';

import 'package:llamadart/backend.dart';
import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../../../support/mock_llama_backend.dart';

final _local = ModelSource.path('/vectors/local.gguf');
final _remote = ModelSource.url(Uri.parse('https://example.com/calm.gguf'));
final _elsewhere = ModelSource.url(Uri.parse('https://example.org/warm.gguf'));

typedef _Update = ({
  int context,
  List<(String, double)> vectors,
  int? layerStart,
  int? layerEnd,
});

class _Backend extends MockLlamaBackend implements BackendControlVectorSupport {
  final updates = <_Update>[];
  Object? failure;
  final log = <String>[];

  @override
  Future<void> contextFree(int contextHandle) async => log.add('free');

  @override
  Future<void> setControlVectors(
    int contextHandle,
    List<({String path, double strength})> vectors, {
    int? layerStart,
    int? layerEnd,
  }) async {
    if (failure case final error?) throw error;
    log.add('update');
    updates.add((
      context: contextHandle,
      vectors: [for (final vector in vectors) (vector.path, vector.strength)],
      layerStart: layerStart,
      layerEnd: layerEnd,
    ));
  }
}

class _UrlBackend extends _Backend {
  @override
  bool get supportsUrlLoading => true;
}

class _GatedResolver implements ModelResolver {
  Completer<void>? gate;

  @override
  Future<ModelLoadTarget> resolve(
    ModelSource source,
    ModelResolveRequest request,
  ) async {
    await gate?.future;
    return const DefaultModelResolver().resolve(source, request);
  }
}

class _LiteRtLmBackend extends _Backend implements BackendRuntimeIdentity {
  @override
  LlamaRuntime get runtime => LlamaRuntime.liteRtLm;
}

class _Downloads extends ThrowingModelDownloadManager {
  final requested = <ModelSource>[];
  Completer<void>? gate;

  @override
  Future<ModelCacheEntry> ensureModel(
    ModelSource source, {
    ModelLoadOptions options = ModelLoadOptions.defaults,
    ModelDownloadProgressCallback? onProgress,
  }) async {
    requested.add(source);
    await gate?.future;
    return ModelCacheEntry(
      sourceCanonicalKey: source.metadataSourceKey,
      cacheKey: source.cacheKey,
      fileName: source.fileName,
      filePath: source.path ?? '/cache/${source.fileName}',
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );
  }
}

void main() {
  late _Downloads downloads;

  setUp(() => downloads = _Downloads());

  Future<LlamaEngine> start(LlamaBackend backend) async {
    final engine = LlamaEngine(backend, modelDownloadManager: downloads);
    addTearDown(engine.dispose);
    await engine.loadModel('/models/model.gguf');
    downloads.requested.clear();
    return engine;
  }

  test('resolves the sources in order and replaces the set', () async {
    final backend = _Backend();
    final engine = await start(backend);

    await engine.setControlVectors(
      [
        ControlVectorConfig(_remote, strength: 0.5),
        ControlVectorConfig(_local, strength: -2),
      ],
      layerStart: 2,
      layerEnd: 2147483647,
    );
    await engine.clearControlVectors();

    expect(downloads.requested.map((source) => source.cacheKey), [
      _remote.cacheKey,
      _local.cacheKey,
    ]);
    expect(backend.updates.first.vectors, [
      ('/cache/calm.gguf', 0.5),
      ('/vectors/local.gguf', -2),
    ]);
    expect(backend.updates.first.layerStart, 2);
    expect(backend.updates.first.layerEnd, 2147483647);
    expect(backend.updates.last.vectors, isEmpty);
    expect(backend.updates.last.layerStart, isNull);
    expect(backend.updates.last.layerEnd, isNull);
  });

  test('refuses bad arguments before resolving anything', () async {
    final backend = _Backend();
    final engine = await start(backend);
    final vectors = [ControlVectorConfig(_remote)];

    for (final bound in [-1, 0, 2147483648, 4294967297]) {
      await expectLater(
        engine.setControlVectors(vectors, layerStart: bound),
        throwsA(isA<LlamaArgumentException>()),
      );
      await expectLater(
        engine.setControlVectors(vectors, layerEnd: bound),
        throwsA(isA<LlamaArgumentException>()),
      );
    }
    for (final call in [
      () => engine.setControlVectors(vectors, layerStart: 3, layerEnd: 2),
      () => engine.setControlVectors(const [], layerStart: 1),
      () => engine.setControlVectors([
        ControlVectorConfig(_remote, strength: double.nan),
      ]),
    ]) {
      await expectLater(call(), throwsA(isA<LlamaArgumentException>()));
    }

    expect(downloads.requested, isEmpty);
    expect(backend.updates, isEmpty);
  });

  test('rejects float32 strength overflow before resolving sources', () async {
    final backend = _Backend();
    final engine = await start(backend);

    for (final strength in [1e39, -1e39]) {
      await expectLater(
        engine.setControlVectors([
          ControlVectorConfig(_remote, strength: strength),
        ]),
        throwsA(
          isA<LlamaArgumentException>()
              .having((error) => error.name, 'name', 'vectors')
              .having((error) => error.invalidValue, 'invalidValue', strength),
        ),
      );
    }
    expect(downloads.requested, isEmpty);
    expect(backend.updates, isEmpty);

    await engine.setControlVectors([
      ControlVectorConfig(_remote, strength: 3.4e38),
    ]);
    expect(backend.updates.single.vectors, [('/cache/calm.gguf', 3.4e38)]);
  });

  test('sends credentials to one host only', () async {
    final backend = _Backend();
    final engine = await start(backend);

    await expectLater(
      engine.setControlVectors([
        ControlVectorConfig(_remote),
        ControlVectorConfig(_elsewhere),
      ], download: ModelLoadOptions(bearerToken: 'secret-token')),
      throwsA(isA<LlamaArgumentException>()),
    );

    expect(downloads.requested, isEmpty);
    expect(backend.updates, isEmpty);
  });

  test('applies one checksum to a single file only', () async {
    final backend = _Backend();
    final engine = await start(backend);

    await expectLater(
      engine.setControlVectors([
        ControlVectorConfig(_remote),
        ControlVectorConfig(_local),
      ], download: ModelLoadOptions(sha256: 'a' * 64)),
      throwsA(isA<LlamaUnsupportedException>()),
    );

    expect(downloads.requested, isEmpty);
  });

  for (final (name, create) in <(String, LlamaBackend Function())>[
    ('a backend without the capability', MockLlamaBackend.new),
    ('LiteRT-LM', _LiteRtLmBackend.new),
  ]) {
    test('refuses $name without downloading', () async {
      final engine = await start(create());

      for (final call in [
        () => engine.setControlVectors([ControlVectorConfig(_remote)]),
        engine.clearControlVectors,
      ]) {
        await expectLater(
          call(),
          throwsA(
            isA<LlamaUnsupportedException>().having(
              (error) => error.message,
              'message',
              anyOf(
                allOf(contains('control vectors'), contains('v1.1.1-4')),
                contains('LiteRT-LM has no control-vector API'),
              ),
            ),
          ),
        );
      }
      expect(downloads.requested, isEmpty);
    });
  }

  test('hands a URL-loading backend the URL, unless unloaded', () async {
    final backend = _UrlBackend();
    final resolver = _GatedResolver();
    final engine = LlamaEngine(backend, modelResolver: resolver);
    addTearDown(engine.dispose);
    await engine.loadModelFromUrl('https://example.com/model.gguf');

    await engine.setControlVectors([ControlVectorConfig(_remote)]);
    expect(backend.updates.single.vectors, [
      ('https://example.com/calm.gguf', 1.0),
    ]);

    final gate = resolver.gate = Completer<void>();
    final refused = expectLater(
      engine.setControlVectors([ControlVectorConfig(_remote)]),
      throwsA(isA<LlamaStateException>()),
    );
    await pumpEventQueue();
    resolver.gate = null;
    await engine.unloadModel();
    gate.complete();

    await refused;
    expect(backend.updates, hasLength(1));
  });

  test('maps a backend UnsupportedError', () async {
    final backend = _Backend()..failure = UnsupportedError('not here');
    final engine = await start(backend);

    await expectLater(
      engine.clearControlVectors(),
      throwsA(isA<LlamaUnsupportedException>()),
    );
  });

  test('needs a loaded model', () async {
    final engine = LlamaEngine(_Backend(), modelDownloadManager: downloads);
    addTearDown(engine.dispose);

    await expectLater(
      engine.setControlVectors([ControlVectorConfig(_remote)]),
      throwsA(isA<LlamaContextException>()),
    );
    expect(downloads.requested, isEmpty);
  });

  test('submits a clear before an unload started right after it', () async {
    final backend = _Backend();
    final engine = await start(backend);

    final update = engine.clearControlVectors();
    final unload = engine.unloadModel();
    await Future.wait([update, unload]);

    expect(backend.log, ['update', 'free']);
  });

  for (final (name, change) in <(String, Future<void> Function(LlamaEngine))>[
    ('unloaded', (engine) => engine.unloadModel()),
    (
      'replaced',
      (engine) =>
          engine.setModel(LlamaModel(ModelSource.path('/models/other.gguf'))),
    ),
    ('disposed', (engine) => engine.dispose()),
  ]) {
    test('applies nothing when the model is $name while resolving', () async {
      final backend = _Backend();
      final engine = await start(backend);
      final gate = downloads.gate = Completer<void>();

      final update = engine.setControlVectors([ControlVectorConfig(_remote)]);
      final refused = expectLater(update, throwsA(isA<LlamaStateException>()));
      await pumpEventQueue();
      expect(downloads.requested, hasLength(1));
      downloads.gate = null;
      await change(engine);
      gate.complete();

      await refused;
      expect(backend.updates, isEmpty);
    });
  }
}
