import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart_chat_example/validation/host_native.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final id in ['gemma4-litert-gpu', 'gemma4-gguf-vulkan']) {
    test(
      'the staged host verifies the exact process-private $id file without fallback',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'validation-staged-',
        );
        addTearDown(() => directory.delete(recursive: true));
        const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          pathProvider,
          (call) async => directory.path,
        );
        addTearDown(
          () => messenger.setMockMethodCallHandler(pathProvider, null),
        );

        const bytes = [1, 3, 5, 7];
        final data =
            jsonDecode(
                  await rootBundle.loadString(
                    'packages/llamadart_validation/assets/profiles/$id.json',
                  ),
                )
                as Map<String, dynamic>;
        final lock = data['model'] as Map<String, dynamic>;
        lock['bytes'] = bytes.length;
        lock['sha256'] = sha256.convert(bytes).toString();
        final profile = ValidationProfile.fromJson(data);

        final host = createHost(androidStagedModel: true);
        await host.start('staged-fixture');
        addTearDown(host.finish);
        final cache = Directory(
          p.join(directory.path, 'validation', 'models', profile.modelHash),
        );
        final downloaded = File(p.join(cache.path, profile.filename))
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(bytes);
        final staged = File(
          p.join(cache.path, pid.toString(), profile.filename),
        );

        await expectLater(
          host.prepare(profile),
          throwsA(isA<FileSystemException>()),
        );
        staged
          ..parent.createSync()
          ..writeAsBytesSync([0, 3, 5, 7]);
        await expectLater(host.prepare(profile), throwsFormatException);
        expect(downloaded.readAsBytesSync(), bytes);

        staged.writeAsBytesSync(bytes);
        final model = await host.prepare(profile);
        expect(model.path, staged.path);
        expect(model.evidence, containsPair('source', 'android_staged'));
        expect(model.evidence, containsPair('verified', true));
        expect(model.evidence, containsPair('sha256', profile.modelHash));
        expect(model.evidence, containsPair('download_ms', 0));
      },
    );
  }

  group('iOS model staging', () {
    const bytes = [1, 3, 5, 7];
    late Directory support;
    late Directory documents;

    setUp(() async {
      final root = await Directory.systemTemp.createTemp(
        'validation-ios-staged-',
      );
      addTearDown(() => root.delete(recursive: true));
      support = Directory(p.join(root.path, 'support'))..createSync();
      documents = Directory(p.join(root.path, 'documents'))..createSync();

      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(pathProvider, (call) async {
        return switch (call.method) {
          'getApplicationSupportDirectory' => support.path,
          'getApplicationDocumentsDirectory' => documents.path,
          _ => throw StateError('Unexpected path request: ${call.method}'),
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));
    });

    Future<ValidationProfile> lockedProfile(String id) async {
      final data =
          jsonDecode(
                await rootBundle.loadString(
                  'packages/llamadart_validation/assets/profiles/$id.json',
                ),
              )
              as Map<String, dynamic>;
      (data['model'] as Map)
        ..['bytes'] = bytes.length
        ..['sha256'] = sha256.convert(bytes).toString();
      return ValidationProfile.fromJson(data);
    }

    File stagedFile(ValidationProfile profile) => File(
      p.join(
        documents.path,
        'llamadart-staged',
        profile.modelHash,
        profile.filename,
      ),
    );

    for (final id in [
      'chat-gguf-cpu',
      'gemma4-gguf-metal',
      'qwen35-litert-gpu',
    ]) {
      test('verifies the locked $id beside the journal directory', () async {
        final profile = await lockedProfile(id);
        final host = createHost(iosStagedModel: true);
        await host.start('ios-staged');
        addTearDown(host.finish);
        for (final location in [
          p.join(support.path, 'validation', 'models'),
          p.join(documents.path, 'validation', 'staged'),
        ]) {
          File(p.join(location, profile.modelHash, profile.filename))
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync(bytes);
        }
        await expectLater(
          host.prepare(profile),
          throwsA(isA<FileSystemException>()),
        );

        final staged = stagedFile(profile);
        staged.parent.createSync(recursive: true);
        for (final wrongName in [
          'other-${profile.filename}',
          profile.filename.toUpperCase(),
        ]) {
          final wrongFile = File(p.join(staged.parent.path, wrongName))
            ..writeAsBytesSync(bytes);
          await expectLater(
            host.prepare(profile),
            throwsA(isA<FileSystemException>()),
          );
          wrongFile.deleteSync();
        }
        if (!Platform.isWindows) {
          final link = Link(staged.path)
            ..createSync(
              p.join(
                support.path,
                'validation',
                'models',
                profile.modelHash,
                profile.filename,
              ),
            );
          await expectLater(
            host.prepare(profile),
            throwsA(isA<FileSystemException>()),
          );
          link.deleteSync();
        }

        staged.writeAsBytesSync([0, 3, 5, 7]);
        await expectLater(host.prepare(profile), throwsFormatException);
        staged.writeAsBytesSync(bytes);
        final result = await host.prepare(profile);
        expect(result.path, staged.path);
        expect(result.evidence, containsPair('source', 'ios_staged'));
        expect(result.evidence, containsPair('filename', profile.filename));
        expect(result.evidence, containsPair('sha256', profile.modelHash));
        expect(result.evidence, containsPair('bytes', bytes.length));
        expect(result.evidence, containsPair('verified', true));
        expect(result.evidence, containsPair('download_ms', 0));
      });
    }

    test(
      'starts a journal beside a POSIX read-only staging directory',
      () async {
        final profile = await lockedProfile('chat-gguf-cpu');
        final staged = stagedFile(profile)
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(bytes);
        final dirs = [staged.parent.path, staged.parent.parent.path];

        Future<void> chmod(String mode, List<String> paths) async {
          final result = await Process.run('chmod', [mode, ...paths]);
          expect(result.exitCode, 0, reason: result.stderr.toString());
        }

        addTearDown(() async {
          await chmod('0755', dirs.reversed.toList());
          await chmod('0644', [staged.path]);
        });
        await chmod('0444', [staged.path]);
        await chmod('0555', dirs);
        final host = createHost(iosStagedModel: true);
        await host.start('ios-staged-ro');
        addTearDown(host.finish);
        expect(
          host.outputLocation,
          p.join(documents.path, 'validation', 'runs', 'ios-staged-ro'),
        );
        final result = await host.prepare(profile);
        expect(result.path, staged.path);
        expect(result.evidence, containsPair('source', 'ios_staged'));
      },
      skip: Platform.isWindows ? 'Requires POSIX permissions' : false,
    );

    test('refuses to enable Android and iOS staging together', () {
      expect(
        () => createHost(androidStagedModel: true, iosStagedModel: true),
        throwsStateError,
      );
    });
  });
}
