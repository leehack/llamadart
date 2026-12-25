@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:genkit/genkit.dart' as genkit;
import 'package:genkit_llamadart/genkit_llamadart.dart';
import 'package:genkit_llamadart/src/api/runtime_owner.dart' as internal;
import 'package:llamadart/llamadart.dart' as llama;
import 'package:test/test.dart';

import '../../support/prompt_cache_fixture.dart' as fixture;

const _prompt = 'SECRET prompt';
final _stateError = throwsA(
  isA<LlamaStateException>().having(
    (error) => error.toString(),
    'redacted',
    isNot(contains('SECRET')),
  ),
);
final _unsupported = throwsA(
  isA<LlamaUnsupportedException>().having(
    (error) => error.toString(),
    'redacted',
    isNot(contains('SECRET')),
  ),
);

void main() {
  late File model;
  late List<_Engine> engines;

  LlamaDartRuntimePool pool({
    bool export = true,
    int maxCaches = 2,
    int maxBytes = 1024,
    String? path,
    _Engine Function()? create,
    void Function(LlamaDartPromptCache)? onPublished,
  }) {
    final pool = internal.createPromptCacheTestPool(
      model: LlamaModelDefinition(
        name: 'fixture',
        modelPath: path ?? model.path,
      ),
      engineFactory: () {
        final engine = create?.call() ?? _Engine();
        engines.add(engine);
        return engine;
      },
      enablePromptCacheExport: export,
      maxPromptCaches: maxCaches,
      maxPromptCacheBytes: maxBytes,
      onPublished: onPublished,
    );
    addTearDown(pool.close);
    return pool;
  }

  Future<Uint8List> capture() async {
    final owner = await pool().open();
    final cache = await owner.cachePrompt(_prompt);
    await owner.close();
    return cache.exportBytes();
  }

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp(
      'genkit-prompt-export-test-',
    );
    addTearDown(() => dir.delete(recursive: true));
    model = await File('${dir.path}/SECRET.gguf').writeAsString('model bytes');
    engines = [];
  });

  test(
    'rejects split model metadata regardless of path and later shard',
    () async {
      final first = await model.copy(
        '${model.parent.path}/part-00001-of-00002.gguf',
      );
      final other = await first.copy('${model.parent.path}/renamed.gguf');
      final second = File('${model.parent.path}/part-00002-of-00002.gguf');
      for (final (path, laterShard) in [
        (first.path, 'first weights'),
        (other.path, 'other weights'),
      ]) {
        await second.writeAsString(laterShard);
        await expectLater(
          pool(
            path: path,
            create: () => _Engine()..metadata['split.count'] = '2',
          ).open(),
          _unsupported,
        );
        expect(engines.last.disposed, isTrue);
      }
      final sameProcess = pool(
        export: false,
        create: () => _Engine()..metadata['split.count'] = '2',
      );
      final owner = await sameProcess.open();
      expect(await owner.cachePrompt(_prompt), isA<LlamaDartPromptCache>());
      expect(engines.last.metadataCalls, 0);
    },
  );

  test(
    'accepts single-file metadata with absent, zero or unit split count',
    () async {
      for (final count in [null, '0', '1']) {
        final owner = await pool(
          create: () {
            final engine = _Engine();
            if (count != null) engine.metadata['split.count'] = count;
            return engine;
          },
        ).open();
        expect((await owner.cachePrompt(_prompt)).exportBytes(), isNotEmpty);
      }
    },
  );

  test('refuses unavailable, incomplete or invalid model metadata', () async {
    for (final configure in <void Function(_Engine)>[
      (engine) => engine.metadataError = StateError('/SECRET metadata error'),
      (engine) => engine.metadata.clear(),
      (engine) => engine.metadata['split.count'] = 'unknown',
    ]) {
      await expectLater(
        pool(
          create: () {
            final engine = _Engine();
            configure(engine);
            return engine;
          },
        ).open(),
        _unsupported,
      );
      expect(engines.last.disposed, isTrue);
    }
  });

  test(
    'rejects malformed split counts even with readable GGUF metadata',
    () async {
      for (final count in [
        '',
        '-1',
        '-0',
        '+1',
        '0x1',
        '1.0',
        '[1]',
        '01',
        '65537',
        '2',
      ]) {
        await expectLater(
          pool(create: () => _Engine()..metadata['split.count'] = count).open(),
          _unsupported,
          reason: 'split.count=$count',
        );
        expect(engines.last.disposed, isTrue);
      }
    },
  );

  test(
    'missing export model keeps the ordinary load error and disposes',
    () async {
      final missing = '${model.parent.path}/SECRET-missing.gguf';
      final target = pool(path: missing);
      await expectLater(target.open(), _stateError);
      expect(engines.last.disposed, isTrue);
      expect(engines.last.metadataCalls, 0);
    },
  );

  test(
    'export engine load failure keeps the ordinary load error and disposes',
    () async {
      final target = pool(
        create: () => _Engine()
          ..loadError = llama.LlamaModelException('/SECRET allocation failure'),
      );
      await expectLater(target.open(), _stateError);
      expect(engines.last.disposed, isTrue);
      expect(engines.last.metadataCalls, 0);
    },
  );

  test(
    'save retries a full quota after the active cached generation ends',
    () async {
      final owner = await pool(export: false, maxCaches: 1).open();
      final old = await owner.cachePrompt(_prompt);
      final gate = Completer<void>();
      final started = Completer<void>();
      engines.last
        ..generationGate = gate.future
        ..onGenerationStart = started.complete
        ..onGenerationEnd = old.dispose;
      final running = owner.generateFromCache(old);
      await started.future;
      final saving = owner.cachePrompt('new prefix');
      gate.complete();
      expect(await saving, isA<LlamaDartPromptCache>());
      expect(await running, 'generated');
      expect(old.isDisposed, isTrue);
      expect(owner.isClosed, isFalse);
    },
  );

  test(
    'save retries a full quota when the old cache is disposed in the same tick',
    () async {
      final owner = await pool(export: false, maxCaches: 1).open();
      final old = await owner.cachePrompt(_prompt);
      final saving = owner.cachePrompt('new prefix');
      old.dispose();
      expect(await saving, isA<LlamaDartPromptCache>());
      expect(owner.isClosed, isFalse);
    },
  );

  test(
    'queued save with a still-full quota closes the owner with a state error',
    () async {
      final owner = await pool(export: false, maxCaches: 1).open();
      final retained = await owner.cachePrompt(_prompt);
      await expectLater(owner.cachePrompt('new prefix'), _stateError);
      expect(owner.isClosed, isTrue);
      expect(retained.isDisposed, isFalse);
    },
  );

  test(
    'live handles fill the quota after successful cache publication',
    () async {
      final owner = await pool(maxCaches: 2).open();
      final first = await owner.cachePrompt(_prompt);
      final second = await owner.cachePrompt('second prefix');
      expect(first.isDisposed, isFalse);
      expect(second.isDisposed, isFalse);
      await expectLater(owner.cachePrompt('third prefix'), _stateError);
      expect(owner.isClosed, isTrue);
    },
  );

  test('rechecks loaded split metadata on import', () async {
    final bytes = await capture();
    final owner = await pool().open();
    final engine = engines.last..metadata['split.count'] = '2';
    await expectLater(
      owner.importPromptCache(bytes, prompt: _prompt),
      _unsupported,
    );
    expect(owner.isClosed, isTrue);
    expect(engine.loads, 0);
  });

  test('queued save reserves its slot before a later import', () async {
    final bytes = await capture();
    final target = pool(maxCaches: 1);
    final owner = await target.open();
    final engine = engines.last;
    final other = await target.open();
    final gate = Completer<void>();
    engine.generationGate = gate.future;
    final running = owner.generate(_prompt);
    final saving = owner.cachePrompt(_prompt);
    try {
      await expectLater(
        other.importPromptCache(bytes, prompt: _prompt),
        _stateError,
      );
      expect(owner.isClosed, isFalse);
    } finally {
      gate.complete();
      await running;
      expect(await saving, isA<LlamaDartPromptCache>());
    }
  });

  test('queued save cancellation releases its cache slot', () async {
    final bytes = await capture();
    final target = pool(maxCaches: 1);
    final owner = await target.open();
    final engine = engines.last;
    final other = await target.open();
    final gate = Completer<void>();
    engine.generationGate = gate.future;
    final running = owner.generate(_prompt);
    final controller = genkit.CancellationController();
    final saving = owner.cachePrompt(_prompt, cancellation: controller.token);
    final rejected = expectLater(
      saving,
      throwsA(isA<genkit.CancelledException>()),
    );
    try {
      await expectLater(
        other.importPromptCache(bytes, prompt: _prompt),
        _stateError,
      );
      controller.cancel();
      expect(
        await other.importPromptCache(bytes, prompt: _prompt),
        isA<LlamaDartPromptCache>(),
      );
    } finally {
      gate.complete();
      await running;
      await rejected;
    }
    expect(owner.isClosed, isFalse);
  });

  for (final importing in [false, true]) {
    test(
      'disposes a newly published handle when cancellation wins (import=$importing)',
      () async {
        final bytes = await capture();
        final controller = genkit.CancellationController();
        LlamaDartPromptCache? published;
        final target = pool(
          maxCaches: 1,
          onPublished: (cache) {
            if (published == null) {
              published = cache;
              controller.cancel();
            }
          },
        );
        final owner = await target.open();
        final result = importing
            ? owner.importPromptCache(
                bytes,
                prompt: _prompt,
                cancellation: controller.token,
              )
            : owner.cachePrompt(_prompt, cancellation: controller.token);
        await expectLater(result, throwsA(isA<genkit.CancelledException>()));
        expect(published?.isDisposed, isTrue);
        expect(owner.isClosed, isTrue);
        final other = await target.open();
        expect(
          await other.importPromptCache(bytes, prompt: _prompt),
          isA<LlamaDartPromptCache>(),
        );
      },
    );
  }

  test(
    'refuses an exported handle on a same-pool owner with a different context',
    () async {
      var opens = 0;
      final target = pool(
        create: () => _Engine()
          ..identity = opens++ == 0
              ? fixture.identity
              : _identity(contextSize: 64),
      );
      final first = await target.open();
      final cache = await first.cachePrompt(_prompt);
      final replacement = await target.open();
      await expectLater(replacement.generateFromCache(cache), _stateError);
      expect(engines.last.loads, 0);
    },
  );

  test('export opt-in requires in-memory cache opt-in', () {
    expect(
      () => LlamaDartRuntimePool(
        model: LlamaModelDefinition(name: 'fixture', modelPath: model.path),
        enablePromptCacheExport: true,
      ),
      throwsArgumentError,
    );
  });

  test(
    'opening probes identity only for export and disposes on probe failure',
    () async {
      _Engine missing() =>
          _Engine()
            ..identityError = LlamaUnsupportedException('SECRET identity');
      final disabled = pool(export: false, create: missing);
      final owner = await disabled.open();
      final cache = await owner.cachePrompt(_prompt);
      expect(engines.single.identityCalls, 0);
      expect(cache.exportBytes, _unsupported);
      await expectLater(
        owner.importPromptCache(Uint8List(1), prompt: _prompt),
        _unsupported,
      );
      expect(owner.isClosed, isFalse);
      await expectLater(pool(create: missing).open(), _unsupported);
      expect(engines.last.identityCalls, 1);
      expect(engines.last.disposed, isTrue);
    },
  );

  test(
    'round trip after owner closes and independent mutable exports',
    () async {
      final origin = await pool().open();
      final cache = await origin.cachePrompt(_prompt);
      await origin.close();
      final bytes = cache.exportBytes();
      final intact = cache.exportBytes();
      bytes.fillRange(0, bytes.length, 0);
      expect(cache.exportBytes(), intact);
      cache.dispose();
      expect(cache.exportBytes, _stateError);
      final target = await pool().open();
      final engine = engines.last;
      final imported = await target.importPromptCache(intact, prompt: _prompt);
      expect(engine.loads, 0);
      expect(imported.exportBytes(), intact);
      expect(await target.generateFromCache(imported), 'generated');
      expect(engine.loads, 1);
    },
  );

  test(
    'submission guards snapshot input and preserve owner usability',
    () async {
      final bytes = await capture();
      final poolTarget = pool(maxCaches: 1);
      final owner = await poolTarget.open();
      final engine = engines.last;
      final gate = Completer<void>();
      engine.generationGate = gate.future;
      final generation = owner.generate(_prompt);
      final original = Uint8List.fromList(bytes);
      final importing = owner.importPromptCache(bytes, prompt: _prompt);
      bytes.fillRange(0, bytes.length, 0);
      await expectLater(
        owner.importPromptCache(original, prompt: _prompt),
        _stateError,
      );
      expect(owner.isClosed, isFalse);
      gate.complete();
      await generation;
      final cache = await importing;
      expect(cache.exportBytes(), original);
      cache.dispose();

      expect(
        () => owner.importPromptCache(Uint8List(0), prompt: _prompt),
        throwsArgumentError,
      );
      expect(
        () => owner.importPromptCache(original, prompt: ''),
        throwsArgumentError,
      );
      await expectLater(
        owner.importPromptCache(Uint8List(1024 * 1024 + 1025), prompt: _prompt),
        _stateError,
      );
      expect(owner.isClosed, isFalse);
    },
  );

  test(
    'queued cancellation releases the reservation before blocked work settles',
    () async {
      final bytes = await capture();
      final target = pool(maxCaches: 1);
      final owner = await target.open();
      final gate = Completer<void>();
      engines.last.generationGate = gate.future;
      final generation = owner.generate(_prompt);
      final source = genkit.CancellationController();
      final importing = owner.importPromptCache(
        bytes,
        prompt: _prompt,
        cancellation: source.token,
      );
      final rejected = expectLater(
        importing,
        throwsA(isA<genkit.CancelledException>()),
      );
      source.cancel();
      try {
        final second = await target.open();
        final cache = await second.importPromptCache(bytes, prompt: _prompt);
        expect(cache.isDisposed, isFalse);
      } finally {
        gate.complete();
        await generation;
        await rejected;
      }
      expect(owner.isClosed, isFalse);
    },
  );

  test(
    'close drains queued import and pool close disposes its handle',
    () async {
      final bytes = await capture();
      final target = pool(maxCaches: 1);
      final owner = await target.open();
      final gate = Completer<void>();
      engines.last.generationGate = gate.future;
      final generation = owner.generate(_prompt);
      final importing = owner.importPromptCache(bytes, prompt: _prompt);
      final closing = owner.close();
      gate.complete();
      await generation;
      final cache = await importing;
      await closing;
      cache.dispose();
      final replacement = await target.open();
      final retained = await replacement.importPromptCache(
        bytes,
        prompt: _prompt,
      );
      await target.close();
      expect(retained.isDisposed, isTrue);
      await expectLater(
        replacement.importPromptCache(bytes, prompt: _prompt),
        _stateError,
      );
    },
  );

  test(
    'active cancellation publishes no cache and does not target generation',
    () async {
      final bytes = await capture();
      final target = pool(maxCaches: 1);
      final owner = await target.open();
      final engine = engines.last;
      final started = Completer<void>();
      final gate = Completer<void>();
      engine.tokenizing = () {
        started.complete();
        return gate.future;
      };
      final source = genkit.CancellationController();
      final importing = owner.importPromptCache(
        bytes,
        prompt: _prompt,
        cancellation: source.token,
      );
      final rejected = expectLater(
        importing,
        throwsA(isA<genkit.CancelledException>()),
      );
      await started.future;
      owner.cancelActiveGeneration();
      expect(owner.isClosed, isFalse);
      source.cancel();
      expect(engine.generationCancels, 0);
      gate.complete();
      await rejected;
      expect(owner.isClosed, isTrue);
      expect(engine.loads, 0);
      final next = await target.open();
      expect(
        await next.importPromptCache(bytes, prompt: _prompt),
        isA<LlamaDartPromptCache>(),
      );
    },
  );

  test(
    'mismatched identities, prompts and state never reach native load',
    () async {
      final bytes = await capture();
      final target = pool();
      final untouched = await target.open();
      for (final id in [
        _identity(runtimeBuild: 'SECRET build'),
        _identity(sessionFormatVersion: 11),
        _identity(contextSize: 64),
        _identity(contextConfigDigest: 'SECRET layout'),
      ]) {
        final different = await pool(
          create: () => _Engine()..identity = id,
        ).open();
        await expectLater(
          different.importPromptCache(bytes, prompt: _prompt),
          _stateError,
        );
        expect(engines.last.loads, 0);
        expect(different.isClosed, isTrue);
      }
      final offset = bytes.length - fixture.nativeState().length;
      final truncated = bytes.sublist(0, offset + 8);
      ByteData.sublistView(truncated).setUint32(offset - 4, 8);
      fixture.refreshChecksum(truncated);
      Uint8List alteredHeader(int field, int value) {
        final changed = Uint8List.fromList(bytes);
        ByteData.sublistView(
          changed,
        ).setUint32(offset + field, value, Endian.little);
        fixture.refreshChecksum(changed);
        return changed;
      }

      for (final (change, prompt) in [
        (bytes, 'SECRET wrong prompt'),
        (Uint8List.fromList(bytes)..last ^= 1, _prompt),
        (truncated, _prompt),
        for (final (field, value) in [
          (0, 0),
          (4, 1),
          (8, 0xffffffff),
          (12, 55),
        ])
          (alteredHeader(field, value), _prompt),
      ]) {
        final doomed = await target.open();
        await expectLater(
          doomed.importPromptCache(change, prompt: prompt),
          _stateError,
        );
        expect(engines.last.loads, 0);
        expect(doomed.isClosed, isTrue);
      }
      expect(await untouched.generate(_prompt), 'generated');
    },
  );

  test('rejects a different model digest', () async {
    final bytes = await capture();
    await model.writeAsString('other model');
    final owner = await pool().open();
    await expectLater(
      owner.importPromptCache(bytes, prompt: _prompt),
      _stateError,
    );
  });

  test(
    'rechecks live model file on import even if the envelope digest matches',
    () async {
      final bytes = await capture();
      final owner = await pool().open();
      final engine = engines.last;
      final started = Completer<void>();
      final gate = Completer<void>();
      engine.checkingIdentity = () {
        started.complete();
        return gate.future;
      };
      final importing = owner.importPromptCache(bytes, prompt: _prompt);
      final rejected = expectLater(importing, _stateError);
      await started.future;
      try {
        await model.writeAsString('mutated model');
      } finally {
        gate.complete();
      }
      await rejected;
      expect(owner.isClosed, isTrue);
      expect(engine.loads, 0);
    },
  );

  test(
    'rechecks remaining byte budget and releases failed reservations',
    () async {
      final bytes = await capture();
      final target = pool(maxBytes: fixture.nativeState().length, maxCaches: 2);
      final a = await target.open();
      final b = await target.open();
      final started = Completer<void>();
      final gate = Completer<void>();
      engines.last.tokenizing = () {
        started.complete();
        return gate.future;
      };
      final pending = b.importPromptCache(bytes, prompt: _prompt);
      final rejected = expectLater(pending, _stateError);
      await started.future;
      final retained = await a.importPromptCache(bytes, prompt: _prompt);
      gate.complete();
      await rejected;
      expect(b.isClosed, isTrue);
      retained.dispose();
      final second = await target.open();
      final c = await a.importPromptCache(bytes, prompt: _prompt);
      c.dispose();
      expect(
        await second.importPromptCache(bytes, prompt: _prompt),
        isA<LlamaDartPromptCache>(),
      );
    },
  );

  test(
    'live adapter changes disable imports while an earlier cache remains exportable',
    () async {
      final owner = await pool().open();
      final cache = await owner.cachePrompt(_prompt);
      await owner.clearLoras();
      await expectLater(
        owner.importPromptCache(cache.exportBytes(), prompt: _prompt),
        _unsupported,
      );
      expect(owner.isClosed, isTrue);
      expect(cache.exportBytes(), isNotEmpty);
    },
  );
}

