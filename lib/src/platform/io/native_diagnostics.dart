import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:path/path.dart' as path;

import '../../core/diagnostics/runtime_setup_report.dart';
import '../../hook/native_bundle_config.dart';
import 'native_diagnostics_loader_errors.dart';

/// Internal CLI runtime identifiers; this is not an engine capability API.
const nativeDiagnosticRuntimes = {'llama_cpp', 'litert_lm', 'stable_diffusion'};

/// Diagnostic codes shared by the child protocol and report renderers.
const nativeDiagnosticCodes = {
  'SURFACE_OBSERVED',
  'PROBE_HOST_UNAVAILABLE',
  'PROBE_TEMP_UNAVAILABLE',
  'ASSET_DECLARATION_UNAVAILABLE',
  'ASSET_DECLARATION_INVALID',
  'ASSET_NOT_DECLARED',
  'ARTIFACT_MISSING',
  ...nativeDiagnosticLoaderFailureCodes,
  'LINKED_IN_PROCESS',
  'CPU_ISA_UNSUPPORTED',
  'IDENTITY_NOT_ADMITTED',
  'SYMBOL_MISSING',
  'ABI_UNKNOWN',
  'CHILD_FAILED',
  'CHILD_PROTOCOL_INVALID',
  'PROBE_TIMEOUT',
  'TERMINATION_UNCONFIRMED',
};
const _phases = {
  'not_started',
  'declaration',
  'open',
  'symbols',
  'abi',
  'complete',
};
const _sources = {'local_manifest_declaration', 'build_hook_cache'};
const _markers = {
  'not_checked',
  'not_available',
  'tts_v1',
  'callback_v2_finish_v1',
  'unknown',
};

/// macOS timeout advice that keeps Gatekeeper enabled.
const nativeDiagnosticGatekeeperHint =
    'If Gatekeeper is checking a quarantined library, let it finish or replace the library with a trusted signed copy and retry.';

/// The helper acknowledges startup before any native library can emit output.
const nativeDiagnosticStartSignal = 'llamadart-check-started\n';

/// Describes a timeout before the helper acknowledged startup.
const nativeDiagnosticStartupTimeoutProblem =
    'The check process did not start in time.';

/// Suggests recovery without implying that a runtime library failed to load.
const nativeDiagnosticStartupTimeoutFix =
    'This computer may be busy. Try again.';

