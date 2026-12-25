@TestOn('vm')
@Tags(['real-model', 'prompt-cache-model'])
library;

import 'dart:async';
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
    'native cache saves retry the quota after either disposal order',
    () async {
      if (Platform.environment['LLAMADART_RUN_PROMPT_CACHE_PROOF'] != '1') {
        markTestSkipped('Set the prompt-cache proof flag.');
        return;
      }
      final path = await resolveIntegrationModelPath();
      if (path == null) return;
      final observer = _Observer();
      final pool = LlamaDartRuntimePool(
        model: crossProcessModel(path),
        enablePromptCache: true,
        maxPromptCaches: 1,
        observers: [observer],
      );
      addTearDown(pool.close);
      final owner = await pool.open();
      final original = await owner.cachePrompt(crossProcessPrompt);
      final started = Completer<void>();
      observer.onTextStart = started.complete;
      observer.onTextEnd = original.dispose;
      final generating = owner.generateFromCache(original, params: _sampling);
      await started.future;
      final queuedSave = owner.cachePrompt(_independentPrompt);
      expect(await generating, isNotEmpty);
      final replacement = await queuedSave;
      expect(original.isDisposed, isTrue);
      expect(owner.isClosed, isFalse);

      final sameTick = owner.cachePrompt(crossProcessPrompt);
      replacement.dispose();
      expect((await sameTick).tokenCount, original.tokenCount);
      expect(owner.isClosed, isFalse);
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'split GGUF refuses export while merged GGUF with zero split count works',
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
      final merged = File('${directory.path}/merged.gguf');
      final merge = await Process.run(splitter, [
        '--merge',
        first.path,
        merged.path,
      ]);
      expect(
        merge.exitCode,
        0,
        reason: 'The GGUF fixture must merge successfully.',
      );
      await _expectMergedSplitCountZero(merged);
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
        throwsA(
          isA<LlamaStateException>().having(
            (error) => error.toString(),
            'redacted',
            isNot(contains(directory.path)),
          ),
        ),
      );
      final mergedOwner = await makePool(merged.path, export: true).open();
      final exported = await mergedOwner.cachePrompt(crossProcessPrompt);
      final restored = await mergedOwner.importPromptCache(
        exported.exportBytes(),
        prompt: crossProcessPrompt,
      );
      expect(restored.tokenCount, cache.tokenCount);
      expect(
        await mergedOwner.generateFromCache(restored, params: _sampling),
        isNotEmpty,
      );
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

Future<void> _expectMergedSplitCountZero(File merged) async {
  final file = await merged.open();
  try {
    final metadata = await file.read(16 * 1024 * 1024);
    const key = 'split.count';
    final offset = latin1.decode(metadata).indexOf(key);
    expect(offset, inInclusiveRange(8, metadata.length - key.length - 6));
    final data = ByteData.sublistView(metadata);
    expect(data.getUint64(offset - 8, Endian.little), key.length);
    final field = offset + key.length;
    expect(data.getUint32(field, Endian.little), 2); // GGUF_TYPE_UINT16
    expect(data.getUint16(field + 4, Endian.little), 0);
  } finally {
    await file.close();
  }
}

final class _Observer extends llama.LlamaEngineObserver {
  llama.LlamaOperationResult? last;
  void Function()? onTextStart;
  void Function()? onTextEnd;

  @override
  llama.LlamaOperationObserver onStart(llama.LlamaOperation operation) {
    final text = operation is llama.LlamaTextCompletionOperation;
    if (text) onTextStart?.call();
    return _Operation(this, text ? onTextEnd : null);
  }
}

final class _Operation extends llama.LlamaOperationObserver {
  _Operation(this.owner, this.onComplete);
  final _Observer owner;
  final void Function()? onComplete;

  @override
  void onEnd(llama.LlamaOperationResult result) {
    owner.last = result;
    onComplete?.call();
  }
}
