import 'dart:math' as math;

import 'case_catalog.dart';
import 'manifest.dart';

const _embeddingModelHash =
    '68bae29d62fb8c7d23e98d21fd4662753ddd636e6b62b8a70dfe059a9844f216';

/// The retrieval oracle applies to the locked BF16 CPU model.
bool textEmbeddingPackApplies(
  ValidationProfile profile,
  Map diagnostics, {
  required bool web,
}) =>
    !web &&
    profile.isTextEmbedding &&
    profile.modelHash == _embeddingModelHash &&
    profile.model['bytes'] == 557950176 &&
    diagnostics['backend_name'] == 'CPU' &&
    diagnostics['context_size'] == 2048 &&
    diagnostics['reported_gpu_layers'] == 0;

double get _vectorTolerance =>
    textEmbeddingValidationFixture['vector_tolerance'] as double;
double get _normTolerance =>
    textEmbeddingValidationFixture['norm_tolerance'] as double;

List<num>? _vector(Object? value, int width) =>
    value is List &&
        value.length == width &&
        value.every((component) => component is num && component.isFinite)
    ? value.cast<num>()
    : null;

List<List<num>>? _vectors(Object? value, int width, int count) {
  if (value is! List || value.length != count) return null;
  final result = <List<num>>[];
  for (final raw in value) {
    final vector = _vector(raw, width);
    if (vector == null) return null;
    result.add(vector);
  }
  return result;
}

double _maxDelta(List<num> a, List<num> b) => [
  for (var i = 0; i < a.length; i++) (a[i] - b[i]).abs().toDouble(),
].reduce(math.max);

double _dot(List<num> a, List<num> b) {
  var result = 0.0;
  for (var i = 0; i < a.length; i++) {
    result += a[i] * b[i];
  }
  return result;
}

bool _parity(List<List<num>> a, List<List<num>> b) {
  for (var i = 0; i < a.length; i++) {
    if (_maxDelta(a[i], b[i]) > _vectorTolerance) return false;
  }
  return true;
}

bool _getters(Object? getters, String profile) =>
    getters is Map &&
    getters['same_engine'] == true &&
    getters['profile'] == profile &&
    getters.containsKey('dimensions') &&
    getters['dimensions'] == null &&
    getters['normalize'] == true;

bool _rawAndProfile(Map event) {
  final expected = _vectors(event['engine_raw'], 768, 2);
  final single = _vectors(event['raw_single'], 768, 2);
  final batch = _vectors(event['raw_batch'], 768, 2);
  final profiled = _vector(event['query'], 768);
  final prepared = _vector(event['prepared'], 768);
  return _getters(event['raw_getters'], 'raw') &&
      _getters(event['profile_getters'], 'embeddingGemma2') &&
      expected != null &&
      single != null &&
      batch != null &&
      profiled != null &&
      prepared != null &&
      _parity(expected, single) &&
      _parity(expected, batch) &&
      _maxDelta(profiled, expected.first) > _vectorTolerance &&
      _maxDelta(profiled, prepared) <= _vectorTolerance;
}

bool _matryoshka(Object? trials) {
  final widths = (textEmbeddingValidationFixture['widths'] as List).cast<int>();
  final queries = textEmbeddingValidationFixture['queries'] as List;
  final documents = textEmbeddingValidationFixture['documents'] as List;
  final count = queries.length + documents.length;
  if (trials is! List || trials.length != widths.length) return false;
  List<List<num>>? full;
  for (var i = 0; i < widths.length; i++) {
    final width = widths[i];
    final trial = trials[i];
    if (trial is! Map || trial['width'] != width) return false;
    final normalizedBatch = _vectors(trial['normalized_batch'], width, count);
    final normalizedSingle = _vectors(trial['normalized_single'], width, count);
    final rawBatch = _vectors(trial['unnormalized_batch'], width, count);
    final rawSingle = _vectors(trial['unnormalized_single'], width, count);
    if (normalizedBatch == null ||
        normalizedSingle == null ||
        rawBatch == null ||
        rawSingle == null ||
        !_parity(normalizedBatch, normalizedSingle) ||
        !_parity(rawBatch, rawSingle)) {
      return false;
    }
    full ??= rawBatch;
    for (var row = 0; row < count; row++) {
      final normalized = normalizedBatch[row];
      final raw = rawBatch[row];
      final norm = math.sqrt(_dot(raw, raw));
      if (!norm.isFinite ||
          norm == 0 ||
          (math.sqrt(_dot(normalized, normalized)) - 1).abs() >
              _normTolerance ||
          _maxDelta(normalized, [for (final value in raw) value / norm]) >
              _vectorTolerance ||
          _maxDelta(raw, full[row].sublist(0, width)) > _vectorTolerance) {
        return false;
      }
    }
    for (var q = 0; q < queries.length; q++) {
      final expected = (queries[q] as Map)['document'] as int;
      final query = normalizedBatch[q];
      final expectedScore = _dot(
        query,
        normalizedBatch[queries.length + expected],
      );
      for (var d = 0; d < documents.length; d++) {
        if (d != expected &&
            _dot(query, normalizedBatch[queries.length + d]) >= expectedScore) {
          return false;
        }
      }
    }
  }
  return true;
}

bool _guards(Map event) {
  final before = _vector(event['before'], 768);
  final after = _vector(event['recovery'], 768);
  return event['unknown_width'] == 'LlamaUnsupportedException' &&
      event['raw_width'] == 'LlamaUnsupportedException' &&
      event['raw_query'] == 'LlamaUnsupportedException' &&
      event['raw_document_batch'] == 'LlamaUnsupportedException' &&
      before != null &&
      after != null &&
      (math.sqrt(_dot(before, before)) - 1).abs() <= _normTolerance &&
      _maxDelta(before, after) <= _vectorTolerance;
}

/// Recomputes the text embedding evidence from vectors and typed refusals.
bool validTextEmbeddingCaseEvidence(
  String id,
  Map event,
  ValidationProfile profile, {
  required bool web,
  required Map diagnostics,
}) =>
    textEmbeddingPackApplies(profile, diagnostics, web: web) &&
    switch (id) {
      'X01.raw_and_profile' => _rawAndProfile(event),
      'X02.matryoshka' => _matryoshka(event['trials']),
      'X03.guards' => _guards(event),
      _ => false,
    };
