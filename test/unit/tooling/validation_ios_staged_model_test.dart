@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import '../../../tool/testing/validation/bundle.dart';
import '../../../tool/testing/validation/process.dart';

const _bytes = [1, 3, 5, 7];
final _digest = sha256.convert(_bytes).toString();

class _Harness {
  _Harness(this.profile) {
    for (final path in [
      '.flutter-version',
      'hook/build.dart',
      'lib/src/hook/native_release_pins.dart',
      'scripts/fetch_webgpu_bridge_assets.sh',
      'example/chat_app/ios/Runner.xcodeproj/project.pbxproj',
    ]) {
      File(path).copySync(file(path).path);
    }
    final profilePath =
        'packages/llamadart_validation/assets/profiles/$profile.json';
    final data = jsonDecode(File(profilePath).readAsStringSync()) as Map;
    model = (data['model'] as Map)
      ..['sha256'] = _digest
      ..['bytes'] = _bytes.length;
    file(profilePath).writeAsStringSync(jsonEncode(data));
    file('bundle/profile.json').writeAsStringSync(jsonEncode(data));
    file('packages/llamadart_validation/pubspec.lock').createSync();
    file('example/chat_app/pubspec.lock').createSync();
    input = file('private source/original.model')..writeAsBytesSync(_bytes);
  }

  final String profile;
  final root = Directory.systemTemp.createTempSync('ios-staged-model-test-');
  late final Map<dynamic, dynamic> model;
  late final File input;
  final commands = <List<String>>[];
  Directory get bundle => Directory(p.join(root.path, 'bundle'));
  Directory get buildOutput => Directory(p.join(root.path, 'build-output'));
  Map<String, dynamic> get identity => {
    'target': 'ios',
    'profile': profile,
    'ios_staged_model': true,
  };

  File file(String path) {
    final result = File(p.join(root.path, path));
    result.parent.createSync(recursive: true);
    return result;
  }

  Future<Directory> build({bool stage = true, String target = 'ios'}) =>
      buildValidationBundle(
        root.path,
        target,
        buildOutput.path,
        profile: profile,
        model: stage ? input.path : null,
        execute: (binary, args, {directory, timeout, environment}) async {
          commands.add([binary, ...args]);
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
                'frameworkVersion': file(
                  '.flutter-version',
                ).readAsStringSync().trim(),
                'dartSdkVersion': Platform.version,
              }),
              '',
            );
          }
          if (binary == 'flutter') return const CommandResult(0, '', '');
          if (binary == 'xcodebuild') {
            final derivedData = args[args.indexOf('-derivedDataPath') + 1];
            File(p.join(derivedData, 'Build', 'Products', 'Runner.xctestrun'))
              ..parent.createSync(recursive: true)
              ..writeAsStringSync('test target');
            return const CommandResult(0, '', '');
          }
          if (binary == 'zip') {
            final entries = Directory(directory!)
                .listSync(recursive: true)
                .whereType<File>()
                .map((file) => p.relative(file.path, from: directory));
            File(args[1]).writeAsStringSync(entries.join('\n'));
            return const CommandResult(0, '', '');
          }
          throw StateError('Unexpected build command: $binary');
        },
      );
}

