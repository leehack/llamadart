import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:llamadart/llamadart.dart';
// ignore: implementation_imports
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_calls.dart';
// ignore: implementation_imports
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import 'package:test/test.dart';

import 'image_ip_adapter_comparison.dart';
import 'image_runtime_qualification_windows.dart';

const qualifiedMetalRecipeRuntimes = {
  'v0.5.0-7': (
    library: '4350a653e6677a0f0a077aa817a2f9624b4bab0e853ff05df99a662aaea341dc',
    payload: '4b26d88984e970a24ba03d3a2e1f340aa9a9172dde6ed2533b65997e01488270',
    payloadEnd: 76564800,
  ),
  'v0.5.0-8': (
    library: '5fee338f6e9ff2c0fbbe0de560f399d570732fb337e1cdc2faeb2aa2b05d038c',
    payload: '28cea34ae012bb3eb192f88d24ce40fa822d7478e02cfb9eddb1cf919a607640',
    payloadEnd: 76564800,
  ),
  'v0.5.0-9': (
    library: 'ecaa90adc59a8265e32cda1293335e373f71c6587782d4d80dee265b608e431b',
    payload: 'f5780733f9ede4a7410773b27419ae7233acc8ca451972797510cbda18219a04',
    payloadEnd: 76597600,
  ),
};

const qualifiedVulkanRecipeRuntimes = {
  'v0.5.0-8': (
    linux: '8eaf7328cde833239277ae26bade87835b82ed0699548200a4982334b0e1bc6e',
    windows: '21b5b29966dba64bbd1b02881ab7447ad879cf131637e8db9d1f142a866a8b0b',
  ),
  // Carries forward the v0.5.0-8 Vulkan measurements after the Metal reruns.
  'v0.5.0-9': (
    linux: 'bf0132a0f955f559d87c7c7315ddf7598802de41772aef2f58cc2bd7d396457f',
    windows: 'a00ca317e107491cd58abc82fa56ac388f5e52aad9ca5668d9914532c9610730',
  ),
};

final class _DlInfo extends Struct {
  external Pointer<Utf8> filename;
  external Pointer<Void> base;
  external Pointer<Utf8> symbol;
  external Pointer<Void> address;
}

String _loadedRuntime() {
  if (Platform.isWindows) return loadedWindowsImageRuntime();
  final dladdr = DynamicLibrary.process()
      .lookupFunction<
        Int32 Function(Pointer<Void>, Pointer<_DlInfo>),
        int Function(Pointer<Void>, Pointer<_DlInfo>)
      >('dladdr');
  return using((arena) {
    final info = arena<_DlInfo>();
    final symbol = StableDiffusionCalls.symbolAddress(
      'sd_dart_generate_image_v2',
    );
    if (dladdr(symbol.cast(), info) == 0 || info.ref.filename == nullptr) {
      throw StateError('Cannot identify the loaded stable_diffusion library.');
    }
    return info.ref.filename.toDartString();
  });
}

Future<String> fileSha256(String path, [int start = 0, int? end]) async =>
    (await sha256.bind(File(path).openRead(start, end)).single).toString();

Future<String> verifyImageRecipeRuntime({
  required bool vulkan,
  String? bundle,
}) async {
  final path = _loadedRuntime();
  if (vulkan) {
    final hash = await fileSha256(path);
    expect(
      qualifiedVulkanRecipeRuntimes.values.map(
        (runtime) => Platform.isWindows ? runtime.windows : runtime.linux,
      ),
      contains(hash),
      reason: 'Use a qualified Vulkan library.',
    );
    return hash;
  }

  // Dart rewrites the install name and signs the staged dylib. The pinned
  // Mach-O sections and link data lie between the load commands and signature.
  final originalHash = bundle == null
      ? null
      : await fileSha256('$bundle/lib/libstable-diffusion.dylib');
  final payloads = <int, String>{};
  for (final runtime in qualifiedMetalRecipeRuntimes.values) {
    if (originalHash != null && originalHash != runtime.library) continue;
    final end = runtime.payloadEnd;
    final payload = payloads[end] ??= await fileSha256(path, 4096, end);
    if (payload == runtime.payload) return fileSha256(path);
  }
  fail('Use a qualified Metal library and a matching reference bundle.');
}

final _vulkanAllocationFailure = RegExp(
  r'\b(?:ErrorOutOfDeviceMemory|VK_ERROR_OUT_OF_DEVICE_MEMORY)\b',
);

String? vulkanRecipeOomEvidence(Object? error, List<String> nativeMessages) {
  if (nativeMessages.any(stableDiffusionDeviceLostInError)) return null;
  if (error is! LlamaImageOutOfMemoryException &&
      error.runtimeType != LlamaInferenceException) {
    return null;
  }
  // SD_STATUS_OUT_OF_MEMORY can describe a host allocation failure.
  return _vulkanAllocationFailure
      .firstMatch(nativeMessages.join('\n'))
      ?.group(0);
}

Future<Uint8List> readRecipeRgb(
  Directory directory,
  String name,
  int side,
) async {
  final pixels = await File('${directory.path}/$name.rgb').readAsBytes();
  expect(pixels, hasLength(side * side * 3), reason: '$name RGB dimensions');
  return pixels;
}

double _rgbMae(Uint8List a, Uint8List b) {
  expect(a.length, b.length);
  var sum = 0;
  for (var i = 0; i < a.length; i++) {
    sum += (a[i] - b[i]).abs();
  }
  return sum / a.length;
}

({double mae, double worstTileMae}) expectVulkanRecipeParity({
  required Uint8List actual,
  required Uint8List oracle,
  required int side,
  required String label,
  List<Uint8List> unedited = const [],
}) {
  expect(actual, hasLength(side * side * 3), reason: label);
  expect(oracle, hasLength(actual.length), reason: label);
  expect(hasSpatialRgbVariation(actual), isTrue, reason: label);
  expect(hasSpatialRgbVariation(oracle), isTrue, reason: '$label C oracle');

  final mae = _rgbMae(actual, oracle);
  var limit = 12.0;
  for (final image in unedited) {
    limit = math.min(limit, _rgbMae(image, oracle) / 2);
  }
  expect(mae, lessThan(limit), reason: '$label RGB MAE against direct C');

  const tile = 32;
  var worstTileMae = 0.0;
  for (var y = 0; y < side; y += tile) {
    for (var x = 0; x < side; x += tile) {
      var sum = 0;
      final endY = math.min(y + tile, side);
      final endX = math.min(x + tile, side);
      for (var row = y; row < endY; row++) {
        for (var i = (row * side + x) * 3; i < (row * side + endX) * 3; i++) {
          sum += (actual[i] - oracle[i]).abs();
        }
      }
      worstTileMae = math.max(
        worstTileMae,
        sum / ((endX - x) * (endY - y) * 3),
      );
    }
  }
  // Image-wide MAE hides local damage. Metal ERNIE flash-off measured 32.49
  // in its worst tile, with 1.91 overall. Recheck the margin on Vulkan.
  expect(worstTileMae, lessThan(48), reason: '$label worst 32×32 tile RGB MAE');
  return (mae: mae, worstTileMae: worstTileMae);
}
