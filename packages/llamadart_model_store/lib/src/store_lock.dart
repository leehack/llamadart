import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

/// An exclusive lock on a store directory, held across processes.
///
/// `RandomAccessFile.lock` takes `fcntl(2)` locks on POSIX, which belong to
/// the whole process: the queue below serializes holders within an isolate
/// and the file lock excludes other processes, but a second isolate of the
/// same process neither waits for the lock nor, once it closes its file,
/// leaves the first one holding it. Stores are therefore used from one
/// isolate per process.
final class StoreLock {
  /// Creates a lock backed by the file at [path].
  ///
  /// When [path]'s directory exists, symbolic links in it are resolved, so
  /// every spelling of one directory shares one queue.
  StoreLock(String path) : path = _canonical(path);

  /// The lock file.
  final String path;

  static final Map<String, Future<void>> _tails = <String, Future<void>>{};

  static String _canonical(String path) {
    final absolute = p.normalize(p.absolute(path));
    try {
      return p.join(
        Directory(p.dirname(absolute)).resolveSymbolicLinksSync(),
        p.basename(absolute),
      );
    } on FileSystemException {
      return absolute;
    }
  }

  /// Runs [action] while holding the lock, waiting for any other holder.
  /// [checkCancelled] may throw while waiting for another holder.
  /// [beforeFileLock] runs after earlier calls in this isolate finish, before
  /// waiting for another process.
  Future<T> run<T>(
    Future<T> Function() action, {
    bool nonBlocking = false,
    void Function()? checkCancelled,
    Future<void> Function()? beforeFileLock,
  }) async {
    checkCancelled?.call();
    final previous = _tails[path];
    final done = Completer<void>();
    _tails[path] = done.future;
    unawaited(
      done.future.then((_) {
        if (identical(_tails[path], done.future)) {
          _tails.remove(path);
        }
      }),
    );
    try {
      if (previous != null && checkCancelled != null) {
        await _waitForTurn(previous, checkCancelled);
      } else {
        await previous;
      }
      if (beforeFileLock != null) {
        await beforeFileLock();
      }
      final file = await File(path).open(mode: FileMode.append);
      try {
        if (nonBlocking) {
          await _lockWithRetry(file, checkCancelled);
        } else {
          await file.lock(FileLock.blockingExclusive);
        }
        try {
          return await action();
        } finally {
          // Windows may release a closed handle's lock late; unlocking first
          // lets the next holder in at once.
          await file.unlock();
        }
      } finally {
        await file.close();
      }
    } finally {
      // A cancelled waiter must keep its predecessor ahead of later callers.
      done.complete(previous);
    }
  }

  static Future<void> _waitForTurn(
    Future<void> previous,
    void Function() checkCancelled,
  ) async {
    final cancelled = Completer<void>();
    final timer = Timer.periodic(const Duration(milliseconds: 10), (timer) {
      try {
        checkCancelled();
      } catch (error, stackTrace) {
        timer.cancel();
        cancelled.completeError(error, stackTrace);
      }
    });
    try {
      await Future.any([previous, cancelled.future]);
    } finally {
      timer.cancel();
    }
  }

  static Future<void> _lockWithRetry(
    RandomAccessFile file,
    void Function()? checkCancelled,
  ) async {
    var delayMs = 10;
    while (true) {
      checkCancelled?.call();
      try {
        await file.lock(FileLock.exclusive);
        return;
      } on FileSystemException catch (error) {
        final code = error.osError?.errorCode;
        // LockFileEx reports ERROR_LOCK_VIOLATION. fcntl reports EACCES or
        // EAGAIN, whose value differs between Darwin and Linux.
        final busy = Platform.isWindows
            ? code == 33
            : code == 13 ||
                  code == (Platform.isMacOS || Platform.isIOS ? 35 : 11);
        if (!busy) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: delayMs));
        delayMs = min(delayMs * 2, 200);
      }
    }
  }
}
