part of 'llama_cpp_service.dart';

final class _ScheduledGeneration {
  _ScheduledGeneration({
    required this.run,
    required this.tokens,
    required this.promptLength,
    required this.prefillOnly,
    required this.reusePrompt,
    required this.onLimit,
    required this.onUsage,
  }) {
    output.onCancel = () => abandoned = true;
  }

  final _LlamaGenerationRun run;
  final Pointer<Int32> tokens;
  final int promptLength;
  final bool prefillOnly;
  final bool reusePrompt;
  final void Function(BackendGenerationLimit)? onLimit;
  final void Function(
    ({int promptTokens, int cachedPromptTokens, int completionTokens}),
  )
  onUsage;
  final output = StreamController<List<int>>();
  _LlamaSequenceState? slot;
  int? nextToken;
  int cached = 0;
  int promptEvaluated = 0;
  int promptMicros = 0;
  int evalMicros = 0;
  bool abandoned = false;

  bool get cancelled => abandoned || run.cancelToken.value == 1;

  int get promptTokensIngested => cached + promptEvaluated;

  int commonPrefix(_LlamaSequenceState sequence) {
    final candidate = sequence.cachedPromptTokens;
    if (candidate == null || !reusePrompt) return 0;
    final limit = math.min(candidate.length, promptLength);
    var length = 0;
    while (length < limit && candidate[length] == tokens[length]) {
      length++;
    }
    return length;
  }
}

final class _SequenceScheduler {
  _SequenceScheduler({
    required this.context,
    required this.batch,
    required this.logicalBatchSize,
    required this.promptChunkSize,
  });

  final _LlamaContextWrapper context;
  final llama_batch batch;
  final int logicalBatchSize;
  final int promptChunkSize;
  final _pending = <_ScheduledGeneration>[];
  final _active = <_ScheduledGeneration>[];
  bool _running = false;
  bool _stopping = false;
  bool _preferPrompt = true;

  LlamaCppObjectCalls get _calls => context._calls;

  Stream<List<int>> add(_ScheduledGeneration generation) {
    if (_stopping) {
      throw LlamaStateException('The parallel generation context is stopping.');
    }
    final live = [
      ..._active.where((run) => !run.cancelled),
      ..._pending.where((run) => !run.cancelled),
    ];
    if (live.length >= context._sequences.length) {
      throw LlamaStateException(
        'All ${context._sequences.length} parallel generation slots are in use.',
      );
    }
    _pending.add(generation);
    if (!_running) unawaited(_run());
    return generation.output.stream;
  }

  void cancel() => _stopping = true;

  Future<void> _run() async {
    _running = true;
    try {
      while (_active.isNotEmpty || _pending.isNotEmpty) {
        _dropCancelled(_pending);
        _dropCancelled(_active);
        if (_active.isEmpty && _pending.isEmpty) break;

        _calls.failures.ensureUsable(context.pointer, 'This context');
        _admit();
        final decoding = _active.where((run) => run.nextToken != null).toList();
        final ingesting = _active
            .where((run) => run.nextToken == null)
            .firstOrNull;
        if (ingesting != null && (_preferPrompt || decoding.isEmpty)) {
          _decodePrompt(ingesting);
          _preferPrompt = false;
        } else {
          _decodeTokens(decoding);
          _preferPrompt = true;
        }

        // ReceivePort requests run on the event queue, not the microtask queue.
        await Future<void>.delayed(Duration.zero);
      }
    } catch (error, stack) {
      for (final generation in [..._active, ..._pending]) {
        generation.slot?.invalidatePromptCache();
        _fail(generation, error, stack);
      }
    } finally {
      _running = false;
    }
  }

  void _dropCancelled(List<_ScheduledGeneration> generations) {
    for (final generation in generations.toList()) {
      if (_stopping || generation.cancelled) {
        _postProcess(generation, () {
          generation.run.stopWithoutLimit();
          if (!generation.abandoned &&
              generation.slot != null &&
              generation.promptTokensIngested < generation.promptLength) {
            _rememberPrompt(generation);
          }
          _finish(generation);
        });
      }
    }
  }

