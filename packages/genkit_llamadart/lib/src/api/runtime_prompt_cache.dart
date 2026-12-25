part of 'runtime_owner.dart';

/// Cache of one evaluated raw prompt, owned by one pool.
///
/// Created by [LlamaDartRuntimePromptCache.cachePrompt] or
/// [LlamaDartRuntimePromptCache.importPromptCache]. A handle survives owner
/// close. Export is opt-in and contains sensitive prompt tokens and model state.
final class LlamaDartPromptCache {
  LlamaDartPromptCache._(
    this._pool,
    this._prompt,
    this._identity,
    this._stateIdentity,
    List<int> tokens,
    List<int> bytes,
  ) : tokenCount = tokens.length,
      _tokens = List<int>.unmodifiable(tokens),
      _bytes = Uint8List.fromList(bytes).asUnmodifiableView();

  final LlamaDartRuntimePool _pool;
  String? _prompt;
  final String _identity;
  llama.LlamaStateIdentity? _stateIdentity;
  List<int>? _tokens;
  Uint8List? _bytes;

  /// Number of evaluated prompt tokens, including tokenizer special tokens.
  final int tokenCount;

  /// Whether this handle has released its retained prompt and native state.
  bool get isDisposed => _bytes == null;

  /// Returns a fresh, versioned byte envelope without filesystem access.
  ///
  /// Requires [LlamaDartRuntimePool.enablePromptCacheExport] and a live handle.
  /// The unencrypted bytes include token IDs and model state that can reveal
  /// the prompt. The checksum detects accidental damage. Protect the export as
  /// sensitive prompt data and import only data your app stored and protected.
  Uint8List exportBytes() {
    if (!_pool.enablePromptCacheExport) throw _exportDisabled();
    final identity = _stateIdentity;
    if (identity == null || isDisposed) {
      throw llama.LlamaStateException('The prompt cache has been disposed.');
    }
    return PromptCacheEnvelope.encode(
      modelSha256: _identity,
      identity: identity,
      tokens: _tokens!,
      stateBytes: _bytes!,
    );
  }

  /// Releases retained state and pool admission; terminal and idempotent.
  ///
  /// Already active operations settle with their own immutable byte reference.
  /// Queued or later operations reject a disposed handle. Pool close disposes
  /// every retained handle after its owners settle.
  void dispose() {
    final bytes = _bytes;
    if (bytes == null) return;
    _bytes = null;
    _prompt = null;
    _tokens = null;
    _stateIdentity = null;
    _pool._promptCaches.remove(this);
    _pool._promptCacheBytes -= bytes.length;
  }

  @override
  String toString() =>
      'LlamaDartPromptCache(tokenCount: $tokenCount, disposed: $isDisposed)';
}

/// Raw-prompt cache operations on independently owned native contexts.
extension LlamaDartRuntimePromptCache on LlamaDartRuntimeOwner {
  /// Evaluates [prompt] afresh and caches its settled native KV state.
  ///
  /// Requires [LlamaDartRuntimePool.enablePromptCache], the default native
  /// runtime, state/scoring support, immutable GGUF bytes and no projector/LoRA.
  /// Runs in the owner's queue; limits and fresh probes precede temporary file
  /// access. A handle is published only after successful evaluation, native save,
  /// bounded read and cleanup. Cancellation/failure publishes no handle and
  /// closes the uncertain owner. Temporary files are deleted before return.
  Future<LlamaDartPromptCache> cachePrompt(
    String prompt, {
    genkit.CancellationToken? cancellation,
  }) {
    if (prompt.isEmpty) {
      throw ArgumentError('The raw prompt must not be empty.');
    }
    return _run((_) async {
      final runtime = _promptCacheRuntime();
      final pool = _pool;
      if (pool._promptCaches.length + pool._pendingPromptCaches >=
          pool.maxPromptCaches) {
        throw llama.LlamaStateException(
          'The prompt cache handle limit is reached.',
        );
      }
      pool._pendingPromptCaches++;
      try {
        await _verifyPromptModel();
        final stateIdentity = _stateIdentity == null
            ? null
            : await _currentStateIdentity(runtime);
        final saved = await withPromptCacheFile((path) async {
          final tokens = await runtime.savePromptCache(prompt, path);
          final bytes = await readPromptCache(path, pool.maxPromptCacheBytes);
          return (tokens, bytes);
        });
        _checkCancellation(cancellation);
        _checkPromptCacheByteBudget(saved.$2.length);
        final cache = LlamaDartPromptCache._(
          pool,
          prompt,
          _modelIdentity!,
          stateIdentity,
          saved.$1,
          saved.$2,
        );
        pool._promptCaches.add(cache);
        pool._promptCacheBytes += saved.$2.length;
        return cache;
      } finally {
        pool._pendingPromptCaches--;
      }
    }, cancellation: cancellation);
  }

