import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:llamadart/llamadart.dart';

import 'background_transfer.dart';

const MethodChannel _methods = MethodChannel('llamadart_model_store/transfers');
const EventChannel _events = EventChannel(
  'llamadart_model_store/transfer_events',
);
// One per isolate: listening on the channel again would replace the handler of
// the listeners already there.
final Stream<Object?> _eventStream = _events.receiveBroadcastStream();

/// Background model downloads run by the platform: on Android 14 and later, a
/// user-initiated data transfer job. Other platforms have no implementation,
/// so a store given this executor downloads in the foreground there.
///
/// Android starts a transfer only while the app is visible; `ModelStore`
/// starts both files of a model with a projector at once. The transfer keeps
/// running after the app leaves the foreground and is shown in a notification
/// with a cancel action. Request the `POST_NOTIFICATIONS` permission to have it
/// appear in the notification drawer.
///
/// A bearer token, headers and a URL with credentials stay in memory only.
/// After the process ends, such a transfer waits until `ModelStore.ensure`
/// supplies them again. An `http` URL needs the app's network security
/// configuration to permit cleartext for its host.
final class PlatformBackgroundTransferExecutor
    implements BackgroundTransferExecutor {
  PlatformBackgroundTransferExecutor._(
    this.isSupported,
    this.requiresUnmeteredNetwork,
  );

  /// Asks the platform whether it can run background transfers.
  ///
  /// [requiresUnmeteredNetwork] holds transfers until the network is
  /// unmetered.
  static Future<PlatformBackgroundTransferExecutor> create({
    bool requiresUnmeteredNetwork = false,
  }) async {
    final supported =
        !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android &&
        await _methods.invokeMethod<bool>('isSupported') == true;
    return PlatformBackgroundTransferExecutor._(
      supported,
      requiresUnmeteredNetwork,
    );
  }

  @override
  final bool isSupported;

  /// Whether transfers wait for an unmetered network.
  final bool requiresUnmeteredNetwork;

  @override
  late final Stream<BackgroundTransferStatus> updates = _eventStream.map(
    (event) => _status(event! as Map<Object?, Object?>),
  );

  @override
  Future<void> start(BackgroundTransferRequest request) =>
      _invoke('start', <String, Object?>{
        'id': request.id,
        'url': request.url.toString(),
        'fileName': request.fileName,
        'bearerToken': request.bearerToken,
        'headers': request.headers,
        'unmetered': requiresUnmeteredNetwork,
      });

  @override
  Future<List<BackgroundTransferStatus>> statuses() async {
    final statuses = await _methods.invokeListMethod<Map<Object?, Object?>>(
      'statuses',
    );
    return [for (final status in statuses!) _status(status)];
  }

  @override
  Future<void> cancel(String id) => _invoke('cancel', {'id': id});

  @override
  Future<void> discard(String id) => _invoke('discard', {'id': id});

  static Future<void> _invoke(String method, Map<String, Object?> args) async {
    try {
      await _methods.invokeMethod<void>(method, args);
    } on PlatformException catch (error) {
      // The platform side writes these messages without the URL or secrets.
      switch (error.code) {
        case 'unsupported':
          throw LlamaUnsupportedException(error.message ?? 'Unsupported.');
        case 'state':
          throw LlamaStateException(error.message ?? 'Transfer failed.');
        default:
          rethrow;
      }
    }
  }

  static BackgroundTransferStatus _status(Map<Object?, Object?> status) {
    final state = status['state'];
    return BackgroundTransferStatus(
      id: status['id']! as String,
      state:
          BackgroundTransferState.values.asNameMap()[state] ??
          BackgroundTransferState.unknown,
      receivedBytes: (status['receivedBytes'] as num?)?.toInt() ?? 0,
      totalBytes: (status['totalBytes'] as num?)?.toInt(),
      filePath: status['filePath'] as String?,
      etag: status['etag'] as String?,
      lastModified: status['lastModified'] as String?,
      httpStatusCode: (status['httpStatusCode'] as num?)?.toInt(),
      failureReason: status['failureReason'] as String?,
    );
  }
}
