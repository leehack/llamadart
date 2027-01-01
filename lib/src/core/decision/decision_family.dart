import 'dart:typed_data';

import '../exceptions.dart';
import 'decision_question.dart';

/// Metadata that selects and configures a single-GGUF decision runner.
final class DecisionFamily {
  /// Metadata decision type admitted by the text runner.
  static const lfm3D1 = 'lfm3-d1';

  /// Metadata decision type for vLLM d3.
  static const vllmD3 = 'vllm-d3';

  /// Metadata decision type for Perplexity decider.
  static const pplxDecider = 'pplx-decider';

  /// Metadata decision type for NVIDIA Nemotron 3.5 Decision.
  static const nemotronDecision = 'nvidia-nemotron-decision';

  /// Metadata decision type for Clef-Flash.
  static const clef = 'clef';

  /// Supported text decision types.
  static const supportedTypes = [
    lfm3D1,
    vllmD3,
    pplxDecider,
    nemotronDecision,
    clef,
  ];

  /// Reads the family and validates the metadata needed by the runner.
  factory DecisionFamily.fromMetadata(Map<String, String> metadata) {
    final architecture = metadata['general.architecture'];
    if (architecture == 'clef2' || architecture == 'clef-omni') {
      throw LlamaUnsupportedException(
        'GGUF architecture "$architecture" is not qualified for DecisionEngine yet. '
        'Use Clef-Flash (general.architecture=clef).',
      );
    }
    final prefix = '$architecture.decision.';
    final type = metadata['${prefix}type'];
    if (type == null || type.isEmpty) {
      throw LlamaUnsupportedException(
        'The GGUF has no decision type. For a model with a separate decision '
        'head, use DecisionModel(encoder:, head:).',
      );
    }
    if (!supportedTypes.contains(type) ||
        (type == clef && architecture != 'clef')) {
      throw LlamaUnsupportedException(
        'Unsupported GGUF decision type "$type". '
        'Supported types: ${supportedTypes.join(', ')}.',
      );
    }
    final template = metadata['tokenizer.chat_template.systemone'];
    if (template == null || template.isEmpty) {
      throw LlamaModelException(
        'The $type GGUF is missing tokenizer.chat_template.systemone.',
      );
    }
    final temperatures = <String, double>{};
    final temperaturePrefix = '${prefix}temperature.';
    for (final MapEntry(:key, :value) in metadata.entries) {
      if (!key.startsWith(temperaturePrefix)) continue;
      final parsed = double.tryParse(value);
      final temperature = parsed == null
          ? double.nan
          : Float32List.fromList([parsed]).single;
      if (!temperature.isFinite || temperature <= 0) {
        throw LlamaModelException(
          'The $type GGUF temperature $key must be finite and greater than 0.',
        );
      }
      temperatures[key.substring(temperaturePrefix.length)] = temperature;
    }
    final stateEnd = type == nemotronDecision
        ? metadata['${prefix}state_end_token_id']
        : null;
    final stateEndTokenId = stateEnd == null
        ? null
        : int.tryParse(stateEnd, radix: 10);
    if (stateEnd != null && stateEndTokenId == null) {
      throw LlamaModelException(
        'The $type GGUF has an invalid state-end token id.',
      );
    }
    return DecisionFamily._(
      type,
      metadata['general.name'] ?? type,
      template,
      Map.unmodifiable(temperatures),
      metadata.keys.any((key) => key.startsWith('${prefix}score_bias.')),
      stateEndTokenId,
    );
  }

  const DecisionFamily._(
    this.type,
    this.name,
    this.template,
    this.temperatures,
    this.hasScoreBias,
    this.stateEndTokenId,
  );

  /// GGUF decision type.
  final String type;

  /// Model name reported in the response.
  final String name;

  /// System One Jinja source.
  final String template;

  /// Calibrated temperatures keyed by question type and option bucket.
  final Map<String, double> temperatures;

  /// Whether score questions need an unsupported bias table.
  final bool hasScoreBias;

  /// Optional model token inserted between the state and question.
  final int? stateEndTokenId;

  /// Rejects a context whose native attention or memory cannot run this family.
  void checkContext({required bool hasMemory, required bool isCausal}) {
    if (type == clef && hasMemory) {
      throw LlamaUnsupportedException(
        'Clef-Flash requires a memoryless context for joint decision scoring.',
      );
    }
    if (type == lfm3D1 && (hasMemory || isCausal)) {
      throw LlamaUnsupportedException(
        'Single-GGUF decision logits require a memoryless, non-causal context.',
      );
    }
    if ((type == vllmD3 || type == nemotronDecision) && isCausal) {
      throw LlamaUnsupportedException(
        '$type decision models require a non-causal context. '
        'Use a $type GGUF converted with non-causal attention.',
      );
    }
  }

  /// Rejects score questions requiring a bias table.
  void checkQuestion(DecisionQuestion question) {
    if (hasScoreBias && question is ScoreQuestion) {
      throw LlamaUnsupportedException(
        '$type score questions with GGUF score_bias metadata are unsupported.',
      );
    }
  }
}

/// Selects a native temperature bucket and rounds it as GGUF's strtof does.
double decisionFamilyTemperature(
  DecisionQuestionType type,
  int optionCount,
  Map<String, double> temperatures,
  String familyName,
) {
  final bucket = switch (optionCount) {
    2 => '2',
    >= 3 && <= 5 => '3_5',
    >= 6 && <= 10 => '6_10',
    >= 11 => '11',
    _ => null,
  };
  final name = type.name;
  final value = temperatures['$name.$bucket'] ?? temperatures[name] ?? 1.0;
  final rounded = Float32List.fromList([value]).single;
  if (!rounded.isFinite || rounded <= 0) {
    throw LlamaModelException(
      '$familyName $name temperature is outside the float32 range.',
    );
  }
  return rounded;
}
