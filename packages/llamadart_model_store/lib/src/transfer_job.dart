import 'dart:async';
import 'dart:io';

import 'package:llamadart/llamadart.dart' hide PreparedModelImport;
// ignore: implementation_imports
import 'package:llamadart/src/platform/io/model_download_manager_io.dart'
    show PreparedModelImport;

import 'background_transfer.dart';

/// One background transfer that every `ensure` of a file in this isolate
/// waits on, whichever store it was called on: transfer ids are per app.
///
/// Cancels and discards of one id run one after another, and no new job starts
/// until they have: a late one would otherwise stop the transfer that replaced
/// the one it was meant for.
final class TransferJob {
  TransferJob._(this._executor, this._request)
    : _generation = (_generations[_request.id] ?? 0) + 1 {
    _generations[_request.id] = _generation;
    _done.future.ignore();
  }

  /// How long a call waits for the executor to cancel or discard.
  static Duration cleanupTimeout = const Duration(seconds: 30);

  static final Map<String, TransferJob> _active = <String, TransferJob>{};
  static final Map<String, int> _generations = <String, int>{};
  static final Map<String, Future<void>> _cleanups = <String, Future<void>>{};

  /// The stores with a call using each id.
  static final Map<String, List<String>> _owners = <String, List<String>>{};

  /// Claims the job for [request], starting one when none is running. The
  /// caller, a store named by [owner], must [TransferClaim.leave] it.
  static Future<TransferClaim> join(
    BackgroundTransferExecutor executor,
    BackgroundTransferRequest request,
    String owner,
  ) async {
    final id = request.id;
    for (
      var pending = _cleanups[id];
      pending != null;
      pending = _cleanups[id]
    ) {
      await _bounded(pending);
    }
    var job = _active[id];
    if (job == null) {
      job = _active[id] = TransferJob._(executor, request);
      job._running = job._run();
    }
    job._claims++;
    (_owners[id] ??= <String>[]).add(owner);
    return TransferClaim._(job, owner);
  }

  /// Whether a store other than [owner] waits for the transfer [id].
  static bool isAwaitedElsewhere(String id, String owner) =>
      _owners[id]?.any((other) => other != owner) ?? false;

  /// Cancels and discards the transfer [id], returning what the executor
  /// threw.
  static Future<LlamaException?> cancel(
    BackgroundTransferExecutor executor,
    String id,
  ) async {
    final job = _active[id];
    return job != null ? job.abort() : _cancelAndDiscard(executor, id);
  }

  static Future<LlamaException?> _cancelAndDiscard(
    BackgroundTransferExecutor executor,
    String id, [
    Future<void>? after,
  ]) => _cleanUp(id, () async {
    await after;
    final cancelFailure = await _attempt(() => executor.cancel(id));
    final discardFailure = await _attempt(() => executor.discard(id));
    return cancelFailure ?? discardFailure;
  });

  /// Runs [calls] after the earlier cleanups of [id], returning their failure
  /// or that the executor took too long. New jobs keep waiting for it to
  /// answer either way.
  static Future<LlamaException?> _cleanUp(
    String id,
    Future<LlamaException?> Function() calls,
  ) => _waitForCleanup(_enqueueCleanup(id, calls));

  static Future<LlamaException?> _enqueueCleanup(
    String id,
    Future<LlamaException?> Function() calls,
  ) {
    final previous = _cleanups[id];
    final result = () async {
      await previous;
      return calls();
    }();
    final tail = result.then<void>((_) {}, onError: (_) {});
    _cleanups[id] = tail;
    unawaited(
      tail.then((_) {
        if (identical(_cleanups[id], tail)) _cleanups.remove(id);
      }),
    );
    return result;
  }

  static Future<LlamaException?> _waitForCleanup(
    Future<LlamaException?> result,
  ) async {
    try {
      return await _bounded(result);
    } on LlamaException catch (error) {
      return error;
    }
  }

  static Future<T> _bounded<T>(Future<T> answer) => answer.timeout(
    cleanupTimeout,
    onTimeout: () => throw LlamaStateException(
      'The background transfer executor has not finished cancelling or '
      'discarding a transfer. Try again once it has.',
    ),
  );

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
  final int _generation;

  /// The claims on this job, and how many of them stopped waiting.
  int _claims = 0;
  int _stopped = 0;

  /// Whether this job started a transfer that has not ended yet. One it found
  /// on the platform is kept for a later call.
  bool get isUnfinishedStart => _starting && !_ended;

  /// Completes once the executor has answered for this transfer, or after
  /// [cleanupTimeout].
  Future<void> get answered =>
      _running.timeout(cleanupTimeout, onTimeout: () {});

  /// The imports the store rejected, by the pinned SHA-256.
  final Map<String?, LlamaModelException> rejected =
      <String?, LlamaModelException>{};

  /// The store directories the finished file was imported into.
  final Set<String> importedInto = <String>{};

  final Map<String, Future<void>> _importTails = <String, Future<void>>{};

