part of 'llama_cpp_service.dart';

/// Diffusion language model sessions on the native worker.
extension LlamaCppServiceDiffusion on LlamaCppService {
  /// Whether the context and native runtime accept diffusion text generation.
  bool supportsDiffusionGeneration(int contextHandle) {
    final context = _contexts[contextHandle];
    final model = _models[_contextToModel[contextHandle]];
    if (context == null || !context.diffusionSupported || model == null) {
      return false;
    }
    try {
      _calls.failures.ensureUsable(context.pointer, 'This context');
      _calls.failures.ensureUsable(model.pointer, 'This model');
      return true;
    } on LlamaStateException {
      return false;
    }
  }

  bool _probeDiffusionContext(int contextHandle) {
    try {
      _diffusionContext(contextHandle);
      return true;
    } on LlamaException {
      return false;
    }
  }

  ({
    DiffusionNativeApi api,
    _LlamaContextWrapper context,
    int modelHandle,
    Pointer<llama_model> model,
    int mask,
    int capacity,
  })
  _diffusionContext(int contextHandle) {
    final context = _contexts[contextHandle];
    final modelHandle = _contextToModel[contextHandle];
    final model = _models[modelHandle];
    if (context == null || model == null || modelHandle == null) {
      throw LlamaStateException('The diffusion context is no longer loaded.');
    }
    context.requireSerial('Diffusion text generation');
    _requireAdmittedRuntime('Diffusion text generation');
    final api = _diffusionApi;
    if (api == null) {
      throw LlamaUnsupportedException(DiffusionNativeApi.runtimeRequirement);
    }
    return using((arena) {
      final info = arena<DiffusionNativeInfo>();
      info.ref.structSize = sizeOf<DiffusionNativeInfo>();
      final status = _calls.diffusionGetInfo(
        api,
        model.pointer,
        context.pointer,
        info,
      );
      _checkDiffusionStatus(status, 'probe');
      if (info.ref.apiVersion != DiffusionNativeApi.version) {
        throw LlamaUnsupportedException(DiffusionNativeApi.runtimeRequirement);
      }
      return (
        api: api,
        context: context,
        modelHandle: modelHandle,
        model: model.pointer,
        mask: info.ref.maskToken,
        capacity: info.ref.maxLength,
      );
    });
  }

