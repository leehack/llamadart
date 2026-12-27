@Tags(['local-only', 'e2e'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:llamadart/llamadart.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('reports mobile setup before and after GPU opt-in', (_) async {
    expect(Platform.isAndroid || Platform.isIOS, isTrue);

    final passive = await collectLlamaRuntimeSetupReport();
    debugPrint(passive.toText());
    expect(passive.scope, 'mobile_app_setup');
    expect(passive.runtimes.expand((runtime) => runtime.devices), isEmpty);

    final probed = await collectLlamaRuntimeSetupReport(probeDevices: true);
    debugPrint(probed.toText());
    expect(probed.scope, 'mobile_app_device_setup');
    expect(probed.operatingSystem, Platform.operatingSystem);
    final [llama, lite, image] = probed.runtimes;
    expect(llama.loadCode, 'SURFACE_OBSERVED');
    expect(lite.devices, isEmpty);
    if (Platform.isAndroid) {
      expect(llama.defaultBackend, 'cpu');
      expect(
        llama.devices.map((device) => device.backend),
        everyElement('vulkan'),
      );
      expect(
        llama.devices.map((device) => device.selectedByDefault),
        everyElement(false),
      );
      expect(image.devices, isEmpty);
    } else {
      expect(llama.devices, isEmpty);
      if (probed.isSimulator == true) {
        expect(image.devices, isEmpty);
      } else {
        expect(
          llama.issues.map((issue) => issue.code),
          contains('DEVICE_PROBE_UNSUPPORTED'),
        );
        expect(
          image.devices.map((device) => device.backend),
          everyElement('metal'),
        );
      }
    }

    for (final report in [passive, probed]) {
      for (final text in [report.toText(), jsonEncode(report.toJson())]) {
        expect(
          text,
          isNot(
            contains(
              RegExp(
                r'/data/app/|/var/containers/|SIMULATOR_UDID|dlopen failed',
              ),
            ),
          ),
        );
      }
    }
    binding.reportData = {
      'passive_report': passive.toJson(),
      'device_report': probed.toJson(),
    };
  });
}
