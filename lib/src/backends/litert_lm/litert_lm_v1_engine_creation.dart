part of 'litert_lm_v1_runtime.dart';

/// Retains the settings and its borrowed strings across an asynchronous call.
final class _V1EngineCreationResources {
  Pointer<Void> settings = nullptr;
  final List<Pointer<Utf8>> strings = [];
  final List<Pointer<Pointer<Utf8>>> stringArrays = [];

  /// Keeps the slot owner, and so its finalizer, reachable while the creation
  /// is unsettled.
  LiteRtLmEngineSlotOwner? slot;
  bool _released = false;

  Pointer<Utf8> owned(String? value) {
    if (value == null) return nullptr;
    final pointer = value.toNativeUtf8(allocator: calloc);
    strings.add(pointer);
    return pointer;
  }

  Pointer<Pointer<Utf8>> ownedStringArray(List<String> values) {
    final array = calloc<Pointer<Utf8>>(values.length);
    stringArrays.add(array);
    for (var index = 0; index < values.length; index++) {
      array[index] = owned(values[index]);
    }
    return array;
  }

  void release(LiteRtLmV1Runtime runtime) {
    if (_released) return;
    if (settings != nullptr) runtime._settingsDelete(settings);
    for (final pointer in strings) {
      calloc.free(pointer);
    }
    for (final array in stringArrays) {
      calloc.free(array);
    }
    _released = true;
  }
}

extension _V1EngineCreation on LiteRtLmV1Runtime {
  _V1EngineCreationResources _prepareEngineCreation(
    String modelPath,
    LiteRtLmV1EngineSettings options,
  ) {
    final resources = _V1EngineCreationResources();
    try {
      final model = resources.owned(modelPath);
      final backend = resources.owned(options.backend.name);
      final vision = resources.owned(options.visionBackend?.name);
      final audio = resources.owned(options.audioBackend?.name);
      resources.settings = _create(
        'engine_settings_create',
        (out) => _settingsCreate(model, backend, vision, audio, out),
      );
      _check(
        _setContext(resources.settings, options.contextSize),
        'set_max_num_tokens',
      );
      if (options.numberOfThreads case final threads?) {
        _check(_setThreads(resources.settings, threads), 'set_num_threads');
      }
      if (options.cacheDir case final cache?) {
        _check(
          _setCache(resources.settings, resources.owned(cache)),
          'set_cache_dir',
        );
      }
      _applyEngineSettings(resources.settings, options, resources);
      return resources;
    } on LlamaModelException catch (error, stackTrace) {
      resources.release(this);
      Error.throwWithStackTrace(
        LiteRtLmEngineSettingsException(error.message, error.details),
        stackTrace,
      );
    } on Object {
      resources.release(this);
      rethrow;
    }
  }

  void _adoptEngine(
    Pointer<Void> engine,
    LiteRtLmV1EngineSettings options,
    List<String> diagnosticPaths, {
    LiteRtLmNpuPlacementReport? npuPlacement,
  }) {
    if (_engine != nullptr) _engineDelete(_engine);
    _engine = engine;
    _toolConstraintProbeCache.clear();
    _engineModelPath = diagnosticPaths.first;
    _engineOptions = options;
    _mediaSupport = null;
    _engineBackend = options.backend;
    _activeNpuPlacement = npuPlacement;
    _engineSpeculativeDecoding = options.speculativeDecoding;
    _diagnosticPaths = diagnosticPaths;
  }
}

