@JS()
library;

import 'dart:js_interop';

/// JS bridge constructor for llama.cpp WebGPU runtime.
@JS('LlamaWebGpuBridge')
extension type LlamaWebGpuBridge._(JSObject _) implements JSObject {
  /// Creates a bridge instance.
  external factory LlamaWebGpuBridge([WebGpuBridgeConfig? config]);

  /// Initializes the selected core before any model request.
  external JSPromise<JSAny?>? preflightCore();

  /// Whether the instance advertises fetch-backed abort support. A worker
  /// reports false until its handshake completes.
  external JSAny? supportsRemoteFetchAbort();

  /// Loads a GGUF model from a URL.
  external JSPromise<JSAny?>? loadModelFromUrl(
    String url, [
    WebGpuLoadModelOptions? options,
  ]);

  /// Loads a GGUF from a Blob, File, handle, or ordered array of them.
  external JSPromise<JSAny?> loadModelFromSource(
    JSObject source,
    WebGpuLoadModelOptions options,
  );

  /// Prefetches a model URL into browser cache storage.
  external JSPromise<JSAny?>? prefetchModelToCache(
    String url, [
    WebGpuCacheOptions? options,
  ]);

  /// Evicts a model URL from browser cache storage.
  external JSPromise<JSAny?>? evictModelFromCache(
    String url, [
    WebGpuCacheOptions? options,
  ]);

  /// Checks for a committed cache record for every shard of [url].
  external JSPromise<JSAny?>? isModelCached(
    String url, [
    WebGpuCacheQueryOptions? options,
  ]);

  /// Generates completion output for a prompt.
  external JSPromise<JSAny?>? createCompletion(
    String prompt, [
    WebGpuCompletionOptions? options,
  ]);

  /// Reports which optional completion options the loaded core applies.
  external JSPromise<JSAny?>? getCompletionCapabilities();

  /// Loads the draft GGUF at [url] for draft-model speculative decoding,
  /// replacing any draft.
  external JSPromise<JSAny?>? loadDraftModel(
    String url, [
    WebGpuDraftModelLoadOptions? options,
  ]);

  /// Loads a draft from a caller-held browser file.
  @JS('loadDraftModel')
  external JSPromise<JSAny?> loadDraftModelFromSource(
    JSObject source,
    WebGpuDraftModelLoadOptions options,
  );

  /// Frees the draft model.
  external JSPromise<JSAny?>? unloadDraftModel();

  /// Loads multimodal projector from URL/path.
  external JSPromise<JSAny?>? loadMultimodalProjector(
    String url, [
    WebGpuProjectorLoadOptions? options,
  ]);

  /// Loads a multimodal projector from a caller-held browser file.
  @JS('loadMultimodalProjector')
  external JSPromise<JSAny?> loadMultimodalProjectorFromSource(JSObject source);

  /// Unloads multimodal projector if loaded.
  external JSPromise<JSAny?>? unloadMultimodalProjector();

  /// Returns whether loaded projector supports vision.
  external bool? supportsVision();

  /// Returns whether loaded projector supports audio.
  external bool? supportsAudio();

  /// Returns dedicated text-to-speech capabilities for the loaded projector.
  external JSPromise<JSAny?>? getTextToSpeechCapabilities();

  /// Synthesizes one complete speech buffer.
  external JSPromise<JSAny?>? synthesizeSpeech(
    WebGpuTextToSpeechOptions options,
  );

  /// Returns decision-head support for the loaded model.
  external JSPromise<JSAny?>? getDecisionCapabilities();

  /// Loads a decision head from a URL for the loaded model.
  external JSPromise<JSAny?>? loadDecisionHead(
    String url, [
    WebGpuDecisionHeadOptions? options,
  ]);

  /// Runs decision sequences through the encoder and the head [handle].
  external JSPromise<JSAny?>? runDecision(
    int handle,
    JSArray<WebGpuDecisionSequence> sequences,
  );

  /// Frees the decision head [handle]; unknown handles are ignored.
  external JSPromise<JSAny?>? freeDecisionHead(int handle);

  /// Reports whether the loaded core can load LoRA adapters.
  external JSPromise<JSAny?>? getLoraAdapterCapabilities();

  /// Loads the LoRA adapter at [source] without applying it.
  external JSPromise<JSAny?>? loadLoraAdapter(
    String source, [
    WebGpuLoraAdapterLoadOptions? options,
  ]);

  /// Applies the LoRA adapter [handle] at [scale].
  external JSPromise<JSAny?>? setLoraAdapter(int handle, double scale);