  /// Verifies and retains a cache for the same [prompt] in this owner's pool.
  ///
  /// Requires an export-enabled pool, the same immutable GGUF and compatible
  /// native build, session format and context. Accepted input is copied at
  /// submission and verified in the owner's queue without loading its KV state.
  /// Invalid input found during verification faults the owner.
  ///
  /// Bytes contain unencrypted prompt token IDs and model state that can reveal
  /// the prompt. The checksum detects accidental damage. Import only data your
  /// application stored and protected. Native loading is not hardened against
  /// hostile data. Keep the prompt and envelope out of logs and telemetry.
  Future<LlamaDartPromptCache> importPromptCache(
    Uint8List bytes, {
    required String prompt,
    genkit.CancellationToken? cancellation,
  }) {
    if (bytes.isEmpty) {
      throw ArgumentError('Prompt cache bytes must not be empty.');
    }
    if (prompt.isEmpty) {
      throw ArgumentError('The raw prompt must not be empty.');
    }
    final pool = _pool;
    final admissionError = _submissionError();
    if (admissionError != null) return Future.error(admissionError);
    if (!pool.enablePromptCacheExport) return Future.error(_exportDisabled());
    if (cancellation?.isCancelled ?? false) return Future.error(_cancelled());
    if (bytes.length - kMaxPromptCacheEnvelopeOverheadBytes >
        pool.maxPromptCacheBytes) {
      return Future.error(
        llama.LlamaStateException('The prompt cache envelope is oversized.'),
      );
    }
    if (pool._promptCaches.length + pool._pendingPromptCaches >=
        pool.maxPromptCaches) {
      return Future.error(
        llama.LlamaStateException('The prompt cache handle limit is reached.'),
      );
    }

    pool._pendingPromptCaches++;
    Uint8List? snapshot;
    try {
      snapshot = Uint8List.fromList(bytes);
    } catch (_) {
      pool._pendingPromptCaches--;
      return Future.error(
        llama.LlamaStateException('Unable to copy the prompt cache envelope.'),
      );
    }
    void release() {
      if (snapshot == null) return;
      snapshot = null;
      pool._pendingPromptCaches--;
    }

    final stopQueuedCancellation = cancellation?.onCancel(release);
    LlamaDartPromptCache? published;
    return _run((_) async {
          stopQueuedCancellation?.call();
          final runtime = _promptCacheRuntime();
          final envelope = PromptCacheEnvelope.decode(
            snapshot!,
            maxStateBytes: pool.maxPromptCacheBytes,
          );
          _checkPromptCacheByteBudget(envelope.stateBytes.length);
          final currentIdentity = await _currentStateIdentity(runtime);
          if (!currentIdentity.matches(envelope.identity)) {
            throw llama.LlamaStateException(
              'The prompt cache context does not match.',
            );
          }
          await _verifyPromptModel();
          if (envelope.modelSha256 != _modelIdentity) {
            throw llama.LlamaStateException(
              'The prompt cache model does not match.',
            );
          }
          final tokens = await runtime.tokenize(prompt, addSpecial: true);
          if (!_samePromptTokens(tokens, envelope.tokens)) {
            throw llama.LlamaStateException(
              'The raw prompt does not match the cache.',
            );
          }
          _checkCancellation(cancellation);
          _checkPromptCacheByteBudget(envelope.stateBytes.length);
          final cache = LlamaDartPromptCache._(
            pool,
            prompt,
            envelope.modelSha256,
            currentIdentity,
            envelope.tokens,
            envelope.stateBytes,
          );
          release();
          pool._promptCaches.add(cache);
          pool._promptCacheBytes += envelope.stateBytes.length;
          published = cache;
          return cache;
        }, cancellation: cancellation)
        .then(
          (cache) => cache,
          onError: (Object error, StackTrace stack) {
            published?.dispose();
            Error.throwWithStackTrace(error, stack);
          },
        )
        .whenComplete(() {
          stopQueuedCancellation?.call();
          release();
        });
  }

