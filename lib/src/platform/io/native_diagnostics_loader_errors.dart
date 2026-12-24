import 'package:path/path.dart' as path;

import '../../hook/native_release_pins.dart';

const _systemDependencies = {
  'libvulkan.so',
  'libvulkan.so.1',
  'vulkan-1.dll',
  'libcuda.so',
  'libcuda.so.1',
  'libcudart.so',
  'libcudart.so.12',
  'libcublas.so',
  'libcublas.so.12',
  'libcublaslt.so',
  'libcublaslt.so.12',
  'nvcuda.dll',
  'opencl.dll',
  'libopencl.so',
  'libopencl.so.1',
  'libstdc++.so.6',
  'libgomp.so.1',
  'libc.so.6',
  'libm.so.6',
  'libdl.so.2',
  'libpthread.so.0',
  'libllamadart.dylib',
  'llamadart.dll',
  'llama.dll',
  'ggml.dll',
  'ggml-base.dll',
  'mtmd.dll',
  'libllamadart.so',
  'libllama.so',
  'libggml.so',
  'libggml-base.so',
  'libmtmd.so',
};

final _dependencies = {
  ..._systemDependencies,
  for (final bundle in liteRtLmBundleSpecs)
    ...bundle.requiredLibraries.map((file) => file.toLowerCase()),
  for (final bundle in stableDiffusionBundleSpecs)
    ...bundle.requiredLibraries.map((file) => file.toLowerCase()),
};

final _version = RegExp(
  r'^(?:GLIBCXX|GLIBC|CXXABI)_[0-9]{1,6}(?:\.[0-9]{1,6}){1,2}$',
);

/// Validation shared by the probe and its IPC reader.
bool isNativeDiagnosticVersionToken(Object? value) =>
    value is String && _version.firstMatch(value)?.end == value.length;

/// Accepts only fixed dependency names and the unknown-name sentinel.
bool isNativeDiagnosticDependency(Object? value) =>
    value == 'other' || _dependencies.contains(value);

/// Loader outcomes allowed in a child observation.
const nativeDiagnosticLoaderFailureCodes = {
  'BINARY_INCOMPATIBLE',
  'DEPENDENCY_UNAVAILABLE',
  'LOADER_FAILED',
  'VCRUNTIME_MISSING',
  'VULKAN_LOADER_MISSING',
  'CUDA_RUNTIME_MISSING',
  'GLIBC_VERSION_MISMATCH',
  'MACOS_CODESIGN_OR_QUARANTINE',
  'PATH_BLOCKED_OR_PERMISSION_DENIED',
};

/// Evidence extracted from a loader failure without retaining its message.
typedef NativeLoaderFailure = ({
  String code,
  int? osError,
  String? version,
  String? dependency,
});

final _pathOrQuote = RegExp(
  r'''(?:"[^"\r\n]*"|'[^'\r\n]*'|`[^`\r\n]*`|(?:[A-Za-z]:)?[/\\][^\r\n(),:;]*|@(?:rpath|loader_path|executable_path)[/\\][^\r\n(),:;]*)''',
);