  /// Stops applying the LoRA adapter [handle]; it stays loaded.
  external JSPromise<JSAny?>? removeLoraAdapter(int handle);

  /// Stops applying every LoRA adapter; they stay loaded.
  external JSPromise<JSAny?>? clearLoraAdapters();

  /// Tokenizes text.
  external JSPromise<JSAny>? tokenize(String text, [bool? addSpecial]);

  /// Detokenizes token ids.
  external JSPromise<JSString>? detokenize(JSArray tokens, [bool? special]);

  /// Saves the active KV-cache/session state to a bridge WASMFS path.
  external JSPromise<JSAny?>? stateSaveFile(String path, JSArray tokens);

  /// Loads KV-cache/session state from a bridge WASMFS path.
  external JSPromise<JSAny?>? stateLoadFile(String path, int tokenCapacity);

  /// Exports a llama.cpp snapshot as a typed byte array.
  external JSPromise<JSAny?>? stateSaveBytes(JSArray tokens);

  /// Restores a llama.cpp snapshot from a typed byte array.
  external JSPromise<JSAny?>? stateLoadBytes(
    JSUint8Array bytes,
    int tokenCapacity,
  );

  /// Reads the loaded context's state identity from the core (assets
  /// `v0.1.103+`); resolves `null` for a core without the export.
  external JSPromise<JSAny?>? getStateIdentity();

  /// Probes loaded-model embedding modalities (API version 1).
  external JSPromise<JSAny?>? getEmbeddingCapabilities();

  /// Probes the loaded rank-pooled context (reranking API version 1).
  external JSPromise<JSAny?>? getRerankingCapabilities();

  /// Creates or reuses the classifier model's RANK context.
  external JSPromise<JSAny?>? createRerankingContext();

  /// Scores every complete query/document pair.
  external JSPromise<JSAny?>? rerank(
    JSString query,
    JSArray<JSString> documents,
  );

  /// Generates one vector for a string or an ordered embedding-parts array.
  external JSPromise<JSAny?>? embed(
    JSAny input, [
    WebGpuEmbeddingOptions? options,
  ]);

  /// Generates embedding vectors for all input texts.
  external JSPromise<JSAny?>? embedBatch(
    JSArray texts, [
    WebGpuEmbeddingOptions? options,
  ]);

  /// Scores the token that would follow [prompt].
  external JSPromise<JSAny?>? scoreNextToken(
    String prompt, [
    WebGpuNextTokenScoreOptions? options,
  ]);

  /// Returns model metadata as a plain JS object.
  external JSObject? getModelMetadata();

  /// Returns current context size if available.
  external int? getContextSize();

  /// Returns true when GPU compute is active.
  external bool? isGpuActive();

  /// Returns a backend display name.
  external JSString? getBackendName();

  /// Updates runtime log level in the underlying core.
  external JSAny? setLogLevel(int level);

  /// Cancels active generation.
  external JSAny? cancel();

  /// Disposes runtime resources.
  external JSPromise<JSAny?>? dispose();

  /// Applies chat template.
  external JSPromise<JSString>? applyChatTemplate(
    JSArray messages,
    bool addAssistant, [
    String? customTemplate,
  ]);
}

/// Bridge construction config.
@JS()
@anonymous
extension type WebGpuBridgeConfig._(JSObject _) implements JSObject {
  /// Creates a config object for the JS bridge.
  external factory WebGpuBridgeConfig({
    JSString? wasmUrl,
    @JS('wasmUrlMem64') JSString? wasmUrlMem64,
    JSString? workerUrl,
    @JS('coreModuleUrl') JSString? coreModuleUrl,
    @JS('coreModuleUrlMem64') JSString? coreModuleUrlMem64,
    bool? preferMemory64,
    bool? allowSingleThreadCore,
    int? threadPoolSize,
    @JS('allowAutoRemoteFetchBackend') bool? allowAutoRemoteFetchBackend,
    int? remoteFetchThresholdBytes,
    int? remoteFetchChunkBytes,
    int? logLevel,
    JSObject? logger,
  });

  /// Controls staging when set. Omitting the key keeps the browser default.
  external set jsBackedModelStaging(bool value);
}

/// Static capabilities on the JS bridge constructor.
extension type WebGpuBridgeConstructor._(JSObject _) implements JSObject {
  /// Whether the bridge supports cache queries and cached projector loads.
  external JSAny? get supportsModelCacheQuery;

