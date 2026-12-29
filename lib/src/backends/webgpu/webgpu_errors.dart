import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import '../../core/exceptions.dart';
import 'interop.dart';
import 'webgpu_decision.dart';

/// Preserves argument validation as a typed backend failure.
T webGpuValidateArguments<T>(T Function() call) {
  try {
    return call();
  } on ArgumentError catch (error) {
    throw LlamaArgumentException(
      webGpuBridgeErrorText(error),
      name: error.name,
      invalidValue: error.invalidValue,
    );
  }
}

// Only the pinned bridge's TypeError/RangeError validator messages establish
// argument provenance. Worker transport can erase their names; direct runtime
// failures can share those names. Keep both paths on the same allowlist.
// Source emissions and routing: doc/webgpu_bridge.md, "Request errors".
final RegExp _bridgeArgument = RegExp(
  r'^(?:CompletionOptions\.(?:presencePenalty|minP) must be a finite number|'
  r'CompletionOptions\.topLogprobs must be an integer from 0 to 20|'
  r'CompletionOptions\.(?:typicalP|topNSigma|xtcProbability|xtcThreshold|'
  r'dynatempRange|dynatempExponent|mirostat(?:Tau|Eta)?|dryMultiplier|dryBase|'
  r'dryAllowedLength|dryPenaltyLastN|temp|penalty) must be a finite number |'
  r'CompletionOptions\.(?:xtcThreshold requires a positive xtcProbability\.|'
  r'dynatempExponent requires a positive dynatempRange\.|'
  r'dynatempRange requires temp at most 1000000 and temp minus dynatempRange at least 0\.01\.|'
  r'mirostatTau and mirostatEta require mirostat 1 or 2\.|'
  r'mirostat requires positive temp\.|mirostat replaces typicalP, topNSigma, XTC, and dynatemp\.|'
  r'dryAllowedLength must be smaller than dryPenaltyLastN\.|'
  r'drySequenceBreakers (?:must be an array of strings\.|needs at most 64 distinct nonempty strings of at most 40 UTF-8 bytes without NUL\.)|'
  r'logitBias (?:must be a record of token IDs to biases\.|needs nonnegative integer token IDs and values from -10000 to 10000 or negative infinity\.)|'
  r'presencePenalty must be from -100 to 100 with sampler controls\.)|'
  r'Failed to start generation: (?:'
  r'logitBias requires a token ID in the loaded vocabulary and a bias from -10000 to 10000 or negative infinity|'
  r'logitBias and runtime suppression leave no token to sample|'
  r'Invalid DRY settings: dryAllowedLength must be smaller than the effective dryPenaltyLastN window|'
  r'dryMultiplier can leave no finite candidate with grammar, thinkingBudget or token bans|'
  r'Failed to initialize DRY sampler: the model vocabulary cannot tokenize a drySequenceBreakers entry)$|'
  r'CompletionOptions\.thinkingBudget(?: must be an object\.|'
  r'\.(?:startTag|endTag) must be a non-empty string\.|'
  r'\.forcedMessage must be a string\.|'
  r'\.maxTokens must be an integer from )|'
  r'CompletionOptions\.(?:grammar(?:Root)? contains U\+0000, which the core cannot read\.|'
  r'grammarRoot must be a non-empty string\.|'
  r'grammarLazy must be a boolean;|'
  r'(?:grammarLazy|grammarRoot) needs a non-empty CompletionOptions\.grammar\.|'
  r'grammarLazy needs at least one CompletionOptions\.grammarTriggers entry\.|'
  r'grammarTriggers(?: must be an array\.|\[\d+\](?: must be an object\.|'
  r'\.type must be one of |\.token must be an integer from |'
  r'\.value must be a non-empty string\.|'
  r'\.value contains U\+0000, which the core cannot read\.)))|'
  r'CompletionOptions\.speculativeDecoding(?: must be an object\.|'
  r'\.strategies (?:must be a non-empty array\.|has an unknown strategy )|'
  r'\.(?:draftTokenMax|draftTokenMin|ngramSizeN|ngramSizeM|ngramMinHits|'
  r'ngramMatch|ngramTokenMin|ngramTokenMax) must be an integer from |'
  r'\.(?:ngramTokenMin|draftTokenMin) \([^)]*\) must not exceed |'
  r'\.(?:minProbability|draftSplitProbability) must be a number from 0 to 1;|'
  r'\.(?:ngramCacheStatic|ngramCacheDynamic) (?:is empty\.|'
  r'must be a URL string, an ArrayBuffer or a typed array\.))|'
  r'LoRA adapter (?:handle must be a positive integer, got |'
  r'scale (?:must be a finite number, got |[^ ]+ is outside the 32-bit float range\.)|'
  r'source must be a URL string, an ArrayBuffer or a typed array\.)|'
  r'Next-token (?:candidates(?: must be an array or typed array of token ids\.|'
  r'\[\d+\] is .*; expected a 32-bit integer\.)|'
  r'scoring prompt must be a string\.|topK is .*; expected a 32-bit integer\.))',
);

