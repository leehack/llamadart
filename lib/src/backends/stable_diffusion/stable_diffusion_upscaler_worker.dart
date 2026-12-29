import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../../core/exceptions.dart';
import '../../core/image/generated_image.dart';
import '../../core/image/image_upscale_events.dart';
import '../../core/image/image_upscale_request.dart';
import '../../core/image/image_upscaler_driver.dart';
import '../../core/image/image_upscaler_model.dart';
import '../../core/models/config/log_level.dart';
import '../isolate_shutdown_releases.dart';
import '../worker_log_message.dart';
import 'stable_diffusion_bindings.dart' as sd;
import 'stable_diffusion_calls.dart';
import 'stable_diffusion_image_worker.dart';
import 'stable_diffusion_log.dart';
import 'stable_diffusion_params.dart';
import 'stable_diffusion_runtime_status.dart';
import 'stable_diffusion_upscaler_params.dart';

/// The isolate owning a guarded native upscaler and its cross-isolate controls.
final class StableDiffusionUpscalerWorker implements ImageUpscalerSession {
  StableDiffusionUpscalerWorker._(
    this._replies,
    this._loaded,
    this._api,
    this._calls,
    this._backend,
  ) : _info = _loaded.info,
      _handle = Pointer.fromAddress(_loaded.address);

  final _Replies _replies;
  final _Loaded _loaded;
  final StableDiffusionUpscalerCalls _api;
  final StableDiffusionCalls _calls;
  final String _backend;
  Pointer<sd.sd_upscaler_t> _handle;
  ImageUpscalerInfo _info;
  bool _running = false;
  bool _cancel = false;
  Future<void>? _disposal;

  @override
  ImageUpscalerInfo get info => _info;

  /// Creates a worker for a single local upscaler file.
  static Future<StableDiffusionUpscalerWorker> start(
    String path,
    String backend,
    ImageUpscalerParams params, {
    LlamaLogLevel logLevel = LlamaLogLevel.none,
    StableDiffusionCallsResolver resolveCalls = StableDiffusionCalls.tryResolve,
    RawReceivePort Function(void Function(Object?), String) createReplyPort =
        RawReceivePort.new,
  }) async {
    final calls = resolveCalls();
    final api = calls?.upscaler;
    if (calls == null || api == null) {
      throw stableDiffusionUpscalerUnsupported();
    }
    calls.checkGpuDeviceLoss(backend);
    final replies = _Replies(createReplyPort);
    Isolate? isolate;
    try {
      final loaded =
          await replies.exchange(() async {
                isolate = await Isolate.spawn(
                  _workerMain,
                  (
                    replies.port.sendPort,
                    path,
                    backend,
                    params,
                    resolveCalls,
                    logLevel,
                  ),
                  debugName: 'llamadart-image-upscaler',
                  onError: replies.port.sendPort,
                  onExit: replies.port.sendPort,
                );
              })
              as _Loaded;
      return StableDiffusionUpscalerWorker._(
        replies,
        loaded,
        api,
        calls,
        backend,
      );
    } catch (_) {
      if (isolate != null) {
        replies.port.keepIsolateAlive = true;
        isolate!.kill(priority: Isolate.immediate);
        await replies.exited.future;
      }
      replies.port.close();
      rethrow;
    }
  }

