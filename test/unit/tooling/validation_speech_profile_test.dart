@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/manifest.dart';
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/speech_catalog.dart';
// ignore: avoid_relative_lib_imports
import '../../../packages/llamadart_validation/lib/src/speech_runner.dart';
import '../../../tool/testing/validation/bundle.dart';
import '../../../tool/testing/validation/collect.dart';
import '../../../tool/testing/validation/process.dart';
import '../../../tool/testing/validation/remote.dart';
import '../../../tool/testing/validation/speech_profile.dart';

const _profileId = 'speech-litert-asr-cpu';
const _assets = 'packages/llamadart_validation/assets';
const _fixture = [1, 2, 3];
const _second = [4, 5, 6, 7];

typedef _Json = Map<String, dynamic>;

class _SpeechPackCalls extends RecursiveAstVisitor<void> {
  final calls = <MethodInvocation>[];

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.name == 'runLockedSpeechPack') calls.add(node);
    super.visitMethodInvocation(node);
  }
}

class _CompletedDdp extends DdpProvider {
  @override
  Future<_Json> status(RemotePlan plan, _Json remote) async => {
    'state': 'DONE',
    'result': 'PASSED',
    'terminal': true,
  };
}

class _Asr implements SpeechValidationAdapter, SpeechCapabilityAdapter {
  _Asr(this.reference);

  final String reference;

  @override
  String get capabilityPack => 'litert-asr';
  @override
  String get capabilityBackend => 'cpu';
  @override
  Future<void> load() async {}
  @override
  Future<void> dispose() async {}

  @override
  Future<_Json> executeCapabilities() async => {
    'snapshots': speechCapabilityExpectations[capabilityPack],
  };

  @override
  Future<_Json> execute({
    bool cancel = false,
    bool cancelImmediately = false,
    bool invalid = false,
    bool bytesInput = false,
  }) async {
    if (invalid) throw ArgumentError('invalid');
    if (cancel || cancelImmediately) {
      return {
        'cancelled': true,
        'cancel_latency_ms': 1.0,
        'cancel_after_ms': cancel ? 100.0 : 0.5,
        if (cancel) 'reference_generation_ms': 150.0,
        if (cancel) 'cancel_in_flight': true else 'cancel_immediate': true,
      };
    }
    return {
      'transcript': reference,
      'reference': reference,
      'wer': 0.0,
      'elapsed_ms': 150.0,
      'real_time_factor': 0.15,
      'audio_seconds': 1.0,
      'predicate_passed': true,
      'first_partial_ms': null,
      'streaming_input': true,
      'backend': 'cpu',
      'partial_events': 2,
    };
  }
}

class _Harness {
  _Harness() {
    for (final path in [
      '.flutter-version',
      'hook/build.dart',
      'lib/src/hook/native_release_pins.dart',
      'scripts/fetch_webgpu_bridge_assets.sh',
      'example/chat_app/ios/Runner.xcodeproj/project.pbxproj',
    ]) {
      File(path).copySync(file(path).path);
    }
    File(
      '$_assets/speech_profiles/$_profileId.json',
    ).copySync(file('$_assets/speech_profiles/$_profileId.json').path);
    final lock =
        jsonDecode(File('$_assets/speech/litert-asr.json').readAsStringSync())
            as Map;
    for (final (role, bytes) in [('model', _fixture), ('tokenizer', _second)]) {
      (lock[role] as Map<String, dynamic>).addAll({
        'bytes': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
      });
      file('inputs/$role').writeAsBytesSync(bytes);
    }
    file('$_assets/speech/litert-asr.json').writeAsStringSync(jsonEncode(lock));
    file(
      '$_assets/speech/jfk.wav',
    ).writeAsBytesSync(File('$_assets/speech/jfk.wav').readAsBytesSync());
    file('packages/llamadart_validation/pubspec.lock').createSync();
    file('example/chat_app/pubspec.lock').createSync();
    file('jdk/bin/${Platform.isWindows ? 'java.exe' : 'java'}').createSync();
  }

