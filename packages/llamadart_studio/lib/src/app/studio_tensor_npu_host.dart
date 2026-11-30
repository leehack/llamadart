import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

const _channel = MethodChannel('llamadart_studio/tensor_npu');

/// Whether the app host provides the Android dispatch channel.
bool get hasAndroidTensorNpuHost =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Reads eligibility for the process-installed Android dispatch kit.
Future<StudioTensorNpu> probeStudioTensorNpu() async {
  if (!hasAndroidTensorNpuHost) return const StudioTensorNpu.unavailable();
  try {
    final response = await _channel.invokeMapMethod<String, String>('probe');
    final directory = response?['dispatchDirectory'];
    if (directory != null && directory.isNotEmpty) {
      return StudioTensorNpu.available(directory);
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