/// Constructs only fixed, privacy-safe observation fields.
Map<String, Object?> nativeDiagnosticObservation(
  String runtime,
  String code, {
  String phase = 'not_started',
  String marker = 'not_checked',
  String source = 'local_manifest_declaration',
  Map<String, Object?> details = const {},
}) {
  if (!nativeDiagnosticRuntimes.contains(runtime) ||
      !nativeDiagnosticCodes.contains(code) ||
      !_phases.contains(phase) ||
      !_markers.contains(marker) ||
      !_sources.contains(source)) {
    throw const FormatException('Invalid native diagnostic observation');
  }
  return Map.unmodifiable({
    'runtime': runtime,
    'code': code,
    'phase': phase,
    'abi_marker': marker,
    'target_source': source,
    'loader_strategy': code == 'LINKED_IN_PROCESS'
        ? 'linked_in_process'
        : source == 'build_hook_cache'
        ? 'direct_hook_cache_files'
        : 'direct_declared_files',
    'loaded_release': 'unknown',
    'emitted_assets':
        details['emitted_assets'] ??
        const {
          'core': <String>[],
          'backends': <String>[],
          'missing_files': <String>[],
        },
    'identity': {
      'loaded_release': 'unknown',
      'abi_marker': marker,
      ...?details['identity'] as Map<String, Object?>?,
    },
    'missing_dependency': details['missing_dependency'],
    'os_error': details['os_error'],
    'required_version': details['required_version'],
    'emitted_app_libraries': 'not_checked',
    'production_loader': 'not_checked',
    'selected_backend': 'unknown',
    'selected_gpu': 'unknown',
    'gpu_usability': 'not_checked',
    'model_capabilities': 'not_checked',
    'inference': 'not_checked',
    'remediation': switch (code) {
      'SURFACE_OBSERVED' =>
        'Only the checked files and symbols/markers were observed; validate the intended app/model/backend separately.',
      'ASSET_NOT_DECLARED' =>
        'The local manifest does not declare this runtime, and for macOS LiteRT-LM the build hook cache holds no complete runtime. Check the intended build runtime selection and rebuild; publication policy and overrides can differ.',
      'ARTIFACT_MISSING' =>
        'A declared file is unavailable. Regenerate the intended build assets; do not infer runtime publication from this observation.',
      'BINARY_INCOMPATIBLE' =>
        'Check that the declared artifact matches the process OS and ABI, and verify custom overrides.',
      'DEPENDENCY_UNAVAILABLE'
          when details['missing_dependency'] == 'libgomp.so.1' =>
        nativeDiagnosticLibgompHint,
      'DEPENDENCY_UNAVAILABLE' =>
        'A dependency or loader search path may be unavailable. Check the runtime packaging and documented OS dependencies.',
      'LINKED_IN_PROCESS' =>
        'Run validation in the Flutter app that links this runtime through Swift Package Manager.',
      'CPU_ISA_UNSUPPORTED' =>
        'The CPU preflight could not confirm the required instruction set for this image runtime.',
      'VCRUNTIME_MISSING' =>
        'Restore the bundled DLLs or install the latest Microsoft Visual C++ v14 Redistributable for this architecture.',
      'VULKAN_LOADER_MISSING' =>
        'Install a Vulkan loader (libvulkan1 on Debian or Ubuntu) or a Vulkan-capable driver, or select the CPU runtime build.',
      'CUDA_RUNTIME_MISSING' =>
        'Install the NVIDIA driver and matching CUDA runtime or remove cuda from llamadart_native_backends and rebuild.',
      'GLIBC_VERSION_MISMATCH' =>
        'Use a Linux distribution with the required C/C++ library version or build the runtime on the target distribution.',
      'MACOS_CODESIGN_OR_QUARANTINE' =>
        'Verify the native artifact and its signing identity. Rebuild with a trusted bundle if needed.',
      'PATH_BLOCKED_OR_PERMISSION_DENIED' =>
        'Verify file access, mount options and local execution policy for the declared library.',
      'SYMBOL_MISSING' || 'ABI_UNKNOWN' || 'IDENTITY_NOT_ADMITTED' =>
        'The checked interface is missing or unrecognized. Use the package-compatible runtime and verify custom overrides.',
      'LOADER_FAILED' =>
        'Unrecognised loader error. The full message appears when the app loads the runtime and may contain private paths.',
      'PROBE_TEMP_UNAVAILABLE' =>
        'Choose a writable local temporary directory, then retry the check.',
      'PROBE_TIMEOUT' when phase == 'not_started' =>
        '$nativeDiagnosticStartupTimeoutProblem $nativeDiagnosticStartupTimeoutFix',
      'PROBE_TIMEOUT' when Platform.isMacOS => nativeDiagnosticGatekeeperHint,
      'PROBE_TIMEOUT' || 'TERMINATION_UNCONFIRMED' =>
        'The isolated check did not terminate normally. Validate the runtime separately before retrying.',
      'CHILD_FAILED' || 'CHILD_PROTOCOL_INVALID' =>
        'The isolated check failed without a valid result. No runtime usability conclusion is available.',
      _ =>
        'Use a supported desktop Dart source invocation with its local native-assets manifest. Flutter apps, devices and browsers require separate validation.',
    },
  });
}

/// The human-readable `doctor_native` report for [probe].
String nativeDiagnosticTextReport(
  Map<String, Object?> probe, {
  required bool overridesSet,
}) => [
  'llamadart isolated native check (runtime/model not verified)',
  '${probe['runtime']}: ${probe['code']} (${probe['phase']})',
  switch (probe['loader_strategy']) {
    'linked_in_process' =>
      'Source: local manifest declaration; linked in process.',
    'direct_hook_cache_files' =>
      'Source: build hook cache; direct file loading only.',
    _ => 'Source: local manifest declaration; direct file loading only.',
  },
  if (probe['emitted_assets'] case final Map assets)
    for (final (label, key) in [
      ('Core assets', 'core'),
      ('Backend modules', 'backends'),
      ('Missing files', 'missing_files'),
    ])
      if (assets[key] case final List names when names.isNotEmpty)
        '$label: ${names.join(', ')}',
  if (probe['identity'] case final Map identity)
    for (final entry in identity.entries)
      if (entry.key != 'loaded_release' && entry.key != 'abi_marker')
        '${entry.key}: ${entry.value}',
  'Loaded release: unknown; production loader, GPU, model and inference: not_checked.',
  if (probe['os_error'] != null) 'OS error: ${probe['os_error']}',
  if (probe['missing_dependency'] != null)
    'Missing dependency: ${probe['missing_dependency']}',
  if (probe['required_version'] != null)
    'Required library version: ${probe['required_version']}',
  probe['remediation'],
  if (overridesSet)
    'OVERRIDES_MAY_DIFFER: Native overrides are set; their values and production resolution are not checked.',
].join('\n');

