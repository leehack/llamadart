@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:llamadart/src/hook/native_bundle_config.dart';
import 'package:yaml/yaml.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

// The root test uses the canonical private report policy without resolving the
// independent package; the command boundary remains a model-free spy.
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/report.dart';
import '../../../tool/testing/validation/bundle.dart';
import '../../../tool/testing/validation/collect.dart';
import '../../../tool/testing/validation/image_profile.dart';
import '../../../tool/testing/validation/process.dart';
import '../../../tool/testing/validation/remote.dart';
import '../../../tool/testing/validation/runtime_bundle.dart';

class PreparedReporterSpy {
  PreparedReporterSpy(Directory scratch)
    : repository = Directory(p.join(scratch.path, 'prepared-reporter')) {
    final package = Directory(
      p.join(repository.path, 'packages/llamadart_validation'),
    );
    Directory(p.join(package.path, 'lib')).createSync(recursive: true);
    File(p.join(package.path, '.dart_tool/package_config.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'configVersion': 2,
          'packages': [
            {
              'name': 'llamadart_validation',
              'rootUri': '../',
              'packageUri': 'lib/',
            },
          ],
        }),
      );
  }

  final Directory repository;
  int calls = 0;

  Future<CommandResult> execute(
    String executable,
    List<String> args, {
    String? directory,
    Duration? timeout,
    Map<String, String>? environment,
  }) async {
    calls++;
    final package = p.join(repository.path, 'packages/llamadart_validation');
    expect(executable, Platform.resolvedExecutable);
    expect(directory, package);
    expect(
      args.first,
      '--packages=${p.join(package, '.dart_tool/package_config.json')}',
    );
    expect(args[1], 'bin/report.dart');
    expect(args, isNot(contains('pub')));
    expect(args, isNot(contains('run')));
    expect(
      args.length == 3 || (args.length == 5 && args[3] == '--native-log'),
      true,
    );
    final output = Directory(args[2]);
    final report = ValidationReport.parse(
      File(p.join(output.path, 'events.jsonl')).readAsStringSync(),
      nativeLog: args.length == 5 ? File(args[4]).readAsStringSync() : null,
    );
    File(
      p.join(output.path, 'results.json'),
    ).writeAsStringSync(jsonEncode(report.toJson()));
    return CommandResult(report.qualified ? 0 : 1, '', '');
  }
}

class OfflineOnlyProvider implements RemoteProvider {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError(
    'Offline replay called provider: ${invocation.memberName}',
  );
}

class FakeProvider implements RemoteProvider {
  int starts = 0;
  Completer<void>? pausePreflight;
  bool preflightFails = false;
  bool uncertainStart = false;
  bool collectionFails = false;
  bool cleanupVerified = true;
  bool successful = true;
  Map<String, dynamic>? statusOverride;
  bool checkpointBeforeFailure = false;
  void Function(RemotePlan)? onStart;
  final List<String> calls = [];
  final List<Object> statusErrors = [];
  Map<String, dynamic>? cleanupRemote;
  @override
  Future<Map<String, dynamic>> identify(
    RemotePlan plan,
    String remoteId,
  ) async {
    calls.add('identify');
    if (remoteId != 'matrix-one') throw StateError('Wrong identity');
    return {'matrix_id': remoteId};
  }

  @override
  Future<Map<String, dynamic>> preflight(RemotePlan plan) async {
    calls.add('preflight');
    await pausePreflight?.future;
    if (preflightFails) throw StateError('quota unavailable');
    return {};
  }

  @override
  Future<Map<String, dynamic>> start(
    RemotePlan plan,
    void Function(Map<String, dynamic>) checkpoint,
  ) async {
    calls.add('start');
    onStart?.call(plan);
    starts++;
    final remote = <String, dynamic>{'matrix_id': 'matrix-one'};
    if (checkpointBeforeFailure) checkpoint(remote);
    if (uncertainStart) throw TimeoutException('Lost response');
    checkpoint(remote);
    return remote;
  }

  @override
  Future<Map<String, dynamic>> status(
    RemotePlan plan,
    Map<String, dynamic> remote,
  ) async {
    calls.add('status');
    if (statusErrors.isNotEmpty) throw statusErrors.removeAt(0);
    if (statusOverride != null) return statusOverride!;
    return {
      'terminal': true,
      'state': 'FINISHED',
      'test_exit_code': successful ? 0 : 1,
      'matrix': {'outcomeSummary': successful ? 'SUCCESS' : 'FAILURE'},
    };
  }

  @override
  Future<void> collect(
    RemotePlan plan,
    Map<String, dynamic> remote,
    Directory output,
  ) async {
    calls.add('collect');
    if (collectionFails) throw StateError('retrieval interrupted');
  }

  @override
  Future<Map<String, dynamic>> cleanup(
    RemotePlan plan,
    Map<String, dynamic> remote,
  ) async {
    calls.add('cleanup');
    cleanupRemote = remote;
    return {'verified': cleanupVerified && remote.isNotEmpty};
  }
}

class MatrixProvider extends GcloudProvider {
  MatrixProvider(this.value, {super.execute});
  final Map<String, dynamic> value;
  @override
  Future<Map<String, dynamic>> matrix(
    RemotePlan plan,
    String id, {
    bool cancel = false,
  }) async {
    if (cancel) throw StateError('Read-only identity check must not cancel');
    return value;
  }
}

/// A scripted `gcloud` that models one DDP bucket and one session.
class _DdpFake {
  _DdpFake(this.scratch, {this.platform = 'Android'});
  final Directory scratch;
  static const sessionId = 'session-a39c6254-4cc1-4fc5-8813-bf9a383211a0';
  String platform;
  String device = 'caiman-35';
  String deviceHardware = 'PHYSICAL';
  String availability = 'MEDIUM';
  bool billing = true;
  bool bucketExists = false;
  bool submitResponseLost = false;
  bool uploadFails = false;
  bool collectionFails = false;
  bool describeFails = false;
  bool cancelIgnored = false;
  bool listIgnoresDeletion = false;
  bool extraExecution = false;
  String state = 'DONE';
  String result = 'PASSED';
  int submits = 0;
  int removed = 0;
  int cancels = 0;
  String bucketName = '';
  Map<String, String> bucketLabels = {};
  bool created = false;
  Map<String, String> sessionLabels = {};
  String sessionDevice = '';
  String sessionBucket = '';
  String sessionProject = 'test-project';
  void Function()? onDescribe;
  final calls = <List<String>>[];

  GcloudProvider provider() => GcloudProvider(execute: call);
  DdpProvider ddp() => DdpProvider(execute: call, delay: (_) async {});

  void resetSession() {
    sessionLabels = {'llamadart-validation': _runOf(bucketName)};
    sessionDevice = device;
    sessionBucket = bucketName;
    sessionProject = 'test-project';
  }

  String _runOf(String bucket) => bucket.substring('ddp-'.length);

  String _value(List<String> args, String flag) => args
      .firstWhere((arg) => arg.startsWith('$flag='))
      .substring(flag.length + 1);

  CommandResult _json(Object value) => CommandResult(0, jsonEncode(value), '');
  static const _missing = CommandResult(1, '', 'ERROR: not found: 404.');

  Future<CommandResult> call(
    String executable,
    List<String> args, {
    String? directory,
    Duration? timeout,
    Map<String, String>? environment,
  }) async {
    calls.add(args);
    final head = args.take(3).join(' ');
    if (head == 'billing projects describe') {
      return _json({'billingEnabled': billing});
    }
    if (head == 'alpha device-run devices') {
      return _json({
        'id': device,
        'hardware_type': deviceHardware,
        'platform': platform,
        'availability': availability,
        'supportedProducts': [
          {'product': 'AUTOMATION'},
        ],
      });
    }
    if (head == 'storage buckets describe') {
      return bucketExists
          ? _json({'name': bucketName, 'labels': bucketLabels})
          : _missing;
    }
    if (head == 'storage buckets create') {
      bucketExists = true;
      bucketName = args[3].substring('gs://'.length);
      bucketLabels = {
        'llamadart-validation': _value(args, '--labels').split('=').last,
      };
      return const CommandResult(0, '', '');
    }
    if (head == 'storage buckets list') {
      return bucketExists || listIgnoresDeletion
          ? _json([
              {'name': bucketName},
            ])
          : _json([]);
    }
    if (head == 'storage rm --recursive') {
      removed++;
      bucketExists = false;
      return const CommandResult(0, '', '');
    }
    if (args.first == 'storage' && args[1] == 'cp') {
      if (!args.contains('--recursive')) {
        return uploadFails
            ? const CommandResult(1, '', 'upload failed')
            : const CommandResult(0, '', '');
      }
      if (collectionFails) return const CommandResult(1, '', 'copy failed');
      _writeSession(Directory(args[args.indexOf('--recursive') + 2]));
      return const CommandResult(0, '', '');
    }
    final action = args[3];
    if (action == 'submit') {
      submits++;
      created = true;
      sessionLabels = {
        for (final pair in _value(args, '--labels').split(','))
          pair.split('=').first: pair.split('=').last,
      };
      sessionDevice = _value(args, '--device');
      sessionBucket = _value(args, '--bucket-name');
      return submitResponseLost
          ? const CommandResult(0, '[]', 'Initiated long-running operation\n')
          : const CommandResult(
              0,
              '[]',
              'Creating session [$sessionId] in location [global].\n',
            );
    }
    if (action == 'cancel') {
      cancels++;
      if (!cancelIgnored) {
        state = 'DONE';
        result = 'CANCELLED';
      }
      return const CommandResult(0, '', '');
    }
    if (action == 'describe') {
      onDescribe?.call();
      if (describeFails || !created) {
        return const CommandResult(1, '', 'unavailable');
      }
      return _json({
        'name': 'projects/$sessionProject/locations/global/sessions/$sessionId',
        'sessionConfig': {
          'jobConfigs': [
            {
              'labels': sessionLabels,
              'allocationConfig': {
                'deviceConfigs': [
                  {
                    'requirement': {'deviceId': sessionDevice},
                  },
                ],
              },
            },
          ],
          'outputDirectoryConfig': {
            'gcsOutputDirectory': {
              'path': 'gs://$sessionBucket/automation/sessions',
            },
          },
        },
        'sessionReport': {
          'status': {'statusType': state},
          if (state == 'DONE') 'result': {'resultType': result},
        },
      });
    }
    throw StateError('Unexpected gcloud call: $args');
  }

  void _writeSession(Directory output) {
    final execution = Directory(
      p.join(output.path, sessionId, 'job-000', 'execution-000'),
    )..createSync(recursive: true);
    if (extraExecution) {
      Directory(
        p.join(output.path, sessionId, 'job-000', 'execution-001'),
      ).createSync();
    }
    File(p.join(execution.path, 'logcat.txt')).writeAsStringSync(
      '--------- beginning of main\n'
      '12-05 03:57:01.381  7035  7360 I akfj    : (REDACTED) Invalidating %s caches for %s\n',
    );
    File(
      p.join(execution.path, 'junit.xml'),
    ).writeAsStringSync('<testsuites/>');
    File(
        p.join(
          execution.path,
          'artifacts/sdcard/Android/data/com.example.llamadart_chat_example/files/validation/runs/app-1796471859315744/events.jsonl',
        ),
      )
      ..createSync(recursive: true)
      ..writeAsStringSync('{"type":"manifest"}\n');
  }
}

