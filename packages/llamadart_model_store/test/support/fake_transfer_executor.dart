import 'dart:async';
import 'dart:io';

import 'package:llamadart_model_store/llamadart_model_store.dart';
import 'package:path/path.dart' as p;

/// A [BackgroundTransferExecutor] that a test drives by hand.
final class FakeTransferExecutor implements BackgroundTransferExecutor {
  FakeTransferExecutor(this.staging);

  final Directory staging;

  @override
  bool isSupported = true;

  /// Every request passed to [start].
  final List<BackgroundTransferRequest> started = <BackgroundTransferRequest>[];
  final List<String> cancelled = <String>[];
  final List<String> discarded = <String>[];
  final Map<String, BackgroundTransferStatus> transfers =
      <String, BackgroundTransferStatus>{};

  Object? startError;
  Object? statusesError;
  Object? cancelError;
  Object? discardError;
  Future<void>? startGate;

  /// Holds the [start] of one id, after [startGate].
  final Map<String, Future<void>> startGates = <String, Future<void>>{};

  /// Fails the [start] of one id.
  final Map<String, Object> startErrors = <String, Object>{};
  Future<void>? cancelGate;
  Future<void>? discardGate;
  Future<void>? statusesGate;

  final _updates = StreamController<BackgroundTransferStatus>.broadcast(
    sync: true,
  );
  final _statusesRead = Completer<void>();

  /// Completes once [statuses] has been called.
  Future<void> get statusesRead => _statusesRead.future;

  final _startWaiters = <(int, Completer<void>)>[];

  /// Completes once [start] has been called [count] times.
  Future<void> startedCount(int count) {
    if (started.length >= count) {
      return Future<void>.value();
    }
    final waiter = Completer<void>();
    _startWaiters.add((count, waiter));
    return waiter.future;
  }

  @override
  Stream<BackgroundTransferStatus> get updates => _updates.stream;

  @override
  Future<void> start(BackgroundTransferRequest request) async {
    started.add(request);
    for (final (count, waiter) in _startWaiters) {
      if (started.length == count) waiter.complete();
    }
    await startGate;
    await startGates[request.id];
    if (startErrors[request.id] ?? startError case final error?) throw error;
    transfers[request.id] ??= BackgroundTransferStatus(
      id: request.id,
      state: BackgroundTransferState.running,
    );
  }

  @override
  Future<List<BackgroundTransferStatus>> statuses() async {
    if (statusesError case final error?) throw error;
    final snapshot = transfers.values.toList();
    if (!_statusesRead.isCompleted) _statusesRead.complete();
    await statusesGate;
    return snapshot;
  }

  @override
  Future<void> cancel(String id) async {
    cancelled.add(id);
    await cancelGate;
    if (cancelError case final error?) throw error;
  }

  @override
  Future<void> discard(String id) async {
    discarded.add(id);
    await discardGate;
    if (discardError case final error?) throw error;
    final path = transfers.remove(id)?.filePath;
    if (path != null && File(path).existsSync()) {
      File(path).deleteSync();
    }
  }

  void report(BackgroundTransferStatus status) {
    transfers[status.id] = status;
    _updates.add(status);
  }

  void fail(Object error) => _updates.addError(error);

  /// Fails every job still listening, so none outlives its test.
  Future<void> close() => _updates.close();

  /// Stages [bytes] for [id] without reporting it.
  BackgroundTransferStatus stage(String id, List<int> bytes) {
    final file = File(p.join(staging.path, '$id.staged'))
      ..writeAsBytesSync(bytes);
    return transfers[id] = BackgroundTransferStatus(
      id: id,
      state: BackgroundTransferState.completed,
      receivedBytes: bytes.length,
      totalBytes: bytes.length,
      filePath: file.path,
    );
  }

  void complete(String id, List<int> bytes) => report(stage(id, bytes));
}
