import 'package:genkit/plugin.dart' as genkit;
import 'package:llamadart/llamadart.dart' as llama;

import '../../api/runtime_error_cause.dart';
import '../../core/runtime/engine_registry.dart';

const _unsupported =
    'The selected model or runtime does not support this request.';
const _failed = 'The selected model or runtime failed to process this request.';

Future<T> mapRuntimeErrors<T>(
  Future<T> operation, {
  String? redactedMessage,
}) async {
  try {
    return await operation;
  } on UnsupportedCapabilityProbe catch (error) {
    throw _ReportedUnsupportedProbe(redactedMessage ?? error.message);
  } on llama.LlamaModelUnloadedException {
    // The final core type is already safe to expose and remains directly catchable.
    rethrow;
  } on llama.LlamaException catch (error, stackTrace) {
    if (redactedMessage != null) {
      if (error is llama.LlamaUnsupportedException) {
        throw RuntimeUnsupportedError(redactedMessage);
      }
      throw _SafeRuntimeError(_failed, status: genkit.StatusCode.unknown);
    }
    throw _wrapRuntimeException(error, stackTrace);
  }
}

genkit.GenkitException _wrapRuntimeException(
  llama.LlamaException error,
  StackTrace stack,
) => switch (error) {
  llama.LlamaUnsupportedException() => _ReportedUnsupportedError(error, stack),
  llama.LlamaGpuMemoryFitException() => _ReportedGpuMemoryFitError(
    error,
    stack,
  ),
  llama.LlamaModelFormatException() => _ReportedModelFormatError(error, stack),
  llama.LlamaModelException() => _ReportedModelError(error, stack),
  llama.LlamaArgumentException() => _ReportedArgumentError(error, stack),
  llama.LlamaContextException() => _ReportedContextError(error, stack),
  llama.LlamaEmbeddingInputTooLongException() =>
    _ReportedEmbeddingInputTooLongError(error, stack),
  llama.LlamaInferenceException() => _ReportedInferenceError(error, stack),
  llama.LlamaBackendInitializationException() =>
    _ReportedBackendInitializationError(error, stack),
  SanitizedRuntimeStateException() => _ReportedStateError.sanitized(error),
  llama.LlamaStateException() => _ReportedStateError(error, stack),
  _ => _ReportedLlamaError(error, stack),
};

base class _SafeRuntimeError extends genkit.GenkitException {
  _SafeRuntimeError(
    super.message, {
    required genkit.StatusCode status,
    super.cause,
    super.stackTrace,
  }) : super(status: status);

  // Genkit reflection and telemetry format the exception with toString().
  @override
  String toString() {
    final summary =
        'GenkitException: $message (Status: ${status.wireName}, Code: ${status.value})';
    return cause is LlamaDartErrorCause
        ? '$summary\nRead LlamaDartErrorCause.exception on GenkitException.cause for the original error.'
        : summary;
  }
}

final class RuntimeUnsupportedError extends _SafeRuntimeError {
  RuntimeUnsupportedError(super.message, {super.cause, super.stackTrace})
    : super(status: genkit.StatusCode.unimplemented);
}

final class _ReportedUnsupportedError extends RuntimeUnsupportedError
    implements llama.LlamaUnsupportedException {
  _ReportedUnsupportedError(
    llama.LlamaUnsupportedException error,
    StackTrace stack,
  ) : super(
        _unsupported,
        cause: LlamaDartErrorCause(error, summary: _unsupported),
        stackTrace: stack,
      );
}

final class _ReportedUnsupportedProbe extends RuntimeUnsupportedError
    implements llama.LlamaStateException {
  _ReportedUnsupportedProbe(super.message);
}

base class _ReportedLlamaError<T extends llama.LlamaException>
    extends _SafeRuntimeError
    implements llama.LlamaException {
  _ReportedLlamaError(this._original, StackTrace stack)
    : super(
        _failed,
        status: genkit.StatusCode.unknown,
        cause: LlamaDartErrorCause(_original, summary: _failed),
        stackTrace: stack,
      );

  _ReportedLlamaError.sanitized(this._original)
    : super(_original.message, status: genkit.StatusCode.unknown);

  final T _original;
}

final class _ReportedModelError
    extends _ReportedLlamaError<llama.LlamaModelException>
    implements llama.LlamaModelException {
  _ReportedModelError(super.original, super.stack);
}

final class _ReportedGpuMemoryFitError
    extends _ReportedLlamaError<llama.LlamaGpuMemoryFitException>
    implements llama.LlamaGpuMemoryFitException {
  _ReportedGpuMemoryFitError(super.original, super.stack);

  @override
  llama.GpuMemoryFitReport? get report => _original.report;
}

final class _ReportedModelFormatError
    extends _ReportedLlamaError<llama.LlamaModelFormatException>
    implements llama.LlamaModelFormatException {
  _ReportedModelFormatError(super.original, super.stack);

  @override
  llama.ModelFormat get detected => _original.detected;

  @override
  llama.ModelFormat get declared => _original.declared;
}

final class _ReportedArgumentError
    extends _ReportedLlamaError<llama.LlamaArgumentException>
    implements llama.LlamaArgumentException {
  _ReportedArgumentError(super.original, super.stack);

  @override
  String? get name => _original.name;

  @override
  Object? get invalidValue => _original.invalidValue;
}

final class _ReportedContextError
    extends _ReportedLlamaError<llama.LlamaContextException>
    implements llama.LlamaContextException {
  _ReportedContextError(super.original, super.stack);
}

final class _ReportedInferenceError
    extends _ReportedLlamaError<llama.LlamaInferenceException>
    implements llama.LlamaInferenceException {
  _ReportedInferenceError(super.original, super.stack);
}

final class _ReportedEmbeddingInputTooLongError
    extends _ReportedLlamaError<llama.LlamaEmbeddingInputTooLongException>
    implements llama.LlamaEmbeddingInputTooLongException {
  _ReportedEmbeddingInputTooLongError(super.original, super.stack);

  @override
  int get maxInputTokens => _original.maxInputTokens;

  @override
  int? get actualTokens => _original.actualTokens;
}

final class _ReportedBackendInitializationError
    extends _ReportedLlamaError<llama.LlamaBackendInitializationException>
    implements llama.LlamaBackendInitializationException {
  _ReportedBackendInitializationError(super.original, super.stack);
}

final class _ReportedStateError
    extends _ReportedLlamaError<llama.LlamaStateException>
    implements llama.LlamaStateException {
  _ReportedStateError(super.original, super.stack);

  _ReportedStateError.sanitized(super.original) : super.sanitized();
}
