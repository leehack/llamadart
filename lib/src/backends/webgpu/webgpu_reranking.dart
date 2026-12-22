import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import '../../core/exceptions.dart';
import '../../core/models/inference/reranking.dart';
import '../backend.dart';
import 'interop.dart';
import 'webgpu_decision.dart';
import 'webgpu_errors.dart';

const _bridgeRequirement =
    'Web reranking requires llama-web-bridge-assets v0.1.115+ (reranking API '
    'version 1). Run dart run llamadart:web_setup with a llamadart release '
    'that pins compatible assets.';
const _noModel = 'Load a reranker model first.';
const _missingClassifier =
    'Web reranking requires a rank-pooled GGUF with a classifier head.';

typedef _Probe = ({LlamaRerankingCapabilities capabilities, String? reason});

/// Bridges the versioned reranker API for one loaded Web context.
class WebGpuReranking {
  /// Binds one bridge generation and checks cancellation at each await.
  WebGpuReranking(this._bridge, this._checkCancelled);

  final LlamaWebGpuBridge _bridge;
  final void Function() _checkCancelled;

  /// Capability snapshot for a missing model or invalid context handle.
  static LlamaRerankingCapabilities get unloaded => _unsupported(_noModel);

  /// Validates the loaded facade and core capability contract.
  Future<LlamaRerankingCapabilities> capabilities() async =>
      (await _probe()).capabilities;

  /// Selects RANK pooling after verifying the bridge and loaded backend.
  Future<void> createContext() async {
    final probe = await _probe();
    // A verified classifier may omit RANK pooling in its GGUF metadata.
    if (!probe.capabilities.isSupported && probe.reason != 'NOT_RANK_POOLED') {
      throw LlamaUnsupportedException(probe.capabilities.unsupportedReason!);
    }
    await _call(() => _bridge.createRerankingContext());
  }

  /// Scores complete pairs and validates the classifier vectors.
  Future<BackendRerankingOutput> rerank(
    String query,
    List<String> documents,
  ) async {
    if (!_exposesApi) throw LlamaUnsupportedException(_bridgeRequirement);
    final inputs = documents.map((text) => text.toJS).toList(growable: false);
    final raw = await _call(() => _bridge.rerank(query.toJS, inputs.toJS));
    final labels = _labels(_property(raw, 'classifierLabels'));
    final rows = _array(_property(raw, 'scores'));
    if (labels == null ||
        labels.isEmpty ||
        rows == null ||
        rows.length != inputs.length) {
      throw _invalidOutput();
    }
    final scores = <List<double>>[];
    for (final value in rows) {
      final row = _array(value);
      if (row == null || row.length != labels.length) throw _invalidOutput();
      final vector = <double>[];
      for (final value in row) {
        if (!value.isA<JSNumber>()) throw _invalidOutput();
        final score = (value as JSNumber).toDartDouble;
        if (!score.isFinite) throw _invalidOutput();
        vector.add(score);
      }
      scores.add(vector);
    }
    return BackendRerankingOutput(scores: scores, classifierLabels: labels);
  }

  bool get _exposesApi =>
      _property(_bridge, 'getRerankingCapabilities').isA<JSFunction>() &&
      _property(_bridge, 'createRerankingContext').isA<JSFunction>() &&
      _property(_bridge, 'rerank').isA<JSFunction>();

  Future<_Probe> _probe() async {
    final _Probe oldAssets = (
      capabilities: _unsupported(_bridgeRequirement),
      reason: null,
    );
    if (!_exposesApi) return oldAssets;
    final JSAny? raw;
    try {
      raw = await _call(
        () => _bridge.getRerankingCapabilities(),
        probing: true,
      );
    } on LlamaUnsupportedException catch (error) {
      return (capabilities: _unsupported(error.message), reason: null);
    }
    final version = _integer(_property(raw, 'apiVersion'));
    final supported = _property(raw, 'supported');
    final labels = _labels(_property(raw, 'classifierLabels'));
    final maxTokens = _integer(_property(raw, 'maxInputTokens'));
    final maxSequences = _integer(_property(raw, 'maxParallelSequences'));
    if (version != 1 ||
        !supported.isA<JSBoolean>() ||
        labels == null ||
        maxTokens == null ||
        maxSequences == null) {
      return oldAssets;
    }
    if (!(supported as JSBoolean).toDart) {
      final reason = _string(_property(raw, 'reason'));
      return (
        capabilities: _unsupported(_reasonMessage(reason)),
        reason: reason,
      );
    }
    if (labels.isEmpty || maxTokens == 0 || maxSequences == 0) return oldAssets;
    return (
      capabilities: LlamaRerankingCapabilities(
        isSupported: true,
        classifierLabels: labels,
        maxInputTokens: maxTokens,
        maxParallelSequences: maxSequences,
      ),
      reason: null,
    );
  }

