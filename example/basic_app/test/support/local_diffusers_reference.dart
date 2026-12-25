import 'dart:io';

import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_io.dart';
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
  List<String> arguments,
) => Process.run(
  executable,
  arguments,
  environment: Platform.isWindows
      ? {'PATH': '$runtime\\lib;${Platform.environment['PATH'] ?? ''}'}
      : null,
);
