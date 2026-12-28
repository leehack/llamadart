import 'dart:async';
import 'dart:io';

import 'package:llamadart/llamadart.dart';

import 'background_transfer.dart';

/// One background transfer that every `ensure` of a file in this isolate
/// waits on, whichever store it was called on: transfer ids are per app.
final class TransferJob {
  TransferJob._(this._executor, this._request) {
    _done.future.ignore();
  }

  static final Map<String, TransferJob> _active = <String, TransferJob>{};

  /// Joins the job for [request], starting one when none is running. The
  /// caller must decrement [waiters] when done with it.
  static Future<TransferJob> join(
    BackgroundTransferExecutor executor,
    BackgroundTransferRequest request,
  ) async {
    while (true) {
      var job = _active[request.id];
      if (job == null) {
        job = _active[request.id] = TransferJob._(executor, request);
        job._running = job._run();
      }
      final aborted = job._aborted;
      if (aborted == null) {
        job.waiters++;
        return job;
      }
      await aborted;
    }
  }

  /// Cancels and discards the transfer [id], whether or not a call waits on
  /// it, returning what the executor threw.
  static Future<LlamaException?> cancel(
    BackgroundTransferExecutor executor,
    String id,
  ) async {
    final job = _active[id];
    if (job != null) {
      return job.abort();
    }
    return await _attempt(() => executor.cancel(id)) ??
        await _attempt(() => executor.discard(id));
  }