/// Canonical JSON prevents duplicate keys and ignored trailing data in IPC.
Object? decodeNativeDiagnosticJson(String source) {
  final decoded = jsonDecode(source);
  final compact = StringBuffer();
  var quoted = false;
  var escaped = false;
  for (final unit in source.codeUnits) {
    if (quoted || !const {9, 10, 13, 32}.contains(unit)) {
      compact.writeCharCode(unit);
    }
    if (quoted) {
      if (escaped) {
        escaped = false;
      } else if (unit == 92) {
        escaped = true;
      } else if (unit == 34) {
        quoted = false;
      }
    } else if (unit == 34) {
      quoted = true;
    }
  }
  if (compact.toString() != jsonEncode(decoded)) {
    throw const FormatException('Noncanonical native diagnostic JSON');
  }
  return decoded;
}

/// A selected manifest entry, never an assertion about a compiled app mapping.
final class NativeDiagnosticTarget {
  /// Concrete file declarations passed only to the private child.
  const NativeDiagnosticTarget(
    this.primary,
    this.wrapper,
    this.companions, {
    this.wrapperCompanions = const [],
    this.linkedInProcess = false,
    this.files = const {},
    this.backends = const [],
  });

  /// Whether the manifest declares an app-linked runtime.
  final bool linkedInProcess;

  /// Allowlisted asset IDs and their private local paths.
  final Map<String, String> files;

  /// Backend module families in the manifest.
  final List<String> backends;

  /// The runtime's declared primary file.
  final String primary;

  /// Wrapper file, or [primary] for a monolithic artifact.
  final String wrapper;

  /// Declared dependency files opened before the primary.
  final List<String> companions;

  /// App-local libraries that import the primary and are needed by the wrapper.
  final List<String> wrapperCompanions;
}

/// Reads a small regular file without leaving asynchronous filesystem work.
///
/// Manifest reads run in the killable child. Parent IPC reads require a private
/// directory with no other writer after confirmed child exit. The no-follow
/// check rejects pipes and links; it is not protection against a hostile
/// same-user process replacing a path between this check and the open.
String readNativeDiagnosticFile(File file, int limit) {
  if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw const FormatException('Unsupported diagnostic file type');
  }
  final handle = file.openSync();
  try {
    final bytes = handle.readSync(limit + 1);
    if (bytes.length > limit) throw const FormatException('File exceeds limit');
    return utf8.decode(bytes);
  } finally {
    handle.closeSync();
  }
}