  void _admit() {
    while (_pending.isNotEmpty && _active.length < context._sequences.length) {
      final generation = _pending.removeAt(0);
      final occupied = _active.map((run) => run.slot!.id).toSet();
      var bestPrefix = -1;
      for (final slot in context._sequences) {
        if (occupied.contains(slot.id)) continue;
        final prefix = generation.commonPrefix(slot);
        final preservesCache =
            prefix == 0 &&
            bestPrefix == 0 &&
            slot.cachedPromptTokens?.isNotEmpty != true &&
            generation.slot?.cachedPromptTokens?.isNotEmpty == true;
        if (prefix > bestPrefix || preservesCache) {
          bestPrefix = prefix;
          generation.slot = slot;
        }
      }
      _active.add(generation);
      final sequence = generation.slot!;
      sequence.invalidatePromptCache();

      final memory = _sequenceMemory();
      var retained = bestPrefix == generation.promptLength ? 0 : bestPrefix;
      if (retained > 0 &&
          !llama_memory_seq_rm(memory, sequence.id, retained, -1)) {
        retained = 0;
      }
      if (retained == 0) _clearSequence(memory, sequence);
      generation.cached = retained;
      generation.run.currentPosition = retained;
    }
  }

  void _decodePrompt(_ScheduledGeneration generation) {
    final run = generation.run;
    final first = run.currentPosition;
    final count = math.min(
      generation.promptLength - first,
      math.min(
        promptChunkSize,
        logicalBatchSize - generation.promptEvaluated % logicalBatchSize,
      ),
    );
    final last = first + count;
    final finalChunk = last == generation.promptLength;
    batch.n_tokens = count;
    for (var index = 0; index < count; index++) {
      _writeRow(
        index,
        generation.tokens[first + index],
        first + index,
        generation.slot!.id,
        logits: finalChunk && index == count - 1,
      );
    }

    final tick = Stopwatch()..start();
    final status = _calls.decode(context.pointer, batch);
    generation.promptMicros += tick.elapsedMicroseconds;
    if (status != 0) {
      _fail(generation, LlamaInferenceException('Initial decode failed.'));
      return;
    }

    run.currentPosition = last;
    generation.promptEvaluated += count;
    if (finalChunk) {
      _postProcess(generation, () {
        _rememberPrompt(generation);
        if (generation.prefillOnly) {
          _finish(generation);
        } else {
          _sample(generation, count - 1);
        }
      });
    }
  }

  void _rememberPrompt(_ScheduledGeneration generation) {
    generation.slot!.cachedPromptTokens = List<int>.of(
      generation.tokens.asTypedList(generation.promptTokensIngested),
      growable: false,
    );
  }

  void _decodeTokens(List<_ScheduledGeneration> generations) {
    generations = generations.where(_shiftIfFull).toList();
    if (generations.isEmpty) return;
    final ordered = generations.length > 1
        ? ([...generations]..sort((a, b) => a.slot!.id.compareTo(b.slot!.id)))
        : generations;
    batch.n_tokens = ordered.length;
    for (final (index, generation) in ordered.indexed) {
      _writeRow(
        index,
        generation.nextToken!,
        generation.run.currentPosition,
        generation.slot!.id,
        logits: true,
      );
    }

    final tick = Stopwatch()..start();
    final decode = _decodeGenerationBatch(
      _calls,
      context.pointer,
      batch,
      isCancelled: () => _stopping || ordered.every((run) => run.cancelled),
    );
    final elapsed = tick.elapsedMicroseconds;
    for (final (index, generation) in ordered.indexed) {
      generation.evalMicros += elapsed;
      _postProcess(generation, () {
        if (decode.completed) {
          generation.run.currentPosition++;
          _sample(generation, index);
        } else {
          generation.slot!.invalidatePromptCache();
          generation.run.stopWithoutLimit();
          _finish(
            generation,
            failure: _stopping || generation.cancelled ? null : decode.failure,
          );
        }
      });
    }
    final failure = decode.failure;
    if (failure != null) {
      try {
        _calls.failures.ensureUsable(context.pointer, 'This context');
      } on LlamaStateException {
        Error.throwWithStackTrace(failure.error, failure.stack);
      }
    }
  }