const _samplerOption =
    r'(?:typicalP|topNSigma|xtcProbability|dynatempRange|mirostat|dryMultiplier|logitBias)';
const _optionalCompletion =
    r'(?:presencePenalty|minP|thinkingBudget\.(?:pauseGrammar|naturalEndTags)|thinkingBudget|grammarLazy|grammarRoot|penaltyPromptTokensWithGrammar|speculativeDecoding|'
    'ignoreEos|topLogprobs|$_samplerOption)';
final _bridgeUnsupportedCompletion = RegExp(
  r'^The loaded WebGPU core does not support CompletionOptions\.'
  '$_optionalCompletion'
  r'(?: or CompletionOptions\.'
  '$_optionalCompletion'
  r')*\.$',
);
final _bridgeUnsupportedSampler = RegExp(
  r'CompletionOptions\.'
  '$_samplerOption'
  r'(?= |\.)',
);

/// Bridge release and loaded-core requirements for extended sampler controls.
const String webGpuSamplerControlsRequired =
    'WebGPU typicalP, topNSigma, XTC, dynamic temperature, Mirostat, DRY and '
    'logit bias require bridge assets v0.1.104+ and the corresponding flags '
    'from getCompletionCapabilities() on the loaded core.';

/// Bridge release and loaded-core requirements for end-of-generation suppression.
const String webGpuIgnoreEosRequired =
    'WebGPU GenerationParams.ignoreEos requires bridge assets v0.1.97+ and '
    'ignoreEos: true from getCompletionCapabilities() on the loaded core.';

/// Bridge release and runtime requirements for WebGPU token logprobs.
const String webGpuTopLogprobsRequired =
    'WebGPU GenerationParams.topLogprobs requires bridge assets v0.1.112+ '
    'with supportsTokenLogprobs and topLogprobs: true from '
    'getCompletionCapabilities().';

/// Required core capability for template-derived thinking-budget ends.
const String webGpuThinkingBudgetMultiEndRequired =
    'WebGPU template-derived thinking-budget ends require bridge assets '
    'v0.1.87+ whose core reports thinkingBudgetMultiEnd.';

/// Maps stable bridge errors that require the caller to reload the model.
LlamaModelUnloadedException? webGpuModelUnloadedError(Object error) {
  if (error is LlamaModelUnloadedException) return error;
  try {
    final object = error as JSObject;
    final code = object.getProperty<JSAny?>('code'.toJS);
    if (code.isA<JSString>()) {
      return switch ((code as JSString).toDart) {
        'MODEL_UNLOADED_AFTER_CORE_ABORT' ||
        'MODEL_UNLOADED_AFTER_WORKER_FALLBACK' => LlamaModelUnloadedException(),
        _ => null,
      };
    }
  } catch (_) {
    // Primitive rejections carry no bridge error code.
  }
  return null;
}

