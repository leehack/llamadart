import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:llamadart/src/platform/io/native_diagnostics.dart';

Future<void> main(List<String> arguments) async {
  final request = jsonDecode(await stdin.transform(utf8.decoder).join()) as Map;
  final mode = arguments.single;
  final output = File(request['output'] as String);
  final phase = File(request['phase'] as String);
  if (mode == 'never-starts') {
    await Future<void>.delayed(const Duration(seconds: 5));
    exitCode = 1;
    return;
  }
  if (mode == 'slow-start') {
    await Future<void>.delayed(const Duration(milliseconds: 650));
  }
  if (mode == 'misplaced-start') stdout.writeln('unrelated output');
  stdout.add(ascii.encode('llamadart-check-started\n'));
  await stdout.flush();
  final payload = <String, Object?>{
    'runtime': request['runtime'],
    'nonce': request['nonce'],
    'code': 'SURFACE_OBSERVED',
    'phase': 'complete',
    'marker': 'tts_v1',
    'source': 'local_manifest_declaration',
    'details': {
      'identity': {'admitted': true},
    },
  };
  const secret =
      'PRIVATE_DIAGNOSTIC_TOKEN /Users/private-user/key https://private.invalid/?token=SECRET \u001b[31m';
  switch (mode) {
    case 'fifo-result':
    case 'fifo-phase':
    case 'link-result':
    case 'link-phase':
      final destination = mode.endsWith('result') ? output.path : phase.path;
      final fifo = mode.startsWith('link') ? '$destination.pipe' : destination;
      final created = await Process.run('mkfifo', [fifo]);
      if (created.exitCode != 0) {
        exitCode = 1;
        return;
      }
      if (mode.startsWith('link')) await Link(destination).create(fifo);
      return;
    case 'hang':
      await phase.writeAsString('open');
      await Future<void>.delayed(const Duration(minutes: 5));
    case 'fail':
      stderr.writeln(secret);
      exitCode = 7;
      return;
    case 'phase-fail':
      await phase.writeAsString('open');
      stderr.writeln(secret);
      exitCode = 7;
      return;
    case 'stdout-only':
      stdout.writeln(jsonEncode(payload));
      return;
    case 'malformed':
      await output.writeAsString(secret);
      return;
    case 'oversized':
      await output.writeAsString(secret * 1000);
      return;
    case 'duplicate':
      await output.writeAsString(
        '{"runtime":"PRIVATE_DIAGNOSTIC_TOKEN",${jsonEncode(payload).substring(1)}',
      );
      return;
    case 'extra':
      payload['secret'] = secret;
    case 'unsafe-dependency':
      payload['details'] = {'missing_dependency': 'libusername_canary.so'};
    case 'unsafe-identity':
      payload['details'] = {
        'identity': {
          'compiled_backends': ['private-user'],
        },
      };
    case 'unsafe-os-error':
      payload['details'] = {'os_error': secret};
    case 'unsafe-version':
      payload['details'] = {'required_version': secret};
    case 'unsafe-core':
    case 'unsafe-backends':
    case 'unsafe-missing-files':
      payload['details'] = {
        'emitted_assets': {
          'core': [if (mode == 'unsafe-core') secret],
          'backends': [if (mode == 'unsafe-backends') secret],
          'missing_files': [if (mode == 'unsafe-missing-files') secret],
        },
      };
    case 'non-admitted':
      payload['details'] = {
        'identity': {'admitted': false},
      };
    case 'wrong-nonce':
      payload['nonce'] = secret;
    case 'wrong-runtime':
      payload['runtime'] = 'litert_lm';
    case 'inconsistent':
      payload['phase'] = 'open';
    case 'unknown-source':
      payload['source'] = secret;
    case 'flood':
      for (var i = 0; i < 3000; i++) {
        stdout.writeln(secret);
        stderr.writeln(secret);
      }
    case 'undeclared':
    case 'undeclared-hook-cache':
      payload
        ..['code'] = 'ASSET_NOT_DECLARED'
        ..['phase'] = 'declaration'
        ..['marker'] = 'not_checked';
      if (mode == 'undeclared-hook-cache') {
        payload['source'] = 'build_hook_cache';
      }
    case 'hook-cache':
      payload['source'] = 'build_hook_cache';
      if (request['runtime'] == 'litert_lm') {
        payload['marker'] = 'callback_v2_finish_v1';
      }
    case 'stable-diffusion-success':
      payload['marker'] = 'not_available';
    case 'devices-success':
    case 'devices-private':
      await phase.writeAsString('complete', flush: true);
      payload['details'] = {
        'identity': {'admitted': true},
        ...nativeDiagnosticDeviceResult(
          status: 'checked',
          usability: 'available',
          available: ['cpu', 'metal'],
          selectedBackends: ['metal'],
          selectedSlots: ['MTL0'],
          devices: [
            {
              'backend': 'metal',
              'slot': 'MTL0',
              'name': mode == 'devices-private'
                  ? '/private/PRIVATE_DEVICE_CANARY'
                  : 'Apple M4 Max',
              'type': 'gpu',
              'usable': true,
              'selected_by_default': true,
              'reason': null,
              'memory_total_bytes': null,
              'memory_free_bytes': null,
              'vulkan_api_version': null,
              'vulkan_loader_version': null,
            },
          ],
        ),
      };
    case 'success':
      break;
  }
  await output.writeAsString(jsonEncode(payload), flush: true);
}