  bool _shiftIfFull(_ScheduledGeneration generation) {
    _postProcess(
      generation,
      () => generation.run.shiftIfFull(generation.slot!),
    );
    return _active.contains(generation);
  }

  void _writeRow(
    int index,
    int token,
    int position,
    int slot, {
    required bool logits,
  }) {
    batch.token[index] = token;
    batch.pos[index] = position;
    batch.n_seq_id[index] = 1;
    batch.seq_id[index][0] = slot;
    batch.logits[index] = logits ? 1 : 0;
  }

  void _sample(_ScheduledGeneration generation, int index) {
    final run = generation.run;
    if (generation.cancelled) {
      run.stopWithoutLimit();
      _finish(generation);
      return;
    }
    if (!run.canSample()) {
      run.reportLimit(generation.onLimit, index: index);
      _finish(generation);
      return;
    }

    final sampled = run.sample(index);
    if (sampled != null && sampled.visible.isNotEmpty) {
      generation.output.add(sampled.visible);
    }
    if (sampled == null || run.isStopped) {
      run.stopWithoutLimit();
      _finish(generation);
    } else {
      generation.nextToken = sampled.token;
    }
  }

  void _finish(
    _ScheduledGeneration generation, {
    _GenerationDecodeFailure? failure,
  }) {
    if (!generation.abandoned) {
      final tail = generation.run.finish();
      if (tail.isNotEmpty) generation.output.add(tail);
      final prompt = generation.promptTokensIngested;
      final completion = generation.run.generatedTokens;
      generation.onUsage((
        promptTokens: prompt,
        cachedPromptTokens: generation.cached,
        completionTokens: completion,
      ));
      context.resetLastPerf();
      context.lastPerfPromptEvalMs = generation.promptMicros / 1000.0;
      context.lastPerfPromptEvalTokens = prompt;
      context.lastPerfExactPromptEvalTokens = generation.promptEvaluated;
      context.lastPerfEvalMs = generation.evalMicros / 1000.0;
      context.lastPerfDecodeMs = context.lastPerfEvalMs;
      context.lastPerfEvalTokens = completion;
      context.lastPerfSampleCount = completion;
      context.lastPerfSampleMs = generation.run.sampleMicros / 1000.0;
      context.performanceAvailable = true;
    }
    if (failure != null) {
      _fail(generation, failure.error, failure.stack);
      return;
    }
    _pending.remove(generation);
    _active.remove(generation);
    unawaited(generation.output.close());
  }

  void _postProcess(_ScheduledGeneration generation, void Function() action) {
    try {
      action();
    } catch (error, stack) {
      try {
        _calls.failures.ensureUsable(context.pointer, 'This context');
        _calls.failures.ensureUsable(generation.run.vocab, 'This model');
      } on LlamaStateException {
        Error.throwWithStackTrace(error, stack);
      }
      final sequence = generation.slot;
      if (sequence != null) {
        sequence.invalidatePromptCache();
        _clearSequence(_sequenceMemory(), sequence);
      }
      _fail(generation, error, stack);
    }
  }

  llama_memory_t _sequenceMemory() {
    // Refresh the exit-teardown settle window before reading or editing KV.
    _calls.synchronize(context.pointer);
    final memory = llama_get_memory(context.pointer);
    if (memory == nullptr) {
      throw LlamaContextException('Parallel generation requires KV memory.');
    }
    return memory;
  }

  void _clearSequence(llama_memory_t memory, _LlamaSequenceState sequence) {
    if (!llama_memory_seq_rm(memory, sequence.id, -1, -1)) {
      throw LlamaContextException(
        'Failed to clear KV for generation sequence ${sequence.id}.',
      );
    }
    sequence.resetMemory();
  }

  void _fail(
    _ScheduledGeneration generation,
    Object error, [
    StackTrace? stack,
  ]) {
    _pending.remove(generation);
    _active.remove(generation);
    if (!generation.abandoned) generation.output.addError(error, stack);
    unawaited(generation.output.close());
  }
}
