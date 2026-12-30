@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/src/platform/io/model_import_staging.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

void main() {
  test(
    'uses the volume clock before sweeping an apparently old copy',
    () async {
      final root = await Directory.systemTemp.createTemp('import_sweep_clock_');
      addTearDown(() => root.delete(recursive: true));
      final staging = modelImportStagingDirectory(root)..createSync();
      final slowNow = DateTime.now().subtract(const Duration(days: 2));
      final clock = modelImportStagingVolumeClock;
      addTearDown(() => modelImportStagingVolumeClock = clock);
      var probes = 0;
      modelImportStagingVolumeClock = (_) async {
        probes++;
        return slowNow;
      };
      File write(String name, DateTime modified) =>
          File(path.join(staging.path, name))
            ..writeAsStringSync('model')
            ..setLastModifiedSync(modified);

      final recent = write('0000000000000000.import', DateTime.now());
      await sweepAbandonedModelImports(root);
      expect(probes, 0);
      final fresh = write('0000000000000001.import', slowNow);
      final abandoned = write(
        '0000000000000002.import',
        slowNow.subtract(const Duration(days: 2)),
      );
      final active = write(
        '0000000000000003.import',
        slowNow.subtract(const Duration(days: 2)),
      );
      final unregister = await registerActiveModelImportStaging(active);
      addTearDown(unregister);

      await sweepAbandonedModelImports(root);
      expect(probes, 1);
      expect(recent.existsSync(), isTrue);
      expect(fresh.existsSync(), isTrue);
      expect(abandoned.existsSync(), isFalse);
      expect(active.existsSync(), isTrue);
    },
  );

  test(
    'only sweeps expired import names and leaves a caller-owned file',
    () async {
      final root = await Directory.systemTemp.createTemp('import_sweep_');
      addTearDown(() => root.delete(recursive: true));
      final staging = modelImportStagingDirectory(root)..createSync();
      final yesterday = DateTime.now().subtract(const Duration(days: 2));
      File write(String name, {bool expired = true}) {
        final file = File(path.join(staging.path, name))
          ..writeAsStringSync('model');
        if (expired) file.setLastModifiedSync(yesterday);
        return file;
      }

      final abandoned = write('0000000000000000.import');
      final supplied = write('0000000000000001.import');
      final active = write('0000000000000002.import', expired: false);
      final unrelated = write('unrelated.file');
      await sweepAbandonedModelImports(root, exceptFile: supplied);

      expect(abandoned.existsSync(), isFalse);
      expect(supplied.existsSync(), isTrue);
      expect(active.existsSync(), isTrue);
      expect(unrelated.existsSync(), isTrue);
    },
  );

  test(
    'the caller-owned staging file is preserved through a directory alias',
    () async {
      final root = await Directory.systemTemp.createTemp('import_sweep_alias_');
      addTearDown(() => root.delete(recursive: true));
      final staging = modelImportStagingDirectory(root)..createSync();
      final alias = await Link(
        path.join(root.path, 'alias'),
      ).create(staging.path);
      final old = File(path.join(staging.path, '0000000000000000.import'))
        ..writeAsStringSync('model')
        ..setLastModifiedSync(DateTime.now().subtract(const Duration(days: 2)));
      await sweepAbandonedModelImports(
        root,
        exceptFile: File(path.join(alias.path, path.basename(old.path))),
      );
      expect(old.existsSync(), isTrue);
    },
    testOn: '!windows',
  );
}
