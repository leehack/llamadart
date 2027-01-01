@TestOn('vm')
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:llamadart/src/backends/llama_cpp/bindings.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

const _admitted =
    'llamadart-native-build/1;llama.cpp=f1abd29bce8675f9c57a8d970e8a520b37f87b2a;';

const _refused =
    'llamadart-native-build/1;llama.cpp=7b923e60af99239b876f33c192b736623ab573cf;';

void main() {
  late Directory temp;
  final kernels = <String, ({String snapshot, String library})>{};

  Future<ProcessResult> run(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
  }) => Process.run(executable, arguments, environment: environment);

  Future<void> check(
    List<String> modes,
    String expected,
    String variant,
    String? identity,
  ) async {
    final kernel = kernels[variant]!;
    final result = await run(
      Platform.resolvedExecutable,
      [kernel.snapshot, expected, kernel.library, ...modes],
      environment: {'FIXTURE_IDENTITY': ?identity},
    );
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  }

  setUpAll(() async {
    temp = Directory.systemTemp.createTempSync('runtime-admission-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final sdk = path.dirname(path.dirname(Platform.resolvedExecutable));
    for (final variant in ['identity', 'noexport']) {
      final library = path.join(
        temp.path,
        '$variant.${Platform.isWindows
            ? 'dll'
            : Platform.isMacOS
            ? 'dylib'
            : 'so'}',
      );
      final compile = await run(Platform.isWindows ? 'clang' : 'cc', [
        if (Platform.isWindows) '-fuse-ld=lld',
        Platform.isMacOS ? '-dynamiclib' : '-shared',
        if (!Platform.isWindows) '-fPIC',
        '-DCONTEXT_PARAMS_SIZE=${sizeOf<llama_context_params>()}',
        '-DMODEL_PARAMS_SIZE=${sizeOf<llama_model_params>()}',
        '-DSAMPLER_CHAIN_PARAMS_SIZE=${sizeOf<llama_sampler_chain_params>()}',
        '-DMTMD_CONTEXT_PARAMS_SIZE=${sizeOf<mtmd_context_params>()}',
        '-DMTMD_HELPER_INIT_OPT_SIZE=${sizeOf<mtmd_helper_init_opt>()}',
        if (variant == 'noexport') '-DOMIT_IDENTITY',
        'test/fixtures/runtime_admission_runtime.c',
        '-o',
        library,
      ]);
      expect(compile.exitCode, 0, reason: '${compile.stderr}');
      final assets = File(path.join(temp.path, '$variant-assets.json'))
        ..writeAsStringSync(
          jsonEncode({
            'format-version': [1, 0, 0],
            'native-assets': {
              Abi.current().toString(): {
                'package:llamadart/llamadart': ['absolute', library],
                'package:llamadart/llamadart_wrapper': ['absolute', library],
              },
            },
          }),
        );
      final snapshot = path.join(temp.path, '$variant.dill');
      final kernel = await run(
        path.join(
          sdk,
          'bin',
          Platform.isWindows ? 'dartaotruntime.exe' : 'dartaotruntime',
        ),
        [
          path.join(sdk, 'bin', 'snapshots', 'gen_kernel_aot.dart.snapshot'),
          '--platform',
          path.join(sdk, 'lib', '_internal', 'vm_platform_strong.dill'),
          '--packages',
          path.absolute('.dart_tool/package_config.json'),
          '--native-assets',
          assets.path,
          '--output',
          snapshot,
          'test/fixtures/runtime_admission_checks.dart',
        ],
      );
      expect(kernel.exitCode, 0, reason: '${kernel.stdout}\n${kernel.stderr}');
      kernels[variant] = (snapshot: snapshot, library: library);
    }
  });

  const modes = ['load', 'direct', 'windows', 'dynamic', 'mtmd-default'];

  test('the v1.2.0-8 identity makes no by-value calls', () {
    return check([...modes, 'mtmd'], 'refused', 'identity', _refused);
  });

  test('an identity export reporting null makes no by-value calls', () {
    return check(modes, 'refused', 'identity', null);
  });

  test('a missing identity export makes no by-value calls', () {
    return check(modes, 'refused', 'noexport', null);
  });

  test('the admitted identity proceeds', () {
    return check([...modes, 'mtmd'], 'admitted', 'identity', _admitted);
  });
}
