/// Token ordering used to frame fill-in-the-middle prompts.
enum LlamaInfillPattern {
  /// Prefix, suffix, then middle (`[FIM_PRE]prefix[FIM_SUF]suffix[FIM_MID]`).
  prefixSuffixMiddle,

  /// Suffix, prefix, then middle (`[FIM_SUF]suffix[FIM_PRE]prefix[FIM_MID]`).
  suffixPrefixMiddle,
}

/// An extra file or snippet included before the main FIM prompt.
final class LlamaInfillContextChunk {
  /// Snippet content tokenized literally (special tokens are not parsed).
  final String text;

  /// Optional filename header emitted with `fim_sep` when the model defines one.
  final String? filename;

  /// Creates an extra context chunk for `LlamaEngine.generateInfill`.
  const LlamaInfillContextChunk({required this.text, this.filename});

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LlamaInfillContextChunk &&
          runtimeType == other.runtimeType &&
          text == other.text &&
          filename == other.filename;

  @override
  int get hashCode => Object.hash(text, filename);

  @override
  String toString() =>
      'LlamaInfillContextChunk(filename: $filename, textLength: ${text.length})';
}