  final root = Directory.systemTemp.createTempSync('speech-validation-');
  final commands = <List<String>>[];
  Directory get bundle => Directory(p.join(root.path, 'bundle'));
  Directory get run => Directory(p.join(root.path, 'qa-test'));

  File file(String name) {
    final path = File(p.join(root.path, name));
    path.parent.createSync(recursive: true);
    return path;
  }

  Future<Directory> build(
    String target, {
    bool primary = true,
    bool secondary = true,
  }) => buildValidationBundle(
    root.path,
    target,
    bundle.path,
    profile: _profileId,
    team: 'AAAAAAAAAA',
    model: primary ? file('inputs/model').path : null,
    tokenizer: secondary ? file('inputs/tokenizer').path : null,
    execute: (binary, args, {directory, timeout, environment}) async {
      commands.add([binary, ...args]);
      if (binary == 'git') {
        return CommandResult(0, args.first == 'rev-parse' ? 'a' * 40 : '', '');
      }
      if (binary == 'flutter') {
        if (args.first == '--version') {
          return CommandResult(
            0,
            jsonEncode({
              'frameworkVersion': file(
                '.flutter-version',
              ).readAsStringSync().trim(),
              'dartSdkVersion': Platform.version,
            }),
            '',
          );
        }
        if (args.first == 'config') {
          return CommandResult(
            0,
            jsonEncode({'jdk-dir': p.join(root.path, 'jdk')}),
            '',
          );
        }
        if (args.contains('apk')) {
          file(
            'example/chat_app/build/app/outputs/flutter-apk/app-debug.apk',
          ).writeAsStringSync(args.join('\n'));
        }
      } else if (args.first == 'app:assembleAndroidTest') {
        file(
          'example/chat_app/build/app/outputs/apk/androidTest/debug/app-debug-androidTest.apk',
        ).writeAsStringSync(args.join('\n'));
      } else if (binary == 'xcodebuild') {
        final derived = args[args.indexOf('-derivedDataPath') + 1];
        final runFile = File(
          p.join(derived, 'Build', 'Products', 'Runner.xctestrun'),
        );
        runFile.parent.createSync(recursive: true);
        runFile.writeAsStringSync(
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<plist version="1.0"><dict><key>TestConfigurations</key><array><dict>'
          '<key>TestTargets</key><array><dict><key>EnvironmentVariables</key><dict>'
          '<key>EXISTING</key><string>value</string></dict>'
          '</dict></array></dict></array></dict></plist>',
        );
      } else if (binary == 'python3') {
        return executeCommand(
          binary,
          args,
          directory: directory,
          timeout: timeout,
        );
      } else if (binary == 'zip') {
        file('bundle/tests.zip').writeAsStringSync(
          File(p.join(directory!, 'Runner.xctestrun')).readAsStringSync(),
        );
      } else {
        throw StateError('Unexpected fake build command: $binary');
      }
      return const CommandResult(0, '', '');
    },
  );

  RemotePlan plan({String target = 'android', bool staged = true}) =>
      RemotePlan({
        'schema_version': 1,
        'run_id': 'qa-test',
        'project': 'test-project',
        'target': 'ddp-$target',
        'account': 'test@example.invalid',
        'profile': _profileId,
        'bundle': bundle.path,
        if (staged) '${target}_staged_model': true,
        'speech_validation': true,
        'bundle_sha256': hash('bundle/bundle-manifest.json'),
        'settings': {
          'device': target == 'ios' ? 'iphone16pro-18-3' : 'caiman-35',
          'usd_per_minute': 0.083,
          'test_timeout_minutes': 10,
        },
      });

  String hash(String name) =>
      sha256.convert(file(name).readAsBytesSync()).toString();

  File get raw => file('qa-test/remote-results/artifacts/speech-results.json');

  _Json get verdict =>
      jsonDecode(file('qa-test/report/speech-verdict.json').readAsStringSync())
          as _Json;