  Stream<DiffusionGenerationUpdate> _generateDiffusion(
    int contextHandle,
    String prompt,
    DiffusionGenerationParams options,
    int cancelFlagAddress,
  ) async* {
    final cancelFlag = Pointer<Int8>.fromAddress(cancelFlagAddress);
    if (cancelFlag.value != 0) return;
    _ensureNoActiveTts(contextHandle, 'generate diffusion text');
    if (_generatingContexts.containsKey(contextHandle)) {
      throw LlamaStateException(
        'Generation is already active on this context.',
      );
    }
    final (:api, :context, :modelHandle, :model, :mask, :capacity) =
        _diffusionContext(contextHandle);
    final contextPointer = context.pointer;
    final architecture = _modelArchitecture(modelHandle);
    final schedule =
        options.schedule ??
        (architecture == 'llada' || architecture == 'llada-moe'
            ? const DiffusionSchedule.block()
            : const DiffusionSchedule.timestep());
    _validateDiffusionParams(options, schedule);
    final input = tokenize(modelHandle, prompt, true);
    if (input.isEmpty) {
      throw LlamaArgumentException(
        'The diffusion prompt must produce at least one token.',
        name: 'prompt',
      );
    }
    final outputEnd = input.length + options.maxTokens;
    final blockLength = schedule.blockLength;
    final canvas = blockLength == null
        ? outputEnd
        : _roundDiffusionUp(outputEnd, blockLength);
    final configured = _contextParams[contextHandle]!;
    if (canvas > math.min(configured.n_ctx, capacity)) {
      final exceeded = [
        if (canvas > configured.n_ctx)
          'ModelParams.contextSize (${configured.n_ctx})',
        if (canvas > configured.n_batch)
          'ModelParams.batchSize (${configured.n_batch})',
        if (canvas > configured.n_ubatch)
          'ModelParams.microBatchSize (${configured.n_ubatch})',
      ].join(', ');
      throw LlamaContextException(
        'Diffusion canvas of $canvas tokens exceeds '
        '${exceeded.isEmpty ? 'the runtime limit ($capacity)' : exceeded}.',
      );
    }
    final steps = blockLength == null
        ? options.steps
        : _roundDiffusionUp(options.steps, canvas ~/ blockLength);
    if (steps > 0x7fffffff) {
      throw LlamaArgumentException(
        'Diffusion step count exceeds the native limit after block rounding.',
        name: 'steps',
        invalidValue: options.steps,
      );
    }
    if (cancelFlag.value != 0) return;

    final endTokens = _calls.endOfGenerationTokens(model).toSet();
    final session = using((arena) {
      final params = arena<DiffusionNativeParams>();
      params.ref = api.paramsDefault();
      params.ref
        ..steps = steps
        ..maxLength = canvas
        ..algorithm = switch (options.algorithm) {
          DiffusionAlgorithm.origin => 0,
          DiffusionAlgorithm.entropyBased => 1,
          DiffusionAlgorithm.marginBased => 2,
          DiffusionAlgorithm.random => 3,
          DiffusionAlgorithm.confidenceBased => 4,
        }
        ..schedule = blockLength == null ? 0 : 1
        ..epsilon = schedule.epsilon ?? 0
        ..blockLength = blockLength ?? 0
        ..temperature = options.temp
        ..topK = options.topK
        ..topP = options.topP
        ..seed = options.seed
        ..cfgScale = options.cfgScale;
      final tokens = arena<Int32>(input.length);
      tokens.asTypedList(input.length).setAll(0, input);
      final status = arena<Int>();
      final created = _calls.diffusionInit(
        api,
        model,
        contextPointer,
        tokens,
        input.length,
        params,
        status,
      );
      if (created == nullptr) {
        _checkDiffusionStatus(status.value, 'initialization');
        throw LlamaInferenceException('Native diffusion returned no session.');
      }
      return created;
    });

    _generatingContexts[contextHandle] = 1;
    context.performanceAvailable = false;
    var abortInstalled = false;
    void clearAbortCallback() {
      if (!abortInstalled) return;
      abortInstalled = false;
      _calls.setPromptAbortCallback(contextPointer, nullptr, nullptr);
    }

    int guarded(String operation, int Function() call) =>
        _calls.diffusionSessionCall(
          operation,
          model,
          contextPointer,
          session,
          call,
          clearAbortCallback: clearAbortCallback,
        );

    try {
      _checkDiffusionStatus(
        guarded(
          'set_cancel_flag',
          () => api.setCancelFlag(session, cancelFlag),
        ),
        'cancel flag attachment',
      );
      _calls.setPromptAbortCallback(
        contextPointer,
        api.abortCallback,
        cancelFlag,
      );
      abortInstalled = true;
      while (cancelFlag.value == 0) {
        final update = using((arena) {
          final progress = arena<DiffusionNativeProgress>();
          progress.ref.structSize = sizeOf<DiffusionNativeProgress>();
          final status = guarded('step', () => api.step(session, progress));
          if (status == DiffusionNativeApi.cancelled) return null;
          _checkDiffusionStatus(status, 'step', api: api, session: session);
          if (cancelFlag.value != 0) return null;
          final state = progress.ref.state;
          if (state != DiffusionNativeApi.running &&
              state != DiffusionNativeApi.done) {
            throw LlamaInferenceException(
              'Invalid native diffusion state $state.',
            );
          }
          final tokens = arena<Int32>(canvas);
          final count = arena<Size>();
          _checkDiffusionStatus(
            guarded(
              'read_tokens',
              () => api.readTokens(session, tokens, canvas, count),
            ),
            'token read',
            api: api,
            session: session,
          );
          if (count.value != canvas || progress.ref.tokenCount != canvas) {
            throw LlamaInferenceException(
              'Invalid native diffusion canvas length.',
            );
          }
          final (:visible, :masked) = diffusionOutput(
            tokens.asTypedList(canvas),
            start: input.length,
            end: outputEnd,
            mask: mask,
            endTokens: endTokens,
          );
          return DiffusionGenerationUpdate(
            step: progress.ref.step,
            totalSteps: progress.ref.totalSteps,
            text: detokenize(modelHandle, visible, false),
            maskedTokens: masked,
            isFinal: state == DiffusionNativeApi.done,
          );
        });
        if (update == null || cancelFlag.value != 0) break;
        yield update;
        if (update.isFinal) break;
        await Future<void>.delayed(Duration.zero);
      }
    } finally {
      try {
        _calls.diffusionFree(api, session);
      } finally {
        clearAbortCallback();
        _generatingContexts.remove(contextHandle);
      }
    }
  }
}

