import 'dart:io';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_memory.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_io.dart';
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_status.dart';
import 'package:llamadart/src/core/image/image_model_metal_preflight.dart';
import 'package:llamadart/src/core/image/local_diffusers_model.dart';
import 'package:llamadart/src/platform/io/local_diffusers_io.dart';
import 'package:test/test.dart';

String get localDiffusersGpu => Platform.isMacOS ? 'metal' : 'vulkan';

void expectLocalDiffusersHost() {
  expect(
    stableDiffusionHostTarget(),
    isIn(['macos-arm64', 'linux-x64', 'windows-x64']),
  );
}

Object localDiffusersDeviceName(String backend) => switch (backend) {
  'cpu' => 'CPU',
  'metal' => startsWith('MTL'),
  'vulkan' => startsWith('Vulkan'),
  _ => throw ArgumentError.value(backend, 'backend'),
};

Future<String> compileLocalDiffusersReference(
  String runtime,
  String output,
) async {
  final executable = Platform.isWindows ? '$output.exe' : output;
  final result = await Process.run('clang', [
    '-I$runtime/include',
    'test/fixtures/local_diffusers_reference.c',
    if (Platform.isWindows) ...[
      '$runtime/lib/stable-diffusion.lib',
      '-lshell32',
    ] else ...[
      '-L$runtime/lib',
      '-lstable-diffusion',
      '-Wl,-rpath,$runtime/lib',
    ],
    '-o',
    executable,
  ]);
  expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
  return executable;
}

Future<ProcessResult> runLocalDiffusersReference(
  String executable,
  String runtime,
  List<String> arguments, {
  bool directVae = false,
}) async {
  final expected = Platform.environment['LLAMADART_DIFFUSERS_VULKAN_DEVICE'];
  if (!Platform.isMacOS && arguments[1] == 'gpu' && expected != null) {
    final status = probeStableDiffusionRuntime()..throwIfUnavailable();
    final device = status.devices.firstWhere(
      (device) => isStableDiffusionGpuDeviceName(device.name),
      orElse: () => throw StateError('The image runtime reported no GPU.'),
    );
    expect(device.name, startsWith('Vulkan'));
    expect(
      device.description,
      matches(RegExp(r'\b' + RegExp.escape(expected) + r'\b')),
    );
    print('Diffusers reference device: ${device.name} (${device.description})');
    arguments = [arguments.first, device.name, ...arguments.skip(2)];
  }
  return Process.run(
    executable,
    arguments,
    environment: {
      'LLAMADART_DIFFUSERS_REFERENCE_DIRECT_VAE': directVae ? '1' : '0',
      if (Platform.isWindows)
        'PATH': '$runtime\\lib;${Platform.environment['PATH'] ?? ''}',
    },
  );
}

String localDiffusersReferenceLog(ProcessResult result) {
  var log = '${result.stdout}${result.stderr}';
  final env = Platform.environment;
  for (final key in ['HOME', 'USERPROFILE']) {
    final home = env[key];
    if (home == null || home.length < 4) continue;
    for (final path in {home, home.replaceAll(r'\', '/')}) {
      log = log.replaceAll(
        RegExp(RegExp.escape(path), caseSensitive: !Platform.isWindows),
        '<home>',
      );
    }
  }
  for (final key in [
    'USER',
    'LOGNAME',
    'USERNAME',
    'GCE_PROJECT',
    'GOOGLE_CLOUD_PROJECT',
    'GCLOUD_PROJECT',
  ]) {
    final value = env[key];
    if (value == null || value.isEmpty) continue;
    log = log.replaceAll(
      RegExp(
        r'\b' + RegExp.escape(value) + r'\b',
        caseSensitive: !Platform.isWindows,
      ),
      '<redacted>',
    );
  }
  return log.replaceAll(
    RegExp(r'\bprojects/[A-Za-z0-9_-]+'),
    'projects/<redacted>',
  );
}

int localDiffusersNativeWeightBytes(String log) {
  final weights = RegExp(
    r'(?:Diffusion model|Conditioner model|VAE) weights: ([0-9.]+) MiB',
  ).allMatches(log);
  expect(
    weights,
    hasLength(3),
    reason: 'The direct-C log must report each loaded component.',
  );
  return weights.fold<int>(
    0,
    (total, match) => total + (double.parse(match[1]!) * (1 << 20)).round(),
  );
}

Future<Map<String, num>> localDiffusersWeightEvidence(
  LocalDiffusersModel model,
  String nativeLog, {
  required double expectedMarginMiB,
  bool supportsFp16Variant = false,
}) async {
  final resolved = await resolveLocalDiffusersDirectory(
    model,
    options: ModelLoadOptions.defaults,
    supportsSdxl: true,
    supportsFp16Variant: supportsFp16Variant,
  );
  var estimated = resolved.weightBytes;
  for (final MapEntry(key: role, value: file) in resolved.weightFiles.entries) {
    estimated -= await imageModelF32ConvolutionSavedBytes(
      (offset, length) =>
          readStableDiffusionFileRange(file.path, offset, length),
      fileBytes: file.size,
      diffusersRole: role,
    );
  }
  final native = localDiffusersNativeWeightBytes(nativeLog);
  final margin = estimated - native;
  final marginMiB = margin / (1 << 20);
  expect(marginMiB, closeTo(expectedMarginMiB, 1));
  return {
    'estimatedWeightBytes': estimated,
    'nativeWeightBytes': native,
    'weightMarginBytes': margin,
    'weightMarginMiB': marginMiB,
    'expectedWeightMarginMiB': expectedMarginMiB,
  };
}
