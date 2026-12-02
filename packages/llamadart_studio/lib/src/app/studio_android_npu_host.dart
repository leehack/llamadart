import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

const _channel = MethodChannel('llamadart_studio/tensor_npu');
const _unverified =
    'Studio could not verify the installed NPU dispatch library.';

/// Whether the app host provides the Android dispatch channel.
bool get hasAndroidNpuHost =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

LiteRtLmNpuVendor? _vendor(String? name) => switch (name) {
  'googleTensor' => LiteRtLmNpuVendor.googleTensor,
  'mediaTek' => LiteRtLmNpuVendor.mediaTek,
  _ => null,
};

/// Reads eligibility for the process-installed Android dispatch kit.
Future<StudioAndroidNpu> probeStudioAndroidNpu({
  Future<LiteRtLmNpuDispatchReport> Function({String? dispatchLibDir})?
  probeDispatch,
  bool? isAndroidHost,
}) async {
  if (!(isAndroidHost ?? hasAndroidNpuHost)) {
    return const StudioAndroidNpu.unavailable();
  }
  try {
    final response = await _channel.invokeMapMethod<String, String>('probe');
    final noticeVendor = _vendor(response?['noticeVendor']);
    StudioAndroidNpu unavailable(String reason) =>
        StudioAndroidNpu.unavailable(reason, noticeVendor);

    final directory = response?['dispatchDirectory'];
    if (directory == null || directory.isEmpty) {
      return unavailable(response?['reason'] ?? _unverified);
    }
    final vendor = _vendor(response?['vendor']);
    final soc = response?['soc'];
    if (!((vendor == LiteRtLmNpuVendor.googleTensor && soc == 'Tensor G6') ||
        (vendor == LiteRtLmNpuVendor.mediaTek && soc == 'MT6989'))) {
      return unavailable(_unverified);
    }

    final report = await (probeDispatch ?? probeLiteRtLmNpuDispatch)();
    if (!report.isAvailable) {
      return unavailable(report.unsupportedReason ?? _unverified);
    }
    if (report.vendor != vendor || report.dispatchLibDir != directory) {
      return unavailable(
        'Studio and LiteRT-LM found different NPU dispatch libraries.',
      );
    }
    return StudioAndroidNpu.available(
      directory,
      vendor: vendor!,
      noticeVendor: noticeVendor,
    );
  } on PlatformException {
    return const StudioAndroidNpu.unavailable(_unverified);
  } on MissingPluginException {
    return const StudioAndroidNpu.unavailable(_unverified);
  }
}

/// Reads the original attribution documents from the vendor's installed kit.
Future<List<String>> readAndroidNpuNotices(LiteRtLmNpuVendor vendor) async {
  try {
    return await _channel.invokeListMethod<String>(
          'readNotices',
          vendor.name,
        ) ??
        const [];
  } on PlatformException {
    return const [];
  } on MissingPluginException {
    return const [];
  }
}