  /// Runs an executor call, turning what it throws into a [LlamaException]
  /// that repeats none of its text, which could hold the URL.
  static Future<T> guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on LlamaException {
      rethrow;
    } catch (error) {
      throw _executorError(error);
    }
  }

  /// The error of a call whose transfer was cancelled.
  static LlamaStateException cancelledError(String fileName) =>
      LlamaStateException('Background download of "$fileName" was cancelled.');

  static LlamaModelException _executorError(Object error) =>
      LlamaModelException(
        'The background transfer executor threw ${error.runtimeType}.',
      );

  static Future<LlamaException?> _attempt(Future<void> Function() call) async {
    try {
      await guard(call);
      return null;
    } on LlamaException catch (error) {
      return error;
    }
  }

  final BackgroundTransferExecutor _executor;
  final BackgroundTransferRequest _request;

  /// The calls using this job.
  int waiters = 0;

  /// The store directories the finished file was imported into.
  final Set<String> importedInto = <String>{};

  final Completer<BackgroundTransferStatus> _done =
      Completer<BackgroundTransferStatus>();
  final StreamController<BackgroundTransferStatus> _progress =
      StreamController<BackgroundTransferStatus>.broadcast(sync: true);
  StreamSubscription<BackgroundTransferStatus>? _updates;
  BackgroundTransferStatus? _last;
  late final Future<void> _running;
  Future<LlamaException?>? _aborted;
  bool _ended = false;

  /// Whether this job is starting a transfer of its own, which a failure
  /// must not leave behind. One it found is kept for a later call.
  bool _starting = false;

  /// Events received before it is known which transfer they belong to.
  List<BackgroundTransferStatus>? _early = <BackgroundTransferStatus>[];

  String get _id => _request.id;

  /// Waits for the completed status, until [token] is cancelled.
  Future<BackgroundTransferStatus> wait(
    ModelDownloadCancelToken? token,
    ModelDownloadProgressCallback? onProgress,
  ) async {
    final stopped = Completer<BackgroundTransferStatus>();
    void stop(Object error, StackTrace stackTrace) {
      if (!stopped.isCompleted) stopped.completeError(error, stackTrace);
    }

    void report(BackgroundTransferStatus status) {
      try {
        onProgress?.call(
          ModelDownloadProgress(
            receivedBytes: status.receivedBytes,
            totalBytes: status.totalBytes,
          ),
        );
      } catch (error, stackTrace) {
        stop(error, stackTrace);
      }
    }

    final subscription = _progress.stream.listen(report);
    if (_last case final last?) report(last);
    final poll = token == null
        ? null
        : Timer.periodic(const Duration(milliseconds: 10), (_) {
            if (token.isCancelled) {
              stop(cancelledError(_request.fileName), StackTrace.current);
            }
          });
    try {
      final status = await Future.any([_done.future, stopped.future]);
      if (token?.isCancelled ?? false) {
        throw cancelledError(_request.fileName);
      }
      return status;
    } finally {
      poll?.cancel();
      await subscription.cancel();
    }
  }

  /// Forgets the finished transfer and its staged file.
  Future<void> discard() async {
    await _attempt(() => _executor.discard(_id));
  }

  /// Fails the waiting calls, then cancels and discards the transfer.
  Future<LlamaException?> abort() => _aborted ??= () async {
    _end();
    if (!_done.isCompleted) {
      _done.completeError(cancelledError(_request.fileName));
    }
    // A start in flight must return first, or it would outlive the cancel.
    await _running;
    final cancelFailure = await _attempt(() => _executor.cancel(_id));
    final discardFailure = await _attempt(() => _executor.discard(_id));
    _remove();
    return cancelFailure ?? discardFailure;
  }();

  Future<void> _run() async {
    try {
      _updates = _executor.updates.listen(
        _onStatus,
        onError: (Object error) => _fail(_executorError(error)),
        onDone: () => _fail(_executorError(StateError('Updates closed.'))),
      );
      final existing = [
        for (final status in await _executor.statuses())
          if (status.id == _id) status,
      ].firstOrNull;
      if (_ended) return;
      switch (existing?.state) {
        case BackgroundTransferState.running:
          _listen(existing!);
          // The executor may have lost the credentials with its process.
          if (_request.bearerToken != null ||
              _request.headers.isNotEmpty ||
              _request.url.userInfo.isNotEmpty ||
              _request.url.hasQuery) {
            await _executor.start(_request);
          }
        case BackgroundTransferState.completed
            when _isStaged(existing!.filePath):
          _succeed(existing);
        case null:
          await _start();
        case BackgroundTransferState.unknown:
          await _executor.cancel(_id);
          await _restart();
        case BackgroundTransferState.completed:
        case BackgroundTransferState.failed:
        case BackgroundTransferState.cancelled:
          await _restart();
      }
    } on LlamaException catch (error) {
      await _failRun(error);
    } catch (error) {
      await _failRun(_executorError(error));
    }
  }

  Future<void> _failRun(LlamaException error) async {
    if (_starting) {
      await _discardAndFail(error);
    } else {
      _fail(error);
    }
  }

  Future<void> _restart() async {
    await _executor.discard(_id);
    if (!_ended) await _start();
  }

  Future<void> _start() async {
    // Anything seen so far was about an earlier transfer.
    _early = null;
    _starting = true;
    await _executor.start(_request);
  }

  /// Follows the running transfer [found] describes, then what was reported
  /// while asking for it.
  void _listen(BackgroundTransferStatus found) {
    final early = _early!;
    _early = null;
    _onStatus(found);
    early.forEach(_onStatus);
  }

  void _onStatus(BackgroundTransferStatus status) {
    if (_ended || status.id != _id) return;
    if (_early case final early?) {
      early.add(status);
      return;
    }
    final name = _request.fileName;
    switch (status.state) {
      case BackgroundTransferState.running:
        _last = status;
        _progress.add(status);
      case BackgroundTransferState.completed:
        if (_isStaged(status.filePath)) {
          _last = status;
          _progress.add(status);
          _succeed(status);
        } else {
          unawaited(
            _discardAndFail(
              LlamaModelException(
                'Background download of "$name" completed without a staged '
                'file.',
              ),
            ),
          );
        }
      case BackgroundTransferState.failed:
        final code = status.httpStatusCode;
        unawaited(
          _discardAndFail(
            LlamaModelException(
              'Background download of "$name" failed'
              '${code == null ? '' : ' with HTTP $code'}.',
            ),
          ),
        );
      case BackgroundTransferState.cancelled:
        unawaited(_discardAndFail(cancelledError(name)));
      case BackgroundTransferState.unknown:
        unawaited(
          _discardAndFail(
            LlamaModelException(
              'Background download of "$name" is in an unknown state, so it '
              'was cancelled.',
            ),
            cancel: true,
          ),
        );
    }
  }

  static bool _isStaged(String? filePath) =>
      filePath != null &&
      FileSystemEntity.typeSync(filePath) == FileSystemEntityType.file;

  void _succeed(BackgroundTransferStatus status) {
    _last = status;
    _end();
    _remove();
    _done.complete(status);
  }

  Future<void> _discardAndFail(
    LlamaException error, {
    bool cancel = false,
  }) async {
    if (_ended) return;
    _end();
    if (cancel) await _attempt(() => _executor.cancel(_id));
    await discard();
    _remove();
    if (!_done.isCompleted) _done.completeError(error);
  }

  /// Fails without touching the transfer, which may well still be running.
  void _fail(LlamaException error) {
    if (_ended) return;
    _end();
    _remove();
    _done.completeError(error);
  }

  void _end() {
    _ended = true;
    unawaited(_updates?.cancel());
  }

  void _remove() {
    if (identical(_active[_id], this)) _active.remove(_id);
  }
}
