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
  bool Function() isFlutterTestHost = _isFlutterTestHost,
}) {
  try {
    return load();
  } on ArgumentError catch (error) {
    final failure = liteRtLmLoadFailure(
      error: error,
      abi: abi,
      missingWindowsLibraries: missingWindowsLibraries,
      fileExists: fileExists,
      isFlutterTestHost: isFlutterTestHost,
    );
    if (failure == null) {
      rethrow;
    }
    throw failure;
  }
}

/// Maps a failure to load the LiteRT-LM runtime on a desktop [abi] to its
/// cause and fix, under the same codes as `llamadart:doctor`.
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
  bool Function() isFlutterTestHost = _isFlutterTestHost,
}) {
  final (os, architecture) = switch (abi) {
    Abi.macosX64 => ('macos', 'x64'),
    Abi.macosArm64 => ('macos', 'arm64'),
    Abi.linuxX64 => ('linux', 'x64'),
    Abi.linuxArm64 => ('linux', 'arm64'),
    Abi.windowsX64 => ('windows', 'x64'),
    Abi.windowsArm64 => ('windows', 'arm64'),
    _ => (null, null),
  };
  if (os == null || architecture == null) {
    return null;
  }
  final detail = '${error.message ?? error}';
  final loader = 'Loader: ${detail.trimRight()}';
  final classifiedDetail = _selectCandidateDetail(detail, candidateErrors);
  if (classifiedDetail == null) {
    return null;
  }

  // An in-process lookup opened no library, so none "loaded".
  if (os == 'macos' && classifiedDetail.contains('dlsym(RTLD_DEFAULT')) {
    const companion = 'llamadart_litert_lm_flutter';
    if (isFlutterTestHost()) {
      return LlamaBackendInitializationException(
        'LiteRT-LM symbols are not linked into the flutter test host on macOS: '
        'host `flutter test` runs do not link Swift Package Manager companions '
        'such as $companion. Load the model in an integration test on the '
        'macOS app (`flutter test integration_test -d macos`). $loader',
      );
    }
    return LlamaBackendInitializationException(
      'LiteRT-LM symbols are not linked into this macOS process. A Flutter '
      'macOS app that depends on $companion links them through Swift Package '
      'Manager: enable it with '
      '`flutter config --enable-swift-package-manager`, or remove $companion '
      'to bundle the runtime through the build hook. Otherwise the runtime '
      'does not match the pinned litert-lm-native release. $loader',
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
    // A file in an unreadable directory looks absent too.
    failure =
        classified.code != 'PATH_BLOCKED_OR_PERMISSION_DENIED' &&
            (missingFile ||
                (isPackageUri && classified.code == 'DEPENDENCY_UNAVAILABLE'))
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

bool _isFlutterTestHost() => Platform.environment['FLUTTER_TEST'] == 'true';