/// Extracts only facts with a bounded wire representation from a load failure.
NativeLoaderFailure classifyNativeLoaderFailure(
  Object error, {
  required String os,
  required String artifact,
  Iterable<String> privateNames = const [],
  List<String> Function(List<String>)? missingWindowsLibraries,
  List<String> windowsDependencies = const [],
}) {
  final raw = error is ArgumentError && error.message is String
      ? error.message as String
      : error.toString();
  NativeLoaderFailure failure(
    String code, {
    int? osError,
    String? version,
    String? dependency,
  }) =>
      (code: code, osError: osError, version: version, dependency: dependency);

  String safeDependency(String value) {
    final basename = path.windows.basename(value).toLowerCase();
    return _dependencies.contains(basename) ? basename : 'other';
  }

  String stripNames(String value) {
    final windows = os == 'windows';
    final dialect = windows ? path.windows : path.posix;
    final names =
        {
            artifact,
            dialect.basename(artifact),
            ...privateNames,
          }.where((value) => value.isNotEmpty).toList()
          ..sort((a, b) => b.length.compareTo(a.length));
    for (final name in names) {
      value = value.replaceAll(
        RegExp(RegExp.escape(name), caseSensitive: !windows),
        ' ',
      );
    }
    return value.replaceAll(_pathOrQuote, ' ');
  }

  String? reasonCode(String reason) {
    if (RegExp(
      r'^(?:(?:mach-o file, but )?incompatible architecture|wrong elf class|invalid elf header|unexpected e_machine|has bad elf magic|not a valid win32 application|cannot execute binary)',
      caseSensitive: false,
    ).hasMatch(reason)) {
      return 'BINARY_INCOMPATIBLE';
    }
    if (os == 'macos' &&
        RegExp(
          r'^(?:code signature .*?(?:invalid|not valid)|library load disallowed by system policy|not valid for use in process)',
          caseSensitive: false,
        ).hasMatch(reason)) {
      return 'MACOS_CODESIGN_OR_QUARANTINE';
    }
    if (RegExp(
      r'^(?:permission denied|operation not permitted|failed to map segment from shared object)',
      caseSensitive: false,
    ).hasMatch(reason)) {
      return 'PATH_BLOCKED_OR_PERMISSION_DENIED';
    }
    return null;
  }

  if (os == 'macos') {
    final tried = raw.indexOf('tried: ');
    if (tried != -1) {
      // Split only at the dyld delimiter. The requested path can contain quotes
      // and parentheses, so match it literally before examining the reason.
      final attempts = raw.substring(tried + 'tried: '.length);
      final recognized = <String>{};
      final attempt = RegExp(
        "(?:^|(?<=\\), ))'${RegExp.escape(artifact)}' \\((.*?)\\)(?=, '|\$)",
        dotAll: true,
      );
      for (final match in attempt.allMatches(attempts)) {
        final code = reasonCode(stripNames(match[1]!).trim());
        if (code != null) recognized.add(code);
      }
      if (recognized.length == 1) return failure(recognized.single);
      if (recognized.length > 1) return failure('LOADER_FAILED');
    }
    final dependency = RegExp(
      r'(?:^|\n)\s*Library not loaded: ([^\r\n]+)',
    ).firstMatch(raw)?[1]?.trim();
    if (dependency != null && raw.contains('\n  Referenced from: ')) {
      return failure(
        'DEPENDENCY_UNAVAILABLE',
        dependency: safeDependency(dependency),
      );
    }
    return failure('LOADER_FAILED');
  }

  // Remove the Dart wrapper before classifying the loader's own reason.
  var detail = raw;
  final wrapper = "Failed to load dynamic library '$artifact': ";
  final wrapperStart = raw.indexOf(wrapper);
  if (wrapperStart != -1) detail = raw.substring(wrapperStart + wrapper.length);
  if (os == 'windows') {
    final codeMatch = RegExp(
      r'(?:^error code:? |\(error code: )([0-9]{1,5})\)?\s*$',
      caseSensitive: false,
    ).firstMatch(stripNames(detail).trim());
    final parsed = int.tryParse(codeMatch?[1] ?? '');
    final code = parsed != null && parsed >= 1 && parsed <= 65535
        ? parsed
        : null;
    if (code == 193) return failure('BINARY_INCOMPATIBLE', osError: code);
    if (const {5, 225, 1260}.contains(code)) {
      return failure('PATH_BLOCKED_OR_PERMISSION_DENIED', osError: code);
    }
    if (code == 126) {
      final missing = missingWindowsLibraries?.call(windowsDependencies) ?? [];
      for (final name in windowsDependencies) {
        if (!missing.contains(name) || !_dependencies.contains(name)) continue;
        final kind = name.startsWith('vcruntime') || name.startsWith('msvcp')
            ? 'VCRUNTIME_MISSING'
            : name == 'vulkan-1.dll'
            ? 'VULKAN_LOADER_MISSING'
            : 'DEPENDENCY_UNAVAILABLE';
        return failure(kind, osError: code, dependency: name);
      }
      return failure('DEPENDENCY_UNAVAILABLE', osError: code);
    }
    return failure(
      reasonCode(stripNames(detail).trim()) ?? 'LOADER_FAILED',
      osError: code,
    );
  }

  final reason = RegExp(
    r'^(.*?): ((?:cannot open shared object file|wrong ELF class|invalid ELF header|unexpected e_machine|has bad ELF magic|failed to map segment from shared object).*)$',
    dotAll: true,
  ).firstMatch(detail);
  if (reason?[2]?.startsWith(
        'cannot open shared object file: Permission denied',
      ) ??
      false) {
    return failure('PATH_BLOCKED_OR_PERMISSION_DENIED');
  }
  if (reason != null &&
      reason[2]!.startsWith('cannot open shared object file') &&
      reason[1] != artifact &&
      reason[1] != path.posix.basename(artifact)) {
    final name = safeDependency(reason[1]!);
    final kind = switch (name) {
      'libvulkan.so' || 'libvulkan.so.1' => 'VULKAN_LOADER_MISSING',
      _ when name.startsWith('libcuda') || name.startsWith('libcublas') =>
        'CUDA_RUNTIME_MISSING',
      _ => 'DEPENDENCY_UNAVAILABLE',
    };
    return failure(kind, dependency: name);
  }
  // ld.so quotes the required version. Extract it only from the version
  // clause following the library name, before removing other quoted text.
  final version = RegExp(
    r'''^[^\r\n]+?: version ['`]((?:GLIBCXX|GLIBC|CXXABI)_[0-9.]+)['`] not found(?: \(required by .+\))?$''',
  ).firstMatch(detail)?[1];
  if (isNativeDiagnosticVersionToken(version)) {
    return failure('GLIBC_VERSION_MISMATCH', version: version);
  }
  final code = reasonCode(stripNames(reason?[2] ?? detail).trim());
  return failure(code ?? 'LOADER_FAILED');
}
