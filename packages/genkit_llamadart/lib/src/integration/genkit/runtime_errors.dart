import 'package:genkit/plugin.dart' as genkit;
import 'package:llamadart/llamadart.dart' as llama;

import '../../core/runtime/engine_registry.dart';

Future<T> mapRuntimeUnsupported<T>(
  Future<T> operation, {
  String? redactedMessage,
}) async {
  try {
    return await operation;
  } on llama.LlamaUnsupportedException catch (error, stackTrace) {
    if (redactedMessage != null) {
      throw RuntimeUnsupportedError(redactedMessage);
    }
    throw _ReportedUnsupportedError(error, stackTrace);
  } on UnsupportedCapabilityProbe catch (error) {
    throw RuntimeUnsupportedError(
      redactedMessage ?? error.message,
      cause: redactedMessage == null ? error : null,
    );
  }
}

final class RuntimeUnsupportedError extends genkit.GenkitException {
  RuntimeUnsupportedError(super.message, {super.cause, super.stackTrace})
    : super(status: genkit.StatusCode.unimplemented);
}

final class _ReportedUnsupportedError extends RuntimeUnsupportedError
    implements llama.LlamaUnsupportedException {
  _ReportedUnsupportedError(
    llama.LlamaUnsupportedException original,
    StackTrace originalStack,
  ) : super(
        'The selected model or runtime does not support this request.',
        cause: original,
        stackTrace: originalStack,
      );

  // Genkit reflection and telemetry format the exception with toString().
  @override
  String toString() =>
      'GenkitException: $message (Status: ${status.wireName}, Code: ${status.value})';
}