/// Reads only the current ABI's known, concrete local file declarations.
NativeDiagnosticTarget? parseNativeDiagnosticManifest(
  String source,
  String abi,
  String runtime,
) {
  if (source.length > 256 * 1024 ||
      !nativeDiagnosticRuntimes.contains(runtime)) {
    throw const FormatException('Invalid manifest');
  }
  final jsonSource = source
      .split('\n')
      .where((line) => !line.trimLeft().startsWith('#'))
      .join('\n');
  final decoded = decodeNativeDiagnosticJson(jsonSource);
  if (decoded is! Map ||
      jsonEncode(decoded['format-version']) != '[1,0,0]' ||
      decoded['native-assets'] is! Map) {
    throw const FormatException('Unsupported manifest');
  }
  final entries = (decoded['native-assets'] as Map)[abi];
  if (entries == null) return null;
  if (entries is! Map) throw const FormatException('Invalid ABI entry');
  final primaryId = switch (runtime) {
    'llama_cpp' => 'package:llamadart/llamadart',
    'stable_diffusion' => 'package:llamadart/stable_diffusion',
    _ =>
      'package:llamadart/litert_lm_${abi.startsWith('macos_') ? 'libLiteRtLm' : 'LiteRtLm'}',
  };
  String? file(String id) {
    final entry = entries[id];
    if (entry == null) return null;
    if (entry is! List ||
        entry.length != 2 ||
        entry[0] != 'absolute' ||
        entry[1] is! String ||
        (entry[1] as String).isEmpty ||
        (entry[1] as String).length > 4096 ||
        (entry[1] as String).contains('\u0000') ||
        !(path.isAbsolute(entry[1] as String) ||
            (abi.startsWith('windows_') &&
                path.windows.isAbsolute(entry[1] as String)))) {
      throw const FormatException('Unsupported asset declaration');
    }
    return entry[1] as String;
  }

  final primaryAsset = primaryId.split('/').last;
  if (abi.startsWith('macos_') &&
      jsonEncode(entries[primaryId]) == '["process"]') {
    return NativeDiagnosticTarget(
      '',
      '',
      const [],
      linkedInProcess: true,
      files: {primaryAsset: ''},
    );
  }
  final primary = file(primaryId);
  if (primary == null) return null;
  final windows = abi.startsWith('windows_');
  final splitWrapper = runtime == 'llama_cpp' && windows;
  final wrapper = splitWrapper
      ? file('package:llamadart/llamadart_wrapper')
      : primary;
  if (wrapper == null) {
    throw const FormatException('Missing wrapper declaration');
  }

  final companions = <String>[];
  final wrapperCompanions = <String>[];
  final files = {
    primaryAsset: primary,
    if (splitWrapper) 'llamadart_wrapper': wrapper,
  };
  void include(
    String name,
    List<String> prefixes, {
    List<String>? beforeWrapper,
  }) {
    for (final prefix in prefixes) {
      final candidate = file('package:llamadart/$prefix$name');
      if (candidate != null) {
        files['$prefix$name'] = candidate;
        if (candidate != primary && candidate != wrapper) {
          (beforeWrapper ?? companions).add(candidate);
        }
        return;
      }
    }
  }

  if (windows) {
    final scopes = switch (runtime) {
      'litert_lm' => const ['litert_lm_', '', 'stable_diffusion_'],
      'stable_diffusion' => const ['stable_diffusion_', '', 'litert_lm_'],
      _ => const [''],
    };
    for (final name in _nativeDiagnosticVcLibraries) {
      include(name, scopes);
    }
  }
  if (runtime == 'llama_cpp') {
    if (windows) {
      include('vcomp140', const ['']);
      for (final name in const ['ggml-base', 'ggml']) {
        include(name, const ['']);
      }
      // Both import llama.dll, which is the primary asset in split bundles.
      for (final name in const ['llama-common', 'mtmd']) {
        include(name, const [''], beforeWrapper: wrapperCompanions);
      }
    } else if (abi.startsWith('linux_')) {
      for (final name in const [
        'ggml-base',
        'ggml',
        'llama',
        'llama-common',
        'mtmd',
      ]) {
        include(name, const ['']);
      }
    }
  }
  if (runtime == 'litert_lm') {
    for (final name in _liteRtLmCompanions) {
      include(name, const ['litert_lm_']);
    }
  }
  final backends = <String>{};
  if (runtime == 'llama_cpp') {
    for (final id in entries.keys.whereType<String>()) {
      if (!id.startsWith('package:llamadart/ggml-')) continue;
      final name = id.split('/').last;
      final backend = describeNativeLibrary(name).backend;
      if (nativeDiagnosticBackends.contains(backend) && file(id) != null) {
        backends.add(backend!);
      }
    }
  }
  return NativeDiagnosticTarget(
    primary,
    wrapper,
    companions,
    files: files,
    wrapperCompanions: wrapperCompanions,
    backends: backends.toList()..sort(),
  );
}

/// Injectable process start, confined to internal CLI tests.
typedef NativeDiagnosticProcessStarter =
    Future<Process> Function(String executable, List<String> arguments);

/// Recognizes the private CLI source or Dart's package-command snapshot layout.
/// Other app entry points must not relaunch their executable as a Dart helper.
bool isNativeDiagnosticCliInvocation(Uri entry, Uri config, Uri helper) {
  if (entry.scheme != 'file' ||
      config.scheme != 'file' ||
      helper.scheme != 'file') {
    return false;
  }
  if (entry == helper.resolve('../../../../bin/doctor_native.dart') ||
      entry == helper.resolve('../../../../bin/doctor.dart')) {
    return true;
  }
  return entry.resolve('.') == config.resolve('pub/bin/llamadart/') &&
      RegExp(
        r'^doctor(?:_native)?\.dart-[A-Za-z0-9._-]{1,80}\.snapshot$',
      ).hasMatch(entry.pathSegments.last);
}