/// Maps the bridge's typed projector stack overflow (assets v0.1.102+).
LlamaUnsupportedException? webGpuMultimodalWorkerUnsupportedError(
  Object error,
) {
  try {
    final object = error as JSObject;
    final name = object.getProperty<JSAny?>('name'.toJS);
    final code = object.getProperty<JSAny?>('code'.toJS);
    if (name.isA<JSString>() &&
        (name as JSString).toDart == 'MultimodalWorkerUnsupportedError' &&
        code.isA<JSString>() &&
        (code as JSString).toDart == 'MULTIMODAL_WORKER_UNSUPPORTED') {
      return LlamaUnsupportedException(
        'Multimodal projector loading is unsupported in this Web worker. '
        'The call stack overflowed on a CPU-loaded model '
        '(observed on iOS 18.3.2 WebKit). Use a compatible browser or a native '
        'build for media, or load without a projector for text-only use.',
      );
    }
  } catch (_) {
    // Dart errors and primitive JS rejections do not carry these fields.
  }
  return null;
}

/// Preserves direct core retirement when a capability preflight would mask it.
void webGpuThrowIfModelUnloaded(LlamaWebGpuBridge bridge) {
  final bool unloaded;
  try {
    final metadata = bridge.getModelMetadata();
    if (metadata == null ||
        metadata
                .getProperty<JSString?>('llamadart.webgpu.execution'.toJS)
                ?.toDart !=
            'main-thread' ||
        metadata
                .getProperty<JSString?>('llamadart.webgpu.model_bytes'.toJS)
                ?.toDart !=
            '0') {
      return;
    }
    // The bridge publishes core_retired on the direct runtime snapshot. The
    // model byte count distinguishes retirement from notes retained after load.
    final notes = metadata
        .getProperty<JSString?>('llamadart.webgpu.runtime_notes'.toJS)
        ?.toDart;
    unloaded = notes?.split(';').contains('core_retired') ?? false;
  } catch (_) {
    return;
  }
  if (unloaded) throw LlamaModelUnloadedException();
}

/// Reads a stable code from a JavaScript bridge rejection.
String? webGpuBridgeErrorCode(Object error) {
  try {
    final value = (error as JSObject)['code'];
    return value.isA<JSString>() ? (value as JSString).toDart : null;
  } catch (_) {
    return null;
  }
}

/// Maps request failures with stable codes shared by multiple operations.
LlamaException? webGpuBridgeCodedRequestError(String? code) {
  switch (code) {
    case 'WORKER_METHOD_UNSUPPORTED':
      return LlamaUnsupportedException(
        'The Web bridge worker does not support this operation. Update the '
        'bridge module, worker and Wasm core together with '
        'dart run llamadart:web_setup, then reload the page.',
      );
    case 'CORE_INPUT_TOO_LARGE':
      return LlamaInferenceException(
        'The input is too large for the Web runtime. Shorten it or split it '
        'into smaller requests.',
      );
    default:
      return null;
  }
}

/// Classifies request rejections without reclassifying unknown runtime errors.
///
/// General request validators expose JS RangeError/TypeError. Media embedding
/// stable codes are handled separately by the embedding operation fallback.
LlamaException? webGpuBridgeRequestError(
  Object error, {
  Iterable<String> sourceUrls = const <String>[],
}) {
  if (error is LlamaException) return error;
  if (webGpuBridgeErrorCode(error) == 'CORE_INPUT_TOO_LARGE') {
    final message = webGpuBridgeErrorText(error, sourceUrls: sourceUrls);
    if (message.startsWith('CompletionOptions.grammarTriggers[')) {
      return LlamaArgumentException(message);
    }
  }
  final typed =
      webGpuModelUnloadedError(error) ??
      webGpuBridgeCodedRequestError(webGpuBridgeErrorCode(error));
  if (typed != null) return typed;
  String? name;
  try {
    final value = (error as JSObject).getProperty<JSAny?>('name'.toJS);
    if (value.isA<JSString>()) name = (value as JSString).toDart;
  } catch (_) {
    // Dart errors and primitive JS rejections have no JS error name.
  }
  final message = webGpuBridgeErrorText(error, sourceUrls: sourceUrls);
  if (message.contains(' is not supported for diffusion language models ')) {
    return LlamaUnsupportedException(message);
  }
  final missingSampler = _bridgeUnsupportedSampler.hasMatch(message);
  final missingIgnoreEos = message.contains('CompletionOptions.ignoreEos');
  final missingLogprobs = message.contains('CompletionOptions.topLogprobs');
  if (name == 'Error' &&
      (missingSampler ||
          missingIgnoreEos ||
          missingLogprobs ||
          message.contains('CompletionOptions.grammar') ||
          message.contains('CompletionOptions.thinkingBudget') ||
          message.contains(
            'CompletionOptions.penaltyPromptTokensWithGrammar',
          )) &&
      _bridgeUnsupportedCompletion.hasMatch(message)) {
    return LlamaUnsupportedException(
      [
        message,
        if (message.contains('CompletionOptions.thinkingBudget.naturalEndTags'))
          webGpuThinkingBudgetMultiEndRequired,
        if (missingSampler) webGpuSamplerControlsRequired,
        if (missingIgnoreEos) webGpuIgnoreEosRequired,
        if (missingLogprobs) webGpuTopLogprobsRequired,
      ].join(' '),
    );
  }
  if (name == 'Error' &&
      (message ==
              'CompletionOptions.topLogprobs cannot be combined with speculativeDecoding.' ||
          message.startsWith(
            'Failed to start generation: topLogprobs cannot be combined with speculativeDecoding',
          ))) {
    return LlamaUnsupportedException(message);
  }
  if (name == 'Error' &&
      (message ==
              'Failed to start generation: Failed to initialize sampler chain '
                  '(invalid grammar)' ||
          message ==
              'Generation step failed: The lazy grammar rejected the text '
                  'that triggered it')) {
    return LlamaInferenceException(
      'WebGPU grammar generation failed.',
      message,
    );
  }
  if ((name == 'RangeError' || name == 'TypeError' || name == 'Error') &&
      _bridgeArgument.hasMatch(message)) {
    return LlamaArgumentException(message);
  }
  return null;
}

