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
}

LlamaRuntimeSetupReport _report(String os) => buildRuntimeSetupReport(
  os: os,
  osVersion: '18.3',
  architecture: 'arm64',
  dartVersion: '3.13.1',
  packageVersion: '0.37.0',
  policies: [(name: 'llama_cpp', tag: 'v1.2.0-3', publication: 'published')],
  environment: {'SIMULATOR_UDID': 'PRIVATE_UDID'},
  isSimulator: true,
  androidApiLevel: 35,
  mobileChecks: const [
    (
      code: 'SURFACE_OBSERVED',
      packaging: 'in_process',
      defaultBackend: 'cpu',
      bundledBackends: [],
      gpuUsability: 'unavailable',
      cpuVariant: null,
      cApiVersion: null,
      dependency: null,
      limitations: ['IOS_SIMULATOR_METAL_DISABLED'],
    ),
  ],
);