/// Launches the packaged helper without dartdev, hooks or a shell.
Future<Map<String, Object?>> runNativeDiagnostic(
  String runtime, {
  Uri? packageConfig,
  Uri? childScript,
  String? abi,
  NativeDiagnosticProcessStarter? start,
  Duration startupTimeout = const Duration(seconds: 90),
  Duration timeout = const Duration(seconds: 30),
  Completer<void>? cancellation,
}) async {
  final elapsed = Stopwatch()..start();
  Duration? nativeStartedAt;
  if (!nativeDiagnosticRuntimes.contains(runtime)) {
    throw ArgumentError('Unknown runtime');
  }
  Duration remaining() {
    if (cancellation?.isCompleted == true) {
      throw const NativeDiagnosticInterrupted();
    }
    final left = switch (nativeStartedAt) {
      final startedAt? => timeout - (elapsed.elapsed - startedAt),
      null => startupTimeout - elapsed.elapsed,
    };
    if (left <= Duration.zero) throw TimeoutException('Diagnostic deadline');
    return left;
  }

  var phase = 'not_started';
  Map<String, Object?> result(String code, [String? at]) =>
      nativeDiagnosticObservation(runtime, code, phase: at ?? phase);
  Process? child;
  Directory? directory;
  File? phaseFile;
  var terminated = true;
  var launchExpired = false;
  Future<void>? lateCleanup;
  StreamSubscription<List<int>>? stdoutSubscription;
  StreamSubscription<List<int>>? stderrSubscription;

  Future<T> waitFor<T>(Future<T> work) =>
      (cancellation == null
              ? work
              : Future.any<T>([
                  work,
                  cancellation.future.then<T>(
                    (_) => throw const NativeDiagnosticInterrupted(),
                  ),
                ]))
          .timeout(remaining());

  Future<Map<String, Object?>> work() async {
    remaining();
    if (!const {
      'macos',
      'linux',
      'windows',
    }.contains(Platform.operatingSystem)) {
      return result('PROBE_HOST_UNAVAILABLE');
    }
    // These use the already-loaded isolate package mapping, not an abandoned
    // asynchronous metadata read when the deadline expires.
    final config = packageConfig ?? Isolate.packageConfigSync;
    remaining();
    final script =
        childScript ??
        Isolate.resolvePackageUriSync(
          Uri.parse(
            'package:llamadart/src/platform/io/native_diagnostics_child.dart',
          ),
        );
    remaining();
    if (config == null ||
        config.scheme != 'file' ||
        script == null ||
        script.scheme != 'file' ||
        (childScript == null &&
            !isNativeDiagnosticCliInvocation(
              Platform.script,
              config,
              script,
            )) ||
        FileSystemEntity.typeSync(script.toFilePath()) !=
            FileSystemEntityType.file) {
      return result('PROBE_HOST_UNAVAILABLE');
    }
    remaining();
    final manifest = File.fromUri(config.resolve('native_assets.yaml'));
    final type = FileSystemEntity.typeSync(manifest.path, followLinks: false);
    remaining();
    if (type == FileSystemEntityType.notFound) {
      return result('ASSET_DECLARATION_UNAVAILABLE', 'declaration');
    }
    if (type != FileSystemEntityType.file) {
      return result('ASSET_DECLARATION_INVALID', 'declaration');
    }

    // Only the child opens manifest content: replacing a checked regular file
    // with a pipe can block that child, but cannot strand a parent file open.
    try {
      directory = Directory.systemTemp.createTempSync(
        'llamadart_native_diagnostic_',
      );
    } on FileSystemException {
      return result('PROBE_TEMP_UNAVAILABLE', 'declaration');
    }
    remaining();
    final output = File('${directory!.path}/result.json');
    phaseFile = File('${directory!.path}/phase');
    final random = Random.secure();
    final nonce = List.generate(
      24,
      (_) => random.nextInt(256),
    ).map((v) => v.toRadixString(16).padLeft(2, '0')).join();
    remaining();
    final launch =
        (start ??
        ((executable, arguments) => Process.start(
          executable,
          arguments,
          runInShell: false,
        )))(Platform.resolvedExecutable, [
          '--disable-dart-dev',
          '--packages=${config.toFilePath()}',
          script.toFilePath(),
        ]);
    lateCleanup = launch.then<void>((lateChild) async {
      if (launchExpired) {
        lateChild.kill(ProcessSignal.sigkill);
        unawaited(lateChild.stdout.drain<void>().catchError((Object _) {}));
        unawaited(lateChild.stderr.drain<void>().catchError((Object _) {}));
        unawaited(lateChild.stdin.close().catchError((Object _) {}));
        try {
          await lateChild.exitCode.timeout(const Duration(seconds: 3));
        } catch (_) {
          /* A late launch contributes no runtime evidence. */
        }
      }
    }, onError: (Object _) {});
    unawaited(lateCleanup);
    child = await waitFor(launch);
    terminated = false;
    final started = Completer<void>();
    final startSignal = nativeDiagnosticStartSignal.codeUnits;
    var matched = 0;
    final stdoutDone = Completer<void>();
    final stderrDone = Completer<void>();
    void complete(Completer<void> done) {
      if (!done.isCompleted) done.complete();
    }

    // Native constructors can print private paths after the start signal.
    stdoutSubscription = child!.stdout.listen(
      (bytes) {
        if (matched < 0 || matched == startSignal.length) return;
        for (final byte in bytes) {
          if (byte != startSignal[matched]) {
            matched = -1;
            return;
          }
          if (++matched == startSignal.length) {
            final now = elapsed.elapsed;
            if (now < startupTimeout) {
              nativeStartedAt = now;
              phase = 'declaration';
              started.complete();
            }
            return;
          }
        }
      },
      onError: (Object _) {},
      onDone: () => complete(stdoutDone),
    );
    stderrSubscription = child!.stderr.listen(
      (_) {},
      onError: (Object _) {},
      onDone: () => complete(stderrDone),
    );
    final request = jsonEncode({
      'runtime': runtime,
      'nonce': nonce,
      'output': output.path,
      'phase': phaseFile!.path,
      'manifest': manifest.path,
      'abi': abi ?? Abi.current().toString(),
    });
    final completed = () async {
      child!.stdin.writeln(request);
      try {
        await child!.stdin.close();
      } catch (_) {
        /* A failed child can close first. */
      }
      final code = await child!.exitCode;
      terminated = true;
      await Future.wait([stdoutDone.future, stderrDone.future]);
      return code;
    }();
    await waitFor(Future.any<void>([started.future, completed]));
    final code = await waitFor(completed);
    if (nativeStartedAt == null) {
      return result(code == 0 ? 'CHILD_PROTOCOL_INVALID' : 'CHILD_FAILED');
    }

    // No child writer remains. Parent reads only its own small private IPC
    // files, synchronously, with type checks and deadline checks on both sides.
    final phaseType = FileSystemEntity.typeSync(
      phaseFile!.path,
      followLinks: false,
    );
    remaining();
    if (phaseType != FileSystemEntityType.notFound) {
      final value = readNativeDiagnosticFile(phaseFile!, 32);
      remaining();
      if (_phases.contains(value)) phase = value;
    }
    if (code != 0) return result('CHILD_FAILED');
    final payload = decodeNativeDiagnosticJson(
      readNativeDiagnosticFile(output, 8192),
    );
    remaining();
    if (payload is! Map ||
        payload['runtime'] != runtime ||
        payload['nonce'] != nonce ||
        !nativeDiagnosticCodes.contains(payload['code']) ||
        !_phases.contains(payload['phase']) ||
        !_markers.contains(payload['marker']) ||
        !_sources.contains(payload['source']) ||
        (payload['source'] == 'build_hook_cache' && runtime != 'litert_lm')) {
      return result('CHILD_PROTOCOL_INVALID');
    }
    if (payload.keys.join(',') !=
            'runtime,nonce,code,phase,marker,source,details' ||
        !isNativeDiagnosticDetails(payload['details'])) {
      return result('CHILD_FAILED');
    }
    if (const {
      'ASSET_DECLARATION_UNAVAILABLE',
      'ASSET_DECLARATION_INVALID',
      'ASSET_NOT_DECLARED',
    }.contains(payload['code'])) {
      if (payload['phase'] != 'declaration' ||
          payload['marker'] != 'not_checked' ||
          payload['source'] != 'local_manifest_declaration') {
        return result('CHILD_PROTOCOL_INVALID');
      }
    } else if (!const {
      'SURFACE_OBSERVED',
      'ARTIFACT_MISSING',
      ...nativeDiagnosticLoaderFailureCodes,
      'LINKED_IN_PROCESS',
      'CPU_ISA_UNSUPPORTED',
      'IDENTITY_NOT_ADMITTED',
      'SYMBOL_MISSING',
      'ABI_UNKNOWN',
    }.contains(payload['code'])) {
      return result('CHILD_PROTOCOL_INVALID');
    }
    if (payload['code'] == 'SURFACE_OBSERVED' &&
        (payload['phase'] != 'complete' ||
            ((payload['details'] as Map)['identity'] as Map?)?['admitted'] !=
                true ||
            payload['marker'] !=
                switch (runtime) {
                  'llama_cpp' => 'tts_v1',
                  'litert_lm' => 'callback_v2_finish_v1',
                  _ => 'not_available',
                })) {
      return result('CHILD_PROTOCOL_INVALID');
    }
    return nativeDiagnosticObservation(
      runtime,
      payload['code'] as String,
      phase: payload['phase'] as String,
      marker: payload['marker'] as String,
      source: payload['source'] as String,
      details: Map<String, Object?>.from(payload['details'] as Map),
    );
  }

  Map<String, Object?> observation;
  var interrupted = false;
  var timedOut = false;
  try {
    observation = await work();
  } on NativeDiagnosticInterrupted {
    interrupted = true;
    launchExpired = true;
    observation = result('CHILD_FAILED');
  } on TimeoutException {
    launchExpired = true;
    timedOut = true;
    observation = result('PROBE_TIMEOUT');
  } catch (_) {
    observation = result(
      child == null ? 'PROBE_HOST_UNAVAILABLE' : 'CHILD_PROTOCOL_INVALID',
    );
  }
  // A single reserve covers forced termination, reaping and pipe cancellation.
  // Responsive local filesystem metadata/private regular IPC are assumed;
  // Dart cannot interrupt an arbitrary stalled kernel/filesystem operation.
  final cleanup = Stopwatch()..start();
  Duration reserve() {
    final left = const Duration(seconds: 3) - cleanup.elapsed;
    if (left <= Duration.zero) throw TimeoutException('Cleanup deadline');
    return left;
  }

  if (interrupted && child == null && lateCleanup != null) {
    try {
      await lateCleanup!.timeout(reserve());
    } catch (_) {
      /* The late launch handler still owns the process if it arrives. */
    }
  }
  if (!terminated && child != null) {
    child!.kill(ProcessSignal.sigkill);
    try {
      await child!.exitCode.timeout(reserve());
      terminated = true;
    } catch (_) {
      /* Report the unconfirmed termination below. */
    }
  }
  try {
    await Future.wait([
      if (stdoutSubscription != null) stdoutSubscription!.cancel(),
      if (stderrSubscription != null) stderrSubscription!.cancel(),
    ]).timeout(reserve());
  } catch (_) {
    /* Pipe cancellation must not prevent cleanup after a confirmed exit. */
  }
  if (terminated && timedOut && nativeStartedAt != null && phaseFile != null) {
    try {
      final lastPhase = readNativeDiagnosticFile(phaseFile!, 32);
      if (_phases.contains(lastPhase)) phase = lastPhase;
    } catch (_) {
      /* The child may not have reached the first breadcrumb. */
    }
  }
  try {
    if (terminated && directory != null) directory!.deleteSync(recursive: true);
  } catch (_) {
    return result('CHILD_FAILED');
  }
  if (interrupted) throw const NativeDiagnosticInterrupted();
  if (!terminated) return result('TERMINATION_UNCONFIRMED');
  if (timedOut) return result('PROBE_TIMEOUT');
  return observation;
}