  /// Whether the bridge honors JS-backed staging and checks worker/core support.
  external JSAny? get supportsJsBackedModelStaging;

  /// Whether the bridge offers a core preflight before model loading.
  external JSAny? get supportsCorePreflight;

  /// Whether the bridge class supports aborting fetch-backed model requests.
  external JSAny? get supportsRemoteFetchAbort;
}

/// Capabilities and diagnostics from the selected core.
extension type WebGpuCorePreflightResult._(JSObject _) implements JSObject {
  /// The selected variant, `wasm32` or `memory64`.
  external JSAny? get variant;

  /// The selected core's threading mode.
  external JSAny? get threading;

  /// Whether initialization switched to a fallback core.
  external JSAny? get fallback;

  /// The bridge's fallback reason, when available.
  external JSAny? get fallbackReason;

  /// Whether the selected core can abort a fetch-backed transfer.
  external JSAny? get remoteFetchAbort;

  /// Whether the active runtime can read one caller-held GGUF.
  external JSAny? get callerModelSource;

  /// Whether the active runtime can read caller-held shards and companions.
  external JSAny? get callerModelSourceListsAndCompanions;
}

/// Model cache query options.
@JS()
@anonymous
extension type WebGpuCacheQueryOptions._(JSObject _) implements JSObject {
  /// Selects the cache to query.
  external factory WebGpuCacheQueryOptions({required String cacheName});
}

/// Multimodal projector cache options.
@JS()
@anonymous
extension type WebGpuProjectorLoadOptions._(JSObject _) implements JSObject {
  /// Selects whether the bridge reads or writes its projector cache.
  external factory WebGpuProjectorLoadOptions({
    required bool useCache,
    required String cacheName,
  });
}

/// Model loading options.
@JS()
@anonymous
extension type WebGpuLoadModelOptions._(JSObject _) implements JSObject {
  /// Creates model loading options.
  external factory WebGpuLoadModelOptions({
    @JS('nCtx') int? nCtx,
    @JS('nThreads') int? nThreads,
    @JS('nThreadsBatch') int? nThreadsBatch,
    @JS('nBatch') int? nBatch,
    @JS('nUbatch') int? nUbatch,
    @JS('nGpuLayers') int? nGpuLayers,
    @JS('nSeqMax') int? nSeqMax,
    @JS('flashAttention') int? flashAttention,
    @JS('cacheTypeK') int? cacheTypeK,
    @JS('cacheTypeV') int? cacheTypeV,
    @JS('kvUnified') bool? kvUnified,
    @JS('ropeFrequencyBase') double? ropeFrequencyBase,
    @JS('ropeFrequencyScale') double? ropeFrequencyScale,
    @JS('splitMode') int? splitMode,
    @JS('mainGpu') int? mainGpu,
    @JS('useCache') bool? useCache,
    @JS('forceRemoteFetchBackend') bool? forceRemoteFetchBackend,
    @JS('remoteFetchThresholdBytes') int? remoteFetchThresholdBytes,
    @JS('remoteFetchChunkBytes') int? remoteFetchChunkBytes,
    @JS('modelBytesHint') int? modelBytesHint,
    @JS('loadMtp') bool? loadMtp,
    @JS('speculativeRollbackTokenMax') int? speculativeRollbackTokenMax,
    @JS('progressCallback') JSFunction? progressCallback,
    @JS('signal') JSObject? signal,
  });
}

/// Cache prefetch/eviction options.
@JS()
@anonymous
extension type WebGpuCacheOptions._(JSObject _) implements JSObject {
  /// Creates cache options.
  external factory WebGpuCacheOptions({
    bool? useCache,
    bool? force,
    JSString? cacheName,
    @JS('progressCallback') JSFunction? progressCallback,
  });
}