  Future<JSAny?> _call(
    JSPromise<JSAny?>? Function() dispatch, {
    bool probing = false,
  }) async {
    _checkCancelled();
    webGpuThrowIfModelUnloaded(_bridge);
    final JSAny? raw;
    try {
      final promise = dispatch();
      if (promise == null || !promise.isA<JSPromise>()) {
        throw LlamaUnsupportedException(_bridgeRequirement);
      }
      raw = await promise.toDart;
    } catch (error) {
      _checkCancelled();
      throw _bridgeError(error, probing: probing);
    }
    _checkCancelled();
    return raw;
  }
}

LlamaRerankingCapabilities _unsupported(String reason) =>
    LlamaRerankingCapabilities(isSupported: false, unsupportedReason: reason);

String _reasonMessage(String? reason) => switch (reason) {
  'NO_MODEL' => _noModel,
  'GPU_DISABLED' =>
    'WebGPU reranking is unavailable. Load the reranker with gpuLayers: 0 to run it on CPU Wasm.',
  'NOT_RANK_POOLED' =>
    'Web reranking requires a RANK-pooled context. Use LlamaReranker.load to prepare a compatible classifier.',
  'ENCODER_DECODER' => 'Web reranking does not support encoder-decoder models.',
  'NO_CLASSIFIER_OUTPUTS' => _missingClassifier,
  _ => 'The loaded Web model or context does not support reranking.',
};

LlamaInferenceException _invalidOutput() => LlamaInferenceException(
  'Web reranking returned invalid classifier scores.',
);

LlamaException _bridgeError(Object error, {required bool probing}) {
  if (error is LlamaException) return error;
  final unloaded = webGpuModelUnloadedError(error);
  if (unloaded != null) return unloaded;
  JSObject? object;
  try {
    object = error as JSObject;
  } catch (_) {
    // The rejection can also be a bare string.
  }
  if (_string(_property(object, 'name')) == 'AbortError') {
    return LlamaInferenceException('Web reranking cancelled.');
  }
  final code = _string(_property(object, 'code'));
  if (code == 'RERANKING_CAPABILITY_UNAVAILABLE') {
    return LlamaUnsupportedException(_bridgeRequirement);
  }
  // Legacy workers forward a minified missing-method message without a code.
  if (probing &&
      (code == null || code.isEmpty) &&
      webGpuBridgeErrorText(error).endsWith(' is not a function')) {
    return LlamaUnsupportedException(_bridgeRequirement);
  }
  return switch (code) {
    'RERANKING_UNSUPPORTED' => LlamaUnsupportedException(_missingClassifier),
    'RERANKING_CONTEXT_UNAVAILABLE' => LlamaUnsupportedException(
      'The Web reranking context is unavailable. Load a text-only classifier '
      'without attachments and wait for active inference to finish.',
    ),
    'INVALID_RERANKING_INPUT' => LlamaArgumentException(
      'Web reranking requires a query string and a list of document strings.',
    ),
    'RERANKING_CONTEXT_FAILED' => LlamaContextException(
      'Web reranking context creation failed.',
    ),
    'RERANKING_INPUT_TOO_LARGE' => _overflow(object),
    _ => LlamaInferenceException(
      'The Web runtime could not rerank.',
      webGpuBridgeErrorText(error),
    ),
  };
}

LlamaInferenceException _overflow(JSObject? error) {
  final index = _integer(_property(error, 'index'));
  final count = _integer(_property(error, 'tokenCount'));
  final limit = _integer(_property(error, 'maxInputTokens'));
  return LlamaInferenceException(
    index == null || count == null || limit == null
        ? 'A Web reranking query or document must fit in 512 KiB of UTF-8. '
              'Shorten the query or document.'
        : 'Reranking pair $index has $count tokens; a complete pair must fit '
              'contextSize, batchSize and microBatchSize (effective capacity '
              '$limit). Shorten the input or increase those limits.',
  );
}

JSAny? _property(JSAny? object, String key) =>
    object.isA<JSObject>() ? (object as JSObject)[key] : null;

String? _string(JSAny? value) =>
    value.isA<JSString>() ? (value as JSString).toDart : null;

int? _integer(JSAny? value) {
  if (!value.isA<JSNumber>()) return null;
  final number = (value as JSNumber).toDartDouble;
  if (!number.isFinite ||
      number < 0 ||
      number > 9007199254740991 ||
      number != number.truncateToDouble()) {
    return null;
  }
  return number.toInt();
}

List<JSAny?>? _array(JSAny? value) =>
    value.isA<JSArray>() ? (value as JSArray<JSAny?>).toDart : null;

List<String?>? _labels(JSAny? value) {
  final values = _array(value);
  if (values == null) return null;
  final labels = <String?>[];
  for (final value in values) {
    if (value.isUndefinedOrNull && !value.isNull) return null;
    if (value != null && !value.isA<JSString>()) return null;
    labels.add(_string(value));
  }
  return labels;
}
