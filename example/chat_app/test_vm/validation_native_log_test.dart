import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llamadart_chat_example/validation/host_native.dart';
import 'package:llamadart_validation/io.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:path/path.dart' as p;

const _fixtures = '../../packages/llamadart_validation/test/fixtures';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<Directory> stage() async {
    final directory = await Directory.systemTemp.createTemp('validation-log-');
    addTearDown(() => directory.delete(recursive: true));
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      pathProvider,
      (call) async => directory.path,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));
    return directory;
  }

  ValidationProfile stageModel(Directory directory, Map<String, dynamic> data) {
    const bytes = [1, 3, 5, 7];
    final lock = data['model'] as Map<String, dynamic>;
    lock['bytes'] = bytes.length;
    lock['sha256'] = sha256.convert(bytes).toString();
    final profile = ValidationProfile.fromJson(data);
    File(
        p.join(
          directory.path,
          'validation',
          'models',
          profile.modelHash,
          pid.toString(),
          profile.filename,
        ),
      )
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    return profile;
  }

  Future<File> run(
    String profileId,
    String runId, {
    String nativeLine = 'load_tensors: offloaded 7/7 layers to GPU',
  }) async {
    final directory = await stage();
    final profile = stageModel(
      directory,
      jsonDecode(
            await rootBundle.loadString(
              'packages/llamadart_validation/assets/profiles/$profileId.json',
            ),
          )
          as Map<String, dynamic>,
    );
    final host = createHost(
      androidStagedModel: true,
      captureNativeStderr: true,
    );
    await host.start(runId);
    var finished = false;
    addTearDown(() async {
      if (!finished) await host.finish();
    });
    await host.prepare(profile);
    stderr.writeln(nativeLine);
    await stderr.flush();
    try {
      await host.finish();
    } finally {
      finished = true;
    }
    stderr.writeln('after the run');
    await stderr.flush();
    return File(
      p.join(directory.path, 'validation', 'runs', runId, 'stderr.log'),
    );
  }

  for (final (backend, runId) in [
    ('vulkan', 'native-log-vulkan'),
    ('metal', 'native-log-metal'),
  ]) {
    test(
      'a GGUF ${backend[0].toUpperCase()}${backend.substring(1)} run keeps its native stderr beside the journal',
      () async {
        final log = await run('tiny-gguf-$backend', runId);
        expect(
          log.readAsStringSync(),
          'load_tensors: offloaded 7/7 layers to GPU\n',
        );
        // The device provider pulls the run directory as another user.
        expect(log.statSync().mode & 0x20, 0x20);
      },
      skip: Platform.isWindows,
    );
  }

  for (final (platform, fixture) in [
    ('Android', 'android_stderr/pixel9pro-tiny-gguf-vulkan'),
    ('iOS', 'ios_stderr/iphone17pro-tiny-gguf-metal'),
  ]) {
    test('the $platform device report grades the captured log', () async {
      final directory = await stage();
      final events = [
        for (final line in File(
          '$_fixtures/$fixture.events.jsonl',
        ).readAsLinesSync())
          if (line.trim().isNotEmpty) jsonDecode(line) as Map<String, dynamic>,
      ];
      final recorded = Map<String, dynamic>.from(
        (events.first['profile'] as Map)['model'] as Map,
      );
      final profile = stageModel(
        directory,
        Map<String, dynamic>.from(events.first['profile'] as Map),
      );
      (events.first['profile'] as Map)['model'] = recorded;
      final host = createHost(
        androidStagedModel: true,
        captureNativeStderr: true,
      );
      await host.start('native-log-report');
      await host.prepare(profile);
      stderr.write(File('$_fixtures/$fixture.stderr.txt').readAsStringSync());
      await stderr.flush();
      for (final event in events) {
        await host.emit(event);
      }
      final report = await host.finish();
      expect(report.acceleratorVerified, isTrue, reason: '${report.placement}');
    }, skip: Platform.isWindows);
  }

  test('a journal close failure still restores native stderr', () async {
    final directory = await stage();
    final profile = stageModel(
      directory,
      jsonDecode(
            await rootBundle.loadString(
              'packages/llamadart_validation/assets/profiles/tiny-gguf-metal.json',
            ),
          )
          as Map<String, dynamic>,
    );
    final host = createHost(
      androidStagedModel: true,
      captureNativeStderr: true,
      journalFactory: _FailingCloseJournal.new,
    );
    await host.start('native-log-close-failure');
    await host.prepare(profile);
    stderr.writeln('during the run');
    await stderr.flush();
    await expectLater(host.finish, throwsA(isA<FileSystemException>()));
    stderr.writeln('after the failed finish');
    await stderr.flush();
    expect(
      File(
        p.join(
          directory.path,
          'validation',
          'runs',
          'native-log-close-failure',
          'stderr.log',
        ),
      ).readAsStringSync(),
      'during the run\n',
    );
  }, skip: Platform.isWindows);

  test('LiteRT GPU exports native stderr with secrets redacted', () async {
    const diagnostic = 'NOT_FOUND: No GPU object with name weights_scale';
    final log = await run(
      'chat-litert-gpu',
      'native-log-litert-gpu',
      nativeLine:
          '$diagnostic\n'
          'https://example.test/file?sig=fixture-signature\n'
          'Authorization: Bearer fixture-bearer\n'
          'token=fixture-token /data/user/0/app/cache/fixture-private-path',
    );
    final text = log.readAsStringSync();
    expect(text, startsWith('$diagnostic\n'));
    expect(text, isNot(contains('fixture-')));
    expect(text, isNot(contains('after the run')));
    expect(log.statSync().mode & 0x20, 0x20);
  }, skip: Platform.isWindows);

  for (final profile in ['tiny-gguf-cpu', 'chat-litert-cpu']) {
    test('$profile leaves native stderr alone', () async {
      final log = await run(profile, 'native-log-$profile');
      expect(log.existsSync(), isFalse);
    }, skip: Platform.isWindows);
  }
}

class _FailingCloseJournal extends FileValidationJournal {
  _FailingCloseJournal(super.directory);

  @override
  void close() {
    super.close();
    throw const FileSystemException('injected close failure');
  }
}
