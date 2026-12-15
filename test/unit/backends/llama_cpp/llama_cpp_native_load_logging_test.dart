@TestOn('vm')
library;

import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:test/test.dart';

import '../../../support/dart_script_snapshot.dart';
import '../../../support/synthetic_embedding_gguf.dart';

const _privateDirectory = '3136-private-load-directory';
const _modelName = 'invalid-model.gguf';
const _loraName = 'missing-lora.gguf';
const _projectorName = 'invalid-projector.gguf';

void main() {
  test('native load failures log basenames without their directory', () async {
    final temp = Directory.systemTemp.createTempSync('3174-load-logging-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final private = Directory(path.join(temp.path, _privateDirectory))
      ..createSync();
    final invalidModel = File(path.join(private.path, _modelName))
      ..writeAsStringSync('GGUF');
    final invalidProjector = File(path.join(private.path, _projectorName))
      ..writeAsStringSync('GGUF');
    final model = writeSyntheticLlamaGguf(path.join(temp.path, 'valid.gguf'));
    final probe = await compileDartScriptWithBundledNativeAssets(
      'test/support/native_load_log_probe.dart',
    );
    final result = await Process.run(Platform.resolvedExecutable, [
      probe,
      model.path,
      invalidModel.path,
      path.join(private.path, _loraName),
      invalidProjector.path,
    ]);
    final log = result.stderr as String;
    expect(result.exitCode, 0, reason: '${result.stdout}\n$log');
    expect(log, contains(_modelName));
    expect(log, contains(_loraName));
    expect(log, contains(_projectorName));
    expect(log, isNot(contains(_privateDirectory)));
  });
}