/// Signals that the caller cancelled its active native check.
final class NativeDiagnosticInterrupted implements Exception {
  /// The coordinator is stopping its child and cleaning up private files.
  const NativeDiagnosticInterrupted();
}

/// C++ runtime asset stems in dependency order.
const _nativeDiagnosticVcLibraries = [
  'vcruntime140',
  'vcruntime140_1',
  'vcruntime140_threads',
  'msvcp140',
  'msvcp140_codecvt_ids',
];

const _liteRtLmCompanions = [
  'dxil',
  'dxcompiler',
  'webgpu_dawn',
  'GemmaModelConstraintProvider',
  'LiteRt',
  'LiteRtTopKWebGpuSampler',
  'LiteRtWebGpuAccelerator',
  'libCLiteRTLM_mac',
  'libGemmaModelConstraintProvider',
  'libLiteRt',
  'libLiteRtMetalAccelerator',
  'libLiteRtTopKMetalSampler',
  'libLiteRtTopKWebGpuSampler',
  'libLiteRtWebGpuAccelerator',
  'libwebgpu_dawn',
];

/// Backend names that can cross the diagnostic report boundary.
const nativeDiagnosticBackends = {
  'cpu',
  'metal',
  'vulkan',
  'cuda',
  'blas',
  'hip',
  'opencl',
  'openvino',
  'hexagon',
  'rpc',
  'musa',
  'sycl',
  'kompute',
  'cann',
  'webgpu',
  'virtgpu',
};