  @override
  Future<ImageUpscaleResult?> upscale(
    ImageUpscaleRequest request,
    void Function(ImageUpscaleProgressEvent) onProgress,
  ) async {
    if (_handle == nullptr || _replies.exited.isCompleted || _running) {
      throw LlamaStateException('The upscaler worker is stopped or busy.');
    }
    _calls.checkGpuDeviceLoss(_backend);
    _running = true;
    _cancel = false;
    final arena = Arena();
    Timer? timer;
    try {
      final progress = _Progress(_api, arena, _loaded.id);
      timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
        if (_cancel) {
          _sendCancel();
        } else {
          progress.poll(onProgress);
        }
      });
      final reply =
          await _replies.exchange(() => _loaded.commands.send(request))
              as _Output?;
      if (reply == null) return null;
      _info = reply.info;
      if (_cancel) return null;
      progress.poll(onProgress);
      return ImageUpscaleResult(
        image: GeneratedImage(
          width: reply.width,
          height: reply.height,
          channels: 3,
          pixels: reply.bytes.materialize().asUint8List(),
        ),
        scale: reply.info.scale,
        elapsed: reply.elapsed,
      );
    } on LlamaImageOutOfMemoryException {
      if (_cancel) return null;
      rethrow;
    } finally {
      timer?.cancel();
      arena.releaseAll();
      _running = false;
    }
  }

  @override
  void cancel() {
    if (!_running || _cancel) return;
    _cancel = true;
    _sendCancel();
  }

  void _sendCancel() {
    final handle = _handle;
    if (!_replies.exited.isCompleted && handle != nullptr) {
      _api.cancel(handle);
    }
  }

  @override
  Future<void> dispose() => _disposal ??= _dispose();

  Future<void> _dispose() async {
    if (_running) {
      throw LlamaStateException(
        'Wait for the upscaler call before freeing its handle.',
      );
    }
    // Cancel matches by address. Stop publishing it before the worker frees it.
    _handle = nullptr;
    _replies.port.keepIsolateAlive = true;
    try {
      if (!_replies.exited.isCompleted) _loaded.commands.send(const _Stop());
      await _replies.exited.future;
    } finally {
      _replies.port.close();
    }
  }
}

final class _Replies {
  _Replies(RawReceivePort Function(void Function(Object?), String) createPort) {
    port = createPort((Object? message) {
      switch (message) {
        case null:
          exited.complete();
          final pending = _pending;
          if (pending != null && !pending.isCompleted) {
            pending.completeError(
              LlamaStateException('The upscaler worker exited.'),
            );
          }
        case WorkerLogMessage():
          message.emit();
        case _Reply(:final value, :final error):
          final pending = _pending;
          if (pending != null && !pending.isCompleted) {
            if (error == null) {
              pending.complete(value);
            } else {
              pending.completeError(error);
            }
          }
        case [_, _]:
          final pending = _pending;
          if (pending != null && !pending.isCompleted) {
            pending.completeError(
              LlamaStateException('The upscaler worker failed.'),
            );
          }
      }
    }, 'llamadart-image-upscaler-replies')..keepIsolateAlive = false;
  }

  late final RawReceivePort port;
  final exited = Completer<void>();
  Completer<Object?>? _pending;

  Future<Object?> exchange(FutureOr<void> Function() send) async {
    final pending = Completer<Object?>();
    _pending = pending;
    port.keepIsolateAlive = true;
    try {
      // Attach the error handler before an asynchronous spawn can deliver
      // an error or exit notification.
      final sent = Future<void>.sync(send).onError<Object>((error, stack) {
        if (!pending.isCompleted) pending.completeError(error, stack);
      });
      final responses = await Future.wait<Object?>([pending.future, sent]);
      return responses.first;
    } finally {
      _pending = null;
      port.keepIsolateAlive = false;
    }
  }
}

final class _Reply {
  const _Reply(this.value) : error = null;
  const _Reply.error(this.error) : value = null;

  final Object? value;
  final LlamaException? error;
}

final class _Loaded {
  const _Loaded(this.address, this.id, this.info, this.commands);

  final int address;
  final int id;
  final ImageUpscalerInfo info;
  final SendPort commands;
}

final class _Stop {
  const _Stop();
}

final class _Output {
  const _Output(this.width, this.height, this.info, this.bytes, this.elapsed);

  final int width;
  final int height;
  final ImageUpscalerInfo info;
  final TransferableTypedData bytes;
  final Duration elapsed;
}

final class _Progress {
  _Progress(this._api, Arena arena, this._id)
    : _records = arena<sd.sd_dart_upscaler_progress_t>(_size),
      _latest = arena<Uint64>() {
    _api.readProgress(0, nullptr, 0, _latest);
    _after = _latest.value;
  }

  static const int _size = 64;
  final StableDiffusionUpscalerCalls _api;
  final int _id;
  final Pointer<sd.sd_dart_upscaler_progress_t> _records;
  final Pointer<Uint64> _latest;
  late int _after;

  void poll(void Function(ImageUpscaleProgressEvent) onProgress) {
    for (var batch = 0; batch < 64; batch++) {
      final count = _api.readProgress(_after, _records, _size, _latest);
      for (var i = 0; i < count; i++) {
        final report = _records[i];
        _after = report.sequence;
        if (report.upscaler_id == _id) {
          onProgress(ImageUpscaleProgressEvent(report.completed, report.total));
        }
      }
      if (count < _size) break;
    }
  }
}

