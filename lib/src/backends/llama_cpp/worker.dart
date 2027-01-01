import 'dart:async';
import 'dart:collection';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import '../../core/runtime/llama_cpp_cuda_runtime.dart';
import '../../core/engine/llama_cpp_openvino_report.dart';
import '../../core/exceptions.dart';
import '../../core/llama_logger.dart';
import '../../core/models/inference/generation_usage.dart';
import '../../core/models/inference/next_token_scores.dart';
import '../backend.dart';
import '../native_token_stream_batcher.dart';
import 'llama_cpp_service.dart';
import 'worker_messages.dart';

// Re-export messages so native_backend.dart can see them via worker.dart if needed
export 'worker_messages.dart';

ErrorResponse _toErrorResponse(Object error) {
  String messageFor(LlamaException error) => error.details == null
      ? error.message
      : '${error.message} (${error.details})';

  if (error is LlamaArgumentException) {
    return ErrorResponse(messageFor(error), kind: WorkerErrorKind.argument);
  }
  if (error is LlamaGpuDeviceLostException) {
    return ErrorResponse(
      error.message,
      kind: WorkerErrorKind.gpuDeviceLost,
      details: error.details,
    );
  }
  if (error is LlamaGpuMemoryFitException) {
    return ErrorResponse(
      error.message,
      kind: WorkerErrorKind.gpuMemoryFit,
      gpuMemoryFitReport: error.report,
      details: error.details,
    );
  }
  if (error is LlamaModelException) {
    return ErrorResponse(messageFor(error), kind: WorkerErrorKind.model);
  }
  if (error is LlamaContextException) {
    return ErrorResponse(messageFor(error), kind: WorkerErrorKind.context);
  }
  if (error is LlamaEmbeddingInputTooLongException) {
    return ErrorResponse(
      error.message,
      kind: WorkerErrorKind.embeddingInputTooLong,
      maxInputTokens: error.maxInputTokens,
      actualTokens: error.actualTokens,
    );
  }
  if (error is LlamaInferenceException) {
    return ErrorResponse(messageFor(error), kind: WorkerErrorKind.inference);
  }
  if (error is LlamaSpeculativeDecodingUnsupportedException) {
    return ErrorResponse(
      error.message,
      kind: WorkerErrorKind.speculativeDecodingUnsupported,
      speculativeDecodingStrategies: error.strategies,
    );
  }
  if (error is LlamaCppCudaRuntimeException) {
    return ErrorResponse(
      messageFor(error),
      kind: WorkerErrorKind.cudaRuntime,
      cudaRuntimeFailure: error.reason,
    );
  }
  if (error is LlamaOpenVinoUnsupportedException) {
    return ErrorResponse(
      error.message,
      kind: WorkerErrorKind.openVinoUnsupported,
      openVinoReport: LlamaCppOpenVinoReport(
        status: error.status,
        detail: error.detail,
        openvinoVersion: error.openvinoVersion,
        npuDriverVersion: error.npuDriverVersion,
        unsupportedReason: error.message,
      ),
    );
  }
  if (error is LlamaUnsupportedException) {
    return ErrorResponse(error.message, kind: WorkerErrorKind.unsupported);
  }
  if (error is LlamaStateException) {
    return ErrorResponse(messageFor(error), kind: WorkerErrorKind.state);
  }
  if (error is LlamaAudioFormatException) {
    return ErrorResponse(messageFor(error), kind: WorkerErrorKind.audioFormat);
  }
  if (error is LlamaTextToSpeechException) {
    return ErrorResponse(messageFor(error), kind: WorkerErrorKind.textToSpeech);
  }
  if (error is LlamaSpeechTranscriptTruncatedException) {
    return ErrorResponse(
      messageFor(error),
      kind: WorkerErrorKind.speechTranscriptTruncated,
      transcriptLimit: error.limit,
      partialTranscript: error.partialTranscript,
    );
  }
  if (error is LlamaSpeechException) {
    return ErrorResponse(messageFor(error), kind: WorkerErrorKind.speech);
  }
  // UnimplementedError is an unfinished code path, not a runtime capability
  // limit, so it stays generic. It implements UnsupportedError, so it must be
  // checked first.
  if (error is UnimplementedError) {
    return ErrorResponse(error.toString());
  }
  if (error is UnsupportedError) {
    return ErrorResponse(
      error.message ?? error.toString(),
      kind: WorkerErrorKind.unsupported,
    );
  }
  return ErrorResponse(error.toString());
}

/// Entry point for the llama worker isolate.
void llamaWorkerEntry(SendPort initialSendPort) {
  runLlamaWorkerForTesting(initialSendPort, LlamaCppService());
}

