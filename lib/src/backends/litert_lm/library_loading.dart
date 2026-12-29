import 'dart:ffi';
import 'dart:io';

import 'package:path/path.dart' as path;

import '../../core/exceptions.dart';
import '../../hook/native_release_pins.dart';
import '../../platform/io/native_diagnostics_loader_errors.dart';
import '../../platform/io/native_load_failure_advice.dart';
import '../windows_runtime_libraries.dart';

/// Runs [load], the call that opens or binds the LiteRT-LM runtime, and
/// replaces a failure that [liteRtLmLoadFailure] recognises.
T runLiteRtLmLibraryLoad<T>(
  T Function() load, {
  required Abi abi,
  List<String> Function(List<String> names) missingWindowsLibraries =
      findMissingWindowsLibraries,
  bool Function(String path) fileExists = _libraryFileExists,
}) {
  try {
    return load();
  } on ArgumentError catch (error) {
    final failure = liteRtLmLoadFailure(
      error: error,
      abi: abi,
      missingWindowsLibraries: missingWindowsLibraries,
      fileExists: fileExists,
    );
    if (failure == null) {
      rethrow;
    }
    throw failure;
  }
}

({String os, String architecture})? _desktopPlatform(Abi abi) => switch (abi) {
  Abi.macosX64 => (os: 'macos', architecture: 'x64'),
  Abi.macosArm64 => (os: 'macos', architecture: 'arm64'),
  Abi.linuxX64 => (os: 'linux', architecture: 'x64'),
  Abi.linuxArm64 => (os: 'linux', architecture: 'arm64'),
  Abi.windowsX64 => (os: 'windows', architecture: 'x64'),
  Abi.windowsArm64 => (os: 'windows', architecture: 'arm64'),
  _ => null,
};

/// Whether a default loader failure can carry desktop LiteRT-LM advice.
bool isLiteRtLmDesktopLoadAbi(Abi abi) => _desktopPlatform(abi) != null;

/// Explains a desktop LiteRT-LM load failure, using the doctor code when
/// the loader establishes a matching failure.
///
/// The message ends with the whole loader text. Returns `null` on mobile and
/// for any error that is not a load or symbol lookup failure.
/// [candidateErrors] preserves per-candidate failures when multiple candidates
/// were tried; otherwise candidate sections are parsed from [error]'s text.
LlamaBackendInitializationException? liteRtLmLoadFailure({
  required ArgumentError error,
  required Abi abi,
  List<({String candidate, Object error})> candidateErrors = const [],
  List<String> Function(List<String> names) missingWindowsLibraries =
      findMissingWindowsLibraries,
  bool Function(String path) fileExists = _libraryFileExists,
}) {
  final platform = _desktopPlatform(abi);
  if (platform == null) {
    return null;
  }
  final (:os, :architecture) = platform;
  final detail = '${error.message ?? error}';
  final loader = 'Loader: ${detail.trimRight()}';
  final classifiedDetail = _selectCandidateDetail(detail, candidateErrors);
  if (classifiedDetail == null) {
    return null;
  }

  final noAssetDeclaration = RegExp(
    r"(?:^|: )No asset with id 'package:llamadart/litert_lm_LiteRtLm'",
  ).hasMatch(classifiedDetail);
  if (noAssetDeclaration ||
      (os == 'macos' && classifiedDetail.contains('dlsym(RTLD_DEFAULT'))) {
    return _notBundled(
      os,
      architecture,
      loader,
      undeclared: os != 'macos' && noAssetDeclaration,
    );
  }

  final NativeLoaderFailure failure;
  if (classifiedDetail.contains('Failed to lookup symbol')) {
    failure = (
      code: 'SYMBOL_MISSING',
      osError: null,
      version: null,
      dependency: null,
    );
  } else {
    // The Dart loader wraps the failure once per path it resolved; the last
    // wrapper names the file the OS loader was given.
    final wrapper = RegExp(
      r"Failed to load dynamic library '([^'\r\n]+)': ",
    ).allMatches(classifiedDetail).lastOrNull;
    if (wrapper == null) {
      return null;
    }
    final artifact = wrapper[1]!;
    final style = os == 'windows' ? path.windows : path.posix;
    final isPackageUri = artifact.startsWith('package:');
    final missingFile =
        !isPackageUri && style.isAbsolute(artifact) && !fileExists(artifact);
    final windowsDeps = os == 'windows' && !isPackageUri && !missingFile
        ? _liteRtLmWindowsDependencies(artifact, abi)
        : const <String>[];
    final classified = classifyNativeLoaderFailure(
      classifiedDetail
          .substring(wrapper.start)
          .trimRight()
          .replaceFirst(RegExp(r'\.+$'), ''),
      os: os,
      artifact: artifact,
      acceptDyldSearch: true,
      missingWindowsLibraries: windowsDeps.isEmpty
          ? null
          : missingWindowsLibraries,
      windowsDependencies: windowsDeps,
    );
    final unresolvedPackageUri =
        isPackageUri &&
        ((classified.code == 'DEPENDENCY_UNAVAILABLE' &&
                classified.dependency == null) ||
            (os == 'windows' && classified.osError == 123));
    if (unresolvedPackageUri ||
        (os == 'macos' &&
            !style.isAbsolute(artifact) &&
            classified.code == 'ARTIFACT_MISSING')) {
      return _notBundled(os, architecture, loader);
    }
    // A file in an unreadable directory looks absent too.
    failure =
        classified.code != 'PATH_BLOCKED_OR_PERMISSION_DENIED' && missingFile
        ? (
            code: 'ARTIFACT_MISSING',
            osError: null,
            version: null,
            dependency: null,
          )
        : classified;
  }
  final advice = nativeLoadFailureAdvice(
    code: failure.code,
    operatingSystem: os,
    architecture: architecture,
    runtime: 'litert_lm',
    expectedReleaseTag: liteRtLmReleaseTag,
    dependency: failure.dependency,
    version: failure.version,
    osError: failure.osError,
  )!;
  // The LOADER_FAILED fix is to read the loader text, which follows anyway.
  final fix = failure.code == 'LOADER_FAILED' ? '' : ' Fix: ${advice.fix}';
  // glibc gives no reason when a memory limit stops the mapping.
  final memory =
      RegExp(
        r'failed to map segment from shared object\.*$',
      ).hasMatch(classifiedDetail.trimRight())
      ? ' The process may also be short of memory.'
      : '';
  return LlamaBackendInitializationException(
    'LiteRT-LM runtime could not be loaded on $os-$architecture '
    '(${failure.code}): ${advice.problem}$fix$memory Verify the installed '
    'runtimes '
    'with dart run llamadart:doctor --check. $loader',
  );
}