final _assetNames = {
  'llamadart',
  'llamadart_wrapper',
  'llama',
  'llama-common',
  'ggml',
  'ggml-base',
  'mtmd',
  'vcomp140',
  'stable_diffusion',
  'litert_lm_LiteRtLm',
  'litert_lm_libLiteRtLm',
  ..._nativeDiagnosticVcLibraries,
  for (final name in _nativeDiagnosticVcLibraries) ...{
    'litert_lm_$name',
    'stable_diffusion_$name',
  },
  for (final name in _liteRtLmCompanions) 'litert_lm_$name',
};

final _commit = RegExp(r'^[a-f0-9]{40}$');
final _version = RegExp(r'^[0-9]{1,9}(?:\.[0-9]{1,9}){2}$');

/// Accepts only a full source commit identity.
bool isNativeDiagnosticCommit(Object? value) =>
    value is String && _commit.firstMatch(value)?.end == value.length;

/// Accepts only a bounded numeric runtime version.
bool isNativeDiagnosticVersion(Object? value) =>
    value is String && _version.firstMatch(value)?.end == value.length;

/// Validates all additive child-controlled report fields.
bool isNativeDiagnosticDetails(Object? input) {
  if (input is! Map) return false;
  bool setOf(Object? value, Set<String> allowed) =>
      value is List &&
      value.length <= allowed.length &&
      value.every(allowed.contains);
  bool assets(Object? value) =>
      value is Map &&
      value.keys.join(',') == 'core,backends,missing_files' &&
      setOf(value['core'], _assetNames) &&
      setOf(value['backends'], nativeDiagnosticBackends) &&
      setOf(value['missing_files'], _assetNames);
  bool identity(Object? value) =>
      value is Map &&
      value.entries.every(
        (entry) => switch (entry.key) {
          'admitted' => entry.value is bool,
          'owner_commit' ||
          'upstream_commit' => isNativeDiagnosticCommit(entry.value),
          'compiled_backends' => setOf(entry.value, nativeDiagnosticBackends),
          'upstream_version' => isNativeDiagnosticVersion(entry.value),
          'c_api_version' =>
            entry.value == 'legacy' || isNativeDiagnosticVersion(entry.value),
          'in_process_litert_abi' =>
            entry.value is int &&
                (entry.value as int) >= 0 &&
                (entry.value as int) <= 65535,
          _ => false,
        },
      );
  return input.entries.every(
    (entry) => switch (entry.key) {
      'emitted_assets' => assets(entry.value),
      'identity' => identity(entry.value),
      'missing_dependency' => isNativeDiagnosticDependency(entry.value),
      'required_version' => isNativeDiagnosticVersionToken(entry.value),
      'os_error' =>
        entry.value is int &&
            (entry.value as int) >= 1 &&
            (entry.value as int) <= 65535,
      _ => false,
    },
  );
}