/// Runs the llama.cpp worker loop with an injected service.
///
/// This is public only for VM unit tests; production callers should use
/// [llamaWorkerEntry].
void runLlamaWorkerForTesting(
  SendPort initialSendPort,
  LlamaCppService service, {
  bool exitOnDispose = true,
  Duration disposeActiveGenerateTimeout = const Duration(seconds: 5),
}) {
  final receivePort = ReceivePort();
  initialSendPort.send(receivePort.sendPort);

  var isInitialized = false;
  var shuttingDown = false;
  var forwardsLogs = false;

  // Disposal waits for terminal responses before freeing native resources or
  // exiting the isolate. Until then, each stream owns its cancel flag.
  final activeGenerations = <Future<void>>{};
  final deferred = Queue<WorkerRequest>();
  int? parallelContext;
  Pointer<Int8>? diffusionCancelFlag;
  bool draining = false;
  late final Future<void> Function(Object?) handleMessage;

  bool canJoinParallel(WorkerRequest request) =>
      request is GenerateRequest &&
      request.contextHandle == parallelContext &&
      service.canScheduleGeneration(request);

  void drainDeferred() {
    if (draining || shuttingDown || deferred.isEmpty) return;
    draining = true;
    unawaited(() async {
      try {
        while (!shuttingDown && deferred.isNotEmpty) {
          final next = deferred.first;
          if (diffusionCancelFlag != null ||
              (parallelContext != null && !canJoinParallel(next))) {
            break;
          }
          deferred.removeFirst();
          if (next is GenerateRequest && service.canScheduleGeneration(next)) {
            unawaited(handleMessage(next));
          } else {
            await handleMessage(next);
          }
        }
      } finally {
        draining = false;
      }
    }());
  }

  Completer<void>? activeTextToSpeech;
  var pendingTextToSpeech = 0;
  int? activeAsrSessionId;
  SendPort? activeAsrEventPort;
  Completer<void>? activeAsrOperation;
  // Dispose answers ASR cancels that are still waiting when the worker exits,
  // so every admitted cancel gets a terminal reply before Isolate.exit().
  final pendingAsrCancelReplies = <SendPort>[];

  Future<bool> waitForActiveGenerate({Duration? timeout}) async {
    try {
      final generate = Future.wait(
        activeGenerations.toList(),
        eagerError: false,
      );
      if (timeout == null) {
        await generate;
      } else {
        await generate.timeout(timeout);
      }
      return true;
    } on TimeoutException {
      return false;
    } catch (_) {
      // Generation has already stopped if its future completed with an error.
      return true;
    }
  }

  Future<bool> waitForActiveTextToSpeech({Duration? timeout}) async {
    try {
      final synthesis = activeTextToSpeech?.future ?? Future<void>.value();
      if (timeout == null) {
        await synthesis;
      } else {
        await synthesis.timeout(timeout);
      }
      return true;
    } on TimeoutException {
      return false;
    } catch (_) {
      return true;
    }
  }

  Future<bool> cancelAndWaitForActiveAsrStream({
    Duration? timeout,
    bool notifyParent = false,
  }) async {
    final eventPort = notifyParent ? activeAsrEventPort : null;
    service.cancelAsrStream();
    try {
      final operation = activeAsrOperation?.future ?? Future<void>.value();
      if (timeout == null) {
        await operation;
      } else {
        await operation.timeout(timeout);
      }
      service.closeAsrStreamIfIdle();
      if (!service.hasActiveAsrStream) {
        activeAsrSessionId = null;
        activeAsrEventPort = null;
      }
      if (notifyParent && eventPort != null) {
        eventPort.send(
          ErrorResponse(
            'Live speech recognition was cancelled.',
            kind: WorkerErrorKind.speech,
          ),
        );
      }
      return true;
    } on TimeoutException {
      return false;
    } catch (_) {
      service.closeAsrStreamIfIdle();
      if (!service.hasActiveAsrStream) {
        activeAsrSessionId = null;
        activeAsrEventPort = null;
      }
      if (notifyParent && eventPort != null) {
        eventPort.send(
          ErrorResponse(
            'Live speech recognition was cancelled.',
            kind: WorkerErrorKind.speech,
          ),
        );
      }
      return true;
    }
  }

  handleMessage = (message) async {
    if (message is DisposeRequest) {
      shuttingDown = true;
      service.cancelParallelGenerations();
      final diffusionFlag = diffusionCancelFlag;
      if (diffusionFlag != null) diffusionFlag.value = 1;
      for (final request in deferred) {
        request.sendPort.send(
          _toErrorResponse(
            LlamaStateException('The llama.cpp worker is disposing.'),
          ),
        );
      }
      deferred.clear();
      service.cancelTextToSpeech();
      service.cancelAsrStream();
      // Let any in-flight generation observe the cancel flag and finish
      // emitting its terminal response before we dispose native resources.
      final generationStopped = await waitForActiveGenerate(
        timeout: disposeActiveGenerateTimeout,
      );
      final synthesisStopped = await waitForActiveTextToSpeech(
        timeout: disposeActiveGenerateTimeout,
      );
      final asrStopped = await cancelAndWaitForActiveAsrStream(
        timeout: disposeActiveGenerateTimeout,
      );
      // If native generation wedges, acknowledge dispose and exit the worker
      // instead of hanging the caller forever. Skipping service.dispose() leaks
      // native handles only in this edge case, but avoids use-after-free.
      if (generationStopped && synthesisStopped && asrStopped) {
        try {
          service.dispose();
        } catch (e) {
          // Ignore errors during dispose
        }
      }
      for (final replyPort in pendingAsrCancelReplies) {
        // DoneResponse lets the sender free the stream's cancel flag, which is
        // safe only once native ASR access has ended.
        replyPort.send(
          asrStopped
              ? DoneResponse()
              : ErrorResponse(
                  'Live speech recognition did not stop before the llama.cpp '
                  'worker exited.',
                  kind: WorkerErrorKind.speech,
                ),
        );
      }
      pendingAsrCancelReplies.clear();
      message.sendPort.send(null);
      receivePort.close();
      if (exitOnDispose) {
        Isolate.exit();
      }
      return;
    }

    if (message is TextToSpeechCancelRequest) {
      service.cancelTextToSpeech();
      return;
    }

    if (message is AsrStreamCancelRequest) {
      if (activeAsrSessionId != message.sessionId) {
        message.sendPort.send(DoneResponse());
        return;
      }
      pendingAsrCancelReplies.add(message.sendPort);
      // Dispose has already signalled cancellation and will reply.
      if (shuttingDown) return;
      service.cancelAsrStream(message.sessionId);
      final operation = activeAsrOperation?.future;
      if (operation != null) {
        try {
          await operation;
        } catch (_) {}
      }
      if (!pendingAsrCancelReplies.remove(message.sendPort)) return;
      if (activeAsrSessionId == message.sessionId) {
        service.closeAsrStreamIfIdle(message.sessionId);
        if (!service.hasActiveAsrStream) {
          activeAsrSessionId = null;
          activeAsrEventPort = null;
        }
      }
      message.sendPort.send(DoneResponse());
      return;
    }

    // Handshake
    if (message is WorkerHandshake) {
      final logPort = message.logPort;
      if (logPort != null) {
        installWorkerLogForwarding(logPort, message.dartLogLevel);
        forwardsLogs = true;
      }
      try {
        service.installWorkerOwner(message.nativeOwnerToken);
        service.setLogLevel(message.initialLogLevel);
        if (!isInitialized) {
          service.initializeBackend();
          isInitialized = true;
        }
        message.sendPort.send(DoneResponse());
      } catch (error, stackTrace) {
        final diagnostics = service.getStartupDiagnostics();
        final diagnosticsSuffix = formatStartupDiagnostics(diagnostics);
        final diagnosticsSection = diagnosticsSuffix.isEmpty
            ? ''
            : '\n${diagnosticsSuffix.replaceFirst(RegExp(r'^,\s*'), '')}';
        message.sendPort.send(
          ErrorResponse(
            'Failed to initialize the llama.cpp backend: '
            '$error\n$stackTrace$diagnosticsSection',
            kind: WorkerErrorKind.backendInitialization,
          ),
        );
        shuttingDown = true;
        try {
          service.dispose();
        } catch (_) {
          // Initialization already failed; preserve the original error.
        }
        receivePort.close();
        if (exitOnDispose) {
          Isolate.exit();
        }
      }
      return;
    }

    // Requests
    if (message is WorkerRequest) {
      if (shuttingDown) {
        return;
      }
      try {
        switch (message) {
          case ModelLoadRequest():
            final handle = service.loadModel(
              message.modelPath,
              message.modelParams,
            );
            message.sendPort.send(HandleResponse(handle));

          case ModelLoadFromDescriptorRequest():
            final handle = service.loadModelFromDescriptor(
              message.fileDescriptor,
              message.modelParams,
              size: message.size,
            );
            message.sendPort.send(HandleResponse(handle));

          case LogLevelRequest():
            service.setLogLevel(message.logLevel);
            message.sendPort.send(DoneResponse());

          case DartLogLevelRequest():
            if (forwardsLogs) {
              LlamaLogger.instance.setLevel(message.logLevel);
            }
            message.sendPort.send(DoneResponse());

          case ModelFreeRequest():
            await waitForActiveGenerate();
            await waitForActiveTextToSpeech();
            if (service.activeAsrStreamModelHandle == message.modelHandle) {
              await cancelAndWaitForActiveAsrStream(notifyParent: true);
            }
            service.freeModel(message.modelHandle);
            message.sendPort.send(DoneResponse());

          case RerankingContextCreateRequest():
            await waitForActiveGenerate();
            await waitForActiveTextToSpeech();
            message.sendPort.send(
              HandleResponse(
                service.createRerankingContext(
                  message.modelHandle,
                  message.params,
                ),
              ),
            );

          case ContextCreateRequest():
            final handle = message.ggufDecision
                ? service.createGgufDecisionContext(
                    message.modelHandle,
                    message.params,
                  )
                : service.createContext(message.modelHandle, message.params);
            message.sendPort.send(HandleResponse(handle));

          case ContextFreeRequest():
            await waitForActiveGenerate();
            await waitForActiveTextToSpeech();
            if (service.activeAsrStreamContextHandle == message.contextHandle) {
              await cancelAndWaitForActiveAsrStream(notifyParent: true);
            }
            service.freeContext(message.contextHandle);
            message.sendPort.send(DoneResponse());

          case GenerateRequest():
            // Capture the generation future so a concurrent DisposeRequest can
            // await its terminal response before tearing down the isolate.
            final parallel = service.canScheduleGeneration(message);
            if (parallel) parallelContext = message.contextHandle;
            final generateFuture = () async {
              try {
                final stopwatch = Stopwatch()..start();
                Duration? timeToFirstToken;
                BackendGenerationLimit? limit;
                ({
                  int promptTokens,
                  int cachedPromptTokens,
                  int completionTokens,
                })?
                parallelUsage;
                final pendingLogprobs = <LlamaGeneratedTokenLogprobs>[];
                void recordLogprobs(
                  List<LlamaGeneratedTokenLogprobs> logprobs,
                ) => pendingLogprobs.addAll(logprobs);
                List<LlamaGeneratedTokenLogprobs>? takeLogprobs() {
                  if (message.params.topLogprobs == null) return null;
                  final taken = List<LlamaGeneratedTokenLogprobs>.of(
                    pendingLogprobs,
                  );
                  pendingLogprobs.clear();
                  return taken;
                }

                final chatMediaMarker = message.chatMediaMarker;
                final tokenIds = message.tokenIds;
                final infill = message.infill;
                final stream = parallel
                    ? service.generateParallel(
                        message,
                        onLimit: (reached) => limit = reached,
                        onTokenLogprobs: recordLogprobs,
                        onUsage: (usage) => parallelUsage = usage,
                      )
                    : infill != null
                    ? service.generateInfill(
                        message.contextHandle,
                        infill,
                        message.params,
                        message.cancelTokenAddress,
                        onLimit: (reached) => limit = reached,
                        onTokenLogprobs: recordLogprobs,
                      )
                    : tokenIds != null
                    ? service.generateFromTokens(
                        message.contextHandle,
                        tokenIds,
                        message.params,
                        message.cancelTokenAddress,
                        onLimit: (reached) => limit = reached,
                        onTokenLogprobs: recordLogprobs,
                      )
                    : chatMediaMarker == null
                    ? service.generate(
                        message.contextHandle,
                        message.prompt!,
                        message.params,
                        message.cancelTokenAddress,
                        parts: message.parts,
                        countPromptTokensInPenalties:
                            message.countPromptTokensInPenalties,
                        onLimit: (reached) => limit = reached,
                        onTokenLogprobs: recordLogprobs,
                      )
                    : service.generateChatPrompt(
                        message.contextHandle,
                        message.prompt!,
                        message.params,
                        message.cancelTokenAddress,
                        mediaMarker: chatMediaMarker,
                        parts: message.parts,
                        countPromptTokensInPenalties:
                            message.countPromptTokensInPenalties,
                        onLimit: (reached) => limit = reached,
                        onTokenLogprobs: recordLogprobs,
                      );

                final batcher = NativeTokenStreamBatcher(
                  tokenThreshold: message.params.streamBatchTokenThreshold,
                  byteThreshold: message.params.streamBatchByteThreshold,
                );

                try {
                  await for (final tokens in stream) {
                    if (tokens.isNotEmpty) {
                      timeToFirstToken ??= stopwatch.elapsed;
                    }
                    for (final chunk in batcher.add(tokens)) {
                      message.sendPort.send(
                        TokenResponse(chunk, logprobs: takeLogprobs()),
                      );
                    }
                  }
                } finally {
                  final finalChunk = batcher.flush();
                  final finalLogprobs = takeLogprobs();
                  if (finalChunk != null ||
                      (finalLogprobs != null && finalLogprobs.isNotEmpty)) {
                    message.sendPort.send(
                      TokenResponse(
                        finalChunk ?? const <int>[],
                        logprobs: finalLogprobs,
                      ),
                    );
                  }
                }

                final counts = parallel
                    ? parallelUsage
                    : service.lastGenerationTokenCounts(message.contextHandle);
                message.sendPort.send(
                  DoneResponse(
                    generationLimit: limit,
                    generationUsage: counts == null
                        ? null
                        : LlamaGenerationUsage(
                            promptTokens: counts.promptTokens,
                            cachedPromptTokens: counts.cachedPromptTokens,
                            completionTokens: counts.completionTokens,
                            timeToFirstToken: timeToFirstToken,
                            duration: stopwatch.elapsed,
                          ),
                  ),
                );
              } catch (error) {
                message.sendPort.send(_toErrorResponse(error));
              }
            }();
            activeGenerations.add(generateFuture);
            try {
              await generateFuture;
            } finally {
              activeGenerations.remove(generateFuture);
              if (activeGenerations.isEmpty) {
                parallelContext = null;
                drainDeferred();
              }
            }

          case DiffusionSupportRequest():
            message.sendPort.send(
              service.supportsDiffusionGeneration(message.contextHandle),
            );

          case DiffusionGenerateRequest():
            if (activeGenerations.isNotEmpty) {
              throw LlamaStateException(
                'Cannot start diffusion generation while generation is active.',
              );
            }
            diffusionCancelFlag = Pointer<Int8>.fromAddress(
              message.cancelFlagAddress,
            );
            final generation = () async {
              try {
                await for (final update in service.generateDiffusion(
                  message.contextHandle,
                  message.prompt,
                  message.params,
                  message.cancelFlagAddress,
                )) {
                  message.sendPort.send(update);
                }
                message.sendPort.send(DoneResponse());
              } catch (error) {
                message.sendPort.send(_toErrorResponse(error));
              }
            }();
            activeGenerations.add(generation);
            try {
              await generation;
            } finally {
              activeGenerations.remove(generation);
              diffusionCancelFlag = null;
              drainDeferred();
            }

          case TextToSpeechModelSupportRequest():
            message.sendPort.send(
              TextToSpeechModelSupportResponse(
                service.textToSpeechModelUnsupportedReason(message.model),
              ),
            );

          case TextToSpeechCapabilitiesRequest():
            final capabilities = service.textToSpeechCapabilities(
              message.contextHandle,
              message.mmContextHandle,
            );
            message.sendPort.send(
              TextToSpeechCapabilitiesResponse(capabilities),
            );

          case TextToSpeechSynthesizeRequest():
            final idle = activeTextToSpeech ??= Completer<void>();
            pendingTextToSpeech++;
            final synthesisFuture = () async {
              try {
                final result = await service.synthesizeTextToSpeech(
                  message.contextHandle,
                  message.mmContextHandle,
                  message.request,
                  message.cancelFlagAddress,
                  onProgress: (progress) {
                    message.sendPort.send(
                      TextToSpeechProgressResponse(progress),
                    );
                  },
                );
                message.sendPort.send(
                  TextToSpeechResultResponse(
                    samples: result.samples,
                    sampleRateHz: result.sampleRateHz,
                    channelCount: result.channelCount,
                    framesGenerated: result.framesGenerated,
                    truncated: result.truncated,
                  ),
                );
              } catch (error) {
                message.sendPort.send(_toErrorResponse(error));
              }
            }();
            // Rejected overlaps share this wait group so they cannot hide the
            // original task from disposal. Retire it when all handlers finish.
            try {
              await synthesisFuture;
            } finally {
              if (--pendingTextToSpeech == 0) {
                activeTextToSpeech = null;
                idle.complete();
              }
            }

          case AsrStreamSupportRequest():
            final reason = await service.asrStreamUnsupportedReason(
              message.contextHandle,
              message.mmContextHandle,
            );
            message.sendPort.send(AsrStreamSupportResponse(reason));

          case AsrStreamStartRequest():
            if (activeAsrSessionId != null || service.hasActiveAsrStream) {
              throw LlamaStateException(
                'A live speech recognition session is already active.',
              );
            }
            if (activeTextToSpeech != null) {
              throw LlamaStateException(
                'Cannot start live speech recognition while text-to-speech is '
                'active.',
              );
            }
            activeAsrSessionId = message.sessionId;
            activeAsrEventPort = message.eventPort;
            final op = Completer<void>();
            activeAsrOperation = op;
            try {
              await service.startAsrStream(
                message.sessionId,
                message.contextHandle,
                message.mmContextHandle,
                message.cancelFlagAddress,
                onText: (confirmedText, acceptedSamples) {
                  message.eventPort.send(
                    AsrStreamTextResponse(
                      sessionId: message.sessionId,
                      confirmedText: confirmedText,
                      acceptedSamples: acceptedSamples,
                    ),
                  );
                },
              );
              message.sendPort.send(
                AsrStreamStartedResponse(message.sessionId),
              );
            } catch (_) {
              if (!service.hasActiveAsrStream &&
                  activeAsrSessionId == message.sessionId) {
                activeAsrSessionId = null;
                activeAsrEventPort = null;
              }
              rethrow;
            } finally {
              if (identical(activeAsrOperation, op)) {
                activeAsrOperation = null;
              }
              op.complete();
            }

          case AsrStreamPushRequest():
            if (activeAsrSessionId != message.sessionId ||
                !service.hasActiveAsrStream) {
              throw LlamaStateException(
                'Live speech recognition session ${message.sessionId} is not '
                'active.',
              );
            }
            if (activeAsrOperation != null) {
              throw LlamaStateException(
                'Another live speech recognition operation is already in '
                'progress.',
              );
            }
            final op = Completer<void>();
            activeAsrOperation = op;
            try {
              final bytes = message.pcm.materialize().asUint8List();
              if (bytes.lengthInBytes !=
                  message.sampleCount * Float32List.bytesPerElement) {
                throw LlamaAudioFormatException(
                  'Live speech recognition PCM payload length mismatch.',
                );
              }
              final samples = Float32List.view(
                bytes.buffer,
                bytes.offsetInBytes,
                message.sampleCount,
              );
              final accepted = await service.pushAsrPcm(
                message.sessionId,
                message.sampleOffset,
                samples,
              );
              message.sendPort.send(
                AsrStreamPushAckResponse(message.sessionId, accepted),
              );
            } finally {
              if (identical(activeAsrOperation, op)) {
                activeAsrOperation = null;
              }
              if (!service.hasActiveAsrStream &&
                  activeAsrSessionId == message.sessionId) {
                activeAsrSessionId = null;
                activeAsrEventPort = null;
              }
              op.complete();
            }

          case AsrStreamFinishRequest():
            if (activeAsrSessionId != message.sessionId ||
                !service.hasActiveAsrStream) {
              throw LlamaStateException(
                'Live speech recognition session ${message.sessionId} is not '
                'active.',
              );
            }
            if (activeAsrOperation != null) {
              throw LlamaStateException(
                'Another live speech recognition operation is already in '
                'progress.',
              );
            }
            final op = Completer<void>();
            activeAsrOperation = op;
            try {
              final result = await service.finishAsrStream(
                message.sessionId,
                message.expectedTotalSamples,
              );
              message.sendPort.send(
                AsrStreamFinishResponse(
                  sessionId: message.sessionId,
                  finalText: result.finalText,
                  acceptedSamples: result.acceptedSamples,
                  consumedSamples: result.consumedSamples,
                ),
              );
            } finally {
              if (identical(activeAsrOperation, op)) {
                activeAsrOperation = null;
              }
              if (!service.hasActiveAsrStream &&
                  activeAsrSessionId == message.sessionId) {
                activeAsrSessionId = null;
                activeAsrEventPort = null;
              }
              op.complete();
            }

          case GenerationCapabilitiesRequest():
            final capabilities = service.generationCapabilities(
              message.modelHandle,
            );
            message.sendPort.send(GenerationCapabilitiesResponse(capabilities));

          case DecisionLogitsInfoRequest():
            final info = service.decisionLogitsInfo(message.contextHandle);
            message.sendPort.send(DecisionLogitsInfoResponse(info));

          case DecisionLogitsRequest():
            await waitForActiveGenerate();
            final logits = service.decisionLogits(
              message.contextHandle,
              message.promptTokens,
              message.labelTokens,
            );
            message.sendPort.send(DecisionLogitsResponse(logits));

          case DecisionPoolSpanScoresRequest():
            await waitForActiveGenerate();
            final scores = service.decisionPoolSpanScores(
              message.contextHandle,
              message.promptTokens,
              message.tokenSpans,
              message.spanTypes,
            );
            message.sendPort.send(DecisionPoolSpanScoresResponse(scores));

          case DecisionCapabilitiesRequest():
            final capabilities = service.decisionCapabilities(
              message.modelHandle,
            );
            message.sendPort.send(DecisionCapabilitiesResponse(capabilities));

          case DecisionHeadLoadRequest():
            final head = service.loadDecisionHead(
              message.modelHandle,
              message.headPath,
              message.configPath,
            );
            message.sendPort.send(DecisionHeadLoadResponse(head));

          case DecisionRunRequest():
            final outputs = service.runDecision(
              message.headHandle,
              message.sequences,
            );
            message.sendPort.send(DecisionRunResponse(outputs));

          case DecisionHeadFreeRequest():
            service.freeDecisionHead(message.headHandle);
            message.sendPort.send(DoneResponse());

          case RerankingCapabilitiesRequest():
            await waitForActiveGenerate();
            message.sendPort.send(
              RerankingCapabilitiesResponse(
                service.getRerankingCapabilities(message.contextHandle),
              ),
            );

          case RerankRequest():
            await waitForActiveGenerate();
            await waitForActiveTextToSpeech();
            if (service.activeAsrStreamContextHandle == message.contextHandle) {
              await cancelAndWaitForActiveAsrStream(notifyParent: true);
            }
            message.sendPort.send(
              RerankResponse(
                service.rerank(
                  message.contextHandle,
                  message.query,
                  message.documents,
                  cancelToken: Pointer<Int8>.fromAddress(
                    message.cancelTokenAddress,
                  ),
                ),
              ),
            );

          case EmbeddingCapabilitiesRequest():
            message.sendPort.send(
              EmbeddingCapabilitiesResponse(
                service.getEmbeddingCapabilities(message.contextHandle),
              ),
            );

          case EmbedContentBatchRequest():
            message.sendPort.send(
              EmbedBatchResponse(
                service.embedContentBatch(
                  message.contextHandle,
                  message.inputs,
                  normalize: message.normalize,
                  cancelToken: Pointer<Int8>.fromAddress(
                    message.cancelTokenAddress,
                  ),
                ),
              ),
            );

          case EmbedRequest():
            final embedding = service.embed(
              message.contextHandle,
              message.text,
              normalize: message.normalize,
            );
            message.sendPort.send(EmbedResponse(embedding));

          case EmbedBatchRequest():
            final embeddings = service.embedBatch(
              message.contextHandle,
              message.texts,
              normalize: message.normalize,
            );
            message.sendPort.send(EmbedBatchResponse(embeddings));

          case ScoreNextTokenRequest():
            try {
              final scores = service.scoreNextToken(
                message.contextHandle,
                message.prompt,
                candidates: message.candidates,
                topK: message.topK,
                reusePromptPrefix: message.reusePromptPrefix,
              );
              message.sendPort.send(ScoreNextTokenResponse(scores));
            } on RangeError catch (error) {
              message.sendPort.send(
                ErrorResponse(error.toString(), kind: WorkerErrorKind.range),
              );
            }

          case ScoreNextTokenFromTokensRequest():
            try {
              final scores = service.scoreNextTokenFromTokens(
                message.contextHandle,
                message.promptTokens,
                candidates: message.candidates,
                topK: message.topK,
                reusePromptPrefix: message.reusePromptPrefix,
              );
              message.sendPort.send(ScoreNextTokenResponse(scores));
            } on RangeError catch (error) {
              message.sendPort.send(
                ErrorResponse(error.toString(), kind: WorkerErrorKind.range),
              );
            }

          case TokenizeRequest():
            final tokens = service.tokenize(
              message.modelHandle,
              message.text,
              message.addSpecial,
              parseSpecial: message.parseSpecial,
            );
            message.sendPort.send(TokenizeResponse(tokens));

          case MultimodalPromptTokenCountRequest():
            message.sendPort.send(
              service.countMultimodalPromptTokens(
                message.modelHandle,
                message.prompt,
                message.mediaMarker,
                message.media,
                cancelFlagAddress: message.cancelFlagAddress,
              ),
            );

          case DetokenizeRequest():
            final text = service.detokenize(
              message.modelHandle,
              message.tokens,
              message.special,
            );
            message.sendPort.send(DetokenizeResponse(text));

          case MetadataRequest():
            final metadata = service.getMetadata(message.modelHandle);
            message.sendPort.send(MetadataResponse(metadata));

          case ModelFileTypeRequest():
            final modelFileType = service.getModelFileType(message.modelHandle);
            message.sendPort.send(ModelFileTypeResponse(modelFileType));

          case LoraRequest():
            service.handleLora(
              message.contextHandle,
              message.path,
              message.scale,
              message.op,
            );
            message.sendPort.send(DoneResponse());

          case ControlVectorsRequest():
            service.setControlVectors(
              message.contextHandle,
              message.vectors,
              layerStart: message.layerStart,
              layerEnd: message.layerEnd,
            );
            message.sendPort.send(DoneResponse());

          case BackendInfoRequest():
            final info = service.getActiveBackendName();
            message.sendPort.send(BackendInfoResponse(info));

          case AvailableBackendsRequest():
            final info = service.getAvailableBackendInfo();
            message.sendPort.send(BackendInfoResponse(info.join(", ")));

          case ResolvedGpuLayersRequest():
            final layers = service.getResolvedGpuLayers();
            message.sendPort.send(ResolvedGpuLayersResponse(layers));

          case LoadReportRequest():
            message.sendPort.send(
              LoadReportResponse(service.getLoadReport(message.contextHandle)),
            );

          case GpuMemoryFitReportRequest():
            message.sendPort.send(
              GpuMemoryFitReportResponse(service.getGpuMemoryFitReport()),
            );

          case PerformanceContextRequest():
            final perf = service.getPerformanceContext(message.contextHandle);
            if (perf == null) {
              message.sendPort.send(DoneResponse());
              return;
            }
            message.sendPort.send(
              PerformanceContextResponse(
                loadMs: perf.loadMs,
                promptEvalMs: perf.promptEvalMs,
                evalMs: perf.evalMs,
                sampleMs: perf.sampleMs,
                decodeMs: perf.decodeMs,
                promptEvalTokens: perf.promptEvalTokens,
                evalTokens: perf.evalTokens,
                sampleCount: perf.sampleCount,
                reusedGraphs: perf.reusedGraphs,
                speculativeDraftTokens: perf.speculativeDraftTokens,
                speculativeAcceptedDraftTokens:
                    perf.speculativeAcceptedDraftTokens,
                speculativeDraftAttempts: perf.speculativeDraftAttempts,
                speculativeVerifyTokens: perf.speculativeVerifyTokens,
                speculativeReplayTokens: perf.speculativeReplayTokens,
                speculativeDraftMs: perf.speculativeDraftMs,
                speculativeVerifyMs: perf.speculativeVerifyMs,
              ),
            );

          case GpuSupportRequest():
            final supports = service.getGpuSupport();
            message.sendPort.send(GpuSupportResponse(supports));

          case MultimodalContextCreateRequest():
            final handle = service.createMultimodalContext(
              message.modelHandle,
              message.mmProjPath,
              imageMinTokens: message.imageMinTokens,
              imageMaxTokens: message.imageMaxTokens,
            );
            message.sendPort.send(HandleResponse(handle));

          case MultimodalContextFreeRequest():
            await waitForActiveGenerate();
            await waitForActiveTextToSpeech();
            if (service.activeAsrStreamMmContextHandle ==
                message.mmContextHandle) {
              await cancelAndWaitForActiveAsrStream(notifyParent: true);
            }
            service.freeMultimodalContext(message.mmContextHandle);
            message.sendPort.send(DoneResponse());

          case GetContextSizeRequest():
            final size = service.getContextSize(message.contextHandle);
            message.sendPort.send(GetContextSizeResponse(size));

          case SupportsVisionRequest():
            final supported = service.supportsVision(message.mmContextHandle);
            message.sendPort.send(supported);

          case SupportsAudioRequest():
            final supported = service.supportsAudio(message.mmContextHandle);
            message.sendPort.send(supported);

          case SupportsVideoRequest():
            service.requireVideoSupport(message.mmContextHandle);
            message.sendPort.send(true);

          case SystemInfoRequest():
            final info = service.getVramInfo();
            message.sendPort.send(SystemInfoResponse(info.total, info.free));

          case ListGpuDevicesRequest():
            final devices = service.listGpuDevices(
              probeBackends: message.probeBackends,
            );
            message.sendPort.send(ListGpuDevicesResponse(devices));

          case ChatTemplateRequest():
            message.sendPort.send(
              ChatTemplateResponse(
                service.applyChatTemplate(
                  message.modelHandle,
                  message.messages,
                  customTemplate: message.customTemplate,
                  addAssistant: message.addAssistant,
                ),
              ),
            );

          case StateSaveFileRequest():
            final ok = service.stateSaveFile(
              message.contextHandle,
              message.path,
              message.tokens,
            );
            message.sendPort.send(StateSaveFileResponse(ok));

          case StateLoadFileRequest():
            final tokens = service.stateLoadFile(
              message.contextHandle,
              message.path,
              message.tokenCapacity,
            );
            message.sendPort.send(StateLoadFileResponse(tokens));

          case StateSaveBytesRequest():
            final bytes = service.stateSaveBytes(
              message.contextHandle,
              message.tokens,
            );
            message.sendPort.send(
              StateSaveBytesResponse(TransferableTypedData.fromList([bytes])),
            );

          case StateLoadBytesRequest():
            final tokens = service.stateLoadBytes(
              message.contextHandle,
              message.bytes.materialize().asUint8List(),
              message.tokenCapacity,
            );
            message.sendPort.send(StateLoadFileResponse(tokens));

          case StateIdentityRequest():
            message.sendPort.send(
              StateIdentityResponse(
                service.stateIdentity(message.contextHandle),
              ),
            );
        }
      } catch (error) {
        message.sendPort.send(_toErrorResponse(error));
      }
    }
  };

  receivePort.listen((message) {
    // An ASR cancel is still answered during shutdown: its sender frees the
    // stream's native cancel flag only after a DoneResponse.
    if (shuttingDown &&
        message is WorkerRequest &&
        message is! DisposeRequest &&
        message is! AsrStreamCancelRequest) {
      message.sendPort.send(
        _toErrorResponse(
          LlamaStateException('The llama.cpp worker is disposing.'),
        ),
      );
      return;
    }
    if (message is WorkerRequest &&
        message is! DisposeRequest &&
        message is! AsrStreamCancelRequest &&
        !message.runsDuringGeneration &&
        (draining ||
            diffusionCancelFlag != null ||
            deferred.isNotEmpty ||
            (activeGenerations.isNotEmpty &&
                (message is StateSaveBytesRequest ||
                    message is StateLoadBytesRequest)) ||
            (parallelContext != null && !canJoinParallel(message)))) {
      deferred.add(message);
      return;
    }
    unawaited(handleMessage(message));
  });
}
