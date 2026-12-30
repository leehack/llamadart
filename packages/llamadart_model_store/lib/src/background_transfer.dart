import 'package:llamadart/llamadart.dart';

/// One file a [BackgroundTransferExecutor] is asked to download.
///
/// [url], [bearerToken] and [headers] can hold credentials, which an executor
/// must not log, persist in plain text or put in an error message.
final class BackgroundTransferRequest {
  /// Creates a request.
  BackgroundTransferRequest({
    required this.id,
    required this.url,
    required this.fileName,
    this.bearerToken,
    Map<String, String> headers = const <String, String>{},
  }) : headers = Map<String, String>.unmodifiable(headers);

  /// The transfer id: the file's [ModelSource.cacheKey].
  final String id;

  /// The URL to download.
  final Uri url;

  /// The model file name, for example for a notification.
  final String fileName;

  /// The bearer token to send, or null.
  final String? bearerToken;

  /// Additional request headers.
  final Map<String, String> headers;
}

/// Where a background transfer stands.
enum BackgroundTransferState {
  /// Downloading, or waiting to, such as for a network.
  running,

  /// The whole file is staged at [BackgroundTransferStatus.filePath].
  completed,

  /// The executor gave up on the transfer.
  failed,

  /// The user or the platform cancelled the transfer.
  cancelled,

  /// The platform reported a state the executor does not recognize.
  unknown,
}

/// What a [BackgroundTransferExecutor] reports about one transfer.
final class BackgroundTransferStatus {
  /// Creates a status.
  const BackgroundTransferStatus({
    required this.id,
    required this.state,
    this.receivedBytes = 0,
    this.totalBytes,
    this.filePath,
    this.etag,
    this.lastModified,
    this.httpStatusCode,
    this.failureReason,
  });

  /// The [BackgroundTransferRequest.id] of the transfer.
  final String id;

  /// Where the transfer stands.
  final BackgroundTransferState state;

  /// Bytes downloaded so far.
  final int receivedBytes;

  /// The file's size in bytes, when the server reported it.
  final int? totalBytes;

  /// The staged file of a [BackgroundTransferState.completed] transfer.
  final String? filePath;

  /// The response's `ETag`, when completed.
  final String? etag;

  /// The response's `Last-Modified`, when completed.
  final String? lastModified;

  /// The HTTP status that failed the transfer, when one did.
  final int? httpStatusCode;

  /// Why the transfer failed, when the executor can say, without a URL or
  /// credential: the store repeats it in its error.
  final String? failureReason;
}

/// Downloads files with a platform transfer that keeps running while the app
/// is in the background, for `ModelStore.open`.
///
/// `platform_transfers.dart` has the Android implementation. One belongs to one
/// app: it reports only that app's transfers, and keeps each, with its staged
/// file, until [discard], across restarts where the platform allows.
///
/// Only one process at a time may use an executor's transfer records and
/// staged files. Otherwise one process can adopt a rejected file or discard a
/// newer transfer owned by another process. Processes with separate executor
/// records and staging may share a store directory.
///
/// An executor follows HTTP redirects without forwarding
/// [BackgroundTransferRequest.bearerToken] or
/// [BackgroundTransferRequest.headers] to another origin, or refuses the
/// request.
abstract interface class BackgroundTransferExecutor {
  /// Whether this platform can run background transfers. When false, the
  /// store downloads in the foreground and calls nothing else here.
  bool get isSupported;

  /// Starts the transfer of [request]. The store also calls this for a
  /// transfer reported as running: the executor then gives it the request's
  /// credentials again and, when the platform dropped it, such as with the
  /// app's process, schedules it again, without restarting one that is
  /// downloading. Does nothing for a completed one that was not discarded,
  /// which keeps its staged file.
  ///
  /// Throws [LlamaUnsupportedException] for a request the platform cannot
  /// carry, such as custom headers on iOS. A [LlamaException] thrown here
  /// reaches the caller unchanged, so its message must not hold the URL or a
  /// credential. The store reports only the type of anything else thrown.
  Future<void> start(BackgroundTransferRequest request);

  /// Every transfer not yet discarded, including ones from earlier runs of
  /// the app.
  Future<List<BackgroundTransferStatus>> statuses();

  /// A broadcast stream of status changes and progress. Every transfer that
  /// ends is reported here.
  Stream<BackgroundTransferStatus> get updates;

  /// Stops the transfer with [id], if there is one. Nothing is reported for it
  /// after this returns.
  ///
  /// The store starts no other transfer of [id] until this and [discard]
  /// return, and a call stops waiting for them after 30 seconds with a
  /// [LlamaStateException].
  Future<void> cancel(String id);

  /// Stops the transfer with [id] if it is running, forgets it and deletes its
  /// staged file. Does nothing for an unknown id. Nothing is reported for it
  /// after this returns.
  Future<void> discard(String id);
}
