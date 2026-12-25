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
  'devices',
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
  final devices = details['device_probe'] as Map?;
  final selection = devices?['default_selection'] as Map?;
  String choice(String key, String empty) {
    final choices = selection?[key] as List?;
    return switch (choices?.length) {
      null => 'unknown',
      0 => empty,
      1 => choices!.single as String,
      _ => 'multiple',
    };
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
    'selected_backend': choice('backends', 'unknown'),
    'selected_gpu': choice(
      'devices',
      choice('backends', 'unknown') == 'cpu' ? 'none' : 'unknown',
    ),
    'gpu_usability': details['gpu_usability'] ?? 'not_checked',
    'model_capabilities': 'not_checked',
    'inference': 'not_checked',
    'device_probe': ?devices,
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
    this.backendFiles = const {},
    this.backendDependencies = const {},
  });

  /// Whether the manifest declares an app-linked runtime.
  final bool linkedInProcess;

  /// Allowlisted asset IDs and their private local paths.
  final Map<String, String> files;

  /// Backend module families in the manifest.
  final List<String> backends;

  /// Declared paths of the modules eligible for device probing.
  final Map<String, List<String>> backendFiles;

  /// Declared sidecars needed only when opening an optional backend module.
  final Map<String, String> backendDependencies;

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
  final backendFiles = <String, List<String>>{};
  final backendDependencies = <String, String>{};
  if (runtime == 'llama_cpp') {
    for (final id in entries.keys.whereType<String>()) {
      if (!id.startsWith('package:llamadart/')) continue;
      final name = id.split('/').last;
      if (windows &&
          RegExp(
            r'^(?:cudart|cublas(?:lt)?|ggml-blas-dep|(?:lib)?openblas)(?:64)?(?:[_-]?\d+)?$',
            caseSensitive: false,
          ).hasMatch(name)) {
        final candidate = file(id);
        if (candidate != null) backendDependencies[name] = candidate;
      }
      if (!name.startsWith('ggml-')) continue;
      final backend = describeNativeLibrary(name).backend;
      if (!nativeDiagnosticBackends.contains(backend)) continue;
      final candidate = file(id);
      if (candidate == null) continue;
      backends.add(backend!);
      if (nativeDiagnosticDeviceModules.contains(backend)) {
        (backendFiles[backend] ??= []).add(candidate);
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
    backendFiles: backendFiles,
    backendDependencies: backendDependencies,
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
  Duration? timeout,
  bool probeDevices = false,
  Completer<void>? cancellation,
}) async {
  final elapsed = Stopwatch()..start();
  final deadline = timeout ?? Duration(seconds: probeDevices ? 20 : 30);
  Duration? nativeStartedAt;
  if (!nativeDiagnosticRuntimes.contains(runtime)) {
    throw ArgumentError('Unknown runtime');
  }
  Duration remaining() {
    if (cancellation?.isCompleted == true) {
      throw const NativeDiagnosticInterrupted();
    }
    final left = switch (nativeStartedAt) {
      final startedAt? => deadline - (elapsed.elapsed - startedAt),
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
      if (probeDevices) 'probe_devices': true,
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
      readNativeDiagnosticFile(output, probeDevices ? 32 * 1024 : 8192),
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
    final details = payload['details'];
    if (payload.keys.join(',') !=
            'runtime,nonce,code,phase,marker,source,details' ||
        !isNativeDiagnosticDetails(details) ||
        ((details as Map).containsKey('device_probe') &&
            (!probeDevices ||
                !const {
                  'SURFACE_OBSERVED',
                  'LINKED_IN_PROCESS',
                }.contains(payload['code']))) ||
        (probeDevices &&
            payload['code'] == 'SURFACE_OBSERVED' &&
            (!details.containsKey('device_probe') || phase != 'complete'))) {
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
  if (input.containsKey('device_probe') != input.containsKey('gpu_usability')) {
    return false;
  }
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
      'device_probe' => isNativeDiagnosticDeviceProbe(entry.value),
      'gpu_usability' => const {
        'available',
        'unavailable',
        'unknown',
        'not_checked',
      }.contains(entry.value),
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
  bool probeDevices = false,
  Completer<void>? cancellation,
  Future<Map<String, Object?>> Function(
        String runtime, {
        Duration? timeout,
        bool probeDevices,
        Completer<void>? cancellation,
      })
      check =
      runNativeDiagnostic,
  void Function(String)? onStart,
}) async {
  final results = <Map<String, Object?>>[];
  for (final name in runtime == null ? nativeDiagnosticRuntimes : [runtime]) {
    if (cancellation?.isCompleted == true) {
      throw const NativeDiagnosticInterrupted();
    }
    onStart?.call(name);
    results.add(
      await check(
        name,
        timeout: probeDevices ? null : const Duration(seconds: 15),
        probeDevices: probeDevices,
        cancellation: cancellation,
      ),
    );
  }
  return results;
}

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
  List<Map<String, Object?>> checks, {
  bool probeDevices = false,
}) {
  final json = setup.toJson();
  final checked = {for (final check in checks) check['runtime']};
  final seen = <Object?>{};
  return {
    ...json,
    'scope': probeDevices
        ? 'desktop_native_device_check'
        : 'desktop_native_check',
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
      if (probeDevices &&
          checks.any(
            (check) => const {
              'checked',
              'partial',
              'failed',
            }.contains((check['device_probe'] as Map?)?['status']),
          ))
        'gpu_usability': 'checked',
    },
    'remediation': [
      for (final message in json['remediation'] as List) message,
      for (final check in checks)
        if (seen.add(check['code']))
          {'code': check['code'], 'hint': check['remediation']},
      if (probeDevices)
        for (final check in checks)
          for (final reason in nativeDiagnosticDeviceReasons(
            check['device_probe'],
          ))
            if (nativeDiagnosticShowDeviceFix(check, reason) &&
                seen.add(reason))
              {
                'code': reason,
                'hint': nativeDiagnosticDeviceAdvice[reason]!.$2,
              },
    ],
    'native_checks': probeDevices
        ? [
            for (final check in checks)
              {
                ...check,
                if (!check.containsKey('device_probe'))
                  'device_probe': nativeDiagnosticDeviceResult(
                    status: check['phase'] == 'devices'
                        ? 'failed'
                        : 'not_checked',
                    usability: 'not_checked',
                  )['device_probe'],
              },
          ]
        : checks,
  };
}

/// Backend modules that the child may attempt to register.
const nativeDiagnosticDeviceModules = {
  'cpu',
  'blas',
  'cuda',
  'hip',
  'vulkan',
  'opencl',
};
const _deviceBackends = {...nativeDiagnosticDeviceModules, 'metal', 'gpu'};

/// Device filters whose presence alone can be reported.
const nativeDiagnosticDeviceEnvFilters = {
  'CUDA_VISIBLE_DEVICES',
  'GGML_METAL_DEVICES',
  'GGML_VK_VISIBLE_DEVICES',
  'HIP_VISIBLE_DEVICES',
  'ROCR_VISIBLE_DEVICES',
  'SD_VK_DEVICE',
};

/// Runtime dependencies of the published Linux HIP module.
const nativeDiagnosticRocmDependencies = {
  'libamdhip64.so.6',
  'libhipblas.so.2',
  'librocblas.so.4',
};

/// Privacy-safe descriptions and remedies for device observations.
const nativeDiagnosticDeviceAdvice = <String, (String, String)>{
  'VULKAN_LOADER_MISSING': (
    'The Vulkan loader could not be opened.',
    'Install a Vulkan GPU driver and the system Vulkan loader, or use CPU.',
  ),
  'VULKAN_DRIVER_UNAVAILABLE': (
    'The Vulkan loader could not list devices. GPU usability is unknown.',
    'Check the GPU vendor’s Vulkan driver installation.',
  ),
  'VULKAN_SOFTWARE_ONLY': (
    'Only software Vulkan adapters were found.',
    'Install the GPU vendor’s hardware Vulkan driver.',
  ),
  'VULKAN_SOFTWARE_ADAPTER_SKIPPED': (
    'This software Vulkan adapter is skipped.',
    'Use a hardware Vulkan driver for GPU acceleration.',
  ),
  'GPU_VISIBILITY_FILTER': (
    'A device visibility filter hides the GPUs for this backend.',
    'Unset the reported visibility filter to make those devices available.',
  ),
  'VULKAN_FILTER_INDEX_NOT_FOUND': (
    'The Vulkan visibility filter refers to an index that matches no device.',
    'Unset GGML_VK_VISIBLE_DEVICES or set it to an index the Vulkan loader reports.',
  ),
  'VULKAN_ADAPTER_HIDDEN_BY_FILTER': (
    'The Vulkan visibility filter hides this adapter from the runtime.',
    'Unset GGML_VK_VISIBLE_DEVICES to make the adapter visible.',
  ),
  'VULKAN_NO_HARDWARE_DEVICE': (
    'The Vulkan loader reported no physical devices.',
    'Install a supported GPU driver or use CPU.',
  ),
  'VULKAN_DEVICE_REQUIREMENTS_NOT_MET': (
    'No Vulkan device met this backend’s requirements.',
    'Check the requirements for the GPU and driver, or use CPU.',
  ),
  'VULKAN_BELOW_1_2': (
    'llama.cpp needs Vulkan 1.2 from both the GPU driver and the loader.',
    'Update the Vulkan driver and loader, or use CPU.',
  ),
  'MACOS_X64_METAL_DEFAULT_CPU': (
    'macOS x64 defaults to CPU because Metal can return incorrect output on Intel Macs with AMD GPUs.',
    'Run natively on Apple silicon or explicitly request a GPU.',
  ),
  'PLATFORM_DEFAULT_CPU': (
    'LiteRT-LM defaults to CPU on this platform.',
    'Pass ComputeDevice.gpu to opt into the GPU backend.',
  ),
  'GPU_BACKEND_UNAVAILABLE_ON_ABI': (
    'This LiteRT-LM build exposes only the CPU backend.',
    'Use CPU or choose a runtime that supports a GPU on this architecture.',
  ),
  'BACKEND_NOT_BUNDLED': (
    'This build contains no bundled GPU backend.',
    'Enable a supported GPU backend in the native assets hook and rebuild.',
  ),
  'CUDA_RUNTIME_MISSING': (
    'A CUDA dependency could not be loaded.',
    'Install the NVIDIA driver and matching CUDA runtime, or rebuild without CUDA.',
  ),
  'ROCM_RUNTIME_MISSING': (
    'A ROCm dependency could not be loaded.',
    'Install a matching ROCm runtime or rebuild without HIP.',
  ),
  'BACKEND_MODULE_LOAD_FAILED': (
    'A bundled backend module failed to initialize.',
    'Check the driver and runtime dependencies for the affected backend.',
  ),
  'OPENCL_ADRENO_750_REFUSED': (
    'llama.cpp refuses OpenCL on Adreno 750 because its kernels can produce incorrect output.',
    'Use CPU or another backend.',
  ),
  'NO_GPU_DEVICE_FOUND': (
    'The loaded backends reported no usable GPU devices.',
    'Check the GPU drivers and visibility filters, or use CPU.',
  ),
  'MACOS_OS_TOO_OLD': (
    'LiteRT-LM requires macOS 14 or newer on Apple silicon.',
    'Upgrade macOS or use llama.cpp.',
  ),
  'DEVICE_PROBE_UNSUPPORTED': (
    'Model-free device enumeration is unavailable for this runtime configuration.',
    'Check GPU startup with the intended model and runtime.',
  ),
  'DEVICE_PROBE_FAILED': (
    'Device enumeration could not complete. GPU usability is unknown.',
    'Check the installed runtime and driver, then retry.',
  ),
  'DUPLICATE_OF_SELECTED_DEVICE': (
    'Another entry represents the same physical device.',
    'No action needed.',
  ),
  'GPU_CHOICE_DEPENDS_ON_MEMORY': (
    'stable-diffusion.cpp chooses the device at model load based on available memory and the runtime configuration.',
    'Check device selection with the intended model.',
  ),
};

final _deviceSlot = RegExp(
  r'^(?:(?:MTL|Metal|Vulkan(?:Adapter)?|CUDA|HIP|ROCm|OpenCL|GPUOpenCL|CPU|BLAS)[0-9]{1,3}|BLAS|GPUOpenCL)$',
  caseSensitive: false,
);
final _deviceName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9 ._()+,\[\]-]{0,127}$');
final _deviceIdentifier = RegExp(
  r'[0-9a-f]{16,}|[0-9]{10,}|[0-9a-f]{8}[- .][0-9a-f]{4}[- .][0-9a-f]{4}[- .][0-9a-f]{4}[- .][0-9a-f]{12}',
  caseSensitive: false,
);
final _deviceHostname = RegExp(
  r'\b[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,63}\b',
);
final _singleDeviceName = RegExp(
  r'^(?:gfx[0-9a-f]{3,5}|Mali-[A-Z][0-9]+|Adreno[0-9]+|llvmpipe|softpipe|SwiftShader)$',
  caseSensitive: false,
);
final _vulkanVersion = RegExp(r'^[0-9]{1,3}\.[0-9]{1,3}$');

