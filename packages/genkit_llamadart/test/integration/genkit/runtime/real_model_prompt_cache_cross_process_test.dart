@TestOn('vm')
@Tags(['real-model', 'prompt-cache-model'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:genkit_llamadart/genkit_llamadart.dart';
import 'package:llamadart/llamadart.dart' as llama;
import 'package:test/test.dart';

import '../test_support/real_model_test_support.dart';
import 'test_support/prompt_cache_export_worker.dart';

const _sampling = GenerationParams(maxTokens: 8, temp: 0, seed: 42);
const _independentPrompt = 'The planets of the solar system are';

void main() {
  test('cross-process export skips prefill with greedy parity', () async {
    if (Platform.environment['LLAMADART_RUN_PROMPT_CACHE_PROOF'] != '1') {
      markTestSkipped(
        'Set LLAMADART_RUN_PROMPT_CACHE_PROOF=1 for native qualification.',
      );
      return;
    }
    final path = await resolveIntegrationModelPath();
    if (path == null) return;
    final directory = await Directory.systemTemp.createTemp(
      'genkit-cache-proof-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final exported = File('${directory.path}/cache.bin');
    final child = await Process.run(Platform.resolvedExecutable, [
      'run',
      'test/integration/genkit/runtime/test_support/prompt_cache_export_worker.dart',
      path,
      exported.path,
    ]);
    expect(
      child.exitCode,
      0,
      reason: 'The export process must complete successfully.',
    );
    final receiptLine = LineSplitter.split(
      child.stdout as String,
    ).singleWhere((line) => line.startsWith('{"pid":'));
    final receipt = jsonDecode(receiptLine) as Map<String, dynamic>;
    expect(receipt['pid'], isNot(pid));
    final bytes = await exported.readAsBytes();

    final observer = _Observer();
    LlamaDartRuntimePool makePool({
      int contextSize = 512,
      int maxBytes = 64 * 1024 * 1024,
      bool export = true,
      String? model,
    }) {
      final pool = LlamaDartRuntimePool(
        model: crossProcessModel(model ?? path, contextSize: contextSize),
        enablePromptCache: true,
        enablePromptCacheExport: export,
        maxPromptCacheBytes: maxBytes,
        observers: [observer],
      );
      addTearDown(pool.close);
      return pool;
    }

    final pool = makePool();
    final a = await pool.open();
    final b = await pool.open();
    final imported = await a.importPromptCache(
      bytes,
      prompt: crossProcessPrompt,
    );
    expect(imported.tokenCount, receipt['tokenCount']);
    final bBefore = await b.scoreNextToken(
      _independentPrompt,
      topK: 1,
      reusePromptPrefix: false,
    );
    final resumed = await a.generateFromCache(imported, params: _sampling);
    final restoredTokens = observer.last!.usage!.cachedPromptTokens;
    expect(restoredTokens, imported.tokenCount - 1);
    final baseline = await a.generate(
      crossProcessPrompt,
      params: _sampling.copyWith(reusePromptPrefix: false),
    );
    final coldTokens = observer.last!.usage!.cachedPromptTokens;
    expect(coldTokens, 0);
    expect(resumed, isNotEmpty);
    expect(resumed, baseline);

    final badState = throwsA(
      isA<LlamaStateException>().having(
        (error) => error.toString(),
        'redacted',
        allOf(
          isNot(contains(path)),
          isNot(contains(directory.path)),
          isNot(contains(crossProcessPrompt)),
        ),
      ),
    );
    await expectLater(
      a.importPromptCache(bytes, prompt: _independentPrompt),
      badState,
    );
    expect(a.isClosed, isTrue);
    final bAfter = await b.scoreNextToken(_independentPrompt, topK: 1);
    expect(bAfter.top.single.token, bBefore.top.single.token);

    final reopened = await pool.open();
    final corrupt = Uint8List.fromList(bytes)..last ^= 1;
    await expectLater(
      reopened.importPromptCache(corrupt, prompt: crossProcessPrompt),
      badState,
    );
    final altered = await File(path).copy('${directory.path}/altered.gguf');
    await altered.writeAsBytes([0], mode: FileMode.append, flush: true);
    for (final incompatiblePool in [
      makePool(contextSize: 256),
      makePool(model: altered.path),
      makePool(maxBytes: 1),
    ]) {
      final owner = await incompatiblePool.open();
      await expectLater(
        owner.importPromptCache(bytes, prompt: crossProcessPrompt),
        badState,
      );
      expect(owner.isClosed, isTrue);
    }
    final disabled = await makePool(export: false).open();
    await expectLater(
      disabled.importPromptCache(bytes, prompt: crossProcessPrompt),
      throwsA(isA<LlamaUnsupportedException>()),
    );
    expect(disabled.isClosed, isFalse);

    receipt.remove('pid');
    print(
      'Cross-process prompt cache: ${jsonEncode(receipt)}, '
      'restored tokens=$restoredTokens, cold tokens=$coldTokens, exact parity.',
    );
  }, timeout: const Timeout(Duration(minutes: 5)));

  test(
    'split GGUF refuses export with both original and renamed first shards',
    () async {
      final splitter = Platform.environment['LLAMADART_GGUF_SPLIT'];
      if (Platform.environment['LLAMADART_RUN_PROMPT_CACHE_PROOF'] != '1' ||
          splitter == null ||
          splitter.isEmpty) {
        markTestSkipped(
          'Set the prompt-cache proof flag and LLAMADART_GGUF_SPLIT.',
        );
        return;
      }
      final path = await resolveIntegrationModelPath();
      if (path == null) return;
      final directory = await Directory.systemTemp.createTemp(
        'genkit-cache-split-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final split = await Process.run(splitter, [
        '--split-max-tensors',
        '96',
        '--no-tensor-first-split',
        path,
        '${directory.path}/model',
      ]);
      expect(
        split.exitCode,
        0,
        reason: 'The GGUF fixture must split successfully.',
      );
      final shards =
          (await directory
                .list()
                .where((item) => item.path.endsWith('.gguf'))
                .toList())
            ..sort((a, b) => a.path.compareTo(b.path));
      expect(shards.length, greaterThan(1));
      final first = File(shards.first.path);
      final second = File(shards[1].path);
      final firstBytes = await first.readAsBytes();
      final renamed = await first.copy('${directory.path}/renamed.gguf');
      final unsupported = throwsA(
        isA<LlamaUnsupportedException>().having(
          (error) => error.toString(),
          'redacted',
          isNot(contains(directory.path)),
        ),
      );

      LlamaDartRuntimePool makePool(String path, {required bool export}) {
        final pool = LlamaDartRuntimePool(
          model: crossProcessModel(path),
          enablePromptCache: true,
          enablePromptCacheExport: export,
        );
        addTearDown(pool.close);
        return pool;
      }

      final sameProcess = await makePool(first.path, export: false).open();
      final cache = await sameProcess.cachePrompt(crossProcessPrompt);
      expect(cache.tokenCount, greaterThan(0));
      await sameProcess.close();
      await expectLater(makePool(first.path, export: true).open(), unsupported);
      await second.writeAsBytes([1], mode: FileMode.append, flush: true);
      expect(await first.readAsBytes(), firstBytes);
      await expectLater(makePool(first.path, export: true).open(), unsupported);
      await expectLater(
        makePool(renamed.path, export: true).open(),
        unsupported,
      );
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

final class _Observer extends llama.LlamaEngineObserver {
  llama.LlamaOperationResult? last;
  @override
  llama.LlamaOperationObserver onStart(llama.LlamaOperation operation) =>
      _Operation(this);
}

final class _Operation extends llama.LlamaOperationObserver {
  _Operation(this.owner);
  final _Observer owner;
  @override
  void onEnd(llama.LlamaOperationResult result) => owner.last = result;
}
