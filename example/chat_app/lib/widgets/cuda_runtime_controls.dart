import 'dart:async';

import 'package:flutter/material.dart';
import 'package:llamadart/llamadart.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/cuda_runtime_controller.dart';

class CudaRuntimeControls extends StatelessWidget {
  const CudaRuntimeControls({
    super.key,
    required this.controller,
    this.openLicense = _launchLicense,
  });

  final CudaRuntimeController controller;
  final Future<bool> Function(Uri) openLicense;

  static Future<bool> _launchLicense(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final progress = controller.progress;
        final fraction = progress?.fraction;
        final stage = progress?.stage == LlamaCppCudaRuntimeStage.extracting
            ? 'Extracting CUDA runtime'
            : 'Downloading CUDA runtime';
        final status = controller.status;
        final installation = controller.installation;
        final error = controller.error;
        final message = switch (status) {
          CudaRuntimeStatus.checking => 'Checking CUDA availability…',
          CudaRuntimeStatus.unavailable => 'Unavailable. ${error!.message}',
          CudaRuntimeStatus.available =>
            'Available to download (${_size(controller.download.sizeInBytes)}).',
          CudaRuntimeStatus.installing =>
            controller.isCancelling
                ? 'Cancelling…'
                : fraction == null
                ? '$stage…'
                : '$stage ${(fraction * 100).toStringAsFixed(0)}%',
          CudaRuntimeStatus.installed =>
            'Installed (${_size(installation!.sizeInBytes)}). Choose CUDA as '
                'the preferred backend, then load or reload a GGUF model.',
          CudaRuntimeStatus.removing => 'Removing CUDA runtime…',
          CudaRuntimeStatus.failed => 'Failed. ${_failureMessage(error!)}',
        };

        return Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'CUDA runtime',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 4),
                if (controller.bundled == true)
                  const Text(
                    'This app uses the bundled CUDA runtime when CUDA is selected.',
                  ),
                if (controller.bundled != true ||
                    status == CudaRuntimeStatus.failed ||
                    status == CudaRuntimeStatus.removing)
                  Semantics(liveRegion: true, child: Text(message)),
                if (installation != null &&
                    (controller.bundled == true ||
                        status != CudaRuntimeStatus.installed))
                  Text(
                    'Downloaded runtime (${_size(installation.sizeInBytes)}).',
                  ),
                if (status == CudaRuntimeStatus.installing) ...[
                  const SizedBox(height: 8),
                  LinearProgressIndicator(
                    value: fraction,
                    semanticsLabel: stage,
                  ),
                  TextButton(
                    onPressed: controller.isCancelling
                        ? null
                        : controller.cancelDownload,
                    child: const Text('Cancel'),
                  ),
                ],
                if (controller.canInstall &&
                    controller.failedAction != CudaRuntimeAction.install) ...[
                  if (status == CudaRuntimeStatus.failed)
                    Text(
                      'Available to download (${_size(controller.download.sizeInBytes)}).',
                    ),
                  OutlinedButton(
                    onPressed: () => _confirmDownload(context),
                    child: const Text('Download CUDA runtime'),
                  ),
                ],
                if (status == CudaRuntimeStatus.failed)
                  OutlinedButton(
                    onPressed: switch (controller.failedAction) {
                      CudaRuntimeAction.install => () => _confirmDownload(
                        context,
                      ),
                      CudaRuntimeAction.remove => () => _confirmRemoval(
                        context,
                        controller.removalTarget!,
                      ),
                      _ => () => unawaited(controller.refresh()),
                    },
                    child: const Text('Retry'),
                  ),
                if (status == CudaRuntimeStatus.unavailable &&
                    controller.bundled != true)
                  TextButton(
                    onPressed: () => unawaited(controller.refresh()),
                    child: const Text('Check again'),
                  ),
                if (installation != null &&
                    controller.canRemove &&
                    !_isFailedRemoval(installation))
                  OutlinedButton(
                    onPressed: () => _confirmRemoval(context, installation),
                    child: const Text('Remove CUDA runtime'),
                  ),
                for (final older in controller.olderInstallations) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Older CUDA runtime ${older.nativeTag} (${_size(older.sizeInBytes)}).',
                  ),
                  if (controller.canRemove && !_isFailedRemoval(older))
                    OutlinedButton(
                      onPressed: () => _confirmRemoval(context, older),
                      child: Text('Remove ${older.nativeTag}'),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _confirmDownload(BuildContext context) async {
    final download = controller.download;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: Text('Download CUDA runtime (${_size(download.sizeInBytes)})?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(download.licenseNotice),
            TextButton(
              onPressed: () async {
                final opened = await openLicense(download.licenseUrl);
                if (!opened && dialogContext.mounted) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    const SnackBar(
                      content: Text('Could not open the CUDA Toolkit EULA.'),
                    ),
                  );
                }
              },
              child: Text('${download.publisher} CUDA Toolkit EULA'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Download'),
          ),
        ],
      ),
    );
    if (confirmed == true) await controller.install();
  }

  bool _isFailedRemoval(LlamaCppCudaRuntimeInstallation installation) =>
      controller.failedAction == CudaRuntimeAction.remove &&
      controller.removalTarget?.directory == installation.directory;

  Future<void> _confirmRemoval(
    BuildContext context,
    LlamaCppCudaRuntimeInstallation installation,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove downloaded CUDA runtime?'),
        content: const Text(
          'Other llamadart apps on this PC share this runtime. Removing it may affect those apps.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed == true) await controller.remove(installation);
  }

  String _failureMessage(LlamaException error) {
    if (error is! LlamaCppCudaRuntimeException ||
        controller.failedAction == CudaRuntimeAction.check) {
      return error.message;
    }
    return switch (error.reason) {
      LlamaCppCudaRuntimeFailure.network =>
        'The download failed. Check your network connection and retry.',
      LlamaCppCudaRuntimeFailure.digestMismatch =>
        'The CUDA runtime failed its integrity check.',
      LlamaCppCudaRuntimeFailure.invalidArchive =>
        'The download contained an invalid CUDA archive.',
      LlamaCppCudaRuntimeFailure.inUse =>
        'The CUDA runtime is in use. Close other apps using it and restart '
            'this app before trying again.',
      LlamaCppCudaRuntimeFailure.storage =>
        'Could not access the CUDA runtime cache. Check free space and permissions.',
      LlamaCppCudaRuntimeFailure.invalidInstallation =>
        'The CUDA runtime installation is incomplete or outdated.',
      LlamaCppCudaRuntimeFailure.loadFailed =>
        'Could not load the CUDA runtime.',
    };
  }

  static String _size(int bytes) {
    const mib = 1024 * 1024;
    if (bytes >= 1024 * mib) {
      return '${(bytes / (1024 * mib)).toStringAsFixed(2)} GiB';
    }
    return '${(bytes / mib).toStringAsFixed(1)} MiB';
  }
}
