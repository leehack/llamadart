import 'dart:convert';

import 'package:llamadart/src/core/diagnostics/runtime_setup_report.dart';
import 'package:test/test.dart';

void main() {
  test(
    'mobile wire and text reports include bounded host and runtime facts',
    () {
      final report = _report('ios');
      final issue = report.runtimes.first.issues.first;
      expect(report.scope, 'mobile_app_setup');
      expect(report.isSimulator, isTrue);
      expect(issue.severity, LlamaRuntimeDiagnosticSeverity.degrades);
      final json = jsonDecode(jsonEncode(report.toJson())) as Map;
      expect(json['host'], containsPair('environment', 'simulator'));
      expect(json['host'], isNot(contains('android_api_level')));
      expect(json['observations'], containsPair('inference', 'not_checked'));
      final policy = (json['publication_policy'] as List).single as Map;
      expect(policy, isNot(contains('native_loading')));
      expect(policy, isNot(contains('loaded_version')));
      final runtimeChecks = json['runtime_checks'] as List;
      expect(
        runtimeChecks.single,
        containsPair('load_code', 'SURFACE_OBSERVED'),
      );
      expect(
        runtimeChecks.single,
        containsPair('gpu_usability', 'unavailable'),
      );
      expect((runtimeChecks.single as Map)['issues'], [
        containsPair('code', 'IOS_SIMULATOR_METAL_DISABLED'),
      ]);
      expect(report.toText(), contains('policy default cpu'));
      expect(report.toText(), contains('[IOS_SIMULATOR_METAL_DISABLED]'));
      expect(report.toText(), contains('Unchecked: GPU drivers'));
      expect(jsonEncode(json), isNot(contains('PRIVATE_UDID')));
      expect(report.toText(), isNot(contains('PRIVATE_UDID')));
      expect(
        _report('android').toJson()['host'],
        containsPair('android_api_level', 35),
      );
    },
  );

  test('mobile findings and wire snapshots are immutable', () {
    final report = _report('ios');
    final json = report.toJson();
    expect(() => json['scope'] = '', throwsUnsupportedError);
    final checks = json['runtime_checks'] as List;
    final check = checks.single as Map;
    expect(() => checks.clear(), throwsUnsupportedError);
    expect(() => check.clear(), throwsUnsupportedError);
    expect(() => report.runtimes.first.issues.clear(), throwsUnsupportedError);
    expect(
      () => report.runtimes.first.issues.first.toJson().clear(),
      throwsUnsupportedError,
    );
  });

  test('the opt-in snapshot includes immutable GPU observations', () {
    final device = buildRuntimeSetupDevice(
      slot: 'Vulkan0',
      backend: 'vulkan',
      type: 'integrated_gpu',
      name: 'Mali-G715',
      usable: true,
      vulkanApiVersion: '1.2',
      vulkanLoaderVersion: '1.3',
    );
    final report = _report('android', probeDevices: true, devices: [device]);
    final defaultReport = _report('android');
    expect(defaultReport.runtimes.single.devices, isEmpty);
    final defaultCheck =
        (defaultReport.toJson()['runtime_checks'] as List).single as Map;
    expect(defaultCheck, isNot(contains('devices')));
    expect(report.scope, 'mobile_app_device_setup');
    final checks = report.toJson()['runtime_checks'] as List;
    final devices = (checks.single as Map)['devices'] as List;
    expect(devices.single, {
      'slot': 'Vulkan0',
      'backend': 'vulkan',
      'name': 'Mali-G715',
      'type': 'integrated_gpu',
      'usable': true,
      'selected_by_default': false,
      'reason': null,
      'memory_total_bytes': null,
      'memory_free_bytes': null,
      'vulkan_api_version': '1.2',
      'vulkan_loader_version': '1.3',
    });
    expect(() => devices.clear(), throwsUnsupportedError);
    expect(() => (devices.single as Map).clear(), throwsUnsupportedError);
    expect(
      report.toText(),
      contains(
        'Vulkan0 (vulkan, integrated_gpu): Mali-G715; usable true; API 1.2; loader 1.3',
      ),
    );
  });

  test('Metal availability findings name the affected runtime', () {
    for (final (runtime, code, problem) in [
      ('llama_cpp', 'METAL_NO_DEVICES', 'llama.cpp reported no Metal GPU.'),
      (
        'stable_diffusion',
        'METAL_NO_DEVICES',
        'The image runtime reported no Metal GPU.',
      ),
      (
        'llama_cpp',
        'METAL_BACKEND_UNAVAILABLE',
        'llama.cpp has no registered Metal GPU backend.',
      ),
    ]) {
      final report = _report(
        'ios',
        runtime: runtime,
        isSimulator: false,
        probeDevices: true,
        limitations: [code],
      );
      final check = report.runtimes.single;
      expect(check.status, 'degraded');
      expect(check.gpuUsability, 'unavailable');
      final issue = check.issues.single;
      expect(issue.severity, LlamaRuntimeDiagnosticSeverity.degrades);
      expect(issue.code, code);
      expect(issue.problem, problem);
    }
  });

  test('Qualcomm Vulkan advice names OpenCL only for a supported Adreno', () {
    for (final eligible in [true, false]) {
      final report = _report(
        'android',
        probeDevices: true,
        limitations: [
          'ANDROID_QUALCOMM_VULKAN_REFUSED',
          if (!eligible) 'OPENCL_ADRENO_750_REFUSED',
        ],
        canTryAdrenoOpenCl: eligible,
      );
      final refusal = report.runtimes.single.issues.first;
      expect(refusal.code, 'ANDROID_QUALCOMM_VULKAN_REFUSED');
      expect(
        refusal.fix,
        eligible
            ? contains('GpuBackend.opencl')
            : 'Use the CPU backend on this device.',
      );
    }
  });
}

LlamaRuntimeSetupReport _report(
  String os, {
  String runtime = 'llama_cpp',
  bool isSimulator = true,
  bool probeDevices = false,
  List<LlamaRuntimeSetupDevice> devices = const [],
  List<String> limitations = const ['IOS_SIMULATOR_METAL_DISABLED'],
  bool canTryAdrenoOpenCl = false,
}) => buildRuntimeSetupReport(
  os: os,
  osVersion: '18.3',
  architecture: 'arm64',
  dartVersion: '3.13.1',
  packageVersion: '0.37.0',
  policies: [(name: runtime, tag: 'v1.2.0-3', publication: 'published')],
  environment: {'SIMULATOR_UDID': 'PRIVATE_UDID'},
  isSimulator: isSimulator,
  androidApiLevel: 35,
  probeDevices: probeDevices,
  mobileChecks: [
    (
      code: 'SURFACE_OBSERVED',
      packaging: 'in_process',
      defaultBackend: 'cpu',
      bundledBackends: [],
      gpuUsability: devices.isEmpty ? 'unavailable' : 'available',
      cpuVariant: null,
      cApiVersion: null,
      dependency: null,
      limitations: limitations,
      devices: List.unmodifiable(devices),
      canTryAdrenoOpenCl: canTryAdrenoOpenCl,
    ),
  ],
);