/// Projects the requested output window of the native canvas.
({List<int> visible, int masked}) diffusionOutput(
  Int32List tokens, {
  required int start,
  required int end,
  required int mask,
  required Set<int> endTokens,
}) {
  final visible = <int>[];
  var masked = 0;
  var reachedEnd = false;
  for (var index = start; index < end; index++) {
    final token = tokens[index];
    if (token == mask) {
      masked++;
    } else if (!reachedEnd) {
      reachedEnd = endTokens.contains(token);
      if (!reachedEnd) visible.add(token);
    }
  }
  return (visible: visible, masked: masked);
}

int _roundDiffusionUp(int value, int multiple) =>
    ((value + multiple - 1) ~/ multiple) * multiple;

void _validateDiffusionParams(
  DiffusionGenerationParams options,
  DiffusionSchedule schedule,
) {
  const maxInt32 = 0x7fffffff;
  const maxFloat = 3.4028234663852886e38;
  final invalid = switch (options) {
    DiffusionGenerationParams(:final maxTokens)
        when maxTokens <= 0 || maxTokens > maxInt32 =>
      ('maxTokens', maxTokens),
    DiffusionGenerationParams(:final steps)
        when steps <= 0 || steps > maxInt32 =>
      ('steps', steps),
    DiffusionGenerationParams(:final temp)
        when !temp.isFinite || temp.abs() > maxFloat =>
      ('temp', temp),
    DiffusionGenerationParams(:final topK)
        when topK < -0x80000000 || topK > maxInt32 =>
      ('topK', topK),
    DiffusionGenerationParams(:final topP)
        when !topP.isFinite || topP < 0 || topP > maxFloat =>
      ('topP', topP),
    DiffusionGenerationParams(:final seed) when seed < 0 || seed > 0xffffffff =>
      ('seed', seed),
    DiffusionGenerationParams(:final cfgScale)
        when !cfgScale.isFinite || cfgScale < 0 || cfgScale > maxFloat =>
      ('cfgScale', cfgScale),
    _ => switch (schedule) {
      DiffusionSchedule(:final blockLength?)
          when blockLength <= 0 || blockLength > maxInt32 =>
        ('blockLength', blockLength),
      DiffusionSchedule(:final epsilon?)
          when !epsilon.isFinite || epsilon < 0 || epsilon > 1 =>
        ('epsilon', epsilon),
      _ => null,
    },
  };
  if (invalid != null) {
    final (name, value) = invalid;
    throw LlamaArgumentException(
      'Invalid diffusion generation $name: $value.',
      name: name,
      invalidValue: value,
    );
  }
}

void _checkDiffusionStatus(
  int status,
  String operation, {
  DiffusionNativeApi? api,
  Pointer<DiffusionNativeSession>? session,
}) {
  if (status == DiffusionNativeApi.ok) return;
  final diagnostic = api == null || session == null
      ? nullptr
      : api.lastError(session);
  final detail = diagnostic == nullptr
      ? null
      : diagnostic.cast<Utf8>().toDartString();
  throw switch (status) {
    DiffusionNativeApi.invalidArgument => LlamaArgumentException(
      'Native diffusion $operation rejected the canvas or options.',
    ),
    DiffusionNativeApi.unsupported => LlamaUnsupportedException(
      'Diffusion text generation requires a diffusion GGUF with a mask token.',
    ),
    DiffusionNativeApi.invalidState => LlamaStateException(
      'The native diffusion session cannot perform $operation in its current state.',
    ),
    DiffusionNativeApi.memoryLimit => LlamaContextException(
      'Diffusion logits exceed the native 1 GiB limit. Reduce maxTokens or cfgScale.',
    ),
    _ => LlamaInferenceException(
      'Native diffusion $operation failed (status $status).',
      detail == null || detail.isEmpty ? null : detail,
    ),
  };
}
