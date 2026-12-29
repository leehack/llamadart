import 'package:flutter/foundation.dart';
import 'package:llamadart/llamadart.dart';

enum CudaRuntimeStatus {
  checking,
  unavailable,
  available,
  installing,
  installed,
  removing,
  failed,
}

enum CudaRuntimeAction { check, install, remove }

/// Holds the Windows CUDA download state across settings views.
class CudaRuntimeController extends ChangeNotifier {
  CudaRuntimeController({
    required this.download,
    required Future<void> Function(LlamaCppCudaVariant) checkHost,
    required Future<LlamaCppCudaRuntimeInstallation?> Function(
      LlamaCppCudaVariant,
    )
    find,
    required Future<LlamaCppCudaRuntimeInstallation> Function(
      LlamaCppCudaVariant, {
      void Function(LlamaCppCudaRuntimeProgress)? onProgress,
      ModelDownloadCancelToken? cancelToken,
    })
    install,
    required Future<void> Function(LlamaCppCudaRuntimeInstallation) remove,
  }) : _checkHost = checkHost,
       _find = find,
       _install = install,
       _remove = remove;

  final LlamaCppCudaRuntimeDownload download;
  final Future<void> Function(LlamaCppCudaVariant) _checkHost;
  final Future<LlamaCppCudaRuntimeInstallation?> Function(LlamaCppCudaVariant)
  _find;
  final Future<LlamaCppCudaRuntimeInstallation> Function(
    LlamaCppCudaVariant, {
    void Function(LlamaCppCudaRuntimeProgress)? onProgress,
    ModelDownloadCancelToken? cancelToken,
  })
  _install;
  final Future<void> Function(LlamaCppCudaRuntimeInstallation) _remove;

  late final Future<void> ready = _check();
  CudaRuntimeStatus _status = CudaRuntimeStatus.checking;
  LlamaCppCudaRuntimeInstallation? _installation;
  LlamaCppCudaRuntimeProgress? _progress;
  LlamaException? _error;
  CudaRuntimeAction? _failedAction;
  ModelDownloadCancelToken? _cancelToken;
  Future<void>? _pendingInstall;
  bool _hostReady = false;
  bool _disposed = false;

  CudaRuntimeStatus get status => _status;
  LlamaCppCudaRuntimeInstallation? get installation => _installation;
  LlamaCppCudaRuntimeProgress? get progress => _progress;
  LlamaException? get error => _error;
  CudaRuntimeAction? get failedAction => _failedAction;
  bool get isCancelling => _cancelToken?.isCancelled ?? false;
  bool get canRemove => _installation != null && !_busy;
  String? get usableDirectory =>
      _hostReady && !_busy ? _installation?.directory : null;

  bool get _busy => switch (_status) {
    CudaRuntimeStatus.checking ||
    CudaRuntimeStatus.installing ||
    CudaRuntimeStatus.removing => true,
    _ => false,
  };

  Future<void> refresh() async {
    if (_disposed || _busy) return;
    await _check();
  }

  Future<void> _check() async {
    _hostReady = false;
    _setStatus(CudaRuntimeStatus.checking);
    try {
      _installation = await _find(download.variant);
      await _checkHost(download.variant);
      _hostReady = true;
      _showReadyState();
    } on LlamaException catch (error) {
      _fail(error, CudaRuntimeAction.check);
    }
  }

  /// Starts only after the user confirms the notice for this download.
  Future<void> install() async {
    if (_disposed || _busy || !_hostReady || _installation != null) return;
    final token = _cancelToken = ModelDownloadCancelToken();
    final operation = _pendingInstall = _runInstall(token);
    try {
      await operation;
    } finally {
      if (identical(_pendingInstall, operation)) _pendingInstall = null;
    }
  }

  Future<void> _runInstall(ModelDownloadCancelToken token) async {
    _progress = null;
    _setStatus(CudaRuntimeStatus.installing);
    try {
      _installation = await _install(
        download.variant,
        cancelToken: token,
        onProgress: (progress) {
          _progress = progress;
          if (!_disposed && !isCancelling) notifyListeners();
        },
      );
      _showReadyState();
    } on LlamaException catch (error) {
      if (token.isCancelled && error is LlamaStateException) {
        _showReadyState();
      } else {
        _fail(error, CudaRuntimeAction.install);
      }
    }
  }

  void cancelDownload() {
    if (_status != CudaRuntimeStatus.installing || isCancelling) return;
    _cancelToken?.cancel();
    if (!_disposed) notifyListeners();
  }

  Future<bool> remove() async {
    final installation = _installation;
    if (_disposed || _busy || installation == null) return false;
    _setStatus(CudaRuntimeStatus.removing);
    try {
      await _remove(installation);
      _installation = null;
      await _check();
      return true;
    } on LlamaException catch (error) {
      _fail(error, CudaRuntimeAction.remove);
      return false;
    }
  }

  void _showReadyState() => _setStatus(
    _installation == null
        ? CudaRuntimeStatus.available
        : CudaRuntimeStatus.installed,
  );

  void _fail(LlamaException error, CudaRuntimeAction action) {
    final unsupported = error is LlamaUnsupportedException;
    if (unsupported) _hostReady = false;
    _setStatus(
      unsupported ? CudaRuntimeStatus.unavailable : CudaRuntimeStatus.failed,
      error: error,
      failedAction: action,
    );
  }

  void _setStatus(
    CudaRuntimeStatus status, {
    LlamaException? error,
    CudaRuntimeAction? failedAction,
  }) {
    _status = status;
    _error = error;
    _failedAction = failedAction;
    if (status != CudaRuntimeStatus.installing) {
      _cancelToken = null;
      _progress = null;
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> stopDownload() async {
    cancelDownload();
    await _pendingInstall;
  }

  @override
  void dispose() {
    _disposed = true;
    cancelDownload();
    super.dispose();
  }
}
