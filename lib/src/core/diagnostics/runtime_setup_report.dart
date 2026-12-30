import '../exceptions.dart';
import 'runtime_setup_report_stub.dart'
    if (dart.library.io) '../../platform/io/runtime_setup_report_io.dart'
    as platform;

part 'runtime_setup_mobile_report.dart';

/// A runtime publication policy and, on mobile, its setup observations.
final class LlamaRuntimeSetupRuntime {
  LlamaRuntimeSetupRuntime._(
    this.name,
    this.expectedReleaseTag,
    this.publication, {
    MobileRuntimeObservation? mobile,
    List<LlamaRuntimeSetupIssue> issues = const [],
  }) : _mobile = mobile,
       issues = List.unmodifiable(issues);

  final MobileRuntimeObservation? _mobile;

  /// Runtime family identifier.
  final String name;

  /// Release tag expected by this package; custom overrides can differ.
  final String expectedReleaseTag;

  /// `published`, `unavailable`, or `unknown` for the host OS/ABI.
  final String publication;

  /// Core load and ABI result. Desktop metadata leaves it `not_checked`.
  String get status => _mobileStatus(_mobile, issues);

  /// Stable machine-readable outcome of the core load and ABI checks.
  String get loadCode => _mobile?.code ?? 'NOT_CHECKED';

  /// Observed native library packaging. `not_installed` means an inspected
  /// installation did not contain the runtime, and `unknown` means packaging
  /// could not be determined.
  String get packaging => _mobile?.packaging ?? 'not_checked';

  /// Default backend policy for an admitted runtime, where known.
  String? get defaultBackend => _mobile?.defaultBackend;

  /// Backend modules observed in the Android app inventory or native directory.
  List<String> get bundledBackends => _mobile?.bundledBackends ?? const [];

  /// Observed GPU route eligibility, or `unknown` when it cannot be checked.
  String get gpuUsability => _mobile?.gpuUsability ?? 'not_checked';

  /// Model-free GPU observations from an opt-in mobile device probe.
  List<LlamaRuntimeSetupDevice> get devices => _mobile?.devices ?? const [];

  /// First supported Android llama.cpp CPU variant among the checked modules.
  /// `unknown` means the variant could not be verified.
  String? get cpuVariant => _mobile?.cpuVariant;

  /// The admitted LiteRT-LM C API version, if checked.
  String? get cApiVersion => _mobile?.cApiVersion;

  /// Fixed setup findings and remediation.
  final List<LlamaRuntimeSetupIssue> issues;

  /// A stable, immutable publication-policy snapshot.
  Map<String, Object> toJson() => Map<String, Object>.unmodifiable({
    'name': name,
    'expected_release_tag': expectedReleaseTag,
    'publication': publication,
    if (_mobile == null) ...{
      'loaded_version': 'unknown',
      'native_loading': 'not_checked',
    },
  });
}

/// A bounded, model-free setup snapshot for the current Dart process.
///
/// Desktop reports contain publication metadata. Android and iOS reports
/// include native library and ABI observations and default-backend policies.
final class LlamaRuntimeSetupReport {
  LlamaRuntimeSetupReport._({
    required this.operatingSystem,
    required this.operatingSystemVersion,
    required this.architecture,
    required this.dartVersion,
    required this.packageVersion,
    required List<LlamaRuntimeSetupRuntime> runtimes,
    required Map<String, bool> overrides,
    required this.scope,
    required this.isSimulator,
    required this.androidApiLevel,
  }) : runtimes = List.unmodifiable(runtimes),
       overrides = Map.unmodifiable(overrides);

  /// Version of the JSON report contract.
  int get schemaVersion => 1;

  /// Normalized host OS, or `unknown`.
  final String operatingSystem;

  /// `desktop_process_setup`, `mobile_app_setup`, or `mobile_app_device_setup`.
  final String scope;

  bool get _mobile => scope != 'desktop_process_setup';

  /// Whether the app is running on an iOS simulator, or null elsewhere.
  final bool? isSimulator;

  /// Android's API level when known, or null elsewhere.
  final int? androidApiLevel;

  /// Numeric OS version, including the Windows build number when available.
  ///
  /// On Linux this is the numeric kernel release. Unrecognized versions are
  /// reported as `unknown`.
  final String operatingSystemVersion;

  /// ABI architecture (`arm64`, `x64`, `arm`, `ia32`, or `unknown`).
  final String architecture;

