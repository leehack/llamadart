@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../tool/testing/validation/bundle.dart';
import '../../../tool/testing/validation/process.dart';
import '../../../tool/testing/validation/remote.dart';

const _modelBytes = [1, 3, 5, 7];
final _digest = sha256.convert(_modelBytes).toString();

class _Harness {
  _Harness(this.profile) {
    root = Directory.systemTemp.createTempSync('android-staged-model-test-');
    for (final path in [
      '.flutter-version',
      'hook/build.dart',
      'lib/src/hook/native_release_pins.dart',
      'scripts/fetch_webgpu_bridge_assets.sh',
    ]) {
      File(path).copySync(fixture(path).path);
    }
    final profilePath =
        'packages/llamadart_validation/assets/profiles/$profile.json';
    final data = jsonDecode(File(profilePath).readAsStringSync()) as Map;
    (data['model'] as Map<String, dynamic>).addAll({
      'sha256': _digest,
      'bytes': _modelBytes.length,
    });
    fixture(profilePath).writeAsStringSync(jsonEncode(data));
    fixture('packages/llamadart_validation/pubspec.lock').createSync();
    fixture('example/chat_app/pubspec.lock').createSync();
    fixture('jdk/bin/${Platform.isWindows ? 'java.exe' : 'java'}').createSync();
    model = fixture('private source, never persisted/original.model')
      ..writeAsBytesSync(_modelBytes);
    bundle = Directory(p.join(root.path, 'bundle'));
  }

  final String profile;
  late final Directory root;
  late final File model;
  late final Directory bundle;
  final commands = <List<String>>[];

  File fixture(String path) {
    final file = File(p.join(root.path, path));
    file.parent.createSync(recursive: true);
    return file;
  }

  Future<Directory> build({bool stage = true}) => buildValidationBundle(
    root.path,
    'android',
    bundle.path,
    profile: profile,
    model: stage ? model.path : null,
    execute: (binary, args, {directory, timeout, environment}) async {
      commands.add(args);
      if (binary == 'git') {
        return CommandResult(0, args.first == 'rev-parse' ? 'a' * 40 : '', '');
      }
      switch (args.first) {
        case '--version':
          return CommandResult(
            0,
            jsonEncode({
              'frameworkVersion': fixture(
                '.flutter-version',
              ).readAsStringSync().trim(),
              'dartSdkVersion': Platform.version,
            }),
            '',
          );
        case 'config':
          return CommandResult(
            0,
            jsonEncode({'jdk-dir': p.join(root.path, 'jdk')}),
            '',
          );
        case 'pub':
          return const CommandResult(0, '', '');
        case 'build':
          fixture(
            'example/chat_app/build/app/outputs/flutter-apk/app-debug.apk',
          ).writeAsStringSync(args.join('\n'));
          return const CommandResult(0, '', '');
        case 'app:assembleAndroidTest':
          fixture(
            'example/chat_app/build/app/outputs/apk/androidTest/debug/app-debug-androidTest.apk',
          ).writeAsStringSync(args.join('\n'));
          return const CommandResult(0, '', '');
      }
      throw StateError('Unexpected build command');
    },
  );

  Map<String, dynamic> planJson({
    String target = 'firebase-android',
    Map<String, dynamic>? settings,
  }) => {
    'schema_version': 1,
    'run_id': 'qa-stage-model',
    'target': target,
    'profile': profile,
    'project': 'test-project',
    'account': 'tester@example.com',
    'bundle': bundle.path,
    'android_staged_model': true,
    'bundle_sha256': sha256
        .convert(
          File(p.join(bundle.path, 'bundle-manifest.json')).readAsBytesSync(),
        )
        .toString(),
    'settings': settings ?? {'device_model': 'caiman', 'device_version': '35'},
  };

  void dispose() => root.deleteSync(recursive: true);
}