void _workerMain(
  (
    SendPort,
    String,
    String,
    ImageUpscalerParams,
    StableDiffusionCallsResolver,
    LlamaLogLevel,
  )
  arguments,
) {
  final (replies, path, backend, params, resolveCalls, level) = arguments;
  try {
    final calls = resolveCalls();
    if (calls == null || calls.upscaler == null) {
      throw stableDiffusionUpscalerUnsupported();
    }
    final worker = _NativeWorker(calls, calls.upscaler!, path, level, replies);
    worker.start(backend, params);
  } on LlamaException catch (error) {
    replies.send(_Reply.error(error));
  }
}

final class _NativeWorker {
  _NativeWorker(this.calls, this.api, this.path, this.level, this.replies)
    : redact = stableDiffusionPathRedactor({
        'upscaler': path,
      }, hideAbsolutePaths: true);

  final StableDiffusionCalls calls;
  final StableDiffusionUpscalerCalls api;
  final String path;
  final LlamaLogLevel level;
  final SendPort replies;
  final String Function(String) redact;
  StableDiffusionLogPosition position = (after: 0, dropped: 0);
  bool backendFailed = false;

  void start(String backend, ImageUpscalerParams params) {
    final log = calls.log;
    if (log != null && level != LlamaLogLevel.none) {
      // History from earlier engines is unrelated to this worker's load.
      position = drainStableDiffusionLog(log, position).position;
    }
    final Pointer<sd.sd_upscaler_t> handle;
    try {
      handle = _create(backend, params);
    } catch (_) {
      _forwardLogs();
      rethrow;
    }
    final commands = ReceivePort('llamadart-image-upscaler-commands');
    final String loadedFamily;
    try {
      final (id, info) = _info(handle);
      loadedFamily = info.architecture;
      _forwardLogs();
      replies.send(
        _Reply(_Loaded(handle.address, id, info, commands.sendPort)),
      );
    } catch (_) {
      commands.close();
      _free(handle);
      rethrow;
    }
    commands.listen((Object? command) {
      switch (command) {
        case ImageUpscaleRequest():
          try {
            final _Output? output;
            try {
              output = _upscale(handle, command, loadedFamily, backend);
            } finally {
              _forwardLogs();
            }
            replies.send(_Reply(output));
          } catch (error) {
            // Keep the handle alive until the caller can drop its cancel pointer.
            replies.send(
              _Reply.error(
                error is LlamaException
                    ? error
                    : LlamaInferenceException(
                        'The image upscaler worker failed.',
                      ),
              ),
            );
          }
        case _Stop():
          commands.close();
          _free(handle);
          _forwardLogs();
      }
    });
  }

  Pointer<sd.sd_upscaler_t> _create(
    String backend,
    ImageUpscalerParams params,
  ) => using((arena) {
    final options = api.modelOptions();
    if (options == nullptr) {
      throw LlamaModelException(
        'stable_diffusion could not create upscaler options.',
      );
    }
    try {
      applyStableDiffusionUpscalerParams(
        StableDiffusionNativeOptions(calls, options, arena, context: true),
        path,
        backend,
        params,
      );
      final out = arena<Pointer<sd.sd_upscaler_t>>();
      final status = api.create(options, out);
      final handle = out.value;
      if (status != sd.sd_status_t.SD_STATUS_OK.value || handle == nullptr) {
        final reason = _lastError();
        calls.checkGpuDeviceLoss(backend, status: status, errors: reason);
        throw LlamaModelException(
          'stable_diffusion could not load the upscaler (status $status).',
          stableDiffusionFailureReason(reason, redact),
        );
      }
      IsolateShutdownReleases.current.hold(
        ShutdownStage.model,
        calls.exitFreeAddress,
        handle,
      );
      return handle;
    } finally {
      calls.optionsFree(options);
    }
  });

  (int, ImageUpscalerInfo) _info(Pointer<sd.sd_upscaler_t> handle) =>
      using((arena) {
        final out = arena<sd.sd_dart_upscaler_info_t>();
        if (!api.info(handle, out)) return (0, (scale: 0, architecture: ''));
        final info = out.ref;
        final name = <int>[];
        for (var i = 0; i < 32 && info.architecture[i] != 0; i++) {
          name.add(info.architecture[i] & 0xff);
        }
        return (
          info.id,
          (scale: info.scale, architecture: String.fromCharCodes(name)),
        );
      });

