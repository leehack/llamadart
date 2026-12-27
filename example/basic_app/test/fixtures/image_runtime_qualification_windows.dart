import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
// ignore: implementation_imports
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_calls.dart';
// ignore: implementation_imports
import 'package:llamadart/src/backends/stable_diffusion/stable_diffusion_runtime_io.dart';
import 'package:test/test.dart';

/// How to start the exit probe [name] as its own process.
///
/// `dart run` replaces the app's DLLs, which Windows refuses while the calling
/// test has them loaded, so there the probe is built with its own copies.
Future<({String executable, List<String> arguments})> imageExitProbe(
  String name,
) async {
  final source = 'test/fixtures/$name.dart';
  if (!Platform.isWindows) {
    return (
      executable: Platform.resolvedExecutable,
      arguments: ['run', source],
    );
  }
  // The Dart AOT compiler cannot read a non-ASCII path, which TEMP may be.
  final work = await Directory('build').absolute.create(recursive: true);
  final output = await work.createTemp('image-exit-probe-');
  addTearDown(() => output.delete(recursive: true));
  final build = await Process.run(
    Platform.resolvedExecutable,
    ['build', 'cli', '--target', source, '--output', output.path],
    environment: {'TEMP': work.path, 'TMP': work.path},
  );
  if (build.exitCode != 0) {
    fail('Could not build $name: ${build.stdout}${build.stderr}');
  }
  return (
    executable: '${output.path}\\bundle\\bin\\$name.exe',
    arguments: const <String>[],
  );
}

String loadedWindowsImageRuntime() {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final moduleForAddress = kernel
      .lookupFunction<
        Int32 Function(Uint32, Pointer<Void>, Pointer<Pointer<Void>>),
        int Function(int, Pointer<Void>, Pointer<Pointer<Void>>)
      >('GetModuleHandleExW');
  final modulePath = kernel
      .lookupFunction<
        Uint32 Function(Pointer<Void>, Pointer<Utf16>, Uint32),
        int Function(Pointer<Void>, Pointer<Utf16>, int)
      >('GetModuleFileNameW');
  return using((arena) {
    final module = arena<Pointer<Void>>();
    final symbol = StableDiffusionCalls.symbolAddress(
      'sd_dart_generate_image_v2',
    );
    if (moduleForAddress(6, symbol.cast(), module) == 0) {
      throw StateError('Could not find the stable_diffusion DLL handle.');
    }
    final path = arena<Uint16>(32768).cast<Utf16>();
    final length = modulePath(module.value, path, 32768);
    if (length == 0 || length == 32768) {
      throw StateError('Could not identify the loaded stable_diffusion DLL.');
    }
    return path.toDartString(length: length);
  });
}

Future<String> loadedWindowsImageRuntimeSha256() async {
  final hash =
      (await sha256.bind(File(loadedWindowsImageRuntime()).openRead()).single)
          .toString();
  final expected =
      Platform.environment['LLAMADART_WINDOWS_QUALIFICATION_EXPECTED_DLL'];
  if (expected != null && expected != hash) {
    throw StateError(
      'Loaded stable_diffusion DLL SHA-256 $hash differs from $expected.',
    );
  }
  return hash;
}

String qualificationWindowsDevice(String backend) {
  final runtime = probeStableDiffusionRuntime();
  runtime.throwIfUnavailable();
  final selected = runtime.devices.singleWhere(
    (item) => item.name.toLowerCase() == backend.toLowerCase(),
  );
  return selected.description;
}
