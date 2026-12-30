@TestOn('vm')
library;

import 'dart:io';

import 'package:llamadart/src/platform/io/model_import_staging.dart';
import 'package:path/path.dart' as path;
import 'package:test/test.dart';

void main() {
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
