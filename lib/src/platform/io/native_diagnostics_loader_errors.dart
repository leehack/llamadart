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
  'llama-common.dll',
  'mtmd.dll',
  'vcomp140.dll',
  'libllamadart.so',
  'libllama.so',
  'libggml.so',
  'libggml-base.so',
  'libmtmd.so',
};

const _mobileDependencies = {
  'liblog.so',
  'libandroid.so',
  'libdl.so',
  'libc.so',
  'libm.so',
  'libc++_shared.so',
  'libcdsprpc.so',
  'litertlm',
  'clitertlm',
  'llama',
  'stable_diffusion',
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

/// Recovery advice for a missing Linux OpenMP runtime.
const nativeDiagnosticLibgompHint =
    'Install libgomp1 on Debian or Ubuntu, or libgomp on Fedora (see https://llamadart.leehack.com/docs/next/platforms/linux-prerequisites).';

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
///
/// [acceptDyldSearch] is for an app's own load error rather than a probe of a
/// known file: a relative [artifact] is judged on the paths dyld resolved it
/// to, and a bare `errno` counts as a denial.
NativeLoaderFailure classifyNativeLoaderFailure(
  Object error, {
  required String os,
  required String artifact,
  Iterable<String> privateNames = const [],
  List<String> Function(List<String>)? missingWindowsLibraries,
  List<String> windowsDependencies = const [],
  bool acceptDyldSearch = false,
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
    return _dependencies.contains(basename) ||
            ((os == 'android' || os == 'ios') &&
                _mobileDependencies.contains(basename))
        ? basename
        : 'other';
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
        RegExp(
          '(?<![a-zA-Z0-9_])${RegExp.escape(name)}(?![a-zA-Z0-9_])',
          caseSensitive: !windows,
        ),
        ' ',
      );
    }
    return value.replaceAll(_pathOrQuote, ' ');
  }

  String? reasonCode(String reason) {
    if (RegExp(
      r'^(?:(?:mach-o file, but (?:is an )?)?incompatible architecture|wrong elf class|invalid elf header|unexpected e_machine|has bad elf magic|(?:%1 is )?not a valid win32 application|cannot execute binary)',
      caseSensitive: false,
    ).hasMatch(reason)) {
      return 'BINARY_INCOMPATIBLE';
    }
    if ((os == 'macos' || os == 'ios') &&
        RegExp(
          r'^(?:missing code signature in\b|code signature .*?(?:invalid|not valid|different team ids)|library load disallowed by system policy|not valid for use in process)',
          caseSensitive: false,
        ).hasMatch(reason)) {
      return os == 'ios'
          ? 'CODESIGN_OR_POLICY_BLOCKED'
          : 'MACOS_CODESIGN_OR_QUARANTINE';
    }
    if (RegExp(
      r'^(?:permission denied|operation not permitted|failed to map segment from shared object)',
      caseSensitive: false,
    ).hasMatch(reason)) {
      return 'PATH_BLOCKED_OR_PERMISSION_DENIED';
    }
    return null;
  }

  // Remove only wrappers naming the file actually passed to the loader.
  final wrapper = "Failed to load dynamic library '$artifact': ";
  final detail = raw.startsWith(wrapper) ? raw.substring(wrapper.length) : raw;
  if (os == 'android') {
    final bionic = RegExp(
      r'^dlopen failed: library "([^"\r\n]+)" (?:needed or dlopened by "[^"\r\n]+" )?(not found|is not accessible for the namespace)\b',
    ).firstMatch(detail);
    if (bionic != null) {
      final name = bionic[1]!;
      final kind = bionic[2] == 'not found'
          ? name == artifact && bionic.end == detail.trimRight().length
                ? 'NOT_INSTALLED'
                : 'DEPENDENCY_UNAVAILABLE'
          : 'LINKER_NAMESPACE_BLOCKED';
      return failure(
        kind,
        dependency: kind == 'NOT_INSTALLED' ? null : safeDependency(name),
      );
    }
    final reason = detail.startsWith('dlopen failed: ')
        ? stripNames(detail.substring('dlopen failed: '.length)).trim()
        : '';
    if (RegExp(
      r'^is (?:32|64)-bit instead of (?:32|64)-bit\b',
    ).hasMatch(reason)) {
      return failure('BINARY_INCOMPATIBLE');
    }
    return failure(reasonCode(reason) ?? 'LOADER_FAILED');
  }
  if (os == 'macos' || os == 'ios') {
    final dlopen = RegExp(
      '^dlopen\\(${RegExp.escape(artifact)}, 0x[a-fA-F0-9]+\\): ',
    ).firstMatch(detail);
    final message = dlopen == null ? detail : detail.substring(dlopen.end);
    if (message.startsWith('tried: ')) {
      final attempts = message.substring('tried: '.length).trimRight();
      final recognized = <String>{};
      var iosMissing = false;
      final searched = acceptDyldSearch && !path.posix.isAbsolute(artifact);
      final directory = searched ? r"(?:(?:(?!' \()[^\r\n])*?/)?" : '';
      // Only the parenthesised reason for the requested path is used.
      final attempt = RegExp(
        "(?:^|(?<=\\), ))'$directory${RegExp.escape(artifact)}' "
        "\\((.*?)\\)(?=, '|\$)",
        dotAll: true,
      );
      final denied = RegExp(
        acceptDyldSearch
            ? r'^(?:open\(\) failed with )?errno=(?:1|13)$'
            : r'^open\(\) failed with errno=(?:1|13)$',
      );
      var attempted = false;
      var found = false;
      for (final match in attempt.allMatches(attempts)) {
        final reason = match[1]!;
        attempted = true;
        found |= !reason.startsWith('no such file');
        iosMissing |= reason == 'no such file';
        final code = denied.hasMatch(reason)
            ? 'PATH_BLOCKED_OR_PERMISSION_DENIED'
            : reasonCode(stripNames(reason).trim());
        if (code != null) recognized.add(code);
      }
      if (recognized.length == 1) return failure(recognized.single);
      if (searched && attempted && !found) return failure('ARTIFACT_MISSING');
      if (os == 'ios' && iosMissing && recognized.isEmpty) {
        return failure('NOT_INSTALLED');
      }
      return failure('LOADER_FAILED');
    }
    final dependency = RegExp(
      r'^Library not loaded: ([^\r\n]+)(?:\r?\n[ \t]*Referenced from: |$)',
    ).firstMatch(message)?[1]?.trim();
    if (dependency != null) {
      return failure(
        'DEPENDENCY_UNAVAILABLE',
        dependency: safeDependency(dependency),
      );
    }
    return failure(reasonCode(stripNames(message).trim()) ?? 'LOADER_FAILED');
  }

  if (os == 'windows') {
    final codeMatch = RegExp(
      r'(?:^error code:? |\(error code: )([0-9]{1,5})\)?\s*$',
      caseSensitive: false,
    ).firstMatch(detail.trim());
    final parsed = int.tryParse(codeMatch?[1] ?? '');
    final code = parsed != null && parsed >= 1 && parsed <= 65535
        ? parsed
        : null;
    if (code == 193) return failure('BINARY_INCOMPATIBLE', osError: code);
    if (const {5, 225, 1260}.contains(code)) {
      return failure('PATH_BLOCKED_OR_PERMISSION_DENIED', osError: code);
    }
    if (code == 126) {
      final dependencies = windowsDependencies.where(_dependencies.contains);
      bool vcRuntime(String name) =>
          name.startsWith('vcruntime') ||
          name.startsWith('msvcp') ||
          name == 'vcomp140.dll';
      final vc = dependencies.where(vcRuntime).toList();
      final other = dependencies.where((name) => !vcRuntime(name)).toList();
      for (final group in [vc, other]) {
        if (group.isEmpty) continue;
        final missing = missingWindowsLibraries?.call(group) ?? [];
        for (final name in group) {
          if (!missing.contains(name)) continue;
          final kind = vcRuntime(name)
              ? 'VCRUNTIME_MISSING'
              : name == 'vulkan-1.dll'
              ? 'VULKAN_LOADER_MISSING'
              : 'DEPENDENCY_UNAVAILABLE';
          return failure(kind, osError: code, dependency: name);
        }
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
      reason[2]!.startsWith('cannot open shared object file')) {
    if (reason[1] == artifact || reason[1] == path.posix.basename(artifact)) {
      return failure('DEPENDENCY_UNAVAILABLE');
    }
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