/// Completion options.
@JS()
@anonymous
extension type WebGpuCompletionOptions._(JSObject _) implements JSObject {
  /// Creates completion options.
  external factory WebGpuCompletionOptions({
    @JS('nPredict') int? nPredict,
    @JS('mediaMaxPredict') int? mediaMaxPredict,
    double? temp,
    @JS('topK') int? topK,
    @JS('topP') double? topP,
    @JS('minP') double? minP,
    double? penalty,
    @JS('presencePenalty') double? presencePenalty,
    int? seed,
    String? grammar,
    @JS('grammarLazy') bool? grammarLazy,
    @JS('grammarRoot') String? grammarRoot,
    @JS('grammarTriggers') JSArray<WebGpuGrammarTrigger>? grammarTriggers,
    @JS('thinkingBudget') WebGpuThinkingBudgetOptions? thinkingBudget,
    @JS('speculativeDecoding')
    WebGpuSpeculativeDecodingOptions? speculativeDecoding,
    @JS('mediaMaxImagePixels') int? mediaMaxImagePixels,
    @JS('mediaMaxImageEdge') int? mediaMaxImageEdge,
    @JS('onToken') JSFunction? onToken,
    @JS('onUsage') JSFunction? onUsage,
    @JS('emitCurrentTextOnToken') bool? emitCurrentTextOnToken,
    @JS('tokenEventEncoding') String? tokenEventEncoding,
    @JS('tokenEventFlushMs') int? tokenEventFlushMs,
    @JS('tokenEventFlushChars') int? tokenEventFlushChars,
    bool? warmup,
    JSArray? parts,
    JSAny? signal,
  });

  /// `false` keeps the prompt out of the penalty window; set only when the
  /// core reports `penaltyPromptTokens`.
  @JS('penaltyPromptTokens')
  external set penaltyPromptTokens(bool value);

  /// Seeds only the penalty sampler, leaving an attached grammar untouched.
  /// Set only when the loaded core reports this capability.
  @JS('penaltyPromptTokensWithGrammar')
  external set penaltyPromptTokensWithGrammar(bool value);

  external set ignoreEos(bool value);
  external set topLogprobs(int value);
  external set onTokenLogprobs(JSFunction value);
  external set typicalP(double value);
  external set topNSigma(double value);
  external set xtcProbability(double value);
  external set xtcThreshold(double value);
  external set dynatempRange(double value);
  external set dynatempExponent(double value);
  external set mirostat(int value);
  external set mirostatTau(double value);
  external set mirostatEta(double value);
  external set dryMultiplier(double value);
  external set dryBase(double value);
  external set dryAllowedLength(int value);
  external set dryPenaltyLastN(int value);
  external set drySequenceBreakers(JSArray<JSString> value);
  external set logitBias(JSObject value);
}

/// A lazy-grammar activation in the bridge's string-based trigger protocol.
@JS()
@anonymous
extension type WebGpuGrammarTrigger._(JSObject _) implements JSObject {
  /// Creates a text or token trigger; token triggers use [token].
  external factory WebGpuGrammarTrigger({
    required String type,
    String? value,
    int? token,
  });
}

/// Reasoning-block budget in [WebGpuCompletionOptions].
@JS()
@anonymous
extension type WebGpuThinkingBudgetOptions._(JSObject _) implements JSObject {
  /// Creates a thinking budget.
  external factory WebGpuThinkingBudgetOptions({
    @JS('maxTokens') required int maxTokens,
    @JS('startTag') required String startTag,
    @JS('endTag') required String endTag,
    @JS('forcedMessage') required String forcedMessage,
  });

  /// Ordered natural delimiters for a template-derived budget.
  external set naturalEndTags(JSArray<JSString> value);

  /// Index of the natural delimiter to replay into a paused tool grammar.
  external set grammarReplayEndIndex(int value);

  /// `false` keeps the grammar applied inside a reasoning block; set only
  /// when the loaded core reports `thinkingBudgetPauseGrammar`.
  @JS('pauseGrammar')
  external set pauseGrammar(bool value);
}

/// The state identity reported by `getStateIdentity` (`StateIdentityInfo`).
@JS()
@anonymous
extension type WebGpuStateIdentityInfo._(JSObject _) implements JSObject {
  /// The Wasm core's build identity, empty when not built from git checkouts.
  external JSAny? get runtimeBuild;

  /// `LLAMA_SESSION_VERSION` of the core.
  external JSAny? get sessionFormatVersion;

  /// The allocated context size, in tokens.
  external JSAny? get contextSize;

  /// The K cache type, as `ggml_type_name` spells it.
  external JSAny? get typeK;

  /// The V cache type, as `ggml_type_name` spells it.
  external JSAny? get typeV;

  /// The requested flash-attention mode: `auto`, `disabled` or `enabled`.
  external JSAny? get flashAttn;

  /// The sequence count.
  external JSAny? get nSeqMax;

  /// Whether the KV cache is unified.
  external JSAny? get kvUnified;

  /// Whether the SWA cache is full size.
  external JSAny? get swaFull;

  /// The RoPE frequency base written into the context params.
  external JSAny? get ropeFreqBase;

  /// The RoPE frequency scale written into the context params.
  external JSAny? get ropeFreqScale;
}

