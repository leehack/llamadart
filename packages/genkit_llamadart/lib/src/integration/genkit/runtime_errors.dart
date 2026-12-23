import 'package:genkit/plugin.dart' as genkit;
import 'package:llamadart/llamadart.dart' as llama;

import '../../core/runtime/engine_registry.dart';

Future<T> mapRuntimeUnsupported<T>(
  Future<T> operation, {
  String? redactedMessage,
}) async {
  try {
    return await operation;
  } on llama.LlamaException catch (error) {
    if (error is! llama.LlamaUnsupportedException &&
        error is! UnsupportedCapabilityProbe) {
      rethrow;
    }
    throw RuntimeUnsupportedError(
      redactedMessage ?? error.message,
      cause: redactedMessage == null ? error : null,
    );
  }
}

final class RuntimeUnsupportedError extends genkit.GenkitException {
  RuntimeUnsupportedError(super.message, {super.cause})
    : super(status: genkit.StatusCode.unimplemented);
}