/// Asynchronous owned-engine creation, without public runtime selection.
extension LiteRtLmV1AsyncEngineCreation on LiteRtLmV1Runtime {
  /// Keeps the previous engine and all creation inputs until explicit native
  /// completion. A lost isolate receipt quarantines this native family.
  Future<void> loadConfiguredAsync(
    String modelPath,
    LiteRtLmV1EngineSettings options,
  ) async {
    _requireLive();
    _requireNoConversation();
    options._validate(modelPath);
    final npu = options.backend == ComputeDevice.npu;
    _lastNpuPreflight = npu ? const LiteRtLmNpuPlacementReport() : null;
    _npuResolvedSettingsAbiUnsupportedReason = null;
    if (npu) {
      final reason = liteRtLmNpuPlacementAbiUnsupported(_library);
      if (reason != null) {
        throw liteRtLmNpuPlacementUnsupported(reason);
      }
      _npuResolvedSettingsAbiUnsupportedReason =
          liteRtLmNpuResolvedSettingsAbiUnsupported(_library);
    }
    final withSettings =
        npu && _npuResolvedSettingsAbiUnsupportedReason == null;
    final oldDiagnosticPaths = _diagnosticPaths;
    final diagnosticPaths = [
      modelPath,
      ?options.cacheDir,
      ?options.dispatchLibDir,
    ];
    _diagnosticPaths = [...oldDiagnosticPaths, ...diagnosticPaths];
    _V1EngineCreationResources? resources;
    LiteRtLmEngineSlotOwner? slot;
    try {
      final errors = liteRtLmV1ErrorAddressesForLibrary(_library);
      resources = _prepareEngineCreation(modelPath, options);
      slot = npu ? null : _engineSlotApi?.createOwner();
      resources.slot = slot;
      _pendingCreation = resources;
      _creationSettlement = LiteRtLmNativeSettlement.pending;
      final request = (
        createAddress: slot != null
            ? _engineSlotApi!.createEngineAddress
            : _library.lookup<Void>(switch ((npu, withSettings)) {
                (true, true) => liteRtLmNpuPreflightWithSettingsSymbol,
                (true, false) => liteRtLmNpuPreflightSymbol,
                _ => 'litert_lm_engine_create',
              }).address,
        slotAddress: slot?.slot.address ?? 0,
        npuPreflight: npu,
        npuPreflightWithSettings: withSettings,
        configAddress: resources.settings.address,
        deleteAddress: _library.lookup<Void>('litert_lm_engine_delete').address,
        errors: errors,
        diagnosticPaths: List<String>.unmodifiable(diagnosticPaths),
      );
      late final LiteRtLmBlockingCallResult<LiteRtLmV1CreateResult> completion;
      try {
        completion = await _createRunner(request);
      } catch (error, stack) {
        _creationSettlement = LiteRtLmNativeSettlement.quarantined;
        Error.throwWithStackTrace(
          LlamaStateException(
            'C API 1.0 engine creation lost its completion receipt; retain the native family until process restart.',
          ),
          stack,
        );
      }
      _creationSettlement = LiteRtLmNativeSettlement.settled;
      slot?.createReturned();
      if (completion.error case final error?) {
        Error.throwWithStackTrace(error, completion.stackTrace!);
      }
      final result = completion.value!;
      if (npu) {
        final placement = _lastNpuPreflight =
            result.npuPlacement ?? const LiteRtLmNpuPlacementReport();
        if (result.status != 0) {
          throw liteRtLmNpuPlacementUnsupported(
            'engine preflight failed with status ${result.status} and '
            '${placement.compatibility.name} compatibility',
            nativeError: result.nativeError,
          );
        }
        requireLiteRtLmNpuAdmission(placement);
      }
      final ownerAddress = slot != null && result.status == 0
          ? slot.engine.address
          : result.ownerAddress;
      legacy.liteRtLmCheckEngineCreated(
        ownerAddress,
        backend: options.backend.name,
        modelPath: modelPath,
        nativeError: result.nativeError,
      );
      _adoptEngine(
        Pointer<Void>.fromAddress(ownerAddress),
        options,
        diagnosticPaths,
        npuPlacement: _lastNpuPreflight,
      );
      slot?.forget();
    } on Object {
      _diagnosticPaths = oldDiagnosticPaths;
      rethrow;
    } finally {
      if (_creationSettlement == LiteRtLmNativeSettlement.settled) {
        slot?.release();
        resources?.release(this);
        _pendingCreation = null;
      }
    }
  }
}