void main() {
  const variants = [
    ('gemma4-litert-gpu', 'gemma-4-E2B-it.litertlm', 'staged-model.litertlm'),
    ('gemma4-gguf-cpu', 'gemma-4-E2B-it-Q4_K_S.gguf', 'staged-model.gguf'),
    ('gemma4-gguf-vulkan', 'gemma-4-E2B-it-Q4_K_S.gguf', 'staged-model.gguf'),
  ];
  for (final (profile, filename, payload) in variants) {
    group(profile, () {
      late _Harness h;
      setUp(() {
        h = _Harness(profile);
        addTearDown(h.dispose);
      });

      test('build seals and submits the exact locked private payload', () async {
        await h.build();
        final manifest = await verifyBundle(h.bundle);
        expect(
          File(p.join(h.bundle.path, payload)).readAsBytesSync(),
          _modelBytes,
        );
        final files = manifest['files'] as Map;
        expect(files[payload], {
          'sha256': _digest,
          'bytes': _modelBytes.length,
        });
        expect(
          files.keys.where(
            (name) => (name as String).startsWith('staged-model.'),
          ),
          [payload],
        );
        expect(manifest['android_staged_model'], true);
        expect(jsonEncode(manifest), isNot(contains(h.model.path)));
        const define = 'VALIDATION_ANDROID_STAGED_MODEL=true';
        expect(
          File(p.join(h.bundle.path, 'qa-app.apk')).readAsStringSync(),
          isNot(contains(define)),
        );
        expect(
          File(p.join(h.bundle.path, 'app.apk')).readAsStringSync(),
          contains('--dart-define=$define'),
        );
        expect(
          File(p.join(h.bundle.path, 'test.apk')).readAsStringSync(),
          contains(base64Encode(utf8.encode(define))),
        );

        final plan = RemotePlan(h.planJson());
        final submitted = <List<String>>[];
        final provider = GcloudProvider(
          execute: (binary, args, {directory, timeout, environment}) async {
            if (args.first == 'auth') {
              return const CommandResult(0, 'mock-token', '');
            }
            expect(directory, h.bundle.path);
            submitted.add(args);
            return const CommandResult(
              0,
              '',
              'Test [matrix-one] has been created in the Google Cloud.\n',
            );
          },
          createHttpClient: () => throw StateError('mock matrix lookup'),
        );
        await expectLater(provider.start(plan, (_) {}), throwsStateError);
        final extension = payload.split('.').last;
        expect(
          submitted.single,
          containsAll([
            '--test-targets=class com.example.llamadart_chat_example.MainActivityTest',
            '--other-files=/data/local/tmp/llamadart-validation-model.$extension=$payload',
            '--environment-variables=validationStageModelName=$filename,validationStageModelSha256=$_digest,validationStageModelBytes=${_modelBytes.length}',
          ]),
        );

        File(p.join(h.bundle.path, payload)).writeAsBytesSync([0, 3, 5, 7]);
        await expectLater(verifyBundle(h.bundle), throwsA(anything));
        await expectLater(
          writeBundleManifest(h.bundle, manifest),
          throwsStateError,
        );
        final forgedFile = files[payload] as Map;
        forgedFile['sha256'] = sha256.convert([0, 3, 5, 7]).toString();
        File(
          p.join(h.bundle.path, 'bundle-manifest.json'),
        ).writeAsStringSync(jsonEncode(manifest));
        await expectLater(verifyBundle(h.bundle), throwsStateError);
        expect(
          () => requireRemoteBundleTarget(
            RemotePlan(h.planJson()..remove('android_staged_model')),
            manifest,
          ),
          throwsStateError,
        );
      });

      for (final (name, bytes) in [
        ('a same-size file that differs by one byte', [0, 3, 5, 7]),
        ('a file of the wrong size', [1, 3, 5]),
      ]) {
        test('build rejects $name before building an APK', () async {
          h.model.writeAsBytesSync(bytes);
          await expectLater(h.build(), throwsStateError);
          expect(h.commands.where((args) => args.first == 'build'), isEmpty);
          expect(h.bundle.existsSync(), isFalse);
        });
      }

      test('a payload under the other extension is refused', () async {
        await h.build();
        final manifest = await verifyBundle(h.bundle);
        final other = payload == 'staged-model.gguf'
            ? 'staged-model.litertlm'
            : 'staged-model.gguf';
        File(
          p.join(h.bundle.path, payload),
        ).renameSync(p.join(h.bundle.path, other));
        final files = manifest['files'] as Map;
        files[other] = files.remove(payload);
        await expectLater(
          writeBundleManifest(h.bundle, manifest),
          throwsStateError,
        );
      });

      test(
        'download bundle carries no staging payload or instrumentation opt-in',
        () async {
          await h.build(stage: false);
          final manifest = await verifyBundle(h.bundle);
          expect(
            (manifest['files'] as Map).keys,
            isNot(contains(startsWith('staged-model.'))),
          );
          expect(
            File(p.join(h.bundle.path, 'app.apk')).readAsStringSync(),
            isNot(contains('VALIDATION_ANDROID_STAGED_MODEL')),
          );
        },
      );
    });
  }

  group('staging scope', () {
    for (final id in [
      'tiny-gguf-cpu',
      'gemma4-gguf-metal',
      'multimodal-chat-gemma4-cpu',
      'embedding-gguf-cpu',
      'decision-gguf-cpu',
    ]) {
      test('$id is refused before building an APK', () async {
        final h = _Harness(id);
        addTearDown(h.dispose);
        await expectLater(h.build(), throwsStateError);
        expect(h.commands.where((args) => args.first == 'build'), isEmpty);
        expect(h.bundle.existsSync(), isFalse);
      });
    }
  });
}
