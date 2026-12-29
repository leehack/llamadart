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
    this.bundled = false,
    required Future<void> Function(LlamaCppCudaVariant) checkHost,
    required Future<List<LlamaCppCudaRuntimeInstallation>> Function() list,
    required Future<LlamaCppCudaRuntimeInstallation> Function(
      LlamaCppCudaVariant, {
      void Function(LlamaCppCudaRuntimeProgress)? onProgress,
      ModelDownloadCancelToken? cancelToken,
    })
    install,
    required Future<void> Function(LlamaCppCudaRuntimeInstallation) remove,
  }) : _checkHost = checkHost,
       _list = list,
       _install = install,
       _remove = remove;

  final LlamaCppCudaRuntimeDownload download;

  /// Null when the loader's module directory could not be identified.
  final bool? bundled;
  final Future<void> Function(LlamaCppCudaVariant) _checkHost;
  final Future<List<LlamaCppCudaRuntimeInstallation>> Function() _list;
  final Future<LlamaCppCudaRuntimeInstallation> Function(
    LlamaCppCudaVariant, {
    void Function(LlamaCppCudaRuntimeProgress)? onProgress,
    ModelDownloadCancelToken? cancelToken,
  })
  _install;
  final Future<void> Function(LlamaCppCudaRuntimeInstallation) _remove;

  Future<void>? _checking;
  bool _checked = false;
  CudaRuntimeStatus _status = CudaRuntimeStatus.checking;
  LlamaCppCudaRuntimeInstallation? _installation;
  List<LlamaCppCudaRuntimeInstallation> _olderInstallations = const [];
  LlamaCppCudaRuntimeInstallation? _removalTarget;
  LlamaCppCudaRuntimeProgress? _progress;
  LlamaException? _error;
  CudaRuntimeAction? _failedAction;
  ModelDownloadCancelToken? _cancelToken;
  bool _hostReady = false;
  bool _disposed = false;

  CudaRuntimeStatus get status => _status;
  Future<void> get ready =>
      _checking ?? (_checked ? Future.value() : refresh());
  LlamaCppCudaRuntimeInstallation? get installation => _installation;
  List<LlamaCppCudaRuntimeInstallation> get olderInstallations =>
      _olderInstallations;
  LlamaCppCudaRuntimeInstallation? get removalTarget => _removalTarget;
  LlamaCppCudaRuntimeProgress? get progress => _progress;
  LlamaException? get error => _error;
  CudaRuntimeAction? get failedAction => _failedAction;
  bool get isCancelling => _cancelToken?.isCancelled ?? false;
  bool get canRemove => !_busy;
  bool get canInstall =>
      !_disposed && !_busy && _hostReady && _installation == null;
  String? get usableDirectory =>
      _hostReady && !_busy ? _installation?.directory : null;

  bool get _busy => switch (_status) {
    CudaRuntimeStatus.checking ||
    CudaRuntimeStatus.installing ||
    CudaRuntimeStatus.removing => true,
    _ => false,
  };

  Future<void> refresh() {
    if (_disposed ||
        _status == CudaRuntimeStatus.installing ||
        _status == CudaRuntimeStatus.removing) {
      return Future.value();
    }
    return _startCheck();
  }

  Future<void> _startCheck() => _checking ??= _check().whenComplete(() {
    _checked = true;
    _checking = null;
  });

  Future<void> _check() async {
    _hostReady = false;
    _setStatus(CudaRuntimeStatus.checking);
    try {
      final installations = await _list();
      _installation = null;
      final older = <LlamaCppCudaRuntimeInstallation>[];
      for (final installation in installations) {
        if (installation.isCurrent &&
            installation.variant == download.variant) {
          _installation = installation;
        } else {
          older.add(installation);
        }
      }
      _olderInstallations = List.unmodifiable(older);
      if (bundled != true) {
        await _checkHost(download.variant);
        _hostReady = true;
      }
      _showReadyState();
    } on LlamaException catch (error) {
      _fail(error, CudaRuntimeAction.check);
    } catch (_) {
      _fail(
        LlamaStateException('Could not check the CUDA runtime.'),
        CudaRuntimeAction.check,
      );
    }
  }

  /// Starts only after the user confirms the notice for this download.
  Future<void> install() async {
    if (_checking case final check?) await check;
    if (!canInstall) return;
    final token = _cancelToken = ModelDownloadCancelToken();
    await _runInstall(token);
  }

  Future<void> _runInstall(ModelDownloadCancelToken token) async {
    _progress = null;
    _setStatus(CudaRuntimeStatus.installing);
    try {
      _installation = await _install(
        download.variant,
        cancelToken: token,
        onProgress: (progress) {
          if (_disposed || isCancelling) return;
          _progress = progress;
          notifyListeners();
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

  Future<bool> remove([LlamaCppCudaRuntimeInstallation? installation]) async {
    if (_checking case final check?) await check;
    installation ??= _installation;
    if (_disposed || _busy || installation == null) return false;
    _removalTarget = installation;
    _setStatus(CudaRuntimeStatus.removing);
    try {
      await _remove(installation);
      if (identical(_installation, installation)) _installation = null;
      _olderInstallations = List.unmodifiable(
        _olderInstallations.where(
          (item) => item.directory != installation!.directory,
        ),
      );
      await _startCheck();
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

  @override
  void dispose() {
    _disposed = true;
    cancelDownload();
    super.dispose();
  }
}