  /// Dart SDK version without build paths or host details.
  final String dartVersion;

  /// This package's own pubspec version, or `unknown` when unavailable.
  final String packageVersion;

  /// Pinned publication policies, in stable runtime-family order.
  final List<LlamaRuntimeSetupRuntime> runtimes;

  /// Allowlisted native override names and set/unset presence only.
  final Map<String, bool> overrides;

  /// A stable, deeply immutable JSON-compatible snapshot.
  Map<String, Object> toJson() => Map<String, Object>.unmodifiable({
    'schema_version': schemaVersion,
    'scope': scope,
    'host': Map<String, Object>.unmodifiable({
      'os': operatingSystem,
      'os_version': operatingSystemVersion,
      'architecture': architecture,
      'dart_version': dartVersion,
      'llamadart_version': packageVersion,
      'flutter_version': 'unknown',
      if (isSimulator case final simulator?)
        'environment': simulator ? 'simulator' : 'device',
      'android_api_level': ?androidApiLevel,
    }),
    'publication_policy': List<Map<String, Object>>.unmodifiable(
      runtimes.map((runtime) => runtime.toJson()),
    ),
    'overrides': Map<String, String>.unmodifiable({
      for (final entry in overrides.entries)
        entry.key: entry.value ? 'set' : 'unset',
    }),
    if (_mobile)
      'runtime_checks': List.unmodifiable([
        for (final runtime in runtimes)
          _mobileCheckJson(runtime, scope == 'mobile_app_device_setup'),
      ]),
    'observations': _mobile
        ? _mobileObservations
        : const <String, String>{
            'emitted_libraries': 'not_checked',
            'selected_backend': 'unknown',
            'selected_gpu': 'unknown',
            'gpu_usability': 'not_checked',
            'model_capabilities': 'not_checked',
            'inference': 'not_checked',
            'flutter_app_device_browser': 'not_checked',
          },
    'remediation': _mobile
        ? _mobileRemediation(runtimes)
        : const <Map<String, String>>[
            {
              'code': 'POLICY_ONLY',
              'hint':
                  'Published bundle policy is not proof of emitted or loaded assets; custom overrides can differ.',
            },
            {
              'code': 'RUNTIME_UNCHECKED',
              'hint':
                  'Validate the intended app with its model and backend separately.',
            },
          ],
  });

  /// Concise human-readable output using only the report's sanitized fields.
  String toText() => _mobile
      ? _mobileText(this)
      : [
          'llamadart setup report (schema $schemaVersion; runtime not verified)',
          'Host: $operatingSystem $operatingSystemVersion / $architecture',
          'Dart: $dartVersion; llamadart: $packageVersion; Flutter: unknown',
          for (final runtime in runtimes)
            '${runtime.name}: expected ${runtime.expectedReleaseTag}; publication ${runtime.publication}; native loading not_checked',
          for (final entry in overrides.entries)
            '${entry.key}: ${entry.value ? 'set' : 'unset'}',
          'Backend: unknown; GPU, emitted libraries, model and inference: not_checked',
          'POLICY_ONLY: Custom overrides can differ from pinned publication policy.',
          'RUNTIME_UNCHECKED: Validate the intended app/model/backend separately.',
        ].join('\n');
}

/// Collects a model-free setup report on desktop, Android or iOS.
///
/// Desktop reports contain host and publication metadata. Mobile reports
/// check core library loading, ABI and packaging without initializing GPU
/// drivers by default. Set [probeDevices] in a mobile app to opt into Vulkan
/// observation on Android or llama.cpp and Stable Diffusion Metal observation
/// on physical iOS. This may start a GPU driver in the app process. No model
/// is opened.
/// On desktop use `dart run llamadart:doctor --check --devices` instead.
/// Throws [LlamaUnsupportedException] on Web and unsupported native hosts.
/// A Dart build hook may prepare native assets before this function starts.
Future<LlamaRuntimeSetupReport> collectLlamaRuntimeSetupReport({
  bool probeDevices = false,
}) => platform.collectRuntimeSetupReport(probeDevices: probeDevices);

