@TestOn('vm')
@Timeout(Duration(minutes: 5))
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:llamadart/llamadart.dart';
import 'package:test/test.dart';

import '../test_helper.dart';

/// Round-trip integration test for `llama_state_save_file` and
/// `llama_state_load_file` exposed via [LlamaEngine].
///
/// Saves the KV-cache state of a tiny model after seeding it with a
/// known prompt, then verifies that [stateLoadFile] returns the same
/// token sequence and that the destination context can resume
/// generation without re-evaluating the prompt.
void main() async {
  late File modelFile;
  late LlamaEngine engine;
  late LlamaBackend backend;
  late Directory tmpDir;

  setUpAll(() async {
    modelFile = await TestHelper.getTestModel();
    backend = LlamaBackend();
    engine = LlamaEngine(backend);
    await engine.loadModel(
      modelFile.path,
      modelParams: const ModelParams(
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
        contextSize: 256,
      ),
    );
    tmpDir = Directory.systemTemp.createTempSync('llamadart_state_test_');
  });

  tearDownAll(() async {
    await engine.dispose();
    if (tmpDir.existsSync()) {
      tmpDir.deleteSync(recursive: true);
    }
  });

  test('reports state persistence support on the native backend', () {
    expect(engine.supportsStatePersistence, isTrue);
  });

  test('saves and loads KV state, recovering the original tokens', () async {
    // Tokenization alone does not populate the KV cache; seed it by running
    // a short generate so the persisted file actually contains real state.
    const prompt = 'Once upon a time in a quiet land';
    final tokens = await engine.tokenize(prompt);
    expect(tokens, isNotEmpty);

    await engine
        .generate(
          prompt,
          params: const GenerationParams(maxTokens: 2, reusePromptPrefix: true),
        )
        .drain<void>();

    final savePath = '${tmpDir.path}/state.bin';
    final saved = await engine.stateSaveFile(savePath, tokens: tokens);
    expect(saved, isTrue, reason: 'stateSaveFile should succeed');
    expect(File(savePath).existsSync(), isTrue);
    // A file holding real KV state for a non-empty prompt is far larger than
    // the bare token list; reject the trivial token-roundtrip case.
    expect(
      File(savePath).lengthSync(),
      greaterThan(tokens.length * 8),
      reason: 'saved state must contain KV data, not just the token header',
    );

    final result = await engine.stateLoadFile(savePath, tokenCapacity: 256);
    expect(result.tokens, equals(tokens));
  });

  test('bytes round trip across native contexts and the file API', () async {
    Set<String> stagingDirectories() => Directory.systemTemp
        .listSync()
        .whereType<Directory>()
        .map((entry) => entry.path)
        .where(
          (path) => path
              .split(Platform.pathSeparator)
              .last
              .startsWith('llamadart_state_bytes_'),
        )
        .toSet();

    final stagingBefore = stagingDirectories();
    const prompt = 'Once upon a time in a quiet land';
    const continuation = '$prompt there lived';
    const params = GenerationParams(maxTokens: 8, temp: 0, topK: 1, seed: 7);
    final tokens = await engine.tokenize(prompt);
    final baseline = await engine
        .generate(continuation, params: params)
        .toList();
    expect(baseline, isNotEmpty);
    await engine.scoreNextToken(prompt, topK: 1, reusePromptPrefix: false);
    final identity = await engine.stateIdentity();
    expect(engine.supportsStateBytesPersistence, isTrue);
    final snapshot = await engine.stateSaveBytes(tokens: tokens);
    expect(snapshot.length, greaterThan(tokens.length * 8));
    expect(stagingDirectories(), stagingBefore);

    final path = '${tmpDir.path}/from-bytes.bin';
    File(path).writeAsBytesSync(snapshot);
    expect(
      (await engine.stateLoadFile(path, tokenCapacity: 256)).tokens,
      tokens,
    );
    expect(await engine.stateSaveFile(path, tokens: tokens), isTrue);

    final fresh = LlamaEngine(LlamaBackend());
    addTearDown(fresh.dispose);
    await fresh.loadModel(
      modelFile.path,
      modelParams: const ModelParams(
        numberOfThreads: 2,
        numberOfThreadsBatch: 2,
        contextSize: 256,
      ),
    );
    expect(identity.matches(await fresh.stateIdentity()), isTrue);
    final fromFile = File(path).readAsBytesSync();
    await expectLater(
      fresh.stateLoadBytes(fromFile, tokenCapacity: 257),
      throwsA(isA<LlamaArgumentException>()),
    );
    final corrupt = Uint8List.sublistView(fromFile, 0, 5);
    await expectLater(
      fresh.stateLoadBytes(corrupt),
      throwsA(
        isA<LlamaStateException>().having(
          (e) => e.toString(),
          'diagnostic',
          isNot(contains('llamadart_state_bytes_')),
        ),
      ),
    );
    expect(stagingDirectories(), stagingBefore);

    final padded = Uint8List(fromFile.length + 2)
      ..setRange(1, fromFile.length + 1, fromFile);
    final view = Uint8List.sublistView(padded, 1, fromFile.length + 1);
    expect((await fresh.stateLoadBytes(view)).tokens, tokens);
    expect(view, fromFile);
    expect(stagingDirectories(), stagingBefore);
    final resumed = fresh.generate(continuation, params: params);
    expect(await resumed.toList(), baseline);
    expect(rawGenerationUsage(resumed)?.cachedPromptTokens, tokens.length);
  });

  test('state bytes wait for an in-flight Stories15M generation', () async {
    const prompt = 'Once upon a time there was a';
    final tokens = await engine.tokenize(prompt);
    await engine.scoreNextToken(prompt, topK: 1, reusePromptPrefix: false);
    final restore = await engine.stateSaveBytes(tokens: tokens);
    final generated = <String>[];
    Future<Uint8List>? saved;
    Future<StateLoadResult>? loaded;
    await for (final chunk in engine.generate(
      '$prompt little girl who',
      params: const GenerationParams(
        maxTokens: 32,
        temp: 0,
        seed: 7,
        ignoreEos: true,
        streamBatchTokenThreshold: 1,
      ),
    )) {
      generated.add(chunk);
      saved ??= engine.stateSaveBytes(tokens: []);
      loaded ??= engine.stateLoadBytes(restore);
    }
    expect(generated, hasLength(greaterThan(1)));
    final completedSnapshot = await saved!;
    expect(completedSnapshot.length, greaterThan(restore.length));
    expect((await loaded!).tokens, tokens);
  });

  test('rejects non-existent state files', () async {
    final missingPath = '${tmpDir.path}/does-not-exist.bin';
    expect(
      () => engine.stateLoadFile(missingPath, tokenCapacity: 256),
      throwsA(isA<Exception>()),
    );
  });

  test('rejects the session version of llama.cpp v0.5.0 by name and can '
      'reload a valid state', () async {
    final tokens = await engine.tokenize('Once upon a time');
    await engine
        .generate(
          'Once upon a time',
          params: const GenerationParams(maxTokens: 2),
        )
        .drain<void>();
    final validPath = '${tmpDir.path}/current-version.bin';
    expect(await engine.stateSaveFile(validPath, tokens: tokens), isTrue);
    final bytes = File(validPath).readAsBytesSync();
    final header = ByteData.sublistView(bytes);
    expect(header.getUint32(4, Endian.host), 11);
    // llamadart 0.11.x wrote version 10 with llama.cpp v0.5.0.
    header.setUint32(4, 10, Endian.host);
    final oldPath = '${tmpDir.path}/old-version.bin';
    File(oldPath).writeAsBytesSync(bytes);
    await expectLater(
      engine.stateLoadFile(oldPath, tokenCapacity: 256),
      throwsA(
        isA<LlamaStateException>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('has llama.cpp session version 10'),
            contains('this runtime reads version 11'),
          ),
        ),
      ),
    );
    final restored = await engine.stateLoadFile(validPath, tokenCapacity: 256);
    expect(restored.tokens, tokens);
  });

  test(
    'a failed load stops prefix reuse of the cleared cache (#1491)',
    () async {
      final longPrompt = List.filled(
        20,
        'Lily lived in a red house beside a forest with a small brown rabbit.',
      ).join(' ');
      const prompt = 'Once upon a time there was a';
      const suffix = ' little girl';
      final large = LlamaEngine(LlamaBackend());
      addTearDown(large.dispose);
      await large.loadModel(
        modelFile.path,
        modelParams: const ModelParams(
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
          contextSize: 1024,
        ),
      );
      // More cells than the 256-token context holds: llama.cpp accepts the
      // empty token list, clears the KV cache, then rejects the file.
      expect(await large.tokenize(longPrompt), hasLength(greaterThan(256)));
      await large.scoreNextToken(longPrompt, topK: 1, reusePromptPrefix: false);
      final oversizedPath = '${tmpDir.path}/oversized-cells.bin';
      expect(
        await large.stateSaveFile(oversizedPath, tokens: const []),
        isTrue,
      );

      await engine.scoreNextToken(prompt, topK: 1, reusePromptPrefix: false);
      await expectLater(
        engine.stateLoadFile(oversizedPath, tokenCapacity: 256),
        throwsA(isA<LlamaStateException>()),
      );
      final afterFailure = await engine.scoreNextToken(
        prompt + suffix,
        topK: 4,
        reusePromptPrefix: true,
      );
      final fresh = await engine.scoreNextToken(
        prompt + suffix,
        candidates: [for (final token in afterFailure.top) token.token],
        reusePromptPrefix: false,
      );
      for (var i = 0; i < afterFailure.top.length; i++) {
        expect(
          afterFailure.top[i].logprob,
          closeTo(fresh.candidates[i].logprob, 0.01),
          reason: 'token ${afterFailure.top[i].token}',
        );
      }
    },
  );

  group('CPU KV state recovery', () {
    const contextSize = 256;
    const prompt = 'Once upon a time there was a little girl named Lily';
    const continued = '$prompt who lived beside a forest';

    Future<LlamaEngine> loadCpuEngine(FlashAttention flashAttention) async {
      final engine = LlamaEngine(LlamaBackend());
      addTearDown(engine.dispose);
      await engine.loadModel(
        modelFile.path,
        modelParams: ModelParams(
          contextSize: contextSize,
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
          gpuLayers: 0,
          preferredBackend: GpuBackend.cpu,
          flashAttention: flashAttention,
        ),
      );
      return engine;
    }

    for (final (sourceMode, targetMode) in [
      (FlashAttention.enabled, FlashAttention.disabled),
      (FlashAttention.disabled, FlashAttention.enabled),
    ]) {
      test(
        'rejects ${sourceMode.name} → ${targetMode.name} and recovers',
        () async {
          final source = await loadCpuEngine(sourceMode);
          final target = await loadCpuEngine(targetMode);
          final sourceIdentity = await source.stateIdentity();
          expect(sourceIdentity.matches(await target.stateIdentity()), isFalse);

          final tokens = await source.tokenize(prompt);
          final incompatiblePath = '${tmpDir.path}/fa-${sourceMode.name}.bin';
          final validPath = '${tmpDir.path}/valid-fa-${targetMode.name}.bin';
          await source.scoreNextToken(
            prompt,
            topK: 1,
            reusePromptPrefix: false,
          );
          expect(
            await source.stateSaveFile(incompatiblePath, tokens: tokens),
            isTrue,
          );
          await target.scoreNextToken(
            prompt,
            topK: 1,
            reusePromptPrefix: false,
          );
          expect(await target.stateSaveFile(validPath, tokens: tokens), isTrue);

          await expectLater(
            target.stateLoadFile(incompatiblePath, tokenCapacity: contextSize),
            throwsA(
              isA<LlamaStateException>().having(
                (error) => error.message,
                'message',
                contains('KV layout mismatch'),
              ),
            ),
          );

          final recovered = await target.scoreNextToken(
            continued,
            topK: 4,
            reusePromptPrefix: true,
          );
          final recoveredPerf = (await target.getPerformanceContext())!;
          final candidates = [for (final token in recovered.top) token.token];
          final fresh = await target.scoreNextToken(
            continued,
            candidates: candidates,
            reusePromptPrefix: false,
          );
          final freshPerf = (await target.getPerformanceContext())!;
          for (var i = 0; i < recovered.top.length; i++) {
            expect(
              recovered.top[i].logprob,
              closeTo(fresh.candidates[i].logprob, 0.01),
              reason: 'token ${recovered.top[i].token}',
            );
          }
          expect(
            recoveredPerf.promptEvalTokens,
            freshPerf.promptEvalTokens,
            reason: 'the rejected load must invalidate the cached prefix',
          );

          await target.scoreNextToken(
            'A different story',
            topK: 1,
            reusePromptPrefix: false,
          );
          final loaded = await target.stateLoadFile(
            validPath,
            tokenCapacity: contextSize,
          );
          expect(loaded.tokens, tokens);
          final restored = await target.scoreNextToken(
            continued,
            candidates: candidates,
            reusePromptPrefix: true,
          );
          final restoredPerf = (await target.getPerformanceContext())!;
          expect(
            restoredPerf.promptEvalTokens,
            inInclusiveRange(1, freshPerf.promptEvalTokens - 1),
            reason: 'the valid load must restore a reusable KV prefix',
          );
          for (var i = 0; i < candidates.length; i++) {
            expect(
              restored.candidates[i].logprob,
              closeTo(fresh.candidates[i].logprob, 0.01),
              reason: 'restored token ${candidates[i]}',
            );
          }
        },
      );
    }

    test('saves and reuses restored KV after cancellation', () async {
      final engine = await loadCpuEngine(FlashAttention.auto);
      final tokens = await engine.tokenize(prompt);
      const maxTokens = 128;
      var outputLength = 0;
      await for (final chunk in engine.generate(
        prompt,
        params: const GenerationParams(
          maxTokens: maxTokens,
          streamBatchTokenThreshold: 1,
          grammar: 'root ::= "a" root',
        ),
      )) {
        if (chunk.isNotEmpty && outputLength == 0) {
          engine.cancelGeneration();
        }
        outputLength += chunk.length;
      }
      expect(outputLength, inInclusiveRange(1, maxTokens - 1));

      final statePath = '${tmpDir.path}/after-cancellation.bin';
      expect(await engine.stateSaveFile(statePath, tokens: tokens), isTrue);
      await engine.scoreNextToken(
        'A different story',
        topK: 1,
        reusePromptPrefix: false,
      );
      final restored = await engine.stateLoadFile(
        statePath,
        tokenCapacity: contextSize,
      );
      expect(restored.tokens, tokens);

      final output = await engine
          .generate(
            continued,
            params: const GenerationParams(
              maxTokens: 3,
              temp: 0,
              reusePromptPrefix: true,
            ),
          )
          .join();
      expect(output, isNotEmpty);
      final continuedTokens = await engine.tokenize(continued);
      expect(continuedTokens.take(tokens.length), tokens);
      final perf = (await engine.getPerformanceContext())!;
      expect(perf.promptEvalTokens, continuedTokens.length - tokens.length);
    });
  });

  group('token capacity validation through the worker', () {
    late LlamaEngine guarded;

    setUpAll(() async {
      guarded = await LlamaEngine.load(
        LlamaModel(ModelSource.path(modelFile.path)),
        params: const LlamaCppModelParams(
          numberOfThreads: 2,
          numberOfThreadsBatch: 2,
          contextSize: 256,
          batchSize: 8,
          microBatchSize: 8,
          gpuLayers: 0,
          preferredBackend: GpuBackend.cpu,
        ),
      );
    });
    tearDownAll(() async => guarded.dispose());

    for (final capacity in [0, -1, 257]) {
      test('rejects $capacity and permits a valid restore', () async {
        const prompt = 'Once upon a time in a quiet land';
        const continued = '$prompt and they';
        final tokens = await guarded.tokenize(prompt);
        await guarded.scoreNextToken(prompt, topK: 1, reusePromptPrefix: false);
        final statePath = '${tmpDir.path}/capacity-$capacity.bin';
        expect(await guarded.stateSaveFile(statePath, tokens: tokens), isTrue);

        await expectLater(
          guarded.stateLoadFile(statePath, tokenCapacity: capacity),
          throwsA(
            isA<LlamaArgumentException>().having(
              (error) => error.message,
              'message',
              allOf(
                contains('tokenCapacity'),
                contains(capacity > 256 ? 'context size (256)' : 'positive'),
              ),
            ),
          ),
        );

        final restored = await guarded.stateLoadFile(
          statePath,
          tokenCapacity: 256,
        );
        expect(restored.tokens, tokens);
        final continuedTokens = await guarded.tokenize(continued);
        await guarded
            .generate(
              continued,
              params: const GenerationParams(
                maxTokens: 1,
                temp: 0,
                reusePromptPrefix: true,
              ),
            )
            .drain<void>();
        final performance = await guarded.getPerformanceContext();
        expect(performance, isNotNull);
        expect(
          performance!.promptEvalTokens,
          inInclusiveRange(1, continuedTokens.length - 1),
          reason: 'the rejected capacity must not poison restored KV reuse',
        );
      });
    }
  });

  test('round-trips an empty token sequence', () async {
    final savePath = '${tmpDir.path}/empty.bin';
    final saved = await engine.stateSaveFile(savePath, tokens: const []);
    expect(saved, isTrue);
    final loaded = await engine.stateLoadFile(savePath, tokenCapacity: 64);
    expect(loaded.tokens, isEmpty);
  });

  test(
    'fresh engine resumes from saved state without re-evaluating the prompt',
    () async {
      const prompt = 'Once upon a time in a land far away';

      // --- Engine A: seed the KV cache and persist it to disk. ---
      final engineA = LlamaEngine(LlamaBackend());
      var engineADisposed = false;
      LlamaEngine? engineB;
      try {
        await engineA.loadModel(
          modelFile.path,
          modelParams: const ModelParams(
            numberOfThreads: 2,
            numberOfThreadsBatch: 2,
            contextSize: 256,
          ),
        );

        final tokens = await engineA.tokenize(prompt);
        await engineA
            .generate(
              prompt,
              params: const GenerationParams(
                maxTokens: 3,
                reusePromptPrefix: true,
              ),
            )
            .drain<void>();
        final perfA = await engineA.getPerformanceContext();
        final fullEvalTokens = perfA?.promptEvalTokens ?? 0;
        expect(
          fullEvalTokens,
          greaterThan(1),
          reason: 'engine A must evaluate the prompt',
        );

        final savePath = '${tmpDir.path}/kv_reuse_fresh.bin';
        expect(await engineA.stateSaveFile(savePath, tokens: tokens), isTrue);

        // Drop engine A so the next decode genuinely starts cold — no
        // warmed KV cache in memory to mask a regression in stateLoadFile.
        await engineA.dispose();
        engineADisposed = true;

        // --- Engine B: cold start, load the persisted state, resume. ---
        engineB = LlamaEngine(LlamaBackend());
        await engineB.loadModel(
          modelFile.path,
          modelParams: const ModelParams(
            numberOfThreads: 2,
            numberOfThreadsBatch: 2,
            contextSize: 256,
          ),
        );

        final loadResult = await engineB.stateLoadFile(
          savePath,
          tokenCapacity: 256,
        );
        expect(
          loadResult.tokens,
          equals(tokens),
          reason: 'loaded tokens must round-trip on a fresh engine',
        );

        // Generate with prompt + a short suffix on the fresh engine. If
        // cachedPromptTokens was seeded by stateLoadFile, only the suffix
        // is decoded; otherwise the full prompt re-evaluates. We use the
        // native n_p_eval counter (returned when > 0) which reflects the
        // actual decode count for this call; the Dart fallback returns
        // the full prompt length so we need at least one suffix token to
        // get a native reading.
        const suffix = ' and they';
        await engineB
            .generate(
              prompt + suffix,
              params: const GenerationParams(
                maxTokens: 3,
                reusePromptPrefix: true,
              ),
            )
            .drain<void>();
        final perfB = await engineB.getPerformanceContext();
        final cachedEvalTokens = perfB?.promptEvalTokens ?? fullEvalTokens;

        expect(
          cachedEvalTokens,
          lessThan(fullEvalTokens),
          reason:
              'fresh-engine generate after stateLoadFile must reuse the '
              'KV prefix; only suffix tokens should be evaluated, not the '
              'full prompt',
        );
      } finally {
        // Dispose explicitly; do not use addTearDown to avoid a
        // double-dispose hang on the (already-disposed) engineA.
        if (engineB != null) {
          await engineB.dispose();
        }
        if (!engineADisposed) {
          await engineA.dispose();
        }
      }
    },
  );

  test(
    'exact-prompt resume samples without re-decoding the cached prefix',
    () async {
      const prompt = 'Once upon a time in a small village';

      final engineA = LlamaEngine(LlamaBackend());
      var engineADisposed = false;
      LlamaEngine? engineB;
      try {
        await engineA.loadModel(
          modelFile.path,
          modelParams: const ModelParams(
            numberOfThreads: 2,
            numberOfThreadsBatch: 2,
            contextSize: 256,
          ),
        );

        final tokens = await engineA.tokenize(prompt);
        await engineA
            .generate(
              prompt,
              params: const GenerationParams(
                maxTokens: 2,
                reusePromptPrefix: true,
              ),
            )
            .drain<void>();

        final savePath = '${tmpDir.path}/exact_match.bin';
        expect(await engineA.stateSaveFile(savePath, tokens: tokens), isTrue);
        await engineA.dispose();
        engineADisposed = true;

        engineB = LlamaEngine(LlamaBackend());
        await engineB.loadModel(
          modelFile.path,
          modelParams: const ModelParams(
            numberOfThreads: 2,
            numberOfThreadsBatch: 2,
            contextSize: 256,
          ),
        );

        await engineB.stateLoadFile(savePath, tokenCapacity: 256);

        // Re-issue the EXACT same prompt — reusedPrefix == nTokens. The
        // exact-match branch must NOT clear the restored KV cache; only the
        // final token is re-decoded so the sampler has fresh logits. We
        // assert this by checking that the native prompt-eval token count
        // is below the full prompt length (it should be 1, but allow slack
        // for the Dart fallback path).
        await engineB
            .generate(
              prompt,
              params: const GenerationParams(
                maxTokens: 2,
                reusePromptPrefix: true,
              ),
            )
            .drain<void>();
        final perf = await engineB.getPerformanceContext();
        final evalTokens = perf?.promptEvalTokens ?? tokens.length;
        expect(
          evalTokens,
          lessThan(tokens.length),
          reason:
              'exact-match resume must re-decode at most one trailing token, '
              'not the full restored prefix',
        );
      } finally {
        if (engineB != null) {
          await engineB.dispose();
        }
        if (!engineADisposed) {
          await engineA.dispose();
        }
      }
    },
  );
}