/// Completion options reported by `getCompletionCapabilities`.
@JS()
@anonymous
extension type WebGpuCompletionCapabilities._(JSObject _) implements JSObject {
  /// Whether the loaded core applies `presencePenalty`.
  @JS('presencePenalty')
  external JSAny? get presencePenalty;

  /// Whether the loaded core applies `minP`.
  @JS('minP')
  external JSAny? get minP;

  /// Whether the loaded core applies `thinkingBudget`.
  @JS('thinkingBudget')
  external JSAny? get thinkingBudget;

  /// Whether the loaded core applies template-derived natural ends.
  external JSAny? get thinkingBudgetMultiEnd;

  /// Whether the loaded core applies `thinkingBudget.pauseGrammar`.
  @JS('thinkingBudgetPauseGrammar')
  external JSAny? get thinkingBudgetPauseGrammar;

  /// Whether the loaded core counts the prompt in its penalty window and
  /// applies `penaltyPromptTokens`.
  @JS('penaltyPromptTokens')
  external JSAny? get penaltyPromptTokens;

  /// Whether the loaded core can seed prompt penalties with attached grammar.
  @JS('penaltyPromptTokensWithGrammar')
  external JSAny? get penaltyPromptTokensWithGrammar;

  /// Whether the loaded core applies lazy grammars and custom grammar roots.
  @JS('lazyGrammar')
  external JSAny? get lazyGrammar;

  /// Whether the core suppresses end-of-generation tokens when requested.
  external JSAny? get ignoreEos;

  /// Whether the loaded runtime reports generated-token logprobs.
  external JSAny? get topLogprobs;

  /// Whether the core applies non-default locally typical sampling.
  external JSAny? get typicalP;

  /// Whether the core applies the top-n-sigma threshold.
  external JSAny? get topNSigma;

  /// Whether the core applies XTC probability and threshold.
  external JSAny? get xtc;

  /// Whether the core applies the dynamic temperature range and exponent.
  external JSAny? get dynatemp;

  /// Whether the core applies Mirostat modes 1 and 2 and their tuning fields.
  external JSAny? get mirostat;

  /// Whether the core applies DRY and its sequence breakers.
  external JSAny? get dry;

  /// Whether the core applies per-token biases, including negative infinity.
  external JSAny? get logitBias;

  /// Whether the loaded models can run each speculative strategy, by its
  /// llama.cpp name.
  @JS('speculativeDecoding')
  external JSAny? get speculativeDecoding;

  /// Whether the loaded model is a diffusion language model; absent or null
  /// when the runtime cannot tell.
  external JSAny? get diffusionModel;
}

/// Speculative decoding in [WebGpuCompletionOptions]; a null field keeps the
/// llama.cpp default.
@JS()
@anonymous
extension type WebGpuSpeculativeDecodingOptions._(JSObject _)
    implements JSObject {
  /// Creates speculative decoding options.
  external factory WebGpuSpeculativeDecodingOptions({
    required JSArray<JSString> strategies,
    @JS('draftTokenMax') int? draftTokenMax,
    @JS('draftTokenMin') int? draftTokenMin,
    @JS('minProbability') double? minProbability,
    @JS('draftSplitProbability') double? draftSplitProbability,
    @JS('ngramSizeN') int? ngramSizeN,
    @JS('ngramSizeM') int? ngramSizeM,
    @JS('ngramMinHits') int? ngramMinHits,
    @JS('ngramMatch') int? ngramMatch,
    @JS('ngramTokenMin') int? ngramTokenMin,
    @JS('ngramTokenMax') int? ngramTokenMax,
    @JS('ngramCacheStatic') String? ngramCacheStatic,
    @JS('ngramCacheDynamic') String? ngramCacheDynamic,
  });

  /// The `--spec-type` names to combine.
  external JSArray<JSString> strategies;
}

/// Draft model load options.
@JS()
@anonymous
extension type WebGpuDraftModelLoadOptions._(JSObject _) implements JSObject {
  /// Creates draft model load options.
  external factory WebGpuDraftModelLoadOptions({
    @JS('useCache') bool? useCache,
    JSAny? signal,
  });
}

/// A draft model loaded by `loadDraftModel`.
@JS()
@anonymous
extension type WebGpuDraftModelInfo._(JSObject _) implements JSObject {
  /// The draft GGUF's `general.architecture`.
  external JSAny? get architecture;

  /// The block draft strategy llama.cpp reads from a DFlash draft.
  external JSAny? get strategy;
}