/// Internal construction boundary, outside the app export. Raw host metadata is
/// normalized before it can enter either renderer.
LlamaRuntimeSetupReport buildRuntimeSetupReport({
  required String os,
  required String osVersion,
  required String architecture,
  required String dartVersion,
  required String packageVersion,
  required List<({String name, String tag, String publication})> policies,
  required Map<String, String> environment,
  List<MobileRuntimeObservation>? mobileChecks,
  bool? isSimulator,
  int? androidApiLevel,
  bool probeDevices = false,
}) => LlamaRuntimeSetupReport._(
  operatingSystem:
      const {'macos', 'linux', 'windows', 'android', 'ios'}.contains(os)
      ? os
      : 'unknown',
  operatingSystemVersion: normalizeSetupOsVersion(osVersion),
  architecture: const {'arm64', 'x64', 'arm', 'ia32'}.contains(architecture)
      ? architecture
      : 'unknown',
  dartVersion: normalizeSetupVersion(dartVersion),
  packageVersion: normalizeSetupVersion(packageVersion),
  scope: mobileChecks == null
      ? 'desktop_process_setup'
      : probeDevices
      ? 'mobile_app_device_setup'
      : 'mobile_app_setup',
  isSimulator: os == 'ios' ? isSimulator : null,
  androidApiLevel:
      os == 'android' &&
          androidApiLevel != null &&
          androidApiLevel >= 21 &&
          androidApiLevel <= 99
      ? androidApiLevel
      : null,
  runtimes: [
    for (final (index, policy) in policies.indexed)
      LlamaRuntimeSetupRuntime._(
        const {
              'llama_cpp',
              'litert_lm',
              'stable_diffusion',
            }.contains(policy.name)
            ? policy.name
            : 'unknown',
        normalizeSetupVersion(policy.tag, releaseTag: true),
        const {'published', 'unavailable'}.contains(policy.publication)
            ? policy.publication
            : 'unknown',
        mobile: mobileChecks?[index],
        issues: mobileChecks == null
            ? const []
            : _mobileIssues(mobileChecks[index], os, policy.name),
      ),
  ],
  overrides: {
    for (final name in const [
      'LLAMADART_NATIVE_LIB_DIR',
      'LLAMADART_BACKEND_MODULE_DIR',
      'LLAMADART_LITERT_LM_LIB_DIR',
    ])
      name: environment.containsKey(name),
  },
);

/// Retains only a bounded canonical numeric SDK/package/release version.
String normalizeSetupVersion(String value, {bool releaseTag = false}) {
  if (value.length > 128) return 'unknown';
  final pattern = releaseTag
      ? r'^v[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}(?:-[0-9]{1,6})?$'
      : r'^[0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}(?:-(?:dev|beta|rc)\.[0-9.]{1,24})?$';
  final match = RegExp(pattern).firstMatch(value);
  return match?.end == value.length ? value : 'unknown';
}

/// Retains only numeric components from recognized OS version strings.
String normalizeSetupOsVersion(String value) {
  if (value.length > 1024) return 'unknown';
  if (value.startsWith('Linux ')) {
    final match = RegExp(
      r'^Linux ([0-9]{1,6}(?:\.[0-9]{1,6}){1,3})(?:-\S+|\+\S*)? \S.*$',
    ).firstMatch(value);
    return match?.end == value.length ? match!.group(1)! : 'unknown';
  }
  if (value.startsWith('"')) {
    final match = RegExp(
      r'^"[^"\r\n\u2028\u2029]+" ([0-9]{1,6}\.[0-9]{1,6}) \(Build ([0-9]{1,6})\)$',
    ).firstMatch(value);
    return match?.end == value.length
        ? '${match!.group(1)}.${match.group(2)}'
        : 'unknown';
  }
  final match = RegExp(
    r'^(?:Version )?([0-9]{1,6}\.[0-9]{1,6}(?:\.[0-9]{1,6})?)(?: \(Build [a-zA-Z0-9]{1,24}\))?$',
  ).firstMatch(value);
  return match?.end == value.length ? match!.group(1)! : 'unknown';
}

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

/// Normalizes and validates a device description for a diagnostic report.
String? sanitizeNativeDiagnosticDeviceName(String? value) {
  final normalized = value
      ?.trim()
      .replaceAll('™', '(TM)')
      .replaceAll('®', '(R)')
      .replaceAll(RegExp(' +'), ' ');
  return isNativeDiagnosticDeviceName(normalized) ? normalized : null;
}

/// Validates a short Vulkan major and minor version.
bool isNativeDiagnosticVulkanVersion(Object? value) =>
    _matchesEntire(_vulkanVersion, value);

/// Drops unreported or invalid driver memory readings.
int? nativeDiagnosticMemoryBytes(int value) =>
    value > 0 && value <= 1 << 50 ? value : null;