  Future<_Json> asrReport({
    Future<void> Function(String id, String status)? onCheckFinished,
  }) async {
    final bundle = await verifyBundle(this.bundle);
    final lock =
        jsonDecode(file('bundle/speech-lock.json').readAsStringSync()) as _Json;
    final fixture = lock['fixture'] as _Json;
    final report = await runSpeechValidation(
      _Asr(fixture['reference'] as String),
      operatingSystem: 'android',
      backend: 'cpu',
      checkCapabilities: true,
      footprintBytes: () => null,
      onCheckFinished: onCheckFinished,
    );
    const measurement =
        '/proc/self/status RssAnon + RssShmem + VmSwap (malloc_trim unavailable: freed memory the allocator keeps is counted)';
    for (final row in (report['checks'] as List).cast<Map>()) {
      if (row.containsKey('measurement')) row['measurement'] = measurement;
    }
    final bounds = report['bounds'] as Map;
    for (final key in ['peak_footprint_bytes', 'leak_slope']) {
      bounds[key]['measurement'] = measurement;
    }
    return {
      ...report,
      'pack': 'litert-asr',
      'backend': 'cpu',
      'sample_rate_hz': 16000,
      'pcm_push_samples': 1600,
      'os': 'android',
      'environment': {
        for (final key in [
          'profile',
          'source_commit',
          'source_dirty',
          'hook_sha256',
          'native_tag',
          'litert_tag',
          'bridge_tag',
        ])
          key: bundle[key],
        'platform': 'android',
        'os': 'android',
      },
      'model_lock': lock,
      'model_lock_hash': jsonHash(lock),
      'preparation': {
        for (final artifact in speechArtifactLocks(lock, pack: 'litert-asr'))
          artifact.role: {
            'verified': true,
            for (final key in ['bytes', 'sha256', 'filename'])
              key: artifact.lock[key],
            'source': 'android_staged',
            'download_ms': 0,
          },
      },
      'fixture_verification': {
        for (final key in ['filename', 'bytes', 'sha256']) key: fixture[key],
        'verified': true,
      },
    };
  }
}