llama.LlamaStateIdentity _identity({
  String runtimeBuild = 'native fixture',
  int sessionFormatVersion = 43,
  int contextSize = 32,
  String contextConfigDigest = 'fixture layout',
}) => llama.LlamaStateIdentity(
  runtimeBuild: runtimeBuild,
  sessionFormatVersion: sessionFormatVersion,
  contextSize: contextSize,
  contextConfigDigest: contextConfigDigest,
);

class _Engine implements llama.LlamaEngine {
  llama.LlamaStateIdentity identity = fixture.identity;
  Object? identityError;
  Object? metadataError;
  Object? loadError;
  final metadata = <String, String>{'general.architecture': 'qwen2'};
  int metadataCalls = 0;

  int identityCalls = 0;
  int loads = 0;
  int generationCancels = 0;
  bool disposed = false;
  Future<void>? generationGate;
  void Function()? onGenerationStart;
  void Function()? onGenerationEnd;
  Future<void> Function()? checkingIdentity;
  Future<void> Function()? tokenizing;

  @override
  llama.LlamaRuntime get runtime => llama.LlamaRuntime.llamaCpp;
  @override
  bool get isReady => true;
  @override
  bool get supportsStatePersistence => true;
  @override
  bool get supportsNextTokenScoring => true;
  @override
  Future<llama.LlamaEngineCapabilities> get capabilities async =>
      const llama.LlamaEngineCapabilities(
        isSupported: true,
        runtime: llama.LlamaRuntime.llamaCpp,
      );
  @override
  Future<void> setModel(
    llama.LlamaModel model, {
    llama.ModelParams params = const llama.ModelParams(),
    llama.ModelLoadOptions download = llama.ModelLoadOptions.defaults,
    llama.ModelDownloadProgressCallback? onProgress,
  }) async {
    if (loadError case final error?) throw error;
  }

