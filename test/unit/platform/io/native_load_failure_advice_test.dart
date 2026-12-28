@TestOn('vm')
library;

import 'package:llamadart/src/platform/io/native_load_failure_advice.dart';
import 'package:test/test.dart';

void main() {
  ({String problem, String fix})? advice(String code, {String? dependency}) =>
      nativeLoadFailureAdvice(
        code: code,
        operatingSystem: 'linux',
        architecture: 'x64',
        runtime: 'llama_cpp',
        expectedReleaseTag: 'v0.0.0',
        dependency: dependency,
      );

  test('names an admitted dependency and no other', () {
    expect(
      advice('DEPENDENCY_UNAVAILABLE', dependency: 'libgomp.so.1')!.problem,
      contains('libgomp.so.1'),
    );
    expect(
      advice('DEPENDENCY_UNAVAILABLE', dependency: 'libsecret.so')!.problem,
      isNot(contains('libsecret')),
    );
  });

  test('has no advice for a code only the doctor probe reports', () {
    expect(advice('CHILD_FAILED'), isNull);
    expect(advice('PROBE_TIMEOUT'), isNull);
  });

  test('words every code for each platform', () {
    for (final (code, os, runtime, dependency, problem, fix) in [
      (
        'ARTIFACT_MISSING',
        'linux',
        'llama_cpp',
        null,
        'A declared shared library for Linux is missing.',
        'Rebuild the app to restore its bundled native libraries.',
      ),
      (
        'BINARY_INCOMPATIBLE',
        'macos',
        'llama_cpp',
        null,
        'The shared library is incompatible with this macOS Dart process (x64).',
        'Use libraries for the Dart process architecture and check whether Rosetta is running an x64 SDK.',
      ),
      (
        'BINARY_INCOMPATIBLE',
        'windows',
        'llama_cpp',
        null,
        'The DLL is incompatible with this Windows Dart process (x64).',
        'Rebuild the app for x64 and check that custom libraries target Windows.',
      ),
      (
        'DEPENDENCY_UNAVAILABLE',
        'windows',
        'llama_cpp',
        null,
        'The Windows loader could not find or load a required dependency.',
        'Restore the bundled DLLs and check that their required Windows runtimes are installed.',
      ),
      (
        'DEPENDENCY_UNAVAILABLE',
        'linux',
        'llama_cpp',
        'libggml.so',
        'The Linux loader could not load the required libggml.so dependency.',
        'Restore the bundled libraries and install their documented Linux dependencies.',
      ),
      (
        'LOADER_FAILED',
        'linux',
        'llama_cpp',
        null,
        'The Linux loader returned an unrecognised error.',
        'Check the full loader message from your app locally because it may contain private paths.',
      ),
      (
        'VCRUNTIME_MISSING',
        'windows',
        'llama_cpp',
        null,
        'A Microsoft Visual C++ runtime DLL could not load.',
        'Restore the bundled VC++ DLLs or install the current Microsoft Visual C++ v14 Redistributable for x64.',
      ),
      (
        'VCRUNTIME_MISSING',
        'windows',
        'llama_cpp',
        'vcomp140.dll',
        'The Microsoft Visual C++ runtime DLL vcomp140.dll could not load.',
        'Restore the bundled VC++ DLLs or install the current Microsoft Visual C++ v14 Redistributable for x64.',
      ),
      (
        'VULKAN_LOADER_MISSING',
        'windows',
        'litert_lm',
        null,
        'The Vulkan loader could not be loaded.',
        'Install a Vulkan-capable Windows GPU driver if this build uses Vulkan.',
      ),
      (
        'VULKAN_LOADER_MISSING',
        'windows',
        'llama_cpp',
        'vulkan-1.dll',
        'The Vulkan loader (vulkan-1.dll) could not be loaded.',
        'If this build uses Vulkan, install a Vulkan-capable Windows GPU driver or set llamadart_native_backends to [cpu] and rebuild.',
      ),
      (
        'CUDA_RUNTIME_MISSING',
        'linux',
        'llama_cpp',
        null,
        'A CUDA runtime library is missing on Linux.',
        'Install the NVIDIA driver and matching CUDA runtime for Linux or remove cuda from llamadart_native_backends and rebuild.',
      ),
      (
        'CUDA_RUNTIME_MISSING',
        'linux',
        'litert_lm',
        'libcudart.so.12',
        'A CUDA runtime library (libcudart.so.12) is missing on Linux.',
        'Install the NVIDIA driver and matching CUDA runtime for Linux.',
      ),
      (
        'GLIBC_VERSION_MISMATCH',
        'linux',
        'llama_cpp',
        null,
        'The Linux C/C++ libraries lack a version required by this build.',
        'Use a Linux distribution that provides the required library version or rebuild the runtime on the target distribution.',
      ),
      (
        'MACOS_CODESIGN_OR_QUARANTINE',
        'macos',
        'llama_cpp',
        null,
        'macOS blocked the shared library under its code-signing or security policy.',
        'Verify the bundle came from a trusted source and sign it with the identity required by your app.',
      ),
      (
        'PATH_BLOCKED_OR_PERMISSION_DENIED',
        'windows',
        'llama_cpp',
        null,
        'Windows blocked the loader from opening or mapping the DLL.',
        'Check file permissions and Windows execution policy for the bundled DLL.',
      ),
      (
        'PATH_BLOCKED_OR_PERMISSION_DENIED',
        'linux',
        'llama_cpp',
        null,
        'Linux blocked the loader from opening or mapping the shared library.',
        'Check file permissions and mount options for the bundled shared library.',
      ),
      (
        'SYMBOL_MISSING',
        'linux',
        'llama_cpp',
        null,
        'The library loaded, but a function required by llamadart is missing on Linux.',
        'Rebuild with the bundled runtime (v0.0.0 expected) and check any native overrides.',
      ),
    ]) {
      expect(
        nativeLoadFailureAdvice(
          code: code,
          operatingSystem: os,
          architecture: 'x64',
          runtime: runtime,
          expectedReleaseTag: 'v0.0.0',
          dependency: dependency,
        ),
        (problem: problem, fix: fix),
        reason: '$code on $os',
      );
    }
  });

  test('words an OS error, a library version and a missing OpenMP DLL', () {
    String problem(
      String code, {
      String os = 'linux',
      Object? osError,
      Object? version,
      bool missingVcomp = false,
    }) => nativeLoadFailureAdvice(
      code: code,
      operatingSystem: os,
      architecture: 'x64',
      runtime: 'llama_cpp',
      expectedReleaseTag: 'v0.0.0',
      osError: osError,
      version: version,
      missingVcomp: missingVcomp,
    )!.problem;

    expect(
      problem('LOADER_FAILED', os: 'windows', osError: 87),
      'The Windows loader returned an unrecognised error (OS error 87).',
    );
    expect(
      problem('GLIBC_VERSION_MISMATCH', version: 'GLIBCXX_3.4.32'),
      'The Linux C/C++ libraries do not provide GLIBCXX_3.4.32.',
    );
    expect(
      problem('ARTIFACT_MISSING', os: 'windows', missingVcomp: true),
      'The bundled vcomp140.dll declared for this build is missing.',
    );
  });
}
