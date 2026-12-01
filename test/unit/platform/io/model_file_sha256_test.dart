@TestOn('vm')
library;

import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:llamadart/src/core/exceptions.dart';
import 'package:llamadart/src/core/models/model_load_options.dart';
import 'package:llamadart/src/platform/io/model_file_sha256.dart';
import 'package:test/test.dart';

import '../../../support/fake_android_file_sha256.dart';

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('model_sha256_test_');
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  for (final accelerated in <bool>[false, true]) {
    group(accelerated ? 'platform SHA-256' : 'portable SHA-256', () {
      for (final length in <int>[0, 3, 55, 56, 64, 1024 * 1024 + 17]) {
        test(
          'matches reference for $length bytes across chunk boundaries',
          () async {
            final content = List<int>.generate(length, (int i) => i % 251);
            final file = File('${directory.path}/model.gguf');
            await file.writeAsBytes(content);
            expect(
              await modelFileSha256(file, usePlatformAcceleration: accelerated),
              sha256.convert(content).toString(),
            );
          },
        );
      }
      test('detects same-length changed contents on repeated reads', () async {
        final file = File('${directory.path}/model.gguf');
        await file.writeAsString('abc');
        final original = await modelFileSha256(
          file,
          usePlatformAcceleration: accelerated,
        );
        expect(
          original,
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
        );
        await file.writeAsString('abd');
        expect(
          await modelFileSha256(file, usePlatformAcceleration: accelerated),
          isNot(original),
        );
      });
      test('propagates missing-file errors from worker isolate', () async {
        await expectLater(
          modelFileSha256(
            File('${directory.path}/missing'),
            usePlatformAcceleration: accelerated,
          ),
          throwsA(isA<FileSystemException>()),
        );
      });
    });
  }

  group('Android wrapper SHA-256', () {
    late File file;
    const portableDigest =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
    final cancelled = throwsA(
      isA<LlamaStateException>().having(
        (error) => error.message,
        'message',
        'Model download was cancelled.',
      ),
    );

    setUp(() async {
      file = File('${directory.path}/modèle.gguf');
      await file.writeAsString('abc');
    });

    test('reads and encodes the digest from the compatible wrapper', () async {
      expect(
        await modelFileSha256(
          file,
          androidBindings: const FakeAndroidFileSha256().bindings,
        ),
        'ab' * 32,
      );
    });

    test(
      'skips the wrapper when platform acceleration is unavailable',
      () async {
        expect(
          await modelFileSha256(
            file,
            usePlatformAcceleration: false,
            androidBindings: const FakeAndroidFileSha256().bindings,
          ),
          portableDigest,
        );
      },
    );

    for (final (name, fake) in [
      (
        'missing version symbol',
        const FakeAndroidFileSha256(hasVersionSymbol: false),
      ),
      (
        'missing hash symbol',
        const FakeAndroidFileSha256(hasHashSymbol: false),
      ),
      ('version 0', const FakeAndroidFileSha256(version: 0)),
      ('version 2', const FakeAndroidFileSha256(version: 2)),
    ]) {
      test('uses the existing verifier for $name', () async {
        expect(
          await modelFileSha256(file, androidBindings: fake.bindings),
          portableDigest,
        );
      });
    }

    for (final (status, name) in [
      (1, 'invalid argument'),
      (2, 'open failure'),
      (3, 'read failure'),
      (4, 'short read'),
      (6, 'file grew'),
      (7, 'allocation failure'),
      (255, 'unknown status'),
    ]) {
      test('discards digest bytes on $name ($status)', () async {
        expect(
          await modelFileSha256(
            file,
            androidBindings: FakeAndroidFileSha256(status: status).bindings,
          ),
          portableDigest,
        );
      });
    }

    test(
      'maps native cancellation to the download cancellation error',
      () async {
        await expectLater(
          modelFileSha256(
            file,
            androidBindings: const FakeAndroidFileSha256(status: 5).bindings,
          ),
          cancelled,
        );
      },
    );

    test('a pre-cancelled token skips the native bindings', () async {
      final token = ModelDownloadCancelToken()..cancel();
      await expectLater(
        modelFileSha256(
          file,
          cancelToken: token,
          androidBindings: (
            version: _unexpectedBindingCall,
            resolveHash: _unexpectedBindingCall,
          ),
        ),
        cancelled,
      );
    });

    test('a cancelled token takes precedence over a successful hash', () async {
      final started = ReceivePort();
      addTearDown(started.close);
      final token = ModelDownloadCancelToken();
      final hash = modelFileSha256(
        file,
        cancelToken: token,
        androidBindings: FakeAndroidFileSha256(
          waitForCancel: started.sendPort,
        ).bindings,
      );
      final assertion = expectLater(hash, cancelled);
      expect(
        await started.first.timeout(const Duration(seconds: 5)),
        file.path,
      );
      token.cancel();
      await assertion;
    });
  });
}

Never _unexpectedBindingCall() =>
    throw AssertionError('Must not invoke native bindings after cancellation');