  void _free(Pointer<sd.sd_upscaler_t> handle) {
    IsolateShutdownReleases.current.release(handle);
    calls.exitFree(handle.cast());
  }

  _Output? _upscale(
    Pointer<sd.sd_upscaler_t> handle,
    ImageUpscaleRequest request,
    String loadedFamily,
    String backend,
  ) {
    calls.checkGpuDeviceLoss(backend);
    if (backendFailed) throw _backendFailure();
    return using((arena) {
      final options = api.upscaleOptions();
      if (options == nullptr) {
        throw LlamaInferenceException(
          'stable_diffusion could not create upscale options.',
        );
      }
      final out = arena<Pointer<sd.sd_result_t>>();
      final watch = Stopwatch()..start();
      try {
        applyStableDiffusionUpscaleRequest(calls, options, arena, request);
        final status = api.upscale(handle, options, out);
        final errors = _lastError();
        if (status != sd.sd_status_t.SD_STATUS_OK.value &&
            status != sd.sd_status_t.SD_STATUS_CANCELLED.value) {
          calls.checkGpuDeviceLoss(backend, status: status, errors: errors);
        }
        if (stableDiffusionBackendInErrorState(errors)) {
          backendFailed = true;
          throw _backendFailure();
        }
        if (status == sd.sd_status_t.SD_STATUS_CANCELLED.value) return null;
        if (status == sd.sd_status_t.SD_STATUS_OUT_OF_MEMORY.value) {
          throw LlamaImageOutOfMemoryException(
            'The native runtime ran out of memory upscaling the image. '
            'Try a smaller input image, fewer repeats, or a smaller tile size. '
            'If the failure persists, dispose the engine and reload the model.',
          );
        }
        final result = out.value;
        if (status != sd.sd_status_t.SD_STATUS_OK.value || result == nullptr) {
          throw LlamaInferenceException(
            'stable_diffusion could not upscale the image (status $status).',
            stableDiffusionFailureReason(errors, redact),
          );
        }
        final (_, info) = _info(handle);
        if (info.architecture != loadedFamily) {
          final family = info.architecture.isEmpty
              ? 'unknown'
              : info.architecture;
          throw LlamaUnsupportedException(
            'The upscaler model changed from $loadedFamily to $family. '
            'Dispose the engine and load the new weights again.',
          );
        }
        if (info.scale <= 0) {
          throw LlamaUnsupportedException(
            'Image upscaling requires a known scale for $loadedFamily.',
          );
        }
        final size = imageUpscaleOutputSize(request, info.scale);
        final tensor = calls.resultImageCount(result) == 1
            ? calls.resultImage(result, 0)
            : nullptr;
        final length = size.width * size.height * 3;
        if (tensor == nullptr ||
            calls.tensorDim(tensor, 0) != 3 ||
            calls.tensorDim(tensor, 1) != size.width ||
            calls.tensorDim(tensor, 2) != size.height ||
            calls.tensorByteSize(tensor) != length) {
          throw LlamaInferenceException(
            'stable_diffusion returned RGB dimensions inconsistent with the reported upscaler scale.',
          );
        }
        final data = calls.tensorData(tensor).cast<Uint8>();
        if (data == nullptr) {
          throw LlamaInferenceException(
            'stable_diffusion returned no upscale pixel buffer.',
          );
        }
        return _Output(
          size.width,
          size.height,
          info,
          TransferableTypedData.fromList([data.asTypedList(length)]),
          watch.elapsed,
        );
      } finally {
        if (out.value != nullptr) calls.resultFree(out.value);
        calls.optionsFree(options);
      }
    });
  }

  String _lastError() {
    final log = calls.log;
    return log == null ? '' : readStableDiffusionLastError(log);
  }

  void _forwardLogs() {
    final log = calls.log;
    if (log == null || level == LlamaLogLevel.none) return;
    final drain = drainStableDiffusionLog(log, position);
    position = drain.position;
    for (final (level, line) in drain.messages) {
      replies.send(
        WorkerLogMessage(level, 'stable_diffusion: ${redact(line)}'),
      );
    }
  }
}

LlamaInferenceException _backendFailure() => LlamaInferenceException(
  'The stable_diffusion Metal backend failed. Dispose the '
  'ImageUpscalerEngine and load the model again.',
);