void main() {
  const variants = [
    ('chat-gguf-cpu', 'Qwen3.5-0.8B-Q4_0.gguf', 'staged-model.gguf'),
    ('gemma4-gguf-metal', 'gemma-4-E2B-it-Q4_K_S.gguf', 'staged-model.gguf'),
    (
      'qwen35-litert-gpu',
      'Qwen3.5-0.8B_int8.litertlm',
      'staged-model.litertlm',
    ),
  ];
  for (final (profile, filename, payload) in variants) {
    group(profile, () {
      late _Harness h;
      setUp(() {
        h = _Harness(profile);
        addTearDown(() => h.root.deleteSync(recursive: true));
      });

      test(
        'verifies a sealed iOS sidecar and rejects an altered inventory',
        () async {
          h.file('bundle/tests.zip').writeAsStringSync('XCTest');
          final model = h.file('bundle/$payload')..writeAsBytesSync(_bytes);
          await writeBundleManifest(h.bundle, h.identity);
          final manifest = await verifyBundle(h.bundle);
          expect(manifest['ios_staged_model'], true);
          final files = manifest['files'] as Map;
          expect(files[payload], {'bytes': _bytes.length, 'sha256': _digest});

          const tampered = [0, 3, 5, 7];
          model.writeAsBytesSync(tampered);
          await expectLater(verifyBundle(h.bundle), throwsFormatException);
          await expectLater(
            writeBundleManifest(h.bundle, manifest),
            throwsStateError,
          );
          (files[payload] as Map)['sha256'] = sha256
              .convert(tampered)
              .toString();
          h
              .file('bundle/bundle-manifest.json')
              .writeAsStringSync(jsonEncode(manifest));
          await expectLater(verifyBundle(h.bundle), throwsStateError);
        },
      );

      test(
        'rejects missing, conflicting, or wrong-platform sidecar flags',
        () async {
          h.file('bundle/tests.zip').writeAsStringSync('XCTest');
          final model = h.file('bundle/$payload')..writeAsBytesSync(_bytes);
          for (final flags in [
            <String, bool>{},
            {'ios_staged_model': false},
            {'android_staged_model': true},
            {'android_staged_model': true, 'ios_staged_model': true},
            {'android_staged_model': false, 'ios_staged_model': true},
          ]) {
            await expectLater(
              writeBundleManifest(h.bundle, {
                'target': 'ios',
                'profile': profile,
                ...flags,
              }),
              throwsStateError,
            );
          }
          await expectLater(
            writeBundleManifest(h.bundle, {...h.identity, 'target': 'android'}),
            throwsStateError,
          );
          final other = payload.endsWith('.gguf')
              ? 'staged-model.litertlm'
              : 'staged-model.gguf';
          model.renameSync(p.join(h.bundle.path, other));
          await expectLater(
            writeBundleManifest(h.bundle, h.identity),
            throwsStateError,
          );
        },
      );

      test(
        'build seals a sidecar outside tests.zip and enables staged preparation',
        () async {
          final output = await h.build();
          final manifest = await verifyBundle(output);
          expect(manifest['ios_staged_model'], true);
          expect(jsonEncode(manifest), isNot(contains(h.input.path)));
          expect(File(p.join(output.path, payload)).readAsBytesSync(), _bytes);
          expect(
            File(p.join(output.path, 'tests.zip')).readAsStringSync(),
            'Runner.xctestrun',
          );
          expect(
            h.commands.singleWhere(
              (command) => command.contains('--config-only'),
            ),
            contains('--dart-define=VALIDATION_IOS_STAGED_MODEL=true'),
          );
        },
        skip: Platform.isMacOS ? false : 'Signing XCTest requires macOS/Xcode',
      );

      test(
        'download build carries no iOS staging flag, payload or define',
        () async {
          final output = await h.build(stage: false);
          final manifest = await verifyBundle(output);
          expect(manifest, isNot(contains('ios_staged_model')));
          expect(
            (manifest['files'] as Map).keys,
            isNot(contains(startsWith('staged-model.'))),
          );
          expect(
            h.commands.expand((command) => command),
            isNot(contains(contains('VALIDATION_IOS_STAGED_MODEL'))),
          );
        },
        skip: Platform.isMacOS ? false : 'Signing XCTest requires macOS/Xcode',
      );

      for (final (description, input) in [
        ('same-size tampered model', [0, 3, 5, 7]),
        ('wrong-size model', [1, 3, 5]),
      ]) {
        test('rejects $description before invoking Flutter or Xcode', () async {
          h.input.writeAsBytesSync(input);
          await expectLater(h.build(), throwsStateError);
          expect(h.commands.where((args) => args.first != 'git'), isEmpty);
          expect(h.buildOutput.existsSync(), isFalse);
        });
      }

      test('uses a staging directory disjoint from journal pulls', () {
        final staged = iosStagedModelDevicePath(h.model);
        expect(
          staged,
          'com.example.llamaDartChatExample:/Documents/llamadart-staged/$_digest/$filename',
        );
        expect(
          staged,
          isNot(
            startsWith(
              'com.example.llamaDartChatExample:/Documents/validation/',
            ),
          ),
        );
        expect(
          iosValidationRunsDevicePath,
          'com.example.llamaDartChatExample:/Documents/validation/runs',
        );
      });
    });
  }

  for (final id in [
    'tiny-gguf-cpu',
    'gemma4-gguf-vulkan',
    'multimodal-chat-gemma4-cpu',
    'qwen3vl-gguf-metal',
    'embedding-gguf-metal',
    'decision-gguf-metal',
    'lora-gguf-cpu',
  ]) {
    test('rejects $id before building XCTest', () async {
      final h = _Harness(id);
      addTearDown(() => h.root.deleteSync(recursive: true));
      await expectLater(
        h.build(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('iOS staged models'),
          ),
        ),
      );
      expect(h.commands, isEmpty);
      expect(h.buildOutput.existsSync(), isFalse);
    });
  }

  test('rejects staging for desktop, web and ios-inputs', () async {
    final h = _Harness('chat-gguf-cpu');
    addTearDown(() => h.root.deleteSync(recursive: true));
    for (final target in ['desktop', 'web', 'ios-inputs']) {
      await expectLater(h.build(target: target), throwsFormatException);
    }
    expect(h.commands, isEmpty);
  });

  test('DDP uses the hosted XCTest application bundle identifier', () {
    final project = File(
      'example/chat_app/ios/Runner.xcodeproj/project.pbxproj',
    );
    expect(
      project.readAsStringSync(),
      contains('PRODUCT_BUNDLE_IDENTIFIER = $iosValidationBundleId;'),
    );
  });
}