LlamaBackendInitializationException _notBundled(
  String os,
  String architecture,
  String loader, {
  bool undeclared = false,
}) {
  const selection =
      'set hooks.user_defines.llamadart.llamadart_native_runtimes to all, '
      'or add litert_lm to its list, and rebuild.';
  const doctor = 'dart run llamadart:doctor --check --runtime litert_lm';
  if (undeclared) {
    return LlamaBackendInitializationException(
      'LiteRT-LM runtime is not bundled for $os-$architecture '
      '(ASSET_NOT_DECLARED): The native asset has no declaration. Fix: $selection '
      'Check your build project with $doctor. $loader',
    );
  }
  final packaging = os == 'macos'
      ? 'For a Flutter macOS app, add llamadart_litert_lm_flutter with Swift '
            'Package Manager enabled, or add the LiteRT-LM build phase from the '
            'macOS setup guide. For a standalone '
            'executable, supply the complete matching runtime in '
            'LLAMADART_LITERT_LM_LIB_DIR.'
      : 'If the runtime was included, restore its native libraries from a '
            'complete build for this platform.';
  return LlamaBackendInitializationException(
    'LiteRT-LM runtime is not bundled for $os-$architecture. The loader '
    'cannot tell whether the build excluded LiteRT-LM or this app is missing '
    'its libraries. Fix: If the build excluded LiteRT-LM, $selection '
    '$packaging Check your build project with $doctor. $loader',
  );
}

final _candidateEntryHeader = RegExp(
  r'^  - (.+?): (?:Invalid argument\(s\): )?'
  r'(?=Failed to (?:load dynamic library|lookup symbol)|No asset with id)',
  multiLine: true,
);

String? _selectCandidateDetail(
  String detail,
  List<({String candidate, Object error})> candidateErrors,
) {
  if (candidateErrors.isNotEmpty) {
    final concrete = candidateErrors
        .where(
          (entry) =>
              entry.candidate != '<process>' && entry.error is ArgumentError,
        )
        .firstOrNull;
    final selected =
        concrete ??
        candidateErrors
            .where((entry) => entry.error is ArgumentError)
            .firstOrNull;
    if (selected == null) {
      return null;
    }
    final error = selected.error as ArgumentError;
    return '${error.message ?? error}';
  }
  if (!detail.startsWith('Failed to load any ')) {
    return detail;
  }
  final matches = _candidateEntryHeader.allMatches(detail).toList();
  if (matches.isEmpty) {
    return detail;
  }
  int selectedIndex = 0;
  for (var i = 0; i < matches.length; i++) {
    if (matches[i][1] != '<process>') {
      selectedIndex = i;
      break;
    }
  }
  final end = selectedIndex + 1 < matches.length
      ? matches[selectedIndex + 1].start
      : detail.length;
  return detail.substring(matches[selectedIndex].end, end).trimRight();
}

List<String> _liteRtLmWindowsDependencies(String artifact, Abi abi) {
  final name = path.windows.basename(artifact).toLowerCase();
  final x64 = abi == Abi.windowsX64;
  return switch (name) {
    'msvcp140.dll' => ['vcruntime140.dll', if (x64) 'vcruntime140_1.dll'],
    'vcruntime140_1.dll' || 'vcruntime140_threads.dll' => ['vcruntime140.dll'],
    'litertlm.dll' => [
      'msvcp140.dll',
      'vcruntime140.dll',
      if (x64) 'vcruntime140_1.dll',
      'vcruntime140_threads.dll',
    ],
    _ => const <String>[],
  };
}

bool _libraryFileExists(String library) => File(library).existsSync();
