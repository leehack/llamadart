import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:llamadart_chat_example/validation/speech_host.dart';
import 'package:llamadart_validation/io.dart';
import 'package:llamadart_validation/llamadart_validation.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory scratch;
  setUp(() {
    scratch = Directory.systemTemp.createTempSync('speech-host-test-');
    addTearDown(() => scratch.deleteSync(recursive: true));
  });

  test('validates only the bundled JFK fixture bytes within the byte view', () {
    final bytes = Uint8List.fromList([0, 1, 2, 3, 0]);
    final view = ByteData.sublistView(bytes, 1, 4);
    final lock = {
      'filename': 'jfk.wav',
      'bytes': 3,
      'sha256': sha256.convert([1, 2, 3]).toString(),
    };
    expect(verifyMobileSpeechFixture(view, lock), [1, 2, 3]);
    expect(
      () => verifyMobileSpeechFixture(view, {...lock, 'bytes': 4}),
      throwsFormatException,
    );
    bytes[1] = 4;
    expect(() => verifyMobileSpeechFixture(view, lock), throwsFormatException);
  });

  for (final target in ['android', 'ios']) {
    test(
      '$target requires exact private staged sidecars without fallback',
      () async {
        final lock = {
          'filename': 'tokenizer.json',
          'sha256': sha256.convert([1, 2, 3]).toString(),
          'bytes': 3,
          'url': 'https://example.invalid/tokenizer.json',
        };
        final SpeechArtifact artifact = (
          role: 'tokenizer',
          lock: lock,
          payload: 'staged-tokenizer.json',
        );
        final staging = Directory(p.join(scratch.path, 'staging'));
        final directory = Directory(
          p.joinAll([
            staging.path,
            lock['sha256'] as String,
            if (target == 'android') '42',
          ]),
        )..createSync(recursive: true);
        final unrelated = File(p.join(directory.path, 'other.json'))
          ..writeAsBytesSync([1, 2, 3]);
        final staged = File(p.join(directory.path, 'tokenizer.json'));
        String resolve() => resolveMobileSpeechArtifact(
          staging,
          artifact,
          target: target,
          processId: 42,
        );
        expect(resolve, throwsA(isA<FileSystemException>()));
        if (!Platform.isWindows) {
          final link = Link(staged.path)..createSync(unrelated.path);
          expect(resolve, throwsA(isA<FileSystemException>()));
          link.deleteSync();
        }
        staged.writeAsBytesSync([1, 2, 3]);
        expect(resolve(), staged.path);
        final cache = Directory(p.join(scratch.path, 'cache'));
        final cachedCopy = File(
          p.join(cache.path, lock['sha256'] as String, 'tokenizer.json'),
        );
        cachedCopy.parent.createSync(recursive: true);
        cachedCopy.writeAsBytesSync([1, 2, 3]);
        staged.writeAsBytesSync([1, 2, 0]);
        final client = MockClient(
          (_) => throw StateError('Unexpected download'),
        );
        addTearDown(client.close);
        await expectLater(
          prepareLockedArtifact(
            lock,
            cache,
            artifact: 'tokenizer',
            profileId: 'speech-litert-asr-cpu',
            suppliedPath: resolve(),
            suppliedSource: '${target}_staged',
            client: client,
          ),
          throwsFormatException,
        );
      },
    );
  }

  test('preserves runner evidence and records only the failure type', () async {
    final output = Directory(p.join(scratch.path, 'validation', 'runs', '123'));
    final raw = File(p.join(output.path, 'speech-results.json'));
    final failure = File(p.join(output.path, 'failure.json'));
    await expectLater(
      runMobileSpeechWithEvidence(output, (_) async {
        raw.writeAsStringSync('{"functional_pass":false}');
        throw const FormatException('https://example.invalid/private-model');
      }, timeout: const Duration(seconds: 2)),
      throwsFormatException,
    );
    expect(jsonDecode(raw.readAsStringSync()), {'functional_pass': false});
    expect(jsonDecode(failure.readAsStringSync()), {
      'qualified': false,
      'error_type': 'FormatException',
    });
  });

  test(
    'appends successful and failed checks to the same progress file',
    () async {
      await recordMobileSpeechProgress(scratch, 'load', 'PASS');
      await recordMobileSpeechProgress(scratch, 'generate', 'FAIL');

      final progress = File(p.join(scratch.path, mobileSpeechProgressFile));
      expect(progress.readAsLinesSync().map(jsonDecode), [
        {'id': 'load', 'status': 'PASS'},
        {'id': 'generate', 'status': 'FAIL'},
      ]);
    },
  );

  test('propagates a progress file write failure', () async {
    Directory(p.join(scratch.path, mobileSpeechProgressFile)).createSync();

    await expectLater(
      recordMobileSpeechProgress(scratch, 'load', 'PASS'),
      throwsA(isA<FileSystemException>()),
    );
  });

  test(
    'persists each completed check and writes failure on the app deadline',
    () async {
      final output = Directory(p.join(scratch.path, 'run'));
      final completedCheck = Completer<void>();
      final pendingCheck = Completer<void>();
      final callbackOutcome = Completer<Object?>();
      final lines = <String>[];
      final run = runZoned(
        () => runMobileSpeechWithEvidence(output, (checkDeadline) async {
          await recordMobileSpeechProgress(output, 'load', 'PASS');
          completedCheck.complete();
          await pendingCheck.future;
          try {
            checkDeadline();
            await recordMobileSpeechProgress(output, 'generate', 'PASS');
            callbackOutcome.complete(null);
          } catch (error) {
            callbackOutcome.complete(error);
            rethrow;
          }
        }, timeout: const Duration(milliseconds: 250)),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, text) => lines.add(text),
        ),
      );
      final timeout = expectLater(run, throwsA(isA<TimeoutException>()));
      await completedCheck.future;
      final progress = File(p.join(output.path, mobileSpeechProgressFile));
      expect(progress.readAsLinesSync().map(jsonDecode), [
        {'id': 'load', 'status': 'PASS'},
      ]);
      expect(lines, [
        'LLAMADART_SPEECH_PROGRESS {"id":"load","status":"PASS"}',
      ]);
      await timeout;
      expect(
        jsonDecode(
          File(p.join(output.path, 'failure.json')).readAsStringSync(),
        ),
        {'qualified': false, 'error_type': 'TimeoutException'},
      );
      pendingCheck.complete();
      expect(await callbackOutcome.future, isA<TimeoutException>());
      expect(progress.readAsLinesSync(), hasLength(1));
    },
  );
}