void main() {
  // A cold Dart CLI startup can exceed 30 seconds on loaded macOS runners.
  const validationCliTimeout = Timeout(Duration(minutes: 3));

  test('desktop validation hook selects all advertised x64 backends', () {
    final yaml =
        loadYaml(
              File(
                'packages/llamadart_validation/pubspec.yaml',
              ).readAsStringSync(),
            )
            as Map;
    final raw =
        yaml['hooks']['user_defines']['llamadart'][nativeBackendUserDefineKey];
    for (final target in ['linux-x64', 'windows-x64']) {
      expect(
        parseRequestedBackends(bundle: target, rawUserConfig: raw),
        containsAll(['cpu', 'vulkan', 'cuda']),
      );
    }
  });

  test(
    'desktop payload guard rejects absent CUDA and accepts versioned modules',
    () {
      final root = Directory.systemTemp.createTempSync('validation-backends-');
      addTearDown(() => root.deleteSync(recursive: true));
      final libraries = Directory(p.join(root.path, 'lib'))..createSync();
      for (final target in [Abi.linuxX64, Abi.windowsX64]) {
        for (final file in libraries.listSync()) {
          file.deleteSync();
        }
        String name(String backend) => target == Abi.linuxX64
            ? 'libggml-$backend.so.0'
            : 'ggml-$backend.dll';
        for (final backend in ['cpu', 'vulkan']) {
          File(
            p.join(libraries.path, name(backend)),
          ).writeAsStringSync('fixture');
        }
        expect(
          () => requireDesktopBackendModules(root, abi: target),
          throwsStateError,
        );
        File(p.join(libraries.path, name('cuda'))).writeAsStringSync('fixture');
        expect(
          () => requireDesktopBackendModules(root, abi: target),
          returnsNormally,
        );
      }
      expect(
        () => requireDesktopBackendModules(root, abi: Abi.macosArm64),
        returnsNormally,
      );
    },
  );

  test(
    'desktop builder refuses to seal a CPU and Vulkan only payload',
    () async {
      final root = Directory.systemTemp.createTempSync('validation-build-');
      addTearDown(() => root.deleteSync(recursive: true));
      for (final path in [
        '.flutter-version',
        'hook/build.dart',
        'lib/src/hook/native_release_pins.dart',
        'scripts/fetch_webgpu_bridge_assets.sh',
        'packages/llamadart_validation/assets/profiles/tiny-gguf-cpu.json',
      ]) {
        final target = File(p.join(root.path, path));
        target.parent.createSync(recursive: true);
        File(path).copySync(target.path);
      }
      final output = Directory(p.join(root.path, 'output'));
      var builds = 0;
      await expectLater(
        buildValidationBundle(
          root.path,
          'desktop',
          output.path,
          execute: (binary, args, {directory, timeout, environment}) async {
            if (binary == 'git') {
              return CommandResult(
                0,
                args.first == 'rev-parse' ? 'a' * 40 : '',
                '',
              );
            }
            if (binary == 'flutter' && args.first == '--version') {
              return CommandResult(
                0,
                jsonEncode({
                  'frameworkVersion': File(
                    '.flutter-version',
                  ).readAsStringSync().trim(),
                  'dartSdkVersion': Platform.version.split(' ').first,
                }),
                '',
              );
            }
            if (args.first == 'pub') return const CommandResult(0, '', '');
            if (args.first != 'build') {
              throw StateError('Unexpected command after backend guard');
            }
            builds++;
            final destination = args[args.indexOf('-o') + 1];
            final name = args.contains('bin/run.dart') ? 'run' : 'report';
            final executable = File(
              p.join(
                destination,
                'bundle',
                'bin',
                Platform.isWindows ? '$name.exe' : name,
              ),
            );
            executable.parent.createSync(recursive: true);
            executable.writeAsStringSync('executable fixture');
            for (final backend in ['cpu', 'vulkan']) {
              final library = File(
                p.join(
                  destination,
                  'bundle',
                  'lib',
                  Platform.isWindows
                      ? 'ggml-$backend.dll'
                      : 'libggml-$backend.so.0',
                ),
              );
              library.parent.createSync(recursive: true);
              library.writeAsStringSync('library fixture');
            }
            return const CommandResult(0, '', '');
          },
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'missing backend',
            contains('missing backend modules: cuda'),
          ),
        ),
      );
      expect(builds, 2);
      expect(output.existsSync(), false);
    },
    skip: ![Abi.linuxX64, Abi.windowsX64].contains(Abi.current())
        ? 'Runs against the production host ABI on Linux/Windows x64 CI'
        : false,
  );

  group('flutter --version --machine probe', () {
    Directory createMinimalCheckout() {
      final root = Directory.systemTemp.createTempSync(
        'validation-flutter-probe-',
      );
      addTearDown(() => root.deleteSync(recursive: true));
      for (final path in [
        '.flutter-version',
        'hook/build.dart',
        'lib/src/hook/native_release_pins.dart',
        'scripts/fetch_webgpu_bridge_assets.sh',
        'packages/llamadart_validation/assets/profiles/tiny-gguf-cpu.json',
      ]) {
        final target = File(p.join(root.path, path));
        target.parent.createSync(recursive: true);
        File(path).copySync(target.path);
      }
      return root;
    }

    Map<String, dynamic> validVersionPayload({
      String? frameworkVersion,
      String? dartSdkVersion,
    }) => {
      'frameworkVersion':
          frameworkVersion ??
          File('.flutter-version').readAsStringSync().trim(),
      'dartSdkVersion': dartSdkVersion ?? Platform.version.split(' ').first,
    };

    Future<void> runProbe(
      Directory root,
      CommandResult flutterVersionResult, {
      void Function(String? directory)? onPubGet,
    }) async {
      await buildValidationBundle(
        root.path,
        'desktop',
        p.join(root.path, 'output'),
        execute: (binary, args, {directory, timeout, environment}) async {
          if (binary == 'git') {
            return CommandResult(
              0,
              args.first == 'rev-parse' ? 'a' * 40 : '',
              '',
            );
          }
          if (binary == 'flutter' &&
              args.length == 2 &&
              args[0] == '--version' &&
              args[1] == '--machine') {
            return flutterVersionResult;
          }
          if (args.length >= 2 && args[0] == 'pub' && args[1] == 'get') {
            onPubGet?.call(directory);
            throw const _PubGetSentinel();
          }
          throw StateError('Unexpected command: $binary ${args.join(' ')}');
        },
      );
    }

    test(
      'accepts cold Windows bootstrap output before pretty-printed CRLF JSON',
      () async {
        final root = createMinimalCheckout();
        final prettyJson = const JsonEncoder.withIndent(
          '  ',
        ).convert(validVersionPayload()).replaceAll('\n', '\r\n');
        final coldStdout =
            'Resolving dependencies... {flutter_tools}\r\n'
            'Downloading packages...\r\n'
            'Got dependencies.\r\n'
            '$prettyJson\r\n';
        String? pubGetDirectory;
        await expectLater(
          runProbe(
            root,
            CommandResult(0, coldStdout, 'Running pub upgrade...\r\n'),
            onPubGet: (directory) => pubGetDirectory = directory,
          ),
          throwsA(isA<_PubGetSentinel>()),
        );
        expect(
          pubGetDirectory,
          equals(p.join(root.path, 'packages', 'llamadart_validation')),
        );
      },
    );

    test('accepts warm compact and pretty-printed JSON', () async {
      for (final stdout in [
        jsonEncode(validVersionPayload()),
        '\n  ${const JsonEncoder.withIndent('  ').convert(validVersionPayload())}\n',
      ]) {
        final root = createMinimalCheckout();
        String? pubGetDirectory;
        await expectLater(
          runProbe(
            root,
            CommandResult(0, stdout, ''),
            onPubGet: (directory) => pubGetDirectory = directory,
          ),
          throwsA(isA<_PubGetSentinel>()),
        );
        expect(
          pubGetDirectory,
          equals(p.join(root.path, 'packages', 'llamadart_validation')),
        );
      }
    });

    test('rejects missing, malformed, and trailing-junk JSON', () async {
      final valid = jsonEncode(validVersionPayload());
      for (final stdout in [
        '',
        'Resolving dependencies...\r\nGot dependencies.\r\n',
        'Resolving dependencies...\r\n{"frameworkVersion": }\r\n',
        '$valid\ntrailing\n',
      ]) {
        final root = createMinimalCheckout();
        var pubGetCalled = false;
        await expectLater(
          runProbe(
            root,
            CommandResult(0, stdout, ''),
            onPubGet: (_) => pubGetCalled = true,
          ),
          throwsFormatException,
        );
        expect(pubGetCalled, isFalse);
      }
    });

    test('rejects nonzero exit code even with valid JSON', () async {
      final root = createMinimalCheckout();
      var pubGetCalled = false;
      await expectLater(
        runProbe(
          root,
          CommandResult(1, jsonEncode(validVersionPayload()), 'error'),
          onPubGet: (_) => pubGetCalled = true,
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('Provider command failed (1)'),
          ),
        ),
      );
      expect(pubGetCalled, isFalse);
    });

    test(
      'rejects framework or Dart version mismatch before harness pub get',
      () async {
        for (final payload in [
          validVersionPayload(frameworkVersion: '0.0.0-wrong'),
          validVersionPayload(dartSdkVersion: '0.0.0-wrong'),
        ]) {
          final root = createMinimalCheckout();
          var pubGetCalled = false;
          await expectLater(
            runProbe(
              root,
              CommandResult(0, jsonEncode(payload), ''),
              onPubGet: (_) => pubGetCalled = true,
            ),
            throwsA(
              isA<StateError>().having(
                (error) => error.message,
                'message',
                contains('repository-pinned Flutter and matching Dart SDK'),
              ),
            ),
          );
          expect(pubGetCalled, isFalse);
        }
      },
    );
  });

  test(
    'Windows arm64 keeps GGUF builds without requiring a LiteRT archive',
    () async {
      expect(standaloneLiteRtTarget(Abi.windowsArm64), isNull);
      expect(standaloneLiteRtTarget(Abi.macosX64), isNull);
      expect(standaloneLiteRtTarget(Abi.macosArm64), 'macos-arm64');
      expect(standaloneLiteRtTarget(Abi.windowsX64), 'windows-x64');
      expect(standaloneLiteRtTarget(Abi.linuxArm64), 'linux-arm64');
      final scratch = Directory.systemTemp.createTempSync('validation-arm64-');
      addTearDown(() => scratch.deleteSync(recursive: true));
      final identity = <String, dynamic>{'profile': 'tiny-gguf-cpu'};
      await bundleLiteRtRuntime(
        'missing-checkout',
        scratch,
        scratch,
        identity,
        abi: Abi.windowsArm64,
        execute:
            (executable, arguments, {directory, timeout, environment}) async =>
                throw StateError('No extraction should run'),
      );
      expect(identity['litert_runtime_supported'], false);
      expect(scratch.listSync(), isEmpty);
      await expectLater(
        bundleLiteRtRuntime('missing-checkout', scratch, scratch, {
          'profile': 'chat-litert-cpu',
        }, abi: Abi.windowsArm64),
        throwsUnsupportedError,
      );
      final macOsX64 = <String, dynamic>{'profile': 'tiny-gguf-cpu'};
      await bundleLiteRtRuntime(
        'missing-checkout',
        scratch,
        scratch,
        macOsX64,
        abi: Abi.macosX64,
        execute:
            (executable, arguments, {directory, timeout, environment}) async =>
                throw StateError('No extraction should run'),
      );
      expect(macOsX64['litert_runtime_supported'], false);
      expect(
        macOsX64['litert_runtime_unavailable_reason'],
        'No pinned LiteRT artifact for macOS x64; GGUF only',
      );
      await expectLater(
        bundleLiteRtRuntime('missing-checkout', scratch, scratch, {
          'profile': 'chat-litert-cpu',
        }, abi: Abi.macosX64),
        throwsA(
          isA<UnsupportedError>().having(
            (error) => error.message,
            'message',
            'LiteRT profiles are unavailable on macOS x64',
          ),
        ),
      );
    },
  );
  test(
    'standalone LiteRT archive inventory matches every supported desktop hook',
    () {
      final hook = File(
        'lib/src/hook/native_release_pins.dart',
      ).readAsStringSync();
      for (final target in [
        'macos-arm64',
        'linux-arm64',
        'linux-x64',
        'windows-x64',
      ]) {
        final spec = liteRtArchiveSpec(hook, target);
        expect(spec.checksum, matches(r'^[a-f0-9]{64}$'));
        expect(spec.libraries, isNotEmpty);
        expect(spec.libraries.any((name) => name.contains('LiteRtLm')), true);
      }
      expect(() => liteRtArchiveSpec(hook, 'windows-arm64'), throwsStateError);
      expect(() => liteRtArchiveSpec(hook, 'macos-x64'), throwsStateError);
      expect(
        () => liteRtArchiveSpec(
          hook.replaceAll('sha256:', 'unverified:'),
          'macos-arm64',
        ),
        throwsStateError,
      );
    },
  );
  late Directory scratch;
  late Directory bundle;
  late Directory runs;
  final now = DateTime.utc(2026, 9, 17, 12);
  setUp(() async {
    scratch = Directory.systemTemp.createTempSync('validation-remote-test-');
    bundle = Directory(p.join(scratch.path, 'bundle'))..createSync();
    runs = Directory(p.join(scratch.path, 'runs'));
    File(p.join(bundle.path, 'app.apk')).writeAsStringSync('app');
    File(p.join(bundle.path, 'test.apk')).writeAsStringSync('test');
    File(
      'packages/llamadart_validation/assets/profiles/tiny-gguf-cpu.json',
    ).copySync(p.join(bundle.path, 'profile.json'));
    await writeBundleManifest(bundle, {
      'target': 'android',
      'profile': 'tiny-gguf-cpu',
      'source_dirty': false,
    });
  });
  tearDown(() => scratch.deleteSync(recursive: true));

  final powershell = Platform.isWindows ? 'powershell.exe' : 'pwsh';
  String? powershellSkip;
  try {
    if (Process.runSync(powershell, [
          '-NoProfile',
          '-Command',
          'exit 0',
        ]).exitCode !=
        0) {
      powershellSkip = '$powershell could not start.';
    }
  } on ProcessException {
    powershellSkip = '$powershell is unavailable.';
  }
  for (final (engine, report, expected) in [
    ('0', '0', 0),
    ('0', '1', 1),
    ('1', '0', 0),
    ('2', '0', 2),
    ('missing', '0', 1),
  ]) {
    test(
      'Windows remote runner records engine $engine, report $report',
      () async {
        final wrapper = File(
          'tool/testing/validation/run-remote.ps1',
        ).copySync(p.join(bundle.path, 'run-remote.ps1'));
        final result = await Process.run(powershell, [
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-File',
          File(
            'test/fixtures/validation_remote/windows_exit_code.ps1',
          ).absolute.path,
          wrapper.path,
          engine,
          report,
        ]);
        final supervisorError = File(
          p.join(bundle.path, 'supervisor-error.txt'),
        );
        final supervisorMessage = supervisorError.existsSync()
            ? supervisorError.readAsStringSync()
            : null;
        final diagnostics =
            '$powershell stdout:\n${result.stdout}\n'
            '$powershell stderr:\n${result.stderr}\n'
            'supervisor-error.txt:\n${supervisorMessage ?? '(missing)'}';
        expect(result.exitCode, expected, reason: diagnostics);
        final exitCodeFile = File(p.join(bundle.path, 'exit-code.txt'));
        expect(
          exitCodeFile.existsSync() ? exitCodeFile.readAsStringSync() : null,
          '$expected',
          reason: diagnostics,
        );
        expect(
          File(p.join(bundle.path, 'results', 'report-ran')).existsSync(),
          isTrue,
          reason: diagnostics,
        );
        if (engine == 'missing') {
          expect(
            supervisorMessage,
            contains('exit code is unavailable'),
            reason: diagnostics,
          );
        } else {
          expect(supervisorMessage, isNull, reason: diagnostics);
        }
      },
      skip: powershellSkip,
    );
  }

  test('reassess CLI rejects unsafe run IDs before creating output', () async {
    final output = Directory(p.join(scratch.path, 'unsafe-reassessment'));
    final result = await Process.run(Platform.resolvedExecutable, <String>[
      '--packages=${File('.dart_tool/package_config.json').absolute.path}',
      File('tool/testing/validation.dart').absolute.path,
      'reassess',
      '--run-id',
      '../unsafe',
      '--out',
      output.path,
    ], workingDirectory: Directory.current.path);
    expect(result.exitCode, 1);
    expect(result.stderr, contains('Invalid run ID'));
    expect(
      FileSystemEntity.typeSync(output.path),
      FileSystemEntityType.notFound,
    );
  }, timeout: validationCliTimeout);

  test(
    'desktop build --dry-run describes the bundle without building',
    () async {
      final output = p.join(scratch.path, 'desktop-dry-run');
      final result = await Process.run(Platform.resolvedExecutable, [
        '--packages=${File('.dart_tool/package_config.json').absolute.path}',
        File('tool/testing/validation.dart').absolute.path,
        'build',
        '--target',
        'desktop',
        '--dry-run',
        '--out',
        output,
        '--profile',
        'chat-litert-cpu',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stdout, contains('chat-litert-cpu'));
      expect(result.stdout, contains(output));
      expect(Directory(output).existsSync(), isFalse);
    },
    timeout: validationCliTimeout,
  );

  RemotePlan plan({
    String id = 'qa-one',
    String target = 'firebase-android',
    String profile = 'tiny-gguf-cpu',
    Map<String, Object?> settings = const {},
  }) => RemotePlan({
    'schema_version': 1,
    'run_id': id,
    'target': target,
    'project': 'test-project',
    'account': 'tester@example.com',
    'profile': profile,
    'bundle': bundle.path,
    'bundle_sha256': sha256
        .convert(
          File(p.join(bundle.path, 'bundle-manifest.json')).readAsBytesSync(),
        )
        .toString(),
    'settings': {
      'device_model': 'test-device',
      'device_version': '35',
      'zone': 'us-central1-a',
      'machine_type': 'g2-standard-4',
      'network': 'validation',
      'iap_tag': 'validation-ssh',
      'image': 'projects/test-project/global/images/pinned',
      'gpu_ready_image': true,
      'driver_version': '550',
      'quota': {
        'verified_at': now.toIso8601String(),
        'remaining_physical': 1,
        'evidence': 'checked console',
      },
      'credit': {
        'verified_at': now.toIso8601String(),
        'evidence': 'checked billing console',
        'applicable': true,
        'available_usd': 20,
        'maximum_run_usd': 3,
        'expires_at': now.add(const Duration(days: 2)).toIso8601String(),
      },
      ...settings,
    },
  });
  RemoteController controller(FakeProvider provider, {bool pass = true}) =>
      RemoteController(
        runs,
        provider,
        now: () => now,
        delay: (_) async {},
        assess: (_, _) async => pass,
      );

  const arm64CpuSettings = {
    'machine_type': 't2a-standard-8',
    'gpu_ready_image': null,
    'driver_version': null,
  };

  group('DDP targets', () {
    const device = 'caiman-35';
    const sessionId = 'session-a39c6254-4cc1-4fc5-8813-bf9a383211a0';

    RemotePlan ddpPlan({
      String id = 'qa-ddp',
      String target = 'ddp-android',
      Directory? bundleDirectory,
      Map<String, dynamic>? settings,
      DateTime? at,
      String profile = 'tiny-gguf-cpu',
      bool staged = false,
    }) {
      final directory = bundleDirectory ?? bundle;
      final evidence = (at ?? now).toIso8601String();
      return RemotePlan({
        'schema_version': 1,
        'run_id': id,
        'target': target,
        'project': 'test-project',
        'account': 'tester@example.com',
        'profile': profile,
        if (staged) 'android_staged_model': true,
        'bundle': directory.path,
        'bundle_sha256': sha256
            .convert(
              File(
                p.join(directory.path, 'bundle-manifest.json'),
              ).readAsBytesSync(),
            )
            .toString(),
        'settings': {
          'device': device,
          'test_timeout_minutes': 10,
          'usd_per_minute': 0.083,
          'budget': {
            'verified_at': evidence,
            'evidence': 'checked billing console',
            'window_start': now
                .subtract(const Duration(hours: 1))
                .toIso8601String(),
            'expires_at': now.add(const Duration(hours: 6)).toIso8601String(),
            'maximum_run_usd': 1,
            'maximum_total_usd': 2,
          },
          ...?settings,
        },
      });
    }

    Future<Directory> iosStagedBundle(String id, String payload) async {
      final ios = Directory(p.join(scratch.path, 'ios-staged-bundle'))
        ..createSync();
      const bytes = [1, 3, 5, 7];
      final profile =
          jsonDecode(
                File(
                  'packages/llamadart_validation/assets/profiles/$id.json',
                ).readAsStringSync(),
              )
              as Map;
      (profile['model'] as Map)
        ..['bytes'] = bytes.length
        ..['sha256'] = sha256.convert(bytes).toString();
      File(
        p.join(ios.path, 'profile.json'),
      ).writeAsStringSync(jsonEncode(profile));
      File(p.join(ios.path, 'tests.zip')).writeAsStringSync('zip');
      File(p.join(ios.path, payload)).writeAsBytesSync(bytes);
      await writeBundleManifest(ios, {
        'target': 'ios',
        'profile': id,
        'source_dirty': false,
        'ios_staged_model': true,
      });
      return ios;
    }

    RemoteController ddpController(
      RemoteProvider provider, {
      bool pass = true,
    }) => RemoteController(
      runs,
      provider,
      now: () => now,
      delay: (_) async {},
      assess: (_, _) async => pass,
    );

    group('plan', () {
      test('accepts both targets and reserves the rate times the timeout', () {
        expect(ddpPlan().ddp, true);
        expect(ddpPlan().reservedUsdCents, 83);
        expect(
          ddpPlan(
            target: 'ddp-ios',
            settings: {'test_timeout_minutes': 30},
          ).reservedUsdCents,
          249,
        );
        expect(
          ddpPlan(settings: {'usd_per_minute': 0.0001}).reservedUsdCents,
          1,
        );
      });

      test('requires an explicit device, timeout and positive rate', () {
        for (final settings in <Map<String, dynamic>>[
          {'device': null},
          {'device': 'Pixel 9'},
          {'test_timeout_minutes': null},
          {'test_timeout_minutes': 0},
          {'test_timeout_minutes': 31},
          {'test_timeout_minutes': '10'},
          {'usd_per_minute': null},
          {'usd_per_minute': 0},
          {'usd_per_minute': double.infinity},
        ]) {
          expect(
            () => ddpPlan(settings: settings),
            throwsFormatException,
            reason: '$settings',
          );
        }
        expect(() => ddpPlan(id: 'qa-${'1' * 60}'), throwsFormatException);
      });

      test('carries staged models on Android only', () {
        expect(ddpPlan(staged: true).androidStagedModel, true);
        final ios = Map<String, dynamic>.from(ddpPlan(target: 'ddp-ios').json)
          ..['android_staged_model'] = true;
        expect(() => RemotePlan(ios), throwsFormatException);
        final falsy = Map<String, dynamic>.from(ddpPlan().json)
          ..['android_staged_model'] = false;
        expect(() => RemotePlan(falsy), throwsFormatException);
      });

      test('binds iOS staging to DDP iOS and the compiled bundle', () {
        final base = ddpPlan(target: 'ddp-ios').json;
        final staged = RemotePlan({...base, 'ios_staged_model': true});
        final fixture = {'target': 'ios', 'profile': staged.profile};
        requireRemoteBundleTarget(staged, {
          ...fixture,
          'ios_staged_model': true,
        });
        expect(
          () => requireRemoteBundleTarget(staged, fixture),
          throwsStateError,
        );
        expect(
          () => requireRemoteBundleTarget(RemotePlan(base), {
            ...fixture,
            'ios_staged_model': true,
          }),
          throwsStateError,
        );

        for (final target in [
          'firebase-ios',
          'firebase-android',
          'ddp-android',
          'gce-linux-cuda',
          'gce-windows-cuda',
        ]) {
          expect(
            () => RemotePlan({
              ...base,
              'target': target,
              'ios_staged_model': true,
            }),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'message',
                'iOS staged model plans require DDP iOS',
              ),
            ),
            reason: target,
          );
        }
        expect(
          () => RemotePlan({...base, 'ios_staged_model': false}),
          throwsFormatException,
        );
        expect(
          () => RemotePlan({
            ...base,
            'ios_staged_model': true,
            'android_staged_model': true,
          }),
          throwsFormatException,
        );
      });

      test('plan CLI carries the sealed iOS staging flag forward', () async {
        const id = 'chat-gguf-cpu';
        final ios = await iosStagedBundle(id, 'staged-model.gguf');
        final at = DateTime.now().toUtc();
        final config = ddpPlan(
          target: 'ddp-ios',
          bundleDirectory: ios,
          profile: id,
          settings: {
            'device': 'iphone16pro-18-3',
            'budget': {
              'verified_at': at.toIso8601String(),
              'window_start': at
                  .subtract(const Duration(hours: 1))
                  .toIso8601String(),
              'expires_at': at.add(const Duration(hours: 2)).toIso8601String(),
              'evidence': 'fixture receipt',
              'maximum_run_usd': 1,
              'maximum_total_usd': 2,
            },
          },
        ).json;
        final configFile = File(p.join(scratch.path, 'ddp-ios-config.json'))
          ..writeAsStringSync(jsonEncode(config));
        final planFile = File(p.join(scratch.path, 'ddp-ios-plan.json'));
        final result = await Process.run(Platform.resolvedExecutable, [
          '--packages=${File('.dart_tool/package_config.json').absolute.path}',
          'tool/testing/validation.dart',
          'plan',
          '--target',
          'ddp-ios',
          '--config',
          configFile.path,
          '--bundle',
          ios.path,
          '--out',
          planFile.path,
        ]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
        expect(
          jsonDecode(planFile.readAsStringSync()),
          containsPair('ios_staged_model', true),
        );
      }, timeout: validationCliTimeout);

      test('budget must cover the reservation within a bounded window', () {
        ddpPlan().validateBudget(now);
        Map<String, dynamic> budget(Map<String, dynamic> change) => {
          'budget': {
            ...(ddpPlan().settings['budget'] as Map).cast<String, dynamic>(),
            ...change,
          },
        };
        for (final change in <Map<String, dynamic>>[
          {'maximum_run_usd': 0.82},
          {'maximum_total_usd': 0.5},
          {
            'expires_at': now
                .add(const Duration(minutes: 30))
                .toIso8601String(),
          },
          {
            'window_start': now
                .subtract(const Duration(days: 2))
                .toIso8601String(),
          },
          {'window_start': now.add(const Duration(hours: 1)).toIso8601String()},
          {
            'verified_at': now
                .subtract(const Duration(hours: 1))
                .toIso8601String(),
          },
        ]) {
          expect(
            () => ddpPlan(settings: budget(change)).validateBudget(now),
            throwsStateError,
            reason: '$change',
          );
        }
        ddpPlan(
          settings: budget({'maximum_run_usd': 0.83}),
        ).validateBudget(now);
        expect(
          () => ddpPlan(settings: {'budget': null}).validateBudget(now),
          throwsStateError,
        );
      });
    });

    group('controller', () {
      Future<Map<String, dynamic>> run(
        _DdpFake fake, {
        RemotePlan? selected,
        bool pass = true,
        RemoteController? control,
      }) => (control ?? ddpController(fake.provider(), pass: pass)).run(
        selected ?? ddpPlan(),
      );

      final virtualSettings = {'allow_virtual_device': true};

      test('refuses a virtual device without explicit opt-in', () async {
        final fake = _DdpFake(scratch)..deviceHardware = 'VIRTUAL';
        final state = await run(fake);
        expect(state['phase'], 'PREFLIGHT_FAILED');
        expect(fake.submits, 0);
        expect(fake.bucketExists, false);
      });

      test('admits a virtual Android automation device with opt-in', () async {
        final fake = _DdpFake(scratch)..deviceHardware = 'VIRTUAL';
        final state = await run(
          fake,
          selected: ddpPlan(settings: virtualSettings),
        );
        expect(state['phase'], 'COMPLETE');
        expect(fake.submits, 1);
        expect(state['cleanup'], 'VERIFIED');
      });

      test(
        'records virtual hardware and withholds hardware qualification',
        () async {
          final fake = _DdpFake(scratch)..deviceHardware = 'VIRTUAL';
          final control = ddpController(fake.provider());
          final state = await run(
            fake,
            selected: ddpPlan(settings: virtualSettings),
            control: control,
          );
          expect(state['qualified'], false);
          expect(
            control.read('qa-ddp')['remote'],
            containsPair('device_hardware_type', 'VIRTUAL'),
          );
          final summary =
              jsonDecode(
                    File(
                      p.join(runs.path, 'qa-ddp', 'remote-summary.json'),
                    ).readAsStringSync(),
                  )
                  as Map;
          expect(summary, containsPair('device_hardware_type', 'VIRTUAL'));
          expect(summary, containsPair('qualified', false));
          expect(summary, containsPair('assertions_passed', true));
          expect(summary, containsPair('packaging_passed', true));
        },
      );

      test(
        'records physical hardware when the selected device is physical',
        () async {
          final fake = _DdpFake(scratch);
          final state = await run(
            fake,
            selected: ddpPlan(settings: virtualSettings),
          );
          expect(state['qualified'], true);
          expect(
            state['remote'],
            containsPair('device_hardware_type', 'PHYSICAL'),
          );
        },
      );

      test(
        'virtual opt-in does not admit unknown hardware or iOS plans',
        () async {
          final fake = _DdpFake(scratch)..deviceHardware = 'UNKNOWN';
          final state = await run(
            fake,
            selected: ddpPlan(settings: virtualSettings),
          );
          expect(state['phase'], 'PREFLIGHT_FAILED');
          expect(fake.submits, 0);
          expect(
            () => ddpPlan(target: 'ddp-ios', settings: virtualSettings),
            throwsFormatException,
          );
          expect(
            () => ddpPlan(settings: {'allow_virtual_device': 'true'}),
            throwsFormatException,
          );
        },
      );

      test(
        'records the session ID before polling and reports a verdict',
        () async {
          final fake = _DdpFake(scratch);
          final control = ddpController(fake.provider());
          var describes = 0;
          fake.onDescribe = () {
            if (describes++ == 0) return;
            final saved = control.read('qa-ddp');
            expect((saved['remote'] as Map)['session_id'], sessionId);
            expect(saved['phase'], isNot('PREFLIGHT'));
          };
          final state = await run(fake, control: control);
          expect(state['phase'], 'COMPLETE');
          expect(state['qualified'], true);
          expect(state['cleanup'], 'VERIFIED');
          expect(state['reserved_usd_cents'], 83);
          final summary =
              jsonDecode(
                    File(
                      p.join(runs.path, 'qa-ddp', 'remote-summary.json'),
                    ).readAsStringSync(),
                  )
                  as Map;
          expect(summary, containsPair('qualified', true));
          expect(summary, containsPair('provider_passed', true));
          expect(fake.submits, 1);
          expect(fake.bucketExists, false);
        },
      );

      test('a provider PASSED alone never sets the combined verdict', () async {
        final state = await run(_DdpFake(scratch), pass: false);
        expect(state['qualified'], false);
        expect(state['phase'], 'FAILED');
        expect(
          jsonDecode(
            File(
              p.join(runs.path, 'qa-ddp', 'remote-summary.json'),
            ).readAsStringSync(),
          ),
          containsPair('provider_passed', true),
        );
      });

      test(
        'a failed provider result stays failed despite passing assertions',
        () async {
          final state = await run(_DdpFake(scratch)..result = 'FAILED');
          expect(state['qualified'], false);
          expect(state['cleanup'], 'VERIFIED');
        },
      );

      group('a polling timeout the same session recovered from', () {
        Future<(_DdpFake, RemoteController, Map<String, dynamic>)> timedOut({
          bool pass = true,
          bool assessFails = false,
        }) async {
          final fake = _DdpFake(scratch)..collectionFails = true;
          var describes = 0;
          fake.onDescribe = () {
            if (describes++ == 1) throw TimeoutException('describe timed out');
          };
          final control = RemoteController(
            runs,
            fake.provider(),
            now: () => now,
            delay: (_) async {},
            assess: (_, _) async {
              if (assessFails) {
                throw const ValidationAssessmentFailure('provenance mismatch');
              }
              return pass;
            },
          );
          final state = await control.run(ddpPlan());
          expect(state['phase'], 'INTERRUPTED');
          expect(state['qualified'], false);
          expect((state['failure'] as Map)['session_id'], sessionId);
          fake.collectionFails = false;
          return (fake, control, state);
        }

        Map<String, dynamic> summary() =>
            jsonDecode(
                  File(
                    p.join(runs.path, 'qa-ddp', 'remote-summary.json'),
                  ).readAsStringSync(),
                )
                as Map<String, dynamic>;

        test('is kept as a recovered event and the journal decides', () async {
          final (fake, control, _) = await timedOut();
          await control.recover('qa-ddp', 'status');
          await control.recover('qa-ddp', 'collect');
          final state = await control.recover('qa-ddp', 'cleanup');
          expect(state['qualified'], true);
          expect(state['phase'], 'COMPLETE');
          expect(state['error'], isNull);
          final events = state['recovered_events'] as List;
          expect(events, hasLength(1));
          expect(events.single, containsPair('error_type', 'TimeoutException'));
          expect(events.single, containsPair('session_id', sessionId));
          expect(summary(), containsPair('qualified', true));
          expect(summary()['recovered_events'], hasLength(1));
          expect(fake.submits, 1);
        });

        test('stays failed when the recovered journal is partial', () async {
          final (_, control, _) = await timedOut(pass: false);
          await control.recover('qa-ddp', 'collect');
          final state = await control.recover('qa-ddp', 'cleanup');
          expect(state['qualified'], false);
          expect(state['error'], isNotNull);
          expect(state['recovered_events'], isNull);
          expect(summary()['qualified'], false);
        });

        test('stays failed when provenance does not match', () async {
          final (_, control, _) = await timedOut(assessFails: true);
          await control.recover('qa-ddp', 'collect');
          final state = await control.recover('qa-ddp', 'cleanup');
          expect(state['qualified'], false);
          expect(state['error'], isNotNull);
          expect(state['recovered_events'], isNull);
        });

        test(
          'stays failed when recovery returns a different session',
          () async {
            final (_, control, _) = await timedOut();
            final file = File(
              p.join(runs.path, 'qa-ddp', 'orchestration.json'),
            );
            final saved = jsonDecode(file.readAsStringSync()) as Map;
            (saved['failure'] as Map)['session_id'] = 'session-other';
            file.writeAsStringSync(jsonEncode(saved));
            await control.recover('qa-ddp', 'collect');
            final state = await control.recover('qa-ddp', 'cleanup');
            expect(state['qualified'], false);
            expect(state['error'], isNotNull);
            expect(state['recovered_events'], isNull);
          },
        );

        test(
          'stays failed until collection and cleanup are verified',
          () async {
            final (fake, control, _) = await timedOut();
            fake.collectionFails = true;
            await expectLater(
              control.recover('qa-ddp', 'collect'),
              throwsA(anything),
            );
            final state = control.read('qa-ddp');
            expect(state['qualified'], false);
            expect(state['error'], isNotNull);
            expect(state['recovered_events'], isNull);
          },
        );
      });

      test('cleanup keeps the bucket until results are collected', () async {
        final fake = _DdpFake(scratch)..collectionFails = true;
        final state = await run(fake);
        expect(state['collection'], 'INCOMPLETE');
        expect(state['cleanup'], 'UNKNOWN');
        expect(fake.bucketExists, true);
        expect(fake.removed, 0);
        fake.collectionFails = false;
        final control = ddpController(fake.provider());
        expect(
          (await control.recover('qa-ddp', 'collect'))['collection'],
          'COMPLETE',
        );
        final clean = await control.recover('qa-ddp', 'cleanup');
        expect(clean['cleanup'], 'VERIFIED');
        expect(clean['collection'], 'COMPLETE');
        expect(fake.bucketExists, false);
      });

      test(
        'an uncertain submission is never resubmitted and blocks new runs',
        () async {
          final fake = _DdpFake(scratch)..submitResponseLost = true;
          final control = ddpController(fake.provider());
          final state = await control.run(ddpPlan());
          expect(state['phase'], 'INTERRUPTED');
          expect(state['cleanup'], 'UNKNOWN');
          expect(fake.submits, 1);
          expect(fake.bucketExists, true);
          expect(fake.removed, 0);
          final retained = fake.bucketLabels;
          fake
            ..bucketExists = false
            ..submitResponseLost = false;
          expect(
            (await control.run(ddpPlan(id: 'qa-ddp-two')))['phase'],
            'PREFLIGHT_FAILED',
          );
          fake
            ..bucketExists = true
            ..bucketLabels = retained
            ..submitResponseLost = true;
          await expectLater(control.run(ddpPlan()), throwsStateError);
          expect(fake.submits, 1);
          await expectLater(
            control.recover('qa-ddp', 'cleanup'),
            completion(containsPair('cleanup', 'UNKNOWN')),
          );
          expect(fake.bucketExists, true);
          final identified = await control.recover(
            'qa-ddp',
            'reconcile',
            remoteId: sessionId,
          );
          expect((identified['remote'] as Map)['session_id'], sessionId);
          await expectLater(
            control.recover('qa-ddp', 'reconcile', remoteId: 'session-other'),
            throwsStateError,
          );
          await control.recover('qa-ddp', 'collect');
          final clean = await control.recover('qa-ddp', 'cleanup');
          expect(clean['cleanup'], 'VERIFIED');
          expect(fake.submits, 1);
        },
      );

      test('reconcile refuses a session it does not own', () async {
        final fake = _DdpFake(scratch)..submitResponseLost = true;
        final control = ddpController(fake.provider());
        await control.run(ddpPlan());
        for (final change in <void Function(_DdpFake)>[
          (f) => f.sessionLabels = {'llamadart-validation': 'qa-other'},
          (f) => f.sessionLabels = {},
          (f) => f.sessionDevice = 'other-device',
          (f) => f.sessionBucket = 'other-bucket',
          (f) => f.sessionProject = 'other-project',
        ]) {
          change(fake);
          await expectLater(
            control.recover('qa-ddp', 'reconcile', remoteId: sessionId),
            throwsStateError,
          );
          fake.resetSession();
        }
        expect(fake.removed, 0);
      });

      test(
        'DDP spend counts every earlier reservation in the window',
        () async {
          final fake = _DdpFake(scratch);
          final control = ddpController(fake.provider());
          expect(
            (await control.run(ddpPlan(id: 'qa-ddp-a')))['qualified'],
            true,
          );
          expect(
            (await control.run(ddpPlan(id: 'qa-ddp-b')))['qualified'],
            true,
          );
          final refused = await control.run(ddpPlan(id: 'qa-ddp-c'));
          expect(refused['phase'], 'PREFLIGHT_FAILED');
          expect(refused['dispatched_at'], isNull);
          expect(fake.submits, 2);
        },
      );

      test(
        'an earlier submission without a reservation blocks new spend',
        () async {
          final control = ddpController(_DdpFake(scratch).provider());
          File(p.join(runs.path, 'qa-ddp-old', 'orchestration.json'))
            ..createSync(recursive: true)
            ..writeAsStringSync(
              jsonEncode({
                'plan': ddpPlan(id: 'qa-ddp-old').json,
                'dispatched_at': now.toIso8601String(),
                'cleanup': 'VERIFIED',
              }),
            );
          await expectLater(
            control.run(ddpPlan()),
            completion(containsPair('phase', 'PREFLIGHT_FAILED')),
          );
        },
      );
    });

    group('provider', () {
      test('creates one private bucket and one labelled async session', () async {
        final fake = _DdpFake(scratch);
        final checkpoints = <Map<String, dynamic>>[];
        final provider = fake.ddp();
        await provider.preflight(ddpPlan());
        final remote = await provider.start(ddpPlan(), checkpoints.add);
        expect(remote['session_id'], sessionId);
        expect(
          [for (final c in checkpoints) c.keys.first],
          [
            'bucket',
            'bucket_confirmed',
            'submission_attempted',
            'submission_candidate_id',
            'session_id',
          ],
        );
        final create = fake.calls.singleWhere(
          (call) => call.take(3).join(' ') == 'storage buckets create',
        );
        expect(
          create,
          containsAll([
            'gs://ddp-qa-ddp',
            '--uniform-bucket-level-access',
            '--public-access-prevention',
            '--soft-delete-duration=0',
            '--labels=llamadart-validation=qa-ddp',
            '--project=test-project',
            '--account=tester@example.com',
          ]),
        );
        final upload = fake.calls.singleWhere(
          (call) => call.take(2).join(' ') == 'storage cp',
        );
        expect(
          upload.map((arg) => p.basename(arg)),
          containsAll(['app.apk', 'test.apk']),
        );
        expect(upload, contains('gs://ddp-qa-ddp/inputs/'));
        final submit = fake.calls.singleWhere(
          (call) => call.contains('submit'),
        );
        expect(
          submit,
          containsAll([
            'instrumentation',
            '--device=caiman-35',
            '--bucket-name=ddp-qa-ddp',
            '--async',
            '--flaky-test-attempts=1',
            '--instrumentation-timeout=10m',
            '--labels=llamadart-validation=qa-ddp,llamadart-profile=tiny-gguf-cpu',
            '--target-app=gs://ddp-qa-ddp/inputs/app.apk',
            '--test=gs://ddp-qa-ddp/inputs/test.apk',
            '--test-targets=class=com.example.llamadart_chat_example.MainActivityTest',
            '--paths-to-pull=$androidValidationDirectory',
          ]),
        );
      });

      test('a staged Android plan uploads and pushes the locked payload', () async {
        final staged = Directory(p.join(scratch.path, 'staged-bundle'))
          ..createSync();
        const bytes = [1, 3, 5, 7];
        final profile =
            jsonDecode(
                  File(
                    'packages/llamadart_validation/assets/profiles/gemma4-gguf-cpu.json',
                  ).readAsStringSync(),
                )
                as Map<String, dynamic>;
        final lock = (profile['model'] as Map<String, dynamic>)
          ..['bytes'] = bytes.length
          ..['sha256'] = sha256.convert(bytes).toString();
        File(
          p.join(staged.path, 'profile.json'),
        ).writeAsStringSync(jsonEncode(profile));
        File(p.join(staged.path, 'app.apk')).writeAsStringSync('app');
        File(p.join(staged.path, 'test.apk')).writeAsStringSync('test');
        File(p.join(staged.path, 'staged-model.gguf')).writeAsBytesSync(bytes);
        await writeBundleManifest(staged, {
          'target': 'android',
          'profile': 'gemma4-gguf-cpu',
          'source_dirty': false,
          'android_staged_model': true,
        });
        final selected = ddpPlan(
          bundleDirectory: staged,
          profile: 'gemma4-gguf-cpu',
          staged: true,
          settings: {'test_timeout_minutes': 25},
        );
        requireRemoteBundleTarget(selected, await verifyBundle(staged));
        final fake = _DdpFake(scratch);
        await fake.ddp().preflight(selected);
        await fake.ddp().start(selected, (_) {});
        final upload = fake.calls.singleWhere(
          (call) => call.take(2).join(' ') == 'storage cp',
        );
        expect(
          upload.map((arg) => p.basename(arg)),
          containsAll(['app.apk', 'test.apk', 'staged-model.gguf']),
        );
        final submit = fake.calls.singleWhere(
          (call) => call.contains('submit'),
        );
        expect(
          submit,
          containsAll([
            'instrumentation',
            '--instrumentation-timeout=25m',
            '--other-files-to-push=gs://ddp-qa-ddp/inputs/staged-model.gguf=/data/local/tmp/llamadart-validation-model.gguf',
            '--additional-test-options=validationStageModelName=${lock['filename']},validationStageModelSha256=${lock['sha256']},validationStageModelBytes=${bytes.length}',
          ]),
        );
        expect(
          fake.calls
              .singleWhere((call) => call.contains('submit'))
              .any((arg) => arg.startsWith('--other-files=')),
          false,
        );
      });

      const consumerSettings = {
        'android_consumer_device': {
          'model': 'SM-A057G',
          'api': 35,
          'class': 'old',
        },
      };

      test(
        'consumer plans reject other providers and missing device facts',
        () {
          for (final (target, settings) in [
            ('ddp-android', <String, dynamic>{}),
            (
              'ddp-android',
              {...consumerSettings, 'allow_virtual_device': true},
            ),
            (
              'firebase-android',
              {
                ...consumerSettings,
                'device_model': 'a05s',
                'device_version': '35',
              },
            ),
          ]) {
            expect(
              () => ddpPlan(
                target: target,
                settings: settings,
                profile: 'android-consumer-full',
                staged: true,
              ),
              throwsFormatException,
            );
          }
        },
      );

      test('consumer submits the separately staged model and exact tuple', () async {
        final selected = ddpPlan(
          profile: 'android-consumer-compact',
          settings: consumerSettings,
          staged: true,
        );
        final fake = _DdpFake(scratch);
        await fake.ddp().start(selected, (_) {});
        final submit = fake.calls.singleWhere(
          (call) => call.contains('submit'),
        );
        expect(
          submit,
          containsAll([
            '--flaky-test-attempts=1',
            '--test-targets=class=com.example.llamadart_chat_example.MainActivityTest',
            '--test-runner-class=androidx.test.runner.AndroidJUnitRunner',
            '--other-files-to-push=gs://ddp-qa-ddp/inputs/staged-model.gguf=/data/local/tmp/llamadart-smoke.gguf',
            '--additional-test-options=stageModel=true,androidQualificationScenario=consumer-cpu,androidConsumerDeviceClass=old,androidConsumerDeviceModel=SM-A057G,androidConsumerDeviceApi=35',
            '--paths-to-pull=/sdcard/Android/data/com.example.llamadart_chat_example/files/android_qualification',
          ]),
        );
        expect(submit.join(' '), isNot(contains('validationStageModel')));
      });

      test('consumer plan cannot consume a shared or wrong-profile bundle', () {
        final selected = ddpPlan(
          profile: 'android-consumer-full',
          settings: consumerSettings,
          staged: true,
        );
        final manifest = {
          'target': 'android',
          'profile': 'android-consumer-full',
          'android_staged_model': true,
        };
        expect(
          () => requireRemoteBundleTarget(selected, manifest),
          throwsStateError,
        );
        expect(
          () => requireRemoteBundleTarget(selected, {
            ...manifest,
            'android_consumer_cpu_profile': 'compact',
          }),
          throwsStateError,
        );
      });

      test('an unstaged Android plan pushes no model', () async {
        final fake = _DdpFake(scratch);
        await fake.ddp().preflight(ddpPlan());
        await fake.ddp().start(ddpPlan(), (_) {});
        final submit = fake.calls.singleWhere(
          (call) => call.contains('submit'),
        );
        expect(
          submit.where(
            (arg) =>
                arg.startsWith('--other-files-to-push') ||
                arg.startsWith('--additional-test-options'),
          ),
          isEmpty,
        );
      });

      test('an iOS plan submits the XCTest zip', () async {
        final ios = Directory(p.join(scratch.path, 'ios-bundle'))..createSync();
        File(p.join(ios.path, 'tests.zip')).writeAsStringSync('zip');
        File(
          'packages/llamadart_validation/assets/profiles/tiny-gguf-cpu.json',
        ).copySync(p.join(ios.path, 'profile.json'));
        await writeBundleManifest(ios, {
          'target': 'ios',
          'profile': 'tiny-gguf-cpu',
          'source_dirty': false,
        });
        final fake = _DdpFake(scratch, platform: 'iOS');
        final selected = ddpPlan(
          target: 'ddp-ios',
          bundleDirectory: ios,
          settings: {'device': 'iphone16pro-18-3'},
        );
        fake.device = 'iphone16pro-18-3';
        await fake.ddp().preflight(selected);
        await fake.ddp().start(selected, (_) {});
        final submit = fake.calls.singleWhere(
          (call) => call.contains('submit'),
        );
        expect(
          submit,
          containsAll([
            'xctest',
            '--device=iphone16pro-18-3',
            '--test=gs://ddp-qa-ddp/inputs/tests.zip',
            '--xctest-timeout=10m',
          ]),
        );
        expect(submit.where((arg) => arg.startsWith('--paths-to-pull')), [
          '--paths-to-pull=com.example.llamaDartChatExample:/Documents/validation/runs',
        ]);
        expect(
          submit.where((arg) => arg.startsWith('--other-files-to-push')),
          isEmpty,
        );
        expect(requireRemoteBundleTarget, isA<Function>());
        requireRemoteBundleTarget(selected, await verifyBundle(ios));
        expect(
          () => requireRemoteBundleTarget(ddpPlan(target: 'ddp-ios'), {
            'target': 'android',
            'profile': 'tiny-gguf-cpu',
          }),
          throwsStateError,
        );
      });

      for (final (id, payload) in [
        ('chat-gguf-cpu', 'staged-model.gguf'),
        ('qwen35-litert-gpu', 'staged-model.litertlm'),
      ]) {
        test(
          'a staged iOS plan uploads and pushes $payload, then pulls the journal',
          () async {
            final ios = await iosStagedBundle(id, payload);
            final model =
                (jsonDecode(
                          File(
                            p.join(ios.path, 'profile.json'),
                          ).readAsStringSync(),
                        )
                        as Map)['model']
                    as Map;
            final selected = RemotePlan({
              ...ddpPlan(
                target: 'ddp-ios',
                bundleDirectory: ios,
                profile: id,
                settings: {'device': 'iphone16pro-18-3'},
              ).json,
              'ios_staged_model': true,
            });
            final fake = _DdpFake(scratch, platform: 'iOS')
              ..device = 'iphone16pro-18-3';
            Duration? uploadTimeout;
            final provider = DdpProvider(
              execute: (binary, args, {directory, timeout, environment}) {
                if (args.take(2).join(' ') == 'storage cp') {
                  uploadTimeout = timeout;
                }
                return fake.call(
                  binary,
                  args,
                  directory: directory,
                  timeout: timeout,
                  environment: environment,
                );
              },
            );
            await provider.preflight(selected);
            await provider.start(selected, (_) {});
            expect(uploadTimeout, const Duration(minutes: 30));
            final upload = fake.calls.singleWhere(
              (call) => call.take(2).join(' ') == 'storage cp',
            );
            expect(
              upload,
              containsAll([
                p.join(ios.path, 'tests.zip'),
                p.join(ios.path, payload),
                'gs://ddp-qa-ddp/inputs/',
              ]),
            );
            final submit = fake.calls.singleWhere(
              (call) => call.contains('submit'),
            );
            expect(
              submit,
              containsAll([
                'xctest',
                '--test=gs://ddp-qa-ddp/inputs/tests.zip',
                '--other-files-to-push=gs://ddp-qa-ddp/inputs/$payload='
                    'com.example.llamaDartChatExample:/Documents/llamadart-staged/${model['sha256']}/${model['filename']}',
                '--paths-to-pull=com.example.llamaDartChatExample:/Documents/validation/runs',
              ]),
            );
            expect(
              submit.where(
                (arg) => arg.startsWith('--additional-test-options'),
              ),
              isEmpty,
            );
          },
        );
      }

      test(
        'preflight refuses unbilled projects and unsuitable devices',
        () async {
          for (final change in <void Function(_DdpFake)>[
            (f) => f.billing = false,
            (f) => f.platform = 'iOS',
            (f) => f.availability = 'NONE',
            (f) => f.bucketExists = true,
          ]) {
            final fake = _DdpFake(scratch);
            change(fake);
            await expectLater(
              fake.ddp().preflight(ddpPlan()),
              throwsStateError,
            );
            expect(fake.submits, 0);
          }
        },
      );

      test(
        'a lost submission response is not repeated and keeps the bucket',
        () async {
          final fake = _DdpFake(scratch)..submitResponseLost = true;
          final provider = fake.ddp();
          final remote = <String, dynamic>{};
          await expectLater(
            provider.start(ddpPlan(), remote.addAll),
            throwsStateError,
          );
          expect(fake.submits, 1);
          final cleanup = await provider.cleanup(ddpPlan(), remote);
          expect(cleanup['verified'], false);
          expect(fake.removed, 0);
          expect(fake.bucketExists, true);
        },
      );

      test(
        'a failure before any submission deletes only the owned bucket',
        () async {
          final fake = _DdpFake(scratch)..uploadFails = true;
          final provider = fake.ddp();
          final remote = <String, dynamic>{};
          await expectLater(
            provider.start(ddpPlan(), remote.addAll),
            throwsStateError,
          );
          expect(fake.submits, 0);
          expect((await provider.cleanup(ddpPlan(), remote))['verified'], true);
          expect(fake.bucketExists, false);
          expect(
            (await provider.cleanup(
              ddpPlan(),
              <String, dynamic>{},
            ))['verified'],
            true,
          );
        },
      );

      test('cleanup refuses a bucket carrying another run label', () async {
        final fake = _DdpFake(scratch);
        final provider = fake.ddp();
        final remote = await provider.start(ddpPlan(), (_) {});
        fake.bucketLabels = {'llamadart-validation': 'qa-other'};
        await expectLater(
          provider.cleanup(ddpPlan(), {...remote, 'results_collected': true}),
          throwsStateError,
        );
        fake.bucketLabels = {};
        await expectLater(
          provider.cleanup(ddpPlan(), {...remote, 'results_collected': true}),
          throwsStateError,
        );
        expect(fake.removed, 0);
      });

      test(
        'cleanup cancels a running session, then proves the bucket gone',
        () async {
          final fake = _DdpFake(scratch)..state = 'RUNNING';
          final provider = DdpProvider(execute: fake.call, delay: (_) async {});
          final remote = await provider.start(ddpPlan(), (_) {});
          final cleanup = await provider.cleanup(ddpPlan(), remote);
          expect(cleanup['verified'], true);
          expect(fake.cancels, 1);
          expect(fake.bucketExists, false);
          expect(fake.calls.last.take(3).join(' '), 'storage buckets list');
        },
      );

      test('cleanup is unverified while the bucket is still listed', () async {
        final fake = _DdpFake(scratch)..listIgnoresDeletion = true;
        final provider = fake.ddp();
        final remote = await provider.start(ddpPlan(), (_) {});
        final cleanup = await provider.cleanup(ddpPlan(), {
          ...remote,
          'results_collected': true,
        });
        expect(cleanup['verified'], false);
        expect(fake.removed, 1);
      });

      test('a session that will not cancel keeps the bucket', () async {
        final fake = _DdpFake(scratch)
          ..state = 'RUNNING'
          ..cancelIgnored = true;
        final provider = DdpProvider(execute: fake.call, delay: (_) async {});
        final remote = await provider.start(ddpPlan(), (_) {});
        final cleanup = await provider.cleanup(ddpPlan(), remote);
        expect(cleanup['verified'], false);
        expect(fake.removed, 0);
      });

      test(
        'collect finds the retained session layout and its device log',
        () async {
          final fake = _DdpFake(scratch);
          final provider = fake.ddp();
          final remote = await provider.start(ddpPlan(), (_) {});
          final output = Directory(p.join(scratch.path, 'pulled'));
          await provider.collect(ddpPlan(), remote, output);
          final execution = p.join(
            output.path,
            sessionId,
            'job-000',
            'execution-000',
          );
          expect(File(p.join(execution, 'logcat.txt')).existsSync(), true);
          final journal = Directory(execution)
              .listSync(recursive: true)
              .whereType<File>()
              .where((file) => p.basename(file.path) == 'events.jsonl');
          expect(journal, hasLength(1));
          expect(
            p.posix.joinAll(p.split(journal.single.path)),
            contains('files/validation/runs/app-1796471859315744'),
          );
          expect(File(p.join(output.path, 'session.json')).existsSync(), true);
        },
      );

      test(
        'collect needs a terminal session and exactly one execution',
        () async {
          final fake = _DdpFake(scratch)..state = 'RUNNING';
          final provider = fake.ddp();
          final remote = await provider.start(ddpPlan(), (_) {});
          final output = Directory(p.join(scratch.path, 'pulled'));
          await expectLater(
            provider.collect(ddpPlan(), remote, output),
            throwsStateError,
          );
          fake
            ..state = 'DONE'
            ..extraExecution = true;
          await expectLater(
            provider.collect(ddpPlan(), remote, output),
            throwsStateError,
          );
        },
      );

      test('a failed describe is a retryable transport failure', () async {
        final fake = _DdpFake(scratch);
        final provider = fake.ddp();
        final remote = await provider.start(ddpPlan(), (_) {});
        fake.describeFails = true;
        await expectLater(
          provider.status(ddpPlan(), remote),
          throwsA(
            isA<RemoteProviderFailure>().having(
              (failure) => failure.retryable,
              'retryable',
              true,
            ),
          ),
        );
      });

      test('an unlabelled device log never becomes a second journal', () async {
        final profile =
            jsonDecode(
                  File(p.join(bundle.path, 'profile.json')).readAsStringSync(),
                )
                as Map;
        final run = Directory(p.join(scratch.path, 'ddp-collected'));
        final journal = jsonEncode({'type': 'manifest', 'profile': profile});
        final execution = p.join(
          run.path,
          'remote-results',
          sessionId,
          'job-000',
          'execution-000',
        );
        File(
            p.join(
              execution,
              'artifacts/sdcard/Android/data/com.example.llamadart_chat_example/files/validation/runs/app-1/events.jsonl',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('$journal\n');
        File(p.join(execution, 'logcat.txt')).writeAsStringSync(
          '12-05 03:57:01.381  7035  7360 I flutter : LLAMADART_VALIDATION {"type":"manifest","truncated":\n',
        );
        final commands = <String>[];
        await assessCollectedRun(
          scratch.path,
          ddpPlan(),
          run,
          execute:
              (executable, arguments, {directory, timeout, environment}) async {
                commands.add(arguments.take(2).join(' '));
                if (arguments.first == 'pub') {
                  return const CommandResult(0, '', '');
                }
                File(p.join(arguments[2], 'results.json')).writeAsStringSync(
                  jsonEncode({
                    'manifest': {'environment': {}, 'profile': profile},
                    'summary': {'qualified': false},
                  }),
                );
                return const CommandResult(1, '', '');
              },
        );
        expect(commands, ['pub get', 'run bin/report.dart']);
        expect(
          File(p.join(run.path, 'report', 'events.jsonl')).readAsStringSync(),
          '$journal\n',
        );
      });
    });
  });

  group('iOS XCTest native log', () {
    const fixtures = 'packages/llamadart_validation/test/fixtures/ios_xctest';
    String read(String name) =>
        File('$fixtures/$name').readAsStringSync().replaceAll('\r\n', '\n');
    final console = read('decision-gguf-metal.xcodebuild_output.txt');
    final journal = read('decision-gguf-metal.events.jsonl');
    final native = read('decision-gguf-metal.native.txt');
    final chat = read('chat-gguf-metal.xcodebuild_output.txt');
    const stray = 'load_tensors: offloaded 1/29 layers to GPU\n';

    test('is the lines between the records that match the journal', () {
      expect(boundConsoleNativeLog(console, journal), native);
      expect(boundConsoleNativeLog('$stray$console$stray', journal), native);
      expect(
        boundConsoleNativeLog(
          chat,
          [
            for (final line in LineSplitter.split(chat))
              if (line.startsWith('LLAMADART_VALIDATION '))
                line.substring('LLAMADART_VALIDATION '.length),
          ].join('\n'),
        ),
        allOf(
          contains('offloaded 25/25 layers'),
          isNot(contains('LLAMADART_VALIDATION')),
          isNot(contains('RunnerTests')),
        ),
      );
    });

    test('is unbound when the records differ from the journal', () {
      final lines = LineSplitter.split(console).toList();
      final markers = [
        for (var i = 0; i < lines.length; i++)
          if (lines[i].startsWith('LLAMADART_VALIDATION ')) i,
      ];
      for (final (name, text) in [
        ('another run first', '$chat$console'),
        ('another run last', '$console$chat'),
        ('missing record', (lines..removeAt(markers[3])).join('\n')),
        ('no records', native),
      ]) {
        expect(boundConsoleNativeLog(text, journal), isNull, reason: name);
      }
      expect(boundConsoleNativeLog(console, ''), isNull);
    });

    test('reaches the reporter only from one bound source', () async {
      File(
        'packages/llamadart_validation/assets/profiles/decision-gguf-metal.json',
      ).copySync(p.join(bundle.path, 'profile.json'));
      Future<String?> collect(
        Map<String, String> files, {
        String target = 'firebase-ios',
      }) async {
        final run = Directory(p.join(scratch.path, 'collected-ios'));
        if (run.existsSync()) run.deleteSync(recursive: true);
        for (final MapEntry(:key, :value) in files.entries) {
          File(p.join(run.path, key))
            ..createSync(recursive: true)
            ..writeAsStringSync(value);
        }
        String? log;
        try {
          await assessCollectedRun(
            Directory.current.path,
            target == 'firebase-ios'
                ? plan(target: target, profile: 'decision-gguf-metal')
                : RemotePlan({
                    ...plan(
                      target: 'firebase-ios',
                      profile: 'decision-gguf-metal',
                    ).json,
                    'target': target,
                    'settings': {
                      'device': 'iphone17pro-26-5',
                      'test_timeout_minutes': 10,
                      'usd_per_minute': 0.083,
                      'budget': {
                        'verified_at': now.toIso8601String(),
                        'evidence': 'checked billing console',
                        'window_start': now
                            .subtract(const Duration(hours: 1))
                            .toIso8601String(),
                        'expires_at': now
                            .add(const Duration(hours: 6))
                            .toIso8601String(),
                        'maximum_run_usd': 1,
                        'maximum_total_usd': 2,
                      },
                    },
                  }),
            run,
            execute:
                (
                  executable,
                  arguments, {
                  directory,
                  timeout,
                  environment,
                }) async {
                  final index = arguments.indexOf('--native-log');
                  if (index >= 0) {
                    log = File(arguments[index + 1]).readAsStringSync();
                  }
                  return const CommandResult(0, '', '');
                },
          );
        } on ValidationAssessmentFailure catch (error) {
          expect('$error', contains('wrote no results.json'));
        }
        return log;
      }

      const device = 'remote-results/qa-one/iphone16pro-18.3-en-portrait';
      const attachment = 'xctest-attachments-0/events.jsonl';
      expect(
        await collect({
          '$device/xcodebuild_output.log': console,
          attachment: journal,
        }),
        native,
      );
      expect(
        await collect({'$device/xcodebuild_output.log': '$chat$console'}),
        isNull,
      );
      expect(
        await collect({
          '$device/xcodebuild_output.log': '$chat$console',
          attachment: journal,
        }),
        isNull,
      );
      expect(
        await collect({
          '$device/xcodebuild_output.log': console,
          '$device/stderr.log': stray,
          attachment: journal,
        }),
        isNull,
      );
      expect(
        await collect({'$device/stderr.log': stray, attachment: journal}),
        stray,
      );

      final records = [
        for (final line in LineSplitter.split(console))
          if (line.startsWith('LLAMADART_VALIDATION ')) line,
      ].join('\n');
      const exportedJournal =
          'xctest-attachments-0/6A495A17-447B-4B4C-A981-6207DA86A49A.jsonl';
      const exportedLog =
          'xctest-attachments-0/2D7BA836-EA2F-4F1B-B30C-1BA14AAF8A8D.log';
      String manifest(List<List<(String, String)>> tests) => jsonEncode([
        for (final (i, test) in tests.indexed)
          {
            'testIdentifier': 'RunnerTests/test$i()',
            'attachments': [
              for (final (file, name) in test)
                {
                  'exportedFileName': p.basename(file),
                  'suggestedHumanReadableName':
                      '${p.basenameWithoutExtension(name)}_0_'
                      'A450586D-A0F2-42A7-BFFE-3AF9C90E750$i'
                      '${p.extension(name)}',
                },
            ],
          },
      ]);
      final bound = manifest([
        [(exportedJournal, 'events.jsonl'), (exportedLog, 'stderr.log')],
      ]);
      final console2 = '$records\n';
      Map<String, String> firebase([Map<String, String> more = const {}]) => {
        '$device/xcodebuild_output.log': console2,
        'xctest-attachments-0/manifest.json': bound,
        exportedJournal: journal,
        exportedLog: native,
        ...more,
      };
      expect(
        await collect(firebase()),
        native,
        reason: 'stderr.log attached beside the journal, as XCTest exports it',
      );
      const otherText = 'xctest-attachments-1/other.txt';
      expect(
        await collect(
          firebase({
            'xctest-attachments-1/manifest.json': manifest([
              [(otherText, 'diagnostics.txt')],
            ]),
            otherText: stray,
            'xctest-attachments-1/nested/empty.log': '',
          }),
        ),
        native,
      );
      const limit = 8 * 1024 * 1024;
      final maximumLog = '$native${'x' * (limit - native.length)}';
      expect(
        await collect(firebase({exportedLog: maximumLog})),
        hasLength(limit),
      );
      for (final (name, files) in [
        (
          'an oversized exported stderr.log',
          firebase({exportedLog: '$maximumLog\n'}),
        ),
        (
          'a second export containing an unlisted log',
          firebase({
            'xctest-attachments-1/manifest.json': manifest([[]]),
            'xctest-attachments-1/other.log': stray,
          }),
        ),
        (
          'a second export containing an unlisted text file',
          firebase({'xctest-attachments-1/other.txt': stray}),
        ),
        (
          'a second export containing a nested log',
          firebase({'xctest-attachments-1/nested/other.log': stray}),
        ),
        (
          'native lines on the console too',
          firebase({'$device/xcodebuild_output.log': console}),
        ),
        (
          'stderr.log attached to another test than the journal',
          firebase({
            'xctest-attachments-0/manifest.json': manifest([
              [(exportedJournal, 'events.jsonl')],
              [(exportedLog, 'stderr.log')],
            ]),
          }),
        ),
        (
          'a second exported stderr.log',
          firebase({
            'xctest-attachments-0/manifest.json': manifest([
              [
                (exportedJournal, 'events.jsonl'),
                (exportedLog, 'stderr.log'),
                ('xctest-attachments-0/other.log', 'stderr.log'),
              ],
            ]),
            'xctest-attachments-0/other.log': native,
          }),
        ),
        (
          'a journal attachment of another run',
          firebase({
            exportedJournal: journal.replaceFirst(
              '"id":"decision-gguf-metal"',
              '"id":"chat-gguf-metal"',
            ),
          }),
        ),
        (
          'two journal attachments in the test',
          firebase({
            'xctest-attachments-0/manifest.json': manifest([
              [
                (exportedJournal, 'events.jsonl'),
                ('xctest-attachments-0/copy.jsonl', 'events.jsonl'),
                (exportedLog, 'stderr.log'),
              ],
            ]),
            'xctest-attachments-0/copy.jsonl': journal,
          }),
        ),
        (
          'another test attaching a stderr.log too',
          firebase({
            'xctest-attachments-0/manifest.json': manifest([
              [(exportedJournal, 'events.jsonl'), (exportedLog, 'stderr.log')],
              [('xctest-attachments-0/other.log', 'stderr.log')],
            ]),
            'xctest-attachments-0/other.log': native,
          }),
        ),
        (
          'an oversized device stderr.log beside the exported one',
          firebase({'$device/stderr.log': '${'x' * (8 * 1024 * 1024)}\n'}),
        ),
        (
          'a second export without a manifest',
          firebase({
            'xctest-attachments-1/6A495A17-447B-4B4C-A981-6207DA86A49B.jsonl':
                journal,
            'xctest-attachments-1/2D7BA836-EA2F-4F1B-B30C-1BA14AAF8A8C.log':
                native,
          }),
        ),
        (
          'a second export with an unreadable manifest',
          firebase({
            'xctest-attachments-1/manifest.json': 'not json',
            'xctest-attachments-1/2D7BA836-EA2F-4F1B-B30C-1BA14AAF8A8C.log':
                native,
          }),
        ),
        (
          'a device stderr.log beside the exported one',
          firebase({'$device/stderr.log': stray}),
        ),
        (
          'a device stderr.log and a copy of the journal',
          {
            '$device/xcodebuild_output.log': console2,
            '$device/stderr.log': native,
            '$device/diagnostic-copy.jsonl': journal,
            attachment: journal,
          },
        ),
        (
          'a journal and log under the device results',
          {
            '$device/xcodebuild_output.log': console2,
            '$device/diagnostics/events.jsonl': journal,
            '$device/diagnostics/stderr.log': native,
          },
        ),
        (
          'a literal stderr.log beside the journal export',
          {
            '$device/xcodebuild_output.log': console2,
            attachment: journal,
            'xctest-attachments-0/stderr.log': native,
          },
        ),
      ]) {
        expect(await collect(files) == null, isTrue, reason: name);
      }
      expect(
        await collect(
          firebase({
            'xctest-attachments-0/manifest.json': manifest([
              [(exportedJournal, 'events.jsonl')],
            ]),
          }),
        ),
        isNull,
        reason: 'an unlisted log cannot qualify as the bound stderr',
      );
      expect(
        await collect(firebase(), target: 'ddp-ios'),
        '',
        reason: 'only Firebase reads an exported stderr.log',
      );
      expect(
        await collect({
          'remote-results/qa-one/iphone17pro-26.5/validation/runs/id/stderr.log':
              native,
          'remote-results/qa-one/iphone17pro-26.5/validation/runs/id/events.jsonl':
              journal,
        }, target: 'ddp-ios'),
        native,
        reason: 'a pulled run directory',
      );
    });
  });

  group('Firebase Android device log', () {
    const fixtures =
        'packages/llamadart_validation/test/fixtures/android_logcat';
    const sha =
        '181938105e0eefd105961417e8da75903eacda102c4fce9ce90f50b97139a63c';
    const mention = 'shared validation: gemma4-litert-gpu';
    String read(String name) =>
        File('$fixtures/$name').readAsStringSync().replaceAll('\r\n', '\n');
    final logcat = read('pixel9pro-gemma4-litert-gpu.logcat.txt');
    final journal = read('pixel9pro-gemma4-litert-gpu.events.jsonl');
    final galaxy = read('galaxys24-gemma4-litert-gpu.logcat.txt');
    final galaxyJournal = read('galaxys24-gemma4-litert-gpu.events.jsonl');
    final cpu = read('pixel9pro-chat-litert-cpu.logcat.txt');

    Future<String?> bind(String logcat, String journal) => boundLogcatNativeLog(
      Stream.fromIterable(LineSplitter.split(logcat)),
      journal,
    );
    String lines(String text, bool Function(String) keep) =>
        LineSplitter.split(text).where(keep).map((line) => '$line\n').join();
    String process(String text, String pid) {
      final all = LineSplitter.split(text).toList();
      final start = all.indexWhere(
        (line) => line.contains(' I flutter : 00:00 +0: $mention'),
      );
      return all
          .skip(start)
          .where((line) => line.split(RegExp(' +')).elementAtOrNull(2) == pid)
          .map((line) => '$line\n')
          .join();
    }

    String manifest(void Function(Map<String, dynamic>) edit) {
      final records = LineSplitter.split(journal).toList();
      final first = jsonDecode(records.first) as Map<String, dynamic>;
      edit(first);
      return [jsonEncode(first), ...records.skip(1)].join('\n');
    }

    test('is the app process from its test start record onward', () async {
      for (final (text, events, pid, adapter) in [
        (logcat, journal, '22950', 'Mali-G715'),
        (galaxy, galaxyJournal, '27418', 'Adreno (TM) 750'),
      ]) {
        final bound = await bind(text, events);
        expect(bound, process(text, pid));
        expect('Selected adapter: $adapter'.allMatches(bound!), hasLength(3));
        expect(bound, isNot(contains('ActivityManager')));
        expect(text, contains('ActivityManager'));
        // Lines the process logged before the test started belong to no run.
        expect(bound, isNot(contains('TestRunner: run started')));
        expect(text, contains(' $pid '));
        expect(text, contains('TestRunner: run started'));
      }
      // Another process cannot add or contradict evidence.
      final stray =
          '10-13 02:44:28.010   999   999 I native  : I0000 '
          '00:00:1791884668.010531     999 environment.cc:532] Selected '
          'adapter: SwiftShader, arch=, vendor=, backend=Vulkan, '
          'adapterType=CPU\n'
          '10-13 02:44:28.011   999   999 I flutter : Model x loaded from '
          '/data/files/validation/models/${'a' * 64}/x\n'
          '10-13 02:30:00.000   999   999 I native  : I0000 '
          '00:00:1000000000.000000     999 engine.cc:1] old\n';
      expect(await bind('$logcat$stray', journal), process(logcat, '22950'));
      expect(await bind('$stray$logcat', journal), process(logcat, '22950'));
    });

    test('is unbound unless exactly one run of the profile wrote it', () async {
      final start = LineSplitter.split(
        logcat,
      ).singleWhere((line) => line.endsWith('+0: $mention'));
      final first = RegExp(r'00:00:(\d+)\.(\d{6}) ').firstMatch(logcat)!;
      final firstStamp = DateTime.fromMicrosecondsSinceEpoch(
        int.parse(first[1]!) * 1000000 + int.parse(first[2]!),
        isUtc: true,
      );
      String at(Duration offset) => manifest(
        (m) => m['started_at'] = firstStamp.add(offset).toIso8601String(),
      );
      expect(await bind(logcat, at(Duration.zero)), isNotNull);
      for (final (name, text, events) in [
        ('two start records', '$logcat$start\n', journal),
        (
          'a second process started the same test',
          '$logcat${start.replaceFirst(' 22950 22950 ', '   999   999 ')}\n',
          journal,
        ),
        (
          'another process mentions the test',
          '${logcat}10-13 02:45:35.431   999   999 I TestRunner: started: '
              '$mention(com.example.MainActivityTest)\n',
          journal,
        ),
        (
          'a mention before the start record',
          '10-13 02:37:11.000 22950 23050 I TestRunner: started: '
              '$mention(com.example.MainActivityTest)\n$logcat',
          journal,
        ),
        (
          'the process also ran another profile',
          '${logcat}10-13 02:45:35.431 22950 23050 I TestRunner: started: '
              '$mention-long(com.example.MainActivityTest)\n',
          journal,
        ),
        ('a mention outside a device log record', '$logcat$mention\n', journal),
        ('no start record', lines(logcat, (line) => line != start), journal),
        (
          'the start record is another process',
          logcat.replaceFirst(
            start,
            start.replaceFirst(' 22950 22950 ', '   999   999 '),
          ),
          journal,
        ),
        (
          'only another process ran the test',
          lines(
            logcat,
            (line) => !line.contains(mention) || line == start,
          ).replaceFirst(
            start,
            start.replaceFirst(' 22950 22950 ', '   999   999 '),
          ),
          journal,
        ),
        ('another profile ran', cpu, journal),
        (
          'only another profile started',
          lines(
            logcat,
            (line) => !line.contains(mention) || line == start,
          ).replaceFirst(
            start,
            start.replaceFirst(mention, 'shared validation: other'),
          ),
          journal,
        ),
        (
          'a model from another directory',
          logcat.replaceAll(sha, 'a' * 64),
          journal,
        ),
        (
          'one load from another directory',
          logcat.replaceFirst('models/$sha/', 'models/${'a' * 64}/'),
          journal,
        ),
        (
          'the journal locks another model',
          logcat,
          manifest(
            (m) => ((m['profile'] as Map)['model'] as Map)['sha256'] = 'a' * 64,
          ),
        ),
        (
          'a model outside the validation cache',
          logcat.replaceFirst('/validation/models/$sha/', '/models/'),
          journal,
        ),
        (
          'no model load',
          lines(logcat, (line) => !line.contains(' loaded from ')),
          journal,
        ),
        (
          'a native line one microsecond early',
          logcat,
          at(const Duration(microseconds: 1)),
        ),
        ('native lines a day early', logcat, at(const Duration(days: 1))),
        (
          'no epoch timestamp',
          lines(
            logcat,
            (line) => !RegExp(r' [IWEF]0000 00:00:\d').hasMatch(line),
          ),
          journal,
        ),
        (
          'a local start time',
          logcat,
          manifest((m) => m['started_at'] = '2026-10-13T02:44:27.686436'),
        ),
        ('no start time', logcat, manifest((m) => m.remove('started_at'))),
        (
          'a first record that is not a manifest',
          logcat,
          manifest((m) => m['type'] = 'case'),
        ),
        ('an untyped first record', logcat, manifest((m) => m.remove('type'))),
        (
          'an iOS journal',
          logcat,
          manifest((m) => (m['environment'] as Map)['platform'] = 'ios'),
        ),
        (
          'a CPU journal',
          logcat,
          manifest((m) => (m['profile'] as Map)['backend'] = 'cpu'),
        ),
        (
          'a GGUF journal',
          logcat,
          manifest((m) => (m['profile'] as Map)['runtime'] = 'gguf'),
        ),
        ('no journal', logcat, ''),
        ('no device log', '', journal),
      ]) {
        expect(await bind(text, events), isNull, reason: name);
      }
    });

    test('is bound to the run at both ends of its time', () async {
      const window = 10 * 1000000;
      const skew = 100 * 1000;
      const month = 30 * 24 * 3600 * 1000000;
      final stamp = RegExp(r' [IWEF]0000 00:00:(\d+)\.(\d{6}) ');
      DateTime logged(String line) => DateTime.parse(
        '2026-${line.substring(0, 5)}T${line.substring(6, 18)}Z',
      );
      // The epoch time of the test start record and of the first native line.
      (int, int) times(String text) {
        final entries = LineSplitter.split(text).toList();
        final began = entries.singleWhere(
          (line) => line.endsWith('+0: $mention'),
        );
        final native = entries.firstWhere(stamp.hasMatch);
        final epoch = stamp.firstMatch(native)!;
        final first = int.parse(epoch[1]!) * 1000000 + int.parse(epoch[2]!);
        return (
          first - logged(native).difference(logged(began)).inMicroseconds,
          first,
        );
      }

      (int, int) identity(String events) {
        final first = jsonDecode(LineSplitter.split(events).first) as Map;
        return (
          int.parse((first['run_id'] as String).substring(4)),
          DateTime.parse(first['started_at'] as String).microsecondsSinceEpoch,
        );
      }

      for (final (text, events) in [
        (logcat, journal),
        (galaxy, galaxyJournal),
      ]) {
        final (testStart, firstStamp) = times(text);
        final (minted, started) = identity(events);
        expect(minted - testStart, inInclusiveRange(300000, 400000));
        expect(firstStamp - started, inInclusiveRange(100000, 200000));
      }
      final (testStart, firstStamp) = times(logcat);
      final (minted, started) = identity(journal);
      final (galaxyMinted, galaxyStarted) = identity(galaxyJournal);
      String run({Object? id, int? at}) => manifest((m) {
        if (id != null) m['run_id'] = id is int ? 'app-$id' : id;
        if (at != null) {
          m['started_at'] = DateTime.fromMicrosecondsSinceEpoch(
            at,
            isUtc: true,
          ).toIso8601String();
        }
      });
      // The start record relogged just before the first load, so that only
      // the order of the run id and the start time is left to decide.
      final began = LineSplitter.split(
        logcat,
      ).singleWhere((line) => line.endsWith('+0: $mention'));
      final late = logcat.replaceFirst(
        began,
        began.replaceFirst('02:37:12.167', '02:44:27.500'),
      );
      expect(late, isNot(logcat));

      for (final (name, text, events) in [
        ('the recorded journal', logcat, journal),
        ('a run id at the window', logcat, run(id: testStart + window)),
        ('a run id at the clock slack', logcat, run(id: testStart - skew)),
        ('a start time at the window', logcat, run(at: firstStamp - window)),
        ('a start time at the first native line', logcat, run(at: firstStamp)),
        ('a run id at the start time', late, run(id: started)),
      ]) {
        expect(await bind(text, events), isNotNull, reason: name);
      }
      for (final (name, text, events) in [
        ('the journal of the other device run', galaxy, journal),
        ('the device log of the other device run', logcat, galaxyJournal),
        ('the other run under this run id', galaxy, run(at: galaxyStarted)),
        ('the other run under this start time', galaxy, run(id: galaxyMinted)),
        (
          'a journal dated 30 days earlier',
          logcat,
          run(id: minted - month, at: started - month),
        ),
        ('a start time 30 days earlier', logcat, run(at: started - month)),
        ('a run id 30 days earlier', logcat, run(id: minted - month)),
        ('the run id of the other device run', logcat, run(id: galaxyMinted)),
        ('a run id past the window', logcat, run(id: testStart + window + 1)),
        (
          'a run id before the start record',
          logcat,
          run(id: testStart - skew - 1),
        ),
        (
          'a start time before the window',
          logcat,
          run(at: firstStamp - window - 1),
        ),
        ('a run id after the start time', late, run(id: started + 1)),
        ('a run id that is not a time', logcat, run(id: 'app-1')),
        ('a run id with another prefix', logcat, run(id: 'qa-$minted')),
        ('a run id with a suffix', logcat, run(id: 'app-$minted-2')),
        ('a longer run id', logcat, run(id: 'app-${minted}0')),
        ('a zero-padded run id', logcat, run(id: 'app-000$minted')),
        ('a numeric run id', logcat, manifest((m) => m['run_id'] = minted)),
        ('no run id', logcat, manifest((m) => m.remove('run_id'))),
      ]) {
        expect(await bind(text, events), isNull, reason: name);
      }
    });

    test('measures the time since the test start without a year', () async {
      // A run whose first native line is logged at `loaded` and stamped
      // `first`, with a run id minted `mintedBefore` that line.
      Future<String?> synthetic(
        String began,
        String loaded,
        DateTime first, {
        required Duration mintedBefore,
      }) {
        final events = manifest((m) {
          m['started_at'] = first
              .subtract(const Duration(milliseconds: 100))
              .toIso8601String();
          m['run_id'] =
              'app-${first.subtract(mintedBefore).microsecondsSinceEpoch}';
        });
        final epoch = first.microsecondsSinceEpoch;
        return bind(
          '$began 100 100 I flutter : 00:00 +0: $mention\n'
          '$loaded 100 100 I flutter : Model m loaded from '
          '/data/files/validation/models/$sha/m\n'
          '$loaded 100 101 W native  : W0000 00:00:${epoch ~/ 1000000}.'
          '${'${epoch % 1000000}'.padLeft(6, '0')}     101 engine.cc:1] x\n',
          events,
        );
      }

      const elapsed = Duration(seconds: 5);
      const day = Duration(days: 1);
      for (final (name, began, loaded, first, since) in [
        // The device is seven hours behind UTC.
        (
          'the same day',
          '10-13 02:44:22.829',
          '10-13 02:44:27.829',
          DateTime.utc(2026, 10, 13, 9, 44, 27, 829),
          elapsed,
        ),
        (
          'across New Year',
          '12-31 23:59:57.000',
          '01-01 00:00:02.000',
          DateTime.utc(2027, 1, 1, 7, 0, 2),
          elapsed,
        ),
        // The device is nine hours ahead of UTC, which is still last year.
        (
          'across New Year ahead of UTC',
          '12-31 23:59:57.000',
          '01-01 00:00:02.000',
          DateTime.utc(2026, 12, 31, 15, 0, 2),
          elapsed,
        ),
        (
          'into March',
          '02-28 23:59:57.000',
          '03-01 00:00:02.000',
          DateTime.utc(2027, 3, 1, 7, 0, 2),
          elapsed,
        ),
        (
          'into March of a leap year',
          '02-28 23:59:57.000',
          '03-01 00:00:02.000',
          DateTime.utc(2028, 3, 1, 7, 0, 2),
          elapsed + day,
        ),
        // The device clock moves from eight to seven hours behind UTC.
        (
          'across the start of daylight saving time',
          '03-08 01:59:57.000',
          '03-08 03:00:02.000',
          DateTime.utc(2026, 3, 8, 10, 0, 2),
          elapsed,
        ),
        (
          'across the end of daylight saving time',
          '11-01 01:59:57.000',
          '11-01 01:00:02.000',
          DateTime.utc(2026, 11, 1, 9, 0, 2),
          elapsed,
        ),
        // A half-hour change, as on Lord Howe Island.
        (
          'across a half-hour daylight saving change',
          '10-04 01:59:57.000',
          '10-04 02:30:02.000',
          DateTime.utc(2026, 10, 3, 15, 30, 2),
          elapsed,
        ),
      ]) {
        expect(
          await synthetic(began, loaded, first, mintedBefore: since),
          isNotNull,
          reason: name,
        );
        for (final other in [since + day, since - day, since + elapsed * 3]) {
          expect(
            await synthetic(began, loaded, first, mintedBefore: other),
            isNull,
            reason: '$name, minted $other before the first native line',
          );
        }
      }
      // Only a daylight saving change explains a jump in the device clock.
      for (final (began, loaded, first) in [
        (
          '03-08 01:59:57.000',
          '03-08 03:30:02.000',
          DateTime.utc(2026, 3, 8, 10, 0, 2),
        ),
        (
          '03-08 01:59:57.000',
          '03-08 04:00:02.000',
          DateTime.utc(2026, 3, 8, 10, 0, 2),
        ),
        (
          '11-01 01:59:57.000',
          '11-01 00:00:02.000',
          DateTime.utc(2026, 11, 1, 9, 0, 2),
        ),
      ]) {
        expect(
          await synthetic(began, loaded, first, mintedBefore: elapsed),
          isNull,
          reason: 'a clock jump from $began to $loaded',
        );
      }
    });

    test('keeps no service URL wherever the process logs it', () async {
      for (final text in [logcat, galaxy, cpu]) {
        expect(text, isNot(contains('://')));
        expect(text, isNot(contains('VM service')));
      }
      final began = LineSplitter.split(
        logcat,
      ).singleWhere((line) => line.endsWith('+0: $mention'));
      const prefix = '10-13 02:37:12.500 22950 23091';
      const url = 'http://127.0.0.1:33441/fixtureAuthCode=/';
      Future<String?> after(String record) =>
          bind(logcat.replaceFirst('$began\n', '$began\n$record\n'), journal);
      expect(
        await after('$prefix I flutter : Running on the device'),
        contains('$began\n$prefix I flutter : Running on the device\n'),
      );

      // The announcement is printed by another thread, so it can follow the
      // start record.
      for (final announcement in [
        '$prefix I flutter : The Dart VM service is listening on $url',
        '$prefix I flutter : Dart VM service is listening on $url',
        '$prefix I flutter : The Dart VM service is listening on '
            'http://0.0.0.0:8181/fixtureAuthCode=/',
      ]) {
        expect(
          await after(announcement),
          process(logcat, '22950'),
          reason: announcement,
        );
        expect(
          await bind('$logcat$announcement\n', journal),
          process(logcat, '22950'),
          reason: announcement,
        );
      }
      // Any other line with such a URL could lose more than the URL, so the
      // log is left unbound instead of being edited.
      for (final record in [
        '$prefix E native  : Falling back to CPU $url',
        '$prefix I flutter : The Dart VM service is listening on $url '
            'Falling back to CPU',
        '$prefix I native  : The Dart VM service is listening on $url',
        '$prefix I flutter : Falling back to CPU. The Dart VM service is '
            'listening on $url',
        '$prefix I flutter : The Flutter DevTools debugger and profiler on '
            'Pixel 9 Pro is available at: http://10.0.0.2:9101?uri=x',
        '$prefix I flutter : The Dart VM service is listening on '
            'http://0.0.0.0:8181/fixtureAuthCode=/ too',
        // A marker in the dropped URL token must still be seen.
        '$prefix I flutter : The Dart VM service is listening on '
            'http://127.0.0.1:33441/VK_ERROR_DEVICE_LOST/',
        '$prefix I flutter : connecting ws://127.0.0.1:33441/fixtureAuthCode=',
        '$prefix I flutter : connecting http://localhost:33441/fixtureAuthCode',
        '$prefix I flutter : connecting http://[::1]:33441/fixtureAuthCode=/',
        '$prefix I flutter : connecting http://127.0.0.1/fixtureAuthCode=/',
        // Loopback, unspecified and other IP-literal hosts in any spelling.
        for (final host in [
          '0.0.0.0',
          'LOCALHOST',
          'localhost.',
          'dev.localhost',
          '127.1',
          '2130706433',
          '0x7f000001',
          '0177.0.0.1',
          '10.0.2.15',
          '[0:0:0:0:0:0:0:1]',
          '[::ffff:127.0.0.1]',
          'user@127.0.0.1',
        ])
          '$prefix I flutter : connecting http://$host:33441/fixtureAuthCode=/',
        '$prefix I flutter : connecting HTTP://Localhost/fixtureAuthCode=/',
        '$prefix I flutter : connecting ws://127.0.0.1?fixtureAuthCode=',
        // Only the whole message of the `flutter` record is an announcement.
        '$prefix I native  : flutter : The Dart VM service is listening on '
            '$url',
      ]) {
        expect(await after(record), isNull, reason: record);
      }
      // Another process is not this run's log.
      expect(
        await after(
          '10-13 02:37:12.500   999   999 I flutter : The Dart VM service is '
          'listening on $url',
        ),
        process(logcat, '22950'),
      );
    });

    test('reads only whole threadtime records', () async {
      final began = LineSplitter.split(
        logcat,
      ).singleWhere((line) => line.endsWith('+0: $mention'));
      expect(
        await bind(logcat.replaceFirst('$began\n', 'x $began\n'), journal),
        isNull,
      );
    });

    test('is unbound when the process logged more than the limit', () async {
      final native = LineSplitter.split(
        logcat,
      ).firstWhere((line) => line.contains('Creating LiteRT environment'));
      Stream<String> padded(int repeats, [String? last]) async* {
        yield* Stream.fromIterable(LineSplitter.split(logcat));
        for (var i = 0; i < repeats; i++) {
          yield native;
        }
        if (last != null) yield last;
      }

      final perLine = native.length + 1;
      final room = 8 * 1024 * 1024 - process(logcat, '22950').length;
      expect(
        await boundLogcatNativeLog(padded(room ~/ perLine), journal),
        isNotNull,
      );
      expect(
        await boundLogcatNativeLog(padded(room ~/ perLine + 1), journal),
        isNull,
      );
      // A dropped service announcement counts toward the limit too.
      final announcement =
          '10-13 02:45:35.500 22950 23091 I flutter : The Dart VM service is '
          'listening on http://127.0.0.1:33441/${'a' * perLine}=/';
      expect(
        await boundLogcatNativeLog(padded(0, announcement), journal),
        process(logcat, '22950'),
      );
      expect(
        await boundLogcatNativeLog(
          padded(room ~/ perLine, announcement),
          journal,
        ),
        isNull,
      );
    });

    test('uses logcat despite LiteRT GPU stderr', () async {
      File(
        'packages/llamadart_validation/assets/profiles/gemma4-litert-gpu.json',
      ).copySync(p.join(bundle.path, 'profile.json'));
      const device = 'remote-results/qa-one/caiman-35-en-portrait';
      Future<String?> collect(
        Map<String, String> files, {
        String target = 'firebase-android',
        int? logcatBytes,
      }) async {
        final run = Directory(p.join(scratch.path, 'collected-android'));
        if (run.existsSync()) run.deleteSync(recursive: true);
        for (final MapEntry(:key, :value) in files.entries) {
          File(p.join(run.path, key))
            ..createSync(recursive: true)
            ..writeAsStringSync(value);
        }
        if (logcatBytes != null) {
          // Lines of no device-log shape, which binding skips.
          final padded = File(
            p.join(run.path, '$device/logcat'),
          ).openSync(mode: FileMode.append);
          final filler = List.filled(1 << 16, 0x78)..last = 0x0a;
          for (
            var left = logcatBytes - padded.lengthSync();
            left > 0;
            left -= filler.length
          ) {
            padded.writeFromSync(
              filler,
              filler.length - (left < filler.length ? left : filler.length),
            );
          }
          padded.closeSync();
          expect(File(padded.path).lengthSync(), logcatBytes);
        }
        String? log;
        try {
          await assessCollectedRun(
            Directory.current.path,
            plan(target: target, profile: 'gemma4-litert-gpu'),
            run,
            execute:
                (
                  executable,
                  arguments, {
                  directory,
                  timeout,
                  environment,
                }) async {
                  final index = arguments.indexOf('--native-log');
                  if (index >= 0) {
                    log = File(arguments[index + 1]).readAsStringSync();
                  }
                  return const CommandResult(0, '', '');
                },
          );
        } on ValidationAssessmentFailure catch (error) {
          expect('$error', contains('wrote no results.json'));
        }
        return log;
      }

      const pulled =
          '$device/artifacts/sdcard/Android/data/app/files/validation/runs/'
          'app-1/events.jsonl';
      final stderr = p.posix.join(p.posix.dirname(pulled), 'stderr.log');
      const diagnostic = 'NOT_FOUND: No GPU object with name weights_scale\n';
      const stray = 'Selected adapter: stray\n';
      const limit = 128 * 1024 * 1024;
      final bound = process(logcat, '22950');
      expect(await collect({'$device/logcat': logcat, pulled: journal}), bound);
      expect(await collect({pulled: journal, stderr: diagnostic}), isNull);
      expect(
        await collect({
          '$device/logcat': logcat,
          pulled: journal,
        }, logcatBytes: limit),
        bound,
      );
      expect(
        await collect({
          '$device/logcat': logcat,
          pulled: journal,
        }, logcatBytes: limit + 1),
        isNull,
      );
      for (final (name, files) in [
        (
          'two device logs',
          {
            '$device/logcat': logcat,
            'remote-results/qa-one/other-35-en-portrait/logcat': logcat,
            pulled: journal,
          },
        ),
        (
          'a device log of another run',
          {'$device/logcat': logcat.replaceAll(sha, 'a' * 64), pulled: journal},
        ),
        (
          'the device log of the other device run',
          {'$device/logcat': galaxy, pulled: journal},
        ),
        (
          'a device log outside the pulled results',
          {'xctest-attachments-0/logcat': logcat, pulled: journal},
        ),
        (
          'an unbound console capture',
          {
            '$device/logcat': logcat,
            '$device/xcodebuild_output.log': stray,
            pulled: journal,
          },
        ),
      ]) {
        expect(await collect(files), isNull, reason: name);
      }
      expect(
        await collect({
          '$device/logcat': logcat,
          pulled: journal,
        }, target: 'firebase-ios'),
        isNull,
      );
      expect(
        await collect({
          '$device/logcat': logcat,
          stderr: diagnostic,
          pulled: journal,
        }),
        bound,
      );
    });

    test(
      'offline replay uses only the prepared reporter and preserves saved bytes',
      () async {
        final first = jsonDecode(LineSplitter.split(journal).first) as Map;
        final profile = first['profile'] as Map;
        File(
          p.join(bundle.path, 'profile.json'),
        ).writeAsStringSync(jsonEncode(profile));
        await writeBundleManifest(bundle, {
          'target': 'android',
          'profile': 'gemma4-litert-gpu',
          ...Map<String, dynamic>.from(first['environment'] as Map),
        });
        final saved = Directory(p.join(runs.path, 'qa-one'));
        final raw =
            File(p.join(saved.path, 'remote-results/device/events.jsonl'))
              ..createSync(recursive: true)
              ..writeAsStringSync(journal);
        final deviceLog = File(
          p.join(saved.path, 'remote-results/device/logcat'),
        )..writeAsStringSync(logcat);
        final oldReport = File(p.join(saved.path, 'report/native.log'))
          ..createSync(recursive: true)
          ..writeAsStringSync('old derived capture');
        final state = <String, dynamic>{
          'plan': plan(profile: 'gemma4-litert-gpu').json,
          'remote': {
            'state': 'FINISHED',
            'matrix': {'outcomeSummary': 'SUCCESS'},
          },
          'collection': 'COMPLETE',
          'cleanup': 'VERIFIED',
          'error': null,
        };
        final orchestration = File(p.join(saved.path, 'orchestration.json'))
          ..writeAsStringSync(jsonEncode(state));
        final before = [
          raw,
          deviceLog,
          oldReport,
          orchestration,
        ].map((f) => f.readAsStringSync()).toList();
        final reporter = PreparedReporterSpy(scratch);
        Future<Map<String, dynamic>> replay(String name) =>
            RemoteController(runs, OfflineOnlyProvider()).reassess(
              'qa-one',
              Directory(p.join(scratch.path, name)),
              replay: (saved, output) => reassessSavedRun(
                reporter.repository.path,
                saved,
                output,
                execute: reporter.execute,
              ),
            );
        final a = await replay('offline-a');
        final b = await replay('offline-b');
        expect(a, b);
        expect(a['assertions_passed'], true);
        expect(a['qualified'], true);
        expect(reporter.calls, 2);
        expect(
          [
            raw,
            deviceLog,
            oldReport,
            orchestration,
          ].map((f) => f.readAsStringSync()).toList(),
          before,
        );
        await expectLater(replay('offline-a'), throwsStateError);
        for (final entry in <String, Object?>{
          'cleanup': 'UNKNOWN',
          'collection': 'INCOMPLETE',
          'error': 'historical failure',
        }.entries) {
          final changed = {...state, entry.key: entry.value};
          orchestration.writeAsStringSync(jsonEncode(changed));
          expect((await replay('offline-${entry.key}'))['qualified'], false);
        }
        orchestration.writeAsStringSync(
          jsonEncode({
            ...state,
            'remote': {'state': 'RUNNING'},
          }),
        );
        expect((await replay('offline-provider'))['qualified'], false);
        // The old positive derived capture is never reused when binding fails.
        deviceLog.writeAsStringSync(galaxy);
        expect((await replay('offline-unbound'))['assertions_passed'], false);
        expect(
          File(
            p.join(scratch.path, 'offline-unbound/report/native.log'),
          ).existsSync(),
          false,
        );
        deviceLog.writeAsStringSync(
          logcat.replaceFirst('Mali-G715', 'Mali-G715 Falling back to CPU'),
        );
        expect((await replay('offline-marker'))['assertions_passed'], false);
        deviceLog.writeAsStringSync(logcat.replaceAll(sha, 'a' * 64));
        expect(
          (await replay('offline-missing-binding'))['assertions_passed'],
          false,
        );
        deviceLog.writeAsStringSync(logcat);
        final shifted = Map<String, dynamic>.from(first)
          ..['started_at'] = DateTime.parse(
            first['started_at'] as String,
          ).add(const Duration(days: 30)).toUtc().toIso8601String();
        raw.writeAsStringSync(
          [
            jsonEncode(shifted),
            ...LineSplitter.split(journal).skip(1),
          ].join('\n'),
        );
        expect(
          (await replay('offline-log-window'))['assertions_passed'],
          false,
        );
        raw.writeAsStringSync(
          journal.replaceAll('gemma4-litert-gpu', 'wrong-profile'),
        );
        final prior = reporter.calls;
        expect((await replay('offline-profile'))['assertions_passed'], false);
        expect(reporter.calls, prior);
        raw.writeAsStringSync(journal);
        final other = File(
          p.join(saved.path, 'remote-results/device/other.jsonl'),
        )..writeAsStringSync('$journal\n{"type":"other"}\n');
        expect((await replay('offline-conflict'))['assertions_passed'], false);
        other.deleteSync();
        final badRepository = Directory(p.join(scratch.path, 'unprepared'))
          ..createSync();
        await expectLater(
          reassessSavedRun(
            badRepository.path,
            saved,
            Directory(p.join(scratch.path, 'offline-no-deps')),
            execute: reporter.execute,
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'prerequisite',
              contains('prepared dependencies'),
            ),
          ),
        );
        expect(reporter.calls, prior);
        orchestration.writeAsStringSync(
          jsonEncode({
            ...state,
            'plan': {...state['plan'] as Map, 'profile': 'wrong-profile'},
          }),
        );
        await expectLater(replay('offline-plan-profile'), throwsStateError);
        orchestration.writeAsStringSync(jsonEncode({...state}..remove('plan')));
        await expectLater(replay('offline-no-plan'), throwsA(isA<TypeError>()));
        expect(reporter.calls, prior);
        orchestration.writeAsStringSync(jsonEncode(state));
        File(p.join(bundle.path, 'app.apk')).writeAsStringSync('changed');
        await expectLater(
          replay('offline-changed-bundle'),
          throwsFormatException,
        );
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );

    test('leaves no earlier native log when a run is reassessed', () async {
      File(
        'packages/llamadart_validation/assets/profiles/gemma4-litert-gpu.json',
      ).copySync(p.join(bundle.path, 'profile.json'));
      final run = Directory(p.join(scratch.path, 'reassessed-android'));
      final device = p.join(run.path, 'remote-results', 'qa-one', 'caiman');
      File(p.join(device, 'artifacts/validation/runs/app-1/events.jsonl'))
        ..createSync(recursive: true)
        ..writeAsStringSync(journal);
      final deviceLog = File(p.join(device, 'logcat'))
        ..writeAsStringSync(logcat);
      final retained = File(p.join(run.path, 'report', 'native.log'));
      Future<String?> assess() async {
        String? log;
        try {
          await assessCollectedRun(
            Directory.current.path,
            plan(target: 'firebase-android', profile: 'gemma4-litert-gpu'),
            run,
            execute:
                (
                  executable,
                  arguments, {
                  directory,
                  timeout,
                  environment,
                }) async {
                  final index = arguments.indexOf('--native-log');
                  if (index >= 0) log = arguments[index + 1];
                  return const CommandResult(0, '', '');
                },
          );
        } on ValidationAssessmentFailure catch (error) {
          expect('$error', contains('wrote no results.json'));
        }
        return log;
      }

      expect(await assess(), retained.path);
      expect(retained.readAsStringSync(), process(logcat, '22950'));
      deviceLog.writeAsStringSync(galaxy);
      expect(await assess(), isNull);
      expect(retained.existsSync(), isFalse);

      deviceLog.writeAsStringSync(logcat);
      expect(await assess(), retained.path);
      File(p.join(device, 'artifacts/validation/runs/app-2/events.jsonl'))
        ..createSync(recursive: true)
        ..writeAsStringSync('$journal\n{"type":"other"}\n');
      expect(await assess(), isNull);
      expect(retained.existsSync(), isFalse);
      File(
        p.join(device, 'artifacts/validation/runs/app-2/events.jsonl'),
      ).deleteSync();

      expect(await assess(), retained.path);
      File(
        p.join(device, 'artifacts/validation/runs/app-1/stderr.log'),
      ).writeAsStringSync('NOT_FOUND: No GPU object with name weights_scale\n');
      deviceLog.writeAsStringSync(galaxy);
      expect(await assess(), isNull);
      expect(retained.existsSync(), isFalse);
    });
  });

  test(
    'offline GCE replay rejects wrong OS and ABI before reporter execution',
    () async {
      const fixture =
          'packages/llamadart_validation/test/fixtures/windows_native_log';
      final lines = LineSplitter.split(
        File('$fixture/tiny.events.jsonl').readAsStringSync(),
      ).toList();
      final first = jsonDecode(lines.first) as Map<String, dynamic>;
      final environment = Map<String, dynamic>.from(
        first['environment'] as Map,
      );
      File(p.join(bundle.path, 'assets/profiles/tiny-gguf-cuda.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(first['profile']));
      final saved = Directory(p.join(runs.path, 'qa-one'));
      final raw = File(p.join(saved.path, 'remote-results/device/events.jsonl'))
        ..createSync(recursive: true);
      final native = File(
        '$fixture/tiny.native.txt',
      ).copySync(p.join(saved.path, 'remote-results/device/stderr.log'));
      final originalReport = File(p.join(saved.path, 'report/results.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('historical report');
      final orchestration = File(p.join(saved.path, 'orchestration.json'));
      final reporter = PreparedReporterSpy(scratch);
      for (final variant in [
        (
          'matching-windows',
          'gce-windows-cuda',
          'windows',
          'windows_x64',
          true,
        ),
        ('wrong-os', 'gce-windows-cuda', 'linux', 'windows_x64', false),
        ('wrong-abi', 'gce-windows-cuda', 'windows', 'linux_x64', false),
        (
          'relabeled-linux-plan',
          'gce-linux-cuda',
          'windows',
          'windows_x64',
          false,
        ),
      ]) {
        await writeBundleManifest(bundle, {
          ...environment,
          'target': 'desktop',
          'build_os': variant.$3,
          'build_abi': variant.$4,
        });
        final savedPlan = plan(target: variant.$2, profile: 'tiny-gguf-cuda');
        first['environment'] = {
          ...environment,
          'runtime_bundle_sha256': savedPlan.json['bundle_sha256'],
        };
        raw.writeAsStringSync([jsonEncode(first), ...lines.skip(1)].join('\n'));
        orchestration.writeAsStringSync(
          jsonEncode({
            'plan': savedPlan.json,
            'remote': {'terminal': true, 'test_exit_code': 0},
            'collection': 'COMPLETE',
            'cleanup': 'VERIFIED',
          }),
        );
        final inputs = [
          raw,
          native,
          originalReport,
          orchestration,
          File(p.join(bundle.path, 'bundle-manifest.json')),
        ];
        final before = inputs.map((file) => file.readAsBytesSync()).toList();
        final output = Directory(p.join(scratch.path, variant.$1));
        final callsBefore = reporter.calls;
        final replay = RemoteController(runs, OfflineOnlyProvider()).reassess(
          'qa-one',
          output,
          replay: (saved, output) => reassessSavedRun(
            reporter.repository.path,
            saved,
            output,
            execute: reporter.execute,
          ),
        );
        if (variant.$5) {
          expect((await replay)['qualified'], true, reason: variant.$1);
          expect(reporter.calls, callsBefore + 1);
        } else {
          await expectLater(
            replay,
            throwsA(
              isA<StateError>().having(
                (error) => error.message,
                'binding',
                'GCE requires a matching x64 OS bundle',
              ),
            ),
            reason: variant.$1,
          );
          expect(reporter.calls, callsBefore, reason: variant.$1);
          expect(output.existsSync(), false, reason: variant.$1);
        }
        expect(
          inputs.map((file) => file.readAsBytesSync()).toList(),
          before,
          reason:
              '${variant.$1} must preserve raw, historical and bundle evidence',
        );
      }
      for (final target in ['gce-windows-cuda', 'gce-linux-cuda']) {
        final windows = target == 'gce-windows-cuda';
        expect(
          () => requireRemoteBundleTarget(plan(target: target), {
            'target': 'desktop',
            'build_os': windows ? 'windows' : 'linux',
            'build_abi': windows ? 'windows_x64' : 'linux_x64',
          }),
          returnsNormally,
        );
      }
    },
  );

  test('DDP iOS collection grades the pulled Metal stderr.log', () async {
    const fixtures = 'packages/llamadart_validation/test/fixtures/ios_stderr';
    const name = 'iphone17pro-tiny-gguf-metal';
    final journal = File('$fixtures/$name.events.jsonl').readAsStringSync();
    final log = File('$fixtures/$name.stderr.txt').readAsStringSync();
    final manifest = jsonDecode(LineSplitter.split(journal).first) as Map;
    File(
      p.join(bundle.path, 'profile.json'),
    ).writeAsStringSync(jsonEncode(manifest['profile']));
    await writeBundleManifest(bundle, {
      'target': 'ios',
      for (final key in const [
        'source_commit',
        'source_dirty',
        'hook_sha256',
        'native_tag',
        'litert_tag',
        'bridge_tag',
      ])
        key: (manifest['environment'] as Map)[key],
    });
    final selected = RemotePlan({
      ...plan(profile: 'tiny-gguf-metal').json,
      'target': 'ddp-ios',
      'settings': {
        'device': 'iphone17pro-26-5',
        'test_timeout_minutes': 10,
        'usd_per_minute': 0.083,
      },
    });
    final reporter = PreparedReporterSpy(scratch);
    final run = Directory(p.join(scratch.path, 'ios-metal-collected'));
    final app = Directory(
      p.join(
        run.path,
        'remote-results/session-fixture/job-000/execution-000/artifacts/app-1',
      ),
    )..createSync(recursive: true);
    File(p.join(app.path, 'events.jsonl')).writeAsStringSync(journal);
    Future<Map> assess() async {
      await assessCollectedRun(
        reporter.repository.path,
        selected,
        run,
        execute: reporter.execute,
        offline: true,
      );
      return (jsonDecode(
            File(p.join(run.path, 'report', 'results.json')).readAsStringSync(),
          )
          as Map)['summary'];
    }

    final without = await assess();
    expect(without['qualified'], false);
    expect(
      without['qualification_gaps'],
      contains('accelerator_evidence_missing'),
    );

    File(p.join(app.path, 'stderr.log')).writeAsStringSync(log);
    final summary = await assess();
    expect(summary['qualified'], true, reason: '${summary['problems']}');
    expect(summary['accelerator_verified'], true);
  });

  test(
    'DDP iOS collection requires staged source and exact locked filename',
    () async {
      const id = 'chat-gguf-cpu';
      final identity = <String, dynamic>{
        'source_commit': 'a' * 40,
        'source_dirty': false,
        'hook_sha256': 'b' * 64,
        'native_tag': 'v0.4.0',
        'litert_tag': '0.17.0-6',
        'bridge_tag': 'fixture-bridge',
      };
      final profile =
          jsonDecode(
                File(
                  'packages/llamadart_validation/assets/profiles/$id.json',
                ).readAsStringSync(),
              )
              as Map;
      File(
        p.join(bundle.path, 'profile.json'),
      ).writeAsStringSync(jsonEncode(profile));
      await writeBundleManifest(bundle, {'target': 'ios', ...identity});
      final selected = RemotePlan({
        ...plan(profile: id).json,
        'target': 'ddp-ios',
        'ios_staged_model': true,
        'settings': {
          'device': 'iphone16pro-18-3',
          'test_timeout_minutes': 10,
          'usd_per_minute': 0.083,
        },
      });
      final run = Directory(p.join(scratch.path, 'ios-collected'));
      final execution = Directory(
        p.join(
          run.path,
          'remote-results',
          'session-fixture',
          'job-000',
          'execution-000',
        ),
      );
      final app = Directory(p.join(execution.path, 'artifacts', 'app-1'))
        ..createSync(recursive: true);
      File(
        p.join(execution.path, 'junit.xml'),
      ).writeAsStringSync('<testsuite tests="1" failures="0" />');
      File(
        p.join(execution.path, 'system.log'),
      ).writeAsStringSync('hosted XCTest passed');
      File(
        p.join(app.path, 'preparation.jsonl'),
      ).writeAsStringSync('{"type":"preparation_progress"}\n');
      final model = profile['model'] as Map;

      for (final (source, filename, qualified) in [
        (null, model['filename'], false),
        ('android_staged', model['filename'], false),
        ('ios_staged', null, false),
        ('ios_staged', 'wrong.gguf', false),
        ('ios_staged', model['filename'], true),
      ]) {
        final manifest = {
          'type': 'manifest',
          'profile': profile,
          'environment': identity,
          'preparation': {
            'source': ?source,
            'filename': ?filename,
            'bytes': model['bytes'],
            'sha256': model['sha256'],
            'verified': true,
            'download_ms': 0,
          },
        };
        final pulled = '${jsonEncode(manifest)}\n{"type":"run_end"}\n';
        File(p.join(app.path, 'events.jsonl')).writeAsStringSync(pulled);
        final accepted = await assessCollectedRun(
          Directory.current.path,
          selected,
          run,
          execute: (executable, args, {directory, timeout, environment}) async {
            if (args.first == 'pub') return const CommandResult(0, '', '');
            expect(args, contains('bin/report.dart'));
            expect(
              File(p.join(args[2], 'events.jsonl')).readAsStringSync(),
              pulled,
            );
            File(p.join(args[2], 'results.json')).writeAsStringSync(
              jsonEncode({
                'manifest': manifest,
                'summary': {'qualified': true},
              }),
            );
            return const CommandResult(0, '', '');
          },
        );
        expect(
          accepted,
          qualified,
          reason: 'source=$source filename=$filename',
        );
      }
    },
  );

  test(
    'collected qualification binds every uploaded runtime identity',
    () async {
      final identity = <String, dynamic>{
        'source_commit': 'a' * 40,
        'source_dirty': false,
        'hook_sha256': 'b' * 64,
        'native_tag': 'v0.4.0',
        'litert_tag': '0.17.0-6',
        'bridge_tag': 'fixture-bridge',
      };
      await writeBundleManifest(bundle, {'target': 'android', ...identity});
      final profile = jsonDecode(
        File(p.join(bundle.path, 'profile.json')).readAsStringSync(),
      );
      final run = Directory(p.join(scratch.path, 'collected'))..createSync();
      final pulled = Directory(p.join(run.path, 'remote-results'))
        ..createSync();
      File(
        p.join(pulled.path, 'events.jsonl'),
      ).writeAsStringSync(jsonEncode({'type': 'manifest', 'profile': profile}));
      Future<bool> assess(
        Map<String, dynamic> bound, {
        bool staged = false,
        String? preparationSource,
        bool ddp = false,
      }) => assessCollectedRun(
        Directory.current.path,
        RemotePlan({
          ...plan().json,
          if (ddp) ...{
            'target': 'ddp-android',
            'settings': {
              'device': 'caiman-35',
              'test_timeout_minutes': 10,
              'usd_per_minute': 0.083,
            },
          },
          if (staged) 'android_staged_model': true,
        }),
        run,
        execute:
            (executable, arguments, {directory, timeout, environment}) async {
              if (arguments.first == 'pub') {
                return const CommandResult(0, '', '');
              }
              expect(arguments, contains('bin/report.dart'));
              File(p.join(arguments[2], 'results.json')).writeAsStringSync(
                jsonEncode({
                  'manifest': {
                    'environment': bound,
                    'profile': profile,
                    if (preparationSource != null)
                      'preparation': {'source': preparationSource},
                  },
                  'summary': {'qualified': true},
                }),
              );
              return const CommandResult(0, '', '');
            },
      );
      expect(await assess(identity), true);
      expect(await assess(identity, staged: true), false);
      expect(
        await assess(
          identity,
          staged: true,
          preparationSource: 'android_staged',
        ),
        true,
      );
      expect(await assess(identity, ddp: true), true);
      expect(await assess(identity, ddp: true, staged: true), false);
      expect(
        await assess(
          identity,
          ddp: true,
          staged: true,
          preparationSource: 'android_staged',
        ),
        true,
      );
      for (final key in identity.keys) {
        expect(
          await assess({
            ...identity,
            key: key == 'source_dirty' ? true : 'different',
          }),
          false,
          reason: key,
        );
        expect(await assess({...identity}..remove(key)), false, reason: key);
      }
    },
  );

  group('collected qualification report step', () {
    late Directory run;
    late String package;
    late Map<String, Object?> profile;
    final calls = <String>[];

    setUp(() {
      profile = jsonDecode(
        File(p.join(bundle.path, 'profile.json')).readAsStringSync(),
      );
      run = Directory(p.join(scratch.path, 'collected'));
      File(p.join(run.path, 'remote-results', 'events.jsonl'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({'type': 'manifest', 'profile': profile}),
        );
      package = p.join(scratch.path, 'packages/llamadart_validation');
      calls.clear();
    });

    Future<bool> assess({
      CommandResult pubGet = const CommandResult(0, '', ''),
      CommandResult report = const CommandResult(0, '', ''),
      bool? qualified,
    }) => assessCollectedRun(
      scratch.path,
      plan(),
      run,
      execute:
          (executable, arguments, {directory, timeout, environment}) async {
            expect(directory, package);
            calls.add(arguments.take(2).join(' '));
            if (arguments.first == 'pub') return pubGet;
            if (qualified != null) {
              File(p.join(arguments[2], 'results.json')).writeAsStringSync(
                jsonEncode({
                  'manifest': {'environment': {}, 'profile': profile},
                  'summary': {'qualified': qualified},
                }),
              );
            }
            return report;
          },
    );

    Matcher failure(List<Object> parts) => throwsA(
      isA<ValidationAssessmentFailure>().having(
        (error) => error.message,
        'message',
        allOf(parts.map(contains).toList()),
      ),
    );

    test('resolves the validation package before the report', () async {
      expect(await assess(qualified: true), false);
      expect(calls, ['pub get', 'run bin/report.dart']);
    });

    test('names a failed pub get with its exit code and stderr', () async {
      await expectLater(
        assess(pubGet: const CommandResult(69, '', 'Could not resolve x')),
        failure(['`dart pub get`', 'exited 69', 'Could not resolve x']),
      );
      expect(calls, ['pub get']);
    });

    test(
      'names a report that wrote no results, with a redacted tail',
      () async {
        final stderr = [
          for (var i = 0; i < 30; i++) 'line $i',
          "Error: Couldn't resolve the package 'llamadart_validation'",
          'at /Users/someone/secret-dir/run/report/events.jsonl',
          'fetching https://example.com/model?token=abc123',
          'download from https://signed.example?sig=4f2e failed',
          'Authorization: Bearer abc123',
          r'C:\Users\someone\secret-dir\run.log',
        ].join('\n');
        final report = assess(report: CommandResult(254, '', stderr));
        await expectLater(
          report,
          failure([
            '`dart run bin/report.dart`',
            'exited 254',
            'wrote no results.json',
            "Couldn't resolve the package",
          ]),
        );
        final message = await report.then<String>(
          (_) => fail('The report step must fail'),
          onError: (Object error) => '$error',
        );
        for (final hidden in [
          'someone',
          'secret-dir',
          'abc123',
          'signed.example',
          'line 10',
        ]) {
          expect(message, isNot(contains(hidden)), reason: hidden);
        }
        expect(message, contains('line 29'));
      },
    );

    test('accepts exit 1 only for an unqualified report', () async {
      expect(
        await assess(report: const CommandResult(1, '', ''), qualified: false),
        false,
      );
      await expectLater(
        assess(report: const CommandResult(1, '', 'boom'), qualified: true),
        failure(['exited 1', 'boom']),
      );
      await expectLater(
        assess(report: const CommandResult(255, '', ''), qualified: false),
        failure(['exited 255']),
      );
    });

    test('ignores results.json left by an earlier report', () async {
      File(p.join(run.path, 'report', 'results.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'manifest': {'environment': {}, 'profile': profile},
            'summary': {'qualified': false},
          }),
        );
      await expectLater(
        assess(report: const CommandResult(1, '', '')),
        failure(['exited 1', 'wrote no results.json']),
      );
    });
  });

  test(
    'a failed report step becomes the run error until a clean recollect',
    () async {
      var reportFails = true;
      final control = RemoteController(
        runs,
        FakeProvider(),
        now: () => now,
        delay: (_) async {},
        assess: (_, _) async {
          if (reportFails) {
            throw const ValidationAssessmentFailure(
              'Validation report step `dart run bin/report.dart` exited 254',
            );
          }
          return true;
        },
      );
      final failed = await control.run(plan());
      expect(failed['phase'], 'FAILED');
      expect(failed['qualified'], false);
      expect(failed['error'], contains('`dart run bin/report.dart`'));
      final summary = jsonDecode(
        File(
          p.join(runs.path, 'qa-one', 'remote-summary.json'),
        ).readAsStringSync(),
      );
      expect(summary['error'], contains('exited 254'));

      reportFails = false;
      final recollected = await control.recover('qa-one', 'collect');
      expect(recollected['error'], isNull);
      expect(recollected['qualified'], true);
    },
  );

  test(
    'source provenance rejects local pub overrides before reading Git',
    () async {
      File(
        p.join(scratch.path, 'pubspec_overrides.yaml'),
      ).writeAsStringSync('dependency_overrides: {}');
      await expectLater(
        readValidationProvenance(
          scratch.path,
          execute:
              (
                executable,
                arguments, {
                directory,
                timeout,
                environment,
              }) async => throw StateError('Git must not run'),
        ),
        throwsA(
          isA<StateError>().having(
            (error) => '$error',
            'reason',
            contains('local pub overrides'),
          ),
        ),
      );
    },
  );

  RemotePlan blazePlan({String id = 'qa-one', String funding = 'credit'}) {
    final json =
        jsonDecode(jsonEncode(plan(id: id).json)) as Map<String, dynamic>;
    final settings = json['settings'] as Map;
    settings['billing_mode'] = 'blaze';
    settings['billing_account'] = '123456-ABCDEF-123456';
    settings['budget'] = {
      'verified_at': now.toIso8601String(),
      'evidence': 'operator checked authorization and current gross pricing',
      'window_start': now.toIso8601String(),
      'expires_at': now.add(const Duration(hours: 4)).toIso8601String(),
      'maximum_run_usd': 2,
      'maximum_total_usd': 6,
      'funding': funding,
    };
    return RemotePlan(json);
  }

  RemotePlan decimalBudgetPlan({
    String id = 'qa-one',
    required num perRun,
    required num total,
  }) {
    final json =
        jsonDecode(
              jsonEncode(blazePlan(id: id, funding: 'approved_charges').json),
            )
            as Map<String, dynamic>;
    json['settings']['test_timeout_minutes'] = 1;
    json['settings']['budget']['maximum_run_usd'] = perRun;
    json['settings']['budget']['maximum_total_usd'] = total;
    return RemotePlan(json);
  }

  test('Blaze reserves decimal USD without binary cent rounding', () {
    for (final (amount, cents) in <(num, int)>[
      (1.10, 110),
      (0.07, 7),
      (0.29, 29),
      (1, 100),
      (2.001, 201),
      (1.1000000000000003, 111),
      (1e-7, 1),
    ]) {
      expect(
        decimalBudgetPlan(perRun: amount, total: 3).reservedUsdCents,
        cents,
        reason: 'USD $amount',
      );
    }
  });

  test('Blaze rejects a reservation that cannot fit in its journal', () async {
    final provider = FakeProvider();
    final result = await controller(
      provider,
    ).run(decimalBudgetPlan(perRun: 1e18, total: 1e19));
    expect(result['phase'], 'PREFLIGHT_FAILED');
    expect(
      () => decimalBudgetPlan(perRun: 1e18, total: 1e19).reservedUsdCents,
      throwsA(
        isA<StateError>().having(
          (error) => '$error',
          'reason',
          contains('supported integer range'),
        ),
      ),
    );
    expect(provider.starts, 0);
  });

  test(
    'Blaze accepts two decimal reservations exactly at the batch cap',
    () async {
      final provider = FakeProvider();
      final control = controller(provider);
      for (var i = 0; i < 2; i++) {
        final result = await control.run(
          decimalBudgetPlan(id: 'qa-decimal-$i', perRun: 1.10, total: 2.20),
        );
        expect(result['phase'], 'COMPLETE');
        expect(result['reserved_usd_cents'], 110);
      }
      final rejected = await control.run(
        decimalBudgetPlan(id: 'qa-decimal-over', perRun: 0.10, total: 2.20),
      );
      expect(rejected['phase'], 'PREFLIGHT_FAILED');
      expect(provider.starts, 2);
    },
  );

  test(
    'Blaze rounds a fractional-cent total down without shrinking cents',
    () async {
      final provider = FakeProvider();
      final control = controller(provider);
      expect(
        (await control.run(
          decimalBudgetPlan(perRun: 0.29, total: 0.29),
        ))['phase'],
        'COMPLETE',
      );
      expect(
        (await control.run(
          decimalBudgetPlan(id: 'qa-fraction-over', perRun: 0.10, total: 0.389),
        ))['phase'],
        'PREFLIGHT_FAILED',
      );
      expect(provider.starts, 1);
    },
  );

  test('Blaze rejects invalid USD inputs before provider calls', () async {
    final provider = FakeProvider();
    final control = controller(provider);
    var index = 0;
    for (final (field, value) in <(String, Object)>[
      ('maximum_run_usd', '1.10'),
      ('maximum_total_usd', '2.20'),
      ('maximum_run_usd', 0),
      ('maximum_total_usd', -1),
    ]) {
      final json =
          jsonDecode(jsonEncode(blazePlan(id: 'qa-invalid-${index++}').json))
              as Map<String, dynamic>;
      json['settings']['budget'][field] = value;
      expect(
        (await control.run(RemotePlan(json)))['phase'],
        'PREFLIGHT_FAILED',
      );
    }
    for (final (field, value) in <(String, double)>[
      ('maximum_run_usd', double.nan),
      ('maximum_total_usd', double.infinity),
    ]) {
      final json =
          jsonDecode(jsonEncode(blazePlan().json)) as Map<String, dynamic>;
      json['settings']['budget'][field] = value;
      expect(() => RemotePlan(json).validateBudget(now), throwsStateError);
    }
    expect(provider.calls, isEmpty);
  });

  test(
    'Blaze retains earlier integer reservations without recomputing USD',
    () async {
      final provider = FakeProvider();
      final control = controller(provider);
      await control.run(decimalBudgetPlan(perRun: 1.10, total: 2.20));
      final file = File(p.join(runs.path, 'qa-one', 'orchestration.json'));
      final previous = jsonDecode(file.readAsStringSync()) as Map;
      for (final cents in [111, 0x7fffffffffffffff]) {
        previous['reserved_usd_cents'] = cents;
        file.writeAsStringSync(jsonEncode(previous));
        expect(
          (await control.run(
            decimalBudgetPlan(id: 'qa-two-$cents', perRun: 1.10, total: 2.20),
          ))['phase'],
          'PREFLIGHT_FAILED',
          reason: 'Keep prior reservation $cents without integer overflow',
        );
      }
      expect(provider.starts, 1);
    },
  );

  test('billing mode is explicit and live account must match', () async {
    Map<String, dynamic> billing = {'billingEnabled': false};
    final provider = GcloudProvider(
      execute: (binary, args, {directory, timeout, environment}) async =>
          CommandResult(
            0,
            jsonEncode(
              args.first == 'billing'
                  ? billing
                  : [
                      {
                        'id': 'test-device',
                        'form': 'PHYSICAL',
                        'supportedVersionIds': ['35'],
                      },
                    ],
            ),
            '',
          ),
    );
    await provider.preflight(plan());
    await expectLater(provider.preflight(blazePlan()), throwsStateError);
    billing = {
      'billingEnabled': true,
      'billingAccountName': 'billingAccounts/123456-ABCDEF-123456',
    };
    await provider.preflight(blazePlan());
    await expectLater(provider.preflight(plan()), throwsStateError);
    billing['billingAccountName'] = 'billingAccounts/654321-ABCDEF-123456';
    await expectLater(provider.preflight(blazePlan()), throwsStateError);
  });

  test('Blaze rejects missing, stale, underpriced or unauthorized budgets', () {
    for (final edit in <void Function(Map)>[
      (s) => s.remove('budget'),
      (s) => s['budget']['funding'] = 'assumed_credit',
      (s) => s['budget']['maximum_run_usd'] = 1,
      (s) => s['budget']['maximum_total_usd'] = 1,
      (s) => s['budget']['maximum_total_usd'] = double.nan,
      (s) => s['budget']['maximum_run_usd'] = double.infinity,
      (s) => s['budget']['window_start'] = now
          .add(const Duration(minutes: 1))
          .toIso8601String(),
      (s) => s['budget']['expires_at'] = now
          .add(const Duration(minutes: 59))
          .toIso8601String(),
      (s) => s['budget']['expires_at'] = now
          .add(const Duration(days: 2))
          .toIso8601String(),
      (s) => s['budget']['verified_at'] = now
          .subtract(const Duration(minutes: 16))
          .toIso8601String(),
      (s) => s['credit']['applicable'] = false,
      (s) => s['credit']['available_usd'] = 11.99,
      (s) => s['quota']['remaining_physical'] = 0,
    ]) {
      final json =
          jsonDecode(jsonEncode(blazePlan().json)) as Map<String, dynamic>;
      edit(json['settings'] as Map);
      expect(() => RemotePlan(json).validateBudget(now), throwsStateError);
    }
    blazePlan().validateBudget(now);
    final paid =
        jsonDecode(jsonEncode(blazePlan(funding: 'approved_charges').json))
            as Map<String, dynamic>;
    (paid['settings'] as Map).remove('credit');
    RemotePlan(paid).validateBudget(now);
    for (final edit in <void Function(Map)>[
      (s) => s['billing_mode'] = 'Blaze',
      (s) => s.remove('billing_account'),
      (s) => s['billing_account'] = 'another-account',
    ]) {
      final json =
          jsonDecode(jsonEncode(blazePlan().json)) as Map<String, dynamic>;
      edit(json['settings'] as Map);
      expect(() => RemotePlan(json), throwsFormatException);
    }
  });

  test(
    'Blaze reserves gross cost across runs and keeps Spark count guard',
    () async {
      final provider = FakeProvider();
      final control = controller(provider);
      for (var i = 0; i < 4; i++) {
        expect(
          (await control.run(plan(id: 'qa-spark-$i')))['phase'],
          'COMPLETE',
        );
      }
      expect(
        (await control.run(plan(id: 'qa-spark-five')))['phase'],
        'PREFLIGHT_FAILED',
      );
      for (var i = 0; i < 3; i++) {
        final result = await control.run(blazePlan(id: 'qa-blaze-$i'));
        expect(result['phase'], 'COMPLETE');
        expect(result['reserved_usd_cents'], 200);
      }
      expect(
        (await control.run(blazePlan(id: 'qa-blaze-four')))['phase'],
        'PREFLIGHT_FAILED',
      );
      expect(provider.starts, 7);
    },
  );

  test(
    'Blaze failed dispatch keeps reservation but preflight does not spend it',
    () async {
      final provider = FakeProvider()..preflightFails = true;
      final control = controller(provider);
      await control.run(blazePlan(id: 'qa-preflight'));
      provider.preflightFails = false;
      provider.uncertainStart = true;
      provider.checkpointBeforeFailure = true;
      for (var i = 0; i < 3; i++) {
        final result = await control.run(blazePlan(id: 'qa-failed-$i'));
        expect(result['cleanup'], 'VERIFIED');
        expect(result['dispatched_at'], isNotNull);
      }
      expect(
        (await control.run(blazePlan(id: 'qa-no-budget')))['phase'],
        'PREFLIGHT_FAILED',
      );
      expect(provider.starts, 3);
    },
  );

  test(
    'Blaze persists its rounded reservation before provider mutation',
    () async {
      final json =
          jsonDecode(jsonEncode(blazePlan().json)) as Map<String, dynamic>;
      json['settings']['budget']['maximum_run_usd'] = 2.001;
      final provider = FakeProvider()
        ..onStart = (selected) {
          final saved =
              jsonDecode(
                    File(
                      p.join(runs.path, selected.runId, 'orchestration.json'),
                    ).readAsStringSync(),
                  )
                  as Map;
          expect(saved['phase'], 'SUBMITTING');
          expect(saved['reserved_usd_cents'], 201);
          expect(saved['dispatched_at'], isNotNull);
        };
      expect(
        (await controller(provider).run(RemotePlan(json)))['phase'],
        'COMPLETE',
      );
      expect(provider.starts, 1);
    },
  );

  test(
    'Blaze refuses a prior dispatch whose cost cannot be reconciled',
    () async {
      final provider = FakeProvider();
      final control = controller(provider);
      await control.run(blazePlan());
      final file = File(p.join(runs.path, 'qa-one', 'orchestration.json'));
      final previous = jsonDecode(file.readAsStringSync()) as Map;
      previous.remove('reserved_usd_cents');
      file.writeAsStringSync(jsonEncode(previous));
      expect(
        (await control.run(blazePlan(id: 'qa-two')))['phase'],
        'PREFLIGHT_FAILED',
      );
      expect(provider.starts, 1);
    },
  );

  test('Blaze rechecks receipt freshness after slow preflight', () async {
    var current = now;
    final gate = Completer<void>();
    final provider = FakeProvider()..pausePreflight = gate;
    final control = RemoteController(runs, provider, now: () => current);
    final pending = control.run(blazePlan());
    current = now.add(const Duration(minutes: 16));
    gate.complete();
    expect((await pending)['phase'], 'PREFLIGHT_FAILED');
    expect(provider.starts, 0);
  });

  test(
    'Blaze free allowance supports bounded runs without assuming credit',
    () async {
      final json =
          jsonDecode(jsonEncode(blazePlan(funding: 'free_allowance').json))
              as Map<String, dynamic>;
      final settings = json['settings'] as Map;
      settings.remove('credit');
      settings['test_timeout_minutes'] = 10;
      settings['free_allowance'] = {
        'verified_at': now.toIso8601String(),
        'evidence':
            'all project test process durations checked, rounded per execution',
        'remaining_physical_minutes': 19,
      };
      final provider = FakeProvider();
      final control = controller(provider);
      final result = await control.run(RemotePlan(json));
      expect(result['phase'], 'COMPLETE');
      expect(result['reserved_physical_minutes'], 11);
      json['run_id'] = 'qa-two';
      expect(
        (await control.run(RemotePlan(json)))['phase'],
        'PREFLIGHT_FAILED',
      );
      expect(provider.starts, 1);
      for (final edit in <void Function(Map)>[
        (s) => s.remove('free_allowance'),
        (s) => s['free_allowance']['remaining_physical_minutes'] = 10,
        (s) => s['free_allowance']['remaining_physical_minutes'] = 31,
        (s) => s['free_allowance']['remaining_physical_minutes'] = 19.5,
        (s) => s['free_allowance']['verified_at'] = now
            .subtract(const Duration(minutes: 1))
            .toIso8601String(),
        (s) => s['free_allowance']['verified_at'] = now
            .subtract(const Duration(minutes: 16))
            .toIso8601String(),
      ]) {
        final invalid = jsonDecode(jsonEncode(json)) as Map<String, dynamic>;
        edit(invalid['settings'] as Map);
        expect(() => RemotePlan(invalid).validateBudget(now), throwsStateError);
      }
      for (final minutes in [0, 21, 10.5]) {
        settings['test_timeout_minutes'] = minutes;
        expect(() => RemotePlan(json), throwsFormatException);
      }
    },
  );

  test(
    'concurrent same-ID runs submit once and preserve the journal',
    () async {
      final gate = Completer<void>();
      final provider = FakeProvider()..pausePreflight = gate;
      final first = controller(provider).run(plan());
      try {
        await expectLater(controller(provider).run(plan()), throwsStateError);
      } finally {
        gate.complete();
      }
      await first;
      final file = File(p.join(runs.path, 'qa-one', 'orchestration.json'));
      final before = file.readAsStringSync();
      await expectLater(controller(provider).run(plan()), throwsStateError);
      expect(file.readAsStringSync(), before);
      expect(provider.starts, 1);
    },
  );

  test(
    'lost submission can reconcile and clean up without resubmitting',
    () async {
      final provider = FakeProvider()..uncertainStart = true;
      final control = controller(provider);
      final initial = await control.run(plan());
      expect(initial['cleanup'], 'UNKNOWN');
      final identified = await control.recover(
        'qa-one',
        'reconcile',
        remoteId: 'matrix-one',
      );
      expect((identified['remote'] as Map)['matrix_id'], 'matrix-one');
      expect(identified['qualified'], false);
      expect(identified['error'], isNotNull);
      final clean = await control.recover('qa-one', 'cleanup');
      expect(clean['cleanup'], 'VERIFIED');
      expect(provider.starts, 1);
      await expectLater(
        control.recover('qa-one', 'reconcile', remoteId: 'unrelated'),
        throwsStateError,
      );
      expect(provider.calls.where((call) => call == 'identify'), hasLength(1));
    },
  );

  test(
    'Firebase identity recovery verifies project, ID and unique run label',
    () async {
      Map<String, dynamic> fixture() => {
        'projectId': 'test-project',
        'testMatrixId': 'matrix-one',
        'clientInfo': {
          'clientInfoDetails': [
            {'key': 'matrixLabel', 'value': 'qa-one'},
          ],
        },
      };
      expect(
        (await MatrixProvider(
          fixture(),
        ).identify(plan(), 'matrix-one'))['matrix_id'],
        'matrix-one',
      );
      for (final invalid in [
        fixture()..['projectId'] = 'another-project',
        fixture()..['testMatrixId'] = 'another-matrix',
        fixture()
          ..['clientInfo'] = {
            'clientInfoDetails': [
              {'key': 'matrixLabel', 'value': 'another-run'},
            ],
          },
        fixture()..['clientInfo'] = {'clientInfoDetails': []},
      ]) {
        await expectLater(
          MatrixProvider(invalid).identify(plan(), 'matrix-one'),
          throwsStateError,
        );
      }
    },
  );

  test(
    'Firebase async URL receipts recover an owned Android or iOS matrix',
    () async {
      for (final target in ['firebase-android', 'firebase-ios']) {
        for (final timeoutMinutes in [10, 20]) {
          final calls = <List<String>>[];
          final checkpoints = <Map<String, dynamic>>[];
          final provider = MatrixProvider(
            {
              'projectId': 'test-project',
              'testMatrixId': 'matrix-one',
              'clientInfo': {
                'clientInfoDetails': [
                  {'key': 'matrixLabel', 'value': 'qa-one'},
                ],
              },
            },
            execute: (binary, args, {directory, timeout, environment}) async {
              calls.add(args);
              return CommandResult(
                0,
                jsonEncode(
                  'https://console.firebase.google.com/project/test-project/testlab/histories/history/matrices/execution',
                ),
                'Uploading test files...\nTest [matrix-one] has been created in the Google Cloud.\n',
              );
            },
          );
          final selected =
              jsonDecode(jsonEncode(plan(target: target).json))
                  as Map<String, dynamic>;
          selected['settings']['test_timeout_minutes'] = timeoutMinutes;
          final remote = await provider.start(
            RemotePlan(selected),
            checkpoints.add,
          );
          expect(remote['matrix_id'], 'matrix-one');
          expect(checkpoints.first, {'submission_candidate_id': 'matrix-one'});
          expect(checkpoints.last['matrix_id'], 'matrix-one');
          expect(calls, hasLength(1));
          expect(calls.single, contains('--async'));
          expect(calls.single, contains('--num-flaky-test-attempts=0'));
          expect(calls.single, contains('--timeout=${timeoutMinutes}m'));
          const androidRunner =
              '--test-targets=class com.example.llamadart_chat_example.MainActivityTest';
          if (target == 'firebase-android') {
            expect(
              calls.single,
              containsAll([androidRunner, '--no-use-orchestrator']),
            );
          } else {
            expect(calls.single, isNot(contains(androidRunner)));
          }
          expect(
            calls.single.where((arg) => arg.startsWith('--device=')),
            hasLength(1),
          );
        }
      }
    },
  );

  test(
    'Firebase submission rejects ambiguous receipts and foreign ownership',
    () async {
      for (final receipt in [
        '',
        'Test [matrix-one] has been created in the Google Cloud.\nTest [matrix-two] has been created in the Google Cloud.\n',
        'Test [matrix-one] has been created in the Google Cloud.\n',
      ]) {
        final checkpoints = <Map<String, dynamic>>[];
        final provider = MatrixProvider(
          {
            'projectId': 'another-project',
            'testMatrixId': 'matrix-one',
            'clientInfo': {
              'clientInfoDetails': [
                {'key': 'matrixLabel', 'value': 'qa-one'},
              ],
            },
          },
          execute: (binary, args, {directory, timeout, environment}) async =>
              CommandResult(
                0,
                jsonEncode('https://console.firebase.google.com/'),
                receipt,
              ),
        );
        await expectLater(
          provider.start(plan(), checkpoints.add),
          throwsStateError,
        );
        expect(
          checkpoints.where((value) => value.containsKey('matrix_id')),
          isEmpty,
        );
      }
    },
  );

  test(
    'Firebase saves verified identity when gcloud fails after creation',
    () async {
      final checkpoints = <Map<String, dynamic>>[];
      final provider = MatrixProvider(
        {
          'projectId': 'test-project',
          'testMatrixId': 'matrix-one',
          'clientInfo': {
            'clientInfoDetails': [
              {'key': 'matrixLabel', 'value': 'qa-one'},
            ],
          },
        },
        execute: (binary, args, {directory, timeout, environment}) async =>
            const CommandResult(
              1,
              '',
              'Test [matrix-one] has been created in the Google Cloud.\n',
            ),
      );
      await expectLater(
        provider.start(plan(), checkpoints.add),
        throwsStateError,
      );
      expect(checkpoints.last['matrix_id'], 'matrix-one');
    },
  );

  for (final id in const [
    'npu-tensor-g6',
    'npu-tensor-g5',
    'npu-qualcomm-sm8650',
    'npu-mediatek-mt6989',
  ]) {
    test(
      '$id refuses Firebase planning and run before provider calls',
      () async {
        final diagnostic = id == 'npu-tensor-g6'
            ? 'android-litert-npu-tensor-g6'
            : 'requires local Android instrumentation';
        final profile =
            jsonDecode(
                  File(
                    'packages/llamadart_validation/assets/profiles/$id.json',
                  ).readAsStringSync(),
                )
                as Map<String, dynamic>;
        final model = File(p.join(bundle.path, 'staged-model.litertlm'))
          ..writeAsStringSync('fixture model');
        profile['model']['bytes'] = model.lengthSync();
        profile['model']['sha256'] = sha256
            .convert(model.readAsBytesSync())
            .toString();
        File(
          p.join(bundle.path, 'profile.json'),
        ).writeAsStringSync(jsonEncode(profile));
        await writeBundleManifest(bundle, {
          'target': 'android',
          'profile': id,
          'source_dirty': false,
          'android_staged_model': true,
        });
        final remotePlan = RemotePlan({
          ...plan(profile: id).json,
          'android_staged_model': true,
        });
        final config = jsonDecode(jsonEncode(remotePlan.json)) as Map;
        config['settings']['quota']['verified_at'] = DateTime.now()
            .toUtc()
            .toIso8601String();
        final configFile = File(p.join(scratch.path, 'config.json'))
          ..writeAsStringSync(jsonEncode(config));
        final planFile = File(p.join(scratch.path, 'plan.json'));

        final result = await Process.run(Platform.resolvedExecutable, [
          '--packages=${File('.dart_tool/package_config.json').absolute.path}',
          'tool/testing/validation.dart',
          'plan',
          '--target',
          'firebase-android',
          '--config',
          configFile.path,
          '--bundle',
          bundle.path,
          '--out',
          planFile.path,
        ]);
        expect(result.exitCode, 1);
        expect(result.stderr, contains(diagnostic));
        expect(planFile.existsSync(), isFalse);

        final provider = FakeProvider();
        final state = await controller(provider).run(remotePlan);
        expect(state['error'], contains(diagnostic));
        expect(provider.calls, isEmpty);
        expect(provider.starts, 0);
      },
      timeout: validationCliTimeout,
    );
  }

  test(
    'Legacy NPU bundles without a verified kit are blocked before provider submission',
    () async {
      const id = 'npu-qualcomm-sm8650';
      final profile =
          jsonDecode(
                File(
                  'packages/llamadart_validation/assets/profiles/$id.json',
                ).readAsStringSync(),
              )
              as Map;
      (profile['npu_target'] as Map)
        ..remove('evidence')
        ..remove('model_delivery')
        ..remove('kit_lock');
      File(
        p.join(bundle.path, 'profile.json'),
      ).writeAsStringSync(jsonEncode(profile));
      await writeBundleManifest(bundle, {
        'target': 'android',
        'profile': id,
        'source_dirty': false,
      });
      final provider = FakeProvider();
      final controller = RemoteController(runs, provider, now: () => now);
      final result = await controller.run(plan(profile: id));
      expect(result['qualified'], isNot(true));
      expect(result['error'], contains('StateError'));
      expect(provider.calls, isEmpty);
      expect(provider.starts, 0);
    },
  );

  test(
    'command host source fixtures preserve receipts and failure cleanup',
    () async {
      final result = await executeCommand('python3', <String>[
        'test/unit/tooling/validation_process_host_test.py',
      ], timeout: const Duration(seconds: 30));
      expect(result.code, 0, reason: result.error);
      expect(result.error, contains('OK'));
    },
    skip: Platform.isWindows ? 'The host fixtures are POSIX-only.' : false,
  );

  test('optional command receipt records only the returned host ID', () async {
    final receipts = <int>[];
    final result = await executeCommand(
      Platform.isWindows ? 'python' : 'python3',
      const <String>['-c', 'print("receipt fixture")'],
      onProcessStarted: receipts.add,
    );
    expect(receipts, hasLength(1));
    expect(receipts.single, greaterThan(0));
    expect(result.code, 0);
    expect(result.output.trim(), 'receipt fixture');
  });

  test('failed command receipt remains failed and retires its host', () async {
    int? hostId;
    final failure = FileSystemException('fixture publication failed');
    await expectLater(
      executeCommand(
        Platform.isWindows ? 'python' : 'python3',
        const <String>['-c', 'import time; time.sleep(10)'],
        onProcessStarted: (processId) {
          hostId = processId;
          throw failure;
        },
      ),
      throwsA(same(failure)),
    );
    expect(hostId, greaterThan(0));
    if (Platform.isWindows) {
      Future<String> tasks(int processId) async {
        final observed = await Process.run('tasklist', <String>[
          '/FI',
          'PID eq $processId',
          '/FO',
          'CSV',
          '/NH',
        ]);
        expect(observed.exitCode, 0);
        return observed.stdout.toString();
      }

      expect(await tasks(pid), contains('"$pid"'));
      expect(await tasks(hostId!), isNot(contains('"$hostId"')));
    } else {
      final observed = await Process.run('ps', <String>[
        '-p',
        '$hostId',
        '-o',
        'pid=',
      ]);
      expect(observed.stdout.toString().trim(), isEmpty);
      expect(observed.exitCode, 1);
    }
  });

  test('a failed command receipt releases the command pipes', () async {
    final result = await _runDartFixture(scratch, r'''
Future<void> main() async {
  Future<void> failReceipt() async {
    try {
      await executeCommand(
        'python3',
        const <String>['-c', 'print("pipe fixture")'],
        onProcessStarted: (_) => throw const FormatException('receipt'),
      );
    } on FormatException {
      return;
    }
    throw StateError('Receipt failure was not reported');
  }

  int openDescriptors() => Platform.isLinux
      ? Directory('/proc/self/fd').listSync(followLinks: false).length
      : (Process.runSync('lsof', <String>['-p', '$pid']).stdout as String)
            .split('\n')
            .length;

  await failReceipt();
  final before = openDescriptors();
  for (var i = 0; i < 10; i++) {
    await failReceipt();
  }
  print(openDescriptors() - before);
}
''');
    expect(result.exitCode, 0, reason: '${result.stderr}');
    // Each unreleased command leaves its stdout and stderr pipes open.
    expect(int.parse(result.stdout.toString().trim()), lessThan(10));
  }, skip: Platform.isWindows ? 'Counts POSIX file descriptors.' : false);

  test(
    'a receipt that outlasts the command deadline fails a clean exit',
    () async {
      final host = File(p.join(scratch.path, 'clean-host.py'))
        ..writeAsStringSync('print("clean")\n');
      await expectLater(
        runZoned(
          () => executeCommand(
            Platform.isWindows ? 'python' : 'python3',
            const <String>[],
            // The Dart deadline is this timeout plus ten seconds: 100 ms.
            timeout: const Duration(milliseconds: -9900),
            processHostEntryPath: host.path,
            onProcessStarted: (_) => sleep(const Duration(milliseconds: 300)),
          ),
          zoneSpecification: ZoneSpecification(
            // Hold back the timeout timer so the clean exit is observed first;
            // zero-duration timers schedule I/O events.
            createTimer: (self, parent, zone, duration, callback) =>
                parent.createTimer(
                  zone,
                  duration > Duration.zero ? const Duration(days: 1) : duration,
                  callback,
                ),
          ),
        ),
        throwsA(isA<TimeoutException>()),
      );
    },
  );

  test('a literal host entry needs no checked-in host', () async {
    final result = await _runDartFixture(
      scratch,
      '''
Future<void> main(List<String> arguments) async {
  final result = await executeCommand(
    arguments[0],
    const <String>['-c', 'print("literal host")'],
    timeout: const Duration(seconds: 5),
    processHostEntryPath: arguments[1],
  );
  stdout.write(result.output);
  exitCode = result.code;
}
''',
      arguments: <String>[
        Platform.isWindows ? 'python' : 'python3',
        File('tool/testing/validation/process_host.py').absolute.path,
      ],
      workingDirectory: scratch.path,
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(result.stdout.toString().trim(), 'literal host');
  });

  test('default command host retains output and exit status', () async {
    final newline = Platform.isWindows ? '\r\n' : '\n';
    final binary = Platform.isWindows ? 'python' : 'python3';
    const arguments = <String>[
      '-c',
      'import sys; print("out"); print("err", file=sys.stderr); sys.exit(17)',
    ];
    final defaultResult = await executeCommand(
      binary,
      arguments,
      timeout: const Duration(seconds: 5),
    );
    final explicitResult = await executeCommand(
      binary,
      arguments,
      timeout: const Duration(seconds: 5),
      processHostEntryPath: File(
        'tool/testing/validation/process_host.py',
      ).absolute.path,
    );
    expect(defaultResult.code, 17);
    expect(defaultResult.output, 'out$newline');
    expect(defaultResult.error, 'err$newline');
    expect(explicitResult.code, defaultResult.code);
    expect(explicitResult.output, defaultResult.output);
    expect(explicitResult.error, defaultResult.error);
  });

  test('command environment adds to the inherited environment', () async {
    final result = await executeCommand(
      Platform.isWindows ? 'python' : 'python3',
      const <String>[
        '-c',
        'import os; '
            'print(os.environ.get("LLAMADART_COMMAND_FIXTURE")); '
            'print(os.environ.get("PATH") == os.environ.get("PARENT_PATH"))',
      ],
      timeout: const Duration(seconds: 5),
      environment: <String, String>{
        'LLAMADART_COMMAND_FIXTURE': 'passed',
        'PARENT_PATH': Platform.environment['PATH']!,
      },
    );
    expect(result.code, 0, reason: result.error);
    expect(const LineSplitter().convert(result.output), <String>[
      'passed',
      'True',
    ]);
  });

  test('literal host entry binds its maintained direct-child callback', () async {
    final newline = Platform.isWindows ? '\r\n' : '\n';
    final wrapper = File(p.join(scratch.path, 'private-host.py'));
    final receipt = File(p.join(scratch.path, 'child-receipt.json'));
    _writeReceiptHostEntry(wrapper, receipt);
    final returnedHostIds = <int>[];
    final result = await executeCommand(
      Platform.isWindows ? 'python' : 'python3',
      const <String>[
        '-c',
        'import sys; print("out"); print("err", file=sys.stderr); sys.exit(17)',
      ],
      timeout: const Duration(seconds: 5),
      processHostEntryPath: wrapper.path,
      onProcessStarted: returnedHostIds.add,
    );
    expect(result.code, 17);
    expect(result.output, 'out$newline');
    expect(result.error, 'err$newline');
    expect(returnedHostIds, hasLength(1));
    final recorded = jsonDecode(receipt.readAsStringSync()) as Map;
    expect(recorded.keys, unorderedEquals(<String>['host_pid', 'child_pid']));
    expect(recorded['host_pid'], returnedHostIds.single);
    expect(recorded['child_pid'], greaterThan(0));
    expect(recorded['child_pid'], isNot(returnedHostIds.single));
  });

  test(
    'private host receipt failure stays failed and retires its child',
    () async {
      final wrapper = File(p.join(scratch.path, 'failing-private-host.py'));
      final observed = File(p.join(scratch.path, 'observed-child.json'));
      final occupied = File(p.join(scratch.path, 'occupied-receipt.json'))
        ..writeAsStringSync('existing receipt');
      _writeReceiptHostEntry(
        wrapper,
        observed,
        publicationDestination: occupied,
      );
      final returnedHostIds = <int>[];
      await expectLater(
        executeCommand(
          'python3',
          const <String>['-c', 'import time; time.sleep(10)'],
          timeout: const Duration(seconds: 5),
          processHostEntryPath: wrapper.path,
          onProcessStarted: returnedHostIds.add,
        ),
        throwsStateError,
      );
      expect(occupied.readAsStringSync(), 'existing receipt');
      expect(returnedHostIds, hasLength(1));
      final recorded = jsonDecode(observed.readAsStringSync()) as Map;
      expect(recorded['host_pid'], returnedHostIds.single);
      expect(recorded['child_pid'], greaterThan(0));
      for (final processId in <int>[
        returnedHostIds.single,
        recorded['child_pid'] as int,
      ]) {
        final remaining = await Process.run('ps', <String>[
          '-p',
          '$processId',
          '-o',
          'pid=',
        ]);
        expect(remaining.stdout.toString().trim(), isEmpty);
        expect(remaining.exitCode, 1);
      }
    },
    skip: Platform.isWindows ? 'Probes POSIX process IDs with ps.' : false,
  );

  test('SIGTERM on the command host terminates owned descendants', () async {
    final ready = File(p.join(scratch.path, 'ready'));
    final leaked = File(p.join(scratch.path, 'leaked'));
    final script =
        'from pathlib import Path; import time; '
        'Path(${jsonEncode(ready.path)}).write_text("ready"); '
        'time.sleep(1); Path(${jsonEncode(leaked.path)}).write_text("leaked")';
    final host = await Process.start('python3', [
      'tool/testing/validation/process_host.py',
      '30',
      'python3',
      '-c',
      script,
    ]);
    final out = host.stdout.drain<void>();
    final err = host.stderr.drain<void>();
    try {
      for (var i = 0; i < 100 && !ready.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(ready.existsSync(), true);
      host.kill(ProcessSignal.sigterm);
      expect(await host.exitCode.timeout(const Duration(seconds: 3)), 143);
      await Future.wait([out, err]);
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(leaked.existsSync(), false);
    } finally {
      host.kill(ProcessSignal.sigkill);
    }
  }, skip: Platform.isWindows ? 'Windows has no SIGTERM delivery.' : false);

  test(
    'successful lifecycle requires provider, suite, retrieval and cleanup',
    () async {
      final provider = FakeProvider();
      final result = await controller(provider).run(plan());
      expect(result['qualified'], true);
      expect(provider.calls, [
        'preflight',
        'start',
        'status',
        'collect',
        'cleanup',
      ]);
      expect(
        File(p.join(runs.path, 'qa-one', 'cleanup.json')).existsSync(),
        true,
      );
    },
  );
  test('provider failure remains failed even with a passing suite', () async {
    final provider = FakeProvider()..successful = false;
    final result = await controller(provider).run(plan());
    expect(result['qualified'], false);
    expect(result['phase'], 'FAILED');
  });
  test('missing assertions cannot be replaced by provider success', () async {
    final result = await controller(FakeProvider(), pass: false).run(plan());
    expect(result['qualified'], false);
  });
  test('preflight failure performs no mutation', () async {
    final provider = FakeProvider()..preflightFails = true;
    final result = await controller(provider).run(plan());
    expect(provider.starts, 0);
    expect(result['cleanup'], 'NOT_REQUIRED');
  });
  test('unknown submission is not retried and blocks a fresh run', () async {
    final provider = FakeProvider()..uncertainStart = true;
    final control = controller(provider);
    expect((await control.run(plan()))['cleanup'], 'UNKNOWN');
    expect(
      (await control.run(plan(id: 'qa-two')))['phase'],
      'PREFLIGHT_FAILED',
    );
    expect(provider.starts, 1);
    await expectLater(control.run(plan()), throwsStateError);
  });
  test(
    'Firebase checkpoint survives bootstrap failure and collects after cleanup',
    () async {
      final provider = FakeProvider()
        ..uncertainStart = true
        ..checkpointBeforeFailure = true;
      final result = await controller(provider).run(plan());
      expect(provider.cleanupRemote?['matrix_id'], 'matrix-one');
      expect(provider.calls, [
        'preflight',
        'start',
        'cleanup',
        'status',
        'collect',
      ]);
      expect(result['qualified'], false);
      expect(result['cleanup'], 'VERIFIED');
    },
  );
  test('collection failure still cleans up and stays failed', () async {
    final provider = FakeProvider()..collectionFails = true;
    final result = await controller(provider).run(plan());
    expect(
      provider.calls,
      containsAllInOrder(['cleanup', 'status', 'collect']),
    );
    expect(result['qualified'], false);
    expect(result['collection'], 'INCOMPLETE');
  });
  test(
    'transient status failures retry reads only and preserve safe evidence',
    () async {
      final provider = FakeProvider()
        ..statusErrors.addAll([
          const RemoteProviderFailure(RemoteFailureKind.http, httpStatus: 503),
          const RemoteProviderFailure(RemoteFailureKind.transport),
        ]);
      final result = await controller(provider).run(plan());
      expect(result['qualified'], true);
      expect(provider.starts, 1);
      expect(provider.calls.where((c) => c == 'status'), hasLength(3));
      expect((result['poll_failures'] as List).first['http_status'], 503);
      expect(result['error'], isNull);
    },
  );
  test(
    'permanent and exhausted poll failures clean up before final collection',
    () async {
      for (final errors in [
        [const RemoteProviderFailure(RemoteFailureKind.http, httpStatus: 403)],
        List.filled(3, const RemoteProviderFailure(RemoteFailureKind.timeout)),
      ]) {
        final provider = FakeProvider()..statusErrors.addAll(errors);
        final result = await controller(
          provider,
        ).run(plan(id: 'qa-fail-${errors.length}'));
        expect(provider.starts, 1);
        expect(result['qualified'], false);
        expect(result['cleanup'], 'VERIFIED');
        expect(result['collection'], 'COMPLETE');
        expect((result['poll_failures'] as List), hasLength(errors.length));
        expect(
          provider.calls,
          containsAllInOrder(['cleanup', 'status', 'collect']),
        );
        expect(result['failure']['operation'], 'RUNNING');
      }
    },
  );
  test('poll retry cannot extend the original deadline', () async {
    var time = now;
    final provider = FakeProvider()
      ..statusErrors.add(
        const RemoteProviderFailure(RemoteFailureKind.timeout),
      );
    final control = RemoteController(
      runs,
      provider,
      now: () => time,
      delay: (_) async {
        time = time.add(const Duration(hours: 1));
      },
      assess: (_, _) async => true,
    );
    final result = await control.run(plan());
    expect(result['qualified'], false);
    expect(provider.starts, 1);
    expect(provider.calls.where((c) => c == 'status'), hasLength(2));
    expect(result['failure']['error_type'], 'TimeoutException');
  });
  test(
    'matrix errors exclude response and token secrets from diagnostics',
    () async {
      for (final status in [403, 429, 503]) {
        final provider = GcloudProvider(
          execute: (_, _, {directory, timeout, environment}) async =>
              const CommandResult(0, 'secret-token', ''),
          createHttpClient: () => MockClient((request) async {
            expect(request.headers['Authorization'], 'Bearer secret-token');
            return http.Response('secret-response https://secret-url', status);
          }),
        );
        try {
          await provider.matrix(plan(), 'matrix-one');
          fail('Expected classified error');
        } on RemoteProviderFailure catch (error) {
          expect(error.httpStatus, status);
          expect(error.retryable, status != 403);
          expect(jsonEncode(error.toJson()), isNot(contains('secret')));
        }
      }
    },
  );
  test(
    'provider refuses to collect a pre-terminal Firebase snapshot',
    () async {
      var transferred = false;
      final provider = MatrixProvider(
        {'state': 'PENDING'},
        execute: (_, _, {directory, timeout, environment}) async {
          transferred = true;
          return const CommandResult(0, '', '');
        },
      );
      await expectLater(
        provider.collect(plan(), {'matrix_id': 'matrix-one'}, scratch),
        throwsStateError,
      );
      expect(transferred, false);
    },
  );
  test(
    'recovery never submits and cleanup failure blocks replacement',
    () async {
      final provider = FakeProvider()..cleanupVerified = false;
      final control = controller(provider);
      await control.run(plan());
      await control.recover('qa-one', 'status');
      expect(
        (await control.run(plan(id: 'qa-two')))['phase'],
        'PREFLIGHT_FAILED',
      );
      provider.cleanupVerified = true;
      expect(
        (await control.recover('qa-one', 'cleanup'))['cleanup'],
        'VERIFIED',
      );
      expect(provider.starts, 1);
    },
  );
  test(
    'Firebase recovery replaces legacy pending collection evidence',
    () async {
      final provider = FakeProvider();
      final control = controller(provider);
      await control.run(plan());
      final journal = File(p.join(runs.path, 'qa-one', 'orchestration.json'));
      final legacy =
          jsonDecode(journal.readAsStringSync()) as Map<String, dynamic>;
      legacy['remote'] = {
        'matrix_id': 'matrix-one',
        'state': 'PENDING',
        'terminal': false,
        'matrix': {'state': 'PENDING'},
      };
      journal.writeAsStringSync(jsonEncode(legacy));
      provider.statusOverride = {
        'state': 'FINISHED',
        'terminal': true,
        'matrix': {
          'state': 'FINISHED',
          'outcomeSummary': 'INCONCLUSIVE',
          'testExecutions': [
            {'state': 'CANCELLED'},
          ],
        },
      };
      provider.calls.clear();
      final cleaned = await control.recover('qa-one', 'cleanup');
      expect(cleaned['collection'], 'INCOMPLETE');
      expect(cleaned['qualified'], false);
      expect(cleaned['remote']['state'], 'FINISHED');
      expect(provider.calls, ['cleanup', 'status']);
      final collected = await control.recover('qa-one', 'collect');
      expect(collected['collection'], 'COMPLETE');
      expect(collected['remote']['matrix']['outcomeSummary'], 'INCONCLUSIVE');
      expect(collected['qualified'], false);
      expect(collected['phase'], 'FAILED');
      expect(provider.starts, 1);
      provider.statusOverride = {'state': 'PENDING', 'terminal': false};
      await expectLater(control.recover('qa-one', 'collect'), throwsStateError);
      expect(control.read('qa-one')['collection'], 'INCOMPLETE');
      expect(control.read('qa-one')['qualified'], false);
    },
  );
  test('stale credit and insufficient quota fail locally', () {
    expect(
      () => plan(
        target: 'gce-linux-cuda',
      ).validateBudget(now.add(const Duration(minutes: 16))),
      throwsStateError,
    );
    final json = jsonDecode(jsonEncode(plan().json)) as Map<String, dynamic>;
    (json['settings']['quota'] as Map)['remaining_physical'] = 0;
    expect(() => RemotePlan(json).validateBudget(now), throwsStateError);
  });
  test(
    'altered bundle and mobile profile mismatch fail before provider',
    () async {
      final provider = FakeProvider();
      final selected = plan();
      File(p.join(bundle.path, 'app.apk')).writeAsStringSync('changed');
      expect(
        (await controller(provider).run(selected))['phase'],
        'PREFLIGHT_FAILED',
      );
      await writeBundleManifest(bundle, {
        'target': 'android',
        'profile': 'tiny-gguf-cpu',
      });
      expect(
        (await controller(
          provider,
        ).run(plan(id: 'qa-two', profile: 'tiny-gguf-cuda')))['phase'],
        'PREFLIGHT_FAILED',
      );
      expect(provider.calls, isEmpty);
    },
  );
  group('GCE budget receipts', () {
    const target = 'gce-linux-cuda';
    const account = '123456-ABCDEF-123456';

    Map<String, Object?> budget() => {
      'funding': 'approved_charges',
      'verified_at': now.toIso8601String(),
      'window_start': now.toIso8601String(),
      'expires_at': now.add(const Duration(hours: 4)).toIso8601String(),
      'maximum_run_usd': 1.10,
      'maximum_total_usd': 2.20,
      'evidence': 'operator checked approval and prices',
    };

    test('validates funding, account, freshness, window and caps', () {
      RemotePlan configured(Map<String, Object?> settings) =>
          plan(target: target, settings: settings);
      configured({
        'credit': null,
        'budget': budget(),
        'billing_account': account,
      }).validateBudget(now);
      configured({}).validateBudget(now);
      configured({
        'budget': {...budget(), 'funding': 'credit'},
      }).validateBudget(now);
      expect(
        () => configured({
          'budget': {...budget(), 'funding': 'credit'},
          'credit': null,
        }).validateBudget(now),
        throwsStateError,
      );
      for (final invalid in [
        {'funding': null},
        {'funding': 'free_allowance'},
        {'evidence': ''},
        {'verified_at': now.subtract(const Duration(minutes: 16)).toString()},
        {'window_start': now.add(const Duration(minutes: 1)).toString()},
        {'expires_at': now.add(const Duration(days: 2)).toString()},
        {'expires_at': now.add(const Duration(minutes: 59)).toString()},
        {'maximum_run_usd': 0},
        {'maximum_total_usd': 1},
      ]) {
        expect(
          () => configured({
            'budget': {...budget(), ...invalid},
            'billing_account': account,
          }).validateBudget(now),
          throwsStateError,
          reason: invalid.toString(),
        );
      }
      for (final invalid in [null, 'placeholder']) {
        expect(
          () => configured({'budget': budget(), 'billing_account': invalid}),
          throwsFormatException,
        );
      }
    });

    test('checks the live billing account before provisioning', () async {
      var liveAccount = 'billingAccounts/654321-ABCDEF-123456';
      final provider = GcloudProvider(
        execute: (_, args, {directory, timeout, environment}) async {
          final Object payload = switch (args[1]) {
            'projects' => {
              'billingEnabled': true,
              'billingAccountName': liveAccount,
            },
            'instances' => [],
            'firewall-rules' => [
              {
                'direction': 'INGRESS',
                'network': 'global/networks/validation',
                'sourceRanges': ['35.235.240.0/20'],
                'targetTags': ['validation-ssh'],
                'allowed': [
                  {
                    'IPProtocol': 'tcp',
                    'ports': ['22'],
                  },
                ],
              },
            ],
            'images' => {'status': 'READY', 'architecture': 'X86_64'},
            _ => throw StateError('Unexpected gcloud command'),
          };
          return CommandResult(0, jsonEncode(payload), '');
        },
      );
      final selected = plan(
        target: target,
        settings: {'budget': budget(), 'billing_account': account},
      );
      await expectLater(
        provider.preflight(selected),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('billing account'),
          ),
        ),
      );
      await provider.preflight(plan(target: target));
      liveAccount = 'billingAccounts/$account';
      await provider.preflight(selected);
    }, skip: Platform.isWindows ? 'GCE controller is POSIX-only.' : false);

    test(
      'reserves cents across GCE targets and fails closed on missing cents',
      () async {
        final assets = Directory(p.join(bundle.path, 'assets/profiles'))
          ..createSync(recursive: true);
        File(
          'packages/llamadart_validation/assets/profiles/tiny-gguf-cuda.json',
        ).copySync(p.join(assets.path, 'tiny-gguf-cuda.json'));
        final provider = FakeProvider();
        final control = controller(provider);
        Future<Map<String, dynamic>> run(
          String id,
          String os, {
          bool legacy = false,
          num total = 2.20,
        }) async {
          await writeBundleManifest(bundle, {
            'target': 'desktop',
            'source_dirty': false,
            'build_os': os,
            'build_abi': '${os}_x64',
          });
          return control.run(
            plan(
              id: id,
              target: 'gce-$os-cuda',
              profile: 'tiny-gguf-cuda',
              settings: legacy
                  ? {}
                  : {
                      'budget': {...budget(), 'maximum_total_usd': total},
                      'billing_account': account,
                    },
            ),
          );
        }

        expect(
          (await run('qa-legacy', 'linux', legacy: true))['phase'],
          'COMPLETE',
        );
        expect((await run('qa-linux', 'linux'))['reserved_usd_cents'], 110);
        expect((await run('qa-windows', 'windows'))['reserved_usd_cents'], 110);
        expect((await run('qa-over', 'linux'))['phase'], 'PREFLIGHT_FAILED');
        final journal = File(
          p.join(runs.path, 'qa-linux', 'orchestration.json'),
        );
        final earlier = (jsonDecode(journal.readAsStringSync()) as Map)
          ..remove('reserved_usd_cents');
        journal.writeAsStringSync(jsonEncode(earlier));
        final missing = await run('qa-missing', 'linux', total: 10);
        expect(missing['phase'], 'PREFLIGHT_FAILED');
        expect(provider.starts, 3);
      },
    );
  });

  test('wrong desktop OS and ABI fail before provisioning', () async {
    final provider = FakeProvider();
    await writeBundleManifest(bundle, {
      'target': 'desktop',
      'source_dirty': false,
      'build_os': 'macos',
      'build_abi': 'macos_arm64',
    });
    expect(
      (await controller(provider).run(plan(target: 'gce-linux-cuda')))['phase'],
      'PREFLIGHT_FAILED',
    );
    final assets = Directory(p.join(bundle.path, 'assets/profiles'))
      ..createSync(recursive: true);
    File(
      p.join(bundle.path, 'profile.json'),
    ).copySync(p.join(assets.path, 'tiny-gguf-cpu.json'));
    await writeBundleManifest(bundle, {
      'target': 'desktop',
      'source_dirty': false,
      'build_os': 'linux',
      'build_abi': 'linux_arm64',
    });
    expect(
      (await controller(
        provider,
      ).run(plan(id: 'qa-two', target: 'gce-linux-cuda')))['phase'],
      'PREFLIGHT_FAILED',
    );
    expect(provider.calls, isEmpty);
  });
  test('Firebase rejects WebGPU chat bundles before preflight', () async {
    for (final (target, id, rejected) in [
      ('firebase-android', 'chat-gguf-webgpu', true),
      ('firebase-ios', 'chat-gguf-webgpu', true),
      ('firebase-android', 'chat-gguf-vulkan', false),
    ]) {
      File(
        'packages/llamadart_validation/assets/profiles/$id.json',
      ).copySync(p.join(bundle.path, 'profile.json'));
      await writeBundleManifest(bundle, {
        'target': target.substring(9),
        'profile': id,
        'source_dirty': false,
      });
      final provider = FakeProvider()..preflightFails = true;
      final state = await controller(provider).run(
        plan(id: 'qa-${target.substring(9)}-$id', target: target, profile: id),
      );
      expect(state['phase'], 'PREFLIGHT_FAILED', reason: id);
      expect(provider.calls, rejected ? isEmpty : ['preflight'], reason: id);
    }
  });
  test('GCE x64 admits desktop GGUF and LiteRT profiles', () async {
    for (final os in ['linux', 'windows']) {
      final assets = Directory(p.join(bundle.path, 'assets/profiles'))
        ..createSync(recursive: true);
      const profiles = {
        'decision-gguf-cuda': true,
        'decision-gguf-cpu': true,
        'tiny-gguf-vulkan': true,
        'chat-litert-cpu': true,
        'chat-litert-gpu': true,
        'decision-gguf-webgpu': false,
        'tiny-gguf-metal': false,
      };
      for (final id in profiles.keys) {
        File(
          'packages/llamadart_validation/assets/profiles/$id.json',
        ).copySync(p.join(assets.path, '$id.json'));
      }
      await writeBundleManifest(bundle, {
        'target': 'desktop',
        'source_dirty': false,
        'build_os': os,
        'build_abi': '${os}_x64',
      });
      for (final MapEntry(key: id, value: accepted) in profiles.entries) {
        final provider = FakeProvider()..preflightFails = true;
        await controller(
          provider,
        ).run(plan(id: 'qa-$os-$id', target: 'gce-$os-cuda', profile: id));
        expect(
          provider.calls,
          accepted ? ['preflight'] : isEmpty,
          reason: '$os $id',
        );
      }
    }
  });

  test('GCE Tau T2A admits only Linux arm64 CPU runs', () async {
    const target = 'gce-linux-arm64-cpu';
    const profiles = {
      'tiny-gguf-cpu': true,
      'chat-gguf-cpu': true,
      'gemma4-gguf-cpu': true,
      'chat-litert-cpu': true,
      'tiny-gguf-cuda': false,
      'tiny-gguf-vulkan': false,
      'chat-litert-gpu': false,
    };
    final assets = Directory(p.join(bundle.path, 'assets/profiles'))
      ..createSync(recursive: true);
    for (final id in profiles.keys) {
      File(
        'packages/llamadart_validation/assets/profiles/$id.json',
      ).copySync(p.join(assets.path, '$id.json'));
    }
    await writeBundleManifest(bundle, {
      'target': 'desktop',
      'source_dirty': false,
      'build_os': 'linux',
      'build_abi': 'linux_arm64',
    });
    for (final MapEntry(key: id, value: accepted) in profiles.entries) {
      final provider = FakeProvider()..preflightFails = true;
      await controller(provider).run(
        plan(
          id: 'qa-arm64-$id',
          target: target,
          profile: id,
          settings: arm64CpuSettings,
        ),
      );
      expect(provider.calls, accepted ? ['preflight'] : isEmpty, reason: id);
    }
    expect(() => plan(target: target), throwsFormatException);
    expect(
      () => plan(
        target: target,
        settings: {...arm64CpuSettings, 'accelerator': 'nvidia-l4'},
      ),
      throwsFormatException,
    );
    expect(
      () => requireRemoteBundleTarget(
        plan(target: target, settings: arm64CpuSettings),
        {'target': 'desktop', 'build_os': 'linux', 'build_abi': 'linux_x64'},
      ),
      throwsStateError,
    );
  });

  test('GCE Tau T2A starts the CPU wrapper without a GPU probe', () async {
    File(p.join(bundle.path, 'run-remote.sh')).writeAsStringSync('fixture');
    await writeBundleManifest(bundle, {
      'target': 'desktop',
      'source_dirty': false,
      'build_os': 'linux',
      'build_abi': 'linux_arm64',
    });
    final calls = <List<String>>[];
    final checkpoints = <Map<String, dynamic>>[];
    final provider = GcloudProvider(
      execute: (_, args, {directory, timeout, environment}) async {
        calls.add(args);
        if (args.contains('create')) {
          return CommandResult(
            0,
            jsonEncode([
              {
                'id': '123',
                'disks': [
                  {'source': 'owned-boot'},
                ],
                'scheduling': {
                  'instanceTerminationAction': 'DELETE',
                  'terminationTime': '2026-09-18T14:00:00Z',
                },
              },
            ]),
            '',
          );
        }
        expect(args, everyElement(isNot(contains('nvidia-smi'))));
        return const CommandResult(0, '', '');
      },
    );
    await provider.start(
      plan(target: 'gce-linux-arm64-cpu', settings: arm64CpuSettings),
      checkpoints.add,
    );
    expect(calls.first, contains('--machine-type=t2a-standard-8'));
    expect(calls.first, contains('--boot-disk-size=40GB'));
    expect(calls.first, everyElement(isNot(startsWith('--accelerator='))));
    expect(calls[1], contains(contains('command -v sha256sum')));
    expect(calls.last, contains(contains("run-remote.sh 'tiny-gguf-cpu' cpu")));
    expect(checkpoints.first['instance_id'], '123');
  });
  test(
    'GCE Windows requires at least 50 GB and reserves 60 GB by default',
    () async {
      const target = 'gce-windows-cuda';
      for (final size in [49, 101]) {
        expect(
          () => plan(target: target, settings: {'disk_gb': size}),
          throwsFormatException,
        );
      }
      plan(target: target, settings: {'disk_gb': 50});
      plan(target: 'gce-linux-cuda', settings: {'disk_gb': 20});
      File(p.join(bundle.path, 'run-remote.ps1')).writeAsStringSync('fixture');
      await writeBundleManifest(bundle, {
        'target': 'desktop',
        'source_dirty': false,
        'build_os': 'windows',
        'build_abi': 'windows_x64',
      });
      final scripts = <String>[];
      final provider = GcloudProvider(
        execute: (_, args, {directory, timeout, environment}) async {
          if (args.contains('create')) {
            expect(args, contains('--boot-disk-size=60GB'));
            return CommandResult(
              0,
              jsonEncode([
                {
                  'id': '123',
                  'disks': [
                    {'source': 'owned-boot'},
                  ],
                  'scheduling': {
                    'instanceTerminationAction': 'DELETE',
                    'terminationTime': '2026-09-18T14:00:00Z',
                  },
                },
              ]),
              '',
            );
          }
          for (final argument in args.where(
            (argument) => argument.startsWith('--command='),
          )) {
            scripts.add(argument);
          }
          return CommandResult(
            0,
            args.any((arg) => arg.contains('nvidia-smi')) ? '550' : '',
            '',
          );
        },
      );
      await provider.start(
        plan(target: target, profile: 'tiny-gguf-cuda'),
        (_) {},
      );
      for (final cmdlet in [
        'Get-FileHash',
        'Register-ScheduledTask',
        'Start-ScheduledTask',
        'Get-ScheduledTask',
        'Get-ScheduledTaskInfo',
      ]) {
        expect(scripts[1], contains(cmdlet));
      }
      expect(scripts[1], contains('exit 65'));
      final launch = scripts.last;
      for (final fragment in [
        'Resolve-Path',
        'llamadart-validation-qa-one',
        'NT AUTHORITY\\SYSTEM',
        '-LogonType ServiceAccount -RunLevel Highest',
        '-WorkingDirectory',
        '[char]34',
        '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File ',
        " -Profile tiny-gguf-cuda",
        'FromMinutes(25)',
        '-MultipleInstances IgnoreNew',
        '-AllowStartIfOnBatteries -DontStopIfGoingOnBatteries',
        'Register-ScheduledTask',
        'Start-ScheduledTask',
      ]) {
        expect(launch, contains(fragment));
      }
      expect(launch, isNot(contains('Start-Process')));
      expect(launch, isNot(contains('-Trigger')));
    },
  );

  test(
    'GCE Windows polls task before the completion file and fails closed',
    () async {
      final selected = plan(target: 'gce-windows-cuda');
      var ssh = const CommandResult(0, '', '');
      final provider = GcloudProvider(
        execute: (_, args, {directory, timeout, environment}) async {
          if (args.contains('describe')) {
            return const CommandResult(
              0,
              '{"id":"123","status":"RUNNING"}',
              '',
            );
          }
          final command = args.singleWhere(
            (arg) => arg.startsWith('--command='),
          );
          expect(
            command,
            contains(
              r"$task = Get-ScheduledTask -TaskName 'llamadart-validation-qa-one'",
            ),
          );
          final exitFile = command.indexOf('exit-code.txt');
          expect(
            command.indexOf('Get-ScheduledTask '),
            inInclusiveRange(0, exitFile - 1),
          );
          expect(
            command.indexOf('Get-ScheduledTaskInfo '),
            inInclusiveRange(0, exitFile - 1),
          );
          return ssh;
        },
      );
      for (final (state, lastResult, exitCode, terminal) in [
        ('Running', 0, null, false),
        ('Queued', 0, null, false),
        ('Ready', 267011, null, false),
        ('Ready', 0, null, true),
        ('Ready', 1, null, true),
        ('Disabled', 267011, null, true),
        (null, null, null, true),
        ('Running', 267011, 0, true),
        ('Ready', 0, 7, true),
      ]) {
        ssh = CommandResult(
          0,
          jsonEncode({
            'task_state': state,
            'last_task_result': lastResult,
            'exit_code': exitCode,
          }),
          '',
        );
        final result = await provider.status(selected, {'instance_id': '123'});
        expect(
          result['terminal'],
          terminal,
          reason: '$state/$lastResult/$exitCode',
        );
        expect(result['test_exit_code'], exitCode);
      }
      ssh = const CommandResult(255, 'IAP reconnecting', '');
      expect((await provider.status(selected, {}))['terminal'], false);
      for (final invalid in [
        'garbled',
        '[]',
        '{}',
        '{"exit_code":"0","task_state":null,"last_task_result":null}',
      ]) {
        ssh = CommandResult(0, invalid, '');
        await expectLater(
          provider.status(selected, {}),
          throwsA(
            isA<RemoteProviderFailure>().having(
              (failure) => failure.kind,
              'kind',
              RemoteFailureKind.invalidResponse,
            ),
          ),
        );
      }
    },
  );
  for (final target in ['gce-windows-cuda', 'gce-linux-cuda']) {
    test(
      '$target selects the supported transfer protocol for upload and collection',
      () async {
        final transfers = <List<String>>[];
        final provider = GcloudProvider(
          execute: (_, args, {directory, timeout, environment}) async {
            if (args.contains('scp')) {
              transfers.add(args);
              // Stop before executing the uploaded fixture, and exercise the
              // real upload failure path as well as successful collection.
              return CommandResult(transfers.length == 1 ? 1 : 0, '', '');
            }
            if (args.contains('create')) {
              return CommandResult(
                0,
                jsonEncode([
                  {
                    'id': '123',
                    'disks': [
                      {'source': 'owned-boot'},
                    ],
                    'scheduling': {
                      'instanceTerminationAction': 'DELETE',
                      'terminationTime': '2026-09-18T14:00:00Z',
                    },
                  },
                ]),
                '',
              );
            }
            if (args.any((a) => a.contains('nvidia-smi'))) {
              return const CommandResult(0, '550', '');
            }
            return const CommandResult(0, '', '');
          },
        );
        await expectLater(
          provider.start(plan(target: target), (_) {}),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'Bundle upload failed',
            ),
          ),
        );
        await provider.collect(plan(target: target), {}, scratch);
        expect(transfers, hasLength(2));
        for (final args in transfers) {
          expect(args.contains('--scp-flag=-O'), target == 'gce-windows-cuda');
          expect(args, contains('--tunnel-through-iap'));
        }
        expect(transfers.first, contains('qa-one:validation/qa-one/'));
        expect(transfers.last, contains('qa-one:validation/qa-one/results'));
      },
    );
  }
  test(
    'uncertain GCE creation cannot be cleared by an empty inventory',
    () async {
      final provider = GcloudProvider(
        execute: (binary, args, {directory, timeout, environment}) async =>
            const CommandResult(0, '[]', ''),
      );
      expect(
        (await provider.cleanup(
          plan(target: 'gce-linux-cuda'),
          {},
        ))['verified'],
        false,
      );
    },
  );
  test('cleanup refuses a changed or auxiliary boot disk', () async {
    final calls = <List<String>>[];
    final provider = GcloudProvider(
      execute: (binary, args, {directory, timeout, environment}) async {
        calls.add(args);
        return CommandResult(
          0,
          jsonEncode([
            {
              'id': '123',
              'labels': {'llamadart-validation': 'qa-one'},
              'zone':
                  'https://compute.googleapis.com/compute/v1/projects/test-project/zones/us-central1-a',
              'disks': [
                {
                  'boot': true,
                  'autoDelete': true,
                  'source':
                      'projects/test-project/zones/us-central1-a/disks/valuable-data',
                },
              ],
            },
          ]),
          '',
        );
      },
    );
    expect(
      (await provider.cleanup(plan(target: 'gce-linux-cuda'), {
        'instance_id': '123',
        'creation_confirmed': true,
        'disks': [
          'projects/test-project/zones/us-central1-a/disks/valuable-data',
        ],
      }))['verified'],
      false,
    );
    expect(calls.any((c) => c.contains('delete')), false);
  });
  test(
    'total process deadline includes inherited pipes and kills descendants',
    () async {
      final marker = p.join(scratch.path, 'should-not-exist');
      final code =
          'import subprocess,sys; subprocess.Popen([sys.executable,"-c",${jsonEncode('import time; from pathlib import Path; time.sleep(1); Path(${jsonEncode(marker)}).write_text("leaked")')}])';
      final watch = Stopwatch()..start();
      await expectLater(
        executeCommand('python3', [
          '-c',
          code,
        ], timeout: const Duration(milliseconds: 100)),
        throwsA(isA<TimeoutException>()),
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      expect(File(marker).existsSync(), false);
    },
    skip: Platform.isWindows
        ? 'Windows job containment runs in validation bundle CI.'
        : false,
  );
}

Future<ProcessResult> _runDartFixture(
  Directory scratch,
  String source, {
  List<String> arguments = const <String>[],
  String? workingDirectory,
}) {
  final script = File(p.join(scratch.path, 'command_fixture.dart'))
    ..writeAsStringSync('''
import 'dart:io';

import '${File('tool/testing/validation/process.dart').absolute.uri}';

$source''');
  return Process.run(Platform.resolvedExecutable, <String>[
    '--packages=${File('.dart_tool/package_config.json').absolute.path}',
    script.path,
    ...arguments,
  ], workingDirectory: workingDirectory);
}

void _writeReceiptHostEntry(
  File wrapper,
  File childReceipt, {
  File? publicationDestination,
}) {
  final hostPath = File(
    'tool/testing/validation/process_host.py',
  ).absolute.path;
  final publication = publicationDestination == null
      ? ''
      : '''
    with pathlib.Path(${jsonEncode(publicationDestination.path)}).open('x') as stream:
        json.dump({'child_pid': child_pid}, stream)
''';
  wrapper.writeAsStringSync('''
import importlib.util, json, os, pathlib, sys
spec = importlib.util.spec_from_file_location('maintained_fixture_host', ${jsonEncode(hostPath)})
host = importlib.util.module_from_spec(spec)
spec.loader.exec_module(host)
def receipt(child_pid):
    with pathlib.Path(${jsonEncode(childReceipt.path)}).open('x') as stream:
        json.dump({'host_pid': os.getpid(), 'child_pid': child_pid}, stream)
$publication
try:
    sys.exit(host.main(on_child_started=receipt))
except Exception as error:
    print('Subprocess host failed (' + type(error).__name__ + ')', file=sys.stderr)
    sys.exit(125)
''');
}

class _PubGetSentinel implements Exception {
  const _PubGetSentinel();
}