/// Embedding options.
@JS()
@anonymous
extension type WebGpuEmbeddingOptions._(JSObject _) implements JSObject {
  /// Creates embedding options.
  external factory WebGpuEmbeddingOptions({bool? normalize});
}

/// Next-token scoring options.
@JS()
@anonymous
extension type WebGpuNextTokenScoreOptions._(JSObject _) implements JSObject {
  /// Creates next-token scoring options.
  external factory WebGpuNextTokenScoreOptions({
    JSArray<JSNumber>? candidates,
    int? topK,
    bool? reusePromptPrefix,
  });
}

/// Dedicated text-to-speech options accepted by the WebGPU bridge.
@JS()
@anonymous
extension type WebGpuTextToSpeechOptions._(JSObject _) implements JSObject {
  /// Creates a complete synthesis request.
  external factory WebGpuTextToSpeechOptions({
    required String text,
    String? language,
    JSUint8Array? speakerAudio,
    int? promptBatchSize,
    int? maxFrames,
    int? topK,
    double? topP,
    double? minP,
    double? temperature,
    int? seed,
    JSAny? signal,
    JSFunction? onProgress,
  });
}

/// Decision-head support reported by `getDecisionCapabilities`.
@JS()
@anonymous
extension type WebGpuDecisionCapabilities._(JSObject _) implements JSObject {
  /// Decision API version of the bridge.
  external JSAny? get apiVersion;

  /// Whether the loaded model can run decision heads.
  external JSAny? get supported;

  /// Why the loaded model cannot run decision heads.
  external JSAny? get reason;
}

/// Decision-head load options.
@JS()
@anonymous
extension type WebGpuDecisionHeadOptions._(JSObject _) implements JSObject {
  /// Creates head load options.
  ///
  /// [configJson] is Laya's `rl_agent_config.json` text; without it the
  /// bridge reads the head's `laya.config` metadata.
  external factory WebGpuDecisionHeadOptions({
    @JS('configJson') String? configJson,
    @JS('onProgress') JSFunction? onProgress,
  });
}

/// A decision head loaded by `loadDecisionHead`.
@JS()
@anonymous
extension type WebGpuDecisionHeadInfo._(JSObject _) implements JSObject {
  /// Decision API version of the bridge.
  external JSAny? get apiVersion;

  /// Bridge handle of the head.
  external JSAny? get handle;

  /// Hidden size shared by the encoder and the head.
  external JSAny? get hiddenSize;

  /// Token that starts every sequence.
  external JSAny? get clsToken;

  /// Token that separates sequence parts.
  external JSAny? get sepToken;

  /// Token placed before each option.
  external JSAny? get maskToken;

  /// Text of the mask token.
  external JSAny? get maskText;

  /// The head's Laya config as JSON text.
  external JSAny? get configJson;

  /// Name of the device the head runs on.
  external JSAny? get deviceName;
}

/// Encoder input for one question, as `runDecision` takes it.
@JS()
@anonymous
extension type WebGpuDecisionSequence._(JSObject _) implements JSObject {
  /// Creates an encoder input.
  external factory WebGpuDecisionSequence({
    required JSInt32Array tokens,
    required JSInt32Array markers,
    @JS('questionType') required int questionType,
  });
}

/// Raw head outputs for one sequence, as `runDecision` returns them.
@JS()
@anonymous
extension type WebGpuDecisionOutput._(JSObject _) implements JSObject {
  /// One raw logit per marker.
  external JSAny? get logits;

  /// Action-head logits.
  external JSAny? get actLogits;
}

/// LoRA support reported by `getLoraAdapterCapabilities`.
@JS()
@anonymous
extension type WebGpuLoraAdapterCapabilities._(JSObject _) implements JSObject {
  /// LoRA API version of the bridge.
  external JSAny? get apiVersion;

  /// Whether the loaded core can load LoRA adapters.
  external JSAny? get supported;

  /// Why the loaded core cannot load LoRA adapters.
  external JSAny? get reason;
}

/// LoRA adapter load options.
@JS()
@anonymous
extension type WebGpuLoraAdapterLoadOptions._(JSObject _) implements JSObject {
  /// Creates adapter load options.
  external factory WebGpuLoraAdapterLoadOptions({
    @JS('useCache') bool? useCache,
  });
}

/// A LoRA adapter loaded by `loadLoraAdapter`.
@JS()
@anonymous
extension type WebGpuLoraAdapterInfo._(JSObject _) implements JSObject {
  /// Bridge handle of the adapter.
  external JSAny? get handle;
}
