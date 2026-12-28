import 'native_diagnostics_loader_errors.dart';

/// Cause and fix for a native library load failure [code], or `null` for a code
/// only the doctor's own probe reports.
({String problem, String fix})? nativeLoadFailureAdvice({
  required Object? code,
  required String operatingSystem,
  required String architecture,
  required Object? runtime,
  required String expectedReleaseTag,
  Object? dependency,
  Object? version,
  Object? osError,
  bool missingVcomp = false,
}) {
  final windows = operatingSystem == 'windows';
  final macos = operatingSystem == 'macos';
  final platform = windows
      ? 'Windows'
      : macos
      ? 'macOS'
      : 'Linux';
  final library = windows ? 'DLL' : 'shared library';
  final namedDependency =
      isNativeDiagnosticDependency(dependency) && dependency != 'other'
      ? dependency
      : null;
  final backendKey = switch (runtime) {
    'stable_diffusion' => 'llamadart_stable_diffusion_backends',
    'llama_cpp' => 'llamadart_native_backends',
    _ => null,
  };
  final cpuBuildHint = backendKey == null
      ? ''
      : '${windows ? '' : ','} or set $backendKey to [cpu] and rebuild';
  final cudaBuildHint = runtime == 'llama_cpp'
      ? ' or remove cuda from llamadart_native_backends and rebuild'
      : '';
  return switch (code) {
    'ARTIFACT_MISSING' => (
      problem: missingVcomp
          ? 'The bundled vcomp140.dll declared for this build is missing.'
          : 'A declared $library for $platform is missing.',
      fix: 'Rebuild the app to restore its bundled native libraries.',
    ),
    'BINARY_INCOMPATIBLE' => (
      problem:
          'The $library is incompatible with this $platform Dart process ($architecture).',
      fix: macos
          ? 'Use libraries for the Dart process architecture and check whether Rosetta is running an x64 SDK.'
          : 'Rebuild the app for $architecture and check that custom libraries target $platform.',
    ),
    'DEPENDENCY_UNAVAILABLE' => (
      problem: namedDependency == null
          ? 'The $platform loader could not find or load a required dependency.'
          : 'The $platform loader could not load the required $namedDependency dependency.',
      fix: windows
          ? 'Restore the bundled DLLs and check that their required Windows runtimes are installed.'
          : namedDependency == 'libgomp.so.1' && !macos
          ? nativeDiagnosticLibgompHint
          : 'Restore the bundled libraries and install their documented $platform dependencies.',
    ),
    'LOADER_FAILED' => (
      problem: osError is int && osError >= 1 && osError <= 65535
          ? 'The $platform loader returned an unrecognised error (OS error $osError).'
          : 'The $platform loader returned an unrecognised error.',
      fix:
          'Check the full loader message from your app locally because it may contain private paths.',
    ),
    'VCRUNTIME_MISSING' => (
      problem: namedDependency == null
          ? 'A Microsoft Visual C++ runtime DLL could not load.'
          : 'The Microsoft Visual C++ runtime DLL $namedDependency could not load.',
      fix:
          'Restore the bundled VC++ DLLs or install the current Microsoft Visual C++ v14 Redistributable for $architecture.',
    ),
    'VULKAN_LOADER_MISSING' => (
      problem:
          'The Vulkan loader${namedDependency == null ? '' : ' ($namedDependency)'} could not be ${windows ? 'loaded' : 'found'}.',
      fix: windows
          ? (backendKey == null
                ? 'Install a Vulkan-capable Windows GPU driver if this build uses Vulkan.'
                : 'If this build uses Vulkan, install a Vulkan-capable Windows GPU driver$cpuBuildHint.')
          : 'Install a Vulkan GPU driver or the libvulkan1 package on Debian or Ubuntu$cpuBuildHint.',
    ),
    'CUDA_RUNTIME_MISSING' => (
      problem: namedDependency == null
          ? 'A CUDA runtime library is missing on $platform.'
          : 'A CUDA runtime library ($namedDependency) is missing on $platform.',
      fix:
          'Install the NVIDIA driver and matching CUDA runtime for $platform$cudaBuildHint.',
    ),
    'GLIBC_VERSION_MISMATCH' => (
      problem: isNativeDiagnosticVersionToken(version)
          ? 'The Linux C/C++ libraries do not provide $version.'
          : 'The Linux C/C++ libraries lack a version required by this build.',
      fix:
          'Use a Linux distribution that provides the required library version or rebuild the runtime on the target distribution.',
    ),
    'MACOS_CODESIGN_OR_QUARANTINE' => (
      problem:
          'macOS blocked the shared library under its code-signing or security policy.',
      fix:
          'Verify the bundle came from a trusted source and sign it with the identity required by your app.',
    ),
    'PATH_BLOCKED_OR_PERMISSION_DENIED' => (
      problem:
          '$platform blocked the loader from opening or mapping the $library.',
      fix: windows
          ? 'Check file permissions and Windows execution policy for the bundled DLL.'
          : 'Check file permissions and mount options for the bundled shared library.',
    ),
    'SYMBOL_MISSING' => (
      problem:
          'The library loaded, but a function required by llamadart is missing on $platform.',
      fix:
          'Rebuild with the bundled runtime ($expectedReleaseTag expected) and check any native overrides.',
    ),
    _ => null,
  };
}
