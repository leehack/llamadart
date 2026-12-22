import 'dart:typed_data';

import '../exceptions.dart';
import 'decision_question.dart';

/// Metadata that selects and configures a single-GGUF decision runner.
final class DecisionFamily {
  /// Metadata decision type admitted by the text runner.
  static const lfm3D1 = 'lfm3-d1';

  /// Reads the family and validates the metadata needed by the runner.
  factory DecisionFamily.fromMetadata(Map<String, String> metadata) {
    final architecture = metadata['general.architecture'];
    final prefix = '$architecture.decision.';
    final type = metadata['${prefix}type'];
    if (type == null || type.isEmpty) {
      throw LlamaUnsupportedException(
        'The GGUF has no decision type. For a model with a separate decision '
        'head, use DecisionModel(encoder:, head:).',
      );
    }
    if (type != lfm3D1) {
      throw LlamaUnsupportedException(
        'Unsupported GGUF decision type "$type". Supported types: $lfm3D1.',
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
    return DecisionFamily._(
      type,
      metadata['general.name'] ?? type,
      template,
      Map.unmodifiable(temperatures),
      metadata.keys.any((key) => key.startsWith('${prefix}score_bias.')),
    );
  }

  const DecisionFamily._(
    this.type,
    this.name,
    this.template,
    this.temperatures,
    this.hasScoreBias,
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

  /// Rejects score questions requiring a bias table.
  void checkQuestion(DecisionQuestion question) {
    if (hasScoreBias && question is ScoreQuestion) {
      throw LlamaUnsupportedException(
        '$type score questions with GGUF score_bias metadata are unsupported.',
      );
    }
  }
}
