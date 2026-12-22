part of 'litert_lm_v1_runtime.dart';

typedef _ToolConstraintProbeAbiN = Int32 Function();
typedef _ToolConstraintProbeAbiD = int Function();
typedef _ToolConstraintProbeN =
    Int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);
typedef _ToolConstraintProbeD =
    int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>);

/// Validates `toolsJson` and optional `toolChoiceJson` before calling the
/// owner probe so malformed entries cannot fall back to a text-only grammar.
bool isValidLiteRtLmToolConstraintProbeInput(
  String toolsJson, {
  String? toolChoiceJson,
}) {
  if (toolsJson.isEmpty || toolsJson.contains('\u0000')) {
    return false;
  }
  final Object? decodedTools;
  try {
    decodedTools = jsonDecode(toolsJson);
  } on FormatException {
    return false;
  }
  if (decodedTools is! List || decodedTools.isEmpty) {
    return false;
  }
  final seenNames = <String>{};
  for (final entry in decodedTools) {
    if (entry is! Map<String, dynamic>) {
      return false;
    }
    final String name;
    if (entry.containsKey('type') || entry.containsKey('function')) {
      final function = entry['function'];
      final rawName = function is Map<String, dynamic>
          ? function['name']
          : null;
      if (entry['type'] != 'function' ||
          rawName is! String ||
          rawName.isEmpty) {
        return false;
      }
      name = rawName;
    } else {
      final rawName = entry['name'];
      if (rawName is! String || rawName.isEmpty) {
        return false;
      }
      name = rawName;
    }
    if (!seenNames.add(name)) {
      return false;
    }
  }
  if (toolChoiceJson != null) {
    if (toolChoiceJson.isEmpty || toolChoiceJson.contains('\u0000')) {
      return false;
    }
    final Object? decodedChoice;
    try {
      decodedChoice = jsonDecode(toolChoiceJson);
    } on FormatException {
      return false;
    }
    if (decodedChoice == 'none') {
      return false;
    }
    if (decodedChoice is Map<String, dynamic>) {
      if (decodedChoice['type'] == 'allowed_tools' &&
          decodedChoice['mode'] == 'none') {
        return false;
      }
      final nested = decodedChoice['allowed_tools'];
      if (nested is Map<String, dynamic> && nested['mode'] == 'none') {
        return false;
      }
    }
  }
  return true;
}

/// Gate for the owner tool-call constraint probe and per-turn tool_choice ABI.
final class _V1ToolConstraints {
  const _V1ToolConstraints(this.runtime);

  final LiteRtLmV1Runtime runtime;

  static const int expectedProbeAbiVersion = 1;
  static const symbols = <String>[
    'litert_lm_native_tool_constraint_probe_abi_version',
    'litert_lm_native_probe_tool_call_constraint',
    'litert_lm_conversation_optional_args_set_tool_choice',
    'litert_lm_conversation_optional_args_create',
    'litert_lm_conversation_optional_args_delete',
    LiteRtLmLastError.clearSymbol,
  ];

  String? _unsupportedReason() {
    for (final symbol in symbols) {
      if (!runtime._library.providesSymbol(symbol)) {
        return 'missing owner export $symbol';
      }
    }
    final abi = runtime._library
        .lookupFunction<_ToolConstraintProbeAbiN, _ToolConstraintProbeAbiD>(
          'litert_lm_native_tool_constraint_probe_abi_version',
        )();
    if (abi != expectedProbeAbiVersion) {
      return 'expected tool-call constraint probe ABI '
          '$expectedProbeAbiVersion, detected $abi';
    }
    return null;
  }

  bool get supported {
    if (runtime._disposed) return false;
    try {
      return _unsupportedReason() == null;
    } on LlamaUnsupportedException {
      return false;
    } on ArgumentError {
      return false;
    }
  }

  void requireSupport() {
    final reason = _unsupportedReason();
    if (reason != null) {
      throw LlamaUnsupportedException(
        'LiteRT-LM native tool-call constraints require $reason.',
      );
    }
  }

  LiteRtLmToolConstraintProbeResult probe(
    String toolsJson, {
    String? toolChoiceJson,
  }) {
    if (runtime._disposed || runtime._engine == nullptr || !supported) {
      return LiteRtLmToolConstraintProbeResult.rejected;
    }
    if (!isValidLiteRtLmToolConstraintProbeInput(
      toolsJson,
      toolChoiceJson: toolChoiceJson,
    )) {
      return LiteRtLmToolConstraintProbeResult.rejected;
    }
    final key = (runtime._engine.address, toolsJson, toolChoiceJson);
    final cached = runtime._toolConstraintProbeCache[key];
    if (cached != null) return cached;
    final toolsPtr = toolsJson.toNativeUtf8(allocator: calloc);
    final choicePtr =
        toolChoiceJson?.toNativeUtf8(allocator: calloc) ?? nullptr;
    final clearError = runtime._library
        .lookupFunction<Void Function(), void Function()>(
          LiteRtLmLastError.clearSymbol,
        );
    final LiteRtLmToolConstraintProbeResult result;
    try {
      final status = runtime._library
          .lookupFunction<_ToolConstraintProbeN, _ToolConstraintProbeD>(
            'litert_lm_native_probe_tool_call_constraint',
          )(runtime._engine, toolsPtr, choicePtr);
      result = switch (status) {
        0 => LiteRtLmToolConstraintProbeResult.supported,
        12 when _processorLacksConstraints() =>
          LiteRtLmToolConstraintProbeResult.modelUnsupported,
        3 || 9 || 12 => LiteRtLmToolConstraintProbeResult.rejected,
        1 => throw const NativeToolConstraintProbeCancelled(),
        _ => throw LlamaInferenceException(
          'LiteRT-LM native tool-constraint probe failed with status $status.',
        ),
      };
    } finally {
      // The probe's thread-local error must not leak into a later failure.
      clearError();
      calloc.free(toolsPtr);
      if (choicePtr != nullptr) calloc.free(choicePtr);
    }
    runtime._toolConstraintProbeCache[key] = result;
    return result;
  }

  bool _processorLacksConstraints() {
    // ABI 1 forwards all native errors. Only the base processor's
    // CreateConstraint failure proves that changing turn settings or tools
    // cannot help.
    const unsupported = 'UNIMPLEMENTED: CreateConstraint is not implemented.';
    if (!runtime._library.providesSymbol(LiteRtLmLastError.messageSymbol)) {
      return false;
    }
    final message = runtime._message();
    return message != nullptr &&
        message.length == unsupported.length &&
        utf8.decode(
              message.cast<Uint8>().asTypedList(unsupported.length),
              allowMalformed: true,
            ) ==
            unsupported;
  }
}
