@Tags(['local-only', 'e2e'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:llamadart/llamadart.dart';
import 'package:path_provider/path_provider.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('reports mobile setup before and after GPU opt-in', (_) async {
    expect(Platform.isAndroid || Platform.isIOS, isTrue);

    final passive = await collectLlamaRuntimeSetupReport();
    debugPrint(passive.toText());
    final probed = await collectLlamaRuntimeSetupReport(probeDevices: true);
    debugPrint(probed.toText());
    final passiveAfterProbe = Platform.isIOS
        ? await collectLlamaRuntimeSetupReport()
        : null;
    for (final report in [passive, probed, ?passiveAfterProbe]) {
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

    final passiveJson = passive.toJson();
    final data = {
      'passive_report': passiveJson,
      'device_report': probed.toJson(),
      if (passiveAfterProbe != null)
        'passive_report_after_probe': passiveAfterProbe.toJson(),
    };
    binding.reportData = data;
    final output = jsonEncode(data);
    final base = Platform.isAndroid
        ? (await getExternalStorageDirectory())!
        : await getApplicationDocumentsDirectory();
    final directory = Directory(
      '${base.path}/validation/runs/mobile-device-diagnostics',
    );
    await directory.create(recursive: true);
    await File('${directory.path}/report.json').writeAsString(output);

    expect(passive.scope, 'mobile_app_setup');
    expect(passive.runtimes.expand((runtime) => runtime.devices), isEmpty);
    final passiveChecks = (passiveJson['runtime_checks'] as List).cast<Map>();
    expect(passiveChecks, everyElement(isNot(contains('devices'))));
    if (passiveAfterProbe != null) {
      expect(jsonEncode(passiveAfterProbe.toJson()), jsonEncode(passiveJson));
    }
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
    } else if (probed.isSimulator == true) {
      expect(llama.devices, isEmpty);
      expect(
        llama.issues.map((issue) => issue.code),
        contains('IOS_SIMULATOR_METAL_DISABLED'),
      );
      expect(image.devices, isEmpty);
    } else {
      final passiveLlama = passive.runtimes.first;
      expect(passiveLlama.loadCode, 'SURFACE_OBSERVED');
      expect(passiveLlama.defaultBackend, 'metal');
      expect(passiveLlama.gpuUsability, 'unknown');
      expect(passiveLlama.issues, isEmpty);
      expect(llama.defaultBackend, 'metal');
      expect(llama.gpuUsability, 'available');
      expect(llama.devices, isNotEmpty);
      expect(
        llama.devices.map((device) => device.backend),
        everyElement('metal'),
      );
      expect(llama.devices.map((device) => device.usable), everyElement(true));
      expect(
        llama.devices.map((device) => device.slot),
        everyElement(matches(RegExp(r'^MTL[0-9]+$'))),
      );
      expect(
        llama.devices.where((device) => device.selectedByDefault),
        hasLength(1),
      );
      expect(
        llama.issues.map((issue) => issue.code),
        isNot(contains('DEVICE_PROBE_UNSUPPORTED')),
      );
      expect(
        image.devices.map((device) => device.backend),
        everyElement('metal'),
      );
    }
  });
}
