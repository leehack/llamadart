import 'package:llamadart/llamadart.dart' as llama;

/// The in-process diagnostic attached to a redacted Genkit action error.
///
/// Implicit string conversion gives Genkit only the adapter's safe summary.
final class LlamaDartErrorCause {
  /// Creates a diagnostic with a summary suitable for clients and telemetry.
  const LlamaDartErrorCause(this.exception, {required this._summary});

  /// The original runtime exception. Its diagnostic may contain sensitive data.
  final llama.LlamaException exception;
  final String _summary;

  @override
  String toString() => _summary;
}