bool _matchesEntire(RegExp expression, Object? value) =>
    value is String && expression.firstMatch(value)?.end == value.length;

/// Validates a device slot before it crosses the diagnostic boundary.
bool isNativeDiagnosticDeviceSlot(Object? value) =>
    _matchesEntire(_deviceSlot, value);

/// Allows printable device names without paths or identifying values.
bool isNativeDiagnosticDeviceName(Object? value) =>
    value is String &&
    value.length <= 128 &&
    _matchesEntire(_deviceName, value.replaceAll(' w/ ', ' w ')) &&
    value.trim() == value &&
    !value.contains('  ') &&
    !_deviceIdentifier.hasMatch(value) &&
    !_deviceHostname.hasMatch(value) &&
    (value.contains(' ') || _matchesEntire(_singleDeviceName, value));

/// Validates a short Vulkan major and minor version.
bool isNativeDiagnosticVulkanVersion(Object? value) =>
    _matchesEntire(_vulkanVersion, value);

/// Drops unreported or invalid driver memory readings.
int? nativeDiagnosticMemoryBytes(int value) =>
    value > 0 && value <= 1 << 50 ? value : null;

/// Validates the device report before any child data is published.
bool isNativeDiagnosticDeviceProbe(Object? input) {
  bool shape(Object? value, List<String> fields) =>
      value is Map &&
      value.length == fields.length &&
      fields.every(value.containsKey);
  bool listOf(Object? value, bool Function(Object?) valid, int limit) =>
      value is List && value.length <= limit && value.every(valid);
  bool memory(Object? value) =>
      value == null ||
      (value is int && nativeDiagnosticMemoryBytes(value) != null);
  bool version(Object? value) =>
      value == null || isNativeDiagnosticVulkanVersion(value);
  bool reason(Object? value) =>
      value == null || nativeDiagnosticDeviceAdvice.containsKey(value);
  bool device(Object? value) {
    if (!shape(value, const [
      'backend',
      'slot',
      'name',
      'type',
      'usable',
      'selected_by_default',
      'reason',
      'memory_total_bytes',
      'memory_free_bytes',
      'vulkan_api_version',
      'vulkan_loader_version',
    ])) {
      return false;
    }
    final map = value as Map;
    return _deviceBackends.contains(map['backend']) &&
        isNativeDiagnosticDeviceSlot(map['slot']) &&
        (map['name'] == null || isNativeDiagnosticDeviceName(map['name'])) &&
        const {
          'gpu',
          'integrated_gpu',
          'accelerator',
          'software',
          'unknown',
        }.contains(map['type']) &&
        (map['usable'] == null || map['usable'] is bool) &&
        map['selected_by_default'] is bool &&
        reason(map['reason']) &&
        memory(map['memory_total_bytes']) &&
        memory(map['memory_free_bytes']) &&
        version(map['vulkan_api_version']) &&
        version(map['vulkan_loader_version']);
  }

  bool failure(Object? value) {
    if (!shape(value, const ['backend', 'code', 'missing_dependency'])) {
      return false;
    }
    final map = value as Map;
    return _deviceBackends.contains(map['backend']) &&
        nativeDiagnosticDeviceAdvice.containsKey(map['code']) &&
        (map['missing_dependency'] == null ||
            const {
              'vulkan-1.dll',
              'libvulkan.so.1',
              'nvcuda.dll',
              'libcuda.so.1',
            }.contains(map['missing_dependency']) ||
            nativeDiagnosticRocmDependencies.contains(
              map['missing_dependency'],
            ) ||
            isNativeDiagnosticDependency(map['missing_dependency']));
  }

  if (!shape(input, const [
    'status',
    'available_backends',
    'default_selection',
    'gpu_reason',
    'devices',
    'backend_failures',
    'env_filters_set',
  ])) {
    return false;
  }
  final probe = input as Map;
  final selection = probe['default_selection'];
  if (!shape(selection, const [
    'backends',
    'devices',
    'reason',
    'model_dependent',
  ])) {
    return false;
  }
  final defaults = selection as Map;
  if (!const {
        'checked',
        'partial',
        'unsupported',
        'failed',
        'not_checked',
      }.contains(probe['status']) ||
      !listOf(
        probe['available_backends'],
        _deviceBackends.contains,
        _deviceBackends.length,
      ) ||
      !listOf(probe['devices'], device, 32) ||
      !listOf(probe['backend_failures'], failure, 8) ||
      !listOf(
        probe['env_filters_set'],
        nativeDiagnosticDeviceEnvFilters.contains,
        nativeDiagnosticDeviceEnvFilters.length,
      ) ||
      !reason(probe['gpu_reason']) ||
      !listOf(
        defaults['backends'],
        (value) => _deviceBackends.contains(value) || value == 'unknown',
        _deviceBackends.length,
      ) ||
      !listOf(defaults['devices'], isNativeDiagnosticDeviceSlot, 32) ||
      !reason(defaults['reason']) ||
      defaults['model_dependent'] is! bool) {
    return false;
  }
  bool distinct(List values) => values.toSet().length == values.length;
  final slots = defaults['devices'] as List;
  final backends = defaults['backends'] as List;
  final devices = (probe['devices'] as List).cast<Map>();
  final filterNames = (probe['env_filters_set'] as List).cast<String>();
  return distinct(probe['available_backends'] as List) &&
      distinct(backends) &&
      distinct(slots) &&
      distinct(filterNames) &&
      filterNames.join(',') == (filterNames.toList()..sort()).join(',') &&
      distinct(devices.map((device) => device['slot']).toList()) &&
      devices.every(
        (device) =>
            device['selected_by_default'] == slots.contains(device['slot']) &&
            (device['selected_by_default'] != true ||
                backends.contains(device['backend'])),
      ) &&
      slots.every((slot) => devices.any((device) => device['slot'] == slot));
}