void main() {
  late _Harness h;
  setUp(() {
    h = _Harness();
    addTearDown(() => h.root.deleteSync(recursive: true));
  });

  test(
    'mobile speech profiles reject Vulkan TTS, wrong backends and desktop targets',
    () {
      Map<String, Object?> profile(String pack, String backend) => {
        'schema_version': 1,
        'id': 'speech-$pack-$backend',
        'runtime': 'speech',
        'pack': pack,
        'backend': backend,
      };
      expect(
        () => requireSpeechProfile(profile('litert-asr', 'cpu'), 'ios'),
        returnsNormally,
      );
      expect(
        () => requireSpeechProfile(profile('tts', 'vulkan'), 'android'),
        throwsA(
          isA<UnsupportedError>().having(
            (e) => e.message,
            'message',
            contains('#322'),
          ),
        ),
      );
      for (final (pack, backend, target) in [
        ('stt', 'metal', 'android'),
        ('tts', 'cpu', 'ios'),
        ('litert-asr', 'metal', 'ios'),
        ('stt', 'cpu', 'desktop'),
        ('stt', 'cpu', 'web'),
        ('stt', 'metal', 'ios-inputs'),
      ]) {
        expect(
          () => requireSpeechProfile(profile(pack, backend), target),
          throwsUnsupportedError,
        );
      }
      expect(
        () => requireSpeechProfile({
          ...profile('stt', 'cpu'),
          'id': _profileId,
        }, 'android'),
        throwsFormatException,
      );
    },
  );

  test('Android stages both speech payloads and seals their lock', () async {
    await h.build('android');
    final manifest = await verifyBundle(h.bundle);
    expect(manifest['test_target'], speechValidationTestTarget);
    expect(manifest['speech_lock_sha256'], h.hash('bundle/speech-lock.json'));
    expect(manifest['android_staged_model'], isTrue);
    expect(h.file('bundle/staged-model.tflite').readAsBytesSync(), _fixture);
    expect(h.file('bundle/staged-tokenizer.json').readAsBytesSync(), _second);
    expect(h.file('bundle/qa-app.apk').existsSync(), isFalse);
    expect(
      h.file('bundle/app.apk').readAsStringSync(),
      allOf(
        contains(speechValidationTestTarget),
        contains('--dart-define=VALIDATION_ANDROID_STAGED_MODEL=true'),
        contains(
          '--dart-define=VALIDATION_SPEECH_LOCK_SHA256=${manifest['speech_lock_sha256']}',
        ),
      ),
    );
  });

  test('publishes each check before advancing the speech runner', () async {
    await h.build('android');
    final loadRecorded = Completer<void>();
    final continueRun = Completer<void>();
    final rows = <(String, String)>[];
    final result = h.asrReport(
      onCheckFinished: (id, status) async {
        rows.add((id, status));
        if (id == 'load') {
          loadRecorded.complete();
          await continueRun.future;
        }
      },
    );
    await Future.any([loadRecorded.future, result]);
    try {
      expect(rows, [('load', 'PASS')]);
    } finally {
      continueRun.complete();
    }
    final report = await result;
    expect(rows, [
      for (final row in (report['checks'] as List).cast<Map>())
        (row['id'], row['status']),
    ]);
  });

  test(
    'the mobile speech entry point awaits the progress writer per check',
    () {
      // The app entry point requires Android or iOS, even with fake artifacts.
      final source = File('example/chat_app/lib/validation/speech_host.dart');
      final unit = parseString(content: source.readAsStringSync()).unit;
      final entryPoint = unit.declarations
          .whereType<FunctionDeclaration>()
          .singleWhere(
            (function) => function.name.lexeme == 'runMobileSpeechValidation',
          );
      final visitor = _SpeechPackCalls();
      entryPoint.accept(visitor);
      final callback = visitor.calls.single.argumentList.arguments
          .singleWhere(
            (argument) => argument.beginToken.lexeme == 'onCheckFinished',
          )
          .childEntities
          .whereType<FunctionExpression>()
          .single;
      final body = callback.body as BlockFunctionBody;
      final awaitedCalls = body.block.statements
          .whereType<ExpressionStatement>()
          .map((statement) => statement.expression)
          .whereType<AwaitExpression>()
          .map((awaited) => awaited.expression)
          .whereType<MethodInvocation>();
      expect(
        awaitedCalls
            .where(
              (call) => call.methodName.name == 'recordMobileSpeechProgress',
            )
            .map(
              (call) => call.argumentList.arguments
                  .map((argument) => argument.toSource())
                  .toList(),
            ),
        [
          ['output', 'id', 'status'],
        ],
      );
    },
  );

  test(
    'each speech row leaves time for the app to write its failure',
    () async {
      await h.build('android');
      final plan = h.plan();
      for (final (target, profile, minutes) in [
        ('android', _profileId, 10),
        ('ios', _profileId, 10),
        ('android', 'speech-stt-cpu', 25),
        ('android', 'speech-tts-cpu', 30),
        ('ios', 'speech-stt-metal', 20),
        ('ios', 'speech-tts-metal', 25),
      ]) {
        RemotePlan withTimeout(int timeout) => RemotePlan(
          {
            ...plan.json,
            'target': 'ddp-$target',
            'profile': profile,
            'settings': {...plan.settings, 'test_timeout_minutes': timeout},
          }..remove('android_staged_model'),
        );
        expect(() => withTimeout(minutes - 1), throwsFormatException);
        expect(withTimeout(minutes).testTimeoutMinutes, minutes);
        final provider = Duration(minutes: minutes);
        final app = mobileSpeechAppTimeout(target, profile);
        final harness = mobileSpeechHarnessTimeout(target, profile);
        expect(provider - harness, const Duration(minutes: 1));
        expect(harness - app, const Duration(minutes: 1));
      }
    },
  );

  test(
    'a download bundle has no staging marker and needs a DDP speech plan',
    () async {
      await h.build('android', primary: false, secondary: false);
      final manifest = await verifyBundle(h.bundle);
      expect(manifest['test_target'], speechValidationTestTarget);
      expect(manifest.containsKey('android_staged_model'), false);
      expect(
        (manifest['files'] as Map).keys.where(
          (name) => (name as String).startsWith('staged-'),
        ),
        isEmpty,
      );
      final plan = h.plan(staged: false);
      expect(() => requireRemoteBundleTarget(plan, manifest), returnsNormally);
      expect(
        () => requireRemoteBundleTarget(h.plan(), manifest),
        throwsStateError,
      );
      expect(
        () => RemotePlan({...plan.json, 'target': 'firebase-android'}),
        throwsFormatException,
      );
      expect(
        () => RemotePlan({...plan.json}..remove('speech_validation')),
        throwsFormatException,
      );
      h.raw.writeAsStringSync(jsonEncode(await h.asrReport()));
      expect(await assessCollectedRun(h.root.path, plan, h.run), isFalse);
      expect(
        h.verdict['problems'],
        contains(contains('reports a staged source')),
      );
    },
  );

  test(
    'iOS keeps both payloads outside tests.zip and forwards the allocator setting',
    () async {
      await h.build('ios');
      final manifest = await verifyBundle(h.bundle);
      expect(manifest['ios_staged_model'], true);
      final config = h.commands.singleWhere(
        (args) => args.contains('--config-only'),
      );
      expect(
        config,
        contains('--dart-define=VALIDATION_IOS_STAGED_MODEL=true'),
      );
      expect(
        config,
        contains(
          '--dart-define=VALIDATION_SPEECH_LOCK_SHA256=${h.hash('bundle/speech-lock.json')}',
        ),
      );
      expect(h.file('bundle/staged-model.tflite').readAsBytesSync(), _fixture);
      expect(h.file('bundle/staged-tokenizer.json').readAsBytesSync(), _second);
      final archive = h.file('bundle/tests.zip').readAsStringSync();
      expect(
        archive,
        allOf(
          contains('MallocLargeCache'),
          contains('<string>0</string>'),
          contains('EXISTING'),
        ),
      );
    },
    skip: !Platform.isMacOS,
  );

  test(
    'rejects speech bundles with the wrong target, an interactive APK or a false staging marker',
    () async {
      await h.build('android');
      final manifest = await verifyBundle(h.bundle);
      final profile =
          jsonDecode(h.file('bundle/profile.json').readAsStringSync()) as Map;
      final files = manifest['files'] as Map;
      expect(
        () => requireSpeechBundle(
          h.bundle,
          {...manifest, 'test_target': 'integration_test/validation_test.dart'},
          files,
          profile,
        ),
        throwsStateError,
      );
      expect(
        () => requireSpeechBundle(h.bundle, manifest, {
          ...files,
          'qa-app.apk': null,
        }, profile),
        throwsStateError,
      );
      expect(
        () => requireSpeechBundle(
          h.bundle,
          {...manifest, 'android_staged_model': false},
          files,
          profile,
        ),
        throwsStateError,
      );
      expect(
        () => requireRemoteBundleTarget(
          h.plan(),
          {...manifest}..remove('speech_lock_sha256'),
        ),
        throwsStateError,
      );
    },
  );

  test(
    'rejects either missing staged input before starting the build',
    () async {
      await expectLater(
        h.build('android', secondary: false),
        throwsFormatException,
      );
      await expectLater(
        h.build('android', primary: false),
        throwsFormatException,
      );
      expect(h.commands, isEmpty);
    },
  );

  test(
    'rejects altered secondary even when re-sealing the inventory',
    () async {
      await h.build('android');
      final manifest = await verifyBundle(h.bundle);
      h.file('bundle/staged-tokenizer.json').writeAsBytesSync([4, 5, 6, 0]);
      await expectLater(verifyBundle(h.bundle), throwsFormatException);
      await expectLater(
        writeBundleManifest(h.bundle, manifest..remove('files')),
        throwsStateError,
      );
    },
  );

  test(
    'rejects swapped sidecars, wrong-sized input and altered lock',
    () async {
      h.file('inputs/tokenizer').writeAsBytesSync(_fixture);
      await expectLater(h.build('android'), throwsStateError);
      h.file('inputs/tokenizer').writeAsBytesSync(_second);
      await h.build('android');
      final manifest = await verifyBundle(h.bundle);
      manifest.remove('files');
      final lock = h.file('bundle/speech-lock.json');
      final original = lock.readAsStringSync();
      lock.writeAsStringSync('$original\n');
      await expectLater(
        writeBundleManifest(h.bundle, manifest),
        throwsStateError,
      );
      lock.writeAsStringSync(original);
      h
          .file('bundle/staged-tokenizer.json')
          .renameSync(h.file('bundle/staged-projector.gguf').path);
      await expectLater(
        writeBundleManifest(h.bundle, manifest),
        throwsStateError,
      );
    },
  );

  for (final target in ['android', 'ios']) {
    test('DDP pushes both $target sidecars and pulls the existing path', () async {
      await h.build(target);
      final plan = h.plan(target: target);
      final commands = <List<String>>[];
      final provider = DdpProvider(
        execute: (binary, args, {directory, timeout, environment}) async {
          commands.add(args);
          const label = 'llamadart-validation';
          const id = 'session-123';
          return switch (args.take(3).join(' ')) {
            'storage buckets describe' => CommandResult(
              0,
              jsonEncode({
                'name': plan.ddpBucket,
                'labels': {label: plan.runId},
              }),
              '',
            ),
            'alpha device-run sessions' when args[3] == 'submit' =>
              const CommandResult(0, '', 'Creating session [$id]'),
            'alpha device-run sessions' => CommandResult(
              0,
              jsonEncode({
                'name':
                    'projects/${plan.project}/locations/global/sessions/$id',
                'sessionConfig': {
                  'jobConfigs': [
                    {
                      'labels': {label: plan.runId},
                      'allocationConfig': {
                        'deviceConfigs': [
                          {
                            'requirement': {
                              'deviceId': plan.settings['device'],
                            },
                          },
                        ],
                      },
                    },
                  ],
                  'outputDirectoryConfig': {
                    'gcsOutputDirectory': {
                      'path': 'gs://${plan.ddpBucket}/automation/sessions',
                    },
                  },
                },
              }),
              '',
            ),
            _ => const CommandResult(0, '', ''),
          };
        },
      );
      await provider.start(plan, (_) {});
      final upload = commands.singleWhere((call) => call[1] == 'cp');
      final submit = commands.singleWhere((call) => call.contains('submit'));
      final lock =
          jsonDecode(h.file('bundle/speech-lock.json').readAsStringSync())
              as Map;
      final model = lock['model'] as Map;
      final tokenizer = lock['tokenizer'] as Map;
      expect(
        upload,
        containsAll([
          p.normalize(h.file('bundle/staged-model.tflite').path),
          p.normalize(h.file('bundle/staged-tokenizer.json').path),
        ]),
      );
      final pushes = submit
          .singleWhere((arg) => arg.startsWith('--other-files-to-push='))
          .substring('--other-files-to-push='.length)
          .split(',');
      final input = 'gs://${plan.ddpBucket}/inputs/';
      if (target == 'ios') {
        expect(pushes, [
          '${input}staged-model.tflite=${iosStagedModelDevicePath(model)}',
          '${input}staged-tokenizer.json=${iosStagedModelDevicePath(tokenizer)}',
        ]);
        expect(
          submit,
          contains('--paths-to-pull=$iosValidationRunsDevicePath'),
        );
      } else {
        expect(pushes, [
          '${input}staged-model.tflite=/data/local/tmp/llamadart-validation-model.tflite',
          '${input}staged-tokenizer.json=/data/local/tmp/llamadart-validation-secondary.json',
        ]);
        expect(
          submit,
          contains(
            '--additional-test-options=validationStageModelName=${model['filename']},'
            'validationStageModelSha256=${model['sha256']},validationStageModelBytes=3,'
            'validationStageSecondaryName=${tokenizer['filename']},'
            'validationStageSecondarySha256=${tokenizer['sha256']},validationStageSecondaryBytes=4',
          ),
        );
        expect(
          submit,
          contains(
            '--paths-to-pull=/sdcard/Android/data/com.example.llamadart_chat_example/files/validation',
          ),
        );
      }
    }, skip: target == 'ios' && !Platform.isMacOS);
  }

  test(
    'binds speech reports to the plan and replays offline without qualification',
    () async {
      await h.build('android');
      final plan = h.plan();
      final report = jsonEncode(await h.asrReport());
      h.raw.writeAsStringSync(report);
      expect(
        await assessCollectedRun(h.root.path, plan, h.run),
        isTrue,
        reason: 'Valid ASR must pass offline grading',
      );
      expect(h.verdict, containsPair('qualified', false));
      expect(h.verdict, containsPair('speech_functional_passed', true));
      expect((h.verdict['skipped_memory_checks'] as List).cast<Map>(), [
        {
          'id': 'peak_memory_bound',
          'reason': 'Memory footprint was not measurable',
        },
        {
          'id': 'leak_slope_bound',
          'reason': 'Memory footprint was not measurable',
        },
      ]);
      expect(
        h.file('qa-test/report/speech-results.json').readAsStringSync(),
        report,
      );
      h
          .file('qa-test/orchestration.json')
          .writeAsStringSync(
            jsonEncode({
              'plan': plan.json,
              'remote': {'state': 'DONE', 'result': 'PASSED'},
              'collection': 'COMPLETE',
              'cleanup': 'VERIFIED',
            }),
          );
      final controller = RemoteController(
        h.root,
        _CompletedDdp(),
        assess: (plan, output) => assessCollectedRun(h.root.path, plan, output),
      );
      final state = await controller.recover(plan.runId, 'status');
      expect(state, containsPair('qualified', false));
      expect(state, containsPair('speech_functional_passed', true));
      final summary = jsonDecode(
        h.file('qa-test/remote-summary.json').readAsStringSync(),
      );
      expect(summary, containsPair('qualified', false));
      expect(summary, containsPair('speech_functional_passed', true));
      const package = 'packages/llamadart_validation';
      Directory(p.join(h.root.path, package, 'lib')).createSync();
      h
          .file('$package/.dart_tool/package_config.json')
          .writeAsStringSync(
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
      Future<_Json> replaySavedRun(String output) => reassessSavedRun(
        h.root.path,
        h.run,
        Directory(p.join(h.root.path, output)),
        execute: (a, b, {directory, timeout, environment}) =>
            throw StateError('Offline reassessment attempted to run a command'),
      );
      final replay = await replaySavedRun('reassessment');
      expect(replay, containsPair('qualified', false));
      expect(replay, containsPair('speech_functional_passed', true));
      final journal = h.file('qa-test/orchestration.json');
      final savedState = jsonDecode(journal.readAsStringSync()) as Map;
      journal.writeAsStringSync(
        jsonEncode({...savedState, 'cleanup': 'UNKNOWN'}),
      );
      expect(
        await controller.recover(plan.runId, 'status'),
        containsPair('speech_functional_passed', false),
      );
      final incomplete = await replaySavedRun('incomplete');
      expect(incomplete, containsPair('assertions_passed', true));
      expect(incomplete, containsPair('speech_functional_passed', false));
      final otherSpeechPlan = RemotePlan({
        ...plan.json,
        'profile': 'speech-stt-cpu',
        'settings': {...plan.settings, 'test_timeout_minutes': 25},
      });
      expect(
        await assessCollectedRun(h.root.path, otherSpeechPlan, h.run),
        isFalse,
      );
      expect(
        h.file('qa-test/report/speech-results.json').existsSync(),
        isFalse,
      );

      for (final (path, value) in [
        (['environment', 'source_commit'], 'b' * 40),
        (['environment', 'source_dirty'], true),
        (['environment', 'platform'], 'ios'),
        (['environment', 'profile'], 'speech-stt-cpu'),
        (['preparation', 'tokenizer', 'source'], null),
        (['backend'], 'metal'),
      ]) {
        final changed = jsonDecode(report) as Map;
        final parent = path
            .take(path.length - 1)
            .fold<Map>(changed, (node, key) => node[key] as Map);
        parent[path.last] = value;
        h.raw.writeAsStringSync(jsonEncode(changed));
        expect(
          await assessCollectedRun(h.root.path, plan, h.run),
          isFalse,
          reason: path.join('.'),
        );
      }
      h.raw.writeAsStringSync(report);
      final wrongHash = RemotePlan({...plan.json, 'bundle_sha256': '0' * 64});
      expect(await assessCollectedRun(h.root.path, wrongHash, h.run), isFalse);
      final duplicate = h.raw.copySync(
        h.file('qa-test/remote-results/duplicate/speech-results.json').path,
      );
      expect(await assessCollectedRun(h.root.path, plan, h.run), isFalse);
      duplicate.deleteSync();
      h
          .file('bundle/profile.json')
          .writeAsStringSync('\n', mode: FileMode.append);
      expect(await assessCollectedRun(h.root.path, plan, h.run), isFalse);
    },
  );

  test(
    'progress alone is incomplete and an oversized raw report cannot replace stale evidence',
    () async {
      await h.build('android');
      final bundle = await verifyBundle(h.bundle);
      final speech = requireSpeechBundle(
        h.bundle,
        bundle,
        bundle['files'] as Map,
        jsonDecode(h.file('bundle/profile.json').readAsStringSync()) as Map,
      );
      final report = jsonEncode(await h.asrReport());
      h
          .file('qa-test/remote-results/artifacts/$mobileSpeechProgressFile')
          .writeAsStringSync('{"id":"load","status":"PASS"}\n');
      final retained = h.file('qa-test/report/speech-results.json')
        ..writeAsStringSync(report);
      bool grade() => gradeCollectedSpeechRun(
        h.run,
        p.join(h.root.path, 'packages/llamadart_validation'),
        speech.profile,
        speech.lock,
        bundle,
        stagedSource: 'android_staged',
      );
      expect(grade(), isFalse);
      expect(h.verdict, containsPair('assessment', 'INCOMPLETE'));
      expect(h.verdict, containsPair('speech_functional_passed', false));
      expect(retained.existsSync(), isFalse);
      h.raw.writeAsStringSync(report.padRight(2 * 1024 * 1024 + 1));
      expect(grade(), isFalse);
      expect(
        h.verdict['problems'],
        contains(contains('collection size limit')),
      );
      expect(retained.existsSync(), isFalse);
      h.raw.writeAsStringSync(report);
      expect(grade(), isTrue);
      expect(h.verdict.containsKey('assessment'), false);
    },
  );

  test(
    'missing and truncated reports enter speech grading and fail closed',
    () async {
      await h.build('android');
      Directory(
        p.join(h.run.path, 'remote-results'),
      ).createSync(recursive: true);
      expect(await assessCollectedRun(h.root.path, h.plan(), h.run), isFalse);
      var verdict =
          jsonDecode(
                h.file('qa-test/report/speech-verdict.json').readAsStringSync(),
              )
              as Map;
      expect(verdict['qualified'], false);
      expect(verdict['problems'], contains(contains('unique')));
      h
          .file('qa-test/remote-results/artifacts/speech-results.json')
          .writeAsStringSync('{');
      expect(await assessCollectedRun(h.root.path, h.plan(), h.run), isFalse);
      verdict =
          jsonDecode(
                h.file('qa-test/report/speech-verdict.json').readAsStringSync(),
              )
              as Map;
      expect(verdict['qualified'], false);
      expect(verdict['problems'], contains(contains('Malformed')));
    },
  );
}