/// The bridge's `CrossOriginIsolationError` code, which the worker path keeps
/// on the error it rebuilds in the page.
const String _crossOriginIsolationRequiredCode =
    'CROSS_ORIGIN_ISOLATION_REQUIRED';

/// Returns [LlamaUnsupportedException] when [error] is the bridge's
/// `CrossOriginIsolationError` (assets `v0.1.85+`), otherwise null.
LlamaUnsupportedException? webGpuCrossOriginIsolationError(Object error) {
  if (error is LlamaException) return null;
  try {
    final object = error as JSObject;
    final code = object.getProperty<JSAny?>('code'.toJS);
    final name = object.getProperty<JSAny?>('name'.toJS);
    final isIsolationError =
        (code.isA<JSString>() &&
            (code as JSString).toDart == _crossOriginIsolationRequiredCode) ||
        (name.isA<JSString>() &&
            (name as JSString).toDart == 'CrossOriginIsolationError');
    if (!isIsolationError) return null;
  } catch (_) {
    return null;
  }
  return webGpuCrossOriginIsolationRequired();
}

/// Reports the headers required for the threaded Web core.
LlamaUnsupportedException webGpuCrossOriginIsolationRequired() =>
    LlamaUnsupportedException(
      'The Web runtime needs cross-origin isolation (COOP/COEP) for shared '
      'memory, which this page does not have. Serve the page with '
      '"Cross-Origin-Opener-Policy: same-origin" and '
      '"Cross-Origin-Embedder-Policy: require-corp". '
      '"credentialless" does not isolate Safari.',
    );

/// The stable fields carried by a bridge core-asset error on either runtime.
({String code, String? asset})? webGpuCoreAssetError(Object error) {
  try {
    final object = error as JSObject;
    String? string(String key) {
      final value = object[key];
      return value.isA<JSString>() ? (value as JSString).toDart : null;
    }

    final code = string('code');
    if (string('name') == 'CoreAssetError' && code != null) {
      return (code: code, asset: string('asset'));
    }
  } catch (_) {
    // Primitive rejections carry no bridge error code.
  }
  return null;
}

/// Required bridge capability for an explicit JS-backed staging request.
const String webGpuJsBackedStagingRequired =
    'JS-backed model staging (ModelParams.jsBackedModelStaging) requires '
    'llama-web-bridge-assets v0.1.92+ exposing '
    'LlamaWebGpuBridge.supportsJsBackedModelStaging with a staging-capable '
    'worker and Wasm core (ABI v3+). Run dart run llamadart:web_setup to '
    'update bridge assets, or omit or disable jsBackedModelStaging.';