  @override
  Future<Map<String, String>> getMetadata() async {
    metadataCalls++;
    if (metadataError case final error?) throw error;
    return metadata;
  }

  @override
  Future<llama.LlamaStateIdentity> stateIdentity() async {
    identityCalls++;
    if (identityError case final error?) throw error;
    await checkingIdentity?.call();
    return identity;
  }

  @override
  Future<int> getContextSize() async => identity.contextSize;
  @override
  Future<List<int>> tokenize(
    String text, {
    bool addSpecial = false,
    bool parseSpecial = true,
  }) async {
    expect(addSpecial, isTrue);
    await tokenizing?.call();
    return text == _prompt ? fixture.tokens : [42, 19];
  }

  @override
  Future<llama.LlamaNextTokenScores> scoreNextToken(
    String prompt, {
    List<int> candidates = const [],
    int topK = 0,
    bool reusePromptPrefix = true,
  }) async => llama.LlamaNextTokenScores(
    promptTokens: fixture.tokens.length,
    candidates: [],
    top: [],
  );
  @override
  Future<bool> stateSaveFile(String path, {required List<int> tokens}) async {
    await File(path).writeAsBytes(fixture.nativeState(tokens));
    return true;
  }

  @override
  Future<llama.StateLoadResult> stateLoadFile(
    String path, {
    required int tokenCapacity,
  }) async {
    loads++;
    expect(await File(path).readAsBytes(), fixture.nativeState());
    return llama.StateLoadResult(tokens: fixture.tokens);
  }

  @override
  Stream<String> generate(
    String prompt, {
    llama.GenerationParams? params,
    List<llama.LlamaContentPart>? parts,
  }) async* {
    onGenerationStart?.call();
    await generationGate;
    yield 'generated';
    onGenerationEnd?.call();
  }

  @override
  void cancelGeneration() => generationCancels++;
  @override
  Future<void> clearLoras() async {}
  @override
  Future<void> dispose() async => disposed = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
