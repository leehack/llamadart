import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:llamadart/llamadart.dart';
import 'package:llamadart_studio_core/llamadart_studio_core.dart';

const _channel = MethodChannel('llamadart_studio/tensor_npu');
const _unverified =
    'Studio could not verify the installed NPU dispatch library.';
const _hexagonAssetsUnverified = 'Studio could not prepare Hexagon DSP assets.';
const _hexagonUnverified = 'Studio could not verify the Hexagon NPU runtime.';

/// Whether the app host provides the Android dispatch channel.
bool get hasAndroidNpuHost =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

LiteRtLmNpuVendor? _vendor(String? name) => switch (name) {
  'googleTensor' => LiteRtLmNpuVendor.googleTensor,
  'mediaTek' => LiteRtLmNpuVendor.mediaTek,
  _ => null,
};

/// Reads eligibility for the installed LiteRT-LM and Hexagon NPU runtimes.
Future<StudioAndroidNpu> probeStudioAndroidNpu({
  Future<LiteRtLmNpuDispatchReport> Function({String? dispatchLibDir})?
  probeDispatch,
  Future<LlamaCppHexagonReport> Function({
    String? hexagonAssetsDir,
    String? manifestPath,
  })?
  probeHexagon,
  bool? isAndroidHost,
}) async {
  if (!(isAndroidHost ?? hasAndroidNpuHost)) {
    return const StudioAndroidNpu.unavailable();
  }
  final hexagon = await _probeHexagon(probeHexagon ?? probeLlamaCppHexagon);
  try {
    final response = await _channel.invokeMapMethod<String, String>('probe');
    final noticeVendor = _vendor(response?['noticeVendor']);
    StudioAndroidNpu unavailable(String reason) =>
        StudioAndroidNpu.unavailable(reason, noticeVendor, hexagon);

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
      hexagon: hexagon,
    );
  } on PlatformException {
    return StudioAndroidNpu.unavailable(_unverified, null, hexagon);
  } on MissingPluginException {
    return StudioAndroidNpu.unavailable(_unverified, null, hexagon);
  }
}

Future<StudioHexagonNpu> _probeHexagon(
  Future<LlamaCppHexagonReport> Function({String? hexagonAssetsDir}) probe,
) async {
  final Map<String, String>? response;
  try {
    response = await _channel.invokeMapMethod<String, String>(
      'prepareHexagonAssets',
    );
  } on PlatformException {
    return const StudioHexagonNpu.unavailable(_hexagonAssetsUnverified);
  } on MissingPluginException {
    return const StudioHexagonNpu.unavailable(_hexagonAssetsUnverified);
  }
  final directory = response?['assetsDir'];
  final hasNotices = response?['hasNotices'] == 'true';
  if (directory == null || directory.trim().isEmpty) {
    return StudioHexagonNpu.unavailable(
      response?['reason'] ?? _hexagonAssetsUnverified,
      hasNotices,
    );
  }
  final LlamaCppHexagonReport report;
  try {
    report = await probe(hexagonAssetsDir: directory);
  } catch (_) {
    return StudioHexagonNpu.unavailable(_hexagonUnverified, hasNotices);
  }
  if (!report.isAvailable) {
    return StudioHexagonNpu.unavailable(
      report.unsupportedReason ?? _hexagonUnverified,
      hasNotices,
    );
  }
  return StudioHexagonNpu.available(
    directory,
    deviceName: report.deviceName,
    hasNotices: hasNotices,
  );
}

/// Reads the original attribution documents from the vendor's installed kit.
Future<List<String>> readAndroidNpuNotices(LiteRtLmNpuVendor vendor) =>
    _readAndroidNotices(vendor.name);

/// Reads the notices included in the packaged Hexagon sidecar.
Future<List<String>> readAndroidHexagonNotices() =>
    _readAndroidNotices('hexagon');

Future<List<String>> _readAndroidNotices(String kit) async {
  try {
    return await _channel.invokeListMethod<String>('readNotices', kit) ??
        const [];
  } on PlatformException {
    return const [];
  } on MissingPluginException {
    return const [];
  }
}