/// The bridge worker or Wasm core cannot apply JS-backed staging.
class WebGpuJsBackedStagingUnsupported extends LlamaUnsupportedException {
  /// Creates the pre-transfer capability diagnostic.
  WebGpuJsBackedStagingUnsupported()
    : super('MODEL_STAGING_UNSUPPORTED: $webGpuJsBackedStagingRequired');
}

final RegExp _stagingErrorPath = RegExp(
  r'''(?:[a-zA-Z][a-zA-Z0-9+.-]*:)?[/\\][^\s'"<>),;]+''',
);

const String _modelTransferLengthErrorCode = 'MODEL_TRANSFER_LENGTH_ERROR';

final RegExp _legacyModelTransferLengthMessage = RegExp(
  r'^Model response (?:did not match its declared decoded size|'
  r'ended before its declared byte length|exceeded its declared byte length|'
  r'reported conflicting Content-Range and X-Linked-Size totals|'
  r'staged \d+ bytes, expected (?:at least )?\d+)\.$',
);

/// Maps terminal staging and length failures by the bridge's wire identifiers.
LlamaException? webGpuModelStagingError(
  Object error, {
  Iterable<String> sourceUrls = const <String>[],
}) {
  final String name;
  final String code;
  try {
    final object = error as JSObject;
    final rawName = object['name'];
    final rawCode = object['code'];
    if (!rawName.isA<JSString>()) return null;
    name = (rawName as JSString).toDart;
    if (rawCode.isA<JSString>()) {
      code = (rawCode as JSString).toDart;
    } else {
      // Legacy bridges expose the name and message without a code.
      if (rawCode != null || name != 'ModelTransferLengthError') return null;
      final rawMessage = object['message'];
      if (!rawMessage.isA<JSString>() ||
          !_legacyModelTransferLengthMessage.hasMatch(
            (rawMessage as JSString).toDart,
          )) {
        return null;
      }
      code = _modelTransferLengthErrorCode;
    }
  } catch (_) {
    return null;
  }

  if (name == 'ModelStagingError') {
    switch (code) {
      case 'MODEL_STAGING_UNSUPPORTED':
        return WebGpuJsBackedStagingUnsupported();
      case 'MODEL_TENSOR_SIZE_LIMIT_EXCEEDED':
        return LlamaUnsupportedException(
          '$code: Model tensors, individually or in total, exceed the wasm32 '
          '4 GiB limit. '
          'Use ModelParams(preferMemory64: true) with a memory64-capable browser.',
        );
    }
  }

  final message = switch ((name, code)) {
    ('ModelStagingError', 'MODEL_STAGING_ALLOCATION_FAILED') =>
      'JS-backed model staging could not allocate JavaScript memory',
    ('ModelStagingError', 'MODEL_STAGING_MOUNT_FAILED') =>
      'JS-backed model staging could not mount or retain its private filesystem',
    ('ModelTransferLengthError', _modelTransferLengthErrorCode) =>
      'Web model transfer length did not match the declared response size',
    _ => null,
  };
  if (message == null) return null;
  return LlamaModelException(
    '$message ($code).',
    webGpuBridgeErrorText(
      error,
      sourceUrls: sourceUrls,
    ).replaceAll(_stagingErrorPath, '<path>'),
  );
}

final RegExp _gpuUnavailableNote = RegExp(r'(?:^|;)gpu_unavailable:([^;]+)');

/// Why the bridge ran without GPU layers, from its `gpu_unavailable:<reason>`
/// runtime note (assets `v0.1.85+`), or an empty string.
String webGpuUnavailableDetail(String runtimeNotes) {
  final reason = _gpuUnavailableNote.firstMatch(runtimeNotes)?.group(1);
  return switch (reason) {
    null => '',
    'no_webgpu' => ' The browser exposes no WebGPU.',
    'no_adapter' => ' The browser granted no WebGPU adapter.',
    'adapter_missing_shader_f16' =>
      ' WebGPU needs the shader-f16 feature, which this adapter does not '
          'expose. On Linux with an NVIDIA GPU, Chrome exposes it only with '
          'driver 615.71 or newer.',
    _ => ' The bridge reported gpu_unavailable:$reason.',
  };
}