/// Builds the device extension to the internal result envelope.
Map<String, Object?> nativeDiagnosticDeviceResult({
  required String status,
  required String usability,
  List<String> available = const [],
  List<String> selectedBackends = const [],
  List<String> selectedSlots = const [],
  String? selectionReason,
  bool modelDependent = false,
  String? gpuReason,
  List<Map<String, Object?>> devices = const [],
  List<Map<String, Object?>> failures = const [],
  List<String> filters = const [],
}) => {
  'gpu_usability': usability,
  'device_probe': {
    'status': status,
    'available_backends': available,
    'default_selection': {
      'backends': selectedBackends,
      'devices': selectedSlots,
      'reason': selectionReason,
      'model_dependent': modelDependent,
    },
    'gpu_reason': gpuReason,
    'devices': devices,
    'backend_failures': failures,
    'env_filters_set': filters,
  },
};

/// Lists the reason codes that describe the reported selection and failures.
Iterable<String> nativeDiagnosticDeviceReasons(Object? input) sync* {
  if (input is! Map) return;
  if (input['gpu_reason'] case final String reason) yield reason;
  if ((input['default_selection'] as Map)['reason'] case final String reason) {
    yield reason;
  }
  for (final failure in (input['backend_failures'] as List).cast<Map>()) {
    if (failure['backend'] != 'blas' && failure['backend'] != 'cpu') {
      yield failure['code'] as String;
    }
  }
}

/// Suppresses GPU opt-in advice when known driver problems block validation.
bool nativeDiagnosticShowDeviceFix(Map<String, Object?> check, String reason) =>
    reason != 'PLATFORM_DEFAULT_CPU' ||
    check['gpu_usability'] != 'unavailable' &&
        (check['device_probe'] as Map?)?['gpu_reason'] !=
            'VULKAN_DRIVER_UNAVAILABLE';
