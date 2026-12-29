import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart_chat_example/services/cuda_runtime_platform_io.dart';
import 'package:path/path.dart' as path;

void main() {
  late Directory fixture;
  late Directory runner;
  late Directory override;

  setUp(() {
    fixture = Directory.systemTemp.createTempSync('chat_cuda_platform_');
    runner = Directory(path.join(fixture.path, 'runner'))..createSync();
    override = Directory(path.join(fixture.path, 'override'))..createSync();
  });
  tearDown(() => fixture.deleteSync(recursive: true));

  bool? detect([Map<String, String> environment = const {}]) =>
      detectWindowsBundledCuda(
        executablePath: path.join(runner.path, 'chat.exe'),
        workingDirectory: fixture.path,
        environment: environment,
      );

  test('finds exact and suffixed CUDA module names in the packaged bundle', () {
    _createModules(runner, [
      'llama.dll',
      'ggml-cpu.dll',
      'ggml-cuda-windows-x64.dll',
    ]);
    expect(detect(), isTrue);
    File(path.join(runner.path, 'ggml-cuda-windows-x64.dll')).deleteSync();
    _createModules(runner, ['ggml-cuda.dll']);
    expect(detect(), isTrue);
  });

  test('uses both loader overrides in loader order', () {
    _createModules(runner, ['llama.dll', 'ggml-cpu.dll']);
    expect(detect(), isFalse);
    _createModules(override, [
      'llama.dll',
      'ggml-cpu.dll',
      'ggml-cuda-windows-x64.dll',
    ]);
    expect(detect({'LLAMADART_NATIVE_LIB_DIR': override.path}), isTrue);
    expect(detect({'LLAMADART_BACKEND_MODULE_DIR': override.path}), isTrue);
    expect(
      detect({
        'LLAMADART_NATIVE_LIB_DIR': runner.path,
        'LLAMADART_BACKEND_MODULE_DIR': override.path,
      }),
      isFalse,
    );
  });

  test('an incomplete layout cannot rule out a bundled module', () {
    _createModules(runner, ['llama.dll']);
    expect(detect(), isNull);
  });
}

void _createModules(Directory directory, List<String> names) {
  for (final name in names) {
    File(path.join(directory.path, name)).createSync();
  }
}
