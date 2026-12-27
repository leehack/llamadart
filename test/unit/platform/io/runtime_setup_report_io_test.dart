@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:llamadart/llamadart.dart';
import 'package:llamadart/src/platform/io/runtime_setup_report_io.dart';
import 'package:test/test.dart';

import '../../../support/dart_script_snapshot.dart';

LlamaRuntimeSetupReport _host(String os, String abi) => buildDesktopSetupReport(
  os: os,
  osVersion: '1.2.3',
  abi: abi,
  dartVersion: '3.13.1 (stable) private-user',
  packageVersion: '0.16.2',
  environment: {},
);

void main() {
  late final String doctorSnapshot;
  late final String packagesOption;
  setUpAll(() async {
    doctorSnapshot = await compileDartScript('bin/doctor.dart');
    packagesOption =
        '--packages=${File('.dart_tool/package_config.json').absolute.path}';
  });

  Future<ProcessResult> runDoctor(
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) => Process.run(
    Platform.resolvedExecutable,
    ['--disable-dart-dev', packagesOption, doctorSnapshot, ...arguments],
    workingDirectory: workingDirectory,
    environment: environment,
  );

  test(
    'published, unavailable and unknown policies cover known desktop ABIs',
    () {
      for (final (os, abi, expected) in [
        ('macos', 'macos_arm64', ['published', 'published', 'published']),
        ('macos', 'macos_x64', ['published', 'unavailable', 'published']),
        ('linux', 'linux_arm64', ['published', 'published', 'published']),
        ('linux', 'linux_x64', ['published', 'published', 'published']),
        ('windows', 'windows_x64', ['published', 'published', 'published']),
        (
          'windows',
          'windows_arm64',
          ['published', 'unavailable', 'unavailable'],
        ),
        ('linux', 'linux_ia32', ['unavailable', 'unavailable', 'unavailable']),
        ('linux', 'linux_arm', ['unavailable', 'unavailable', 'unavailable']),
        (
          'windows',
          'windows_ia32',
          ['unavailable', 'unavailable', 'unavailable'],
        ),
        ('linux', 'linux_future', ['unknown', 'unknown', 'unknown']),
        ('future', 'linux_x64', ['unknown', 'unknown', 'unknown']),
        ('linux', 'windows_x64', ['unknown', 'unknown', 'unknown']),
      ]) {
        final report = _host(os, abi);
        expect(
          report.runtimes.map((runtime) => runtime.publication),
          expected,
          reason: '$os $abi',
        );
        expect(report.runtimes.map((runtime) => runtime.name), [
          'llama_cpp',
          'litert_lm',
          'stable_diffusion',
        ]);
        expect(report.runtimes.map((runtime) => runtime.expectedReleaseTag), [
          'v1.2.0-3',
          'v0.21.0-3',
          'v0.5.0-4',
        ]);
        expect(report.dartVersion, '3.13.1');
        expect(jsonEncode(report.toJson()), isNot(contains('private-user')));
      }
    },
  );

  test('IO rejects mobile and unknown hosts with typed guidance', () {
    for (final os in ['android', 'ios', 'future']) {
      expect(
        () => requireDesktopSetupHost(os),
        throwsA(isA<LlamaUnsupportedException>()),
      );
    }
  });

  test(
    'the IO collector dispatches Android and iOS before desktop metadata',
    () async {
      final expected = _host('macos', 'macos_arm64');
      for (final os in ['android', 'ios']) {
        for (final enabled in [true, false]) {
          final report = await collectRuntimeSetupReport(
            operatingSystem: os,
            probeDevices: enabled,
            collectMobile: ({bool probeDevices = false}) async {
              expect(probeDevices, enabled);
              return expected;
            },
          );
          expect(report, same(expected));
        }
      }
      expect(expected.toJson()['host'], isA<Map<String, Object>>());
    },
  );

  test('mobile device opt-in refuses desktop with doctor guidance', () async {
    for (final os in ['macos', 'linux', 'windows']) {
      await expectLater(
        collectRuntimeSetupReport(operatingSystem: os, probeDevices: true),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'doctor command',
            contains('dart run llamadart:doctor --check --devices'),
          ),
        ),
      );
    }
  });

  test(
    'the public API forwards device opt-in to the desktop refusal',
    () async {
      await expectLater(
        collectLlamaRuntimeSetupReport(probeDevices: true),
        throwsA(
          isA<LlamaUnsupportedException>().having(
            (error) => error.message,
            'doctor command',
            contains('--check --devices'),
          ),
        ),
      );
    },
    skip: !(Platform.isMacOS || Platform.isLinux || Platform.isWindows),
  );

  test(
    'collector resolves this package version from the package URI',
    () async {
      final library = await Isolate.resolvePackageUri(
        Uri.parse('package:llamadart/llamadart.dart'),
      );
      final expected = parseSetupPackageVersion(
        await File.fromUri(library!.resolve('../pubspec.yaml')).readAsString(),
      );
      expect(expected, isNot('unknown'));
      expect((await collectLlamaRuntimeSetupReport()).packageVersion, expected);
    },
  );

  test(
    'version origin never falls back to consuming app or current directory',
    () async {
      final directory = await Directory.systemTemp.createTemp('setup_origin_');
      addTearDown(() => directory.delete(recursive: true));
      final package = Directory.fromUri(directory.uri.resolve('package/'));
      await Directory.fromUri(
        package.uri.resolve('lib/'),
      ).create(recursive: true);
      await File.fromUri(
        directory.uri.resolve('pubspec.yaml'),
      ).writeAsString('name: consuming_app\nversion: 99.88.77\n');
      final pubspec = File.fromUri(package.uri.resolve('pubspec.yaml'));
      final library = package.uri.resolve('lib/llamadart.dart');
      expect(await readSetupPackageVersion(library), 'unknown');
      await pubspec.writeAsString('name: llamadart\nversion: 1.2.3\n');
      expect(await readSetupPackageVersion(library), '1.2.3');
      await pubspec.writeAsString('name: consuming_app\nversion: 99.88.77\n');
      expect(await readSetupPackageVersion(library), 'unknown');
      await pubspec.writeAsString(
        'name: llamadart\nversion: 1.2.3\n${'x' * 65536}',
      );
      expect(await readSetupPackageVersion(library), 'unknown');
      await pubspec.writeAsBytes([0xff, 0xff]);
      expect(await readSetupPackageVersion(library), 'unknown');
      expect(await readSetupPackageVersion(null), 'unknown');
      expect(
        await readSetupPackageVersion(Uri.parse('https://secret.example/')),
        'unknown',
      );

      final result = await runDoctor([
        '--json',
      ], workingDirectory: directory.path);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final report =
          jsonDecode(result.stdout as String) as Map<String, dynamic>;
      final ownVersion = parseSetupPackageVersion(
        await File('pubspec.yaml').readAsString(),
      );
      expect(report['host']['llamadart_version'], ownVersion);
      expect(report['host']['llamadart_version'], isNot('99.88.77'));
    },
  );

  test('invalid and secret-bearing package metadata becomes unknown', () {
    for (final raw in [
      'name: llamadart\nversion: /Users/private-user/token\n',
      'name: llamadart\nversion: https://private.example/?token=SECRET\n',
      'name: llamadart\nversion: 1.2.3\u001b[31m\n',
      'name: llamadart\nversion: 1.2.3\nversion: 4.5.6\n',
      'name: llamadart\nname: other\nversion: 1.2.3\n',
      'name: other\nversion: 1.2.3\n',
    ]) {
      expect(parseSetupPackageVersion(raw), 'unknown');
    }
  });

  test(
    'real CLI VM produces one JSON document with invalid native overrides',
    () async {
      const secret = 'PRIVATE_DOCTOR_CANARY';
      final result = await runDoctor(
        ['--json'],
        environment: {
          'LLAMADART_NATIVE_LIB_DIR': '/nonexistent/$secret',
          'LLAMADART_BACKEND_MODULE_DIR': r'C:\nonexistent\' + secret,
          'LLAMADART_LITERT_LM_LIB_DIR': r'\\missing\share\' + secret,
        },
      );
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stderr, isEmpty);
      final json = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      expect(json['schema_version'], 1);
      expect(json['overrides'], {
        'LLAMADART_NATIVE_LIB_DIR': 'set',
        'LLAMADART_BACKEND_MODULE_DIR': 'set',
        'LLAMADART_LITERT_LM_LIB_DIR': 'set',
      });
      expect((json['observations'] as Map)['selected_backend'], 'unknown');
      expect('${result.stdout}${result.stderr}', isNot(contains(secret)));
      expect(json['host']['flutter_version'], 'unknown');
    },
  );

  for (final (name, args) in [
    ('unknown option', ['--token=https://private.example/?secret=SECRET']),
    ('duplicate JSON option', ['--json', '--json']),
    ('devices without check', ['--devices']),
    ('duplicate devices option', ['--check', '--devices', '--devices']),
    ('extra help argument', ['--help', 'SECRET']),
  ]) {
    test('real CLI rejects $name without echoing arguments', () async {
      final result = await runDoctor(args);
      expect(result.exitCode, 64);
      expect(result.stdout, isEmpty);
      expect(result.stderr, 'doctor: invalid arguments. Use --help.\n');
    });
  }

  test('real CLI help explains build-hook preparation', () async {
    final help = await runDoctor(['--help']);
    expect(help.exitCode, 0);
    expect(help.stdout, contains('build hook can prepare/download assets'));
  });

  test(
    'check writes a structured failure and exits 2 for an ineligible host',
    () async {
      final result = await runDoctor([
        '--runtime',
        'llama_cpp',
        '--json',
        '--check',
      ]);
      expect(result.exitCode, 2);
      expect(result.stderr, isEmpty);
      final report = jsonDecode(result.stdout as String) as Map;
      expect(report['scope'], 'desktop_native_check');
      expect(
        (report['publication_policy'] as List).map(
          (policy) => policy['native_loading'],
        ),
        ['checked', 'not_checked', 'not_checked'],
      );
      expect(
        (report['native_checks'] as List).single,
        isNot(contains('device_probe')),
      );
      expect(report['observations']['gpu_usability'], 'not_checked');
      final deviceCheck = await runDoctor(['--check', '--devices', '--json']);
      expect(deviceCheck.exitCode, 2);
      expect(
        jsonDecode(deviceCheck.stdout as String)['scope'],
        'desktop_native_device_check',
      );
      final human = await runDoctor(['--check', '--runtime', 'llama_cpp']);
      expect(human.exitCode, 2);
      expect(human.stderr, isEmpty);
      expect(human.stdout, contains('FAILED  PROBE_HOST_UNAVAILABLE'));
      expect(human.stdout, isNot(contains('not_started')));

      expect(
        (report['native_checks'] as List).single,
        containsPair('code', 'PROBE_HOST_UNAVAILABLE'),
      );
    },
  );

  test(
    'real CLI human output states runtime verification is unchecked',
    () async {
      final human = await runDoctor([]);
      expect(human.exitCode, 0);
      expect(human.stdout, contains('runtime not verified'));
    },
  );
}