  /// Shares verification and import outcomes with waiters in this directory.
  Future<T> serializeImport<T>(
    String directory,
    Future<T> Function() action, {
    ModelDownloadCancelToken? cancelToken,
  }) async {
    final previous = _importTails[directory];
    final done = Completer<void>();
    final tail = done.future;
    _importTails[directory] = tail;
    unawaited(
      tail.then((_) {
        if (identical(_importTails[directory], tail)) {
          _importTails.remove(directory);
        }
      }),
    );
    void checkCancelled() {
      if (cancelToken?.isCancelled ?? false) {
        throw cancelledError(_request.fileName);
      }
    }

    try {
      checkCancelled();
      if (previous != null && cancelToken != null) {
        final cancelled = Completer<void>();
        final poll = Timer.periodic(const Duration(milliseconds: 10), (timer) {
          if (cancelToken.isCancelled) {
            timer.cancel();
            cancelled.completeError(cancelledError(_request.fileName));
          }
        });
        try {
          await Future.any([previous, cancelled.future]);
        } finally {
          poll.cancel();
        }
      } else {
        await previous;
      }
      checkCancelled();
      return await action();
    } finally {
      // The next waiter still belongs behind the active import after a cancel.
      done.complete(previous);
    }
  }

  /// A test can pause or alter the source at the verification boundary.
  static Future<PreparedModelImport> Function(
    String filePath,
    Future<PreparedModelImport> Function() prepare,
  )
  prepareImport = (_, prepare) => prepare();

  /// A test can pause cache-local staging.
  static Future<void> Function(Future<void> Function() copy) stageImport =
      (copy) => copy();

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

  /// Whether no newer job owns the id.
  bool get _isCurrent => _generations[_id] == _generation;

  Future<BackgroundTransferStatus> _wait(
    TransferClaim claim,
    ModelDownloadCancelToken? token,
    ModelDownloadProgressCallback? onProgress,
  ) async {
    final stopped = Completer<BackgroundTransferStatus>();
    (Object, StackTrace)? progressFailure;
    void stop(Object error, StackTrace stackTrace) {
      if (stopped.isCompleted) return;
      // Counted now: callers that stop on the same event must all see it.
      claim._stop();
      stopped.completeError(error, stackTrace);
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
        progressFailure = (error, stackTrace);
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
      if (progressFailure case (final error, final stackTrace)?) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      if (token?.isCancelled ?? false) {
        throw cancelledError(_request.fileName);
      }
      return status;
    } catch (_) {
      // No transfer is left running for nobody.
      if (stopped.isCompleted && claim.isLast) await abort();
      rethrow;
    } finally {
      poll?.cancel();
      await subscription.cancel();
    }
  }

  /// Forgets the finished transfer and its staged file.
  Future<void> discard() => deferDiscard()();

  /// Reserves the cleanup slot before releasing a file lock, so a new job
  /// cannot adopt the file during unlock. Invoke the returned function after
  /// unlocking, including when unlocking fails.
  Future<void> Function() deferDiscard() {
    if (!_isCurrent) return () async {};
    final unlocked = Completer<void>();
    final result = _enqueueCleanup(_id, () async {
      await unlocked.future;
      if (!_isCurrent) return null;
      return _attempt(() => _executor.discard(_id));
    });
    return () async {
      if (!unlocked.isCompleted) unlocked.complete();
      await _waitForCleanup(result);
    };
  }

  /// Fails the waiting calls, then cancels and discards the transfer.
  Future<LlamaException?> abort() => _aborted ??= () {
    _end();
    _remove();
    if (!_done.isCompleted) {
      _done.completeError(cancelledError(_request.fileName));
    }
    // A start in flight must return first, or it would outlive the cancel.
    return _isCurrent
        ? _cancelAndDiscard(_executor, _id, _running)
        : Future<LlamaException?>.value();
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
          // The platform may have dropped it, or the credentials, with the
          // app's process.
          if (!_ended) await _executor.start(_request);
        case BackgroundTransferState.completed
            when _isStaged(existing!.filePath):
          _succeed(existing);
        case null:
          await _start();
        case BackgroundTransferState.unknown:
          await _require(() => _executor.cancel(_id));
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
    await _require(() => _executor.discard(_id));
    if (!_ended) await _start();
  }

  /// Runs a cleanup that must succeed before this job goes on.
  Future<void> _require(Future<void> Function() call) async {
    if (_ended) return;
    final failure = await _cleanUp(_id, () => _attempt(call));
    if (failure != null) throw failure;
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
        final reason = status.failureReason;
        unawaited(
          _discardAndFail(
            LlamaModelException(
              'Background download of "$name" failed'
              '${code == null ? '' : ' with HTTP $code'}'
              '${reason == null ? '' : ': $reason'}.',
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
    _remove();
    await _cleanUp(_id, () async {
      if (cancel) await _attempt(() => _executor.cancel(_id));
      return _attempt(() => _executor.discard(_id));
    });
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

/// One call's use of a [TransferJob].
final class TransferClaim {
  TransferClaim._(this.job, this._owner);

  /// The claimed job.
  final TransferJob job;

  final String _owner;
  bool _stopped = false;

  /// Whether no other call still waits for the job.
  bool get isLast => job._claims - job._stopped - (_stopped ? 0 : 1) == 0;

  /// Waits for the completed status, until [token] is cancelled.
  Future<BackgroundTransferStatus> wait(
    ModelDownloadCancelToken? token,
    ModelDownloadProgressCallback? onProgress,
  ) => job._wait(this, token, onProgress);

  /// Ends the claim.
  void leave() {
    job._claims--;
    if (_stopped) job._stopped--;
    final id = job._id;
    final owners = TransferJob._owners[id]!..remove(_owner);
    if (owners.isEmpty) TransferJob._owners.remove(id);
  }

  void _stop() {
    if (_stopped) return;
    _stopped = true;
    job._stopped++;
  }
}
