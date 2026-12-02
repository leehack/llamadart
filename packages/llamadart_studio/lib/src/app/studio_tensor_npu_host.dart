import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

const _channel = MethodChannel('llamadart_studio/tensor_npu');

/// Whether the app host provides the Android dispatch channel.
bool get hasAndroidTensorNpuHost =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Reads eligibility for the process-installed Android dispatch kit.
Future<StudioTensorNpu> probeStudioTensorNpu({
  Future<LiteRtLmNpuDispatchReport> Function({String? dispatchLibDir})?
  probeDispatch,
  bool? isAndroidHost,
}) async {
  if (!(isAndroidHost ?? hasAndroidTensorNpuHost)) {
    return const StudioTensorNpu.unavailable();
  }
  try {
    final response = await _channel.invokeMapMethod<String, String>('probe');
    final directory = response?['dispatchDirectory'];
    if (directory != null && directory.isNotEmpty) {
      final report = await (probeDispatch ?? probeLiteRtLmNpuDispatch)(
        dispatchLibDir: directory,
      );
      if (!report.isAvailable) {
        final reason = report.unsupportedReason;
        return StudioTensorNpu.unavailable(
          reason != null && reason.isNotEmpty
              ? reason
              : _unverified.unavailableReason!,
        );
      }
      if (report.vendor != LiteRtLmNpuVendor.googleTensor) {
        return const StudioTensorNpu.unavailable(
          'Studio NPU requires the Google Tensor dispatch library.',
        );
      }
      final resolvedDir = report.dispatchLibDir;
      return StudioTensorNpu.available(
        resolvedDir != null && resolvedDir.isNotEmpty ? resolvedDir : directory,
      );
    }
    final reason = response?['reason'];
    if (reason != null) return StudioTensorNpu.unavailable(reason);
  } on PlatformException {
    return _unverified;
  } on MissingPluginException {
    return _unverified;
  }
  return _unverified;
}

const _unverified = StudioTensorNpu.unavailable(
  'Studio could not verify the installed Google Tensor dispatch library.',
);

/// Reads both unmodified notice documents shipped with the Android APK.
Future<List<String>> readTensorNpuNotices() async {
  try {
    return await _channel.invokeListMethod<String>('readNotices') ?? const [];
  } on PlatformException {
    return const [];
  } on MissingPluginException {
    return const [];
  }
}