/// Checks each runtime in its own process, in report order.
Future<List<Map<String, Object?>>> runAllNativeDiagnostics({
  String? runtime,
  Completer<void>? cancellation,
  Future<Map<String, Object?>> Function(String)? check,
}) async => [
  for (final name in runtime == null ? nativeDiagnosticRuntimes : [runtime])
    await (check?.call(name) ??
        runNativeDiagnostic(
          name,
          timeout: const Duration(seconds: 15),
          cancellation: cancellation,
        )),
];

/// Applies the all-runtime and explicit-runtime CLI exit policies.
bool doctorCheckHasFailures(
  LlamaRuntimeSetupReport setup,
  List<Map<String, Object?>> checks, {
  required bool explicitRuntime,
}) => checks.any((check) {
  final code = check['code'];
  if (code == 'SURFACE_OBSERVED' || code == 'LINKED_IN_PROCESS') return false;
  if (code != 'ASSET_NOT_DECLARED' || explicitRuntime) return true;
  return check['runtime'] != 'stable_diffusion' &&
      !setup.runtimes.any(
        (policy) =>
            policy.name == check['runtime'] &&
            policy.publication == 'unavailable',
      );
});

/// Overlays isolated observations on the existing setup schema.
Map<String, Object?> doctorCheckJsonReport(
  LlamaRuntimeSetupReport setup,
  List<Map<String, Object?>> checks,
) {
  final json = setup.toJson();
  final checked = {for (final check in checks) check['runtime']};
  final seen = <Object?>{};
  return {
    ...json,
    'scope': 'desktop_native_check',
    'publication_policy': [
      for (final runtime in setup.runtimes)
        {
          ...runtime.toJson(),
          if (checked.contains(runtime.name)) 'native_loading': 'checked',
        },
    ],
    'observations': {
      ...json['observations'] as Map,
      if (checks.any(
        (check) =>
            const {
              'ASSET_NOT_DECLARED',
              'LINKED_IN_PROCESS',
            }.contains(check['code']) ||
            (check['phase'] != 'declaration' &&
                check['phase'] != 'not_started'),
      ))
        'emitted_libraries': 'checked',
    },
    'remediation': [
      for (final message in json['remediation'] as List) message,
      for (final check in checks)
        if (seen.add(check['code']))
          {'code': check['code'], 'hint': check['remediation']},
    ],
    'native_checks': checks,
  };
}