  /// Restores [cache] and generates from its original raw prompt atomically.
  ///
  /// The handle must be live and from this same pool/model/build/context, with
  /// no adapters applied to this owner. No arbitrary path or client identity is
  /// accepted. Returned tokens are checked before inference. Exact sampler
  /// continuation is unavailable: native restore re-evaluates the final token
  /// for logits; automatic batching can change greedy output. Use cache reuse
  /// for a prompt evaluation optimization, never exact chat recovery.
  ///
  /// [params] must enable prefix reuse and disable speculation. Temporary state
  /// files are removed before generation. Cancellation/failure closes this
  /// owner; other owners and valid handles remain independent.
  Future<String> generateFromCache(
    LlamaDartPromptCache cache, {
    llama.GenerationParams params = const llama.GenerationParams(),
    genkit.CancellationToken? cancellation,
  }) {
    if (!params.reusePromptPrefix ||
        params.speculativeDecoding ||
        params.speculativeDecodingConfig != null) {
      throw ArgumentError(
        'Cached generation requires prefix reuse without speculation.',
      );
    }
    return _run((_) async {
      final runtime = _promptCacheRuntime();
      final identity = cache._stateIdentity;
      if (!identical(cache._pool, _pool) ||
          cache.isDisposed ||
          cache._identity != _modelIdentity ||
          (identity != null && !(_stateIdentity?.matches(identity) ?? false))) {
        throw llama.LlamaStateException(
          'The prompt cache is unavailable or incompatible with this owner.',
        );
      }
      final bytes = cache._bytes!;
      final prompt = cache._prompt!;
      final expectedTokens = cache._tokens!;
      await _verifyPromptModel();
      await withPromptCacheFile((path) async {
        await writePromptCache(path, bytes);
        final tokens = await runtime.loadPromptCache(path, cache.tokenCount);
        if (!_samePromptTokens(tokens, expectedTokens)) {
          throw llama.LlamaStateException(
            'Restored prompt tokens do not match the cached evaluation.',
          );
        }
      });
      _checkCancellation(cancellation);
      _generating = true;
      try {
        return await runtime.generate(prompt, params: params).join();
      } finally {
        _generating = false;
      }
    }, cancellation: cancellation);
  }

  Future<llama.LlamaStateIdentity> _currentStateIdentity(
    LlamaEngineRuntime runtime,
  ) async {
    final current = await runtime.stateIdentity();
    if (!(_stateIdentity?.matches(current) ?? false)) {
      throw llama.LlamaStateException(
        'The prompt cache context identity changed.',
      );
    }
    return current;
  }

  void _checkPromptCacheByteBudget(int bytes) {
    if (bytes > _pool.maxPromptCacheBytes - _pool._promptCacheBytes) {
      throw llama.LlamaStateException(
        'The pool prompt cache byte limit is reached.',
      );
    }
  }

  LlamaEngineRuntime _promptCacheRuntime() {
    _pool._checkPromptCacheConfiguration();
    if (_adaptersChanged ||
        _runtime is! LlamaEngineRuntime ||
        !(_runtime as LlamaEngineRuntime).supportsPromptCache) {
      throw llama.LlamaUnsupportedException(
        'This owner cannot cache raw prompts after adapter changes or without native state/scoring support.',
      );
    }
    return _runtime as LlamaEngineRuntime;
  }

  Future<void> _verifyPromptModel() async {
    if (_modelIdentity == null ||
        await promptModelIdentity(_pool._model.modelPath) != _modelIdentity) {
      throw llama.LlamaStateException(
        'The immutable prompt-cache model identity changed.',
      );
    }
  }
}

llama.LlamaUnsupportedException
_exportDisabled() => llama.LlamaUnsupportedException(
  'Prompt cache export and import require enablePromptCacheExport: true on the pool.',
);

bool _samePromptTokens(List<int> actual, List<int> expected) {
  if (actual.length != expected.length) return false;
  for (var i = 0; i < expected.length; i++) {
    if (actual[i] != expected[i]) return false;
  }
  return true;
}
